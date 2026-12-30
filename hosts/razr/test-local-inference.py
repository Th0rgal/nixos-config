"""Offline regression checks for the model selected by the Razr generation."""
import json
from pathlib import Path
import runpy
import tempfile
from unittest.mock import patch

modules = Path(__file__).resolve().parents[2] / "home/modules"
marker = Path("/etc/sidesystem/lean-infer")
is_file = Path.is_file


def sync(home, enabled):
    def exists(path):
        return enabled if path == marker else is_file(path)

    with patch.object(Path, "home", return_value=home), patch.object(Path, "is_file", exists), \
         patch("socket.gethostname", return_value="razr"), \
         patch("urllib.request.urlopen", side_effect=AssertionError("expected offline sync")):
        for app in ("pi", "opencode"):
            runpy.run_path(str(modules / f"{app}-orbrouter-sync.py"))


with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp)
    settings = home / ".pi/agent/settings.json"
    for enabled in (False, True, True, False):
        sync(home, enabled)
        model = "qwen4-35b-a3b-heretic-v3" if enabled else "qwen4-35b-a3b-tri"
        pi = json.loads((settings.parent / "models.json").read_text())
        oc = json.loads((home / ".config/opencode/opencode.json").read_text())
        assert pi["providers"]["bonsai-local"]["models"][0]["id"] == model
        assert json.loads(settings.read_text())["defaultModel"] == model
        assert oc["model"] == f"bonsai-local/{model}"
        assert model in oc["providers"]["bonsai-local"]["models"]
    settings.write_text(json.dumps({"defaultProvider": "orb", "defaultModel": "builtin/smart"}))
    sync(home, True)
    assert json.loads(settings.read_text())["defaultModel"] == "builtin/smart"
print("Razr local model selection and rollback passed")
