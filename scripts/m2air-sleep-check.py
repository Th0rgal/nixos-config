"""Read-only J413 sleep preflight. Never install firmware or request sleep."""
import json
from pathlib import Path
import re


def stage2_info(tree, boot, image):
    # The live tree describes the last boot. The ESP can change afterwards.
    try:
        version = (tree / "chosen/asahi,m1n1-stage2-version").read_bytes().rstrip(b"\0")
    except OSError:
        version = b""
    live = version.decode("ascii") if re.fullmatch(rb"[A-Za-z0-9._+-]{1,48}", version) else None
    markers = set(re.findall(rb"##aura_ver##([A-Za-z0-9._+-]{1,48})\x00", image))
    packaged = markers.pop().decode("ascii") if len(markers) == 1 else None
    embedded = {}
    for dtb in (boot / "dtbs/apple").glob("t8112-j413*.dtb"):
        data = dtb.read_bytes()
        embedded[dtb.name] = bool(data) and data in image
    return dict(live_stage2=live, packaged_stage2=packaged,
                stage2_version_mismatch=live != packaged if live and packaged else None,
                packaged_stage2_contains_dtb=embedded)


def check(root):
    tree = root / "sys/firmware/devicetree/base"
    compat = b"apple,t8112-sleep"
    if b"apple,j413" not in (tree / "compatible").read_bytes().split(b"\0"):
        raise ValueError("This preflight is specific to J413")
    nodes = [p.parent for p in tree.rglob("compatible")
             if compat in p.read_bytes().split(b"\0")]
    enabled = any(not (p / "status").exists() or
                  (p / "status").read_bytes().rstrip(b"\0") in (b"ok", b"okay") for p in nodes)
    boot = root / "run/booted-system"
    variants = {p.name: compat + b"\0" in p.read_bytes()
                for p in (boot / "dtbs/apple").glob("t8112-j413*.dtb")}
    driver = root / "sys/bus/platform/drivers/apple-sleep"
    bound = any(p.is_symlink() and p.name != "module" for p in driver.glob("*"))
    modes = (root / "sys/power/mem_sleep").read_text().strip()
    result = dict(packaged_sleep=variants, live_node=bool(nodes), live_enabled=enabled,
                  driver_bound=bound, mem_sleep=modes, deep_available="deep" in modes,
                  missing_live_node=any(variants.values()) and not nodes)
    # Compare only when the booted generation provides a verified installer.
    # Do not execute it or source shell text.
    result["esp_matches_packaged_stage2"] = None
    installer = boot / "sw/bin/omarchnix-install-stage2"
    if installer.is_file():
        match = re.search(r'^stage2_dir="(/nix/store/[a-z0-9]+-omarchnix-aurora-stage2)"$',
                          installer.read_text(), re.M)
        if match:
            try:
                image = (root / match[1][1:] / "boot.bin").read_bytes()
                result.update(stage2_info(tree, boot, image))
                result["esp_matches_packaged_stage2"] = (root / "boot/m1n1/boot.bin").read_bytes() == image
            except OSError:
                pass
    return result


if __name__ == "__main__":
    print(json.dumps(check(Path("/")), indent=2))
