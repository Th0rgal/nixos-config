#!/system/bin/sh
# install-ctl.sh <staged-file> <expected-sha256>
# Runs on Android as root (pushed by deploy-razr). Installs a new sidesystem-ctl
# after a syntax check, keeping the previous one as sidesystem-ctl.bak.
set -u
NEW=$1
WANT=$2
B=/data/local/nixos/bin
DST=$B/sidesystem-ctl
GOT=$(sha256sum "$NEW" | cut -d' ' -f1)
[ "$GOT" = "$WANT" ] || { echo "install-ctl: staged file sha mismatch ($GOT)"; exit 2; }
if [ -f "$DST" ] && [ "$(sha256sum "$DST" | cut -d' ' -f1)" = "$WANT" ]; then
  echo "install-ctl: already current (${WANT%"${WANT#????????????}"})"
  rm -f "$NEW"
  exit 0
fi
sh -n "$NEW" || { echo "install-ctl: syntax check failed, keeping the old controller"; exit 3; }
[ -f "$DST" ] && cp -p "$DST" "$DST.bak"
cp "$NEW" "$DST.tmp" && chmod 755 "$DST.tmp" && mv -f "$DST.tmp" "$DST"
rm -f "$NEW"
[ "$(sha256sum "$DST" | cut -d' ' -f1)" = "$WANT" ] || { echo "install-ctl: verify failed, restoring backup"; cp -p "$DST.bak" "$DST"; exit 4; }
echo "install-ctl: installed (${WANT%"${WANT#????????????}"}); previous kept as $DST.bak"
