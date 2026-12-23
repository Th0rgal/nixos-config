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
  #   rebuild --update [all|NAME...] # update stale Th0rgal/* inputs (or `all` / named inputs across nixos-config & omarchnix)
  #   rebuild --pull          # opt-in: git pull --rebase --autostash any stale local checkouts before rebuilding
  #   rebuild --no-check      # skip checking upstream for outdated local repos & Th0rgal/* flake inputs
  #   rebuild --bump-orb      # alias for `rebuild --update orb`
  #   rebuild --local-orb     # override omarchnix/orb to path:/home/thomas/work/orb
  #   rebuild -- <args>       # extra arguments forwarded to nix
  #
  # Nothing here ever edits a lock file except `--update` / `--bump-orb`, and only when asked:
  # local overrides come from build-time `--override-input` flags so shared checkouts stay untouched.
  rebuild = pkgs.writeShellApplication {
    name = "rebuild";
    runtimeInputs = [
      config.programs.nh.package
      config.nix.package
      pkgs.git
      pkgs.jq
      pkgs.rom
      pkgs.python3
      pkgs.gawk
      pkgs.openssh
      pkgs.util-linux
      pkgs.diffutils
      pkgs.coreutils
    ];
    text = ''
      flake="''${REBUILD_FLAKE:-${workDir}/nixos-config}"
      omarchnix="''${REBUILD_OMARCHNIX:-${workDir}/omarchnix}"
      scribe="''${REBUILD_SCRIBE:-/home/${user.username}/work/scribe}"
      monolith="''${REBUILD_MONOLITH:-/home/${user.username}/work/kvaesitso}"
      orb="''${REBUILD_ORB:-/home/${user.username}/work/orb}"
      logs="''${XDG_STATE_HOME:-$HOME/.local/state}/rebuild"
      monitor=${./rebuild-monitor.py}
      export REBUILD_STATE="$logs/builders.json" REBUILD_REMOTE_ONLY=0
      export REBUILD_SPARK_HOST="${inventory.builder.hostName or ""}"
      nh_flags=()
      verb=switch
      local_only=0
      remote_only=0
      locked=0
      bump_orb=0
      local_orb=0
      do_update=0
      update_all=0
      do_pull=0
      no_check=0
      host=""
      update_inputs=()
      extra=()

      usage() {
        printf '%s\n' \
          "usage: rebuild [switch|boot|test|build|build-vm|dry] [--rom|--plain] [--verbose] [--host NAME] [--local|--remote] [--locked] [--pull] [--update [all|INPUT...]] [--no-check] [--bump-orb] [--local-orb] [-- nix-args...]" \
          "" \
          "  switch|boot|test|build|build-vm|dry   nh os action (default: switch)" \
          "  --plain | --rom                      disable or force Rom (automatic in terminals)" \
          "  --verbose                            increase nh verbosity" \
          "  --logs | --replay                    list recordings or replay the latest attempt" \
          "  --host NAME                           target nixosConfiguration hostname" \
          "  --diagnose                            build a small derivation on each remote builder and report failures" \
          "  --builders | --cache-status           list the builders and their cooldowns, or check cache reachability" \
          "  --remote                              build on remote builders only, never on this machine" \
          "  --local                               skip remote builders (--option builders \"\")" \
          "  --locked                              ignore local checkouts, build exact flake.lock" \
          "  --pull                                opt-in: git pull --rebase --autostash stale local checkouts before rebuilding" \
          "  --update [all|INPUT...]               update stale Th0rgal/* inputs, 'all' unpinned inputs, or named inputs (auto-routed to nixos-config / omarchnix)" \
          "  --no-check                            skip checking upstream for outdated local repos & Th0rgal/* flake inputs" \
          "  --bump-orb                            alias for --update orb (moves omarchnix's orb input to latest)" \
          "  --local-orb                           override omarchnix/orb to path:/home/${user.username}/work/orb"
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          switch|boot|test|build|build-vm) verb="$1" ;;
          dry) verb=dry ;;
          --host) host="$2"; shift ;;
          --local) local_only=1 ;;
          --remote) remote_only=1 ;;
          --diagnose)
            echo "Builds a small derivation on each builder. Lean CI may have to start a worker, which uses credits."
            exec python3 "$monitor" diagnose ;;
          --builders)
            python3 "$monitor" list
            exec nix config show substituters ;;
          --cache-status)
            result=0
            for cache in https://nix.lean.ci https://cache.nixos.org https://omarchnix-nix-cache-gra.s3.gra.io.cloud.ovh.net; do
              if timeout 10 nix store info --store "$cache" --json >/dev/null; then
                echo "$cache reachable"
              else
                echo "$cache unavailable" >&2
                result=1
              fi
            done
            exit "$result" ;;
          --plain) export NH_ROM=0 ;;
          --rom) export NH_ROM=1 ;;
          --verbose) nh_flags+=(-v) ;;
          --logs|--replay)
            shopt -s nullglob
            history=("$logs"/attempt-*.jsonl)
            if (( ! ''${#history[@]} )); then
              echo "rebuild: no recorded builds in $logs" >&2
              exit 1
            fi
            if [[ $1 == --logs ]]; then
              ls -lht -- "''${history[@]}"
            else
              jq -r '.line | select((try (ltrimstr("@nix ") | fromjson | .action == "start" and .type == 10113) catch false) | not)' "''${history[-1]}" | rom
            fi
            exit 0 ;;

          --locked) locked=1 ;;
          --pull) do_pull=1 ;;
          --update)
            do_update=1
            while [ $# -gt 1 ]; do
              case "$2" in
                -*|switch|boot|test|build|build-vm|dry) break ;;
                all) update_all=1; shift ;;
                *) update_inputs+=("$2"); shift ;;
              esac
            done
            ;;
          --update-all)
            do_update=1
            update_all=1
            ;;
          --no-check) no_check=1 ;;
          --bump-orb) bump_orb=1 ;;
          --local-orb) local_orb=1 ;;
          -h|--help) usage; exit 0 ;;
          --) shift; extra+=("$@"); break ;;
          *) echo "rebuild: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
        esac
        shift
      done

      if [ "$locked" = 1 ] && { [ "$bump_orb" = 1 ] || [ "$local_orb" = 1 ] || [ "$do_update" = 1 ] || [ "$do_pull" = 1 ]; }; then
        echo "rebuild: --locked cannot be combined with --pull, --update, --bump-orb, or --local-orb" >&2
        exit 2
      fi
      if [ "$bump_orb" = 1 ] && [ "$local_orb" = 1 ]; then
        echo "rebuild: --bump-orb and --local-orb cannot be combined" >&2
        exit 2
      fi

      if [ "$remote_only" = 1 ]; then
        if [ "$local_only" = 1 ]; then echo "Choose --remote or --local" >&2; exit 2; fi
        REBUILD_REMOTE_ONLY=1
        extra+=(--max-jobs 0)
      fi
      if [ "$local_only" = 1 ]; then
        echo "rebuild: building locally (remote builders disabled)" >&2
        extra+=(--option builders "")
      fi

      using_local_omarchnix=0
      overrides=()
      if [ "$locked" = 0 ] && [ -f "$omarchnix/flake.nix" ]; then
        using_local_omarchnix=1
        echo "rebuild: using local omarchnix at $omarchnix ($(git -C "$omarchnix" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$omarchnix" diff --quiet 2>/dev/null || echo ', dirty'))" >&2
        overrides=(--override-input omarchnix "path:$omarchnix" --no-write-lock-file)
        if [ -f "$scribe/flake.nix" ]; then
          echo "rebuild: using local scribe at $scribe ($(git -C "$scribe" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$scribe" diff --quiet 2>/dev/null || echo ', dirty'))" >&2
          # git+file: tracked files only (uncommitted edits included), never gitignored build
          # output: a `path:` input copied desktop/lean/.lake, whose non-Nix scribe-shell then
          # skipped the build and could not run in the check phase.
          overrides+=(--override-input omarchnix/scribe "git+file://$scribe")
        fi
      elif [ "$bump_orb" = 1 ]; then
        echo "rebuild: --bump-orb needs a local omarchnix checkout at $omarchnix" >&2
        exit 2
      fi

      # Only override the published Relay packages while desktop work is uncommitted.
      # Use the same tracked source for the shell and daemon, excluding .lake and APKs.
      if [ "$locked" = 0 ] && [ -f "$monolith/flake.nix" ] &&
         [ -n "$(git -C "$monolith" status --porcelain --untracked-files=no -- desktop nix flake.nix flake.lock)" ]; then
        echo "rebuild: using local Relay edits from $monolith" >&2
        overrides+=(--no-write-lock-file --override-input monolith "git+file://$monolith")
      fi

      if [ "$bump_orb" = 1 ]; then
        do_update=1
        update_inputs+=(orb)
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
        # git+file: tracked files only, never node_modules/.lake/build output (see scribe above).
        overrides+=(--override-input omarchnix/orb "git+file://$orb")
      fi

      stale_names=()
      stale_lines=()
      stale_omarchnix_names=()
      stale_omarchnix_lines=()
      failed_names=()
      failed_omarchnix_names=()
      stale_repo_dirs=()
      stale_repo_lines=()
      failed_repos=()

      # Resolve a remote ref with a generous timeout and SSH fallback for private Th0rgal repos.
      ls_remote_rev() {
        local url="$1"
        local ref="$2"
        local query_ref="$ref"
        if [ "$ref" != "HEAD" ] && [[ "$ref" != refs/* ]]; then
          query_ref="refs/heads/$ref"
        fi
        local out
        if out=$(
          timeout 10 env \
            GIT_TERMINAL_PROMPT=0 \
            GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=5" \
            git ls-remote "$url" "$query_ref" 2>/dev/null
        ); then
          local rev
          rev=$(printf '%s\n' "$out" | awk 'NR==1 { print $1 }')
          if [ -n "$rev" ]; then
            printf '%s\n' "$rev"
            return 0
          fi
        fi
        # Fallback to SSH for private GitHub repos under Th0rgal/*.
        if [[ "$url" == https://github.com/Th0rgal/*.git ]]; then
          local ssh_url="ssh://git@github.com/''${url#https://github.com/}"
          if out=$(
            timeout 10 env \
              GIT_TERMINAL_PROMPT=0 \
              GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=5" \
              git ls-remote "$ssh_url" "$query_ref" 2>/dev/null
          ); then
            local rev
            rev=$(printf '%s\n' "$out" | awk 'NR==1 { print $1 }')
            if [ -n "$rev" ]; then
              printf '%s\n' "$rev"
              return 0
            fi
          fi
        fi
        return 1
      }

      # Resolve the mutable ref once. Nix can return a cached branch after a
      # rate limit, even with --refresh. Stage the graph before publishing it.
      update_omarchnix_inputs() (
        local input lock stage rev
        lock="$omarchnix/flake.lock"
        for input in "$@"; do
          if [ "$input" = orb ]; then
            stage=$(mktemp -d "$omarchnix/.orb-update.XXXXXXXX")
            trap 'rm -rf -- "$stage"' EXIT
            cp "$lock" "$stage/before"
            if ! rev=$(ls_remote_rev https://github.com/Th0rgal/orb.git HEAD) || [[ ! "$rev" =~ ^[0-9a-f]{40}$ ]]; then
              echo "rebuild: cannot resolve Orb HEAD, keeping the previous lock" >&2
              exit 1
            fi
            nix flake update --refresh --flake "$omarchnix" --output-lock-file "$stage/next" \
              --override-input orb "github:Th0rgal/orb/$rev" "$@"
            jq -e --arg rev "$rev" --slurpfile before "$stage/before" '
              def orb: .nodes[.nodes[.root].inputs.orb];
              (orb.original == ($before[0] | orb.original)) and
              (orb.original == {type:"github",owner:"Th0rgal",repo:"orb"}) and
              (orb.locked.rev == $rev) and (orb.locked.narHash | length > 0)
            ' "$stage/next" >/dev/null || {
              echo "rebuild: rejected unexpected Orb resolution" >&2
              exit 1
            }
            chmod --reference="$lock" "$stage/next"
            if ! cmp -s "$stage/before" "$lock"; then
              echo "rebuild: omarchnix lock changed during update, retry" >&2
              exit 1
            fi
            mv "$stage/next" "$lock"
            exit 0
          fi
        done
        nix flake update --refresh --flake "$omarchnix" "$@"
      )

      # List unpinned direct inputs from a flake.lock: name, url, ref, locked_rev.
      # When mode="all", include all unpinned github/git inputs; otherwise only Th0rgal/*.
      list_flake_inputs() {
        local lock="$1"
        local mode="''${2:-th0rgal}"
        jq -r --arg mode "$mode" '
          .nodes as $n
          | $n.root.inputs
          | to_entries[]
          | select(.value | type == "string")
          | .key as $name
          | $n[.value] as $node
          | ($node.locked // {}) as $l
          | ($node.original // {}) as $o
          # Skip inputs explicitly pinned to a commit rev in flake.nix.
          | select(($o.rev // "") == "")
          | if ($l.type == "github" and ($mode == "all" or ($l.owner // "") == "Th0rgal")) then
              [$name, "https://github.com/\($l.owner)/\($l.repo).git", ($o.ref // "HEAD"), ($l.rev // "")]
            elif ($l.type == "git" and ($mode == "all" or (($l.url // "") | contains("Th0rgal/")))) then
              [$name, $l.url, ($l.ref // $o.ref // "HEAD"), ($l.rev // "")]
            else
              empty
            end
          | @tsv
        ' "$lock"
      }

      check_stale_repos() {
        stale_repo_dirs=()
        stale_repo_lines=()
        failed_repos=()

        local tmpdir
        tmpdir=$(mktemp -d)
        local pids=()
        local repo_keys=()

        local check_repos=("nixos-config:$flake")
        if [ "$using_local_omarchnix" = 1 ]; then
          check_repos+=("omarchnix:$omarchnix")
          if [ -f "$scribe/flake.nix" ]; then
            check_repos+=("scribe:$scribe")
          fi
        fi
        if [ "$local_orb" = 1 ]; then
          check_repos+=("orb:$orb")
        fi

        for entry in "''${check_repos[@]}"; do
          local rname="''${entry%%:*}"
          local rdir="''${entry#*:}"
          [ -d "$rdir/.git" ] || [ -f "$rdir/.git" ] || continue
          repo_keys+=("$rname")
          (
            local_rev=$(git -C "$rdir" rev-parse HEAD 2>/dev/null || true)
            branch=$(git -C "$rdir" symbolic-ref -q --short HEAD 2>/dev/null || true)
            [ -n "$local_rev" ] && [ -n "$branch" ] || exit 0
            if remote_rev=$(
              timeout 10 env \
                GIT_TERMINAL_PROMPT=0 \
                GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=5" \
                git -C "$rdir" ls-remote origin "refs/heads/$branch" 2>/dev/null | awk 'NR==1 { print $1 }'
            ) && [ -n "$remote_rev" ]; then
              if [ "$remote_rev" != "$local_rev" ]; then
                # Skip warning if remote_rev is already an ancestor of local HEAD (i.e. local is ahead).
                if ! git -C "$rdir" merge-base --is-ancestor "$remote_rev" "$local_rev" 2>/dev/null; then
                  printf '%s\t%s\t%s\t%s\n' "$rname" "$rdir" "''${local_rev:0:7}" "''${remote_rev:0:7}" >"$tmpdir/repo-$rname"
                fi
              fi
            else
              printf '%s\n' "$rname" >"$tmpdir/err-repo-$rname"
            fi
          ) &
          pids+=($!)
        done

        for pid in "''${pids[@]}"; do
          wait "$pid" || true
        done

        for rname in "''${repo_keys[@]}"; do
          if [ -f "$tmpdir/repo-$rname" ]; then
            local rn rd old new
            IFS=$'\t' read -r rn rd old new <"$tmpdir/repo-$rname"
            stale_repo_dirs+=("$rd")
            stale_repo_lines+=("  $rn ($rd)  $old -> $new")
          elif [ -f "$tmpdir/err-repo-$rname" ]; then
            failed_repos+=("$rname")
          fi
        done

        rm -rf "$tmpdir"
      }

      check_stale_flakes() {
        local mode="''${1:-th0rgal}"
        stale_names=()
        stale_lines=()
        stale_omarchnix_names=()
        stale_omarchnix_lines=()
        failed_names=()
        failed_omarchnix_names=()

        local tmpdir
        tmpdir=$(mktemp -d)
        local pids=()
        local names=()
        local om_names=()

        local lock="$flake/flake.lock"
        if [ -f "$lock" ]; then
          while IFS=$'\t' read -r name url ref rev; do
            if [ "$name" = "omarchnix" ] && [ "$using_local_omarchnix" = 1 ]; then
              continue
            fi
            names+=("$name")
            (
              if remote_rev=$(ls_remote_rev "$url" "$ref"); then
                if [ "$remote_rev" != "$rev" ]; then
                  printf '%s\t%s\t%s\n' "$name" "''${rev:0:7}" "''${remote_rev:0:7}" >"$tmpdir/flake-$name"
                fi
              else
                printf '%s\n' "$name" >"$tmpdir/err-flake-$name"
              fi
            ) &
            pids+=($!)
          done < <(list_flake_inputs "$lock" "$mode")
        fi

        if [ "$using_local_omarchnix" = 1 ] && [ -f "$omarchnix/flake.lock" ]; then
          while IFS=$'\t' read -r name url ref rev; do
            if [ "$name" = "scribe" ] && [ -f "$scribe/flake.nix" ]; then
              continue
            fi
            if [ "$name" = "orb" ] && [ "$local_orb" = 1 ]; then
              continue
            fi
            om_names+=("$name")
            (
              if remote_rev=$(ls_remote_rev "$url" "$ref"); then
                if [ "$remote_rev" != "$rev" ]; then
                  printf '%s\t%s\t%s\n' "$name" "''${rev:0:7}" "''${remote_rev:0:7}" >"$tmpdir/om-$name"
                fi
              else
                printf '%s\n' "$name" >"$tmpdir/err-om-$name"
              fi
            ) &
            pids+=($!)
          done < <(list_flake_inputs "$omarchnix/flake.lock" "$mode")
        fi

        for pid in "''${pids[@]}"; do
          wait "$pid" || true
        done

        for name in "''${names[@]}"; do
          if [ -f "$tmpdir/flake-$name" ]; then
            local n old new
            IFS=$'\t' read -r n old new <"$tmpdir/flake-$name"
            stale_names+=("$n")
            stale_lines+=("  $n  $old -> $new")
          elif [ -f "$tmpdir/err-flake-$name" ]; then
            failed_names+=("$name")
          fi
        done

        for name in "''${om_names[@]}"; do
          if [ -f "$tmpdir/om-$name" ]; then
            local n old new
            IFS=$'\t' read -r n old new <"$tmpdir/om-$name"
            stale_omarchnix_names+=("$n")
            stale_omarchnix_lines+=("  omarchnix/$n  $old -> $new")
          elif [ -f "$tmpdir/err-om-$name" ]; then
            failed_omarchnix_names+=("$name")
          fi
        done

        rm -rf "$tmpdir"
      }

      remove_stale_entries() {
        local target="$1"
        shift
        local updated=("$@")
        local new_names=()
        local new_lines=()
        if [ "$target" = "flake" ]; then
          for i in "''${!stale_names[@]}"; do
            local n="''${stale_names[$i]}"
            local keep=1
            for u in "''${updated[@]}"; do
              if [ "$n" = "$u" ]; then keep=0; break; fi
            done
            if [ "$keep" = 1 ]; then
              new_names+=("$n")
              new_lines+=("''${stale_lines[$i]}")
            fi
          done
          stale_names=("''${new_names[@]}")
          stale_lines=("''${new_lines[@]}")
        else
          for i in "''${!stale_omarchnix_names[@]}"; do
            local n="''${stale_omarchnix_names[$i]}"
            local keep=1
            for u in "''${updated[@]}"; do
              if [ "$n" = "$u" ]; then keep=0; break; fi
            done
            if [ "$keep" = 1 ]; then
              new_names+=("$n")
              new_lines+=("''${stale_omarchnix_lines[$i]}")
            fi
          done
          stale_omarchnix_names=("''${new_names[@]}")
          stale_omarchnix_lines=("''${new_lines[@]}")
        fi
      }

      warn_stale_inputs() {
        [ ''${#stale_names[@]} -gt 0 ] \
          || [ ''${#stale_omarchnix_names[@]} -gt 0 ] \
          || [ ''${#stale_repo_lines[@]} -gt 0 ] \
          || [ ''${#failed_names[@]} -gt 0 ] \
          || [ ''${#failed_omarchnix_names[@]} -gt 0 ] \
          || [ ''${#failed_repos[@]} -gt 0 ] \
          || return 0

        local c_warn="" c_bold_red="" c_bold="" c_reset=""
        if [ -t 2 ]; then
          c_warn=$'\033[1;33m'
          c_bold_red=$'\033[1;31m'
          c_bold=$'\033[1m'
          c_reset=$'\033[0m'
        fi

        if [ ''${#stale_repo_lines[@]} -gt 0 ]; then
          printf '\n%s========================================================================%s\n' "$c_bold_red" "$c_reset" >&2
          printf '%sWARNING: LOCAL GIT CHECKOUTS ARE BEHIND ORIGIN!%s\n' "$c_bold_red" "$c_reset" >&2
          printf '%s\n' "''${stale_repo_lines[@]}" >&2
          printf '\n%sPull them before rebuilding with:%s\n' "$c_warn" "$c_reset" >&2
          printf '  %srebuild --pull%s\n' "$c_bold" "$c_reset" >&2
          if [ ''${#stale_names[@]} -gt 0 ] || [ ''${#stale_omarchnix_names[@]} -gt 0 ]; then
            printf '  %srebuild --pull --update%s\n' "$c_bold" "$c_reset" >&2
          fi
          printf '%s========================================================================%s\n\n' "$c_bold_red" "$c_reset" >&2
        fi

        if [ ''${#stale_names[@]} -gt 0 ] || [ ''${#stale_omarchnix_names[@]} -gt 0 ]; then
          printf '%srebuild: outdated flake inputs:%s\n' "$c_warn" "$c_reset" >&2
          [ ''${#stale_lines[@]} -gt 0 ] && printf '%s\n' "''${stale_lines[@]}" >&2
          [ ''${#stale_omarchnix_lines[@]} -gt 0 ] && printf '%s\n' "''${stale_omarchnix_lines[@]}" >&2
          printf '%srebuild: update & rebuild with:%s rebuild --update  (or: rebuild --update all)\n' "$c_warn" "$c_reset" >&2
        fi

        if [ ''${#failed_names[@]} -gt 0 ] || [ ''${#failed_omarchnix_names[@]} -gt 0 ] || [ ''${#failed_repos[@]} -gt 0 ]; then
          local failed_list=()
          for n in "''${failed_repos[@]}"; do failed_list+=("repo:$n"); done
          for n in "''${failed_names[@]}"; do failed_list+=("$n"); done
          for n in "''${failed_omarchnix_names[@]}"; do failed_list+=("omarchnix/$n"); done
          printf '%srebuild: could not check upstream (timeout/network):%s %s\n' "$c_warn" "$c_reset" "''${failed_list[*]}" >&2
        fi
      }

      validate_lockfile() {
        local lock="$1"
        [ -f "$lock" ] || return 0
        if ! jq empty "$lock" >/dev/null 2>&1; then
          echo "rebuild: invalid JSON / merge conflict in $lock" >&2
          echo "rebuild: fix it (or reset to HEAD with: git -C \"$(dirname "$lock")\" checkout HEAD -- flake.lock) and retry" >&2
          exit 1
        fi
      }

      # Serialize cooperating updates through the final override selection.
      if [ "$using_local_omarchnix" = 1 ] && [ "$do_update" = 1 ]; then
        exec 9<"$omarchnix"
        flock -w 60 9 || { echo "rebuild: another update is in progress" >&2; exit 1; }
      fi

      if [ "$do_pull" = 1 ] || [ "$do_update" = 1 ]; then
        check_stale_repos
        if [ "$do_pull" = 1 ]; then
          if [ ''${#stale_repo_dirs[@]} -eq 0 ]; then
            echo "rebuild: all local git checkouts are already up to date" >&2
          else
            for rdir in "''${stale_repo_dirs[@]}"; do
              echo "rebuild: pulling $rdir" >&2
              upstream_ref=$(git -C "$rdir" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)
              if [ -n "$upstream_ref" ]; then
                while IFS= read -r -d "" ufile; do
                  [ -n "$ufile" ] && [ -f "$rdir/$ufile" ] || continue
                  up_hash=$(git -C "$rdir" rev-parse -q --verify "$upstream_ref:$ufile" 2>/dev/null || true)
                  [ -n "$up_hash" ] || continue
                  loc_hash=$(git -C "$rdir" hash-object -- "$ufile" 2>/dev/null || true)
                  if [ -n "$loc_hash" ] && [ "$loc_hash" = "$up_hash" ]; then
                    echo "rebuild: absorbing identical untracked file from upstream: $ufile" >&2
                    rm -f -- "$rdir/$ufile"
                  fi
                done < <(git -C "$rdir" ls-files --others --exclude-standard -z 2>/dev/null || true)
              fi
              git -C "$rdir" pull --rebase --autostash
              # `git pull --rebase --autostash` can exit 0 while leaving conflict markers in
              # `flake.lock` when a local lock bump collides with an upstream lock bump.
              if [ -f "$rdir/flake.lock" ]; then
                if [ -n "$(git -C "$rdir" ls-files -u -- flake.lock 2>/dev/null || true)" ] || ! jq empty "$rdir/flake.lock" >/dev/null 2>&1; then
                  echo "rebuild: auto-resolving flake.lock autostash conflict in $rdir (keeping upstream HEAD)" >&2
                  git -C "$rdir" checkout HEAD -- flake.lock
                  git -C "$rdir" reset -- flake.lock >/dev/null 2>&1 || true
                fi
              fi
              unmerged=$(git -C "$rdir" ls-files -u 2>/dev/null | awk '{ print $4 }' | sort -u || true)
              if [ -n "$unmerged" ]; then
                echo "rebuild: pull left unresolved git conflicts in $rdir:" >&2
                printf '  %s\n' "$unmerged" >&2
                exit 1
              fi
            done
            stale_repo_dirs=()
            stale_repo_lines=()
          fi
        fi

        validate_lockfile "$flake/flake.lock"
        if [ "$using_local_omarchnix" = 1 ]; then
          validate_lockfile "$omarchnix/flake.lock"
        fi

        if [ "$do_update" = 1 ]; then
          if [ "$update_all" = 1 ]; then
            check_stale_flakes all
            all_flake_inputs=()
            all_om_inputs=()
            for n in "''${stale_names[@]}" "''${failed_names[@]}"; do all_flake_inputs+=("$n"); done
            for n in "''${stale_omarchnix_names[@]}" "''${failed_omarchnix_names[@]}"; do all_om_inputs+=("$n"); done
            if [ ''${#all_flake_inputs[@]} -eq 0 ] && [ ''${#all_om_inputs[@]} -eq 0 ]; then
              echo "rebuild: all unpinned flake inputs are already up to date" >&2
            else
              if [ ''${#all_flake_inputs[@]} -gt 0 ]; then
                echo "rebuild: updating nixos-config flake inputs: ''${all_flake_inputs[*]}" >&2
                nix flake update --refresh --flake "$flake" "''${all_flake_inputs[@]}"
                stale_names=()
                stale_lines=()
                failed_names=()
              fi
              if [ ''${#all_om_inputs[@]} -gt 0 ]; then
                echo "rebuild: updating omarchnix flake inputs: ''${all_om_inputs[*]}" >&2
                update_omarchnix_inputs "''${all_om_inputs[@]}"
                stale_omarchnix_names=()
                stale_omarchnix_lines=()
                failed_omarchnix_names=()
              fi
            fi
          elif [ ''${#update_inputs[@]} -eq 0 ]; then
            check_stale_flakes th0rgal
            upd_flake_inputs=()
            upd_om_inputs=()
            for n in "''${stale_names[@]}" "''${failed_names[@]}"; do upd_flake_inputs+=("$n"); done
            for n in "''${stale_omarchnix_names[@]}" "''${failed_omarchnix_names[@]}"; do upd_om_inputs+=("$n"); done
            if [ ''${#upd_flake_inputs[@]} -eq 0 ] && [ ''${#upd_om_inputs[@]} -eq 0 ]; then
              echo "rebuild: all Th0rgal/* flake inputs are already up to date" >&2
            else
              if [ ''${#upd_flake_inputs[@]} -gt 0 ]; then
                echo "rebuild: updating nixos-config flake inputs: ''${upd_flake_inputs[*]}" >&2
                nix flake update --refresh --flake "$flake" "''${upd_flake_inputs[@]}"
                stale_names=()
                stale_lines=()
                failed_names=()
              fi
              if [ ''${#upd_om_inputs[@]} -gt 0 ]; then
                echo "rebuild: updating omarchnix flake inputs: ''${upd_om_inputs[*]}" >&2
                update_omarchnix_inputs "''${upd_om_inputs[@]}"
                stale_omarchnix_names=()
                stale_omarchnix_lines=()
                failed_omarchnix_names=()
              fi
            fi
          else
            check_stale_flakes th0rgal
            routed_flake=()
            routed_om=()
            for inp in "''${update_inputs[@]}"; do
              if [ "$using_local_omarchnix" = 1 ]; then
                if [[ "$inp" == omarchnix/* ]]; then
                  routed_om+=("''${inp#omarchnix/}")
                  continue
                fi
                follow_target=$(jq -r --arg k "$inp" '
                  .nodes.root.inputs[$k]
                  | if (type == "array" and length == 2 and .[0] == "omarchnix") then .[1] else empty end
                ' "$flake/flake.lock" 2>/dev/null || true)
                if [ -n "$follow_target" ]; then
                  routed_om+=("$follow_target")
                  continue
                fi
                in_flake=$(jq -r --arg k "$inp" 'if (.nodes.root.inputs | has($k)) then "1" else "" end' "$flake/flake.lock" 2>/dev/null || true)
                in_om=$(jq -r --arg k "$inp" 'if (.nodes.root.inputs | has($k)) then "1" else "" end' "$omarchnix/flake.lock" 2>/dev/null || true)
                if [ -z "$in_flake" ] && [ -n "$in_om" ]; then
                  routed_om+=("$inp")
                  continue
                fi
              fi
              routed_flake+=("$inp")
            done
            if [ ''${#routed_flake[@]} -gt 0 ]; then
              echo "rebuild: updating nixos-config flake inputs: ''${routed_flake[*]}" >&2
              nix flake update --refresh --flake "$flake" "''${routed_flake[@]}"
              remove_stale_entries flake "''${routed_flake[@]}"
            fi
            if [ ''${#routed_om[@]} -gt 0 ]; then
              echo "rebuild: updating omarchnix flake inputs: ''${routed_om[*]}" >&2
              update_omarchnix_inputs "''${routed_om[@]}"
              remove_stale_entries om "''${routed_om[@]}"
            fi
          fi
        else
          check_stale_flakes th0rgal
        fi
        warn_stale_inputs
      elif [ "$no_check" = 0 ]; then
        validate_lockfile "$flake/flake.lock"
        if [ "$using_local_omarchnix" = 1 ]; then
          validate_lockfile "$omarchnix/flake.lock"
        fi
        check_stale_repos
        check_stale_flakes th0rgal
        warn_stale_inputs
      else
        validate_lockfile "$flake/flake.lock"
        if [ "$using_local_omarchnix" = 1 ]; then
          validate_lockfile "$omarchnix/flake.lock"
        fi
      fi

      if [ "$using_local_omarchnix" = 1 ] && [ "$local_orb" = 0 ] && [ -f "$omarchnix/flake.lock" ]; then
        om_orb_rev=$(jq -r '.nodes[.nodes[.root].inputs.orb].locked.rev // empty' "$omarchnix/flake.lock" 2>/dev/null || true)
        fl_orb_rev=$(jq -r '.nodes.orb.locked.rev // empty' "$flake/flake.lock" 2>/dev/null || true)
        if [ -n "$om_orb_rev" ] && [ "$om_orb_rev" != "$fl_orb_rev" ]; then
          echo "rebuild: syncing omarchnix/orb to ''${om_orb_rev:0:9} (from $omarchnix/flake.lock)" >&2
          overrides+=(--override-input omarchnix/orb "github:Th0rgal/orb/$om_orb_rev")
        fi
      fi

      if [ "$using_local_omarchnix" = 1 ] && [ "$do_update" = 1 ]; then
        exec 9<&-
      fi
      if [ "$verb" = dry ]; then
        if [ -z "$host" ]; then read -r host </proc/sys/kernel/hostname; fi
        nix build --dry-run --no-link "$flake#nixosConfigurations.$host.config.system.build.toplevel" "''${overrides[@]}" "''${extra[@]}"
        warn_stale_inputs
        exit 0
      fi
      args=(os "$verb" "$flake")
      [ -n "$host" ] && args+=(--hostname "$host")
      args+=("''${nh_flags[@]}")
      # nh normally detects the terminal itself. Decide before piping stderr.
      if [[ -z ''${NH_ROM:-} ]]; then
        if [[ -t 1 && -t 2 ]]; then export NH_ROM=1; else export NH_ROM=0; fi
      fi
      # Keep completed attempts only, newest first. Never rotate user-supplied logs.
      rotate_logs() (
        shopt -s nullglob
        files=("$logs"/attempt-*.jsonl)
        total=0
        for ((i=''${#files[@]}-1; i>=0; i--)); do
          file="''${files[i]}"
          size=$(stat -c %s -- "$file") || continue
          total=$((total + size))
          if (( ''${#files[@]} - i > 20 || total > 104857600 )); then
            rm -f -- "$file"
          fi
        done
      )
      run_nh() (
        local log="" rc=0
        if [[ $NH_ROM =~ ^(1|true|yes|on)$ && -z ''${NH_ROM_LOG:-} ]]; then
          if (umask 077; mkdir -p "$logs") && log=$(mktemp "$logs/.running-XXXXXXXX"); then
            export NH_ROM_LOG="$log"
          else
            echo "rebuild: cannot record build in $logs" >&2
          fi
        fi
        REBUILD_ATTEMPT_LOG="$log" python3 "$monitor" run "$marker" nh "''${args[@]}" -- "''${overrides[@]}" "''${extra[@]}" "$@" || rc=$?
        if [[ -n $log ]]; then
          if [[ -s $log ]]; then
            mv -- "$log" "$logs/attempt-$(date -u +%Y%m%dT%H%M%S.%N)-$verb-rc$rc.jsonl" && rotate_logs || echo "rebuild: recording cleanup failed" >&2
          else
            rm -f -- "$log" || true
          fi
        fi
        exit "$rc"
      )
      marker=$(mktemp)
      trap 'rm -f -- "$marker"' EXIT
      # Lean CI and Spark, then without the builder that failed, then this machine alone.
      # Finished builds are kept, so another attempt only repeats what is missing.
      failed=()
      while :; do
        : >"$marker"
        selection=()
        if [[ $local_only == 0 ]]; then
          chosen=$(python3 "$monitor" plan "''${failed[@]}")
          if [[ $chosen != default ]]; then selection=(--option builders "$chosen"); fi
        fi
        rc=0
        run_nh "''${selection[@]}" || rc=$?
        if [[ $local_only == 1 ]]; then break; fi
        culprit=$(python3 "$monitor" failed "$marker" | head -n 1)
        if [[ $rc == 0 || -z $culprit || -z $chosen ]]; then break; fi
        failed+=("$culprit")
        if [[ $remote_only == 1 && -z $(python3 "$monitor" plan "''${failed[@]}" 2>/dev/null) ]]; then
          echo "rebuild: no builder is left, and --remote allows no local build" >&2
          break
        fi
      done
      if [[ $rc != 0 ]]; then exit "$rc"; fi
      warn_stale_inputs
    '';
  };

  # Deploy the Razr (SideSystem) over adb; see hosts/razr/android/deploy/deploy-razr.sh.
  #   deploy-razr [--no-switch | --ctl-only | --locald-only]
  deploy-razr = pkgs.writeShellApplication {
    name = "deploy-razr";
    runtimeInputs = [
      pkgs.android-tools
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.nix
      pkgs.python3
    ];
    text = ''
      export DEPLOY_RAZR_SCRIPTS=${../razr/android/deploy}
      export DEPLOY_RAZR_CTL=${../razr/android/sidesystem-ctl}
      ${builtins.readFile ../razr/android/deploy/deploy-razr.sh}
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
    shell = "/run/current-system/sw/bin/bash";
    openssh.authorizedKeys.keys = lib.mkDefault user.sshKeys.admin;
  };

  security.sudo.wheelNeedsPassword = lib.mkDefault true;

  # Suppress noisy `warning: Git tree '...' is dirty` banners during local flake iteration.
  nix.settings.warn-dirty = lib.mkDefault false;

  environment.systemPackages = [
    rebuild
    pkgs.rom
    deploy-razr
  ];
}
