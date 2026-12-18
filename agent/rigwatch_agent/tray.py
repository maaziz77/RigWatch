"""RigWatch in the Windows notification area.

Shows whether the agent is running and who is watching, asks the person at the PC to allow new devices, and has
quick actions (unpair, copy this PC's address, restart the agent, open the log, start with Windows).

It talks to the agent's admin socket on 127.0.0.1, so it needs the admin token: the installer starts it at logon
with admin rights through the scheduled task "RigWatch Tray".

    rigwatch-tray [--data-dir C:\\ProgramData\\RigWatch]
"""

from __future__ import annotations

import argparse
import asyncio
import ctypes
import json
import logging
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import pystray
from PIL import Image, ImageDraw

from .config import Settings, default_data_dir

log = logging.getLogger("rigwatch_tray")

POLL_S = 2.0
AGENT_TASK = "RigWatch Agent"
TRAY_TASK = "RigWatch Tray"
LIME = (198, 243, 107)
ORANGE = (255, 155, 47)
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def icon_image(color, badge: bool = False, size: int = 64) -> Image.Image:
    """A ring on a dark disc, like the app icon. A white dot marks a device waiting to pair."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.ellipse([1, 1, size - 2, size - 2], fill=(11, 11, 12, 255))
    w = size // 8
    pad = size // 8
    d.arc([pad, pad, size - pad - 1, size - pad - 1], 0, 360, fill=(46, 46, 51, 255), width=w)
    d.arc([pad, pad, size - pad - 1, size - pad - 1], -90, 200, fill=color + (255,), width=w)
    c = size // 2
    r = size // 10
    d.ellipse([c - r, c - r, c + r, c + r], fill=(255, 255, 255, 255))
    if badge:
        b = size // 3
        d.ellipse([size - b - 1, 0, size - 1, b], fill=(255, 255, 255, 255), outline=(11, 11, 12, 255), width=2)
    return img


def ask_yes_no(title: str, message: str, timeout_s: float = 0) -> bool:
    """Yes/No box (No is the default). With a timeout it closes by itself and counts as No, so a prompt for an
    expired pairing code never stays on screen."""
    MB_YESNO, MB_ICONQUESTION, MB_DEFBUTTON2, MB_SETFOREGROUND, MB_TOPMOST = 0x4, 0x20, 0x100, 0x10000, 0x40000
    flags = MB_YESNO | MB_ICONQUESTION | MB_DEFBUTTON2 | MB_SETFOREGROUND | MB_TOPMOST
    user32 = ctypes.windll.user32
    if timeout_s > 0:  # MessageBoxTimeoutW: exported by user32 since Windows XP, not in the SDK headers
        return user32.MessageBoxTimeoutW(None, message, title, flags, 0, int(timeout_s * 1000)) == 6
    return user32.MessageBoxW(None, message, title, flags) == 6


def run_hidden(*cmd) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, creationflags=NO_WINDOW)


class Tray:
    def __init__(self, data_dir: Path):
        self.data_dir = data_dir
        self.settings = Settings.load(data_dir)
        self.token = (data_dir / "token").read_text(encoding="utf-8").strip()
        self.status: dict | None = None
        self.error = ""
        self.asked: set[str] = set()  # pairing codes already shown
        self.loop = asyncio.new_event_loop()
        self.icon = pystray.Icon("RigWatch", icon_image(ORANGE), "RigWatch: starting…", menu=self.menu())

    # --- agent link ------------------------------------------------------------------------------------------

    async def call(self, message: dict) -> dict:
        from websockets.asyncio.client import connect

        async with connect(f"ws://127.0.0.1:{self.settings.port}/v1/admin", open_timeout=3,
                           additional_headers={"Authorization": f"Bearer {self.token}"}) as ws:
            await ws.send(json.dumps(message))
            return json.loads(await asyncio.wait_for(ws.recv(), 5))

    def call_sync(self, message: dict) -> dict | None:
        try:
            return asyncio.run_coroutine_threadsafe(self.call(message), self.loop).result(timeout=8)
        except Exception as e:
            log.warning("Agent call %s failed: %s", message.get("type"), e)
            return None

    async def poll(self):
        while True:
            try:
                status = await self.call({"type": "status", "tray": True})
                self.error = ""
            except Exception as e:
                status = None
                self.error = "not answering" if isinstance(e, OSError) else str(e)
            changed = (status is None) != (self.status is None) or self._key(status) != self._key(self.status)
            self.status = status
            if changed:
                self.refresh()
            pending = status and status.get("pending")
            if pending and pending["code"] not in self.asked:
                self.asked.add(pending["code"])
                threading.Thread(target=self.ask_pairing, args=(pending,), daemon=True).start()
            await asyncio.sleep(POLL_S)

    @staticmethod
    def _key(s: dict | None):
        if not s:
            return None
        return (s["agent_version"], tuple(sorted(c["device"] for c in s["clients"])),
                tuple(d["id"] for d in s["devices"]), (s["pending"] or {}).get("code"), tuple(s["addresses"]), s["lhm"])

    # --- actions ---------------------------------------------------------------------------------------------

    def ask_pairing(self, pending: dict):
        code = f'{pending["code"][:3]} {pending["code"][3:]}'
        allow = ask_yes_no("RigWatch: allow a new device?",
                           f'"{pending["device_name"]}" wants to monitor this PC ({self.status["name"]}) with RigWatch.'
                           f"\n\nCode: {code}\n\nAllow it only if the same code is showing on that device.",
                           timeout_s=max(1, pending.get("expires_in", 120)))
        reply = self.call_sync({"type": "approve", "code": pending["code"]} if allow else {"type": "deny"})
        if allow and reply and reply.get("type") == "approved":
            self.icon.notify(f'{pending["device_name"]} can now watch this PC.', "RigWatch")

    def unpair(self, device: dict):
        if ask_yes_no("RigWatch", f'Unpair {device["name"]}? It stops watching this PC until it pairs again.'):
            self.call_sync({"type": "revoke", "id": device["id"]})

    def copy_address(self):
        addresses = (self.status or {}).get("addresses") or []
        if addresses:
            subprocess.run(["clip"], input=addresses[0], text=True, creationflags=NO_WINDOW)
            self.icon.notify(f"{addresses[0]} copied. Type it in RigWatch on your iPad or Mac.", "RigWatch")

    def restart_agent(self):
        run_hidden("schtasks", "/End", "/TN", AGENT_TASK)
        time.sleep(2)
        run_hidden("schtasks", "/Run", "/TN", AGENT_TASK)

    def open_log(self):
        os.startfile(self.data_dir / "agent.log")

    @staticmethod
    def starts_with_windows() -> bool:
        out = run_hidden("schtasks", "/Query", "/TN", TRAY_TASK, "/FO", "CSV", "/NH").stdout
        return bool(out) and "Disabled" not in out

    def toggle_start(self):
        run_hidden("schtasks", "/Change", "/TN", TRAY_TASK, "/DISABLE" if self.starts_with_windows() else "/ENABLE")
        self.refresh()

    def quit(self):
        self.icon.stop()
        self.loop.call_soon_threadsafe(self.loop.stop)

    # --- menu ------------------------------------------------------------------------------------------------

    def refresh(self):
        s = self.status
        if s:
            watching = [c["device"] for c in s["clients"] if c["device"] != "admin"]
            self.icon.icon = icon_image(LIME, badge=bool(s["pending"]))
            self.icon.title = (f'RigWatch: {s["name"]} · ' +
                               (f'{len(watching)} watching' if watching else "nobody watching"))[:127]
        else:
            self.icon.icon = icon_image(ORANGE)
            self.icon.title = f"RigWatch: agent {self.error or 'not answering'}"
        self.icon.menu = self.menu()
        self.icon.update_menu()

    def menu(self) -> pystray.Menu:
        s = self.status
        Item, Sep = pystray.MenuItem, pystray.Menu.SEPARATOR
        if not s:
            return pystray.Menu(
                Item(f"RigWatch agent: {self.error or 'starting…'}", None, enabled=False), Sep,
                Item("Restart agent", lambda: self.restart_agent()),
                Item("Open log", lambda: self.open_log()),
                Item("Start with Windows", lambda: self.toggle_start(), checked=lambda _: self.starts_with_windows()),
                Item("Quit tray", lambda: self.quit()))
        watching = sorted({c["device"] for c in s["clients"] if c["device"] != "admin"})
        items = [Item(f'RigWatch on {s["name"]}: running (agent {s["agent_version"]})', None, enabled=False),
                 Item("Watching now: " + (", ".join(watching) if watching else "nobody"), None, enabled=False)]
        if not s["lhm"]:
            items.append(Item(f'No CPU temperatures: {s["lhm_reason"]}', None, enabled=False))
        pending = s["pending"]
        if pending:
            p = dict(pending)
            items += [Sep, Item(f'{p["device_name"]} wants to pair (code {p["code"][:3]} {p["code"][3:]})', pystray.Menu(
                Item("Allow", lambda: self.call_sync({"type": "approve", "code": p["code"]})),
                Item("Deny", lambda: self.call_sync({"type": "deny"}))))]
        devices = [pystray.MenuItem(f'{d["name"]}', pystray.Menu(
            Item("Unpair…", (lambda dev: lambda: self.unpair(dev))(d)))) for d in s["devices"]]
        items += [Sep,
                  Item(f'Paired devices ({len(devices)})', pystray.Menu(*devices) if devices else None,
                       enabled=bool(devices)),
                  Item(f'Copy this PC\'s address ({s["addresses"][0]})' if s["addresses"] else "No Tailscale address",
                       lambda: self.copy_address(), enabled=bool(s["addresses"])),
                  Sep,
                  Item("Restart agent", lambda: self.restart_agent()),
                  Item("Open log", lambda: self.open_log()),
                  Item("Start with Windows", lambda: self.toggle_start(), checked=lambda _: self.starts_with_windows()),
                  Item("Quit tray", lambda: self.quit())]
        return pystray.Menu(*items)

    # --- run -------------------------------------------------------------------------------------------------

    def run(self):
        def loop_thread():
            asyncio.set_event_loop(self.loop)
            self.loop.create_task(self.poll())
            self.loop.run_forever()

        threading.Thread(target=loop_thread, daemon=True).start()
        self.icon.run()


def single_instance() -> bool:
    """Only one tray per user session."""
    ctypes.windll.kernel32.CreateMutexW(None, False, "Local\\RigWatchTray")
    return ctypes.windll.kernel32.GetLastError() != 183  # ERROR_ALREADY_EXISTS


def main(argv=None):
    p = argparse.ArgumentParser(prog="rigwatch-tray")
    p.add_argument("--data-dir", type=Path, default=default_data_dir())
    args = p.parse_args(argv)
    log_dir = default_data_dir()  # the user's own folder: the tray may start before it has admin rights
    log_dir.mkdir(parents=True, exist_ok=True)
    logging.basicConfig(filename=log_dir / "tray.log", level=logging.INFO,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    if not single_instance():
        return 0
    try:
        tray = Tray(args.data_dir)
    except PermissionError:
        ask_yes_no("RigWatch", "The RigWatch tray needs administrator rights to talk to the agent.\n\n"
                               "Start it from the Start menu as administrator, or reinstall RigWatch.")
        return 1
    tray.run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
