import 'dart:io';
import 'package:path/path.dart' as p;
import 'persona_service.dart';

/// Service tạo và thực thi CLI Automation Tools cho Local CLI Agent (agy, claude, gemini, etc.)
class CliAutomationBridgeService {
  static final CliAutomationBridgeService _instance = CliAutomationBridgeService._internal();
  factory CliAutomationBridgeService() => _instance;
  CliAutomationBridgeService._internal();

  final PersonaService _personaService = PersonaService();

  String get _cliScriptDir {
    final home = Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final dir = p.join(home, '.agent_mxh_auto', 'bin');
    if (!Directory(dir).existsSync()) {
      try {
        Directory(dir).createSync(recursive: true);
      } catch (_) {}
    }
    return dir;
  }

  /// Khởi tạo và ghi file công cụ `mxh-tool` ra thư mục ~/.agent_mxh_auto/bin/mxh-tool
  /// Giúp Local CLI Agent (agy, claude...) có thể trực tiếp chạy lệnh:
  /// `mxh-tool list-profiles`
  /// `mxh-tool open-browser --ip <ip> [--url <url>]`
  /// `mxh-tool close-browser --ip <ip>`
  /// `mxh-tool open-device --ip <ip> [--type mobile|tablet]`
  /// `mxh-tool close-device --ip <ip>`
  Future<String> ensureCliHelperInstalled() async {
    final scriptPath = p.join(_cliScriptDir, 'mxh-tool');
    final scriptFile = File(scriptPath);

    const scriptContent = '''#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mxh-tool: Công cụ điều khiển tự động hóa MXH cho Local CLI Agent (Google Antigravity agy, Claude Code...)
Tương tác trực tiếp với API/Socket hoặc file dữ liệu cấu hình của ứng dụng Agent MXH Auto.
"""
import sys
import os
import json
import argparse
import subprocess
import time
import urllib.request
import re
import base64

HOME = os.path.expanduser("~")
DATA_DIR = os.path.join(HOME, ".agent_mxh_auto") if os.path.exists(os.path.join(HOME, ".agent_mxh_auto")) else os.path.join(HOME, ".tadu_ai_agent")
PERSONAS_FILE = os.path.join(DATA_DIR, "personas.json")
CONFIG_FILE = os.path.join(DATA_DIR, "config.json")
IPC_SOCKET_PORT = 19898  # Optional IPC port if agent daemon is listening

def _remove_vietnamese_diacritics(text):
    if not text:
        return ""
    import unicodedata
    # Bảng thay thế ký tự tiếng Việt có dấu
    v_map = {
        'a': 'áàảãạăắằẳẵặâấầẩẫậ',
        'A': 'ÁÀẢÃẠĂẮẰẲẴẶÂẤẦẨẪẬ',
        'd': 'đ', 'D': 'Đ',
        'e': 'éèẻẽẹêếềểễệ',
        'E': 'ÉÈẺẼẸÊẾỀỂỄỆ',
        'i': 'íìỉĩị', 'I': 'ÍÌỈĨỊ',
        'o': 'óòỏõọôốồổỗộơớờởỡợ',
        'O': 'ÓÒỎÕỌÔỐỒỔỖỘƠỚỜỞỠỢ',
        'u': 'úùủũụưứừửữự',
        'U': 'ÚÙỦŨỤƯỨỪỬỮỰ',
        'y': 'ýỳỷỹỵ', 'Y': 'ÝỲỶỸỴ'
    }
    res = text
    for char, accents in v_map.items():
        for acc in accents:
            res = res.replace(acc, char)
    return res

def _generate_persona_avd_name(ip, persona_name=None):
    clean_ip = re.sub(r'[^a-zA-Z0-9_-]', '_', ip)
    if persona_name and persona_name.strip():
        no_dia = _remove_vietnamese_diacritics(persona_name.strip())
        slug = re.sub(r'[^a-zA-Z0-9_-]+', '_', no_dia)
        slug = re.sub(r'_+', '_', slug).strip('_')
        if slug:
            return f"Pixel_10_Pro_persona_{slug}"
    return f"Pixel_10_Pro_persona_{clean_ip}"

def _load_profiles():
    # Tìm kiếm các file personas.json và personas_<user>.json trong DATA_DIR
    res = {}
    if os.path.exists(PERSONAS_FILE):
        try:
            with open(PERSONAS_FILE, "r", encoding="utf-8") as f:
                res.update(json.load(f))
        except Exception:
            pass
    try:
        if os.path.exists(DATA_DIR):
            for fname in os.listdir(DATA_DIR):
                if fname.startswith("personas_") and fname.endswith(".json"):
                    fpath = os.path.join(DATA_DIR, fname)
                    try:
                        with open(fpath, "r", encoding="utf-8") as f:
                            d = json.load(f)
                            if isinstance(d, dict):
                                res.update(d)
                    except Exception:
                        pass
    except Exception:
        pass
    return res

def list_profiles():
    data = _load_profiles()
    if not data:
        print(json.dumps([]))
        return
    profiles = []
    for key, p in data.items():
        net_ip = p.get("ip") or (key.split("##")[0] if "##" in key else key)
        profiles.append({
            "ip": key,
            "entry_key": key,
            "network_ip": net_ip,
            "name": p.get("name", "Unknown"),
            "gender": p.get("gender", ""),
            "age": p.get("age", 25),
            "bio": p.get("bio", ""),
            "browser_profile_id": p.get("browser_profile_id"),
            "device_type": p.get("device_type", "mobile"),
            "avd_name": p.get("avd_name"),
            "external_device_address": p.get("external_device_address")
        })
    print(json.dumps(profiles, ensure_ascii=False, indent=2))

def _decrypt_vault_value(val):
    if not val or not isinstance(val, str) or not val.startswith("enc:"):
        return val
    try:
        from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
        from cryptography.hazmat.backends import default_backend
        import hashlib, base64

        machine_id = "tadu-cloud-ai-agent-control-center-secret-salt-2026"
        for p in ["/etc/machine-id", "/var/lib/dbus/machine-id"]:
            if os.path.exists(p):
                with open(p, "r", encoding="utf-8") as f:
                    machine_id += f.read().strip()
                break
        key_bytes = hashlib.sha256(machine_id.encode("utf-8")).digest()
        enc_key = key_bytes[16:32]

        raw = base64.urlsafe_b64decode(val[4:] + "===")
        iv = raw[9:25]
        cipher_bytes = raw[25:-32]
        cipher = Cipher(algorithms.AES(enc_key), modes.CBC(iv), backend=default_backend())
        decryptor = cipher.decryptor()
        plain = decryptor.update(cipher_bytes) + decryptor.finalize()
        pad = plain[-1]
        return plain[:-pad].decode("utf-8", errors="ignore")
    except Exception:
        return val

def _get_server_for_ip(target_ip):
    if not os.path.exists(CONFIG_FILE):
        return None
    try:
        with open(CONFIG_FILE, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        servers_raw = _decrypt_vault_value(cfg.get("servers"))
        servers = json.loads(servers_raw) if servers_raw else []
        active_id = _decrypt_vault_value(cfg.get("active_server_id"))

        server_100 = None
        active_server = None
        for s in servers:
            sid = _decrypt_vault_value(s.get("id"))
            sip = _decrypt_vault_value(s.get("server_ip"))
            sname = _decrypt_vault_value(s.get("name"))
            if sname == "Server 100" or sip == "103.74.116.119":
                server_100 = s
            if active_id and (sid == active_id or sip == active_id):
                active_server = s

        chosen = None
        if target_ip.startswith("103.74.") and server_100:
            chosen = server_100
        elif active_server:
            chosen = active_server
        elif server_100:
            chosen = server_100
        elif servers:
            chosen = servers[0]
        else:
            chosen = cfg

        s_ip = _decrypt_vault_value(chosen.get("server_ip"))
        s_port = _decrypt_vault_value(chosen.get("ssh_port")) or 22
        s_user = _decrypt_vault_value(chosen.get("ssh_user")) or "root"
        s_pass = _decrypt_vault_value(chosen.get("ssh_pass")) or ""
        return {
            "server_ip": s_ip,
            "ssh_port": int(s_port),
            "ssh_user": s_user,
            "ssh_pass": s_pass
        }
    except Exception as e:
        return None

def _start_socks5_for_ip(ip):
    server = _get_server_for_ip(ip)
    if not server or not server.get("server_ip") or not server.get("ssh_pass"):
        return None

    import socket
    tmp_dir = os.path.join(DATA_DIR, "tmp")
    os.makedirs(tmp_dir, exist_ok=True)
    meta_file = os.path.join(tmp_dir, f"socks_{ip.replace('.', '_')}.json")

    # Tái sử dụng hầm SSH SOCKS5 nếu đang còn sống và lắng nghe
    if os.path.exists(meta_file):
        try:
            with open(meta_file, "r", encoding="utf-8") as f:
                meta = json.load(f)
            pid = meta.get("pid")
            lport = meta.get("local_port")
            if pid and os.path.exists(f"/proc/{pid}") and lport:
                ts = socket.socket()
                ts.settimeout(0.3)
                ts.connect(("127.0.0.1", lport))
                ts.close()
                return f"socks5://127.0.0.1:{lport}"
        except Exception:
            pass

    # Tìm cổng local trống
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    local_port = s.getsockname()[1]
    s.close()

    askpass_file = os.path.join(tmp_dir, f"ssh_askpass_{ip.replace('.', '_')}_{local_port}.sh")
    escaped_pass = server["ssh_pass"].replace("\\\\", "\\\\\\\\").replace('"', '\\\\"').replace("\$", "\\\\\$")
    with open(askpass_file, "w", encoding="utf-8") as f:
        f.write(f'#!/bin/sh\\necho "{escaped_pass}"\\n')
    os.chmod(askpass_file, 0o700)

    # Tính toán remote socks5 port nếu là Server 100 hoặc alias
    parts = ip.split(".")
    remote_socks_port = None
    if len(parts) == 4:
        try:
            p2, p3 = int(parts[2]), int(parts[3])
            remote_socks_port = 20000 + (p2 * 256 + p3) % 10000
        except Exception:
            pass

    is_alias = (ip != server["server_ip"])
    use_remote_socks = remote_socks_port is not None and (is_alias or server["server_ip"] == "103.74.116.119")
    if use_remote_socks:
        forward_args = ["-L", f"127.0.0.1:{local_port}:127.0.0.1:{remote_socks_port}"]
    else:
        forward_args = ["-D", f"127.0.0.1:{local_port}"]

    ssh_cmd = [
        "ssh",
        "-N",
        *forward_args,
        "-p", str(server["ssh_port"]),
        "-o", "StrictHostKeyChecking=no",
        "-o", "UserKnownHostsFile=/dev/null",
        "-o", "ExitOnForwardFailure=yes",
        "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=3",
        f"{server['ssh_user']}@{server['server_ip']}"
    ]

    env = os.environ.copy()
    env["SSH_ASKPASS"] = askpass_file
    env["SSH_ASKPASS_REQUIRE"] = "force"
    if "DISPLAY" not in env or not env["DISPLAY"]:
        env["DISPLAY"] = ":0"

    try:
        proc = subprocess.Popen(ssh_cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        # Ghi nhận pid và port vào file metadata
        meta_file = os.path.join(tmp_dir, f"socks_{ip.replace('.', '_')}.json")
        with open(meta_file, "w", encoding="utf-8") as f:
            json.dump({"pid": proc.pid, "local_port": local_port, "askpass": askpass_file}, f)

        # Chờ socket lắng nghe (tối đa 6 giây)
        ready = False
        for _ in range(24):
            time.sleep(0.25)
            try:
                test_sock = socket.socket()
                test_sock.settimeout(0.3)
                test_sock.connect(("127.0.0.1", local_port))
                test_sock.close()
                ready = True
                break
            except Exception:
                pass

        if ready:
            print(f"Đã thiết lập hầm SSH SOCKS5 proxy 127.0.0.1:{local_port} cho IP {ip} qua {server['server_ip']}")
            return f"socks5://127.0.0.1:{local_port}"
        else:
            print(f"Không thể kết nối hầm SOCKS5 SSH cho IP {ip}, sẽ mở không proxy.", file=sys.stderr)
            return None
    except Exception as e:
        print(f"Lỗi khởi chạy SSH tunnel cho IP {ip}: {e}", file=sys.stderr)
        return None

def _setup_facebook_vietnamese(profile_dir):
    try:
        ext_dir = os.path.join(profile_dir, "vietnamese_meta_ext")
        os.makedirs(ext_dir, exist_ok=True)
        manifest_file = os.path.join(ext_dir, "manifest.json")
        rules_file = os.path.join(ext_dir, "rules.json")
        if not os.path.exists(manifest_file) or not os.path.exists(rules_file):
            with open(manifest_file, "w", encoding="utf-8") as f:
                json.dump({
                    "manifest_version": 3,
                    "name": "Force Vietnamese Meta",
                    "version": "1.0",
                    "description": "Forces Facebook and Meta to use Vietnamese interface",
                    "permissions": ["declarativeNetRequest"],
                    "host_permissions": ["*://*.facebook.com/*", "*://*.fb.com/*", "*://*.messenger.com/*"],
                    "declarative_net_request": {
                        "rule_resources": [{"id": "ruleset_1", "enabled": True, "path": "rules.json"}]
                    }
                }, f)
            with open(rules_file, "w", encoding="utf-8") as f:
                json.dump([{
                    "id": 1,
                    "priority": 1,
                    "action": {
                        "type": "modifyHeaders",
                        "requestHeaders": [{"header": "Accept-Language", "operation": "set", "value": "vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7"}]
                    },
                    "condition": {
                        "urlFilter": "*facebook.com*",
                        "resourceTypes": ["main_frame", "sub_frame", "stylesheet", "script", "image", "xmlhttprequest", "other"]
                    }
                }], f)
    except Exception:
        pass

def _profile_dir_name_for_key(ip_or_key):
    clean_ip = ip_or_key.split("##")[0] if "##" in ip_or_key else ip_or_key
    if ip_or_key == clean_ip:
        return f"ip_{re.sub(r'[^a-zA-Z0-9_-]', '_', clean_ip)}"
    return f"ek_{re.sub(r'[^a-zA-Z0-9_-]', '_', ip_or_key)}"

def open_browser(ips, url=None):
    if not ips:
        print("Lỗi: Cần cung cấp ít nhất một địa chỉ IP (--ip hoặc --ips)", file=sys.stderr)
        sys.exit(1)

    profiles = _load_profiles()
    url_to_open = url or "https://type.vn"
    for ip in ips:
        clean_ip = ip.split("##")[0] if "##" in ip else ip
        dir_name = _profile_dir_name_for_key(ip)
        profile_dir = os.path.join(DATA_DIR, "browser_profiles", dir_name)
        os.makedirs(profile_dir, exist_ok=True)
        _setup_facebook_vietnamese(profile_dir)

        p_info = profiles.get(ip) or ({} if "##" in ip else profiles.get(clean_ip, {}))
        sys_profile_id = (p_info.get("browser_profile_id") or "").strip()

        # 1. Khởi tạo đường hầm SOCKS5 SSH cho IP (bỏ qua nếu localhost)
        socks5_proxy = None if clean_ip in ("127.0.0.1", "localhost") else _start_socks5_for_ip(clean_ip)

        # 2. Tìm Chrome/Chromium/Brave/Edge trên Linux
        candidates = [
            "/usr/bin/google-chrome",
            "/usr/bin/google-chrome-stable",
            "/usr/bin/chromium-browser",
            "/usr/bin/chromium",
            "/usr/bin/brave-browser",
            "/usr/bin/microsoft-edge"
        ]
        browser_exe = None
        for c in candidates:
            if os.path.exists(c) and os.access(c, os.X_OK):
                browser_exe = c
                break

        if not browser_exe:
            subprocess.Popen(["xdg-open", url_to_open])
            print(f"Đã mở {url_to_open} qua trình duyệt mặc định hệ thống cho IP {ip}")
            continue

        ext_dir = os.path.join(profile_dir, "vietnamese_meta_ext")
        profile_arg = f"--profile-directory={sys_profile_id}" if sys_profile_id else f"--user-data-dir={profile_dir}"
        cmd = [
            browser_exe,
            profile_arg,
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-blink-features=AutomationControlled",
            "--ignore-certificate-errors",
            "--disable-features=Translate,TranslateUI",
            "--disable-translate",
            "--lang=vi",
            "--accept-lang=vi-VN,vi,en-US,en",
            # Ép chạy qua X11 (XWayland) thay vì Wayland native:
            # Wayland native + NVIDIA xung đột Vulkan -> GPU acceleration hỏng -> trang web giật lag.
            "--ozone-platform=x11",
            "--disable-gpu-compositing"
        ]

        if not sys_profile_id:
            # Bật DevTools (cổng ngẫu nhiên, chỉ 127.0.0.1) để Agent thao tác trang: bấm, gõ, tải video lên
            cmd.append("--remote-debugging-port=0")
            try:
                os.remove(os.path.join(profile_dir, "DevToolsActivePort"))
            except Exception:
                pass
        if socks5_proxy:
            cmd.append(f"--proxy-server={socks5_proxy}")
        if os.path.exists(ext_dir):
            cmd.append(f"--load-extension={ext_dir}")

        target_url = url_to_open
        if "facebook.com" in target_url and "locale=" not in target_url:
            sep = "&" if "?" in target_url else "?"
            target_url = f"{target_url}{sep}locale=vi_VN"
        cmd.append(target_url)

        env = os.environ.copy()
        if "DISPLAY" not in env or not env["DISPLAY"]:
            env["DISPLAY"] = ":0"
        # Không truyền WAYLAND_DISPLAY cho trình duyệt:
        # Chrome ưu tiên Wayland native nếu thấy biến này, gây lỗi Vulkan trên NVIDIA.
        env.pop("WAYLAND_DISPLAY", None)
        env["LANG"] = "vi_VN.UTF-8"
        env["LANGUAGE"] = "vi_VN:vi"
        env["LC_ALL"] = "vi_VN.UTF-8"

        try:
            subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            proxy_info = f" (qua SOCKS5 SSH: {socks5_proxy})" if socks5_proxy else " (không proxy)"
            print(f"Đã khởi chạy trình duyệt profile cho IP {ip}{proxy_info} tại URL: {target_url}")
            if len(ips) > 1:
                time.sleep(0.3)
        except Exception as e:
            print(f"Không thể mở trình duyệt cho IP {ip}: {e}", file=sys.stderr)

def close_browser(ips):
    tmp_dir = os.path.join(DATA_DIR, "tmp")
    for ip in ips:
        clean_ip = ip.split("##")[0] if "##" in ip else ip
        dir_name = _profile_dir_name_for_key(ip)
        needle = f"browser_profiles/{dir_name}"
        try:
            subprocess.run(["pkill", "-f", needle], check=False)
            print(f"Đã gửi tín hiệu đóng trình duyệt cho {ip}")
        except Exception as e:
            print(f"Lỗi đóng trình duyệt cho {ip}: {e}", file=sys.stderr)

        # Dọn dẹp tiến trình SSH SOCKS5 tương ứng nếu không phải localhost
        sanitized_clean = clean_ip.replace(".", "_").replace(":", "_")
        meta_file = os.path.join(tmp_dir, f"socks_{sanitized_clean}.json")
        if os.path.exists(meta_file):
            try:
                with open(meta_file, "r", encoding="utf-8") as f:
                    meta = json.load(f)
                pid = meta.get("pid")
                if pid:
                    subprocess.run(["kill", "-9", str(pid)], check=False)
                askpass = meta.get("askpass")
                if askpass and os.path.exists(askpass):
                    os.remove(askpass)
                os.remove(meta_file)
                print(f"Đã dọn dẹp hầm SSH SOCKS5 proxy cho IP {ip}")
            except Exception:
                pass

def _resolve_adb_binary():
    candidates = []
    for env_key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        val = os.environ.get(env_key)
        if val:
            candidates.append(os.path.join(val, "platform-tools", "adb.exe" if os.name == "nt" else "adb"))
    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        candidates.append(os.path.join(local_app, "Android", "Sdk", "platform-tools", "adb.exe"))
    candidates.append(os.path.expanduser("~/Android/Sdk/platform-tools/adb"))
    if os.name == "nt":
        for drv in ("C", "D", "E"):
            candidates.append(os.path.join(f"{drv}:/", "Android", "Sdk", "platform-tools", "adb.exe"))
    for c in candidates:
        if c and os.path.exists(c):
            return c
    return "adb"

def _find_ldconsole_binary():
    if os.name != "nt":
        return None
    for env_key in ("LDPLAYER_HOME", "LDPLAYER_DIR"):
        val = os.environ.get(env_key)
        if val:
            for bin_name in ("ldconsole.exe", "dnconsole.exe"):
                p = os.path.join(val, bin_name)
                if os.path.exists(p):
                    return p
    for drv in ("C", "D", "E", "F", "G"):
        for folder in (
            "LDPlayer/LDPlayer9",
            "LDPlayer/LDPlayer4.0",
            "LDPlayer",
            "XuanZhi/LDPlayer9",
            "XuanZhi/LDPlayer",
            "ChangZhi/dnplayer2",
            "leidian/LDPlayer9",
        ):
            for bin_name in ("ldconsole.exe", "dnconsole.exe"):
                p = os.path.normpath(f"{drv}:/{folder}/{bin_name}")
                if os.path.exists(p):
                    return p
    return None

def open_device(ip, device_type="mobile", avd_name=None):
    sdk_emulator = os.path.expanduser("~/Android/Sdk/emulator/emulator")
    if not os.path.exists(sdk_emulator):
        sdk_emulator = "emulator"

    sdk_adb = _resolve_adb_binary()

    clean_ip = ip.split("##")[0] if "##" in ip else ip
    sanitized_ip = re.sub(r'[^a-zA-Z0-9_-]', '_', ip)
    target_avd = avd_name
    if not target_avd:
        profiles = _load_profiles()
        p_profile = profiles.get(ip) or ({} if "##" in ip else profiles.get(clean_ip, {}))
        persona_name = p_profile.get("name")
        custom_avd = (p_profile.get("avd_name") or "").strip()
        if custom_avd.startswith("ldplayer:") or custom_avd.startswith("adb:"):
            target_avd = custom_avd
        else:
            name_avd = _generate_persona_avd_name(clean_ip, persona_name)
            ip_avd = f"Pixel_10_Pro_persona_{sanitized_ip}"
            try:
                res = subprocess.run([sdk_emulator, "-list-avds"], stdout=subprocess.PIPE, text=True, check=False)
                avds = [line.strip() for line in res.stdout.splitlines() if line.strip()]
                if custom_avd and custom_avd in avds:
                    target_avd = custom_avd
                elif name_avd in avds:
                    target_avd = name_avd
                elif ip_avd in avds:
                    target_avd = ip_avd
                elif avds:
                    target_avd = avds[0]
            except Exception:
                pass

    if not target_avd:
        print("Không tìm thấy máy ảo AVD hoặc LDPlayer/ADB nào trong cấu hình nhân vật!", file=sys.stderr)
        sys.exit(1)

    # 1. Khởi tạo đường hầm SOCKS5 SSH cho IP này (bỏ qua nếu localhost)
    is_local_direct = clean_ip in ("127.0.0.1", "localhost")
    socks5_proxy = None if is_local_direct else _start_socks5_for_ip(clean_ip)
    socks5_port = None
    if socks5_proxy and ":" in socks5_proxy:
        try:
            socks5_port = int(socks5_proxy.split(":")[-1])
        except Exception:
            socks5_port = None

    # 2. Khởi tạo HTTP Proxy Bridge chuyển tiếp sang SOCKS5
    http_proxy_port = None
    bridge_proc = None
    if socks5_port:
        bridge_script = os.path.expanduser("~/Documents/Projects/Typing/apps/plugins/agent-mxh-auto/lib/core/services/scripts/socks2http_bridge.py")
        if os.path.exists(bridge_script):
            hs = socket.socket()
            hs.bind(("0.0.0.0", 0))
            http_proxy_port = hs.getsockname()[1]
            hs.close()

            try:
                bridge_proc = subprocess.Popen(
                    [sys.executable, bridge_script, str(http_proxy_port), "127.0.0.1", str(socks5_port), "0.0.0.0"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    start_new_session=True
                )
                for _ in range(20):
                    time.sleep(0.1)
                    try:
                        ts = socket.socket()
                        ts.settimeout(0.2)
                        ts.connect(("127.0.0.1", http_proxy_port))
                        ts.close()
                        break
                    except Exception:
                        pass
            except Exception as e:
                print(f"Lỗi khởi động HTTP bridge cho thiết bị: {e}", file=sys.stderr)
                http_proxy_port = None

    # Nhánh A: Giả lập LDPlayer hoặc thiết bị ADB trong Android Studio
    if target_avd.startswith("ldplayer:") or target_avd.startswith("adb:"):
        adb_serial = None
        ld_idx = None
        if target_avd.startswith("adb:"):
            adb_serial = target_avd[len("adb:"):].strip()
        else:
            try:
                ld_idx = int(target_avd[len("ldplayer:"):].strip())
            except Exception:
                ld_idx = 0
            emu_s = f"emulator-{5554 + ld_idx * 2}"
            tcp_s = f"127.0.0.1:{5555 + ld_idx * 2}"
            try:
                subprocess.run([sdk_adb, "connect", tcp_s], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
                dev_out = subprocess.run([sdk_adb, "devices"], stdout=subprocess.PIPE, text=True, check=False).stdout
                online_serials = [ln.split()[0] for ln in dev_out.splitlines()[1:] if len(ln.split()) >= 2 and ln.split()[1] == "device"]
                if emu_s in online_serials:
                    adb_serial = emu_s
                elif tcp_s in online_serials:
                    adb_serial = tcp_s
            except Exception:
                pass
            if not adb_serial:
                ld_bin = _find_ldconsole_binary()
                if ld_bin:
                    subprocess.run([ld_bin, "modify", "--index", str(ld_idx), "--adb", "1"], check=False)
                    subprocess.run([ld_bin, "launch", "--index", str(ld_idx)], check=False)
                    for _ in range(45):
                        time.sleep(2)
                        subprocess.run([sdk_adb, "connect", tcp_s], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
                        dev_out = subprocess.run([sdk_adb, "devices"], stdout=subprocess.PIPE, text=True, check=False).stdout
                        online_serials = [ln.split()[0] for ln in dev_out.splitlines()[1:] if len(ln.split()) >= 2 and ln.split()[1] == "device"]
                        if emu_s in online_serials:
                            adb_serial = emu_s
                            break
                        if tcp_s in online_serials:
                            adb_serial = tcp_s
                            break

        if not adb_serial:
            print(f"Không thể kết nối ADB tới giả lập {target_avd}. Hãy kiểm tra LDPlayer/Android Studio.", file=sys.stderr)
            sys.exit(1)

        if http_proxy_port:
            r_rev = subprocess.run([sdk_adb, "-s", adb_serial, "reverse", f"tcp:{http_proxy_port}", f"tcp:{http_proxy_port}"], check=False)
            if r_rev.returncode == 0:
                subprocess.run([sdk_adb, "-s", adb_serial, "shell", "settings", "put", "global", "http_proxy", f"127.0.0.1:{http_proxy_port}"], check=False)
        else:
            subprocess.run([sdk_adb, "-s", adb_serial, "shell", "settings", "put", "global", "http_proxy", ":0"], check=False)

        tmp_dir = os.path.join(DATA_DIR, "tmp")
        os.makedirs(tmp_dir, exist_ok=True)
        dev_meta_file = os.path.join(tmp_dir, f"device_{sanitized_ip}.json")
        with open(dev_meta_file, "w", encoding="utf-8") as f:
            json.dump({
                "ip": clean_ip,
                "entry_key": ip,
                "target_avd": target_avd,
                "adb_serial": adb_serial,
                "ldplayer_index": ld_idx,
                "bridge_pid": bridge_proc.pid if bridge_proc else None,
                "http_proxy_port": http_proxy_port,
                "socks5_port": socks5_port
            }, f)
        print(f"Đã kết nối giả lập {target_avd} ({adb_serial}) cho {ip}")
        return

    # 3. Tìm cổng console khả dụng cho emulator (5554 đến 5584 chẵn)
    console_port = 5554
    for p in range(5554, 5586, 2):
        s1 = socket.socket()
        s1.settimeout(0.2)
        r1 = s1.connect_ex(("127.0.0.1", p))
        s1.close()
        s2 = socket.socket()
        s2.settimeout(0.2)
        r2 = s2.connect_ex(("127.0.0.1", p + 1))
        s2.close()
        if r1 != 0 and r2 != 0:
            console_port = p
            break

    cmd = [
        sdk_emulator,
        "-avd", target_avd,
        "-port", str(console_port),
        "-netdelay", "none",
        "-netspeed", "full",
        "-gpu", "auto",
        "-no-boot-anim"
    ]
    if http_proxy_port:
        cmd.extend(["-http-proxy", f"http://127.0.0.1:{http_proxy_port}"])
    if device_type == "tablet":
        cmd.extend(["-skin", "1200x1920"])

    env = os.environ.copy()
    if "DISPLAY" not in env or not env["DISPLAY"]:
        env["DISPLAY"] = ":0"

    try:
        emu_proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        # Lưu metadata quản lý máy ảo và proxy theo IP
        tmp_dir = os.path.join(DATA_DIR, "tmp")
        os.makedirs(tmp_dir, exist_ok=True)
        dev_meta_file = os.path.join(tmp_dir, f"device_{sanitized_ip}.json")
        with open(dev_meta_file, "w", encoding="utf-8") as f:
            json.dump({
                "ip": ip,
                "target_avd": target_avd,
                "console_port": console_port,
                "emulator_pid": emu_proc.pid,
                "bridge_pid": bridge_proc.pid if bridge_proc else None,
                "http_proxy_port": http_proxy_port,
                "socks5_port": socks5_port
            }, f)

        proxy_str = f"qua SOCKS5 SSH & HTTP Bridge (10.0.2.2:{http_proxy_port})" if http_proxy_port else "không proxy"
        print(f"Đã mở thiết bị Android máy ảo {target_avd} cho IP {ip} [port {console_port}] {proxy_str}")

        # Chạy luồng nền cấu hình proxy và đánh thức AVD qua ADB
        def _bg_adb_setup():
            serial = f"emulator-{console_port}"
            # Chờ boot xong (tối đa 40s)
            for _ in range(20):
                time.sleep(2)
                try:
                    res = subprocess.run([sdk_adb, "-s", serial, "shell", "getprop", "sys.boot_completed"], stdout=subprocess.PIPE, text=True, check=False)
                    if res.stdout.strip() == "1":
                        break
                except Exception:
                    pass
            # Cấu hình adb global proxy
            if http_proxy_port:
                try:
                    subprocess.run([sdk_adb, "-s", serial, "shell", "settings", "put", "global", "http_proxy", f"10.0.2.2:{http_proxy_port}"], check=False)
                except Exception:
                    pass
            # Đánh thức & mở khóa màn hình
            try:
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "keyevent", "224"], check=False)
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "keyevent", "82"], check=False)
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "swipe", "500", "1500", "500", "500", "200"], check=False)
            except Exception:
                pass

        threading.Thread(target=_bg_adb_setup, daemon=True).start()

    except Exception as e:
        print(f"Lỗi khởi chạy máy ảo cho IP {ip}: {e}", file=sys.stderr)

def close_device(ip=None):
    sdk_adb = _resolve_adb_binary()

    tmp_dir = os.path.join(DATA_DIR, "tmp")
    if ip:
        sanitized_ip = re.sub(r'[^a-zA-Z0-9_-]', '_', ip)
        dev_meta_file = os.path.join(tmp_dir, f"device_{sanitized_ip}.json")
        console_port = None
        bridge_pid = None
        adb_serial = None
        ld_idx = None
        http_proxy_port = None
        if os.path.exists(dev_meta_file):
            try:
                with open(dev_meta_file, "r", encoding="utf-8") as f:
                    meta = json.load(f)
                console_port = meta.get("console_port")
                bridge_pid = meta.get("bridge_pid")
                emu_pid = meta.get("emulator_pid")
                adb_serial = meta.get("adb_serial")
                ld_idx = meta.get("ldplayer_index")
                http_proxy_port = meta.get("http_proxy_port")
                if bridge_pid:
                    if os.name == "nt":
                        subprocess.run(["taskkill", "/F", "/PID", str(bridge_pid)], check=False)
                    else:
                        subprocess.run(["kill", "-9", str(bridge_pid)], check=False)
                if emu_pid:
                    if os.name == "nt":
                        subprocess.run(["taskkill", "/PID", str(emu_pid)], check=False)
                    else:
                        subprocess.run(["kill", str(emu_pid)], check=False)
                os.remove(dev_meta_file)
            except Exception:
                pass

        if adb_serial:
            try:
                subprocess.run([sdk_adb, "-s", adb_serial, "shell", "settings", "put", "global", "http_proxy", ":0"], check=False)
                if http_proxy_port:
                    subprocess.run([sdk_adb, "-s", adb_serial, "reverse", "--remove", f"tcp:{http_proxy_port}"], check=False)
            except Exception:
                pass
            if ld_idx is not None:
                ld_bin = _find_ldconsole_binary()
                if ld_bin:
                    subprocess.run([ld_bin, "quit", "--index", str(ld_idx)], check=False)
                else:
                    subprocess.run([sdk_adb, "-s", adb_serial, "emu", "kill"], check=False)
        elif console_port:
            serial = f"emulator-{console_port}"
            try:
                subprocess.run([sdk_adb, "-s", serial, "shell", "settings", "put", "global", "http_proxy", ":0"], check=False)
                subprocess.run([sdk_adb, "-s", serial, "emu", "kill"], check=False)
            except Exception:
                pass
        else:
            try:
                subprocess.run([sdk_adb, "emu", "kill"], check=False)
            except Exception:
                pass

        # Dọn dẹp SSH SOCKS5 tương ứng nếu không còn trình duyệt dùng
        meta_file = os.path.join(tmp_dir, f"socks_{sanitized_ip}.json")
        if os.path.exists(meta_file):
            try:
                with open(meta_file, "r", encoding="utf-8") as f:
                    smeta = json.load(f)
                spid = smeta.get("pid")
                if spid:
                    subprocess.run(["kill", "-9", str(spid)], check=False)
                askpass = smeta.get("askpass")
                if askpass and os.path.exists(askpass):
                    os.remove(askpass)
                os.remove(meta_file)
            except Exception:
                pass

        print(f"Đã tắt thiết bị Android máy ảo và dọn dẹp proxy cho IP {ip}.")
    else:
        try:
            subprocess.run([sdk_adb, "emu", "kill"], check=False)
            print("Đã gửi lệnh tắt tất cả thiết bị Android máy ảo.")
        except Exception as e:
            print(f"Lỗi tắt máy ảo: {e}", file=sys.stderr)

def get_device_serial_for_ip(ip):
    clean_ip = ip.split("##")[0] if "##" in ip else ip
    sanitized_ip = re.sub(r'[^a-zA-Z0-9_-]', '_', ip)
    profiles = _load_profiles()
    p_profile = profiles.get(ip) or ({} if "##" in ip else profiles.get(clean_ip, {}))
    persona_name = p_profile.get("name")
    custom_avd = p_profile.get("avd_name")
    name_avd = _generate_persona_avd_name(clean_ip, persona_name)
    ip_avd = f"Pixel_10_Pro_persona_{sanitized_ip}"
    valid_avds = set(filter(None, [custom_avd, name_avd, ip_avd]))

    sdk_adb = _resolve_adb_binary()
    
    # 1. Kiểm tra device meta
    dev_meta = os.path.join(DATA_DIR, "tmp", f"device_{sanitized_ip}.json")
    if os.path.exists(dev_meta):
        try:
            with open(dev_meta, "r", encoding="utf-8") as f:
                meta_obj = json.load(f)
                adb_serial = meta_obj.get("adb_serial")
                if adb_serial:
                    chk = subprocess.run([sdk_adb, "-s", adb_serial, "get-state"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
                    if "device" in chk.stdout:
                        return adb_serial
                cport = meta_obj.get("console_port")
                if cport:
                    test_serial = f"emulator-{cport}"
                    chk = subprocess.run([sdk_adb, "-s", test_serial, "get-state"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
                    if "device" in chk.stdout:
                        return test_serial
        except Exception:
            pass

    # 1b. Hỗ trợ trực tiếp định danh giả lập LDPlayer (ldplayer:<index>) và ADB (adb:<serial>)
    if custom_avd and isinstance(custom_avd, str):
        cavd = custom_avd.strip()
        if cavd.startswith("adb:"):
            target_s = cavd[4:].strip()
            if target_s:
                chk = subprocess.run([sdk_adb, "-s", target_s, "get-state"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
                if "device" in chk.stdout:
                    return target_s
        elif cavd.startswith("ldplayer:"):
            parts = cavd.split(":")
            if len(parts) >= 2 and parts[1].isdigit():
                ld_idx = int(parts[1])
                for cand in (f"emulator-{5554 + ld_idx * 2}", f"127.0.0.1:{5555 + ld_idx * 2}"):
                    chk = subprocess.run([sdk_adb, "-s", cand, "get-state"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
                    if "device" in chk.stdout:
                        return cand
            
    # 2. Quét adb devices khớp AVD
    try:
        res = subprocess.run([sdk_adb, "devices"], stdout=subprocess.PIPE, text=True, check=False)
        for line in res.stdout.splitlines():
            parts = line.strip().split()
            if len(parts) >= 2 and parts[0].startswith("emulator-") and parts[1] == "device":
                serial = parts[0]
                name_res = subprocess.run([sdk_adb, "-s", serial, "emu", "avd", "name"], stdout=subprocess.PIPE, text=True, check=False)
                emu_avd = name_res.stdout.splitlines()[0].strip() if name_res.stdout else ""
                if emu_avd in valid_avds:
                    return serial
    except Exception:
        pass
    return None

def fast_action(ips, platform="facebook", action="like", url=None, comment=None):
    sdk_adb = _resolve_adb_binary()
    
    profiles = _load_profiles()
    target_serials = {}
    
    # Bước 1: Khởi chạy và thu thập serial của TOÀN BỘ các thiết bị trước
    for ip in ips:
        p_info = profiles.get(ip, {})
        p_name = p_info.get("name", ip)
        serial = get_device_serial_for_ip(ip)
        if not serial:
            print(f"Thiết bị cho {p_name} ({ip}) chưa bật. Đang khởi chạy...")
            open_device(ip)
        else:
            target_serials[ip] = serial
            
    # Bước 2: Chờ tất cả thiết bị boot xong và online
    for ip in ips:
        if ip in target_serials:
            continue
        p_info = profiles.get(ip, {})
        p_name = p_info.get("name", ip)
        serial = None
        for _ in range(25):
            time.sleep(2)
            serial = get_device_serial_for_ip(ip)
            if serial:
                b_res = subprocess.run([sdk_adb, "-s", serial, "shell", "getprop", "sys.boot_completed"], stdout=subprocess.PIPE, text=True, check=False)
                if b_res.stdout.strip() == "1":
                    break
        if serial:
            target_serials[ip] = serial
        else:
            print(f"Không thể kết nối hoặc khởi chạy thiết bị cho {p_name} ({ip})!", file=sys.stderr)
            
    # Bước 3: Thực thi thao tác macro cho từng thiết bị
    for ip in ips:
        serial = target_serials.get(ip)
        p_info = profiles.get(ip, {})
        p_name = p_info.get("name", ip)
        if not serial:
            print(f"Bỏ qua {p_name} ({ip}) do thiết bị không khả dụng.")
            continue
            
        print(f"--- Đang thực thi macro {action} ({platform}) cho {p_name} ({ip}) trên {serial} ---")
            
        # Lấy kích thước màn hình
        width, height = 1080, 1920
        try:
            sz_res = subprocess.run([sdk_adb, "-s", serial, "shell", "wm", "size"], stdout=subprocess.PIPE, text=True, check=False)
            m = re.search(r"([0-9]+)x([0-9]+)", sz_res.stdout)
            if m:
                width, height = int(m.group(1)), int(m.group(2))
        except Exception:
            pass
            
        # Mở link ưu tiên bằng ứng dụng MXH đã cài (dùng -p <pkg> và fb://facewebmodal cho Facebook để không rơi sang Chrome)
        if url:
            from urllib.parse import quote as _url_quote
            pm_out = ""
            try:
                pm_out = subprocess.run([sdk_adb, "-s", serial, "shell", "pm", "list", "packages"], stdout=subprocess.PIPE, text=True, check=False).stdout or ""
            except Exception:
                pm_out = ""
            installed_pkgs = {line.replace("package:", "").strip() for line in pm_out.splitlines() if line.strip().startswith("package:")}

            def _try_am_start(cmd_args):
                r = subprocess.run(cmd_args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
                out_low = ((r.stdout or "") + "\n" + (r.stderr or "")).lower()
                return r.returncode == 0 and "error:" not in out_low and "unable to resolve" not in out_low and "bad component name" not in out_low

            opened = False
            if platform == "facebook":
                fb_pkg = "com.facebook.katana" if ("com.facebook.katana" in installed_pkgs or not installed_pkgs) else ("com.facebook.lite" if "com.facebook.lite" in installed_pkgs else None)
                fb_deep = url if url.lower().startswith("fb://") else f"fb://facewebmodal/f?href={_url_quote(url, safe='')}"
                if fb_pkg == "com.facebook.katana":
                    opened = _try_am_start([sdk_adb, "-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"'{fb_deep}'", "-p", fb_pkg])
                    if not opened:
                        opened = _try_am_start([sdk_adb, "-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"'{url}'", "-p", fb_pkg])
                    if not opened:
                        subprocess.run([sdk_adb, "-s", serial, "shell", "monkey", "-p", fb_pkg, "-c", "android.intent.category.LAUNCHER", "1"], check=False)
                        opened = True
                elif fb_pkg == "com.facebook.lite":
                    opened = _try_am_start([sdk_adb, "-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"'{url}'", "-p", fb_pkg])
                    if not opened:
                        subprocess.run([sdk_adb, "-s", serial, "shell", "monkey", "-p", fb_pkg, "-c", "android.intent.category.LAUNCHER", "1"], check=False)
                        opened = True
            elif platform == "tiktok":
                tt_pkg = "com.zhiliaoapp.musically" if ("com.zhiliaoapp.musically" in installed_pkgs or not installed_pkgs) else ("com.ss.android.ugc.trill" if "com.ss.android.ugc.trill" in installed_pkgs else None)
                if tt_pkg:
                    opened = _try_am_start([sdk_adb, "-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"'{url}'", "-p", tt_pkg])
                    if not opened:
                        subprocess.run([sdk_adb, "-s", serial, "shell", "monkey", "-p", tt_pkg, "-c", "android.intent.category.LAUNCHER", "1"], check=False)
                        opened = True
            if not opened:
                subprocess.run([sdk_adb, "-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"'{url}'"], check=False)
            time.sleep(2)
            
            # Xử lý pop-up nếu có
            try:
                win_res = subprocess.run([sdk_adb, "-s", serial, "shell", "dumpsys", "window"], stdout=subprocess.PIPE, text=True, check=False)
                if "ResolverActivity" in win_res.stdout:
                    subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(int(width * 0.75)), str(int(height * 0.65))], check=False)
                    time.sleep(0.5)
            except Exception:
                pass
                
        # Tìm macro lưu riêng hoặc dùng tọa độ chuẩn
        macro_map = p_info.get("automation_macros") or {}
        macro = macro_map.get(f"{platform}_{action}") or macro_map.get(f"{platform}_like")
        if macro and "x_percent" in macro and "y_percent" in macro:
            tap_x = int(width * float(macro["x_percent"]))
            tap_y = int(height * float(macro["y_percent"]))
        else:
            if platform == "facebook":
                tap_x = int(width * 0.941)
                tap_y = int(height * 0.596)
            elif platform == "tiktok":
                tap_x = int(width * 0.930)
                tap_y = int(height * 0.540)
            else:
                tap_x = int(width * 0.5)
                tap_y = int(height * 0.5)
                
        # Tap like
        if action in ["like", "like_and_comment"]:
            if platform == "tiktok":
                cx, cy = int(width * 0.5), int(height * 0.5)
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(cx), str(cy)], check=False)
                time.sleep(0.1)
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(cx), str(cy)], check=False)
            else:
                subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(tap_x), str(tap_y)], check=False)
            time.sleep(0.8)
            print(f"[CHƯA KIỂM CHỨNG] Đã gửi thao tác chạm LIKE thô trên {serial} ({p_name}) tại ({tap_x}, {tap_y}). BẮT BUỘC gọi `ui-dump --serial {serial}` kiểm chứng trạng thái thực tế!")
            
        # Comment nếu có
        if action in ["comment", "like_and_comment"]:
            c_btn_x, c_btn_y = int(width * 0.941), int(height * 0.685)
            subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(c_btn_x), str(c_btn_y)], check=False)
            time.sleep(1.2)
            subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(int(width * 0.4)), str(int(height * 0.95))], check=False)
            time.sleep(0.6)
            c_text = comment if comment else "Bài viết rất hay!"
            adb_type_text(serial, c_text)
            time.sleep(0.5)
            subprocess.run([sdk_adb, "-s", serial, "shell", "input", "keyevent", "66"], check=False)
            print(f"[CHƯA KIỂM CHỨNG] Đã thử gửi thao tác bình luận thô trên {serial} ({p_name}). BẮT BUỘC gọi `ui-dump --serial {serial}` kiểm chứng bình luận đã hiển thị!")

def _parse_bounds_center(bounds_str):
    m = re.match(r"\\[(\\d+),(\\d+)\\]\\[(\\d+),(\\d+)\\]", bounds_str or "")
    if not m:
        return None
    x1, y1, x2, y2 = int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4))
    return ((x1 + x2) // 2, (y1 + y2) // 2, x1, y1, x2, y2)

def _dump_ui_nodes(serial):
    import xml.etree.ElementTree as ET
    sdk_adb = _resolve_adb_binary()
    remote_xml = "/sdcard/mxh_ui_dump.xml"
    subprocess.run([sdk_adb, "-s", serial, "shell", "rm", "-f", remote_xml], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    dump_res = subprocess.run(
        [sdk_adb, "-s", serial, "shell", "uiautomator", "dump", remote_xml],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False, timeout=20
    )
    cat_res = subprocess.run(
        [sdk_adb, "-s", serial, "shell", "cat", remote_xml],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False, timeout=15
    )
    xml_text = cat_res.stdout or ""
    if "<hierarchy" not in xml_text:
        return None, (dump_res.stderr or dump_res.stdout or cat_res.stderr or "Không đọc được UI hierarchy")

    focus_res = subprocess.run(
        [sdk_adb, "-s", serial, "shell", "dumpsys", "window", "displays"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False, timeout=10
    )
    focus_line = ""
    for ln in (focus_res.stdout or "").splitlines():
        if "mCurrentFocus=" in ln or "mFocusedApp=" in ln:
            focus_line = ln.strip()
            break

    size_res = subprocess.run(
        [sdk_adb, "-s", serial, "shell", "wm", "size"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False, timeout=10
    )
    screen_size = (size_res.stdout or "").strip().splitlines()[-1] if (size_res.stdout or "").strip() else "unknown"

    root = ET.fromstring(xml_text[xml_text.find("<hierarchy"):])
    nodes = []
    idx = 0

    def walk(elem, parent_clickable=False):
        nonlocal idx
        text = (elem.attrib.get("text") or "").strip()
        desc = (elem.attrib.get("content-desc") or "").strip()
        res_id = (elem.attrib.get("resource-id") or "").strip()
        cls = (elem.attrib.get("class") or "").strip().split(".")[-1]
        clickable = elem.attrib.get("clickable") == "true"
        selected = elem.attrib.get("selected") == "true"
        checked = elem.attrib.get("checked") == "true"
        focused = elem.attrib.get("focused") == "true"
        bounds = elem.attrib.get("bounds") or ""
        parsed = _parse_bounds_center(bounds)

        is_edit = "EditText" in (elem.attrib.get("class") or "")
        interesting = bool(text or desc or clickable or is_edit)
        if interesting and parsed:
            cx, cy, x1, y1, x2, y2 = parsed
            if (x2 - x1) > 0 and (y2 - y1) > 0:
                idx += 1
                item = {
                    "id": idx,
                    "cx": cx,
                    "cy": cy,
                    "bounds": bounds,
                    "cls": cls,
                }
                if text: item["text"] = text[:160]
                if desc: item["desc"] = desc[:160]
                if res_id: item["res_id"] = res_id.split("/")[-1]
                if clickable or parent_clickable: item["clickable"] = True
                if selected: item["selected"] = True
                if checked: item["checked"] = True
                if focused: item["focused"] = True
                if is_edit: item["editable"] = True
                nodes.append(item)

        for child in elem:
            walk(child, clickable or parent_clickable)

    walk(root, False)
    return {
        "serial": serial,
        "screen": screen_size,
        "focus": focus_line,
        "node_count": len(nodes),
        "nodes": nodes[:180],
    }, None

def ui_dump_cmd(serial):
    data, err = _dump_ui_nodes(serial)
    if err or data is None:
        print(json.dumps({"ok": False, "error": err or "UI dump failed"}, ensure_ascii=False))
        sys.exit(1)
    print(json.dumps({"ok": True, **data}, ensure_ascii=False, indent=2))

def adb_tap_cmd(serial, x=None, y=None, match=None, match_index=0):
    sdk_adb = _resolve_adb_binary()
    if match:
        data, err = _dump_ui_nodes(serial)
        if err or data is None:
            print(json.dumps({"ok": False, "error": f"UI dump lỗi: {err}"}, ensure_ascii=False))
            sys.exit(1)
        needle = match.strip().lower()
        matches = []
        for n in data["nodes"]:
            hay_text = (n.get("text") or "").lower()
            hay_desc = (n.get("desc") or "").lower()
            hay_res = (n.get("res_id") or "").lower()
            if needle in hay_desc or needle in hay_text or needle in hay_res:
                matches.append(n)
        if not matches:
            print(json.dumps({"ok": False, "error": f"Không tìm thấy phần tử UI khớp '{match}' trên {serial}"}, ensure_ascii=False))
            sys.exit(1)
        # Ưu tiên node có clickable=True
        clickable_matches = [m for m in matches if m.get("clickable")]
        pool = clickable_matches if clickable_matches else matches
        chosen = pool[min(max(match_index, 0), len(pool) - 1)]
        tx, ty = chosen["cx"], chosen["cy"]
        subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(tx), str(ty)], check=False)
        print(json.dumps({"ok": True, "tapped": [tx, ty], "matched_node": chosen, "total_matches": len(matches)}, ensure_ascii=False))
        return

    if x is None or y is None:
        print(json.dumps({"ok": False, "error": "Cần truyền --x và --y hoặc --match"}, ensure_ascii=False))
        sys.exit(1)
    subprocess.run([sdk_adb, "-s", serial, "shell", "input", "tap", str(x), str(y)], check=False)
    print(json.dumps({"ok": True, "tapped": [x, y], "serial": serial}, ensure_ascii=False))

def adb_type_text(serial, text):
    sdk_adb = _resolve_adb_binary()
    if not text:
        print(json.dumps({"ok": False, "error": "Nội dung --text rỗng"}, ensure_ascii=False))
        sys.exit(1)

    has_non_ascii = any(ord(ch) > 127 for ch in text)
    ime_list_res = subprocess.run([sdk_adb, "-s", serial, "shell", "ime", "list", "-s"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
    installed_imes = [ln.strip() for ln in (ime_list_res.stdout or "").splitlines() if ln.strip()]
    adb_ime = next((i for i in installed_imes if "adbkeyboard" in i.lower()), None)
    method_used = "none"

    if adb_ime:
        cur_ime_res = subprocess.run([sdk_adb, "-s", serial, "shell", "settings", "get", "secure", "default_input_method"], stdout=subprocess.PIPE, text=True, check=False)
        prev_ime = (cur_ime_res.stdout or "").strip()
        subprocess.run([sdk_adb, "-s", serial, "shell", "ime", "enable", adb_ime], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        subprocess.run([sdk_adb, "-s", serial, "shell", "ime", "set", adb_ime], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        time.sleep(0.4)
        b64_txt = base64.b64encode(text.encode("utf-8")).decode("utf-8")
        subprocess.run([sdk_adb, "-s", serial, "shell", "am", "broadcast", "-a", "ADB_INPUT_B64", "--es", "msg", b64_txt], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        time.sleep(0.5)
        if prev_ime and prev_ime != "null" and prev_ime != adb_ime:
            subprocess.run([sdk_adb, "-s", serial, "shell", "ime", "set", prev_ime], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
        method_used = "adb_keyboard_b64"
    elif has_non_ascii:
        # Thử đẩy vào clipboard Android (hỗ trợ UTF-8 đầy đủ trên nhiều bản Android 11-16) rồi dán (KEYCODE_PASTE = 279)
        clip_res = subprocess.run([sdk_adb, "-s", serial, "shell", "cmd", "clipboard", "set-text", text], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
        if clip_res.returncode == 0:
            time.sleep(0.3)
            subprocess.run([sdk_adb, "-s", serial, "shell", "input", "keyevent", "279"], check=False)
            time.sleep(0.4)
            method_used = "cmd_clipboard_paste"
        else:
            # Fallback Android service call clipboard hoặc input text ASCII
            b64_txt = base64.b64encode(text.encode("utf-8")).decode("utf-8")
            subprocess.run([sdk_adb, "-s", serial, "shell", "am", "broadcast", "-a", "clipper.set", "-e", "text", text], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
            subprocess.run([sdk_adb, "-s", serial, "shell", "input", "keyevent", "279"], check=False)
            time.sleep(0.4)
            method_used = "clipper_or_paste"
    else:
        esc = text.replace("\\\\", "\\\\\\\\").replace("'", "\\\\'").replace('"', '\\\\"').replace(" ", "%s")
        subprocess.run([sdk_adb, "-s", serial, "shell", "input", "text", esc], check=False)
        time.sleep(0.4)
        method_used = "adb_input_ascii"

    # Kiểm tra nhanh xem EditText đang focus có nhận được văn bản hay chưa
    verify_texts = []
    data, _ = _dump_ui_nodes(serial)
    if data:
        for n in data["nodes"]:
            if n.get("editable") and n.get("text"):
                verify_texts.append(n["text"])

    warning = None
    if has_non_ascii and not any(text[:6].lower() in vt.lower() for vt in verify_texts) and method_used != "adb_keyboard_b64":
        warning = "Thiết bị chưa cài ADBKeyboard và clipboard hệ thống không dán được tiếng Việt có dấu. Hãy kiểm tra EditText bằng ui-dump hoặc cài ADBKeyboard trên máy ảo."

    print(json.dumps({
        "ok": warning is None,
        "method": method_used,
        "requested_text": text,
        "edittext_values": verify_texts,
        "warning": warning,
    }, ensure_ascii=False))

def adb_screenshot_cmd(serial, out_path):
    sdk_adb = _resolve_adb_binary()
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    res = subprocess.run([sdk_adb, "-s", serial, "exec-out", "screencap", "-p"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False, timeout=20)
    if res.returncode != 0 or not res.stdout:
        print(json.dumps({"ok": False, "error": res.stderr.decode("utf-8", errors="ignore")}, ensure_ascii=False))
        sys.exit(1)
    with open(out_path, "wb") as f:
        f.write(res.stdout)
    print(json.dumps({"ok": True, "path": os.path.abspath(out_path), "bytes": len(res.stdout)}, ensure_ascii=False))

def main():
    parser = argparse.ArgumentParser(description="MXH Auto CLI Tool for Local CLI Agents")
    subparsers = parser.add_subparsers(dest="command")

    # list-profiles
    subparsers.add_parser("list-profiles", help="Lấy danh sách các nhân vật nuôi nick (profiles)")

    # open-browser
    p_open = subparsers.add_parser("open-browser", help="Mở trình duyệt riêng cho nhân vật")
    p_open.add_argument("--ip", help="Địa chỉ IP nhân vật")
    p_open.add_argument("--ips", nargs="+", help="Danh sách các IP")
    p_open.add_argument("--url", help="URL cần mở (facebook, tiktok, v.v.)")

    # close-browser
    p_close = subparsers.add_parser("close-browser", help="Đóng trình duyệt nhân vật")
    p_close.add_argument("--ip", help="Địa chỉ IP nhân vật")
    p_close.add_argument("--ips", nargs="+", help="Danh sách các IP")

    # open-device
    p_dev = subparsers.add_parser("open-device", help="Khởi chạy máy ảo Android")
    p_dev.add_argument("--ip", help="IP nhân vật")
    p_dev.add_argument("--ips", nargs="+", help="Danh sách các IP nhân vật")
    p_dev.add_argument("--type", default="mobile", help="Loại thiết bị: mobile hoặc tablet")
    p_dev.add_argument("--avd", help="Tên máy ảo AVD")

    # close-device
    p_cdev = subparsers.add_parser("close-device", help="Tắt máy ảo Android")
    p_cdev.add_argument("--ip", help="IP nhân vật")
    p_cdev.add_argument("--ips", nargs="+", help="Danh sách các IP nhân vật")

    # fast-action
    p_act = subparsers.add_parser("fast-action", help="Gửi chạm tọa độ nhanh (CHƯA kiểm chứng UI) cho nhân vật")
    p_act.add_argument("--ip", help="IP nhân vật")
    p_act.add_argument("--ips", nargs="+", help="Danh sách các IP nhân vật")
    p_act.add_argument("--platform", default="facebook", choices=["facebook", "tiktok"], help="Nền tảng MXH")
    p_act.add_argument("--action", default="like", choices=["like", "comment", "like_and_comment"], help="Hành động")
    p_act.add_argument("--url", help="URL video/bài viết")
    p_act.add_argument("--comment", help="Nội dung bình luận")

    # ui-dump
    p_ui = subparsers.add_parser("ui-dump", help="Đọc cây giao diện Android thật kèm tọa độ tâm (cx, cy) từng nút")
    p_ui.add_argument("--serial", required=True, help="ADB serial (vd: emulator-5554)")

    # adb-tap
    p_tap = subparsers.add_parser("adb-tap", help="Chạm tọa độ hoặc tự dò theo nhãn text/content-desc trên Android")
    p_tap.add_argument("--serial", required=True, help="ADB serial")
    p_tap.add_argument("--x", type=int, help="Tọa độ X")
    p_tap.add_argument("--y", type=int, help="Tọa độ Y")
    p_tap.add_argument("--match", help="Chuỗi khớp text/content-desc/resource-id")
    p_tap.add_argument("--index", type=int, default=0, help="Thứ tự node khớp nếu có nhiều kết quả")

    # adb-type
    p_type = subparsers.add_parser("adb-type", help="Nhập văn bản (hỗ trợ tiếng Việt UTF-8) vào ô đang chọn trên Android")
    p_type.add_argument("--serial", required=True, help="ADB serial")
    p_type.add_argument("--text", required=True, help="Văn bản cần nhập")

    # adb-screenshot
    import tempfile
    p_shot = subparsers.add_parser("adb-screenshot", help="Chụp ảnh màn hình thiết bị Android để kiểm chứng trực quan")
    p_shot.add_argument("--serial", required=True, help="ADB serial")
    p_shot.add_argument("--out", default=os.path.join(tempfile.gettempdir(), "mxh_android_screen.png"), help="Đường dẫn file PNG lưu ảnh")

    args = parser.parse_args()
    if args.command == "list-profiles":
        list_profiles()
    elif args.command == "open-browser":
        ips = []
        if args.ip: ips.append(args.ip)
        if args.ips: ips.extend(args.ips)
        open_browser(ips, args.url)
    elif args.command == "close-browser":
        ips = []
        if args.ip: ips.append(args.ip)
        if args.ips: ips.extend(args.ips)
        close_browser(ips)
    elif args.command == "open-device":
        ips = []
        if args.ip: ips.append(args.ip)
        if args.ips: ips.extend(args.ips)
        for ip in ips:
            open_device(ip, args.type, args.avd)
    elif args.command == "close-device":
        ips = []
        if args.ip: ips.append(args.ip)
        if args.ips: ips.extend(args.ips)
        if ips:
            for ip in ips:
                close_device(ip)
        else:
            close_device(None)
    elif args.command == "fast-action":
        ips = []
        if args.ip: ips.append(args.ip)
        if args.ips: ips.extend(args.ips)
        if not ips:
            print("Lỗi: Cần cung cấp --ip hoặc --ips", file=sys.stderr)
            sys.exit(1)
        fast_action(ips, args.platform, args.action, args.url, args.comment)
    elif args.command == "ui-dump":
        ui_dump_cmd(args.serial)
    elif args.command == "adb-tap":
        adb_tap_cmd(args.serial, x=args.x, y=args.y, match=args.match, match_index=args.index)
    elif args.command == "adb-type":
        adb_type_text(args.serial, args.text)
    elif args.command == "adb-screenshot":
        adb_screenshot_cmd(args.serial, args.out)
    else:
        parser.print_help()

if __name__ == "__main__":
    main()
''';

    await scriptFile.writeAsString(scriptContent);
    try {
      await Process.run('chmod', ['+x', scriptPath]);
    } catch (_) {}

    return scriptPath;
  }

  /// Xây dựng Full System Instructions kèm hướng dẫn thực thi công cụ terminal
  /// và thông tin danh sách nhân vật cho Local CLI Agent (agy, claude, gemini...)
  Future<String> buildCliSystemContext({String? workingDir}) async {
    final helperPath = await ensureCliHelperInstalled();
    final personas = await _personaService.loadSavedPersonas();

    final buffer = StringBuffer();
    buffer.writeln('=== QUY TẮC BẮT BUỘC DÀNH CHO LOCAL CLI AI AGENT ===');
    buffer.writeln('Bạn là AI Agent tự động hóa mạng xã hội (MXH) chạy trực tiếp trên máy local của người dùng.');
    buffer.writeln('Bạn có toàn quyền sử dụng terminal để khởi chạy trình duyệt, tương tác với tài khoản và điều khiển thiết bị.');
    buffer.writeln('');
    buffer.writeln('BỘ CÔNG CỤ ĐIỀU KHIỂN ĐƯỢC CẤP SẴN TRÊN MÁY:');
    buffer.writeln('Đường dẫn công cụ helper: `$helperPath` (hoặc lệnh `mxh-tool`)');
    buffer.writeln('1. Mở trình duyệt nuôi nick cho 1 nhân vật:');
    buffer.writeln('   $helperPath open-browser --ip <IP> --url <URL_TRANG_WEB>');
    buffer.writeln('2. Mở trình duyệt đồng loạt cho NHIỀU nhân vật (khi Scope có nhiều nhân vật):');
    buffer.writeln('   $helperPath open-browser --ips <IP1> <IP2> <IP3> ... --url <URL_TRANG_WEB>');
    buffer.writeln('3. Đóng trình duyệt của nhân vật:');
    buffer.writeln('   $helperPath close-browser --ip <IP>');
    buffer.writeln('   $helperPath close-browser --ips <IP1> <IP2> ...');
    buffer.writeln('4. Mở thiết bị máy ảo Android cho nhân vật (hỗ trợ cả --ip và --ips):');
    buffer.writeln('   $helperPath open-device --ip <IP>');
    buffer.writeln('   $helperPath open-device --ips <IP1> <IP2> ...');
    buffer.writeln('5. Đóng thiết bị máy ảo Android:');
    buffer.writeln('   $helperPath close-device --ip <IP>');
    buffer.writeln('   $helperPath close-device --ips <IP1> <IP2> ...');
    buffer.writeln('6. ĐIỀU KHIỂN & KIỂM CHỨNG GIAO DIỆN ANDROID THẬT (BẮT BUỘC DÙNG CHO LIKE / COMMENT / ĐĂNG BÀI / LIVESTREAM):');
    buffer.writeln('   - Đọc toàn bộ các nút/chữ trên màn hình Android kèm tọa độ tâm (cx, cy) và trạng thái selected/focused:');
    buffer.writeln('     $helperPath ui-dump --serial <ADB_SERIAL>');
    buffer.writeln('   - Chạm đúng nút theo tọa độ hoặc theo nhãn text/content-desc:');
    buffer.writeln('     $helperPath adb-tap --serial <ADB_SERIAL> --x <CX> --y <CY>');
    buffer.writeln('     $helperPath adb-tap --serial <ADB_SERIAL> --match "<NHÃN_NÚT>"');
    buffer.writeln('   - Nhập văn bản (hỗ trợ tiếng Việt UTF-8) vào ô đang chọn:');
    buffer.writeln('     $helperPath adb-type --serial <ADB_SERIAL> --text "<NỘI_DUNG>"');
    buffer.writeln('   - Chụp ảnh màn hình thiết bị để quan sát và kiểm chứng trực quan:');
    buffer.writeln('     $helperPath adb-screenshot --serial <ADB_SERIAL> --out /tmp/mxh_screen.png');
    buffer.writeln('   - CẢNH BÁO: KHÔNG dùng `fast-action` như đường tắt mà không kiểm chứng! `fast-action` chỉ chạm tọa độ cố định mù, rất dễ trượt. Bắt buộc phải dùng `ui-dump` (và `adb-screenshot` nếu cần) để thao tác đúng tọa độ thật và xác nhận kết quả thực tế!');
    buffer.writeln('7. Tra cứu danh sách nhân vật:');
    buffer.writeln('   $helperPath list-profiles');
    buffer.writeln('8. ĐIỀU KHIỂN TRANG WEB THẬT (bấm nút, gõ chữ, tải video lên Facebook...):');
    buffer.writeln('   Trình duyệt profile cô lập được mở kèm Chrome DevTools Protocol. Cổng nằm ở dòng đầu file');
    buffer.writeln('   ~/.agent_mxh_auto/browser_profiles/<ip_IP hoặc ek_PROFILEKEY>/DevToolsActivePort (dấu . và # thay bằng _).');
    buffer.writeln('   Danh sách tab: http://127.0.0.1:<port>/json/list. Dùng CDP (Runtime.evaluate, Input.dispatchMouseEvent, Input.insertText, DOM.setFileInputFiles) để thao tác thật.');
    buffer.writeln('   Mở trình duyệt xong KHÔNG có nghĩa là đã làm xong việc: phải thao tác tiếp đến khi kiểm chứng được kết quả.');
    buffer.writeln('');

    // Trích xuất các khóa định danh nhân vật (ProfileKey / entryKey) trong Scope hiện tại nếu có
    final scopeIps = <String>[];
    if (workingDir != null && workingDir.isNotEmpty) {
      final keyMatches = RegExp(r'ProfileKey:\s*([0-9a-zA-Z\.\:\_\-#]+)').allMatches(workingDir);
      for (final m in keyMatches) {
        final keyStr = m.group(1)?.trim();
        if (keyStr != null && keyStr.isNotEmpty && !scopeIps.contains(keyStr)) {
          scopeIps.add(keyStr);
        }
      }
      if (scopeIps.isEmpty) {
        final ipRegex = RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}(?:##\d+)?\b');
        final matches = ipRegex.allMatches(workingDir);
        for (final m in matches) {
          final ipStr = m.group(0);
          if (ipStr != null && !scopeIps.contains(ipStr)) {
            scopeIps.add(ipStr);
          }
        }
      }
    }
    // Fallback: Chỉ lấy từ PersonaService activeScopeIps khi workingDir KHÔNG chỉ định nhân vật cụ thể
    if (scopeIps.isEmpty) {
      for (final activeIp in _personaService.activeScopeIps) {
        if (!scopeIps.contains(activeIp)) {
          scopeIps.add(activeIp);
        }
      }
    }

    if (workingDir != null && workingDir.isNotEmpty) {
      buffer.writeln('PHẠM VI (SCOPE) CHỈ ĐỊNH CHO PHIÊN NÀY:');
      buffer.writeln(workingDir);
      buffer.writeln('');
      if (scopeIps.isNotEmpty) {
        buffer.writeln('DANH SÁCH ${scopeIps.length} MÃ ĐỊNH NHÂN VẬT (PROFILE KEY) ĐƯỢC CHỈ ĐỊNH TRONG SCOPE:');
        buffer.writeln(scopeIps.join(' '));
        buffer.writeln('');
      }
    }

    if (personas.isNotEmpty) {
      buffer.writeln('DANH SÁCH TOÀN BỘ NHÂN VẬT & KHÓA ĐỊNH DANH TRÊN HỆ THỐNG:');
      for (final p in personas.values) {
        final emailStr = (p.email != null && p.email!.isNotEmpty) ? ' | Email: ${p.email}' : '';
        buffer.writeln('- ProfileKey: ${p.effectiveEntryKey} | IP: ${p.ip} | Tên: ${p.name} | Giới tính: ${p.gender} | Tuổi: ${p.age}$emailStr');
        if (p.bio.isNotEmpty) {
          buffer.writeln('  Tiểu sử: ${p.bio}');
        }
      }
      buffer.writeln('');
    }

    buffer.writeln('QUY TẮC ĐIỀU KHIỂN & MỞ THIẾT BỊ / TRÌNH DUYỆT BẮT BUỘC:');
    buffer.writeln('- TRÌNH DUYỆT & THIẾT BỊ ĐÃ ĐƯỢC ÉP DÙNG PROXY SOCKS5 SSH THEO TỪNG IP:');
    buffer.writeln('  Khi chạy lệnh `open-device --ip <IP>`, hệ thống tự động khởi tạo hầm SOCKS5 SSH, kích hoạt HTTP bridge và cấu hình proxy toàn phần (Android Emulator flag `-http-proxy` và ADB global proxy `10.0.2.2:<port>`). Tất cả lưu lượng mạng của máy ảo đều đi qua IP sạch của nhân vật đó.');
    buffer.writeln('  Khi chạy `close-device --ip <IP>`, hệ thống tự động tắt máy ảo, gỡ proxy và dọn dẹp hầm SSH tương ứng.');
    buffer.writeln('');
    final isDeviceTarget = workingDir != null && (workingDir.contains('THIẾT BỊ / DEVICE') || workingDir.contains('open_profile_device'));
    if (isDeviceTarget) {
      buffer.writeln('- CHẾ ĐỘ THỰC THI HIỆN TẠI ĐƯỢC CHỈ ĐỊNH: THIẾT BỊ / MÁY ẢO ANDROID (AVD).');
      buffer.writeln('  TUYỆT ĐỐI KHÔNG SỬ DỤNG `open-browser` vì người dùng đang yêu cầu chạy trên Thiết bị / Android Emulator.');
      if (scopeIps.isNotEmpty) {
        buffer.writeln('  QUAN TRỌNG: Scope có ${scopeIps.length} nhân vật (${scopeIps.join(', ')}).');
        buffer.writeln('  BẮT BUỘC PHẢI THỰC THI TÁC VỤ CHO TOÀN BỘ ${scopeIps.length} NHÂN VẬT, TUYỆT ĐỐI KHÔNG ĐƯỢC CHỈ CHẠY 1 NGƯỜI.');
        buffer.writeln('  + Nếu người dùng yêu cầu tương tác (like, thả tim, bình luận, đăng bài, xem livestream) trên app Android:');
        buffer.writeln('    1) Đảm bảo thiết bị đang mở (nếu chưa có ADB serial sẵn thì chạy `$helperPath open-device --ip <IP>`).');
        buffer.writeln('    2) Mở URL trực tiếp trong ứng dụng MXH native trên thiết bị (KHÔNG mở bằng Chrome): với Facebook dùng `adb -s <SERIAL> shell am start -a android.intent.action.VIEW -d \'fb://facewebmodal/f?href=<URL_ENCODED>\' -p com.facebook.katana`, với TikTok/YouTube/Instagram luôn gắn `-p <package>` tương ứng rồi chờ app tải xong.');
        buffer.writeln('    3) Dùng `$helperPath ui-dump --serial <SERIAL>` (và `adb-screenshot` nếu cần) để đọc chính xác nút thật, bấm bằng `$helperPath adb-tap`, nhập chữ bằng `$helperPath adb-type`.');
        buffer.writeln('    4) Gọi lại `$helperPath ui-dump --serial <SERIAL>` sau khi thao tác để KIỂM CHỨNG 100% nút đã đổi trạng thái hoặc bình luận đã xuất hiện công khai rồi mới kết thúc.');
        buffer.writeln('  + Nếu người dùng chỉ muốn mở máy ảo thiết bị:');
        buffer.writeln('    Chạy ngay: $helperPath open-device --ips ${scopeIps.join(' ')}');
      }
    } else {
      if (scopeIps.length > 1) {
        buffer.writeln('- QUAN TRỌNG: Người dùng đang chọn ${scopeIps.length} nhân vật trong Scope (${scopeIps.join(', ')}).');
        buffer.writeln('- Khi người dùng bảo mở link, xem link, hoặc làm việc chung mà KHÔNG chỉ định đích danh 1 ai: BẮT BUỘC phải mở trình duyệt cho TOÀN BỘ ${scopeIps.length} nhân vật bằng cách truyền toàn bộ danh sách IP vào tham số `--ips`:');
        buffer.writeln('  Lệnh mẫu: $helperPath open-browser --ips ${scopeIps.join(' ')} --url <URL>');
        buffer.writeln('- TUYỆT ĐỐI KHÔNG được chỉ chọn 1 người đầu tiên mà bỏ quên các nhân vật còn lại trong Scope.');
      } else if (scopeIps.length == 1) {
        buffer.writeln('- Scope hiện tại chỉ chọn đúng 1 nhân vật: IP ${scopeIps.first}. BẮT BUỘC chỉ mở 1 trình duyệt cho IP này:');
        buffer.writeln('  Lệnh mẫu: $helperPath open-browser --ip ${scopeIps.first} --url <URL>');
      } else {
        buffer.writeln('- Khi người dùng yêu cầu mở trình duyệt, xem link hoặc auto tương tác, BẮT BUỘC phải chạy lệnh `$helperPath open-browser` bằng terminal.');
      }
    }
    buffer.writeln('- BẮT BUỘC phải thực thi lệnh terminal thực tế để mở cửa sổ trên màn hình người dùng.');
    buffer.writeln('- TUYỆT ĐỐI KHÔNG giải thích vòng vo về headless mode hay khuyên người dùng tự mở lệnh.');
    buffer.writeln('- Sau khi thực thi lệnh, hãy báo cáo chi tiết danh sách tất cả các nhân vật/IP đã được mở thành công.');
    buffer.writeln('');
    buffer.writeln('QUY TẮC ĐỌC BÀI BÁO & XEM VIDEO TRÊN WEBSITE (AGENT RULES):');
    buffer.writeln('1. Khi đọc bài báo: Mở bằng profile của nhân vật, đóng quảng cáo pop-up, cuộn đọc từng đoạn với độ trễ tự nhiên (3-8 giây mỗi đoạn), cuộn tối thiểu 70% trang, trích xuất luận điểm chính.');
    buffer.writeln('2. Khi xem video: Định vị phần tử video/iframe, cuộn vào giữa khung nhìn, kích hoạt phát, duy trì thời gian xem tối thiểu (45 giây - 2 phút hoặc 80% video ngắn), nắm bắt tiêu đề/phụ đề để hiểu nội dung.');
    buffer.writeln('3. Khi tóm tắt hoặc viết bình luận tương tác: Bắt buộc bám sát tính cách, lứa tuổi và tiểu sử của đúng nhân vật được giao.');

    return buffer.toString();
  }
}
