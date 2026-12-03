-- 30번 묶음 M3 되돌리기: 보고 함수 2개를 30번 전 정의로, 계통 도우미 2개·계통 나눔 1개를 없앤다(supabase/migrations/20261230102000_coupon_reports.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down(이 파일) → M2 down → M1 down.
-- 기존 표를 잠그지 않는다(함수만). 언제든 안전(보고만).
-- 바꾸기 전에 지금 정의가 M3 가 만든 지문인지 확인하고, 다르면 멈춘다(그 사이 다른 묶음이 고쳤으면 바탕 정의로 덮어쓰지 않게 — 29번 down 관례).
-- 바탕 정의는 운영 정의(2026-12-03 pg_get_functiondef) 그대로다(report_credit_flow 3a630c89…, report_market_daily 2fcea147… — VERIFY 가 대조).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

-- 0. 사전 확인: 지금 정의가 M3 의 새 지문, M4 는 이미 되돌려짐
DO $precheck_coupon_reports_down$
DECLARE
  v_fn text[][] := ARRAY[
    ARRAY['public.credit_source_origin_category(uuid)', 'da06465bbff8a0ef72d1348f23cf7835'],
    ARRAY['public.list_coupon_lineage_sources(uuid)', '6d0eb04fd1cbf738f1a870661b2cccc4'],
    ARRAY['public.market_order_credit_origin_split(uuid)', '93ce6527cfc92aa65859d1ed18baa766'],
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', 'cca4f67eb5af6361c94db13ea48e5560'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2745a0222e17b7c8d109a13d06288699']
  ];
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 30 M3 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20261230103000) first';
  END IF;
END;
$precheck_coupon_reports_down$;

-- 1. 보고 함수 2개를 바탕 정의로(서명 그대로 — 실행 권한은 그대로 남는다)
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

  -- 지급(출처 initial_credits, 분류별)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'grant', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT s.source_category, count(*) AS n, sum(s.initial_credits) AS credits
              FROM public.credit_sources s WHERE s.created_at >= p_from AND s.created_at < p_to GROUP BY s.source_category) g), '[]'::jsonb);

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

  -- 만료 소멸: 만료 시점 잔량 = 지금 잔량 + 수동 충전 환불이 정리한 만료분(payment_admin_actions.details.sources[].expired_cleared)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'expired', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT s.source_category, count(*) FILTER (WHERE s.remaining_credits + COALESCE(c.cleared, 0) > 0) AS n,
                   sum(s.remaining_credits + COALESCE(c.cleared, 0)) AS credits
              FROM public.credit_sources s
              LEFT JOIN LATERAL (
                SELECT sum(COALESCE((x ->> 'expired_cleared')::integer, 0)) AS cleared
                  FROM public.payment_admin_actions a
                  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(a.details -> 'sources') = 'array' THEN a.details -> 'sources' ELSE '[]'::jsonb END) x
                 WHERE a.action = 'manual_refund_completed' AND x ->> 'source_id' = s.id::text) c ON true
             WHERE s.expires_at >= p_from AND s.expires_at < v_expire_to
             GROUP BY s.source_category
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
           count(*)::integer AS n, COALESCE(sum(o.charged_credits), 0)::bigint AS c
      FROM public.market_purchase_orders o
     WHERE o.status IN ('completed', 'refunded', 'revoked')
       AND o.created_at >= p_from AND o.created_at < p_to
       AND (p_subject IS NULL OR o.workspace_subject = p_subject)
     GROUP BY 1, 2, 3
  ), ref AS (
    SELECT (r.processed_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, r.workspace_subject AS code,
           count(*)::integer AS n, COALESCE(sum(r.approved_refund_credits), 0)::bigint AS c
      FROM public.market_refund_requests r
     WHERE r.status = 'approved'
       AND r.processed_at >= p_from AND r.processed_at < p_to
       AND (p_subject IS NULL OR r.workspace_subject = p_subject)
     GROUP BY 1, 2
  )
  SELECT d.kst_day,
         (SELECT jsonb_object_agg(sj.code,
                   jsonb_build_object(
                     'subproduct', jsonb_build_object('n', COALESCE(sp.n, 0), 'c', COALESCE(sp.c, 0)),
                     'bundle', jsonb_build_object('n', COALESCE(bd.n, 0), 'c', COALESCE(bd.c, 0)))
                   || CASE WHEN lg.n IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('legacy', jsonb_build_object('n', lg.n, 'c', lg.c)) END)
            FROM subjects sj
            LEFT JOIN buy sp ON sp.kst_day = d.kst_day AND sp.code = sj.code AND sp.kind = 'subproduct'
            LEFT JOIN buy bd ON bd.kst_day = d.kst_day AND bd.code = sj.code AND bd.kind = 'bundle'
            LEFT JOIN buy lg ON lg.kst_day = d.kst_day AND lg.code = sj.code AND lg.kind = 'legacy'),
         (SELECT jsonb_object_agg(sj.code, jsonb_build_object('n', COALESCE(x.n, 0), 'c', COALESCE(x.c, 0)))
            FROM subjects sj
            LEFT JOIN ref x ON x.kst_day = d.kst_day AND x.code = sj.code)
    FROM kst_days d
   ORDER BY d.kst_day;
END;
$fn_report_market_daily$;

-- 2. 새 함수 없애기
DROP FUNCTION public.market_order_credit_origin_split(uuid);
DROP FUNCTION public.list_coupon_lineage_sources(uuid);
DROP FUNCTION public.credit_source_origin_category(uuid);

-- 3. VERIFY
DO $verify_coupon_reports_down$
DECLARE
  v_fn text[][] := ARRAY[
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', '3a630c89da13d32af5bab179d550369c'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2fcea147de00247be1a9043335a2cd51']
  ];
  v_name text;
  v_proc record;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND OR v_proc.md5 IS DISTINCT FROM v_fn[i][2] OR v_proc.prosecdef
       OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}'
       OR v_proc.acl IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: % not restored', v_fn[i][1];
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY ARRAY['credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'VERIFY: function % still exists', v_name;
    END IF;
  END LOOP;
END;
$verify_coupon_reports_down$;
