"""Opt-in, bounded battery profile experiment. No independent hardware writes."""
import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import signal
import time

STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
PREF = STATE / "omarchy/powerprofiles/battery"
DB = STATE / "m2air-power/power.db"


def decide(rows, now, current):
    # Stay out of the shell's automatic low-charge band and any session
    # without a continuous recent discharging window.
    if not rows or now - rows[-1][0] > 45 or rows[-1][0] > now:
        return None
    if rows[-1][7] != current or current not in ("balanced", "power-saver", "endurance"):
        return None
    if any(ac != 0 or pct is None or pct <= 26 or status != "Discharging"
           for _, _, ac, pct, _, _, _, _, status in rows):
        return None
    if any(dt <= 0 or dt > 45 or None in (e, p, gpu)
           for _, dt, _, _, e, p, gpu, profile, _ in rows):
        return "balanced"
    # A missing sample and an overlapping one can cancel in a span total.
    if any(b[0] <= a[0] or abs(b[0] - a[0] - b[1]) > 2
           for a, b in zip(rows, rows[1:])):
        return "balanced"
    duration = sum(r[1] for r in rows)
    if duration < 90 or abs(rows[-1][0] - rows[0][0] + rows[0][1] - duration) > 3:
        return "balanced"
    # Restore headroom for a burst. Require sustained low demand to conserve.
    if any(e >= 45 or p >= 15 or gpu >= 25 for _, _, _, _, e, p, gpu, _, _ in rows):
        return "balanced"
    if all(e < 20 and p < 6 and gpu < 10 for _, _, _, _, e, p, gpu, _, _ in rows):
        # Do not toggle repeatedly on a noisy gauge near 40%.
        threshold = 43 if current == "endurance" else 40
        return "endurance" if rows[-1][3] <= threshold else "power-saver"
    return "balanced" if current == "balanced" else "power-saver"


def recent(now):
    db = sqlite3.connect(DB.resolve().as_uri() + "?mode=ro", uri=True, timeout=1)
    try:
        return db.execute("""SELECT ts,dt,ac,pct,e_pct,p_pct,gpu_pct,profile,
            json_extract(details,'$.status') FROM samples WHERE ts>? ORDER BY ts""",
                          (now - 120,)).fetchall()
    finally:
        db.close()


def status():
    return json.loads(subprocess.check_output(["omarchnix-m2-profile", "status"], timeout=8))


def set_profile(profile):
    subprocess.run(["omarchy-powerprofiles-set", "--ephemeral", "battery", profile],
                   check=True, timeout=30)


def interrupted(signum, frame):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--minutes", type=int, choices=range(1, 61), default=10, metavar="1..60")
    parser.add_argument("--apply", action="store_true", help="allow temporary profile changes")
    args = parser.parse_args()
    start = status()
    if start["source"] != "battery" or start["hotplug"] or start["effective"] != "balanced":
        print("Skipped. Requires Balanced battery with all cores fixed online.")
        return
    if args.apply:
        for sig in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, interrupted)
    pref = PREF.stat().st_mtime_ns
    expected = "balanced"
    end = time.clock_gettime(time.CLOCK_BOOTTIME) + args.minutes * 60

    def owns():
        actual = status()
        return (actual["source"] == "battery" and actual["effective"] == expected
                and PREF.stat().st_mtime_ns == pref)

    try:
        while time.clock_gettime(time.CLOCK_BOOTTIME) < end and owns():
            now = time.time()
            desired = decide(recent(now), now, expected)
            print(expected, "→", desired or "stop", flush=True)
            if not args.apply or desired is None:
                break
            if desired != expected and owns():
                set_profile(desired)
                expected = desired
            time.sleep(min(30, max(0, end - time.clock_gettime(time.CLOCK_BOOTTIME))))
    finally:
        if expected != "balanced" and owns():
            set_profile("balanced")


if __name__ == "__main__":
    main()
