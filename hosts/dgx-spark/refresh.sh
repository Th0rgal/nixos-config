set -euo pipefail
cd "$STATE_DIRECTORY"
# Compare immutable revisions before asking Nix to evaluate anything.
head_rev() {
  local rev
  rev=$(git ls-remote --exit-code "https://github.com/Th0rgal/$1.git" HEAD | cut -f1)
  [[ $rev =~ ^[0-9a-f]{40}$ ]] || return 1
  echo "$rev"
}
# The installed flake owns the packaging logic. Only the two tool inputs float.
turbo=$(head_rev turbo-lean)
native=$(head_rev lean-native)
printf '%s\n' "$turbo" "$native" > requested
if ! cmp -s requested tools/revisions; then
  nix build --out-link tools-next "$INSTALLED_FLAKE#spark-tools" \
    --no-write-lock-file --override-input spark-turbo "github:Th0rgal/turbo-lean/$turbo" \
    --override-input spark-native "github:Th0rgal/lean-native/$native"
  cmp requested tools-next/revisions
  # Each link is a Nix GC root. Never leave a gap between generations.
  nix-store --realise "$(readlink -f tools-next)" --add-root "$STATE_DIRECTORY/tools" >/dev/null
fi
