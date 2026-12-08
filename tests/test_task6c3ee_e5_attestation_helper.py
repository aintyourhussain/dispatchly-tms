
"""Dispatchly E5-B1 — Attestation helper tests."""

import base64
import os
import sys

from pathlib import Path
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]

sys.path.insert(0, str(ROOT))

from pod_attestation import (
    SECRET_ENV,
    sign_pod_upload,
)


AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
LOAD = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
DOCUMENT = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

FILE = (
    b"%PDF-1.4\n"
    b"1 0 obj\n<<>>\nendobj\n"
    b"%%EOF\n"
)

TEST_KEY = base64.b64encode(
    bytes(range(32))
).decode("ascii")


def sign(content=FILE, document=DOCUMENT):
    return sign_pod_upload(
        agency_id=AGENCY,
        load_id=LOAD,
        document_id=document,
        content=content,
        mime_type="application/pdf",
    )


with patch.dict(
    os.environ,
    {SECRET_ENV: TEST_KEY},
):

    first = sign()
    second = sign()

    assert first == second
    print("PASS: Identical inputs produce same signature")

    assert len(first["sha256"]) == 64
    assert len(first["signature"]) == 64

    print("PASS: Valid SHA-256 and HMAC output")

    changed_file = sign(
        content=FILE + b"additional content"
    )

    assert (
        changed_file["signature"]
        != first["signature"]
    )

    print("PASS: Changed file changes signature")

    changed_document = sign(
        document="dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    )

    assert (
        changed_document["signature"]
        != first["signature"]
    )

    print("PASS: Document identity is bound")


with patch.dict(
    os.environ,
    {SECRET_ENV: ""},
):

    try:
        sign()
    except RuntimeError:
        print("PASS: Missing key rejected")
    else:
        raise AssertionError(
            "Missing signing key accepted"
        )


print("ALL E5-B1 ATTESTATION HELPER TESTS PASSED")
