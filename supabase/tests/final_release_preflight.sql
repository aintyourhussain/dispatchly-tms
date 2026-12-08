-- DEVELOPMENT: read-only installation checks, not behavioral acceptance.
BEGIN TRANSACTION READ ONLY;
SELECT to_regprocedure('public.dispatchly_issue_invoice(uuid,uuid)') IS NOT NULL AS b56_installed,
       to_regprocedure('public.dispatchly_record_invoice_payment(uuid,uuid,uuid,bigint,text,text,date)') IS NOT NULL AS b6_installed,
       to_regprocedure('public.dispatchly_create_agency(text)') IS NOT NULL AS final_admin_installed,
       to_regprocedure('public.dispatchly_delete_unused_carrier(uuid,uuid)') IS NOT NULL AS carrier_delete_installed,
       to_regprocedure('public.dispatchly_platform_context()') IS NOT NULL AS platform_installed;
SELECT signature, to_regprocedure(signature) IS NOT NULL AS installed,
       has_function_privilege('anon',to_regprocedure(signature),'EXECUTE') AS anon_execute,
       has_function_privilege('authenticated',to_regprocedure(signature),'EXECUTE') AS authenticated_execute
FROM unnest(ARRAY['public.dispatchly_create_agency(text)','public.dispatchly_create_team_invite(uuid,text,text)','public.dispatchly_accept_team_invite(text)','public.dispatchly_team_settings(uuid)','public.dispatchly_update_team_member(uuid,uuid,text,text)','public.dispatchly_set_dispatcher_carrier(uuid,uuid,uuid,boolean)','public.dispatchly_revoke_team_invite(uuid,uuid)','public.dispatchly_rename_agency(uuid,text)','public.dispatchly_billing_report(uuid,date,date)','public.dispatchly_delete_unused_carrier(uuid,uuid)','public.dispatchly_platform_context()','public.dispatchly_platform_list(uuid)','public.dispatchly_platform_history(uuid)','public.dispatchly_platform_change(uuid,integer,text,text,text,bigint,timestamptz)','public.dispatchly_platform_plans()','public.dispatchly_platform_save_plan(uuid,integer,text,bigint,boolean)','public.dispatchly_platform_record_receipt(uuid,text,bigint,date)']) AS f(signature);
SELECT role_name, table_name, privilege,
       has_table_privilege(role_name,'public.'||table_name,privilege) AS permitted
FROM unnest(ARRAY['anon','authenticated']) AS r(role_name)
CROSS JOIN unnest(ARRAY['agencies','agency_members','dispatcher_assignments','invoices','invoice_lines','carriers','agency_carriers']) AS t(table_name)
CROSS JOIN unnest(ARRAY['INSERT','UPDATE','DELETE','TRUNCATE']) AS p(privilege);
ROLLBACK;
