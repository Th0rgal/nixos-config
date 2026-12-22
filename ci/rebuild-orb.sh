#!/usr/bin/env bash
# Run the actual generated rebuild script against disposable inputs, offline.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix eval --impure --raw --expr '
  let m = import ./hosts/common/thomas-user.nix {
    config = {}; lib = {}; inventory.user.username = "test";
    pkgs.writeShellApplication = x: x;
  }; in builtins.replaceStrings [ (builtins.unsafeDiscardStringContext "${./hosts/common/rebuild-monitor.py}") ]
    [ (toString ./hosts/common/rebuild-monitor.py) ] (builtins.head m.environment.systemPackages).text' >"$tmp/rebuild"
cd "$tmp"
export XDG_STATE_HOME="$tmp/state"
unset NH_ROM NH_ROM_LOG NH_NOM
export REBUILD_OMARCHNIX="$tmp/om" REBUILD_FLAKE="$tmp/config"
export REV=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir om config bin
touch om/flake.nix
echo '{"root":"root","nodes":{"orb":{"locked":{"rev":"older"}},"root":{"inputs":{"orb":["omarchnix","orb"]}}}}' >config/flake.lock
echo '{"root":"root","nodes":{"root":{"inputs":{"orb":"orb"}},"orb":{"original":{"type":"github","owner":"Th0rgal","repo":"orb"},"locked":{"type":"github","owner":"Th0rgal","repo":"orb","rev":"old","narHash":"fixture"}}}}' >original
cat >bin/git <<'GIT'
#!/usr/bin/env bash
[[ $1 == ls-remote && $MODE != offline ]] || exit 1
echo "$REV HEAD"
GIT
cat >bin/nix <<'NIX'
#!/usr/bin/env bash
set -eu
out=om/flake.lock
while (( $# )); do
  if [[ $1 == --output-lock-file ]]; then
    out=$2
    [[ $3 == --override-input && $4 == orb && $5 == "github:Th0rgal/orb/$REV" ]]
    break
  fi
  shift
done
case $MODE in
  stale) cp original "$out" ;;
  failed) exit 1 ;;
  *) jq --arg rev "$REV" '.nodes.orb.locked.rev=$rev' original >"$out" ;;
esac
if [[ $MODE == concurrent ]]; then echo >>om/flake.lock; fi
NIX
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >args\n' >bin/nh
chmod +x bin/*
export PATH="$tmp/bin:$PATH"
for MODE in ok stale failed offline concurrent; do
  export MODE
  cp original om/flake.lock
  rm -f args
  if bash -euo pipefail rebuild build --update orb; then
    [[ $MODE == ok ]]
    [[ $(grep -c "^github:Th0rgal/orb/" args) == 1 ]]
    grep -Fx "github:Th0rgal/orb/$REV" args
    jq -e --arg rev "$REV" '.nodes.orb.locked.rev==$rev' om/flake.lock
  else
    [[ $MODE != ok && ! -e args ]]
    cp original expected
    if [[ $MODE == concurrent ]]; then echo >>expected; fi
    cmp expected om/flake.lock
  fi
  ! compgen -G 'om/.orb-update.*' >/dev/null || exit 1
done
export MODE=ok
cp original om/flake.lock
bash -euo pipefail rebuild build --bump-orb
[[ $(grep -c "^github:Th0rgal/orb/" args) == 1 ]]
grep -Fx "github:Th0rgal/orb/$REV" args

# A remote signature refusal is recoverable only at the build stage.
cat >bin/nh <<'NH'
#!/usr/bin/env bash
set -eu
printf -v line '%q ' "$@"
echo "${line% }" >>calls
if [[ $(wc -l <calls) == 2 && $MODE == recover ]]; then exit 0; fi
if [[ $MODE == recorded ]]; then
  if [[ $(wc -l <calls) == 2 ]]; then exit 0; fi
  python3 - "$NH_ROM_LOG" <<'PYLOG'
import json, sys
msg = "\033[31;1merror:\033[0m cannot add path '/nix/store/abc-input' because it lacks a signature by a trusted key"
with open(sys.argv[1], "w") as log:
    print(json.dumps({"line": "@nix " + json.dumps({"action": "msg", "level": 0, "msg": msg})}), file=log)
PYLOG
elif [[ $MODE != other ]]; then
  prefix="error: "
  if [[ $MODE == recover ]]; then prefix=""; fi
  printf "${prefix}cannot add path '\033[1m/nix/store/abc-input\033[0m' because it lacks a signature by a trusted key\n" >&2
fi
if [[ $MODE != activation ]]; then echo "  0: Failed to build configuration" >&2; fi
exit 17
NH
for MODE in recover recorded twice other activation local remote; do
  export MODE
  : >calls
  args=(switch --locked --no-check --host m2air)
  if [[ $MODE == recorded ]]; then args+=(--rom); fi
  if [[ $MODE == local ]]; then args+=(--local); fi
  if [[ $MODE == remote ]]; then args+=(--remote); fi
  rc=0
  XDG_STATE_HOME="$tmp/retry-state" bash -euo pipefail rebuild "${args[@]}" -- --cores 3 || rc=$?
  case $MODE in
    remote) [[ $(wc -l <calls) == 1 && $rc == 17 ]] && grep -q -- "--max-jobs 0" calls ;;
    recover|recorded|twice)
      [[ $(wc -l <calls) == 2 ]]
      [[ $(tail -1 calls) == "$(head -1 calls) --option builders ''" ]]
      if [[ $MODE != twice ]]; then [[ $rc == 0 ]]; else [[ $rc == 17 ]]; fi
      ;;
    *) [[ $(wc -l <calls) == 1 && $rc == 17 ]] ;;
  esac
done

# Redirected builds default to plain. Forced monitoring keeps separate private
# recordings for each attempt, and replay must never invoke nh again.
cat >bin/nh <<'NH'
#!/usr/bin/env bash
set -eu
echo "$NH_ROM $*" >>monitor
if [[ $NH_ROM == 1 ]]; then
  printf '{"t":0,"line":"@nix test"}\n' >"$NH_ROM_LOG"
fi
NH
printf '#!/usr/bin/env bash\ncat\n' >bin/rom
chmod +x bin/rom
args=(build --locked --no-check --local)
bash -euo pipefail rebuild "${args[@]}" --verbose >output
grep -q '^0 .* -v -- ' monitor
NH_ROM=1 bash -euo pipefail rebuild "${args[@]}" --plain
[[ $(tail -1 monitor) == '0 '* ]]
logs=$XDG_STATE_HOME/rebuild
mkdir -p "$logs"
for i in {01..21}; do touch "$logs/attempt-0000-$i.jsonl"; done
truncate -s 105M "$logs/attempt-0000-03.jsonl"
bash -euo pipefail rebuild "${args[@]}" --rom
[[ $(tail -1 monitor) == '1 '* ]]
[[ $(bash -euo pipefail rebuild --logs | wc -l) == 19 ]]
[[ $(bash -euo pipefail rebuild --replay) == '@nix test' ]]
[[ $(wc -l <monitor) == 3 ]]
[[ $(stat -c %a "$logs"/attempt-2*.jsonl) == 600 ]]

# A pipe in front of nh disables Rom's animated display even with NH_ROM=1.
cat >bin/nh <<'NH'
#!/usr/bin/env bash
set -eu
[[ -t 2 && $NH_ROM == 1 ]]
printf '\033[?2026hframe\033[?2026l' >&2
printf 'rom: ignored unsupported internal-JSON start type 10113\033[0m\r\n' >&2
printf 'rom: ignored unsupported internal-JSON start type 10114\n' >&2
exit 23
NH
rc=0
script -qec 'stty rows 30 cols 100; bash -euo pipefail rebuild build --locked --no-check' /dev/null >terminal || rc=$?
[[ $rc == 23 ]]
grep -Fq '?2026hframe' terminal
grep -Fq 'start type 10114' terminal
! grep -Fq 'start type 10113' terminal || exit 1
