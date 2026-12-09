-- 32번 묶음 M2 되돌리기: 회원권 새 표 6개·함수·트리거·설정 2키를 없애고, 권한 교체 함수·회원 알림 문구 검사를 바탕 정의로
--   (supabase/migrations/20270102101000_market_pass_core.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): ① 판매 끔·헤더 링크 삭제 → ①' 알림 종류 값 제거 스크립트(20270101_bundle32_notifications_off.sql)
--   → ② 코드를 32번 전으로 되돌려 배포·확인 → ③ M5 down → M4 down → M3 down(재정의 함수 3개를 바탕으로 + 열린 회원권 경보 정리)
--   → M2 down(이 파일) → M1 down.
-- 하나라도 어긋나면 멈춘다(계획 13-3):
--   회원권 주문 0건(PASS_DOWN_BLOCKED_HAS_ORDERS) · 기간 0건 · pass_file 기록 0건 · 고지 동의 0건(PASS_DOWN_BLOCKED_HAS_ACKS — 결제 증빙이라 조용히
--   지우지 않는다. 있으면 대표가 내보내기 뒤 삭제를 승인한 별도 스크립트로 처리) · 알림 문구 값에 회원권 종류 없음(PASS_DOWN_BLOCKED_NOTIFICATION_KINDS
--   — ①' 를 먼저) · M3 재정의 함수 3개가 바탕 지문으로 돌아옴(PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED) · market_pass_ 를 본문에 담은 함수가 이 묶음
--   함수 밖에 없음(PASS_DOWN_BLOCKED_FOREIGN_REFERENCE — plpgsql 은 표 참조를 의존성으로 추적하지 않아 DROP TABLE 이 그대로 성공하므로).
-- 지우지 않는 것(28·30번 down 관례): admin_permission_grants 의 passes.* 권한 행, admin_events 의 회원권 알림 행(추가 전용 표),
--   admin_audit_log 의 회원권 작업 기록, payment_reconciliation_alerts 의 회원권 경보(주문 0건이면 M3 down 이 정리한 점검 경보뿐), 이력 표의 행.
--   passes.* 행이 남으면 옛 replace_admin_permission_grants 로 그 직원 권한을 저장할 때 거절될 수 있다 — 끝난 뒤 '관리자 권한 화면에서 passes.* 를
--   가진 직원 한 명을 저장해 보기 — 막히면 그 행을 지울지 대표 확인'(계획 13-3 8판).
-- 바꾸기 전에 지금 정의가 M2 가 만든 지문인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음). 기존 표를 강하게 잠그지 않는다(설정 키 DELETE — ROW EXCLUSIVE).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인
DO $precheck_market_pass_core_down$
DECLARE
  -- M2 가 만든 함수(재정의 2개 포함)의 지문
  v_fn text[][] := ARRAY[
{{FN_ROWS}}
  ];
  v_names text[];
  v_foreign text;
  i integer;
BEGIN
  IF to_regclass('public.market_pass_orders') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s, jsonb_object_keys(COALESCE(s.value -> 'kinds', '{}'::jsonb)) k
              WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS';
  END IF;
  -- M3 down 이 끝났다: 재정의 함수 3개가 바탕 지문, M3 새 함수 없음
  IF to_regprocedure('public.enforce_payment_reconciliation_health()') IS NULL
     OR md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'
     OR to_regprocedure('public.payapp_sales_resume_blockers()') IS NULL
     OR md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR to_regprocedure('public.member_withdrawal_facts(uuid,boolean)') IS NULL
     OR md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7'
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                 AND p.proname IN ('market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED';
  END IF;
  -- M4 down 이 끝났다: 새 표 → profiles FK·기록 표 → 기간 FK 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
                AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                   'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_pass_grant_id_fkey') THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20270102103000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 32 M2 definition', v_fn[i][1];
    END IF;
  END LOOP;
  -- 이 묶음 함수 밖에서 회원권 표·함수를 부르는 함수가 없어야 한다
  SELECT array_agg(split_part(substr(v_fn[s.n][1], 8), '(', 1)) INTO v_names FROM generate_subscripts(v_fn, 1) AS s(n);
  SELECT string_agg(p.proname, ', ') INTO v_foreign
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%market\_pass\_%' AND NOT p.proname = ANY (v_names);
  IF v_foreign IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE (%)', v_foreign;
  END IF;
END;
$precheck_market_pass_core_down$;

-- 0-1. 새 표를 잠근 뒤 다시 확인(사전 확인과 DROP 사이에 행이 생기지 않았는지 — 새 표만 잠근다, 기존 표 잠금 없음)
LOCK TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders IN ACCESS EXCLUSIVE MODE;
DO $recheck_market_pass_core_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
END;
$recheck_market_pass_core_down$;

-- 1. 권한 교체 함수: 바탕(30번 정의 1d0618b7…) 그대로
{{RAP_BASE}}
-- 2. 회원 알림 문구 검사: 바탕(c310527f…) 그대로
{{MN_BASE}}
-- 3. 새 표(트리거 포함 — 서로 가리키는 FK 가 있어 한 문장으로)와 설정 2키
DROP TABLE public.market_pass_reminders, public.market_pass_refund_requests, public.market_pass_grants, public.market_pass_orders,
  public.market_pass_checkout_acks, public.market_pass_products;
DELETE FROM public.system_settings WHERE key IN ('market_pass_policy', 'market_pass_content');

-- 4. 새 함수
DROP FUNCTION
{{DROP_FNS}};

-- 5. VERIFY
DO $verify_market_pass_core_down$
BEGIN
  IF md5(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM '1d0618b71a092534084c2498e94fe718'
     OR md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure)) IS DISTINCT FROM 'c310527f7d137dbb2117ac49f897d547' THEN
    RAISE EXCEPTION 'VERIFY: redefined functions not restored';
  END IF;
  IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
       WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) IS DISTINCT FROM 'i:false:{postgres=X/postgres}'
     OR (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
          WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'v:true:{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: redefined function properties';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relname LIKE 'market\_pass\_%')
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE '%market\_pass%')
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'VERIFY: market pass objects still exist';
  END IF;
END;
$verify_market_pass_core_down$;
