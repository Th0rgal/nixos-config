# Enable only on the Razr generation with the Android mounts, device groups
# and verified model files in place. Older omarchnix pins keep the old backend.
{
  config,
  inputs,
  lib,
  ...
}:
let
  available = inputs.omarchnix.nixosModules ? lean-infer;
  models = "/var/lib/linfer-models";
in
{
  imports = lib.optional available inputs.omarchnix.nixosModules.lean-infer;

  config = lib.optionalAttrs available (
    lib.mkIf config.services.lean-infer.enable {
      environment.etc."sidesystem/lean-infer".text = "qwen4-35b-a3b-linfer\n";
      services.lean-infer = {
        host = "127.0.0.1";
        port = 8090;
        cdspPassthrough = true;
        supplementaryGroups = [ "droidspaces-gpu" ];
        # Resolve Android framework libraries before vendor copies for libbinder_ndk.
        environment.LD_LIBRARY_PATH = "/system/lib64:/vendor/lib64:/apex/com.android.runtime/lib64/bionic";
        readOnlyPaths = [ models ];
        extraArgs = [
          # Keep only bank zero resident. Loading additional banks triggered LMKD.
          "--paged-moe"
          "--model"
          "${models}/qwen4-35b-a3b-hq3.linfer"
          "--engram"
          "${models}/qwen4-engram-20b.hqpage"
          "--tokenizer"
          "${models}/tiktoken.model"
        ];
      };
    }
  );
}
