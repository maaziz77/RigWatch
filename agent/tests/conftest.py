import sys
from pathlib import Path

# Run without installing the package, and reach tools/ws_probe.py.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
