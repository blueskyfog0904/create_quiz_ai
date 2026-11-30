-- 20261228110000_market_download_reminder_cron 되돌리기: 다운로드 기한 알림의 자동 실행을 끈다.
-- 이미 보낸 알림과 주문에 적힌 '알린 기한'은 그대로 남는다. 끈 동안 기한이 가까워진 주문에는 알림이 가지 않는다
--   (다시 걸면 아직 기한이 남은 주문만 고른다 — 이미 지난 기한에는 보내지 않는다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $$
DECLARE
  v_job_id bigint;
BEGIN
  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'market-download-reminder-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;
END;
$$;
