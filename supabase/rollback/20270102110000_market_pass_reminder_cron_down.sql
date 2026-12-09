-- 20270102110000_market_pass_reminder_cron 되돌리기: 회원권 만료 알림의 자동 실행을 끈다(계획 13-3 ③ 의 첫 단계 — M4 down 보다 먼저).
-- 이미 보낸 알림과 market_pass_reminders 행은 그대로 남는다. 끈 동안 만료가 가까워진 회원권에는 알림이 가지 않는다
--   (다시 걸면 아직 만료 전인 회원권만 고른다 — 이미 지난 일수의 알림은 큰 일수를 건너뛴 것으로 남긴다).
-- 바꾸기 전에 그 이름의 작업이 이 묶음이 건 것(주소 /api/cron/market/pass-reminders)인지 확인하고, 다르면 멈춘다. 작업이 없으면 아무것도 하지 않는다.
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DO $market_pass_reminder_cron_down$
DECLARE
  v_job_id bigint;
  v_command text;
BEGIN
  SELECT j.jobid, j.command INTO v_job_id, v_command FROM cron.job j WHERE j.jobname = 'market-pass-expiry-reminder';
  IF v_job_id IS NULL THEN
    RAISE NOTICE 'market-pass-expiry-reminder is not scheduled — nothing to do';
    RETURN;
  END IF;
  IF strpos(v_command, '/api/cron/market/pass-reminders') = 0 THEN
    RAISE EXCEPTION 'PRECHECK: market-pass-expiry-reminder is not the bundle 32 M5 job';
  END IF;
  PERFORM cron.unschedule(v_job_id);
  IF EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'market-pass-expiry-reminder') THEN
    RAISE EXCEPTION 'VERIFY: market-pass-expiry-reminder still scheduled';
  END IF;
END;
$market_pass_reminder_cron_down$;
