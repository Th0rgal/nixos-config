"""Replay synthetic discharge traces without touching the live system."""
from pathlib import Path
import runpy
import unittest

decide = runpy.run_path(str(Path(__file__).with_name("m2air-adaptive.py")))["decide"]


def trace(charge=70):
    return [[t, 30, 0, charge, 10, 4, 3, "balanced", "Discharging"] for t in (30, 60, 90, 120)]


class Policy(unittest.TestCase):
    def test_idle_only(self):
        self.assertEqual(decide(trace(), 120, "balanced"), "power-saver")
        self.assertEqual(decide(trace(37), 120, "balanced"), "endurance")
        self.assertIsNone(decide(trace(25), 120, "balanced"))

    def test_gauge_noise_and_ownership(self):
        for pct, expected in ((41, "endurance"), (43, "endurance"), (44, "power-saver")):
            rows = trace(pct)
            for row in rows:
                row[7] = "endurance"
            self.assertEqual(decide(rows, 120, "endurance"), expected)
        rows[-1][7] = "performance"
        rows[-1][4] = None
        self.assertIsNone(decide(rows, 120, "endurance"))

    def test_cancelling_intervals(self):
        rows = trace()
        rows[1][0] += 12
        self.assertEqual(decide(rows, 120, "balanced"), "balanced")

    def test_preserve_work(self):
        for metric in (4, 5, 6):
            rows = trace()
            rows[-1][7] = "power-saver"
            rows[-1][metric] = 50
            self.assertEqual(decide(rows, 120, "power-saver"), "balanced")

    def test_missing_and_stale(self):
        self.assertIsNone(decide([], 120, "balanced"))
        self.assertIsNone(decide(trace(), 200, "balanced"))
        self.assertIsNone(decide(trace(), 120, "performance"))
        rows = trace()
        rows.pop(1)
        self.assertEqual(decide(rows, 120, "balanced"), "balanced")
        rows[-1][2] = 1
        self.assertIsNone(decide(rows, 120, "balanced"))


if __name__ == "__main__":
    unittest.main()
