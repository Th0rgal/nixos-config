# Bitwarden on the desktop

Home Manager starts Bitwarden Desktop with its normal autostart behavior
and restarts it after a failure. Quitting deliberately leaves it stopped.
The generated XDG autostart unit skips its second launch when the managed
unit is installed. Keep the desktop app's browser integration enabled.

Run `bitwarden-health` to check the user service, its main process's
freeze state and the listening Unix socket. The timer checks after two
minutes and then approximately every ten minutes while the service runs.
Inspect failures with `journalctl --user -u bitwarden-health.service`.
The probe never opens the vault or sends messages to the socket.

If Desktop is stopped, run `systemctl --user start bitwarden-desktop`.
If the socket is missing, check Settings in Desktop before restarting.
A desktop restart may require unlocking again.

A listening socket cannot prove that the browser popup renders. If only
the popup hangs, close it, toggle Bitwarden off and back on at
`chrome://extensions`, then reopen it. Leave the extension installed.
A new Helium launch after a full exit picks up the worker scheduling flag.
The flag applies to extension workers in general.

## Verification after switching

1. Check that `systemctl --user is-active bitwarden-desktop bitwarden-health.timer`
   reports both active and that `bitwarden-health` succeeds.
2. Open the Bitwarden extension several times. Confirm it reaches the
   unlock screen or vault. Repeat after suspend, prolonged idle, and an
   AC/battery transition.
3. With no pending edits, restart Desktop via
   `systemctl --user restart bitwarden-desktop`. Confirm that browser
   integration reconnects and the popup still loads. Check biometric
   unlock personally. Record only timing and error categories.
