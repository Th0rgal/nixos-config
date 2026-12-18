{ pkgs, ... }:
let
  health = pkgs.writeShellApplication {
    name = "bitwarden-health";
    runtimeInputs = with pkgs; [
      systemd
      iproute2
      gnugrep
    ];
    text = ''
      unit=bitwarden-desktop.service
      if ! systemctl --user is-active --quiet "$unit"; then
        echo "Bitwarden Desktop is not supervised. Check systemctl --user status $unit." >&2
        exit 1
      fi
      # UWSM may move Electron to a separate app scope after launch.
      pid=$(systemctl --user show -p MainPID --value "$unit")
      group=""
      if [[ "$pid" != 0 && -r "/proc/$pid/cgroup" ]]; then
        IFS=: read -r _ _ group < "/proc/$pid/cgroup"
      fi
      if [[ -n "$group" ]] && grep -qsx 'frozen 1' "/sys/fs/cgroup$group/cgroup.events"; then
        echo "Bitwarden Desktop is frozen." >&2
        exit 1
      fi
      socket="''${XDG_CACHE_HOME:-$HOME/.cache}/com.bitwarden.desktop/s.bw"
      if ! ss -Hxl | grep -F -- " $socket " >/dev/null; then
        echo "Bitwarden browser integration has no listening socket. Check Desktop settings." >&2
        exit 1
      fi
      echo "Desktop service active and browser integration listening. Popup health requires a browser check."
    '';
  };
in
{
  # The app may regenerate its XDG autostart file after every upgrade.
  # Suppress the generator's second launch without rewriting that file.
  xdg.configFile."systemd/user/app-bitwarden@autostart.service.d/owner.conf".text = ''
    [Unit]
    ConditionPathExists=!%h/.config/systemd/user/bitwarden-desktop.service
  '';

  systemd.user.services.bitwarden-desktop = {
    Unit = {
      Description = "Bitwarden Desktop and browser integration";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
      ConditionEnvironment = "WAYLAND_DISPLAY";
      StartLimitIntervalSec = 120;
      StartLimitBurst = 4;
    };
    Service = {
      ExecStart = "/run/current-system/sw/bin/bitwarden --autostart";
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  home.packages = [ health ];
  systemd.user.services.bitwarden-health = {
    Unit = {
      Description = "Check Bitwarden desktop and browser integration availability";
      Requisite = [ "bitwarden-desktop.service" ];
      After = [ "bitwarden-desktop.service" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${health}/bin/bitwarden-health";
      TimeoutStartSec = 10;
      StandardOutput = "null";
    };
  };
  systemd.user.timers.bitwarden-health = {
    Unit.PartOf = [ "bitwarden-desktop.service" ];
    Timer = {
      OnActiveSec = "2min";
      OnUnitActiveSec = "10min";
      AccuracySec = "1min";
    };
    Install.WantedBy = [ "bitwarden-desktop.service" ];
  };
}
