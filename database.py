
"""Dispatchly TMS - Database Operations.

Centralized SQLite connections, transactions,
and reusable SQL query helpers.

Current environment: Local development.
Future environment: Supabase PostgreSQL.
"""

from __future__ import annotations

import sqlite3
from contextlib import contextmanager
from typing import Iterator

from config import DB_PATH, ensure_local_directories


# -----------------------------------
# 1. DATABASE CONNECTION
# -----------------------------------

def connect() -> sqlite3.Connection:
    """Create and configure a SQLite connection."""

    ensure_local_directories()

    db = sqlite3.connect(
        DB_PATH,
        timeout=10
    )

    # Allow column-name access
    db.row_factory = sqlite3.Row

    # Enforce foreign key relationships
    db.execute("PRAGMA foreign_keys = ON")

    # Wait briefly when another connection holds a lock
    db.execute("PRAGMA busy_timeout = 10000")

    return db


# -----------------------------------
# 2. DATABASE SESSION MANAGEMENT
# -----------------------------------

@contextmanager
def db_session() -> Iterator[sqlite3.Connection]:
    """Manage commit, rollback, and connection closing."""

    db = connect()

    try:
        yield db
        db.commit()

    except Exception:
        db.rollback()
        raise

    finally:
        db.close()


# -----------------------------------
# 3. FETCH MULTIPLE RECORDS
# -----------------------------------

def rows(
    db: sqlite3.Connection,
    sql: str,
    params=()
) -> list[dict]:
    """Execute a query and return all matching records."""

    result = db.execute(sql, params).fetchall()

    return [dict(row) for row in result]


# -----------------------------------
# 4. FETCH A SINGLE RECORD
# -----------------------------------

def one(
    db: sqlite3.Connection,
    sql: str,
    params=()
) -> dict | None:
    """Execute a query and return one record or None."""

    result = db.execute(sql, params).fetchone()

    return dict(result) if result else None
