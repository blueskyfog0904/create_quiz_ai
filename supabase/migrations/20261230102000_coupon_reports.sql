-- 30번 묶음 M3: 쿠폰 계통 보고 — 계통 도우미 2개·탈퇴 회원 현금 정산용 계통 나눔 1개, 보고 함수 2개 재정의(계획 docs/plan-bundle30-coupon.md 5-0·6-3·6-4·6-6).
-- 기존 표는 잠그지 않는다(함수 재정의만 — 계획 8-1). 재정의는 모두 키·줄 추가만이라 옛 코드가 그대로 돈다.
--   report_credit_flow(3a630c89… → 새 값): 지급·만료 줄에서 '뿌리가 쿠폰인 system_refund' 를 coupon_reissue 로 따로 묶고, 쿠폰 회수 줄 coupon_revoke
--     (원장 resource_type 'coupon_revoke' 음수 행 — 0건이면 줄 없음, 크레딧은 다른 회수 줄처럼 양수)와 잔액 키 coupon(미사용 쿠폰 크레딧, Q9)을 더한다.
--     자료 사용·자료 환불·탈퇴 소멸 줄은 나누지 않는다(Q13). revoke_count_mismatch 는 그대로(쿠폰 회수는 resource_type 이 있어 세지 않음).
--   report_market_daily(2fcea147… → 새 값): purchases[과목][종류]·refunds[과목] 에 couponC(쿠폰 계통 몫)를 더한다. 환불 couponC 는 restored + reissued
--     (미지급 unrecovered 는 뺀다 — 같은 함수의 환불 c 가 approved_refund_credits = 복구 + 재지급이므로).
--   두 함수의 서명·SECURITY INVOKER·STABLE·search_path·실행 권한(postgres·service_role)은 그대로(VERIFY 가 대조).
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다(계약 시험이 이 글로 지문을 다시 잰다). 본문에 [30번] 표시 주석을 넣지 않는다.
-- 원천 id 식은 운영 market_refund_allocate(5987e703…)와 같게 NULLIF(COALESCE(e->>'source_id', e->>'sourceId'), '')::uuid(두 키 모두).
-- 되돌리기: supabase/rollback/20261230102000_coupon_reports_down.sql(두 보고 함수를 바탕 정의로 — 언제든 안전).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_coupon_reports$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-03 운영)}
  v_fn text[][] := ARRAY[
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', '3a630c89da13d32af5bab179d550369c'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2fcea147de00247be1a9043335a2cd51']
  ];
  -- 기대는 함수(계통·환불 배정·현금 정산 기록의 모양 — 2026-12-03 운영)
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_allocate(uuid,integer,uuid[])', '5987e703f9e4be0410f44a97e0cff826'],
    ARRAY['public.market_refund_settle(uuid,uuid,jsonb,text)', '7682e64882413f0d31a943e3c515a492'],
    ARRAY['public.settle_market_refund_by_owner(uuid,uuid,jsonb,text,integer)', '2ac88461650e13da79673e362ba0e677'],
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.credit_source_reissued_descendants(uuid)', '164afc1ffe5c0d643efefa39fd3d9bcf'],
    ARRAY['public.credit_source_paid_root(uuid)', '8e2c5a70f1892764039711586ae74a4d'],
    ARRAY['public.report_credit_usage_value(timestamp with time zone,timestamp with time zone)', '7c756ce16be85b5e869be58798636e6b'],
    ARRAY['public.add_withdrawn_member_event(uuid,uuid,text,uuid,jsonb)', 'af7f372c04cc9669473aecc6551f64f8']
  ];
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % missing or overloaded', v_fn[i][1];
    END IF;
    IF md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_fn[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 앞 파일(M2) 적용됨, 이 파일 미적용
  IF to_regclass('public.coupon_redemptions') IS NULL OR to_regprocedure('public.redeem_coupon(uuid,text,uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20261230101000) not applied';
  END IF;
  FOREACH v_name IN ARRAY ARRAY['credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  -- 현금 정산 기록 표는 postgres 만 읽는다(그래서 계통 나눔 함수는 SECURITY DEFINER — 계획 6-6), 재지급 연결 표는 서비스 키가 읽는다(계통 도우미는 INVOKER)
  IF (SELECT c.relacl::text FROM pg_class c WHERE c.oid = 'public.withdrawn_member_record_events'::regclass) IS DISTINCT FROM '{postgres=arwdDxtm/postgres}'
     OR NOT has_table_privilege('service_role', 'public.market_refund_reissued_sources', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.credit_sources', 'SELECT') THEN
    RAISE EXCEPTION 'PRECHECK: table privileges changed';
  END IF;
END;
$precheck_coupon_reports$;

-- 1. 계통 도우미 ---------------------------------------------------------------------------------------------------
-- 1-1. 재지급 연결(market_refund_reissued_sources: source_id → original_source_id)을 위로 최대 20단계 따라가 맨 위 원천의 분류.
--   연결이 없으면 자기 분류. 위쪽 원천 행이 이미 지워졌으면(끊긴 연결 — original_source_id 에는 FK 가 없다) 마지막으로 찾은(존재하는) 원천의 분류.
--   시작 원천 자체가 없으면 NULL. 보고 함수(INVOKER)가 service_role 로 부르므로 실행 권한은 postgres·service_role.
CREATE OR REPLACE FUNCTION public.credit_source_origin_category(p_source_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_credit_source_origin_category$
DECLARE
  v_category text;
  v_current uuid := p_source_id;
  v_parent uuid;
  v_parent_category text;
  v_depth integer := 0;
BEGIN
  SELECT s.source_category INTO v_category FROM public.credit_sources s WHERE s.id = p_source_id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  WHILE v_depth < 20 LOOP
    SELECT l.original_source_id INTO v_parent FROM public.market_refund_reissued_sources l WHERE l.source_id = v_current;
    EXIT WHEN NOT FOUND OR v_parent IS NULL;
    SELECT s.source_category INTO v_parent_category FROM public.credit_sources s WHERE s.id = v_parent;
    EXIT WHEN NOT FOUND;
    v_category := v_parent_category;
    v_current := v_parent;
    v_depth := v_depth + 1;
  END LOOP;
  RETURN v_category;
END;
$fn_credit_source_origin_category$;

-- 1-2. 한 회원의 쿠폰 계통 원천(쿠폰 원천 + 뿌리가 쿠폰인 재지급 원천)과 그 쿠폰 id(맨 위 쿠폰 원천의 수령 행 — 못 찾으면 NULL).
--   회원 크레딧 화면·관리자 회원 상세가 서버에서 서비스 키로 부른다(재지급 연결 표는 회원 세션으로 읽을 수 없다). 회원 id 는 서버가 세션에서 넣는다.
CREATE OR REPLACE FUNCTION public.list_coupon_lineage_sources(p_user_id uuid)
 RETURNS TABLE(source_id uuid, coupon_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_coupon_lineage_sources$
  WITH RECURSIVE up(start_id, cur_id, depth) AS (
    SELECT s.id, s.id, 0
      FROM public.credit_sources s
     WHERE s.user_id = p_user_id AND s.source_category IN ('coupon', 'system_refund')
    UNION ALL
    SELECT u.start_id, l.original_source_id, u.depth + 1
      FROM up u
      JOIN public.market_refund_reissued_sources l ON l.source_id = u.cur_id
      JOIN public.credit_sources p ON p.id = l.original_source_id
     WHERE u.depth < 20
  ), top AS (
    SELECT DISTINCT ON (u.start_id) u.start_id, u.cur_id
      FROM up u
     ORDER BY u.start_id, u.depth DESC
  )
  SELECT t.start_id, r.coupon_id
    FROM top t
    JOIN public.credit_sources s ON s.id = t.cur_id
    LEFT JOIN public.coupon_redemptions r ON r.credit_source_id = t.cur_id
   WHERE s.source_category = 'coupon'
$fn_list_coupon_lineage_sources$;

-- 2. 탈퇴한 결제 회원 자료 주문의 현금 정산 양식용 계통 나눔(계획 6-6). 기존 DB 함수는 바꾸지 않는다.
--   계통: paid = 뿌리 plan_purchase, coupon = 뿌리 coupon, otherFree = 그 밖의 무상(admin_grant·bonus·legacy_unknown·연결 없는 system_refund),
--   unknown = 원천 id 가 없거나 원천 행이 없는 몫. 계통마다 {consumed, refunded, remaining}(remaining 합 = charged − committed 가 되게 unknown 에 차이를 더함).
--   현금 정산 기록 표(withdrawn_member_record_events)가 postgres 만 읽으므로 SECURITY DEFINER, 실행은 service_role 만.
CREATE OR REPLACE FUNCTION public.market_order_credit_origin_split(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_order_credit_origin_split$
DECLARE
  v_order record;
  v_c_paid bigint;
  v_c_coupon bigint;
  v_c_other bigint;
  v_c_unknown bigint;
  v_r_paid bigint;
  v_r_coupon bigint;
  v_r_other bigint;
  v_r_unknown bigint;
  v_known_taken bigint;
  v_left_paid bigint;
  v_left_coupon bigint;
  v_left_other bigint;
  v_left_unknown bigint;
  v_prior_count integer;
  v_prior_won bigint;
BEGIN
  SELECT o.charged_credits, o.refund_committed_credits, o.credit_consumptions INTO v_order
    FROM public.market_purchase_orders o WHERE o.id = p_order_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MARKET_ORDER_NOT_FOUND';
  END IF;

  -- 쓴 몫: 주문의 원천별 차감(credit_consumptions)을 계통으로
  SELECT COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'paid'), 0), COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'coupon'), 0),
         COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'otherFree'), 0), COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'unknown'), 0)
    INTO v_c_paid, v_c_coupon, v_c_other, v_c_unknown
    FROM (SELECT COALESCE((e ->> 'amount')::integer, 0) AS amount,
                 CASE WHEN k.category IS NULL THEN 'unknown' WHEN k.category = 'plan_purchase' THEN 'paid'
                      WHEN k.category = 'coupon' THEN 'coupon' ELSE 'otherFree' END AS bucket
            FROM jsonb_array_elements(CASE WHEN jsonb_typeof(v_order.credit_consumptions) = 'array' THEN v_order.credit_consumptions ELSE '[]'::jsonb END) e
            CROSS JOIN LATERAL (SELECT public.credit_source_origin_category(NULLIF(COALESCE(e ->> 'source_id', e ->> 'sourceId'), '')::uuid) AS category) k) t;

  -- 이미 환불된 몫: 승인된 자료 환불 요청의 배정 항목 taken(복구·재지급·미지급 — market_refund_allocate 의 prior 와 같은 조건)을 계통으로.
  --   원천 id 가 없는 항목과 배정 도입 전 옛 요청 몫(committed − 원천 id 가 있는 taken 합)은 unknown.
  SELECT COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'paid'), 0), COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'coupon'), 0),
         COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'otherFree'), 0), COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'unknown'), 0),
         COALESCE(sum(t.taken), 0)
    INTO v_r_paid, v_r_coupon, v_r_other, v_r_unknown, v_known_taken
    FROM (SELECT COALESCE((x ->> 'taken')::integer, 0) AS taken,
                 CASE WHEN k.category IS NULL THEN 'unknown' WHEN k.category = 'plan_purchase' THEN 'paid'
                      WHEN k.category = 'coupon' THEN 'coupon' ELSE 'otherFree' END AS bucket
            FROM public.market_refund_requests r
            CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
            CROSS JOIN LATERAL (SELECT public.credit_source_origin_category(NULLIF(x ->> 'source_id', '')::uuid) AS category) k
           WHERE r.order_id = p_order_id AND r.status = 'approved' AND NULLIF(x ->> 'source_id', '') IS NOT NULL) t;
  v_r_unknown := v_r_unknown + GREATEST(v_order.refund_committed_credits - v_known_taken, 0);

  v_left_paid := GREATEST(v_c_paid - v_r_paid, 0);
  v_left_coupon := GREATEST(v_c_coupon - v_r_coupon, 0);
  v_left_other := GREATEST(v_c_other - v_r_other, 0);
  v_left_unknown := GREATEST(v_c_unknown - v_r_unknown, 0);
  v_left_unknown := v_left_unknown
    + GREATEST(v_order.charged_credits - v_order.refund_committed_credits - (v_left_paid + v_left_coupon + v_left_other + v_left_unknown), 0);

  -- 같은 주문에 앞서 남긴 현금 정산 기록(원)
  SELECT count(*), COALESCE(sum(CASE WHEN jsonb_typeof(w.details -> 'amount_won') = 'number' THEN (w.details ->> 'amount_won')::numeric ELSE 0 END), 0)::bigint
    INTO v_prior_count, v_prior_won
    FROM public.withdrawn_member_record_events w
   WHERE w.kind = 'market_cash_refund' AND w.ref_id = p_order_id;

  RETURN jsonb_build_object(
    'paid', jsonb_build_object('consumed', v_c_paid, 'refunded', v_r_paid, 'remaining', v_left_paid),
    'coupon', jsonb_build_object('consumed', v_c_coupon, 'refunded', v_r_coupon, 'remaining', v_left_coupon),
    'otherFree', jsonb_build_object('consumed', v_c_other, 'refunded', v_r_other, 'remaining', v_left_other),
    'unknown', jsonb_build_object('consumed', v_c_unknown, 'refunded', v_r_unknown, 'remaining', v_left_unknown),
    'chargedCredits', v_order.charged_credits,
    'committedCredits', v_order.refund_committed_credits,
    'priorCashRefunds', jsonb_build_object('count', v_prior_count, 'amountWon', v_prior_won));
END;
$fn_market_order_credit_origin_split$;

-- 3. 보고 함수 재정의(서명 그대로 — CREATE OR REPLACE 라 실행 권한은 그대로 남는다). 본문은 운영 정의(2026-12-03 pg_get_functiondef)에서 바꾼 곳만 다르다.
CREATE OR REPLACE FUNCTION public.report_credit_flow(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_credit_flow$
DECLARE
  v_lines jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_balance jsonb;
  v_ledger_usage bigint;
  v_order_usage bigint;
  v_alloc_reissued bigint;
  v_linked_reissued bigint;
  v_audit_revokes bigint;
  v_ledger_revokes bigint;
  v_generation bigint;
  v_revoke_credits bigint;
  v_withdraw_cleared bigint;
  v_expire_to timestamptz := LEAST(p_to, now());
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '366 days' THEN
    RAISE EXCEPTION 'SALES_REPORT_PERIOD_INVALID';
  END IF;

  -- 지급(출처 initial_credits, 분류별 — 뿌리가 쿠폰인 자료 환불 재지급은 coupon_reissue 로 따로)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'grant', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT c.source_category, count(*) AS n, sum(c.initial_credits) AS credits
              FROM (SELECT CASE WHEN s.source_category <> 'system_refund' THEN s.source_category
                                WHEN public.credit_source_origin_category(s.id) = 'coupon' THEN 'coupon_reissue'
                                ELSE s.source_category END AS source_category,
                           s.initial_credits
                      FROM public.credit_sources s WHERE s.created_at >= p_from AND s.created_at < p_to) c
             GROUP BY c.source_category) g), '[]'::jsonb);

  -- 자료 환불(승인, 처리 시각): 새 방식은 allocated_items 의 restored·reissued·unrecovered, 옛 방식(나눔 없음)은 approved_refund_credits
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', g.line, 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.line, g.workspace_subject)
      FROM (
        SELECT v.line, r.workspace_subject, count(DISTINCT r.id) AS n, sum(v.credits) AS credits
          FROM public.market_refund_requests r
          CROSS JOIN LATERAL jsonb_array_elements(r.allocated_items) x
          CROSS JOIN LATERAL (VALUES ('market_refund_restored', COALESCE((x ->> 'restored')::integer, 0)),
                                     ('market_refund_reissued', COALESCE((x ->> 'reissued')::integer, 0)),
                                     ('market_refund_unrecovered', COALESCE((x ->> 'unrecovered')::integer, 0))) v(line, credits)
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND jsonb_typeof(r.allocated_items) = 'array' AND jsonb_array_length(r.allocated_items) > 0
         GROUP BY v.line, r.workspace_subject
        HAVING sum(v.credits) <> 0
        UNION ALL
        SELECT 'market_refund_legacy', r.workspace_subject, count(*), sum(COALESCE(r.approved_refund_credits, 0))
          FROM public.market_refund_requests r
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND (r.allocated_items IS NULL OR jsonb_typeof(r.allocated_items) <> 'array' OR jsonb_array_length(r.allocated_items) = 0)
         GROUP BY r.workspace_subject) g), '[]'::jsonb);

  -- 자료 구매 사용: 원장 기준 합계 + 주문 표(실패 제외) 과목·구매 방식 나눔 + 차이
  SELECT COALESCE(sum(-t.amount), 0) INTO v_ledger_usage
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_ledger', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', v_ledger_usage));
  SELECT COALESCE(sum(o.charged_credits), 0) INTO v_order_usage
    FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to;
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'market_usage_order', 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', g.purchase_type,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.workspace_subject, g.purchase_type)
      FROM (SELECT o.workspace_subject, o.purchase_type, count(*) AS n, sum(o.charged_credits) AS credits
              FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to
             GROUP BY o.workspace_subject, o.purchase_type) g), '[]'::jsonb);
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_without_order', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_ledger_usage - v_order_usage));

  -- 충전 환불 회수(원장 refund_request 음수 행 = 실제 회수량, 자동·수동 모두), 원천 분류별
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'charge_refund_recovered', 'category', g.category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.category)
      FROM (SELECT COALESCE(s.source_category, 'unknown_source') AS category, count(*) AS n, sum(-t.amount) AS credits
              FROM public.credit_transactions t LEFT JOIN public.credit_sources s ON s.id = t.source_id
             WHERE t.type = 'refund' AND t.resource_type = 'refund_request' AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to
             GROUP BY 1) g), '[]'::jsonb);

  -- 관리자 회수(작업 기록 credit_revoke), 원장 회수 행 수와 대조
  SELECT count(*), COALESCE(sum(a.amount), 0) INTO v_audit_revokes, v_revoke_credits
    FROM public.admin_audit_log a WHERE a.action = 'credit_revoke' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'admin_revoke', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', v_audit_revokes, 'credits', v_revoke_credits));
  SELECT count(*) INTO v_ledger_revokes
    FROM public.credit_transactions t
   WHERE t.type = 'refund' AND t.resource_type IS NULL AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to;

  -- 쿠폰 회수(원장 resource_type 'coupon_revoke' 음수 행 = 실제 회수량). 0건이면 줄을 넣지 않는다.
  v_lines := v_lines || COALESCE((
    SELECT jsonb_build_array(jsonb_build_object('line', 'coupon_revoke', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
                                                'count', count(*), 'credits', sum(-t.amount)))
      FROM public.credit_transactions t
     WHERE t.type = 'refund' AND t.resource_type = 'coupon_revoke' AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to
    HAVING count(*) > 0), '[]'::jsonb);

  -- 만료 소멸: 만료 시점 잔량 = 지금 잔량 + 수동 충전 환불이 정리한 만료분(payment_admin_actions.details.sources[].expired_cleared)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'expired', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT o.source_category, count(*) FILTER (WHERE s.remaining_credits + COALESCE(c.cleared, 0) > 0) AS n,
                   sum(s.remaining_credits + COALESCE(c.cleared, 0)) AS credits
              FROM public.credit_sources s
              LEFT JOIN LATERAL (
                SELECT sum(COALESCE((x ->> 'expired_cleared')::integer, 0)) AS cleared
                  FROM public.payment_admin_actions a
                  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(a.details -> 'sources') = 'array' THEN a.details -> 'sources' ELSE '[]'::jsonb END) x
                 WHERE a.action = 'manual_refund_completed' AND x ->> 'source_id' = s.id::text) c ON true
              CROSS JOIN LATERAL (
                SELECT CASE WHEN s.source_category <> 'system_refund' THEN s.source_category
                            WHEN public.credit_source_origin_category(s.id) = 'coupon' THEN 'coupon_reissue'
                            ELSE s.source_category END AS source_category) o
             WHERE s.expires_at >= p_from AND s.expires_at < v_expire_to
             GROUP BY o.source_category
            HAVING sum(s.remaining_credits + COALESCE(c.cleared, 0)) > 0) g), '[]'::jsonb);

  -- 탈퇴 때 정리된 만료 잔량(탈퇴 처리 시각 기준)
  SELECT COALESCE(sum(COALESCE((a.details ->> 'expired_cleared')::integer, 0)), 0) INTO v_withdraw_cleared
    FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_expired_cleared', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to
                AND COALESCE((a.details ->> 'expired_cleared')::integer, 0) > 0),
    'credits', v_withdraw_cleared));

  -- 탈퇴 소멸(원장 withdrawal_forfeit, 음수 행)
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_forfeit', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'withdrawal_forfeit' AND t.amount <> 0 AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', (SELECT COALESCE(sum(-t.amount), 0) FROM public.credit_transactions t
                 WHERE t.type = 'withdrawal_forfeit' AND t.created_at >= p_from AND t.created_at < p_to)));

  -- 생성 기능 사용(자료 구매 외 consume — 꺼진 기능)
  SELECT COALESCE(sum(-t.amount), 0) INTO v_generation
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND (t.resource_type IS NULL OR t.resource_type NOT LIKE 'market_purchase%') AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'generation_usage', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_generation));

  -- 잔액(부르는 시각)
  SELECT jsonb_build_object(
           'active', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'active'), 0),
           'pendingRefund', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'pending_refund'), 0),
           'coupon', COALESCE(sum(s.remaining_credits) FILTER (
             WHERE s.status = 'active'
               AND CASE WHEN s.source_category = 'coupon' THEN true
                        WHEN s.source_category = 'system_refund' THEN public.credit_source_origin_category(s.id) = 'coupon'
                        ELSE false END), 0),
           'at', now())
    INTO v_balance
    FROM public.credit_sources s
   WHERE s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now());

  -- 대조 경고
  SELECT COALESCE(sum(COALESCE((x ->> 'reissued')::integer, 0)), 0) INTO v_alloc_reissued
    FROM public.market_refund_requests r
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
   WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to;
  SELECT COALESCE(sum(s.initial_credits), 0) INTO v_linked_reissued
    FROM public.market_refund_reissued_sources l JOIN public.credit_sources s ON s.id = l.source_id
   WHERE l.created_at >= p_from AND l.created_at < p_to;
  IF v_alloc_reissued <> v_linked_reissued THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'reissue_mismatch', 'allocated', v_alloc_reissued, 'linked', v_linked_reissued));
  END IF;
  IF v_ledger_usage <> v_order_usage THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'usage_without_order', 'credits', v_ledger_usage - v_order_usage));
  END IF;
  IF v_audit_revokes <> v_ledger_revokes THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'revoke_count_mismatch', 'audit', v_audit_revokes, 'ledger', v_ledger_revokes));
  END IF;
  IF v_generation <> 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'generation_usage', 'credits', v_generation));
  END IF;
  IF v_withdraw_cleared > 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'expired_undercount', 'credits', v_withdraw_cleared));
  END IF;

  RETURN jsonb_build_object('lines', v_lines, 'balance', v_balance, 'warnings', v_warnings);
END;
$fn_report_credit_flow$;

CREATE OR REPLACE FUNCTION public.report_market_daily(p_from timestamp with time zone, p_to timestamp with time zone, p_subject text)
 RETURNS TABLE(day date, purchases jsonb, refunds jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_market_daily$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '367 days' THEN
    RAISE EXCEPTION 'DASHBOARD_PERIOD_INVALID';
  END IF;
  IF p_subject IS NOT NULL AND p_subject NOT IN ('korean', 'english') THEN
    RAISE EXCEPTION 'DASHBOARD_SUBJECT_INVALID';
  END IF;

  RETURN QUERY
  WITH kst_days AS (
    SELECT g::date AS kst_day
      FROM generate_series((p_from AT TIME ZONE 'Asia/Seoul')::date, ((p_to - interval '1 microsecond') AT TIME ZONE 'Asia/Seoul')::date, interval '1 day') g
  ), subjects AS (
    SELECT s.code FROM unnest(ARRAY['korean', 'english']) AS s(code) WHERE p_subject IS NULL OR s.code = p_subject
  ), buy AS (
    SELECT (o.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, o.workspace_subject AS code,
           CASE WHEN o.purchase_type IN ('subproduct', 'bundle') THEN o.purchase_type ELSE 'legacy' END AS kind,
           count(*)::integer AS n, COALESCE(sum(o.charged_credits), 0)::bigint AS c, COALESCE(sum(oc.coupon_c), 0)::bigint AS cc
      FROM public.market_purchase_orders o
      CROSS JOIN LATERAL (
        SELECT COALESCE(sum(COALESCE((e ->> 'amount')::integer, 0)), 0) AS coupon_c
          FROM jsonb_array_elements(CASE WHEN jsonb_typeof(o.credit_consumptions) = 'array' THEN o.credit_consumptions ELSE '[]'::jsonb END) e
         WHERE public.credit_source_origin_category(NULLIF(COALESCE(e ->> 'source_id', e ->> 'sourceId'), '')::uuid) = 'coupon') oc
     WHERE o.status IN ('completed', 'refunded', 'revoked')
       AND o.created_at >= p_from AND o.created_at < p_to
       AND (p_subject IS NULL OR o.workspace_subject = p_subject)
     GROUP BY 1, 2, 3
  ), ref AS (
    SELECT (r.processed_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, r.workspace_subject AS code,
           count(*)::integer AS n, COALESCE(sum(r.approved_refund_credits), 0)::bigint AS c, COALESCE(sum(rc.coupon_c), 0)::bigint AS cc
      FROM public.market_refund_requests r
      CROSS JOIN LATERAL (
        SELECT COALESCE(sum(COALESCE((x ->> 'restored')::integer, 0) + COALESCE((x ->> 'reissued')::integer, 0)), 0) AS coupon_c
          FROM jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
         WHERE public.credit_source_origin_category(NULLIF(x ->> 'source_id', '')::uuid) = 'coupon') rc
     WHERE r.status = 'approved'
       AND r.processed_at >= p_from AND r.processed_at < p_to
       AND (p_subject IS NULL OR r.workspace_subject = p_subject)
     GROUP BY 1, 2
  )
  SELECT d.kst_day,
         (SELECT jsonb_object_agg(sj.code,
                   jsonb_build_object(
                     'subproduct', jsonb_build_object('n', COALESCE(sp.n, 0), 'c', COALESCE(sp.c, 0), 'couponC', COALESCE(sp.cc, 0)),
                     'bundle', jsonb_build_object('n', COALESCE(bd.n, 0), 'c', COALESCE(bd.c, 0), 'couponC', COALESCE(bd.cc, 0)))
                   || CASE WHEN lg.n IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('legacy', jsonb_build_object('n', lg.n, 'c', lg.c, 'couponC', lg.cc)) END)
            FROM subjects sj
            LEFT JOIN buy sp ON sp.kst_day = d.kst_day AND sp.code = sj.code AND sp.kind = 'subproduct'
            LEFT JOIN buy bd ON bd.kst_day = d.kst_day AND bd.code = sj.code AND bd.kind = 'bundle'
            LEFT JOIN buy lg ON lg.kst_day = d.kst_day AND lg.code = sj.code AND lg.kind = 'legacy'),
         (SELECT jsonb_object_agg(sj.code, jsonb_build_object('n', COALESCE(x.n, 0), 'c', COALESCE(x.c, 0), 'couponC', COALESCE(x.cc, 0)))
            FROM subjects sj
            LEFT JOIN ref x ON x.kst_day = d.kst_day AND x.code = sj.code)
    FROM kst_days d
   ORDER BY d.kst_day;
END;
$fn_report_market_daily$;

-- 4. 실행 권한: 새 함수는 service_role 만(계통 도우미는 보고 함수가 INVOKER 로 부르므로 service_role 에도) ----------------------------------
REVOKE ALL ON FUNCTION public.credit_source_origin_category(uuid), public.list_coupon_lineage_sources(uuid), public.market_order_credit_origin_split(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.credit_source_origin_category(uuid), public.list_coupon_lineage_sources(uuid), public.market_order_credit_origin_split(uuid)
  TO service_role;

-- 5. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_coupon_reports$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'}
  v_fn text[][] := ARRAY[
    ARRAY['public.credit_source_origin_category(uuid)', 'da06465bbff8a0ef72d1348f23cf7835', 'invoker', 'service_role'],
    ARRAY['public.list_coupon_lineage_sources(uuid)', '6d0eb04fd1cbf738f1a870661b2cccc4', 'invoker', 'service_role'],
    ARRAY['public.market_order_credit_origin_split(uuid)', '93ce6527cfc92aa65859d1ed18baa766', 'definer', 'service_role'],
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', 'cca4f67eb5af6361c94db13ea48e5560', 'invoker', 'service_role'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2745a0222e17b7c8d109a13d06288699', 'invoker', 'service_role']
  ];
  v_proc record;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.provolatile, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.prosecdef IS DISTINCT FROM (v_fn[i][3] = 'definer') OR v_proc.provolatile <> 's'
       OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}'
       OR v_proc.acl IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: % attributes (% %)', v_fn[i][1], v_proc.config, v_proc.acl;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
END;
$verify_coupon_reports$;
