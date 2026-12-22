import unittest

import numpy as np

from bandwidth import report
from check_bounce import check, color_failures, flash_peak, settling


RAY = "AY_RAY_STATS frame=0 mode=hybrid size=20x10 overflow=0 overflow2=0 conserved=1 "


class Diagnostics(unittest.TestCase):
    def test_traffic(self):
        lines = [
            "AY_DYN_STATS frame=31 upload_bytes=640 upload_calls=2",
            RAY + "kind=diffuse queued=2 queued2=1",
            RAY + "kind=glossy queued=1 queued2=0",
            "AY_RC_STATS_RAYS frame=0 mode=hybrid scheduled=3",
            RAY + "kind=diffuse queued=0 queued2=0",
        ]
        data = report(lines, 30)
        first, second = data["gpu_samples"]
        self.assertEqual(first["bytes"], 7200 + 3 * 96 + 56 + 3 * 2080)
        self.assertEqual(second["bytes"], 7200)
        self.assertEqual(len(data["groups"]), 2)
        self.assertEqual(data["upload_intervals"][0]["bytes"], 640)
        self.assertEqual(data["groups"]["hybrid 20x10 temporal diffuse"]["median_GB_s"], 7200 * 30 / 1e9)

    def test_bad_counters(self):
        for lines in ([], [RAY + "kind=glossy"], [RAY + "kind=diffuse overflow=1"]):
            with self.assertRaises(ValueError):
                report(lines, 60)

    def test_bounce_regressions(self):
        old = dict(wall_red=1.08, emission_red=3.12, motion_jump=0.82, wall4_lit=3.1, motion_drift=3.17)
        self.assertFalse(check(old, old))
        self.assertEqual(check(old, old, True), ["emission_red"])
        self.assertEqual(check(old, dict(old, wall_red=1.72, emission_red=4.26), True), ["wall_red"])
        self.assertEqual(check(old, dict(old, motion_jump=2, wall4_lit=2)), ["motion_jump", "wall4_lit"])
        self.assertEqual(check(old, dict(old, motion_drift=3.86)), ["motion_drift"])

    def test_single_pixel_flash(self):
        ramp = np.arange(28, dtype=np.uint8).reshape((28, 1, 1, 1)) + 80
        self.assertEqual(flash_peak(ramp), 0)
        for offset in (-20, 20):
            burst = np.tile(ramp, (1, 12, 12, 3))
            burst[13, 7, 4, 2] = 93 + offset
            self.assertEqual(flash_peak(burst), 19)

    def test_stop_window(self):
        curve = np.zeros((420, 9, 16, 3), dtype=np.float32)
        curve[300:] = 10
        reference = settling(curve)
        self.assertEqual(max(reference.values()), 0)
        curve[302, 1, 4, 0] += 1
        self.assertCountEqual(check(reference, settling(curve)), ["stop_jump", "stopped_pulse"])
        curve[100, 1, 4, 0] += 1
        self.assertIn("travel_pulse", check(reference, settling(curve)))

    def test_two_emitters(self):
        r, g, b, dark = [1, 0, 0], [0, 1, 0], [0, 0, 1], [0, 0, 0]
        control = dict(red=[r, dark], green=[g, dark], blue=[b, dark], scaled=[r, dark],
                       ab=[r, b], right=[dark, b], right_after=[dark, b], empty_after=[dark, dark],
                       split=[r, b], swapped=[b, r], same=[r, r], reversed=[r, b])
        self.assertFalse(color_failures(control))
        for key, value in (("split", [dark, dark]), ("swapped", [r, b]), ("same", [r, dark]),
                           ("reversed", [b, r]), ("ab", [dark, b]), ("right_after", [r, b]),
                           ("empty_after", [dark, b]), ("blue", [r, b])):
            with self.subTest(key=key):
                self.assertTrue(color_failures(dict(control, **{key: value})))


if __name__ == "__main__":
    unittest.main()
