set -euo pipefail
cd "$STATE_DIRECTORY"
rev=$(git ls-remote --exit-code https://github.com/Th0rgal/nixos-config.git refs/heads/main | cut -f1)
[[ $rev =~ ^[0-9a-f]{40}$ ]]
if [[ -e system && -f revision && $(cat revision) == "$rev" ]]; then exit 0; fi
nix build --out-link system "github:Th0rgal/nixos-config/$rev#nixosConfigurations.dgx-spark.config.system.build.toplevel" --no-update-lock-file
echo "$rev" > revision
