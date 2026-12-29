# A fixed, public CPU workload with a tiny output. Use a unique trial ID
# for a fresh derivation, or repeat the same ID to measure a store hit.
{ pkgs, trial }:
assert builtins.match "[0-9]+" trial != null;
pkgs.runCommand "m2air-build-trial-${trial}" { nativeBuildInputs = [ pkgs.sysbench ]; } ''
  sysbench cpu --threads=4 --time=0 --events=720000 run >&2
  echo 720000 > "$out"
''
