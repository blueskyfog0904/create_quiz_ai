
-- 11. 환불(계획 5-5 — 회원 [환불 요청]·[요청 취소], 대표 처리·[거절]·재처리·수동 완료. 확정은 대표만) ----------------------------------
-- 11-1. 판정(내부 — postgres 만, VOLATILE: 잠금을 기다리는 동안 커밋된 다운로드 기록을 보려고 문장마다 새 스냅숏 — 3-6).
--   접수 모드(p_request_id NULL)·처리 모드(p_request_id = 그 회원 요청). 순서: 기간 → 주문 completed → 결제 사실 → 취소 표식 →
--   열린 작업 → 기간 상태 → 다운로드 0건(지금까지 전부) → p_requested_at < 마감(처리 모드는 GREATEST(접수 때 마감, 지금 마감)).
CREATE OR REPLACE FUNCTION public.get_market_pass_refund_eligibility(p_grant_id uuid, p_requested_at timestamp with time zone, p_request_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_market_pass_refund_eligibility$
DECLARE
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_open_count integer;
  v_downloads integer;
  v_deadline timestamptz;
  v_code text;
  v_admin_only boolean;
BEGIN
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('eligible', false, 'code', 'PASS_REFUND_GRANT_NOT_FOUND', 'deadline', NULL, 'downloadCount', 0, 'adminConfirmedOnly', false);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id;
  v_admin_only := v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL;
  SELECT count(*)::integer INTO v_downloads FROM public.market_download_events e
   WHERE e.pass_grant_id = v_grant.id AND e.event_target_type = 'pass_file';
  v_deadline := public.market_pass_refund_deadline(v_grant.id);
  IF p_request_id IS NOT NULL THEN
    SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id;
    IF v_request.deadline_at IS NOT NULL THEN
      v_deadline := GREATEST(v_request.deadline_at, v_deadline);
    END IF;
  END IF;
  SELECT count(*)::integer INTO v_open_count FROM public.market_pass_refund_requests r
   WHERE r.grant_id = v_grant.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');

  IF v_order.status <> 'completed' THEN
    v_code := 'PASS_REFUND_NOT_COMPLETED';
  ELSIF v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NULL THEN
    v_code := 'PASS_REFUND_PROVIDER_UNVERIFIED';
  ELSIF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    v_code := 'PASS_REFUND_PROVIDER_CANCELLED';
  ELSIF p_request_id IS NULL AND v_open_count > 0 THEN
    v_code := 'PASS_REFUND_ALREADY_OPEN';
  ELSIF p_request_id IS NOT NULL AND (v_request.id IS NULL OR v_request.grant_id <> v_grant.id OR v_request.status <> 'requested'
                                      OR v_request.origin <> 'member_request' OR v_open_count <> 1) THEN
    v_code := 'PASS_REFUND_REQUEST_NOT_PENDING';
  ELSIF v_grant.status <> (CASE WHEN p_request_id IS NULL THEN 'active' ELSE 'refund_pending' END) THEN
    v_code := 'PASS_REFUND_NOT_ACTIVE';
  ELSIF v_downloads > 0 THEN
    v_code := 'PASS_REFUND_DOWNLOADED';
  ELSIF v_deadline IS NULL OR p_requested_at IS NULL OR p_requested_at >= v_deadline THEN
    v_code := 'PASS_REFUND_PERIOD_ENDED';
  END IF;
  RETURN jsonb_build_object('eligible', v_code IS NULL, 'code', v_code, 'deadline', v_deadline, 'downloadCount', v_downloads,
                            'adminConfirmedOnly', v_admin_only);
END;
$fn_get_market_pass_refund_eligibility$;

-- 11-2. 회원 [환불 요청](접수만 — 페이앱 취소·환불 확정을 하지 않는다). ② 주문 → ③ → ④ 뒤 다음 문장에서 접수 모드 판정(now() = 누른 시각).
--   반환 코드: PASS_REFUND_GRANT_NOT_FOUND · NOT_COMPLETED · PROVIDER_UNVERIFIED · PROVIDER_CANCELLED · ALREADY_OPEN · NOT_ACTIVE · DOWNLOADED ·
--   PERIOD_ENDED · KEY_CONFLICT(모두 PASS_REFUND_ 접두). 회원 정지는 막지 않는다(환불은 소비자 권리).
CREATE OR REPLACE FUNCTION public.request_market_pass_refund(p_user_id uuid, p_grant_id uuid, p_request_key uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_request_market_pass_refund$
DECLARE
  v_existing public.market_pass_refund_requests%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_elig jsonb;
  v_request_id uuid;
  v_now timestamptz := now();
BEGIN
  IF p_user_id IS NULL OR p_grant_id IS NULL OR p_request_key IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  -- ⑴ 같은 멱등키(두 번 누름·재시도): 지금 상태를 돌려준다
  SELECT * INTO v_existing FROM public.market_pass_refund_requests r WHERE r.user_id = p_user_id AND r.request_key = p_request_key;
  IF FOUND THEN
    IF v_existing.grant_id <> p_grant_id THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_KEY_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'request_id', v_existing.id, 'status', v_existing.status, 'requested_at', v_existing.requested_at,
                              'deadline', v_existing.deadline_at, 'replay', true);
  END IF;
  -- ⑵ 기간(잠금 없이) → ② 주문 → ③ → ④
  SELECT * INTO v_grant FROM public.market_pass_grants g WHERE g.id = p_grant_id AND g.user_id = p_user_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_GRANT_NOT_FOUND');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || p_user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = p_user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  -- 같은 키가 잠금을 기다리는 사이 먼저 커밋됐으면 그것을 돌려준다
  SELECT * INTO v_existing FROM public.market_pass_refund_requests r WHERE r.user_id = p_user_id AND r.request_key = p_request_key;
  IF FOUND THEN
    IF v_existing.grant_id <> p_grant_id THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_KEY_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'request_id', v_existing.id, 'status', v_existing.status, 'requested_at', v_existing.requested_at,
                              'deadline', v_existing.deadline_at, 'replay', true);
  END IF;
  -- 다음 문장에서 판정(다운로드 수는 이 문장의 새 스냅숏으로 센다)
  v_elig := public.get_market_pass_refund_eligibility(p_grant_id, v_now, NULL);
  IF NOT (v_elig ->> 'eligible')::boolean THEN
    RETURN jsonb_build_object('ok', false, 'code', v_elig ->> 'code', 'deadline', v_elig -> 'deadline', 'downloadCount', v_elig -> 'downloadCount');
  END IF;
  INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, deadline_at, status, refund_amount)
  VALUES (p_user_id, p_grant_id, v_order.id, p_request_key, 'member_request', v_now, (v_elig ->> 'deadline')::timestamptz, 'requested', v_order.expected_amount)
  RETURNING id INTO v_request_id;
  UPDATE public.market_pass_grants
     SET status = 'refund_pending', status_reason = 'member_refund_requested', status_changed_at = v_now, status_changed_by = p_user_id
   WHERE id = p_grant_id AND status = 'active';
  RETURN jsonb_build_object('ok', true, 'request_id', v_request_id, 'status', 'requested', 'requested_at', v_now,
                            'deadline', v_elig -> 'deadline', 'replay', false);
END;
$fn_request_market_pass_refund$;

-- 11-3. 대표 [회원권 환불](회원 요청 처리 — 유일한 환불 확정 시작점). ① 작업 → (requested 아니면 replay) → ② → ③ → ④ → 다음 문장에서 처리 모드 판정.
--   참이면 processing(처리기가 mul_no 로 페이앱 전취소) 또는 관리자 결제 확인 주문은 manual_required(페이앱 취소 안 보냄).
CREATE OR REPLACE FUNCTION public.admin_refund_market_pass(p_actor uuid, p_request_id uuid, p_note text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_refund_market_pass$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_elig jsonb;
  v_status text;
BEGIN
  IF p_request_id IS NULL OR (v_note IS NOT NULL AND char_length(v_note) > 500)
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  IF v_note IS NOT NULL AND cardinality(public.member_facing_text_pii_hits(v_note)) > 0 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_NOTE_PII');
  END IF;
  -- ① 작업
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.origin <> 'member_request' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status <> 'requested' THEN
    -- 멱등: 두 대표 동시 처리·새로고침·회원 철회·다른 대표 거절 — 페이앱을 부르지 않는다(C20·C21)
    RETURN jsonb_build_object('ok', true, 'replay', true, 'request_id', v_request.id, 'status', v_request.status);
  END IF;
  -- ② → ③ → ④
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  -- 다음 문장에서 처리 모드 판정(요청 시각 기준 7일 이내 + 그 기간 0건 — 지금까지 셈)
  v_elig := public.get_market_pass_refund_eligibility(v_request.grant_id, v_request.requested_at, v_request.id);
  IF NOT (v_elig ->> 'eligible')::boolean THEN
    PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_owner_denied', 'market_pass_refund_request', v_request.id::text,
      v_request.user_id, v_request.refund_amount, v_note,
      jsonb_build_object('code', v_elig ->> 'code', 'request_id', v_request.id, 'requested_at', v_request.requested_at,
                         'deadline', v_elig -> 'deadline', 'download_count', v_elig -> 'downloadCount', 'order_id', v_order.order_id,
                         'request', p_request_meta),
      NULL);
    RETURN jsonb_build_object('ok', false, 'code', v_elig ->> 'code', 'eligible', false, 'deadline', v_elig -> 'deadline',
                              'downloadCount', v_elig -> 'downloadCount');
  END IF;
  v_status := CASE WHEN (v_elig ->> 'adminConfirmedOnly')::boolean THEN 'manual_required' ELSE 'processing' END;
  UPDATE public.market_pass_refund_requests
     SET status = v_status, processed_by = p_actor, processed_at = now(), owner_note = v_note,
         failure_code = CASE WHEN v_status = 'manual_required' THEN 'PASS_REFUND_ADMIN_CONFIRMED_ONLY' ELSE NULL END,
         last_attempt_at = CASE WHEN v_status = 'processing' THEN now() ELSE last_attempt_at END
   WHERE id = v_request.id;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_owner', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, v_note,
    jsonb_build_object('eligible', true, 'request_id', v_request.id, 'requested_at', v_request.requested_at, 'deadline', v_elig -> 'deadline',
                       'download_count', v_elig -> 'downloadCount', 'order_id', v_order.order_id, 'after_status', v_status,
                       'admin_confirmed_only', (v_elig ->> 'adminConfirmedOnly')::boolean, 'request', p_request_meta),
    NULL);
  IF v_status = 'manual_required' THEN
    RETURN jsonb_build_object('ok', true, 'replay', false, 'request_id', v_request.id, 'status', v_status, 'amount', v_request.refund_amount);
  END IF;
  RETURN jsonb_build_object('ok', true, 'replay', false, 'request_id', v_request.id, 'status', v_status, 'mul_no', v_order.mul_no,
                            'amount', v_request.refund_amount);
END;
$fn_admin_refund_market_pass$;

-- 11-4. 회원 [요청 취소](8판 Q36 a — 대표가 처리하기 전, 작업 requested 일 때만). ① 작업 → ② 주문(취소 표식 직접) → ③ → ④.
--   반환 코드: PASS_REFUND_WITHDRAW_NOT_FOUND · PASS_REFUND_WITHDRAW_NOT_PENDING · PASS_REFUND_WITHDRAW_CANCEL_PENDING.
CREATE OR REPLACE FUNCTION public.withdraw_market_pass_refund_request(p_user_id uuid, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_withdraw_market_pass_refund_request$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_elig jsonb;
  v_rows integer;
BEGIN
  IF p_user_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.user_id <> p_user_id OR v_request.origin <> 'member_request' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_WITHDRAW_NOT_FOUND');
  END IF;
  IF v_request.status = 'withdrawn' THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'request_id', v_request.id, 'status', 'withdrawn');
  END IF;
  IF v_request.status <> 'requested' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_WITHDRAW_NOT_PENDING', 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_WITHDRAW_CANCEL_PENDING');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  UPDATE public.market_pass_refund_requests SET status = 'withdrawn', withdrawn_at = now() WHERE id = v_request.id;
  PERFORM set_config('market_pass.request_reopen', 'on', true);
  UPDATE public.market_pass_grants
     SET status = 'active', status_reason = 'member_refund_withdrawn', status_changed_at = now(), status_changed_by = p_user_id
   WHERE id = v_request.grant_id AND status = 'refund_pending';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM set_config('market_pass.request_reopen', 'off', true);
  IF v_rows <> 1 THEN
    -- requested 작업의 기간은 늘 refund_pending 이어야 한다 — 아니면 거래 전체를 되돌린다(작업만 withdrawn 이 되지 않게)
    RAISE EXCEPTION 'PASS_REFUND_GRANT_STATE_CHANGED';
  END IF;
  -- 다시 요청 가능 여부(접수 모드·now() — 마감은 결제 승인 시각 기준 원래 마감)
  v_elig := public.get_market_pass_refund_eligibility(v_request.grant_id, now(), NULL);
  RETURN jsonb_build_object('ok', true, 'replay', false, 'request_id', v_request.id, 'status', 'withdrawn',
                            'deadline', v_elig -> 'deadline', 'can_request_again', COALESCE((v_elig ->> 'eligible')::boolean, false));
END;
$fn_withdraw_market_pass_refund_request$;

-- 11-5. 대표 [거절](8판 Q36 b — 대표만, 작업 requested 일 때만, 회원에게 보일 사유 필수·개인정보 모양 검사, 콘솔 '취소 안 됨' 확인 필수,
--   판정이 참이면 경고 확인(p_eligible_acknowledged) 필수). 기간 refund_pending → active. 회원 알림은 route 가 transitioned 로 보낸다.
CREATE OR REPLACE FUNCTION public.reject_market_pass_refund_request(p_actor uuid, p_request_id uuid, p_member_reason text, p_owner_note text, p_provider_not_cancelled_confirmed boolean, p_eligible_acknowledged boolean, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_reject_market_pass_refund_request$
DECLARE
  v_reason text := NULLIF(btrim(p_member_reason), '');
  v_note text := NULLIF(btrim(p_owner_note), '');
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_elig jsonb;
  v_eligible boolean;
  v_label text;
  v_rows integer;
BEGIN
  IF p_request_id IS NULL OR (v_note IS NOT NULL AND char_length(v_note) > 500)
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  IF v_reason IS NULL OR char_length(v_reason) > 300 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REJECT_REASON_INVALID');
  END IF;
  IF cardinality(public.member_facing_text_pii_hits(v_reason)) > 0 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REJECT_REASON_PII');
  END IF;
  IF p_provider_not_cancelled_confirmed IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED');
  END IF;
  -- ① 작업
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.origin <> 'member_request' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status = 'rejected' THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'request_id', v_request.id, 'status', 'rejected', 'transitioned', false,
                              'eligible', v_request.reject_eligible, 'user_id', v_request.user_id);
  END IF;
  IF v_request.status <> 'requested' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_NOT_PENDING', 'status', v_request.status);
  END IF;
  -- ② 주문: 취소 표식을 직접 본다(돈이 돌아가는 중이면 5-3 이 처리)
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REJECT_CANCEL_PENDING');
  END IF;
  -- ③ → ④
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  -- 다음 문장에서 처리 모드 판정(경고용)
  v_elig := public.get_market_pass_refund_eligibility(v_request.grant_id, v_request.requested_at, v_request.id);
  v_eligible := COALESCE((v_elig ->> 'eligible')::boolean, false);
  IF v_eligible AND p_eligible_acknowledged IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REJECT_ACK_REQUIRED', 'eligible', true,
                              'deadline', v_elig -> 'deadline', 'downloadCount', v_elig -> 'downloadCount');
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'rejected', rejected_at = now(), reject_member_reason = v_reason, reject_eligible = v_eligible,
         failure_code = CASE WHEN v_eligible THEN NULL ELSE v_elig ->> 'code' END,
         resolved_by = p_actor, resolved_note = v_note
   WHERE id = v_request.id;
  PERFORM set_config('market_pass.request_reopen', 'on', true);
  UPDATE public.market_pass_grants
     SET status = 'active', status_reason = 'refund_request_rejected', status_changed_at = now(), status_changed_by = p_actor
   WHERE id = v_request.grant_id AND status = 'refund_pending';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM set_config('market_pass.request_reopen', 'off', true);
  IF v_rows <> 1 THEN
    RAISE EXCEPTION 'PASS_REFUND_GRANT_STATE_CHANGED';
  END IF;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_reject', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, NULL,
    jsonb_build_object('eligible', v_eligible, 'code', v_elig ->> 'code', 'request_id', v_request.id, 'requested_at', v_request.requested_at,
                       'deadline', v_elig -> 'deadline', 'download_count', v_elig -> 'downloadCount', 'order_id', v_order.order_id,
                       'reason_length', char_length(v_reason), 'has_owner_note', v_note IS NOT NULL,
                       'eligible_acknowledged', p_eligible_acknowledged IS TRUE, 'console_not_cancelled_confirmed', true,
                       'request', p_request_meta),
    NULL);
  SELECT p.subject_label INTO v_label FROM public.market_pass_products p WHERE p.id = v_grant.product_id;
  RETURN jsonb_build_object('ok', true, 'replay', false, 'request_id', v_request.id, 'status', 'rejected', 'eligible', v_eligible,
                            'code', v_elig ->> 'code', 'transitioned', true, 'user_id', v_request.user_id,
                            'workspace_subject', v_grant.workspace_subject, 'subject_label', v_label, 'reason', v_reason);
END;
$fn_reject_market_pass_refund_request$;
