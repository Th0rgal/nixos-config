{
  pkgs,
  inputs,
  lib,
  ...
}:
let
  jobs = {
    spark-tools = ./refresh.sh;
    spark-stage = ./stage.sh;
  };
  mkJob = name: script: {
    description = "Refresh ${name} from GitHub";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [
      pkgs.git
      pkgs.nix
      pkgs.coreutils
      pkgs.diffutils
      pkgs.openssh
    ];
    environment = {
      INSTALLED_FLAKE = "path:${inputs.self.outPath}";
      GIT_TERMINAL_PROMPT = "0";
    };
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = name;
      Nice = 15;
      IOSchedulingClass = "idle";
      Restart = "no";
      TimeoutStartSec = "6h";
    };
    script = builtins.readFile script;
  };
in
{
  systemd.services = lib.mapAttrs mkJob jobs;
  systemd.timers = lib.mapAttrs (_: _: {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/15";
      RandomizedDelaySec = "45s";
      Persistent = true;
    };
  }) jobs;
}
