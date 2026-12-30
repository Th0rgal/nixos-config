# Motorola Razr 60 Ultra — Thomas's pocket NixOS workstation (SideSystem container).
# Shared workstation apps, policies, keyring, IME, remote builder, and backups live in
# `hosts/common/workstation.nix`; Razr hardware/container plumbing lives in `./hardware.nix`.
{
  config,
  lib,
  pkgs,
  inventory,
  ...
}:
{
  imports = [
    ../common/workstation.nix
    ../common/orb-node.nix
    ./hardware.nix
    ./bonsai.nix
    ./lean-infer.nix
    ./minimal.nix
  ];

  networking.hostName = "razr";

  services.orb-node = {
    enable = true;
    deviceKind = "phone";
    binaryPath = "/home/thomas/.local/bin/sandboxed-node";
  };

  omarchnix.mesh =
    inventory.meshByHost.razr or {
      enable = false;
      instances = { };
    };

  # Low-resources boot: the desktop stack is installed but nothing heavy
  # starts at boot — the container comes up minimal and the desktop/services
  # are loaded on demand (see ./minimal.nix and `sidesystem-ctl services`).
  omarchnix.desktop.onDemand.enable = true;

  services.openssh = {
    enable = true;
    # Socket activation: no idle sshd in the "low resources" boot mode
    # (see ./minimal.nix), but SSH stays reachable — the listener socket is
    # held by PID 1 and sshd is spawned per connection.
    startWhenNeeded = true;
    ports = [ 2222 ];
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
      # Pubkey-only SSH inside an Android container avoids pam_unix/unix_chkpwd
      # failures under Android SELinux.
      UsePAM = false;
    };
  };

  environment.systemPackages =
    with pkgs;
    [
      # Pure-Wayland headless streaming (`sunshine` UDP + `wayvnc` input/fallback)
      sunshine
      wayvnc
    ]
    ++
      lib.optionals
        (
          !(
            (config.services.lean-infer.enable or false)
            || (config.services.razr.androidHostLinfer.enable or false)
          )
        )
        [
          # Local Adreno 830 Vulkan LLM inference
          (llama-cpp.override { vulkanSupport = true; })
        ];

  # First-install release of this host's state. Never bump it to "upgrade"; it only
  # changes when the machine is reinstalled.
  system.stateVersion = "25.05";
}
