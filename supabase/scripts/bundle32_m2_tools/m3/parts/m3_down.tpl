-- 32번 묶음 M3 되돌리기: 자동 점검·재개 점검·탈퇴 판정을 바탕 정의로 되돌리고 새 함수 4개를 없앤다
--   (supabase/migrations/20270102102000_market_pass_payment_hooks.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): ① 판매 끔·헤더 링크 삭제 → ①' 알림 종류 값 제거 → ② 코드를 32번 전으로 → ③ M5 down → M4 down → M3 down(이 파일) → M2 down → M1 down.
-- 회원권 주문이 하나라도 있으면 멈춘다(PASS_DOWN_BLOCKED_HAS_ORDERS — 그 뒤에는 되돌리기 대신 판매 끄기 + 앞으로 고치기, 13-3).
-- 마지막 단계로 열린 회원권 점검 경보(PASS_HEALTH_CHECK_FAILED·PASS_HEALTH_CHECK_RETRYABLE·PASS_RECONCILE_FAILED)를 닫는다(되돌린 뒤 해소할 코드가 없으므로).
--   그 밖의 PASS_% 경보가 열려 있으면 주문 관련 경보라 조건 위반 — PASS_DOWN_BLOCKED_OPEN_ALERTS 로 멈춘다.
-- 바꾸기 전에 지금 정의가 이 묶음이 만든 지문인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음). 끝에 바탕 지문(e563…·edbb…·5515…)을 VERIFY 한다.
-- 실행 시각: 5분 정각(pg_cron */5 — 대사 payment-reconciliation-http-5m·점검 payment-reconciliation-health-5m)을 피한다.
--   이 파일이 점검 함수를 바꾸는 순간 점검이 겹치면 잠금을 기다리거나 회원권 점검 경보(PASS_HEALTH_CHECK_RETRYABLE)가 한 줄 생길 수 있다.
--   그 경보는 아래 3 에서 닫고 끝의 VERIFY 가 '열린 PASS_% 경보 0' 을 확인하지만, VERIFY 는 커밋 전에 돈다 — 이 파일보다 먼저 시작해
--   옛 점검 함수로 돌던 실행이 이 파일 커밋 뒤에 경보를 남기면 VERIFY 는 그것을 보지 못한다(되돌린 뒤의 점검 함수는 PASS_ 경보를 만들지 않는다).
--   그래서 적용(커밋) 뒤 확인 단계로 다음이 0 인지 본다:
--     SELECT count(*) FROM public.payment_reconciliation_alerts WHERE resolved_at IS NULL AND code LIKE 'PASS\_%';
--   0 이 아니면 그 줄은 PASS_HEALTH_CHECK_FAILED·PASS_HEALTH_CHECK_RETRYABLE·PASS_RECONCILE_FAILED 중 하나여야 한다 — 5분 정각을 피해
--   resolved_at 을 채워 닫고 다시 0 인지 확인한다(그 밖의 코드면 멈추고 원인을 본다).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인
DO $precheck_market_pass_payment_hooks_down$
DECLARE
  -- M3 가 만든 함수(재정의 3개 포함)의 지문
  v_fn text[][] := ARRAY[
{{FN_ROWS}}
  ];
  i integer;
BEGIN
  IF to_regclass('public.market_pass_orders') IS NOT NULL AND EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'market-pass-expiry-reminder') THEN
    RAISE EXCEPTION 'PRECHECK: run M5 down (20270102110000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conname = 'market_download_events_pass_grant_id_fkey') THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20270102103000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 32 M3 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
              WHERE a.resolved_at IS NULL AND a.code LIKE 'PASS\_%'
                AND a.code NOT IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE', 'PASS_RECONCILE_FAILED')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_OPEN_ALERTS';
  END IF;
END;
$precheck_market_pass_payment_hooks_down$;

-- 1. 재정의 세 함수를 바탕 원문으로(CREATE OR REPLACE — 성질·권한은 그대로)
{{ENFORCE_BASE}}
{{BLOCKERS_BASE}}
{{FACTS_BASE}}
-- 2. 새 함수
DROP FUNCTION public.list_market_pass_admin(jsonb);
DROP FUNCTION public.get_my_market_pass_payments();
DROP FUNCTION public.report_market_pass_lines(timestamptz, timestamptz);
DROP FUNCTION public.market_pass_health_snapshot();

-- 3. 열린 회원권 점검 경보 정리(되돌린 뒤 해소할 코드가 없음)
DO $close_market_pass_health_alerts$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.payment_reconciliation_alerts
     SET resolved_at = now(), details = details || '{"resolved_by": "bundle32_rollback"}'::jsonb
   WHERE resolved_at IS NULL AND code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE', 'PASS_RECONCILE_FAILED');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RAISE NOTICE 'closed market pass health alerts: %', v_count;
END;
$close_market_pass_health_alerts$;

-- 4. VERIFY
DO $verify_market_pass_payment_hooks_down$
BEGIN
  IF md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'
     OR md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7' THEN
    RAISE EXCEPTION 'VERIFY: redefined functions not restored';
  END IF;
  IF (SELECT string_agg(p.proname || ':' || p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text, ',' ORDER BY p.proname) FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('enforce_payment_reconciliation_health', 'payapp_sales_resume_blockers', 'member_withdrawal_facts'))
     IS DISTINCT FROM 'enforce_payment_reconciliation_health:v:true:{postgres=X/postgres,service_role=X/postgres},'
                      || 'member_withdrawal_facts:s:false:{postgres=X/postgres},payapp_sales_resume_blockers:s:true:{postgres=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: redefined function properties';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
              AND p.proname IN ('market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin')) THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M3 functions still exist';
  END IF;
  -- 되돌린 뒤 열린 회원권 경보가 하나도 없어야 한다(해소할 코드가 없어 /admin/refunds 에 영구히 남으므로)
  IF EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code LIKE 'PASS\_%') THEN
    RAISE EXCEPTION 'VERIFY: open PASS_%% alerts remain after rollback';
  END IF;
END;
$verify_market_pass_payment_hooks_down$;
