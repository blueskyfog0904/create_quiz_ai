\set ON_ERROR_STOP on
-- S4: B1 경계 사례
CREATE OR REPLACE FUNCTION public.t_admin_order(p_user uuid, p_oid text, p_bad_mul text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE o uuid;
BEGIN
  o := t_order(p_user, p_oid, NULL, false, false);
  PERFORM apply_market_pass_feedback('other', '7777' || right(p_oid, 2), NULL, p_oid, 4, 300000, NULL, 1, now(), NULL);
  PERFORM t_expect('admin confirm ' || p_oid, resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'paid_confirmed', '콘솔', p_bad_mul, now(), NULL, NULL, NULL), 'after_status', 'completed');
  RETURN o;
END $$;

-- T1: 정상 11-5 — A 격리 → 수동 완료, B cancel_handled → 장부: A 결제·환불 상쇄, B 없음
DO $$
DECLARE m1 uuid := '00000000-0000-0000-0000-000000000001'; m2 uuid := '00000000-0000-0000-0000-000000000002'; own uuid := '00000000-0000-0000-0000-00000000000a';
  oA uuid; oB uuid; rq uuid;
BEGIN
  oB := t_order(m2, 'PAYAPP_PASS_T1B', NULL, false, false);
  oA := t_admin_order(m1, 'PAYAPP_PASS_T1A', '8101');
  PERFORM apply_market_pass_feedback('merchant1', '8101', NULL, 'PAYAPP_PASS_T1B', 4, 300000, NULL, 1, now(), NULL);
  PERFORM t_expect('T1 mark A', apply_market_pass_feedback('merchant1', '8101', NULL, 'PAYAPP_PASS_T1B', 9, 300000, NULL, 1, now(), now()), 'reference_mismatch', 'true');
  PERFORM t_expect('T1 B no marker', jsonb_build_object('x', (SELECT cancel_feedback_at IS NULL FROM market_pass_orders WHERE id=oB)), 'x', 'true');
  PERFORM t_expect('T1 process A', process_market_pass_cancellation(oA), 'result', 'external_cancel_quarantined');
  PERFORM t_expect('T1 dl blocked', t_dl(m1), 'ok', 'false');
  rq := (SELECT id FROM market_pass_refund_requests WHERE order_id=oA AND status='manual_required');
  PERFORM t_expect('T1 A bank refused', complete_manual_market_pass_refund(own, rq, 'bank_transfer', 300000, 'x', 'not_cancelled'), 'code', 'PASS_REFUND_ALREADY_PROVIDER_CANCELLED');
  PERFORM t_expect('T1 A release refused', release_market_pass_hold(own, t_grant(oA), '사이트 밖', NULL), 'code', 'PASS_HOLD_RELEASE_REFERENCE_MISMATCH');
  PERFORM t_expect('T1 A manual', complete_manual_market_pass_refund(own, rq, 'provider_admin_cancel', 300000, '11-5', 'cancelled'), 'transitioned', 'true');
  PERFORM t_expect('T1 B bank refused', resolve_market_pass_order_review(own, oB, 'cancel_handled', 'x', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
END $$;

-- T2: A 가 통보로 확인된 주문이면 var1 다른 취소는 무시(A·B 모두 그대로)
DO $$
DECLARE m1 uuid := '00000000-0000-0000-0000-000000000001'; m3 uuid := '00000000-0000-0000-0000-000000000003'; oA uuid; oB uuid; r jsonb;
BEGIN
  oA := t_order(m1, 'PAYAPP_PASS_T2A', '8201', true, true);
  oB := t_order(m3, 'PAYAPP_PASS_T2B', NULL, false, false);
  r := apply_market_pass_feedback('merchant1', '8201', NULL, 'PAYAPP_PASS_T2B', 9, 300000, NULL, 1, now(), now());
  PERFORM t_expect('T2 ignored', r, 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
  PERFORM t_expect('T2 A untouched', jsonb_build_object('x', (SELECT cancel_feedback_at IS NULL FROM market_pass_orders WHERE id=oA)), 'x', 'true');
  r := apply_market_pass_feedback('merchant1', NULL, '8201', 'PAYAPP_PASS_T2B', 70, 1000, 300000, 1, now(), now());
  PERFORM t_expect('T2 partial ignored', r, 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
END $$;

-- T3: A 가 이미 계좌이체로 환불된 관리자 확인 주문 → 늦은 X 취소(var1=B) → A 에 표식 → 이중 환불 의심
DO $$
DECLARE m3 uuid := '00000000-0000-0000-0000-000000000003'; m2 uuid := '00000000-0000-0000-0000-000000000002'; own uuid := '00000000-0000-0000-0000-00000000000a';
  oA uuid; oB uuid; rq uuid;
BEGIN
  oB := t_order(m2, 'PAYAPP_PASS_T3B', NULL, false, false);
  oA := t_admin_order(m3, 'PAYAPP_PASS_T3A', '8301');
  rq := (request_market_pass_refund(m3, t_grant(oA), gen_random_uuid()) ->> 'request_id')::uuid;
  PERFORM t_expect('T3 admin only', admin_refund_market_pass(own, rq, NULL, NULL), 'status', 'manual_required');
  PERFORM t_expect('T3 bank', complete_manual_market_pass_refund(own, rq, 'bank_transfer', 300000, '계좌', 'not_cancelled'), 'ok', 'true');
  PERFORM t_expect('T3 mark A', apply_market_pass_feedback('merchant1', '8301', NULL, 'PAYAPP_PASS_T3B', 9, 300000, NULL, 1, now(), now()), 'reference_mismatch', 'true');
  PERFORM t_expect('T3 process A', process_market_pass_cancellation(oA), 'result', 'double_refund_suspected');
END $$;

-- T4: 부분취소(70) X(var1=B) → A 에 부분 표식 → ⑫ → 잔액 승인취소(9) → ④ → 수동 완료(취소됨)
DO $$
DECLARE m1 uuid := '00000000-0000-0000-0000-000000000001'; m2 uuid := '00000000-0000-0000-0000-000000000002'; own uuid := '00000000-0000-0000-0000-00000000000a';
  oA uuid; oB uuid; rq uuid; r jsonb;
BEGIN
  oB := t_order(m2, 'PAYAPP_PASS_T4B', NULL, false, false);
  oA := t_admin_order(m1, 'PAYAPP_PASS_T4A', '8401');
  PERFORM t_expect('T4 mark partial A', apply_market_pass_feedback('merchant1', NULL, '8401', 'PAYAPP_PASS_T4B', 70, 100000, 300000, 1, now(), now()), 'reference_mismatch', 'true');
  PERFORM t_expect('T4 ⑫', process_market_pass_cancellation(oA), 'result', 'partial_cancel_quarantined');
  PERFORM t_expect('T4 remainder', apply_market_pass_feedback('merchant1', '8401', NULL, 'PAYAPP_PASS_T4B', 9, 200000, NULL, 1, now(), now()), 'reference_mismatch', 'true');
  PERFORM t_expect('T4 ④', process_market_pass_cancellation(oA), 'result', 'already_quarantined');
  rq := (SELECT id FROM market_pass_refund_requests WHERE order_id=oA AND status='manual_required');
  r := complete_manual_market_pass_refund(own, rq, 'provider_admin_cancel', 300000, '콘솔 전액 취소', 'cancelled');
  PERFORM t_expect('T4 manual', r, 'transitioned', 'true');
  PERFORM t_expect('T4 B untouched', t_row('market_pass_orders', oB), 'status', 'ready_unknown');
END $$;

-- T5: B 가 이미 승인취소로 failed 된 뒤(B 자체 표식)… X 가 A 에 묶여 있으면 B 의 mul_no 는 없음 → 생략
-- T6: A 와 B 가격이 다를 때(X 는 B 금액) — 취소 금액 불일치로 다시 무시되는지
DO $$
DECLARE m1 uuid := '00000000-0000-0000-0000-000000000001'; m3 uuid := '00000000-0000-0000-0000-000000000003'; own uuid := '00000000-0000-0000-0000-00000000000a';
  oA uuid; oB uuid; n jsonb; a jsonb; o jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean'); v_att uuid := gen_random_uuid(); r jsonb;
BEGIN
  oA := t_admin_order(m1, 'PAYAPP_PASS_T6A', '8601');
  PERFORM save_market_pass_product(own, v_prod, (SELECT revision FROM market_pass_products WHERE id=v_prod), '{"price": 250000}', '가격', NULL);
  n := build_market_pass_checkout_notice(v_prod);
  a := record_market_pass_checkout_ack(m3, v_prod, v_att, n ->> 'sha256', repeat('a', 64));
  o := prepare_market_pass_order(m3, v_prod, v_att, (a->>'ack_id')::uuid, 'card', 250000, 'fp-t6b', 'merchant1', 'PAYAPP_PASS_T6B', 30);
  oB := (o->>'order_uuid')::uuid; PERFORM begin_market_pass_payapp_request(oB);
  r := apply_market_pass_feedback('merchant1', '8601', NULL, 'PAYAPP_PASS_T6B', 9, 250000, NULL, 1, now(), now());
  RAISE NOTICE 'T6 X(250000) cancel var1=B against A(300000) => %', r;
  RAISE NOTICE 'T6 A marker=%', (SELECT cancel_feedback_at IS NOT NULL FROM market_pass_orders WHERE id=oA);
END $$;
