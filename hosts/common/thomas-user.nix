{
  config,
  lib,
  pkgs,
  inventory,
  ...
}:
let
  inherit (inventory) user;
  workDir = "/home/${user.username}/work/nixos";

  # Single explicit entry point for rebuilding this machine. Stock `nixos-rebuild`
  # and `nh` stay untouched; this script only decides which inputs to pass.
  #
  #   rebuild                 # nh os switch, using ../omarchnix if checked out and its pinned flake.lock
  #   rebuild boot|test|build|build-vm|dry
  #   rebuild --local         # skip remote builders and build locally (`--option builders ""`)
  #   rebuild --locked        # ignore local checkouts, build exactly flake.lock
  #   rebuild --bump-orb      # update omarchnix's orb input to Th0rgal/orb master
  #   rebuild --local-orb     # override omarchnix/orb to path:/home/thomas/work/orb
  #   rebuild -- <args>       # extra arguments forwarded to nix
  #
  # Nothing here ever edits a lock file except `--bump-orb`, and only when asked: local
  # overrides come from build-time `--override-input` flags so shared checkouts stay untouched.
  rebuild = pkgs.writeShellApplication {
    name = "rebuild";
    runtimeInputs = [
      config.programs.nh.package
      config.nix.package
      pkgs.git
      pkgs.coreutils
    ];
    text = ''
      flake="''${REBUILD_FLAKE:-${workDir}/nixos-config}"
      omarchnix="''${REBUILD_OMARCHNIX:-${workDir}/omarchnix}"
      scribe="''${REBUILD_SCRIBE:-/home/${user.username}/work/scribe}"
      orb="''${REBUILD_ORB:-/home/${user.username}/work/orb}"
      verb=switch
      local_only=0
      locked=0
      bump_orb=0
      local_orb=0
      host=""
      extra=()

      usage() {
        printf '%s\n' \
          "usage: rebuild [switch|boot|test|build|build-vm|dry] [--host NAME] [--local] [--locked] [--bump-orb] [--local-orb] [-- nix-args...]" \
          "" \
          "  switch|boot|test|build|build-vm|dry   nh os action (default: switch)" \
          "  --host NAME                           target nixosConfiguration hostname" \
          "  --local                               skip remote builders (--option builders \"\")" \
          "  --locked                              ignore local checkouts, build exact flake.lock" \
          "  --bump-orb                            update omarchnix's orb input to Th0rgal/orb master" \
          "  --local-orb                           override omarchnix/orb to path:/home/${user.username}/work/orb"
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          switch|boot|test|build|build-vm) verb="$1" ;;
          dry) verb=dry ;;
          --host) host="$2"; shift ;;
          --local) local_only=1 ;;
          --locked) locked=1 ;;
          --bump-orb) bump_orb=1 ;;
          --local-orb) local_orb=1 ;;
          -h|--help) usage; exit 0 ;;
          --) shift; extra+=("$@"); break ;;
          *) echo "rebuild: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
        esac
        shift
      done

      if [ "$locked" = 1 ] && { [ "$bump_orb" = 1 ] || [ "$local_orb" = 1 ]; }; then
        echo "rebuild: --locked cannot be combined with --bump-orb or --local-orb" >&2
        exit 2
      fi
      if [ "$bump_orb" = 1 ] && [ "$local_orb" = 1 ]; then
        echo "rebuild: --bump-orb and --local-orb cannot be combined" >&2
        exit 2
      fi

      if [ "$local_only" = 1 ]; then
        echo "rebuild: building locally (remote builders disabled)" >&2
        extra+=(--option builders "")
      fi

      overrides=()
      if [ "$locked" = 0 ] && [ -f "$omarchnix/flake.nix" ]; then
        if [ "$bump_orb" = 1 ]; then
          echo "rebuild: moving omarchnix's orb input to master" >&2
          nix flake update --refresh orb --flake "$omarchnix"
        fi
        echo "rebuild: using local omarchnix at $omarchnix ($(git -C "$omarchnix" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$omarchnix" diff --quiet 2>/dev/null || echo ', dirty'))" >&2
        overrides=(--override-input omarchnix "path:$omarchnix" --no-write-lock-file)
        if [ -f "$scribe/flake.nix" ]; then
          echo "rebuild: using local scribe at $scribe ($(git -C "$scribe" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$scribe" diff --quiet 2>/dev/null || echo ', dirty'))" >&2
          overrides+=(--override-input omarchnix/scribe "path:$scribe")
        fi
      elif [ "$bump_orb" = 1 ]; then
        echo "rebuild: --bump-orb needs a local omarchnix checkout at $omarchnix" >&2
        exit 2
      fi

      if [ "$local_orb" = 1 ]; then
        if [ ! -f "$orb/flake.nix" ]; then
          echo "rebuild: --local-orb needs an orb checkout at $orb" >&2
          exit 2
        fi
        echo "rebuild: using local orb at $orb ($(git -C "$orb" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$orb" diff --quiet 2>/dev/null || echo ', dirty'))" >&2
        if [ ''${#overrides[@]} -eq 0 ]; then
          overrides+=(--no-write-lock-file)
        fi
        overrides+=(--override-input omarchnix/orb "path:$orb")
      fi

      if [ "$verb" = dry ]; then
        if [ -z "$host" ]; then read -r host </proc/sys/kernel/hostname; fi
        exec nix build --dry-run --no-link "$flake#nixosConfigurations.$host.config.system.build.toplevel" "''${overrides[@]}" "''${extra[@]}"
      fi
      args=(os "$verb" "$flake")
      [ -n "$host" ] && args+=(--hostname "$host")
      exec nh "''${args[@]}" -- "''${overrides[@]}" "''${extra[@]}"
    '';
  };

  deploy-razr = pkgs.writeShellApplication {
    name = "deploy-razr";
    runtimeInputs = [
      pkgs.android-tools
      pkgs.nix
      pkgs.openssh
    ];
    text = ''
      set -euo pipefail
      flake="/home/thomas/work/nixos/nixos-config"
      locald_only=0
      for arg in "$@"; do
        case "$arg" in
          --locald-only) locald_only=1 ;;
          -h|--help)
            echo "usage: deploy-razr [--locald-only]"
            exit 0
            ;;
        esac
      done
      echo "deploy-razr: building razr toplevel..." >&2
      toplevel=$(nix build --no-link --print-out-paths "$flake#nixosConfigurations.razr.config.system.build.toplevel")
      echo "deploy-razr: built $toplevel" >&2
      orb_core=$(nix-store -qR "$toplevel" | grep -E 'orb-core-[0-9.]+$' | head -n 1 || true)
      if [ -n "$orb_core" ] && [ -x "$orb_core/bin/orb-locald" ]; then
        echo "deploy-razr: pushing orb-locald to Razr via adb..." >&2
        adb push "$orb_core/bin/orb-locald" /data/local/tmp/orb-locald >/dev/null
        adb shell "su -c '/data/local/nixos/bin/sidesystem-ctl orb-locald stop; cat /data/local/tmp/orb-locald | /data/local/nixos/bin/droidspaces --name=razr run /bin/sh -c \"mkdir -p /home/thomas/.local/opt/orb-nightly/core/bin && cat > /home/thomas/.local/opt/orb-nightly/core/bin/orb-locald && chmod 755 /home/thomas/.local/opt/orb-nightly/core/bin/orb-locald && chown -R thomas:users /home/thomas/.local/opt\" && /data/local/nixos/bin/sidesystem-ctl orb-locald start'"
      fi
      if [ "$locald_only" = 1 ]; then
        exit 0
      fi
      echo "deploy-razr: done (orb-locald updated; full closure at $toplevel)" >&2
    '';
  };
in
{
  users.users.${user.username} = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = lib.mkDefault [
      "wheel"
      "video"
      "render"
      "audio"
      "networkmanager"
    ];
    shell = "/run/current-system/sw/bin/zsh";
    openssh.authorizedKeys.keys = lib.mkDefault user.sshKeys.admin;
  };

  security.sudo.wheelNeedsPassword = lib.mkDefault true;

  # Suppress noisy `warning: Git tree '...' is dirty` banners during local flake iteration.
  nix.settings.warn-dirty = lib.mkDefault false;

  environment.systemPackages = [
    rebuild
    deploy-razr
  ];
}
