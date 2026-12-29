#!/usr/bin/env bash
# Run from the checkout. Remote-only forces an honest failure if no builder is available.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  local) opts=(--builders "" --max-jobs 1) ;;
  remote) opts=(--max-jobs 0) ;;
  *) echo "usage: $0 local|remote NUMERIC_TRIAL_ID" >&2; exit 2 ;;
esac
[[ ${2:-} =~ ^[0-9]+$ ]] || exit 2
export M2_TRIAL_ID="$2"
exec python3 scripts/m2air-bench.py exec "build-$1" -- \
  nix build --no-link --no-write-lock-file "${opts[@]}" --impure --expr '
  let
    f = builtins.getFlake (toString ./.);
    pkgs = f.inputs.nixpkgs.legacyPackages.aarch64-linux;
  in import ./scripts/m2air-build-trial.nix { inherit pkgs; trial = builtins.getEnv "M2_TRIAL_ID"; }'
