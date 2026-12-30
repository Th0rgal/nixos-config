#!/usr/bin/env bash
# deploy-linfer-razr.sh — Push the relocatable Android-host /data/local/linfer daemon
# and Razr-calibrated Qwen4-35B-A3B-Uncensored-Heretic-v3 bundle directly to Razr 60 Ultra
# over ADB, restart linfer-razrd (:8090, --lazy-load --idle-unload-sec 180), and verify /health.
#
# Does NOT require booting or touching the SideSystem NixOS container.
set -euo pipefail

SCRIPT_DIR="$(CDPATH="" cd -- "$(dirname -- "$0")" && pwd -P)"
REPO_ROOT="$(CDPATH="" cd -- "$SCRIPT_DIR/../../../.." && pwd -P)"
CTL_SRC="$REPO_ROOT/hosts/razr/linfer-razr-ctl.sh"

MODELS_SRC_DIR="${LINFER_MODELS_SRC_DIR:-/var/lib/spark-admin/models/heretic-v3-razr}"
BUNDLE_TAR="${LINFER_BUNDLE_TAR:-$MODELS_SRC_DIR/linfer-razr-host-out/linfer-razr-host.tar.zst}"
ANDROID_SERIAL_ARG=()
if [ -n "${ANDROID_SERIAL:-}" ]; then
  ANDROID_SERIAL_ARG=(-s "$ANDROID_SERIAL")
fi

FORCE_MODELS=0
SKIP_MODELS=0
for arg in "$@"; do
  case "$arg" in
    --force-models) FORCE_MODELS=1 ;;
    --skip-models|--bin-only) SKIP_MODELS=1 ;;
    --bundle=*) BUNDLE_TAR="${arg#--bundle=}" ;;
    --models-dir=*) MODELS_SRC_DIR="${arg#--models-dir=}" ;;
    -h|--help)
      cat <<'EOF'
Usage: deploy-linfer-razr.sh [--bin-only | --force-models] [--bundle=PATH] [--models-dir=DIR]

Deploys:
  1. Relocatable /data/local/linfer Android-host bundle (linfer-serve + Turnip KGSL + CDSP v79)
  2. /data/local/linfer/bin/linfer-razr-ctl.sh (+ /data/adb/modules/razr-omarchnix/linfer-razr-ctl.sh)
  3. /data/local/models/linfer/{heretic-v3-razr-hq23-had64.linfer,heretic-v3.engram,tiktoken.model}
and restarts Android-host linfer-razrd on 127.0.0.1:8090 (--lazy-load --idle-unload-sec 180).
EOF
      exit 0
      ;;
    *)
      echo "deploy-linfer-razr.sh: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

adb_cmd() {
  adb "${ANDROID_SERIAL_ARG[@]}" "$@"
}

asu() {
  adb_cmd shell "su -c '$1'" | tr -d '\r'
}

log() {
  printf '[deploy-linfer-razr] %s\n' "$*" >&2
}

if [ "$(adb_cmd get-state 2>/dev/null || true)" != "device" ]; then
  log "ERROR: no ADB device connected (expected Razr 60 Ultra ZY22MPNPWH)."
  exit 1
fi

if [ ! -f "$BUNDLE_TAR" ]; then
  log "Building relocatable aarch64 Razr host bundle via Nix..."
  out_path="$(nix build --no-link --print-out-paths "$REPO_ROOT#nixosConfigurations.razr.pkgs.lean-infer.razrHostBundle")"
  BUNDLE_TAR="$out_path/linfer-razr-host.tar.zst"
fi

[ -f "$BUNDLE_TAR" ] || { log "ERROR: bundle archive not found: $BUNDLE_TAR"; exit 1; }
[ -f "$CTL_SRC" ] || { log "ERROR: controller script not found: $CTL_SRC"; exit 1; }

log "Stopping running linfer-razrd (if active) before atomic binary swap..."
asu "if [ -x /data/local/linfer/bin/linfer-razr-ctl.sh ]; then sh /data/local/linfer/bin/linfer-razr-ctl.sh stop >/dev/null 2>&1 || true; fi" >/dev/null || true

log "Pushing relocatable host bundle ($BUNDLE_TAR) -> /data/local/linfer ..."
zstd -dc "$BUNDLE_TAR" | adb_cmd shell "su -c 'mkdir -p /data/local && rm -rf /data/local/linfer.new && mkdir -p /data/local/linfer.new && tar -C /data/local/linfer.new --strip-components=1 -xf - && rm -rf /data/local/linfer && mv /data/local/linfer.new /data/local/linfer && chown -R root:root /data/local/linfer && chmod -R a+rX /data/local/linfer && chmod 0755 /data/local/linfer/bin/* /data/local/linfer/libexec/*'"

log "Installing linfer-razr-ctl.sh controller..."
adb_cmd push "$CTL_SRC" /data/local/tmp/linfer-razr-ctl.sh >/dev/null
asu "install -m 0755 /data/local/tmp/linfer-razr-ctl.sh /data/local/linfer/bin/linfer-razr-ctl.sh 2>/dev/null || (cp /data/local/tmp/linfer-razr-ctl.sh /data/local/linfer/bin/linfer-razr-ctl.sh && chmod 0755 /data/local/linfer/bin/linfer-razr-ctl.sh); if [ -d /data/adb/modules/razr-omarchnix ]; then cp /data/local/linfer/bin/linfer-razr-ctl.sh /data/adb/modules/razr-omarchnix/linfer-razr-ctl.sh && chmod 0755 /data/adb/modules/razr-omarchnix/linfer-razr-ctl.sh; fi; rm -f /data/local/tmp/linfer-razr-ctl.sh"

if [ "$SKIP_MODELS" -eq 0 ]; then
  asu "mkdir -p /data/local/models/linfer && chmod 0755 /data/local/models /data/local/models/linfer"
  for fname in tiktoken.model heretic-v3-razr-hq23-had64.linfer heretic-v3.engram; do
    src="$MODELS_SRC_DIR/$fname"
    if [ ! -e "$src" ]; then
      log "ERROR: missing model artifact $src"
      exit 1
    fi
    src_real="$(readlink -f "$src")"
    local_bytes="$(stat -c %s "$src_real")"
    remote_dst="/data/local/models/linfer/$fname"
    remote_bytes="$(asu "stat -c %s '$remote_dst' 2>/dev/null || echo 0" | tr -dc '0-9')"
    if [ "$FORCE_MODELS" -eq 0 ] && [ "$remote_bytes" = "$local_bytes" ] && [ "$local_bytes" != "0" ]; then
      log "Model $fname already present on UFS 4.0 ($local_bytes bytes); skipping push."
      continue
    fi
    log "Pushing $fname ($local_bytes bytes) -> $remote_dst ..."
    adb_cmd push "$src_real" "$remote_dst"
    asu "chmod 0644 '$remote_dst'"
  done
fi

log "Starting Android-host linfer-razrd on 127.0.0.1:8090 (--lazy-load --idle-unload-sec 180)..."
asu "sh /data/local/linfer/bin/linfer-razr-ctl.sh restart"

log "Verifying http://127.0.0.1:8090/health on device..."
asu "sh /data/local/linfer/bin/linfer-razr-ctl.sh health"
log "Deployment complete."
