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
