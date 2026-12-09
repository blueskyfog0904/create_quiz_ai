\set ON_ERROR_STOP on
-- 재검토 3차 p1·p2: B 쪽 경보의 생성 조건과 해소
CREATE OR REPLACE FUNCTION pg_temp.open_codes(p_order uuid) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('codes', COALESCE(string_agg(code, ',' ORDER BY code), '-')) FROM payment_reconciliation_alerts
   WHERE resolved_at IS NULL AND details ->> 'payment_order_id' = p_order::text $$;
CREATE OR REPLACE FUNCTION pg_temp.ab(p_tag text, p_mul text, OUT a uuid, OUT b uuid) LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO profiles (id, email) VALUES (gen_random_uuid(), p_tag || 'a@test.com'), (gen_random_uuid(), p_tag || 'b@test.com');
  a := pg_temp.paid_order((SELECT id FROM profiles WHERE email = p_tag || 'a@test.com'), gen_random_uuid(), 'PAYAPP_PASS_' || p_tag || 'A', NULL, false);
  b := pg_temp.paid_order((SELECT id FROM profiles WHERE email = p_tag || 'b@test.com'), gen_random_uuid(), 'PAYAPP_PASS_' || p_tag || 'B', NULL, false);
  PERFORM mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM pg_temp.expect(p_tag || ' A confirmed', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', a, 'paid_confirmed', '콘솔', p_mul, now(), NULL, NULL, NULL), 'after_status', 'completed');
END $$;
DO $$
DECLARE a uuid; b uuid; rid uuid;
BEGIN
  -- S5a: B 를 먼저 '취소됨'+콘솔 취소로 닫음 → X 취소 → B 경보 없음
  SELECT * INTO a, b FROM pg_temp.ab('K1', '9301');
  PERFORM apply_market_pass_feedback('merchant1', '9301', NULL, 'PAYAPP_PASS_K1B', 4, 300000, NULL, 1, now(), NULL);
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '콘솔', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
  PERFORM pg_temp.expect('S5a mark A', apply_market_pass_feedback('merchant1', '9301', NULL, 'PAYAPP_PASS_K1B', 9, 300000, NULL, 1, NULL, now()), 'reference_mismatch', 'true');
  PERFORM pg_temp.expect('S5a no B alert', pg_temp.open_codes(b), 'codes', '-');
  -- S5b: B 를 먼저 계좌이체로 닫음 → X 취소 → 이중 환불 의심(5-3 ② 와 같은 코드)
  SELECT * INTO a, b FROM pg_temp.ab('K2', '9302');
  PERFORM apply_market_pass_feedback('merchant1', '9302', NULL, 'PAYAPP_PASS_K2B', 4, 300000, NULL, 1, now(), NULL);
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '계좌', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL);
  PERFORM apply_market_pass_feedback('merchant1', '9302', NULL, 'PAYAPP_PASS_K2B', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('S5b double refund on B', pg_temp.open_codes(b), 'codes', 'PAYAPP_DOUBLE_REFUND_SUSPECTED');
  -- S5c: B 가 ready_unknown(결제완료 유실) → X 취소 → B 경보 → B 만료(결제 증거 없음)로 해소
  SELECT * INTO a, b FROM pg_temp.ab('K3', '9303');
  PERFORM apply_market_pass_feedback('merchant1', '9303', NULL, 'PAYAPP_PASS_K3B', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('S5c B alert', pg_temp.open_codes(b), 'codes', 'PASS_REFERENCE_MISMATCH_CANCEL');
  PERFORM pg_temp.expect('S5c expire B', mark_market_pass_order_terminal(b, 'ready_unknown', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED'), 'changed', 'true');
  PERFORM pg_temp.expect('S5c B alert resolved', pg_temp.open_codes(b), 'codes', '-');
  -- S5e: B 가 manual_review 로 열려 있는 채 A 수동 완료 → B 경보 해소(B 의 닫기 가드는 그대로)
  SELECT * INTO a, b FROM pg_temp.ab('K4', '9304');
  PERFORM apply_market_pass_feedback('merchant1', '9304', NULL, 'PAYAPP_PASS_K4B', 4, 300000, NULL, 1, now(), NULL);
  PERFORM apply_market_pass_feedback('merchant1', '9304', NULL, 'PAYAPP_PASS_K4B', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('S5e B alert', pg_temp.open_codes(b), 'codes', 'PASS_REFERENCE_MISMATCH_CANCEL');
  PERFORM process_market_pass_cancellation(a);
  SELECT id INTO rid FROM market_pass_refund_requests WHERE order_id = a AND status = 'manual_required';
  PERFORM pg_temp.expect('S5e A manual', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 300000, '11-5', 'cancelled'), 'transitioned', 'true');
  PERFORM pg_temp.expect('S5e B alert resolved', pg_temp.open_codes(b), 'codes', '-');
  PERFORM pg_temp.expect('S5e B guard still', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '계좌', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
END $$;
