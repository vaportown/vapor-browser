# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

import importlib.util
from pathlib import Path
import tempfile
import subprocess
import threading
import unittest
from unittest.mock import patch
import json

spec = importlib.util.spec_from_file_location('runner', Path(__file__).with_name('test-budget-runner.py'))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)
CORE, UI = 'VaporBrowserCoreTests.Suite/testCore', 'VaporBrowserUITests.Suite/testUI'
VIEW = 'VaporBrowserRemoteViewTests.Suite/testView'
ALL = CORE+'\n'+UI+'\n'+VIEW

def log(case, state='passed', count=1):
    cls, method = case.split('/')
    return f"Test Case '-[{cls} {method}]' started.\nTest Case '-[{cls} {method}]' {state}.\nExecuted {count} test, with 0 failures\n"

class BudgetRunnerTests(unittest.TestCase):
    def test_every_journey_has_one_reviewed_command(self):
        root = Path(__file__).resolve().parents[1]
        registry = json.loads((root/'cumulus.json').read_text())
        sources = registry['claims']['browser.journeys']['sources']
        for manifest in ('vlint.journeys.json', 'Tests/VaporBrowserRemoteViewTests/vlint.journeys.json'):
            journeys = json.loads((root/manifest).read_text())['journeys']
            commands = [source for source in sources if source['path'] == manifest]
            self.assertCountEqual([source['pointer'] for source in commands],
                                  [f'/journeys/{key}/run' for key in journeys])
            # Cumulus checks the value at each pointer against the actual command.
            for source in commands:
                self.assertIn('equals', source)

    def test_each_native_run_requires_fresh_checkpoints(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            (output/'old.png').write_bytes(b'past walk')
            (output/'stale.png').write_bytes(b'past walk')
            before = runner.checkpoint_files(output)
            (output/'new.png').write_bytes(b'fresh')
            (output/'empty.png').touch()
            (output/'extra.png').write_bytes(b'unmapped')
            steps = [{'image': 'new.png'}, {'action': 'keyboard only'}, {'image': 'new.png'},
                     {'image': 'stale.png'}, {'image': 'missing.png'}, {'image': 'empty.png'}]
            expected = {'distinctImages': 4, 'imageReferences': 5, 'missing': ['empty.png', 'missing.png', 'stale.png'],
                        'unmapped': ['extra.png']}
            self.assertEqual(runner.checkpoints({'goal': {'steps': steps}}, output, before), expected)
            for name in expected['missing']:
                (output/name).write_bytes(b'new capture')
            steps.append({'image': 'extra.png'})
            self.assertEqual(runner.checkpoints({'goal': {'steps': steps}}, output, before),
                             {'distinctImages': 5, 'imageReferences': 6, 'missing': [], 'unmapped': []})

    def test_requires_complete_known_unique_discovery(self):
        self.assertEqual(runner.discover(ALL)['VaporBrowserCoreTests'], [CORE])
        self.assertEqual(runner.discover(ALL)['VaporBrowserRemoteViewTests'], [VIEW])
        for text in [CORE, UI, CORE+'\n'+UI, ALL+'\n'+CORE, ALL+'\nOther.Tests/testX', ALL+'()']:
            with self.assertRaises(ValueError): runner.discover(text)

    def test_exact_started_and_passed_identities_are_required(self):
        self.assertTrue(runner.execution_ok([CORE], log(CORE), 0))
        for output, status in [(log(UI), 0), (log(CORE, 'skipped'), 0), (log(CORE), 1),
                (log(CORE, count=0), 0), (log(CORE)+log(CORE), 0), ('Executed 1 test, with 0 failures', 0)]:
            self.assertFalse(runner.execution_ok([CORE], output, status))

    def test_budget_and_execution_failures_cannot_pass(self):
        passed = runner.execution_ok([CORE], log(CORE), 0)
        failed = runner.execution_ok([CORE], log(CORE, 'failed'), 1)
        self.assertTrue(runner.qualifies(passed, 6000, 6000))
        self.assertFalse(runner.qualifies(passed, 6001, 6000))
        self.assertFalse(runner.qualifies(failed, 1, 6000))

    def retime(self, readings, maximum=10000):
        feed = iter(readings)
        return runner.retime(lambda: next(feed), maximum)

    def test_over_budget_is_timed_again_and_the_fastest_run_is_judged(self):
        # Readings from main on identical code: the slow runner passes on its second run.
        self.assertEqual(self.retime([(True, 8283)]), (True, [(True, 8283)]))
        self.assertEqual(self.retime([(True, 10391), (True, 6506)]), (True, [(True, 10391), (True, 6506)]))
        self.assertEqual(self.retime([(True, 10598), (True, 10271), (True, 9130)])[0], True)
        self.assertEqual(self.retime([(True, 10000)])[0], True)

    def test_all_three_runs_over_budget_fail(self):
        ok, runs = self.retime([(True, 10001), (True, 12000), (True, 10391), (True, 1)])
        self.assertFalse(ok)
        self.assertEqual(len(runs), runner.ATTEMPTS)
        # Without `always`, timing stops once the fastest run fits; four attempts never run.
        self.assertTrue(self.retime([(True, 6041 + 2000)])[0])
        self.assertTrue(self.retime([(True, 13706), (True, 7099 + 2000)])[0])
        self.assertFalse(self.retime([(True, 13706 + 4000), (True, 10860 + 4000), (True, 8583 + 4000)])[0])

    def test_a_test_failure_fails_regardless_of_time(self):
        self.assertEqual(self.retime([(False, 100), (True, 100)]), (False, [(False, 100)]))
        self.assertEqual(self.retime([(True, 11000), (False, 100)]), (False, [(True, 11000), (False, 100)]))
        self.assertFalse(self.retime([(True, 11000), (True, 12000), (False, 100)])[0])
        self.assertFalse(runner.judge([(True, 100), (False, 100)], 10000))
        self.assertFalse(runner.judge([], 10000))

    def test_run_judges_three_native_runs_by_each_tests_fastest_sum_and_by_startup(self):
        # The timings below assume four independent cases; pin the set so new ones keep them valid.
        independent = sorted(runner.INDEPENDENT_UI)[:4]
        windows = [UI + 'Window']
        history = [UI + 'History']
        fixtures = [UI + 'Fixture']
        sessions = [UI + 'Session']
        handoffs = [UI + 'Handoff']
        reviews = [UI + 'Review']
        ui = independent + windows + history + fixtures + sessions + handoffs + reviews
        ui.append('VaporBrowserUITests.HandoffLayoutTests/testA')
        view = 'VaporBrowserRemoteViewTests.RemoteViewInputModelTests/testA'
        by_cpu = lambda m1, m2: {'Apple M1 (Virtual)': m1, 'Apple M2 Pro (Virtual)': m2}
        budgets = {'budgets': {'swift_test_ms': {'max': 6000}, 'remote_view_test_ms': {'max': 90000},
                               'native_ui_test_sum_ms': {'max': 9500, 'maxByCpu': by_cpu(9500, 5000)},
                               'native_ui_startup_ms': {'max': 1000, 'maxByCpu': by_cpu(1000, 1000)}}}
        def scenario(ui_runs, model='Apple M1 (Virtual)', view_runs=((True, 30000),), environ=None, base=None):
            """ui_runs: (passes, wall ms, each case's seconds) per native run; core passes at once.
            The independent process holds four cases, so its sum is four times a case's time, and
            the first process one."""
            plan = [(True, 2000, 0.1), *ui_runs, *[(ok, ms, 0.1) for ok, ms in view_runs]]
            clock, calls = [], []
            for _, elapsed, _ in plan:
                clock += [0, elapsed * 1_000_000 - 999_999]
            def execute(shards, *args, **kwargs):
                passes, _, seconds = plan[len(calls)]
                calls.append((shards, kwargs.get('timeout')))
                return [(self.shard_log(shard, passes, seconds), 0 if passes else 1) for shard in shards]
            with tempfile.TemporaryDirectory() as directory, \
                    patch.object(runner, 'execute_shards', side_effect=execute), \
                    patch.object(runner, 'bundle_for', return_value=Path(directory)), \
                    patch.object(runner.subprocess, 'check_output', return_value='xctest'), \
                    patch.object(runner.time, 'monotonic_ns', side_effect=clock), \
                    patch.object(runner, 'cpu_model', return_value=model), \
                    patch.object(runner, 'INDEPENDENT_UI', set(independent)), \
                    patch.object(runner, 'HISTORY_UI', set(history)), \
                    patch.object(runner, 'FIXTURE_UI', set(fixtures)), \
                    patch.object(runner, 'WINDOW_UI', set(windows)), \
                    patch.object(runner, 'SESSION_UI', set(sessions)), \
                    patch.object(runner, 'HANDOFF_UI', set(handoffs)), \
                    patch.object(runner, 'PHONE_REVIEW_UI', set(reviews)), \
                    patch.object(runner, 'base_budgets', return_value=base or (None, None)), \
                    patch.dict(runner.os.environ, environ or {}, clear=True), \
                    patch('builtins.print') as printed:
                package = Path(directory)
                (package/'budgets.json').write_text(json.dumps(budgets))
                suites = (runner.LEDGER_CORE | runner.PRIVATE_CORE | runner.CATALOG_CORE |
                          runner.OPERATION_CORE | runner.HISTORY_CORE)
                capability = [f'{suite}/testFixture' for suite in suites]
                (package/'list.txt').write_text('\n'.join([CORE, *capability, runner.FAULT_SIMULATION,
                                                          runner.LEDGER_SIMULATION, runner.REPAIR_PROJECTION, *ui, view]))
                code = runner.run(package, package, package/'list.txt')
                self.printed = '\n'.join(str(c.args[0]) for c in printed.call_args_list if c.args)
                self.timeouts = [timeout for _, timeout in calls]
                return code, len(calls) - 1 - len(view_runs)
        fast = (True, 4200, 1.0)  # sum 4,000 ms, startup 200 ms
        # Three runs always, even when the first is under both limits.
        self.assertEqual(scenario([fast] * 3), (0, 3))
        self.assertIn("| `native_ui_test_sum_ms` (slowest process, each test's fastest) | 4000 ms | "
                      "whole runs 4200, 4200, 4200 | 9500 ms | PASS |", self.printed)
        self.assertIn('| `native_ui_startup_ms` (fastest of: whole run less its test sum) | 200 ms | | 1000 ms | PASS |',
                      self.printed)
        # The native hang timeout is 30 s, set explicitly; the other groups keep theirs.
        self.assertEqual(self.timeouts, [30, 30, 30, 30, 270])
        # Each test's fastest time across the runs is summed: 4 x 2.0 s.
        self.assertEqual(scenario([(True, 12000, 3.0), (True, 8500, 2.0), (True, 10500, 2.5)]), (0, 3))
        self.assertIn('| 8000 ms |', self.printed)
        # A sum over 9,500 ms fails, and only the sum row says FAIL.
        self.assertEqual(scenario([(True, 9800, 2.4)] * 3), (1, 3))
        self.assertIn('| 9600 ms | whole runs 9800, 9800, 9800 | 9500 ms | FAIL |', self.printed)
        self.assertIn('| 200 ms | | 1000 ms | PASS |', self.printed)
        # Startup over 1,000 ms in every run fails although the sum fits, and only its row says FAIL.
        self.assertEqual(scenario([(True, 5200, 1.0), (True, 5500, 1.0), (True, 5100, 1.0)]), (1, 3))
        self.assertIn('| 4000 ms | whole runs 5200, 5500, 5100 | 9500 ms | PASS |', self.printed)
        self.assertIn('| 1100 ms | | 1000 ms | FAIL |', self.printed)
        # Startup is the fastest of three: one quick run is enough.
        self.assertEqual(scenario([(True, 5200, 1.0), (True, 4900, 1.0), (True, 5100, 1.0)]), (0, 3))
        # A failed run fails at once, whatever the times, and nothing is shown as judged.
        self.assertEqual(scenario([fast, (False, 5000, 0.1)]), (1, 2))
        self.assertEqual(scenario([(False, 5000, 0.1)]), (1, 1))
        self.assertIn("| none | whole runs 5000 (failed) | 9500 ms | FAIL |", self.printed)
        # M2 Pro: 5,000 ms for the sum.
        self.assertEqual(scenario([(True, 5400, 1.3)] * 3, model='Apple M2 Pro (Virtual)'), (1, 3))
        self.assertEqual(scenario([(True, 4200, 1.0)] * 3, model='Apple M2 Pro (Virtual)'), (0, 3))
        self.assertNotIn('::warning', self.printed)
        # On a pull request an unknown model is judged against each budget's max, with a warning.
        self.assertEqual(scenario([fast] * 3, model='Apple M9 (Virtual)'), (0, 3))
        self.assertIn("::warning title=Unknown runner CPU::`native_ui_test_sum_ms` has no limit for CPU model "
                      "'Apple M9 (Virtual)'", self.printed)
        self.assertIn("::warning title=Unknown runner CPU::`native_ui_startup_ms` has no limit", self.printed)
        self.assertIn('Add "Apple M9 (Virtual)" to maxByCpu', self.printed)
        # On a push to main it fails, after running the tests.
        main = {'GITHUB_EVENT_NAME': 'push', 'GITHUB_REF': 'refs/heads/main'}
        self.assertEqual(scenario([fast] * 3, model='Apple M9 (Virtual)', environ=main), (1, 3))
        self.assertIn('::error title=Unknown runner CPU::', self.printed)
        self.assertEqual(scenario([fast] * 3, environ=main), (0, 3))
        # A changed limit names max and every model, base -> head; an unread base warns.
        old = {'native_ui_test_sum_ms': {'max': 9000, 'maxByCpu': by_cpu(9000, 5000)}}
        self.assertEqual(scenario([fast] * 3, base=(old, None)), (0, 3))
        self.assertIn('::notice title=Budget limit changed::`native_ui_test_sum_ms` limits: max 9000 -> 9500, '
                      'Apple M1 (Virtual) 9000 -> 9500, Apple M2 Pro (Virtual) 5000 -> 5000 ms', self.printed)
        self.assertEqual(scenario([fast] * 3, base=(None, 'CalledProcessError')), (0, 3))
        self.assertIn('::warning title=Budget limits::The base branch budgets.json was not read '
                      '(CalledProcessError), so limit changes are not shown.', self.printed)
        # The remote view group runs once, even over its limit.
        self.assertEqual(scenario([fast] * 3, view_runs=((True, 95000),)), (1, 3))

    def test_per_test_fastest_sum_takes_each_tests_minimum_and_the_slowest_process(self):
        shards = [['A.X/a', 'A.X/b'], ['A.Y/c']]
        runs = [[{'A.X/a': 1.0, 'A.X/b': 3.0}, {'A.Y/c': 5.0}],
                [{'A.X/a': 2.0, 'A.X/b': 1.5}, {'A.Y/c': 2.0}],
                [{'A.X/a': 0.5, 'A.X/b': 2.0}, {'A.Y/c': 4.0}]]
        self.assertEqual(runner.per_test_fastest_sum(shards, runs), 2000)  # max(0.5 + 1.5, 2.0)
        self.assertEqual(runner.per_test_fastest_sum(shards, runs[:1]), 5000)
        windows = [run + [{'A.Z/window': seconds}] for run, seconds in zip(runs, (4.0, 3.0, 6.0))]
        self.assertEqual(runner.per_test_fastest_sum(shards + [['A.Z/window']], windows), 3000)
        history = [run + [{'A.H/list': seconds}] for run, seconds in zip(windows, (5.5, 4.8, 5.0))]
        four = shards + [['A.Z/window'], ['A.H/list']]
        self.assertEqual(runner.per_test_fastest_sum(four, history), 4800)
        fixtures = [run + [{'A.F/page': seconds}] for run, seconds in zip(history, (9.9, 10.1, 9.7))]
        self.assertEqual(runner.per_test_fastest_sum(four + [['A.F/page']], fixtures), 9700)
        with self.assertRaises(ValueError):
            runner.per_test_fastest_sum(shards, [[{'A.X/a': 1.0}, {'A.Y/c': 1.0}]])
        with self.assertRaises(ValueError):
            runner.per_test_fastest_sum(shards, [])
        self.assertEqual(runner.durations("Test Case '-[A.X a]' passed (1.250 seconds).\n"
                                          "Test Case '-[A.X b]' failed (2.000 seconds).\n"), {'A.X/a': 1.25})

    @staticmethod
    def shard_log(shard, passes, seconds=0.1):
        state = 'passed' if passes else 'failed'
        lines = []
        for case in shard:
            cls, method = case.split('/')
            lines.append(f"Test Case '-[{cls} {method}]' started.\nTest Case '-[{cls} {method}]' {state} ({seconds:.3f} seconds).\n")
        return ''.join(lines) + f'Executed {len(shard)} tests, with {0 if passes else len(shard)} failures\n'

    def test_runner_cpu_names_the_model_and_image(self):
        line = runner.runner_cpu('Apple M1 (Virtual)', {'ImageOS': 'macos26', 'ImageVersion': '20261130.0538.1'})
        self.assertEqual(line, f'Runner CPU: Apple M1 (Virtual) ({runner.os.cpu_count()} logical CPUs), '
                               'image macos26 20261130.0538.1')
        self.assertNotIn('image', runner.runner_cpu('', {}))
        self.assertIn('unknown', runner.runner_cpu('', {}))

    def test_limits_are_keyed_on_the_cpu_model(self):
        spec = {'max': 10000, 'maxByCpu': {'Apple M1 (Virtual)': 10000, 'Apple M2 Pro (Virtual)': 5000}}
        self.assertEqual(runner.limit_for(spec, 'Apple M2 Pro (Virtual)'), (5000, True))
        self.assertEqual(runner.limit_for(spec, 'Apple M1 (Virtual)'), (10000, True))
        self.assertEqual(runner.limit_for(spec, ''), (10000, False))
        self.assertEqual(runner.limit_for({'max': 6000}, 'Apple M2 Pro (Virtual)'), (6000, True))
        # max is the ceiling: an unknown model gets it, not the largest table entry.
        self.assertEqual(runner.limit_for({'max': 8000, 'maxByCpu': {'A': 5000, 'B': 8000}}, 'C'), (8000, False))
        with self.assertRaises(ValueError):
            runner.limit_for({'max': 8000, 'maxByCpu': {'A': 9000}}, 'A')

    def test_a_changed_limit_is_named_from_base_to_head_with_max_and_every_model(self):
        head = {'native_ui_test_sum_ms': {'max': 9500, 'maxByCpu': {'A': 9500, 'B': 5000}},
                'native_ui_startup_ms': {'max': 1000, 'maxByCpu': {'A': 1000}}, 'swift_test_ms': {'max': 6000}}
        base = {'native_ui_test_sum_ms': {'max': 9000, 'maxByCpu': {'A': 9000, 'B': 5000}},
                'native_ui_test_ms': {'max': 10000}, 'swift_test_ms': {'max': 6000}}
        self.assertEqual(runner.limit_changes(head, base), [
            '`native_ui_test_sum_ms` limits: max 9000 -> 9500, A 9000 -> 9500, B 5000 -> 5000 ms',
            '`native_ui_startup_ms` limits: max none -> 1000, A none -> 1000 ms',
            '`native_ui_test_ms` limits: max 10000 -> none ms'])
        # A change to a model that is not the judged one, or to max alone, is still shown.
        self.assertEqual(runner.limit_changes({'m': {'max': 10, 'maxByCpu': {'A': 5}}},
                                              {'m': {'max': 10, 'maxByCpu': {'A': 6}}}), ['`m` limits: max 10 -> 10, A 6 -> 5 ms'])
        self.assertEqual(runner.limit_changes(head, head), [])
        self.assertEqual(runner.limit_changes(head, None), [])
        self.assertEqual(runner.base_budgets(Path('.'), {'GITHUB_EVENT_NAME': 'push'}), (None, None))
        with tempfile.TemporaryDirectory() as directory:
            problem = runner.base_budgets(Path(directory), {'GITHUB_EVENT_NAME': 'pull_request', 'GITHUB_BASE_REF': 'main'})
        self.assertIsNone(problem[0])
        self.assertTrue(problem[1])

    def test_remote_view_web_view_cases_need_the_workflow_switch(self):
        pure = 'VaporBrowserRemoteViewTests.RemoteViewInputModelTests/testA'
        codec = 'VaporBrowserRemoteViewTests.RemoteViewCodecTests/testSyntheticKeyAndDeltaFramesReachTheDecoder'
        web = 'VaporBrowserRemoteViewTests.RemoteViewInputTests/testB'
        measure = 'VaporBrowserRemoteViewTests.RemoteViewMeasurementTests/testC'
        child = 'VaporBrowserRemoteViewTests.RemoteViewSecureInputChild/testD'
        cases = [pure, codec, web, measure, child]
        ci = {'VAPOR_VIEW_HOST_TESTS': '1', 'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted'}
        self.assertEqual(runner.required_view_cases(cases, ci), [pure, codec, web])
        missing_one = [{k: v for k, v in ci.items() if k != key} for key in ci]
        for environ in ({}, {'CI': 'true'}, dict(ci, RUNNER_ENVIRONMENT='self-hosted'), *missing_one):
            self.assertEqual(runner.required_view_cases(cases, environ), [pure, codec], environ)
        with self.assertRaises(ValueError):
            runner.required_view_cases([measure, web], {})

    def test_webkit_peer_fixture_is_required_only_on_the_hosted_runner(self):
        case = runner.VIEW_PEER_CASE
        pure = 'VaporBrowserRemoteViewTests.RemoteViewCodecTests/testA'
        binding = [runner.VIEW + '.RemoteViewCodecTests/testWatch' + name for name in (
            'StatementsMatchRust', 'RefusesAChangedSelectionAndConsumesAnInterruptedOpening',
            'VerifiesBothFingerprintsBeforeReadingOneKeyframe', 'RejectsMissingConflictingAndSubstitutedFingerprints',
            'MediaTranscriptMatchesBothPackages')]
        binding.extend(runner.VIEW + '.ViewLabWatchTests/test' + name for name in (
            'FreshPulsesAndSignedPicturesCrossTheSameConnection', 'RefusalConsumesTheOfferAndFramesRequireTheFirstPulse'))
        binding.append(runner.VIEW + '.PhonePageTests/testWatchRequiresLocalApprovalAndStopsOnTheSameURLReplacement')
        required = [pure, case, *binding]
        hosted = {'VAPOR_VIEW_HOST_TESTS': '1', 'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted'}
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory).resolve() / 'view_lab'
            env = dict(hosted, VAPOR_VIEW_LAB_BRIDGE=str(binary))
            with self.assertRaises(ValueError):
                runner.view_bridge(required, hosted)
            binary.touch()
            with self.assertRaises(ValueError):
                runner.view_bridge(required, env)
            binary.chmod(0o700)
            with self.assertRaisesRegex(ValueError, 'VAPOR_VIEW_LAB_BINDING=1'):
                runner.view_bridge(required, env)
            bound = dict(env, VAPOR_VIEW_LAB_BINDING='1')
            watch = binary.with_name('watch_lab')
            for invalid in ('', str(binary), str(watch), 'watch_lab'):
                with self.assertRaisesRegex(ValueError, 'watch_lab'):
                    runner.view_bridge(required, dict(bound, VAPOR_WATCH_LAB_BRIDGE=invalid))
            watch.touch()
            with self.assertRaisesRegex(ValueError, 'watch_lab'):
                runner.view_bridge(required, dict(bound, VAPOR_WATCH_LAB_BRIDGE=str(watch)))
            watch.chmod(0o700)
            bound['VAPOR_WATCH_LAB_BRIDGE'] = str(watch)
            for absent in [case, *binding]:
                with self.assertRaises(ValueError, msg=absent):
                    runner.view_bridge([test for test in required if test != absent], bound)
            self.assertEqual(runner.view_bridge(runner.required_view_cases(required, bound), bound),
                             {'VAPOR_VIEW_LAB_BRIDGE': str(binary), 'VAPOR_VIEW_LAB_BINDING': '1',
                              'VAPOR_WATCH_LAB_BRIDGE': str(watch)})
            with self.assertRaises(ValueError):
                runner.view_bridge(required, dict(env, VAPOR_VIEW_LAB_BINDING='typo'))
            for missing in hosted:
                local = {k: v for k, v in env.items() if k != missing}
                self.assertEqual(runner.required_view_cases(required, local),
                                 [pure, *[test for test in binding if '.RemoteViewCodecTests/' in test]])
                self.assertEqual(runner.view_bridge(required, local), {})
                with self.assertRaises(ValueError, msg=missing):
                    runner.view_bridge(required, dict(local, VAPOR_VIEW_LAB_BINDING='1'))
                with self.assertRaises(ValueError, msg=missing):
                    runner.view_bridge(required, dict(local, VAPOR_WATCH_LAB_BRIDGE=str(watch)))

    def test_only_explicit_independent_cases_leave_original_native_process(self):
        original = 'VaporBrowserUITests.DesktopBrowserWindowTests/testFutureCase'
        unknown = 'VaporBrowserUITests.CookieSettingsTests/testFutureCase'
        independent = sorted(runner.INDEPENDENT_UI)
        windows = sorted(runner.WINDOW_UI)
        history = sorted(runner.HISTORY_UI)
        fixtures = sorted(runner.FIXTURE_UI)
        sessions = sorted(runner.SESSION_UI)
        handoffs = sorted(runner.HANDOFF_UI)
        reviews = sorted(runner.PHONE_REVIEW_UI)
        self.assertEqual(len(reviews), 9)
        self.assertIn('VaporBrowserUITests.WorkflowPromptTests/testWriteReviewWaitsForPresenceThenAsksOnWindowShownWithoutFocus', reviews)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testPhonePasskeyRoundTrip', reviews)
        self.assertEqual(len(handoffs), 19)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testReadOnlyWatchKeepsStopSharingVisibleAndRestoresHandoff', handoffs)
        self.assertIn('VaporBrowserUITests.HandoffSessionTests/testClosingLinkEntryLeavesTheHandoffActiveAndRestoresShortcuts', handoffs)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testOpenLinkLoadsAPastedSignInLinkInTheSameWindow', handoffs)
        self.assertNotIn('VaporBrowserUITests.HandoffLayoutTests/testVerificationPageAndHandoffControlsRemainUsable', handoffs)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testConditionalGetWithoutAnOfferSurfaceSettlesInsteadOfWaitingForever', handoffs)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testConditionalPasskeyRequiresSelectionAndApprovalAndStopsAtHandoffEnd', reviews)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testBackButtonAndClearNoticeStayWithinBoundsAtMinimumWidth', handoffs)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testPasskeyNoticeKeepsTheAgentInstructionVisible', handoffs)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testPasskeyOfferKeepsReturnAndPhoneSharingSeparate', handoffs)
        self.assertIn('VaporBrowserUITests.HandoffLayoutTests/testVeryLongInstructionTakesTheArrangementThatShowsItWhole', handoffs)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testConditionalGetFromHiddenTabWaitsForBothPhoneChoices', fixtures)
        self.assertEqual(len(independent), 15)
        self.assertIn('VaporBrowserUITests.HandoffSessionTests/testCompletionBeforeRegistrationIsCachedAndHideCannotRewriteDone', handoffs)
        self.assertEqual(len(windows), 4)
        self.assertIn('VaporBrowserUITests.BrowserWorkspaceTests/testChooseProfileIconFromSidebarWithoutOpeningTheProfile', windows)
        self.assertIn('VaporBrowserUITests.HandoffSessionTests/testHistoryControlsFollowLocalHandoffAndSheetLifetime', independent)
        self.assertIn('VaporBrowserUITests.HandoffSessionTests/testReturnResolvesEveryWaiterAndKeepsTheActualWindow', handoffs)
        self.assertEqual(len(history), 3)
        self.assertEqual(len(sessions), 4)
        self.assertIn('VaporBrowserUITests.WorkflowPromptTests/testChooseHowVaporUsesOneTab', handoffs)
        self.assertIn('VaporBrowserUITests.WorkflowPromptTests/testChooseWhereToWatchBeforeReviewingTheTab', history)
        self.assertIn('VaporBrowserUITests.WorkflowPromptTests/testChooseHowAPairedPhoneUsesOneTab', sessions)
        self.assertEqual(len(fixtures), 5)
        self.assertIn('VaporBrowserUITests.ProviderWriteReadbackTests/testWriteReadbackRejectsAmbiguousSignals', fixtures)
        self.assertIn('VaporBrowserUITests.SocialCapabilityDOMTests/testRedditStopsWhenTheViewerOrTargetChangesAfterConfirmation', fixtures)
        self.assertIn('VaporBrowserUITests.WebFilePickerTests/testUnfocusableParentAndConcurrentRequestsAreDeclined', fixtures)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testSearchContinuationSeesAnArrivalDuringRanking', sessions)
        self.assertIn('VaporBrowserUITests.CookieSettingsTests/testContinuousCookieRowsAndRestoration', reviews)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testCancellingPhonePasskeyClosesSheetAndCancelsWorker', reviews)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testChooserOffersEachPasskeyAndReturnsTheCallersIndex', history)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testEmbeddedApprovalNamesBothSitesBeforeOfferingAPhoneCodeOrLocalSignIn', windows)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testDelegatedSignInUsesOnlyTheAuthorizedFrameAndBindsBothOrigins', reviews)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testOpenSheetClosesWhenThePageGoesAwayAndCancelPausesSaves', reviews)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testPageCreatesThenSignsInWithAVerifiablePasskey', reviews)
        groups = ['INDEPENDENT_UI', 'WINDOW_UI', 'HISTORY_UI', 'FIXTURE_UI', 'SESSION_UI', 'HANDOFF_UI', 'PHONE_REVIEW_UI']
        assigned = independent + windows + history + fixtures + sessions + handoffs + reviews
        for index, name in enumerate(groups):
            for other in groups[:index]:
                shared = min(getattr(runner, other))
                with patch.object(runner, name, getattr(runner, name) | {shared}):
                    with self.assertRaisesRegex(ValueError, 'Overlapping'):
                        runner.partition(runner.UI, [original] + assigned)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testAddressNavigationAndRecovery', windows)
        self.assertEqual(sum('.DesktopBrowserWindowTests/' in case for case in windows), 1)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testSessionsRequestsAndOmnibar', sessions)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testContinuousHistoryAndReturnToPlace', history)
        self.assertIn('VaporBrowserUITests.PublicSocialPageTests/testBundledScriptsProjectSimulatedPublicPagesAndStopAtDialogs', windows)
        self.assertEqual(sum('.SocialCapabilityDOMTests/' in case for case in independent), 6)
        self.assertNotIn('VaporBrowserUITests.PasskeyBridgeTests/testCancellingPhonePasskeyClosesSheetAndCancelsWorker', independent)
        self.assertEqual(sum('.SocialCapabilityDOMTests/testSubstack' in case for case in independent), 4)
        self.assertNotIn('VaporBrowserUITests.SocialCapabilityDOMTests/testRedditStopsWhenTheViewerOrTargetChangesAfterConfirmation', independent)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testCompactSuggestionsKeepTheKeyboardSelectionVisible', handoffs)
        self.assertIn('VaporBrowserUITests.DesktopBrowserWindowTests/testHistorySuggestionsArriveBeforeTheModelAndKeepTheSelection', handoffs)
        self.assertIn('VaporBrowserUITests.PasskeyBridgeTests/testRelatedOriginPhoneSignInAndDelegatedFrameRecovery', reviews)
        self.assertIn('VaporBrowserUITests.WorkflowDocumentTests/testWebKitDemonstrationCompilesAndReplaysInTheSameDocument', sessions)
        self.assertEqual(sum('.PageConditionTests/' in case for case in independent), 5)
        with self.assertRaisesRegex(ValueError, 'INDEPENDENT_UI'):
            runner.partition(runner.UI, assigned + [original, 'VaporBrowserUITests.PageConditionTests/testNewPage'])
        self.assertIn('VaporBrowserUITests.PageConditionTests/testScopedSnapshotResolvesLabelsOncePerDocumentAndClearsOldRefs', independent)
        self.assertFalse(any('.PageConditionTests/' in case for case in windows))
        self.assertIn('VaporBrowserUITests.WebFilePickerTests/testCancelThenAttachAndRevokeOnNavigation', fixtures)
        self.assertIn('VaporBrowserUITests.WebFilePickerTests/testUnfocusableParentAndConcurrentRequestsAreDeclined', fixtures)
        self.assertNotIn('VaporBrowserUITests.BrowserElementPickerTests/testSelectionNeedsNativeApprovalAndStaysInOneRequest',
                         independent)
        cases = [independent[0], original, unknown, *windows, *history, *fixtures, *sessions, *handoffs, *reviews, *independent[1:]]
        shards = runner.partition(runner.UI, cases)
        self.assertEqual(shards, [[original, unknown], independent, windows, history, fixtures, sessions, handoffs, reviews])
        results = [(self.shard_log(shard, True), 0) for shard in shards]
        self.assertTrue(runner.verified_shards(cases, shards, results))
        self.assertFalse(runner.verified_shards(cases, shards, results[:-1]))
        for index, (output, _) in enumerate(results):
            failed = results.copy()
            failed[index] = (output, 1)
            self.assertFalse(runner.verified_shards(cases, shards, failed))
        with self.assertRaisesRegex(ValueError, 'Missing original native'):
            runner.partition(runner.UI, assigned)
        for required in assigned:
            with self.subTest(missing=required), self.assertRaisesRegex(ValueError, 'Missing independent native'):
                runner.partition(runner.UI, [case for case in cases if case != required])

    def test_large_thread_projection_does_not_compete_with_bulk_fixture_grading(self):
        # All four cases start QuickJS workers. The grader also fans out across cores.
        grade = 'VaporBrowserCoreTests.BuiltInCapabilitiesTests/testEveryStarterPackagePassesOfflineFixtureGrading'
        thread = 'VaporBrowserCoreTests.RedditCapabilityTests/testLargeThreadsStopAtACompleteCommentWithinTheOutputLimit'
        groups = (runner.LEDGER_CORE | runner.PRIVATE_CORE | runner.CATALOG_CORE |
                  runner.OPERATION_CORE | runner.HISTORY_CORE)
        hidden = 'VaporBrowserCoreTests.ProviderFixtureCoverageTests/testConflictingPageIdentityAndHiddenContentCannotReturnRows'
        repair = 'VaporBrowserCoreTests.CapabilityRepairTests/testRepairChangesTheProjectionAndKeepsTheBundledRequest'
        cases = [CORE, runner.FAULT_SIMULATION, runner.LEDGER_SIMULATION, grade, thread, hidden, repair,
                 *[f'{s}/testOther' for s in sorted(groups)]]
        shards = runner.partition('VaporBrowserCoreTests', cases)
        self.assertEqual(sum({grade, thread, hidden, repair}.issubset(shard) for shard in shards), 1)

    def test_isolated_capability_fixtures_run_once_beside_the_rest_of_core(self):
        catalog = [f'VaporBrowserCoreTests.{suite}/testCatalog' for suite in (
            'BuiltInCapabilitiesTests', 'ProviderFixtureCoverageTests',
            'RedditCapabilityTests', 'McpDispatcherTests', 'EngramBatchWorkerTests',
        )]
        catalog.append('VaporBrowserCoreTests.CapabilityRepairTests/testRepairChangesTheProjectionAndKeepsTheBundledRequest')
        suites = ['SiteCapabilityTests']
        capability = [f'VaporBrowserCoreTests.{suite}/testReadsOnlyItsPrivateFixture' for suite in suites]
        other = 'VaporBrowserCoreTests.SiteCapabilityTestsExtra/testFutureCase'
        setup = ['VaporBrowserCoreTests.AgentSetupTests/testPrivateHome',
                 'VaporBrowserCoreTests.CapabilityRepairTests/testPrivatePackage']
        operations = [f'VaporBrowserCoreTests.{suite}/testDatabase' for suite in (
            'OperationAdmissionTests', 'SocialWriteUncertaintyTests', 'CapabilityHealthTests', 'HTTPBodyReaderTests',
        )]
        history = [f'VaporBrowserCoreTests.{suite}/testPrivateHistory' for suite in (
            'BrowserHistoryTests', 'LinkedInWriteUncertaintyTests', 'PublicSocialCapabilityTests', 'SubstackCapabilityTests',
        )]
        simulation = 'VaporBrowserCoreTests.SimulationTests/testDeterministicSimulation100SeedsBy150Steps'
        fault = 'VaporBrowserCoreTests.SiteCapabilityTests/testDeterministicFaultSimulationPreservesAllCapabilityInvariants'
        ledger = 'VaporBrowserCoreTests.EngramLedgerTests/testOneHundredDeterministicWriteHistories'
        trace = 'VaporBrowserCoreTests.SimulationTests/testSimulationDeterminismAndTraceExport'
        assigned = [*capability, fault, *setup, simulation, *catalog, *operations, *history, ledger]
        cases = [CORE, *assigned, trace, other]
        shards = runner.partition('VaporBrowserCoreTests', cases)
        self.assertEqual(shards, [[CORE, trace, other], [fault], setup, catalog, operations,
                                  [*capability, *history], [ledger, simulation]])
        self.assertCountEqual(cases, sum(shards, []))
        results = [(self.shard_log(shard, True), 0) for shard in shards]
        self.assertTrue(runner.verified_shards(cases, shards, results))
        self.assertFalse(runner.verified_shards(cases, shards, results[:-1]))
        for index, (output, _) in enumerate(results):
            failed = results.copy()
            failed[index] = (output, 1)
            self.assertFalse(runner.verified_shards(cases, shards, failed), index)
            failed[index] = (self.shard_log(shards[index][1:], True), 0)
            self.assertFalse(runner.verified_shards(cases, shards, failed), index)
        for mandatory in assigned:
            with self.assertRaises(ValueError, msg=mandatory):
                runner.partition('VaporBrowserCoreTests', [case for case in cases if case != mandatory])
        groups = ['LEDGER_CORE', 'PRIVATE_CORE', 'CATALOG_CORE', 'OPERATION_CORE', 'HISTORY_CORE']
        for index, name in enumerate(groups):
            for other in groups[:index]:
                with patch.object(runner, name, getattr(runner, name) | getattr(runner, other)):
                    with self.assertRaisesRegex(ValueError, 'Overlapping'):
                        runner.partition('VaporBrowserCoreTests', cases)
        for missing in (assigned, [CORE], [CORE, *capability, simulation], [CORE, *capability, *setup, *catalog]):
            with self.assertRaises(ValueError):
                runner.partition('VaporBrowserCoreTests', missing)
        self.assertEqual(runner.partition('VaporBrowserRemoteViewTests', [VIEW]), [[VIEW]])

    def test_timing_summary_reports_incomplete_case_without_printing_its_output(self):
        output = self.shard_log([UI], True, 0.273) + "Test Case '-[A.X pending]' started.\nPrivate message\n"
        self.assertEqual(runner.timing_summary(output), {
            "completed": 1, "unfinished": ["A.X/pending"], "reportedTestSumMs": 273,
            "slowestMs": [(UI, 273)]
        })

    def test_each_shard_and_combined_identities_must_match(self):
        expected, shards = [CORE, UI], [[CORE], [UI]]
        first, second = (log(CORE), 0), (log(UI), 0)
        self.assertTrue(runner.verified_shards(expected, shards, [first, second]))
        # Swapped outputs can look complete when concatenated. A mistaken partition can
        # also pass both subprocesses while skipping or duplicating a discovered case.
        self.assertFalse(runner.verified_shards(expected, shards, [second, first]))
        self.assertFalse(runner.verified_shards(expected, [[CORE], [CORE]], [first, first]))
        self.assertFalse(runner.verified_shards(expected, [[CORE]], [first]))
        for results in ([first], [first, (log(UI), 2)], [first, (log(UI, 'failed'), 0)],
                        [first, (log(UI, 'skipped'), 0)], [first, (log(UI) + log(UI), 0)],
                        [first, (log(UI) + "Test Case 'unsupported(parameter:)' passed.\n", 0)]):
            self.assertFalse(runner.verified_shards(expected, shards, results))

    def test_independent_processes_are_dispatched_concurrently(self):
        rendezvous = threading.Barrier(4, timeout=3)
        def run(argv, **kwargs):
            rendezvous.wait()
            self.assertEqual(argv[:2], ['xctest', '-XCTest'])
            return subprocess.CompletedProcess(argv, 0, log(argv[2]))
        with patch.object(runner.subprocess, 'run', side_effect=run):
            cases = [UI, UI + 'Picker', UI + 'Window', UI + 'History']
            shards = [[case] for case in cases]
            results = runner.execute_shards(shards, 'xctest', 'bundle', {}, timeout=30)
        self.assertTrue(runner.verified_shards(cases, shards, results))

    def test_timeout_or_launch_error_fails_even_after_complete_output(self):
        for error in (subprocess.TimeoutExpired(['xctest'], 30, output=log(CORE).encode()),
                      OSError('launch failed')):
            with patch.object(runner.subprocess, 'run', side_effect=error):
                results = runner.execute_shards([[CORE]], 'xctest', 'bundle', {}, timeout=30)
            self.assertFalse(runner.verified_shards([CORE], [[CORE]], results))

    def test_active_products_support_both_swift_engines(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            binary = active/'VaporBrowserCoreTests.xctest/Contents/MacOS/VaporBrowserCoreTests'
            binary.parent.mkdir(parents=True)
            binary.touch()
            self.assertEqual(runner.bundle_for(active, 'VaporBrowserCoreTests', package), binary.parents[2].resolve())
            shared = active/'PackageTests.xctest/Contents/MacOS/PackageTests'
            shared.parent.mkdir(parents=True)
            shared.touch()
            plan = active/'description.json'
            metadata = {'builtTestProducts': [{'packagePath': str(package), 'binaryPath': str(shared), 'productName': 'PackageTests'}]}
            plan.write_text(json.dumps(metadata))
            self.assertEqual(runner.bundle_for(active, 'VaporBrowserUITests', package), shared.parents[2].resolve())
            metadata['builtTestProducts'][0]['packagePath'] = str(package/'foreign')
            plan.write_text(json.dumps(metadata))
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserCoreTests', package)

    def test_stale_and_escaping_products_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            active.mkdir()
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserUITests', package)
            outside = package/'stale/Tests.xctest/Contents/MacOS/Tests'
            outside.parent.mkdir(parents=True)
            outside.touch()
            (active/'description.json').write_text(json.dumps({'builtTestProducts': [
                {'packagePath': str(package), 'binaryPath': str(outside), 'productName': 'Tests'}]}))
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserCoreTests', package)

    def test_swift_build_binary_symlink_cannot_escape_active_products(self):
        with tempfile.TemporaryDirectory() as directory:
            package = Path(directory)
            active = package/'active'
            binary = active/'VaporBrowserUITests.xctest/Contents/MacOS/VaporBrowserUITests'
            binary.parent.mkdir(parents=True)
            outside = package/'unrelated-binary'
            outside.touch()
            binary.symlink_to(outside)
            with self.assertRaises(ValueError): runner.bundle_for(active, 'VaporBrowserUITests', package)

if __name__ == '__main__': unittest.main()
