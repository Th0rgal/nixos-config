# Power and efficiency measurement for the m2air: the `m2air-bench` sampler,
# `m2air-prof` thread/IRQ/WebKit/Quickshell profiler, plus profilers and load
# generators its scenarios use. Runbook: docs/power-bench.md.
{ pkgs, ... }:
let
  m2airBench = pkgs.writeShellApplication {
    name = "m2air-bench";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 -I ${../../scripts/m2air-bench.py} "$@"
    '';
  };
  m2airProf = pkgs.writeShellApplication {
    name = "m2air-prof";
    runtimeInputs = [
      pkgs.python3
      pkgs.procps
      pkgs.sysstat
    ];
    text = ''
      exec python3 -I ${../../scripts/m2air-prof.py} "$@"
    '';
  };
in
{
  environment.systemPackages = [
    m2airBench
    m2airProf
    pkgs.sysstat
    pkgs.powertop
    pkgs.perf
    pkgs.bpftrace
    pkgs.fio
    pkgs.iperf3
    pkgs.sysbench
  ];
}
