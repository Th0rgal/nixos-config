#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/system/bin:$PATH"
MODDIR="${0%/*}"

# Wait until Android boot completes before applying device_config / settings.
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done

# Make /product/fonts & /product/overlay readable by apps as soon as SUSFS allows it.
if [ -f "$MODDIR/font-mount-watch.sh" ]; then
  setsid sh "$MODDIR/font-mount-watch.sh" </dev/null >/dev/null 2>&1 &
fi

# Guard against any module adding /product/fonts or /product/overlay to kernel_umount
# (detaching preloaded system fonts crashes libminikin.so across com.android.phone & user apps),
# while keeping gpio-keys.kl unmounted in isolated apps and hiding font mappings via SUSFS sus_map.
if [ -x /data/adb/ksud ]; then
  /data/adb/ksud kernel umount del /product/fonts >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del /product/etc/fonts_customization.xml >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del /product/overlay >/dev/null 2>&1 || true
  /data/adb/ksud kernel umount del /data/adb/.razr-omarchnix >/dev/null 2>&1 || true
  if grep -q " /system/usr/keylayout/gpio-keys.kl " /proc/mounts 2>/dev/null; then
    /data/adb/ksud kernel umount add -f 2 /system/usr/keylayout/gpio-keys.kl >/dev/null 2>&1 || true
  fi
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

# Live SELinux rule for Scribe Qualcomm QNN Hexagon V79 NPU (/sys/devices/soc0/sku),
# complementing $MODDIR/sepolicy.rule for immediate non-reboot activation.
if [ -x /data/adb/ksud ]; then
  /data/adb/ksud sepolicy patch "allow untrusted_app vendor_sysfs_soc file { read open getattr }" >/dev/null 2>&1 || true
elif command -v magiskpolicy >/dev/null 2>&1; then
  magiskpolicy --live "allow untrusted_app vendor_sysfs_soc file { read open getattr }" >/dev/null 2>&1 || true
fi

# Reconcile KernelSU-Next App Profiles (umount_modules: false for Vector/font
# system targets; allow_su: true for personal root apps) and bounce changed targets.
if [ -f "$MODDIR/ksu-profiles.sh" ]; then
  sh "$MODDIR/ksu-profiles.sh" --restart-changed >/dev/null 2>&1 || true
fi

# Keep SideSystem / Termux Linux containers alive (disable Android 12-15 phantom process killer).
/system/bin/device_config set_sync_disabled_for_tests persistent
/system/bin/device_config put activity_manager max_phantom_processes 2147483647
settings put global settings_enable_monitor_phantom_procs false

# Snappy, calm 0.5x system animation scales (consistent with Omarchnix desktop feel).
settings put global window_animation_scale 0.5
settings put global transition_animation_scale 0.5
settings put global animator_duration_scale 0.5

# Set Monolith as the default back/cover screen launcher (both package & component).
apply_user0_overlays() {
  if pm path de.mm20.launcher2.debug >/dev/null 2>&1; then
    cmd overlay fabricate --target android --name monolith_cover_home android:string/config_secondaryHomePackage 0x03 de.mm20.launcher2.debug 2>/dev/null || true
    cmd overlay enable --user 0 com.android.shell:monolith_cover_home 2>/dev/null || cmd overlay enable com.android.shell:monolith_cover_home 2>/dev/null || true
    cmd overlay fabricate --target android --name monolith_cover_component android:string/config_secondaryHomeComponent 0x03 de.mm20.launcher2.debug/de.mm20.launcher2.ui.starship.MonolithCoverActivity 2>/dev/null || true
    cmd overlay enable --user 0 com.android.shell:monolith_cover_component 2>/dev/null || cmd overlay enable com.android.shell:monolith_cover_component 2>/dev/null || true
    pm grant de.mm20.launcher2.debug android.permission.WRITE_SECURE_SETTINGS 2>/dev/null || true
  fi
  cmd overlay disable --user 0 com.android.theme.font.Lilex 2>/dev/null || true
  cmd overlay disable --user 0 com.android.theme.font.Michelangelus 2>/dev/null || true
  cmd overlay enable --user 0 com.android.theme.font.IBMPlexSans 2>/dev/null || cmd overlay enable com.android.theme.font.IBMPlexSans 2>/dev/null || true
  cmd overlay enable --user 0 com.android.internal.systemui.navbar.gestural 2>/dev/null || cmd overlay enable com.android.internal.systemui.navbar.gestural 2>/dev/null || true
  cmd overlay fabricate --target com.android.systemui --name monolith_statusbar_clean com.android.systemui:integer/max_notif_static_icons 0x10 0 2>/dev/null || true
  cmd overlay enable --user 0 com.android.shell:monolith_statusbar_clean 2>/dev/null || cmd overlay enable com.android.shell:monolith_statusbar_clean 2>/dev/null || true
}

# Keep Monolith's GPU 3D hinge-fold + progressive blur live wallpaper bound on Home+Lock (which=3).
# If an APK update or reboot ever resets the system wallpaper to static ImageWallpaper,
# StarshipShellService.syncWallpaperForMode() falls back to static bitmaps unless rebound here.
ensure_monolith_live_wallpaper() {
  if pm path de.mm20.launcher2.debug >/dev/null 2>&1; then
    if ! dumpsys wallpaper 2>/dev/null | grep -q "mWallpaperComponent=ComponentInfo{de.mm20.launcher2.debug/de.mm20.launcher2.ui.starship.MonolithLiveWallpaperService}"; then
      su 1000 -c "service call wallpaper 2 i32 1 s16 de.mm20.launcher2.debug s16 de.mm20.launcher2.ui.starship.MonolithLiveWallpaperService s16 android i32 3 i32 0" >/dev/null 2>&1 || true
    fi
  fi
}

apply_user0_overlays
ensure_monolith_live_wallpaper
if pm path de.mm20.launcher2.debug >/dev/null 2>&1; then
  if [ -x /data/adb/lspd/cli ]; then
    /data/adb/lspd/cli modules enable de.mm20.launcher2.debug >/dev/null 2>&1 || true
    /data/adb/lspd/cli scope add de.mm20.launcher2.debug \
      com.motorola.launcher3/0 \
      com.android.systemui/0 \
      com.motorola.clockface/0 \
      system/0 >/dev/null 2>&1 || true
  fi
  # Restart Quickstep & Clockface once at boot so MonolithSecondaryHomeHook
  # (RecentsActivity FLAG_SHOW_WALLPAPER + Michelangelus lockscreen clock)
  # always attaches cleanly, and watch future in-place APK updates.
  am force-stop com.motorola.launcher3 >/dev/null 2>&1 || true
  am force-stop com.motorola.clockface >/dev/null 2>&1 || true
  if [ -f "$MODDIR/monolith-hook-watch.sh" ]; then
    setsid sh "$MODDIR/monolith-hook-watch.sh" </dev/null >/dev/null 2>&1 &
  fi
fi

# Clean status bar: hide noisy system icons and strip app notification icons on the left.
settings put secure icon_blacklist nfc,ims,alarm_clock,bluetooth,volume,mute,headset,rotate,data_saver,managed_profile,zen
settings put secure navigation_mode 2

# Re-apply user 0 RRO overlays once CE storage unlocks after Before-First-Unlock PIN entry.
if [ ! -d /sdcard/Android/data ]; then
  (
    while [ ! -d /sdcard/Android/data ]; do
      sleep 3
    done
    sleep 2
    apply_user0_overlays
    ensure_monolith_live_wallpaper
  ) </dev/null >/dev/null 2>&1 &
fi

# Keep core personal apps exempt from Doze/App Standby throttling & Android 15 FGS background blocks.
for pkg in \
  de.mm20.launcher2.debug \
  md.thomas.orb \
  md.thomas.orb.preview \
  md.th0rgal.scribe \
  md.th0rgal.orbvoice \
  com.th0rgal.orbvoice \
  md.thomas.sidesystem \
  com.th0rgal.sidesystem \
  md.thomas.fujibridge \
  com.th0rgal.razrairdrop; do
  if pm path "$pkg" >/dev/null 2>&1; then
    dumpsys deviceidle whitelist "+$pkg" >/dev/null 2>&1 || true
  fi
done

# Stop Qualcomm diagnostic loggers & subsystem crash dumper (burns continuous CPU/IO without affecting Wi-Fi/modem/NPU).
stop vendor.cnss_diag 2>/dev/null || true
stop vendor.ipacm-diag 2>/dev/null || true
stop vendor.ss_ramdump 2>/dev/null || true

# Tune VM/ZRAM for 16 GB RAM: reduce kswapd0 thrashing and ZRAM multi-page read-ahead latency.
echo 60 > /proc/sys/vm/swappiness 2>/dev/null || true
echo 75 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null || true
echo 0 > /proc/sys/vm/page-cluster 2>/dev/null || true

# Start Android-host lean-infer (:8090, --lazy-load --idle-unload-sec 180, 0 MiB idle model RAM)
# directly on Android without booting the SideSystem NixOS container.
if [ -x /data/local/linfer/bin/linfer-razrd ]; then
  if [ -f "$MODDIR/linfer-razr-ctl.sh" ]; then
    sh "$MODDIR/linfer-razr-ctl.sh" start >/dev/null 2>&1 || true
  elif [ -x /data/local/linfer/bin/linfer-razr-ctl.sh ]; then
    sh /data/local/linfer/bin/linfer-razr-ctl.sh start >/dev/null 2>&1 || true
  fi
fi

# Apply safe, reversible debloat list (carrier bloat, telemetry, demo, live wallpapers).
if [ -f "$MODDIR/debloat.txt" ]; then
  while IFS= read -r pkg; do
    case "$pkg" in
      ""|\#*) continue ;;
    esac
    pm disable-user --user 0 "$pkg" >/dev/null 2>&1 || true
  done < "$MODDIR/debloat.txt"
fi
