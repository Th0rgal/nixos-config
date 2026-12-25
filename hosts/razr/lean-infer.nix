# Razr 60 Ultra SideSystem local inference service (:8090, Wave 6):
# runs the unified-memory Resident Adreno 830 Vulkan Qwen4-35B-A3B + 20B Engram engine
# (8.83 tok/s decode, 5.19 GiB MemAvailable free, 0 lmkd, 0 adsp_ssr).
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  available = inputs.omarchnix.nixosModules ? lean-infer;
  models = "/var/lib/linfer-models";
in
{
  imports = lib.optional available inputs.omarchnix.nixosModules.lean-infer;

  config = lib.optionalAttrs available (
    lib.mkMerge [
      {
        services.lean-infer.enable = lib.mkDefault true;
      }
      (lib.mkIf config.services.lean-infer.enable {
        environment.etc."sidesystem/lean-infer".text = "qwen4-35b-a3b-linfer\n";
        environment.systemPackages = [ pkgs.lean-infer ];
        services.lean-infer = {
          host = "127.0.0.1";
          port = 8090;
          mtpWidth = 1;
          prefixEntries = 0;
          residentVulkan = true;
          cdspPassthrough = false;
          supplementaryGroups = [ "droidspaces-gpu" ];
          environment = {
            LINFER_VULKAN_DRIVER = "${pkgs.mesa-razr-kgsl}/lib/libvulkan_freedreno.so";
            LINFER_VULKAN_CACHE_MIB = "1792";
            LINFER_VULKAN_QUEUE_AHEAD = "1";
          };
          readOnlyPaths = [ models ];
          extraArgs = [
            "--model"
            "${models}/qwen4-35b-a3b-hq3.linfer"
            "--engram"
            "${models}/qwen4-engram-20b.hqpage"
            "--tokenizer"
            "${models}/tiktoken.model"
          ];
        };
      })
    ]
  );
}
