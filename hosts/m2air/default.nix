# MacBook Air M2 — Thomas's personal NixOS host configuration.
# Shared workstation apps, policies, keyring, IME, remote builder, and backups live in
# `hosts/common/workstation.nix`; this file holds only Apple Silicon / laptop specifics.
{
  config,
  lib,
  pkgs,
  inventory,
  ...
}:
let
  inherit (inventory) user;
  smartconnectLinux = pkgs.callPackage ../../pkgs/smartconnect-linux.nix { };
in
{
  imports = [
    ../common/workstation.nix
    ../common/orb-node.nix
    ./hardware.nix
    ./fuse-search.nix
    ./bench.nix
    ./gnosisvpn.nix
    ./usb-tether.nix
  ];

  networking.hostName = "m2air";

  services.orb-node = {
    enable = true;
    deviceKind = "laptop";
    binaryPath = "/home/thomas/.local/bin/sandboxed-node";
    bind = "10.88.0.100:4190";
    meshInterface = "wg-leanmesh0";
    allowCoreFrom = "10.88.0.1";
    extraLabels = [ "manual-only" ];
  };

  omarchnix = {
    # Live systemd job tree on the boot console (also answers the LUKS prompt).
    # Roll back from the GRUB menu, or set this to false, if the console misbehaves.
    boot.bootvine.enable = true;
    containers.enable = true;
    services.sharing = {
      airdrop.enable = true;
      quickshare.enable = true;
      nearby.enable = true;
      kdeconnect.enable = true;
    };
    mesh = inventory.meshByHost.m2air or inventory.mesh;
    macTether.enable = true;
    desktop = {
      touchpad = {
        naturalScroll = false;
        scrollFactor = 0.5;
        # macOS default: pressing clicks, a light touch never does.
        tapToClick = false;
      };
      macos.gestures = true;
      autostartTty = {
        enable = true;
        unlockKeyringFromLuks = true;
      };
    };
    hardware.m2air = {
      telemetry.enable = true;
      adaptiveBrightness.enable = true;
      enable = true;
      chargeControlEndThreshold = 90;
      chargeControlStartThreshold = null;
      keyboardBacklight = {
        defaultBrightness = 50;
        enforceOnBoot = false;
      };
      touchId = {
        enable = lib.mkDefault false;
        requirePasswordAfterBoot = true;
        fido.enable = true;
      };
    };
  };

  # Motorola Smart Connect CLI/daemon package kept available for manual use, but
  # `smartconnectd` is NOT auto-started: while unpaired it holds a permanent BlueZ
  # BLE advertisement slot (`0x5246`) that causes `omarchy-quickshare` to fail
  # closed on BLE discovery.
  environment.systemPackages = [ smartconnectLinux ];

  systemd.user.services.smartconnectd = {
    description = "Motorola Smart Connect Linux daemon (smartconnectd, manual start)";
    after = [ "graphical-session.target" ];
    serviceConfig = {
      ExecStart = "${smartconnectLinux}/bin/smartconnectd";
      Restart = "on-failure";
      RestartSec = 3;
    };
  };

  home-manager.users.${user.username} = {
    programs.omarchnix = {
      sharing.kdeconnect.androidMirroring.enable = false;
      oura = {
        enable = true;
        keyFile = config.thomas.secrets.path "oura_auth_key" "/home/${user.username}/.config/oura/key.hex";
      };
    };
  };

  # YubiKey PIV SSH agent for the Paloma fleet admin key (`thomas-yubikey-admin`).
  services.yubikey-agent.enable = true;

  # Hardware wallet USB/HID udev permissions for Ledger Wallet (Ledger Live),
  # Sparrow Wallet, and browser WebHID/WebUSB (Coldcard, Trezor, BitBox02, Jade).
  hardware.ledger.enable = true;
  services.udev.packages = [ pkgs.sparrow ];

  # Forward Umbrel Home's Bitcoin Core RPC (`127.0.0.1:8332`) over `wg-homemesh0` SSH
  # so Sparrow connects cleanly both at home (Direct P2P) and roaming (relay) without
  # punching Docker forwarding holes through `home_mesh`'s `mesh_forward` drop policy.
  systemd.user.services.umbrel-bitcoin-tunnel = {
    description = "SSH tunnel to Umbrel Home Bitcoin Core RPC (127.0.0.1:8332)";
    wantedBy = [ "default.target" ];
    after = [ "network-online.target" ];
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      ExecStart = "${pkgs.openssh}/bin/ssh -NT -o BatchMode=yes -o ExitOnForwardFailure=yes -o ConnectTimeout=10 -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -L 127.0.0.1:8332:127.0.0.1:8332 umbrel";
      Restart = "always";
      RestartSec = 10;
    };
  };

  # Keep Apple M2 ISO physical `~`/`` ` `` key next to Left Shift (<TLDE>) instead of
  # hid_apple's automatic ISO swap, without altering Stage-1 LUKS passphrase entry.
  # Also ensure `/etc/nixos` points to the live `nixos-config` repo if missing.
  systemd.tmpfiles.rules = [
    "L /etc/nixos - - - - /home/${user.username}/work/nixos/nixos-config"
    "w /sys/module/hid_apple/parameters/iso_layout - - - - 0"
  ];

  users.users.${user.username} = {
    extraGroups = [
      "wheel"
      "video"
      "render"
      "accel"
      "audio"
      "input"
      "networkmanager"
    ];
    openssh.authorizedKeys.keys = user.sshKeys.m2airAuthorized;
  };

  # First-install release of this host's state. Never bump it to "upgrade"; it only
  # changes when the machine is reinstalled.
  system.stateVersion = "25.05";
}
