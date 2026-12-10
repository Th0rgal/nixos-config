# Declarative Pi coding agent CLI (`pkgs.pi-coding-agent`) and Orb Router / local Bonsai provider sync.
{
  inputs,
  inventory,
  pkgs,
  ...
}:
let
  # Pi commits as the agent identity, not as Thomas.
  piAgent =
    (import ../../lib/agent-git.nix {
      inherit pkgs;
      inherit (inventory.user) agent;
    }).wrap
      pkgs.pi-coding-agent;

  syncScript = pkgs.writeText "pi-orbrouter-sync.py" (builtins.readFile ./pi-orbrouter-sync.py);
in
{
  home.packages = [ piAgent ];

  # Orb's Pi extension, from the pinned Orb source: Pi turns that Orb runs on this laptop with
  # its own logins get the same bridge as on fleet nodes (turbo-lean MCP tools, the `lake build`
  # guard, the read-only `--plan` mode). Pi loads `~/.pi/agent/extensions/<name>/index.ts`.
  home.file.".pi/agent/extensions/orb/index.ts".source = "${inputs.orb}/pi/orb-extension/index.ts";

  # Provision the Orb Router proxy key and refresh ~/.pi/agent/models.json from the network
  # in a user service, never during `home-manager` activation: a switch stays offline-safe,
  # and failures are visible in `journalctl --user -u pi-orbrouter-sync`.
  systemd.user.services.pi-orbrouter-sync = {
    Unit = {
      Description = "Sync Pi Orb Router provider key and model catalog";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${syncScript}";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.timers.pi-orbrouter-sync = {
    Unit.Description = "Daily Pi Orb Router model refresh";
    Timer = {
      OnCalendar = "daily";
      RandomizedDelaySec = "1h";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
