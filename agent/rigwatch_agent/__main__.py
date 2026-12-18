"""python -m rigwatch_agent [--port 8766] [--bind tailscale|all|ADDR,...] [--interval 1000] [--name NAME]"""

from __future__ import annotations

import argparse
import asyncio
import logging
import sys
from pathlib import Path

from . import __version__
from .collector import Collector
from .config import Settings, default_data_dir, load_or_create_token
from .server import MetricsServer, resolve_bind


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
    p.add_argument("-v", "--verbose", action="store_true")
    p.add_argument("--version", action="version", version=__version__)
    args = p.parse_args(argv)

    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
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

    server = MetricsServer(collector, token, settings.interval_ms)
    try:
        asyncio.run(server.run(resolve_bind(settings.bind), settings.port))
    except KeyboardInterrupt:
        pass
    finally:
        collector.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
