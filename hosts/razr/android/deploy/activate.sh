#!/system/bin/sh
# activate.sh <toplevel>
# Runs on Android as root with the container STOPPED (pushed by deploy-razr).
# Adds a new system-N-link generation, points profiles/system and rootfs/sbin/init
# at <toplevel>. Nothing is deleted: the previous generation stays for rollback.
# <toplevel>/etc and /sw are absolute store symlinks, so they are resolved under $R.
set -u
NEW=$1
R=/data/local/nixos/rootfs
B=/data/local/nixos/bin
P=$R/nix/var/nix/profiles
TOPDIR=$R$NEW
if $B/droidspaces pid --name=razr >/dev/null 2>&1; then
  echo "activate: ABORT, container is running"; exit 3
fi
[ -d "$TOPDIR" ] || { echo "activate: ABORT, $NEW is not in the rootfs store"; exit 2; }
[ -x "$TOPDIR/init" ] || { echo "activate: ABORT, $NEW/init missing"; exit 2; }
ETCDIR=$(readlink "$TOPDIR/etc" 2>/dev/null)
SWDIR=$(readlink "$TOPDIR/sw" 2>/dev/null)
{ [ -n "$ETCDIR" ] && [ -d "$R$ETCDIR" ] && [ -n "$SWDIR" ] && [ -d "$R$SWDIR" ]; } || {
  echo "activate: ABORT, etc/sw of $NEW are not complete in the rootfs store"; exit 2; }
OLD=$(readlink "$P/system" 2>/dev/null)
OLDTOP=$(readlink "$P/$OLD" 2>/dev/null)
echo "activate: previous system: ${OLD:-none} -> ${OLDTOP:-none}"
if [ "$OLDTOP" = "$NEW" ] && [ "$(readlink "$R/sbin/init")" = "$NEW/init" ]; then
  echo "activate: already active"; exit 0
fi
LAST=$(ls "$P" | sed -n 's/^system-\([0-9][0-9]*\)-link$/\1/p' | sort -n | tail -1)
GEN=$(( ${LAST:-0} + 1 ))
cd "$P" || exit 2
ln -sfn "$NEW" "system-$GEN-link"
ln -sfn "system-$GEN-link" system
ln -sfn "$NEW/init" "$R/sbin/init"
sync
if [ "$(readlink "$R/sbin/init")" = "$NEW/init" ] && [ "$(readlink "$P/system")" = "system-$GEN-link" ]; then
  echo "activate: OK, generation $GEN (rollback: point system and sbin/init back at ${OLD:-?})"
else
  echo "activate: MISMATCH after switching"; exit 4
fi
