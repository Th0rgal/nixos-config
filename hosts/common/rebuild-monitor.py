"""Builder selection, failure detection and health checks for `rebuild`.

  run MARKER COMMAND...   relay nh's stderr, and note in MARKER which builder failed
  plan [URI...]           print the builders for the next attempt, without the given ones
  failed MARKER           start a cooldown for the failed builders, print the one to drop
  list | diagnose         show the builders, or build a small derivation on each of them

Relays stderr without disabling Rom's TTY detection or buffering redraws.
"""
import errno
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tty
import uuid

# Rom 0.6.2 reports Nix's missing-path query as unsupported. Keep the
# original event in NH_ROM_LOG and leave all other diagnostics visible.
NOTICE = b"rom: ignored unsupported internal-JSON start type 10113"
ANSI = re.compile(rb"\x1b\[[0-9;?]*[a-zA-Z]")

COPYING = re.compile(r"^copying path '([^']+)' to '([^']+)'")
BUILDING = re.compile(r"^building '([^']+\.drv)'(?: on '([^']+)')?")
REJECTED = re.compile(r"^(?:error: )?[Cc]annot add path '([^']+)' because it lacks a signature by a trusted key")
DROPPED = re.compile(
    r"^(?:error: )?(?:(?:write|read) of \d+ bytes: |(?:writing to|reading from) file: )?"
    r"(?:Broken pipe|Connection reset by peer|unexpected end-of-file|Nix daemon disconnected unexpectedly)"
)
REFUSED = re.compile(r"^(?:error: )?cannot build on '([^']+)': *(.*)")
CANNOT_BUILD = re.compile(r"^(?:error: )?Cannot build '([^']+\.drv)'")

SIGNATURE, CONNECTION = "signature", "connection"
# A missing key stays missing until someone adds it. A lost connection often comes back.
COOLDOWN = {SIGNATURE: 6 * 3600, CONNECTION: 30 * 60}


def host(uri):
    return uri.split("://")[-1].split("@")[-1].split("?")[0].split("/")[0]


def label(uri):
    names = {"build.nix.lean.ci": "Lean CI ARM", os.getenv("REBUILD_SPARK_HOST") or None: "DGX Spark"}
    return names.get(host(uri), host(uri))


class Watch:
    """Finds the builder behind a failure in Nix's own messages, never in build logs."""

    def __init__(self):
        self.copies, self.builds = {}, {}
        self.pending = None  # a failure whose builder is only named by the next message
        self.failures = []  # {"uri", "kind", "detail", "fatal"}
        self.build_failed = False

    def add(self, uri, kind, detail, fatal):
        if not any(f["uri"] == uri and f["kind"] == kind for f in self.failures):
            self.failures.append({"uri": uri, "kind": kind, "detail": detail, "fatal": fatal})

    def text(self, line):
        if m := COPYING.match(line):
            self.copies[m[1]] = m[2]
        elif m := BUILDING.match(line):
            self.builds[m[1]] = m[2]
        elif m := REFUSED.match(line):
            # Nix goes on with the next builder by itself.
            self.add(m[1], CONNECTION, m[2] or "refused the build", False)
        elif m := REJECTED.match(line):
            self.settle()
            self.pending = (SIGNATURE, f"no trusted signature on {m[1].split('-', 1)[-1]}", self.copies.get(m[1]))
        elif DROPPED.match(line):
            if self.pending is None:
                self.pending = (CONNECTION, "the connection broke", None)
        elif m := CANNOT_BUILD.match(line):
            self.settle(self.builds.get(m[1]))
        elif re.match(r"^\s*\d+: Failed to build configuration", line):
            self.build_failed = True

    def settle(self, uri=None):
        if self.pending:
            kind, detail, copied_to = self.pending
            uri = uri or copied_to
            # A signature is only ever refused by a remote store, even if the output does not
            # say which. A broken connection can also be a cache's: then no builder is at fault.
            if uri or kind == SIGNATURE:
                self.add(uri, kind, detail, True)
        self.pending = None

    def finish(self):
        self.settle()
        return self


def watch_recording(path):
    # Rom may paint diagnostics outside the stderr relay. Only use this
    # attempt's private recording, never a caller-supplied NH_ROM_LOG.
    watch = Watch()
    try:
        with open(path, "rb") as log:
            for row in log:
                try:
                    line = json.loads(row)["line"]
                    if line.startswith("@nix "):
                        feed_event(watch, json.loads(line[5:]))
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
    except OSError:
        pass
    return watch.finish()


def feed_event(watch, event):
    if event.get("action") == "start":
        watch.text(event.get("text") or "")
    elif event.get("action") == "msg" and event.get("level") == 0:
        watch.text(ANSI.sub(b"", event["msg"].encode()).decode())


def relay(stream):
    pending = line = b""
    watch = Watch()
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
            watch.text(ANSI.sub(b"", item).decode(errors="replace"))
    return watch.finish()


def run(marker, *command):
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
        seen = relay(reader)
        status = child.wait()
    except KeyboardInterrupt:
        child.wait()
        return 130
    failures = seen.failures
    if log := os.getenv("REBUILD_ATTEMPT_LOG"):
        failures = watch_recording(log).failures or failures
    # Only a failed build is worth another attempt: never repeat an activation.
    retry = seen.build_failed and 0 < status < 128
    with open(marker, "w") as out:
        json.dump([f for f in failures if retry or not f["fatal"]], out)
    return status if status >= 0 else 128 - status


def builders():
    """The configured machines, fastest first: [(uri, line, jobs, speed)]."""
    def expand(text):
        for entry in re.split(r"[;\n]", text):
            entry = entry.split("#")[0].strip()
            if entry.startswith("@"):
                try:
                    with open(entry[1:]) as f:
                        yield from expand(f.read())
                except OSError:
                    print(f"rebuild: cannot read the builder list {entry[1:]}", file=sys.stderr)
            elif entry:
                yield entry
    shown = subprocess.run(["nix", "config", "show", "builders"], capture_output=True, text=True).stdout
    found = {}
    for entry in expand(shown):
        fields = entry.split() + ["-"] * 5
        uri = fields[0] if "://" in fields[0] else f"ssh://{fields[0]}"
        jobs, speed = (int(f) if f.isdigit() else 1 for f in fields[3:5])
        found.setdefault(uri, (uri, entry, jobs, speed))
    return sorted(found.values(), key=lambda b: -b[3])


def cooldowns():
    try:
        with open(os.environ["REBUILD_STATE"]) as f:
            return {u: c for u, c in json.load(f).items() if c["until"] > time.time()}
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {}


def save(state):
    path = os.environ["REBUILD_STATE"]
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        with tempfile.NamedTemporaryFile("w", dir=os.path.dirname(path), delete=False) as f:
            json.dump(state, f)
        os.replace(f.name, path)
    except OSError as exc:
        print(f"rebuild: cannot remember failed builders: {exc}", file=sys.stderr)


def cool(uri, kind, detail):
    save(cooldowns() | {uri: {"until": time.time() + COOLDOWN[kind], "kind": kind, "detail": detail}})


def say(text):
    print(f"rebuild: {text}", file=sys.stderr)


def remaining(cooldown):
    minutes = max(1, round((cooldown["until"] - time.time()) / 60))
    return f"{minutes // 60} h {minutes % 60} min" if minutes >= 60 else f"{minutes} min"


def plan(*dropped):
    """Print `default`, the builders to pass to Nix, or nothing for a local build."""
    known, resting = builders(), cooldowns()
    left = [b for b in known if b[0] not in dropped]
    usable = [b for b in left if b[0] not in resting]
    if not usable and left and os.getenv("REBUILD_REMOTE_ONLY") == "1":
        say("every builder is in cooldown, but --remote allows no local build: trying them anyway")
        usable = left
    for b in left:
        if b not in usable:
            c = resting[b[0]]
            say(f"skipping {label(b[0])} for {remaining(c)}: {c['detail']} (`rebuild --diagnose` checks it now)")
    if usable:
        say("building with " + ", then ".join(f"{label(u)} ({j} job{'s' * (j != 1)})" for u, _, j, _ in usable))
    elif known:
        say("building on this machine only")
    print("default" if usable == known else "; ".join(b[1] for b in usable))


def failed(marker):
    """Remember every failure. Print the builder that made the build fail, if there is one."""
    try:
        with open(marker) as f:
            failures = json.load(f)
    except (OSError, ValueError):
        return
    known = [b[0] for b in builders()]
    for f in failures:
        uri = next((u for u in known if host(u) == host(f["uri"] or "")), None)
        if uri is None and f["fatal"]:
            # Not named in the output. Drop the fastest one: it is asked first.
            active = [u for u in known if u not in cooldowns()]
            uri = active[0] if active else None
        if uri is None:
            continue
        cool(uri, f["kind"], f["detail"])
        say(f"{label(uri)} failed: {f['detail']}")
        if f["fatal"]:
            print(uri)


def show():
    resting = cooldowns()
    for uri, _, jobs, speed in builders():
        state = f"cooldown {remaining(resting[uri])}: {resting[uri]['detail']}" if uri in resting else "in use"
        print(f"{label(uri):14} {uri}  jobs={jobs} speed={speed}  {state}")


def check(uri, line, limit):
    """Send a dependency that this machine signed, build on it remotely, and compare the result."""
    nonce, system = uuid.uuid4().hex, line.split()[1].split(",")[0]
    if system == "-":
        system = subprocess.run(["nix", "eval", "--raw", "--impure", "--expr", "builtins.currentSystem"],
                                capture_output=True, text=True).stdout
    drv = lambda name, script: (f'derivation {{ name = "rebuild-check-{name}"; system = "{system}"; builder = "/bin/sh"; '
                                f'args = [ "-c" {script} ]; }}')
    dependency = drv("input", f'"echo {nonce} > $out"')
    nix = ["nix", "build", "--no-link", "--print-out-paths", "--impure", "--option", "substitute", "false"]
    local = subprocess.run([*nix, "--option", "builders", "", "--expr", dependency], capture_output=True, text=True)
    if local.returncode:
        return None, "could not build the test input here: " + local.stderr.strip()[-300:]
    if not signatures(local.stdout.strip()):
        return SIGNATURE, "this machine does not sign its builds (secret-key-files)"
    script = f'"read x < ${{{dependency}}}; echo $x > $out"'
    watch, start, connected, errors = Watch(), time.monotonic(), None, []
    child = subprocess.Popen([*nix, "-v", "--log-format", "internal-json", "--max-jobs", "0", "--option", "builders", line,
                              "--expr", drv("output", script)], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    timer = threading.Timer(limit, child.kill)
    timer.start()
    for row in child.stderr:
        try:
            event = json.loads(row.removeprefix("@nix "))
        except ValueError:
            continue
        feed_event(watch, event)
        if connected is None and re.match(r"building '.*' on '|copying dependencies to ", event.get("text") or ""):
            connected = time.monotonic() - start
        if event.get("action") == "msg" and event.get("level") == 0:
            errors.append(ANSI.sub(b"", event["msg"].encode()).decode())
    output, status, took = child.stdout.read().strip(), child.wait(), time.monotonic() - start
    expired = not timer.is_alive() and status < 0
    timer.cancel()
    if status:
        found = watch.finish().failures
        if any(f["kind"] == SIGNATURE for f in found):
            return SIGNATURE, "it refuses inputs signed by this machine: its trusted-public-keys lack our key"
        if expired:
            return CONNECTION, f"no result within {limit} s" + ("" if connected else ", never connected")
        return CONNECTION, (found[0]["detail"] if found else " ".join(errors).strip()[-300:] or f"exit {status}")
    with open(output) as f:
        if f.read().strip() != nonce:
            return CONNECTION, f"wrong output in {output}"
    signed = "" if signatures(output) else "; its output came back unsigned, so other builders will refuse it"
    return None, f"connected in {connected or took:.1f} s, built and returned in {took:.1f} s{signed}"


def signatures(path):
    shown = subprocess.run(["nix", "path-info", "--json", "--json-format", "1", path], capture_output=True, text=True)
    try:
        return json.loads(shown.stdout)[path].get("signatures")
    except (ValueError, KeyError, AttributeError):
        return None


def diagnose():
    known, bad = builders(), 0
    if not known:
        print("no remote builders are configured")
    for uri, line, *_ in known:
        print(f"{label(uri):14} checking...", flush=True)
        # A cold Lean CI worker takes up to three minutes to start.
        kind, detail = check(uri, line, 300 if host(uri) == "build.nix.lean.ci" else 90)
        ok = detail.startswith("connected")
        print(f"{label(uri):14} {'ok' if ok else 'FAILED'}: {detail}", flush=True)
        if ok:
            save({u: c for u, c in cooldowns().items() if u != uri})
        else:
            bad += 1
            if kind:
                cool(uri, kind, detail)
    return int(bad > 0)


if __name__ == "__main__":
    mode, *rest = sys.argv[1:]
    sys.exit({"run": run, "plan": plan, "failed": failed, "list": show, "diagnose": diagnose}[mode](*rest))
