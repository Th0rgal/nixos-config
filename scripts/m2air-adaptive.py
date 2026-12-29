"""Opt-in, bounded battery profile experiment. No independent hardware writes."""
import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import time

STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
PREF = STATE / "omarchy/powerprofiles/battery"
DB = STATE / "m2air-power/power.db"


def decide(rows, now, current):
    # Stay out of the shell's automatic low-charge band and any session
    # without a continuous recent discharging window.
    if not rows or now - rows[-1][0] > 45 or rows[-1][0] > now:
        return None
    if any(ac != 0 or pct is None or pct <= 26 or status != "Discharging"
           for _, _, ac, pct, _, _, _, _, status in rows):
        return None
    if any(dt <= 0 or dt > 45 or None in (e, p, gpu)
           for _, dt, _, _, e, p, gpu, profile, _ in rows):
        return "balanced"
    if rows[-1][7] != current:
        return None
    duration = sum(r[1] for r in rows)
    if duration < 90 or abs(rows[-1][0] - rows[0][0] + rows[0][1] - duration) > 3:
        return "balanced"
    # Restore headroom for a burst. Require sustained low demand to conserve.
    if any(e >= 45 or p >= 15 or gpu >= 25 for _, _, _, _, e, p, gpu, _, _ in rows):
        return "balanced"
    if all(e < 20 and p < 6 and gpu < 10 for _, _, _, _, e, p, gpu, _, _ in rows):
        return "endurance" if rows[-1][3] <= 40 else "power-saver"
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--minutes", type=int, choices=range(1, 61), default=10, metavar="1..60")
    parser.add_argument("--apply", action="store_true", help="allow temporary profile changes")
    args = parser.parse_args()
    start = status()
    if start["source"] != "battery" or start["hotplug"] or start["effective"] != "balanced":
        print("Skipped. Requires Balanced battery with all cores fixed online.")
        return
    pref = PREF.stat().st_mtime_ns
    expected = "balanced"
    end = time.monotonic() + args.minutes * 60

    def owns():
        actual = status()
        return (actual["source"] == "battery" and actual["effective"] == expected
                and PREF.stat().st_mtime_ns == pref)

    try:
        while time.monotonic() < end and owns():
            now = time.time()
            desired = decide(recent(now), now, expected)
            print(expected, "→", desired or "stop", flush=True)
            if not args.apply or desired is None:
                break
            if desired != expected and owns():
                set_profile(desired)
                expected = desired
            time.sleep(min(30, max(0, end - time.monotonic())))
    finally:
        if expected != "balanced" and owns():
            set_profile("balanced")


if __name__ == "__main__":
    main()
