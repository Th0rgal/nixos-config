# deploy-razr: build the razr system and push it to the phone over adb.
# Wrapped by hosts/common/thomas-user.nix, which sets DEPLOY_RAZR_SCRIPTS
# (this directory) and DEPLOY_RAZR_CTL (fallback copy of sidesystem-ctl).
# DEPLOY_RAZR_FLAKE overrides the checkout that is built and deployed.
#
#   deploy-razr               # controller + orb-locald + system closure, then switch
#   deploy-razr --no-switch   # same, but only copy the closure (no switch)
#   deploy-razr --ctl-only    # only install sidesystem-ctl (no build)
#   deploy-razr --locald-only # only build and push orb-locald
#
# The switch stops the container, points profiles/system and rootfs/sbin/init at
# the new toplevel, and starts the container again only if it was running before.
# The previous generation is kept for rollback.
set -euo pipefail

flake="${DEPLOY_RAZR_FLAKE:-/home/thomas/work/nixos/nixos-config}"
N=/data/local/nixos
R=$N/rootfs
CTL=$N/bin/sidesystem-ctl
DS=$N/bin/droidspaces
port=8911
cache="${XDG_CACHE_HOME:-$HOME/.cache}/deploy-razr/cache"

mode=full
for arg in "$@"; do
  case "$arg" in
    --locald-only) mode=locald ;;
    --ctl-only) mode=ctl ;;
    --no-switch) mode=noswitch ;;
    -h | --help)
      echo "usage: deploy-razr [--no-switch | --ctl-only | --locald-only]"
      exit 0
      ;;
    *)
      echo "deploy-razr: unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

log() { echo "deploy-razr: $*" >&2; }
# Run a command as root on Android (single-quoted for the su -c layer).
asu() { adb shell "su -c '$1'" | tr -d '\r'; }
# Push a local script and run it as root with arguments.
run_script() {
  local src=$1
  shift
  local dst
  dst="/data/local/tmp/deploy-razr-$(basename "$src")"
  adb push "$src" "$dst" >/dev/null
  asu "sh $dst $*; rc=\$?; rm -f $dst; exit \$rc"
}
container_running() { asu "$DS pid --name=razr >/dev/null 2>&1 && echo yes || echo no" | grep -q yes; }

[ "$(adb get-state 2>/dev/null || true)" = device ] || {
  log "no adb device connected"
  exit 1
}

install_ctl() {
  # Prefer the checkout (same source as the system build); fall back to the packaged copy.
  local src=$flake/hosts/razr/android/sidesystem-ctl sha
  [ -f "$src" ] || src=$DEPLOY_RAZR_CTL
  sha=$(sha256sum "$src" | cut -d' ' -f1)
  log "installing sidesystem-ctl ${sha:0:12} from $src..."
  adb push "$src" /data/local/tmp/deploy-razr-ctl.new >/dev/null
  run_script "$DEPLOY_RAZR_SCRIPTS/install-ctl.sh" /data/local/tmp/deploy-razr-ctl.new "$sha" >&2
}

if [ "$mode" = ctl ]; then
  install_ctl
  exit 0
fi

log "building razr toplevel..."
toplevel=$(nix build --no-link --print-out-paths "$flake#nixosConfigurations.razr.config.system.build.toplevel")
log "built $toplevel"

orb_core=$(nix-store -qR "$toplevel" | grep -E 'orb-core-[0-9.]+$' | head -n 1 || true)
if ! container_running; then
  [ "$mode" = locald ] && { log "container is stopped; start it to push orb-locald"; exit 1; }
  log "container stopped; skipping the orb-locald push"
elif [ -n "$orb_core" ] && [ -x "$orb_core/bin/orb-locald" ]; then
  log "pushing orb-locald..."
  adb push "$orb_core/bin/orb-locald" /data/local/tmp/orb-locald >/dev/null
  asu "$CTL orb-locald stop; cat /data/local/tmp/orb-locald | $DS --name=razr run /bin/sh -c \"mkdir -p /home/thomas/.local/opt/orb-nightly/core/bin && cat > /home/thomas/.local/opt/orb-nightly/core/bin/orb-locald && chmod 755 /home/thomas/.local/opt/orb-nightly/core/bin/orb-locald && chown -R thomas:users /home/thomas/.local/opt\" && $CTL orb-locald start; rm -f /data/local/tmp/orb-locald" >&2
fi
if [ "$mode" = locald ]; then
  exit 0
fi

install_ctl

if asu "test -x $R$toplevel/init && echo present" | grep -q present; then
  log "closure already on the phone"
else
  log "exporting the closure to $cache..."
  mkdir -p "$cache"
  nix copy --to "file://$cache?compression=zstd" "$toplevel"

  server_pid=""
  cleanup() {
    [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null || true
    adb reverse --remove "tcp:$port" >/dev/null 2>&1 || true
  }
  trap cleanup EXIT
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$cache" >/dev/null 2>&1 &
  server_pid=$!
  adb reverse "tcp:$port" "tcp:$port" >/dev/null

  was_running=no
  container_running && was_running=yes
  if [ "$was_running" = no ]; then
    log "starting the container for the import..."
    asu "$CTL container start" >/dev/null
  fi
  adb push "$DEPLOY_RAZR_SCRIPTS/import.sh" /data/local/tmp/deploy-razr-import.sh >/dev/null
  asu "cp /data/local/tmp/deploy-razr-import.sh $R/var/tmp/deploy-razr-import.sh; rm -f /data/local/tmp/deploy-razr-import.sh $R/var/tmp/deploy-razr-import.rc"
  # Wait for the container to accept commands, then launch the import detached.
  for _ in $(seq 1 40); do
    asu "$DS --name=razr run /bin/true >/dev/null 2>&1 && echo ok" | grep -q ok && break
    sleep 3
  done
  asu "$DS --name=razr run /bin/sh -c \"setsid nohup /bin/sh /var/tmp/deploy-razr-import.sh $toplevel >/dev/null 2>&1 &\"" >/dev/null
  log "importing the closure on the phone (log: $R/var/tmp/deploy-razr-import.log)..."
  rc=""
  for _ in $(seq 1 720); do
    rc=$(asu "cat $R/var/tmp/deploy-razr-import.rc 2>/dev/null" || true)
    [ -n "$rc" ] && break
    sleep 10
  done
  asu "tail -n 3 $R/var/tmp/deploy-razr-import.log" >&2
  if [ "$was_running" = no ] && [ "$mode" = noswitch ]; then
    asu "$CTL container stop" >/dev/null
  fi
  if [ "$rc" != 0 ]; then
    log "import failed (rc=${rc:-timeout}); the phone still runs its previous system"
    exit 1
  fi
fi

if [ "$mode" = noswitch ]; then
  log "done (closure on the phone, not switched: $toplevel)"
  exit 0
fi

was_running=no
container_running && was_running=yes
if [ "$was_running" = yes ]; then
  log "stopping the container to switch..."
  asu "$CTL desktop stop >/dev/null 2>&1; $CTL container stop" >/dev/null
fi
run_script "$DEPLOY_RAZR_SCRIPTS/activate.sh" "$toplevel" >&2
if [ "$was_running" = yes ]; then
  log "starting the container again..."
  asu "$CTL container start" >/dev/null
  sleep 10
  current=$(asu "$DS --name=razr run /bin/sh -c \"readlink /run/current-system\"" | tail -n 1)
  if [ "$current" = "$toplevel" ]; then
    log "verified: container runs $toplevel"
  else
    log "warning: container reports ${current:-nothing} instead of $toplevel"
    exit 1
  fi
else
  log "container left stopped; the new system boots on next start"
fi
log "done ($toplevel)"
