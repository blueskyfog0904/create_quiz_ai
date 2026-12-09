-- 로컬 검증용 cron·vault 흉내(운영 아님)
CREATE SCHEMA IF NOT EXISTS cron; CREATE SCHEMA IF NOT EXISTS vault; CREATE SCHEMA IF NOT EXISTS net;
CREATE TABLE cron.job (jobid bigserial PRIMARY KEY, jobname text UNIQUE, schedule text, command text);
CREATE FUNCTION cron.schedule(p_name text, p_schedule text, p_command text) RETURNS bigint LANGUAGE sql AS
  $$ INSERT INTO cron.job (jobname, schedule, command) VALUES (p_name, p_schedule, p_command) RETURNING jobid $$;
CREATE FUNCTION cron.unschedule(p_id bigint) RETURNS boolean LANGUAGE sql AS $$ DELETE FROM cron.job WHERE jobid = p_id RETURNING true $$;
CREATE TABLE vault.decrypted_secrets (name text, decrypted_secret text);
INSERT INTO vault.decrypted_secrets VALUES ('payment_reconcile_origin', 'https://example.test'), ('payment_reconcile_cron_secret', 'x');
