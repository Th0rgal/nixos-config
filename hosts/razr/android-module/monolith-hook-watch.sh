#!/system/bin/sh
# Zero-polling kernel logd watcher: whenever Monolith (de.mm20.launcher2.debug)
# is updated in-place, Vector/LSPosed keeps com.motorola.launcher3 and
# com.motorola.clockface attached to the previous module DEX until restarted,
# causing RecentsActivity to lose FLAG_SHOW_WALLPAPER and fall back to its
# solid Material You scrim. Re-ensure KernelSU-Next App Profiles, Vector scope,
# and restart Quickstep + Clockface on every Monolith package update.

export PATH="/data/adb/ksu/bin:/system/bin:$PATH"
MODDIR="${0%/*}"

PIDFILE=/data/adb/.razr-omarchnix-watch.pid
rm -f /dev/monolith-hook-watch.pid 2>/dev/null || true
if [ -f "$PIDFILE" ]; then
  OLD_PID="$(cat "$PIDFILE" 2>/dev/null)"
  if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ]; then
    kill "$OLD_PID" 2>/dev/null || true
  fi
fi
echo "$$" > "$PIDFILE"

reattach_quickstep() {
  sleep 2
  if [ -f "$MODDIR/ksu-profiles.sh" ]; then
    sh "$MODDIR/ksu-profiles.sh" >/dev/null 2>&1 || true
  fi
  if [ -x /data/adb/lspd/cli ]; then
    /data/adb/lspd/cli modules enable de.mm20.launcher2.debug >/dev/null 2>&1 || true
    /data/adb/lspd/cli scope add de.mm20.launcher2.debug \
      com.motorola.launcher3/0 \
      com.android.systemui/0 \
      com.motorola.clockface/0 \
      system/0 >/dev/null 2>&1 || true
  fi
  am force-stop com.motorola.launcher3 >/dev/null 2>&1 || true
  am force-stop com.motorola.clockface >/dev/null 2>&1 || true
  # Re-bind Monolith's 3D hinge-fold live wallpaper if an in-place APK update caused Android
  # to fall back to static ImageWallpaper.
  if ! dumpsys wallpaper 2>/dev/null | grep -q "mWallpaperComponent=ComponentInfo{de.mm20.launcher2.debug/de.mm20.launcher2.ui.starship.MonolithLiveWallpaperService}"; then
    su 1000 -c "service call wallpaper 2 i32 1 s16 de.mm20.launcher2.debug s16 de.mm20.launcher2.ui.starship.MonolithLiveWallpaperService s16 android i32 3 i32 0" >/dev/null 2>&1 || true
  fi
}

while true; do
  logcat -T 1 -s ActivityManager:I | while IFS= read -r line; do
    case "$line" in
      *"Force stopping de.mm20.launcher2.debug"*"install"*|*"Force stopping de.mm20.launcher2.debug"*"pkg"*)
        reattach_quickstep
        ;;
    esac
  done
  sleep 1
done
