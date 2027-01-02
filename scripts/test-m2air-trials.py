"""Synthetic trials only. No display, profile or telemetry writes."""
from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import runpy
import sqlite3
import unittest
from unittest.mock import Mock, patch

trial = runpy.run_path(str(Path(__file__).with_name("m2air-trials.py")))


def trace(start=0, watts=5, pct=10):
    details = dict(status="Discharging", dpms=1, keyboard_raw=0, usb_sources=0,
                   usb_sinks=0, usb_devices=0, remarkable=0, usb_ports=[],
                   boost=0, e_max_khz=2400000, p_max_khz=3200000)
    return [dict(ts=t, dt=10, ac=0, profile="balanced", brightness=pct, watts=watts,
                 heat_w=1.5, gpu_w=.2, temp=24, e_pct=8, p_pct=2, generation="a",
                 kernel="7.3", boot="x", displays=1, details=json.dumps(details))
            for t in range(start, start + 61, 10)]


class Trials(unittest.TestCase):
    def test_controlled_window(self):
        rows = trace()
        rows[-1]["watts"] += 12
        summary = trial["summarize"](rows, 0, 60)
        self.assertAlmostEqual(summary["watts"], 6)
        self.assertAlmostEqual(summary["sampled_wh"], .1)

    def test_invalid_windows(self):
        for key, value in (("generation", "b"), ("boot", "y"), ("displays", 2),
                           ("brightness", 0), ("gpu_w", None), ("watts", 0),
                           ("dt", 0), ("ts", 33), ("profile", "unknown")):
            rows = trace()
            rows[2][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                trial["summarize"](rows, 0, 60)
        for key, value in (("dpms", 0), ("status", "Charging"), ("usb_sources", 1),
                           ("usb_ports", None), ("remarkable", 1), ("keyboard_raw", 8)):
            rows = trace()
            rows[2]["details"] = json.dumps({**json.loads(rows[2]["details"]), key: value})
            with self.subTest(key=key), self.assertRaises(ValueError):
                trial["summarize"](rows, 0, 60)

    def test_paired_curve(self):
        rounds = [{p: trial["summarize"](trace(watts=i + 3 + p / 20, pct=p), 0, 60)
                   for p in trial["LEVELS"]} for i in range(3)]
        data = trial["curve"](rounds)["watts_vs_10_pct"]
        self.assertEqual(data[100]["ci95"], [4.5, 4.5])
        rounds[-1][100]["gpu_w"] += .5
        with self.assertRaisesRegex(ValueError, "gpu_w"):
            trial["curve"](rounds)

    def test_workload_pairs(self):
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.row_factory = sqlite3.Row
        db.execute("CREATE TABLE samples (" + ",".join(trace()[0]) + ")")
        pairs = []
        for i in range(3):
            start = i * 200
            pairs.append(((start, start + 60), (start + 100, start + 160)))
            for row in trace(start) + trace(start + 100, watts=6 + i):
                db.execute("INSERT INTO samples VALUES (" + ",".join("?" * len(row)) + ")",
                           tuple(row.values()))
        data = trial["compare"](db, pairs)["metrics"]["watts"]
        self.assertEqual(data["n"], 3)
        self.assertEqual(data["delta"], 2)
        self.assertAlmostEqual(data["ci95"][0], 2 - 4.303 / 3**.5)
        with self.assertRaisesRegex(ValueError, "Overlapping"):
            trial["compare"](db, pairs * 2)
        db.execute("UPDATE samples SET brightness=30 WHERE ts >= 500")
        with self.assertRaisesRegex(ValueError, "identical"):
            trial["compare"](db, pairs)

    def test_supervised_sweep(self):
        writes = [305]
        clock = Mock()
        elapsed = [0]
        clock.time = clock.monotonic = lambda: elapsed[0]
        clock.sleep.side_effect = lambda dt: elapsed.__setitem__(0, elapsed[0] + dt)

        def fake_window(db, start, end):
            pct = 100 * writes[-1] / 509
            rows = trace(end - 60, 3 + pct / 20, pct)
            return trial["summarize"](rows, start, end)

        sweep = trial["sweep"]
        fake = dict(read=lambda: writes[-1], manual=lambda: True, lit=lambda: True,
                    set_level=writes.append, time=clock, window=fake_window)
        with patch.dict(sweep.__globals__, fake), patch.object(
                Path, "read_text", return_value="509"), redirect_stderr(io.StringIO()):
            with patch("sys.stdin", io.StringIO("\n" * 21)):
                data = sweep(None, [trial["LEVELS"]] * 3)
            self.assertEqual(writes[-1], 305)
            self.assertEqual(elapsed[0], 1890)
            self.assertAlmostEqual(data["watts_vs_10_pct"][100]["delta"], 4.5, places=2)
            with patch("sys.stdin", io.StringIO("")), self.assertRaisesRegex(ValueError, "Cancelled"):
                sweep(None, [trial["LEVELS"]] * 3)
            self.assertEqual(len(writes), 1 + 21 + 1)  # Original, trial steps, restoration.

    def test_restore_and_yield(self):
        writes = [305]
        control = trial["control"]
        fake = dict(read=lambda: writes[-1], manual=lambda: True, lit=lambda: True,
                    set_level=writes.append)
        with patch.dict(control.__wrapped__.__globals__, fake), patch.object(
                Path, "read_text", return_value="509"):
            with self.assertRaises(KeyboardInterrupt), control() as change:
                change(10)
                raise KeyboardInterrupt
            self.assertEqual(writes, [305, 51, 305])
            with self.assertRaisesRegex(ValueError, "Yielding"), control() as change:
                change(60)
                writes.append(211)
                change(100)
            self.assertEqual(writes[-1], 211)


if __name__ == "__main__":
    unittest.main()
