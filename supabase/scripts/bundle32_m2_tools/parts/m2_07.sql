
-- 10. 다운로드·조회(계획 5-4) -----------------------------------------------------------------------------------
-- 10-1. 회원권 다운로드 예약: ⓐ 회원 잠금 → 파일·상품 확인(함수가 스스로) → 제외 → 기간 FOR SHARE(0행이면 같은 문장으로 한 번 더)
--   → 주문 취소 표식 → 하루 상한(KST, 과목마다, 서로 다른 자료 수) → 기록 INSERT. 서명 URL 은 route 가 기록 뒤에 만든다.
--   실패 코드: PASS_ITEM_NOT_AVAILABLE · PASS_ITEM_EXCLUDED · PASS_ON_HOLD · PASS_NONE · PASS_DAILY_LIMIT(+used·limit·subject). 실패에는 hasActivePass.
--   회원 정지는 route 가 앞에서 본다(다시 보지 않는다).
CREATE OR REPLACE FUNCTION public.reserve_market_pass_download(p_user_id uuid, p_item_id uuid, p_subproduct_file_id uuid, p_ip_address text, p_user_agent text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_reserve_market_pass_download$
DECLARE
  v_subject text;
  v_excluded boolean;
  v_bucket text;
  v_path text;
  v_grant public.market_pass_grants%ROWTYPE;
  v_marker boolean;
  v_limit integer;
  v_day_start timestamptz := (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul');
  v_used integer;
  v_seen boolean;
  v_event_id uuid;
  v_has_active boolean;
BEGIN
  IF p_user_id IS NULL OR p_item_id IS NULL OR p_subproduct_file_id IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  -- ⓐ 회원 다운로드 잠금(과목이 달라도 한 회원의 다운로드를 줄 세운다 — 7판)
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass_dl:' || p_user_id::text, 0));

  -- 파일·서브상품·파일 유형·상품을 함수가 직접 본다(다른 상품 파일·제외 상품으로 우회하지 못하게). 공개(published)만(Q4).
  SELECT i.workspace_subject, i.pass_excluded, f.storage_bucket, f.storage_path
    INTO v_subject, v_excluded, v_bucket, v_path
    FROM public.market_subproduct_files f
    JOIN public.market_items i ON i.id = f.item_id
    JOIN public.market_item_subproducts s ON s.id = f.subproduct_id
    JOIN public.market_file_types t ON t.id = f.file_type_id
   WHERE f.id = p_subproduct_file_id
     AND f.item_id = p_item_id AND s.item_id = p_item_id
     AND f.is_active AND f.deleted_at IS NULL
     AND s.is_active IS TRUE AND s.deleted_at IS NULL
     AND t.is_active AND t.deleted_at IS NULL
     AND i.status = 'published' AND i.is_active AND i.deleted_at IS NULL
     AND f.workspace_subject = i.workspace_subject AND s.workspace_subject = i.workspace_subject;
  IF NOT FOUND THEN
    SELECT i.workspace_subject INTO v_subject FROM public.market_items i WHERE i.id = p_item_id;
    v_has_active := v_subject IS NOT NULL AND EXISTS (
      SELECT 1 FROM public.market_pass_grants g
       WHERE g.user_id = p_user_id AND g.workspace_subject = v_subject AND g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now());
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_ITEM_NOT_AVAILABLE', 'hasActivePass', v_has_active);
  END IF;
  v_has_active := EXISTS (
    SELECT 1 FROM public.market_pass_grants g
     WHERE g.user_id = p_user_id AND g.workspace_subject = v_subject AND g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now());
  IF v_excluded THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_ITEM_EXCLUDED', 'hasActivePass', v_has_active, 'subject', v_subject);
  END IF;

  -- 기간 행 FOR SHARE(환불 요청·대표 처리의 FOR UPDATE 와 충돌 — 3-6). 0행이면 같은 조건·같은 잠금으로 한 번 더(앞당김 직후 — C13).
  SELECT * INTO v_grant FROM public.market_pass_grants g
   WHERE g.user_id = p_user_id AND g.workspace_subject = v_subject AND g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now()
   ORDER BY g.starts_at
   LIMIT 1
     FOR SHARE;
  IF NOT FOUND THEN
    SELECT * INTO v_grant FROM public.market_pass_grants g
     WHERE g.user_id = p_user_id AND g.workspace_subject = v_subject AND g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now()
     ORDER BY g.starts_at
     LIMIT 1
       FOR SHARE;
  END IF;
  IF v_grant.id IS NULL THEN
    IF EXISTS (SELECT 1 FROM public.market_pass_grants g
                WHERE g.user_id = p_user_id AND g.workspace_subject = v_subject AND g.status IN ('refund_pending', 'held')
                  AND g.starts_at <= now() AND g.ends_at > now()) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ON_HOLD', 'hasActivePass', false, 'subject', v_subject);
    END IF;
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_NONE', 'hasActivePass', false, 'subject', v_subject);
  END IF;
  -- 찾은 기간의 주문 취소 표식(기록됐지만 5-3 처리 전인 동안 — 이미 돈이 돌아간 결제의 기간으로 받는 틈을 막음). 표식은 한 번만 쓰여 읽기만 한다.
  SELECT (o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL) OR o.partial_cancel_feedback_at IS NOT NULL
    INTO v_marker
    FROM public.market_pass_orders o WHERE o.id = v_grant.order_id;
  IF v_marker THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_ON_HOLD', 'hasActivePass', true, 'subject', v_subject);
  END IF;

  -- 하루 상한(Q1 E·Q35): 오늘(KST) 이 과목에서 회원권으로 받은 서로 다른 자료 수. 오늘 이미 받은 자료면 세지 않고 통과.
  v_limit := (public.market_pass_policy_value() ->> 'dailyDownloadLimit')::integer;
  SELECT count(DISTINCT e.item_id)::integer, COALESCE(bool_or(e.item_id = p_item_id), false)
    INTO v_used, v_seen
    FROM public.market_download_events e
   WHERE e.user_id = p_user_id AND e.event_target_type = 'pass_file' AND e.workspace_subject = v_subject AND e.created_at >= v_day_start;
  IF NOT v_seen AND v_used >= v_limit THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_DAILY_LIMIT', 'used', v_used, 'limit', v_limit, 'subject', v_subject, 'hasActivePass', true);
  END IF;

  INSERT INTO public.market_download_events (user_id, item_id, asset_kind, ip_address, workspace_subject, event_target_type,
                                             subproduct_file_id, pass_grant_id, user_agent)
  VALUES (p_user_id, p_item_id, 'subproduct_file', left(p_ip_address, 100), v_subject, 'pass_file',
          p_subproduct_file_id, v_grant.id, left(p_user_agent, 500))
  RETURNING id INTO v_event_id;
  RETURN jsonb_build_object('ok', true, 'event_id', v_event_id, 'grant_id', v_grant.id,
                            'used', CASE WHEN v_seen THEN v_used ELSE v_used + 1 END, 'limit', v_limit, 'subject', v_subject,
                            'storage_bucket', v_bucket, 'storage_path', v_path);
END;
$fn_reserve_market_pass_download$;

-- 10-2. 공개 상품 목록(비로그인 /passes — 서비스 키). updated_by·revision 은 돌려주지 않는다. 대상 자료 수는 8-2 식(workspace_subject 로 맞춤).
CREATE OR REPLACE FUNCTION public.get_market_pass_catalog()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_market_pass_catalog$
DECLARE
  v_policy jsonb := public.market_pass_policy_value();
BEGIN
  RETURN jsonb_build_object(
    'policy', jsonb_build_object('dailyDownloadLimit', (v_policy ->> 'dailyDownloadLimit')::integer,
                                 'refundDays', (v_policy ->> 'refundDays')::integer,
                                 'openToMembers', (v_policy ->> 'openToMembers')::boolean),
    'products', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'workspaceSubject', p.workspace_subject, 'subjectLabel', p.subject_label, 'displayName', p.display_name,
               'price', p.price, 'durationDays', p.duration_days, 'salesEnabled', p.sales_enabled, 'sortOrder', p.sort_order,
               'productId', p.id,
               'itemCount', (SELECT count(*) FROM public.market_items i
                              WHERE i.workspace_subject = p.workspace_subject AND i.status = 'published' AND i.is_active
                                AND i.deleted_at IS NULL AND NOT i.pass_excluded))
             ORDER BY p.sort_order, p.workspace_subject)
        FROM public.market_pass_products p), '[]'::jsonb));
END;
$fn_get_market_pass_catalog$;

-- 10-3. 본인 회원권 상태(회원권 화면·마이페이지·상품 상세). 과목별: 상품(살 수 있음), 지금 기간, 이어진 만료일(active 만),
--   기간 목록(환불 정보는 판정 함수 접수 모드·now() — canRequestRefund), 열린 회원 요청(canWithdrawRequest), 마지막 거절·철회, 오늘 받은 수/상한.
CREATE OR REPLACE FUNCTION public.get_market_pass_status(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_market_pass_status$
DECLARE
  v_policy jsonb := public.market_pass_policy_value();
  v_is_admin boolean;
  v_can_buy boolean;
  v_day_start timestamptz := (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul');
  v_subjects jsonb := '[]'::jsonb;
  v_grants jsonb;
  v_current public.market_pass_grants%ROWTYPE;
  v_chain_end timestamptz;
  v_next_end timestamptz;
  v_today integer;
  v_item_count integer;
  v_elig jsonb;
  v_open public.market_pass_refund_requests%ROWTYPE;
  v_last_rejected public.market_pass_refund_requests%ROWTYPE;
  v_last_withdrawn timestamptz;
  p record;
  g record;
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT pr.is_admin IS TRUE INTO v_is_admin FROM public.profiles pr WHERE pr.id = p_user_id AND pr.withdrawn_at IS NULL;
  v_can_buy := FOUND AND ((v_policy ->> 'openToMembers')::boolean OR v_is_admin);
  FOR p IN SELECT * FROM public.market_pass_products ORDER BY sort_order, workspace_subject LOOP
    v_current := NULL;
    SELECT * INTO v_current FROM public.market_pass_grants x
     WHERE x.user_id = p_user_id AND x.workspace_subject = p.workspace_subject AND x.status = 'active'
       AND x.starts_at <= now() AND x.ends_at > now()
     ORDER BY x.starts_at LIMIT 1;
    -- 이어진 만료일: 지금 기간부터 빈틈 없이 이어진 active 기간의 마지막 끝
    v_chain_end := v_current.ends_at;
    WHILE v_chain_end IS NOT NULL LOOP
      SELECT x.ends_at INTO v_next_end FROM public.market_pass_grants x
       WHERE x.user_id = p_user_id AND x.workspace_subject = p.workspace_subject AND x.status = 'active' AND x.starts_at = v_chain_end
       LIMIT 1;
      EXIT WHEN NOT FOUND;
      v_chain_end := v_next_end;
    END LOOP;
    SELECT count(DISTINCT e.item_id)::integer INTO v_today FROM public.market_download_events e
     WHERE e.user_id = p_user_id AND e.event_target_type = 'pass_file' AND e.workspace_subject = p.workspace_subject AND e.created_at >= v_day_start;
    SELECT count(*)::integer INTO v_item_count FROM public.market_items i
     WHERE i.workspace_subject = p.workspace_subject AND i.status = 'published' AND i.is_active AND i.deleted_at IS NULL AND NOT i.pass_excluded;
    v_grants := '[]'::jsonb;
    FOR g IN
      SELECT x.*, o.order_id AS order_no, o.expected_amount, COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) AS paid_at
        FROM public.market_pass_grants x JOIN public.market_pass_orders o ON o.id = x.order_id
       WHERE x.user_id = p_user_id AND x.workspace_subject = p.workspace_subject
       ORDER BY x.starts_at DESC
       LIMIT 50
    LOOP
      v_elig := public.get_market_pass_refund_eligibility(g.id, now(), NULL);
      v_open := NULL;
      SELECT * INTO v_open FROM public.market_pass_refund_requests r
       WHERE r.grant_id = g.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
      v_last_rejected := NULL;
      SELECT * INTO v_last_rejected FROM public.market_pass_refund_requests r
       WHERE r.grant_id = g.id AND r.status = 'rejected' ORDER BY r.rejected_at DESC LIMIT 1;
      SELECT max(r.withdrawn_at) INTO v_last_withdrawn FROM public.market_pass_refund_requests r
       WHERE r.grant_id = g.id AND r.status = 'withdrawn';
      v_grants := v_grants || jsonb_build_array(jsonb_build_object(
        'grantId', g.id, 'orderUuid', g.order_id, 'orderId', g.order_no, 'status', g.status,
        'startsAt', g.starts_at, 'endsAt', g.ends_at, 'durationDays', g.duration_days, 'paidAt', g.paid_at, 'amount', g.expected_amount,
        'isCurrent', g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now(),
        'isFuture', g.starts_at > now(), 'isExpired', g.ends_at <= now(),
        'refund', jsonb_build_object('deadline', v_elig -> 'deadline', 'downloadCount', v_elig -> 'downloadCount',
                                     'canRequestRefund', COALESCE((v_elig ->> 'eligible')::boolean, false), 'code', v_elig -> 'code'),
        'openRequest', CASE WHEN v_open.id IS NULL THEN NULL ELSE jsonb_build_object(
                         'requestId', v_open.id, 'origin', v_open.origin, 'status', v_open.status, 'requestedAt', v_open.requested_at,
                         'canWithdrawRequest', v_open.origin = 'member_request' AND v_open.status = 'requested') END,
        'lastRejected', CASE WHEN v_last_rejected.id IS NULL THEN NULL ELSE jsonb_build_object(
                          'requestId', v_last_rejected.id, 'rejectedAt', v_last_rejected.rejected_at,
                          'reason', v_last_rejected.reject_member_reason) END,
        'lastWithdrawnAt', v_last_withdrawn));
    END LOOP;
    v_subjects := v_subjects || jsonb_build_array(jsonb_build_object(
      'workspaceSubject', p.workspace_subject, 'subjectLabel', p.subject_label, 'displayName', p.display_name, 'productId', p.id,
      'price', p.price, 'durationDays', p.duration_days, 'salesEnabled', p.sales_enabled,
      'purchasable', p.sales_enabled AND v_can_buy, 'itemCount', v_item_count,
      'hasActivePass', v_current.id IS NOT NULL,
      'current', CASE WHEN v_current.id IS NULL THEN NULL ELSE jsonb_build_object(
                   'grantId', v_current.id, 'startsAt', v_current.starts_at, 'endsAt', v_current.ends_at) END,
      'chainEndsAt', v_chain_end,
      'onHold', EXISTS (SELECT 1 FROM public.market_pass_grants x
                         WHERE x.user_id = p_user_id AND x.workspace_subject = p.workspace_subject AND x.status IN ('refund_pending', 'held')
                           AND x.starts_at <= now() AND x.ends_at > now()),
      'todayCount', v_today, 'dailyLimit', (v_policy ->> 'dailyDownloadLimit')::integer,
      'grants', v_grants));
  END LOOP;
  RETURN jsonb_build_object('ok', true, 'now', now(), 'canBuy', v_can_buy,
                            'policy', jsonb_build_object('dailyDownloadLimit', (v_policy ->> 'dailyDownloadLimit')::integer,
                                                         'refundDays', (v_policy ->> 'refundDays')::integer,
                                                         'openToMembers', (v_policy ->> 'openToMembers')::boolean),
                            'subjects', v_subjects);
END;
$fn_get_market_pass_status$;
