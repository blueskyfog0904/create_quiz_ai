
-- 8. 통보 반영·부여(계획 5-2) -----------------------------------------------------------------------------------
-- 8-1. 부여(내부 — postgres 만). ② 주문 FOR UPDATE → 조건 → ②' profiles FOR NO KEY UPDATE 뒤 withdrawn_at → ③ → ④ → 기간 INSERT → 주문 completed.
--   닫힌 주문·탈퇴 보류 주문은 부르는 쪽이 먼저 거른다. 조건이 안 맞으면 RAISE(돈·권한이 바뀌는 일).
CREATE OR REPLACE FUNCTION public.market_pass_fulfill_order_internal(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_fulfill_order_internal$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_withdrawn_at timestamptz;
  v_start timestamptz;
  v_grant_id uuid;
  v_ends_at timestamptz;
BEGIN
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND
     OR v_order.status IN ('completed', 'refunded')
     OR v_order.grant_id IS NOT NULL
     OR v_order.closed_without_grant_at IS NOT NULL
     OR v_order.mul_no IS NULL
     OR NOT COALESCE((v_order.paid_feedback_at IS NOT NULL AND v_order.paid_amount = v_order.expected_amount)
                     OR v_order.admin_paid_confirmed_at IS NOT NULL, false)
     OR (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
     OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FULFILLABLE';
  END IF;

  -- ②' 탈퇴와 줄을 세운다(anonymize_member 의 profiles FOR UPDATE 와 충돌, 다운로드 기록의 KEY SHARE 와는 충돌하지 않음 — 계획 5-0·C14)
  SELECT p.withdrawn_at INTO v_withdrawn_at FROM public.profiles p WHERE p.id = v_order.user_id FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_USER_NOT_FOUND';
  END IF;
  IF v_withdrawn_at IS NOT NULL THEN
    UPDATE public.market_pass_orders
       SET status = 'manual_review', failure_code = 'PAYMENT_FOR_WITHDRAWN_MEMBER',
           manual_review_reason = '탈퇴한 회원의 결제라 회원권 기간을 만들지 않고 보류했습니다.', reconcile_lease_until = NULL
     WHERE id = v_order.id;
    PERFORM public.market_pass_record_alert('PAYMENT_FOR_WITHDRAWN_MEMBER', 'critical',
      '탈퇴한 회원의 회원권 결제가 들어와 기간을 만들지 않고 보류했습니다. 돈을 돌려준 뒤 보류 주문을 닫아 주세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'user_id', v_order.user_id,
                         'dedupe_key', 'pass_withdrawn_member_payment:' || v_order.id, 'source', 'market_pass_fulfill_order_internal'));
    INSERT INTO public.withdrawn_member_record_events (user_id, kind, ref_id, details)
    VALUES (v_order.user_id, 'late_payment', v_order.id,
            jsonb_build_object('order_id', v_order.order_id, 'amount', v_order.expected_amount, 'product', 'market_pass',
                               'paid_at', COALESCE(v_order.approved_at, v_order.paid_feedback_at, v_order.admin_paid_confirmed_at)))
    ON CONFLICT (user_id, kind, ref_id) WHERE ref_id IS NOT NULL AND kind <> 'market_cash_refund' DO NOTHING;
    RETURN jsonb_build_object('held', 'MEMBER_WITHDRAWN');
  END IF;

  -- ③ 회원·과목 → ④ 기간 행. 새 기간은 살아 있는 기간(active·refund_pending·held)의 가장 늦은 끝(지났으면 지금)부터(D8·3-3)
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_order.user_id::text || ':' || v_order.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT GREATEST(now(), COALESCE(max(g.ends_at), now())) INTO v_start
    FROM public.market_pass_grants g
   WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
     AND g.status IN ('active', 'refund_pending', 'held');
  v_ends_at := v_start + make_interval(days => v_order.duration_days_snapshot);
  INSERT INTO public.market_pass_grants (user_id, workspace_subject, product_id, order_id, duration_days, starts_at, ends_at)
  VALUES (v_order.user_id, v_order.workspace_subject, v_order.product_id, v_order.id, v_order.duration_days_snapshot, v_start, v_ends_at)
  RETURNING id INTO v_grant_id;
  UPDATE public.market_pass_orders
     SET status = 'completed', grant_id = v_grant_id, failure_code = NULL, manual_review_reason = NULL, reconcile_lease_until = NULL
   WHERE id = v_order.id;
  -- 부여로 원인이 사라지는 경보만 닫는다(사람이 봐야 하는 PAYAPP_PAID_AMOUNT_CONFLICT·PAYAPP_DOUBLE_REFUND_SUSPECTED 등은 남김 — 계획 5-2 8판)
  PERFORM public.market_pass_resolve_order_alerts(v_order.id,
    ARRAY['PAYAPP_READY_CANCEL_FAILED', 'PAYAPP_FEEDBACK_MISMATCH', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE', 'PASS_PAID_UNFULFILLED'],
    NULL);
  RETURN jsonb_build_object('ok', true, 'grant_id', v_grant_id, 'starts_at', v_start, 'ends_at', v_ends_at, 'user_id', v_order.user_id);
END;
$fn_market_pass_fulfill_order_internal$;

-- 8-2. 페이앱 통보 반영(계획 5-2 apply — 결과 이름은 5-2 결과 표가 정본). 찾지 못하면 어떤 표에도 쓰지 않고 order_not_found.
--   결과: order_not_found · ignored(+reason) · request_recorded · fulfilled · recorded_pending · already_fulfilled · cancelled_before_fulfillment ·
--         withdrawn_member_hold · closed_order_feedback · expired · unchanged · cancel_marker_recorded · recorded
--   이 함수가 직접 남기는 경보: PASS_HELD_OR_CLOSED_ORDER_FEEDBACK_MISMATCH(critical), PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK(warning — ⑴⁰),
--   PASS_CLOSED_ORDER_PAID_FEEDBACK(warning — ⑷). 셋 다 details 에 회원을 찾는 키(payment_order_id·mul_no·order_id·user_id)를 넣지 않는다.
--   그 밖의 경보(ignored·paid_amount_conflict·pay_type_mismatch·partial_cancel_amount_mismatch)는 처리기가 남긴다(6-4).
CREATE OR REPLACE FUNCTION public.apply_market_pass_feedback(p_userid text, p_mul_no text, p_orig_mul_no text, p_order_id text, p_pay_state integer, p_price integer, p_orig_price integer, p_pay_type integer, p_pay_date timestamp with time zone, p_canceldate timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_apply_market_pass_feedback$
DECLARE
  v_is_marker boolean := p_pay_state IN (9, 64, 70, 71);
  v_lookup_mul_no text;
  v_by_mul_no uuid;
  v_by_order_id uuid;
  v_order_uuid uuid;
  v_order public.market_pass_orders%ROWTYPE;
  v_other public.market_pass_orders%ROWTYPE;
  v_reason text;
  v_already boolean;
  v_amount_conflict boolean := false;
  v_pay_type_mismatch boolean := false;
  v_expected_pay_types integer[];
  v_held boolean;
  v_status_text text;
  v_fulfill jsonb;
  v_error_state text;
  v_reference_mismatch boolean := false;
  v_ref_order_uuid uuid;
  v_ref_order_id_text text;
  v_ref_expected integer;
  v_cancel_expected integer;
BEGIN
  IF p_pay_state IS NULL THEN
    RETURN jsonb_build_object('result', 'ignored', 'reason', 'PAY_STATE_MISSING');
  END IF;

  -- 1. 찾기(잠금 없음). 부분취소(70·71)는 원 결제 번호로 찾는다.
  v_lookup_mul_no := CASE WHEN p_pay_state IN (70, 71) THEN p_orig_mul_no ELSE p_mul_no END;
  IF v_lookup_mul_no IS NOT NULL THEN
    SELECT o.id INTO v_by_mul_no FROM public.market_pass_orders o WHERE o.mul_no = v_lookup_mul_no;
  END IF;
  IF NULLIF(btrim(p_order_id), '') IS NOT NULL THEN
    SELECT o.id INTO v_by_order_id FROM public.market_pass_orders o WHERE o.order_id = p_order_id;
  END IF;
  IF v_by_mul_no IS NOT NULL AND v_by_order_id IS NOT NULL AND v_by_mul_no <> v_by_order_id AND v_is_marker THEN
    -- 취소 계열(9·64·70·71)인데 mul_no 로 찾은 주문(A)이 통보 없이 관리자 결제 확인한 주문이면, 그 결제번호는 사람이 A 에 잘못 넣은 것이고
    --   돈이 실제로 돌아간 결제는 A 에 붙어 있다(11-5 정리 절차 ① — 대표가 콘솔에서 그 결제를 취소). 표식을 A 에 남겨 5-3 ⑦·⑧(⑤)이 A 를 격리하고
    --   대표 수동 완료(provider_admin_cancel)로 A 를 refunded 로 닫게 한다. var1 주문(B)은 건드리지 않는다(B 는 자기 manual_review 절차로 닫는다).
    SELECT * INTO v_other FROM public.market_pass_orders WHERE id = v_by_mul_no FOR UPDATE;
    IF v_other.paid_feedback_at IS NULL AND v_other.admin_paid_confirmed_at IS NOT NULL THEN
      v_reference_mismatch := true;
      v_ref_order_uuid := v_by_order_id;
      -- 돌아간 돈은 B 의 결제다 — 취소 금액은 B 의 주문 금액으로 대조한다(가격이 바뀌어 A·B 금액이 다를 수 있음, n1)
      SELECT o.expected_amount, o.order_id INTO v_ref_expected, v_ref_order_id_text FROM public.market_pass_orders o WHERE o.id = v_ref_order_uuid;
      v_by_order_id := NULL;
    END IF;
  END IF;
  IF v_by_mul_no IS NOT NULL AND v_by_order_id IS NOT NULL AND v_by_mul_no <> v_by_order_id THEN
    -- (8판) 결제완료가 다른 주문의 mul_no 로 왔다: var1 주문이 미부여·열린 상태면 그 주문만 돈 위험 수동 확인으로 옮긴다(mul_no 주문은 그대로)
    IF p_pay_state = 4 THEN
      SELECT * INTO v_other FROM public.market_pass_orders WHERE id = v_by_order_id FOR UPDATE;
      IF v_other.grant_id IS NULL AND v_other.closed_without_grant_at IS NULL
         AND v_other.status NOT IN ('completed', 'refunded', 'manual_review')
         AND NOT EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                          WHERE e.user_id = v_other.user_id AND e.kind = 'late_payment' AND e.ref_id = v_other.id) THEN
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_FEEDBACK_MISMATCH',
               manual_review_reason = '결제완료 통보의 결제번호가 다른 회원권 주문에 붙어 있습니다(PAYAPP_ORDER_REFERENCE_MISMATCH).',
               observed_paid_amount = COALESCE(observed_paid_amount, p_price), reconcile_lease_until = NULL
         WHERE id = v_other.id;
      END IF;
    END IF;
    RETURN jsonb_build_object('result', 'ignored', 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH',
                              'payment_order_id', v_by_order_id, 'order_id', p_order_id);
  END IF;
  v_order_uuid := COALESCE(v_by_mul_no, v_by_order_id);
  IF v_order_uuid IS NULL THEN
    RETURN jsonb_build_object('result', 'order_not_found');
  END IF;

  -- 2. ② 주문 잠금 뒤 검증(충전 apply 68-86·166-187줄과 같은 식)
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_order_uuid FOR UPDATE;
  v_cancel_expected := COALESCE(v_ref_expected, v_order.expected_amount);
  IF p_userid IS DISTINCT FROM v_order.provider_merchant_id THEN
    v_reason := 'PAYAPP_FEEDBACK_MERCHANT_MISMATCH';
  ELSIF p_pay_state IN (9, 64)
        AND p_price IS DISTINCT FROM v_cancel_expected
        AND NOT (p_price IS NOT NULL AND v_order.partial_cancel_amount IS NOT NULL
                 AND p_price = v_cancel_expected - v_order.partial_cancel_amount) THEN
    v_reason := 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH';
  ELSIF p_pay_state IN (70, 71) AND p_orig_price IS DISTINCT FROM v_cancel_expected THEN
    v_reason := 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH';
  ELSIF NOT v_is_marker AND p_price IS DISTINCT FROM v_order.expected_amount THEN
    v_reason := 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH';
  ELSIF v_lookup_mul_no IS NULL OR v_lookup_mul_no !~ '^[0-9]{1,40}$'
        OR (v_order.mul_no IS NOT NULL AND v_order.mul_no <> v_lookup_mul_no) THEN
    v_reason := 'PAYAPP_FEEDBACK_MUL_NO_MISMATCH';
  ELSIF EXISTS (SELECT 1 FROM public.payment_provider_transactions t
                 WHERE t.provider = 'payapp' AND t.provider_transaction_id = v_lookup_mul_no) THEN
    v_reason := 'PASS_MUL_NO_DUPLICATED';
  ELSIF v_order.mul_no IS NULL THEN
    -- mul_no 묶기(찾기 번호 — 부분취소는 원 결제 번호, 계약 시험 ⑲). 결제창 저장과 겹쳐도 같은 값이면 성공.
    BEGIN
      UPDATE public.market_pass_orders SET mul_no = v_lookup_mul_no WHERE id = v_order.id
      RETURNING * INTO v_order;
    EXCEPTION WHEN unique_violation THEN
      v_reason := 'PASS_MUL_NO_DUPLICATED';
    END;
  END IF;

  IF v_reason IS NOT NULL THEN
    v_held := EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                       WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id);
    -- 관측 금액(쓰기 한 번 열): 상태와 상관없이 미부여·닫히지 않은 주문의 결제완료 금액을 남긴다(관리자 결제 확인의 금액 방어)
    IF p_pay_state = 4 AND v_order.grant_id IS NULL AND v_order.closed_without_grant_at IS NULL AND v_order.observed_paid_amount IS NULL THEN
      UPDATE public.market_pass_orders SET observed_paid_amount = p_price WHERE id = v_order.id;
    END IF;
    IF p_pay_state IN (1, 4, 8, 16, 32) THEN
      IF v_held OR v_order.closed_without_grant_at IS NOT NULL THEN
        -- 탈퇴 보류·닫힌 주문은 상태를 바꾸지 않고 경보만(대표가 풀 길이 없는 manual_review 를 만들지 않게)
        PERFORM public.market_pass_record_alert('PASS_HELD_OR_CLOSED_ORDER_FEEDBACK_MISMATCH', 'critical',
          '보류·닫힌 회원권 주문에 검증되지 않은 페이앱 통보가 왔습니다. 페이앱 콘솔에서 결제를 대조하세요.',
          jsonb_build_object('dedupe_key', 'pass_held_order_feedback:' || v_order.id, 'pass_order_uuid', v_order.id,
                             'reason', v_reason, 'pay_state', p_pay_state));
        -- ⑴⁰ 과 같은 이유로 결과에 회원을 찾는 키를 넣지 않는다(닫힌 주문의 경보는 닫을 함수가 없다)
        RETURN jsonb_build_object('result', 'ignored', 'reason', v_reason, 'alert_recorded', true);
      ELSIF v_order.grant_id IS NULL AND v_order.status NOT IN ('completed', 'refunded', 'manual_review') THEN
        UPDATE public.market_pass_orders
           SET status = 'manual_review',
               failure_code = CASE WHEN v_reason = 'PASS_MUL_NO_DUPLICATED' THEN 'PASS_MUL_NO_DUPLICATED' ELSE 'PAYAPP_FEEDBACK_MISMATCH' END,
               manual_review_reason = left(format('페이앱 통보 검증 실패: %s', v_reason), 500),
               reconcile_lease_until = NULL
         WHERE id = v_order.id;
      END IF;
    END IF;
    RETURN jsonb_build_object('result', 'ignored', 'reason', v_reason, 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;

  -- 표시용 상태는 진행 순위(1 < 10 < 8·16·32 < 4 < 70·71 < 9·64)가 낮은 값으로 되돌리지 않는다(충전과 같음)
  v_status_text := CASE
    WHEN CASE v_order.provider_status WHEN '1' THEN 1 WHEN '10' THEN 2 WHEN '8' THEN 3 WHEN '16' THEN 3 WHEN '32' THEN 3 WHEN '4' THEN 4 WHEN '70' THEN 5 WHEN '71' THEN 5 WHEN '9' THEN 6 WHEN '64' THEN 6 ELSE 0 END
         >= CASE p_pay_state::text WHEN '1' THEN 1 WHEN '10' THEN 2 WHEN '8' THEN 3 WHEN '16' THEN 3 WHEN '32' THEN 3 WHEN '4' THEN 4 WHEN '70' THEN 5 WHEN '71' THEN 5 WHEN '9' THEN 6 WHEN '64' THEN 6 ELSE 0 END
      THEN v_order.provider_status
    ELSE p_pay_state::text
  END;

  -- 3. 취소 표식(9·64 승인취소, 70·71 부분취소): 표식·금액만 기록. 닫힌·보류 주문도 기록한다(처리는 5-3).
  IF v_is_marker THEN
    -- 취소 시각은 통보를 받은 시각(cancel_feedback_at)으로 둔다. p_canceldate(페이앱 canceldate)는 일부러 쓰지 않는다 —
    --   페이앱 날짜 글을 해석하지 않으며, 받은 시각은 실제 취소보다 조금 늦을 뿐 돈 판단에 쓰이지 않는다(provider_cancelled_at 도 이 값).
    IF p_pay_state IN (9, 64) THEN
      v_already := v_order.cancel_feedback_at IS NOT NULL;
      UPDATE public.market_pass_orders
         SET cancel_feedback_at = COALESCE(cancel_feedback_at, now()),
             cancel_amount = COALESCE(cancel_amount, p_price),
             reference_mismatch_order_id = COALESCE(reference_mismatch_order_id, v_ref_order_uuid),
             provider_status = v_status_text
       WHERE id = v_order.id;
    ELSE
      v_already := v_order.partial_cancel_feedback_at IS NOT NULL;
      v_amount_conflict := v_order.partial_cancel_amount IS NOT NULL AND p_price IS DISTINCT FROM v_order.partial_cancel_amount;
      UPDATE public.market_pass_orders
         SET partial_cancel_feedback_at = COALESCE(partial_cancel_feedback_at, now()),
             partial_cancel_amount = CASE WHEN partial_cancel_amount IS NULL AND p_price BETWEEN 1 AND expected_amount - 1 THEN p_price
                                          ELSE partial_cancel_amount END,
             reference_mismatch_order_id = COALESCE(reference_mismatch_order_id, v_ref_order_uuid),
             provider_status = v_status_text
       WHERE id = v_order.id;
    END IF;
    IF v_reference_mismatch THEN
      SELECT * INTO v_other FROM public.market_pass_orders WHERE id = v_ref_order_uuid;
    END IF;
    IF v_reference_mismatch AND v_other.closed_without_grant_method = 'bank_transfer' THEN
      -- B 를 이미 계좌이체로 닫았는데(11-5 위반) 그 결제가 페이앱에서도 취소됨 — 실제 이중 환불. 5-3 ② 와 같은 문구·키.
      PERFORM public.market_pass_record_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '계좌이체로 돌려준 회원권 결제가 페이앱에서도 취소되었습니다(이중 환불 의심).',
        jsonb_build_object('payment_order_id', v_other.id, 'order_id', v_other.order_id, 'mul_no', v_other.mul_no,
                           'source', 'closed_order_bank_transfer', 'marker', CASE WHEN p_pay_state IN (9, 64) THEN 'cancel' ELSE 'partial_cancel' END,
                           'attached_order_uuid', v_order.id));
    ELSIF v_reference_mismatch AND v_other.closed_without_grant_at IS NULL
          AND NOT (v_other.status IN ('expired', 'failed') AND v_other.paid_feedback_at IS NULL AND v_other.admin_paid_confirmed_at IS NULL
                   AND v_other.observed_paid_amount IS NULL) THEN
      -- B 쪽 경보(n3): B 에는 표식이 없지만 B 회원의 결제는 페이앱이 카드로 돌려줬다 — B 를 계좌이체로 닫으면 이중 환불이다.
      --   키는 B 의 payment_order_id. 해소: B 를 닫을 때(resolve), B 가 결제 증거 없이 expired·failed 가 될 때, A 를 수동 완료할 때.
      --   B 가 이미 '취소됨'·취소 요청으로 닫혔거나 결제 증거 없이 끝났으면 남기지 않는다. A 의 mul_no·회원 키는 넣지 않는다.
      PERFORM public.market_pass_record_alert('PASS_REFERENCE_MISMATCH_CANCEL', 'critical',
        format('이 회원권 주문(%s)의 결제가 관리자 결제 확인으로 다른 주문(%s)에 잘못 붙어 있었고, 그 결제가 페이앱에서 취소되었습니다(돈은 이 주문 회원의 카드로 돌아감). 이 주문은 ''취소됨''+콘솔 취소로만 닫고, 계좌로 다시 보내지 마세요.',
               v_ref_order_id_text, v_order.order_id),
        jsonb_build_object('payment_order_id', v_ref_order_uuid, 'order_id', v_ref_order_id_text, 'attached_order_uuid', v_order.id,
                           'pay_state', p_pay_state, 'source', 'apply_market_pass_feedback'));
    END IF;
    RETURN jsonb_build_object('result', 'cancel_marker_recorded',
      'marker', CASE WHEN p_pay_state IN (9, 64) THEN 'cancel' ELSE 'partial_cancel' END,
      'already_recorded', v_already, 'partial_cancel_amount_mismatch', v_amount_conflict,
      'reference_mismatch', v_reference_mismatch, 'reference_order_uuid', v_ref_order_uuid,
      'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;

  -- 4. 결제 요청(1): 기록만
  IF p_pay_state = 1 THEN
    UPDATE public.market_pass_orders SET provider_status = v_status_text WHERE id = v_order.id;
    RETURN jsonb_build_object('result', 'request_recorded', 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;

  -- 5. 결제완료(4) — 처음 맞는 줄에서 끝
  IF p_pay_state = 4 THEN
    -- ⑴⁰ 관리자 결제 확인 주문에 var1 없는 결제완료: 아무것도 기록하지 않는다(공용 계정 보호 — 6판, 7판 대표 확정 ⓑ)
    IF v_order.admin_paid_confirmed_at IS NOT NULL AND v_order.paid_feedback_at IS NULL AND NULLIF(btrim(p_order_id), '') IS NULL THEN
      PERFORM public.market_pass_record_alert('PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK', 'warning',
        '관리자가 결제 확인한 회원권 주문의 결제번호로 주문번호 없는 결제완료가 왔습니다. 페이앱 콘솔에서 이 사이트 결제인지 대조하세요.',
        jsonb_build_object('dedupe_key', 'pass_admin_unverified_feedback:' || v_order.id, 'pass_order_uuid', v_order.id, 'pay_state', p_pay_state));
      -- 결과에 회원을 찾는 키(payment_order_id·order_id·mul_no·user_id)를 넣지 않는다 — 처리기의 공통 경보 분기가 eventDetails 로 옮기면
      --   닫을 함수가 없는 경보가 그 회원의 탈퇴를 영구히 막는다. 경보는 위에서 회원권 전용으로 남겼다(alert_recorded).
      RETURN jsonb_build_object('result', 'ignored', 'reason', 'PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK', 'alert_recorded', true);
    END IF;
    -- ⑴ 결제 사실 기록(처음 값 유지)
    v_amount_conflict := v_order.paid_amount IS NOT NULL AND v_order.paid_amount <> p_price;
    SELECT pm.provider_pay_types INTO v_expected_pay_types
      FROM public.payment_methods pm WHERE pm.code = v_order.payment_method_code AND pm.provider = 'payapp';
    v_pay_type_mismatch := p_pay_type IS NULL OR v_expected_pay_types IS NULL OR NOT (p_pay_type = ANY (v_expected_pay_types));
    UPDATE public.market_pass_orders
       SET paid_feedback_at = COALESCE(paid_feedback_at, now()),
           paid_amount = COALESCE(paid_amount, p_price),
           approved_at = COALESCE(approved_at, p_pay_date),
           pay_type = COALESCE(pay_type, p_pay_type),
           provider_status = v_status_text
     WHERE id = v_order.id
    RETURNING * INTO v_order;
    -- ⑵ 취소·부분취소 표식(해제된 승인취소 표식은 없는 것으로 봄)
    IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
      RETURN jsonb_build_object('result', 'cancelled_before_fulfillment', 'payment_order_id', v_order.id, 'order_id', v_order.order_id,
                                'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
    END IF;
    -- ⑶ 이미 부여
    IF v_order.grant_id IS NOT NULL THEN
      RETURN jsonb_build_object('result', 'already_fulfilled', 'payment_order_id', v_order.id, 'order_id', v_order.order_id,
                                'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
    END IF;
    -- ⑷ 닫힌 주문의 늦은 결제완료: 상태 그대로, 경보(details 에 회원을 찾는 키 없음 — 7판)
    IF v_order.closed_without_grant_at IS NOT NULL THEN
      PERFORM public.market_pass_record_alert('PASS_CLOSED_ORDER_PAID_FEEDBACK', 'warning',
        '돈을 돌려주고 닫은 회원권 주문에 결제완료 통보가 늦게 왔습니다. 페이앱 콘솔에서 결제·취소 상태를 확인하세요.',
        jsonb_build_object('dedupe_key', 'pass_closed_order_paid_feedback:' || v_order.id, 'pass_order_uuid', v_order.id));
      RETURN jsonb_build_object('result', 'closed_order_feedback', 'payment_order_id', v_order.id, 'order_id', v_order.order_id,
                                'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
    END IF;
    -- ⑸ 탈퇴 보류 주문(닫기 전): 상태 그대로
    IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN
      RETURN jsonb_build_object('result', 'withdrawn_member_hold', 'closed', false, 'payment_order_id', v_order.id, 'order_id', v_order.order_id,
                                'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
    END IF;
    -- ⑹ 앞: 결제창 요청 선점 전(preparing) 주문은 fulfillment_pending 으로 갈 수 없다(전이 표). 정상 흐름에서는 생기지 않지만
    --   여기서 RAISE 하면 통보가 끝없이 재시도되므로, 돈 위험 수동 확인으로 옮기고 경보를 남긴 뒤 기록만 한 것으로 끝낸다.
    IF v_order.status = 'preparing' THEN
      UPDATE public.market_pass_orders
         SET status = 'manual_review', failure_code = 'PAYAPP_FEEDBACK_MISMATCH', reconcile_lease_until = NULL,
             manual_review_reason = '결제창 요청 전 상태(preparing)의 회원권 주문에 결제완료가 왔습니다.'
       WHERE id = v_order.id;
      PERFORM public.market_pass_record_alert('PAYAPP_FEEDBACK_MISMATCH', 'critical',
        '결제창 요청 전 상태의 회원권 주문에 결제완료가 왔습니다. 페이앱 콘솔에서 결제를 확인한 뒤 결제 확인 또는 환불로 처리하세요.',
        jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                           'source', 'apply_market_pass_feedback', 'reason', 'PAID_WHILE_PREPARING'));
      RETURN jsonb_build_object('result', 'recorded_pending', 'reason', 'PAID_WHILE_PREPARING', 'payment_order_id', v_order.id,
                                'order_id', v_order.order_id, 'user_id', v_order.user_id,
                                'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
    END IF;
    -- ⑹ 부여(주문 상태를 거르지 않는다 — 늦은 유효 결제완료도 부여, 8판). 부여 예외는 삼켜 대사가 다시 한다.
    UPDATE public.market_pass_orders
       SET status = 'fulfillment_pending', failure_code = NULL, manual_review_reason = NULL,
           fulfillment_attempts = 0, reconcile_lease_until = NULL
     WHERE id = v_order.id;
    BEGIN
      v_fulfill := public.market_pass_fulfill_order_internal(v_order.id);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_error_state = RETURNED_SQLSTATE;
      v_fulfill := NULL;
    END;
    RETURN jsonb_build_object(
      'result', CASE WHEN v_fulfill IS NULL THEN 'recorded_pending' WHEN v_fulfill ? 'held' THEN 'withdrawn_member_hold' ELSE 'fulfilled' END,
      'payment_order_id', v_order.id, 'order_id', v_order.order_id, 'user_id', v_order.user_id,
      'grant_id', v_fulfill -> 'grant_id', 'fulfillment_error_state', v_error_state,
      'paid_amount_conflict', v_amount_conflict, 'pay_type_mismatch', v_pay_type_mismatch);
  END IF;

  -- 6. 요청 취소(8·16·32): 결제·관리자 확인·취소 표식이 모두 없고 미결제 상태일 때만 만료
  IF p_pay_state IN (8, 16, 32) THEN
    UPDATE public.market_pass_orders SET provider_status = v_status_text WHERE id = v_order.id;
    IF v_order.grant_id IS NULL AND v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NULL
       AND v_order.observed_paid_amount IS NULL
       AND v_order.cancel_feedback_at IS NULL AND v_order.partial_cancel_feedback_at IS NULL
       AND (v_order.status IN ('ready', 'ready_unknown')
            OR (v_order.status = 'manual_review' AND v_order.failure_code = 'PAYAPP_READY_CANCEL_FAILED')) THEN
      UPDATE public.market_pass_orders
         SET status = 'expired', failure_code = 'PAYAPP_REQUEST_CANCELLED', reconcile_lease_until = NULL
       WHERE id = v_order.id;
      PERFORM public.market_pass_resolve_order_alerts(v_order.id, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
      RETURN jsonb_build_object('result', 'expired', 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
    END IF;
    RETURN jsonb_build_object('result', 'unchanged', 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;

  -- 7. 그 밖의 상태: 기록만
  UPDATE public.market_pass_orders SET provider_status = v_status_text WHERE id = v_order.id;
  RETURN jsonb_build_object('result', 'recorded', 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
END;
$fn_apply_market_pass_feedback$;

-- 8-3. 대사의 부여 재시도(계획 5-2 retry — 충전 retry_payapp_fulfillment 와 같은 틀). 예외는 하위 블록에서 잡고 시도 수 +1 을 바깥 거래에서 커밋.
CREATE OR REPLACE FUNCTION public.retry_market_pass_fulfillment(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_retry_market_pass_fulfillment$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_fulfill jsonb;
  v_error_state text;
  v_attempts integer;
BEGIN
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.grant_id IS NOT NULL THEN
    RETURN jsonb_build_object('result', 'already_fulfilled', 'payment_order_id', v_order.id);
  END IF;
  IF v_order.status <> 'fulfillment_pending'
     OR (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
     OR v_order.partial_cancel_feedback_at IS NOT NULL
     OR v_order.closed_without_grant_at IS NOT NULL
     OR (v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NULL)
     OR (v_order.admin_paid_confirmed_at IS NULL AND v_order.paid_amount IS DISTINCT FROM v_order.expected_amount) THEN
    RETURN jsonb_build_object('result', 'not_retryable', 'payment_order_id', v_order.id, 'status', v_order.status);
  END IF;
  BEGIN
    v_fulfill := public.market_pass_fulfill_order_internal(v_order.id);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_error_state = RETURNED_SQLSTATE;
    v_fulfill := NULL;
  END;
  IF v_fulfill IS NOT NULL THEN
    RETURN jsonb_build_object('result', CASE WHEN v_fulfill ? 'held' THEN 'withdrawn_member_hold' ELSE 'fulfilled' END,
                              'payment_order_id', v_order.id, 'user_id', v_order.user_id, 'grant_id', v_fulfill -> 'grant_id');
  END IF;
  UPDATE public.market_pass_orders
     SET fulfillment_attempts = fulfillment_attempts + 1, last_reconciled_at = now()
   WHERE id = v_order.id
  RETURNING fulfillment_attempts INTO v_attempts;
  IF v_attempts >= 3 THEN
    UPDATE public.market_pass_orders
       SET status = 'manual_review', failure_code = 'PASS_FULFILLMENT_RETRY_EXHAUSTED',
           manual_review_reason = left(format('회원권 부여를 %s회 실패했습니다(%s).', v_attempts, COALESCE(v_error_state, '-')), 500),
           reconcile_lease_until = NULL
     WHERE id = v_order.id AND status = 'fulfillment_pending';
    PERFORM public.market_pass_record_alert('PASS_FULFILLMENT_RETRY_EXHAUSTED', 'critical',
      '결제가 확인된 회원권 주문의 기간 부여가 여러 번 실패해 판매를 멈춥니다. 원인을 확인한 뒤 결제 확인 또는 환불로 처리하세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'attempts', v_attempts, 'error_state', v_error_state));
    RETURN jsonb_build_object('result', 'retry_exhausted', 'payment_order_id', v_order.id, 'attempts', v_attempts, 'error_state', v_error_state);
  END IF;
  RETURN jsonb_build_object('result', 'retry_failed', 'payment_order_id', v_order.id, 'attempts', v_attempts, 'error_state', v_error_state);
END;
$fn_retry_market_pass_fulfillment$;

-- 8-4. 대사의 끝 상태 바꾸기(계획 5-2 — 읽은 상태와 다르면 바꾸지 않는다, C17). manual_review 로 보낼 때 돈 위험 경보를 같은 거래에 남긴다.
--   대사가 읽는 미결제 상태(preparing·ready_unknown·ready·fulfillment_pending)에서만 — manual_review 등 돈 위험 주문은 이 함수로 닫지 않는다.
--   expired·failed 는 결제 표식·관리자 확인·관측 금액이 모두 없을 때만.
CREATE OR REPLACE FUNCTION public.mark_market_pass_order_terminal(p_order_uuid uuid, p_expected_status text, p_status text, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_mark_market_pass_order_terminal$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
BEGIN
  IF p_order_uuid IS NULL OR p_status NOT IN ('expired', 'failed', 'manual_review')
     OR p_expected_status IS NULL OR p_expected_status NOT IN ('preparing', 'ready_unknown', 'ready', 'fulfillment_pending')
     OR p_code IS NULL OR p_code !~ '^[A-Z][A-Z0-9_]{0,79}$' THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.status <> p_expected_status THEN
    RETURN jsonb_build_object('ok', true, 'changed', false, 'status', v_order.status);
  END IF;
  IF v_order.grant_id IS NOT NULL OR v_order.closed_without_grant_at IS NOT NULL
     OR (p_status IN ('expired', 'failed') AND (v_order.paid_feedback_at IS NOT NULL OR v_order.admin_paid_confirmed_at IS NOT NULL
                                               OR v_order.observed_paid_amount IS NOT NULL)) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PAID_ORDER_NOT_TERMINABLE', 'status', v_order.status);
  END IF;
  UPDATE public.market_pass_orders
     SET status = p_status, failure_code = p_code, reconcile_lease_until = NULL, last_reconciled_at = now(),
         manual_review_reason = CASE WHEN p_status = 'manual_review' THEN p_code ELSE manual_review_reason END
   WHERE id = v_order.id;
  IF p_status IN ('expired', 'failed') THEN
    -- 결제 증거 없이 끝난 주문: B1 의 B 쪽 경보를 닫는다(닫을 함수가 따로 없다 — 재검토 p1)
    PERFORM public.market_pass_resolve_order_alerts(v_order.id, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
  END IF;
  IF p_status = 'manual_review' THEN
    PERFORM public.market_pass_record_alert(p_code, 'critical',
      CASE p_code
        WHEN 'PAYAPP_READY_CANCEL_FAILED' THEN '만료된 회원권 결제 요청을 2시간 동안 취소하지 못했습니다. 페이앱 콘솔에서 결제 여부를 확인하세요.'
        WHEN 'PASS_FULFILLMENT_NOT_RETRYABLE' THEN '결제된 회원권 주문의 기간 부여를 다시 시도할 수 없어 수동 확인으로 보냈습니다.'
        ELSE '회원권 주문을 수동 확인으로 보냈습니다.'
      END,
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                         'source', 'mark_market_pass_order_terminal'));
  END IF;
  RETURN jsonb_build_object('ok', true, 'changed', true, 'status', p_status);
END;
$fn_mark_market_pass_order_terminal$;
