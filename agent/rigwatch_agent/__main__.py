"""python -m rigwatch_agent [--port 8766] [--bind tailscale|all|ADDR,...] [--interval 1000] [--name NAME]"""

from __future__ import annotations

import argparse
import asyncio
import logging
import sys
import time
from logging.handlers import RotatingFileHandler
from pathlib import Path

from . import __version__
from .collector import Collector
from .config import Settings, default_data_dir, load_or_create_token
from .server import MetricsServer, resolve_bind

log = logging.getLogger("rigwatch_agent")


def main(argv=None):
    p = argparse.ArgumentParser(prog="rigwatch-agent", description="Stream live PC metrics over a websocket.")
    p.add_argument("--data-dir", type=Path, default=default_data_dir(), help="folder for config.json and the token")
    p.add_argument("--port", type=int)
    p.add_argument("--bind", help='"tailscale" (default), "all", or comma-separated addresses')
    p.add_argument("--interval", type=int, dest="interval_ms", help="sample interval in ms (min 250)")
    p.add_argument("--name", help="display name for this PC")
    p.add_argument("--lhm-dir", help="folder with LibreHardwareMonitorLib.dll")
    p.add_argument("--no-lhm", action="store_true", help="don't load LibreHardwareMonitor")
    p.add_argument("--show-token", action="store_true", help="print the access token and exit")
    p.add_argument("--once", action="store_true", help="print one sample as JSON and exit")
    p.add_argument("--log-file", type=Path, help="write the log here (rotated at 1 MB) instead of the console")
    p.add_argument("--wait-tailscale", type=int, default=0, metavar="SEC",
                   help='with --bind tailscale: wait up to SEC seconds for a Tailscale address (for start at boot)')
    p.add_argument("-v", "--verbose", action="store_true")
    p.add_argument("--version", action="version", version=__version__)
    args = p.parse_args(argv)

    handlers = None
    if args.log_file:
        args.log_file.parent.mkdir(parents=True, exist_ok=True)
        handlers = [RotatingFileHandler(args.log_file, maxBytes=1_000_000, backupCount=2, encoding="utf-8")]
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO, handlers=handlers,
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("websockets").setLevel(logging.WARNING)

    settings = Settings.load(args.data_dir)
    for key in ("port", "bind", "interval_ms", "name", "lhm_dir"):
        if getattr(args, key) is not None:
            setattr(settings, key, getattr(args, key))
    if args.no_lhm:
        settings.use_lhm = False

    token = load_or_create_token(args.data_dir)
    if args.show_token:
        print(token)
        return 0

    collector = Collector(settings.name, settings.use_lhm, settings.lhm_dir)
    if args.once:
        import json
        import time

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

    server = MetricsServer(collector, token, settings.interval_ms)
    try:
        asyncio.run(server.run(hosts, settings.port))
    except KeyboardInterrupt:
        pass
    except Exception:
        log.exception("Agent stopped")
        return 1
    finally:
        collector.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
