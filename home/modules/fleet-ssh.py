#!/usr/bin/env python3
"""One explicitly opened, non-renewing SSH master per fleet endpoint."""
import argparse
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import time

DAY = 86400
SOCKET = "/run/user/%i/orb-fleet-%C"


def run_master(host, sock):
    # RuntimeMaxSec also limits the unit. Count suspend against the lease.
    deadline = time.clock_gettime(time.CLOCK_BOOTTIME) + DAY
    with sp.Popen(["ssh", "-MN", "-S", sock, "-o", "ControlPersist=no",
                   "-o", "BatchMode=yes", "-o", "ForwardAgent=no",
                   "-o", "ClearAllForwardings=yes", host]) as child:
        while child.poll() is None:
            remaining = deadline - time.clock_gettime(time.CLOCK_BOOTTIME)
            if remaining <= 0:
                child.terminate()
                try:
                    child.wait(timeout=3)
                except sp.TimeoutExpired:
                    child.kill()
                return 0
            try:
                return child.wait(timeout=min(remaining, 1))
            except sp.TimeoutExpired:
                continue
        return child.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["open", "status", "close", "_master"])
    parser.add_argument("host")
    args = parser.parse_args()
    host = args.host
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]*", host):
        parser.error("Use a fleet alias")
    config = (Path.home() / ".ssh/config").read_text()
    if not any(host in line.split()[2:] for line in config.splitlines()
               if line.startswith("# fleet-session ")):
        parser.error("Host is outside the configured fleet")
    effective = sp.check_output(["ssh", "-G", "-T", "-o", "ControlPath=" + SOCKET,
                                 host], text=True)
    sock = next(s[12:] for s in effective.splitlines() if s.startswith("controlpath "))
    if not re.fullmatch(f"/run/user/{os.getuid()}/orb-fleet-[0-9a-f]+", sock):
        parser.error("Unexpected SSH socket path")
    unit = Path(sock).name + ".service"
    ctl = ["systemctl", "--user"]
    if args.action == "_master":
        return run_master(host, sock)
    if args.action == "close":
        return sp.call(ctl + ["stop", unit])
    check = ["ssh", "-S", sock, "-O", "check", host]
    if args.action == "status":
        sp.run(ctl + ["show", unit, "-p", "ActiveState", "-p", "ActiveEnterTimestamp"])
        return sp.call(check)
    if not Path(sock).is_socket():
        print(f"Authenticate for {host} when prompted", flush=True)
        sp.run(["systemd-run", "--user", "--collect", "--unit=" + unit,
                "-p", "RuntimeMaxSec=24h", "-p", "TimeoutStopSec=5s",
                "-p", "UMask=0077", "--setenv=PATH=" + os.environ["PATH"],
                sys.executable, str(Path(__file__).resolve()), "_master", host], check=True)
    for _ in range(180):
        if Path(sock).is_socket() and sp.call(check, stderr=sp.DEVNULL) == 0:
            print(f"{host} connected. Revoke with fleet-ssh close {host}")
            return 0
        if sp.call(ctl + ["is-active", "--quiet", unit]) != 0:
            break
        time.sleep(0.5)
    print(f"Connection unavailable. Check journalctl --user -u {unit}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
