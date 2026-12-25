# Sourced into a writeShellScriptBin (bash). Check ownership, not the current
# store hash: even identical profile installs become stale after an upgrade.
set -eu
conflicts=0
check() {
  local file=$1
  if [[ -e $file || -L $file ]]; then
    printf 'desktop-launchers: local override: %s\n' "$file" >&2
    conflicts=1
  fi
}

# Home Manager may deliberately create local desktop entries (e.g. Flea).
# Only inspect unmanaged launcher IDs here; leave Hidden tombstones alone.
for prefix in "$HOME/.nix-profile" "$HOME/.local"; do
  for cmd in folio-photos{,-desktop,-cli,d} scribe{,-shell} relay{,-shell,-locald} \
             orb{,-desktop,-locald} fuji-bridge{d,-cli,-desktop} flea murmure omdrop; do
    check "$prefix/bin/$cmd"
  done
  for id in folio-photos scribe relay orb-desktop fuji-bridge murmure; do
    entry="$prefix/share/applications/$id.desktop"
    if [[ -f $entry ]] && grep -q '^Hidden=true$' "$entry"; then continue; fi
    check "$entry"
  done
done
if (( conflicts )); then
  echo 'Inspect nix profile list and local launchers. Remove only confirmed duplicates; use nix run for temporary tests.' >&2
  exit 1
fi
