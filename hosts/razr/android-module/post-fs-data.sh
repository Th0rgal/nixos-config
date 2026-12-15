#!/system/bin/sh
# Early boot (post-fs-data) setup for Razr 60 Ultra under KernelSU-Next / Magisk:
#   1. Reconciles KernelSU-Next App Profiles before Zygote forks SystemUI or Quickstep.
#   2. Stages and mounts systemless Omarchnix fonts, RRO font overlays, and the
#      left AI key (scancode 217 -> F13) keylayout via tmpfs-backed read-only
#      OverlayFS / bind mounts under /data/adb/.razr-omarchnix (protected by 0700
#      /data/adb and SUSFS AS_FLAGS_SUS_PATH — never inside world-readable /dev).
#
# CRITICAL ANDROID 15 FONT INVARIANT:
#   Zygote preloads SystemFonts from /product/etc/fonts_customization.xml using
#   lazy file-backed MinikinFont descriptors pointing to /product/fonts/*.ttf,
#   and system_server activates com.android.theme.font.IBMPlexSans globally.
#   Therefore /product/fonts, /product/etc/fonts_customization.xml, and
#   /product/overlay MUST NEVER be unmounted in child app namespaces (neither
#   via `ksud kernel umount` nor via `mount_source == "KSU"` which Zygisk Next
#   `denylist_enforce=1` automatically detaches) — detaching /product/fonts
#   causes every non-root process (including `com.android.phone` UID 1001,
#   `md.thomas.orb.preview`, keyboards, and messaging apps) to SIGSEGV at 0x0
#   inside `minikin::Font::prepareFont()`.
#   Instead, font/RRO mounts use `/product`'s stock block device as mount_source
#   (SUSFS v2.4.0 automatically hides root-created mount IDs from `/proc/*/mountinfo`
#   in Zygote apps) and `ksu_susfs add_sus_map` hides the custom `.ttf` / `.apk`
#   inodes from `/proc/self/maps` and `smaps`.

export PATH="/data/adb/ksu/bin:/system/bin:$PATH"
MODDIR="${0%/*}"
STAGE="/data/adb/.razr-omarchnix"

# Clean up any legacy /dev/.razr-omarchnix staging from v1.2.0.
if [ -d /dev/.razr-omarchnix ]; then
  /data/adb/ksud kernel umount del /dev/.razr-omarchnix >/dev/null 2>&1 || true
  umount -l /dev/.razr-omarchnix >/dev/null 2>&1 || true
  rmdir /dev/.razr-omarchnix >/dev/null 2>&1 || true
fi

if [ -f "$MODDIR/ksu-profiles.sh" ]; then
  sh "$MODDIR/ksu-profiles.sh" >/dev/null 2>&1 || true
fi

# Ensure susfs4ksu's boot-completed auto_try_umount scanner skips /product font & RRO mounts.
if [ -d /data/adb/susfs4ksu ]; then
  if [ -f /data/adb/susfs4ksu/config.sh ]; then
    if grep -q '^skip_legit_mounts=' /data/adb/susfs4ksu/config.sh 2>/dev/null; then
      sed -i 's/^skip_legit_mounts=.*/skip_legit_mounts=1/' /data/adb/susfs4ksu/config.sh 2>/dev/null || true
    else
      printf '\nskip_legit_mounts=1\n' >> /data/adb/susfs4ksu/config.sh 2>/dev/null || true
    fi
  fi
  if [ -f /data/adb/susfs4ksu/legit_mounts.txt ]; then
    for legit in \
      /data/adb/.razr-omarchnix \
      /product/fonts \
      /product/etc/fonts_customization.xml \
      /product/overlay; do
      grep -qxF "$legit" /data/adb/susfs4ksu/legit_mounts.txt 2>/dev/null || \
        printf '%s\n' "$legit" >> /data/adb/susfs4ksu/legit_mounts.txt 2>/dev/null || true
    done
  fi
fi

chcon -R u:object_r:system_file:s0 "$MODDIR/system" 2>/dev/null || true

PROD_DEV="$(awk '$5=="/product"{print $10; exit}' /proc/1/mountinfo 2>/dev/null)"
[ -n "$PROD_DEV" ] || PROD_DEV="tmpfs"

# Stage module assets onto tmpfs (/data/adb/.razr-omarchnix) so OverlayFS lowerdirs
# never touch casefold-enabled f2fs /data and never expose paths under /dev.
ensure_stage() {
  if [ ! -d "$STAGE/system" ]; then
    mkdir -p "$STAGE"
    chmod 0755 "$STAGE" 2>/dev/null || true
    mount -t tmpfs tmpfs "$STAGE" 2>/dev/null || true
    cp -af "$MODDIR/system" "$STAGE/system"
    chown -R 0:0 "$STAGE/system" 2>/dev/null || true
    chmod -R a+rX "$STAGE/system" 2>/dev/null || true
    chcon -R u:object_r:system_file:s0 "$STAGE/system" 2>/dev/null || true
  fi
}

# Mount directory via read-only OverlayFS using stock /product block device source
# (never "KSU", so Zygisk Next does not detach it in non-root apps).
mount_ro_product_merge() {
  upper_ro="$1"
  target="$2"
  merged_tmp="$3"
  if mount -t overlay "$PROD_DEV" -o "ro,lowerdir=${upper_ro}:${target}" "$target" 2>/dev/null; then
    return 0
  fi
  # Fallback: build merged read-only tmpfs directory with bind-mounted stock entries + module files.
  rm -rf "$merged_tmp" 2>/dev/null || true
  mkdir -p "$merged_tmp"
  for item in "$target"/*; do
    [ -e "$item" ] || continue
    base="${item##*/}"
    [ -e "$upper_ro/$base" ] && continue
    if [ -d "$item" ]; then
      mkdir -p "$merged_tmp/$base"
      mount --bind "$item" "$merged_tmp/$base" 2>/dev/null || cp -af "$item" "$merged_tmp/$base"
    else
      cp -af "$item" "$merged_tmp/$base"
    fi
  done
  cp -af "$upper_ro"/. "$merged_tmp"/
  chown -R 0:0 "$merged_tmp" 2>/dev/null || true
  chmod -R a+rX "$merged_tmp" 2>/dev/null || true
  chcon -R u:object_r:system_file:s0 "$merged_tmp" 2>/dev/null || true
  mount --bind "$merged_tmp" "$target" 2>/dev/null
}

# 1. Left AI key remap (gpio-keys.kl): only read by system_server InputReader, so safe
#    and desirable to unmount in isolated apps via KSU + kernel_umount.
if [ -f "$MODDIR/system/usr/keylayout/gpio-keys.kl" ] && [ -f /system/usr/keylayout/gpio-keys.kl ]; then
  if ! grep -q 'F13' /system/usr/keylayout/gpio-keys.kl 2>/dev/null; then
    ensure_stage
    mkdir -p "$STAGE/keylayout_ksu"
    mount -t tmpfs KSU "$STAGE/keylayout_ksu" 2>/dev/null || true
    cp -af "$STAGE/system/usr/keylayout/gpio-keys.kl" "$STAGE/keylayout_ksu/gpio-keys.kl"
    chown 0:0 "$STAGE/keylayout_ksu/gpio-keys.kl" 2>/dev/null || true
    chmod 0644 "$STAGE/keylayout_ksu/gpio-keys.kl" 2>/dev/null || true
    chcon u:object_r:system_file:s0 "$STAGE/keylayout_ksu/gpio-keys.kl" 2>/dev/null || true
    mount -o remount,ro "$STAGE/keylayout_ksu" 2>/dev/null || true
    if mount --bind "$STAGE/keylayout_ksu/gpio-keys.kl" /system/usr/keylayout/gpio-keys.kl 2>/dev/null; then
      mount -o remount,ro,bind /system/usr/keylayout/gpio-keys.kl 2>/dev/null || true
    fi
  fi
  if grep -q 'F13' /system/usr/keylayout/gpio-keys.kl 2>/dev/null && [ -x /data/adb/ksud ]; then
    /data/adb/ksud kernel umount add -f 2 /system/usr/keylayout/gpio-keys.kl >/dev/null 2>&1 || true
    /data/adb/ksud kernel umount add -f 2 "$STAGE/keylayout_ksu" >/dev/null 2>&1 || true
  fi
fi

if [ -x /data/adb/ksud ]; then
  # Signal KernelSU/SUSFS that stealth KSU module mounts (gpio-keys.kl) are complete
  # BEFORE mounting /product/fonts and /product/overlay, so SUSFS allocates normal
  # mnt_id (< 2000000000) for font overlays even before sys.boot_completed=1.
  /data/adb/ksud kernel notify-module-mounted >/dev/null 2>&1 || true
fi

# 2. Omarchnix /product/fonts, fonts_customization.xml, and RRO overlays: MUST stay mounted
#    across all app namespaces (never added to kernel_umount or tagged with "KSU").
if [ -d "$MODDIR/system/product/fonts" ] && [ -d /product/fonts ]; then
  if [ ! -f /product/fonts/Michelangelus-Regular.ttf ]; then
    ensure_stage
    mount_ro_product_merge "$STAGE/system/product/fonts" /product/fonts "$STAGE/merged_fonts" || true
  fi
fi

if [ -f "$MODDIR/system/product/etc/fonts_customization.xml" ] && [ -f /product/etc/fonts_customization.xml ]; then
  if ! grep -q 'Michelangelus' /product/etc/fonts_customization.xml 2>/dev/null; then
    ensure_stage
    if mount --bind "$STAGE/system/product/etc/fonts_customization.xml" /product/etc/fonts_customization.xml 2>/dev/null; then
      mount -o remount,ro,bind /product/etc/fonts_customization.xml 2>/dev/null || true
    fi
  fi
fi

if [ -d "$MODDIR/system/product/overlay" ] && [ -d /product/overlay ]; then
  if [ ! -d /product/overlay/FontIBMPlexSans ]; then
    ensure_stage
    mount_ro_product_merge "$STAGE/system/product/overlay" /product/overlay "$STAGE/merged_overlay" || true
  fi
fi

if [ -d "$STAGE/system" ]; then
  mount -o remount,ro "$STAGE" 2>/dev/null || true
fi

if [ -x /data/adb/ksud ]; then
  /data/adb/ksud kernel umount del /product/fonts >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del /product/etc/fonts_customization.xml >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del /product/overlay >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del "$STAGE" >/dev/null 2>&1 || true
fi

# Hide custom font & RRO mappings from /proc/self/[maps|smaps|map_files] in isolated apps via SUSFS.
if [ -x /data/adb/ksu/bin/ksu_susfs ]; then
  for f in \
    /product/fonts/IBMPlexSans-*.ttf \
    /product/fonts/Lilex-*.ttf \
    /product/fonts/Michelangelus-*.ttf \
    /product/overlay/FontIBMPlexSans/FontIBMPlexSansOverlay.apk \
    /product/overlay/FontMichelangelus/FontMichelangelusOverlay.apk \
    /product/overlay/FontLilex/FontLilexOverlay.apk; do
    [ -f "$f" ] && /data/adb/ksu/bin/ksu_susfs add_sus_map "$f" >/dev/null 2>&1 || true
  done
fi
