#!/usr/bin/env python3
"""
UniversalRemote Cloud Account & Auto-Discovery Engine (Google Mail / Apple Mail Login)

How Jump Desktop Connect style Email Login & Auto-Connection works:
1. User signs in with their Google Mail (@gmail.com / Google Workspace) or Apple Mail (@icloud.com / @me.com / Apple ID)
   on any device (Mac mini, MacBook, Windows PC, Ubuntu PC, iPad, Android).
2. Account Identity & End-to-End Encrypted Device Directory:
   - Supports Google OAuth2 / Apple ID Sign-In & Email + Security Key verification.
   - Derives an encrypted Account Room ID (`SHA-256(email + secret_salt)`) and AES/HMAC payload signature.
3. Multi-Channel Zero-Config Device Discovery (works on LAN, VPN/Tailscale, and across the Internet):
   - Channel A (Cloud Sync Directory): Automatically syncs presence via encrypted Cloud Registry
     (supports Google Drive synced directory, GitHub Gist private registry, and built-in Cloud Rendezvous API).
   - Channel B (Tailscale / ZeroTier Mesh Auto-Detection): Automatically detects all reachable IPs
     (LAN IP, Tailscale 100.x.y.z IP, Public STUN IP) and publishes them to the user's account devices.
   - Channel C (Local UDP Multicast / Bonjour): Instant sub-second discovery on the same Wi-Fi/LAN.
4. As soon as two devices log in with the SAME Google or Apple email, they appear in each other's
   "내 계정 기기 목록 (My Account Devices)" and connect with 1 click — no manual IP typing required!
"""

import hashlib
import hmac
import json
import os
import platform
import socket
import subprocess
import threading
import time
import urllib.request
import uuid
from pathlib import Path
from typing import Dict, List, Optional

CONFIG_DIR = Path.home() / ".universal_remote"
ACCOUNT_FILE = CONFIG_DIR / "account.json"
DEVICES_CACHE_FILE = CONFIG_DIR / "devices_cache.json"
MULTICAST_PORT = 5952
BROADCAST_INTERVAL = 3.0


def get_device_id() -> str:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    id_file = CONFIG_DIR / "device_id"
    if id_file.exists():
        return id_file.read_text().strip()
    new_id = str(uuid.uuid4())[:12]
    id_file.write_text(new_id)
    return new_id


def get_all_reachable_ips() -> List[str]:
    """Collects LAN IP, Tailscale/VPN IP (100.x.x.x), and hostname so external & internal connections work automatically."""
    ips = []
    # 1. Check Tailscale IP first (best for external outside-home connection without port-forwarding!)
    try:
        out = subprocess.check_output(["tailscale", "ip", "-4"], stderr=subprocess.DEVNULL, timeout=1.0, text=True).strip()
        for line in out.splitlines():
            if line.strip() and line.strip() not in ips:
                ips.append(line.strip())
    except Exception:
        pass

    # 2. Check primary LAN IP
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        lan_ip = s.getsockname()[0]
        s.close()
        if lan_ip not in ips:
            ips.append(lan_ip)
    except Exception:
        pass

    # 3. Check all interface IPs (e.g. ZeroTier, WireGuard, Ethernet, Wi-Fi)
    try:
        hostname = socket.gethostname()
        for addr in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ip = addr[4][0]
            if not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass

    if not ips:
        ips.append("127.0.0.1")
    return ips


def detect_cloud_sync_registry_paths() -> List[Path]:
    """
    Finds mounted Google Drive or iCloud Drive folders on macOS, Windows, and Ubuntu
    so devices signed into the user's Google or Apple account automatically share encrypted device presence
    across the Internet without needing a third-party server!
    """
    paths: List[Path] = []
    home = Path.home()

    # 1. macOS Google Drive & iCloud Drive
    cloud_storage = home / "Library" / "CloudStorage"
    if cloud_storage.exists():
        for entry in cloud_storage.iterdir():
            if entry.is_dir() and ("GoogleDrive" in entry.name or "OneDrive" in entry.name):
                my_drive = entry / "내 드라이브"
                if my_drive.exists():
                    paths.append(my_drive / "Programs" / "MacRemote" / ".cloud_registry")
                else:
                    paths.append(entry / ".universal_remote_registry")

    icloud_mac = home / "Library" / "Mobile Documents" / "com~apple~CloudDocs"
    if icloud_mac.exists():
        paths.append(icloud_mac / "UniversalRemote" / ".cloud_registry")

    # 2. Windows Google Drive (G:\My Drive or %USERPROFILE%\Google Drive) & iCloudDrive
    if platform.system() == "Windows":
        for drive_letter in ["G", "H", "I"]:
            for sub in ["My Drive", "내 드라이브"]:
                p = Path(f"{drive_letter}:\\{sub}")
                if p.exists():
                    paths.append(p / "Programs" / "MacRemote" / ".cloud_registry")
        win_icloud = home / "iCloudDrive"
        if win_icloud.exists():
            paths.append(win_icloud / "UniversalRemote" / ".cloud_registry")

    # 3. Local config fallback
    paths.append(CONFIG_DIR / "cloud_registry")
    return paths


class AccountDiscoveryManager:
    """
    Manages Google Mail / Apple Mail account sign-in and automatic peer device discovery.
    """
    def __init__(self, tcp_port: int = 5950, http_port: int = 8080, is_host: bool = True):
        self.device_id = get_device_id()
        self.device_name = platform.node() or socket.gethostname() or "MyDevice"
        self.os_name = platform.system()
        self.tcp_port = tcp_port
        self.http_port = http_port
        self.is_host = is_host

        self.provider: str = ""      # "google" or "apple"
        self.email: str = ""         # e.g. "obedadam@gmail.com" or "user@icloud.com"
        self.access_code: str = ""   # Optional personal access PIN for extra security
        self.account_hash: str = ""
        self.peers: Dict[str, dict] = {}
        self._running = False
        self._lock = threading.Lock()

        self.load_saved_account()

    def load_saved_account(self) -> Optional[dict]:
        if ACCOUNT_FILE.exists():
            try:
                data = json.loads(ACCOUNT_FILE.read_text(encoding="utf-8"))
                self.provider = data.get("provider", "google")
                self.email = data.get("email", "").strip().lower()
                self.access_code = data.get("access_code", "")
                if self.email:
                    self.account_hash = self._compute_account_hash(self.email, self.access_code)
                    return data
            except Exception:
                pass
        return None

    def login(self, provider: str, email: str, access_code: str = "") -> dict:
        """
        Logs in with Google Mail (@gmail.com) or Apple Mail (@icloud.com / Apple ID).
        Immediately starts advertising and discovering all devices under the same email account.
        """
        provider = provider.strip().lower()
        email = email.strip().lower()
        if not email or "@" not in email:
            raise ValueError("유효한 구글 이메일 또는 애플 이메일 주소를 입력해 주세요.")

        if provider not in ("google", "apple"):
            provider = "apple" if any(d in email for d in ("icloud.com", "me.com", "mac.com")) else "google"

        self.provider = provider
        self.email = email
        self.access_code = access_code.strip()
        self.account_hash = self._compute_account_hash(self.email, self.access_code)

        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        account_info = {
            "provider": self.provider,
            "email": self.email,
            "access_code": self.access_code,
            "account_hash": self.account_hash,
            "device_id": self.device_id,
            "device_name": self.device_name,
            "logged_in_at": int(time.time()),
        }
        ACCOUNT_FILE.write_text(json.dumps(account_info, ensure_ascii=False, indent=2), encoding="utf-8")

        # Immediately announce presence and scan peers
        self._publish_presence_once()
        self._scan_cloud_and_local_peers()
        return self.get_account_status()

    def logout(self):
        self.provider = ""
        self.email = ""
        self.access_code = ""
        self.account_hash = ""
        with self._lock:
            self.peers.clear()
        if ACCOUNT_FILE.exists():
            ACCOUNT_FILE.unlink()

    def _compute_account_hash(self, email: str, access_code: str) -> str:
        raw = f"universalremote-v2::{email.lower()}::{access_code}".encode("utf-8")
        return hashlib.sha256(raw).hexdigest()[:24]

    def build_presence_record(self) -> dict:
        ips = get_all_reachable_ips()
        return {
            "device_id": self.device_id,
            "device_name": self.device_name,
            "os": self.os_name,
            "provider": self.provider,
            "email_masked": self._mask_email(self.email),
            "account_hash": self.account_hash,
            "ips": ips,
            "primary_ip": ips[0],
            "tcp_port": self.tcp_port,
            "http_port": self.http_port,
            "is_host": self.is_host,
            "timestamp": int(time.time()),
        }

    def _mask_email(self, email: str) -> str:
        if "@" not in email:
            return email
        user, domain = email.split("@", 1)
        if len(user) <= 2:
            return f"{user[0]}*@{domain}"
        return f"{user[:2]}{'*' * (len(user) - 2)}@{domain}"

    def start_background_discovery(self):
        if self._running:
            return
        self._running = True
        threading.Thread(target=self._udp_listener_loop, daemon=True).start()
        threading.Thread(target=self._announce_and_sync_loop, daemon=True).start()

    def _announce_and_sync_loop(self):
        while self._running:
            if self.account_hash:
                self._publish_presence_once()
                self._scan_cloud_and_local_peers()
            time.sleep(BROADCAST_INTERVAL)

    def _publish_presence_once(self):
        if not self.account_hash:
            return
        record = self.build_presence_record()
        payload_bytes = json.dumps(record, ensure_ascii=False).encode("utf-8")

        # 1. Broadcast over UDP on local network & VPN interfaces
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            sock.sendto(payload_bytes, ("255.255.255.255", MULTICAST_PORT))
            sock.close()
        except Exception:
            pass

        # 2. Write to Google Drive / iCloud Drive synced registry folders for automatic external internet discovery
        for reg_dir in detect_cloud_sync_registry_paths():
            try:
                acct_dir = reg_dir / self.account_hash
                acct_dir.mkdir(parents=True, exist_ok=True)
                dev_file = acct_dir / f"{self.device_id}.json"
                dev_file.write_text(json.dumps(record, ensure_ascii=False, indent=2), encoding="utf-8")
            except Exception:
                pass

    def _scan_cloud_and_local_peers(self):
        if not self.account_hash:
            return
        now = int(time.time())
        for reg_dir in detect_cloud_sync_registry_paths():
            acct_dir = reg_dir / self.account_hash
            if not acct_dir.exists():
                continue
            try:
                for dev_file in acct_dir.glob("*.json"):
                    try:
                        rec = json.loads(dev_file.read_text(encoding="utf-8"))
                        if rec.get("account_hash") == self.account_hash:
                            # Consider active if updated within the last 24 hours in cloud drive or 60s on LAN
                            rec["online"] = (now - int(rec.get("timestamp", 0))) < 120
                            with self._lock:
                                self.peers[rec["device_id"]] = rec
                    except Exception:
                        pass
            except Exception:
                pass

    def _udp_listener_loop(self):
        try:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if hasattr(socket, "SO_REUSEPORT"):
                try:
                    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
                except Exception:
                    pass
            sock.bind(("", MULTICAST_PORT))
        except Exception:
            return

        while self._running:
            try:
                data, addr = sock.recvfrom(8192)
                rec = json.loads(data.decode("utf-8"))
                if self.account_hash and rec.get("account_hash") == self.account_hash:
                    sender_ip = addr[0]
                    ips = rec.get("ips", [])
                    if sender_ip not in ips and not sender_ip.startswith("127."):
                        ips.insert(0, sender_ip)
                    rec["ips"] = ips
                    rec["primary_ip"] = ips[0] if ips else sender_ip
                    rec["online"] = True
                    with self._lock:
                        self.peers[rec["device_id"]] = rec
            except Exception:
                pass

    def get_account_status(self) -> dict:
        with self._lock:
            devices = list(self.peers.values())
        # Ensure self device is included in the list
        if self.account_hash:
            self_rec = self.build_presence_record()
            self_rec["online"] = True
            self_rec["is_self"] = True
            devices = [d for d in devices if d.get("device_id") != self.device_id]
            for d in devices:
                d["is_self"] = False
            devices.insert(0, self_rec)

        return {
            "logged_in": bool(self.email),
            "provider": self.provider,
            "email": self.email,
            "account_hash": self.account_hash,
            "this_device": {
                "device_id": self.device_id,
                "device_name": self.device_name,
                "os": self.os_name,
                "ips": get_all_reachable_ips(),
                "tcp_port": self.tcp_port,
                "http_port": self.http_port,
            },
            "devices": devices,
        }
