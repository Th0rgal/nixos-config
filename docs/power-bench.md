# Power benchmark: Linux vs macOS on the m2air

`m2air-bench` (Linux, [`scripts/m2air-bench.py`](../scripts/m2air-bench.py)) and
`macos-bench.sh` (macOS, [`scripts/macos-bench.sh`](../scripts/macos-bench.sh)) sample the
same SMC system-load rail, so watts per scenario compare directly. Both write a CSV and a
JSON summary per run and print a markdown table with `report`.

- Linux results: `~/.local/share/m2air-bench/`
- macOS results: `~/m2air-bench-macos/`

## Ground rules

Run every scenario the same way on both systems, or the ratio means nothing.

- Unplugged, battery between 40% and 85%.
- Display brightness at maximum on both (the only setting that matches without a light
  meter), keyboard backlight off, True Tone and auto-brightness off on macOS.
- Same Wi-Fi network, Bluetooth on, nothing connected over USB.
- Wait two minutes after login before the first run.
- Ten minutes per scenario unless stated.

## Scenarios

| # | Name | What to do | Linux | macOS |
| :-- | :-- | :-- | :-- | :-- |
| 1 | `idle-fresh` | Fresh login, no apps, hands off | `m2air-bench sample idle-fresh` | `./macos-bench.sh sample idle-fresh` |
| 2 | `idle-display-off` | Same, panel blanked, 5 min | `m2air-bench display-off` | `./macos-bench.sh sample idle-display-off 300` after `pmset displaysleepnow` |
| 3 | `session` | Usual apps open (Claude, browser, Telegram), hands off | `m2air-bench sample session` | `./macos-bench.sh sample session` |
| 4 | `video` | 1080p video, fullscreen, in the browser | `m2air-bench sample video` | `./macos-bench.sh sample video` |
| 5 | `cpu-multi` | 8-thread CPU load, 60 s | `m2air-bench exec cpu-multi -- sysbench cpu --threads=8 --time=60 run` | `./macos-bench.sh exec cpu-multi -- sysbench cpu --threads=8 --time=60 run` |
| 6 | `cpu-single` | 1-thread CPU load, 60 s | same with `--threads=1` | same with `--threads=1` |
| 7 | `disk` | 1 GiB random read/write | `m2air-bench exec disk -- fio --name=rw --rw=randrw --bs=4k --size=1g --runtime=60 --time_based --filename=$HOME/fio.tmp` | same command |
| 8 | `sleep` | Lid closed for 8 h | `m2air-bench sleep` | `./macos-bench.sh sleep` before and after |

On macOS, `brew install sysbench fio` provides the load generators. Scenarios 5 to 7 also
give a performance figure (events per second, IOPS) to compare alongside the energy.

## Reading the Linux output

- **system power**: whole-machine draw from the SMC, valid on AC and on battery.
- **deep idle E/P**: share of wall time each cluster spent in the `CPU PD` idle state.
  The efficiency cores sitting near 0% is the main known defect.
- **interrupts**: `IPI call` and `timer` rates show what keeps cores awake; `GPU` and
  `display` rates show how often the compositor renders.
- **top CPU**: per-program CPU over the run, as a percentage of one core.

For deeper digging the host also installs `m2air-prof`, `sysstat` (`pidstat`), `powertop`,
`perf`, `bpftrace`, `fio`, `iperf3` and `sysbench`
([`hosts/m2air/bench.nix`](../hosts/m2air/bench.nix)).

## Real-world profiling (`m2air-prof` & `ORB_DEBUG=1`)

`m2air-prof` ([`scripts/m2air-prof.py`](../scripts/m2air-prof.py)) attributes SMC power,
`CPU PD` deep-idle loss, and GPU/timer interrupts down to exact processes, threads
(`voluntary_ctxt_switches/s` = wakeups/s), Orb/WebKit processes, and Quickshell QML plugins:

```bash
# Synchronized power + IRQ + process/thread capture (add --perf for perf.data + report)
m2air-prof capture baseline -d 30

# A/B comparison (automated or interactive, or --compare on two existing runs)
m2air-prof ab with-orb without-orb -d 30
m2air-prof ab --compare with-orb without-orb

# Focused diagnostics
m2air-prof webkit -d 10        # Orb + WebKitWebProcess/NetworkProcess threads & wakeups/s
m2air-prof quickshell -d 10    # Quickshell threads + QML Timer/Animation.Infinite/ShaderEffect audit
m2air-prof report              # Markdown summary of recent captures
```

For WebKit/Orb DOM, `requestAnimationFrame`, SSE, and paint debugging, launch Orb with
opt-in debug mode (zero overhead when unset):

```bash
ORB_DEBUG=1 ORB_MULTI_INSTANCE=1 orb            # enables WebKit Inspector at http://127.0.0.1:9229
ORB_DEBUG=1 ORB_DEBUG_FPS=1 orb                 # also enables WEBKIT_SHOW_FPS=1
# In GTK4 shell Inspector console: window.__ORB_PROF__.log(5000)
```

## Results

Paste `m2air-bench report` and `./macos-bench.sh report` output here after each round,
with the date and the kernel or macOS version.

## Continuous observations and experiments

The M2 configuration starts the Omarchnix per-user sampler after activation.
Run `m2air-power report --since 7d`, `m2air-power dashboard --open` and
`omarchnix-m2-profile status`. Store diagnostic snapshots outside Git.
For a temporary stop use `systemctl --user stop m2air-telemetry`.
A login refreshes the shell environment after switching. The preview
collector, if installed during development, yields to the system unit.

Use the SMC system rail for both AC and battery. Compare it to the battery
energy drop only during stable discharge. Report display state, profile,
temperature, workload, build activity, coverage, sample count and variance.
Treat Heatpipe Power as a rail and voluntary switches as proxies, never
direct energy attribution or a count of physical wakeups. Use the private
sampler for unattended collection. Interactive debugging tools can capture
additional process context. Do not share raw diagnostic files.

For a fixed task-local affinity comparison run from this checkout:

```bash
python3 scripts/m2air-placement.py --rounds 3 --events 180000
```

The masks restrict a low-priority four-thread workload to 4E, 4E+1P
or 4E+4P. Other tasks keep their normal placement. This is not a physical
core-offlining test. Compare total Wh for equal completed work, latency and
throughput. Repeat when the system is otherwise idle. Avoid switching
profiles or connecting power during a trial.

Build opt-in variants without changing the bootloader:

```bash
for variant in m2air m2air-normal-ticks m2air-lazy-rcu m2air-lazy-normal; do
  nix build --no-link --print-out-paths ".#nixosConfigurations.$variant.config.system.build.toplevel"
done
```

Keep a known-good boot generation. Test one change per boot in a maintenance
window. Record each boot ID, kernel store path, effective tick mask and RCU
configuration. Compare unchanged workload, screen, AC and network conditions.
The normal tick experiment reuses the same kernel binary, so compare those
generations by system path. Test voluntary suspend only after saving work.
Keep freeze as the default. Check Aurora issue 7130 before any deep sleep
experiment, especially with a USB-C display and power attached. Document
failures, boot IDs and external device state before any upstream report.
