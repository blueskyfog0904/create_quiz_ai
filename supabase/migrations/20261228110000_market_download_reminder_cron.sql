-- 28번 묶음(기한 하루 전 알림): 다운로드 기한 알림을 날마다 자동으로 보낸다(계획 docs/plan-bundle28-download-period.md 11절·12-4).
-- 호출 대상: POST /api/cron/market/download-reminders (body: {"limit": 한 번에 고르는 주문 수})
--   route 가 DB 함수 market_download_reminder_candidates 로 알릴 주문을 고르고, 주문을 잡은 뒤 회원 알림(sendMemberNotification)을 넣는다.
--   설정 행(market_download_reminder)이나 알림 글(member_notification_texts 의 두 종류)이 없으면 아무것도 보내지 않는다 — 시행 스크립트 전에 걸어 두어도 된다.
-- 실행 시각(데이터): 매일 03:07·09:07·15:07·21:07 UTC = 한국 시간 12:07·18:07·00:07·06:07(하루 네 번).
--   알림은 한국 시간 00:07 실행이 보낸다 — 날짜가 바뀐 직후에 돌아 그날 하루와 마지막 날 하루 동안 알림이 보인다(사이트 알림은 회원이 들어와야 보인다).
--   나머지 세 번은 그 실행이 실패했을 때 다시 해 보는 것이다(실패를 알리는 경보가 없다 — 구현 검증 1회차 의견). 같은 기한에는 한 번만 보내므로 더 돌아도 겹치지 않는다.
--   작업 이름의 daily 는 그대로 두었다(시행 스크립트·down·시험이 이 이름을 본다).
--   시각·한 번에 고르는 수를 바꾸려면 이 작업을 같은 이름으로 다시 건다(코드를 고치지 않는다).
-- 주소와 인증값은 결제 대사·문제마켓 정리 cron 과 같은 vault 항목(payment_reconcile_origin, payment_reconcile_cron_secret = 서버의 CRON_SECRET)을 쓴다.
-- 순서: 20261228101000(알림 틀) 적용 → route 가 들어 있는 28번 코드 배포 → 이 파일 → 시행 스크립트(이 작업이 걸려 있지 않으면 시행 스크립트가 멈춘다).
-- 되돌리기: supabase/rollback/20261228110000_market_download_reminder_cron_down.sql (배포를 28번 이전으로 되돌릴 때는 이것을 먼저 실행)
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $market_download_reminder_cron$
DECLARE
  v_job_id bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_origin')
     OR NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_cron_secret') THEN
    RAISE EXCEPTION 'MARKET_DOWNLOAD_REMINDER_CRON: vault secrets are missing';
  END IF;
  -- route 가 부르는 DB 함수가 먼저 있어야 한다
  IF to_regprocedure('public.market_download_reminder_candidates(text[],integer,uuid[])') IS NULL
     OR to_regprocedure('public.claim_market_download_reminders(uuid[],text,timestamp with time zone)') IS NULL
     OR to_regprocedure('public.release_market_download_reminders(uuid[],timestamp with time zone)') IS NULL THEN
    RAISE EXCEPTION 'MARKET_DOWNLOAD_REMINDER_CRON: apply 20261228101000_market_download_reminder.sql first';
  END IF;

  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'market-download-reminder-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;

  PERFORM cron.schedule(
    'market-download-reminder-daily',
    '7 3,9,15,21 * * *',
    $cron$
      SELECT net.http_post(
        url := (
          SELECT TRIM(decrypted_secret)
            FROM vault.decrypted_secrets
           WHERE name = 'payment_reconcile_origin'
        ) || '/api/cron/market/download-reminders',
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
END;
$market_download_reminder_cron$;
