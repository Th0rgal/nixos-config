#!/usr/bin/env bash
set -euo pipefail
HOME=$(mktemp -d)
export HOME
trap 'rm -rf "$HOME"' EXIT
check=$(dirname "$0")/../scripts/check-desktop-launchers.sh
mkdir -p "$HOME"/{.local,.nix-profile}/{bin,share/applications}
touch "$HOME/.nix-profile/bin/unrelated" "$HOME/.local/share/applications/com.thisisgm.flea.desktop"
echo Hidden=true > "$HOME/.local/share/applications/orb-desktop.desktop"
bash "$check"
for path in .nix-profile/bin/folio-photos-desktop .nix-profile/bin/scribe .nix-profile/bin/relay \
            .local/bin/orb-locald .local/share/applications/fuji-bridge.desktop; do
  ln -s /missing "$HOME/$path"
  if bash "$check" 2>"$HOME/warnings"; then exit 1; fi
  grep -Fq "$HOME/$path" "$HOME/warnings"
  test -L "$HOME/$path"
  unlink "$HOME/$path"
done
bash "$check"
