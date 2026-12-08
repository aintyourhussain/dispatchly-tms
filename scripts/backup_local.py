
from pathlib import Path
from datetime import datetime
import os
import shutil
import sqlite3

# Project directory
ROOT = Path(__file__).resolve().parents[1]

# Respect custom data directory if configured
DATA_DIR = Path(
    os.environ.get("DISPATCHLY_DATA_DIR", ROOT / "data")
).resolve()

DATABASE = DATA_DIR / "dispatchly.db"

# Store backups outside the project
BACKUP_ROOT = Path.home() / "Dispatchly_TMS_Backups"

timestamp = datetime.now().strftime("%Y-%m-%d_%H-%M-%S_%f")
BACKUP = BACKUP_ROOT / timestamp

if not DATABASE.is_file():
    raise SystemExit(
        f"Database not found: {DATABASE}\n"
        "Check your project before continuing."
    )

BACKUP.mkdir(parents=True, exist_ok=False)

# 1. Back up source code
shutil.copytree(
    ROOT,
    BACKUP / "source",
    ignore=shutil.ignore_patterns(
        ".venv",
        ".git",
        "data",
        "__pycache__",
        ".pytest_cache",
        ".pdf-preview",
        "*.pyc",
    ),
)

# 2. Back up documents and location directory
shutil.copytree(
    DATA_DIR,
    BACKUP / "data",
    ignore=shutil.ignore_patterns(
        "*.db",
        "*.db-wal",
        "*.db-shm",
    ),
)

# 3. Create consistent SQLite database backup
backup_db = BACKUP / "data" / "dispatchly.db"

source = sqlite3.connect(str(DATABASE))
target = sqlite3.connect(str(backup_db))

try:
    source.backup(target)
finally:
    source.close()
    target.close()

# 4. Verify backup database integrity
check = sqlite3.connect(str(backup_db))

try:
    result = check.execute(
        "PRAGMA integrity_check"
    ).fetchone()[0]
finally:
    check.close()

if result != "ok":
    raise RuntimeError(
        f"Database backup integrity check failed: {result}"
    )

print("\nDISPATCHLY TMS BACKUP COMPLETED")
print("--------------------------------")
print(f"Location: {BACKUP}")
print("Source code: Backed up")
print("Database: Backed up and verified")
print("Documents: Backed up")
print("City directory: Backed up")
