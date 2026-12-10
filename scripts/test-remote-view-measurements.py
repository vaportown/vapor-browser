# Copyright 2026 XTE Industries LLC
# SPDX-License-Identifier: FSL-1.1-MIT

"""Regression tests for remote-view-measurements.py: how runs combine and which budgets fail."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('measure', Path(__file__).with_name('remote-view-measurements.py'))
measure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(measure)

BUDGETS = {'view_snapshot_ms_p50': {'max': 25}, 'view_sustained_fps_min': {'min': 12}, 'view_snapshot_cpu_pct': {'max': 70}}


def run(p50, fps1x, phone, cpu2x, frames2x, cpu1x=40, frames1x=75, fps2x=20, p95=30, blur=10):
    return {'snapshot_ms': {'probe_tab_2x_hidden': {'total_p50': p50, 'total_p95': p95}},
            'input_to_marker_ms': {'hidden': {'text_p95': 40, 'pointer_p95': 40}},
            'secure_input': {'off_after_blur_ms': blur, 'off_after_close_ms': 0},
            'host_paced': {'unprompted_changes': {'detection_ms_max': 100}},
            'sustained': {'tab_2x': {'fps': fps2x}, 'tab_1x': {'fps': fps1x}, 'phone_2x': {'fps': phone},
                          'cpu_at_15fps_tab_2x': {'frames': frames2x, 'target_frames': 75, 'total_pct': cpu2x},
                          'cpu_at_15fps_tab_1x': {'frames': frames1x, 'target_frames': 75, 'total_pct': cpu1x}}}


class MeasurementTests(unittest.TestCase):
    def test_capabilities_take_the_best_run_and_promises_the_worst(self):
        figures, _, failures = measure.combine([run(41, 10, 40, 60, 75), run(14, 20, 48, 50, 74)], BUDGETS)
        self.assertEqual(figures['snapshot probe_tab_2x_hidden p50 ms (best)'], 14)
        self.assertEqual(figures['snapshot probe_tab_2x_hidden p95 ms (worst)'], 30)
        self.assertEqual(figures['sustained tab_1x fps (best)'], 20)
        self.assertEqual(figures['cpu at 15 fps, percent of one core (worst run that kept the pace)'], 60)
        self.assertEqual(failures, [])

    def test_cpu_counts_only_runs_that_kept_the_pace(self):
        # The 2x runs delivered 1 and 9 frames of 75: the 1x figure is used.
        figures, _, failures = measure.combine([run(14, 20, 48, 16.6, 1), run(14, 20, 48, 30, 9)], BUDGETS)
        self.assertEqual(figures['cpu at 15 fps: row and runs that kept the pace'], 'cpu_at_15fps_tab_1x in 2 of 2')
        self.assertEqual(failures, [])
        _, _, failures = measure.combine([run(14, 20, 48, 16.6, 1, 10, 3)], BUDGETS)
        self.assertTrue(any('no run delivered' in failure for failure in failures))

    def test_each_budget_fails(self):
        for bad in (run(26, 20, 48, 50, 75), run(14, 11, 48, 50, 75), run(14, 20, 11, 50, 75), run(14, 20, 48, 71, 75)):
            _, _, failures = measure.combine([bad], BUDGETS)
            self.assertTrue(failures, bad)
        _, _, failures = measure.combine([], BUDGETS)
        self.assertTrue(failures)


class TargetTests(unittest.TestCase):
    def test_missed_targets_are_listed_not_failed(self):
        figures, _, failures = measure.combine([run(14, 20, 48, 50, 75, fps2x=9, p95=698, blur=905)], BUDGETS)
        missed = figures['targets missed on this runner']
        self.assertTrue(any('12 frames' in item and '9' in item for item in missed), missed)
        self.assertTrue(any('698' in item for item in missed), missed)
        self.assertFalse(any('905' in item for item in missed), missed)
        self.assertEqual(failures, [])
        text = measure.summary(figures, {}, failures, [], [0])
        self.assertIn('Targets missed on this runner', text)
        self.assertIn('698', text)

    def test_a_measurement_not_taken_fails(self):
        incomplete = run(14, 20, 48, 50, 75)
        del incomplete['secure_input']
        _, _, failures = measure.combine([incomplete], BUDGETS)
        self.assertTrue(any('not taken' in failure and 'secure input' in failure for failure in failures), failures)

    def test_the_script_runs_only_on_hosted_runners_with_the_switch(self):
        full = {'VAPOR_VIEW_HOST_TESTS': '1', 'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted'}
        self.assertTrue(measure.host_allows(full))
        for key in full:
            self.assertFalse(measure.host_allows({k: v for k, v in full.items() if k != key}), key)
        self.assertFalse(measure.host_allows(dict(full, RUNNER_ENVIRONMENT='self-hosted')))
        self.assertEqual(measure.main('.', '.', '.'), 2) if not measure.host_allows(__import__('os').environ) else None


if __name__ == '__main__':
    unittest.main()
