"""rigwatch-agent [run] [options]           run the agent
rigwatch-agent pending                     show the device waiting to pair, with its code
rigwatch-agent approve CODE | deny         allow or refuse it (for a PC nobody is sitting at)
rigwatch-agent devices                     list paired devices
rigwatch-agent revoke ID                   unpair a device

The commands talk to the running agent on this PC and need its admin token, so run them as administrator
when the agent is installed (its data folder is admins-only).
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import sys
import time
from logging.handlers import RotatingFileHandler
from pathlib import Path

from . import __version__
from .config import Settings, default_data_dir, load_or_create_token

log = logging.getLogger("rigwatch_agent")

COMMANDS = ("run", "pending", "approve", "deny", "devices", "revoke")


def parse_args(argv):
    p = argparse.ArgumentParser(prog="rigwatch-agent", description="Stream live PC metrics over a websocket.",
                                epilog=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", nargs="?", default="run", choices=COMMANDS)
    p.add_argument("arg", nargs="?", help="the code for approve, the device id for revoke")
    p.add_argument("--data-dir", type=Path, default=default_data_dir(), help="folder for config.json and the token")
    p.add_argument("--port", type=int)
    p.add_argument("--bind", help='"tailscale" (default), "all", or comma-separated addresses')
    p.add_argument("--interval", type=int, dest="interval_ms", help="sample interval in ms (min 250)")
    p.add_argument("--name", help="display name for this PC")
    p.add_argument("--lhm-dir", help="folder with LibreHardwareMonitorLib.dll")
    p.add_argument("--no-lhm", action="store_true", help="don't load LibreHardwareMonitor")
    p.add_argument("--show-token", action="store_true", help="print the admin token and exit")
    p.add_argument("--once", action="store_true", help="print one sample as JSON and exit")
    p.add_argument("--log-file", type=Path, help="write the log here (rotated at 1 MB) instead of the console")
    p.add_argument("--wait-tailscale", type=int, default=0, metavar="SEC",
                   help="with --bind tailscale: wait up to SEC seconds for a Tailscale address (for start at boot)")
    p.add_argument("-v", "--verbose", action="store_true")
    p.add_argument("--version", action="version", version=__version__)
    return p.parse_args(argv)


async def admin_call(port: int, token: str, message: dict) -> dict:
    from websockets.asyncio.client import connect

    async with connect(f"ws://127.0.0.1:{port}/v1/admin", additional_headers={"Authorization": f"Bearer {token}"},
                       open_timeout=5) as ws:
        await ws.send(json.dumps(message))
        return json.loads(await ws.recv())


def run_command(args, settings: Settings, token: str) -> int:
    cmd = args.command
    if cmd in ("approve", "revoke") and not args.arg:
        print(f"usage: rigwatch-agent {cmd} {'CODE' if cmd == 'approve' else 'ID'}", file=sys.stderr)
        return 2
    message = {"pending": {"type": "pending"}, "approve": {"type": "approve", "code": args.arg},
               "deny": {"type": "deny"}, "devices": {"type": "devices"}, "revoke": {"type": "revoke", "id": args.arg}}[cmd]
    try:
        reply = asyncio.run(admin_call(settings.port, token, message))
    except OSError as e:
        print(f"The agent isn't answering on port {settings.port}: {e}", file=sys.stderr)
        return 1
    if reply.get("type") == "error":
        print(reply["error"], file=sys.stderr)
        return 1
    if cmd == "pending":
        r = reply["request"]
        print(f'{r["device_name"]} ({r["peer"]}) code {r["code"]}, {r["expires_in"]} s left' if r else "Nothing waiting")
    elif cmd == "approve":
        print(f'Allowed {reply["device_name"]}')
    elif cmd == "deny":
        print(f'Refused {reply["device_name"]}' if reply["device_name"] else "Nothing waiting")
    elif cmd == "devices":
        for d in reply["devices"]:
            seen = time.strftime("%Y-%m-%d %H:%M", time.localtime(d["last_seen"])) if d["last_seen"] else "never"
            print(f'{d["id"]}  {d["name"]:<30} paired {time.strftime("%Y-%m-%d", time.localtime(d["created"]))}, '
                  f"last seen {seen}")
        if not reply["devices"]:
            print("No paired devices")
    elif cmd == "revoke":
        print(f'Unpaired {reply["device"]["name"]}' if reply["device"] else "No device with that id")
    return 0


def main(argv=None):
    args = parse_args(argv)
    handlers = None
    if args.log_file:
        args.log_file.parent.mkdir(parents=True, exist_ok=True)
        handlers = [RotatingFileHandler(args.log_file, maxBytes=1_000_000, backupCount=2, encoding="utf-8")]
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO, handlers=handlers,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("websockets").setLevel(logging.WARNING)
    try:
        return start(args)
    except Exception:
        # As a scheduled task nobody sees stderr: without this line the agent would just vanish
        log.exception("Agent stopped")
        return 1


def start(args) -> int:
    settings = Settings.load(args.data_dir)
    for key in ("port", "bind", "interval_ms", "name", "lhm_dir"):
        if getattr(args, key) is not None:
            setattr(settings, key, getattr(args, key))
    if args.no_lhm:
        settings.use_lhm = False

    try:
        token = load_or_create_token(args.data_dir)
    except PermissionError:
        print(f"Can't read {args.data_dir}: run this as administrator.", file=sys.stderr)
        return 1
    if args.show_token:
        print(token)
        return 0
    if args.command != "run":
        return run_command(args, settings, token)

    from .collector import Collector
    from .devices import DeviceRegistry
    from .server import MetricsServer, resolve_bind

    collector = Collector(settings.name, settings.use_lhm, settings.lhm_dir)
    if args.once:
        collector.prime()
        time.sleep(1)
        print(json.dumps({"hello": collector.hello(settings.interval_ms), "sample": collector.sample()}, indent=2))
        return 0

    hosts = resolve_bind(settings.bind)
    if settings.bind == "tailscale" and args.wait_tailscale and len(hosts) == 1:
        log.info("Waiting up to %d s for a Tailscale address", args.wait_tailscale)
        deadline = time.monotonic() + args.wait_tailscale
        while len(hosts) == 1 and time.monotonic() < deadline:
            time.sleep(5)
            hosts = resolve_bind(settings.bind)
        if len(hosts) == 1:
            log.error("Still no Tailscale address: exiting so the task scheduler retries later")
            return 2

    server = MetricsServer(collector, token, settings.interval_ms, devices=DeviceRegistry(args.data_dir),
                           history_minutes=int(settings.history_minutes), popup=bool(settings.pairing_popup))
    try:
        asyncio.run(server.run(hosts, settings.port))
    except KeyboardInterrupt:
        pass
    finally:
        collector.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
