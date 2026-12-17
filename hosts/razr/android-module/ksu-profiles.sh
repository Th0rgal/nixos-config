#!/system/bin/sh
# Declarative KernelSU-Next App Profile reconciler for Razr 60 Ultra.
#
# Under KernelSU-Next (kernel_umount=1) + Zygisk Next (enforce_denylist=1),
# every non-root UID >= 10000 defaults to `umount_modules: true`, which both
# unmounts systemless module overlays and instructs Zygisk Next to skip all
# Zygisk modules (including Vector / LSPosed `zygisk_vector`).
#
# This script idempotently ensures:
#   1. System UI & Motorola Quickstep/Clockface/Personalize targets keep
#      `allow_su: false, umount_modules: false` so MonolithSecondaryHomeHook
#      (Recents wallpaper, Michelangelus lockscreen clock, status-bar battery
#      pill & signal badge) and Omarchnix font RROs stay active.
#   2. Personal root-enabled apps (Monolith, SideSystem, Omarchdroid, Native
#      AirDrop, Fuji Bridge, Scribe/Orb Voice, Key Mapper) have explicit
#      `allow_su: true` profiles (since KernelSU-Next hides `su` from unlisted
#      UIDs rather than showing an interactive prompt).
#   3. Banking / wallet apps (Revolut, Revolut Business, Google Wallet) are
#      never touched and remain isolated on `umount_modules: true`.

export PATH="/data/adb/ksu/bin:/system/bin:$PATH"

[ -x /data/adb/ksud ] || exit 0

RESTART_CHANGED=0
for arg in "$@"; do
  case "$arg" in
    --restart-changed) RESTART_CHANGED=1 ;;
  esac
done

pkg_installed() {
  pkg="$1"
  if [ -r /data/system/packages.list ]; then
    grep -q "^${pkg}[[:space:]]" /data/system/packages.list 2>/dev/null && return 0
  fi
  pm path "$pkg" >/dev/null 2>&1
}

extract_uid() {
  pkg="$1"
  json="$2"
  uid="$(printf '%s\n' "$json" | sed -n 's/.*"uid":[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
  if [ -z "$uid" ] && [ -r /data/system/packages.list ]; then
    uid="$(sed -n "s/^${pkg}[[:space:]][[:space:]]*\([0-9][0-9]*\).*/\1/p" /data/system/packages.list 2>/dev/null | head -n 1)"
  fi
  printf '%s' "$uid"
}

# Returns 0 if profile was newly updated, 1 if skipped or already compliant.
ensure_nonroot_keep_modules() {
  pkg="$1"
  pkg_installed "$pkg" || return 1
  cur="$(/data/adb/ksud profile get "$pkg" 2>/dev/null)" || return 1

  # Never downgrade a root-granted package.
  if printf '%s\n' "$cur" | grep -q '"allow_su":[[:space:]]*true'; then
    return 1
  fi

  if printf '%s\n' "$cur" | grep -q '"stored":[[:space:]]*true' && \
     printf '%s\n' "$cur" | grep -q '"umount_modules":[[:space:]]*false'; then
    return 1
  fi

  uid="$(extract_uid "$pkg" "$cur")"
  [ -n "$uid" ] && [ "$uid" -ge 10000 ] 2>/dev/null || return 1

  /data/adb/ksud profile set - <<JSON >/dev/null 2>&1 || return 1
{
  "key": "$pkg",
  "uid": $uid,
  "stored": true,
  "allow_su": false,
  "non_root": {
    "use_default": false,
    "umount_modules": false
  }
}
JSON
  return 0
}

# Returns 0 if profile was newly updated, 1 if skipped or already granted.
ensure_root_profile() {
  pkg="$1"
  pkg_installed "$pkg" || return 1
  cur="$(/data/adb/ksud profile get "$pkg" 2>/dev/null)" || return 1

  if printf '%s\n' "$cur" | grep -q '"stored":[[:space:]]*true' && \
     printf '%s\n' "$cur" | grep -q '"allow_su":[[:space:]]*true'; then
    return 1
  fi

  uid="$(extract_uid "$pkg" "$cur")"
  [ -n "$uid" ] && [ "$uid" -ge 10000 ] 2>/dev/null || return 1

  /data/adb/ksud profile set - <<JSON >/dev/null 2>&1 || return 1
{
  "key": "$pkg",
  "uid": $uid,
  "stored": true,
  "allow_su": true,
  "root": {
    "use_default": true,
    "uid": 0,
    "gid": 0,
    "groups": [],
    "capabilities": [],
    "selinux_domain": "u:r:ksu:s0",
    "namespace": "inherited",
    "flags": [
      "NO_NEW_PRIVS"
    ]
  }
}
JSON
  return 0
}

CHANGED_LAUNCHER3=0
CHANGED_CLOCKFACE=0
CHANGED_SYSTEMUI=0

ensure_nonroot_keep_modules com.motorola.launcher3 && CHANGED_LAUNCHER3=1 || true
ensure_nonroot_keep_modules com.motorola.clockface && CHANGED_CLOCKFACE=1 || true
ensure_nonroot_keep_modules com.android.systemui && CHANGED_SYSTEMUI=1 || true
ensure_nonroot_keep_modules com.motorola.personalize || true

if [ -d /data/adb/modules/playintegrityfix ]; then
  ensure_nonroot_keep_modules com.google.android.gms || true
  ensure_nonroot_keep_modules com.android.vending || true
fi

for root_pkg in \
  de.mm20.launcher2.debug \
  md.thomas.sidesystem \
  com.th0rgal.sidesystem \
  md.thomas.omarchdroid \
  com.th0rgal.razrairdrop \
  md.thomas.fujibridge \
  md.th0rgal.scribe \
  md.th0rgal.orbvoice \
  com.th0rgal.orbvoice \
  io.github.sds100.keymapper; do
  ensure_root_profile "$root_pkg" || true
done

if [ "$RESTART_CHANGED" -eq 1 ] && [ "$(getprop sys.boot_completed)" = "1" ]; then
  if [ "$CHANGED_LAUNCHER3" -eq 1 ]; then
    am force-stop com.motorola.launcher3 >/dev/null 2>&1 || true
  fi
  if [ "$CHANGED_CLOCKFACE" -eq 1 ]; then
    am force-stop com.motorola.clockface >/dev/null 2>&1 || true
  fi
  if [ "$CHANGED_SYSTEMUI" -eq 1 ]; then
    killall com.android.systemui >/dev/null 2>&1 || pkill -f '^com\.android\.systemui$' >/dev/null 2>&1 || true
  fi
fi
