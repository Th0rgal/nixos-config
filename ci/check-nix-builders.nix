# Evaluate the rollout without the private inventory or any network connections.
{ nixpkgs, builderModule }:
let
  stub = import ./inventory-stub;
  cache = "https://nix.lean.ci";
  defaultKey = "leanci-nix-cache-1:unRQ3lEgZ1yNY/AkuLHIY+pRi1pRTnrV9us8PF+N9YQ=";
  key = "leanci-nix-cache-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  evaluate =
    hostName: module: leanci:
    let
      system = import (nixpkgs + "/nixos/lib/eval-config.nix") {
        system = "aarch64-linux";
        specialArgs = {
          inventory = stub // {
            inherit leanci;
          };
          inputs.omarchnix.nixosModules =
            if module == null then
              { }
            else
              {
                leanciBuilder = module;
              };
        };
        modules = [
          (
            { lib, ... }:
            {
              imports = [ ../hosts/common/nix-builders.nix ];
              options.thomas.secrets.path = lib.mkOption { type = lib.types.raw; };
              config = {
                networking = { inherit hostName; };
                system.stateVersion = "26.05";
                thomas.secrets.path = _: fallback: fallback;
              };
            }
          )
        ];
      };
    in
    system.config;
  check =
    host: module: settings: gateway: expectedKey:
    let
      cfg = evaluate host module settings;
      machines = cfg.nix.buildMachines;
      nix = cfg.nix.settings;
      cached = expectedKey != null;
    in
    assert builtins.length machines == (if gateway then 2 else 1);
    assert builtins.any (m: m.hostName == stub.builder.hostName && m.sshUser == "nixbuild") machines;
    assert
      builtins.any (
        m: m.hostName == "build.nix.lean.ci" && m.sshUser == "arm64" && m.speedFactor > 8
      ) machines == gateway;
    assert builtins.elem "https://omarchnix-nix-cache-gra.s3.gra.io.cloud.ovh.net" nix.substituters;
    assert builtins.elem cache (nix.extra-substituters or [ ]) == cached;
    assert (!cached) || builtins.elem expectedKey (nix.extra-trusted-public-keys or [ ]);
    assert nix.fallback && nix.builders-use-substitutes;
    cfg.environment.etc."nix/machines".text;
  ready = {
    cacheKey = key;
    enableGateway = true;
    hostCA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBOq3cP8E7kVZV9x9p4Bq3P0vAa2s3jT8Qd6xW8hX3nK";
  };
in
{
  oldPin = check "m2air" null { } false null;
  default = check "m2air" builderModule { } false defaultKey;
  defaultRazr = check "razr" builderModule { } false defaultKey;
  optOut = check "m2air" builderModule { cacheKey = null; } false null;
  cacheOnly = check "m2air" builderModule { cacheKey = key; } false key;
  gateway = check "m2air" builderModule ready true key;
  otherHost = check "razr" builderModule ready false key;
}
