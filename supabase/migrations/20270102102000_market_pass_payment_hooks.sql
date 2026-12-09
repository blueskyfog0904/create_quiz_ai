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

-- 1. 회원권 점검 스냅숏(내부 — postgres 만, STABLE: 읽기만, 계획 6-7 ⓐ~ⓕ). 판매를 꺼야 하는지·경보 후보를 jsonb 로 돌려준다.
--   부분 인덱스(미부여 결제·미처리 취소 표식·열린 주문·열린 환불 작업)를 타는 조회만 쓴다.
--   ⓐⓑⓒ 경보는 주문별이 아니라 묶음 경보(dedupe_key 고정 — 충전 PAYAPP_PAID_UNFULFILLED 와 같은 꼴, 회원을 찾는 키 없음)이고 조건이 0 이 되면
--   점검이 해소한다. 주문별 경보는 M2 함수가 이미 남긴다(mark_market_pass_order_terminal 의 PAYAPP_READY_CANCEL_FAILED 등 — 겹쳐도 코드·키가 달라 둘 다 남음).
--   PASS_REFERENCE_MISMATCH_CANCEL 은 판매 중지 조건이 아니다(그 B 주문은 ⓒ 의 실패 코드로 이미 걸리거나 결제 증거 없이 끝난 주문).
CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_health_snapshot$
DECLARE
  v_suffix text := ' — 관리자 > 회원권(/admin/passes)에서 대표가 처리';
  v_unfulfilled integer;
  v_unfulfilled_ids jsonb;
  v_money integer;
  v_money_ids jsonb;
  v_cancel_active integer;
  v_cancel_frozen integer;
  v_cancel_ids jsonb;
  v_alerts jsonb := '[]'::jsonb;
  v_stop_code text;
BEGIN
  -- ⓐ 결제가 확인됐는데(통보 결제완료 또는 관리자 결제 확인) 10분 넘게 미부여(상태가 아니라 취소 표식·닫힘으로 거른다 — 탈퇴 보류 주문 포함).
  --   관리자 결제 확인은 같은 거래에서 부여하므로 정상이면 미부여로 남지 않는다 — 남는 것은 그 사이 탈퇴해 보류된 주문뿐(ⓒ 밖이라 여기서 잡는다).
  SELECT count(*)::integer, COALESCE(jsonb_agg(o.id ORDER BY o.paid_at) FILTER (WHERE o.rn <= 20), '[]'::jsonb)
    INTO v_unfulfilled, v_unfulfilled_ids
    FROM (SELECT x.id, COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at) AS paid_at,
                 row_number() OVER (ORDER BY COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at)) AS rn
            FROM public.market_pass_orders x
           WHERE x.grant_id IS NULL AND x.closed_without_grant_at IS NULL
             AND (x.paid_feedback_at IS NOT NULL OR x.admin_paid_confirmed_at IS NOT NULL)
             AND COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at) <= now() - interval '10 minutes'
             AND x.cancel_feedback_at IS NULL AND x.partial_cancel_feedback_at IS NULL) o;
  -- ⓒ 돈 위험 수동 확인(PAYAPP_EXTERNAL_CANCEL·PAYMENT_FOR_WITHDRAWN_MEMBER 는 넣지 않는다)
  SELECT count(*)::integer, COALESCE(jsonb_agg(o.id ORDER BY o.updated_at) FILTER (WHERE o.rn <= 20), '[]'::jsonb)
    INTO v_money, v_money_ids
    FROM (SELECT x.id, x.updated_at, row_number() OVER (ORDER BY x.updated_at) AS rn
            FROM public.market_pass_orders x
           WHERE x.status = 'manual_review'
             AND x.failure_code IN ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_PARTIAL_CANCEL',
                                    'PAYAPP_READY_CANCEL_FAILED', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PAYAPP_CANCEL_HANDLING_FAILED')) o;
  -- ⓑ 취소 표식 10분 넘게 미처리: 기간이 active 일 때만 판매 중지, 그 밖(기간 없음·refund_pending·held·revoked·refunded)은 경고만
  SELECT count(*) FILTER (WHERE g.status = 'active')::integer,
         count(*) FILTER (WHERE g.status IS DISTINCT FROM 'active')::integer,
         COALESCE(jsonb_agg(o.id) FILTER (WHERE g.status = 'active'), '[]'::jsonb)
    INTO v_cancel_active, v_cancel_frozen, v_cancel_ids
    FROM (SELECT x.id, x.grant_id FROM public.market_pass_orders x
           WHERE x.cancel_feedback_at IS NOT NULL AND x.cancel_processed_at IS NULL AND x.cancel_feedback_at <= now() - interval '10 minutes'
          UNION
          SELECT x.id, x.grant_id FROM public.market_pass_orders x
           WHERE x.partial_cancel_feedback_at IS NOT NULL AND x.partial_cancel_processed_at IS NULL
             AND x.partial_cancel_feedback_at <= now() - interval '10 minutes') o
    LEFT JOIN public.market_pass_grants g ON g.id = o.grant_id;

  IF v_unfulfilled > 0 THEN
    v_stop_code := 'PASS_PAID_UNFULFILLED';
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_PAID_UNFULFILLED', 'severity', 'critical',
      'message', '결제완료가 기록됐지만 10분 넘게 회원권 기간이 부여되지 않은 주문이 있어 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:paid_unfulfilled', 'count', v_unfulfilled, 'pass_order_uuids', v_unfulfilled_ids)));
  END IF;
  IF v_cancel_active > 0 THEN
    v_stop_code := COALESCE(v_stop_code, 'PASS_CANCEL_MARKER_STALE');
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_CANCEL_MARKER_STALE', 'severity', 'critical',
      'message', '페이앱 취소 통보 처리가 10분 넘게 끝나지 않았고 회원권 기간이 이용 중이라 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:cancel_marker_stale', 'count', v_cancel_active, 'pass_order_uuids', v_cancel_ids)));
  END IF;
  IF v_money > 0 THEN
    v_stop_code := COALESCE(v_stop_code, 'PASS_MONEY_REVIEW');
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_MONEY_REVIEW', 'severity', 'critical',
      'message', '돈이 걸린 회원권 주문 수동 확인이 있어 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:money_review', 'count', v_money, 'pass_order_uuids', v_money_ids)));
  END IF;
  IF v_cancel_frozen > 0 THEN
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_CANCEL_MARKER_STALE_FROZEN', 'severity', 'warning',
      'message', '페이앱 취소 통보 처리가 10분 넘게 끝나지 않은 회원권 주문이 있습니다(기간은 이미 막혀 있거나 없음)' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:cancel_marker_stale_frozen', 'count', v_cancel_frozen)));
  END IF;
  -- ⓓ 20분 넘게 processing 인 환불(대사의 10분 재처리 대기 전환이 멈춤) — 요청마다, 회원을 찾는 키 없음
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_REFUND_PROCESSING_STUCK_UNREQUEUED', 'severity', 'warning',
           'message', '회원권 환불이 20분 넘게 처리 중입니다(회원권 대사가 멈췄을 수 있음). 페이앱 관리자에서 취소 여부를 확인하세요' || v_suffix,
           'details', jsonb_build_object('dedupe_key', 'pass_refund_stuck_unrequeued:' || r.id, 'pass_request_id', r.id, 'last_attempt_at', r.last_attempt_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT q.id, q.last_attempt_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'processing' AND q.last_attempt_at <= now() - interval '20 minutes'
           ORDER BY q.last_attempt_at LIMIT 50) r;
  -- ⓔ 돈을 돌려줬다고 닫았는데 승인취소 통보로 확인되지 않음(취소 요청 7일·콘솔 취소 24시간 — 점검 규칙값). 주문별(payment_order_id —
  --   열린 동안 그 회원 탈퇴를 막는다, 대표 [취소 요청 확인]으로 풀림). B1: 이 주문의 결제 취소가 다른 주문(A)에 기록됐으면 확인된 것으로 본다.
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_CANCEL_REQUEST_UNCONFIRMED', 'severity', 'warning',
           'message', '돌려준 것으로 닫은 회원권 결제가 페이앱 승인취소 통보로 확인되지 않았습니다. 페이앱 콘솔을 확인한 뒤 [취소 요청 확인]으로 기록하세요' || v_suffix,
           'details', jsonb_build_object('payment_order_id', c.id, 'mul_no', c.mul_no, 'closed_method', c.method, 'closed_at', c.closed_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT u.* FROM (
          SELECT o.id, o.mul_no, o.closed_without_grant_method AS method, o.closed_without_grant_at AS closed_at
            FROM public.market_pass_orders o
           WHERE o.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
             AND o.cancel_feedback_at IS NULL AND o.cancel_request_confirmed_at IS NULL
             AND o.closed_without_grant_at <= now() - CASE o.closed_without_grant_method WHEN 'payapp_cancel_request' THEN interval '7 days' ELSE interval '24 hours' END
             AND NOT EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id AND a.cancel_feedback_at IS NOT NULL)
          UNION
          SELECT o.id, o.mul_no, r.external_method, r.completed_at
            FROM public.market_pass_refund_requests r
            JOIN public.market_pass_orders o ON o.id = r.order_id
           WHERE r.status = 'completed' AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
             AND r.provider_cancel_succeeded_at IS NULL
             AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
             AND o.cancel_request_confirmed_at IS NULL
             AND r.completed_at <= now() - CASE r.external_method WHEN 'payapp_cancel_request' THEN interval '7 days' ELSE interval '24 hours' END
          ) u ORDER BY u.closed_at LIMIT 50) c;
  -- ⓕ 회원 [환불 요청]이 24시간 넘게 requested(점검 규칙값 — 대표 답 4차). 회원·주문·mul_no 키 없음(탈퇴는 inProgress.passRefunds 가 막음)
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_REFUND_REQUEST_WAITING', 'severity', 'warning',
           'message', '회원권 환불 요청이 24시간 넘게 처리되지 않았습니다' || v_suffix,
           'details', jsonb_build_object('dedupe_key', 'pass_refund_request_waiting:' || w.id, 'pass_request_id', w.id, 'requested_at', w.requested_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT q.id, q.requested_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'requested' AND q.requested_at <= now() - interval '24 hours'
           ORDER BY q.requested_at LIMIT 50) w;

  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_unfulfilled,
    'money_review_count', v_money,
    'cancel_unprocessed_active_count', v_cancel_active,
    'cancel_unprocessed_frozen_count', v_cancel_frozen,
    'stop_sales', v_unfulfilled > 0 OR v_money > 0 OR v_cancel_active > 0,
    'stop_code', v_stop_code,
    'alerts', v_alerts);
END;
$fn_market_pass_health_snapshot$;

-- 2. 판매 보고서 '회원권' 구역 줄(계획 5-9·11-6 — 23번 report_payment_lines 와 같은 열 이름·순서에 과목 열을 끝에 더함).
--   결제 줄(pass_payment) = 기간을 부여한 주문(결제 시각 paid_at_effective = COALESCE(approved_at, paid_feedback_at, admin_paid_confirmed_at)),
--   환불 줄(pass_refund) = 완료된 환불 작업 전부(회원 요청·외부 취소·부분취소 — 환불 시각 completed_at). requested·rejected·withdrawn·dismissed 는 줄이 아니다.
--   부여 없이 닫은 주문은 결제·환불 줄 모두 없다(받은 돈을 그대로 돌려줌). plan_name 열에는 상품명 스냅샷을 담는다(CSV 열 모양을 충전과 맞춤).
CREATE OR REPLACE FUNCTION public.report_market_pass_lines(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(line_kind text, order_id text, payment_request_id text, payment_method_code text, payment_method_label text, plan_name text, order_status text, amount integer, vat integer, supply_amount integer, paid_at timestamp with time zone, refunded_at timestamp with time zone, refund_origin text, external_method text, workspace_subject text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_market_pass_lines$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '366 days' THEN
    RAISE EXCEPTION 'SALES_REPORT_PERIOD_INVALID';
  END IF;
  RETURN QUERY
  SELECT x.line_kind, x.order_id, x.payment_request_id, x.payment_method_code, x.payment_method_label, x.plan_name, x.order_status,
         x.amount, x.vat, x.amount - x.vat, x.paid_at, x.refunded_at, x.refund_origin, x.external_method, x.workspace_subject
    FROM (
      SELECT 'pass_payment'::text AS line_kind, o.order_id, o.mul_no AS payment_request_id, o.payment_method_code,
             COALESCE(pm.label, o.payment_method_code) AS payment_method_label, o.product_name_snapshot AS plan_name, o.status AS order_status,
             o.expected_amount AS amount, o.vat_amount AS vat, COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) AS paid_at,
             NULL::timestamptz AS refunded_at, NULL::text AS refund_origin, NULL::text AS external_method, o.workspace_subject,
             COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) AS sort_at
        FROM public.market_pass_orders o
        LEFT JOIN public.payment_methods pm ON pm.code = o.payment_method_code AND pm.provider = o.provider
       WHERE o.grant_id IS NOT NULL
         AND COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) >= p_from
         AND COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) < p_to
      UNION ALL
      SELECT 'pass_refund'::text, o.order_id, o.mul_no, o.payment_method_code,
             COALESCE(pm.label, o.payment_method_code), o.product_name_snapshot, o.status,
             r.refund_amount, round(r.refund_amount::numeric / 11)::integer, COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
             r.completed_at, r.origin, r.external_method, o.workspace_subject, r.completed_at
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.payment_methods pm ON pm.code = o.payment_method_code AND pm.provider = o.provider
       WHERE r.status = 'completed' AND r.completed_at >= p_from AND r.completed_at < p_to
    ) x
   ORDER BY x.sort_at, x.line_kind, x.order_id;
END;
$fn_report_market_pass_lines$;

-- 3. 회원 본인 회원권 결제 내역(새 함수 중 유일한 authenticated EXECUTE — 4-2. auth.uid() 본인).
--   반환 열(못 박음): 주문 uuid·주문번호·상품명·과목·금액·상태·결제 시각·환불액·환불 시각. mul_no·pay_url·request_fingerprint·회원 id 없음.
--   기간을 부여한 주문만(충전 get_my_payment_history 가 지급된 결제만 보이는 것과 같음).
CREATE OR REPLACE FUNCTION public.get_my_market_pass_payments()
 RETURNS TABLE(id uuid, order_id text, product_name text, workspace_subject text, amount integer, status text, paid_at timestamp with time zone, refunded_amount integer, refunded_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_my_market_pass_payments$
  SELECT o.id, o.order_id, o.product_name_snapshot, o.workspace_subject, o.expected_amount, o.status,
         COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
         COALESCE((SELECT sum(r.refund_amount) FROM public.market_pass_refund_requests r
                    WHERE r.order_id = o.id AND r.status = 'completed'), 0)::integer,
         (SELECT max(r.completed_at) FROM public.market_pass_refund_requests r WHERE r.order_id = o.id AND r.status = 'completed')
    FROM public.market_pass_orders o
   WHERE o.user_id = (SELECT auth.uid())
     AND o.grant_id IS NOT NULL
   ORDER BY COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) DESC;
$fn_get_my_market_pass_payments$;

-- 4. 관리자 목록(서비스 키 — 화면 가드 passes.view 는 route 가 본다, 5-9·11-5). 필터 p_filters:
--   email(포함 검색)·userId·workspaceSubject·grantStatus·limit(1~200, 기본 50)·offset. 돌려주는 것:
--   products(대상 자료 수·'판매 중 · 대상 0개' 경고), refundRequests(requested — 요청 시각 순·지금 처리 모드 판정·ⓕ 경보 열림),
--   openRefundJobs(그 밖 열린 작업), manualReviewOrders(관측 금액·통보 여부·잘못 붙은 결제(B1) 표시·탈퇴 보류 여부),
--   cancelRequestUnconfirmed(ⓔ 대상 — 시간 기준 없이, 경보 열림 여부), grants(필터 목록 — 다운로드 수·지금 환불 가능·뒤 기간 대기),
--   requestHistory(필터 회원의 철회·거절 이력 — 거절 때 판정 결과·회원에게 보인 사유).
CREATE OR REPLACE FUNCTION public.list_market_pass_admin(p_filters jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_market_pass_admin$
DECLARE
  v_filters jsonb := COALESCE(p_filters, '{}'::jsonb);
  v_email text := NULLIF(btrim(v_filters ->> 'email'), '');
  v_user uuid;
  v_subject text := NULLIF(btrim(v_filters ->> 'workspaceSubject'), '');
  v_status text := NULLIF(btrim(v_filters ->> 'grantStatus'), '');
  v_limit integer := 50;
  v_offset integer := 0;
  v_result jsonb;
BEGIN
  IF jsonb_typeof(v_filters) <> 'object'
     OR (v_filters ? 'userId' AND (v_filters ->> 'userId') !~ '^[0-9a-fA-F-]{36}$')
     OR (v_filters ? 'limit' AND (v_filters ->> 'limit') !~ '^[0-9]{1,3}$')
     OR (v_filters ? 'offset' AND (v_filters ->> 'offset') !~ '^[0-9]{1,6}$')
     OR (v_email IS NOT NULL AND char_length(v_email) > 200) THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  v_user := (v_filters ->> 'userId')::uuid;
  IF v_filters ? 'limit' THEN v_limit := LEAST(GREATEST((v_filters ->> 'limit')::integer, 1), 200); END IF;
  IF v_filters ? 'offset' THEN v_offset := (v_filters ->> 'offset')::integer; END IF;

  SELECT jsonb_build_object(
    'products', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('productId', p.id, 'workspaceSubject', p.workspace_subject, 'subjectLabel', p.subject_label,
               'displayName', p.display_name, 'price', p.price, 'durationDays', p.duration_days, 'salesEnabled', p.sales_enabled,
               'sortOrder', p.sort_order, 'revision', p.revision, 'updatedAt', p.updated_at, 'itemCount', c.n,
               'salesWithoutItems', p.sales_enabled AND c.n = 0) ORDER BY p.sort_order, p.workspace_subject)
        FROM public.market_pass_products p
        CROSS JOIN LATERAL (SELECT count(*)::integer AS n FROM public.market_items i
                             WHERE i.workspace_subject = p.workspace_subject AND i.status = 'published' AND i.is_active
                               AND i.deleted_at IS NULL AND NOT i.pass_excluded) c), '[]'::jsonb),
    'refundRequests', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'userId', r.user_id, 'email', pr.email, 'workspaceSubject', g.workspace_subject,
               'amount', r.refund_amount, 'orderId', o.order_id, 'paidAt', COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
               'requestedAt', r.requested_at, 'deadlineAt', r.deadline_at, 'grantId', g.id, 'grantStartsAt', g.starts_at, 'grantEndsAt', g.ends_at,
               'adminConfirmedOnly', o.paid_feedback_at IS NULL AND o.admin_paid_confirmed_at IS NOT NULL,
               'eligibility', public.get_market_pass_refund_eligibility(r.grant_id, r.requested_at, r.id),
               'waitingAlertOpen', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
                                            WHERE a.resolved_at IS NULL AND a.code = 'PASS_REFUND_REQUEST_WAITING'
                                              AND a.details ->> 'pass_request_id' = r.id::text)) ORDER BY r.requested_at)
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_grants g ON g.id = r.grant_id
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.profiles pr ON pr.id = r.user_id
       WHERE r.status = 'requested'), '[]'::jsonb),
    'openRefundJobs', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'userId', r.user_id, 'email', pr.email, 'origin', r.origin, 'status', r.status,
               'failureCode', r.failure_code, 'amount', r.refund_amount, 'providerPartialCancelAmount', r.provider_partial_cancel_amount,
               'requestedAt', r.requested_at, 'processedAt', r.processed_at, 'lastAttemptAt', r.last_attempt_at,
               'providerCancelSucceededAt', r.provider_cancel_succeeded_at, 'orderId', o.order_id, 'orderUuid', o.id, 'mulNo', o.mul_no,
               'grantId', g.id, 'grantStatus', g.status, 'workspaceSubject', g.workspace_subject,
               'cancelMarker', o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL,
               'partialCancelMarker', o.partial_cancel_feedback_at IS NOT NULL,
               'referenceMismatchOrderId', o.reference_mismatch_order_id) ORDER BY r.created_at)
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_grants g ON g.id = r.grant_id
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.profiles pr ON pr.id = r.user_id
       WHERE r.status IN ('processing', 'retryable_failed', 'manual_required')), '[]'::jsonb),
    'manualReviewOrders', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('orderUuid', o.id, 'orderId', o.order_id, 'userId', o.user_id, 'email', pr.email,
               'workspaceSubject', o.workspace_subject, 'amount', o.expected_amount, 'failureCode', o.failure_code, 'reason', o.manual_review_reason,
               'mulNo', o.mul_no, 'observedPaidAmount', o.observed_paid_amount, 'paidFeedbackAt', o.paid_feedback_at, 'paidAmount', o.paid_amount,
               'adminPaidConfirmedAt', o.admin_paid_confirmed_at, 'hasGrant', o.grant_id IS NOT NULL,
               'cancelMarker', o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL,
               'partialCancelMarker', o.partial_cancel_feedback_at IS NOT NULL,
               'referenceMismatchOrderId', o.reference_mismatch_order_id,
               'paymentAttachedToOtherOrder', EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id),
               'withdrawnHold', EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                                         WHERE e.user_id = o.user_id AND e.kind = 'late_payment' AND e.ref_id = o.id),
               'memberWithdrawn', pr.withdrawn_at IS NOT NULL, 'updatedAt', o.updated_at) ORDER BY o.updated_at)
        FROM public.market_pass_orders o
        LEFT JOIN public.profiles pr ON pr.id = o.user_id
       WHERE o.status = 'manual_review'), '[]'::jsonb),
    'cancelRequestUnconfirmed', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('orderUuid', c.id, 'orderId', c.order_id, 'mulNo', c.mul_no, 'closedMethod', c.method,
               'closedAt', c.closed_at, 'alertOpen', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
                                                             WHERE a.resolved_at IS NULL AND a.code = 'PASS_CANCEL_REQUEST_UNCONFIRMED'
                                                               AND a.details ->> 'payment_order_id' = c.id::text)) ORDER BY c.closed_at)
        FROM (SELECT o.id, o.order_id, o.mul_no, o.closed_without_grant_method AS method, o.closed_without_grant_at AS closed_at
                FROM public.market_pass_orders o
               WHERE o.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
                 AND o.cancel_feedback_at IS NULL AND o.cancel_request_confirmed_at IS NULL
                 AND NOT EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id AND a.cancel_feedback_at IS NOT NULL)
              UNION
              SELECT o.id, o.order_id, o.mul_no, r.external_method, r.completed_at
                FROM public.market_pass_refund_requests r
                JOIN public.market_pass_orders o ON o.id = r.order_id
               WHERE r.status = 'completed' AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
                 AND r.provider_cancel_succeeded_at IS NULL
                 AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
                 AND o.cancel_request_confirmed_at IS NULL) c), '[]'::jsonb),
    'grants', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('grantId', g.id, 'userId', g.user_id, 'email', pr.email, 'workspaceSubject', g.workspace_subject,
               'status', g.status, 'statusReason', g.status_reason, 'startsAt', g.starts_at, 'endsAt', g.ends_at, 'durationDays', g.duration_days,
               'orderUuid', o.id, 'orderId', o.order_id, 'orderStatus', o.status, 'mulNo', o.mul_no, 'amount', o.expected_amount,
               'paidAt', COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
               'downloadCount', (SELECT count(*) FROM public.market_download_events e WHERE e.pass_grant_id = g.id AND e.event_target_type = 'pass_file'),
               'refundNow', public.get_market_pass_refund_eligibility(g.id, now(), NULL),
               'waitingBehindHold', g.starts_at > now() AND g.status = 'active'
                                    AND EXISTS (SELECT 1 FROM public.market_pass_grants h
                                                 WHERE h.user_id = g.user_id AND h.workspace_subject = g.workspace_subject
                                                   AND h.status IN ('refund_pending', 'held') AND h.starts_at < g.starts_at))
             ORDER BY g.starts_at DESC)
        FROM (SELECT gg.* FROM public.market_pass_grants gg
                LEFT JOIN public.profiles pp ON pp.id = gg.user_id
               WHERE (v_user IS NULL OR gg.user_id = v_user)
                 AND (v_email IS NULL OR strpos(lower(COALESCE(pp.email, '')), lower(v_email)) > 0)
                 AND (v_subject IS NULL OR gg.workspace_subject = v_subject)
                 AND (v_status IS NULL OR gg.status = v_status)
               ORDER BY gg.starts_at DESC
               LIMIT v_limit OFFSET v_offset) g
        JOIN public.market_pass_orders o ON o.id = g.order_id
        LEFT JOIN public.profiles pr ON pr.id = g.user_id), '[]'::jsonb),
    'requestHistory', CASE WHEN v_user IS NULL AND v_email IS NULL THEN '[]'::jsonb ELSE COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'grantId', r.grant_id, 'origin', r.origin, 'status', r.status,
               'requestedAt', r.requested_at, 'withdrawnAt', r.withdrawn_at, 'rejectedAt', r.rejected_at, 'rejectEligible', r.reject_eligible,
               'rejectMemberReason', r.reject_member_reason, 'completedAt', r.completed_at, 'externalMethod', r.external_method,
               'consoleResult', r.console_result, 'processedBy', r.processed_by, 'resolvedBy', r.resolved_by) ORDER BY r.created_at DESC)
        FROM public.market_pass_refund_requests r
        LEFT JOIN public.profiles pp ON pp.id = r.user_id
       WHERE (v_user IS NULL OR r.user_id = v_user)
         AND (v_email IS NULL OR strpos(lower(COALESCE(pp.email, '')), lower(v_email)) > 0)), '[]'::jsonb) END)
    INTO v_result;
  RETURN v_result;
END;
$fn_list_market_pass_admin$;

-- 5. 재정의 ①: 자동 점검(계획 6-7) — 바탕 e563ade9… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.enforce_payment_reconciliation_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_enforce_payment_reconciliation_health$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_stale_count integer;
  v_manual_count integer;
  v_backlog integer;
  v_scheduler_stale boolean;
  v_should_disable boolean;
  v_code text;
  v_message text;
  v_kakao_marker_active_count integer;
  v_kakao_marker_frozen_count integer;
  v_kakao_marker_disable boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
  v_payapp_cancel_frozen_count integer;
  v_payapp_scheduler_unhealthy boolean;
  v_payapp_disable boolean;
  v_payapp_code text;
  v_feedback_ack timestamptz;
  v_feedback_unprocessed_count integer;
  v_feedback_latest timestamptz;
-- [32번] 시작
  v_pass jsonb;
  v_pass_stop boolean := false;
  v_alert jsonb;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  SELECT COUNT(*)::integer
    INTO v_stale_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status IN ('confirming', 'fulfillment_pending')
     AND updated_at <= now() - interval '10 minutes';

  SELECT COUNT(*)::integer
    INTO v_manual_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status = 'manual_review';

  v_backlog := public.payment_reconciliation_backlog_count();
  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );
  v_should_disable := v_stale_count > 0
    OR v_manual_count > 0
    OR v_scheduler_stale
    OR v_scheduler.consecutive_failures >= 3;

  IF v_stale_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_STALE_PAYMENT';
    v_message := '10분 이상 완료되지 않은 카카오페이 승인 또는 지급 건이 있습니다.';
  ELSIF v_manual_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_MANUAL_REVIEW';
    v_message := '카카오페이 대사 수동 확인 건이 있습니다.';
  ELSIF v_scheduler.consecutive_failures >= 3 THEN
    v_code := 'PAYMENT_RECONCILIATION_REPEATED_FAILURE';
    v_message := '결제 대사 작업이 3회 연속 실패했습니다.';
  ELSIF v_scheduler_stale THEN
    v_code := 'PAYMENT_RECONCILIATION_SCHEDULER_STALE';
    v_message := '결제 대사 성공 기록이 15분 이상 갱신되지 않았습니다.';
  END IF;

  IF v_should_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_code
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (
      code,
      severity,
      message,
      details
    )
    SELECT
      v_code,
      'critical',
      v_message,
      jsonb_build_object(
        'stale_count', v_stale_count,
        'manual_review_count', v_manual_count,
        'backlog', v_backlog,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    WHERE NOT EXISTS (
      SELECT 1
        FROM public.payment_reconciliation_alerts pra
       WHERE pra.code = v_code
         AND pra.resolved_at IS NULL
    );
  END IF;

  -- 카카오 부분취소 표식 블록: 미처리 표식 + 크레딧 사용 가능이 10분을 넘으면 카카오 판매를 끈다.
  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_kakao_marker_active_count, v_kakao_marker_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'kakaopay'
     AND ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
     AND ppt.partial_cancel_processed_at IS NULL;

  v_kakao_marker_disable := v_kakao_marker_active_count > 0;

  IF v_kakao_marker_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = 'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED'
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED',
      'critical',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object('count', v_kakao_marker_active_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  ELSIF v_kakao_marker_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있음).',
      jsonb_build_object('count', v_kakao_marker_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 페이앱 블록: 돈이 걸린 위험만 판매를 끈다.
  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_payapp_cancel_active_count, v_payapp_cancel_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

  v_payapp_scheduler_unhealthy := v_scheduler_stale OR v_scheduler.consecutive_failures >= 3;

  v_payapp_disable := v_payapp_unfulfilled_count > 0
    OR v_payapp_money_review_count > 0
    OR v_payapp_cancel_active_count > 0
    OR v_payapp_scheduler_unhealthy;

  -- change_ticket에 남길 첫 code. 경보는 아래에서 조건마다 따로 남긴다.
  IF v_payapp_unfulfilled_count > 0 THEN
    v_payapp_code := 'PAYAPP_PAID_UNFULFILLED';
  ELSIF v_payapp_cancel_active_count > 0 THEN
    v_payapp_code := 'PAYAPP_CANCEL_UNPROCESSED';
  ELSIF v_payapp_money_review_count > 0 THEN
    v_payapp_code := 'PAYAPP_MONEY_RISK_REVIEW';
  ELSIF v_payapp_scheduler_unhealthy THEN
    v_payapp_code := 'PAYAPP_RECONCILIATION_UNHEALTHY';
  END IF;

  IF v_payapp_disable THEN
    UPDATE public.payment_runtime_config
       SET payapp_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_payapp_code
     WHERE id = true
       AND payapp_accepts_new_orders = true;
  END IF;

  -- 스케줄러 이상은 기존 블록이 이미 경보를 남기므로 돈 위험 조건만 페이앱 경보로 남긴다.
  -- 조건마다 따로 남겨 한 조건이 다른 조건(특히 취소 미처리)을 가리지 않게 한다.
  IF v_payapp_unfulfilled_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_PAID_UNFULFILLED',
      'critical',
      '결제완료가 기록됐지만 10분 넘게 크레딧이 지급되지 않은 페이앱 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_active_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED',
      'critical',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_money_review_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_MONEY_RISK_REVIEW',
      'critical',
      '돈이 걸린 페이앱 수동 확인 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있거나 지급 전).',
      jsonb_build_object('count', v_payapp_cancel_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 기록되지 않은 페이앱 통보: 경보만 남기고 판매는 끄지 않는다.
  -- 이미 확인(해소)된 경보가 덮은 시각 이후만 센다. 해소하면 다시 울리지 않는다.
  SELECT MAX((details->>'latest_received_at')::timestamptz)
    INTO v_feedback_ack
    FROM public.payment_reconciliation_alerts
   WHERE code = 'PAYAPP_FEEDBACK_UNPROCESSED';

  -- pending·failed는 payment_webhook_events_pending_idx, 표식 없이 ignored로 닫힌 취소 계열 통보는
  -- payment_webhook_events_ignored_cancel_idx를 타도록 두 부분으로 나눈다.
  -- PROCESS: 실패는 표식이 이미 커밋된 경우라 취소 미처리 점검과 대사가 다룬다. 사이트 밖 통보는 뺀다.
  SELECT COUNT(*)::integer, MAX(e.received_at)
    INTO v_feedback_unprocessed_count, v_feedback_latest
    FROM (
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status IN ('pending', 'failed')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND (pwe.processing_status = 'pending'
              OR COALESCE(pwe.last_error_code, '') NOT LIKE 'PROCESS:%')
      UNION ALL
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status = 'ignored'
         AND pwe.event_type IN ('PAYAPP_PAY_STATE_9', 'PAYAPP_PAY_STATE_64', 'PAYAPP_PAY_STATE_70', 'PAYAPP_PAY_STATE_71')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND COALESCE(pwe.last_error_code, '') <> 'PAYAPP_FOREIGN_FEEDBACK'
    ) e;

  IF v_feedback_unprocessed_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES ('PAYAPP_FEEDBACK_UNPROCESSED', 'critical',
            '30분 넘게 처리되지 않은 페이앱 통보가 있습니다. 페이앱 관리자 내역과 대조하세요.',
            jsonb_build_object('count', v_feedback_unprocessed_count, 'latest_received_at', v_feedback_latest))
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

-- [32번] 시작
  -- 회원권 점검 격리 블록(계획 6-7): 충전 판정·스위치 변경 뒤에만, 어떤 오류도 enforce·finish 를 되돌리지 않게 바깥 블록으로 감싼다.
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    -- (1) 스냅숏 읽기와 판정 값 꺼내기 — 실패하면 회원권 판정 없음으로 보고 경보만
    BEGIN
      v_pass := public.market_pass_health_snapshot();
      v_pass_stop := COALESCE((v_pass ->> 'stop_sales')::boolean, false);
      IF jsonb_typeof(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) <> 'array' THEN
        RAISE EXCEPTION 'PASS_HEALTH_SNAPSHOT_SHAPE_INVALID';
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_pass := jsonb_build_object('pass_check_failed', true, 'sqlstate', SQLSTATE,
                                   'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      v_pass_stop := false;
    END;
    -- (2) 판매 끄기 — 스냅숏이 정상이고 끄라고 할 때만(충전 블록과 같은 문장 모양). 실패해도 (3) 경보는 남긴다
    IF v_pass_stop THEN
      BEGIN
        UPDATE public.payment_runtime_config
           SET payapp_accepts_new_orders = false,
               changed_at = now(),
               changed_by = 'payment_reconciliation_health',
               change_ticket = COALESCE(v_pass ->> 'stop_code', 'PASS_HEALTH_STOP')
         WHERE id = true
           AND payapp_accepts_new_orders = true;
      EXCEPTION WHEN OTHERS THEN
        v_pass := v_pass || jsonb_build_object('stop_sales_failed', true, 'stop_sales_sqlstate', SQLSTATE,
                                               'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      END;
    END IF;
    -- (3) 경보 — 후보 목록 읽기(jsonb_array_elements)도 하위 블록 안(14-1 ㉙ 6판), 후보마다 따로 하위 블록
    IF NOT (v_pass ? 'pass_check_failed') THEN
      BEGIN
        FOR v_alert IN SELECT e.value FROM jsonb_array_elements(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) AS e LOOP
          BEGIN
            PERFORM public.record_payment_alert(v_alert ->> 'code', v_alert ->> 'severity', v_alert ->> 'message', v_alert -> 'details');
          EXCEPTION WHEN OTHERS THEN
            RAISE WARNING 'PASS_HEALTH_ALERT_FAILED % %', v_alert ->> 'code', SQLSTATE;
          END;
        END LOOP;
      EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'PASS_HEALTH_ALERT_LIST_FAILED %', SQLSTATE;
      END;
    END IF;
    -- (4) 점검 실패 경보 / 정상이면 해소(경보마다 그 조건을 다시 본다 — 스냅숏 목록과의 차집합이 아님)
    BEGIN
      IF (v_pass ? 'pass_check_failed') OR (v_pass ? 'stop_sales_failed') THEN
        PERFORM public.record_payment_alert(
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'PASS_HEALTH_CHECK_RETRYABLE' ELSE 'PASS_HEALTH_CHECK_FAILED' END,
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'warning' ELSE 'critical' END,
          '회원권 자동 점검이 실패하고 있습니다 — 고칠 때까지 관리자 > 회원권 ''상품'' 탭에서 회원권 판매를 끄는 것을 검토하세요(대표가 처리) — 관리자 > 회원권(/admin/passes)에서 대표가 처리',
          jsonb_build_object('dedupe_key', CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false)
                                                THEN 'pass_health_check_retryable' ELSE 'pass_health_check_failed' END,
                             'sqlstate', COALESCE(v_pass ->> 'sqlstate', v_pass ->> 'stop_sales_sqlstate'),
                             'retryable', COALESCE((v_pass ->> 'retryable')::boolean, false),
                             'stop_sales_failed', v_pass ? 'stop_sales_failed'));
      ELSE
        UPDATE public.payment_reconciliation_alerts a
           SET resolved_at = now()
         WHERE a.resolved_at IS NULL
           AND (a.code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE')
                OR (a.code = 'PASS_PAID_UNFULFILLED' AND (v_pass ->> 'paid_unfulfilled_count')::integer = 0)
                OR (a.code = 'PASS_MONEY_REVIEW' AND (v_pass ->> 'money_review_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE' AND (v_pass ->> 'cancel_unprocessed_active_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE_FROZEN' AND (v_pass ->> 'cancel_unprocessed_frozen_count')::integer = 0)
                OR (a.code = 'PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'processing'
                                       AND r.last_attempt_at <= now() - interval '20 minutes'))
                OR (a.code = 'PASS_REFUND_REQUEST_WAITING'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'requested'))
                OR (a.code = 'PASS_CANCEL_REQUEST_UNCONFIRMED'
                    AND EXISTS (SELECT 1 FROM public.market_pass_orders o
                                 WHERE o.id::text = a.details ->> 'payment_order_id'
                                   AND ((o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL)
                                        OR o.cancel_request_confirmed_at IS NOT NULL
                                        OR EXISTS (SELECT 1 FROM public.market_pass_orders x
                                                    WHERE x.reference_mismatch_order_id = o.id AND x.cancel_feedback_at IS NOT NULL)))));
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'PASS_HEALTH_RESULT_RECORD_FAILED %', SQLSTATE;
    END;
    PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'PASS_HEALTH_BLOCK_FAILED %', SQLSTATE;
  END;
-- [32번] 끝
  RETURN jsonb_build_object(
    'healthy', NOT (v_should_disable OR v_kakao_marker_disable),
    'backlog', v_backlog,
    'stale_count', v_stale_count,
    'manual_review_count', v_manual_count,
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_started_at', v_scheduler.last_started_at,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'kakaopay_disabled', v_should_disable OR v_kakao_marker_disable,
-- [32번] 시작
-- [32번 원래]     'payapp_disabled', v_payapp_disable
-- [32번 원래]   );
    'payapp_disabled', v_payapp_disable,
    'market_pass', v_pass
  );
-- [32번] 끝
END;
$fn_enforce_payment_reconciliation_health$;

-- 5. 재정의 ②: 재개 점검(계획 6-7) — 바탕 edbb1eb5… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.payapp_sales_resume_blockers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_payapp_sales_resume_blockers$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_scheduler_stale boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
-- [32번] 시작
  v_pass jsonb;
  v_pass_unfulfilled integer := 0;
  v_pass_money_review integer := 0;
  v_pass_cancel_active integer := 0;
  v_pass_check_failed boolean := false;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );

  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer
    INTO v_payapp_cancel_active_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

-- [32번] 시작
  -- 회원권 재개 점검(계획 6-7): 스냅숏 하위 블록만(STABLE — 표 쓰기 없음). 실패하면 막힘으로 센다(money_review_count +1).
  --   점검과 같이 이 하위 블록만 lock_timeout 2초 — 잠금 대기를 55P03 으로 끝내 아래 처리부가 잡게 한다(statement_timeout 의 57014 는 못 잡으므로).
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    v_pass := public.market_pass_health_snapshot();
    v_pass_unfulfilled := COALESCE((v_pass ->> 'paid_unfulfilled_count')::integer, 0);
    v_pass_money_review := COALESCE((v_pass ->> 'money_review_count')::integer, 0);
    v_pass_cancel_active := COALESCE((v_pass ->> 'cancel_unprocessed_active_count')::integer, 0);
  EXCEPTION WHEN OTHERS THEN
    v_pass_check_failed := true;
    v_pass_unfulfilled := 0;
    v_pass_money_review := 0;
    v_pass_cancel_active := 0;
  END;
  PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  -- resume_payment_sales 는 기존 키 4개만 읽으므로 기존 값에 회원권 수를 더한다
  v_payapp_unfulfilled_count := v_payapp_unfulfilled_count + v_pass_unfulfilled;
  v_payapp_money_review_count := v_payapp_money_review_count + v_pass_money_review + CASE WHEN v_pass_check_failed THEN 1 ELSE 0 END;
  v_payapp_cancel_active_count := v_payapp_cancel_active_count + v_pass_cancel_active;
-- [32번] 끝
  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,
    'money_review_count', v_payapp_money_review_count,
    'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
    -- 점검 작업 기록 행이 없으면 건강하다고 볼 근거가 없으므로 막는다.
    'scheduler_unhealthy', COALESCE(v_scheduler_stale OR v_scheduler.consecutive_failures >= 3, true),
-- [32번] 시작
-- [32번 원래]     'consecutive_failures', v_scheduler.consecutive_failures,
-- [32번 원래]     'last_succeeded_at', v_scheduler.last_succeeded_at
-- [32번 원래]   );
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'pass_paid_unfulfilled_count', v_pass_unfulfilled,
    'pass_money_review_count', v_pass_money_review,
    'pass_cancel_unprocessed_active_count', v_pass_cancel_active,
    'pass_check_failed', v_pass_check_failed
  );
-- [32번] 끝
END;
$fn_payapp_sales_resume_blockers$;

-- 5. 재정의 ③: 탈퇴 판정(계획 7-7) — 바탕 5515bae5… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.member_withdrawal_facts(p_user_id uuid, p_ticket_retention_agreed boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_withdrawal_facts$
DECLARE
  v_policy jsonb := public.member_withdrawal_policy();
  v_now timestamptz := now();
  v_profile public.profiles%ROWTYPE;
  v_order_ids uuid[];
  v_order_id_texts text[];
  v_order_keys text[];
  v_mul_nos text[];
  v_paid_reasons text[] := ARRAY[]::text[];
  v_had_payment boolean;
  v_has_orders boolean;
  v_in_orders integer;
  v_in_attempts integer;
  v_in_markers integer;
  v_in_webhooks integer;
  v_in_point_refunds integer;
  v_in_market_refunds integer;
  v_in_sources integer;
  v_in_alerts integer;
  v_in_jobs integer;
  v_in_total integer;
  v_open_periods jsonb := '[]'::jsonb;
  v_unverified jsonb;
  v_redaction jsonb := '[]'::jsonb;
  v_slugs text[];
  v_keywords text[];
  v_account_at timestamptz;
  v_quiet integer := public.member_withdrawal_policy_days('selfWithdrawOrderQuietDays');
  v_buffer integer := public.member_withdrawal_policy_days('withdrawRefundDeadlineBufferDays');
  v_setting_days integer := public.point_charge_refund_days();
  v_src record;
  v_order public.payment_orders%ROWTYPE;
  v_root_created timestamptz;
  v_ack_days integer;
  v_days integer;
  v_deadline timestamptz;
  v_until timestamptz;
  v_breakdown jsonb := '[]'::jsonb;
  v_total integer := 0;
  v_paid integer := 0;
  v_free integer := 0;
  v_expired integer := 0;
  v_cash integer := 0;
  v_cash_unknown boolean := false;
  v_is_paid boolean;
  v_value integer;
  v_last_activity timestamptz;
  v_quiet_until timestamptz;
  v_recent boolean;
  v_last_payment timestamptz;
  v_last_market timestamptz;
  v_last_ticket timestamptz;
  v_refund_tickets uuid[];
  v_ticket_count integer;
  v_pending_tickets integer;
  v_open_request uuid;
  v_has_request boolean;
  v_marketing_agreed boolean;
  v_self_enabled boolean;
  v_self_reasons text[] := ARRAY[]::text[];
  v_request_reasons text[] := ARRAY[]::text[];
  v_retain_tickets boolean;
-- [32번] 시작
  v_in_pass_refunds integer;
  v_in_pass_orders integer;
  v_active_passes jsonb;
  v_pass_unverified jsonb;
-- [32번] 끝
BEGIN
  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('userId', p_user_id, 'exists', false);
  END IF;

  SELECT COALESCE(array_agg(o.id), '{}'), COALESCE(array_agg(o.id::text), '{}'), COALESCE(array_agg(o.order_id), '{}')
    INTO v_order_ids, v_order_id_texts, v_order_keys
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id;
  SELECT COALESCE(array_agg(t.provider_transaction_id) FILTER (WHERE t.provider_transaction_id IS NOT NULL), '{}')
    INTO v_mul_nos
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids);
  v_has_orders := cardinality(v_order_ids) > 0
    OR EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p_user_id);
-- [32번] 시작
  -- 회원권 주문의 uuid·주문번호·mul_no 를 경보·통보 판정에 합친다(7-7). 회원권 주문·동의 행이 있으면 완전 삭제 대신 익명화(RESTRICT FK).
  SELECT v_order_id_texts || COALESCE(array_agg(o.id::text), '{}'),
         v_order_keys || COALESCE(array_agg(o.order_id), '{}'),
         v_mul_nos || COALESCE(array_agg(o.mul_no) FILTER (WHERE o.mul_no IS NOT NULL), '{}')
    INTO v_order_id_texts, v_order_keys, v_mul_nos
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id;
  v_has_orders := v_has_orders
    OR EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.user_id = p_user_id)
    OR EXISTS (SELECT 1 FROM public.market_pass_checkout_acks a WHERE a.user_id = p_user_id);
-- [32번] 끝

  -- 결제 회원(had_payment)
  IF EXISTS (
    SELECT 1 FROM public.payment_orders o
     WHERE o.user_id = p_user_id
       AND (o.status IN ('completed', 'refunded', 'cancel_pending', 'fulfillment_pending', 'confirming', 'manual_review')
            OR o.approved_at IS NOT NULL
            OR o.canceled_at IS NOT NULL
            OR EXISTS (SELECT 1 FROM public.payment_history h WHERE h.payment_order_id = o.id)
            OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t
                        WHERE t.payment_order_id = o.id
                          AND (t.paid_feedback_recorded_at IS NOT NULL OR t.admin_paid_confirmed_at IS NOT NULL
                               OR t.cancel_feedback_recorded_at IS NOT NULL OR t.partial_cancel_feedback_recorded_at IS NOT NULL)))
  ) THEN
    v_paid_reasons := v_paid_reasons || 'MONEY_ORDER'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_history h WHERE h.user_id = p_user_id AND h.amount > 0) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_HISTORY'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase') THEN
    v_paid_reasons := v_paid_reasons || 'PLAN_PURCHASE_SOURCE'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_orders o
              WHERE o.user_id = p_user_id AND o.failure_code IN ('PAYAPP_FEEDBACK_MISMATCH', 'PAYAPP_MUL_NO_CONFLICT')) THEN
    v_paid_reasons := v_paid_reasons || 'FEEDBACK_VERIFICATION_FAILED'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_admin_actions paa WHERE paa.payment_order_id = ANY (v_order_ids)) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_ADMIN_ACTION'::text;
  END IF;
-- [32번] 시작
  IF EXISTS (SELECT 1 FROM public.market_pass_orders o
              WHERE o.user_id = p_user_id
                AND (o.status IN ('completed', 'refunded', 'fulfillment_pending', 'manual_review')
                     OR o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL OR o.observed_paid_amount IS NOT NULL
                     OR o.cancel_feedback_at IS NOT NULL OR o.partial_cancel_feedback_at IS NOT NULL)) THEN
    v_paid_reasons := v_paid_reasons || 'MARKET_PASS_ORDER'::text;
  END IF;
-- [32번] 끝
  v_had_payment := cardinality(v_paid_reasons) > 0;
  v_retain_tickets := v_had_payment OR p_ticket_retention_agreed IS NOT FALSE;

  -- 진행 중(종류별)
  SELECT count(*)::integer INTO v_in_orders
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired');
  SELECT count(*)::integer INTO v_in_attempts
    FROM public.checkout_attempts a
   WHERE a.user_id = p_user_id
     AND a.status IN ('claimed', 'manual_review')
     AND ((a.payment_order_id IS NULL AND a.expires_at > v_now)
          OR EXISTS (SELECT 1 FROM public.payment_orders o
                      WHERE o.id = a.payment_order_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired')));
  SELECT count(*)::integer INTO v_in_markers
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids)
     AND ((t.cancel_feedback_recorded_at IS NOT NULL AND t.cancel_processed_at IS NULL)
          OR (t.partial_cancel_feedback_recorded_at IS NOT NULL AND t.partial_cancel_processed_at IS NULL));
  SELECT count(*)::integer INTO v_in_webhooks
    FROM public.payment_webhook_events w
   WHERE w.processing_status IN ('pending', 'failed')
     AND w.transmission_id LIKE 'payapp:%'
     AND split_part(w.transmission_id, ':', 2) = ANY (v_mul_nos);
  SELECT count(*)::integer INTO v_in_point_refunds
    FROM public.refund_requests rr
   WHERE rr.user_id = p_user_id AND rr.status IN ('pending_review', 'processing', 'retryable_failed', 'manual_review');
  SELECT count(*)::integer INTO v_in_market_refunds
    FROM public.market_refund_requests mr
   WHERE mr.user_id = p_user_id AND mr.status = 'pending';
  SELECT count(*)::integer INTO v_in_sources
    FROM public.credit_sources s
   WHERE s.user_id = p_user_id
     AND (s.status = 'pending_refund'
          OR (s.source_category = 'system_refund'
              AND COALESCE((SELECT r.root_in_progress FROM public.credit_source_paid_root(s.id) r LIMIT 1), false)));
  SELECT count(*)::integer INTO v_in_alerts
    FROM public.payment_reconciliation_alerts a
   WHERE a.resolved_at IS NULL
     AND ((a.details ->> 'payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'order_payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'orig_mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'order_id') = ANY (v_order_keys)
          OR (a.details ->> 'user_id') = p_user_id::text);
  SELECT count(*)::integer INTO v_in_jobs
    FROM public.generate_listboard_generation_jobs j
   WHERE j.user_id = p_user_id AND j.status IN ('queued', 'running');
  v_in_total := v_in_orders + v_in_attempts + v_in_markers + v_in_webhooks + v_in_point_refunds
    + v_in_market_refunds + v_in_sources + v_in_alerts + v_in_jobs;
-- [32번] 시작
  -- 회원권: 열린 환불 작업(정본 네 상태 — requested 포함)과 진행 중 주문(부여 대기·수동 확인·미처리 취소 표식)
  SELECT count(*)::integer INTO v_in_pass_refunds
    FROM public.market_pass_refund_requests r
   WHERE r.user_id = p_user_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  SELECT count(*)::integer INTO v_in_pass_orders
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND (o.status IN ('fulfillment_pending', 'manual_review')
          OR (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
          OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL));
  v_in_total := v_in_total + v_in_pass_refunds + v_in_pass_orders;
-- [32번] 끝

  -- 크레딧(원천별, 만료 순)과 환불 기간이 남은 유료 충전 건
  FOR v_src IN
    SELECT s.id, s.source_category, s.status, s.remaining_credits, s.expires_at, s.created_at, s.payment_order_id,
           r.root_source_id, r.payment_order_id AS root_order_id
      FROM public.credit_sources s
      LEFT JOIN LATERAL (SELECT x.root_source_id, x.payment_order_id FROM public.credit_source_paid_root(s.id) x LIMIT 1) r ON true
     WHERE s.user_id = p_user_id AND s.remaining_credits > 0
     ORDER BY s.expires_at NULLS LAST, s.id
  LOOP
    v_is_paid := v_src.root_source_id IS NOT NULL OR v_src.source_category = 'plan_purchase';
    IF v_src.expires_at IS NOT NULL AND v_src.expires_at <= v_now THEN
      v_expired := v_expired + v_src.remaining_credits;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', 0, 'expired_cleared', v_src.remaining_credits,
        'expires_at', v_src.expires_at, 'cash_value', NULL));
    ELSE
      v_total := v_total + v_src.remaining_credits;
      v_value := NULL;
      IF v_is_paid THEN
        v_paid := v_paid + v_src.remaining_credits;
        v_value := public.point_charge_cash_value(v_src.id, v_src.remaining_credits);
        IF v_value IS NULL THEN
          v_cash_unknown := true;
        ELSE
          v_cash := v_cash + v_value;
        END IF;
      ELSE
        v_free := v_free + v_src.remaining_credits;
      END IF;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', v_src.remaining_credits, 'expired_cleared', 0,
        'expires_at', v_src.expires_at, 'cash_value', v_value));
    END IF;

    IF v_is_paid THEN
      -- eligibility 와 같은 식: 뿌리 주문·뿌리 원천 기준, 일수 COALESCE(GREATEST(설정, 결제 전 동의), 7)
      v_order := NULL;
      SELECT * INTO v_order FROM public.payment_orders o WHERE o.id = COALESCE(v_src.root_order_id, v_src.payment_order_id);
      SELECT c.created_at INTO v_root_created FROM public.credit_sources c WHERE c.id = COALESCE(v_src.root_source_id, v_src.id);
      v_ack_days := NULL;
      SELECT a.refund_days INTO v_ack_days
        FROM public.checkout_attempts ca
        JOIN public.point_charge_checkout_acks a
          ON a.user_id = ca.user_id AND a.checkout_attempt_id = ca.checkout_attempt_id
       WHERE ca.id = v_order.checkout_attempt_id;
      v_days := COALESCE(GREATEST(v_setting_days, v_ack_days), 7);
      v_deadline := public.point_charge_refund_deadline(GREATEST(v_order.approved_at, v_root_created), v_days);
      v_until := CASE WHEN v_deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE v_deadline + make_interval(days => v_buffer) END;
      IF v_until IS NULL OR v_until > v_now THEN
        v_open_periods := v_open_periods || jsonb_build_array(jsonb_build_object(
          'sourceId', v_src.id, 'rootSourceId', COALESCE(v_src.root_source_id, v_src.id), 'paymentOrderId', v_order.id,
          'deadline', v_deadline, 'blockedUntil', v_until, 'refundDays', v_days,
          'inBuffer', v_deadline IS NOT NULL AND v_deadline <= v_now));
      END IF;
    END IF;
  END LOOP;

  -- 페이앱 요청 미확인 주문
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_unverified
    FROM public.payment_orders o
    JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND t.provider_transaction_id IS NOT NULL
     AND COALESCE(t.provider_status, '') NOT IN ('8', '16', '32');
-- [32번] 시작
  -- 회원권: 결제창 미확인 주문(충전과 같은 식), 환불 기간이 남은 기간(기한 말고 나머지 조건 충족 + blockedUntil > now — 충전과 같은 버퍼),
  --   남은 회원권(정보용)
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_pass_unverified
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND o.mul_no IS NOT NULL
     AND COALESCE(o.provider_status, '') NOT IN ('8', '16', '32');
  v_unverified := v_unverified || v_pass_unverified;
  SELECT v_open_periods || COALESCE(jsonb_agg(jsonb_build_object(
           'sourceId', x.id::text, 'rootSourceId', x.id::text, 'paymentOrderId', x.order_id,
           'deadline', x.deadline, 'blockedUntil', x.until, 'refundDays', x.days,
           'inBuffer', x.deadline IS NOT NULL AND x.deadline <= v_now, 'kind', 'market_pass') ORDER BY x.deadline, x.id), '[]'::jsonb)
    INTO v_open_periods
    FROM (SELECT g.id, g.order_id, d.deadline,
                 CASE WHEN d.deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE d.deadline + make_interval(days => v_buffer) END AS until,
                 GREATEST(o.refund_days_snapshot,
                          CASE WHEN (SELECT s.value ->> 'refundDays' FROM public.system_settings s WHERE s.key = 'market_pass_policy') ~ '^[0-9]{1,4}$'
                                    AND (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy') <= 3650
                               THEN (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy')
                               ELSE o.refund_days_snapshot END) AS days
            FROM public.market_pass_grants g
            JOIN public.market_pass_orders o ON o.id = g.order_id
            CROSS JOIN LATERAL (SELECT public.market_pass_refund_deadline(g.id) AS deadline) d
           WHERE g.user_id = p_user_id
             AND g.status = 'active'
             AND o.status = 'completed'
             AND (o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL)
             AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
             AND o.partial_cancel_feedback_at IS NULL
             AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                              WHERE r.grant_id = g.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required'))
             AND NOT EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id = g.id AND e.event_target_type = 'pass_file')) x
   WHERE x.until IS NULL OR x.until > v_now;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('workspaceSubject', g.workspace_subject, 'subjectLabel', p.subject_label,
                                               'status', g.status, 'startsAt', g.starts_at, 'endsAt', g.ends_at) ORDER BY g.starts_at), '[]'::jsonb)
    INTO v_active_passes
    FROM public.market_pass_grants g
    JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.user_id = p_user_id AND g.status IN ('active', 'refund_pending', 'held') AND g.ends_at > v_now;
-- [32번] 끝

  -- 문의
  v_slugs := ARRAY(SELECT jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionRefundCategorySlugs') = 'array'
                                                         THEN v_policy -> 'redactionRefundCategorySlugs' ELSE '[]'::jsonb END));
  v_keywords := ARRAY(SELECT k FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionAccountRequestKeywords') = 'array'
                                                                  THEN v_policy -> 'redactionAccountRequestKeywords' ELSE '[]'::jsonb END) AS k
                       WHERE btrim(k) <> '');
  -- [13번] (가) 계좌 요청 시각: 지금 답변과 답변 수정 이력(그때 회원이 보던 글·보이기 시작한 시각)을 함께 본다.
  SELECT min(x.at) INTO v_account_at
    FROM (SELECT t.responded_at AS at
            FROM public.support_tickets t
           WHERE t.user_id = p_user_id
             AND t.responded_at IS NOT NULL
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(COALESCE(t.admin_response, ''), k) > 0)
          UNION ALL
          SELECT ar.previous_shown_at
            FROM public.support_ticket_answer_revisions ar
            JOIN public.support_tickets t ON t.id = ar.ticket_id
           WHERE t.user_id = p_user_id
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(ar.previous_response, k) > 0)) x;

  SELECT count(*)::integer,
         count(*) FILTER (WHERE t.status IN ('pending', 'in_progress'))::integer,
         max(GREATEST(t.responded_at, t.response_edited_at, t.member_updated_at, t.created_at)) -- [13번] (다) 답변 수정 시각
    INTO v_ticket_count, v_pending_tickets, v_last_ticket
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id;

  SELECT COALESCE(array_agg(t.id ORDER BY t.created_at), '{}') INTO v_refund_tickets
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id
     AND (COALESCE(t.category_snapshot ->> 'slug', (SELECT c.slug FROM public.support_ticket_categories c WHERE c.id = t.category_id)) = ANY (v_slugs)
          OR EXISTS (SELECT 1 FROM public.market_refund_requests mr WHERE mr.support_ticket_id = t.id));

  -- 가림 확인 필요(확인 뒤 회원이 고쳤거나 답변이 달렸으면 다시 필요)
  IF v_retain_tickets THEN
    WITH tk AS (
      SELECT t.*,
             (t.id = ANY (v_refund_tickets)) AS refund_related,
             (v_account_at IS NOT NULL AND (t.created_at > v_account_at OR t.member_updated_at > v_account_at)) AS after_account,
             (t.redaction_reviewed_at IS NOT NULL
              AND t.redaction_reviewed_at >= COALESCE(GREATEST(t.member_updated_at, t.responded_at, t.response_edited_at), '-infinity'::timestamptz)) AS reviewed -- [13번] 수정 시각
        FROM public.support_tickets t
       WHERE t.user_id = p_user_id
    ), items AS (
      SELECT 'support_ticket'::text AS kind, tk.id, tk.created_at,
             left(regexp_replace(tk.subject, '\s+', ' ', 'g'), 30) AS preview,
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(tk.subject) OR public.member_text_has_long_number(tk.message)
                         OR public.member_text_has_long_number(tk.admin_response) THEN 'LONG_NUMBER' END], NULL) AS reasons
        FROM tk
       WHERE NOT tk.reviewed
      UNION ALL
      SELECT 'support_ticket_revision', rv.id, rv.created_at,
             left(regexp_replace(COALESCE(rv.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(rv.subject) OR public.member_text_has_long_number(rv.message) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_revisions rv
        JOIN tk ON tk.id = rv.ticket_id
       WHERE rv.redaction_reviewed_at IS NULL
      -- [13번] (나) 답변 수정 이력: 부모 문의의 환불 관련·계좌 요청 뒤, 이전 답변·수정 사유의 긴 숫자
      UNION ALL
      SELECT 'support_ticket_answer_revision', ar.id, ar.created_at,
             left(regexp_replace(COALESCE(tk.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(ar.previous_response) OR public.member_text_has_long_number(ar.reason) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_answer_revisions ar
        JOIN tk ON tk.id = ar.ticket_id
       WHERE ar.redaction_reviewed_at IS NULL
      UNION ALL
      SELECT 'refund_request', rr.id, rr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.refund_requests rr
       WHERE v_had_payment
         AND rr.user_id = p_user_id
         AND (rr.redaction_reviewed_at IS NULL OR rr.redaction_reviewed_at < rr.updated_at)
         AND (public.member_text_has_long_number(rr.reason) OR public.member_text_has_long_number(rr.admin_note)
              OR public.member_text_has_long_number(rr.member_reject_reason)) -- [16번] 회원에게 보낸 거절 사유
      UNION ALL
      SELECT 'market_refund_request', mr.id, mr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.market_refund_requests mr
       WHERE v_had_payment
         AND mr.user_id = p_user_id
         AND (mr.redaction_reviewed_at IS NULL OR mr.redaction_reviewed_at < mr.updated_at)
         AND (public.member_text_has_long_number(mr.reason) OR public.member_text_has_long_number(mr.admin_note))
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object('kind', i.kind, 'id', i.id, 'preview', i.preview, 'reasons', to_jsonb(i.reasons))
                              ORDER BY i.created_at, i.id), '[]'::jsonb)
      INTO v_redaction
      FROM items i
     WHERE cardinality(i.reasons) > 0;
  END IF;

  -- 사건 시각
  SELECT GREATEST(max(o.created_at), max(o.approved_at), max(o.canceled_at),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at))
    INTO v_last_activity
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_activity IS NULL THEN
    SELECT max(a.created_at) INTO v_last_activity FROM public.checkout_attempts a WHERE a.user_id = p_user_id;
  END IF;
  v_quiet_until := CASE WHEN v_last_activity IS NULL THEN NULL
                        WHEN v_quiet IS NULL THEN 'infinity'::timestamptz
                        ELSE v_last_activity + make_interval(days => v_quiet) END;
  v_recent := v_quiet_until IS NOT NULL AND v_quiet_until > v_now;

  SELECT GREATEST(max(o.approved_at), max(o.canceled_at),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at),
                  (SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
    INTO v_last_payment
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_payment IS NULL THEN
    SELECT GREATEST((SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                    (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
      INTO v_last_payment;
  END IF;
  SELECT GREATEST((SELECT max(mo.created_at) FROM public.market_purchase_orders mo WHERE mo.user_id = p_user_id),
                  (SELECT max(mr.processed_at) FROM public.market_refund_requests mr WHERE mr.user_id = p_user_id))
    INTO v_last_market;

  -- 요청·마케팅·스위치
  SELECT r.id INTO v_open_request FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id AND r.status = 'pending';
  v_has_request := EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id);
  SELECT c.agreed INTO v_marketing_agreed
    FROM public.user_consents c
    JOIN public.signup_consent_items i ON i.id = c.item_id
   WHERE c.user_id = p_user_id
     AND i.key = (v_policy ->> 'marketingConsentItemKey')
   ORDER BY c.seq DESC
   LIMIT 1;
  v_self_enabled := COALESCE((v_policy -> 'selfAnonymizeEnabled') = 'true'::jsonb, false);

  -- 스스로 익명화·결제 회원 탈퇴 요청 가능 여부와 이유
  IF v_profile.is_admin IS TRUE THEN
    v_self_reasons := v_self_reasons || 'ADMIN'::text;
    v_request_reasons := v_request_reasons || 'ADMIN'::text;
  END IF;
  IF v_profile.withdrawn_at IS NOT NULL THEN
    v_self_reasons := v_self_reasons || 'WITHDRAWN'::text;
    v_request_reasons := v_request_reasons || 'WITHDRAWN'::text;
  END IF;
  IF NOT v_self_enabled THEN
    v_self_reasons := v_self_reasons || 'DISABLED'::text;
    v_request_reasons := v_request_reasons || 'DISABLED'::text;
  END IF;
  IF v_had_payment THEN
    v_self_reasons := v_self_reasons || 'PAYER'::text;
  ELSE
    v_request_reasons := v_request_reasons || 'NOT_PAYER'::text;
  END IF;
  IF v_in_total > 0 THEN
    v_self_reasons := v_self_reasons || 'IN_PROGRESS'::text;
    v_request_reasons := v_request_reasons || 'IN_PROGRESS'::text;
  END IF;
  IF jsonb_array_length(v_open_periods) > 0 THEN
    v_self_reasons := v_self_reasons || 'REFUND_PERIOD_OPEN'::text;
    v_request_reasons := v_request_reasons || 'REFUND_PERIOD_OPEN'::text;
  END IF;
  IF jsonb_array_length(v_unverified) > 0 THEN
    v_self_reasons := v_self_reasons || 'PROVIDER_UNVERIFIED'::text;
  END IF;
  IF jsonb_array_length(v_redaction) > 0 THEN
    v_self_reasons := v_self_reasons || 'REDACTION_REQUIRED'::text;
  END IF;
  IF v_recent THEN
    v_self_reasons := v_self_reasons || 'RECENT_PAYMENT_ACTIVITY'::text;
  END IF;
  IF v_open_request IS NOT NULL THEN
    v_request_reasons := v_request_reasons || 'REQUEST_PENDING'::text;
  END IF;
  -- 원 환산을 계산할 수 없는 유료 원천(주문 없는 옛 plan_purchase 등): 화면에서는 받지 않고 대표가 결제 내역으로 금액을 확인해 처리한다.
  IF v_cash_unknown THEN
    v_self_reasons := v_self_reasons || 'CASH_VALUE_UNKNOWN'::text;
    v_request_reasons := v_request_reasons || 'CASH_VALUE_UNKNOWN'::text;
  END IF;

  RETURN jsonb_build_object(
    'userId', p_user_id,
    'exists', true,
    'isAdmin', v_profile.is_admin IS TRUE,
    'withdrawnAt', v_profile.withdrawn_at,
    'provider', v_profile.provider,
    'hadPayment', v_had_payment,
    'hadPaymentReasons', to_jsonb(v_paid_reasons),
    'hasOrdersOrAttempts', v_has_orders,
    'hasRequestHistory', v_has_request,
    'openRequestId', v_open_request,
    'ticketCount', v_ticket_count,
    'pendingTicketCount', v_pending_tickets,
    'ticketRetentionAgreed', p_ticket_retention_agreed,
-- [32번] 시작
-- [32번 원래]     'inProgress', jsonb_build_object(
-- [32번 원래]       'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
-- [32번 원래]       'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
-- [32번 원래]       'alerts', v_in_alerts, 'generationJobs', v_in_jobs),
    'inProgress', jsonb_build_object(
      'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
      'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
      'alerts', v_in_alerts, 'generationJobs', v_in_jobs, 'passRefunds', v_in_pass_refunds, 'passOrders', v_in_pass_orders),
    'activePasses', v_active_passes,
-- [32번] 끝
    'inProgressTotal', v_in_total,
    'refundPeriodOpen', v_open_periods,
    'providerUnverified', v_unverified,
    'redactionRequired', v_redaction,
    'refundTicketIds', to_jsonb(v_refund_tickets),
    'lastPaymentActivityAt', v_last_activity,
    'quietUntil', v_quiet_until,
    'lastPaymentEventAt', v_last_payment,
    'lastMarketEventAt', v_last_market,
    'lastTicketEventAt', v_last_ticket,
    'balance', jsonb_build_object(
      'spendable', (public.get_credit_balance_snapshot(p_user_id) ->> 'spendable_balance')::integer,
      'forfeitTotal', v_total, 'forfeitPaid', v_paid, 'forfeitFree', v_free, 'expired', v_expired,
      'paidCashValue', v_cash, 'paidCashValueUnknown', v_cash_unknown, 'breakdown', v_breakdown),
    'marketingAgreed', COALESCE(v_marketing_agreed, false),
    'selfAnonymizeEnabled', v_self_enabled,
    'fullDeleteAllowed', v_profile.is_admin IS NOT TRUE AND v_profile.withdrawn_at IS NULL AND NOT v_had_payment
                         AND NOT v_has_orders AND NOT v_has_request
                         AND (v_ticket_count = 0 OR p_ticket_retention_agreed IS FALSE),
    'selfAllowed', cardinality(v_self_reasons) = 0,
    'selfReasons', to_jsonb(v_self_reasons),
    'requestAllowed', cardinality(v_request_reasons) = 0,
    'requestReasons', to_jsonb(v_request_reasons)
  );
END;
$fn_member_withdrawal_facts$;

-- 6. 함수 실행 권한: 스냅숏은 소유자(postgres)만, 보고서·관리자 목록은 service_role 만, 회원 결제 내역만 authenticated(4-2 예외 하나) ----------
--   재정의 세 함수는 CREATE OR REPLACE 가 권한·성질을 그대로 둔다(VERIFY 가 바탕 값과 대조).
REVOKE ALL ON FUNCTION
  public.market_pass_health_snapshot(), public.report_market_pass_lines(timestamptz, timestamptz),
  public.get_my_market_pass_payments(), public.list_market_pass_admin(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_market_pass_lines(timestamptz, timestamptz), public.list_market_pass_admin(jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_my_market_pass_payments() TO authenticated, service_role;

-- 7. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_payment_hooks$
DECLARE
  -- {서명, 이 파일의 지문, provolatile:prosecdef:proacl}
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', '1b54b9575e194b64c9ae4f22f3eae369', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.get_my_market_pass_payments()', 'c2e3f822c33b931d9dffeea9788be835', 's:true:{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}'],
    ARRAY['public.list_market_pass_admin(jsonb)', '2f614ec44a234e1897a02d4a44725d88', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.market_pass_health_snapshot()', '2e7f820434bec35084f9cdbc5c6f9729', 's:true:{postgres=X/postgres}'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', 'cebbff01644aa16ccf81468687d2c9d7', 's:false:{postgres=X/postgres}'],
    ARRAY['public.payapp_sales_resume_blockers()', '02bb9d8204fac54b8cb5c2c9e3506553', 's:true:{postgres=X/postgres}'],
    ARRAY['public.report_market_pass_lines(timestamp with time zone,timestamp with time zone)', '29bbffcba7f4c8006b1ac35e1690452c', 's:true:{postgres=X/postgres,service_role=X/postgres}']
  ];
  -- 재정의 함수: {서명, 바탕 지문} — 표지 구역을 걷어 낸 글이 바탕과 같아야 한다
  v_base text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', 'e563ade9c072b09e26844b655e918755'],
    ARRAY['public.payapp_sales_resume_blockers()', 'edbb1eb553719198ffa9f9bc0d3aca4c'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7']
  ];
  v_proc record;
  v_restored text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT md5(pg_get_functiondef(p.oid)) AS md5, p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text AS props,
           p.proconfig::text AS config
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.props IS DISTINCT FROM v_fn[i][3] OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}' THEN
      RAISE EXCEPTION 'VERIFY: % properties (%)', v_fn[i][1], v_proc.props;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 표지 구역 대조: ⑴ '-- [32번 원래] ' 접두어를 벗긴 줄은 남기고 ⑵ 구역의 나머지 줄을 지우고 ⑶ 표지 줄을 지운 글 = 바탕
  FOR i IN 1 .. array_length(v_base, 1) LOOP
    SELECT string_agg(CASE WHEN l.line LIKE '-- [32번 원래] %' THEN substr(l.line, char_length('-- [32번 원래] ') + 1) ELSE l.line END, E'\n' ORDER BY l.n)
      INTO v_restored
      FROM (SELECT s.line, s.n,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 시작' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS starts,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 끝' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS ends
              FROM regexp_split_to_table(pg_get_functiondef(to_regprocedure(v_base[i][1])), E'\n') WITH ORDINALITY AS s(line, n)) l
     WHERE btrim(l.line) NOT IN ('-- [32번] 시작', '-- [32번] 끝')
       AND (l.starts = l.ends OR l.line LIKE '-- [32번 원래] %');
    IF md5(v_restored) IS DISTINCT FROM v_base[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % does not reduce to the baseline (%)', v_base[i][1], md5(v_restored);
    END IF;
  END LOOP;
  -- 스냅숏은 쓰지 않는다(STABLE 재개 점검 안에서도 부름 — 계약 시험 ㉙ 과 같은 확인)
  IF (SELECT p.prosrc FROM pg_proc p WHERE p.oid = 'public.market_pass_health_snapshot()'::regprocedure) ~* '\m(insert|update|delete)\M' THEN
    RAISE EXCEPTION 'VERIFY: market_pass_health_snapshot writes';
  END IF;
  -- 격리 블록 안 lock_timeout 2초(계획 6-7)
  IF strpos(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure), 'PERFORM set_config(''lock_timeout'', ''2s'', true);') = 0 THEN
    RAISE EXCEPTION 'VERIFY: enforce lock_timeout block';
  END IF;
  -- 지금 점검이 오류 없이 돈다(읽기만 — 재개 점검과 스냅숏)
  PERFORM public.payapp_sales_resume_blockers();
  PERFORM public.market_pass_health_snapshot();
END;
$verify_market_pass_payment_hooks$;
