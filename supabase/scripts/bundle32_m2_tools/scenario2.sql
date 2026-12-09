\set ON_ERROR_STOP on
-- 처리기 실패·재처리·10분 requeue·진행 중 경쟁·기한 지남(scenario.sql 뒤에 이어서)
DO $$
DECLARE o uuid; g uuid; rid uuid; r jsonb;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000006', 'm6@test.com');
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000006', '50000000-0000-0000-0000-000000000401', 'PAYAPP_PASS_F1', '7001', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund('00000000-0000-0000-0000-000000000006', g, '60000000-0000-0000-0000-000000000401') ->> 'request_id')::uuid;
  PERFORM pg_temp.expect('F1 owner', admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL), 'status', 'processing');
  PERFORM pg_temp.expect('F1 fail retryable', fail_market_pass_refund(rid, 'PAYAPP_TIMEOUT', true), 'status', 'retryable_failed');
  PERFORM pg_temp.expect('F1 manual retry pending', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'bank_transfer', 300000, '송금', 'not_cancelled'), 'code', 'PASS_REFUND_RETRY_PENDING');
  PERFORM pg_temp.expect('F1 retry', retry_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid), 'mul_no', '7001');
  PERFORM pg_temp.expect('F1 fail final', fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'manual_required');
  PERFORM pg_temp.expect('F1 in flight', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'bank_transfer', 300000, '송금', 'not_cancelled'), 'code', 'PASS_REFUND_CANCEL_IN_FLIGHT');
  PERFORM pg_temp.expect('F1 amount', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 100000, '콘솔', 'cancelled'), 'code', 'PASS_REFUND_AMOUNT_MISMATCH');
  PERFORM pg_temp.expect('F1 manual', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 300000, '콘솔 취소 확인', 'cancelled'), 'transitioned', 'true');
  -- 수동 완료 뒤 처리기의 늦은 성공 기록 → 이중 환불 의심 아님(provider_admin_cancel), 확인 기록 대상(ⓔ)
  PERFORM pg_temp.expect('F1 late record', record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:7001', now()), 'recorded', 'false');
  PERFORM pg_temp.expect('F1 confirm', confirm_market_pass_cancel_request('00000000-0000-0000-0000-00000000000a', o, '콘솔 취소 완료 확인', NULL), 'closed_method', 'provider_admin_cancel');
END $$;
DO $$
DECLARE o uuid; g uuid; rid uuid;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000006', '50000000-0000-0000-0000-000000000402', 'PAYAPP_PASS_F2', '7002', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund('00000000-0000-0000-0000-000000000006', g, '60000000-0000-0000-0000-000000000402') ->> 'request_id')::uuid;
  PERFORM admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL);
  PERFORM pg_temp.expect('F2 requeue too early', requeue_stuck_market_pass_refund(rid), 'changed', 'false');
  UPDATE market_pass_refund_requests SET last_attempt_at = now() - interval '11 minutes' WHERE id = rid;
  PERFORM pg_temp.expect('F2 batch stuck', jsonb_build_object('n', jsonb_array_length(claim_market_pass_reconciliation_batch(10) -> 'stuckRefunds')), 'n', '1');
  PERFORM pg_temp.expect('F2 requeue', requeue_stuck_market_pass_refund(rid), 'changed', 'true');
  -- 성공 응답은 왔는데 finalize 가 실패한 경우 → 재처리 finalize_only
  PERFORM pg_temp.expect('F2 record on retryable', record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:7002', now()), 'recorded', 'true');
  PERFORM pg_temp.expect('F2 retry finalize only', retry_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid), 'finalize_only', 'true');
  PERFORM pg_temp.expect('F2 finalize', finalize_market_pass_refund(rid, 'payapp-cancel:7002', now(), 'processor'), 'transitioned', 'true');
END $$;
-- 기한 지남: 결제 승인 시각을 과거로 둔 주문
DO $$
DECLARE o uuid; g uuid;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000006', '50000000-0000-0000-0000-000000000403', 'PAYAPP_PASS_F3', NULL, false);
  PERFORM store_market_pass_payapp_request(o, '7003', 'u');
  PERFORM pg_temp.expect('F3 paid old', apply_market_pass_feedback('merchant1', '7003', NULL, 'PAYAPP_PASS_F3', 4, 300000, NULL, 1, now() - interval '9 days', NULL), 'result', 'fulfilled');
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  PERFORM pg_temp.expect('F3 period ended', request_market_pass_refund('00000000-0000-0000-0000-000000000006', g, '60000000-0000-0000-0000-000000000403'), 'code', 'PASS_REFUND_PERIOD_ENDED');
  -- var1 주문번호 불일치(8판): 다른 주문의 mul_no 로 결제완료
  PERFORM pg_temp.expect('ref mismatch', apply_market_pass_feedback('merchant1', '7003', NULL, 'PAYAPP_PASS_F1', 4, 300000, NULL, 1, now(), NULL), 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
END $$;
SELECT pg_temp.expect('no overlap 2', jsonb_build_object('n', (
  SELECT count(*) FROM market_pass_grants a JOIN market_pass_grants b
    ON a.user_id = b.user_id AND a.workspace_subject = b.workspace_subject AND a.id < b.id
   WHERE a.status IN ('active','refund_pending','held') AND b.status IN ('active','refund_pending','held')
     AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at)), 'n', '0');
