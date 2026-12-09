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

    def test_remote_view_web_view_cases_need_the_workflow_switch(self):
        pure = 'VaporBrowserRemoteViewTests.RemoteViewInputModelTests/testA'
        web = 'VaporBrowserRemoteViewTests.RemoteViewInputTests/testB'
        measure = 'VaporBrowserRemoteViewTests.RemoteViewMeasurementTests/testC'
        child = 'VaporBrowserRemoteViewTests.RemoteViewSecureInputChild/testD'
        cases = [pure, web, measure, child]
        ci = {'VAPOR_VIEW_HOST_TESTS': '1', 'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted'}
        self.assertEqual(runner.required_view_cases(cases, ci), [pure, web])
        missing_one = [{k: v for k, v in ci.items() if k != key} for key in ci]
        for environ in ({}, {'CI': 'true'}, dict(ci, RUNNER_ENVIRONMENT='self-hosted'), *missing_one):
            self.assertEqual(runner.required_view_cases(cases, environ), [pure], environ)
        with self.assertRaises(ValueError):
            runner.required_view_cases([measure, web], {})

    def test_only_explicit_independent_cases_leave_original_native_process(self):
        original = 'VaporBrowserUITests.DesktopBrowserWindowTests/testAddressNavigationAndRecovery'
        unknown = 'VaporBrowserUITests.CookieSettingsTests/testFutureCase'
        independent = sorted(runner.INDEPENDENT_UI)
        self.assertEqual(len(independent), 4)
        cases = [independent[0], original, unknown, *independent[1:]]
        self.assertEqual(runner.partition(runner.UI, cases), [[original, unknown], independent])
        self.assertEqual(runner.partition('VaporBrowserCoreTests', [CORE]), [[CORE]])
        for incomplete in (cases[1:], independent):
            with self.assertRaises(ValueError):
                runner.partition(runner.UI, incomplete)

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
        rendezvous = threading.Barrier(2, timeout=2)
        def run(argv, **kwargs):
            rendezvous.wait()
            self.assertEqual(argv[:2], ['xctest', '-XCTest'])
            return subprocess.CompletedProcess(argv, 0, log(argv[2]))
        with patch.object(runner.subprocess, 'run', side_effect=run):
            results = runner.execute_shards([[CORE], [UI]], 'xctest', 'bundle', {}, timeout=30)
        self.assertTrue(runner.verified_shards([CORE, UI], [[CORE], [UI]], results))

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
