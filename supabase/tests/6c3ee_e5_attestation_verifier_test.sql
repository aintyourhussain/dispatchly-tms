
-- ===========================================
-- E5-B2 ATTESTATION VERIFIER TEST
-- READ ONLY — DEVELOPMENT
-- ===========================================

DO $$
DECLARE
    v_expected text :=
        'a9274c66284786477da0277fb723042'
        || 'af1d6d08636bed6346ff8ca7bb0ffa786';

    v_key bytea;
    v_message text;
    v_signature text;
    v_denied boolean := false;
BEGIN

    -- 1. Verify new RPC exists
    IF to_regprocedure(
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)'
    ) IS NULL THEN
        RAISE EXCEPTION
            'FAIL: Attested completion RPC missing';
    END IF;

    RAISE NOTICE 'PASS: Attested RPC installed';

    -- 2. Authenticated execution permitted
    IF NOT has_function_privilege(
        'authenticated',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Authenticated RPC grant missing';
    END IF;

    RAISE NOTICE 'PASS: Authenticated RPC grant';

    -- 3. Anonymous execution forbidden
    IF has_function_privilege(
        'anon',
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Anonymous RPC access permitted';
    END IF;

    RAISE NOTICE 'PASS: Anonymous RPC denied';

    -- 4. Vault signing key exists
    -- Only check its presence, never return it.
    IF NOT EXISTS (
        SELECT 1
        FROM vault.decrypted_secrets
        WHERE name = 'dispatchly_pod_attestation_v1'
          AND decrypted_secret IS NOT NULL
    ) THEN
        RAISE EXCEPTION
            'FAIL: POD signing secret missing';
    END IF;

    RAISE NOTICE 'PASS: Vault signing secret exists';

    -- 5. Python/PostgreSQL HMAC compatibility.
    -- Uses PUBLIC TEST VALUES, not the Vault key.
    v_key := pg_catalog.decode(
        '000102030405060708090a0b0c0d0e0f'
        || '101112131415161718191a1b1c1d1e1f',
        'hex'
    );

    v_message :=
        'dispatchly-pod-v1' || E'\n'
        || 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        || E'\n'
        || 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        || E'\n'
        || 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
        || E'\n'
        || 'a580a4a92ef8d5c28ba07d43410bd8b'
        || 'dd0ea470461593dc7e5fbb354174098b9'
        || E'\n'
        || '35'
        || E'\n'
        || 'application/pdf';

    v_signature := pg_catalog.encode(
        extensions.hmac(
            pg_catalog.convert_to(
                v_message, 'UTF8'
            ),
            v_key,
            'sha256'
        ),
        'hex'
    );

    IF v_signature <> v_expected THEN
        RAISE EXCEPTION
            'FAIL: Python/Postgres HMAC mismatch';
    END IF;

    RAISE NOTICE
        'PASS: Python/Postgres signatures match';

    -- 6. A call without a user JWT must fail.
    BEGIN
        PERFORM public.dispatchly_complete_pod_upload_attested(
            pg_catalog.gen_random_uuid(),
            pg_catalog.gen_random_uuid(),
            pg_catalog.gen_random_uuid(),
            repeat('a', 64),
            repeat('b', 64),
            35,
            'application/pdf'
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION
            'FAIL: Unauthenticated completion accepted';
    END IF;

    RAISE NOTICE
        'PASS: Unauthenticated completion denied';

    -- 7. Vault read access must stay private.
    IF has_table_privilege(
        'authenticated',
        'vault.decrypted_secrets',
        'SELECT'
    )
    OR has_table_privilege(
        'anon',
        'vault.decrypted_secrets',
        'SELECT'
    ) THEN
        RAISE EXCEPTION
            'FAIL: Vault view exposed';
    END IF;

    RAISE NOTICE
        'PASS: Vault decrypted view restricted';

    RAISE NOTICE
        'ALL E5-B2 VERIFIER CHECKS PASSED';

END;
$$;
