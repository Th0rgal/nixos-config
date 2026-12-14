#!/bin/sh
set -eu
controller="$(dirname "$0")/android/sidesystem-ctl"
sh -n "$controller"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^ensure_bonsai_proxy() {/,/^}/p' "$controller" > "$tmp/proxy"
. "$tmp/proxy"
sed -n '/^linfer_android_binds() {/,/^}/p' "$controller" > "$tmp/binds"
. "$tmp/binds"
MNT_DIR="$tmp/root"
mkdir -p "$MNT_DIR/etc/sidesystem"
test -z "$(linfer_android_binds)"
ln -s /etc/static/sidesystem/lean-infer "$MNT_DIR/etc/sidesystem/lean-infer"
test "$(linfer_android_binds)" = '--bind=/system:/system:ro --bind=/vendor:/vendor:ro --bind=/apex:/apex:ro'
DROIDSPACES_BIN=stub
CONTAINER_NAME=fixture
CONTAINER_USER=fixture
stub() { echo called >> "$tmp/trace"; }
bonsai_proxy_listening() { return 1; }
services_probe() { test "$1" = 'test ! -e /etc/sidesystem/lean-infer' && test "$mode" = legacy; }
for mode in linfer unavailable; do
    ensure_bonsai_proxy
    test ! -f "$tmp/trace"
done
mode=legacy
ensure_bonsai_proxy
test "$(wc -l < "$tmp/trace")" -eq 2
echo 'Controller launch guard passed'
