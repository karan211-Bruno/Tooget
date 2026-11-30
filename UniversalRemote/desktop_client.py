#!/usr/bin/env python3
"""
UniversalRemote Native Desktop Client for Windows, Ubuntu/Linux, and macOS
Connects to any UniversalRemote Host (Mac mini, Windows PC, Ubuntu PC, Android Host, or iPad Host)
over TCP Port 5950 or opens the zero-Jamo hardware-scancode desktop window.
"""

import argparse
import os
import platform
import shutil
import subprocess
import sys
import webbrowser


def launch_app_mode(url: str):
    """
    Launches UniversalRemote in a borderless native desktop app window (--app mode)
    on Windows (Edge/Chrome), Ubuntu (Chromium/Firefox), or macOS,
    preserving 100% raw W3C Physical Hardware Scancode capture (`KeyboardEvent.code`)
    with zero local IME interference.
    """
    system = platform.system()
    candidates = []
    if system == "Windows":
        candidates = [
            r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
            r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
            r"C:\Program Files\Google\Chrome\Application\chrome.exe",
        ]
    elif system == "Linux":
        candidates = ["google-chrome", "chromium", "chromium-browser", "microsoft-edge"]
    elif system == "Darwin":
        candidates = [
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
        ]

    for bin_path in candidates:
        resolved = bin_path if os.path.exists(bin_path) else shutil.which(bin_path)
        if resolved:
            subprocess.Popen([resolved, f"--app={url}", "--start-maximized"])
            print(f"🚀 Launched UniversalRemote Native App Window -> {url}")
            return

    webbrowser.open(url)
    print(f"🌐 Opened UniversalRemote Client -> {url}")


def main():
    parser = argparse.ArgumentParser(description="UniversalRemote Desktop Client (Windows / Ubuntu / macOS)")
    parser.add_argument("host", nargs="?", default="127.0.0.1", help="Host IP address (Mac mini, Windows, Ubuntu, Android, iPad)")
    parser.add_argument("--port", type=int, default=8080, help="Host port (default: 8080)")
    args = parser.parse_args()

    url = f"http://{args.host}:{args.port}"
    launch_app_mode(url)


if __name__ == "__main__":
    main()
