# Allow the cache and SSH gateway to roll out independently. Old omarchnix
# pins and inventories without verified public keys keep the current setup.
{
  config,
  inputs,
  lib,
  pkgs,
  inventory,
  ...
}:
let
  defaultCacheKey = "leanci-nix-cache-1:unRQ3lEgZ1yNY/AkuLHIY+pRi1pRTnrV9us8PF+N9YQ=";
  secretPath = config.thomas.secrets.path;
  module = inputs.omarchnix.nixosModules.leanciBuilder or null;
  settings = inventory.leanci or { };
  # The Asahi profile already provides the signed OVH cache.
  asahiCache = (config.omarchnix.enable or false) && (config.omarchnix.profile or "") == "asahi";
  cacheKey = settings.cacheKey or defaultCacheKey;
  gateway =
    module != null && config.networking.hostName == "m2air" && (settings.enableGateway or false);
  signingKey = secretPath "nix_signing_key" "/etc/nix/signing-key.sec";
  nix = lib.getExe' config.nix.package "nix";

  # Nix signs what it builds here, but not what a remote builder returns. The next builder
  # would then refuse that path as an input. Sign it on arrival: this store already accepted it.
  # A failure here must not fail the build.
  signOutputs = pkgs.writeShellScript "nix-sign-outputs" ''
    set -f
    [ -r ${signingKey} ] || exit 0
    # shellcheck disable=SC2086
    ${nix} --extra-experimental-features nix-command store sign --key-file ${signingKey} $OUT_PATHS ||
      echo "could not sign $OUT_PATHS" >&2
    exit 0
  '';
  signOlderOutputs = pkgs.writeShellScript "nix-sign-older-outputs" ''
    set -euo pipefail
    [ -r ${signingKey} ] || exit 0
    export NIX_CONFIG='extra-experimental-features = nix-command'
    ${nix} path-info --all --json --json-format 1 |
      ${lib.getExe pkgs.jq} -r 'to_entries[] | select(.value != null and .value.ca == null and (.value.signatures // []) == []) | .key' |
      ${pkgs.findutils}/bin/xargs -r -n 200 ${nix} store sign --key-file ${signingKey}
    touch "$STATE_DIRECTORY/done"
  '';
in
{
  imports = lib.optional (module != null) module;

  # Nixpkgs generates sshd.conf-final locally. A previously imported copy
  # may have no signature the remote store accepts. Run the inexpensive
  # validation beside its input, preserving the upstream command and flags.
  options.system.checks = lib.mkOption {
    apply = map (
      check:
      if check.name == "check-sshd-config" then
        check.overrideAttrs (_: {
          preferLocalBuild = true;
        })
      else
        check
    );
  };

  config = lib.mkMerge [
    (lib.optionalAttrs (module != null) {
      omarchnix.leanciBuilder = {
        inherit cacheKey;
        enable = gateway;
      }
      // lib.optionalAttrs (settings.enableGateway or false) {
        inherit (settings) hostCA;
        identityFile = secretPath "nix_builder_leanci_key" "/root/.ssh/nix-builder-leanci";
      };
    })
    {
      # Remote Nix builder offload to dgx-spark (20-core aarch64, 119 GB RAM).
      # Each workstation signs its own inputs with its host-unique signing key and connects
      # as least-privilege `nixbuild`; when off-mesh, Nix transparently falls back locally.
      nix = {
        distributedBuilds = true;
        buildMachines = [
          {
            inherit (inventory.builder) hostName;
            protocol = "ssh-ng";
            sshUser = "nixbuild";
            sshKey = secretPath "nix_builder_spark_key" "/root/.ssh/nix-builder-spark";
            systems = [ "aarch64-linux" ];
            # Cap concurrent remote jobs to 4 so parallel NAR uploads don't saturate
            # high-latency WAN/mesh links and trigger SSH Broken pipe timeouts.
            maxJobs = 4;
            speedFactor = 8;
            supportedFeatures = [
              "big-parallel"
              "nixos-test"
              "benchmark"
            ];
          }
        ];
        settings = {
          substituters = lib.optional (!asahiCache) "https://omarchnix-nix-cache-gra.s3.gra.io.cloud.ovh.net";
          trusted-public-keys = lib.optional (
            !asahiCache
          ) "omarchnix-nix-cache-1:M8fGRfL4iXCG5onJ3hXe9c3/snMFHYOKSVCp/2cM7Fg=";
          builders-use-substitutes = true;
          connect-timeout = 15;
          fallback = true;
          # Allow wheel users to pass `--option builders ""` (used by `rebuild --local`).
          trusted-users = [
            "root"
            "@wheel"
          ];
          secret-key-files = [ signingKey ];
          post-build-hook = signOutputs;
        };
      };
      # Once: outputs that arrived before the hook existed.
      systemd.services.nix-sign-older-outputs = {
        description = "Sign remotely built store paths that have no signature";
        wantedBy = [ "multi-user.target" ];
        after = [ "nix-daemon.socket" ];
        unitConfig.ConditionPathExists = "!/var/lib/nix-sign-older-outputs/done";
        serviceConfig = {
          Type = "exec"; # do not hold up activation while it reads the whole store
          StateDirectory = "nix-sign-older-outputs";
          Nice = 19;
          IOSchedulingClass = "idle";
          ExecStart = signOlderOutputs;
        };
      };
      programs.ssh = {
        knownHosts.${inventory.builder.hostName}.publicKey = inventory.builder.hostKey;
        extraConfig = ''
          Host ${inventory.builder.hostName}
            ConnectTimeout 15
            Compression yes
            ServerAliveInterval 30
            ServerAliveCountMax 10
            TCPKeepAlive yes
        '';
      };
    }
  ];
}
