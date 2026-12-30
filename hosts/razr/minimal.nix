# SideSystem "low resources" boot profile.
#
# The container (toggled from the SideSystem app or the QS tile) boots into a
# genuinely minimal system: no Bonsai/orb stack, no hardware daemons, no cloud
# mounts, no backup/sync timers. All of those live behind the on-demand
# `sidesystem-services.target` (system + user manager) and are started only
# when explicitly requested:
#
#   sidesystem-ctl services start     # Bonsai proxy, orb-core-local, orb-node,
#                                     # UPower/Fprint/FIDO2 daemons, audio
#                                     # bridge, cloud mounts, user timers
#   sidesystem-ctl desktop start      # starts the services target first, then
#                                     # Hyprland/sway + wayvnc as before
#   sidesystem-ctl desktop stop       # stops the desktop AND the services
#
# The user's systemd manager (user@1000: PipeWire, D-Bus, gvfs) is on demand
# too: lingering is off at boot (hardware.nix); `services start` enables it at
# runtime and `services stop` disables it (an SSH login still gets its own).
#
# SSH stays reachable in minimal mode without an always-on daemon via
# socket activation (`services.openssh.startWhenNeeded` in default.nix).
{
  config,
  lib,
  inventory,
  ...
}:
let
  inherit (inventory) user;
  target = "sidesystem-services.target";

  # System services that used to be `wantedBy = [ "multi-user.target" ]`.
  useContainerLinfer = config.services.lean-infer.enable or false;
  useBonsaiProxy = (config.services.bonsai-proxy.enable or false) && !useContainerLinfer;
  onDemandServices =
    lib.optional useContainerLinfer "lean-infer"
    ++ lib.optional useBonsaiProxy "bonsai-proxy"
    ++ [
      "orb-core-local"
      "orb-node"
      "sidesystem-upowerd"
      "sidesystem-fprintd"
      "sidesystem-fido2"
    ];

  # Home Manager user services that used to be `WantedBy = [ "default.target" ]`
  # (they ran from the lingered user session even with no desktop).
  onDemandUserServices = [
    "helium-wallpaper"
    "opencode-orbrouter-sync"
    "pi-orbrouter-sync"
    "rclone-apple"
    "rclone-google"
    "remarkable-watch"
  ];

  # Home Manager user timers that used to be `WantedBy = [ "timers.target" ]`.
  onDemandUserTimers = [
    "backup-verify"
    "omarchnix-autotrash"
    "opencode-orbrouter-sync"
    "pi-orbrouter-sync"
    "rclone-keepwarm"
    "remarkable-pull"
    "restic-backups-razr"
  ];

  retarget = _: {
    wantedBy = lib.mkForce [ target ];
    # Stopping the target stops its members too.
    unitConfig.PartOf = [ target ];
  };

  retargetUser = _: {
    Install.WantedBy = lib.mkForce [ target ];
    Unit.PartOf = [ target ];
  };
in
{
  systemd.targets.sidesystem-services.description = "SideSystem on-demand services (local inference, Orb, hardware daemons)";
  systemd.user.targets.sidesystem-services.description =
    "SideSystem on-demand user services (audio bridge, cloud, timers)";

  systemd.services = lib.genAttrs onDemandServices retarget // {
    # Lean-Mesh is owned by Android: the WireGuard links live in the Android network
    # namespace (shared with the container) and are brought up/down by the Lean-Mesh
    # tile (`sidesystem-ctl mesh up|down`), even with the container stopped. These
    # units only failed at boot here (`nft` cannot initialise its netlink cache on
    # this kernel), so they are kept installed for the ctl but never started at boot.
    lean-mesh-paloma.wantedBy = lib.mkForce [ ];
    lean-mesh-personal.wantedBy = lib.mkForce [ ];
  };
  # Its service Requires= lean-mesh-personal, so every run just re-failed that unit.
  systemd.timers.lean-mesh-personal-roam.wantedBy = lib.mkForce [ ];

  # NixOS-defined user unit (audio bridge) follows the user-manager target.
  systemd.user.services.sidesystem-audio-bridge = retarget null;

  home-manager.users.${user.username}.systemd.user = {
    services = lib.genAttrs onDemandUserServices retargetUser;
    timers = lib.genAttrs onDemandUserTimers retargetUser;
    paths.helium-wallpaper = retargetUser null;
  };
}
