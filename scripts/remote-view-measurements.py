#!/usr/bin/env python3
# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Run the remote view measurements several times and check them against budgets.json.

The measurements are not part of the required group: one run on a hosted runner is too
noisy to gate on. This runs RemoteViewMeasurementTests RUNS times, each in its own XCTest
process, then combines the runs: the best run for a capability (snapshot time, frames a
second, encode time) and the worst for a promise (latency, CPU, how long secure input
stays on). It writes combined.json and summary.md to the output folder. It fails when a
budget in budgets.json is exceeded, a run fails, or a measurement could not be taken.
A design target this runner misses is not a failure: the summary lists it under
"Targets missed on this runner" with the target and the figure.

It runs only on GitHub's hosted runners, with VAPOR_VIEW_HOST_TESTS=1 set by the workflow;
it never sets that switch itself.

Usage: remote-view-measurements.py PACKAGE_DIR ACTIVE_BIN_PATH OUTPUT_DIR [RUNS]
"""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys

CLASS = 'VaporBrowserRemoteViewTests.RemoteViewMeasurementTests'
spec = importlib.util.spec_from_file_location('runner', Path(__file__).with_name('test-budget-runner.py'))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


def number(value, default=None):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else default


def pick(runs, path, best):
    """The best (min) or worst (max) of a figure across runs, ignoring runs without it."""
    values = []
    for run in runs:
        node = run
        for key in path:
            node = node.get(key, {}) if isinstance(node, dict) else {}
        value = number(node)
        if value is not None and value >= 0:
            values.append(value)
    if not values:
        return None
    return min(values) if best else max(values)


# Design targets (not budgets): reported when missed, never a failure on their own.
TARGETS = (
    ('sustained tab_2x fps (best)', '>=', 12, 'at least 12 frames a second at full tab size, 2x'),
    ('snapshot probe_tab_2x_hidden p95 ms (worst)', '<=', 60, 'host time per frame p95 under 60 ms'),
    ('input to marker hidden text p95 ms (worst)', '<=', 60, 'host time from input to frame p95 under 60 ms'),
    ('input to marker hidden pointer p95 ms (worst)', '<=', 60, 'host time from input to frame p95 under 60 ms'),
    ('secure input off_after_blur_ms (worst)', '<=', 3000, 'secure input off within 3 s of the blur'),
    ('host paced: unprompted change to frame, max ms (worst)', '<=', 250, 'a page change shown within 0.25 s while controlled'),
    ('cpu at 15 fps: runs that kept the pace at 2x', '>=', 3, 'every run keeps a paced 15 frames a second at 2x'),
)

# Figures every run must yield; a missing one means a measurement could not be taken.
REQUIRED = ('snapshot probe_tab_2x_hidden p50 ms (best)', 'snapshot probe_tab_2x_hidden p95 ms (worst)',
            'sustained tab_2x fps (best)', 'sustained tab_1x fps (best)', 'sustained phone_2x fps (best)',
            'input to marker hidden text p95 ms (worst)', 'input to marker hidden pointer p95 ms (worst)',
            'secure input off_after_blur_ms (worst)', 'secure input off_after_close_ms (worst)',
            'host paced: unprompted change to frame, max ms (worst)')


def host_allows(environ):
    """The measurements open web views: only on GitHub's hosted runners, with the workflow's switch."""
    return (environ.get('VAPOR_VIEW_HOST_TESTS') == '1' and environ.get('GITHUB_ACTIONS') == 'true'
            and environ.get('RUNNER_ENVIRONMENT') == 'github-hosted')


def paced_cpu(runs):
    """CPU at 15 frames a second from runs that delivered at least 90 percent of the target
    frames: the worst such run at 2x, or at 1x when no 2x run kept the pace."""
    for row in ('cpu_at_15fps_tab_2x', 'cpu_at_15fps_tab_1x'):
        held = [r['sustained'][row] for r in runs if row in r.get('sustained', {})
                and r['sustained'][row].get('frames', 0) >= 0.9 * r['sustained'][row].get('target_frames', 1)]
        if held:
            worst = max(held, key=lambda x: x.get('total_pct', 0))
            return row, worst, len(held)
    return None, None, 0


def combine(runs, budgets):
    figures, failures = {}, []
    for row in ('probe_tab_1x_hidden', 'probe_tab_2x_hidden', 'probe_phone_2x_hidden', 'heavy_tab_2x_hidden',
                'probe_tab_2x_offscreen_switch'):
        figures[f'snapshot {row} p50 ms (best)'] = pick(runs, ['snapshot_ms', row, 'total_p50'], True)
        figures[f'snapshot {row} p95 ms (worst)'] = pick(runs, ['snapshot_ms', row, 'total_p95'], False)
    for row in ('tab_2x', 'tab_1x', 'phone_2x'):
        figures[f'sustained {row} fps (best)'] = pick(runs, ['sustained', row, 'fps'], False)
        figures[f'encode {row} p50 ms (best)'] = pick(runs, ['sustained', row, 'encode_p50'], True)
    for arrangement in ('hidden', 'invisibleOnScreen', 'offscreen'):
        for kind in ('text', 'pointer'):
            figures[f'input to marker {arrangement} {kind} p50 ms (worst)'] = pick(
                runs, ['input_to_marker_ms', arrangement, f'{kind}_p50'], False)
            figures[f'input to marker {arrangement} {kind} p95 ms (worst)'] = pick(
                runs, ['input_to_marker_ms', arrangement, f'{kind}_p95'], False)
    for key in ('on_after_focus_ms', 'off_after_blur_ms', 'off_after_close_ms', 'off_after_child_exit_ms'):
        figures[f'secure input {key} (worst)'] = pick(runs, ['secure_input', key], False)
    figures['host paced: unprompted change to frame, max ms (worst)'] = pick(
        runs, ['host_paced', 'unprompted_changes', 'detection_ms_max'], False)
    figures['host paced: still page frames after the first (worst)'] = pick(
        runs, ['host_paced', 'still_page', 'frames_sent_after_first'], False)

    row, cpu, held = paced_cpu(runs)
    figures['cpu at 15 fps: runs that kept the pace at 2x'] = sum(
        1 for r in runs if r.get('sustained', {}).get('cpu_at_15fps_tab_2x', {}).get('frames', 0)
        >= 0.9 * r.get('sustained', {}).get('cpu_at_15fps_tab_2x', {}).get('target_frames', 1))
    figures['cpu at 15 fps, percent of one core (worst run that kept the pace)'] = cpu and cpu.get('total_pct')
    figures['cpu at 15 fps: row and runs that kept the pace'] = f'{row} in {held} of {len(runs)}' if row else 'none'
    figures['cpu ms per frame at that row (worst)'] = cpu and cpu.get('cpu_ms_per_frame')

    arrangements = {}
    for name in ('hidden', 'offscreen', 'offscreenOccludable', 'invisibleOnScreen', 'hiddenInactivePolicyNone'):
        rafs = [r.get('arrangements', {}).get(name, {}).get('raf_per_s') for r in runs]
        mutation = [r.get('arrangements', {}).get(name, {}).get('mutation_hint_ms_after_page_change') for r in runs]
        damage = [r.get('arrangements', {}).get(name, {}).get('damage_hint_ms_after_page_change') for r in runs]
        motion = [{k: (v.get('present'), v.get('moved_between_snapshots'))
                   for k, v in r.get('arrangements', {}).get(name, {}).get('motion', {}).get('cases', {}).items()} for r in runs]
        video = [r.get('arrangements', {}).get(name, {}).get('motion', {}).get('video_seconds_advanced') for r in runs]
        arrangements[name] = {'raf_per_s': rafs, 'damage_hint_ms': damage, 'mutation_hint_ms': mutation,
                              'motion_present_moved': motion, 'video_seconds_advanced': video}
    figures['table disagreements'] = [r.get('table_check', {}).get('disagreements', 'no table check') for r in runs]

    failures += [f'measurement not taken: {key}' for key in REQUIRED if figures.get(key) is None]
    missed = []
    for key, sense, target, label in TARGETS:
        value = figures.get(key)
        if value is None:
            continue
        if (sense == '>=' and value < target) or (sense == '<=' and value > target):
            missed.append(f'{label}: target {sense} {target}, measured {value} ({key})')
    figures['targets missed on this runner'] = missed
    snapshot = figures['snapshot probe_tab_2x_hidden p50 ms (best)']
    limit = budgets['view_snapshot_ms_p50']['max']
    if snapshot is None or snapshot > limit:
        failures.append(f'view_snapshot_ms_p50: best {snapshot} over {limit}')
    floor = budgets['view_sustained_fps_min']['min']
    for key in ('sustained tab_1x fps (best)', 'sustained phone_2x fps (best)'):
        if figures[key] is None or figures[key] < floor:
            failures.append(f'view_sustained_fps_min: {key} {figures[key]} under {floor}')
    limit = budgets['view_snapshot_cpu_pct']['max']
    if cpu is None:
        failures.append('view_snapshot_cpu_pct: no run delivered 90 percent of 15 frames a second at 2x or 1x')
    elif cpu.get('total_pct', 1e9) > limit:
        failures.append(f'view_snapshot_cpu_pct: {cpu.get("total_pct")} over {limit} ({row})')
    return figures, arrangements, failures


def summary(figures, arrangements, failures, runs, outcomes):
    lines = ['### Remote view measurements', '', f'{len(runs)} runs; host: {json.dumps(runs[0].get("host", {})) if runs else "none"}',
             '', '| Figure | Value |', '| :--- | ---: |']
    lines += [f'| {key} | {value} |' for key, value in figures.items() if key != 'targets missed on this runner']
    lines += ['', '| Arrangement | Animation frames a second | Damage hint ms | Mutation hint ms | Video seconds advanced |',
              '| :--- | :--- | :--- | :--- | :--- |']
    lines += [f'| {name} | {a["raf_per_s"]} | {a["damage_hint_ms"]} | {a["mutation_hint_ms"]} | {a["video_seconds_advanced"]} |'
              for name, a in arrangements.items()]
    lines += ['', 'Motion (present, moved) per run:', '']
    lines += [f'- {name}: {a["motion_present_moved"]}' for name, a in arrangements.items()]
    missed = figures.get('targets missed on this runner', [])
    lines += ['', '#### Targets missed on this runner', '']
    lines += [f'- {item}' for item in missed] or ['- (every design target checked here was met)']
    lines += ['', f'XCTest exit codes: {outcomes}', '', '#### Failures (budgets exceeded or measurements not taken)', '']
    lines += [f'- {item}' for item in failures] or ['- none']
    lines += ['']
    return '\n'.join(lines)


def main(package, active, output, runs=3):
    if not host_allows(os.environ):
        print('remote view measurements refused: they open web views, override the key window, and inject input, '
              'so they run only on GitHub hosted runners with VAPOR_VIEW_HOST_TESTS=1 set by the workflow', file=sys.stderr)
        return 2
    package, active, output = Path(package).resolve(), Path(active).resolve(), Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    budgets = json.loads((package / 'budgets.json').read_text())['budgets']
    bundle = runner.bundle_for(active, runner.VIEW, package)
    xctest = subprocess.check_output(['xcrun', '--find', 'xctest'], text=True).strip()
    environ = dict(os.environ, VAPOR_VIEW_MEASURE='1')
    for key in ('DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH'):
        environ[key] = str(bundle.parent) + (':' + environ[key] if environ.get(key) else '')
    results, outcomes = [], []
    for index in range(1, int(runs) + 1):
        path = output / f'run-{index}.json'
        environ['VAPOR_VIEW_RESULTS'] = str(path)
        try:
            done = subprocess.run([xctest, '-XCTest', CLASS, str(bundle)], env=environ, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True, timeout=900, check=False)
            log, code = done.stdout, done.returncode
        except subprocess.TimeoutExpired as error:
            log, code = str(error.stdout or ''), 'timeout'
        (output / f'run-{index}.log').write_text(log)
        print(log[-4000:])
        outcomes.append(code)
        if path.is_file():
            results.append(json.loads(path.read_text()))
    figures, arrangements, failures = combine(results, budgets)
    failures += [f'run {i} exited {code}' for i, code in enumerate(outcomes, 1) if code != 0]
    text = summary(figures, arrangements, failures, results, outcomes)
    (output / 'combined.json').write_text(json.dumps({'figures': figures, 'arrangements': arrangements, 'failures': failures,
                                                      'runs': results}, indent=1, sort_keys=True))
    (output / 'summary.md').write_text(text)
    print(text)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as handle:
            handle.write(text + '\n')
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main(*sys.argv[1:]))
