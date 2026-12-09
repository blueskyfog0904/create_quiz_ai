\set ON_ERROR_STOP on
-- 검토 반영 시나리오(scenario.sql·scenario2.sql 뒤에 이어서)
-- B1: 11-5 정리 ① — 대표가 B 의 결제번호 X 로 A 를 결제 확인 → X 결제완료(var1=B) → B manual_review → 콘솔 취소(var1=B) → A 격리 → 수동 완료 → A refunded
DO $$
DECLARE a uuid; b uuid; ga uuid; r jsonb; rid uuid;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000007', 'm7@test.com'), ('00000000-0000-0000-0000-000000000008', 'm8@test.com');
  a := pg_temp.paid_order('00000000-0000-0000-0000-000000000007', '50000000-0000-0000-0000-000000000501', 'PAYAPP_PASS_GA', NULL, false);
  b := pg_temp.paid_order('00000000-0000-0000-0000-000000000008', '50000000-0000-0000-0000-000000000502', 'PAYAPP_PASS_GB', NULL, false);
  PERFORM mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM pg_temp.expect('B1 A paid_confirmed with X', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', a, 'paid_confirmed', '콘솔(잘못 대조)', '8001', now(), NULL, NULL, NULL), 'after_status', 'completed');
  SELECT id INTO ga FROM market_pass_grants WHERE order_id = a;
  r := apply_market_pass_feedback('merchant1', '8001', NULL, 'PAYAPP_PASS_GB', 4, 300000, NULL, 1, now(), NULL);
  PERFORM pg_temp.expect('B1 paid X var1=B ignored', r, 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
  PERFORM pg_temp.expect('B1 B manual_review', (SELECT to_jsonb(o) FROM market_pass_orders o WHERE id = b), 'failure_code', 'PAYAPP_FEEDBACK_MISMATCH');
  r := apply_market_pass_feedback('merchant1', '8001', NULL, 'PAYAPP_PASS_GB', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('B1 cancel var1=B marks A', r, 'result', 'cancel_marker_recorded');
  PERFORM pg_temp.expect('B1 cancel on A', r, 'payment_order_id', a::text);
  PERFORM pg_temp.expect('B1 reference flag', r, 'reference_mismatch', 'true');
  PERFORM pg_temp.expect('B1 dl blocked by marker', reserve_market_pass_download('00000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', NULL, NULL), 'code', 'PASS_ON_HOLD');
  r := process_market_pass_cancellation(a);
  PERFORM pg_temp.expect('B1 A quarantined', r, 'result', 'external_cancel_quarantined');
  PERFORM pg_temp.expect('B1 A grant held', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = ga), 'status', 'held');
  PERFORM pg_temp.expect('B1 B untouched', (SELECT to_jsonb(o) FROM market_pass_orders o WHERE id = b), 'status', 'manual_review');
  PERFORM pg_temp.expect('B1 B no marker', jsonb_build_object('x', (SELECT cancel_feedback_at IS NULL FROM market_pass_orders WHERE id = b)), 'x', 'true');
  SELECT id INTO rid FROM market_pass_refund_requests WHERE order_id = a AND status = 'manual_required';
  PERFORM pg_temp.expect('B1 A manual complete', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 300000, '11-5 정리: 콘솔 취소 확인', 'cancelled'), 'transitioned', 'true');
  PERFORM pg_temp.expect('B1 A refunded', (SELECT to_jsonb(o) FROM market_pass_orders o WHERE id = a), 'status', 'refunded');
  -- B 는 자기 절차로: 승인취소 표식이 없어 직원은 못 닫고 대표가 돈을 돌려준 방법으로 닫는다(여기서는 콘솔 취소로 이미 돌려줌)
  PERFORM pg_temp.expect('B1 B staff cannot close', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000b', b, 'cancel_handled', '정리', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');
  PERFORM pg_temp.expect('B1 B owner close', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '11-5 정리: A 쪽 취소로 돌려줌', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'after_status', 'failed');
  -- 통보로 확인된 주문(A 아님)에 var1 이 다른 취소가 오면 여전히 무시
  r := apply_market_pass_feedback('merchant1', '7001', NULL, 'PAYAPP_PASS_GB', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('B1 verified order mismatch ignored', r, 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
END $$;

-- p1: 돈 위험 manual_review 주문은 끝 상태 함수로 닫을 수 없다
DO $$
DECLARE o uuid;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000010', 'm10@test.com');
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000010', '50000000-0000-0000-0000-000000000601', 'PAYAPP_PASS_H1', NULL, false);
  PERFORM store_market_pass_payapp_request(o, '8101', 'u');
  PERFORM apply_market_pass_feedback('merchant1', '8101', NULL, 'PAYAPP_PASS_H1', 4, 290000, NULL, 1, now(), NULL);
  PERFORM pg_temp.expect('p1 observed', (SELECT to_jsonb(x) FROM market_pass_orders x WHERE id = o), 'observed_paid_amount', '290000');
  BEGIN
    PERFORM mark_market_pass_order_terminal(o, 'manual_review', 'failed', 'X');
    RAISE EXCEPTION 'FAIL p1 manual_review terminal allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'PASS_INPUT_INVALID' THEN RAISE; END IF;
    RAISE NOTICE 'ok p1 manual_review refused';
  END;
  -- p3: 결제 증거가 있는 주문을 직접 failed 로 바꾸면 트리거가 막는다
  BEGIN
    UPDATE market_pass_orders SET status = 'failed' WHERE id = o;
    RAISE EXCEPTION 'FAIL p3 paid terminal allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'PASS_ORDER_PAID_TERMINAL_FORBIDDEN%' THEN RAISE; END IF;
    RAISE NOTICE 'ok p3 guard';
  END;
  -- 8·16·32 도 관측 금액이 있으면 만료시키지 않는다
  PERFORM pg_temp.expect('p3 request cancel unchanged', apply_market_pass_feedback('merchant1', '8101', NULL, 'PAYAPP_PASS_H1', 8, 300000, NULL, 1, NULL, NULL), 'result', 'unchanged');
END $$;

-- p4: preparing 주문에 결제완료 → 무한 재시도 대신 manual_review + 경보
DO $$
DECLARE n jsonb; a jsonb; o jsonb; r jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean');
BEGIN
  n := build_market_pass_checkout_notice(v_prod);
  a := record_market_pass_checkout_ack('00000000-0000-0000-0000-000000000010', v_prod, '50000000-0000-0000-0000-000000000602', n ->> 'sha256', repeat('a', 64));
  o := prepare_market_pass_order('00000000-0000-0000-0000-000000000010', v_prod, '50000000-0000-0000-0000-000000000602', (a->>'ack_id')::uuid, 'card', 300000, 'fp', 'merchant1', 'PAYAPP_PASS_H2', 30);
  r := apply_market_pass_feedback('merchant1', '8102', NULL, 'PAYAPP_PASS_H2', 4, 300000, NULL, 1, now(), NULL);
  PERFORM pg_temp.expect('p4 preparing paid', r, 'result', 'recorded_pending');
  PERFORM pg_temp.expect('p4 manual_review', (SELECT to_jsonb(x) FROM market_pass_orders x WHERE id = (o->>'order_uuid')::uuid), 'status', 'manual_review');
  PERFORM pg_temp.expect('p4 staff paid confirm (feedback verified)', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000b', (o->>'order_uuid')::uuid, 'paid_confirmed', '통보 확인', NULL, NULL, NULL, NULL, NULL), 'after_status', 'completed');
END $$;

-- p2: ⑴⁰ 결과에 회원을 찾는 키가 없다
DO $$
DECLARE r jsonb;
BEGIN
  r := apply_market_pass_feedback('merchant1', '3004', NULL, NULL, 4, 300000, NULL, 1, now(), NULL);
  IF r ?| ARRAY['payment_order_id', 'order_id', 'mul_no', 'user_id'] THEN RAISE EXCEPTION 'FAIL p2 keys %', r; END IF;
  RAISE NOTICE 'ok p2 %', r;
END $$;

-- m1: 거절 응답 뒤, 같은 mul_no 의 승인취소 통보가 ignored → 사유 코드로 manual_required / completed 행만 있으면 일반 manual_required
DO $$
DECLARE o uuid; g uuid; rid uuid;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000010', '50000000-0000-0000-0000-000000000603', 'PAYAPP_PASS_H3', '8103', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund('00000000-0000-0000-0000-000000000010', g, '60000000-0000-0000-0000-000000000603') ->> 'request_id')::uuid;
  PERFORM admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL);
  INSERT INTO payment_webhook_events (transmission_id, processing_status, last_error_code) VALUES ('payapp:8103:9', 'ignored', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH');
  PERFORM pg_temp.expect('m1 ignored feedback', fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'code', 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED');
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000010', '50000000-0000-0000-0000-000000000604', 'PAYAPP_PASS_H4', '8104', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund('00000000-0000-0000-0000-000000000010', g, '60000000-0000-0000-0000-000000000604') ->> 'request_id')::uuid;
  PERFORM admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL);
  INSERT INTO payment_webhook_events (transmission_id, processing_status) VALUES ('payapp:8104:64', 'pending');
  PERFORM pg_temp.expect('m1 pending feedback', fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'cancel_feedback_pending');
  UPDATE payment_webhook_events SET processing_status = 'completed' WHERE transmission_id = 'payapp:8104:64';
  PERFORM pg_temp.expect('m1 completed row only', fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'manual_required');
END $$;

-- m2: 요청 중 기간 상태가 바뀌어 있으면 [요청 취소]·[거절]은 전체를 되돌린다
DO $$
DECLARE o uuid; g uuid; rid uuid;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000010', '50000000-0000-0000-0000-000000000605', 'PAYAPP_PASS_H5', '8105', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund('00000000-0000-0000-0000-000000000010', g, '60000000-0000-0000-0000-000000000605') ->> 'request_id')::uuid;
  UPDATE market_pass_grants SET status = 'held' WHERE id = g;  -- 시험용 이상 상태
  BEGIN
    PERFORM withdraw_market_pass_refund_request('00000000-0000-0000-0000-000000000010', rid);
    RAISE EXCEPTION 'FAIL m2 withdraw passed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'PASS_REFUND_GRANT_STATE_CHANGED' THEN RAISE; END IF;
    RAISE NOTICE 'ok m2 withdraw rolled back';
  END;
  BEGIN
    PERFORM reject_market_pass_refund_request('00000000-0000-0000-0000-00000000000a', rid, '사유', NULL, true, true, NULL);
    RAISE EXCEPTION 'FAIL m2 reject passed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'PASS_REFUND_GRANT_STATE_CHANGED' THEN RAISE; END IF;
    RAISE NOTICE 'ok m2 reject rolled back';
  END;
  PERFORM pg_temp.expect('m2 request still requested', (SELECT to_jsonb(x) FROM market_pass_refund_requests x WHERE id = rid), 'status', 'requested');
END $$;

-- g6: pass_file 기록은 asset_kind = subproduct_file 만
DO $$
BEGIN
  BEGIN
    INSERT INTO market_download_events (user_id, item_id, asset_kind, workspace_subject, event_target_type, subproduct_file_id, pass_grant_id)
    VALUES ('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'pdf', 'korean', 'pass_file',
            '40000000-0000-0000-0000-000000000001', (SELECT id FROM market_pass_grants LIMIT 1));
    RAISE EXCEPTION 'FAIL g6 pdf pass_file allowed';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'ok g6 check';
  END;
END $$;
SELECT pg_temp.expect('no overlap 3', jsonb_build_object('n', (
  SELECT count(*) FROM market_pass_grants a JOIN market_pass_grants b
    ON a.user_id = b.user_id AND a.workspace_subject = b.workspace_subject AND a.id < b.id
   WHERE a.status IN ('active','refund_pending','held') AND b.status IN ('active','refund_pending','held')
     AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at)), 'n', '0');
