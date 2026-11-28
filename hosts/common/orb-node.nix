# Declarative Orb remote runner node (`sandboxed-node`) for bidirectional m2air <-> razr missions.
# Connects outbound to https://orbcore.thomas.md over lean-mesh/HTTPS; keeps model RAM at 0 MiB
# on Razr when idle (bonsai-proxy handles wake-on-request + 180s idle-unload).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.orb-node;
in
{
  options.services.orb-node = {
    enable = lib.mkEnableOption "Orb remote runner node (sandboxed-node)";

    coreUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://orbcore.thomas.md";
      description = "Orb Core control plane URL.";
    };

    nodeId = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Node identifier registered with Orb Core.";
    };

    deviceKind = lib.mkOption {
      type = lib.types.enum [
        "laptop"
        "phone"
        "server"
      ];
      default = "laptop";
      description = "Device icon/category advertised to Orb clients.";
    };

    binaryPath = lib.mkOption {
      type = lib.types.str;
      default = "/usr/local/bin/sandboxed-node";
      description = "Path to the sandboxed-node binary.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/orb-node.env";
      description = "Optional environment file containing ORB_NODE_TOKEN (provisioned via sops-nix).";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.orb-node = {
      description = "Orb remote runner node (${cfg.nodeId} · ${cfg.deviceKind})";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment = {
        SANDBOXED_NODE_CORE_URL = cfg.coreUrl;
        SANDBOXED_NODE_ID = cfg.nodeId;
        SANDBOXED_NODE_LABELS = "device:${cfg.deviceKind},arch:${pkgs.stdenv.hostPlatform.parsed.cpu.name}";
        SANDBOXED_NODE_WORK_DIR = "/home/thomas/.local/share/orb-node";
        SANDBOXED_NODE_CAPACITY = "2";
        SANDBOXED_NODE_BIND = "127.0.0.1:4190";
        HOME = "/home/thomas";
      };
      serviceConfig = {
        User = "thomas";
        Group = "users";
        EnvironmentFile = "-${cfg.environmentFile}";
        ExecStart = pkgs.writeShellScript "orb-node-start" ''
          set -euo pipefail
          if [ ! -x "${cfg.binaryPath}" ]; then
            echo "orb-node binary not found at ${cfg.binaryPath}; waiting for provisioning" >&2
            exit 0
          fi
          exec "${cfg.binaryPath}"
        '';
        Restart = "on-failure";
        RestartSec = "5s";
      };
    };
  };
}
