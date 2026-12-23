#!/usr/bin/env bash
# Run the actual generated rebuild script against disposable inputs, offline.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix eval --impure --raw --expr '
  let m = import ./hosts/common/thomas-user.nix {
    config = {}; lib = {}; inventory = { user.username = "test"; builder.hostName = "spark.test"; };
    pkgs.writeShellApplication = x: x;
  }; in builtins.replaceStrings [ (builtins.unsafeDiscardStringContext "${./hosts/common/rebuild-monitor.py}") ]
    [ (toString ./hosts/common/rebuild-monitor.py) ] (builtins.head m.environment.systemPackages).text' >"$tmp/rebuild"
cd "$tmp"
export XDG_STATE_HOME="$tmp/state"
unset NH_ROM NH_ROM_LOG NH_NOM
export REBUILD_OMARCHNIX="$tmp/om" REBUILD_FLAKE="$tmp/config"
export REV=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir om config bin
export BUILDERS="$tmp/builders"
: >builders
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
if [[ $* == "config show builders" ]]; then cat "$BUILDERS"; exit; fi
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

# Lean CI and Spark, then without the one that failed, then this machine.
leanci="ssh-ng://arm64@build.nix.lean.ci aarch64-linux /key 4 16 big-parallel"
spark="ssh-ng://nixbuild@spark.test aarch64-linux /key 4 8 big-parallel"
printf '%s\n' "$spark" >machines
echo "$leanci;@$tmp/machines" >builders
cat >bin/nh <<'NH'
#!/usr/bin/env python3
"""Fails with the next word of FAILURES, then succeeds."""
import json, os, sys
with open("calls", "a") as f:
    print(json.dumps(sys.argv[1:]), file=f)
n = sum(1 for _ in open("calls"))
todo = os.environ["FAILURES"].split()
if n > len(todo):
    sys.exit(0)
where, what = todo[n - 1].split(":")
uri = {"leanci": "ssh-ng://arm64@build.nix.lean.ci", "spark": "ssh-ng://nixbuild@spark.test", "unknown": None}[where]
events = []
if uri:
    events += [("start", f"building '/nix/store/x-a.drv' on '{uri}'..."),
               ("start", f"copying path '/nix/store/x-input' to '{uri}'...")]
if what == "refused":  # Nix itself uses the next builder
    events += [("msg", f"cannot build on '{uri}': error: failed to start SSH connection")]
else:
    events += {"signature": [("msg", "error: cannot add path '\033[1m/nix/store/x-input\033[0m' because it lacks a signature by a trusted key")],
               "broken": [("msg", "error: write of 6520 bytes: Broken pipe")],
               "compile": [("msg", "x> error: write of 1 bytes: Broken pipe")],
               "activation": [("msg", "error: cannot add path '/nix/store/x-input' because it lacks a signature by a trusted key")]}[what]
    events += [("msg", "error: Cannot build '/nix/store/x-a.drv'.\n       Reason: builder failed with exit code 1.")]
if os.environ.get("NH_ROM") == "1":
    with open(os.environ["NH_ROM_LOG"], "w") as log:
        for action, text in events:
            event = {"action": action, "level": 0, "msg" if action == "msg" else "text": text}
            print(json.dumps({"line": "@nix " + json.dumps(event)}), file=log)
else:
    for _, text in events:
        print(text, file=sys.stderr)
if what == "refused":
    sys.exit(0)
if what != "activation":
    print("  0: Failed to build configuration", file=sys.stderr)
sys.exit(17)
NH
builders_used() { # the builders of each attempt: both, leanci, spark or local
  python3 -c '
import json
for row in open("calls"):
    a = json.loads(row)
    b = a[a.index("builders") + 1] if "builders" in a else None
    print("both" if b is None else "+".join(n for n, h in (("leanci", "lean.ci"), ("spark", "spark.test")) if h in b) or "local")' | xargs
}
expect() { # <failures> <attempts> <exit code> [rebuild arguments...]
  local want=$2 code=$3 rc=0
  export FAILURES=$1
  shift 3
  : >calls
  bash -euo pipefail rebuild switch --locked --no-check --host m2air "$@" -- --cores 3 2>stderr || rc=$?
  if [[ $rc != "$code" || $(builders_used) != "$want" ]]; then
    echo "failures '$FAILURES' $*: exit $rc, attempts '$(builders_used)', expected $code and '$want'" >&2
    cat stderr >&2
    exit 1
  fi
}
fresh() { rm -rf "$tmp/retry-state"; }
export XDG_STATE_HOME="$tmp/retry-state"
for monitor in --plain --rom; do
  for why in signature broken; do
    fresh; expect "leanci:$why" "both spark" 0 "$monitor"
    grep -q "Lean CI ARM failed" stderr
    grep -q "building with DGX Spark (4 jobs)" stderr
    # The next rebuild does not try the failed builder again until its cooldown ends.
    expect "" "spark" 0 "$monitor"
    grep -q "skipping Lean CI ARM for" stderr
    fresh; expect "leanci:$why spark:$why" "both spark local" 0 "$monitor"
    grep -q "building on this machine only" stderr
    expect "" "local" 0 "$monitor"
    fresh; expect "spark:$why" "both leanci" 0 "$monitor"
    fresh; expect "leanci:$why" "both spark" 0 "$monitor" --remote
  done
  fresh; expect "leanci:signature spark:signature unknown:compile" "both spark local" 17 "$monitor"
  fresh; expect "leanci:compile" "both" 17 "$monitor"
  fresh; expect "leanci:activation" "both" 17 "$monitor"
  fresh; expect "unknown:signature" "both spark" 0 "$monitor"
  fresh; expect "unknown:broken" "both" 17 "$monitor" # a cache, not a builder
  fresh; expect "leanci:refused" "both" 0 "$monitor"
  expect "" "spark" 0 "$monitor"
  fresh; expect "leanci:signature" "local" 17 "$monitor" --local
  fresh; expect "leanci:signature spark:signature" "both spark" 17 "$monitor" --remote
  grep -q "no builder is left" stderr
  expect "" "both" 0 "$monitor" --remote # both rest, but nothing else is allowed
done
# Cooldowns end, and a damaged file does not stop a rebuild.
fresh; expect "leanci:broken" "both spark" 0
python3 - "$XDG_STATE_HOME/rebuild/builders.json" <<'PYSTATE'
import json, sys
state = json.load(open(sys.argv[1]))
for c in state.values():
    c["until"] = 1
json.dump(state, open(sys.argv[1], "w"))
PYSTATE
expect "" "both" 0
echo '{"broken' >"$XDG_STATE_HOME/rebuild/builders.json"
expect "" "both" 0
bash -euo pipefail rebuild --builders | grep -q "^Lean CI ARM .*jobs=4 speed=16  in use"
export XDG_STATE_HOME="$tmp/state"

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
