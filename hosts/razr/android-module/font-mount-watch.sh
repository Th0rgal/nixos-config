#!/system/bin/sh
# Make the Omarchnix font mounts readable by apps, however late the phone is unlocked.
#
# SUSFS v2.4.0 gives every mount created by the ksu domain a hidden mnt_id
# (>= 2000000000) and answers ENOENT for it to UID >= 10000. It stops doing so
# about 5 s after shared storage is first used, i.e. only AFTER the first unlock,
# not at sys.boot_completed. While /product/fonts is hidden, any app drawing IBM Plex
# dies in minikin::Font::prepareFont(). Retrying at fixed delays left the fonts
# hidden for the whole session whenever the phone was unlocked more than ~20 s
# after boot (2026-12-24), so wait for the actual transition instead.
#
# SUSFS starts that 5 s timer when something opens /data/media/0/Android (it watches the
# directory with fsnotify). Waiting for an app to do so cost another ~10 s of crashes, so
# open it here as soon as the user's storage is decrypted.
#
# The transition is detected with a throwaway tmpfs in a private mount namespace:
# the real mounts are replaced exactly once, when it is known to help.

export PATH="/data/adb/ksu/bin:/system/bin:$PATH"
MODDIR="${0%/*}"
STAGE="${STAGE:-/data/adb/.razr-omarchnix}"
MOUNTINFO="${MOUNTINFO:-/proc/1/mountinfo}"
BB="${BB:-/data/adb/ksu/bin/busybox}"

# True while the topmost mount on any font path has a hidden id.
fonts_hidden() {
  awk '$5=="/product/fonts" || $5=="/product/overlay" {id[$5]=$1}
       END {for (p in id) if (length(id[p]) >= 9) exit 0; exit 1}' "$MOUNTINFO"
}

user_unlocked() { [ "$(getprop sys.user.0.ce_available)" = "true" ]; }

# Storage is decrypted: let SUSFS notice now. Harmless when repeated.
announce_storage() { ls /data/media/0/Android >/dev/null 2>&1; }

new_mounts_visible() {
  probe_id="$(unshare -m "$BB" sh -c "
    $BB mount --make-rprivate / &&
    $BB mount -t tmpfs razrprobe '$STAGE' &&
    $BB awk '\$5==\"$STAGE\" && / razrprobe / {id=\$1} END {print id}' /proc/self/mountinfo
  " 2>/dev/null)"
  [ -n "$probe_id" ] && [ "${#probe_id}" -lt 9 ]
}

promote() { sh "$MODDIR/boot-completed.sh" >/dev/null 2>&1; }

watch_fonts() {
  attempts=0
  while fonts_hidden; do
    if user_unlocked && { announce_storage; new_mounts_visible; }; then
      promote
      attempts=$((attempts + 1))
      if fonts_hidden; then
        [ "$attempts" -ge 10 ] && { log -t razr-fonts "giving up after $attempts attempts"; return 1; }
        sleep 2
      fi
    else
      sleep 0.5
    fi
  done
  log -t razr-fonts "font mounts visible to apps (remounts: $attempts)"
}

[ "${1:-}" = "--source-only" ] || watch_fonts
