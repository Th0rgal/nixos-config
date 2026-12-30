# Razr 60 Ultra local inference configuration (:8090):
# Android-host `linfer-razrd` (/data/local/linfer) runs directly on the Android host at
# sys.boot_completed=1 with `--lazy-load --idle-unload-sec 180` (0 MiB idle model RAM),
# serving `qwen4-35b-a3b-heretic-v3` (`heretic-v3-razr-hq23-had64.linfer`).
# Because `droidspaces --net=host` shares the host network namespace, the container
# reaches `127.0.0.1:8090` directly without running a duplicate in-container listener.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  available = inputs.omarchnix.nixosModules ? lean-infer;
  models = "/data/local/models/linfer";
  servedModel = "qwen4-35b-a3b-heretic-v3";
in
{
  imports = lib.optional available inputs.omarchnix.nixosModules.lean-infer;

  options.services.razr.androidHostLinfer.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Whether Android-host linfer-razrd owns 127.0.0.1:8090 directly on the phone host.";
  };

  config = lib.optionalAttrs available (
    lib.mkMerge [
      {
        # Disabled inside the NixOS container by default so it does not collide with
        # Android-host `linfer-razrd` on 127.0.0.1:8090.
        services.lean-infer.enable = lib.mkDefault false;
      }
      (lib.mkIf (config.services.razr.androidHostLinfer.enable || config.services.lean-infer.enable) {
        environment.etc."sidesystem/lean-infer".text = "${servedModel}\n";
        environment.systemPackages = [ pkgs.lean-infer ];
      })
      (lib.mkIf config.services.lean-infer.enable {
        services.lean-infer = {
          host = "127.0.0.1";
          port = 8090;
          servedModelName = servedModel;
          mtpWidth = 4;
          prefixEntries = 32;
          lazyLoad = true;
          idleUnloadSec = 180;
          residentVulkan = true;
          cdspPassthrough = false;
          supplementaryGroups = [ "droidspaces-gpu" ];
          environment = {
            LINFER_VULKAN_DRIVER = "${pkgs.mesa-razr-kgsl}/lib/libvulkan_freedreno.so";
            LINFER_VULKAN_CACHE_MIB = "1536";
            LINFER_VULKAN_PREFETCH = "1";
            LINFER_VULKAN_QUEUE_AHEAD = "1";
          };
          readOnlyPaths = [ models ];
          extraArgs = [
            "--model"
            "${models}/heretic-v3-razr-hq23-had64.linfer"
            "--engram"
            "${models}/heretic-v3.engram"
            "--tokenizer"
            "${models}/tiktoken.model"
          ];
        };
      })
    ]
  );
}
