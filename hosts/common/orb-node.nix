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
      default = config.thomas.secrets.path "orb_node_env" "/etc/orb-node.env";
      description = "Environment file containing SANDBOXED_NODE_TOKEN (provisioned via sops-nix).";
    };

    bind = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1:4190";
      description = "Address:port to bind sandboxed-node on (use wg-leanmesh0 IP for Core dispatch).";
    };

    meshInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional mesh interface (e.g. wg-leanmesh0) to open for Core dispatch.";
    };

    allowCoreFrom = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional Core IPv4 address (e.g. 10.88.0.1) allowed to reach the node port on meshInterface.";
    };

    extraLabels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "manual-only" ];
      description = "Additional node labels appended to SANDBOXED_NODE_LABELS (e.g. \"manual-only\").";
    };
  };

  config = lib.mkIf cfg.enable (
    let
      bindPort = lib.last (lib.splitString ":" cfg.bind);
    in
    {
      networking.firewall = lib.mkIf (cfg.meshInterface != null && cfg.allowCoreFrom != null) {
        extraCommands = lib.mkAfter ''
          iptables -w -A nixos-fw -i ${cfg.meshInterface} -s ${cfg.allowCoreFrom} -p tcp --dport ${bindPort} -j nixos-fw-accept
        '';
        extraStopCommands = lib.mkAfter ''
          iptables -w -D nixos-fw -i ${cfg.meshInterface} -s ${cfg.allowCoreFrom} -p tcp --dport ${bindPort} -j nixos-fw-accept 2>/dev/null || true
        '';
      };

      systemd.services.orb-node = {
        description = "Orb remote runner node (${cfg.nodeId} · ${cfg.deviceKind})";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
        ]
        ++ lib.optional (cfg.meshInterface == "wg-leanmesh0") "lean-mesh-paloma.service";
        wants = [ "network-online.target" ];
        unitConfig.ConditionPathExists = cfg.environmentFile;
        path = [
          pkgs.sqlite
          pkgs.python3
          pkgs.git
          pkgs.bash
          pkgs.curl
          pkgs.gnutar
          pkgs.gzip
          "/etc/profiles/per-user/thomas"
          "/run/current-system/sw"
        ];
        environment = {
          SANDBOXED_NODE_CORE_URL = cfg.coreUrl;
          SANDBOXED_NODE_ID = cfg.nodeId;
          SANDBOXED_NODE_LABELS = lib.concatStringsSep "," (
            [
              "device:${cfg.deviceKind}"
              "arch:${pkgs.stdenv.hostPlatform.parsed.cpu.name}"
            ]
            ++ cfg.extraLabels
          );
          SANDBOXED_NODE_WORK_DIR = "/home/thomas/.local/share/orb-node";
          SANDBOXED_NODE_CAPACITY = "2";
          SANDBOXED_NODE_BIND = cfg.bind;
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
          TimerSlackNSec = "50ms";
        }
        // lib.optionalAttrs (config.omarchnix.hardware.m2air.efficiencyCoreSteering or false) {
          CPUAffinity = "0-3";
        };
      };
    }
  );
}
