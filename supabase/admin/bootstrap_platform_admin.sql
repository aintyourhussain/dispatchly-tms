-- DEV ONLY. Execute from the privileged Supabase SQL Editor, not a browser RPC.
-- Set the target below to your dedicated administrator's Auth user ID, then
-- execute this entire file in the SQL Editor of the project the app uses.
-- Do not use a shared account. Never give the SQL Editor or project secret keys to customers.
BEGIN;
DO $$
DECLARE target uuid := NULL; -- Replace NULL with the dedicated administrator's quoted Auth UUID.
BEGIN
 IF target IS NULL THEN
  RAISE EXCEPTION 'Specify the dedicated platform administrator Auth UUID';
 END IF;
 IF to_regclass('dispatchly_private.platform_admins') IS NULL
    OR to_regprocedure('public.dispatchly_platform_context()') IS NULL THEN
  RAISE EXCEPTION 'Platform administration migration is missing in this Supabase project'
   USING HINT = 'Apply the pending migrations in order before running this bootstrap.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id=target) THEN
  RAISE EXCEPTION 'Target Auth user was not found in this Supabase project'
   USING HINT = 'Check Authentication > Users and confirm this is the project used by the running app.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id=target AND email_confirmed_at IS NOT NULL AND nullif(btrim(email), '') IS NOT NULL) THEN
  RAISE EXCEPTION 'Target Auth user needs a confirmed email address'
   USING HINT = 'Complete email confirmation for this user, then rerun the bootstrap.';
 END IF;
 INSERT INTO dispatchly_private.platform_admins(user_id,enabled) VALUES(target,true)
 ON CONFLICT(user_id) DO UPDATE SET enabled=true;
 RAISE NOTICE 'Platform administrator allowlisted';
END $$;
COMMIT;
-- Revoke a platform administrator, if needed, via a privileged SQL Editor:
-- UPDATE dispatchly_private.platform_admins SET enabled=false WHERE user_id='REPLACE_WITH_UUID';
