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
DURATION = re.compile(r"^Test Case '-\[([\w.]+) (\w+)\]' passed \((\d+\.\d+) seconds\)", re.MULTILINE)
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

# One run of the same native code read 3.8 to 14.9 s on M1 runners, mostly because the whole
# runner was slow. The native group always runs three times: each test's fastest time is
# summed per process and the slower process's sum is judged against native_ui_test_sum_ms,
# and the fastest whole run against native_ui_test_ms, the ceiling that keeps process start
# and exit in the gate. A test failure in any run fails. The other groups run once: the
# remote view group's results file describes one run, and three of its 270 s timeouts would
# outlast the job.
ATTEMPTS = 3
RETIMED = {UI}
SUM_METRIC = 'native_ui_test_sum_ms'

def judge(runs, maximum):
    """runs: (verified, elapsedMs) per timed run. Every run must verify; the fastest must fit."""
    return bool(runs) and all(verified for verified, _ in runs) and qualifies(True, min(e for _, e in runs), maximum)

def retime(run_once, maximum, attempts=ATTEMPTS, always=False):
    """Run until a run fails or the attempts are spent; without `always`, also stop once
    the fastest run fits."""
    runs = []
    while len(runs) < attempts:
        runs.append(run_once())
        if not runs[-1][0] or (not always and judge(runs, maximum)):
            break
    return judge(runs, maximum), runs

def durations(output):
    """Each passed case's own duration in seconds, as XCTest reports it."""
    return {f'{cls}/{method}': float(seconds) for cls, method, seconds in DURATION.findall(output)}

def per_test_fastest_sum(shards, runs):
    """runs: per run, per shard, {case: seconds}. For each process, the sum of each of its
    tests' fastest time across the runs; the slower process's sum, in ms."""
    if not runs:
        raise ValueError('No runs to judge')
    sums = []
    for index, shard in enumerate(shards):
        total = 0.0
        for case in shard:
            times = [run[index].get(case) for run in runs]
            if None in times:
                raise ValueError(f'No duration for {case}')
            total += min(times)
        sums.append(total)
    return round(max(sums) * 1000)

def cpu_model():
    try:
        return subprocess.run(['sysctl', '-n', 'machdep.cpu.brand_string'], capture_output=True,
                              text=True, check=False).stdout.strip()
    except OSError:
        return ''

def runner_cpu(model, environ=os.environ):
    image = ' '.join(filter(None, (environ.get('ImageOS'), environ.get('ImageVersion'))))
    return f"Runner CPU: {model or 'unknown'} ({os.cpu_count()} logical CPUs)" + (f', image {image}' if image else '')

def limit_for(spec, model):
    """(limit, known): a budget with maxByCpu is judged by the runner's CPU model. `max` is the
    ceiling: no model's limit may exceed it, and an unknown model is judged against it."""
    by_cpu = spec.get('maxByCpu')
    if not by_cpu:
        return spec['max'], True
    if any(limit > spec['max'] for limit in by_cpu.values()):
        raise ValueError('a maxByCpu limit is above the budget\'s max')
    if model in by_cpu:
        return by_cpu[model], True
    return spec['max'], False

def main_push(environ):
    return environ.get('GITHUB_EVENT_NAME') == 'push' and environ.get('GITHUB_REF') == 'refs/heads/main'

def base_budgets(package, environ):
    """budgets.json on a pull request's base branch, or None when it cannot be read."""
    base = environ.get('GITHUB_BASE_REF')
    if not base or environ.get('GITHUB_EVENT_NAME') != 'pull_request':
        return None
    try:
        subprocess.run(['git', '-C', str(package), 'fetch', '--quiet', '--depth', '1', 'origin', base],
                       check=True, capture_output=True, timeout=60)
        text = subprocess.run(['git', '-C', str(package), 'show', 'FETCH_HEAD:budgets.json'],
                              check=True, capture_output=True, text=True, timeout=60).stdout
        return json.loads(text)['budgets']
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        return None

def limit_change(metric, model, limit, base):
    """A line naming a limit this pull request changes for the judged model, or None."""
    if base is None or metric not in base:
        return None
    try:
        before, _ = limit_for(base[metric], model)
    except (KeyError, ValueError):
        return None
    return None if before == limit else f'`{metric}` limit for {model or "unknown"}: {before} -> {limit} ms'

def run(package, active, test_list):
    groups = discover(test_list.read_text())
    budgets = json.loads((package/'budgets.json').read_text())['budgets']
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    # XCTest prints its environment on launch errors: only forward runtime paths.
    env = {key: os.environ[key] for key in ('PATH', 'HOME', 'TMPDIR', 'DEVELOPER_DIR', 'SDKROOT',
        'DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH', 'DYLD_FALLBACK_LIBRARY_PATH', 'RA_WALK_DIR',
        # The remote view's web-view cases run only with the workflow's own switch.
        'VAPOR_VIEW_HOST_TESTS', 'GITHUB_ACTIONS', 'RUNNER_ENVIRONMENT', 'VAPOR_VIEW_RESULTS') if key in os.environ}
    model = cpu_model()
    cpu = runner_cpu(model)
    print(cpu)
    base = base_budgets(package, os.environ)
    rows, notes, all_ok = [], [], True

    def resolve(metric):
        """(limit, refused) for this runner's model, with its notes and annotations."""
        refused = False
        try:
            maximum, known = limit_for(budgets[metric], model)
        except ValueError as error:
            maximum, known, refused = budgets[metric]['max'], True, True
            print(f'::error title=Budget table::`{metric}`: {error}')
            notes.append(f'`{metric}`: {error}.')
        change = limit_change(metric, model, maximum, base)
        if change:
            print(f'::notice title=Budget limit changed::{change}')
            notes.append(change + '.')
        if not known:
            add = f'Add "{model}" to maxByCpu for `{metric}` in budgets.json with a measured limit.'
            if main_push(os.environ):
                refused = True
                note = f'`{metric}` has no limit for CPU model {model or "unknown"!r} on main. {add}'
                print(f'::error title=Unknown runner CPU::{note}')
            else:
                note = (f'`{metric}` has no limit for CPU model {model or "unknown"!r}: judged against its '
                        f'ceiling, {maximum} ms. {add}')
                print(f'::warning title=Unknown runner CPU::{note}')
            notes.append(note)
        catches = budgets[metric].get('catchesByCpu', {}).get(model)
        if catches:
            notes.append(f'`{metric}` on {model}: {catches}')
        return maximum, refused

    for module, cases in groups.items():
        metric, runs, per_test, ok = GROUPS[module], [], [], False
        maximum, refused = resolve(metric)
        summed = module in RETIMED
        if summed:
            sum_limit, sum_refused = resolve(SUM_METRIC)
            refused = refused or sum_refused
        sum_ms = None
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

            def run_once():
                # The span is the XCTest processes alone: build and discovery finished above.
                started = time.monotonic_ns()
                # Keep timing real work if a shard misses the budget, but terminate a hung XCTest.
                results = execute_shards(shards, xctest, bundle, runtime, timeout=max(30, 3 * maximum / 1000))
                duration = time.monotonic_ns() - started
                elapsed = (duration + (0 if module == 'VaporBrowserCoreTests' else 999_999)) // 1_000_000
                for output, _ in results:
                    print(output, end='')
                verified = verified_shards(cases, shards, results)
                print(json.dumps({'module': module, 'attempt': len(runs) + 1, 'expectedCases': len(cases),
                    'shards': shards, 'executionVerified': verified, 'elapsedMs': elapsed, 'maximumMs': maximum,
                    'ok': qualifies(verified, elapsed, maximum)}, sort_keys=True))
                runs.append((verified, elapsed))
                per_test.append([durations(output) for output, _ in results])
                return runs[-1]

            ok, _ = retime(run_once, maximum, ATTEMPTS if summed else 1, always=summed)
            if summed:
                # Judged only on three verified runs; the whole-run ceiling must hold as well.
                if len(runs) == ATTEMPTS and all(verified for verified, _ in runs):
                    sum_ms = per_test_fastest_sum(shards, per_test)
                    print(json.dumps({'module': module, 'metric': SUM_METRIC, 'perTestFastestSumMs': sum_ms,
                                      'maximumMs': sum_limit, 'runs': len(runs)}, sort_keys=True))
                ok = ok and sum_ms is not None and sum_ms <= sum_limit
            ok = ok and not refused
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            print(f'{module}: execution failed: {error}')
        all_ok = all_ok and ok  # Always run every required group, including after a failure.
        # A failed run's time is never shown as the fastest: it is never the judged one.
        fastest = f'{min(e for _, e in runs)} ms' if runs and all(v for v, _ in runs) else 'none'
        readings = ', '.join(f"{e}{'' if v else ' (failed)'}" for v, e in runs) or 'none'
        if summed:
            wall_ok = bool(runs) and judge(runs, maximum) and not refused
            rows.append(f"| `{metric}` (fastest whole run, ceiling) | {fastest} | {readings} | {maximum} ms | "
                        f"{'PASS' if wall_ok else 'FAIL'} |")
            shown = f'{sum_ms} ms' if sum_ms is not None else 'none'
            rows.append(f"| `{SUM_METRIC}` (slower process, each test's fastest) | {shown} | "
                        f"{len(runs)} runs | {sum_limit} ms | {'PASS' if ok else 'FAIL'} |")
        else:
            rows.append(f"| `{metric}` | {fastest} | {readings} | {maximum} ms | {'PASS' if ok else 'FAIL'} |")
    summary = '\n'.join(['### Required XCTest execution budgets', '', cpu, '', *[n + '\n' for n in notes],
        'The native group runs three times. The slower process\'s sum of each test\'s fastest time is judged '
        f'against `{SUM_METRIC}`, and the fastest whole run against `native_ui_test_ms`; a failed run fails the group.', '',
        '| Metric | Judged | Readings (ms) | Maximum | Status |', '| :--- | ---: | ---: | ---: | :---: |', *rows, ''])
    print(summary)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
            output.write(summary + '\n')
    return 0 if all_ok else 1

if __name__ == '__main__':
    raise SystemExit(run(*(Path(value) for value in sys.argv[1:])))
