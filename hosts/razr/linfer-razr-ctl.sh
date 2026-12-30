#!/system/bin/sh
# linfer-razr-ctl.sh — Android-host daemon controller for Razr 60 Ultra lean-infer (:8090).
#
# Runs directly on Android (/system/bin/sh) at sys.boot_completed=1 without booting the
# SideSystem NixOS container. Binds 127.0.0.1:8090 with --lazy-load --idle-unload-sec 180
# (0 MiB idle model/GPU RAM, < 50 ms listen, automatic 180 s idle unload).

set -eu

LINFER_ROOT="${LINFER_ROOT:-/data/local/linfer}"
LINFER_MODELS_DIR="${LINFER_MODELS_DIR:-/data/local/models/linfer}"
LINFER_RUN_DIR="${LINFER_RUN_DIR:-/data/local/tmp/linfer}"
LINFER_HOST="${LINFER_HOST:-127.0.0.1}"
LINFER_PORT="${LINFER_PORT:-8090}"
LINFER_SERVED_MODEL="${LINFER_SERVED_MODEL:-qwen4-35b-a3b-heretic-v3}"
LINFER_MODEL="${LINFER_MODEL:-$LINFER_MODELS_DIR/heretic-v3-razr-hq23-had64.linfer}"
LINFER_ENGRAM="${LINFER_ENGRAM:-$LINFER_MODELS_DIR/heretic-v3.engram}"
LINFER_TOKENIZER="${LINFER_TOKENIZER:-$LINFER_MODELS_DIR/tiktoken.model}"
LINFER_MTP_WIDTH="${LINFER_MTP_WIDTH:-4}"
LINFER_PREFIX_ENTRIES="${LINFER_PREFIX_ENTRIES:-32}"
LINFER_IDLE_UNLOAD_SEC="${LINFER_IDLE_UNLOAD_SEC:-180}"

PID_FILE="${LINFER_PID_FILE:-$LINFER_RUN_DIR/linfer-razrd.pid}"
LOG_FILE="${LINFER_LOG_FILE:-$LINFER_RUN_DIR/linfer-razrd.log}"
DAEMON_BIN="${LINFER_DAEMON_BIN:-$LINFER_ROOT/bin/linfer-razrd}"

is_uint() {
  case "${1:-}" in
    ""|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

port_listening() {
  if command -v ss >/dev/null 2>&1; then
    ss -tln 2>/dev/null | grep -q ":${LINFER_PORT} " && return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -tln 2>/dev/null | grep -q ":${LINFER_PORT} " && return 0
  fi
  # Fallback: check /proc/net/tcp for hex port (e.g. 8090 = 0x1F9A)
  hex_port="$(printf '%04X' "$LINFER_PORT" 2>/dev/null || echo '')"
  if [ -n "$hex_port" ] && [ -r /proc/net/tcp ]; then
    grep -qi ":${hex_port} 00000000:0000 0A " /proc/net/tcp 2>/dev/null && return 0
  fi
  return 1
}

daemon_pid() {
  if [ -r "$PID_FILE" ]; then
    pid="$(tr -dc '0-9' < "$PID_FILE" 2>/dev/null || true)"
    if is_uint "$pid" && [ "$pid" -gt 0 ] && kill -0 "$pid" 2>/dev/null; then
      printf '%s\n' "$pid"
      return 0
    fi
  fi
  if command -v pidof >/dev/null 2>&1; then
    pid="$(pidof linfer-serve.elf 2>/dev/null | awk '{print $1}' || true)"
    if is_uint "$pid" && [ "$pid" -gt 0 ]; then
      printf '%s\n' "$pid"
      return 0
    fi
  fi
  return 1
}

cmd_start() {
  mkdir -p "$LINFER_RUN_DIR" "$LINFER_RUN_DIR/cache"

  if pid="$(daemon_pid)" && port_listening; then
    printf '{"running":true,"listening":true,"pid":%s,"port":%s,"model":"%s"}\n' \
      "$pid" "$LINFER_PORT" "$LINFER_SERVED_MODEL"
    return 0
  fi

  if [ ! -x "$DAEMON_BIN" ]; then
    echo "linfer-razr-ctl: daemon binary missing at $DAEMON_BIN" >&2
    return 1
  fi
  if [ ! -f "$LINFER_MODEL" ] || [ ! -f "$LINFER_TOKENIZER" ]; then
    echo "linfer-razr-ctl: model files missing in $LINFER_MODELS_DIR ($LINFER_MODEL)" >&2
    return 1
  fi

  # Clean up any stale instance or legacy bonsai-proxy holding :8090 before binding.
  cmd_stop >/dev/null 2>&1 || true
  if [ -x /data/local/tmp/bonsai-shootout/bonsai-backend-ctl.sh ]; then
    /data/local/tmp/bonsai-shootout/bonsai-backend-ctl.sh stop >/dev/null 2>&1 || true
  fi
  if command -v pkill >/dev/null 2>&1; then
    pkill -f "[b]onsai-proxy.py" >/dev/null 2>&1 || true
  fi

  export LINFER_ROOT LINFER_MODELS_DIR LINFER_RUN_DIR LINFER_HOST LINFER_PORT
  export LINFER_SERVED_MODEL LINFER_MODEL LINFER_ENGRAM LINFER_TOKENIZER
  export LINFER_MTP_WIDTH LINFER_PREFIX_ENTRIES LINFER_IDLE_UNLOAD_SEC
  export LINFER_RESIDENT="${LINFER_RESIDENT:-vulkan}"
  export LINFER_VULKAN_QUEUE_AHEAD="${LINFER_VULKAN_QUEUE_AHEAD:-1}"
  export LINFER_VULKAN_PREFETCH="${LINFER_VULKAN_PREFETCH:-1}"
  export LINFER_VULKAN_CACHE_MIB="${LINFER_VULKAN_CACHE_MIB:-1536}"

  SH_BIN="/system/bin/sh"
  [ -x "$SH_BIN" ] || SH_BIN="/bin/sh"

  if command -v setsid >/dev/null 2>&1; then
    setsid "$SH_BIN" "$DAEMON_BIN" </dev/null >>"$LOG_FILE" 2>&1 &
  else
    nohup "$SH_BIN" "$DAEMON_BIN" </dev/null >>"$LOG_FILE" 2>&1 &
  fi
  new_pid=$!
  printf '%s\n' "$new_pid" > "$PID_FILE"

  i=0
  while [ "$i" -lt 25 ]; do
    if port_listening; then
      pid="$(daemon_pid || printf '%s' "$new_pid")"
      printf '%s\n' "$pid" > "$PID_FILE"
      printf '{"running":true,"listening":true,"pid":%s,"port":%s,"model":"%s"}\n' \
        "$pid" "$LINFER_PORT" "$LINFER_SERVED_MODEL"
      return 0
    fi
    if ! kill -0 "$new_pid" 2>/dev/null; then
      break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    i=$((i + 1))
  done

  echo "linfer-razr-ctl: failed to bind ${LINFER_HOST}:${LINFER_PORT} (see $LOG_FILE)" >&2
  tail -n 20 "$LOG_FILE" >&2 2>/dev/null || true
  return 1
}

cmd_stop() {
  if [ -r "$PID_FILE" ]; then
    pid="$(tr -dc '0-9' < "$PID_FILE" 2>/dev/null || true)"
    if is_uint "$pid" && [ "$pid" -gt 0 ]; then
      kill -TERM "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    fi
  fi
  if command -v pkill >/dev/null 2>&1; then
    pkill -TERM -f "[l]infer-serve.elf.*--port ${LINFER_PORT}" 2>/dev/null || true
    pkill -TERM -f "[l]infer-razrd" 2>/dev/null || true
  fi
  i=0
  while [ "$i" -lt 15 ]; do
    if ! daemon_pid >/dev/null 2>&1 && ! port_listening; then
      break
    fi
    sleep 0.2 2>/dev/null || sleep 1
    i=$((i + 1))
  done
  if pid="$(daemon_pid 2>/dev/null)"; then
    kill -KILL "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -f "$PID_FILE"
  printf '{"running":false,"listening":false,"port":%s,"model":"%s"}\n' \
    "$LINFER_PORT" "$LINFER_SERVED_MODEL"
  return 0
}

cmd_status() {
  listening="false"
  port_listening && listening="true"
  if pid="$(daemon_pid)" && [ "$listening" = "true" ]; then
    printf '{"running":true,"listening":true,"pid":%s,"port":%s,"model":"%s"}\n' \
      "$pid" "$LINFER_PORT" "$LINFER_SERVED_MODEL"
    return 0
  fi
  printf '{"running":false,"listening":%s,"port":%s,"model":"%s"}\n' \
    "$listening" "$LINFER_PORT" "$LINFER_SERVED_MODEL"
  return 1
}

cmd_health() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 3 "http://${LINFER_HOST}:${LINFER_PORT}/health"
    printf '\n'
    return 0
  fi
  if command -v wget >/dev/null 2>&1; then
    wget -qO- -T 3 "http://${LINFER_HOST}:${LINFER_PORT}/health"
    printf '\n'
    return 0
  fi
  cmd_status
}

case "${1:-status}" in
  start)   cmd_start ;;
  stop)    cmd_stop ;;
  restart) cmd_stop >/dev/null 2>&1 || true; cmd_start ;;
  status)  cmd_status ;;
  health)  cmd_health ;;
  -h|--help)
    echo "Usage: linfer-razr-ctl.sh <start|stop|restart|status|health>"
    exit 0
    ;;
  *)
    echo "Usage: linfer-razr-ctl.sh <start|stop|restart|status|health>" >&2
    exit 2
    ;;
esac
