#!/usr/bin/env python3
"""
ToogetCore Unified Cross-Platform Server & Mobile Bridge
Runs natively on:
  - macOS
  - Windows 10 / 11
  - Ubuntu / Linux
  - Android (via ADB Bridge or Termux)
And serves:
  - Native macOS/Windows/Ubuntu TCP Clients (Port 5950)
  - iPadOS / Android / Windows / Ubuntu / macOS Web & PWA Clients & Mobile Screen Hosts (Port 8080)

Zero external mandatory dependencies (uses Python standard library + optional `mss`/`Pillow` if installed,
with automatic OS-native fallback for screen capture on macOS/Windows/Ubuntu/Android).
"""

import asyncio
import base64
import hashlib
import io
import json
import os
import platform
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional, Set

from tooget_engine import (
    HOST_OS,
    UNIVERSAL_KEY_TABLE,
    CrossPlatformInputInjector,
    DisplayResolutionController,
)
from account_discovery import AccountDiscoveryManager

# Optional high-speed screen grabbers (`mss` + `Pillow`) if installed; otherwise OS-native fast capture
try:
    import mss
    from PIL import Image
    HAS_MSS = True
except ImportError:
    HAS_MSS = False


class CrossPlatformScreenCapturer:
    """
    Captures the Host screen across macOS, Windows, Ubuntu, or connected Android (via ADB),
    scaling dynamically to match the connecting client's resolution (MacBook, iPad, Android, Windows, Ubuntu).
    """
    def __init__(self, target_mode: str = "native", adb_serial: Optional[str] = None):
        self.target_mode = target_mode
        self.adb_serial = adb_serial
        self.target_width = 1920
        self.target_height = 1200
        self._temp_file = os.path.join(tempfile.gettempdir(), f"tooget_frame_{os.getpid()}.jpg")

    def set_target_resolution(self, width: int, height: int):
        self.target_width = max(640, min(3840, int(width)))
        self.target_height = max(480, min(2400, int(height)))

    def capture_jpeg_bytes(self) -> Optional[bytes]:
        if self.target_mode == "android_adb" and shutil.which("adb"):
            return self._capture_android_adb()

        if HAS_MSS:
            return self._capture_with_mss()

        if HOST_OS == "Darwin":
            return self._capture_macos_native()
        elif HOST_OS == "Linux":
            return self._capture_ubuntu_native()
        elif HOST_OS == "Windows":
            return self._capture_windows_native()
        return None

    def _capture_with_mss(self) -> Optional[bytes]:
        try:
            with mss.mss() as sct:
                monitor = sct.monitors[1]
                sct_img = sct.grab(monitor)
                img = Image.frombytes("RGB", sct_img.size, sct_img.bgra, "raw", "BGRX")
                if img.size != (self.target_width, self.target_height):
                    img.thumbnail((self.target_width, self.target_height), Image.Resampling.BILINEAR)
                buf = io.BytesIO()
                img.save(buf, format="JPEG", quality=78, optimize=False)
                return buf.getvalue()
        except Exception:
            return None

    def _capture_macos_native(self) -> Optional[bytes]:
        try:
            res = subprocess.run(
                ["screencapture", "-x", "-C", "-t", "jpg", self._temp_file],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=1.5,
            )
            if res.returncode == 0 and os.path.exists(self._temp_file):
                with open(self._temp_file, "rb") as f:
                    return f.read()
        except Exception:
            pass
        return None

    def _capture_ubuntu_native(self) -> Optional[bytes]:
        # Supports X11 (import/scrot/ffmpeg) and Wayland (grim)
        try:
            if shutil.which("scrot"):
                subprocess.run(["scrot", "-o", "-q", "78", self._temp_file], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5)
            elif shutil.which("grim"):
                subprocess.run(["grim", "-t", "jpeg", "-q", "78", self._temp_file], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1.5)
            if os.path.exists(self._temp_file):
                with open(self._temp_file, "rb") as f:
                    return f.read()
        except Exception:
            pass
        return None

    def _capture_windows_native(self) -> Optional[bytes]:
        # Zero-dependency PowerShell .NET Graphics CopyFromScreen fallback when mss/Pillow isn't installed
        ps_script = (
            "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
            "$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; "
            "$bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height); "
            "$g = [System.Drawing.Graphics]::FromImage($bmp); "
            "$g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); "
            f"$bmp.Save('{self._temp_file}', [System.Drawing.Imaging.ImageFormat]::Jpeg); "
            "$g.Dispose(); $bmp.Dispose();"
        )
        try:
            subprocess.run(["powershell", "-NoProfile", "-Command", ps_script], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2.0)
            if os.path.exists(self._temp_file):
                with open(self._temp_file, "rb") as f:
                    return f.read()
        except Exception:
            pass
        return None

    def _capture_android_adb(self) -> Optional[bytes]:
        cmd = ["adb"] + (["-s", self.adb_serial] if self.adb_serial else []) + ["exec-out", "screencap", "-p"]
        try:
            png_bytes = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=2.0)
            if HAS_MSS and png_bytes:
                img = Image.open(io.BytesIO(png_bytes)).convert("RGB")
                buf = io.BytesIO()
                img.save(buf, format="JPEG", quality=78)
                return buf.getvalue()
            return png_bytes
        except Exception:
            return None


# ============================================================================
# ZERO-DEPENDENCY ASYNC HTTP + WEBSOCKET + NATIVE TCP (5950) SERVER
# ============================================================================
class ToogetServer:
    def __init__(self, http_port: int = 8080, tcp_port: int = 5950, target_mode: str = "native", adb_serial: Optional[str] = None, email: Optional[str] = None):
        self.http_port = http_port
        self.tcp_port = tcp_port
        self.injector = CrossPlatformInputInjector(target_mode=target_mode, adb_serial=adb_serial)
        self.capturer = CrossPlatformScreenCapturer(target_mode=target_mode, adb_serial=adb_serial)
        self.account_mgr = AccountDiscoveryManager(tcp_port=tcp_port, http_port=http_port, is_host=True)
        if email:
            provider = "apple" if any(d in email.lower() for d in ("icloud.com", "me.com", "mac.com")) else "google"
            self.account_mgr.login(provider=provider, email=email)
        self.ws_clients: Set[asyncio.StreamWriter] = set()
        self.tcp_clients: Set[asyncio.StreamWriter] = set()
        self.mobile_broadcast_active = False
        self.web_html_path = Path(__file__).parent / "web_client.html"
        self.manifest_path = Path(__file__).parent / "manifest.json"

    async def start(self):
        self.account_mgr.start_background_discovery()
        http_server = await asyncio.start_server(self.handle_http_or_ws, "0.0.0.0", self.http_port)
        tcp_server = await asyncio.start_server(self.handle_native_tcp, "0.0.0.0", self.tcp_port)

        local_ip = self._get_local_ip()
        acct_label = self.account_mgr.email or "Not signed in yet (Sign in via Web UI or --email)"
        print("=" * 74)
        print(f"🌐 Tooget v2.0 Cross-Platform Server Started on {HOST_OS}")
        print("=" * 74)
        print(f"  • Web / iPad / Android / Windows / Ubuntu / Mac URL : http://{local_ip}:{self.http_port}")
        print(f"  • Native Tooget / Desktop TCP Port               : {local_ip}:{self.tcp_port}")
        print(f"  • Google / Apple Account Auto-Discovery             : {acct_label}")
        print("  • Supported Combinations                            : All 25 OS Pairs (Mac/Win/Ubuntu/iPad/Android)")
        print("  • Korean IME Protection                             : 100% Raw Hardware Scancode (Zero Jamo Separation)")
        print("=" * 74)

        asyncio.create_task(self.capture_broadcast_loop())
        async with http_server, tcp_server:
            await asyncio.gather(http_server.serve_forever(), tcp_server.serve_forever())

    def _get_local_ip(self) -> str:
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect(("8.8.8.8", 80))
            ip = s.getsockname()[0]
            s.close()
            return ip
        except Exception:
            return "127.0.0.1"

    # ------------------------------------------------------------------------
    # Native TCP Protocol (Port 5950) — Interoperates directly with Tooget.app
    # ------------------------------------------------------------------------
    async def handle_native_tcp(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
        self.tcp_clients.add(writer)
        try:
            await self.send_tcp_status(writer, "Connected to Tooget Host")
            while True:
                header = await reader.readexactly(5)
                pkt_type = header[0]
                payload_len = struct.unpack(">I", header[1:5])[0]
                payload = await reader.readexactly(payload_len)
                await self.process_incoming_command(pkt_type, payload, source_writer=writer)
        except Exception:
            pass
        finally:
            self.tcp_clients.discard(writer)
            writer.close()

    async def send_tcp_packet(self, writer: asyncio.StreamWriter, pkt_type: int, payload: bytes):
        try:
            header = struct.pack(">BI", pkt_type, len(payload))
            writer.write(header + payload)
            await writer.drain()
        except Exception:
            self.tcp_clients.discard(writer)

    async def send_tcp_status(self, writer: asyncio.StreamWriter, message: str):
        w, h = DisplayResolutionController.shared().get_current_size()
        status = {
            "hostPlatform": HOST_OS,
            "hostResolution": f"{w}x{h}",
            "hostInputSource": self.injector.current_ime_state,
            "message": message,
        }
        await self.send_tcp_packet(writer, 9, json.dumps(status).encode("utf-8"))

    # ------------------------------------------------------------------------
    # HTTP & WebSocket Server (Port 8080) — iPad, Android, Windows, Ubuntu, Mac
    # ------------------------------------------------------------------------
    async def handle_http_or_ws(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
        try:
            request_data = await reader.readuntil(b"\r\n\r\n")
        except Exception:
            writer.close()
            return

        headers_text = request_data.decode("utf-8", errors="ignore")
        lines = headers_text.splitlines()
        req_line = lines[0] if lines else "GET / HTTP/1.1"
        parts = req_line.split()
        method = parts[0].upper() if len(parts) > 0 else "GET"
        path = parts[1] if len(parts) > 1 else "/"

        headers = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() == "websocket":
            ws_key = headers.get("sec-websocket-key", "")
            accept_Val = base64.b64encode(
                hashlib.sha1((ws_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
            ).decode()
            handshake = (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept_Val}\r\n\r\n"
            )
            writer.write(handshake.encode("utf-8"))
            await writer.drain()
            await self.handle_websocket_client(reader, writer)
            return

        content_length = int(headers.get("content-length", "0"))
        body_bytes = await reader.readexactly(content_length) if content_length > 0 else b""

        if path == "/api/account" and method == "GET":
            await self._send_json_response(writer, self.account_mgr.get_account_status())
        elif path == "/api/login" and method == "POST":
            try:
                req_json = json.loads(body_bytes.decode("utf-8"))
                status = self.account_mgr.login(
                    provider=req_json.get("provider", "google"),
                    email=req_json.get("email", ""),
                    access_code=req_json.get("access_code", ""),
                )
                await self._send_json_response(writer, status)
            except Exception as e:
                await self._send_json_response(writer, {"error": str(e)}, status_code=400)
        elif path == "/api/logout" and method == "POST":
            self.account_mgr.logout()
            await self._send_json_response(writer, self.account_mgr.get_account_status())
        elif path == "/manifest.json":
            m_bytes = self.manifest_path.read_bytes() if self.manifest_path.exists() else b"{}"
            resp = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: application/manifest+json; charset=utf-8\r\n"
                f"Content-Length: {len(m_bytes)}\r\n\r\n"
            ).encode("utf-8") + m_bytes
            writer.write(resp)
            await writer.drain()
            writer.close()
        elif path in ("/icon-192.png", "/icon-512.png", "/apple-touch-icon.png", "/tooget.png", "/tooget.ico"):
            icon_file = Path(__file__).parent / path.lstrip("/")
            if icon_file.exists():
                ibytes = icon_file.read_bytes()
                ctype = "image/x-icon" if path.endswith(".ico") else "image/png"
                resp = (
                    "HTTP/1.1 200 OK\r\n"
                    f"Content-Type: {ctype}\r\n"
                    f"Content-Length: {len(ibytes)}\r\n"
                    "Cache-Control: public, max-age=86400\r\n\r\n"
                ).encode("utf-8") + ibytes
                writer.write(resp)
                await writer.drain()
            writer.close()
        else:
            html_bytes = self.web_html_path.read_bytes()
            resp = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: text/html; charset=utf-8\r\n"
                f"Content-Length: {len(html_bytes)}\r\n"
                "Cache-Control: no-cache\r\n\r\n"
            ).encode("utf-8") + html_bytes
            writer.write(resp)
            await writer.drain()
            writer.close()

    async def _send_json_response(self, writer: asyncio.StreamWriter, obj: dict, status_code: int = 200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        status_text = "OK" if status_code == 200 else "Bad Request"
        resp = (
            f"HTTP/1.1 {status_code} {status_text}\r\n"
            "Content-Type: application/json; charset=utf-8\r\n"
            f"Content-Length: {len(body)}\r\n"
            "Cache-Control: no-cache\r\n\r\n"
        ).encode("utf-8") + body
        writer.write(resp)
        await writer.drain()
        writer.close()

    async def handle_websocket_client(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter):
        self.ws_clients.add(writer)
        await self.send_ws_status(writer, "Connected (Raw Hardware Scancode Active)")
        try:
            while True:
                first2 = await reader.readexactly(2)
                opcode = first2[0] & 0x0F
                masked = (first2[1] & 0x80) != 0
                length = first2[1] & 0x7F
                if length == 126:
                    length = struct.unpack(">H", await reader.readexactly(2))[0]
                elif length == 127:
                    length = struct.unpack(">Q", await reader.readexactly(8))[0]
                mask_key = await reader.readexactly(4) if masked else b""
                payload = bytearray(await reader.readexactly(length))
                if masked:
                    for i in range(length):
                        payload[i] ^= mask_key[i % 4]

                if opcode == 0x8:  # Close
                    break
                elif opcode == 0x1:  # Text JSON command
                    await self.process_ws_json(bytes(payload), writer)
                elif opcode == 0x2:  # Binary frame broadcast from iPad / Android / Web Screen Host!
                    self.mobile_broadcast_active = True
                    await self.broadcast_frame_bytes(bytes(payload), exclude_writer=writer)
        except Exception:
            pass
        finally:
            self.ws_clients.discard(writer)
            writer.close()

    async def process_ws_json(self, raw_bytes: bytes, writer: asyncio.StreamWriter):
        try:
            msg = json.loads(raw_bytes.decode("utf-8"))
        except Exception:
            return

        mtype = msg.get("type")
        if mtype == "keyEvent":
            self.injector.inject_key(
                universal_code=msg.get("universalCode", ""),
                is_down=bool(msg.get("isKeyDown", True)),
                shift=bool(msg.get("shiftKey", False)),
                ctrl=bool(msg.get("ctrlKey", False)),
                alt=bool(msg.get("altKey", False)),
                meta=bool(msg.get("metaKey", False)),
                is_ime_toggle=bool(msg.get("isIMEToggle", False)),
            )
            if msg.get("isIMEToggle") and msg.get("isKeyDown"):
                await self.send_ws_status(writer, f"원격 한/영 전환됨: {self.injector.current_ime_state}")

        elif mtype == "mouseEvent":
            self.injector.inject_mouse(
                action=int(msg.get("action", 0)),
                norm_x=float(msg.get("normalizedX", 0.5)),
                norm_y=float(msg.get("normalizedY", 0.5)),
                click_count=int(msg.get("clickCount", 1)),
            )

        elif mtype == "resolutionRequest":
            lw = int(msg.get("logicalWidth", 1440))
            lh = int(msg.get("logicalHeight", 900))
            scale = float(msg.get("scaleFactor", 2.0))
            client_plat = msg.get("clientPlatform", "Client")
            self.capturer.set_target_resolution(int(lw * min(scale, 2.0)), int(lh * min(scale, 2.0)))
            desc = DisplayResolutionController.shared().match_client_resolution(
                lw, lh, scale, target_mode=self.injector.target_mode, adb_serial=self.injector.adb_serial
            )
            await self.send_ws_status(writer, f"[{client_plat} 맞춤] {desc}")

    async def process_incoming_command(self, pkt_type: int, payload: bytes, source_writer: asyncio.StreamWriter):
        try:
            data = json.loads(payload.decode("utf-8"))
        except Exception:
            data = {}

        if pkt_type == 2:  # resolutionRequest
            lw = int(data.get("logicalWidth", 1440))
            lh = int(data.get("logicalHeight", 900))
            scale = float(data.get("scaleFactor", 2.0))
            self.capturer.set_target_resolution(int(lw * min(scale, 2.0)), int(lh * min(scale, 2.0)))
            desc = DisplayResolutionController.shared().match_client_resolution(
                lw, lh, scale, target_mode=self.injector.target_mode, adb_serial=self.injector.adb_serial
            )
            await self.send_tcp_status(source_writer, desc)
        elif pkt_type == 3:  # keyEvent
            self.injector.inject_key(
                universal_code=data.get("universalCode", ""),
                is_down=bool(data.get("isKeyDown", True)),
                shift=bool(data.get("shiftKey", False)),
                ctrl=bool(data.get("ctrlKey", False)),
                alt=bool(data.get("altKey", False)),
                meta=bool(data.get("metaKey", False)),
                is_ime_toggle=bool(data.get("isIMEToggle", False)),
            )
        elif pkt_type == 4:  # mouseEvent
            self.injector.inject_mouse(
                action=int(data.get("action", 0)),
                norm_x=float(data.get("normalizedX", 0.5)),
                norm_y=float(data.get("normalizedY", 0.5)),
                click_count=int(data.get("clickCount", 1)),
            )
        elif pkt_type == 8:  # imeSyncRequest
            state = self.injector.toggle_korean_english()
            await self.send_tcp_status(source_writer, state)

    async def send_ws_frame(self, writer: asyncio.StreamWriter, opcode: int, payload: bytes):
        length = len(payload)
        if length < 126:
            header = struct.pack(">BB", 0x80 | opcode, length)
        elif length < 65536:
            header = struct.pack(">BBH", 0x80 | opcode, 126, length)
        else:
            header = struct.pack(">BBQ", 0x80 | opcode, 127, length)
        try:
            writer.write(header + payload)
            await writer.drain()
        except Exception:
            self.ws_clients.discard(writer)

    async def send_ws_status(self, writer: asyncio.StreamWriter, message: str):
        w, h = DisplayResolutionController.shared().get_current_size()
        payload = json.dumps({
            "type": "status",
            "hostPlatform": HOST_OS if self.injector.target_mode == "native" else "Android(ADB)",
            "hostResolution": f"{w}x{h}",
            "hostInputSource": self.injector.current_ime_state,
            "message": message,
        }).encode("utf-8")
        await self.send_ws_frame(writer, 0x1, payload)

    async def broadcast_frame_bytes(self, frame_bytes: bytes, exclude_writer: Optional[asyncio.StreamWriter] = None):
        for w in list(self.ws_clients):
            if w is not exclude_writer:
                await self.send_ws_frame(w, 0x2, frame_bytes)
        for tw in list(self.tcp_clients):
            if tw is not exclude_writer:
                await self.send_tcp_packet(tw, 11, frame_bytes)  # PacketType.jpegFrame = 11

    async def capture_broadcast_loop(self):
        while True:
            if (self.ws_clients or self.tcp_clients) and not self.mobile_broadcast_active:
                frame = await asyncio.to_thread(self.capturer.capture_jpeg_bytes)
                if frame:
                    await self.broadcast_frame_bytes(frame)
                await asyncio.sleep(0.033)
            else:
                await asyncio.sleep(0.1)


def main():
    parser = argparse.ArgumentParser(description="Tooget Cross-Platform Server (Mac/Windows/Ubuntu/iPad/Android)")
    parser.add_argument("--http-port", type=int, default=8080, help="Web / iPad / Android PWA Client & Host port (default: 8080)")
    parser.add_argument("--tcp-port", type=int, default=5950, help="Native Desktop TCP port (default: 5950)")
    parser.add_argument("--android-host", action="store_true", help="Host an Android phone/tablet screen & keyboard via ADB")
    parser.add_argument("--adb-serial", type=str, default=None, help="Optional ADB device serial when hosting an Android device")
    parser.add_argument("--email", type=str, default=None, help="Sign in with Google Mail (@gmail.com) or Apple Mail (@icloud.com) for automatic device pairing")
    args = parser.parse_args()

    mode = "android_adb" if args.android_host else "native"
    server = ToogetServer(
        http_port=args.http_port,
        tcp_port=args.tcp_port,
        target_mode=mode,
        adb_serial=args.adb_serial,
        email=args.email,
    )
    try:
        asyncio.run(server.start())
    except KeyboardInterrupt:
        print("\nTooget stopped.")


if __name__ == "__main__":
    main()
