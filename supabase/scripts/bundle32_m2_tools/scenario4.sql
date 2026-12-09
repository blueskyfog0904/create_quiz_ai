\set ON_ERROR_STOP on
-- 재검토 n1~n3: A(300,000) 에 B(250,000 — 가격 변경 뒤) 결제번호가 잘못 붙은 경우
DO $$
DECLARE a uuid; b uuid; ga uuid; r jsonb; rid uuid; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean');
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000011', 'm11@test.com'), ('00000000-0000-0000-0000-000000000012', 'm12@test.com');
  a := pg_temp.paid_order('00000000-0000-0000-0000-000000000011', '50000000-0000-0000-0000-000000000701', 'PAYAPP_PASS_JA', NULL, false);
  PERFORM save_market_pass_product('00000000-0000-0000-0000-00000000000a', v_prod, (SELECT revision FROM market_pass_products WHERE id = v_prod), '{"price": 250000}', '가격 변경', NULL);
  DECLARE n jsonb; ak jsonb; o jsonb;
  BEGIN
    n := build_market_pass_checkout_notice(v_prod);
    ak := record_market_pass_checkout_ack('00000000-0000-0000-0000-000000000012', v_prod, '50000000-0000-0000-0000-000000000702', n ->> 'sha256', repeat('a', 64));
    o := prepare_market_pass_order('00000000-0000-0000-0000-000000000012', v_prod, '50000000-0000-0000-0000-000000000702', (ak->>'ack_id')::uuid, 'card', 250000, 'fp', 'merchant1', 'PAYAPP_PASS_JB', 30);
    b := (o->>'order_uuid')::uuid;
    PERFORM begin_market_pass_payapp_request(b);
  END;
  PERFORM mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM pg_temp.expect('n A confirmed with X', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', a, 'paid_confirmed', '콘솔', '9101', now(), NULL, NULL, NULL), 'after_status', 'completed');
  SELECT id INTO ga FROM market_pass_grants WHERE order_id = a;
  PERFORM apply_market_pass_feedback('merchant1', '9101', NULL, 'PAYAPP_PASS_JB', 4, 250000, NULL, 1, now(), NULL);
  -- n1: 250,000 취소(var1=B)가 A 에 기록된다
  r := apply_market_pass_feedback('merchant1', '9101', NULL, 'PAYAPP_PASS_JB', 9, 250000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('n1 marker on A (B amount)', r, 'result', 'cancel_marker_recorded');
  PERFORM pg_temp.expect('n1 reference order', r, 'reference_order_uuid', b::text);
  PERFORM pg_temp.expect('n1 A reference column', (SELECT to_jsonb(o) FROM market_pass_orders o WHERE id = a), 'reference_mismatch_order_id', b::text);
  PERFORM pg_temp.expect('n3 alert on B', (SELECT to_jsonb(x) FROM payment_reconciliation_alerts x WHERE code = 'PASS_REFERENCE_MISMATCH_CANCEL' AND resolved_at IS NULL), 'payment_order_id', NULL);
  PERFORM pg_temp.expect('n3 alert key B', (SELECT x.details FROM payment_reconciliation_alerts x WHERE code = 'PASS_REFERENCE_MISMATCH_CANCEL' AND resolved_at IS NULL), 'payment_order_id', b::text);
  r := process_market_pass_cancellation(a);
  PERFORM pg_temp.expect('n1 A quarantined', r, 'result', 'external_cancel_quarantined');
  PERFORM pg_temp.expect('n2 A alert text', (SELECT to_jsonb(x) FROM payment_reconciliation_alerts x WHERE code = 'PAYAPP_EXTERNAL_CANCEL' AND details->>'payment_order_id' = a::text),
    'message', (SELECT message FROM payment_reconciliation_alerts x WHERE code = 'PAYAPP_EXTERNAL_CANCEL' AND details->>'payment_order_id' = a::text AND message LIKE '다른 회원권 주문의 결제가%'));
  -- n2: 격리 해제 거절
  PERFORM pg_temp.expect('n2 release refused', release_market_pass_hold('00000000-0000-0000-0000-00000000000a', ga, '콘솔에 var1=B 로 보임', NULL), 'code', 'PASS_HOLD_RELEASE_REFERENCE_MISMATCH');
  SELECT id INTO rid FROM market_pass_refund_requests WHERE order_id = a AND status = 'manual_required';
  PERFORM pg_temp.expect('n2 A manual complete', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 300000, '11-5 정리', 'cancelled'), 'transitioned', 'true');
  -- n3: B 는 계좌이체·취소 안 됨으로 닫을 수 없다
  PERFORM pg_temp.expect('n3 B bank refused', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '송금', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
  PERFORM pg_temp.expect('n3 B cancel request refused', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '취소 요청', NULL, NULL, 'payapp_cancel_request', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
  PERFORM pg_temp.expect('n3 B close cancelled', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '콘솔 취소로 돌려줌', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'after_status', 'failed');
  PERFORM pg_temp.expect('n3 B alert resolved', jsonb_build_object('n', (SELECT count(*) FROM payment_reconciliation_alerts WHERE code = 'PASS_REFERENCE_MISMATCH_CANCEL' AND resolved_at IS NULL)), 'n', '0');
  PERFORM save_market_pass_product('00000000-0000-0000-0000-00000000000a', v_prod, (SELECT revision FROM market_pass_products WHERE id = v_prod), '{"price": 300000}', '가격 되돌림', NULL);
END $$;
