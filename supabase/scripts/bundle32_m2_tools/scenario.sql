\set ON_ERROR_STOP on
-- 로컬 시나리오 시험(운영 아님). 각 단계는 기대와 다르면 RAISE.
CREATE OR REPLACE FUNCTION pg_temp.expect(p_label text, p_got jsonb, p_key text, p_want text) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  IF (p_got ->> p_key) IS DISTINCT FROM p_want THEN
    RAISE EXCEPTION 'FAIL %: %=% (want %) full=%', p_label, p_key, p_got ->> p_key, p_want, p_got;
  END IF;
  RAISE NOTICE 'ok %', p_label;
  RETURN p_got;
END $$;

-- 사람·자료
INSERT INTO profiles (id, email, is_admin, admin_role) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'owner@test.com', true, 'owner'),
  ('00000000-0000-0000-0000-00000000000b', 'staff@test.com', true, 'staff'),
  ('00000000-0000-0000-0000-000000000001', 'm1@test.com', false, NULL),
  ('00000000-0000-0000-0000-000000000002', 'm2@test.com', false, NULL);
INSERT INTO admin_permission_grants (user_id, permission, granted_by) VALUES
  ('00000000-0000-0000-0000-00000000000b', 'passes.view', '00000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-00000000000b', 'passes.manage', '00000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-00000000000b', 'orders.view', '00000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-00000000000b', 'members.view', '00000000-0000-0000-0000-00000000000a');
INSERT INTO market_items (id, status, workspace_subject, subject_code) VALUES
  ('10000000-0000-0000-0000-000000000001', 'published', 'korean', 'english'),
  ('10000000-0000-0000-0000-000000000002', 'published', 'korean', 'english'),
  ('10000000-0000-0000-0000-000000000003', 'published', 'korean', 'english');
INSERT INTO market_item_subproducts (id, item_id, workspace_subject) VALUES
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'korean'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', 'korean'),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003', 'korean');
INSERT INTO market_file_types (id, workspace_subject) VALUES ('30000000-0000-0000-0000-000000000001', 'korean');
INSERT INTO market_subproduct_files (id, item_id, subproduct_id, workspace_subject, file_type_id) VALUES
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'korean', '30000000-0000-0000-0000-000000000001'),
  ('40000000-0000-0000-0000-000000000011', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'korean', '30000000-0000-0000-0000-000000000001'),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', 'korean', '30000000-0000-0000-0000-000000000001'),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003', '20000000-0000-0000-0000-000000000003', 'korean', '30000000-0000-0000-0000-000000000001');
UPDATE system_settings SET value = '{"version": 1, "checkout": {"checkoutItems": ["{과목} 회원권 {가격}원 · {기간}일", "하루 {하루상한}개 · 환불 {환불기간}일"]}}' WHERE key = 'market_pass_content';

-- 상품 저장: 영어(자료 0) 판매 켜기 거절, 국어 켜기(직원 → 대표 알림)
SELECT pg_temp.expect('product english no items',
  save_market_pass_product('00000000-0000-0000-0000-00000000000b', (SELECT id FROM market_pass_products WHERE workspace_subject='english'), 1,
    '{"salesEnabled": true}', '판매 켜기', NULL), 'code', 'PASS_PRODUCT_NO_ITEMS');
SELECT pg_temp.expect('product korean on',
  save_market_pass_product('00000000-0000-0000-0000-00000000000b', (SELECT id FROM market_pass_products WHERE workspace_subject='korean'), 1,
    '{"salesEnabled": true}', '판매 켜기', NULL), 'ok', 'true');
SELECT pg_temp.expect('policy staff open forbidden',
  save_market_pass_policy('00000000-0000-0000-0000-00000000000b', 1, '{"openToMembers": true}', '공개', NULL), 'code', 'PASS_POLICY_OWNER_ONLY');
SELECT pg_temp.expect('policy refund locked',
  save_market_pass_policy('00000000-0000-0000-0000-00000000000a', 1, '{"refundDays": 8}', '환불', NULL), 'code', 'PASS_POLICY_REFUND_DAYS_LOCKED');
SELECT pg_temp.expect('policy owner open + limit 2',
  save_market_pass_policy('00000000-0000-0000-0000-00000000000a', 1, '{"openToMembers": true, "dailyDownloadLimit": 2}', '공개', NULL), 'ok', 'true');
SELECT pg_temp.expect('content staff email forbidden',
  save_market_pass_content('00000000-0000-0000-0000-00000000000b', 1, '{"checkout": {"checkoutItems": ["{과목} 회원권 {가격}원 · {기간}일", "하루 {하루상한}개 · 환불 {환불기간}일"]}, "email": {"bodyText": "x"}}', NULL),
  'code', 'PASS_CONTENT_EMAIL_OWNER_ONLY');

-- 결제 1(회원1): 고지 → 동의 → 주문 → 선점 → 저장 → 결제완료
DO $$
DECLARE n jsonb; a jsonb; o jsonb; b jsonb; s jsonb; f jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean');
BEGIN
  n := build_market_pass_checkout_notice(v_prod);
  PERFORM pg_temp.expect('notice', n, 'text', E'국어 회원권 300,000원 · 365일\n하루 2개 · 환불 7일');
  a := record_market_pass_checkout_ack('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000001', n ->> 'sha256', repeat('a', 64));
  PERFORM pg_temp.expect('ack', a, 'ok', 'true');
  PERFORM pg_temp.expect('ack changed', record_market_pass_checkout_ack('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000009', repeat('b', 64), repeat('a', 64)), 'code', 'PASS_NOTICE_CHANGED');
  PERFORM pg_temp.expect('prepare price changed', prepare_market_pass_order('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000001', (a->>'ack_id')::uuid, 'card', 290000, 'fp1', 'merchant1', 'PAYAPP_PASS_A1', 30), 'code', 'PASS_PRICE_CHANGED');
  o := prepare_market_pass_order('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000001', (a->>'ack_id')::uuid, 'card', 300000, 'fp1', 'merchant1', 'PAYAPP_PASS_A1', 30);
  PERFORM pg_temp.expect('prepare', o, 'status', 'preparing');
  PERFORM pg_temp.expect('prepare replay', prepare_market_pass_order('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000001', (a->>'ack_id')::uuid, 'card', 300000, 'fp1', 'merchant1', 'PAYAPP_PASS_A1', 30), 'reused', 'true');
  PERFORM pg_temp.expect('prepare conflict', prepare_market_pass_order('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000001', (a->>'ack_id')::uuid, 'card', 300000, 'fp2', 'merchant1', 'PAYAPP_PASS_A1', 30), 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
  b := begin_market_pass_payapp_request((o->>'order_uuid')::uuid);
  PERFORM pg_temp.expect('begin', b, 'claimed', 'true');
  PERFORM pg_temp.expect('begin again', begin_market_pass_payapp_request((o->>'order_uuid')::uuid), 'claimed', 'false');
  s := store_market_pass_payapp_request((o->>'order_uuid')::uuid, '1001', 'https://pay');
  PERFORM pg_temp.expect('store', s, 'status', 'ready');
  PERFORM pg_temp.expect('feedback not found', apply_market_pass_feedback('merchant1', '9999', NULL, NULL, 4, 300000, NULL, 1, now(), NULL), 'result', 'order_not_found');
  PERFORM pg_temp.expect('feedback amount mismatch', apply_market_pass_feedback('merchant1', '1001', NULL, 'PAYAPP_PASS_A1', 4, 290000, NULL, 1, now(), NULL), 'reason', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH');
  PERFORM pg_temp.expect('order to manual_review', (SELECT to_jsonb(x) FROM market_pass_orders x WHERE id = (o->>'order_uuid')::uuid), 'failure_code', 'PAYAPP_FEEDBACK_MISMATCH');
  f := apply_market_pass_feedback('merchant1', '1001', NULL, 'PAYAPP_PASS_A1', 4, 300000, NULL, 1, now() - interval '1 minute', NULL);
  PERFORM pg_temp.expect('fulfilled late valid feedback', f, 'result', 'fulfilled');
  PERFORM pg_temp.expect('feedback again', apply_market_pass_feedback('merchant1', '1001', NULL, 'PAYAPP_PASS_A1', 4, 300000, NULL, 1, now(), NULL), 'result', 'already_fulfilled');
END $$;

-- 결제 2(회원1, 같은 과목 — 이어 붙임)
DO $$
DECLARE n jsonb; a jsonb; o jsonb; f jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean'); g1 record; g2 record;
BEGIN
  n := build_market_pass_checkout_notice(v_prod);
  a := record_market_pass_checkout_ack('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000002', n ->> 'sha256', repeat('a', 64));
  o := prepare_market_pass_order('00000000-0000-0000-0000-000000000001', v_prod, '50000000-0000-0000-0000-000000000002', (a->>'ack_id')::uuid, 'card', 300000, 'fp', 'merchant1', 'PAYAPP_PASS_A2', 30);
  PERFORM begin_market_pass_payapp_request((o->>'order_uuid')::uuid);
  -- 통보가 결제창 저장보다 먼저(mul_no 묶기), 그 뒤 저장이 같은 값
  f := apply_market_pass_feedback('merchant1', '1002', NULL, 'PAYAPP_PASS_A2', 4, 300000, NULL, 1, now(), NULL);
  PERFORM pg_temp.expect('fulfilled 2', f, 'result', 'fulfilled');
  PERFORM pg_temp.expect('store after feedback', store_market_pass_payapp_request((o->>'order_uuid')::uuid, '1002', 'u'), 'status', 'completed');
  PERFORM pg_temp.expect('store mismatch', store_market_pass_payapp_request((o->>'order_uuid')::uuid, '1003', 'u'), 'code', 'PASS_MUL_NO_MISMATCH');
  SELECT * INTO g1 FROM market_pass_grants g JOIN market_pass_orders o2 ON o2.id = g.order_id WHERE o2.order_id = 'PAYAPP_PASS_A1';
  SELECT * INTO g2 FROM market_pass_grants g JOIN market_pass_orders o2 ON o2.id = g.order_id WHERE o2.order_id = 'PAYAPP_PASS_A2';
  IF g2.starts_at <> g1.ends_at THEN RAISE EXCEPTION 'FAIL chain % %', g1.ends_at, g2.starts_at; END IF;
  RAISE NOTICE 'ok chain';
END $$;

-- 다운로드(하루 상한 2 — 서로 다른 자료 수)
SELECT pg_temp.expect('dl 1', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', '1.1.1.1', 'ua'), 'used', '1');
SELECT pg_temp.expect('dl 1 other file', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000011', '1.1.1.1', 'ua'), 'used', '1');
SELECT pg_temp.expect('dl wrong item', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000001', '1.1.1.1', 'ua'), 'code', 'PASS_ITEM_NOT_AVAILABLE');
SELECT pg_temp.expect('dl 2', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000002', '1.1.1.1', 'ua'), 'used', '2');
SELECT pg_temp.expect('dl limit', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000003', '1.1.1.1', 'ua'), 'code', 'PASS_DAILY_LIMIT');
SELECT pg_temp.expect('dl none', reserve_market_pass_download('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000003', '1.1.1.1', 'ua'), 'code', 'PASS_NONE');
UPDATE market_items SET pass_excluded = true WHERE id = '10000000-0000-0000-0000-000000000003';
SELECT pg_temp.expect('dl excluded', reserve_market_pass_download('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000003', '1.1.1.1', 'ua'), 'code', 'PASS_ITEM_EXCLUDED');
UPDATE market_items SET pass_excluded = false WHERE id = '10000000-0000-0000-0000-000000000003';

-- 환불: 받은 기간(G1)은 불가, 미래 기간(G2)은 요청 → 철회 → 다시 요청 → 거절(경고 확인) → 다시 요청(Q39) → 대표 처리 → 성공 기록 → 확정
DO $$
DECLARE g1 uuid; g2 uuid; r jsonb; rid uuid; v_user uuid := '00000000-0000-0000-0000-000000000001';
BEGIN
  SELECT g.id INTO g1 FROM market_pass_grants g JOIN market_pass_orders o ON o.id = g.order_id WHERE o.order_id = 'PAYAPP_PASS_A1';
  SELECT g.id INTO g2 FROM market_pass_grants g JOIN market_pass_orders o ON o.id = g.order_id WHERE o.order_id = 'PAYAPP_PASS_A2';
  PERFORM pg_temp.expect('refund downloaded', request_market_pass_refund(v_user, g1, '60000000-0000-0000-0000-000000000001'), 'code', 'PASS_REFUND_DOWNLOADED');
  PERFORM pg_temp.expect('refund other member', request_market_pass_refund('00000000-0000-0000-0000-000000000002', g2, '60000000-0000-0000-0000-000000000002'), 'code', 'PASS_REFUND_GRANT_NOT_FOUND');
  r := request_market_pass_refund(v_user, g2, '60000000-0000-0000-0000-000000000003');
  PERFORM pg_temp.expect('refund requested', r, 'status', 'requested');
  rid := (r->>'request_id')::uuid;
  PERFORM pg_temp.expect('refund replay', request_market_pass_refund(v_user, g2, '60000000-0000-0000-0000-000000000003'), 'replay', 'true');
  PERFORM pg_temp.expect('refund key conflict', request_market_pass_refund(v_user, g1, '60000000-0000-0000-0000-000000000003'), 'code', 'PASS_REFUND_KEY_CONFLICT');
  PERFORM pg_temp.expect('refund already open', request_market_pass_refund(v_user, g2, '60000000-0000-0000-0000-000000000004'), 'code', 'PASS_REFUND_ALREADY_OPEN');
  PERFORM pg_temp.expect('grant2 refund_pending', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = g2), 'status', 'refund_pending');
  PERFORM pg_temp.expect('admin event', (SELECT to_jsonb(e) FROM admin_events e WHERE e.dedupe_key = 'pass_refund_request:' || rid), 'required_permission', 'owner');
  PERFORM pg_temp.expect('withdraw other', withdraw_market_pass_refund_request('00000000-0000-0000-0000-000000000002', rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_FOUND');
  PERFORM pg_temp.expect('withdraw', withdraw_market_pass_refund_request(v_user, rid), 'can_request_again', 'true');
  PERFORM pg_temp.expect('grant2 active again', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = g2), 'status', 'active');
  PERFORM pg_temp.expect('withdraw event', (SELECT to_jsonb(e) FROM admin_events e WHERE e.dedupe_key = 'pass_refund_withdraw:' || rid), 'severity', 'info');
  PERFORM pg_temp.expect('admin refund withdrawn replay', admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL), 'status', 'withdrawn');
  r := request_market_pass_refund(v_user, g2, '60000000-0000-0000-0000-000000000005');
  rid := (r->>'request_id')::uuid;
  PERFORM pg_temp.expect('reject staff', reject_market_pass_refund_request('00000000-0000-0000-0000-00000000000b', rid, '사유', NULL, true, true, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
  PERFORM pg_temp.expect('reject console', reject_market_pass_refund_request('00000000-0000-0000-0000-00000000000a', rid, '사유', NULL, false, true, NULL), 'code', 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED');
  PERFORM pg_temp.expect('reject ack', reject_market_pass_refund_request('00000000-0000-0000-0000-00000000000a', rid, '사유', NULL, true, false, NULL), 'code', 'PASS_REFUND_REJECT_ACK_REQUIRED');
  PERFORM pg_temp.expect('reject', reject_market_pass_refund_request('00000000-0000-0000-0000-00000000000a', rid, '사유입니다', '메모', true, true, NULL), 'transitioned', 'true');
  PERFORM pg_temp.expect('withdraw after reject', withdraw_market_pass_refund_request(v_user, rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_PENDING');
  r := request_market_pass_refund(v_user, g2, '60000000-0000-0000-0000-000000000006');
  PERFORM pg_temp.expect('request after reject (Q39)', r, 'status', 'requested');
  rid := (r->>'request_id')::uuid;
  PERFORM pg_temp.expect('owner refund staff', admin_refund_market_pass('00000000-0000-0000-0000-00000000000b', rid, NULL, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
  r := admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, '처리', NULL);
  PERFORM pg_temp.expect('owner refund', r, 'mul_no', '1002');
  PERFORM pg_temp.expect('owner refund replay', admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL), 'replay', 'true');
  PERFORM pg_temp.expect('withdraw processing', withdraw_market_pass_refund_request(v_user, rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_PENDING');
  PERFORM pg_temp.expect('finalize no evidence', jsonb_build_object('x', 1), 'x', '1');
  BEGIN
    PERFORM finalize_market_pass_refund(rid, 'payapp-cancel:1002', now(), 'processor');
    RAISE EXCEPTION 'FAIL finalize without evidence passed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'PASS_REFUND_NO_CANCEL_EVIDENCE%' THEN RAISE; END IF;
    RAISE NOTICE 'ok finalize needs evidence';
  END;
  PERFORM pg_temp.expect('record cancel', record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:1002', now()), 'recorded', 'true');
  r := finalize_market_pass_refund(rid, 'payapp-cancel:1002', now(), 'processor');
  PERFORM pg_temp.expect('finalize', r, 'transitioned', 'true');
  PERFORM pg_temp.expect('finalize again', finalize_market_pass_refund(rid, 'payapp-cancel:1002', now(), 'processor'), 'already_completed', 'true');
  PERFORM pg_temp.expect('order refunded', (SELECT to_jsonb(o) FROM market_pass_orders o WHERE o.order_id = 'PAYAPP_PASS_A2'), 'status', 'refunded');
  -- 늦게 온 승인취소 통보 → 이미 환불(정상)
  PERFORM pg_temp.expect('late cancel feedback', apply_market_pass_feedback('merchant1', '1002', NULL, NULL, 9, 300000, NULL, 1, NULL, now()), 'result', 'cancel_marker_recorded');
  PERFORM pg_temp.expect('late cancel process', process_market_pass_cancellation((SELECT id FROM market_pass_orders WHERE order_id = 'PAYAPP_PASS_A2')), 'result', 'already_refunded');
  PERFORM pg_temp.expect('process nothing', process_market_pass_cancellation((SELECT id FROM market_pass_orders WHERE order_id = 'PAYAPP_PASS_A2')), 'result', 'nothing_to_process');
END $$;

-- 도우미: 결제된 주문 하나 만들기(회원, 시도 번호, 주문번호, mul_no) → 주문 uuid
CREATE OR REPLACE FUNCTION pg_temp.paid_order(p_user uuid, p_attempt uuid, p_order text, p_mul text, p_feedback boolean) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE n jsonb; a jsonb; o jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean');
BEGIN
  n := build_market_pass_checkout_notice(v_prod);
  a := record_market_pass_checkout_ack(p_user, v_prod, p_attempt, n ->> 'sha256', repeat('a', 64));
  o := prepare_market_pass_order(p_user, v_prod, p_attempt, (a->>'ack_id')::uuid, 'card', 300000, 'fp', 'merchant1', p_order, 30);
  IF o->>'order_uuid' IS NULL THEN RAISE EXCEPTION 'prepare failed %', o; END IF;
  PERFORM begin_market_pass_payapp_request((o->>'order_uuid')::uuid);
  IF p_feedback THEN
    PERFORM store_market_pass_payapp_request((o->>'order_uuid')::uuid, p_mul, 'u');
    PERFORM pg_temp.expect('paid ' || p_order, apply_market_pass_feedback('merchant1', p_mul, NULL, p_order, 4, 300000, NULL, 1, now(), NULL), 'result', 'fulfilled');
  END IF;
  RETURN (o->>'order_uuid')::uuid;
END $$;

-- 외부 취소(콘솔) ⑦ → 대표 수동 완료
DO $$
DECLARE o uuid; r jsonb; rid uuid;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000101', 'PAYAPP_PASS_B1', '2001', true);
  PERFORM pg_temp.expect('cancel marker', apply_market_pass_feedback('merchant1', '2001', NULL, NULL, 9, 300000, NULL, 1, NULL, now()), 'marker', 'cancel');
  -- 처리 전 다운로드는 표식으로 막힘
  PERFORM pg_temp.expect('dl blocked by marker', reserve_market_pass_download('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003', '40000000-0000-0000-0000-000000000003', NULL, NULL), 'code', 'PASS_ON_HOLD');
  r := process_market_pass_cancellation(o);
  PERFORM pg_temp.expect('external cancel', r, 'result', 'external_cancel_quarantined');
  PERFORM pg_temp.expect('external cancel marker', r, 'marker', 'cancel');
  SELECT id INTO rid FROM market_pass_refund_requests WHERE order_id = o;
  PERFORM pg_temp.expect('manual staff', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000b', rid, 'provider_admin_cancel', 300000, '콘솔 확인', 'cancelled'), 'code', 'PASS_REFUND_OWNER_ONLY');
  PERFORM pg_temp.expect('manual bank with marker', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'bank_transfer', 300000, '송금', 'not_cancelled'), 'code', 'PASS_REFUND_ALREADY_PROVIDER_CANCELLED');
  PERFORM pg_temp.expect('manual complete', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'provider_admin_cancel', 300000, '콘솔 확인', 'cancelled'), 'transitioned', 'true');
  PERFORM pg_temp.expect('alerts closed', jsonb_build_object('n', (SELECT count(*) FROM payment_reconciliation_alerts WHERE resolved_at IS NULL AND details->>'payment_order_id' = o::text)), 'n', '0');
END $$;

-- 회원 요청 뒤 대표가 콘솔에서 먼저 취소 ⑥ → 통보 경로 확정
DO $$
DECLARE o uuid; g uuid; r jsonb;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000102', 'PAYAPP_PASS_B2', '2002', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  PERFORM pg_temp.expect('b2 request', request_market_pass_refund('00000000-0000-0000-0000-000000000002', g, '60000000-0000-0000-0000-000000000102'), 'status', 'requested');
  PERFORM apply_market_pass_feedback('merchant1', '2002', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('withdraw cancel pending', withdraw_market_pass_refund_request('00000000-0000-0000-0000-000000000002', (SELECT id FROM market_pass_refund_requests WHERE grant_id = g)), 'code', 'PASS_REFUND_WITHDRAW_CANCEL_PENDING');
  r := process_market_pass_cancellation(o);
  PERFORM pg_temp.expect('feedback finalize', r, 'result', 'refund_finalized');
  PERFORM pg_temp.expect('feedback finalize transitioned', r, 'transitioned', 'true');
END $$;

-- 부분취소 ⑫(살아 있는 기간) → 대표 수동 완료(계좌이체)
DO $$
DECLARE o uuid; rid uuid; r jsonb;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000103', 'PAYAPP_PASS_B3', '2003', true);
  PERFORM pg_temp.expect('partial marker', apply_market_pass_feedback('merchant1', '2003-p', '2003', NULL, 70, 100000, 300000, 1, NULL, now()), 'marker', 'partial_cancel');
  r := process_market_pass_cancellation(o);
  PERFORM pg_temp.expect('partial quarantined', r, 'result', 'partial_cancel_quarantined');
  SELECT id INTO rid FROM market_pass_refund_requests WHERE order_id = o AND status = 'manual_required';
  PERFORM pg_temp.expect('partial manual bank', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'bank_transfer', 300000, '잔액 200000 송금', 'not_cancelled'), 'transitioned', 'true');
  -- 그 뒤 잔액 승인취소 → 계좌로 돌려준 뒤라 이중 환불 의심
  PERFORM apply_market_pass_feedback('merchant1', '2003', NULL, NULL, 9, 200000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('double refund', process_market_pass_cancellation(o), 'result', 'double_refund_suspected');
END $$;

-- 관리자 결제 확인(통보 없음) → 대표만 → 회원 요청 → manual_required → 승인취소 ⑤ → 격리 해제 둘째 → 수동 완료(계좌)
DO $$
DECLARE o uuid; g uuid; rid uuid; r jsonb;
BEGIN
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000002', '50000000-0000-0000-0000-000000000104', 'PAYAPP_PASS_B4', NULL, false);
  UPDATE market_pass_orders SET reconcile_lease_until = NULL WHERE id = o;
  PERFORM pg_temp.expect('terminal manual', mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED'), 'changed', 'true');
  PERFORM pg_temp.expect('paid confirm staff', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000b', o, 'paid_confirmed', '콘솔 확인', '3004', now(), NULL, NULL, NULL), 'code', 'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY');
  INSERT INTO payment_webhook_events (transmission_id, last_error_code) VALUES ('payapp:3999:4', 'PAYAPP_FOREIGN_FEEDBACK');
  PERFORM pg_temp.expect('paid confirm foreign', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'paid_confirmed', '콘솔 확인', '3999', now(), NULL, NULL, '{"var1Checked": true}'), 'code', 'PASS_REVIEW_MUL_NO_FOREIGN');
  PERFORM pg_temp.expect('paid confirm owner', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'paid_confirmed', '콘솔 확인', '3004', now(), NULL, NULL, '{"var1Checked": true}'), 'after_status', 'completed');
  -- var1 없는 결제완료(⑴⁰) — 기록하지 않음
  PERFORM pg_temp.expect('admin unverified feedback', apply_market_pass_feedback('merchant1', '3004', NULL, NULL, 4, 300000, NULL, 1, now(), NULL), 'reason', 'PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK');
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  r := request_market_pass_refund('00000000-0000-0000-0000-000000000002', g, '60000000-0000-0000-0000-000000000104');
  rid := (r->>'request_id')::uuid;
  PERFORM pg_temp.expect('admin only refund', admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL), 'status', 'manual_required');
  PERFORM apply_market_pass_feedback('merchant1', '3004', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('admin only cancel ⑤', process_market_pass_cancellation(o), 'reason', 'admin_confirmed_mul_no_unverified');
  PERFORM pg_temp.expect('grant held', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = g), 'status', 'held');
  PERFORM pg_temp.expect('release staff', release_market_pass_hold('00000000-0000-0000-0000-00000000000b', g, '콘솔 대조', NULL), 'code', 'PASS_HOLD_RELEASE_OWNER_ONLY');
  PERFORM pg_temp.expect('release case 2', release_market_pass_hold('00000000-0000-0000-0000-00000000000a', g, '콘솔 대조 — 다른 결제의 취소', NULL), 'grant_status', 'refund_pending');
  PERFORM pg_temp.expect('manual bank after release', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a', rid, 'bank_transfer', 300000, '정산 뒤라 계좌이체', 'not_cancelled'), 'transitioned', 'true');
  PERFORM pg_temp.expect('confirm cancel request n/a', confirm_market_pass_cancel_request('00000000-0000-0000-0000-00000000000a', o, '확인', NULL), 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
END $$;

-- 탈퇴 회원의 늦은 결제 → 보류 → 승인취소 ③ → 대표 닫기(provider_admin_cancel)
DO $$
DECLARE o uuid; r jsonb;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000003', 'm3@test.com');
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000003', '50000000-0000-0000-0000-000000000105', 'PAYAPP_PASS_C1', NULL, false);
  PERFORM store_market_pass_payapp_request(o, '4001', 'u');
  UPDATE profiles SET withdrawn_at = now() WHERE id = '00000000-0000-0000-0000-000000000003';
  INSERT INTO withdrawn_member_records (user_id) VALUES ('00000000-0000-0000-0000-000000000003');
  PERFORM pg_temp.expect('withdrawn hold', apply_market_pass_feedback('merchant1', '4001', NULL, 'PAYAPP_PASS_C1', 4, 300000, NULL, 1, now(), NULL), 'result', 'withdrawn_member_hold');
  PERFORM pg_temp.expect('withdrawn hold again', apply_market_pass_feedback('merchant1', '4001', NULL, 'PAYAPP_PASS_C1', 4, 300000, NULL, 1, now(), NULL), 'result', 'withdrawn_member_hold');
  PERFORM pg_temp.expect('resolve rejects held', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'cancel_handled', '정리', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
  PERFORM pg_temp.expect('close bank w/o cancel ok-state', close_withdrawn_member_market_pass_order('00000000-0000-0000-0000-00000000000b', o, 'bank_transfer', '송금', 'op1'), 'code', 'PASS_HELD_ORDER_OWNER_ONLY');
  PERFORM apply_market_pass_feedback('merchant1', '4001', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('held cancel ③', process_market_pass_cancellation(o), 'result', 'cancelled_before_fulfillment');
  PERFORM pg_temp.expect('close bank after cancel', close_withdrawn_member_market_pass_order('00000000-0000-0000-0000-00000000000a', o, 'bank_transfer', '송금', 'op1'), 'code', 'PASS_HELD_ORDER_STATE_INVALID');
  PERFORM pg_temp.expect('close provider cancel', close_withdrawn_member_market_pass_order('00000000-0000-0000-0000-00000000000a', o, 'provider_admin_cancel', '콘솔 취소 확인', 'op2'), 'closed', 'true');
  PERFORM pg_temp.expect('close replay', close_withdrawn_member_market_pass_order('00000000-0000-0000-0000-00000000000a', o, 'provider_admin_cancel', '콘솔 취소 확인', 'op2'), 'replay', 'true');
  PERFORM pg_temp.expect('closed feedback', apply_market_pass_feedback('merchant1', '4001', NULL, 'PAYAPP_PASS_C1', 4, 300000, NULL, 1, now(), NULL), 'result', 'cancelled_before_fulfillment');
  PERFORM pg_temp.expect('alerts closed C1', jsonb_build_object('n', (SELECT count(*) FROM payment_reconciliation_alerts WHERE resolved_at IS NULL AND details->>'payment_order_id' = o::text)), 'n', '0');
END $$;

-- 회수 + 앞당김, 처리 중 예외 대체 경로, 재시도·대사 배치·알림·상태
DO $$
DECLARE o1 uuid; o2 uuid; g1 uuid; g2 uuid; r jsonb; s1 timestamptz; e1 timestamptz;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000004', 'm4@test.com');
  o1 := pg_temp.paid_order('00000000-0000-0000-0000-000000000004', '50000000-0000-0000-0000-000000000201', 'PAYAPP_PASS_D1', '5001', true);
  o2 := pg_temp.paid_order('00000000-0000-0000-0000-000000000004', '50000000-0000-0000-0000-000000000202', 'PAYAPP_PASS_D2', '5002', true);
  SELECT id, starts_at INTO g1, s1 FROM market_pass_grants WHERE order_id = o1;
  SELECT id INTO g2 FROM market_pass_grants WHERE order_id = o2;
  PERFORM pg_temp.expect('revoke staff', admin_revoke_market_pass('00000000-0000-0000-0000-00000000000b', g1, '계정 공유', NULL), 'code', 'PASS_REVOKE_OWNER_ONLY');
  PERFORM pg_temp.expect('revoke', admin_revoke_market_pass('00000000-0000-0000-0000-00000000000a', g1, '계정 공유', NULL), 'ok', 'true');
  SELECT starts_at INTO e1 FROM market_pass_grants WHERE id = g2;
  IF e1 > now() + interval '1 minute' THEN RAISE EXCEPTION 'FAIL rechain after revoke %', e1; END IF;
  RAISE NOTICE 'ok rechain after revoke';
  -- 회수된 기간에 콘솔 취소 ⑧
  PERFORM apply_market_pass_feedback('merchant1', '5001', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('revoked cancel ⑧', process_market_pass_cancellation(o1), 'result', 'external_cancel_quarantined');
  PERFORM pg_temp.expect('revoked stays', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = g1), 'status', 'revoked');
  -- 처리 중 예외 대체 경로(시험용 트리거로 ⑦ 의 주문 갱신을 실패시킴)
  CREATE FUNCTION pg_temp.boom() RETURNS trigger LANGUAGE plpgsql AS $b$ BEGIN
    IF NEW.failure_code = 'PAYAPP_EXTERNAL_CANCEL' THEN RAISE EXCEPTION 'boom'; END IF; RETURN NEW; END $b$;
  CREATE TRIGGER zz_boom BEFORE UPDATE ON market_pass_orders FOR EACH ROW EXECUTE FUNCTION pg_temp.boom();
  PERFORM apply_market_pass_feedback('merchant1', '5002', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  r := process_market_pass_cancellation(o2);
  PERFORM pg_temp.expect('fallback', r, 'result', 'cancel_handling_failed');
  PERFORM pg_temp.expect('fallback order', (SELECT to_jsonb(x) FROM market_pass_orders x WHERE id = o2), 'failure_code', 'PAYAPP_CANCEL_HANDLING_FAILED');
  PERFORM pg_temp.expect('fallback grant held', (SELECT to_jsonb(x) FROM market_pass_grants x WHERE id = g2), 'status', 'held');
  DROP TRIGGER zz_boom ON market_pass_orders;
  PERFORM pg_temp.expect('fallback manual', complete_manual_market_pass_refund('00000000-0000-0000-0000-00000000000a',
     (SELECT id FROM market_pass_refund_requests WHERE order_id = o2), 'provider_admin_cancel', 300000, '콘솔 확인', 'cancelled'), 'transitioned', 'true');
END $$;

-- 부여 재시도·대사 배치·끝 상태·알림 고르기·상태 조회·카탈로그
DO $$
DECLARE o uuid; r jsonb;
BEGIN
  INSERT INTO profiles (id, email) VALUES ('00000000-0000-0000-0000-000000000005', 'm5@test.com');
  o := pg_temp.paid_order('00000000-0000-0000-0000-000000000005', '50000000-0000-0000-0000-000000000301', 'PAYAPP_PASS_E1', NULL, false);
  PERFORM pg_temp.expect('retry not retryable', retry_market_pass_fulfillment(o), 'result', 'not_retryable');
  UPDATE market_pass_orders SET expires_at = expires_at WHERE id = o;
  r := claim_market_pass_reconciliation_batch(50);
  RAISE NOTICE 'ok batch %', jsonb_array_length(r->'orders');
  PERFORM pg_temp.expect('terminal changed state', mark_market_pass_order_terminal(o, 'ready', 'expired', 'PAYAPP_READY_EXPIRED'), 'changed', 'false');
  PERFORM pg_temp.expect('fail state0', fail_market_pass_payapp_request(o, 'PAYAPP_REQUEST_REJECTED'), 'changed', 'true');
  r := claim_market_pass_reminders(100);
  PERFORM pg_temp.expect('reminders ok', r, 'ok', 'true');
  r := get_market_pass_status('00000000-0000-0000-0000-000000000001');
  PERFORM pg_temp.expect('status', r, 'ok', 'true');
  RAISE NOTICE 'status sample %', left((r->'subjects'->0)::text, 400);
  r := get_market_pass_catalog();
  RAISE NOTICE 'catalog %', r;
END $$;

-- 남은 기간이 걸린 회원의 상태(회원1 은 G1 active 기간 + G2 환불됨)
SELECT jsonb_pretty(get_market_pass_status('00000000-0000-0000-0000-000000000001') -> 'subjects' -> 0 -> 'grants') IS NOT NULL AS status_ok;
-- 불변식: 겹치는 살아 있는 기간 0건
SELECT pg_temp.expect('no overlap', jsonb_build_object('n', (
  SELECT count(*) FROM market_pass_grants a JOIN market_pass_grants b
    ON a.user_id = b.user_id AND a.workspace_subject = b.workspace_subject AND a.id < b.id
   WHERE a.status IN ('active','refund_pending','held') AND b.status IN ('active','refund_pending','held')
     AND a.starts_at < b.ends_at AND b.starts_at < a.ends_at)), 'n', '0');
SELECT code, severity, left(message, 60) AS msg, resolved_at IS NOT NULL AS resolved FROM payment_reconciliation_alerts ORDER BY created_at;
SELECT kind, severity, required_permission, left(body, 60) FROM admin_events ORDER BY created_at;
SELECT action, count(*) FROM admin_audit_log GROUP BY 1 ORDER BY 1;
