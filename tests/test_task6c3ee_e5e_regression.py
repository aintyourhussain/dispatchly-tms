"""Dispatchly TMS E5-E reproducible NON-LIVE POD regression.

Runs only explicitly approved local/mock suites. It never runs Supabase live
probes or applies SQL, migrations, uploads, invoices, or database cleanup.

From the Dispatchly project root:
    python tests/test_task6c3ee_e5e_regression.py --preflight
    python tests/test_task6c3ee_e5e_regression.py --run

Outputs a timestamped Markdown and JSON record under reports/.
Do not treat a green local run as proof of live Supabase or browser QA.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]

# Each is an intentionally non-live test script used during the E5 milestones.
# Do not add any script ending in *_live.py to this list.
CLOUD_TESTS = [
    "tests/test_task6c3ed_workflow.py",
    "tests/test_task6c3ee_pod.py",
    "tests/test_task6c3ee_e5_attestation_helper.py",
    "tests/test_task6c3ee_e5_download_integrity.py",
    "tests/test_task6c3ee_e5c_recovery.py",
]
LOCAL_TESTS = [
    "tests/test_schema_baseline.py",
    "tests/test_database.py",
    "tests/test_cities.py",
    "tests/test_workflow.py",
]
SOURCE_FILES = [
    "app.py", "auth_client.py", "cloud_pod.py",
    "cloud_pod_recovery.py", "pod_attestation.py",
    "static/login.html", "static/cloud-workspace.js",
    "static/cloud-workspace.css",
    "supabase/migrations/20261122001800_pod_attestation_enforcement.sql",
    "supabase/migrations/20261122001900_pod_reservation_recovery.sql",
]
# These run only with deliberate human selection and disposable Development data.
LIVE_TEST_MARKERS = ("live", "race", "integration")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def execute(name: str, command: list[str], mode: str, root: Path,
            timeout: int) -> dict:
    env = os.environ.copy()
    env["DISPATCHLY_AUTH_MODE"] = mode
    # Ensure tests don't inadvertently point a local run at a remote service.
    # The named E5 unit suites use mocked httpx clients and JWT contexts.
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    started = time.monotonic()
    print(f"\n=== {name} [{mode}] ===", flush=True)
    try:
        completed = subprocess.run(
            command, cwd=str(root), env=env,
            capture_output=True, text=True, encoding="utf-8",
            errors="replace", timeout=timeout, check=False,
        )
        elapsed = round(time.monotonic() - started, 2)
        if completed.stdout:
            print(completed.stdout[-6000:], end="" if completed.stdout.endswith("\n") else "\n")
        if completed.stderr:
            print(completed.stderr[-3500:], file=sys.stderr,
                  end="" if completed.stderr.endswith("\n") else "\n")
        status = "PASS" if completed.returncode == 0 else "FAIL"
        print(f"RESULT {status} — {name} ({elapsed:.2f}s)", flush=True)
        return {"name": name, "mode": mode, "status": status,
                "exit_code": completed.returncode, "duration_s": elapsed}
    except subprocess.TimeoutExpired:
        elapsed = round(time.monotonic() - started, 2)
        print(f"RESULT FAIL — {name} (timeout {elapsed:.2f}s)", flush=True)
        return {"name": name, "mode": mode, "status": "FAIL",
                "exit_code": None, "duration_s": elapsed, "reason": "timeout"}
    except OSError as exc:
        print(f"RESULT FAIL — {name} (could not launch: {type(exc).__name__})", flush=True)
        return {"name": name, "mode": mode, "status": "FAIL",
                "exit_code": None, "duration_s": 0, "reason": type(exc).__name__}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--preflight", action="store_true",
                       help="Inventory files only; run no tests")
    group.add_argument("--run", action="store_true",
                       help="Run approved non-live regression tests")
    parser.add_argument("--timeout", type=int, default=180,
                        help="Per-test limit in seconds (default 180)")
    args = parser.parse_args()
    if args.timeout < 10 or args.timeout > 900:
        parser.error("--timeout must be between 10 and 900")

    root = ROOT
    now = datetime.now(timezone.utc)
    stamp = now.strftime("%Y%m%d_%H%M%S_UTC")
    required = SOURCE_FILES + CLOUD_TESTS + LOCAL_TESTS
    missing = [f for f in required if not (root / f).is_file()]
    present = [f for f in required if (root / f).is_file()]
    print(f"Project root: {root}")
    print(f"Interpreter: {sys.executable}")
    print(f"Base Python prefix: {sys.base_prefix}")
    print(f"Current Python prefix: {sys.prefix}")
    print(f"Required files: {len(present)}/{len(required)} found")
    for entry in missing:
        print(f"MISSING: {entry}")

    tests_root = root / "tests"
    discovered = sorted(p.name for p in tests_root.glob("test_*.py")) if tests_root.is_dir() else []
    known = {Path(f).name for f in CLOUD_TESTS + LOCAL_TESTS}
    excluded = Path(__file__).name
    others = [name for name in discovered if name not in known and name != excluded]
    if others:
        print("Other tests NOT automatically executed (review before adding):")
        for other in others:
            print(f"  {other}")
    print("Live Supabase tests are never executed by this runner.")

    results: list[dict] = []
    if args.run and not missing:
        compile_files = [f for f in SOURCE_FILES if f.endswith(".py")]
        results.append(execute("Python source syntax",
                               [sys.executable, "-m", "py_compile",
                                *(str(root / f) for f in compile_files)],
                               "supabase", root, args.timeout))
        node = shutil.which("node")
        if node:
            results.append(execute("Cloud Workspace JavaScript syntax",
                                   [node, "--check", str(root / "static/cloud-workspace.js")],
                                   "supabase", root, args.timeout))
        else:
            print("SKIP: Node.js unavailable; check frontend JavaScript syntax manually")
            results.append({"name": "Cloud Workspace JavaScript syntax",
                            "mode": "supabase", "status": "SKIP",
                            "exit_code": None, "reason": "Node.js not found"})
        # The same parent terminal may be configured for Supabase. Child processes
        # explicitly use local only for local suites and cloud only for mocked suites.
        for f in CLOUD_TESTS:
            results.append(execute(f, [sys.executable, str(root / f)],
                                   "supabase", root, args.timeout))
        for f in LOCAL_TESTS:
            results.append(execute(f, [sys.executable, str(root / f)],
                                   "local", root, args.timeout))
    elif args.run:
        print("STOP: Missing required source/test files. No tests were started.")

    counts = {status: sum(x["status"] == status for x in results)
              for status in ("PASS", "FAIL", "SKIP")}
    ok = args.run and not missing and counts["FAIL"] == 0 and counts["SKIP"] == 0
    output = {
        "checkpoint": "Dispatchly TMS E5-E non-live regression",
        "run_type": "run" if args.run else "preflight",
        "timestamp_utc": now.isoformat(),
        "python_version": sys.version.split()[0],
        "missing_files": missing,
        "unreviewed_tests": others,
        "sha256": {f: sha256(root / f) for f in present if f in SOURCE_FILES},
        "results": results,
        "counts": counts,
        "non_live_regression_passed": bool(ok),
        "sql_acceptance_confirmed_by_this_runner": False,
        "live_supabase_acceptance_confirmed_by_this_runner": False,
        "manual_ui_acceptance_confirmed_by_this_runner": False,
        "pod_final_signoff": False,
    }
    reports = root / "reports"
    reports.mkdir(parents=True, exist_ok=True)
    base = reports / f"e5e_regression_{stamp}"
    (base.with_suffix(".json")).write_text(
        json.dumps(output, indent=2) + "\n", encoding="utf-8")

    lines = [
        "# Dispatchly TMS — E5-E regression record", "",
        f"- Generated: {now.isoformat()}",
        f"- Run type: {output['run_type']}",
        f"- Non-live regression result: **{'PASS' if ok else 'NOT YET PASSED'}**",
        f"- Results: {counts['PASS']} PASS / {counts['FAIL']} FAIL / {counts['SKIP']} SKIP", "",
        "## Automated checks", "",
        "| Check | Mode | Status | Seconds |", "|---|---|---|---:|",
    ]
    for entry in results:
        lines.append(f"| `{entry['name']}` | {entry['mode']} | **{entry['status']}** | {entry.get('duration_s','—')} |")
    if missing:
        lines.extend(["", "## Missing required files", ""] + [f"- `{f}`" for f in missing])
    if others:
        lines.extend(["", "## Discovered tests not executed", ""] + [f"- `{x}`" for x in others])
    lines.extend([
        "", "## Mandatory independent acceptance (not checked by this runner)", "",
        "- [ ] Rerun `supabase/tests/6c3ee_e5d4_final_security_audit.sql` in DEVELOPMENT and review policies",
        "- [ ] Run `supabase/tests/6c3ee_e5e_final_snapshot.sql` in DEVELOPMENT; resolve any failures",
        "- [ ] Confirm E5-C3 live recovery, E5-D2 races, E5-D3 billing/concurrency, and E5-D4B JWT/security results",
        "- [ ] Complete manual browser smoke test: POD dialog, upload, preview, download, verify/reject, agency switching, signout",
        "- [ ] Confirm carrier, broker, fleet, assignment, load workflow and invoice/PDF are unaffected",
        "- [ ] Inspect Git status, migrations, and ensure no signing keys or credentials are committed",
        "- [ ] Have a reviewer approve the evidence; only then mark the POD milestone complete", "",
        "> **Not a production deployment approval.** This report never runs destructive live tests or records JWTs, passwords, or signing keys.", "",
    ])
    (base.with_suffix(".md")).write_text("\n".join(lines), encoding="utf-8")
    print(f"\nReport: {base.with_suffix('.md')}")
    print(f"JSON:   {base.with_suffix('.json')}")
    if args.preflight:
        return 0 if not missing else 2
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
