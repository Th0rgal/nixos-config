#!/bin/sh
set -eu
base_dir="$(dirname "$0")"
controller="$base_dir/android/sidesystem-ctl"
host_ctl="$base_dir/linfer-razr-ctl.sh"
deploy_script="$base_dir/android/deploy/deploy-linfer-razr.sh"

sh -n "$controller"
sh -n "$host_ctl"
bash -n "$deploy_script"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^resolve_host_linfer_ctl() {/,/^}/p' "$controller" > "$tmp/host_ctl"
. "$tmp/host_ctl"
sed -n '/^ensure_local_inference() {/,/^}/p' "$controller" > "$tmp/local_inf"
. "$tmp/local_inf"
sed -n '/^ensure_bonsai_proxy() {/,/^}/p' "$controller" > "$tmp/proxy"
. "$tmp/proxy"
sed -n '/^linfer_android_binds() {/,/^}/p' "$controller" > "$tmp/binds"
. "$tmp/binds"

MNT_DIR="$tmp/root"
BASE_DIR="$tmp/base"
mkdir -p "$MNT_DIR/etc/sidesystem" "$BASE_DIR/bin"
test -z "$(linfer_android_binds)"
ln -s /etc/static/sidesystem/lean-infer "$MNT_DIR/etc/sidesystem/lean-infer"
test "$(linfer_android_binds)" = '--bind=/system:/system:ro --bind=/vendor:/vendor:ro --bind=/apex:/apex:ro'

DROIDSPACES_BIN=stub
CONTAINER_NAME=fixture
CONTAINER_USER=fixture
stub() { echo called >> "$tmp/trace"; }
listening=0
bonsai_proxy_listening() { test "$listening" -eq 1; }
services_probe() { test "$1" = 'test ! -e /etc/sidesystem/lean-infer' && test "$mode" = legacy; }

for mode in linfer unavailable; do
    ensure_bonsai_proxy
    test ! -f "$tmp/trace"
done
mode=legacy
ensure_bonsai_proxy
test "$(wc -l < "$tmp/trace")" -eq 2

# Verify ensure_local_inference prefers Android-host linfer-razrd when installed
rm -f "$tmp/trace"
cat > "$tmp/fake-razrd" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$tmp/fake-razrd"
cat > "$tmp/fake-linfer-ctl.sh" <<EOF
#!/bin/sh
echo "host_\$1" >> "$tmp/host_trace"
listening=1
EOF
chmod +x "$tmp/fake-linfer-ctl.sh"

LINFER_DAEMON_BIN="$tmp/fake-razrd"
LINFER_HOST_CTL="$tmp/fake-linfer-ctl.sh"
mode=linfer
ensure_local_inference
test "$(cat "$tmp/host_trace")" = "host_start"
test ! -f "$tmp/trace"
echo 'Controller launch guard passed'
