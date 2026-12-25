#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export STATE_DIRECTORY=$tmp INSTALLED_FLAKE=path:/installed
export PATH="$tmp:$PATH"
cat > "$tmp/git" <<'GIT'
#!/usr/bin/env bash
printf '%040d\tHEAD\n' "${REV:-1}"
GIT
cat > "$tmp/nix" <<'NIX'
#!/usr/bin/env bash
set -eu
echo "$*" >> calls
if [[ ${FAIL:-0} == 1 ]]; then exit 1; fi
mkdir -p "result-${REV:-1}"
cp requested "result-${REV:-1}/revisions"
ln -sfn "result-${REV:-1}" "$3"
NIX
cat > "$tmp/nix-store" <<'STORE'
#!/usr/bin/env bash
ln -sfn "$2" "$4"
STORE
chmod +x "$tmp"/{git,nix,nix-store}
bash refresh.sh
bash refresh.sh
test "$(wc -l < "$tmp/calls")" = 1
old=$(readlink "$tmp/tools")
if FAIL=1 REV=2 bash refresh.sh; then exit 1; fi
test "$(readlink "$tmp/tools")" = "$old"
REV=2 bash refresh.sh
test "$(readlink "$tmp/tools")" != "$old"
bash stage.sh
bash stage.sh
test "$(wc -l < "$tmp/calls")" = 4
if FAIL=1 REV=2 bash stage.sh; then exit 1; fi
test "$(cat "$tmp/revision")" = "$(printf '%040d' 1)"
