{ pkgs, inputs }:
let
  turbo = pkgs.callPackage (inputs.orb + "/nix/turbo-lean.nix") {
    turboLeanSrc = inputs.spark-turbo;
  };
  native = pkgs.callPackage (inputs.omarchnix + "/pkgs/spark-lean-native.nix") {
    src = inputs.spark-native;
  };
  lean = turbo.leanToolchain;
  # Lake links the static Lean runtime against LLVM's libc++.
  cc = pkgs.writeShellScript "spark-lean-cc" ''
    clang=${pkgs.clang}/bin/clang
    for arg in "$@"; do
      case "$arg" in -c|-E|-S|--version) exec "$clang" "$@" ;; esac
    done
    exec "$clang" "$@" -L${lean}/lib -Wl,-rpath,${lean}/lib \
      ${lean}/lib/libc++.so.1 ${lean}/lib/libc++abi.so.1
  '';
in
pkgs.runCommand "spark-tools-${inputs.spark-turbo.shortRev}-${inputs.spark-native.shortRev}"
  { nativeBuildInputs = [ pkgs.makeWrapper ]; }
  ''
    mkdir -p "$out/bin"
    ln -s ${turbo}/bin/* "$out/bin/"
    unlink "$out/bin/turbo-lean"
    makeWrapper ${turbo}/bin/turbo-lean "$out/bin/turbo-lean" --set-default LEAN_CC ${cc}
    ln -s ${native}/bin/lean-native "$out/bin/"
    export HOME=$TMPDIR
    "$out/bin/turbo-lean" --version
    "$out/bin/lean-native" --version
    mkdir smoke
    cd smoke
    printf 'def main : IO Unit := IO.println "spark-ok"\n' > Smoke.lean
    printf 'name = "smoke"\n[[lean_exe]]\nname = "smoke"\nroot = "Smoke"\n' > lakefile.toml
    printf 'leanprover/lean4:v4.37.1\n' > lean-toolchain
    "$out/bin/turbo-lean" --no-daemon --no-telemetry --max-memory-mb 4096 build smoke
    test "$(.lake/build/bin/smoke)" = spark-ok
    printf '%s\n' ${inputs.spark-turbo.rev} ${inputs.spark-native.rev} > "$out/revisions"
  ''
