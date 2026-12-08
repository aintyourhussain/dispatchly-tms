
"""Dispatchly TMS - Database Layer Tests."""

import tempfile
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import database


with tempfile.TemporaryDirectory() as tmp:

    # Use a temporary database, not the live TMS database.
    original_path = database.DB_PATH
    database.DB_PATH = Path(tmp) / "test_database.db"

    try:

        # TEST 1: Table creation and automatic commit
        with database.db_session() as db:
            db.execute(
                """
                CREATE TABLE example (
                    id INTEGER PRIMARY KEY,
                    label TEXT NOT NULL
                )
                """
            )

            db.execute(
                "INSERT INTO example(label) VALUES (?)",
                ("Saved",)
            )

        # TEST 2: Read helpers
        with database.db_session() as db:

            result = database.one(
                db,
                "SELECT label FROM example WHERE id=?",
                (1,)
            )

            assert result["label"] == "Saved"

            results = database.rows(
                db,
                "SELECT * FROM example"
            )

            assert len(results) == 1

            missing = database.one(
                db,
                "SELECT * FROM example WHERE id=?",
                (999,)
            )

            assert missing is None

        # TEST 3: Transaction rollback
        try:
            with database.db_session() as db:

                db.execute(
                    "INSERT INTO example(label) VALUES (?)",
                    ("Rolled back",)
                )

                raise RuntimeError("Rollback test")

        except RuntimeError:
            pass

        # TEST 4: Verify rollback and foreign keys
        with database.db_session() as db:

            count = db.execute(
                "SELECT COUNT(*) FROM example"
            ).fetchone()[0]

            assert count == 1

            foreign_keys = db.execute(
                "PRAGMA foreign_keys"
            ).fetchone()[0]

            assert foreign_keys == 1

    finally:
        database.DB_PATH = original_path


print(
    "PASS: database connection, SELECT helpers, "
    "commit, rollback, foreign keys"
)
