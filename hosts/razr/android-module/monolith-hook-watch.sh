#!/system/bin/sh
# Zero-polling kernel logd watcher: whenever Monolith (de.mm20.launcher2.debug)
# is updated in-place, Vector/LSPosed keeps com.motorola.launcher3 attached to
# the previous module DEX until Quickstep restarts, causing RecentsActivity to
# lose FLAG_SHOW_WALLPAPER and fall back to its solid Material You scrim.
# Re-ensure LSPosed module/scope and force-stop com.motorola.launcher3 on every
# Monolith package update.

PIDFILE=/dev/monolith-hook-watch.pid
if [ -f "$PIDFILE" ]; then
  OLD_PID="$(cat "$PIDFILE" 2>/dev/null)"
  if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ]; then
    kill "$OLD_PID" 2>/dev/null || true
  fi
fi
echo "$$" > "$PIDFILE"

reattach_quickstep() {
  sleep 2
  if [ -x /data/adb/lspd/cli ]; then
    /data/adb/lspd/cli modules enable de.mm20.launcher2.debug >/dev/null 2>&1 || true
    /data/adb/lspd/cli scope add de.mm20.launcher2.debug \
      com.motorola.launcher3/0 \
      com.android.systemui/0 \
      com.motorola.clockface/0 \
      system/0 >/dev/null 2>&1 || true
  fi
  am force-stop com.motorola.launcher3 >/dev/null 2>&1 || true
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
