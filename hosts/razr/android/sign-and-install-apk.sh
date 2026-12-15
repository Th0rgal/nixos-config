#!/usr/bin/env bash
# Re-sign a freshly built SideSystem / Monolith APK with the persistent local keystore on m2air
# and install it in-place (`adb install -r`) so Android never uninstalls the app,
# preserving cover-screen pinning, launcher placement, and KernelSU/Magisk superuser UID.
set -euo pipefail

APK_IN="${1:?Usage: $0 <path-to-SideSystem.apk>}"
KEYSTORE_DIR="${HOME}/.local/share/sidesystem"
KEYSTORE="${KEYSTORE_DIR}/sidesystem.keystore"
APK_OUT="${APK_IN%.apk}-signed.apk"

mkdir -p "$KEYSTORE_DIR"
if [ ! -f "$KEYSTORE" ]; then
    nix shell nixpkgs#jdk21_headless --command keytool -genkeypair -v \
        -keystore "$KEYSTORE" \
        -alias sidesystem \
        -keyalg RSA -keysize 2048 -validity 10000 \
        -storepass sidesystem-local-key -keypass sidesystem-local-key \
        -dname "CN=SideSystem, OU=Personal, O=Th0rgal, L=Local, C=FR"
    chmod 600 "$KEYSTORE"
fi

nix shell nixpkgs#apksigner --command apksigner sign \
    --ks "$KEYSTORE" \
    --ks-key-alias sidesystem \
    --ks-pass pass:sidesystem-local-key \
    --key-pass pass:sidesystem-local-key \
    --out "$APK_OUT" \
    "$APK_IN"

nix shell nixpkgs#apksigner --command apksigner verify --print-certs "$APK_OUT" | head -n 5
adb install -r --no-incremental "$APK_OUT"

# When updating Monolith in-place, re-ensure KernelSU App Profiles + Vector scope
# and restart Quickstep (com.motorola.launcher3) + Clockface so Vector re-attaches
# MonolithSecondaryHomeHook (RecentsActivity wallpaper & Michelangelus lockscreen clock).
case "$(basename "$APK_IN")" in
    *monolith*|*Monolith*|*launcher*)
        adb shell "su -c '[ -f /data/adb/modules/razr-omarchnix/ksu-profiles.sh ] && sh /data/adb/modules/razr-omarchnix/ksu-profiles.sh || true; /data/adb/lspd/cli modules enable de.mm20.launcher2.debug >/dev/null 2>&1 || true; /data/adb/lspd/cli scope add de.mm20.launcher2.debug com.motorola.launcher3/0 com.android.systemui/0 com.motorola.clockface/0 system/0 >/dev/null 2>&1 || true; am force-stop com.motorola.launcher3 || true; am force-stop com.motorola.clockface || true'"
        ;;
esac

echo "In-place update complete (no uninstall, cover-screen & KernelSU/Magisk UID preserved)."
