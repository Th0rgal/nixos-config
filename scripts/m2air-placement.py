"""Fixed work, task-local placement experiment. No CPU hotplug or global settings."""
import argparse
import json
import os
from pathlib import Path
import random
import subprocess
import time

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=3, choices=range(1, 11))
    parser.add_argument("--events", type=int, default=30000)
    args = parser.parse_args()
    if args.events <= 0:
        parser.error("Provide a positive number of events")
    cpu = Path("/sys/devices/system/cpu/cpufreq")
    if [(cpu / f"policy{i}/related_cpus").read_text().split() for i in [0,4]] != [list("0123"),list("4567")]:
        parser.error("Requires M2 4E + 4P topology")
    rail, = [f.with_name(f.name.replace("label","input")) for f in Path("/sys/class/hwmon").glob("*/power*_label")
             if f.read_text().strip() == "Total System Power"]
    order = ["0-3", "0-4", "0-7"]
    random.Random(413).shuffle(order)
    for n in range(args.rounds):
        for mask in order:
            start = time.monotonic()
            samples = [(start, int(rail.read_text()) / 1e6)]
            with subprocess.Popen(["taskset","-c",mask,"sysbench","cpu","--time=0",
                                   f"--events={args.events}","--threads=4","run"],
                                  stdout=subprocess.DEVNULL) as child:
                while child.poll() is None:
                    try:
                        child.wait(timeout=0.5)
                    except subprocess.TimeoutExpired:
                        pass
                    samples.append((time.monotonic(),int(rail.read_text()) / 1e6))
                if child.returncode:
                    raise SystemExit(child.returncode)
            elapsed = samples[-1][0] - start
            if elapsed <= 0:
                raise RuntimeError("no elapsed time")
            joules = sum((b-a)*(x+y)/2 for (a,x),(b,y) in zip(samples,samples[1:]))
            print(json.dumps(dict(round=n+1, mask=mask, events=args.events, seconds=elapsed,
                system_wh=joules/3600, system_w=joules/elapsed, events_per_second=args.events/elapsed)),flush=True)
            time.sleep(5)
        order = order[1:] + order[:1]

if __name__ == "__main__":
    os.nice(10)
    main()
