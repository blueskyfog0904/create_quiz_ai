-- 32번 묶음 M3: 결제 공통 장치에 회원권을 잇는다 — 점검 스냅숏(내부)·판매 보고서 줄·회원 결제 내역·관리자 목록(새 함수 4개),
--   자동 점검·재개 점검·탈퇴 판정 재정의(계획 docs/plan-bundle32-annual-pass.md 8판 5-9·6-7·7-7·11-5·11-6·13-1~13-3, 대표 답 4차 ⓕ 24시간).
-- 재정의(바탕 원문 그대로 두고 바뀐 곳만 '-- [32번] 시작' … '-- [32번] 끝' 표지 구역에 넣었다. 고친 바탕 줄은 구역 안에 '-- [32번 원래] <바탕 줄>' 로 남긴다 —
--   원래 줄의 접두어를 벗기고 → 구역의 나머지 줄을 지우고 → 표지 줄을 지우면 바탕 원문과 글자까지 같다. VERIFY 가 적용 뒤 pg_get_functiondef 로 이 절차를 돈다):
--   enforce_payment_reconciliation_health()          바탕 e563ade9c072b09e26844b655e918755 — 충전 판정·스위치 변경 뒤, 마지막 RETURN 앞에 회원권 격리 블록.
--                                                     오류가 나도 enforce·finish_payment_reconciliation_run 을 되돌리지 않는다(경보만, 판매는 끄지 않음).
--   payapp_sales_resume_blockers()                   바탕 edbb1eb553719198ffa9f9bc0d3aca4c — 기존 키 세 개에 회원권 수를 더한다(resume_payment_sales 는 기존 키만 읽음).
--   member_withdrawal_facts(uuid,boolean)            바탕 5515bae5fb739403517db0a5c44bf0a7 — 회원권 주문 uuid·주문번호·mul_no 를 경보·통보 판정에 합치고,
--                                                     v_has_orders·MARKET_PASS_ORDER·passRefunds·passOrders·refundPeriodOpen·providerUnverified·activePasses 를 더한다.
--                                                     충전 쪽 줄은 한 글자도 바꾸지 않았다(특히 refund_requests 의 'pending_review').
-- 회원권 경보와 이 파일(M2 함수가 남기는 경보 포함 — M2 머리말):
--   · details.payment_order_id = 회원권 주문 uuid(또는 order_id = 주문번호·mul_no)인 경보는 v_order_id_texts·v_order_keys·v_mul_nos 를 거쳐
--     그 주문 회원의 탈퇴를 막는다 — PASS_REFUND_CANCEL_FEEDBACK_IGNORED, preparing 결제의 PAYAPP_FEEDBACK_MISMATCH,
--     PASS_REFERENCE_MISMATCH_CANCEL(var1 주문 B 의 회원), B 의 PAYAPP_DOUBLE_REFUND_SUSPECTED, PASS_CANCEL_REQUEST_UNCONFIRMED(ⓔ) 등.
--   · dedupe_key·pass_order_uuid·pass_request_id 만 담는 경보는 탈퇴를 막지 않는다 — PASS_HELD_OR_CLOSED_ORDER_FEEDBACK_MISMATCH,
--     PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK, PASS_CLOSED_ORDER_PAID_FEEDBACK, store 의 PASS_MUL_NO_MISMATCH·PASS_MUL_NO_DUPLICATED,
--     이 파일의 묶음 경보(PASS_PAID_UNFULFILLED·PASS_MONEY_REVIEW·PASS_CANCEL_MARKER_STALE(_FROZEN)·PASS_HEALTH_CHECK_*)와 ⓓ·ⓕ.
--   · 판매를 끄는 것은 ⓐ 미부여 결제·ⓑ 취소 표식 미처리(기간 active)·ⓒ 돈 위험 manual_review 코드뿐이다. PASS_REFERENCE_MISMATCH_CANCEL·
--     PAYAPP_EXTERNAL_CANCEL·PAYMENT_FOR_WITHDRAWN_MEMBER 는 ⓒ 목록에 없다.
--   · mark_market_pass_order_terminal(M2)이 manual_review 로 보낼 때 남기는 주문별 경보(PAYAPP_READY_CANCEL_FAILED 등)와 ⓒ 의 묶음 경보 PASS_MONEY_REVIEW
--     는 코드·키가 달라 둘 다 남는다(충전도 주문별 경보 + 묶음 PAYAPP_MONEY_RISK_REVIEW). 판매 중지는 ⓒ 한 번뿐이다.
--   · 잘못 붙은 결제(B1 — reference_mismatch_order_id): A 는 ⑦ 의 PAYAPP_EXTERNAL_CANCEL(ⓒ 밖), B 는 manual_review(PAYAPP_FEEDBACK_MISMATCH)면 ⓒ 로
--     판매를 끈다(대표가 B 를 '취소됨'+콘솔 취소로 닫을 때까지). ⓔ 는 결제 취소가 A 에 기록된 B 를 '확인됨'으로 본다.
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다. 기존 표는 잠그지 않는다(재정의 함수 호출이 잠깐 기다린다).
-- 되돌리기: supabase/rollback/20270102102000_market_pass_payment_hooks_down.sql(회원권 주문이 있으면 멈춘다 — 계획 13-3).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_market_pass_payment_hooks$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-07 운영), 성질 provolatile:prosecdef:proacl}
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', 'e563ade9c072b09e26844b655e918755', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.payapp_sales_resume_blockers()', 'edbb1eb553719198ffa9f9bc0d3aca4c', 's:true:{postgres=X/postgres}'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7', 's:false:{postgres=X/postgres}']
  ];
  -- 그대로여야 하는 함수(계획 13-2 — 재정의 함수의 호출처·호출 대상, 2026-12-07 운영)
  v_same text[][] := ARRAY[
    ARRAY['public.resume_payment_sales(text,text,text)', 'e7b96a67c126f1a3487195d92f4c419b'],
    ARRAY['public.finish_payment_reconciliation_run(uuid,boolean,text,text)', 'd9d754c1300c8641329367eccfcbcae8'],
    ARRAY['public.start_payment_reconciliation_run(integer)', '3c2067d65937d6923c0a71cd0bd11aee'],
    ARRAY['public.record_payment_alert(text,text,text,jsonb)', '80ee3155bf958c47a908fba4b28935e1'],
    ARRAY['public.admin_event_on_payment_alert()', '3bd4d1cea79baff5f3df0b74939b6142'],
    ARRAY['public.payment_reconciliation_backlog_count()', '10f3f57e2ab0d61a2077b0275cf02944'],
    ARRAY['public.claim_payment_reconciliation_batch(uuid,integer)', '26567994cbcc1d09c913cc217f07b945'],
    ARRAY['public.report_payment_lines(timestamp with time zone,timestamp with time zone)', 'eea284e02f0e13853fbd9364c2e571eb'],
    ARRAY['public.report_charge_daily(timestamp with time zone,timestamp with time zone)', '461efe8a5817b91bcf1221be8a4ea9ba'],
    ARRAY['public.get_my_payment_history()', '52fbe28515d3f5900665fab810423029'],
    ARRAY['public.anonymize_member(uuid,uuid,text,uuid,integer,text,boolean,text,text,boolean,boolean)', '1346d870d3623abae580a011b0484339'],
    ARRAY['public.member_withdrawal_policy_days(text)', '1d0423cf3639ed71564149ffe632f733'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d']
  ];
  v_new_fn text[] := ARRAY['market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin'];
  v_md5 text;
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_fn[i][1];
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % has overloads', v_fn[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_fn[i][1])));
    IF v_md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_fn[i][1], v_md5;
    END IF;
    IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]))
       IS DISTINCT FROM v_fn[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: % properties changed', v_fn[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 앞 파일(M2) 적용됨: 회원권 표·M2 함수, 그리고 M4 는 아직(번호 순서)
  IF to_regclass('public.market_pass_orders') IS NULL OR to_regclass('public.market_pass_refund_requests') IS NULL
     OR to_regprocedure('public.market_pass_refund_deadline(uuid)') IS NULL
     OR to_regprocedure('public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'market_pass_orders'
                     AND c.column_name = 'reference_mismatch_order_id') THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  FOREACH v_name IN ARRAY v_new_fn LOOP
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M3+ versions already recorded';
  END IF;
  -- 점검 함수의 운영 호출처: 대사 종료(finish)만 함수에서 부른다(계획 6-7 4판 — 다른 함수가 부르면 격리 판단이 달라진다)
  IF (SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%enforce_payment_reconciliation_health(%'
         AND p.proname <> 'enforce_payment_reconciliation_health') IS DISTINCT FROM 'finish_payment_reconciliation_run'
     OR (SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p
          WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%payapp_sales_resume_blockers(%'
            AND p.proname <> 'payapp_sales_resume_blockers') IS DISTINCT FROM 'resume_payment_sales' THEN
    RAISE EXCEPTION 'PRECHECK: callers of health/resume blockers changed';
  END IF;
END;
$precheck_market_pass_payment_hooks$;
