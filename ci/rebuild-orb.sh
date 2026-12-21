#!/usr/bin/env bash
# Run the actual generated rebuild script against disposable inputs, offline.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix eval --impure --raw --expr '
  let m = import ./hosts/common/thomas-user.nix {
    config = {}; lib = {}; inventory.user.username = "test";
    pkgs.writeShellApplication = x: x;
  }; in (builtins.head m.environment.systemPackages).text' >"$tmp/rebuild"
cd "$tmp"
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
if [[ $MODE != other ]]; then
  printf "error: cannot add path '\033[1m/nix/store/abc-input\033[0m' because it lacks a signature by a trusted key\n" >&2
fi
if [[ $MODE != activation ]]; then echo "  0: Failed to build configuration" >&2; fi
exit 17
NH
for MODE in recover twice other activation local; do
  export MODE
  : >calls
  args=(switch --locked --no-check --host m2air)
  if [[ $MODE == local ]]; then args+=(--local); fi
  rc=0
  bash -euo pipefail rebuild "${args[@]}" -- --cores 3 || rc=$?
  case $MODE in
    recover|twice)
      [[ $(wc -l <calls) == 2 ]]
      [[ $(tail -1 calls) == "$(head -1 calls) --option builders ''" ]]
      if [[ $MODE == recover ]]; then [[ $rc == 0 ]]; else [[ $rc == 17 ]]; fi
      ;;
    *) [[ $(wc -l <calls) == 1 && $rc == 17 ]] ;;
  esac
done
