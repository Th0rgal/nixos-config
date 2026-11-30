{ inventory, pkgs, ... }:
{
  home-manager.users.${inventory.user.username} = {
    programs.ripgrep = {
      enable = true;
      arguments = [ "--one-file-system" ];
    };

    home.file.".codex/AGENTS.md".text = ''
      Start file searches in the relevant checkout or toolchain directory.
      On this laptop, iCloud and Google Drive are FUSE mounts inside the home
      directory. For a broader search use `find <roots> -xdev ...` or
      `rg --one-file-system ... <roots>`. To search a cloud drive deliberately,
      name it as a search root. For Android build tools, start with
      `$ANDROID_HOME`, `~/.local/share/android-sdk-arm64`, and `~/.gradle`.
    '';
  };

  # systemd-sleep freezes user.slice after sleep.target is reached. Sample
  # beforehand so a failed freeze still leaves its FUSE evidence in the journal.
  systemd.services.fuse-before-sleep = {
    description = "Report outstanding FUSE requests before freezing the user session";
    wantedBy = [ "sleep.target" ];
    before = [ "sleep.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${../../scripts/fuse-before-sleep.py}";
      TimeoutStartSec = "2s";
      TimeoutStopSec = "1s";
    };
  };
}
