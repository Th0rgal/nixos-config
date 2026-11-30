# Authenticated GitHub requests for Nix (`github:` flake inputs, `nix flake lock`, `rebuild`).
#
# Without a token, every `github:` lookup counts against the shared anonymous limit of
# 60 requests per hour per IP, and `nix flake lock` then falls back to cached revisions
# with "API rate limit exceeded" (30 Nov 2026).
#
# The token is a sops secret holding one nix.conf line, wired only once the key exists:
#
#   access-tokens = github.com=<token>
#
# Use a fine-grained, read-only token limited to public repositories (no permissions
# needed): Nix sends it to github.com for every flake fetch. Never use the `gh` CLI
# token, which carries admin and delete scopes. To add or replace it, run
# `nix-github-token` (it never prints the token), then `rebuild`.
{
  config,
  lib,
  pkgs,
  inventory,
  ...
}:
let
  inherit (inventory) user;
  file = ../../secrets + "/${config.networking.hostName}.yaml";
  present = builtins.pathExists file;
  has = key: present && lib.hasInfix "\n${key}:" "\n${builtins.readFile file}";
in
lib.mkMerge [
  {
    environment.systemPackages = [
      (pkgs.writeShellApplication {
        name = "nix-github-token";
        runtimeInputs = [
          pkgs.sops
          pkgs.yq-go
          pkgs.coreutils
        ];
        text = ''
          # Store a GitHub token for Nix in secrets/<host>.yaml without echoing it.
          # Usage: sudo nix-github-token [/path/to/nixos-config]
          repo="''${1:-/home/${user.username}/work/nixos/nixos-config}"
          host="$(uname -n | cut -d. -f1)"
          enc="$repo/secrets/$host.yaml"
          [ "$(id -u)" = 0 ] || { echo "run with sudo (the host age key is root-only)" >&2; exit 1; }
          [ -f "$enc" ] || { echo "no $enc yet: run 'sudo bootstrap-secrets' first" >&2; exit 1; }
          export SOPS_AGE_KEY_FILE=/var/lib/sops-nix/key.txt
          work="$(mktemp -d /run/nix-github-token.XXXXXX)"
          chmod 0700 "$work"
          trap 'rm -rf "$work"' EXIT
          printf 'Fine-grained read-only GitHub token (input hidden): ' >&2
          IFS= read -rs token
          echo >&2
          case "$token" in
            github_pat_* | ghp_*) ;;
            *) echo "that does not look like a GitHub token; nothing written" >&2; exit 1 ;;
          esac
          sops --decrypt --input-type yaml --output-type yaml "$enc" > "$work/plain.yaml"
          V="access-tokens = github.com=$token" yq -i '.nix_access_tokens = strenv(V)' "$work/plain.yaml"
          unset token V
          sops --config "$repo/.sops.yaml" --encrypt --filename-override "$enc" \
            --input-type yaml --output-type yaml "$work/plain.yaml" > "$work/enc.yaml"
          install -o "${user.username}" -m 0644 "$work/enc.yaml" "$enc"
          echo "Stored nix_access_tokens in $enc. Commit it, then run 'rebuild'." >&2
        '';
      })
    ];
  }
  (lib.mkIf (has "nix_access_tokens") {
    # Owned by the user so `nix flake lock` run as Thomas reads it too; the daemon runs as
    # root and reads it as well.
    sops.secrets.nix_access_tokens = {
      owner = user.username;
      mode = "0400";
    };
    nix.extraOptions = ''
      !include ${config.sops.secrets.nix_access_tokens.path}
    '';
  })
]
