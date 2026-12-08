
"""Dispatchly TMS - Application Configuration"""

import os
from pathlib import Path

# Main project directory
ROOT = Path(__file__).resolve().parent

# Current local data directory
DATA_DIR = Path(
    os.environ.get(
        "DISPATCHLY_DATA_DIR",
        str(ROOT / "data")
    )
)

# SQLite database (current development database)
DB_PATH = DATA_DIR / "dispatchly.db"

# Local document storage
UPLOADS = DATA_DIR / "uploads"


def ensure_local_directories():
    """Create required folders if they do not exist."""
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    UPLOADS.mkdir(exist_ok=True)

