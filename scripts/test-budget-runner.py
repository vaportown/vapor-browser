#!/usr/bin/env python3
"""Required XCTest execution budgets; SwiftPM compilation/planning is separate."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

GROUPS = {'VaporBrowserCoreTests': 'swift_test_ms', 'VaporBrowserUITests': 'native_ui_test_ms',
          'VaporBrowserRemoteViewTests': 'remote_view_test_ms'}
IDENTIFIER = re.compile(r'^[A-Za-z_]\w*\.[A-Za-z_]\w*/[A-Za-z_]\w*$')
CASE_LINE = re.compile(r"^Test Case ", re.MULTILINE)
EVENT = re.compile(r"^Test Case '-\[([\w.]+) (\w+)\]' (started|passed|failed|skipped)\b", re.MULTILINE)
UI = 'VaporBrowserUITests'
# These offscreen fixtures own independent stores and write distinct checkpoint files.
# New or unrecognized cases stay in the original serial process by default.
INDEPENDENT_UI = {
    UI + '.DesktopBrowserWindowTests/testSessionsRequestsAndOmnibar',
    UI + '.CookieSettingsTests/testMatchingUsesDocumentedNamesAndUnambiguousDomainBoundaries',
    UI + '.CookieSettingsTests/testArchivePreservesFirstObservationAcrossProcessesAndResetsAfterRemoval',
    UI + '.CookieSettingsTests/testInspectCancelThenRemoveFromOnlyOneStore',
}

VIEW = 'VaporBrowserRemoteViewTests'
# Remote view classes that open no web view: they run everywhere.
VIEW_PURE = {'RemoteViewInputModelTests', 'RemoteViewStatePathTests'}
# Measurements and the second process they start: never in the required group.
VIEW_MEASURE = {'RemoteViewMeasurementTests', 'RemoteViewSecureInputChild'}
VIEW_SKIP_REASON = ('remote view web-view cases skipped: they open web views, override the key window, focus '
                    'password fields, and inject input, so they run only in this repository\'s CI '
                    '(VAPOR_VIEW_HOST_TESTS=1 set by the workflow, GITHUB_ACTIONS=true, RUNNER_ENVIRONMENT=github-hosted)')

def view_host_tests(environ):
    return (environ.get('VAPOR_VIEW_HOST_TESTS') == '1' and environ.get('GITHUB_ACTIONS') == 'true'
            and environ.get('RUNNER_ENVIRONMENT') == 'github-hosted')

def required_view_cases(cases, environ):
    """The remote view cases the required group runs: never the measurements; outside CI, only pure ones."""
    kept = [case for case in cases if case.split('.', 1)[1].split('/', 1)[0] not in VIEW_MEASURE]
    if not view_host_tests(environ):
        kept = [case for case in kept if case.split('.', 1)[1].split('/', 1)[0] in VIEW_PURE]
    if not kept:
        raise ValueError('No remote view cases left to run')
    return kept

def discover(text):
    groups = {name: [] for name in GROUPS}
    for case in filter(None, map(str.strip, text.splitlines())):
        if not IDENTIFIER.fullmatch(case):
            raise ValueError(f'Unsupported XCTest identifier: {case!r}; runner migration required')
        module = case.split('.', 1)[0]
        if module not in groups:
            raise ValueError(f'Unbudgeted test module: {module}')
        groups[module].append(case)
    for module, cases in groups.items():
        if not cases or len(cases) != len(set(cases)):
            raise ValueError(f'Missing or duplicate discovered cases in {module}')
    return groups

def bundle_for(active, module, package):
    active, package = active.resolve(), package.resolve()
    description = active / 'description.json'
    if description.is_file():
        candidates = []
        for product in json.loads(description.read_text())['builtTestProducts']:
            if Path(product['packagePath']).resolve() != package:
                raise ValueError('Foreign package in active build plan')
            binary = Path(product['binaryPath']).resolve()
            bundle = next((p for p in binary.parents if p.suffix == '.xctest'), None)
            if bundle is None or not bundle.is_relative_to(active) or not binary.is_file():
                raise ValueError('Missing test binary or product outside active build directory')
            candidates.append((product['productName'], bundle))
        matching = [bundle for name, bundle in candidates if name == module]
        if len(matching) == 1:
            return matching[0]
        if len(candidates) == 1:
            return candidates[0][1]  # SwiftPM's combined PackageTests bundle.
        raise ValueError('Ambiguous active test product')
    # Swift Build emits one named product per discovered module, in its active
    # --show-bin-path directory. Never search other .build caches for a fallback.
    bundle = active / (module + '.xctest')
    binary = bundle / 'Contents' / 'MacOS' / module
    if (not bundle.resolve().is_relative_to(active)
            or not binary.resolve().is_relative_to(active) or not binary.is_file()):
        raise ValueError(f'Missing active test product for {module}')
    return bundle

def partition(module, cases):
    if module != UI:
        return [cases]
    missing = INDEPENDENT_UI.difference(cases)
    if missing:
        raise ValueError(f'Missing independent native cases: {sorted(missing)}')
    original = [case for case in cases if case not in INDEPENDENT_UI]
    if not original:
        raise ValueError('Missing original native XCTest cases')
    return [original, [case for case in cases if case in INDEPENDENT_UI]]

def identities_ok(expected, output):
    events = [(f'{cls}/{method}', state) for cls, method, state in EVENT.findall(output)]
    started = Counter(case for case, state in events if state == 'started')
    passed = Counter(case for case, state in events if state == 'passed')
    return (len(events) == len(CASE_LINE.findall(output))
            and started == Counter(expected) and passed == Counter(expected)
            and not any(state in ('failed', 'skipped') for _, state in events))

def execution_ok(expected, output, returncode):
    counts = re.findall(r'Executed (\d+) tests?, with (\d+) failures?', output)
    return (returncode == 0 and identities_ok(expected, output)
            and bool(counts) and tuple(map(int, counts[-1])) == (len(expected), 0))

def verified_shards(cases, shards, results):
    return (len(shards) == len(results)
            and all(execution_ok(shard, output, code) for shard, (output, code) in zip(shards, results))
            and identities_ok(cases, '\n'.join(output for output, _ in results)))

def execute_shards(shards, xctest, bundle, runtime, timeout):
    def execute(cases):
        try:
            result = subprocess.run([xctest, '-XCTest', ','.join(cases), str(bundle)], env=runtime,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False, timeout=timeout)
            return result.stdout, result.returncode
        except subprocess.TimeoutExpired as error:
            partial = error.stdout or b''
            if isinstance(partial, bytes):
                partial = partial.decode(errors='replace')
            return partial + f'\nXCTest timed out after {timeout} seconds.\n', None
        except OSError as error:
            return f'Could not launch XCTest: {error}\n', None

    if len(shards) == 1:
        return [execute(shards[0])]
    with ThreadPoolExecutor(max_workers=len(shards)) as pool:
        return list(pool.map(execute, shards))

def qualifies(verified, elapsed, maximum):
    return verified and elapsed <= maximum

# The first WebKit launch on a fresh runner loads the system's WebKit services from disk and
# took 2 to 3 s longer than the same case one run later. The native group runs once untimed
# first, so each timed run measures the cold start of its own processes, not the machine's.
WARM_UP = {UI}

# Hosted runners differ in speed by about 2x on identical code. Time a group again only
# when it is over budget and judge the fastest run. A test failure in any run still fails.
ATTEMPTS = 3

def judge(runs, maximum):
    """runs: (verified, elapsedMs) per timed run. Every run must verify; the fastest must fit."""
    return bool(runs) and all(verified for verified, _ in runs) and qualifies(True, min(e for _, e in runs), maximum)

def retime(run_once, maximum, attempts=ATTEMPTS):
    """Run until a run fails, the fastest run fits, or the attempts are spent."""
    runs = []
    while len(runs) < attempts:
        runs.append(run_once())
        if not runs[-1][0] or judge(runs, maximum):
            break
    return judge(runs, maximum), runs

def runner_cpu(environ=os.environ):
    try:
        model = subprocess.run(['sysctl', '-n', 'machdep.cpu.brand_string'], capture_output=True,
                               text=True, check=False).stdout.strip()
    except OSError:
        model = ''
    image = ' '.join(filter(None, (environ.get('ImageOS'), environ.get('ImageVersion'))))
    return f"Runner CPU: {model or 'unknown'} ({os.cpu_count()} logical CPUs)" + (f', image {image}' if image else '')

def run(package, active, test_list):
    groups = discover(test_list.read_text())
    budgets = json.loads((package/'budgets.json').read_text())['budgets']
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    # XCTest prints its environment on launch errors: only forward runtime paths.
    env = {key: os.environ[key] for key in ('PATH', 'HOME', 'TMPDIR', 'DEVELOPER_DIR', 'SDKROOT',
        'DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH', 'DYLD_FALLBACK_LIBRARY_PATH', 'RA_WALK_DIR',
        # The remote view's web-view cases run only with the workflow's own switch.
        'VAPOR_VIEW_HOST_TESTS', 'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT', 'VAPOR_VIEW_RESULTS') if key in os.environ}
    cpu = runner_cpu()
    print(cpu)
    rows, all_ok = [], True
    for module, cases in groups.items():
        metric, runs, warm, ok = GROUPS[module], [], None, False
        maximum = budgets[metric]['max']
        try:
            bundle = bundle_for(active, module, package)
            runtime = dict(env)
            for key in ('DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH'):
                runtime[key] = str(bundle.parent) + (':'+runtime[key] if runtime.get(key) else '')
            if module == VIEW:
                if not view_host_tests(os.environ):
                    print(VIEW_SKIP_REASON)
                cases = required_view_cases(cases, os.environ)
            shards = partition(module, cases)

            def run_once(attempt=None):
                # The span is the XCTest processes alone: build and discovery finished above.
                started = time.monotonic_ns()
                # Keep timing real work if a shard misses the budget, but terminate a hung XCTest.
                results = execute_shards(shards, xctest, bundle, runtime, timeout=max(30, 3 * maximum / 1000))
                duration = time.monotonic_ns() - started
                elapsed = (duration + (0 if module == 'VaporBrowserCoreTests' else 999_999)) // 1_000_000
                for output, _ in results:
                    print(output, end='')
                verified = verified_shards(cases, shards, results)
                print(json.dumps({'module': module, 'attempt': attempt or len(runs) + 1, 'expectedCases': len(cases),
                    'shards': shards, 'executionVerified': verified, 'elapsedMs': elapsed, 'maximumMs': maximum,
                    'ok': qualifies(verified, elapsed, maximum)}, sort_keys=True))
                if attempt is None:
                    runs.append((verified, elapsed))
                return verified, elapsed

            if module in WARM_UP:
                warm = run_once('warm-up, untimed')
            if warm is None or warm[0]:
                ok, _ = retime(run_once, maximum)
            else:
                print(f'{module}: the untimed warm-up run failed')
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            print(f'{module}: execution failed: {error}')
        all_ok = all_ok and ok  # Always run every required group, including after a failure.
        fastest = f'{min(e for _, e in runs)} ms' if runs else 'none'
        readings = ', '.join(f"{e}{'' if v else ' (failed)'}" for v, e in runs) or 'none'
        if warm is not None:
            readings = f"warm-up {warm[1]}{'' if warm[0] else ' (failed)'}; {readings}"
        rows.append(f"| `{metric}` | {fastest} | {readings} | {maximum} ms | {'PASS' if ok else 'FAIL'} |")
    summary = '\n'.join(['### Required XCTest execution budgets', '', cpu, '',
        'The native group runs once untimed first. Each group is timed again, up to three runs, only when it is '
        'over its maximum; the fastest run is judged, and a failed run, the warm-up included, fails the group.', '',
        '| Metric | Fastest | Readings (ms) | Maximum | Status |', '| :--- | ---: | ---: | ---: | :---: |', *rows, ''])
    print(summary)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
            output.write(summary + '\n')
    return 0 if all_ok else 1

if __name__ == '__main__':
    raise SystemExit(run(*(Path(value) for value in sys.argv[1:])))
