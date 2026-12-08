
"""Dispatchly TMS E5-A — POD reference integrity tests."""

from pathlib import Path
import sys
from uuid import UUID

from fastapi import HTTPException

sys.path.insert(
    0,
    str(Path(__file__).resolve().parents[1])
)

from cloud_pod import (
    validated_pod_download_reference,
    validate_signature,
)


AGENCY = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
CARRIER = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
LOAD = UUID("cccccccc-cccc-4ccc-8ccc-cccccccccccc")
DOC = UUID("dddddddd-dddd-4ddd-8ddd-dddddddddddd")

VALID_PATH = (
    f"{AGENCY}/{CARRIER}/{LOAD}/{DOC}.pdf"
)

valid_document = {
    "id": str(DOC),
    "agency_id": AGENCY,
    "carrier_id": CARRIER,
    "load_id": str(LOAD),
    "bucket_id": "dispatchly-documents",
    "mime_type": "application/pdf",
    "object_path": VALID_PATH,
}


def must_reject(changes: dict):
    document = {**valid_document, **changes}

    try:
        validated_pod_download_reference(
            document, AGENCY, LOAD, DOC
        )
    except HTTPException as error:
        assert error.status_code == 503
        return

    raise AssertionError(
        f"Invalid POD reference accepted: {changes}"
    )


path, mime = validated_pod_download_reference(
    valid_document, AGENCY, LOAD, DOC
)

assert path == VALID_PATH
assert mime == "application/pdf"

print("PASS: Valid POD storage reference")

must_reject({
    "agency_id": CARRIER
})
print("PASS: Wrong agency rejected")

must_reject({
    "carrier_id": AGENCY
})
print("PASS: Carrier mismatch rejected")

must_reject({
    "load_id": str(DOC)
})
print("PASS: Wrong load rejected")

must_reject({
    "id": AGENCY
})
print("PASS: Document mismatch rejected")

must_reject({
    "bucket_id": "other-bucket"
})
print("PASS: Wrong bucket rejected")

must_reject({
    "object_path":
        f"{AGENCY}/{CARRIER}/{LOAD}/{DOC}.png"
})
print("PASS: Wrong extension rejected")

must_reject({
    "mime_type": "text/html"
})
print("PASS: Unsupported MIME rejected")

valid_pdf = (
    b"%PDF-1.4\n"
    b"1 0 obj\n<<>>\nendobj\n"
    b"%%EOF\n"
)

validate_signature(valid_pdf, "application/pdf")
print("PASS: Valid test PDF signature")

try:
    validate_signature(
        b"Not a PDF document",
        "application/pdf"
    )
except HTTPException as error:
    assert error.status_code == 422
    print("PASS: Invalid PDF signature rejected")
else:
    raise AssertionError("Invalid PDF accepted")

print("ALL E5-A DOWNLOAD INTEGRITY TESTS PASSED")
