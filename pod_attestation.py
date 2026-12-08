
"""
Dispatchly TMS — E5-B1
Server-side POD upload attestation helper.

This module contains no Supabase credentials.
The signing secret must only exist server-side.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import os

from uuid import UUID


SECRET_ENV = "DISPATCHLY_POD_ATTESTATION_KEY_B64"

SUPPORTED_MIME = {
    "application/pdf",
    "image/jpeg",
    "image/png",
}

MAX_BYTES = 6 * 1024 * 1024


def canonical_uuid(value: str) -> str:
    return str(UUID(str(value)))


def signing_key() -> bytes:
    encoded = os.getenv(SECRET_ENV, "").strip()

    if not encoded:
        raise RuntimeError(
            "POD attestation signing key not configured"
        )

    try:
        key = base64.b64decode(
            encoded,
            validate=True,
        )
    except (ValueError, binascii.Error):
        raise RuntimeError(
            "Invalid POD attestation key encoding"
        ) from None

    if len(key) < 32:
        raise RuntimeError(
            "POD signing key must contain "
            "at least 32 random bytes"
        )

    return key


def sign_pod_upload(
    *,
    agency_id: str,
    load_id: str,
    document_id: str,
    content: bytes,
    mime_type: str,
) -> dict:
    """
    Generate an HMAC attestation for server-validated
    file bytes and an exact document reservation.

    This function must only be called after
    file-content validation succeeds.
    """

    if mime_type not in SUPPORTED_MIME:
        raise ValueError("Unsupported MIME type")

    if not isinstance(content, bytes):
        raise TypeError("File content must be bytes")

    size = len(content)

    if not 1 <= size <= MAX_BYTES:
        raise ValueError("Invalid file size")

    agency = canonical_uuid(agency_id)
    load = canonical_uuid(load_id)
    document = canonical_uuid(document_id)

    digest = hashlib.sha256(content).hexdigest()

    message = "\n".join(
        [
            "dispatchly-pod-v1",
            agency,
            load,
            document,
            digest,
            str(size),
            mime_type,
        ]
    ).encode("utf-8")

    signature = hmac.new(
        signing_key(),
        message,
        hashlib.sha256,
    ).hexdigest()

    return {
        "sha256": digest,
        "signature": signature,
        "size_bytes": size,
        "mime_type": mime_type,
        "attestation_version": 1,
    }
