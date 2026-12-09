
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
