"""PyInstaller entry point for the tray app (windowed, no console)."""
import sys

from rigwatch_agent.tray import main

sys.exit(main())
