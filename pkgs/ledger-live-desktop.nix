{
  lib,
  stdenv,
  fetchurl,
  appimageTools,
  asar,
  autoPatchelfHook,
  desktop-file-utils,
  electron_45-bin,
  makeWrapper,
}:
let
  pname = "ledger-live-desktop";
  version = "4.30.0";
  zcashUtilsVersion = "2.10.0";

  # Ledger only ships an x86_64 Linux AppImage, but its app.asar is pure JS/Electron
  # (using Chromium WebHID for Ledger USB devices) apart from `@ledgerhq/zcash-utils`,
  # which Ledger publishes for `linux-arm64-gnu` on npm. Unpacking app.asar onto native
  # `electron_45-bin` gives a fully native aarch64-linux + x86_64-linux build.
  src = fetchurl {
    url = "https://download.live.ledger.com/${pname}-${version}-linux-x86_64.AppImage";
    hash = "sha256-ca8hz4LmMzxbwtE7cD2M8gUMad0E21J2r6ElyEb8yyk=";
  };

  zcashUtilsArm64 = fetchurl {
    url = "https://registry.npmjs.org/@ledgerhq/zcash-utils-linux-arm64-gnu/-/zcash-utils-linux-arm64-gnu-${zcashUtilsVersion}.tgz";
    hash = "sha256-ZPYbbjnktAgatekiCFGEd/0tsSh0TAJMyJqrcuXUJts=";
  };

  appimageContents = appimageTools.extract {
    inherit pname version src;
  };
in
stdenv.mkDerivation {
  inherit pname version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [
    asar
    autoPatchelfHook
    desktop-file-utils
    makeWrapper
  ];

  buildInputs = [
    stdenv.cc.cc.lib
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/share/${pname}" "$out/share/applications" "$out/share/icons"
    asar extract "${appimageContents}/resources/app.asar" "$out/share/${pname}/app"
    chmod -R u+w "$out/share/${pname}/app"
    cp -rf --no-preserve=mode "${appimageContents}/resources/app.asar.unpacked/." "$out/share/${pname}/app/"

    ${lib.optionalString stdenv.hostPlatform.isAarch64 ''
      rm -rf "$out/share/${pname}/app/node_modules/@ledgerhq/zcash-utils-linux-x64-gnu"
      mkdir -p "$out/share/${pname}/app/node_modules/@ledgerhq/zcash-utils-linux-arm64-gnu"
      tar -xzf "${zcashUtilsArm64}" --strip-components=1 \
        -C "$out/share/${pname}/app/node_modules/@ledgerhq/zcash-utils-linux-arm64-gnu"
    ''}

    cp -r --no-preserve=mode "${appimageContents}/usr/share/icons/hicolor" "$out/share/icons/hicolor"
    for dir in "$out/share/icons/hicolor"/*/apps; do
      if [ -f "$dir/ledger-live-desktop.png" ]; then
        ln -s ledger-live-desktop.png "$dir/ledger-wallet.png"
      fi
    done

    install -Dm644 "${appimageContents}/ledger-live-desktop.desktop" \
      "$out/share/applications/ledger-live-desktop.desktop"
    substituteInPlace "$out/share/applications/ledger-live-desktop.desktop" \
      --replace-fail "Exec=AppRun --no-sandbox %U" "Exec=${pname} %U"
    # Electron on Wayland exports `app_id = ledger-wallet` (slugified from
    # `productName = "Ledger Wallet"`), whereas the upstream AppImage desktop
    # entry sets `StartupWMClass=Ledger Wallet`; align it so docks/launchers
    # match the running window to this desktop entry and its icon.
    desktop-file-edit \
      --add-category=Office \
      --set-key=StartupWMClass \
      --set-value=ledger-wallet \
      --set-key=Keywords \
      --set-value="ledger;live;ledger-live;wallet;crypto;hardware;" \
      "$out/share/applications/ledger-live-desktop.desktop"
    desktop-file-validate "$out/share/applications/ledger-live-desktop.desktop"

    makeWrapper "${electron_45-bin}/bin/electron" "$out/bin/${pname}" \
      --set ELECTRON_IS_DEV 0 \
      --set CHROME_DESKTOP "ledger-live-desktop.desktop" \
      --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform=wayland --enable-features=WaylandWindowDecorations --enable-wayland-ime=true}}" \
      --add-flags "$out/share/${pname}/app"

    runHook postInstall
  '';

  meta = {
    description = "Ledger Wallet (Ledger Live) desktop application for Ledger hardware wallets";
    homepage = "https://www.ledger.com/ledger-live/";
    license = lib.licenses.mit;
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
    mainProgram = pname;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
