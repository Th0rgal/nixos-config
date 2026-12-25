{ pkgs, inputs }:
let
  turbo = pkgs.callPackage (inputs.orb + "/nix/turbo-lean.nix") {
    turboLeanSrc = inputs.spark-turbo;
  };
  native = pkgs.callPackage (inputs.omarchnix + "/pkgs/spark-lean-native.nix") {
    src = inputs.spark-native;
  };
in
pkgs.runCommand "spark-tools-${inputs.spark-turbo.shortRev}-${inputs.spark-native.shortRev}" { } ''
  mkdir -p "$out/bin"
  ln -s ${turbo}/bin/* "$out/bin/"
  ln -s ${native}/bin/lean-native "$out/bin/"
  export HOME=$TMPDIR
  "$out/bin/turbo-lean" --version
  "$out/bin/lean-native" --version
  printf '%s\n' ${inputs.spark-turbo.rev} ${inputs.spark-native.rev} > "$out/revisions"
''
