
"""Verify the SQLite baseline in a temporary database."""

from pathlib import Path
import re
import sqlite3
import sys
import tempfile
from contextlib import closing

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from config import DB_PATH

BASELINE = (
    ROOT / "migrations" / "sqlite" / "0001_baseline.sql"
)

QUERY = """
SELECT type, name, sql
FROM sqlite_master
WHERE type IN ('table', 'index', 'view', 'trigger')
  AND name NOT LIKE 'sqlite_%'
  AND sql IS NOT NULL
"""


def schema(db):
    """Return normalized schema definitions."""
    return {
        (row[0], row[1]): re.sub(
            r"\s+", " ", row[2].strip().rstrip(";")
        )
        for row in db.execute(QUERY)
    }


def main():
    if not BASELINE.is_file():
        raise SystemExit(
            "Baseline missing. Run export_schema.py first."
        )

    if not DB_PATH.is_file():
        raise SystemExit(
            f"Current database not found: {DB_PATH}"
        )

    # Read actual schema without modifying database.
    live_uri = DB_PATH.resolve().as_uri() + "?mode=ro"

    with closing(
    sqlite3.connect(live_uri, uri=True)
    ) as live:
       expected = schema(live)

    # Create a completely separate temporary database.
    with tempfile.TemporaryDirectory() as directory:
        test_database = Path(directory) / "replay.db"

        with closing(sqlite3.connect(str(test_database))) as replay:
            replay.execute("PRAGMA foreign_keys = ON")

            # Rebuild schema from our baseline.
            replay.executescript(
                BASELINE.read_text(encoding="utf-8")
            )

            actual = schema(replay)

            assert actual == expected, (
                "Schema differs from saved baseline.\n"
                f"Missing: "
                f"{sorted(set(expected) - set(actual))}\n"
                f"Extra: "
                f"{sorted(set(actual) - set(expected))}"
            )

            # Verify database integrity.
            integrity = replay.execute(
                "PRAGMA integrity_check"
            ).fetchone()[0]

            assert integrity == "ok"

            # Verify foreign-key consistency.
            violations = replay.execute(
                "PRAGMA foreign_key_check"
            ).fetchall()

            assert not violations

            # Ensure no business records were copied.
            tables = [
                name
                for kind, name in actual
                if kind == "table"
            ]

            for table in tables:
                safe_name = (
                    '"' + table.replace('"', '""') + '"'
                )

                count = replay.execute(
                    f"SELECT COUNT(*) FROM {safe_name}"
                ).fetchone()[0]

                assert count == 0

    print(
        f"PASS: baseline recreates {len(tables)} "
        "empty tables with matching schema."
    )
    print(
        "PASS: integrity, foreign keys, "
        "and no copied business records."
    )
    print("Live SQLite database was never modified.")


if __name__ == "__main__":
    main()
