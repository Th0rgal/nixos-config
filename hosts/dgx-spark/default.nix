{
  lib,
  pkgs,
  inputs,
  inventory,
  ...
}:
let
  gateway = inventory.leanci or { };
  worker = user: home: environmentFile: { inherit user home environmentFile; };
  account = uid: group: home: {
    inherit uid group home;
    isSystemUser = true;
    createHome = true;
  };
  tools = inputs.self.packages.aarch64-linux.spark-tools;
in
{

  imports = [
    inputs.omarchnix.nixosModules.sparkCompute
    (inputs.spark-hardware + "/modules/dgx-spark.nix")
    ./updates.nix
    ./gpu.nix
    ../common/secrets.nix
    ./mesh.nix
  ];
  networking.hostName = "dgx-spark";
  system.stateVersion = "26.05";
  boot.loader.systemd-boot = {
    enable = true;
    configurationLimit = 5;
  };
  boot.loader.efi.canTouchEfiVariables = false;
  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "uas"
    "usb_storage"
    "sd_mod"
  ];
  fileSystems."/" = {
    device = "/dev/disk/by-label/SPARKROOT";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/SPARKEFI";
    fsType = "vfat";
    options = [ "umask=0077" ];
  };
  hardware.dgx-spark.enable = true;
  services.dgx-dashboard.enable = lib.mkForce false;
  hardware.nvidia.nvidiaSettings = lib.mkForce false;
  virtualisation.podman = {
    enable = lib.mkForce false;
    dockerCompat = lib.mkForce false;
    dockerSocket.enable = lib.mkForce false;
  };
  virtualisation.docker = {
    enable = true;
    daemon.settings = {
      log-driver = "local";
    };
  };
  omarchnix = {
    enable = true;
    desktop.enable = false;
    containers.enable = false;
    leanciBuilder = {
      enable = gateway.enableGateway or true;
    }
    // lib.optionalAttrs (gateway.enableGateway or true) {
      hostCA = gateway.hostCA or (lib.trim (builtins.readFile ./lean-ci-ca.pub));
      identityFile = "/run/secrets/nix_builder_leanci_key";
    }
    // lib.optionalAttrs (gateway ? cacheKey) { inherit (gateway) cacheKey; };
    sparkCompute = {
      enable = true;
      inherit tools;
      node = inputs.orb.packages.aarch64-linux.orb-core.leanNode;
      workers = {
        sandboxed-node = worker "sandboxed-node" "/var/lib/sandboxed-node" "/etc/sandboxed-node.env";
        sandboxed-node-admin = worker "spark-admin" "/var/lib/spark-admin" "/etc/sandboxed-node-admin.env";
      };
    };
  };
  users.groups = {
    sandboxed-node.gid = 983;
    spark-admin.gid = 981;
    nixbuild.gid = 979;
  };
  users.users = {
    th0rgal = {
      isNormalUser = true;
      uid = 1000;
      extraGroups = [
        "wheel"
        "video"
        "render"
      ];
      openssh.authorizedKeys.keys = inventory.user.sshKeys.admin;
    };
    sandboxed-node = account 996 "sandboxed-node" "/var/lib/sandboxed-node";
    spark-admin = account 994 "spark-admin" "/var/lib/spark-admin";
    nixbuild = (account 993 "nixbuild" "/var/lib/nixbuild") // {
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = map (key: ''restrict,command="nix-daemon --stdio" ${key}'') (
        inventory.sparkBuilderKeys or [ ]
      );
    };
  };
  services.openssh.enable = true;
  systemd.tmpfiles.rules = [ "d /var/lib/spark-admin/jobs 0700 spark-admin spark-admin -" ];
  # Prefer the last successfully checked tool pair and fall back to the lock.
  environment.extraInit = "export PATH=/var/lib/spark-tools/tools/bin:$PATH";
  systemd.services = lib.genAttrs [ "sandboxed-node" "sandboxed-node-admin" ] (_: {
    path = lib.mkBefore [ "/var/lib/spark-tools/tools" ];
  });
  environment.systemPackages = [
    (pkgs.lean-infer.override { withHexagon = false; })
    pkgs.docker-compose
    pkgs.vulkan-tools
  ];
  nix.settings = {
    builders-use-substitutes = true;
    fallback = true;
  };
}
