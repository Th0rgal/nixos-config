{ pkgs, ... }:
let
  compose = "/etc/spark/inference/compose.yaml";
  dockerCompose = "${pkgs.docker-compose}/bin/docker-compose --file ${compose}";
in
{
  # Only an explicitly provisioned, root-owned deployment starts a provider.
  systemd.services.spark-inference = {
    wantedBy = [ "multi-user.target" ];
    after = [
      "docker.service"
      "network-online.target"
    ];
    wants = [ "network-online.target" ];
    requires = [ "docker.service" ];
    unitConfig = {
      ConditionPathExists = compose;
      RequiresMountsFor = [
        "/etc/spark/inference"
        "/srv/models"
      ];
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Slice = "inference.slice";
      ExecStart = "${dockerCompose} up -d --wait --pull never";
      ExecStop = "${dockerCompose} stop";
      TimeoutStartSec = "15min";
    };
  };
  # Share Docker's NVIDIA CDI setup. Credentials and checkpoints stay outside Nix.
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "spark-train";
      runtimeInputs = [ pkgs.docker ];
      text = ''
        if (( $# == 0 )); then
          echo "usage: spark-train [docker run options] IMAGE [COMMAND...]" >&2
          exit 2
        fi
        exec docker run --rm --init --device=nvidia.com/gpu=all \
          --cgroup-parent=training.slice --shm-size=16g "$@"
      '';
    })
  ];
}
