-- Read-only structural deployment gate; no fixture data required.
-- Run as database administrator, not through browser/PostgREST.
BEGIN TRANSACTION READ ONLY;
DO $gate$
DECLARE sig text; n bigint; ok boolean;
BEGIN
    FOREACH sig IN ARRAY ARRAY[
        'public.dispatchly_complete_pod_upload_attested(uuid,uuid,uuid,text,text,bigint,text)',
        'public.dispatchly_recover_pod_reservation(uuid,uuid,uuid)',
        'public.dispatchly_create_draft_invoice(uuid,uuid,date,date)',
        'public.dispatchly_preview_draft_invoice(uuid,uuid,date,date)',
        'public.dispatchly_issue_invoice(uuid,uuid)',
        'public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date)',
        'public.dispatchly_create_agency(text)',
        'public.dispatchly_accept_team_invite(text)',
        'public.dispatchly_billing_report(uuid,date,date)',
        'public.dispatchly_agency_dashboard(uuid)',
        'public.dispatchly_delete_unused_carrier(uuid,uuid)',
        'public.dispatchly_platform_context()',
        'public.dispatchly_platform_search_agencies(text,text,uuid)',
        'public.dispatchly_platform_history(uuid)',
        'public.dispatchly_carrier_app_workspaces()',
        'public.dispatchly_carrier_app_workspace(uuid,uuid)',
        'public.dispatchly_carrier_app_access_list(uuid,uuid)',
        'public.dispatchly_carrier_app_access_grant(uuid,uuid,text)',
        'public.dispatchly_carrier_app_access_revoke(uuid,uuid,uuid)',
        'public.dispatchly_carrier_app_dashboard(uuid,uuid)',
        'public.dispatchly_carrier_app_list(uuid,uuid,text,integer,integer,text,uuid,uuid)',
        'public.dispatchly_carrier_app_load(uuid,uuid,uuid)',
        'public.dispatchly_carrier_app_invoice(uuid,uuid,uuid)',
        'public.dispatchly_carrier_app_payments(uuid,uuid,uuid,integer,integer)',
        'public.dispatchly_carrier_app_activity(uuid,uuid,uuid,integer,integer)',
        'public.dispatchly_carrier_app_reserve_pod(uuid,uuid,uuid,text,text,bigint,uuid,text)',
        'public.dispatchly_carrier_app_complete_pod(uuid,uuid,uuid,uuid,text,text,bigint,text)',
        'public.dispatchly_carrier_app_recover_pod(uuid,uuid,uuid,uuid,text)',
        'public.dispatchly_carrier_app_list_pods(uuid,uuid,uuid)',
        'public.dispatchly_carrier_app_pod_download_ref(uuid,uuid,uuid,uuid)'
    ] LOOP
        IF to_regprocedure(sig) IS NULL THEN
            RAISE EXCEPTION 'DEPLOY STOP: missing %', sig;
        END IF;
        IF NOT has_function_privilege('authenticated',sig,'EXECUTE')
           OR has_function_privilege('anon',sig,'EXECUTE') THEN
            RAISE EXCEPTION 'DEPLOY STOP: incorrect RPC permissions for %', sig;
        END IF;
    END LOOP;
    IF position('raw_user_meta_data' IN pg_get_functiondef('public.dispatchly_platform_history(uuid)'::regprocedure))=0 THEN
        RAISE EXCEPTION 'DEPLOY STOP: platform application details migration missing';
    END IF;
    IF has_table_privilege('authenticated','dispatchly_private.carrier_app_accounts','SELECT,INSERT,UPDATE,DELETE')
       OR has_table_privilege('authenticated','dispatchly_private.carrier_app_access_events','SELECT,INSERT,UPDATE,DELETE')
       OR to_regprocedure('storage.allow_only_operation(text)') IS NULL THEN
        RAISE EXCEPTION 'DEPLOY STOP: Carrier App private access tables or Storage operation checks are misconfigured';
    END IF;
    IF has_function_privilege('authenticated','public.dispatchly_complete_pod_upload(uuid,uuid,uuid)','EXECUTE')
       OR has_function_privilege('anon','public.dispatchly_complete_pod_upload(uuid,uuid,uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'DEPLOY STOP: legacy POD completion exposed';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id='dispatchly-documents' AND public=false) THEN
        RAISE EXCEPTION 'DEPLOY STOP: private POD bucket missing';
    END IF;
    IF has_any_column_privilege('authenticated','vault.decrypted_secrets','SELECT')
       OR has_any_column_privilege('anon','vault.decrypted_secrets','SELECT') THEN
        RAISE EXCEPTION 'DEPLOY STOP: Vault access exposed';
    END IF;
    BEGIN
        SELECT count(*),coalesce(bool_and(coalesce(octet_length(decode(decrypted_secret,'base64'))>=32,false)),false)
        INTO n,ok FROM vault.decrypted_secrets WHERE name='dispatchly_pod_attestation_v1';
    EXCEPTION WHEN OTHERS THEN
        RAISE EXCEPTION 'DEPLOY STOP: invalid Vault configuration';
    END;
    IF n<>1 OR NOT ok THEN RAISE EXCEPTION 'DEPLOY STOP: configure POD Vault key'; END IF;
    IF position('validation_sha256' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0
       OR position('attestation_version' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0
       OR position('server_validated_at' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0
       OR position('storage.objects' IN pg_get_functiondef('dispatchly_private.load_has_verified_pod(uuid,uuid,uuid)'::regprocedure))=0 THEN
        RAISE EXCEPTION 'DEPLOY STOP: trusted POD helper missing checks';
    END IF;
    SELECT count(*) INTO n FROM pg_trigger WHERE NOT tgisinternal AND tgenabled IN ('O','A') AND (
      (tgrelid='public.documents'::regclass AND tgname='documents_6c3ee_trusted_pod_guard') OR
      (tgrelid='public.loads'::regclass AND tgname='loads_6c3ee_attested_pod_guard') OR
      (tgrelid='public.invoice_lines'::regclass AND tgname IN ('invoice_lines_6c3ee_require_pod','b56_guard_issued_lines')) OR
      (tgrelid='public.invoices'::regclass AND tgname IN ('invoices_6c3ee_guard_pod_issuance','b56_guard_issued_header')));
    IF n<>6 THEN RAISE EXCEPTION 'DEPLOY STOP: missing or disabled financial/POD triggers'; END IF;
    FOREACH sig IN ARRAY ARRAY['dispatchly_private.is_member(uuid)','dispatchly_private.has_role(uuid,text[])','dispatchly_private.can_access_carrier(uuid,uuid)'] LOOP
        IF coalesce(position('platform_entitled' IN pg_get_functiondef(to_regprocedure(sig))),0)=0 THEN
            RAISE EXCEPTION 'DEPLOY STOP: platform entitlement missing from %',sig;
        END IF;
    END LOOP;
    RAISE NOTICE 'PASS: deployment structural checks; real JWT, uploads and database behavioral acceptance still required';
END;
$gate$;
SELECT 'PASS: required release database objects and security checks' AS structural_status;
ROLLBACK;
