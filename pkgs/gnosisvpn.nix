{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  wrapGAppsHook3,
  cairo,
  dbus,
  gcc-unwrapped,
  gdk-pixbuf,
  glib,
  gtk3,
  libayatana-appindicator,
  libsoup_3,
  pango,
  webkitgtk_4_1,
}:
let
  pname = "gnosisvpn";
  version = "1.3.1";

  # Prefer immutable GitHub Releases over the APT pool, which prunes older .deb
  # files on every release and breaks historical NixOS rebuilds with HTTP 404.
  fetchDeb =
    arch: hash:
    fetchurl {
      urls = [
        "https://github.com/gnosis/gnosis_vpn/releases/download/v${version}/gnosisvpn_${version}_${arch}.deb"
        "https://download.vpn.gnosis.eth.limo/linux/apt/pool/main/g/gnosisvpn/gnosisvpn_${version}_${arch}.deb"
      ];
      inherit hash;
    };

  srcs = {
    aarch64-linux = fetchDeb "arm64" "sha256-NblDyjibbLtIMsbH496Jghk+jlpzLY0jEfqCflgz2S4=";
    x86_64-linux = fetchDeb "amd64" "sha256-9W7Ig07ZbHANb6y57bfp2hL2Ms2U/2u2jrQ6jW1TUY0=";
  };
in
stdenvNoCC.mkDerivation {
  inherit pname version;

  src =
    srcs.${stdenvNoCC.hostPlatform.system}
      or (throw "gnosisvpn: unsupported system ${stdenvNoCC.hostPlatform.system}");

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    cairo
    dbus
    gcc-unwrapped.lib
    gdk-pixbuf
    glib
    gtk3
    libayatana-appindicator
    libsoup_3
    pango
    webkitgtk_4_1
  ];

  strictDeps = true;
  dontWrapGApps = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb --fsys-tarfile "$src" | tar -x --no-same-owner --no-same-permissions
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin" "$out/lib" "$out/share" "$out/etc"
    cp -a usr/bin/. "$out/bin/"
    chmod 0755 "$out/bin/"*

    cp -a "usr/lib/Gnosis VPN" "$out/lib/Gnosis VPN"
    cp -a usr/share/. "$out/share/"
    cp -a etc/gnosisvpn "$out/etc/gnosisvpn"

    mv "$out/share/applications/Gnosis VPN.desktop" "$out/share/applications/gnosis_vpn-app.desktop"
    substituteInPlace "$out/share/applications/gnosis_vpn-app.desktop" \
      --replace-quiet "Exec=gnosis_vpn-app" "Exec=$out/bin/gnosis_vpn-app"

    runHook postInstall
  '';

  preFixup = ''
    wrapProgram "$out/bin/gnosis_vpn-app" \
      "''${gappsWrapperArgs[@]}" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libayatana-appindicator ]}" \
      --prefix XDG_DATA_DIRS : "$out/share"
  '';

  meta = {
    description = "Decentralized, trustless, uncensorable VPN powered by HOPR";
    homepage = "https://vpn.gnosis.eth.limo/";
    license = lib.licenses.gpl3Only;
    mainProgram = "gnosis_vpn-app";
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
