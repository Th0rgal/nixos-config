"""Snapshot FUSE counters and blocked threads without opening files on a mount."""

from pathlib import Path


def report(proc, connections):
    # mountinfo is kernel metadata. Leave paths escaped exactly as reported by
    # the kernel, and never stat/list the mount or log the callers' arguments.
    busy = False
    for line in (proc / "self/mountinfo").read_text().splitlines():
        mount, fs = line.split(" - ", 1)
        if fs.split()[0].split(".")[0] not in {"fuse", "fuseblk"}:
            continue
        _, _, dev, _, target, *_ = mount.split()
        major, minor = dev.split(":")
        if major != "0":
            continue
        try:
            waiting = int((connections / minor / "waiting").read_text())
        except (OSError, ValueError):
            continue
        if waiting:
            busy = True
            print(f"FUSE connection={minor} mount={target} waiting={waiting}", flush=True)

    if not busy:
        return
    for stat in proc.glob("[0-9]*/task/[0-9]*/stat"):
        try:
            # comm is parenthesized and may itself contain spaces or ')'.
            task, state = stat.read_text().rsplit(") ", 1)
            if not state.startswith("D "):
                continue
            tid, name = task.split(" (", 1)
            taskdir = stat.parent
            group = (taskdir / "cgroup").read_text().splitlines()
            wchan = (taskdir / "wchan").read_text().strip()
            print(f"blocked tid={tid} comm={name!r} cgroup={group!r} wchan={wchan}", flush=True)
        except (OSError, ValueError):
            continue


if __name__ == "__main__":
    report(Path("/proc"), Path("/sys/fs/fuse/connections"))
