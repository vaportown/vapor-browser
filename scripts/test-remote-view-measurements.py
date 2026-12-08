"""Regression tests for remote-view-measurements.py: how runs combine and which budgets fail."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('measure', Path(__file__).with_name('remote-view-measurements.py'))
measure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(measure)

BUDGETS = {'view_snapshot_ms_p50': {'max': 25}, 'view_sustained_fps_min': {'min': 12}, 'view_snapshot_cpu_pct': {'max': 70}}


def run(p50, fps1x, phone, cpu2x, frames2x, cpu1x=40, frames1x=75):
    return {'snapshot_ms': {'probe_tab_2x_hidden': {'total_p50': p50, 'total_p95': p50 * 2}},
            'sustained': {'tab_1x': {'fps': fps1x}, 'phone_2x': {'fps': phone},
                          'cpu_at_15fps_tab_2x': {'frames': frames2x, 'target_frames': 75, 'total_pct': cpu2x},
                          'cpu_at_15fps_tab_1x': {'frames': frames1x, 'target_frames': 75, 'total_pct': cpu1x}}}


class MeasurementTests(unittest.TestCase):
    def test_capabilities_take_the_best_run_and_promises_the_worst(self):
        figures, _, failures = measure.combine([run(41, 10, 40, 60, 75), run(14, 20, 48, 50, 74)], BUDGETS)
        self.assertEqual(figures['snapshot probe_tab_2x_hidden p50 ms (best)'], 14)
        self.assertEqual(figures['snapshot probe_tab_2x_hidden p95 ms (worst)'], 82)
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


if __name__ == '__main__':
    unittest.main()
