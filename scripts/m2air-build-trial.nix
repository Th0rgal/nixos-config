# A fresh ID changes only the benchmark derivation. All toolchains and
# application sources are the same pinned inputs used by the desktop flake.
{
  pkgs,
  trial,
  workload ? "cpu",
  omarchnix ? null,
}:
assert builtins.match "[0-9]+" trial != null;
let
  packages = omarchnix.packages.aarch64-linux;
  toolchain = packages.turbo-lean.leanToolchain;
  workloads = {
    cpu = pkgs.runCommand "m2air-build-trial-${trial}" { nativeBuildInputs = [ pkgs.sysbench ]; } ''
      sysbench cpu --threads=4 --time=0 --events=720000 run >&2
      echo 720000 > "$out"
    '';
    # Recompile a real module against its read-only prebuilt dependency cone.
    lean = pkgs.runCommand "m2air-lean-trial-${trial}" { } ''
      mkdir -p Std/Data/TreeMap "$out"
      cp ${toolchain}/src/lean/Std/Data/TreeMap/Lemmas.lean Std/Data/TreeMap/
      LEAN_NUM_THREADS=1 ${toolchain}/bin/lean -j1 -M4096 -o "$out/Lemmas.olean" Std/Data/TreeMap/Lemmas.lean
      test -s "$out/Lemmas.olean"
    '';
    rust = (pkgs.callPackage "${omarchnix}/pkgs/app-nap.nix" { }).overrideAttrs {
      m2airTrial = trial;
    };
    app = packages.m2air-power.overrideAttrs { m2airTrial = trial; };
  };
in
workloads.${workload}
