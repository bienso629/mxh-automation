#!/usr/bin/env python3
"""
Tự động tải các gói cài đặt đã build trong dist-flutter/ và tệp version.json
lên thư mục Google Drive phát hành của Diễn viên MXH (đồng bộ chuẩn xác thực với dự án ai.type).

Hỗ trợ 2 chế độ xác thực (tự động nhận diện theo biến môi trường / GitHub Secrets):
  1. OAuth2 Refresh Token (khuyên dùng cho Google Drive cá nhân / My Drive):
     - GDRIVE_CLIENT_ID
     - GDRIVE_CLIENT_SECRET
     - GDRIVE_REFRESH_TOKEN
  2. Service Account JSON (dùng cho Google Workspace Shared Drive):
     - GDRIVE_SERVICE_ACCOUNT_JSON (hoặc GOOGLE_DRIVE_SERVICE_ACCOUNT_JSON: JSON thô, Base64, hoặc đường dẫn tệp)
     - Hoặc --service-account / GOOGLE_APPLICATION_CREDENTIALS / config/gdrive_service_account.json
  3. OAuth2 cục bộ:
     - config/gdrive_token.json hoặc config/gdrive_client_secret.json

Biến môi trường tùy chọn:
  - GDRIVE_FOLDER_ID (mặc định: 1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng)
  - GDRIVE_KEEP_VERSIONS (mặc định: 1 — giữ N bản mới nhất cho mỗi định dạng gói, tự xóa bản cũ)
"""

from __future__ import annotations

import argparse
import base64
import io
import json
import mimetypes
import os
import re
import sys
from pathlib import Path

from google.auth.transport.requests import Request
from google.oauth2 import service_account
from google.oauth2.credentials import Credentials
from googleapiclient.discovery import build
from googleapiclient.http import MediaFileUpload, MediaIoBaseDownload

# Đảm bảo console Windows (mặc định cp1252) không bị lỗi UnicodeEncodeError khi in log tiếng Việt
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

DEFAULT_FOLDER_ID = "1-q0TufuSBqKLPPz8vj8kfHrXSjB8_Sng"
DEFAULT_KEEP_VERSIONS = 1
SCOPES = ["https://www.googleapis.com/auth/drive"]


def parse_pubspec_version(pubspec_path: Path) -> str:
    text = pubspec_path.read_text(encoding="utf-8")
    match = re.search(r"^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)", text, re.MULTILINE)
    if not match:
        raise ValueError(f"Không tìm thấy dòng version hợp lệ trong {pubspec_path}")
    return match.group(1)


def parse_semver_tuple(name: str) -> tuple[int, int, int] | None:
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", name)
    if not m:
        return None
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def classify_artifact_slot(file_name: str) -> str | None:
    low = file_name.lower()
    if low in ("version.json", "latest.json", "update.json", "update-manifest.json"):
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
    if low.endswith(".apk"):
        return "android_clicker_apk"
    return None


def load_credentials(app_dir: Path, sa_arg: str | None, client_secret_arg: str | None):
    # 1. Ưu tiên OAuth2 Refresh Token (chuẩn ai.type cho Google Drive cá nhân / My Drive)
    client_id = (os.environ.get("GDRIVE_CLIENT_ID") or "").strip()
    client_secret = (os.environ.get("GDRIVE_CLIENT_SECRET") or "").strip()
    refresh_token = (os.environ.get("GDRIVE_REFRESH_TOKEN") or "").strip()
    if client_id and client_secret and refresh_token:
        creds = Credentials(
            token=None,
            refresh_token=refresh_token,
            token_uri="https://oauth2.googleapis.com/token",
            client_id=client_id,
            client_secret=client_secret,
            scopes=SCOPES,
        )
        creds.refresh(Request())
        print("[GDrive] Xác thực thành công bằng OAuth2 Refresh Token (GDRIVE_CLIENT_ID/SECRET/REFRESH_TOKEN).")
        return creds

    # 2. Service Account JSON (dùng cho Google Workspace Shared Drive)
    env_sa = (
        os.environ.get("GDRIVE_SERVICE_ACCOUNT_JSON")
        or os.environ.get("GOOGLE_DRIVE_SERVICE_ACCOUNT_JSON")
        or ""
    ).strip()
    env_gac = (os.environ.get("GOOGLE_APPLICATION_CREDENTIALS") or "").strip()
    local_sa = app_dir / "config" / "gdrive_service_account.json"

    if sa_arg:
        p = Path(sa_arg).expanduser()
        if not p.is_file():
            raise FileNotFoundError(f"Không tìm thấy tệp Service Account: {p}")
        print(f"[GDrive] Xác thực bằng Service Account: {p}")
        return service_account.Credentials.from_service_account_file(str(p), scopes=SCOPES)

    if env_sa:
        if env_sa.startswith("{"):
            info = json.loads(env_sa)
            print(f"[GDrive] Xác thực bằng Service Account ({info.get('client_email', 'env')}).")
            return service_account.Credentials.from_service_account_info(info, scopes=SCOPES)
        p = Path(env_sa).expanduser()
        if p.is_file():
            print(f"[GDrive] Xác thực bằng Service Account: {p}")
            return service_account.Credentials.from_service_account_file(str(p), scopes=SCOPES)
        try:
            decoded = base64.b64decode(env_sa).decode("utf-8").strip()
            if decoded.startswith("{"):
                info = json.loads(decoded)
                print(f"[GDrive] Xác thực bằng Service Account Base64 ({info.get('client_email', 'env')}).")
                return service_account.Credentials.from_service_account_info(info, scopes=SCOPES)
        except Exception:
            pass

    if env_gac and Path(env_gac).is_file():
        return service_account.Credentials.from_service_account_file(env_gac, scopes=SCOPES)

    if local_sa.is_file():
        return service_account.Credentials.from_service_account_file(str(local_sa), scopes=SCOPES)

    # 3. OAuth2 cục bộ lưu tại config/
    token_path = app_dir / "config" / "gdrive_token.json"
    client_secret_path = (
        Path(client_secret_arg).expanduser()
        if client_secret_arg
        else (app_dir / "config" / "gdrive_client_secret.json")
    )

    if token_path.is_file():
        creds = Credentials.from_authorized_user_file(str(token_path), SCOPES)
        if creds and creds.expired and creds.refresh_token:
            creds.refresh(Request())
            token_path.write_text(creds.to_json(), encoding="utf-8")
        if creds and creds.valid:
            return creds

    if client_secret_path.is_file():
        from google_auth_oauthlib.flow import InstalledAppFlow

        flow = InstalledAppFlow.from_client_secrets_file(str(client_secret_path), SCOPES)
        creds = flow.run_local_server(port=0)
        token_path.parent.mkdir(parents=True, exist_ok=True)
        token_path.write_text(creds.to_json(), encoding="utf-8")
        return creds

    raise RuntimeError(
        "Chưa có thông tin xác thực Google Drive để tải tệp lên.\n"
        "Hãy cấu hình giống dự án ai.type theo 1 trong 2 cách:\n"
        "  1. OAuth2 Refresh Token (cho Gmail cá nhân / My Drive):\n"
        "     - GDRIVE_CLIENT_ID\n"
        "     - GDRIVE_CLIENT_SECRET\n"
        "     - GDRIVE_REFRESH_TOKEN\n"
        "  2. Service Account JSON (cho Google Workspace Shared Drive):\n"
        "     - GDRIVE_SERVICE_ACCOUNT_JSON (hoặc đặt tại config/gdrive_service_account.json)."
    )


def list_folder_files(service, folder_id: str) -> list[dict]:
    files: list[dict] = []
    page_token = None
    query = f"'{folder_id}' in parents and trashed = false"
    while True:
        res = (
            service.files()
            .list(
                q=query,
                fields="nextPageToken, files(id, name, size, modifiedTime, mimeType)",
                pageSize=1000,
                pageToken=page_token,
                supportsAllDrives=True,
                includeItemsFromAllDrives=True,
            )
            .execute()
        )
        files.extend(res.get("files", []))
        page_token = res.get("nextPageToken")
        if not page_token:
            break
    return files


def find_existing_file(service, folder_id: str, file_name: str) -> str | None:
    escaped = file_name.replace("\\", "\\\\").replace("'", "\\'")
    query = f"'{folder_id}' in parents and name = '{escaped}' and trashed = false"
    res = (
        service.files()
        .list(
            q=query,
            fields="files(id, name)",
            supportsAllDrives=True,
            includeItemsFromAllDrives=True,
        )
        .execute()
    )
    files = res.get("files", [])
    return files[0]["id"] if files else None


def ensure_public_read_permission(service, file_id: str) -> None:
    try:
        service.permissions().create(
            fileId=file_id,
            body={"role": "reader", "type": "anyone"},
            supportsAllDrives=True,
        ).execute()
    except Exception as e:
        print(f"[CẢNH BÁO] Không đặt được quyền đọc công khai cho {file_id}: {e}")


def download_remote_json(service, file_id: str) -> dict | None:
    try:
        req = service.files().get_media(fileId=file_id, supportsAllDrives=True)
        buf = io.BytesIO()
        downloader = MediaIoBaseDownload(buf, req)
        done = False
        while not done:
            _, done = downloader.next_chunk()
        data = json.loads(buf.getvalue().decode("utf-8-sig"))
        return data if isinstance(data, dict) else None
    except Exception:
        return None


def merge_remote_manifest_if_same_version(service, folder_id: str, local_manifest_path: Path) -> None:
    if not local_manifest_path.is_file():
        return
    remote_id = find_existing_file(service, folder_id, "version.json")
    if not remote_id:
        return
    remote_data = download_remote_json(service, remote_id)
    if not remote_data:
        return
    local_data = json.loads(local_manifest_path.read_text(encoding="utf-8-sig"))
    if remote_data.get("version") != local_data.get("version"):
        return

    merged_assets = {}
    if isinstance(remote_data.get("assets"), dict):
        merged_assets.update(remote_data["assets"])
    if isinstance(local_data.get("assets"), dict):
        merged_assets.update(local_data["assets"])
    local_data["assets"] = merged_assets
    local_manifest_path.write_text(json.dumps(local_data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"[GDrive] Đã gộp assets từ version.json trên Drive (tổng {len(merged_assets)} gói).")


def upload_or_update_file(service, folder_id: str, file_path: Path) -> dict:
    mime_type, _ = mimetypes.guess_type(str(file_path))
    if not mime_type:
        mime_type = "application/json" if file_path.suffix == ".json" else "application/octet-stream"

    media = MediaFileUpload(str(file_path), mimetype=mime_type, resumable=True, chunksize=8 * 1024 * 1024)
    existing_id = find_existing_file(service, folder_id, file_path.name)

    if existing_id:
        request = service.files().update(
            fileId=existing_id,
            media_body=media,
            fields="id, name, webViewLink, size",
            supportsAllDrives=True,
        )
        action = "Cập nhật"
    else:
        metadata = {"name": file_path.name, "parents": [folder_id]}
        request = service.files().create(
            body=metadata,
            media_body=media,
            fields="id, name, webViewLink, size",
            supportsAllDrives=True,
        )
        action = "Tải mới"

    response = None
    while response is None:
        status, response = request.next_chunk()
        if status:
            pct = int(status.progress() * 100)
            print(f"  [{action}] {file_path.name}: {pct}%", flush=True)

    ensure_public_read_permission(service, response["id"])
    print(f"[OK] {action} xong {response['name']} -> {response.get('webViewLink', response['id'])}")
    return response


def prune_old_versions(
    service,
    folder_id: str,
    keep_versions: int,
    allowed_slots: set[str],
    protected_ids: set[str],
) -> None:
    if keep_versions < 1 or not allowed_slots:
        return
    all_files = list_folder_files(service, folder_id)
    by_slot: dict[str, list[dict]] = {}
    for f in all_files:
        if f.get("mimeType") == "application/vnd.google-apps.folder":
            continue
        slot = classify_artifact_slot(f.get("name", ""))
        if not slot or slot not in allowed_slots:
            continue
        ver = parse_semver_tuple(f.get("name", ""))
        if not ver:
            continue
        by_slot.setdefault(slot, []).append({**f, "_ver": ver})

    for slot, items in by_slot.items():
        items.sort(
            key=lambda x: (
                x["_ver"],
                1 if x["id"] in protected_ids else 0,
                x.get("modifiedTime", ""),
            ),
            reverse=True,
        )
        kept_vers: set[tuple[int, int, int]] = set()
        seen_vers: set[tuple[int, int, int]] = set()
        for item in items:
            v = item["_ver"]
            is_prot = item["id"] in protected_ids
            if v not in kept_vers and len(kept_vers) < keep_versions:
                kept_vers.add(v)
            if is_prot:
                kept_vers.add(v)
                seen_vers.add(v)
                continue
            if v in kept_vers and v not in seen_vers:
                seen_vers.add(v)
                continue
            try:
                service.files().delete(fileId=item["id"], supportsAllDrives=True).execute()
                print(f"[GDrive] Đã xóa bản cũ [{slot}]: {item['name']}")
            except Exception:
                try:
                    service.files().update(
                        fileId=item["id"],
                        body={"trashed": True},
                        supportsAllDrives=True,
                    ).execute()
                    print(f"[GDrive] Đã chuyển vào thùng rác bản cũ [{slot}]: {item['name']}")
                except Exception as e:
                    print(f"[CẢNH BÁO] Không xóa được bản cũ {item['name']}: {e}")


def collect_release_files(dist_dir: Path, version: str) -> list[Path]:
    selected: list[Path] = []
    allowed_exts = (".deb", ".tar.gz", ".tgz", ".exe", ".zip", ".dmg")
    for p in sorted(dist_dir.iterdir()):
        if not p.is_file():
            continue
        low = p.name.lower()
        if low.endswith(".apk") and ("nguoi-dan-duong" in low or "smartautoclicker" in low):
            selected.append(p)
            continue
        if version.lower() in low and any(low.endswith(ext) for ext in allowed_exts):
            selected.append(p)
    manifest = dist_dir / "version.json"
    if manifest.is_file():
        selected.append(manifest)
    return selected


def main() -> int:
    parser = argparse.ArgumentParser(description="Tải bản build Diễn viên MXH lên Google Drive")
    parser.add_argument("--app-dir", default=str(Path(__file__).resolve().parent.parent))
    parser.add_argument("--dist-dir", default=None)
    parser.add_argument(
        "--folder-id",
        default=(
            (os.environ.get("GDRIVE_FOLDER_ID") or "").strip()
            or (os.environ.get("GOOGLE_DRIVE_FOLDER_ID") or "").strip()
            or DEFAULT_FOLDER_ID
        ),
    )
    parser.add_argument("--service-account", default=None, help="Đường dẫn tệp Service Account JSON")
    parser.add_argument("--client-secret", default=None, help="Đường dẫn tệp OAuth client_secret.json")
    parser.add_argument(
        "--keep",
        type=int,
        default=int((os.environ.get("GDRIVE_KEEP_VERSIONS") or "").strip() or DEFAULT_KEEP_VERSIONS),
    )
    parser.add_argument("--no-prune", action="store_true", help="Không tự xóa phiên bản cũ trên Drive")
    parser.add_argument("--files", nargs="*", help="Danh sách tệp cụ thể cần tải lên")
    args = parser.parse_args()

    app_dir = Path(args.app_dir).resolve()
    dist_dir = Path(args.dist_dir).resolve() if args.dist_dir else (app_dir / "dist-flutter")
    version = parse_pubspec_version(app_dir / "pubspec.yaml")

    if args.files:
        files_to_upload = [Path(f).resolve() for f in args.files]
    else:
        files_to_upload = collect_release_files(dist_dir, version)

    if not files_to_upload:
        print(f"[LỖI] Không tìm thấy tệp phát hành v{version} nào trong {dist_dir}.", file=sys.stderr)
        return 1

    try:
        creds = load_credentials(app_dir, args.service_account, args.client_secret)
    except Exception as e:
        print(f"[CHẶN XÁC THỰC] {e}", file=sys.stderr)
        return 2

    service = build("drive", "v3", credentials=creds, cache_discovery=False)

    manifest_path = dist_dir / "version.json"
    if manifest_path in files_to_upload:
        merge_remote_manifest_if_same_version(service, args.folder_id, manifest_path)

    print(f"Đang tải {len(files_to_upload)} tệp lên Google Drive folder {args.folder_id} (v{version})...")
    protected_ids: set[str] = set()
    uploaded_slots: set[str] = set()
    for f in files_to_upload:
        if not f.is_file():
            print(f"[BỎ QUA] Không tồn tại: {f}")
            continue
        res = upload_or_update_file(service, args.folder_id, f)
        protected_ids.add(res["id"])
        slot = classify_artifact_slot(f.name)
        if slot:
            uploaded_slots.add(slot)

    if not args.no_prune and uploaded_slots:
        prune_old_versions(service, args.folder_id, args.keep, uploaded_slots, protected_ids)

    print("[HOÀN TẤT] Đã đồng bộ bản build lên thư mục Google Drive phát hành.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
