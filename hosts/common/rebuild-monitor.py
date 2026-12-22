"""Relay nh stderr without disabling Rom's TTY detection or buffering redraws."""
import errno
import json
import os
import re
import signal
import subprocess
import sys
import termios
import tty

# Rom 0.6.2 reports Nix's missing-path query as unsupported. Keep the
# original event in NH_ROM_LOG and leave all other diagnostics visible.
NOTICE = b"rom: ignored unsupported internal-JSON start type 10113"
ANSI = re.compile(rb"\x1b\[[0-9;?]*[a-zA-Z]")


REJECTION = re.compile(rb"^(?:error: )?[Cc]annot add path .*/nix/store/.* because it lacks a signature by a trusted key")


def recorded_rejection(path):
    # Rom may paint diagnostics outside the stderr relay. Only use this
    # attempt's private recording, never a caller-supplied NH_ROM_LOG.
    if not path:
        return False
    try:
        with open(path, "rb") as log:
            for row in log:
                if b"lacks a signature" not in row:
                    continue
                try:
                    line = json.loads(row)["line"]
                    if not line.startswith("@nix "):
                        continue
                    event = json.loads(line[5:])
                    if event.get("action") == "msg" and event.get("level") == 0:
                        if REJECTION.match(ANSI.sub(b"", event["msg"].encode())):
                            return True
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
    except OSError:
        pass
    return False


def relay(stream):
    pending = line = b""
    rejected = build_failed = False
    while True:
        try:
            data = os.read(stream, 65536)
        except OSError as exc:
            if exc.errno != errno.EIO:  # Linux closes a PTY master with EIO
                raise
            data = b""
        if not data:
            sys.stderr.buffer.write(pending)
            break
        data = pending + data
        # A diagnostic can span reads. Hold only a potential notice suffix.
        pending = b""
        for n in range(min(len(data), len(NOTICE) + 5), 0, -1):
            if NOTICE.startswith(data[-n:]) or (data[-n:].startswith(NOTICE) and b"\n" not in data[-n:]):
                pending, data = data[-n:], data[:-n]
                break
        data = re.sub(re.escape(NOTICE) + rb"(?:\x1b\[0m)?\r?\n", b"", data)
        sys.stderr.buffer.write(data)
        sys.stderr.buffer.flush()
        lines = re.split(rb"[\r\n]", line + data)
        line = lines.pop()[-8192:]
        for item in lines:
            clean = ANSI.sub(b"", item)
            if REJECTION.match(clean):
                rejected = True
            if re.match(rb"^\s*\d+: Failed to build configuration", clean):
                build_failed = True
    return build_failed and (rejected or recorded_rejection(os.getenv("REBUILD_ATTEMPT_LOG")))


def main():
    marker, *command = sys.argv[1:]
    if os.isatty(2):
        reader, writer = os.openpty()
        tty.setraw(writer)
        def resize(*_):
            termios.tcsetwinsize(reader, termios.tcgetwinsize(2))
        signal.signal(signal.SIGWINCH, resize)
        resize()
    else:
        reader, writer = os.pipe()
    # Keep stdin, stdout and the foreground process group for sudo and Ctrl-C.
    child = subprocess.Popen(command, stderr=writer)
    os.close(writer)
    try:
        retry = relay(reader)
        status = child.wait()
    except KeyboardInterrupt:
        child.wait()
        return 130
    if retry and 0 < status < 128:
        with open(marker, "w") as out:
            out.write("retry")
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main())
