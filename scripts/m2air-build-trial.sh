#!/usr/bin/env bash
# Use a unique numeric ID for a fresh derivation, or repeat it for a store hit.
# The Spark option uses only the NixOS machine list, without extra builders.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  local) opts=(--builders "" --max-jobs 1) ;;
  remote) opts=(--max-jobs 0) ;;
  spark) opts=(--builders @/etc/nix/machines --max-jobs 0) ;;
  *) echo "usage: $0 local|remote|spark NUMERIC_TRIAL_ID [cpu|lean|rust|app]" >&2; exit 2 ;;
esac
[[ ${2:-} =~ ^[0-9]+$ ]] || exit 2
export M2_TRIAL_ID="$2" M2_WORKLOAD="${3:-cpu}"
case "$M2_WORKLOAD" in cpu|lean|rust|app) ;; *) exit 2 ;; esac

# Physical links only. These deltas include concurrent traffic and exclude
# loopback and tunnel interfaces to avoid double counting.
declare -A before
for f in /sys/class/net/*/statistics/{rx,tx}_bytes; do
  [[ -e ${f%/statistics/*}/device && -r $f ]] || continue
  before[$f]=$(<"$f")
done
out=$(mktemp -d)
trap 'rm -f "$out/result"; rmdir "$out"' EXIT
python3 scripts/m2air-bench.py exec -i 0.5 "build-$1-$M2_WORKLOAD" -- \
  nix build --out-link "$out/result" --no-write-lock-file "${opts[@]}" --impure --expr '
  let
    f = builtins.getFlake (toString ./.);
    pkgs = f.inputs.nixpkgs.legacyPackages.aarch64-linux;
  in import ./scripts/m2air-build-trial.nix {
    inherit pkgs;
    inherit (f.inputs) omarchnix;
    trial = builtins.getEnv "M2_TRIAL_ID";
    workload = builtins.getEnv "M2_WORKLOAD";
  }'
for f in "${!before[@]}"; do
  [[ -r $f ]] || continue
  delta=$(( $(<"$f") - before[$f] ))
  if ((delta >= 0)); then
    echo "  link ${f#/sys/class/net/} delta $delta (all traffic)"
  fi
done
# Uncompressed NAR sizes, not bytes transmitted. Remote inputs and result
# dependencies may already be available on either host.
nix path-info --json --size --closure-size "$out/result" |
  jq -r '.[] | "  output NAR \(.narSize) bytes, closure \(.closureSize) bytes"'
