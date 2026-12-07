#!/usr/bin/env python3
"""
Tự động sinh / cập nhật tệp dist-flutter/version.json từ pubspec.yaml và các gói cài đặt
đã đóng gói trong dist-flutter/, sẵn sàng kéo thả lên Google Drive phát hành tự động.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import sys
from pathlib import Path

DEFAULT_DRIVE_FOLDER_URL = (
    "https://drive.google.com/drive/folders/1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng?usp=sharing"
)


def parse_pubspec_version(pubspec_path: Path) -> tuple[str, int]:
    text = pubspec_path.read_text(encoding="utf-8")
    match = re.search(r"^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?", text, re.MULTILINE)
    if not match:
        raise ValueError(f"Không tìm thấy dòng 'version: X.Y.Z+B' trong {pubspec_path}")
    version = match.group(1)
    build_number = int(match.group(2) or "1")
    return version, build_number


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def classify_dist_asset(file_name: str, version: str) -> str | None:
    low = file_name.lower()
    if low.endswith(".apk") and ("nguoi-dan-duong" in low or "smartautoclicker" in low):
        return "android_clicker_apk"
    ver_low = version.lower()
    if ver_low not in low:
        return None
    if low.endswith(".exe"):
        return "windows_setup"
    if low.endswith(".zip") and ("win" in low or "portable" in low):
        return "windows_portable"
    if low.endswith(".deb"):
        return "linux_deb"
    if low.endswith(".tar.gz") or low.endswith(".tgz"):
        return "linux_tar"
    if low.endswith(".dmg"):
        return "macos_dmg"
    if low.endswith(".zip") and ("mac" in low or "darwin" in low):
        return "macos_zip"
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description="Sinh tệp dist-flutter/version.json từ pubspec.yaml")
    parser.add_argument("--app-dir", default=str(Path(__file__).resolve().parent.parent))
    parser.add_argument("--dist-dir", default=None)
    parser.add_argument("--notes", default=None, help="Ghi chú thay đổi cho bản phát hành")
    parser.add_argument("--mandatory", action="store_true", help="Đánh dấu cập nhật bắt buộc")
    parser.add_argument("--drive-url", default=DEFAULT_DRIVE_FOLDER_URL)
    args = parser.parse_args()

    app_dir = Path(args.app_dir).resolve()
    dist_dir = Path(args.dist_dir).resolve() if args.dist_dir else (app_dir / "dist-flutter")
    pubspec_path = app_dir / "pubspec.yaml"

    version, build_number = parse_pubspec_version(pubspec_path)
    dist_dir.mkdir(parents=True, exist_ok=True)
    manifest_path = dist_dir / "version.json"

    existing: dict = {}
    if manifest_path.exists():
        try:
            loaded = json.loads(manifest_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict) and loaded.get("version") == version:
                existing = loaded
        except Exception:
            existing = {}

    assets: dict[str, dict] = {}
    if isinstance(existing.get("assets"), dict):
        assets.update(existing["assets"])

    for item in sorted(dist_dir.iterdir()):
        if not item.is_file():
            continue
        key = classify_dist_asset(item.name, version)
        if not key:
            continue
        assets[key] = {
            "fileName": item.name,
            "sha256": sha256_file(item),
            "sizeBytes": item.stat().st_size,
        }

    # Đưa thêm APK Người dẫn đường (assets/apk/*.apk) vào manifest nếu chưa có trong dist-flutter/
    apk_dir = app_dir / "assets" / "apk"
    if "android_clicker_apk" not in assets and apk_dir.is_dir():
        for apk_item in sorted(apk_dir.iterdir()):
            if apk_item.is_file() and apk_item.name.lower().endswith(".apk"):
                assets["android_clicker_apk"] = {
                    "fileName": apk_item.name,
                    "sha256": sha256_file(apk_item),
                    "sizeBytes": apk_item.stat().st_size,
                }
                break

    notes = args.notes
    if not notes:
        notes = existing.get("notes") or f"Phiên bản v{version} (build {build_number}) cho Diễn viên MXH."

    manifest = {
        "version": version,
        "buildNumber": build_number,
        "releaseDate": dt.date.today().isoformat(),
        "mandatory": bool(args.mandatory or existing.get("mandatory", False)),
        "notes": notes,
        "driveFolderUrl": args.drive_url,
        "assets": assets,
    }

    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"[OK] Đã tạo/cập nhật manifest phát hành: {manifest_path}")
    print(f"     Phiên bản: v{version}+{build_number} | Tổng số gói nhận diện: {len(assets)}")
    for k, v in assets.items():
        print(f"     - {k}: {v['fileName']} (sha256: {v['sha256'][:16]}...)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
