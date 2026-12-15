#!/system/bin/sh
# Post-boot_completed remount & SUSFS stealth guard for Razr 60 Ultra:
#
# During `post-fs-data.sh` (before `sys.boot_completed=1`), SUSFS v2.4.0 tags all
# root-created superblocks with `DEFAULT_KSU_MNT_ID` (`mnt_id >= 2000000000`,
# `s_dev = 0:4096+`), which allows `Zygote` (UID 0) and `PackageManagerService`
# (UID 1000) to preload `IBMPlexSans`/`Michelangelus`/`Lilex` and scan RRO APKs,
# BUT causes SUSFS's kernel VFS filter to spoof `-ENOENT` when non-root Zygote
# apps (`UID >= 10000`) lazily open `/product/fonts/IBMPlexSans-*.ttf` inside
# `minikin::Font::prepareFont()`, resulting in a null-pointer `SIGSEGV`.
#
# Once `boot-completed` triggers in KernelSU, new overlay superblocks mounted in
# PID 1's mount namespace receive normal kernel `mnt_id` (< 2000000000) and normal
# minor device numbers, propagating automatically via `/product` (`shared -> master`)
# into `zygote64` and all running app namespaces while `ksu_susfs add_sus_map`
# keeps custom font/RRO inodes hidden from `/proc/self/[maps|smaps|map_files]`.

export PATH="/data/adb/ksu/bin:/system/bin:$PATH"
STAGE="/data/adb/.razr-omarchnix"

promote_product_font_mounts() {
  [ -d "$STAGE/system" ] || return 0
  PROD_DEV="$(awk '$5=="/product"{print $10; exit}' /proc/1/mountinfo 2>/dev/null)"
  [ -n "$PROD_DEV" ] || PROD_DEV="tmpfs"

  FONTS_MNT_ID="$(awk '$5=="/product/fonts"{print $1; exit}' /proc/1/mountinfo 2>/dev/null)"
  if [ -n "$FONTS_MNT_ID" ] && [ "${#FONTS_MNT_ID}" -ge 9 ]; then
    nsenter -t 1 -m -- sh -c "
      umount -l /product/fonts 2>/dev/null || true
      mount -t overlay '$PROD_DEV' -o 'ro,lowerdir=$STAGE/system/product/fonts:/product/fonts' /product/fonts 2>/dev/null || true
    "
  fi

  OVL_MNT_ID="$(awk '$5=="/product/overlay"{print $1; exit}' /proc/1/mountinfo 2>/dev/null)"
  if [ -n "$OVL_MNT_ID" ] && [ "${#OVL_MNT_ID}" -ge 9 ]; then
    nsenter -t 1 -m -- sh -c "
      umount -l /product/overlay 2>/dev/null || true
      mount -t overlay '$PROD_DEV' -o 'ro,lowerdir=$STAGE/system/product/overlay:/product/overlay' /product/overlay 2>/dev/null || true
    "
  fi
}

enforce_font_mount_safety() {
  promote_product_font_mounts
  if [ -x /data/adb/ksud ]; then
    /data/adb/ksud kernel umount del /product/fonts >/dev/null 2>&1 || true
    /data/adb/ksud kernel umount del /product/etc/fonts_customization.xml >/dev/null 2>&1 || true
    /data/adb/ksud kernel umount del /product/overlay >/dev/null 2>&1 || true
    /data/adb/ksud kernel umount del "$STAGE" >/dev/null 2>&1 || true
  fi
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
}

enforce_font_mount_safety
(
  sleep 5
  enforce_font_mount_safety
  sleep 15
  enforce_font_mount_safety
) </dev/null >/dev/null 2>&1 &
