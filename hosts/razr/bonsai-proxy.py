#!/usr/bin/env python3
"""Wake-on-request, idle-unload, thermal-guard & UFS 4.0 prefix-state cache proxy
for Qwen4-35B-A3B + Engram 20B Tri-Engine v2 on Motorola Razr 60 Ultra (Hexagon V79 + Adreno + Oryon)."""

import hashlib
import http.client
import json
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTEN_PORT = int(os.environ.get("BONSAI_PORT", "8090"))
BACKEND_PORT = int(os.environ.get("BONSAI_BACKEND_PORT", "8092"))
BRIDGE_SOCK = os.environ.get("BONSAI_BRIDGE_SOCK", "/var/lib/sidesystem/bridge.sock")
MODE = os.environ.get("BONSAI_MODE", "npu")
IDLE_TIMEOUT = int(os.environ.get("BONSAI_IDLE_TIMEOUT", "180"))
WAKE_TIMEOUT = int(os.environ.get("BONSAI_WAKE_TIMEOUT", "150"))
BURST_MAX_BATT_C = float(os.environ.get("BONSAI_BURST_MAX_BATT_C", "40.0"))
BURST_MAX_SOC_C = float(os.environ.get("BONSAI_BURST_MAX_SOC_C", "68.0"))
MAX_BATT_TEMP_C = float(os.environ.get("BONSAI_MAX_BATT_C", "45.0"))
MAX_SOC_TEMP_C = float(os.environ.get("BONSAI_MAX_SOC_C", "85.0"))
CACHE_DIR = os.environ.get(
    "BONSAI_PROMPT_CACHE_DIR",
    os.path.expanduser("~/bonsai-shootout/prompt-cache-qwen4-v2"),
)
MIN_CACHE_PREFIX_BYTES = int(os.environ.get("BONSAI_MIN_CACHE_BYTES", "1024"))

lock = threading.RLock()
slot_lock = threading.Lock()
backend_req_lock = threading.Lock()
last_activity = time.monotonic()
active_reqs = 0
state = "idle"
phase = "idle"
thermal_tier = "eco"
slot_loaded_hash: str | None = None
live_tok_s: float = 0.0
last_tok_s: float = 0.0
last_ttft_ms: float = 0.0
last_wake_ms: float = 0.0
tokens_generated: int = 0
BACKEND_VERSION = os.environ.get("BONSAI_BACKEND_VERSION", "tri-v2-npu")


def log(msg: str) -> None:
    sys.stderr.write(f"[bonsai-proxy] {msg}\n")
    sys.stderr.flush()


def bridge_cmd(cmd: str) -> str:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(15.0)
            s.connect(BRIDGE_SOCK)
            s.sendall((cmd + "\n").encode())
            return s.recv(1024).decode(errors="replace").strip()
    except Exception as e:
        return f"ERR {e}"


def read_batt_c() -> float:
    try:
        with open("/sys/class/power_supply/battery/temp", "r") as f:
            return float(f.read().strip()) / 10.0
    except Exception:
        return 0.0


def read_soc_c() -> float:
    try:
        with open("/sys/class/thermal/thermal_zone0/temp", "r") as f:
            v = float(f.read().strip())
            return v / 1000.0 if v > 200.0 else v
    except Exception:
        return 0.0


def set_thermal_tier(target: str) -> None:
    global thermal_tier
    if thermal_tier == target:
        return
    profile = {"burst": "full", "cruise": "balanced", "guard": "eco", "eco": "eco"}.get(
        target, "balanced"
    )
    bridge_cmd(f"PROFILE_SET {profile}")
    thermal_tier = target


def regulate_thermal(active: bool) -> None:
    batt = read_batt_c()
    soc = read_soc_c()
    if not active:
        set_thermal_tier("eco")
        return
    if batt >= MAX_BATT_TEMP_C or soc >= MAX_SOC_TEMP_C:
        set_thermal_tier("guard")
    elif batt < BURST_MAX_BATT_C and soc < BURST_MAX_SOC_C:
        set_thermal_tier("burst")
    else:
        set_thermal_tier("cruise")


def backend_healthy() -> bool:
    try:
        c = http.client.HTTPConnection("127.0.0.1", BACKEND_PORT, timeout=1.5)
        c.request("GET", "/health")
        r = c.getresponse()
        r.read()
        c.close()
        return r.status == 200
    except Exception:
        return False


def stop_backend(new_state: str) -> None:
    global state, slot_loaded_hash
    bridge_cmd("BONSAI_STOP")
    state = new_state
    slot_loaded_hash = None


def ensure_awake() -> tuple[bool, str]:
    global last_activity, state, slot_loaded_hash, last_wake_ms
    batt = read_batt_c()
    if batt >= MAX_BATT_TEMP_C:
        with lock:
            stop_backend("thermal_paused")
        return False, f"Thermal safety guard active (battery {batt:.1f}C >= {MAX_BATT_TEMP_C:.0f}C)"
    with lock:
        last_activity = time.monotonic()
        if backend_healthy():
            state = "ready"
            last_wake_ms = 0.0
            return True, "ok"
        state = "starting"
        slot_loaded_hash = None
        t_wake0 = time.monotonic()
        res = bridge_cmd(f"BONSAI_START {MODE}")
        if not res.startswith("OK"):
            state = "error"
            return False, f"Bridge start failed: {res}"
    deadline = time.monotonic() + WAKE_TIMEOUT
    while time.monotonic() < deadline:
        if backend_healthy():
            with lock:
                state = "ready"
                last_activity = time.monotonic()
                last_wake_ms = (time.monotonic() - t_wake0) * 1000.0
            log(f"backend woke up in {last_wake_ms:.0f} ms")
            return True, "ok"
        time.sleep(0.5)
    with lock:
        state = "timeout"
    return False, "Backend wake timeout"


CORE_TOOLS = ("bash", "read", "write", "edit", "glob", "grep", "find", "ls", "list")
COMPACT_SYSTEM_PROMPT = (
    "You are a local coding agent running inside a NixOS Linux container (SideSystem) "
    "on a Motorola Razr 60 Ultra (Snapdragon 8 Elite SM8750, 8-core Oryon ARM64 CPU, "
    "Hexagon V79 NPU, Adreno 830 GPU, 16 GB LPDDR5X RAM). "
    "Be concise and direct."
)
MAX_CONTEXT_TOKENS = int(os.environ.get("BONSAI_CTX_TOKENS", "8192"))
# Safe character budget for prompt messages + compact tool schema so total prompt + output
# always fits comfortably inside -c 8192 (~3500-4500 prompt tokens max) with fast prefill
# and zero llama-server HTTP 400 exceed_context_size_error.
MAX_PROMPT_CHARS = int(os.environ.get("BONSAI_MAX_PROMPT_CHARS", "14000"))
MAX_SINGLE_MSG_CHARS = int(os.environ.get("BONSAI_MAX_MSG_CHARS", "4000"))


def _msg_char_len(msg: object) -> int:
    if not isinstance(msg, dict):
        return 0
    c = msg.get("content", "")
    st = len(c) if isinstance(c, str) else len(json.dumps(c, separators=(",", ":")))
    tc = msg.get("tool_calls")
    if tc:
        st += len(json.dumps(tc, separators=(",", ":")))
    return st


def _truncate_msg_content(msg: dict, max_chars: int) -> bool:
    c = msg.get("content")
    if isinstance(c, str) and len(c) > max_chars:
        head = max_chars * 2 // 3
        tail = max_chars - head
        msg["content"] = c[:head] + "\n...[truncated for 8K NPU context]...\n" + c[-tail:]
        return True
    if isinstance(c, list):
        changed = False
        for part in c:
            if isinstance(part, dict) and isinstance(part.get("text"), str) and len(part["text"]) > max_chars:
                t = part["text"]
                head = max_chars * 2 // 3
                tail = max_chars - head
                part["text"] = t[:head] + "\n...[truncated for 8K NPU context]...\n" + t[-tail:]
                changed = True
        return changed
    return False


def _drop_oldest_turn_unit(non_sys: list[dict], start_idx: int) -> int:
    """Drop one coherent message unit at start_idx (if an assistant message has tool_calls,
    also drop its contiguous tool result messages so OpenAI tool-call pairing stays valid)."""
    if start_idx >= len(non_sys):
        return 0
    first = non_sys[start_idx]
    removed = 1
    if isinstance(first, dict) and first.get("role") == "assistant" and first.get("tool_calls"):
        while start_idx + removed < len(non_sys):
            nxt = non_sys[start_idx + removed]
            if isinstance(nxt, dict) and nxt.get("role") in ("tool", "toolResult"):
                removed += 1
            else:
                break
    del non_sys[start_idx : start_idx + removed]
    return removed


def trim_messages_to_budget(messages: list, max_chars: int) -> tuple[list, bool]:
    """Deterministically keep [system] + [initial user goal] + [most recent coherent tool/assistant turns]
    under max_chars so multi-step Pi / OpenCode missions never hit 8192-token HTTP 400."""
    changed = False
    sys_msgs = []
    idx = 0
    while idx < len(messages) and isinstance(messages[idx], dict) and messages[idx].get("role") in ("system", "developer"):
        sys_msgs.append(messages[idx])
        idx += 1
    non_sys = [json.loads(json.dumps(m)) for m in messages[idx:] if isinstance(m, dict)]

    # 1. Cap oversized individual tool outputs / messages first (preserve latest user message more generously)
    for i, m in enumerate(non_sys):
        cap = MAX_SINGLE_MSG_CHARS * 2 if (i == len(non_sys) - 1 and m.get("role") == "user") else MAX_SINGLE_MSG_CHARS
        if _truncate_msg_content(m, cap):
            changed = True

    def total_chars() -> int:
        return sum(_msg_char_len(m) for m in sys_msgs) + sum(_msg_char_len(m) for m in non_sys)

    # 2. Drop oldest middle turns while keeping the first user prompt (index 0) and at least the last 2 messages
    pin_first_user = 1 if (non_sys and non_sys[0].get("role") == "user") else 0
    while total_chars() > max_chars and len(non_sys) > pin_first_user + 2:
        if _drop_oldest_turn_unit(non_sys, pin_first_user) == 0:
            break
        changed = True

    # 3. If still over budget (e.g. huge single prompt), tighten per-message caps
    if total_chars() > max_chars:
        for m in non_sys:
            if _truncate_msg_content(m, 2000):
                changed = True

    return sys_msgs + non_sys, changed


def compact_opencode_payload(body: bytes, force_budget_chars: int | None = None) -> bytes:
    """Keep OpenCode and Pi requests well inside -c 8192 so context never overflows."""
    try:
        payload = json.loads(body)
    except Exception:
        return body
    changed = False
    msgs = payload.get("messages")
    if isinstance(msgs, list):
        sys_len = sum(
            _msg_char_len(m)
            for m in msgs
            if isinstance(m, dict) and m.get("role") in ("system", "developer")
        )
        # Compact oversized OpenCode / Pi system prompts (>1800 chars) to preserve 8K KV budget
        if sys_len > 1800:
            non_sys = [m for m in msgs if not (isinstance(m, dict) and m.get("role") in ("system", "developer"))]
            msgs = [{"role": "system", "content": COMPACT_SYSTEM_PROMPT}] + non_sys
            payload["messages"] = msgs
            changed = True
    tools = payload.get("tools")
    if isinstance(tools, list) and len(tools) > 4:
        kept = []
        for t in tools:
            fn = t.get("function") if isinstance(t, dict) else None
            name = str((fn or {}).get("name", "")).lower()
            if any(k == name or name.endswith("_" + k) for k in CORE_TOOLS):
                t_copy = json.loads(json.dumps(t))
                if isinstance(t_copy.get("function"), dict) and isinstance(t_copy["function"].get("description"), str):
                    t_copy["function"]["description"] = t_copy["function"]["description"][:160]
                kept.append(t_copy)
        if kept:
            payload["tools"] = kept
            changed = True
    elif isinstance(tools, list):
        # Even when <= 4 tools (e.g. Pi's 4 core tools), trim verbose multi-KB tool descriptions
        for t in tools:
            fn = t.get("function") if isinstance(t, dict) else None
            if isinstance(fn, dict) and isinstance(fn.get("description"), str) and len(fn["description"]) > 220:
                fn["description"] = fn["description"][:220]
                changed = True

    tools_chars = len(json.dumps(payload.get("tools") or [], separators=(",", ":")))
    budget = (force_budget_chars if force_budget_chars is not None else MAX_PROMPT_CHARS) - tools_chars
    if isinstance(payload.get("messages"), list):
        trimmed_msgs, msg_trimmed = trim_messages_to_budget(payload["messages"], max(4000, budget))
        if msg_trimmed:
            payload["messages"] = trimmed_msgs
            changed = True

    # Scale max_tokens dynamically so prompt + completion stays within 8192 tokens
    est_prompt_tokens = (tools_chars + sum(_msg_char_len(m) for m in (payload.get("messages") or []))) // 3 + 256
    safe_max_out = max(256, min(1536, MAX_CONTEXT_TOKENS - est_prompt_tokens))
    for mk in ("max_tokens", "max_completion_tokens"):
        mv = payload.get(mk)
        if isinstance(mv, int) and mv > safe_max_out:
            payload[mk] = safe_max_out
            changed = True
    if "max_tokens" not in payload and "max_completion_tokens" not in payload:
        payload["max_tokens"] = min(1024, safe_max_out)
        changed = True
    # Anti-loop small repetition penalty when caller leaves frequency/presence penalty unset
    if "presence_penalty" not in payload and "repeat_penalty" not in payload:
        payload["presence_penalty"] = 0.15
        changed = True
    ctk = payload.get("chat_template_kwargs")
    if not (isinstance(ctk, dict) and ctk.get("enable_thinking") is True):
        if payload.pop("reasoning_effort", None) is not None:
            changed = True
        new_ctk = dict(ctk) if isinstance(ctk, dict) else {}
        if new_ctk.get("enable_thinking") is not False:
            new_ctk["enable_thinking"] = False
            payload["chat_template_kwargs"] = new_ctk
            changed = True
    if not changed:
        return body
    new_body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    log(f"compacted payload: {len(body)} -> {len(new_body)} bytes (est_prompt_tok~{est_prompt_tokens}, max_out={safe_max_out})")
    return new_body


def _extract_plain_text(content: object) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict) and isinstance(item.get("text"), str):
                parts.append(item["text"])
            elif isinstance(item, str):
                parts.append(item)
        return "\n".join(parts)
    return ""


def is_ephemeral_title_request(body: bytes) -> bool:
    """Detect OpenCode's background session-title helper (never Pi's <conversation> compaction call!)
    so short title requests return in <5 ms without evicting slot 0's agent KV prefix cache."""
    if len(body) >= 4500:
        return False
    try:
        payload = json.loads(body)
    except Exception:
        return False
    if payload.get("tools"):
        return False
    messages = payload.get("messages")
    if not isinstance(messages, list) or not messages:
        return False
    joined = "\n".join(
        _extract_plain_text(m.get("content", "")) for m in messages if isinstance(m, dict)
    ).lower()
    if "<conversation>" in joined or "compaction" in joined or "handoff" in joined:
        return False
    return "title" in joined and ("50 char" in joined or "brief" in joined or "concise" in joined or "generator" in joined)


def synthesize_title_from_messages(body: bytes) -> str:
    try:
        payload = json.loads(body)
        for m in reversed(payload.get("messages") or []):
            if isinstance(m, dict) and m.get("role") == "user":
                txt = _extract_plain_text(m.get("content", "")).strip()
                lines = [
                    ln.strip()
                    for ln in txt.splitlines()
                    if ln.strip() and not ln.strip().startswith("<") and not ln.strip().startswith("[")
                ]
                cand = (lines[-1] if lines else txt)[:48].strip()
                if cand:
                    return cand
    except Exception:
        pass
    return "Local NPU Session"


def extract_prefix_hash(body: bytes) -> tuple[str | None, int]:
    """Compute a stable SHA-256 hash over the static system prompt + tools schema."""
    try:
        payload = json.loads(body)
    except Exception:
        return None, 0
    messages = payload.get("messages")
    if not isinstance(messages, list):
        return None, 0
    sys_parts = []
    for m in messages:
        if isinstance(m, dict) and m.get("role") in ("system", "developer"):
            sys_parts.append(m.get("content", ""))
        else:
            break
    tools = payload.get("tools")
    key_obj = {"system": sys_parts, "tools": tools, "ctk": payload.get("chat_template_kwargs"), "v": 2}
    raw = json.dumps(key_obj, sort_keys=True, separators=(",", ":")).encode("utf-8")
    if len(raw) < MIN_CACHE_PREFIX_BYTES:
        return None, len(raw)
    return hashlib.sha256(raw).hexdigest()[:16], len(raw)


def slot_action(action: str, filename: str, timeout: float = 30.0) -> tuple[bool, float]:
    t0 = time.monotonic()
    try:
        conn = http.client.HTTPConnection("127.0.0.1", BACKEND_PORT, timeout=timeout)
        body = json.dumps({"filename": filename}).encode("utf-8")
        conn.request(
            "POST",
            f"/slots/0?action={action}",
            body=body,
            headers={"Content-Type": "application/json", "Content-Length": str(len(body))},
        )
        resp = conn.getresponse()
        resp.read()
        conn.close()
        return resp.status == 200, (time.monotonic() - t0) * 1000.0
    except Exception as e:
        log(f"slot {action} ({filename}) failed: {e}")
        return False, (time.monotonic() - t0) * 1000.0


def maybe_restore_prefix(prefix_hash: str) -> None:
    global slot_loaded_hash
    if not prefix_hash:
        return
    cache_file = os.path.join(CACHE_DIR, f"{prefix_hash}.bin")
    if not os.path.isfile(cache_file):
        return
    with slot_lock:
        if slot_loaded_hash == prefix_hash:
            return
        ok, ms = slot_action("restore", f"{prefix_hash}.bin")
        if ok:
            slot_loaded_hash = prefix_hash
            log(f"restored UFS prompt state {prefix_hash}.bin in {ms:.0f} ms")


def maybe_save_prefix(prefix_hash: str) -> None:
    global slot_loaded_hash
    if not prefix_hash:
        return
    os.makedirs(CACHE_DIR, exist_ok=True)
    cache_file = os.path.join(CACHE_DIR, f"{prefix_hash}.bin")
    if os.path.isfile(cache_file):
        return
    with slot_lock:
        if os.path.isfile(cache_file):
            return
        ok, ms = slot_action("save", f"{prefix_hash}.bin", timeout=60.0)
        if ok:
            slot_loaded_hash = prefix_hash
            size_mb = os.path.getsize(cache_file) / (1024 * 1024) if os.path.isfile(cache_file) else 0.0
            log(f"saved UFS prompt state {prefix_hash}.bin ({size_mb:.1f} MiB) in {ms:.0f} ms")


def watchdog() -> None:
    while True:
        time.sleep(10)
        batt = read_batt_c()
        with lock:
            if batt >= MAX_BATT_TEMP_C and state in ("ready", "starting"):
                stop_backend("thermal_paused")
                log(f"thermal pause at {batt:.1f}C")
                continue
            if active_reqs == 0 and state == "ready" and (time.monotonic() - last_activity) >= IDLE_TIMEOUT:
                stop_backend("idle")
                log(f"idle unload after {IDLE_TIMEOUT}s")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code: int, obj: dict):
        body = json.dumps(obj).encode()
        try:
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _proxy(self, method: str):
        global active_reqs, last_activity, phase, live_tok_s, last_tok_s, last_ttft_ms, tokens_generated, slot_loaded_hash
        if self.path == "/health":
            self._send_json(
                200,
                {
                    "status": "ok",
                    "state": state,
                    "phase": phase,
                    "backend": BACKEND_VERSION,
                    "model": "qwen4-35b-a3b-tri",
                    "thermal_tier": thermal_tier,
                    "mode": MODE,
                    "batt_c": read_batt_c(),
                    "soc_c": read_soc_c(),
                    "tok_s": round(live_tok_s, 2),
                    "last_tok_s": round(last_tok_s, 2),
                    "last_ttft_ms": round(last_ttft_ms, 1),
                    "last_wake_ms": round(last_wake_ms, 1),
                    "tokens_generated": tokens_generated,
                    "slot_loaded_hash": slot_loaded_hash,
                },
            )
            return
        if self.path == "/v1/models" and method == "GET":
            self._send_json(
                200,
                {
                    "object": "list",
                    "data": [
                        {
                            "id": "qwen4-35b-a3b-tri",
                            "object": "model",
                            "owned_by": "bonsai-local",
                        },
                    ],
                },
            )
            return
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length) if length > 0 else b""
        hdrs = {
            k: v
            for k, v in self.headers.items()
            if k.lower() not in ("host", "connection", "transfer-encoding")
        }

        prefix_hash = None
        if method == "POST" and self.path.startswith("/v1/chat/completions") and body:
            if is_ephemeral_title_request(body):
                title = synthesize_title_from_messages(body)
                stream = False
                try:
                    stream = bool(json.loads(body).get("stream"))
                except Exception:
                    pass
                log(f"served instant local title '{title}' (preserved slot-0 KV cache)")
                if stream:
                    cid = f"chatcmpl-title-{int(time.time())}"
                    sse = (
                        "data: "
                        + json.dumps(
                            {
                                "id": cid,
                                "object": "chat.completion.chunk",
                                "created": int(time.time()),
                                "model": "qwen4-35b-a3b-tri",
                                "choices": [
                                    {
                                        "index": 0,
                                        "delta": {"role": "assistant", "content": title},
                                        "finish_reason": None,
                                    }
                                ],
                            }
                        )
                        + "\n\ndata: "
                        + json.dumps(
                            {
                                "id": cid,
                                "object": "chat.completion.chunk",
                                "created": int(time.time()),
                                "model": "qwen4-35b-a3b-tri",
                                "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                            }
                        )
                        + "\n\ndata: [DONE]\n\n"
                    ).encode("utf-8")
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Content-Length", str(len(sse)))
                    self.end_headers()
                    self.wfile.write(sse)
                    return
                self._send_json(
                    200,
                    {
                        "id": f"chatcmpl-title-{int(time.time())}",
                        "object": "chat.completion",
                        "created": int(time.time()),
                        "model": "qwen4-35b-a3b-tri",
                        "choices": [
                            {
                                "index": 0,
                                "message": {"role": "assistant", "content": title},
                                "finish_reason": "stop",
                            }
                        ],
                        "usage": {"prompt_tokens": 16, "completion_tokens": 6, "total_tokens": 22},
                    },
                )
                return
            body = compact_opencode_payload(body)
            hdrs["Content-Length"] = str(len(body))
            prefix_hash, _ = extract_prefix_hash(body)

        # Serialize wake + slot-0 prefix restore + inference against the single-slot (`-np 1`) NPU backend
        # so OpenCode's concurrent title-generation request never double-wakes or races on slot 0.
        with backend_req_lock:
            ok, msg = ensure_awake()
            if not ok:
                self._send_json(503, {"error": {"message": msg, "type": "bonsai_unavailable"}})
                return
            if method == "POST" and self.path.startswith("/v1/chat/completions"):
                if prefix_hash:
                    maybe_restore_prefix(prefix_hash)
                else:
                    # Non-cached short request (e.g. title prompt) will overwrite slot 0's KV prefix
                    with slot_lock:
                        slot_loaded_hash = None

            with lock:
                active_reqs += 1
                last_activity = time.monotonic()
                phase = "prefill"
                live_tok_s = 0.0
                tokens_generated = 0
                regulate_thermal(True)
            req_t0 = time.monotonic()
            first_token_logged = False
            last_therm = req_t0
            tok_times: list[float] = []
            tok_count = 0
            resp_status = 0
            try:
                conn = http.client.HTTPConnection("127.0.0.1", BACKEND_PORT, timeout=600)
                conn.request(method, self.path, body=body, headers=hdrs)
                resp = conn.getresponse()
                resp_status = resp.status
                # Safety net: if backend still returns HTTP 400 exceed_context_size_error,
                # transparently re-compact to a strict 11,500-char sliding window and retry once!
                if resp_status == 400 and method == "POST" and self.path.startswith("/v1/chat/completions"):
                    err_body = resp.read()
                    conn.close()
                    if b"exceed_context_size_error" in err_body or b"exceeds the available context" in err_body:
                        log(f"caught 400 context overflow ({err_body[:160]!r}); re-trimming to 11500 chars and retrying")
                        body = compact_opencode_payload(body, force_budget_chars=11500)
                        hdrs["Content-Length"] = str(len(body))
                        conn = http.client.HTTPConnection("127.0.0.1", BACKEND_PORT, timeout=600)
                        conn.request(method, self.path, body=body, headers=hdrs)
                        resp = conn.getresponse()
                        resp_status = resp.status
                    else:
                        log(f"backend HTTP 400: {err_body[:240]!r}")
                        self.send_response(400)
                        self.send_header("Content-Type", "application/json")
                        self.send_header("Content-Length", str(len(err_body)))
                        self.send_header("Connection", "close")
                        self.end_headers()
                        self.wfile.write(err_body)
                        return
                self.send_response(resp.status)
                is_chunked = False
                is_sse = False
                for k, v in resp.getheaders():
                    kl = k.lower()
                    if kl in ("connection", "keep-alive"):
                        continue
                    if kl == "transfer-encoding" and "chunked" in v.lower():
                        is_chunked = True
                    if kl == "content-type" and "text/event-stream" in v.lower():
                        is_sse = True
                    self.send_header(k, v)
                self.send_header("X-Accel-Buffering", "no")
                self.send_header("Connection", "close")
                self.end_headers()
                while True:
                    chunk = resp.readline() if is_sse else resp.read(4096)
                    if not chunk:
                        break
                    if is_chunked:
                        self.wfile.write(f"{len(chunk):x}\r\n".encode() + chunk + b"\r\n")
                    else:
                        self.wfile.write(chunk)
                    self.wfile.flush()
                    now = time.monotonic()
                    n_sse = chunk.count(b"data: {")
                    if resp_status == 200 and not first_token_logged and (n_sse > 0 or (not is_sse and len(chunk) > 0)):
                        first_token_logged = True
                        with lock:
                            last_ttft_ms = (now - req_t0) * 1000.0
                        log(f"first token delivered in {last_ttft_ms:.0f} ms (wake={last_wake_ms:.0f} ms)")
                    elif resp_status != 200 and not first_token_logged and len(chunk) > 0:
                        first_token_logged = True
                        log(f"backend HTTP {resp_status}: {chunk[:240]!r}")
                    if n_sse > 0:
                        for _ in range(n_sse):
                            tok_times.append(now)
                        tok_count += n_sse
                        # Rolling 2.5s window (min 0.5s span to avoid burst spikes)
                        cutoff = now - 2.5
                        while tok_times and tok_times[0] < cutoff:
                            tok_times.pop(0)
                        span = max(now - tok_times[0], 0.5) if len(tok_times) > 1 else 0.5
                        rate = len(tok_times) / span
                        with lock:
                            phase = "decoding"
                            tokens_generated = tok_count
                            live_tok_s = rate
                            last_tok_s = rate
                    with lock:
                        last_activity = now
                        if now - last_therm >= 1.0:
                            regulate_thermal(True)
                            last_therm = now
                if is_chunked:
                    self.wfile.write(b"0\r\n\r\n")
                    self.wfile.flush()
                conn.close()
            except Exception as e:
                try:
                    self._send_json(502, {"error": {"message": str(e)}})
                except Exception:
                    pass
            finally:
                with lock:
                    active_reqs = max(0, active_reqs - 1)
                    last_activity = time.monotonic()
                    if active_reqs == 0:
                        phase = "idle"
                        live_tok_s = 0.0
                        regulate_thermal(False)
            if prefix_hash and resp_status == 200:
                maybe_save_prefix(prefix_hash)

    def do_GET(self):
        self._proxy("GET")

    def do_POST(self):
        self._proxy("POST")


if __name__ == "__main__":
    os.makedirs(CACHE_DIR, exist_ok=True)
    threading.Thread(target=watchdog, daemon=True).start()
    srv = ThreadingHTTPServer(("127.0.0.1", LISTEN_PORT), Handler)
    log(
        f"listening on 127.0.0.1:{LISTEN_PORT} -> 127.0.0.1:{BACKEND_PORT} "
        f"(mode={MODE}, idle={IDLE_TIMEOUT}s, max_batt={MAX_BATT_TEMP_C}C, cache={CACHE_DIR})"
    )
    srv.serve_forever()
