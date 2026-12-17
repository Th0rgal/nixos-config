# Electron keeps the primary process alive after the last window closes.
mode=${1:-restart}
lock="${XDG_CONFIG_HOME:-$HOME/.config}/Codex/SingletonLock"
owner=$(readlink "$lock" || true)
pid=${owner##*-}
launcher=/run/current-system/sw/bin/chatgpt

if [[ -z "$owner" ]]; then
  if [[ "$mode" == restart ]]; then exec "$launcher"; fi
  exit 0
fi

[[ "$pid" =~ ^[0-9]+$ && "$owner" == "$(hostname)-$pid" ]] || exit 1
exe=$(readlink "/proc/$pid/exe" || true)
if [[ "$exe" != /nix/store/*-chatgpt-*/lib/chatgpt/ChatGPT || ! -O "/proc/$pid" ]]; then
  echo "Cannot verify ChatGPT lock owner $owner" >&2
  exit 1
fi

case "$mode" in
  --check)
    [[ "$exe" != "$2" ]] || exit 0
    action=$(notify-send --app-name=ChatGPT --action=restart="Restart ChatGPT" \
      "ChatGPT update ready" "Restart when your tasks finish, or run chatgpt-restart later.") || exit 0
    [[ "$action" == restart ]] || exit 0
    ;;
  --quit)
    [[ "$pid" == "$2" ]] || exit 0
    ;;
  restart) ;;
  *) exit 2 ;;
esac

# A notification may stay open across another restart.
[[ "$(readlink "$lock")" == "$owner" && "$(readlink "/proc/$pid/exe")" == "$exe" ]] || exit 0
kill -TERM "$pid"
if ! timeout 20s tail --pid="$pid" -f /dev/null; then
  notify-send "ChatGPT is still running" "Finish active tasks and try again."
  exit 1
fi
if [[ "$mode" != --quit ]]; then exec "$launcher"; fi
