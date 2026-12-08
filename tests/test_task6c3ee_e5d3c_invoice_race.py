"""Dispatchly TMS E5-D3C: two-connection invoice issuance race, DEVELOPMENT ONLY.

Runs against PostgreSQL directly (NOT the FastAPI billing UI).
It deliberately creates QA invoice records. On a passing test, --void-qa-on-pass
voids them; on failure it preserves evidence for investigation.

Prerequisite: delivered, trusted POD-verified, UNBILLED disposable load.
DO NOT run on production or a real customer's load.

pip install "psycopg[binary]"
python tests/test_task6c3ee_e5d3c_invoice_race.py \
  --expected-project-ref <DEV_PROJECT_REF> --agency <UUID> --load <UUID> \
  --confirm-dev --void-qa-on-pass
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import getpass
import os
import re
from threading import Barrier
from uuid import UUID, uuid4

try:
    import psycopg
    from psycopg.conninfo import conninfo_to_dict
    from psycopg.rows import dict_row
except ImportError as exc:
    raise SystemExit('Install QA-only dependency: python -m pip install "psycopg[binary]"') from exc

PREFIX = "E5D3C-QA-"
RUN_PREFIX = PREFIX + uuid4().hex[:10] + "-"


class CheckFailed(RuntimeError):
    pass


def check(condition: bool, message: str) -> None:
    if not condition:
        raise CheckFailed(message)


def parse_uuid(text: str) -> str:
    try:
        return str(UUID(text))
    except (TypeError, ValueError, AttributeError) as exc:
        raise CheckFailed("Agency and load must be valid UUIDs") from exc


def connect(dsn: str):
    return psycopg.connect(
        dsn,
        connect_timeout=15,
        sslmode="require",
        prepare_threshold=None,
        row_factory=dict_row,
    )


def prepare_connection(conn) -> None:
    with conn.cursor() as cur:
        cur.execute("SET LOCAL lock_timeout = '20s'")
        cur.execute("SET LOCAL statement_timeout = '45s'")


def db_preflight(dsn: str, agency: str, load: str) -> dict:
    with connect(dsn) as conn:
        with conn.transaction():
            with conn.cursor() as cur:
                cur.execute("SET TRANSACTION READ ONLY")
                cur.execute(
                    """SELECT id, agency_id, carrier_id, status, pod_status,
                              pickup_date, delivery_date, gross_cents
                       FROM public.loads
                       WHERE id = %s AND agency_id = %s""",
                    (load, agency),
                )
                row = cur.fetchone()
                check(row is not None, "Specified load not found in this agency")
                check(row["status"] == "delivered", "Load must be delivered")
                check(row["pod_status"] == "verified", "Load POD must be verified")
                check(row["gross_cents"] > 0, "Load gross_cents must be positive")
                cur.execute(
                    "SELECT dispatchly_private.load_has_verified_pod(%s,%s,%s) AS eligible",
                    (agency, str(row["carrier_id"]), load),
                )
                check(bool(cur.fetchone()["eligible"]), "Trusted POD attestation / eligibility missing")
                cur.execute(
                    """SELECT count(*) AS n
                       FROM public.invoice_lines il
                       JOIN public.invoices i ON i.id=il.invoice_id
                         AND i.agency_id=il.agency_id AND i.carrier_id=il.carrier_id
                       WHERE il.agency_id=%s AND il.carrier_id=%s
                         AND il.load_id=%s AND il.voided_at IS NULL
                         AND i.status <> 'void'""",
                    (agency, str(row["carrier_id"]), load),
                )
                check(cur.fetchone()["n"] == 0,
                      "Load is already referenced by an active invoice; use a fresh QA load")
                cur.execute("SHOW transaction_isolation")
                check(cur.fetchone()["transaction_isolation"] == "read committed",
                      "Test requires PostgreSQL READ COMMITTED isolation")
                cur.execute(
                    "SELECT round(%s::numeric * 500 / 10000)::bigint AS fee",
                    (row["gross_cents"],),
                )
                row["fee"] = cur.fetchone()["fee"]
    print("PASS: Development load is delivered, attested and unbilled")
    return row


def create_invoice(cur, fixture: dict, agency: str, load: str) -> str:
    carrier = str(fixture["carrier_id"])
    cur.execute(
        """INSERT INTO public.invoices
           (agency_id,carrier_id,invoice_number,period_start,period_end,
            fee_type,fee_bps,total_gross_cents,fee_cents)
           VALUES (%s,%s,%s,%s,%s,'percentage',500,%s,%s)
           RETURNING id""",
        (agency, carrier, RUN_PREFIX + uuid4().hex[:12],
         min(fixture["pickup_date"], fixture["delivery_date"]),
         max(fixture["pickup_date"], fixture["delivery_date"]),
         fixture["gross_cents"], fixture["fee"]),
    )
    invoice_id = str(cur.fetchone()["id"])
    cur.execute(
        """INSERT INTO public.invoice_lines
           (agency_id,carrier_id,invoice_id,load_id,
            line_type,description,gross_cents,fee_bps,fee_cents)
           VALUES (%s,%s,%s,%s,'load_fee',%s,%s,500,%s)""",
        (agency, carrier, invoice_id, load,
         "E5-D3C disposable concurrent invoice QA",
         fixture["gross_cents"], fixture["fee"]),
    )
    return invoice_id


def stage_two_drafts(dsn: str, fixture: dict, agency: str, load: str) -> tuple[str, list[str]]:
    """Prepare two committed drafts. Unique-on-load schemes may forbid this."""
    seen: list[str] = []
    try:
        with connect(dsn) as conn:
            with conn.transaction():
                with conn.cursor() as cur:
                    prepare_connection(conn)
                    seen.append(create_invoice(cur, fixture, agency, load))
                    seen.append(create_invoice(cur, fixture, agency, load))
        print("PASS: Two committed draft invoices staged; testing simultaneous issuance")
        return "issue", seen
    except psycopg.Error as exc:
        # Whole staging transaction is rolled back if the second insert fails.
        # Only a recognized duplicate business rule is a valid fallback.
        reason = (str(exc) or "").lower()
        if len(seen) == 1 and (exc.sqlstate == "23505" or
                (exc.sqlstate == "P0001" and any(x in reason for x in
                    ("duplicate", "already", "invoic", "billed")))):
            print("PASS: Database prevents simultaneous draft references for one load")
            print("INFO: Testing concurrent create-and-issue transactions instead")
            return "create-and-issue", []
        raise CheckFailed(
            f"Unexpected error staging drafts (SQLSTATE {exc.sqlstate}); investigate first"
        ) from exc


@dataclass
class Result:
    outcome: str
    invoice_id: str | None
    sqlstate: str | None = None
    message: str = ""


def worker(dsn: str, barrier: Barrier, mode: str, invoice_id: str | None,
           fixture: dict, agency: str, load: str) -> Result:
    # Two separate physical PostgreSQL connections, not two cursors on one.
    created: str | None = invoice_id
    try:
        with connect(dsn) as conn:
            with conn.transaction():
                with conn.cursor() as cur:
                    prepare_connection(conn)
                    barrier.wait(timeout=20)
                    if mode == "create-and-issue":
                        created = create_invoice(cur, fixture, agency, load)
                    cur.execute(
                        """UPDATE public.invoices
                           SET status='issued', issued_at=now(),
                               issued_date=current_date
                           WHERE id=%s AND agency_id=%s AND status='draft'
                           RETURNING id""",
                        (created, agency),
                    )
                    check(cur.fetchone() is not None, "QA draft not updated")
        return Result("committed", created)
    except psycopg.Error as exc:
        return Result("rejected", created if mode == "issue" else None,
                      exc.sqlstate, str(exc).splitlines()[0][:180])
    except Exception as exc:
        return Result("error", created if mode == "issue" else None,
                      None, f"{type(exc).__name__}: {str(exc)[:120]}")


def get_invoices(dsn: str, agency: str, load: str) -> tuple[list[dict], int]:
    with connect(dsn) as conn:
        with conn.transaction():
            with conn.cursor() as cur:
                cur.execute("SET TRANSACTION READ ONLY")
                cur.execute(
                    """SELECT i.id,i.invoice_number,i.status,
                              il.load_id,il.fee_cents
                       FROM public.invoices i
                       JOIN public.invoice_lines il ON il.invoice_id=i.id
                          AND il.agency_id=i.agency_id AND il.carrier_id=i.carrier_id
                       WHERE il.agency_id=%s AND il.load_id=%s
                         AND i.invoice_number LIKE %s
                       ORDER BY i.created_at,i.id""",
                    (agency, load, RUN_PREFIX + "%"),
                )
                rows = cur.fetchall()
                cur.execute(
                    """SELECT count(DISTINCT i.id) AS n
                       FROM public.invoice_lines il
                       JOIN public.invoices i ON i.id=il.invoice_id
                          AND i.agency_id=il.agency_id AND i.carrier_id=il.carrier_id
                       WHERE il.agency_id=%s AND il.load_id=%s
                         AND il.voided_at IS NULL
                         AND i.status IN ('issued','paid')
                         AND (il.line_type='load_fee' OR il.fee_cents>0)""",
                    (agency, load),
                )
                count = cur.fetchone()["n"]
    return rows, count


def void_qa(dsn: str, agency: str, load: str, invoice_ids: list[str]) -> None:
    if not invoice_ids:
        return
    with connect(dsn) as conn:
        with conn.transaction():
            with conn.cursor() as cur:
                prepare_connection(conn)
                cur.execute(
                    """UPDATE public.invoices
                       SET status='void'
                       WHERE id = ANY(%s::uuid[])
                         AND agency_id=%s AND invoice_number LIKE %s
                         AND status IN ('draft','issued')
                       RETURNING id""",
                    (invoice_ids, agency, RUN_PREFIX + "%"),
                )
                changed = {str(row["id"]) for row in cur.fetchall()}
                check(changed == set(invoice_ids),
                      "Unexpected number of QA invoices voided; transaction rolled back")
    print("PASS: QA invoices marked VOID (audit records retained; nothing deleted)")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--expected-project-ref", required=True)
    p.add_argument("--agency", required=True)
    p.add_argument("--load", required=True)
    p.add_argument("--confirm-dev", action="store_true")
    p.add_argument("--void-qa-on-pass", action="store_true")
    args = p.parse_args()

    ref = args.expected_project_ref.strip().lower()
    check(bool(re.fullmatch(r"[a-z0-9]{8,32}", ref)), "Invalid project reference")
    check(args.confirm_dev, "Explicit --confirm-dev is required")
    agency, load = parse_uuid(args.agency), parse_uuid(args.load)
    supabase_url = os.getenv("E5C3_SUPABASE_URL", "").strip().rstrip("/")
    check(supabase_url == f"https://{ref}.supabase.co",
          "E5C3_SUPABASE_URL must match the confirmed development project")

    print("DEV ONLY: PostgreSQL will create real disposable QA invoices")
    print("Get the Session Pooler connection string from the DEVELOPMENT project's Connect panel.")
    dsn = getpass.getpass("Paste DEV Session Pooler PostgreSQL URI (hidden): ").strip()
    check(dsn.startswith(("postgresql://", "postgres://")),
          "Use a PostgreSQL URI, not a Supabase HTTPS API URL")
    spec = conninfo_to_dict(dsn)
    user, host = spec.get("user", ""), spec.get("host", "")
    check(user == f"postgres.{ref}" or host == f"db.{ref}.supabase.co",
          "Database connection does not identify the expected development project")
    check("supabase.com" in host or "supabase.co" in host,
          "Database hostname is not recognized as Supabase")
    check(spec.get("dbname", "postgres") == "postgres",
          "Expected the Supabase postgres database")
    # No connection string, password, or JWT printed or stored by this script.

    print("QA run tag:", RUN_PREFIX)
    fixture = db_preflight(dsn, agency, load)
    mode, draft_ids = stage_two_drafts(dsn, fixture, agency, load)
    barrier = Barrier(2)
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [
            pool.submit(worker, dsn, barrier, mode,
                        draft_ids[i] if draft_ids else None,
                        fixture, agency, load)
            for i in range(2)
        ]
        results = [f.result(timeout=90) for f in futures]

    for i, outcome in enumerate(results, 1):
        detail = f" SQLSTATE={outcome.sqlstate}" if outcome.sqlstate else ""
        print(f"Transaction {i}: {outcome.outcome}{detail}")

    qa_rows, billed = get_invoices(dsn, agency, load)
    ids = [str(r["id"]) for r in qa_rows]
    issued = [r for r in qa_rows if r["status"] == "issued"]
    print(f"Committed QA invoices: {len(qa_rows)}; issued: {len(issued)}")
    print(f"Total active issued/paid invoices for QA load: {billed}")
    for r in qa_rows:
        print(f"QA invoice {r['id']} status={r['status']}")

    # In a valid race exactly one transaction commits an issued invoice.
    # The other must fail due to an integrity/business constraint.
    if not (len([r for r in results if r.outcome == "committed"]) == 1
            and len([r for r in results if r.outcome == "rejected"]) == 1
            and len(issued) == 1 and billed == 1):
        raise CheckFailed(
            "CONCURRENCY INVARIANT FAILED or uncertain result: do NOT proceed. "
            "Preserve QA invoice IDs and inspect database before changes."
        )
    print("PASS: Exactly one concurrent invoice issuance committed")
    print("PASS: No double charge on the same load")

    if args.void_qa_on_pass:
        try:
            void_qa(dsn, agency, load, ids)
            _, billed_after = get_invoices(dsn, agency, load)
            check(billed_after == 0, "QA invoice void did not clear billed state")
        except (psycopg.Error, CheckFailed) as exc:
            print("WARNING: QA invoice cleanup failed; retain IDs for manual review")
            print(f"Reason: {type(exc).__name__}")
    else:
        print("NOTE: QA invoices remain in DEV. Void them before reusing the load.")

    print("ALL E5-D3C CONCURRENT BILLING CHECKS PASSED")


if __name__ == "__main__":
    try:
        main()
    except (CheckFailed, psycopg.Error) as exc:
        # No credentials, query parameters, or database DSN printed.
        print("FAIL:", str(exc) if isinstance(exc, CheckFailed) else
              f"PostgreSQL error SQLSTATE={exc.sqlstate}; inspect DEV connection/test data")
        raise SystemExit(1) from None
