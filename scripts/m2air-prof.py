#!/usr/bin/env python3
"""m2air-prof: real-world CPU, wakeup, GPU-IRQ, WebKit/Orb and Quickshell profiler for m2air.

Complements m2air-bench by attributing power, deep-idle residency loss and GPU/timer
interrupts down to exact processes, threads (voluntary context-switches/s = wakeups/s),
Orb/WebKit processes, and Quickshell QML plugins.

  m2air-prof capture NAME [-d SEC] [-i SEC] [--perf]     capture full profiling bundle
  m2air-prof ab A B [-d SEC] [--toggle-cmd CMD]          run A/B capture and diff
  m2air-prof ab --compare PATH_A PATH_B                  diff two existing captures
  m2air-prof webkit [-d SEC]                             focused Orb + WebKitGTK thread profiler
  m2air-prof quickshell [-d SEC] [--scan-only]           focused Quickshell thread + QML timer/anim audit
  m2air-prof report [-n LIMIT]                           markdown table of recent captures

Results live in ~/.local/share/m2air-prof/. Nothing needs root (optional --perf uses perf).
"""

import argparse
import csv
import glob
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

OUT_DIR = Path(
    os.path.expanduser(os.environ.get("M2AIR_PROF_DIR", "~/.local/share/m2air-prof"))
)
BAT_DIR = Path("/sys/class/power_supply/macsmc-battery")
AC_DIR = Path("/sys/class/power_supply/macsmc-ac")
E_CORES = range(0, 4)
P_CORES = range(4, 8)
CLK_TCK = os.sysconf(os.sysconf_names["SC_CLK_TCK"])

IRQ_NAMES = {
    "timer_irq": "arch_timer",
    "ipi_call": "Function call interrupts",
    "ipi_resched": "Rescheduling interrupts",
    "gpu_irq": "206408000.mbox-recv",
    "dcp_irq": "231c08000.mbox-recv",
    "wifi_irq": "brcmf_pcie_intr",
    "nvme_irq": "nvme-apple",
}

GROUP_RULES = [
    ("orb-webkit", ("WebKitWebProces", "WebKitNetworkPr", "WebKitGPUProces", "WPEWebProcess", "WPENetworkProce")),
    ("orb-native", ("orb-desktop", "orb-locald", ".orb-desktop")),
    ("quickshell", (".quickshell-wra", "quickshell")),
    ("hyprland", ("Hyprland", "hypridle", "hyprlock")),
    ("claude", ("claude", "antigravity", "agy")),
    ("browser", ("helium", "chromium", "firefox", "chrome")),
]


def read_text(path, default=None):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return default


def read_int(path, default=0):
    val = read_text(path)
    try:
        return int(val)
    except (TypeError, ValueError):
        return default


def classify_group(comm, cmdline=""):
    for group, needles in GROUP_RULES:
        for needle in needles:
            if comm.startswith(needle) or needle in comm:
                return group
    if comm in ("sh", "bash", "zsh", "fish", "python3", "python"):
        return "other"
    if "orb-desktop" in cmdline or "orb-locald" in cmdline:
        return "orb-native"
    if "WebKit" in cmdline:
        return "orb-webkit"
    if "quickshell" in cmdline:
        return "quickshell"
    return "other"


def smc_rails():
    rails = {}
    for hw in glob.glob("/sys/class/hwmon/hwmon*"):
        if read_text(f"{hw}/name") != "macsmc_hwmon":
            continue
        for label_path in glob.glob(f"{hw}/*_label"):
            lbl = read_text(label_path)
            if lbl:
                rails[lbl] = label_path.replace("_label", "_input")
    return rails


def sample_power(rails):
    sys_w = None
    for k in ("Total System Power", "System Total", "System Load", "Total System"):
        if k in rails:
            val = read_int(rails[k], -1)
            if val >= 0:
                sys_w = val / 1e6
                break
    soc_w = None
    for k in ("Heatpipe Power", "SoC"):
        if k in rails:
            val = read_int(rails[k], -1)
            if val >= 0:
                soc_w = val / 1e6
                break
    return sys_w, soc_w


def power_meta():
    ac_online = read_int(AC_DIR / "online", -1)
    bat_cap = read_int(BAT_DIR / "capacity", -1)
    bat_status = read_text(BAT_DIR / "status", "unknown")
    bl_pct = None
    for bl in glob.glob("/sys/class/backlight/*"):
        cur = read_int(f"{bl}/brightness", -1)
        mx = read_int(f"{bl}/max_brightness", -1)
        if cur >= 0 and mx > 0:
            bl_pct = round(100.0 * cur / mx, 1)
            break
    return {
        "ac_online": ac_online == 1,
        "battery_pct": bat_cap,
        "battery_status": bat_status,
        "backlight_pct": bl_pct,
    }


def read_cpu_times():
    cpus, ctxt = {}, 0
    with open("/proc/stat") as f:
        for line in f:
            p = line.split()
            if p[0].startswith("cpu") and p[0] != "cpu":
                v = [int(x) for x in p[1:9]]
                idle = v[3] + v[4]
                cpus[int(p[0][3:])] = (sum(v) - idle, sum(v))
            elif p[0] == "ctxt":
                ctxt = int(p[1])
    return cpus, ctxt


def read_idle_times():
    out = {}
    for cpu in list(E_CORES) + list(P_CORES):
        states = {}
        base = f"/sys/devices/system/cpu/cpu{cpu}/cpuidle"
        for s in glob.glob(f"{base}/state*"):
            name = read_text(f"{s}/name")
            if name:
                states[name] = read_int(f"{s}/time")
        out[cpu] = states
    return out


def read_irq_counts():
    counts = dict.fromkeys(IRQ_NAMES, 0)
    total = 0
    with open("/proc/interrupts") as f:
        ncpu = len(f.readline().split())
        for line in f:
            p = line.split()
            n = sum(int(x) for x in p[1 : 1 + ncpu] if x.isdigit())
            total += n
            for key, needle in IRQ_NAMES.items():
                if needle in line:
                    counts[key] += n
    counts["irq_total"] = total
    return counts


def parse_stat_line(text):
    """Parse /proc/<pid>/stat or /proc/<pid>/task/<tid>/stat -> (comm, utime+stime)."""
    lp = text.find("(")
    rp = text.rfind(")")
    if lp < 0 or rp < 0:
        return None, 0
    comm = text[lp + 1 : rp]
    rest = text[rp + 2 :].split()
    if len(rest) < 13:
        return comm, 0
    return comm, int(rest[11]) + int(rest[12])


def parse_status_fields(path):
    """Read voluntary_ctxt_switches, nonvoluntary_ctxt_switches, VmRSS (kB)."""
    vol = nonvol = rss_kb = 0
    try:
        with open(path) as f:
            for line in f:
                if line.startswith("voluntary_ctxt_switches:"):
                    vol = int(line.split()[1])
                elif line.startswith("nonvoluntary_ctxt_switches:"):
                    nonvol = int(line.split()[1])
                elif line.startswith("VmRSS:"):
                    rss_kb = int(line.split()[1])
    except OSError:
        pass
    return vol, nonvol, rss_kb


def snapshot_procs_and_threads(pid_filter=None):
    """Snapshot all (or filtered) processes and their threads from /proc."""
    procs = {}
    threads = {}
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid_filter is not None and pid not in pid_filter:
            continue
        pdir = entry.path
        stat_txt = read_text(f"{pdir}/stat")
        if not stat_txt:
            continue
        comm, jiffies = parse_stat_line(stat_txt)
        if comm is None:
            continue
        try:
            raw_cmd = Path(f"{pdir}/cmdline").read_bytes()
            cmdline = raw_cmd.replace(b"\x00", b" ").decode("utf-8", "replace").strip()
        except OSError:
            cmdline = ""
        vol, nonvol, rss_kb = parse_status_fields(f"{pdir}/status")
        procs[pid] = {
            "pid": pid,
            "comm": comm,
            "cmdline": cmdline[:240],
            "group": classify_group(comm, cmdline),
            "jiffies": jiffies,
            "vol": vol,
            "nonvol": nonvol,
            "rss_mb": round(rss_kb / 1024.0, 1),
        }
        tdir_root = f"{pdir}/task"
        try:
            for tent in os.scandir(tdir_root):
                if not tent.name.isdigit():
                    continue
                tid = int(tent.name)
                tstat = read_text(f"{tent.path}/stat")
                if not tstat:
                    continue
                tcomm, tjiffies = parse_stat_line(tstat)
                tvol, tnonvol, _ = parse_status_fields(f"{tent.path}/status")
                threads[(pid, tid)] = {
                    "pid": pid,
                    "tid": tid,
                    "pcomm": comm,
                    "tcomm": tcomm or comm,
                    "group": procs[pid]["group"],
                    "jiffies": tjiffies,
                    "vol": tvol,
                    "nonvol": tnonvol,
                }
        except OSError:
            pass
    return procs, threads


def compute_proc_deltas(p0, p1, t0, t1, dt):
    proc_rows = []
    group_totals = {}
    for pid, b in p1.items():
        a = p0.get(pid)
        dj = b["jiffies"] - (a["jiffies"] if a else 0)
        if dj < 0:
            dj = 0
        cpu_pct = 100.0 * (dj / CLK_TCK) / dt
        dvol = max(0, b["vol"] - (a["vol"] if a else 0))
        dnonvol = max(0, b["nonvol"] - (a["nonvol"] if a else 0))
        # Aggregate thread voluntary ctxt switches for true process-wide wakeups/s
        row = {
            "pid": pid,
            "comm": b["comm"],
            "group": b["group"],
            "cpu_pct": round(cpu_pct, 2),
            "vol_s": round(dvol / dt, 1),
            "nonvol_s": round(dnonvol / dt, 1),
            "rss_mb": b["rss_mb"],
            "cmdline": b["cmdline"],
        }
        proc_rows.append(row)

    thread_rows = []
    proc_thread_vol = {}
    proc_thread_nonvol = {}
    for key, b in t1.items():
        a = t0.get(key)
        dj = max(0, b["jiffies"] - (a["jiffies"] if a else 0))
        dvol = max(0, b["vol"] - (a["vol"] if a else 0))
        dnonvol = max(0, b["nonvol"] - (a["nonvol"] if a else 0))
        proc_thread_vol[b["pid"]] = proc_thread_vol.get(b["pid"], 0) + dvol
        proc_thread_nonvol[b["pid"]] = proc_thread_nonvol.get(b["pid"], 0) + dnonvol
        cpu_pct = 100.0 * (dj / CLK_TCK) / dt
        if cpu_pct >= 0.05 or (dvol / dt) >= 2.0:
            thread_rows.append(
                {
                    "pid": b["pid"],
                    "tid": b["tid"],
                    "pcomm": b["pcomm"],
                    "tcomm": b["tcomm"],
                    "group": b["group"],
                    "cpu_pct": round(cpu_pct, 2),
                    "vol_s": round(dvol / dt, 1),
                    "nonvol_s": round(dnonvol / dt, 1),
                }
            )

    for row in proc_rows:
        pid = row["pid"]
        if pid in proc_thread_vol:
            row["vol_s"] = round(proc_thread_vol[pid] / dt, 1)
            row["nonvol_s"] = round(proc_thread_nonvol[pid] / dt, 1)
        g = row["group"]
        gt = group_totals.setdefault(g, {"cpu_pct": 0.0, "vol_s": 0.0, "rss_mb": 0.0, "procs": 0})
        gt["cpu_pct"] = round(gt["cpu_pct"] + row["cpu_pct"], 2)
        gt["vol_s"] = round(gt["vol_s"] + row["vol_s"], 1)
        gt["rss_mb"] = round(gt["rss_mb"] + row["rss_mb"], 1)
        gt["procs"] += 1

    proc_rows.sort(key=lambda r: (r["cpu_pct"], r["vol_s"]), reverse=True)
    thread_rows.sort(key=lambda r: (r["cpu_pct"], r["vol_s"]), reverse=True)
    return proc_rows, thread_rows, group_totals


def hypr_env():
    env = os.environ.copy()
    uid = os.getuid()
    rt = env.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    if not os.path.isdir(f"{rt}/hypr"):
        rt = f"/run/user/{uid}"
    env["XDG_RUNTIME_DIR"] = rt
    if not env.get("HYPRLAND_INSTANCE_SIGNATURE"):
        socks = sorted(glob.glob(f"{rt}/hypr/*/.socket.sock"))
        if socks:
            env["HYPRLAND_INSTANCE_SIGNATURE"] = Path(socks[-1]).parent.name
    return env


def hypr_json(cmd):
    if not shutil.which("hyprctl"):
        return None
    try:
        r = subprocess.run(
            ["hyprctl", cmd, "-j"],
            env=hypr_env(),
            capture_output=True,
            text=True,
            timeout=2,
        )
        if r.returncode == 0 and r.stdout.strip():
            return json.loads(r.stdout)
    except Exception:
        pass
    return None


def real_home():
    """Return /home/<user> even when running under a sandboxed $HOME."""
    user = os.environ.get("USER") or ""
    cand = Path(f"/home/{user}") if user else Path.home()
    if (cand / ".config" / "omarchy").exists():
        return cand
    return Path.home()


def omarchy_shell_plugins():
    cfg = real_home() / ".config" / "omarchy" / "shell.json"
    if not cfg.exists():
        return []
    try:
        data = json.loads(cfg.read_text())
        plugins = data.get("plugins") or {}
        if isinstance(plugins, dict):
            enabled = []
            for k, v in plugins.items():
                if isinstance(v, dict) and v.get("enabled", True):
                    enabled.append(k)
                elif v is True:
                    enabled.append(k)
            return sorted(enabled)
        if isinstance(plugins, list):
            out = []
            for item in plugins:
                if isinstance(item, dict):
                    if item.get("enabled", True) and item.get("id"):
                        out.append(str(item["id"]))
                else:
                    out.append(str(item))
            return sorted(out)
    except Exception:
        pass
    return []


def capture_context():
    ctx = {
        "power_meta": power_meta(),
        "omarchy_plugins": omarchy_shell_plugins(),
    }
    aw = hypr_json("activewindow")
    if isinstance(aw, dict):
        ctx["active_window"] = {
            "class": aw.get("class"),
            "title": (aw.get("title") or "")[:80],
            "workspace": (aw.get("workspace") or {}).get("name"),
        }
    ws = hypr_json("activeworkspace")
    if isinstance(ws, dict):
        ctx["active_workspace"] = ws.get("name")
    clients = hypr_json("clients")
    if isinstance(clients, list):
        ctx["client_count"] = len(clients)
        ctx["visible_classes"] = sorted(
            {c.get("class", "") for c in clients if c.get("mapped") and not c.get("hidden") and c.get("class")}
        )
    return ctx


def deep_idle_pct(idle0, idle1, cores, dt_us):
    vals = []
    for c in cores:
        d_deep = 0
        for name, v1 in idle1.get(c, {}).items():
            if "PD" in name or "deep" in name.lower() or "off" in name.lower():
                d_deep += max(0, v1 - idle0.get(c, {}).get(name, 0))
        vals.append(min(100.0, 100.0 * d_deep / dt_us) if dt_us > 0 else 0.0)
    return round(statistics.mean(vals), 2) if vals else 0.0


def cpu_busy_pct(c0, c1, cores):
    vals = []
    for c in cores:
        b0, t0 = c0.get(c, (0, 0))
        b1, t1 = c1.get(c, (0, 0))
        dt = t1 - t0
        vals.append(100.0 * (b1 - b0) / dt if dt > 0 else 0.0)
    return round(statistics.mean(vals), 2) if vals else 0.0


def run_capture(name, duration=30, interval=1.0, do_perf=False, perf_groups=None):
    ts = time.strftime("%Y%m%d-%H%M%S")
    run_dir = OUT_DIR / name / ts
    run_dir.mkdir(parents=True, exist_ok=True)

    rails = smc_rails()
    ctx = capture_context()

    c0, ctxt0 = read_cpu_times()
    idle0 = read_idle_times()
    irq0 = read_irq_counts()
    p0, th0 = snapshot_procs_and_threads()

    perf_proc = None
    perf_data = run_dir / "perf.data"
    if do_perf and shutil.which("perf"):
        target_groups = set(perf_groups or ["orb-webkit", "orb-native", "quickshell"])
        pids = [str(pid) for pid, p in p0.items() if p["group"] in target_groups]
        if pids:
            perf_proc = subprocess.Popen(
                ["perf", "record", "-F", "99", "-g", "-p", ",".join(pids), "-o", str(perf_data)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

    sys_samples = []
    soc_samples = []
    t_start = time.monotonic()
    print(f"[m2air-prof] capturing '{name}' for {duration}s (Ctrl+C to stop early)...", flush=True)
    try:
        while True:
            elapsed = time.monotonic() - t_start
            if elapsed >= duration:
                break
            sw, socw = sample_power(rails)
            if sw is not None:
                sys_samples.append(sw)
            if socw is not None:
                soc_samples.append(socw)
            rem = duration - elapsed
            time.sleep(min(interval, max(0.05, rem)))
    except KeyboardInterrupt:
        print("\n[m2air-prof] stopped early, saving partial capture...", flush=True)

    dt = max(0.2, time.monotonic() - t_start)
    if perf_proc is not None:
        perf_proc.terminate()
        try:
            perf_proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            perf_proc.kill()

    c1, ctxt1 = read_cpu_times()
    idle1 = read_idle_times()
    irq1 = read_irq_counts()
    p1, th1 = snapshot_procs_and_threads()

    proc_rows, thread_rows, group_totals = compute_proc_deltas(p0, p1, th0, th1, dt)
    irqs_s = {k: round(max(0, irq1[k] - irq0[k]) / dt, 1) for k in irq1}
    dt_us = dt * 1e6

    summary = {
        "name": name,
        "timestamp": ts,
        "duration_s": round(dt, 2),
        "power_sys_w": round(statistics.mean(sys_samples), 2) if sys_samples else None,
        "power_soc_w": round(statistics.mean(soc_samples), 2) if soc_samples else None,
        "cpu_busy_e_pct": cpu_busy_pct(c0, c1, E_CORES),
        "cpu_busy_p_pct": cpu_busy_pct(c0, c1, P_CORES),
        "deep_idle_e_pct": deep_idle_pct(idle0, idle1, E_CORES, dt_us),
        "deep_idle_p_pct": deep_idle_pct(idle0, idle1, P_CORES, dt_us),
        "ctxt_per_s": round(max(0, ctxt1 - ctxt0) / dt, 1),
        "irqs_per_s": irqs_s,
        "groups": group_totals,
        "context": ctx,
        "top_procs": proc_rows[:20],
        "top_focus_threads": [
            r for r in thread_rows if r["group"] in ("orb-webkit", "orb-native", "quickshell", "hyprland")
        ][:25],
    }

    (run_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (run_dir / "context.json").write_text(json.dumps(ctx, indent=2) + "\n")

    with open(run_dir / "procs.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["pid", "comm", "group", "cpu_pct", "vol_s", "nonvol_s", "rss_mb", "cmdline"])
        w.writeheader()
        w.writerows(proc_rows)

    with open(run_dir / "threads.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["pid", "tid", "pcomm", "tcomm", "group", "cpu_pct", "vol_s", "nonvol_s"])
        w.writeheader()
        w.writerows(thread_rows)

    if perf_data.exists() and shutil.which("perf"):
        try:
            rep = subprocess.run(
                ["perf", "report", "--stdio", "--no-children", "--percent-limit", "1.0", "-i", str(perf_data)],
                capture_output=True,
                text=True,
                timeout=30,
            )
            (run_dir / "perf-report.txt").write_text(rep.stdout)
        except Exception:
            pass

    md = format_capture_md(summary, run_dir)
    (run_dir / "report.md").write_text(md)
    print(md)
    return run_dir, summary


def format_capture_md(s, run_dir):
    pm = s["context"]["power_meta"]
    pwr = f"{s['power_sys_w']} W" if s["power_sys_w"] is not None else "n/a"
    soc = f"{s['power_soc_w']} W" if s["power_soc_w"] is not None else "n/a"
    src = "AC" if pm.get("ac_online") else f"BAT {pm.get('battery_pct')}%"
    bl = f"{pm.get('backlight_pct')}%" if pm.get("backlight_pct") is not None else "n/a"
    iq = s["irqs_per_s"]
    lines = [
        f"## m2air-prof: `{s['name']}` ({s['duration_s']}s, {src}, backlight {bl})",
        f"- **Power**: system `{pwr}`, SoC `{soc}`",
        f"- **CPU**: busy `E {s['cpu_busy_e_pct']}%` / `P {s['cpu_busy_p_pct']}%` | deep-idle `E {s['deep_idle_e_pct']}%` / `P {s['deep_idle_p_pct']}%`",
        f"- **IRQs/s**: total `{iq['irq_total']}` (timer `{iq['timer_irq']}`, IPI `{iq['ipi_call']}`, GPU `{iq['gpu_irq']}`, DCP `{iq['dcp_irq']}`) | ctxt `{s['ctxt_per_s']}/s`",
        "",
        "### Groups",
        "| Group | CPU % | Wakeups/s (vol ctxt) | RSS MB | Procs |",
        "|---|---:|---:|---:|---:|",
    ]
    for g, st in sorted(s["groups"].items(), key=lambda kv: kv[1]["cpu_pct"], reverse=True):
        lines.append(f"| `{g}` | {st['cpu_pct']:.2f}% | {st['vol_s']:.1f} | {st['rss_mb']:.1f} | {st['procs']} |")

    lines += [
        "",
        "### Top Processes",
        "| PID | Process | Group | CPU % | Wakeups/s | RSS MB |",
        "|---:|---|---|---:|---:|---:|",
    ]
    for r in s["top_procs"][:12]:
        lines.append(f"| {r['pid']} | `{r['comm']}` | `{r['group']}` | {r['cpu_pct']:.2f}% | {r['vol_s']:.1f} | {r['rss_mb']:.1f} |")

    lines += [
        "",
        "### Top Orb / WebKit / Quickshell / Hyprland Threads",
        "| PID/TID | Process | Thread | Group | CPU % | Wakeups/s | NonVol/s |",
        "|---|---|---|---|---:|---:|---:|",
    ]
    for r in s["top_focus_threads"][:18]:
        lines.append(
            f"| {r['pid']}/{r['tid']} | `{r['pcomm']}` | `{r['tcomm']}` | `{r['group']}` | {r['cpu_pct']:.2f}% | {r['vol_s']:.1f} | {r['nonvol_s']:.1f} |"
        )
    lines.append(f"\nSaved: `{run_dir}`")
    return "\n".join(lines) + "\n"


def resolve_summary(spec):
    p = Path(spec)
    if p.is_dir() and (p / "summary.json").exists():
        return json.loads((p / "summary.json").read_text())
    if p.is_file():
        return json.loads(p.read_text())
    cand = OUT_DIR / spec
    if cand.is_dir():
        runs = sorted(cand.glob("*/summary.json"))
        if runs:
            return json.loads(runs[-1].read_text())
    sys.exit(f"m2air-prof: cannot find capture summary for '{spec}'")


def format_ab_diff(sa, sb):
    def fmt_d(va, vb, unit="", invert=False):
        if va is None or vb is None:
            return f"{va} -> {vb}"
        d = vb - va
        sign = "+" if d > 0 else ""
        return f"{va:.2f}{unit} -> {vb:.2f}{unit} ({sign}{d:.2f}{unit})"

    lines = [
        f"## A/B Comparison: `{sa['name']}` vs `{sb['name']}`",
        "",
        "| Metric | Baseline -> Experiment (Delta) |",
        "|---|---|",
        f"| System Power | {fmt_d(sa['power_sys_w'], sb['power_sys_w'], ' W')} |",
        f"| SoC Power | {fmt_d(sa['power_soc_w'], sb['power_soc_w'], ' W')} |",
        f"| Deep-Idle E | {fmt_d(sa['deep_idle_e_pct'], sb['deep_idle_e_pct'], '%')} |",
        f"| Deep-Idle P | {fmt_d(sa['deep_idle_p_pct'], sb['deep_idle_p_pct'], '%')} |",
        f"| GPU IRQ/s | {fmt_d(sa['irqs_per_s']['gpu_irq'], sb['irqs_per_s']['gpu_irq'])} |",
        f"| Timer IRQ/s | {fmt_d(sa['irqs_per_s']['timer_irq'], sb['irqs_per_s']['timer_irq'])} |",
        f"| Context switches/s | {fmt_d(sa['ctxt_per_s'], sb['ctxt_per_s'])} |",
        "",
        "### Group Deltas",
        "| Group | CPU % (A -> B) | Wakeups/s (A -> B) |",
        "|---|---|---|",
    ]
    all_groups = sorted(set(sa["groups"]) | set(sb["groups"]))
    for g in all_groups:
        ga = sa["groups"].get(g, {"cpu_pct": 0.0, "vol_s": 0.0})
        gb = sb["groups"].get(g, {"cpu_pct": 0.0, "vol_s": 0.0})
        lines.append(
            f"| `{g}` | {fmt_d(ga['cpu_pct'], gb['cpu_pct'], '%')} | {fmt_d(ga['vol_s'], gb['vol_s'])} |"
        )
    return "\n".join(lines) + "\n"


def cmd_webkit(args):
    p0_all, _ = snapshot_procs_and_threads()
    pids = {pid for pid, p in p0_all.items() if p["group"] in ("orb-webkit", "orb-native")}
    if not pids:
        print("No running Orb / WebKit processes found.")
        return
    print(f"[m2air-prof webkit] sampling {len(pids)} Orb/WebKit processes for {args.duration}s...", flush=True)
    p0, t0 = snapshot_procs_and_threads(pids)
    irq0 = read_irq_counts()
    t_start = time.monotonic()
    time.sleep(args.duration)
    dt = max(0.2, time.monotonic() - t_start)
    p1, t1 = snapshot_procs_and_threads(pids)
    irq1 = read_irq_counts()
    proc_rows, thread_rows, _ = compute_proc_deltas(p0, p1, t0, t1, dt)

    print(f"\nGPU IRQ/s: {(irq1['gpu_irq'] - irq0['gpu_irq']) / dt:.1f} | Timer IRQ/s: {(irq1['timer_irq'] - irq0['timer_irq']) / dt:.1f}")
    print("\n### Orb & WebKit Processes")
    print("| PID | Process | CPU % | Wakeups/s | RSS MB | FDs | ORB_DEBUG / Inspector |")
    print("|---:|---|---:|---:|---:|---:|---|")
    for r in proc_rows:
        pid = r["pid"]
        try:
            fds = len(os.listdir(f"/proc/{pid}/fd"))
        except OSError:
            fds = -1
        dbg = "off"
        try:
            env_raw = Path(f"/proc/{pid}/environ").read_bytes().decode("utf-8", "replace")
            flags = [kv for kv in env_raw.split("\x00") if kv.startswith(("ORB_DEBUG=", "WEBKIT_INSPECTOR", "WEBKIT_SHOW_FPS="))]
            if flags:
                dbg = ", ".join(flags)
        except OSError:
            pass
        print(f"| {pid} | `{r['comm']}` | {r['cpu_pct']:.2f}% | {r['vol_s']:.1f} | {r['rss_mb']:.1f} | {fds} | `{dbg}` |")

    print("\n### Active Threads (CPU >= 0.05% or wakeups >= 2/s)")
    print("| PID/TID | Process | Thread | CPU % | Wakeups/s | NonVol/s |")
    print("|---|---|---|---:|---:|---:|")
    for r in thread_rows[:25]:
        print(f"| {r['pid']}/{r['tid']} | `{r['pcomm']}` | `{r['tcomm']}` | {r['cpu_pct']:.2f}% | {r['vol_s']:.1f} | {r['nonvol_s']:.1f} |")

    print("\nTip — inspect WebKit timers/paints/rAF live with opt-in debug mode:")
    print("  ORB_DEBUG=1 ORB_MULTI_INSTANCE=1 orb   # opens Inspector at http://127.0.0.1:9229")
    print("  # In Inspector console (GTK4 shell): window.__ORB_PROF__.log(5000)")


def scan_qml_hotspots(roots):
    findings = []
    re_timer = re.compile(r"interval\s*:\s*(\d+)")
    re_inf = re.compile(r"(Animation\.Infinite|FrameAnimation|ShaderEffect|layer\.enabled\s*:\s*true)")
    for root in roots:
        root_p = Path(root)
        if not root_p.exists():
            continue
        for qml in sorted(root_p.rglob("*.qml")):
            try:
                lines = qml.read_text(errors="replace").splitlines()
            except OSError:
                continue
            for idx, line in enumerate(lines, 1):
                stripped = line.strip()
                if stripped.startswith("//") or stripped.startswith("*"):
                    continue
                m = re_timer.search(line)
                if m and int(m.group(1)) < 1000:
                    findings.append((str(qml), idx, f"Timer interval={m.group(1)}ms", stripped[:90]))
                m2 = re_inf.search(line)
                if m2:
                    findings.append((str(qml), idx, m2.group(1), stripped[:90]))
    return findings


def cmd_quickshell(args):
    plugins = omarchy_shell_plugins()
    print(f"### Enabled Omarchy Shell Plugins ({len(plugins)})")
    print(", ".join(f"`{p}`" for p in plugins) if plugins else "(none found in ~/.config/omarchy/shell.json)")

    p0_all, _ = snapshot_procs_and_threads()
    qs_pids = {pid for pid, p in p0_all.items() if p["group"] == "quickshell"}
    qml_roots = [real_home() / ".config" / "omarchy" / "plugins"]
    for pid in qs_pids:
        cmd = p0_all[pid]["cmdline"]
        parts = cmd.split()
        for i, tok in enumerate(parts):
            if tok == "-p" and i + 1 < len(parts):
                qml_roots.append(Path(parts[i + 1]))

    findings = scan_qml_hotspots(qml_roots)
    print(f"\n### QML Render / Timer Hotspots ({len(findings)} matches)")
    if findings:
        print("| File:Line | Pattern | Snippet |")
        print("|---|---|---|")
        for path, ln, pat, snip in findings[:35]:
            short = "/".join(Path(path).parts[-3:])
            print(f"| `{short}:{ln}` | `{pat}` | `{snip.replace('|', '/')}` |")
        if len(findings) > 35:
            print(f"... ({len(findings) - 35} more)")

    if not args.scan_only and qs_pids:
        print(f"\n[m2air-prof quickshell] sampling {len(qs_pids)} Quickshell process(es) for {args.duration}s...", flush=True)
        p0, t0 = snapshot_procs_and_threads(qs_pids)
        irq0 = read_irq_counts()
        t_start = time.monotonic()
        time.sleep(args.duration)
        dt = max(0.2, time.monotonic() - t_start)
        p1, t1 = snapshot_procs_and_threads(qs_pids)
        irq1 = read_irq_counts()
        _, thread_rows, _ = compute_proc_deltas(p0, p1, t0, t1, dt)
        print(f"\nGPU IRQ/s: {(irq1['gpu_irq'] - irq0['gpu_irq']) / dt:.1f} | Timer IRQ/s: {(irq1['timer_irq'] - irq0['timer_irq']) / dt:.1f}")
        print("| PID/TID | Thread | CPU % | Wakeups/s | NonVol/s |")
        print("|---|---|---:|---:|---:|")
        for r in thread_rows[:20]:
            print(f"| {r['pid']}/{r['tid']} | `{r['tcomm']}` | {r['cpu_pct']:.2f}% | {r['vol_s']:.1f} | {r['nonvol_s']:.1f} |")

    print("\nTip — log every Qt SceneGraph frame render in real time:")
    print('  QT_LOGGING_RULES="qt.scenegraph.time.renderloop=true" quickshell -n -p /run/current-system/sw/share/omarchy/shell')


def cmd_report(args):
    summaries = sorted(OUT_DIR.glob("*/*/summary.json"), key=lambda p: p.stat().st_mtime, reverse=True)
    if not summaries:
        print(f"No captures yet in {OUT_DIR}")
        return
    print("| Name | Timestamp | Sys W | Deep-Idle E / P | GPU IRQ/s | Timer IRQ/s | Orb+WebKit % | Quickshell % |")
    print("|---|---|---:|---|---:|---:|---:|---:|")
    for sp in summaries[: args.limit]:
        try:
            s = json.loads(sp.read_text())
        except Exception:
            continue
        g = s.get("groups", {})
        orb_cpu = g.get("orb-webkit", {}).get("cpu_pct", 0.0) + g.get("orb-native", {}).get("cpu_pct", 0.0)
        qs_cpu = g.get("quickshell", {}).get("cpu_pct", 0.0)
        pwr = f"{s['power_sys_w']:.2f}" if s.get("power_sys_w") is not None else "n/a"
        print(
            f"| `{s['name']}` | {s['timestamp']} | {pwr} | {s['deep_idle_e_pct']:.1f}% / {s['deep_idle_p_pct']:.1f}% "
            f"| {s['irqs_per_s']['gpu_irq']:.0f} | {s['irqs_per_s']['timer_irq']:.0f} | {orb_cpu:.2f}% | {qs_cpu:.2f}% |"
        )


def main():
    ap = argparse.ArgumentParser(prog="m2air-prof", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_cap = sub.add_parser("capture", help="capture synchronized power, IRQ, process & thread profile")
    p_cap.add_argument("name", help="scenario name (e.g. idle-orb, quickshell-bar)")
    p_cap.add_argument("-d", "--duration", type=int, default=30, help="capture duration in seconds (default: 30)")
    p_cap.add_argument("-i", "--interval", type=float, default=1.0, help="power poll interval in seconds (default: 1.0)")
    p_cap.add_argument("--perf", action="store_true", help="also run perf record on Orb/WebKit/Quickshell PIDs")

    p_ab = sub.add_parser("ab", help="run or compare an A/B profiling experiment")
    p_ab.add_argument("a", nargs="?", help="baseline name (or path with --compare)")
    p_ab.add_argument("b", nargs="?", help="experiment name (or path with --compare)")
    p_ab.add_argument("-d", "--duration", type=int, default=30, help="capture duration per leg (default: 30)")
    p_ab.add_argument("--toggle-cmd", help="shell command to run between A and B")
    p_ab.add_argument("--compare", action="store_true", help="compare two existing captures instead of running new ones")

    p_wk = sub.add_parser("webkit", help="focused Orb + WebKitGTK thread & wakeup profiler")
    p_wk.add_argument("-d", "--duration", type=int, default=10, help="sample duration in seconds (default: 10)")

    p_qs = sub.add_parser("quickshell", help="focused Quickshell thread profiler + QML timer/animation audit")
    p_qs.add_argument("-d", "--duration", type=int, default=10, help="sample duration in seconds (default: 10)")
    p_qs.add_argument("--scan-only", action="store_true", help="only audit QML files without live thread sampling")

    p_rep = sub.add_parser("report", help="markdown table of recent m2air-prof captures")
    p_rep.add_argument("-n", "--limit", type=int, default=20, help="max rows (default: 20)")

    args = ap.parse_args()
    if args.cmd == "capture":
        run_capture(args.name, duration=args.duration, interval=args.interval, do_perf=args.perf)
    elif args.cmd == "ab":
        if not args.a or not args.b:
            sys.exit("m2air-prof ab: specify both A and B")
        if args.compare:
            print(format_ab_diff(resolve_summary(args.a), resolve_summary(args.b)))
        else:
            _, sa = run_capture(args.a, duration=args.duration)
            if args.toggle_cmd:
                print(f"[m2air-prof ab] running toggle command: {args.toggle_cmd}", flush=True)
                subprocess.run(args.toggle_cmd, shell=True, check=False)
                time.sleep(2)
            else:
                input(f"\nApply change for '{args.b}', then press Enter to start capture B... ")
            run_b, sb = run_capture(args.b, duration=args.duration)
            diff_md = format_ab_diff(sa, sb)
            (run_b / "ab-diff.md").write_text(diff_md)
            print(diff_md)
    elif args.cmd == "webkit":
        cmd_webkit(args)
    elif args.cmd == "quickshell":
        cmd_quickshell(args)
    elif args.cmd == "report":
        cmd_report(args)


if __name__ == "__main__":
    main()
