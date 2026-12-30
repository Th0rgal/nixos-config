{
  pkgs,
  michelangelus-font,
}:
let
  fontsSpec = [
    {
      id = "IBMPlexSans";
      label = "IBM Plex Sans";
      family = "IBMPlexSans";
    }
    {
      id = "Michelangelus";
      label = "Michelangelus";
      family = "Michelangelus";
    }
    {
      id = "Lilex";
      label = "Lilex";
      family = "Lilex";
    }
  ];

  modulePackage = pkgs.stdenvNoCC.mkDerivation {
    pname = "razr-android-module";
    version = "1.2.4";
    dontUnpack = true;
    preferLocalBuild = true;

    nativeBuildInputs = [
      pkgs.python3
      pkgs.jdk21_headless
      pkgs.apksigner
      pkgs.zip
    ];

    buildPhase = ''
      runHook preBuild

      mod="$TMPDIR/module"
      mkdir -p \
        "$mod/system/product/fonts" \
        "$mod/system/product/etc" \
        "$mod/system/product/overlay" \
        "$mod/system/usr/keylayout"

      cat > "$mod/module.prop" <<'EOF'
      id=razr-omarchnix
      name=Razr 60 Ultra — Omarchnix Fonts, Keymaps & Tweaks
      version=1.2.4
      versionCode=124
      author=thomas
      description=Declarative Nix-built KernelSU-Next/Magisk module adding Omarchnix fonts (IBM Plex Sans, Michelangelus, Lilex), left AI key -> F13 remap, Android-host lean-infer (:8090), KernelSU App Profiles, Scribe NPU sepolicy, and Monolith hooks.
      EOF
      sed -i 's/^      //' "$mod/module.prop"

      cp "${./sepolicy.rule}" "$mod/sepolicy.rule"
      cp "${./ksu-profiles.sh}" "$mod/ksu-profiles.sh"
      cp "${./post-fs-data.sh}" "$mod/post-fs-data.sh"
      cp "${./boot-completed.sh}" "$mod/boot-completed.sh"
      cp "${./font-mount-watch.sh}" "$mod/font-mount-watch.sh"
      cp "${./service.sh}" "$mod/service.sh"
      cp "${../linfer-razr-ctl.sh}" "$mod/linfer-razr-ctl.sh"
      cp "${./debloat.txt}" "$mod/debloat.txt"
      cp "${./monolith-cover-watch.sh}" "$mod/monolith-cover-watch.sh"
      cp "${./monolith-hook-watch.sh}" "$mod/monolith-hook-watch.sh"

      # Remap left AI key (scancode 217) from ASSIST to F13 (replaces standalone razr-ai-key module)
      cp "${./keylayout/gpio-keys.kl}" "$mod/system/usr/keylayout/gpio-keys.kl"

      # Copy Omarchnix / nixos-config TrueType font files into /product/fonts
      for f in Regular Medium Bold Italic MediumItalic BoldItalic; do
        cp "${pkgs.ibm-plex}/share/fonts/truetype/IBMPlexSans-$f.ttf" "$mod/system/product/fonts/"
        cp "${pkgs.lilex}/share/fonts/truetype/Lilex-$f.ttf" "$mod/system/product/fonts/"
      done
      for f in Regular Bold Italic BoldItalic; do
        cp "${michelangelus-font}/share/fonts/truetype/michelangelus/Michelangelus-$f.ttf" "$mod/system/product/fonts/"
      done

      cp "${./fonts_customization.xml}" "$mod/system/product/etc/fonts_customization.xml"

      # Generate an ephemeral signing key for RRO overlay APKs (product-partition RROs
      # only require any valid v2/v3 APK signature).
      keytool -genkeypair -noprompt \
        -keystore "$TMPDIR/rro.keystore" \
        -alias razr-rro \
        -keyalg RSA -keysize 2048 -validity 10000 \
        -storepass razr-rro-key -keypass razr-rro-key \
        -dname "CN=Razr Omarchnix RRO, OU=Personal, O=Th0rgal, L=Local, C=FR"

      ${pkgs.lib.concatMapStringsSep "\n" (font: ''
        mkdir -p "$mod/system/product/overlay/Font${font.id}"
        python3 "${./build-font-rro.py}" \
          --package "com.android.theme.font.${font.id}" \
          --label "${font.label}" \
          --family "${font.family}" \
          --out "$TMPDIR/Font${font.id}Overlay-unsigned.apk"
        apksigner sign \
          --ks "$TMPDIR/rro.keystore" \
          --ks-key-alias razr-rro \
          --ks-pass pass:razr-rro-key \
          --key-pass pass:razr-rro-key \
          --v1-signing-enabled true \
          --v2-signing-enabled true \
          --v3-signing-enabled true \
          --v4-signing-enabled false \
          --out "$mod/system/product/overlay/Font${font.id}/Font${font.id}Overlay.apk" \
          "$TMPDIR/Font${font.id}Overlay-unsigned.apk"
        apksigner verify "$mod/system/product/overlay/Font${font.id}/Font${font.id}Overlay.apk"
      '') fontsSpec}

      chmod -R a+rX "$mod"
      chmod 0755 \
        "$mod/service.sh" \
        "$mod/linfer-razr-ctl.sh" \
        "$mod/post-fs-data.sh" \
        "$mod/boot-completed.sh" \
        "$mod/font-mount-watch.sh" \
        "$mod/ksu-profiles.sh" \
        "$mod/monolith-cover-watch.sh" \
        "$mod/monolith-hook-watch.sh"

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -r "$TMPDIR/module" "$out/module"
      (cd "$out/module" && zip -qr "$out/razr-omarchnix-mod.zip" .)
      runHook postInstall
    '';

    meta = {
      description = "Declarative Nix-built KernelSU-Next/Magisk module for Motorola Razr 60 Ultra (Omarchnix fonts, keymaps, profiles & hooks)";
      platforms = pkgs.lib.platforms.linux;
    };
  };

  deployApp = pkgs.writeShellApplication {
    name = "razr-deploy-android-module";
    runtimeInputs = [
      pkgs.android-tools
      pkgs.gnutar
      pkgs.coreutils
    ];
    text = ''
      set -euo pipefail

      DO_REBOOT=0
      for arg in "$@"; do
        case "$arg" in
          --reboot|-r) DO_REBOOT=1 ;;
          --help|-h)
            echo "Usage: razr-deploy-android-module [--reboot]"
            echo "Deploys the Nix-built KernelSU-Next/Magisk module (${modulePackage}/module)"
            echo "to /data/adb/modules/razr-omarchnix on a connected Razr over ADB."
            exit 0
            ;;
          *)
            echo "Unknown argument: $arg" >&2
            exit 1
            ;;
        esac
      done

      if ! adb get-state >/dev/null 2>&1; then
        echo "Error: no ADB device connected. Plug in the Razr 60 Ultra with USB debugging enabled." >&2
        exit 1
      fi

      echo "Deploying razr-omarchnix module from ${modulePackage}/module ..."
      tar -C "${modulePackage}/module" -cf - . \
        | adb shell "su -c 'rm -rf /data/adb/modules/razr-omarchnix && mkdir -p /data/adb/modules/razr-omarchnix && tar -C /data/adb/modules/razr-omarchnix -xf - && chown -R root:root /data/adb/modules/razr-omarchnix && chmod 0755 /data/adb/modules/razr-omarchnix/service.sh /data/adb/modules/razr-omarchnix/linfer-razr-ctl.sh /data/adb/modules/razr-omarchnix/post-fs-data.sh /data/adb/modules/razr-omarchnix/boot-completed.sh /data/adb/modules/razr-omarchnix/font-mount-watch.sh /data/adb/modules/razr-omarchnix/ksu-profiles.sh /data/adb/modules/razr-omarchnix/monolith-cover-watch.sh /data/adb/modules/razr-omarchnix/monolith-hook-watch.sh && chcon -R u:object_r:system_file:s0 /data/adb/modules/razr-omarchnix/system 2>/dev/null || true; [ -d /data/adb/modules/razr-ai-key ] && touch /data/adb/modules/razr-ai-key/disable || true'"

      echo "Installed to /data/adb/modules/razr-omarchnix."

      if [ "$DO_REBOOT" -eq 1 ]; then
        echo "Rebooting device to mount systemless overlays..."
        adb reboot
        adb wait-for-device
        echo "Waiting for Android boot_completed..."
        while [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != "1" ]; do
          sleep 2
        done
        sleep 3
        echo "Verifying registered font overlays:"
        adb shell "su -c 'cmd overlay list --user 0 | grep -iE \"IBMPlexSans|Michelangelus|Lilex\"'"
      else
        echo "Activating systemless mounts, KernelSU App Profiles, Scribe NPU sepolicy, and Vector hooks live..."
        adb shell "su -M -c 'sh /data/adb/modules/razr-omarchnix/post-fs-data.sh && sh /data/adb/modules/razr-omarchnix/boot-completed.sh && sh /data/adb/modules/razr-omarchnix/service.sh'"
        echo "Live activation complete (reboot or pass --reboot when you also want PackageManager to re-scan new RRO APKs)."
      fi
    '';
  };
in
{
  package = modulePackage;
  deploy = deployApp;
}
