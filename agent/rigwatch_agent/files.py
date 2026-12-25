"""Small files that must survive the PC losing power in the middle of a save."""

from __future__ import annotations

import os
from pathlib import Path


def write_durable(path: Path, text: str):
    """Replace `path` with `text`: after a power cut it holds either the old or the new content.

    Without the fsync, Windows may record the rename before the data reaches the disk, and the file comes back as
    the right number of zero bytes."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)
