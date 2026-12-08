
-- DISPATCHLY TMS — E5-B3A
-- Allow authenticated read-back of a reserved POD.
-- The uploader must own the active reservation.
-- No UPDATE or DELETE privileges are added.
-- Development only.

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

    IF to_regprocedure(
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)'
    ) IS NULL THEN
        RAISE EXCEPTION
            'E5-B2 attestation verifier missing';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'storage'
          AND tablename = 'objects'
          AND policyname =
              'dispatchly_pod_reserved_validation_read'
    ) THEN
        RAISE EXCEPTION
            'E5-B3A policy already exists';
    END IF;
END;
$$;

CREATE POLICY dispatchly_pod_reserved_validation_read
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'dispatchly-documents'

    AND EXISTS (
        SELECT 1
        FROM public.documents d
        WHERE d.bucket_id = storage.objects.bucket_id
          AND d.object_path = storage.objects.name
          AND d.kind = 'pod'
          AND d.pod_state = 'reserved'
          AND d.uploaded_by = auth.uid()
          AND d.reservation_expires_at >
              pg_catalog.now()

          AND COALESCE(
              dispatchly_private.has_role(
                  d.agency_id,
                  ARRAY[
                      'owner',
                      'manager',
                      'dispatcher'
                  ]::text[]
              ),
              false
          )

          AND COALESCE(
              dispatchly_private.can_access_carrier(
                  d.agency_id,
                  d.carrier_id
              ),
              false
          )
    )
);

COMMIT;
