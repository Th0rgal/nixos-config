"""Supervised J413 brightness trials and read-only paired workload comparisons."""
import argparse
from contextlib import closing, contextmanager
import json
import math
import os
from pathlib import Path
import random
import signal
import sqlite3
import statistics
import subprocess
import sys
import time

LEVELS = (10, 20, 30, 40, 60, 80, 100)
# Student t, two-sided 95%, indexed by number of independent pairs.
T95 = {3: 4.303, 4: 3.183, 5: 2.777, 6: 2.571, 7: 2.447, 8: 2.365}
STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
PANEL = Path("/sys/class/backlight/apple-panel-bl")
DRM = Path("/sys/class/drm")
METRICS = ("watts", "heat_w", "gpu_w", "e_pct", "p_pct", "temp")


def require(ok, why):
    if not ok:
        raise ValueError(why)


def paired(a, b):
    """Use one difference per trial pair, never one per telemetry sample."""
    require(len(a) == len(b) and len(a) in T95, "Need 3–8 pairs")
    diffs = [y - x for x, y in zip(a, b)]
    half = T95[len(a)] * statistics.stdev(diffs) / math.sqrt(len(a))
    delta = statistics.mean(diffs)
    return dict(n=len(a), before=statistics.mean(a), after=statistics.mean(b),
                delta=delta, ci95=[delta - half, delta + half])


def conditions(row):
    d = json.loads(row["details"])
    keys = ("status", "keyboard_raw", "usb_sources", "usb_sinks", "usb_devices",
            "remarkable", "usb_ports", "boost", "e_max_khz", "p_max_khz")
    fixed = {k: d.get(k) for k in keys}
    fixed.update(ac=row["ac"], profile=row["profile"])
    require(None not in fixed.values() and fixed["profile"] != "unknown",
            "Incomplete telemetry. Check the running collector and profile")
    require(row["displays"] == 1 and d.get("dpms") == 1 and (row["brightness"] or 0) > 0,
            "Requires one lit panel")
    require((row["ac"], d["status"]) in ((0, "Discharging"), (1, "Not charging"), (1, "Full")),
            "Unstable power or charging")
    require(d["usb_sources"] == 0 and d["usb_devices"] == 0 and not d["remarkable"],
            "USB power export could confound results. Wait for a peripheral-free session")
    return fixed


def summarize(rows, start, end):
    """Only integrate intervals wholly inside a requested time window."""
    require(end - start >= 60 and len(rows) >= 5, "Short or empty window")
    first = rows[0]
    controls = conditions(first)
    span = rows[-1]["ts"] - first["ts"]
    require(span >= 0.70 * (end - start), "Insufficient time coverage")
    totals = dict.fromkeys(METRICS, 0.0)
    for i, row in enumerate(rows):
        require(conditions(row) == controls, "Power, keyboard, profile or peripheral changed")
        require(all(row[k] == first[k] for k in ("generation", "kernel", "boot", "brightness")),
                "Generation, boot or brightness changed")
        require(all(row[k] is not None and math.isfinite(row[k]) for k in METRICS)
                and row["watts"] > 0, "Missing or invalid measurement")
        if i:
            prev = rows[i - 1]
            dt = row["ts"] - prev["ts"]
            require(0 < dt <= 20 and row["dt"] and abs(dt - row["dt"]) < 2,
                    "Gap, suspend or collector restart")
            for key in totals:
                # The CPU percentages already describe the preceding interval.
                avg = row[key] if key.endswith("_pct") else (prev[key] + row[key]) / 2
                totals[key] += avg * dt
    return dict(start=start, end=end, last_sample=rows[-1]["ts"],
                sampled_s=span, sampled_wh=totals["watts"] / 3600,
                controls=controls, brightness=first["brightness"], kernel=first["kernel"],
                generation=first["generation"], boot=first["boot"],
                **{k: v / span for k, v in totals.items()})


def window(db, start, end):
    rows = db.execute("SELECT * FROM samples WHERE ts BETWEEN ? AND ? ORDER BY ts",
                      (start, end)).fetchall()
    return summarize(rows, start, end)


def compare(db, pairs):
    require(len(pairs) in T95, "Supply 3–8 independent --pair A B arguments")
    ranges = sorted(w for pair in pairs for w in pair)
    require(all(a[1] < b[0] for a, b in zip(ranges, ranges[1:])), "Overlapping windows")
    trials = [[window(db, *w) for w in pair] for pair in pairs]
    for side in zip(*trials):
        require(len({(r["generation"], r["kernel"]) for r in side}) == 1,
                "Mixed revisions on one side")
    ref = trials[0][0]
    for pair in trials:
        for r in pair:
            require(r["controls"] == ref["controls"] and r["brightness"] == ref["brightness"]
                    and r["end"] - r["start"] == ref["end"] - ref["start"],
                    "Use identical duration, brightness, profile, power and peripherals")
        require(abs(pair[0]["temp"] - pair[1]["temp"]) <= 3, "Battery temperatures differ by >3 C")
    left, right = zip(*trials)
    metrics = {k: paired([r[k] for r in left], [r[k] for r in right]) for k in METRICS}
    return {"pairs": trials, "metrics": metrics}


def curve(rounds):
    require(all(set(r) == set(LEVELS) for r in rounds), "Incomplete sweep")
    trials = [r[level] for r in rounds for level in LEVELS]
    first = trials[0]
    for t in trials:
        require(all(t[k] == first[k] for k in ("controls", "generation", "boot", "kernel")),
                "Conditions changed between levels")
    result = {}
    for level in LEVELS:
        require(all(abs(r[level]["brightness"] - level) < 0.5 for r in rounds),
                "Brightness readback mismatch")
        for r in rounds:
            for k, limit in (("heat_w", .5), ("gpu_w", .15), ("e_pct", 6), ("p_pct", 3), ("temp", 3)):
                require(abs(r[level][k] - r[10][k]) <= limit,
                        f"Unmatched {k} at {level}%. Repeat during a quieter session")
        result[level] = paired([r[10]["watts"] for r in rounds], [r[level]["watts"] for r in rounds])
    return {"rounds": rounds, "watts_vs_10_pct": result}


def manual():
    return all((STATE / "m2air-light" / name).read_text().strip() == "manual"
               for name in ("display", "keyboard"))


def lit():
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    if any((runtime / name).exists() for name in ("m2air-light-idle", "omarchy-brightness-zero")):
        return False
    return any(p.read_text().strip() == "On" for p in DRM.glob("card*-eDP-*/dpms"))


def read():
    return int((PANEL / "brightness").read_text())


def set_level(value):
    subprocess.run(["brightnessctl", "-q", "-d", PANEL.name, "set", str(value)],
                   check=True, timeout=3)


@contextmanager
def control():
    original = expected = read()
    maximum = int((PANEL / "max_brightness").read_text())
    require(0 < original <= maximum and manual() and lit(), "Require lit panel and manual modes")

    def change(pct=None):
        nonlocal expected
        require(manual() and lit() and expected == read(), "External adjustment or idle. Yielding")
        if pct is not None:
            expected = round(maximum * pct / 100)
            set_level(expected)
            require(read() == expected, "Brightness readback mismatch")

    try:
        yield change
    finally:
        if expected != original and read() == expected and manual() and lit():
            set_level(original)


def sweep(db, orders):
    # Preflight before any write, including the metadata required for matching.
    now = int(time.time())
    previous = window(db, now - 75, now)
    require(now - previous["last_sample"] <= 15,
            "Wait for a stable panel and fresh telemetry")
    rounds = []
    with control() as change:
        for i, order in enumerate(orders, start=1):
            trial = {}
            for pct in order:
                print(f"Round {i}, {pct}% for 90 s. Enter to continue or Ctrl-C to stop.",
                      file=sys.stderr, flush=True)
                require(sys.stdin.readline() == "\n", "Cancelled")
                change(pct)
                start = int(time.time()) + 16
                deadline = time.monotonic() + 90
                while (remaining := deadline - time.monotonic()) > 0:
                    time.sleep(min(1, remaining))
                    change()
                require(abs(time.time() - start - 74) < 3, "Trial interrupted")
                trial[pct] = window(db, start, start + 73)
                require(trial[pct]["controls"] == previous["controls"], "Conditions changed")
            rounds.append(trial)
    return curve(rounds)


def interval(value):
    a, b = value.split(":")
    return int(a), int(b)


def interrupt(signum, frame):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    s = sub.add_parser("curve", help="Print trial order only unless --apply is given")
    s.add_argument("--rounds", type=int, default=3, choices=T95)
    s.add_argument("--seed", type=int, default=413)
    s.add_argument("--apply", action="store_true", help="Temporarily change panel brightness")
    c = sub.add_parser("compare", help="Paired fixed-duration workload windows")
    c.add_argument("--pair", nargs=2, action="append", type=interval, required=True,
                   metavar=("A_START:A_END", "B_START:B_END"))
    args = parser.parse_args()
    if args.action == "curve":
        rng = random.Random(args.seed)
        orders = [rng.sample(LEVELS, len(LEVELS)) for _ in range(args.rounds)]
        if not args.apply:
            print(json.dumps({"order_pct": orders, "seconds": 90 * len(LEVELS) * args.rounds}))
            return
        require(sys.stdin.isatty(), "Run supervised in a terminal")
        for sig in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, interrupt)
    path = (STATE / "m2air-power/power.db").resolve()
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)) as db:
        db.row_factory = sqlite3.Row
        result = sweep(db, orders) if args.action == "curve" else compare(db, args.pair)
    print(json.dumps(result, indent=2, allow_nan=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, sqlite3.Error, ValueError, subprocess.SubprocessError) as err:
        sys.exit(str(err))
