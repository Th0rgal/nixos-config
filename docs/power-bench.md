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
  Check each boot and workload separately before attributing a residency change.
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

## Phase two trials on the J413

Use a quiet session. Keep brightness, keyboard light, radio state, dock,
power source and test content fixed. Use the same input files on each pass.
Run A/B then B/A at least three times with a cooldown. Record completed work
and latency alongside joules. Reject interrupted trials, AC transitions,
changes in effective profile and thermal throttling. Use generic scenario
labels only. The Linux benchmark omits command arguments and maps processes
outside its allowlist to "other". Keep raw results private.

| Trial | Protocol |
|---|---|
| Idle | Run `m2air-bench sample idle` after two minutes without input. Repeat separately after automatic blanking. |
| Reading | Use `m2air-bench sample reading` on a fixed offline document, advancing one page per minute. Test 40%, 60%, 100% in alternating order. |
| Browsing | Run `m2air-bench sample browsing` over the same cached page sequence and scroll cadence with one browser at a time. |
| Video | Use `m2air-bench sample video` on the same local ten-minute H.264 clip. Record dropped frames and verify decode path separately. |
| Coding | Run `m2air-bench sample coding` during the same offline edit, search and diagnostic sequence. Record latency to first diagnostics. |
| Compilation | Use `m2air-bench exec compile -- nix build --rebuild --no-link --builders "" .#m2air-power` inside Omarchnix after warming inputs. |
| Missions | Run `m2air-bench sample mission` during an already active mission. Compare visible and hidden windows separately, matching stream and network activity. Do not pause delivery. |
| Sleep | Save work first. Only with approval, compare three voluntary suspend cycles per dock state, then overnight. Check boot IDs, wake reason, suspend failures and measured discharge in `sudo m2air-sleep history`. |

For local versus configured remote Nix builder crossover, run
`scripts/m2air-build-trial.sh local 101` and
`scripts/m2air-build-trial.sh remote 102`. Use a fresh numeric ID for each
build. Reusing an ID measures a store hit. The synthetic fixed CPU task
measures dispatch, input transfers and a tiny result. Measure a representative
real closure and network bytes separately before changing routing.
Remote trials deliberately fail if no trusted remote builder is available.
Regular builds retain normal local fallback.

Add `m2air-menu-idle` to the variant loop above to compare menu with TEO.
For a separate Aurora 7.4 evaluation, use the following build-only command.
It overrides an entire platform input, so review the closure and unrelated
driver changes before considering activation.

```bash
nix build --no-link --no-write-lock-file --print-out-paths \
  --override-input omarchnix/nixos-aurora github:aurora-silicon/nixos-aurora/1f71e519bc5e8fd99b2ed8d08c3209e0ffc4d8af \
  .#nixosConfigurations.m2air.config.system.build.toplevel
```

Check `/sys/power/mem_sleep`, the device tree and the bound apple-sleep
driver before testing. A kernel config flag alone does not establish support.
Never force deep mode as a workaround for missing device support.

### Temporary profile trial

Run `python3 scripts/m2air-adaptive.py` for one read-only recommendation.
Use `--apply --minutes 10` for a supervised trial starting in Balanced on
battery. The trial uses only the existing profile writer and is not installed
as another daemon. After a quiet two-minute window it tries Saver, or
Endurance at 27–40% charge, on fixed-online M2 systems only. A load burst
returns to Balanced on the next sample. Charging, stale data, manual changes
or the low-charge band end the trial. It does not change saved preferences.
Keep it in the foreground. Ctrl-C restores Balanced if the trial still owns
the active profile. After an abnormal termination run
`omarchy-powerprofiles-set --ephemeral battery balanced` if needed.
These thresholds are experimental. Measure responsiveness before promotion.

Run `python3 scripts/m2air-sleep-check.py` before a kernel trial. It compares
the booted J413 DTBs with the live tree, driver binding and supported modes.
An optional privileged read can compare the ESP boot.bin with the booted
generation's packaged Stage 2. A null result means unavailable. A mismatch
can reflect a deliberately retained image. It does not prove which firmware
or device tree the bootloader selected. Never write the ESP from this test.
See Omarchnix DR-19 and the M2 recovery runbook before any Stage 2 change.

## Phase three controlled display trials

Use the Phase 3 collector. Earlier records lack USB and keyboard state
and are ineligible. Run from this checkout. Previewing a randomized order
or running the synthetic tests leaves the display alone.

```bash
python3 scripts/m2air-trials.py curve
python3 scripts/test-m2air-trials.py
```

Reserve a supervised window of at least 32 minutes. Wait for a session
with no USB peripherals or power export, one lit internal display and
stable discharge or AC at the charge cap. Keep ambient light, keyboard
brightness, profile and radios fixed. Use a static screen. Close no active
work for the trial. Postpone it if CPU, GPU or network load is changing.

Only after coordinating the sweep, record `m2air-light status` and the
current brightness. Select `m2air-light manual` and
`m2air-light keyboard-manual`. Wait 90 seconds for stable telemetry.
Use a private directory outside the checkout for the report.

```bash
umask 077
mkdir -p ~/.local/state/m2air-trials
python3 scripts/m2air-trials.py curve --apply > ~/.local/state/m2air-trials/curve-$(date +%s).json
```

Enter confirms each 90-second step. Do not queue keypresses. The panel
visits 10, 20, 30, 40, 60, 80 and 100% in shuffled order for three rounds.
The first 15 seconds of each step settle before measurement. Ctrl-C stops
the sweep. The script restores the initial level while it still owns the
lit panel and yields to idle dimming and outside changes. It never inhibits
locking or sleep. After an interruption check brightness manually. Restore
only previously automatic channels with `m2air-light auto` and/or
`m2air-light keyboard-auto`.

Each curve entry reports whole-system watts and its paired difference
from 10% in the same round. The script rejects unmatched heatpipe and GPU
power, CPU activity, battery temperatures or changing controls. These
checks reduce confounding but cannot isolate a physical panel rail.
Do not add heatpipe and GPU readings or subtract them from system power.
Rerun the whole experiment after an invalid trial.

### Comparing fixed-duration workloads

For the same reading, browsing, video, coding or mission protocol above,
record start and end Unix seconds with `date +%s`. Choose 3–8 independent,
nonoverlapping A/B pairs of equal duration (prefer 600 seconds). Alternate
order, leaving a cooldown between windows. Always supply A first even when
measured second. Substitute actual epochs in this example.

```bash
python3 scripts/m2air-trials.py compare \
  --pair "$a1_start:$a1_end" "$b1_start:$b1_end" \
  --pair "$a2_start:$a2_end" "$b2_start:$b2_end" \
  --pair "$a3_start:$a3_end" "$b3_start:$b3_end"
```

The comparison reads local SQLite samples, checks power, profile, CPU
caps, peripherals, display and keyboard levels, and requires one revision
per side. Check workload identity, latency, throughput and thermal state
separately. For varying completion times compare energy per completed task
with `m2air-bench exec` instead. Sampled Wh covers only observed intervals.
Both commands use approximate paired Student t 95% intervals for differences
across rounds or workload pairs. These intervals assume independent pairs,
are per comparison, and do not account for systematic bias or correlated
background activity. Treat three rounds as exploratory.

### Power controls and build placement

After activation check both services with
`systemctl --user is-active m2air-light m2air-telemetry`.
A mode of auto in `m2air-light status` alone does not establish that
the daemon is running. To learn a correction select `m2air-light manual`,
set a comfortable level with the panel awake and run `m2air-light learn`.
Corrections are bounded to 25 points and saved separately for AC and
battery. Use `m2air-light offset 0` to clear both. Learning never uses idle
dimming as training data. The optional profile trial now counts suspended
time toward its deadline, checks each interval and uses a three-point
exit band around the Endurance transition.

Run `scripts/m2air-build-trial.sh local 201 lean` and
`scripts/m2air-build-trial.sh spark 202 lean` on AC first. The spark
trial uses the NixOS machine list only. Check it names just the intended
Spark and verify builder identity in the Nix log before attributing results.
Use rust for App Nap, app for the power package and its tests, or cpu
for the synthetic control. The remote mode permits all configured builders.
Remote trials deliberately disallow a local build. They do not change
normal rebuild fallback. Use fresh IDs, then repeat IDs to measure cache hits.
Reject mixed power states and failed or interrupted runs. Link counter deltas
include other network traffic. Neither those nor closure sizes measure
the exact stream sent by Nix. Avoid extrapolating from a tiny cached output
to a cold system rebuild.

### Stage 2 provenance

`python3 scripts/m2air-sleep-check.py` compares the live chosen stage 2
property with the unique Aura marker in the booted package and checks
for exact J413 DTB bytes in that package. Missing or ambiguous versions
are unknown. The loaded version, packaged image and current ESP contents
are three distinct observations. An unreadable ESP is unknown. A mismatch
is a reason to arrange a supervised firmware review and recovery plan.
Do not automatically replace boot.bin or enable deep sleep.
