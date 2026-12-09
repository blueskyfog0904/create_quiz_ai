-- 32번 묶음 M5: 회원권 만료 알림(30·7일 전 — 설정 reminderDaysBefore)을 날마다 자동으로 보낸다(계획 docs/plan-bundle32-annual-pass.md 8판 9-4·13-1).
-- 호출 대상: POST /api/cron/market/pass-reminders (body: {"limit": 한 번에 고르는 알림 수})
--   route 가 DB 함수 claim_market_pass_reminders 로 보낼 알림을 잡고 사이트 알림(sendMemberNotification — marketPassExpiring)·메일(emailEnabled 일 때)을
--   보낸 뒤 mark_market_pass_reminder 로 결과를 적는다. 알림 글(member_notification_texts 의 marketPassExpiring)이 없으면 사이트 알림은 보내지 않는다.
-- 실행 시각(데이터): 매일 03:07·09:07·15:07·21:07 UTC = 한국 시간 12:07·18:07·00:07·06:07(28번 다운로드 기한 알림과 같은 일정).
--   주로 한국 시간 00:07 실행이 보내고 나머지는 실패를 다시 해 보는 것이다(30분 넘게 잡고 안 보낸 행은 다시 잡힌다). 같은 만료·같은 일수는 한 번만 보낸다.
--   시각·한 번에 고르는 수를 바꾸려면 이 작업을 같은 이름으로 다시 건다(코드를 고치지 않는다).
-- 주소와 인증값은 결제 대사·28번 알림 cron 과 같은 vault 항목(payment_reconcile_origin, payment_reconcile_cron_secret = 서버의 CRON_SECRET)을 쓴다.
-- 순서: M1~M4 적용 → route 가 들어 있는 32번 코드 2차 배포 → 이 파일(route 가 없을 때 걸면 하루 네 번 404 가 난다).
-- 되돌리기: supabase/rollback/20270102110000_market_pass_reminder_cron_down.sql(배포를 32번 이전으로 되돌릴 때는 이것을 먼저 실행).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $market_pass_reminder_cron$
DECLARE
  v_job_id bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_origin')
     OR NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_cron_secret') THEN
    RAISE EXCEPTION 'MARKET_PASS_REMINDER_CRON: vault secrets are missing';
  END IF;
  -- route 가 부르는 DB 함수가 먼저 있어야 한다(M2), DB 단계가 끝났어야 한다(M4)
  IF to_regprocedure('public.claim_market_pass_reminders(integer)') IS NULL
     OR to_regprocedure('public.mark_market_pass_reminder(uuid,text,boolean,text)') IS NULL THEN
    RAISE EXCEPTION 'MARKET_PASS_REMINDER_CRON: apply 20270102101000_market_pass_core.sql first';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conname = 'market_pass_reminders_user_id_fkey'
                  AND c.conrelid = 'public.market_pass_reminders'::regclass) THEN
    RAISE EXCEPTION 'MARKET_PASS_REMINDER_CRON: apply 20270102103000_market_pass_existing_ddl_2.sql first';
  END IF;

  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'market-pass-expiry-reminder';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;

  PERFORM cron.schedule(
    'market-pass-expiry-reminder',
    '7 3,9,15,21 * * *',
    $cron$
      SELECT net.http_post(
        url := (
          SELECT TRIM(decrypted_secret)
            FROM vault.decrypted_secrets
           WHERE name = 'payment_reconcile_origin'
        ) || '/api/cron/market/pass-reminders',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'Authorization', 'Bearer ' || (
            SELECT TRIM(decrypted_secret)
              FROM vault.decrypted_secrets
             WHERE name = 'payment_reconcile_cron_secret'
          )
        ),
        body := jsonb_build_object('limit', 200),
        timeout_milliseconds := 55000
      );
    $cron$
  );

  -- VERIFY: 작업이 하나, 일정·주소가 맞음
  IF (SELECT count(*) FROM cron.job j
       WHERE j.jobname = 'market-pass-expiry-reminder' AND j.schedule = '7 3,9,15,21 * * *'
         AND strpos(j.command, '/api/cron/market/pass-reminders') > 0) <> 1 THEN
    RAISE EXCEPTION 'MARKET_PASS_REMINDER_CRON: VERIFY failed';
  END IF;
END;
$market_pass_reminder_cron$;
