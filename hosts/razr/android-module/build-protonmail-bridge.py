#!/usr/bin/env python3
"""Build a tiny unsigned APK (md.thomas.protonmailbridge) with zero aapt2 dependency.

Registers an invisible Activity for ACTION_MAIN + CATEGORY_APP_EMAIL (which Proton Mail
omits from its AndroidManifest.xml) and forwards directly to ch.protonmail.android.
"""
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

RES_STRING_POOL_TYPE = 0x0001
RES_XML_TYPE = 0x0003
RES_XML_START_NAMESPACE_TYPE = 0x0100
RES_XML_END_NAMESPACE_TYPE = 0x0101
RES_XML_START_ELEMENT_TYPE = 0x0102
RES_XML_END_ELEMENT_TYPE = 0x0103
RES_XML_RESOURCE_MAP_TYPE = 0x0180

NO_ENTRY = 0xFFFFFFFF
TYPE_REFERENCE = 0x01
TYPE_STRING = 0x03
TYPE_INT_DEC = 0x10
TYPE_INT_BOOLEAN = 0x12

JAVA_SRC = r"""package md.thomas.protonmailbridge;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;

public final class EmailBridgeActivity extends Activity {
    private static final String PROTON_MAIL = "ch.protonmail.android";
    private static final String GMAIL = "com.google.android.gm";

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Intent launch = getPackageManager().getLaunchIntentForPackage(PROTON_MAIL);
        if (launch == null) {
            launch = getPackageManager().getLaunchIntentForPackage(GMAIL);
        }
        if (launch != null) {
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED);
            startActivity(launch);
        }
        finish();
    }
}
"""


def _pad4(data: bytes) -> bytes:
    rem = len(data) % 4
    return data if rem == 0 else data + b"\x00" * (4 - rem)


def _encode_utf16_len(n: int) -> bytes:
    if n < 0x8000:
        return struct.pack("<H", n)
    return struct.pack("<HH", (n >> 16) | 0x8000, n & 0xFFFF)


def build_string_pool(strings: list[str]) -> bytes:
    offsets = []
    blob = bytearray()
    for s in strings:
        offsets.append(len(blob))
        raw = s.encode("utf-16-le")
        blob.extend(_encode_utf16_len(len(raw) // 2))
        blob.extend(raw)
        blob.extend(b"\x00\x00")
    padded_blob = _pad4(bytes(blob))
    header_size = 28
    strings_start = header_size + 4 * len(strings)
    total_size = strings_start + len(padded_blob)
    header = struct.pack(
        "<HHIIIIII",
        RES_STRING_POOL_TYPE,
        header_size,
        total_size,
        len(strings),
        0,
        0,
        strings_start,
        0,
    )
    return header + struct.pack(f"<{len(offsets)}I", *offsets) + padded_blob


def build_manifest_axml() -> bytes:
    # Android framework attribute resource IDs (must appear first in string pool, in exact order).
    attr_res_ids = [
        ("theme", 0x01010000),
        ("label", 0x01010001),
        ("name", 0x01010003),
        ("exported", 0x01010010),
        ("excludeFromRecents", 0x01010017),
        ("minSdkVersion", 0x0101020C),
        ("versionCode", 0x0101021B),
        ("versionName", 0x0101021C),
        ("noHistory", 0x0101022D),
        ("targetSdkVersion", 0x01010270),
        ("compileSdkVersion", 0x01010572),
        ("compileSdkVersionCodename", 0x01010573),
    ]
    other_strings = [
        "1.0",
        "15",
        "Proton Mail",
        "Proton Mail Bridge",
        "android",
        "http://schemas.android.com/apk/res/android",
        "manifest",
        "uses-sdk",
        "queries",
        "package",
        "application",
        "activity",
        "intent-filter",
        "action",
        "category",
        "md.thomas.protonmailbridge",
        "md.thomas.protonmailbridge.EmailBridgeActivity",
        "ch.protonmail.android",
        "com.google.android.gm",
        "android.intent.action.MAIN",
        "android.intent.category.DEFAULT",
        "android.intent.category.BROWSABLE",
        "android.intent.category.APP_EMAIL",
        "platformBuildVersionCode",
        "platformBuildVersionName",
    ]
    strings = [name for name, _ in attr_res_ids] + other_strings
    idx = {s: i for i, s in enumerate(strings)}

    str_pool = build_string_pool(strings)
    res_ids = [rid for _, rid in attr_res_ids]
    res_map = struct.pack("<HHI", RES_XML_RESOURCE_MAP_TYPE, 8, 8 + 4 * len(res_ids)) + struct.pack(
        f"<{len(res_ids)}I", *res_ids
    )

    ANDROID_NS = idx["http://schemas.android.com/apk/res/android"]
    ANDROID_PREFIX = idx["android"]

    def hdr(chunk_type: int, total_size: int) -> bytes:
        return struct.pack("<HHIII", chunk_type, 16, total_size, 1, NO_ENTRY)

    def start_ns() -> bytes:
        return hdr(RES_XML_START_NAMESPACE_TYPE, 24) + struct.pack("<II", ANDROID_PREFIX, ANDROID_NS)

    def end_ns() -> bytes:
        return hdr(RES_XML_END_NAMESPACE_TYPE, 24) + struct.pack("<II", ANDROID_PREFIX, ANDROID_NS)

    def start_elem(tag: str, attrs: list[tuple[int, str, int, int, int]]) -> bytes:
        blob = bytearray()
        for ns_i, name_s, raw_i, vtype, vdata in attrs:
            blob.extend(struct.pack("<IIIHBBi", ns_i, idx[name_s], raw_i, 8, 0, vtype, vdata))
        total = 16 + 20 + len(blob)
        return (
            hdr(RES_XML_START_ELEMENT_TYPE, total)
            + struct.pack("<IIHHHHHH", NO_ENTRY, idx[tag], 20, 20, len(attrs), 0, 0, 0)
            + bytes(blob)
        )

    def end_elem(tag: str) -> bytes:
        return hdr(RES_XML_END_ELEMENT_TYPE, 24) + struct.pack("<II", NO_ENTRY, idx[tag])

    # @android:style/Theme.NoDisplay = 0x01030055
    THEME_NO_DISPLAY = 0x01030055

    body = b"".join(
        [
            start_ns(),
            start_elem(
                "manifest",
                [
                    (ANDROID_NS, "versionCode", NO_ENTRY, TYPE_INT_DEC, 1),
                    (ANDROID_NS, "versionName", idx["1.0"], TYPE_STRING, idx["1.0"]),
                    (ANDROID_NS, "compileSdkVersion", NO_ENTRY, TYPE_INT_DEC, 35),
                    (ANDROID_NS, "compileSdkVersionCodename", idx["15"], TYPE_STRING, idx["15"]),
                    (NO_ENTRY, "package", idx["md.thomas.protonmailbridge"], TYPE_STRING, idx["md.thomas.protonmailbridge"]),
                    (NO_ENTRY, "platformBuildVersionCode", NO_ENTRY, TYPE_INT_DEC, 35),
                    (NO_ENTRY, "platformBuildVersionName", NO_ENTRY, TYPE_INT_DEC, 15),
                ],
            ),
            start_elem(
                "uses-sdk",
                [
                    (ANDROID_NS, "minSdkVersion", NO_ENTRY, TYPE_INT_DEC, 31),
                    (ANDROID_NS, "targetSdkVersion", NO_ENTRY, TYPE_INT_DEC, 35),
                ],
            ),
            end_elem("uses-sdk"),
            start_elem("queries", []),
            start_elem(
                "package",
                [(ANDROID_NS, "name", idx["ch.protonmail.android"], TYPE_STRING, idx["ch.protonmail.android"])],
            ),
            end_elem("package"),
            start_elem(
                "package",
                [(ANDROID_NS, "name", idx["com.google.android.gm"], TYPE_STRING, idx["com.google.android.gm"])],
            ),
            end_elem("package"),
            end_elem("queries"),
            start_elem(
                "application",
                [(ANDROID_NS, "label", idx["Proton Mail Bridge"], TYPE_STRING, idx["Proton Mail Bridge"])],
            ),
            start_elem(
                "activity",
                [
                    (ANDROID_NS, "theme", NO_ENTRY, TYPE_REFERENCE, THEME_NO_DISPLAY),
                    (ANDROID_NS, "label", idx["Proton Mail"], TYPE_STRING, idx["Proton Mail"]),
                    (ANDROID_NS, "name", idx["md.thomas.protonmailbridge.EmailBridgeActivity"], TYPE_STRING, idx["md.thomas.protonmailbridge.EmailBridgeActivity"]),
                    (ANDROID_NS, "exported", NO_ENTRY, TYPE_INT_BOOLEAN, -1),
                    (ANDROID_NS, "excludeFromRecents", NO_ENTRY, TYPE_INT_BOOLEAN, -1),
                    (ANDROID_NS, "noHistory", NO_ENTRY, TYPE_INT_BOOLEAN, -1),
                ],
            ),
            start_elem("intent-filter", []),
            start_elem(
                "action",
                [(ANDROID_NS, "name", idx["android.intent.action.MAIN"], TYPE_STRING, idx["android.intent.action.MAIN"])],
            ),
            end_elem("action"),
            start_elem(
                "category",
                [(ANDROID_NS, "name", idx["android.intent.category.DEFAULT"], TYPE_STRING, idx["android.intent.category.DEFAULT"])],
            ),
            end_elem("category"),
            start_elem(
                "category",
                [(ANDROID_NS, "name", idx["android.intent.category.BROWSABLE"], TYPE_STRING, idx["android.intent.category.BROWSABLE"])],
            ),
            end_elem("category"),
            start_elem(
                "category",
                [(ANDROID_NS, "name", idx["android.intent.category.APP_EMAIL"], TYPE_STRING, idx["android.intent.category.APP_EMAIL"])],
            ),
            end_elem("category"),
            end_elem("intent-filter"),
            end_elem("activity"),
            end_elem("application"),
            end_elem("manifest"),
            end_ns(),
        ]
    )

    total = 8 + len(str_pool) + len(res_map) + len(body)
    return struct.pack("<HHI", RES_XML_TYPE, 8, total) + str_pool + res_map + body


def main() -> None:
    out_apk = Path(sys.argv[1])
    android_jar = Path("/home/thomas/.local/share/android-sdk-arm64/platforms/android-35/android.jar")
    d8_jar = Path("/home/thomas/.local/share/android-sdk-arm64/build-tools/35.0.0/lib/d8.jar")

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        src_dir = tmp / "src/md/thomas/protonmailbridge"
        cls_dir = tmp / "classes"
        dex_dir = tmp / "dex"
        src_dir.mkdir(parents=True)
        cls_dir.mkdir()
        dex_dir.mkdir()

        java_file = src_dir / "EmailBridgeActivity.java"
        java_file.write_text(JAVA_SRC)

        subprocess.run(
            [
                "javac",
                "--release", "17",
                "-cp", str(android_jar),
                "-d", str(cls_dir),
                str(java_file),
            ],
            check=True,
        )
        subprocess.run(
            [
                "java",
                "-cp", str(d8_jar),
                "com.android.tools.r8.D8",
                "--min-api", "31",
                "--lib", str(android_jar),
                "--output", str(dex_dir),
                str(cls_dir / "md/thomas/protonmailbridge/EmailBridgeActivity.class"),
            ],
            check=True,
        )

        dex_bytes = (dex_dir / "classes.dex").read_bytes()
        manifest_bytes = build_manifest_axml()

        out_apk.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(out_apk, "w") as zf:
            zi_man = zipfile.ZipInfo("AndroidManifest.xml", date_time=(2009, 1, 1, 0, 0, 0))
            zi_man.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi_man, manifest_bytes)

            # Store classes.dex uncompressed & 4-byte aligned (Android 11+ best practice)
            zi_dex = zipfile.ZipInfo("classes.dex", date_time=(2009, 1, 1, 0, 0, 0))
            zi_dex.compress_type = zipfile.ZIP_STORED
            zf.writestr(zi_dex, dex_bytes)

    print(f"Built {out_apk} ({out_apk.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
