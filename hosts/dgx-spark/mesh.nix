{
  config,
  inventory,
  lib,
  ...
}:
let
  mesh = inventory.meshByHost.dgx-spark or { enable = false; };
  peer = inventory.sparkCoreIPv4 or null;
  enabled =
    (mesh.enable or false) && (config.omarchnix.mesh.instances.paloma.enable or false) && peer != null;
  rule = "-i ${lib.escapeShellArg config.omarchnix.mesh.instances.paloma.interface} -s ${lib.escapeShellArg peer}/32 -p tcp -m multiport --dports 3088,3089 -j ACCEPT";
in
{
  omarchnix.mesh = mesh;
  networking.firewall = lib.mkIf enabled {
    extraCommands = "iptables -w -I nixos-fw 1 ${rule}";
    extraStopCommands = "iptables -w -D nixos-fw ${rule} || true";
  };
  systemd.services = lib.genAttrs [ "sandboxed-node" "sandboxed-node-admin" ] (_: {
    after = lib.optional enabled "lean-mesh-paloma.service";
    requires = lib.optional enabled "lean-mesh-paloma.service";
    # Never advertise a trial installation as the production worker.
    wantedBy = lib.mkIf (!enabled) (lib.mkForce [ ]);
  });
}
