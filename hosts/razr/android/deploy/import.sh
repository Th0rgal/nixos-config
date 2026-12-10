#!/bin/sh
# import.sh <toplevel>
# Runs INSIDE the SideSystem container as root (launched detached by deploy-razr).
# Fetches the system closure from the host's binary cache, served over
# `adb reverse tcp:8911`. Writes its log and exit code under /var/tmp.
set -u
TOP=$1
LOG=/var/tmp/deploy-razr-import.log
RCF=/var/tmp/deploy-razr-import.rc
exec >"$LOG" 2>&1
echo "import start $(date '+%F %T') top=$TOP"
NIX=/run/current-system/sw/bin/nix
if "$NIX" path-info "$TOP" >/dev/null 2>&1; then
  echo "already present"
  echo 0 >"$RCF"
  exit 0
fi
# http1.1: avoids HTTP/2 stream errors seen with python's http.server.
"$NIX" copy --offline --no-check-sigs --option require-sigs false \
  --from http://127.0.0.1:8911 \
  --option http-connections 8 --option download-attempts 8 \
  --option stalled-download-timeout 180 --option connect-timeout 20 \
  --option curl-options http1.1 \
  "$TOP"
rc=$?
echo "import end $(date '+%F %T') rc=$rc"
echo "$rc" >"$RCF"
exit "$rc"
