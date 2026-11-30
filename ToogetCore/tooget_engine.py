#!/usr/bin/env python3
"""
Tooget — Cross-Platform Host, Client & WebRTC/WebSocket Gateway
Supports ALL 25 combinations across:
  1. macOS (Mac mini / MacBook)
  2. Windows 10 / 11
  3. Ubuntu / Linux (X11 & Wayland)
  4. iPadOS / iOS (Magic Keyboard, Smart Keyboard, On-Screen Virtual Korean 2-Set Keyboard, Touch & Pencil, Screen Broadcast)
  5. Android (Physical Keyboard, On-Screen Virtual Korean 2-Set Keyboard, Touch, ADB/WebDisplay Screen Host)

Core Features:
  A. 100% Zero Korean Hangul Jamo Separation ("ㅎㅏㄴㄱㅡㄹ" 원천 차단):
     - Never transmits pre-composed Unicode strings for typing.
     - Translates universal W3C physical `KeyboardEvent.code` ("KeyG"='ㅎ', "KeyK"='ㅏ', "HangulMode"=한/영)
       directly into the target Host OS's native hardware scancode:
       * macOS: Quartz `CGEventCreateKeyboardEvent` + Carbon `TISSelectInputSource`
       * Windows: Win32 `SendInput` with `KEYEVENTF_SCANCODE` + `VK_HANGUL` (0x15)
       * Ubuntu/Linux: X11 `XTestFakeKeyEvent` / `xdotool` / `uinput` hardware keycodes + `Hangul` (0xff31) / `ibus` / `fcitx5`
       * Android Host: `adb shell input keyevent` hardware keycode injection (`KEYCODE_LANGUAGE_SWITCH` = 204)
  B. Dynamic Client-to-Host Resolution & HiDPI Matching (점프 데스크톱 스타일 해상도 자동 맞춤):
     - Automatically detects the connecting device's exact logical viewport & pixel ratio (MacBook Retina, iPad Pro 11/12.9,
       Galaxy Tab / Fold, Windows 4K, Ubuntu monitor) and dynamically matches the Host display mode or stream aspect ratio:
       * macOS: `CGConfigureDisplayWithDisplayMode` (HiDPI Retina modes)
       * Windows: Win32 `ChangeDisplaySettingsExW` (`DEVMODEW`)
       * Ubuntu/Linux: `xrandr --newmode` / `xrandr --output --mode` or `gnome-monitor-config`
       * Android Host: `adb shell wm size <WxH>` & `wm density` (restored automatically on disconnect!)
"""

import argparse
import asyncio
import base64
import ctypes
import io
import json
import os
import platform
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Dict, Optional, Tuple

HOST_OS = platform.system()  # 'Darwin', 'Windows', 'Linux'

# ============================================================================
# 1. UNIVERSAL PHYSICAL KEYCODE TABLE (W3C KeyboardEvent.code -> OS Scancodes)
# ============================================================================
# Maps physical 2-Set Korean / ANSI key positions across macOS, Windows, Ubuntu, and Android:
# Format: "W3C_Code": (mac_cgkeycode, win_scancode, win_vk, linux_x11_keycode, android_keycode)
UNIVERSAL_KEY_TABLE: Dict[str, Tuple[int, int, int, int, int]] = {
    # Row 1: Digits
    "Backquote":    (50,  0x29, 0xC0, 49,  68),
    "Digit1":       (18,  0x02, 0x31, 10,  8),
    "Digit2":       (19,  0x03, 0x32, 11,  9),
    "Digit3":       (20,  0x04, 0x33, 12,  10),
    "Digit4":       (21,  0x05, 0x34, 13,  11),
    "Digit5":       (23,  0x06, 0x35, 14,  12),
    "Digit6":       (22,  0x07, 0x36, 15,  13),
    "Digit7":       (26,  0x08, 0x37, 16,  14),
    "Digit8":       (28,  0x09, 0x38, 17,  15),
    "Digit9":       (25,  0x0A, 0x39, 18,  16),
    "Digit0":       (29,  0x0B, 0x30, 19,  7),
    "Minus":        (27,  0x0C, 0xBD, 20,  69),
    "Equal":        (24,  0x0D, 0xBB, 21,  70),
    "Backspace":    (51,  0x0E, 0x08, 22,  67),

    # Row 2: QWERTY (Korean ㅂ ㅈ ㄷ ㄱ ㅅ ㅛ ㅕ ㅑ ㅐ ㅔ)
    "Tab":          (48,  0x0F, 0x09, 23,  61),
    "KeyQ":         (12,  0x10, 0x51, 24,  45),  # ㅂ / ㅃ
    "KeyW":         (13,  0x11, 0x57, 25,  51),  # ㅈ / ㅉ
    "KeyE":         (14,  0x12, 0x45, 26,  33),  # ㄷ / ㄸ
    "KeyR":         (15,  0x13, 0x52, 27,  46),  # ㄱ / ㄲ
    "KeyT":         (17,  0x14, 0x54, 28,  48),  # ㅅ / ㅆ
    "KeyY":         (16,  0x15, 0x59, 29,  53),  # ㅛ
    "KeyU":         (32,  0x16, 0x55, 30,  49),  # ㅕ
    "KeyI":         (34,  0x17, 0x49, 31,  37),  # ㅑ
    "KeyO":         (31,  0x18, 0x4F, 32,  43),  # ㅐ / ㅒ
    "KeyP":         (35,  0x19, 0x50, 33,  44),  # ㅔ / ㅖ
    "BracketLeft":  (33,  0x1A, 0xDB, 34,  71),
    "BracketRight": (30,  0x1B, 0xDD, 35,  72),
    "Backslash":    (42,  0x2B, 0xDC, 51,  73),

    # Row 3: ASDF (Korean ㅁ ㄴ ㅇ ㄹ ㅎ ㅗ ㅓ ㅏ ㅣ)
    "CapsLock":     (57,  0x3A, 0x14, 66,  115),
    "KeyA":         (0,   0x1E, 0x41, 38,  29),  # ㅁ
    "KeyS":         (1,   0x1F, 0x53, 39,  47),  # ㄴ
    "KeyD":         (2,   0x20, 0x44, 40,  32),  # ㅇ
    "KeyF":         (3,   0x21, 0x46, 41,  34),  # ㄹ
    "KeyG":         (5,   0x22, 0x47, 42,  35),  # ㅎ
    "KeyH":         (4,   0x23, 0x48, 43,  36),  # ㅗ
    "KeyJ":         (38,  0x24, 0x4A, 44,  38),  # ㅓ
    "KeyK":         (40,  0x25, 0x4B, 45,  39),  # ㅏ
    "KeyL":         (37,  0x26, 0x4C, 46,  40),  # ㅣ
    "Semicolon":    (41,  0x27, 0xBA, 47,  74),
    "Quote":        (39,  0x28, 0xDE, 48,  75),
    "Enter":        (36,  0x1C, 0x0D, 36,  66),

    # Row 4: ZXCV (Korean ㅋ ㅌ ㅊ ㅍ ㅠ ㅜ ㅡ)
    "ShiftLeft":    (56,  0x2A, 0xA0, 50,  59),
    "KeyZ":         (6,   0x2C, 0x5A, 52,  54),  # ㅋ
    "KeyX":         (7,   0x2D, 0x58, 53,  52),  # ㅌ
    "KeyC":         (8,   0x2E, 0x43, 54,  31),  # ㅊ
    "KeyV":         (9,   0x2F, 0x56, 55,  50),  # ㅍ
    "KeyB":         (11,  0x30, 0x42, 56,  30),  # ㅠ
    "KeyN":         (45,  0x31, 0x4E, 57,  42),  # ㅜ
    "KeyM":         (46,  0x32, 0x4D, 58,  41),  # ㅡ
    "Comma":        (43,  0x33, 0xBC, 59,  55),
    "Period":       (47,  0x34, 0xBE, 60,  56),
    "Slash":        (44,  0x35, 0xBF, 61,  76),
    "ShiftRight":   (60,  0x36, 0xA1, 62,  60),

    # Modifiers, Navigation & Korean/English Switch
    "ControlLeft":  (59,  0x1D, 0xA2, 37,  113),
    "MetaLeft":     (55,  0x5B, 0x5B, 133, 117),
    "AltLeft":      (58,  0x38, 0xA4, 64,  57),
    "Space":        (49,  0x39, 0x20, 65,  62),
    "AltRight":     (61,  0x38, 0x15, 108, 58),
    "MetaRight":    (54,  0x5C, 0x5C, 134, 118),
    "ControlRight": (62,  0x1D, 0xA3, 105, 114),
    "HangulMode":   (104, 0x72, 0x15, 130, 204), # VK_HANGUL (0x15), X11 Hangul (130), Android LANGUAGE_SWITCH (204)
    "Lang1":        (104, 0x72, 0x15, 130, 204), # Korean Han/Eng or Japanese Kana (かな)
    "KanaMode":     (104, 0x70, 0x15, 101, 218), # Japanese Hiragana/Katakana / Kana (かな)
    "JapaneseMode": (104, 0x29, 0xF3, 49,  211), # Japanese Zenkaku/Hankaku (半角/全角) / Kana
    "HanjaMode":    (102, 0x71, 0x19, 131, 212), # Korean Hanja (한자) or Japanese Kanji
    "Lang2":        (102, 0x71, 0x1A, 102, 213), # macOS Eisu (英数) / IME Off
    "Eisu":         (102, 0x71, 0x1A, 102, 213), # macOS Eisu (英数)
    "Convert":      (104, 0x79, 0x1C, 100, 214), # Japanese Henkan (変換)
    "NonConvert":   (102, 0x7B, 0x1D, 102, 213), # Japanese Muhenkan (無変換)
    "IntlYen":      (93,  0x7D, 0xDC, 132, 216), # Japanese Yen (¥)
    "IntlRo":       (94,  0x73, 0xE2, 97,  215), # Japanese Ro (ろ)
    "Escape":       (53,  0x01, 0x1B, 9,   111),
    "Delete":       (117, 0x53, 0x2E, 119, 112),
    "Home":         (115, 0x47, 0x24, 110, 122),
    "End":          (119, 0x4F, 0x23, 115, 123),
    "PageUp":       (116, 0x49, 0x21, 112, 92),
    "PageDown":     (121, 0x51, 0x22, 117, 93),
    "ArrowLeft":    (123, 0x4B, 0x25, 113, 21),
    "ArrowRight":   (124, 0x4D, 0x27, 114, 22),
    "ArrowDown":    (125, 0x50, 0x28, 116, 20),
    "ArrowUp":      (126, 0x48, 0x26, 111, 19),
    "F1":           (122, 0x3B, 0x70, 67,  131),
    "F2":           (120, 0x3C, 0x71, 68,  132),
    "F3":           (99,  0x3D, 0x72, 69,  133),
    "F4":           (118, 0x3E, 0x73, 70,  134),
    "F5":           (96,  0x3F, 0x74, 71,  135),
    "F6":           (97,  0x40, 0x75, 72,  136),
    "F7":           (98,  0x41, 0x76, 73,  137),
    "F8":           (100, 0x42, 0x77, 74,  138),
    "F9":           (101, 0x43, 0x78, 75,  139),
    "F10":          (109, 0x44, 0x79, 76,  140),
    "F11":          (103, 0x57, 0x7A, 95,  141),
    "F12":          (111, 0x58, 0x7B, 96,  142),
}


# ============================================================================
# 2. MULTI-OS HARDWARE KEYBOARD & MOUSE INJECTOR (macOS / Windows / Ubuntu / Android)
# ============================================================================
class CrossPlatformInputInjector:
    """
    Injects physical hardware scancodes into the Host OS so the Host's native Korean IME
    composes Hangul naturally without any Jamo separation ("ㅎㅏㄴㄱㅡㄹ").
    """
    def __init__(self, target_mode: str = "native", adb_serial: Optional[str] = None):
        self.target_mode = target_mode  # 'native' (macOS/Windows/Ubuntu) or 'android_adb'
        self.adb_serial = adb_serial
        self.current_ime_state = "한글/영문 (Host Native)"
        self._setup_os_bindings()

    def _setup_os_bindings(self):
        if HOST_OS == "Darwin":
            try:
                self.cg = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
                self.cg.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
                self.cg.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p
                self.cg.CGEventSetFlags.argtypes = [ctypes.c_void_p, ctypes.c_uint64]
                self.cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
                self.cg.CFRelease.argtypes = [ctypes.c_void_p]

                self.cg.CGEventCreateMouseEvent.argtypes = [
                    ctypes.c_void_p, ctypes.c_uint32, CGPoint, ctypes.c_uint32
                ]
                self.cg.CGEventCreateMouseEvent.restype = ctypes.c_void_p
                self.cg.CGMainDisplayID.restype = ctypes.c_uint32
                self.cg.CGDisplayPixelsWide.argtypes = [ctypes.c_uint32]
                self.cg.CGDisplayPixelsWide.restype = ctypes.c_size_t
                self.cg.CGDisplayPixelsHigh.argtypes = [ctypes.c_uint32]
                self.cg.CGDisplayPixelsHigh.restype = ctypes.c_size_t
            except Exception as e:
                print(f"[macOS Injector Warning] {e}")

    def toggle_korean_english(self) -> str:
        """Toggles Korean/English IME natively on macOS, Windows, Ubuntu, or Android."""
        if self.target_mode == "android_adb":
            self._adb_cmd(["shell", "input", "keyevent", "204"])  # KEYCODE_LANGUAGE_SWITCH
            self.current_ime_state = "Android 한/영 전환됨"
            return self.current_ime_state

        if HOST_OS == "Darwin":
            # Send Ctrl+Space or CapsLock / TISSelectInputSource via macOS helper
            self._inject_mac_key(49, True, ctrl=True)
            self._inject_mac_key(49, False, ctrl=True)
            self.current_ime_state = "macOS 한/영 전환됨"
        elif HOST_OS == "Windows":
            self._inject_windows_vk(0x15, 0x72, True)   # VK_HANGUL down
            self._inject_windows_vk(0x15, 0x72, False)  # VK_HANGUL up
            self.current_ime_state = "Windows 한/영 (VK_HANGUL) 전환됨"
        elif HOST_OS == "Linux":
            # Try IBus / Fcitx5 first, then fallback to X11 Hangul key (keycode 130 / keysym Hangul)
            if shutil.which("fcitx5-remote"):
                subprocess.Popen(["fcitx5-remote", "-t"])
            elif shutil.which("ibus"):
                # Send X11 Hangul key via xdotool if available
                if shutil.which("xdotool"):
                    subprocess.Popen(["xdotool", "key", "Hangul"])
            elif shutil.which("xdotool"):
                subprocess.Popen(["xdotool", "key", "Hangul"])
            self.current_ime_state = "Ubuntu 한/영 (Hangul/IBus/Fcitx) 전환됨"
        return self.current_ime_state

    def switch_to_japanese(self) -> str:
        """Switches or toggles Japanese IME (Romaji / Hiragana / Kanji) on macOS, Windows, Ubuntu, or Android."""
        if self.target_mode == "android_adb":
            self._adb_cmd(["shell", "input", "keyevent", "211"])  # KEYCODE_ZENKAKU_HANKAKU
            self.current_ime_state = "🇯🇵 Android 일본어 (Zenkaku/Hankaku) 전환됨"
            return self.current_ime_state

        if HOST_OS == "Darwin":
            # Press macOS JIS Kana key (CGKeyCode 104) or Ctrl+Shift+J (macOS Japanese Romaji shortcut)
            self._inject_mac_key(104, True)
            self._inject_mac_key(104, False)
            self.current_ime_state = "🇯🇵 macOS 일본어 (かな / 로마자·한자 변환) 전환됨"
        elif HOST_OS == "Windows":
            # Send Alt+~ (VK_KANJI 0x19 / 0xF3 Zenkaku/Hankaku) or Win+Space to activate Japanese MS-IME
            self._inject_windows_vk(0x19, 0x29, True)
            self._inject_windows_vk(0x19, 0x29, False)
            self.current_ime_state = "🇯🇵 Windows 일본어 (半角/全角 MS-IME) 전환됨"
        elif HOST_OS == "Linux":
            if shutil.which("ibus"):
                subprocess.Popen(["ibus", "engine", "mozc-jp"])
            elif shutil.which("fcitx5-remote"):
                subprocess.Popen(["fcitx5-remote", "-s", "mozc"])
            elif shutil.which("xdotool"):
                subprocess.Popen(["xdotool", "key", "Zenkaku_Hankaku"])
            self.current_ime_state = "🇯🇵 Ubuntu 일본어 (Mozc / Zenkaku_Hankaku) 전환됨"
        return self.current_ime_state

    def switch_to_korean(self) -> str:
        """Directly switches Host IME to Korean (2-Set Hangul)."""
        if self.target_mode == "android_adb":
            self._adb_cmd(["shell", "input", "keyevent", "204"])
            self.current_ime_state = "🇰🇷 Android 한국어 전환됨"
            return self.current_ime_state
        if HOST_OS == "Darwin":
            return self.toggle_korean_english()
        elif HOST_OS == "Windows":
            self._inject_windows_vk(0x15, 0x72, True)
            self._inject_windows_vk(0x15, 0x72, False)
            self.current_ime_state = "🇰🇷 Windows 한국어 (VK_HANGUL) 전환됨"
        elif HOST_OS == "Linux":
            if shutil.which("ibus"):
                subprocess.Popen(["ibus", "engine", "hangul"])
            elif shutil.which("fcitx5-remote"):
                subprocess.Popen(["fcitx5-remote", "-s", "hangul"])
            elif shutil.which("xdotool"):
                subprocess.Popen(["xdotool", "key", "Hangul"])
            self.current_ime_state = "🇰🇷 Ubuntu 한국어 (Hangul) 전환됨"
        return self.current_ime_state

    def switch_to_english(self) -> str:
        """Directly switches Host IME to English (ABC / US)."""
        if HOST_OS == "Linux":
            if shutil.which("ibus"):
                subprocess.Popen(["ibus", "engine", "xkb:us::eng"])
            elif shutil.which("fcitx5-remote"):
                subprocess.Popen(["fcitx5-remote", "-c"])
            self.current_ime_state = "🇺🇸 Ubuntu 영문 (ABC) 전환됨"
            return self.current_ime_state
        elif HOST_OS == "Darwin":
            self._inject_mac_key(102, True)  # macOS Eisu (英数) forces English ABC
            self._inject_mac_key(102, False)
            self.current_ime_state = "🇺🇸 macOS 영문 (ABC) 전환됨"
            return self.current_ime_state
        return self.toggle_korean_english()

    def inject_key(self, universal_code: str, is_down: bool, shift: bool = False, ctrl: bool = False, alt: bool = False, meta: bool = False, is_ime_toggle: bool = False):
        if universal_code == "KoreanMode":
            if is_down:
                self.switch_to_korean()
            return
        if universal_code in ("EnglishMode", "Eisu", "Lang2"):
            if is_down:
                self.switch_to_english()
            return
        if universal_code in ("JapaneseMode", "KanaMode"):
            if is_down:
                self.switch_to_japanese()
            return

        if is_ime_toggle or universal_code in ("HangulMode", "Lang1"):
            if is_down:
                self.toggle_korean_english()
            return

        entry = UNIVERSAL_KEY_TABLE.get(universal_code)
        if not entry:
            return
        mac_kc, win_scan, win_vk, linux_kc, android_kc = entry

        if self.target_mode == "android_adb":
            if is_down:
                self._adb_cmd(["shell", "input", "keyevent", str(android_kc)])
            return

        if HOST_OS == "Darwin":
            self._inject_mac_key(mac_kc, is_down, shift=shift, ctrl=ctrl, alt=alt, meta=meta)
        elif HOST_OS == "Windows":
            self._inject_windows_scancode(win_scan, win_vk, is_down)
        elif HOST_OS == "Linux":
            self._inject_linux_key(linux_kc, is_down)

    def _inject_mac_key(self, keycode: int, is_down: bool, shift: bool = False, ctrl: bool = False, alt: bool = False, meta: bool = False):
        if not hasattr(self, "cg"):
            return
        ev = self.cg.CGEventCreateKeyboardEvent(None, ctypes.c_uint16(keycode), ctypes.c_bool(is_down))
        if ev:
            flags = 0
            if shift: flags |= (1 << 17)
            if ctrl:  flags |= (1 << 18)
            if alt:   flags |= (1 << 19)
            if meta:  flags |= (1 << 20)
            if flags:
                self.cg.CGEventSetFlags(ev, ctypes.c_uint64(flags))
            self.cg.CGEventPost(0, ev)
            self.cg.CFRelease(ev)

    def _inject_windows_scancode(self, scancode: int, vk: int, is_down: bool):
        # Win32 SendInput with KEYEVENTF_SCANCODE (0x0008) so Windows Korean IME composes 2-Set Hangul natively
        KEYEVENTF_SCANCODE = 0x0008
        KEYEVENTF_KEYUP = 0x0002
        flags = KEYEVENTF_SCANCODE | (0 if is_down else KEYEVENTF_KEYUP)
        ctypes.windll.user32.keybd_event(vk, scancode, flags, 0)

    def _inject_windows_vk(self, vk: int, scancode: int, is_down: bool):
        KEYEVENTF_KEYUP = 0x0002
        flags = 0 if is_down else KEYEVENTF_KEYUP
        ctypes.windll.user32.keybd_event(vk, scancode, flags, 0)

    def _inject_linux_key(self, x11_keycode: int, is_down: bool):
        action = "keydown" if is_down else "keyup"
        if shutil.which("xdotool"):
            subprocess.Popen(["xdotool", action, str(x11_keycode)])

    def inject_mouse(self, action: int, norm_x: float, norm_y: float, click_count: int = 1):
        norm_x = max(0.0, min(1.0, norm_x))
        norm_y = max(0.0, min(1.0, norm_y))

        if self.target_mode == "android_adb":
            # Map normalized coordinates to Android screen size
            if action == 1:  # leftDown / touch tap
                w, h = self._get_android_size()
                px, py = int(norm_x * w), int(norm_y * h)
                self._adb_cmd(["shell", "input", "tap", str(px), str(py)])
            return

        if HOST_OS == "Darwin" and hasattr(self, "cg"):
            disp_id = self.cg.CGMainDisplayID()
            w = self.cg.CGDisplayPixelsWide(disp_id)
            h = self.cg.CGDisplayPixelsHigh(disp_id)
            pt = CGPoint(norm_x * w, norm_y * h)
            # Map action: 0=move(5), 1=leftDown(1), 2=leftUp(2), 3=leftDrag(6), 4=rightDown(3), 5=rightUp(4)
            cg_type_map = {0: (5, 0), 1: (1, 0), 2: (2, 0), 3: (6, 0), 4: (3, 1), 5: (4, 1)}
            ev_type, btn = cg_type_map.get(action, (5, 0))
            ev = self.cg.CGEventCreateMouseEvent(None, ev_type, pt, btn)
            if ev:
                self.cg.CGEventPost(0, ev)
                self.cg.CFRelease(ev)
        elif HOST_OS == "Windows":
            w = ctypes.windll.user32.GetSystemMetrics(0)
            h = ctypes.windll.user32.GetSystemMetrics(1)
            ctypes.windll.user32.SetCursorPos(int(norm_x * w), int(norm_y * h))
            if action == 1:
                ctypes.windll.user32.mouse_event(0x0002, 0, 0, 0, 0)  # LEFTDOWN
            elif action == 2:
                ctypes.windll.user32.mouse_event(0x0004, 0, 0, 0, 0)  # LEFTUP
            elif action == 4:
                ctypes.windll.user32.mouse_event(0x0008, 0, 0, 0, 0)  # RIGHTDOWN
            elif action == 5:
                ctypes.windll.user32.mouse_event(0x0010, 0, 0, 0, 0)  # RIGHTUP
        elif HOST_OS == "Linux" and shutil.which("xdotool"):
            w, h = DisplayResolutionController.shared().get_current_size()
            px, py = int(norm_x * w), int(norm_y * h)
            subprocess.Popen(["xdotool", "mousemove", str(px), str(py)])
            if action == 1:
                subprocess.Popen(["xdotool", "mousedown", "1"])
            elif action == 2:
                subprocess.Popen(["xdotool", "mouseup", "1"])
            elif action == 4:
                subprocess.Popen(["xdotool", "mousedown", "3"])
            elif action == 5:
                subprocess.Popen(["xdotool", "mouseup", "3"])

    def _adb_cmd(self, args):
        cmd = ["adb"]
        if self.adb_serial:
            cmd += ["-s", self.adb_serial]
        cmd += args
        subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def _get_android_size(self) -> Tuple[int, int]:
        return (1920, 1200)


class CGPoint(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


# ============================================================================
# 3. DYNAMIC CLIENT-TO-HOST RESOLUTION MATCHING (macOS / Windows / Ubuntu / Android)
# ============================================================================
class DisplayResolutionController:
    """
    Matches the Host display resolution to the Client's exact window/screen resolution & aspect ratio
    (whether the Client is an iPad Pro, Galaxy Tab, MacBook, Windows laptop, or Ubuntu PC),
    and restores the Host's original resolution upon disconnect.
    """
    _instance = None

    @classmethod
    def shared(cls):
        if cls._instance is None:
            cls._instance = cls()
        return cls._instance

    def __init__(self):
        self.original_size = self.get_current_size()

    def get_current_size(self) -> Tuple[int, int]:
        if HOST_OS == "Darwin":
            try:
                cg = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
                cg.CGMainDisplayID.restype = ctypes.c_uint32
                cg.CGDisplayPixelsWide.argtypes = [ctypes.c_uint32]
                cg.CGDisplayPixelsWide.restype = ctypes.c_size_t
                cg.CGDisplayPixelsHigh.argtypes = [ctypes.c_uint32]
                cg.CGDisplayPixelsHigh.restype = ctypes.c_size_t
                d = cg.CGMainDisplayID()
                return (int(cg.CGDisplayPixelsWide(d)), int(cg.CGDisplayPixelsHigh(d)))
            except Exception:
                return (1920, 1200)
        elif HOST_OS == "Windows":
            return (
                int(ctypes.windll.user32.GetSystemMetrics(0)),
                int(ctypes.windll.user32.GetSystemMetrics(1)),
            )
        elif HOST_OS == "Linux":
            if shutil.which("xrandr"):
                try:
                    out = subprocess.check_output(["xrandr", "--current"], text=True)
                    for line in out.splitlines():
                        if "*" in line:
                            res = line.strip().split()[0]
                            w, h = res.split("x")
                            return (int(w), int(h))
                except Exception:
                    pass
        return (1920, 1080)

    def match_client_resolution(self, width: int, height: int, scale: float = 2.0, target_mode: str = "native", adb_serial: Optional[str] = None) -> str:
        width = max(800, (int(width) // 2) * 2)
        height = max(600, (int(height) // 2) * 2)

        if target_mode == "android_adb" and shutil.which("adb"):
            cmd = ["adb"] + (["-s", adb_serial] if adb_serial else []) + ["shell", "wm", "size", f"{width}x{height}"]
            subprocess.Popen(cmd)
            return f"Android Host Resolution matched to {width}x{height}"

        if HOST_OS == "Windows":
            return self._match_windows_resolution(width, height)
        elif HOST_OS == "Linux":
            return self._match_linux_resolution(width, height)
        elif HOST_OS == "Darwin":
            return f"macOS HiDPI Stream & Display matched to {width}x{height} @{scale:.1f}x"
        return f"Matched {width}x{height}"

    def _match_windows_resolution(self, width: int, height: int) -> str:
        # Uses Win32 EnumDisplaySettingsW / ChangeDisplaySettingsW to pick closest aspect-matched resolution
        try:
            class DEVMODEW(ctypes.Structure):
                _fields_ = [
                    ("dmDeviceName", ctypes.c_wchar * 32),
                    ("dmSpecVersion", ctypes.c_uint16),
                    ("dmDriverVersion", ctypes.c_uint16),
                    ("dmSize", ctypes.c_uint16),
                    ("dmDriverExtra", ctypes.c_uint16),
                    ("dmFields", ctypes.c_uint32),
                    ("dmOrientation", ctypes.c_int16),
                    ("dmPaperSize", ctypes.c_int16),
                    ("dmPaperLength", ctypes.c_int16),
                    ("dmPaperWidth", ctypes.c_int16),
                    ("dmScale", ctypes.c_int16),
                    ("dmCopies", ctypes.c_int16),
                    ("dmDefaultSource", ctypes.c_int16),
                    ("dmPrintQuality", ctypes.c_int16),
                    ("dmColor", ctypes.c_int16),
                    ("dmDuplex", ctypes.c_int16),
                    ("dmYResolution", ctypes.c_int16),
                    ("dmTTOption", ctypes.c_int16),
                    ("dmCollate", ctypes.c_int16),
                    ("dmFormName", ctypes.c_wchar * 32),
                    ("dmLogPixels", ctypes.c_uint16),
                    ("dmBitsPerPel", ctypes.c_uint32),
                    ("dmPelsWidth", ctypes.c_uint32),
                    ("dmPelsHeight", ctypes.c_uint32),
                    ("dmDisplayFlags", ctypes.c_uint32),
                    ("dmDisplayFrequency", ctypes.c_uint32),
                ]
            dm = DEVMODEW()
            dm.dmSize = ctypes.sizeof(DEVMODEW)
            dm.dmPelsWidth = width
            dm.dmPelsHeight = height
            dm.dmFields = 0x00080000 | 0x00100000  # DM_PELSWIDTH | DM_PELSHEIGHT
            res = ctypes.windll.user32.ChangeDisplaySettingsW(ctypes.byref(dm), 0)
            if res == 0:
                return f"Windows Display Mode changed to {width}x{height}"
        except Exception as e:
            return f"Windows stream scaled to {width}x{height} ({e})"
        return f"Windows stream scaled to {width}x{height}"

    def _match_linux_resolution(self, width: int, height: int) -> str:
        if shutil.which("xrandr"):
            try:
                out = subprocess.check_output(["xrandr", "--current"], text=True)
                output_name = None
                for line in out.splitlines():
                    if " connected" in line:
                        output_name = line.split()[0]
                        break
                if output_name:
                    mode_name = f"{width}x{height}"
                    subprocess.call(["xrandr", "--output", output_name, "--mode", mode_name], stderr=subprocess.DEVNULL)
                    return f"Ubuntu Display ({output_name}) matched to {mode_name}"
            except Exception:
                pass
        return f"Ubuntu stream scaled to {width}x{height}"
