import json
import os
import pathlib
import socket
import tempfile
import urllib.request

home = pathlib.Path.home()
cfg_dir = home / ".config" / "opencode"
cfg_dir.mkdir(parents=True, exist_ok=True)
key_file = cfg_dir / "orbrouter.key"
cfg_file = cfg_dir / "opencode.json"

# 1. Provision 0600 proxy key from local Orb connection if missing.
has_valid_key = False
if key_file.is_file() and not key_file.is_symlink():
    try:
        has_valid_key = bool(key_file.read_text(encoding="utf-8").strip())
    except Exception:
        has_valid_key = False
elif key_file.is_symlink():
    key_file.unlink()

if not has_valid_key:
    conn_file = home / ".orb" / "connection.json"
    if conn_file.is_file() and not conn_file.is_symlink():
        try:
            conn = json.loads(conn_file.read_text(encoding="utf-8"))
            api_url = str(conn.get("api_url") or "").rstrip("/")
            token = str(conn.get("token") or "").strip()
            if api_url and token:
                host_label = socket.gethostname() or "nixos"
                req = urllib.request.Request(
                    f"{api_url}/api/proxy-keys",
                    data=json.dumps({"name": f"{host_label}-opencode"}).encode("utf-8"),
                    headers={
                        "Authorization": f"Bearer {token}",
                        "Content-Type": "application/json",
                        "User-Agent": "orb-desktop",
                    },
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=8) as resp:
                    created = json.loads(resp.read())
                raw_key = str(created.get("key") or "").strip()
                if raw_key:
                    fd = os.open(str(key_file), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                    with os.fdopen(fd, "w", encoding="utf-8") as fh:
                        fh.write(raw_key + "\n")
        except Exception:
            pass
if key_file.is_file() and not key_file.is_symlink():
    os.chmod(key_file, 0o600)

# 2. Seed core routing chains and merge live chat models from orbrouter.
seed_models = {
    "builtin/smart": {"name": "Smart Router (builtin/smart)"},
    "builtin/fast": {"name": "Fast Router (builtin/fast)"},
    "builtin/cheap": {"name": "Cheap Router (builtin/cheap)"},
    "builtin/assistant": {"name": "Assistant Router (builtin/assistant)"},
    "google-opus": {"name": "Google Opus 5.5"},
    "google-sonnet": {"name": "Google Sonnet 5.5"},
    "reviewer": {"name": "Reviewer"},
    "reviewer_scout": {"name": "Reviewer Scout"},
    "obliterated": {
        "name": "Obliterated",
        "limit": {"context": 1048576, "output": 32768},
    },
    "private": {"name": "Private (Self-Hosted)"},
}

non_chat_tokens = (
    "embed",
    "whisper",
    "transcribe",
    "-tts",
    "-ocr",
    "moderation",
    "/sam-",
    "-fim-",
    "muse-image-",
    "flash-image",
    "realtime",
)

discovered = {}
if key_file.is_file() and not key_file.is_symlink():
    try:
        proxy_key = key_file.read_text(encoding="utf-8").strip()
        if proxy_key:
            mreq = urllib.request.Request(
                "https://orbrouter.thomas.md/v1/models",
                headers={
                    "Authorization": f"Bearer {proxy_key}",
                    "User-Agent": "opencode/2.2.7",
                },
            )
            with urllib.request.urlopen(mreq, timeout=5) as resp:
                payload = json.loads(resp.read())
            for item in payload.get("data") or []:
                mid = str(item.get("id") or "").strip()
                if not mid:
                    continue
                low = mid.lower()
                if any(tok in low for tok in non_chat_tokens):
                    continue
                base_entry = dict(seed_models.get(mid, {"name": mid}))
                if not base_entry.get("name"):
                    base_entry["name"] = str(item.get("name") or mid)
                ctx_lim = item.get("context_limit")
                out_lim = item.get("output_limit")
                limit_obj = dict(base_entry.get("limit") or {})
                if isinstance(ctx_lim, int) and ctx_lim > 0:
                    limit_obj["context"] = ctx_lim
                if isinstance(out_lim, int) and out_lim > 0:
                    limit_obj["output"] = out_lim
                if limit_obj:
                    base_entry["limit"] = limit_obj
                discovered[mid] = base_entry
    except Exception:
        pass

existing = {}
if cfg_file.exists() and not cfg_file.is_symlink():
    try:
        existing = json.loads(cfg_file.read_text(encoding="utf-8"))
        if not isinstance(existing, dict):
            existing = {}
    except Exception:
        existing = {}
elif cfg_file.is_symlink():
    cfg_file.unlink()

# Drop legacy OpenCode v1 keys that fail OpenCode v2 strict schema validation.
existing.pop("provider", None)
existing.pop("autoupdate", None)

providers_obj = existing.get("providers")
orbrouter_obj = providers_obj.get("orbrouter") if isinstance(providers_obj, dict) else None
prev_models = orbrouter_obj.get("models") if isinstance(orbrouter_obj, dict) else None
merged_models = {}
if isinstance(prev_models, dict):
    merged_models.update(prev_models)
merged_models.update(seed_models)
if discovered:
    merged_models = {**seed_models, **discovered}

existing["$schema"] = "https://opencode.ai/config.json"
existing["update"] = "disable"
hostname = (socket.gethostname() or "").strip().lower()
marker_path = pathlib.Path("/etc/sidesystem/lean-infer")
linfer = hostname == "razr" and marker_path.is_file()
marker_model = ""
if linfer:
    try:
        marker_model = marker_path.read_text(encoding="utf-8").strip()
    except OSError:
        marker_model = ""
local_id = (marker_model or "qwen4-35b-a3b-heretic-v3") if linfer else "qwen4-35b-a3b-tri"
local_name = (
    "Qwen4 35B Heretic-v3 lean-infer"
    if local_id == "qwen4-35b-a3b-heretic-v3"
    else ("Qwen4 35B A3B lean-infer" if linfer else "Qwen4 35B A3B Tri-Engine")
)
local_npu_present = hostname == "razr"
if not local_npu_present:
    try:
        with socket.create_connection(("127.0.0.1", 8090), timeout=0.3):
            local_npu_present = True
    except OSError:
        local_npu_present = False

existing["model"] = f"bonsai-local/{local_id}" if local_npu_present else "orbrouter/builtin/smart"
providers = existing.get("providers")
if not isinstance(providers, dict):
    providers = {}
providers["orbrouter"] = {
    "name": "Orb Router",
    "package": "@opencode/ai/providers/openai-compatible",
    "settings": {
        "baseURL": "https://orbrouter.thomas.md/v1",
        "apiKey": "{file:~/.config/opencode/orbrouter.key}",
    },
    "models": dict(sorted(merged_models.items())),
}
if local_npu_present:
    providers["bonsai-local"] = {
        "name": "Local lean-infer NPU" if linfer else "Local Tri-Engine NPU (Hexagon V79 + Adreno + Oryon)",
        "package": "@opencode/ai/providers/openai-compatible",
        "settings": {
            "baseURL": "http://127.0.0.1:8090/v1",
            "apiKey": "local-npu",
        },
        "models": {
            local_id: {
                "name": f"{local_name} (Local NPU)",
                "limit": {"context": 6144, "output": 1536},
            },
        },
    }
existing["providers"] = providers

fd, tmp_path = tempfile.mkstemp(prefix="opencode.json.", dir=str(cfg_dir))
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(existing, fh, indent=2)
        fh.write("\n")
    os.replace(tmp_path, str(cfg_file))
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
