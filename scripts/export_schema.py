
"""Dispatchly TMS — Read-only SQLite schema exporter."""

from pathlib import Path
import sqlite3
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from config import DB_PATH

SQL_FILE = ROOT / "migrations" / "sqlite" / "0001_baseline.sql"
REPORT = ROOT / "docs" / "database_schema_current.md"

OBJECT_QUERY = """
SELECT type, name, sql
FROM sqlite_master
WHERE type IN ('table', 'index', 'view', 'trigger')
  AND name NOT LIKE 'sqlite_%'
  AND sql IS NOT NULL
ORDER BY CASE type
  WHEN 'table' THEN 1
  WHEN 'index' THEN 2
  WHEN 'view' THEN 3
  ELSE 4 END, name
"""


def identifier(name):
    return '"' + name.replace('"', '""') + '"'


def main():
    if not DB_PATH.is_file():
        raise SystemExit(f"Database not found: {DB_PATH}")

    if SQL_FILE.exists() or REPORT.exists():
        raise SystemExit(
            "Baseline already exists. Do not overwrite it; "
            "create a new migration for future changes."
        )

    # Open the existing database READ-ONLY.
    uri = DB_PATH.resolve().as_uri() + "?mode=ro"

    with sqlite3.connect(uri, uri=True) as db:
        db.row_factory = sqlite3.Row

        integrity = db.execute(
            "PRAGMA integrity_check"
        ).fetchone()[0]

        if integrity != "ok":
            raise SystemExit(
                "Database integrity check failed. Stop here."
            )

        violations = db.execute(
            "PRAGMA foreign_key_check"
        ).fetchall()

        if violations:
            raise SystemExit(
                "Existing foreign-key violations found. "
                "Stop and investigate before exporting."
            )

        objects = db.execute(OBJECT_QUERY).fetchall()

        tables = [
            obj["name"] for obj in objects
            if obj["type"] == "table"
        ]

        required = {
            "agencies",
            "carriers",
            "loads",
            "invoices",
            "invoice_lines",
        }

        if not required.issubset(tables):
            raise SystemExit(
                f"Unexpected database schema: {tables}"
            )

        # Create schema-only SQL.
        sql_lines = [
            "-- Dispatchly TMS SQLite schema baseline.",
            "-- Contains structure only; NO business records.",
            "-- Use on NEW EMPTY databases only.",
            "-- NEVER apply directly to your working database.",
            "",
        ]

        for obj in objects:
            statement = obj["sql"].strip().rstrip(";")
            sql_lines.append(statement + ";\n")

        # Create readable Markdown documentation.
        report = [
            "# Dispatchly TMS — Current SQLite Schema",
            "",
            "Generated from the existing local database.",
            "This is an audit, not the final SaaS schema.",
            "",
            f"- Tables: {len(tables)}",
            f"- Explicit indexes: "
            f"{sum(x['type'] == 'index' for x in objects)}",
            "",
        ]

        for table in tables:
            report.extend([
                f"## {table}",
                "",
                "| Column | Type | Required | Primary key |",
                "|---|---|---|---|",
            ])

            columns = db.execute(
                f"PRAGMA table_info({identifier(table)})"
            ).fetchall()

            for col in columns:
                report.append(
                    f"| {col['name']} | "
                    f"{col['type'] or 'unspecified'} | "
                    f"{'Yes' if col['notnull'] else 'No'} | "
                    f"{'Yes' if col['pk'] else 'No'} |"
                )

            report.extend(["", "**Foreign keys:**"])

            foreign_keys = db.execute(
                f"PRAGMA foreign_key_list({identifier(table)})"
            ).fetchall()

            if foreign_keys:
                for fk in foreign_keys:
                    report.append(
                        f"- `{fk['from']}` → "
                        f"`{fk['table']}.{fk['to']}`"
                    )
            else:
                report.append("- None")

            report.append("")

    # Only write files after all validation succeeds.
    SQL_FILE.parent.mkdir(parents=True, exist_ok=True)
    REPORT.parent.mkdir(parents=True, exist_ok=True)

    SQL_FILE.write_text(
        "\n".join(sql_lines).rstrip() + "\n",
        encoding="utf-8",
    )

    REPORT.write_text(
        "\n".join(report).rstrip() + "\n",
        encoding="utf-8",
    )

    print(
        f"PASS: exported {len(tables)} tables to "
        f"{SQL_FILE.relative_to(ROOT)}"
    )
    print(
        f"PASS: wrote schema report to "
        f"{REPORT.relative_to(ROOT)}"
    )
    print("Live database was opened read-only and unchanged.")


if __name__ == "__main__":
    main()
