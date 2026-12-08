
-- DISPATCHLY TMS — E5-B1
-- Prepare trusted POD validation metadata.
-- Development only.
--
-- This migration deliberately does NOT change
-- existing RPCs or Storage policies.

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM storage.buckets
        WHERE id = 'dispatchly-documents'
          AND public = false
    ) THEN
        RAISE EXCEPTION
            'Private POD bucket missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'documents'
          AND column_name = 'pod_state'
    ) THEN
        RAISE EXCEPTION
            'E2A POD metadata migration missing';
    END IF;
END;
$$;


-- Add nullable validation metadata.
-- Existing documents remain unchanged.

ALTER TABLE public.documents
    ADD COLUMN IF NOT EXISTS
        validation_sha256 text,
    ADD COLUMN IF NOT EXISTS
        server_validated_at timestamptz,
    ADD COLUMN IF NOT EXISTS
        attestation_version integer;


-- Validate metadata consistency.
-- Do NOT require these fields on historical PODs
-- until the trusted-validation cutover.

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conrelid = 'public.documents'::regclass
          AND conname =
            'documents_6c3ee_attestation_metadata_check'
    ) THEN

        ALTER TABLE public.documents
        ADD CONSTRAINT
            documents_6c3ee_attestation_metadata_check
        CHECK (
            (
                validation_sha256 IS NULL
                AND server_validated_at IS NULL
                AND attestation_version IS NULL
            )
            OR (
                validation_sha256 ~
                    '^[0-9a-f]{64}$'
                AND server_validated_at IS NOT NULL
                AND attestation_version = 1
            )
        );

    END IF;
END;
$$;

COMMIT;
