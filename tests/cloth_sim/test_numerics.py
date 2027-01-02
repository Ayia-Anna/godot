"""Negative controls for the trajectory comparator. No editor or templates required."""

import json
import unittest

from run_numerics import BASELINE, compare


class TrajectoryChecks(unittest.TestCase):
    def setUp(self):
        header, *rows = [json.loads(line) for line in BASELINE.read_text(encoding="utf-8").splitlines()]
        self.channels = header["channels"]
        self.expected = rows
        self.actual = [row.copy() for row in rows]

    def check(self):
        return compare(self.channels, self.expected, self.actual)

    def test_small_noise(self):
        for row in self.actual:
            row[3] += 10
        _, failures = self.check()
        self.assertFalse(failures)

    def test_peak_only(self):
        self.actual[11][3] += 2500
        stats, failures = self.check()
        self.assertEqual(len(failures), 1)
        self.assertEqual(stats[30]["rest_tip"]["worst_frame"], 11)
        self.assertAlmostEqual(stats[30]["rest_tip"]["peak_mm"], 2.5)

    def test_sustained_drift_in_one_channel_at_one_rate(self):
        for row in self.actual:
            if row[0] == 120:
                row[-1] -= 600
        stats, failures = self.check()
        self.assertEqual(len(failures), 1)
        self.assertAlmostEqual(stats[120]["cape_right"]["rms_mm"], 0.6)

    def test_incomplete(self):
        self.actual.pop()
        with self.assertRaises(ValueError):
            self.check()

    def test_bad_clock(self):
        self.actual[-1][2] += 1
        with self.assertRaises(ValueError):
            self.check()

    def test_bad_position(self):
        self.actual[0][3] = float("nan")
        with self.assertRaises(ValueError):
            self.check()


if __name__ == "__main__":
    unittest.main()
