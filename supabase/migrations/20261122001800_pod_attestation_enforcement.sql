-- Dispatchly TMS — Task 6C.3E-E5-B3B
-- Trusted POD security cutover; DEV ONLY.
-- Installation no longer depends on a sample upload; live acceptance is required before deployment.
-- Use this revised file only where migration 20261122001800 has NOT committed.
-- Transactional, preserves existing documents and SQLite.
BEGIN;
SET LOCAL lock_timeout = '10s';
SET LOCAL statement_timeout = '90s';
-- Quiesce business writes while the preflight and guard installation run.
LOCK TABLE public.loads, public.documents, public.invoices, public.invoice_lines IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    old_owner oid;
    new_owner oid;
    signing_config_count bigint;
    signing_config_valid boolean;
BEGIN
    IF to_regprocedure('public.dispatchly_complete_pod_upload(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)') IS NULL
       OR to_regprocedure('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('dispatchly_private.guard_pod_invoice_line()') IS NULL
       OR to_regprocedure('dispatchly_private.guard_invoice_pod_issuance()') IS NULL
    THEN
        RAISE EXCEPTION 'STOP: E2B / E5-B2 functions are missing';
    END IF;

    SELECT proowner INTO old_owner FROM pg_proc
    WHERE oid = 'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)'::regprocedure;
    SELECT proowner INTO new_owner FROM pg_proc
    WHERE oid = 'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)'::regprocedure;
    IF old_owner IS DISTINCT FROM new_owner THEN
        RAISE EXCEPTION 'STOP: Legacy and attested RPC owners differ; check nested EXECUTE before cutover';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_proc
        WHERE oid = 'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)'::regprocedure
          AND prosecdef = true
    ) THEN
        RAISE EXCEPTION 'STOP: Attested RPC must be SECURITY DEFINER';
    END IF;

    -- Both pre-existing billing triggers must call the helper that we
    -- replace below; otherwise this cutover would not protect invoicing.
    IF position('load_has_verified_pod' IN pg_get_functiondef(
        'dispatchly_private.guard_pod_invoice_line()'::regprocedure
    )) = 0 OR position('load_has_verified_pod' IN pg_get_functiondef(
        'dispatchly_private.guard_invoice_pod_issuance()'::regprocedure
    )) = 0 THEN
        RAISE EXCEPTION 'STOP: Existing billing functions do not use POD eligibility helper';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'dispatchly-documents' AND public = false
    ) THEN
        RAISE EXCEPTION 'STOP: Private document bucket missing';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'storage' AND tablename = 'objects'
          AND policyname = 'dispatchly_pod_reserved_validation_read'
    ) THEN
        RAISE EXCEPTION 'STOP: E5-B3A Storage read-back policy missing';
    END IF;

    -- A clean database must be able to install security BEFORE any login or
    -- upload. Validate configuration here; prove a real upload separately.
    -- No fixture records are inserted and no historical POD is upgraded.
    IF to_regclass('vault.decrypted_secrets') IS NULL
       OR to_regprocedure('extensions.hmac(bytea,bytea,text)') IS NULL THEN
        RAISE EXCEPTION 'STOP: Vault or HMAC verifier prerequisite missing';
    END IF;
    IF has_any_column_privilege('anon','vault.decrypted_secrets','SELECT')
       OR has_any_column_privilege('authenticated','vault.decrypted_secrets','SELECT') THEN
        RAISE EXCEPTION 'STOP: Vault secret read permissions are unsafe';
    END IF;
    IF NOT has_function_privilege('authenticated',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)', 'EXECUTE')
       OR has_function_privilege('anon',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'STOP: Attested completion RPC grants are unsafe';
    END IF;
    -- Do not return the secret or its digest. Match the verifier's Base64
    -- decoding rules, and reject ambiguous duplicate Vault names.
    BEGIN
        SELECT count(*), coalesce(bool_and(
            coalesce(pg_catalog.octet_length(pg_catalog.decode(v.decrypted_secret, 'base64')) >= 32, false)
        ), false)
        INTO signing_config_count, signing_config_valid
        FROM vault.decrypted_secrets v
        WHERE v.name = 'dispatchly_pod_attestation_v1';
    EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION 'STOP: POD Vault signing configuration could not be validated';
    END;
    IF signing_config_count <> 1 OR NOT signing_config_valid THEN
        RAISE EXCEPTION 'STOP: Configure exactly one valid POD Vault signing key before installation';
    END IF;
    RAISE NOTICE 'PASS: POD signing configuration exists; real upload remains a deployment acceptance test';

    -- Never silently change eligibility for already-issued or paid invoices.
    IF EXISTS (
        SELECT 1
        FROM public.invoices i
        JOIN public.invoice_lines il
          ON il.invoice_id = i.id
         AND il.agency_id = i.agency_id
         AND il.carrier_id = i.carrier_id
        JOIN public.loads l
          ON l.id = il.load_id
         AND l.agency_id = il.agency_id
         AND l.carrier_id = il.carrier_id
        WHERE i.status IN ('issued', 'paid')
          AND il.load_id IS NOT NULL
          AND il.voided_at IS NULL
          AND NOT EXISTS (
              SELECT 1
              FROM public.documents d
              JOIN storage.objects o
                ON o.bucket_id = d.bucket_id AND o.name = d.object_path
              WHERE d.agency_id = l.agency_id
                AND d.carrier_id = l.carrier_id
                AND d.load_id = l.id
                AND d.kind = 'pod'
                AND d.pod_state = 'verified'
                AND d.verified_at IS NOT NULL
                AND d.upload_confirmed_at IS NOT NULL
                AND d.reviewed_by IS NOT NULL
                AND d.reviewed_at IS NOT NULL
                AND d.validation_sha256 ~ '^[0-9a-f]{64}$'
                AND d.server_validated_at IS NOT NULL
                AND d.attestation_version = 1
          )
    ) THEN
        RAISE EXCEPTION 'STOP: Existing issued/paid invoice refers to legacy untrusted POD; review separately';
    END IF;
END;
$$;

-- A POD counts for billing only when delivered, verified,
-- backed by a present Storage object, and server-attested.
CREATE OR REPLACE FUNCTION dispatchly_private.load_has_verified_pod(
    p_agency_id uuid,
    p_carrier_id uuid,
    p_load_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.loads l
        JOIN public.documents d
          ON d.agency_id = l.agency_id
         AND d.carrier_id = l.carrier_id
         AND d.load_id = l.id
        JOIN storage.objects o
          ON o.bucket_id = d.bucket_id
         AND o.name = d.object_path
        WHERE l.id = p_load_id
          AND l.agency_id = p_agency_id
          AND l.carrier_id = p_carrier_id
          AND l.status = 'delivered'
          AND l.pod_status = 'verified'
          AND d.kind = 'pod'
          AND d.pod_state = 'verified'
          AND d.verified_at IS NOT NULL
          AND d.upload_confirmed_at IS NOT NULL
          AND d.reviewed_by IS NOT NULL
          AND d.reviewed_at IS NOT NULL
          AND d.validation_sha256 ~ '^[0-9a-f]{64}$'
          AND d.server_validated_at IS NOT NULL
          AND d.attestation_version = 1
    );
$$;

-- Block legacy uploaded PODs from being approved.
-- Preserve already-verified historical documents unchanged.
-- Protect trusted file identity and digest against later DB edits.
CREATE OR REPLACE FUNCTION dispatchly_private.enforce_attested_pod_document()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND OLD.kind = 'pod' THEN
        IF OLD.pod_state = 'verified'
           AND NEW.pod_state IS DISTINCT FROM 'verified' THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'Verified POD cannot be reversed';
        END IF;

        IF OLD.validation_sha256 IS NOT NULL
           AND ROW(
               NEW.id, NEW.agency_id, NEW.carrier_id, NEW.load_id,
               NEW.bucket_id, NEW.object_path, NEW.mime_type,
               NEW.uploaded_by, NEW.expected_size_bytes,
               NEW.validation_sha256, NEW.server_validated_at,
               NEW.attestation_version
           ) IS DISTINCT FROM ROW(
               OLD.id, OLD.agency_id, OLD.carrier_id, OLD.load_id,
               OLD.bucket_id, OLD.object_path, OLD.mime_type,
               OLD.uploaded_by, OLD.expected_size_bytes,
               OLD.validation_sha256, OLD.server_validated_at,
               OLD.attestation_version
           ) THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'Attested POD identity and digest are immutable';
        END IF;
    END IF;

    IF NEW.kind = 'pod' AND NEW.pod_state = 'verified' THEN
        IF NEW.upload_confirmed_at IS NULL
           OR NEW.validation_sha256 IS NULL
           OR NEW.validation_sha256 !~ '^[0-9a-f]{64}$'
           OR NEW.server_validated_at IS NULL
           OR NEW.attestation_version IS DISTINCT FROM 1
           OR NEW.verified_at IS NULL
           OR NEW.reviewed_by IS NULL
           OR NEW.reviewed_at IS NULL
        THEN
            RAISE EXCEPTION USING ERRCODE = 'P0001',
                MESSAGE = 'Trusted attested POD required before verification';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS documents_6c3ee_trusted_pod_guard ON public.documents;
CREATE TRIGGER documents_6c3ee_trusted_pod_guard
BEFORE INSERT OR UPDATE OF
    pod_state, verified_at, validation_sha256, server_validated_at,
    attestation_version, id, agency_id, carrier_id, load_id,
    bucket_id, object_path, mime_type, uploaded_by, expected_size_bytes
ON public.documents
FOR EACH ROW
EXECUTE FUNCTION dispatchly_private.enforce_attested_pod_document();

-- Prevent a load from being marked POD-verified unless
-- the document was truly verified and attested first.
CREATE OR REPLACE FUNCTION dispatchly_private.enforce_attested_load_pod_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- BEFORE UPDATE sees OLD stored load.pod_status. Do not call
    -- load_has_verified_pod() here: that function deliberately requires
    -- the final stored status = verified, which is not yet written.
    IF NEW.pod_status = 'verified'
       AND OLD.pod_status IS DISTINCT FROM 'verified'
       AND (
           NEW.status IS DISTINCT FROM 'delivered'
           OR NOT EXISTS (
               SELECT 1
               FROM public.documents d
               JOIN storage.objects o
                 ON o.bucket_id = d.bucket_id
                AND o.name = d.object_path
               WHERE d.agency_id = NEW.agency_id
                 AND d.carrier_id = NEW.carrier_id
                 AND d.load_id = NEW.id
                 AND d.kind = 'pod'
                 AND d.pod_state = 'verified'
                 AND d.verified_at IS NOT NULL
                 AND d.reviewed_by IS NOT NULL
                 AND d.reviewed_at IS NOT NULL
                 AND d.upload_confirmed_at IS NOT NULL
                 AND d.validation_sha256 ~ '^[0-9a-f]{64}$'
                 AND d.server_validated_at IS NOT NULL
                 AND d.attestation_version = 1
           )
       )
    THEN
        RAISE EXCEPTION USING ERRCODE = 'P0001',
            MESSAGE = 'Load POD cannot be verified without trusted document';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS loads_6c3ee_attested_pod_guard ON public.loads;
CREATE TRIGGER loads_6c3ee_attested_pod_guard
BEFORE UPDATE OF pod_status ON public.loads
FOR EACH ROW
EXECUTE FUNCTION dispatchly_private.enforce_attested_load_pod_status();

-- Only the attested RPC remains callable by normal user JWTs.
-- The attested SECURITY DEFINER RPC still invokes this legacy
-- helper internally under the function owner's permissions.
REVOKE ALL ON FUNCTION
    public.dispatchly_complete_pod_upload(uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION
    public.dispatchly_complete_pod_upload_attested(
        uuid,uuid,uuid,text,text,bigint,text
    )
TO authenticated;

REVOKE ALL ON FUNCTION
    dispatchly_private.enforce_attested_pod_document()
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION
    dispatchly_private.enforce_attested_load_pod_status()
FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION
    dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated;

-- Ensure the access-control cutover is effective before COMMIT.
DO $$
BEGIN
    IF has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) OR has_function_privilege(
        'anon',
        'public.dispatchly_complete_pod_upload(uuid,uuid,uuid)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'STOP: Legacy completion RPC remains executable';
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
COMMIT;
