\set ON_ERROR_STOP on
-- M3 로컬 시나리오(운영 아님): 점검·재개 점검·탈퇴 판정·보고서·결제 내역·관리자 목록·24시간 경보·M5
-- 로컬 전용: 대사 스케줄러가 방금 성공한 상태(운영은 5분마다 돈다 — 오래된 바탕에서 H1 이 충전 쪽 이유로 판매를 끄지 않게)
UPDATE public.payment_reconciliation_scheduler SET last_succeeded_at = now(), consecutive_failures = 0 WHERE id = 1;
CREATE OR REPLACE FUNCTION pg_temp.expect(p_label text, p_got jsonb, p_key text, p_want text) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
  IF (p_got ->> p_key) IS DISTINCT FROM p_want THEN
    RAISE EXCEPTION 'FAIL %: %=% (want %) full=%', p_label, p_key, p_got ->> p_key, p_want, left(p_got::text, 1500);
  END IF;
  RAISE NOTICE 'ok %', p_label;
  RETURN p_got;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.open_alert(p_code text) RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('n', count(*)) FROM payment_reconciliation_alerts WHERE resolved_at IS NULL AND code = p_code $$;
CREATE OR REPLACE FUNCTION pg_temp.sales() RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('on', payapp_accepts_new_orders) FROM payment_runtime_config WHERE id = true $$;
CREATE OR REPLACE FUNCTION pg_temp.sales_on() RETURNS void LANGUAGE sql AS $$
  UPDATE payment_runtime_config SET payapp_accepts_new_orders = true WHERE id = true $$;
CREATE OR REPLACE FUNCTION pg_temp.backdate(p_order uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  ALTER TABLE market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  EXECUTE format('UPDATE market_pass_orders SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_order;
  ALTER TABLE market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $$;
CREATE OR REPLACE FUNCTION pg_temp.backdate_req(p_req uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  ALTER TABLE market_pass_refund_requests DISABLE TRIGGER market_pass_refund_requests_guard;
  EXECUTE format('UPDATE market_pass_refund_requests SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_req;
  ALTER TABLE market_pass_refund_requests ENABLE TRIGGER market_pass_refund_requests_guard;
END $$;

INSERT INTO profiles (id, email, is_admin, admin_role) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'owner@test.com', true, 'owner');
INSERT INTO market_items (id, status, workspace_subject, subject_code) VALUES ('10000000-0000-0000-0000-000000000001', 'published', 'korean', 'english');
INSERT INTO market_item_subproducts (id, item_id, workspace_subject) VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'korean');
INSERT INTO market_file_types (id, workspace_subject) VALUES ('30000000-0000-0000-0000-000000000001', 'korean');
INSERT INTO market_subproduct_files (id, item_id, subproduct_id, workspace_subject, file_type_id) VALUES
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'korean', '30000000-0000-0000-0000-000000000001');
UPDATE system_settings SET value = '{"version": 1, "checkout": {"checkoutItems": "{과목} {가격}"}}' WHERE key = 'market_pass_content';
SELECT save_market_pass_product('00000000-0000-0000-0000-00000000000a', (SELECT id FROM market_pass_products WHERE workspace_subject='korean'), 1, '{"salesEnabled": true}', '켬', NULL) IS NOT NULL;
SELECT save_market_pass_policy('00000000-0000-0000-0000-00000000000a', 1, '{"openToMembers": true}', '공개', NULL) IS NOT NULL;

CREATE OR REPLACE FUNCTION pg_temp.member(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE v uuid := gen_random_uuid();
BEGIN INSERT INTO profiles (id, email) VALUES (v, p_tag || '@test.com'); RETURN v; END $$;
CREATE OR REPLACE FUNCTION pg_temp.order_(p_user uuid, p_order text, p_mul text, p_pay boolean) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE n jsonb; a jsonb; o jsonb; v_att uuid := gen_random_uuid(); v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean');
BEGIN
  n := build_market_pass_checkout_notice(v_prod);
  a := record_market_pass_checkout_ack(p_user, v_prod, v_att, n ->> 'sha256', repeat('a', 64));
  o := prepare_market_pass_order(p_user, v_prod, v_att, (a->>'ack_id')::uuid, 'card', 300000, 'fp', 'merchant1', p_order, 30);
  PERFORM begin_market_pass_payapp_request((o->>'order_uuid')::uuid);
  IF p_mul IS NOT NULL THEN PERFORM store_market_pass_payapp_request((o->>'order_uuid')::uuid, p_mul, 'u'); END IF;
  IF p_pay THEN PERFORM apply_market_pass_feedback('merchant1', p_mul, NULL, p_order, 4, 300000, NULL, 1, now(), NULL); END IF;
  RETURN (o->>'order_uuid')::uuid;
END $$;

-- H1 기준: 회원권 사고 없음 → 점검 정상, 재개 점검 회원권 키 0
DO $$
DECLARE r jsonb;
BEGIN
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H1 market_pass key', r -> 'market_pass', 'stop_sales', 'false');
  PERFORM pg_temp.expect('H1 payapp still on', pg_temp.sales(), 'on', 'true');
  r := payapp_sales_resume_blockers();
  PERFORM pg_temp.expect('H1 blockers pass 0', r, 'pass_paid_unfulfilled_count', '0');
  PERFORM pg_temp.expect('H1 blockers check ok', r, 'pass_check_failed', 'false');
END $$;

-- H2 ⓐ 미부여 결제(탈퇴 보류) 10분 → 판매 중지·재개 막힘 → 대표 닫기 → 정상·재개 성공
DO $$
DECLARE u uuid := pg_temp.member('h2'); o uuid; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H2', '1201', false);
  UPDATE profiles SET withdrawn_at = now() WHERE id = u;
  INSERT INTO withdrawn_member_records (user_id) VALUES (u);
  PERFORM pg_temp.expect('H2 held', apply_market_pass_feedback('merchant1', '1201', NULL, 'PAYAPP_PASS_H2', 4, 300000, NULL, 1, now(), NULL), 'result', 'withdrawn_member_hold');
  PERFORM pg_temp.backdate(o, 'paid_feedback_at', interval '11 minutes');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H2 stop', r -> 'market_pass', 'stop_sales', 'true');
  PERFORM pg_temp.expect('H2 sales off', pg_temp.sales(), 'on', 'false');
  PERFORM pg_temp.expect('H2 alert', pg_temp.open_alert('PASS_PAID_UNFULFILLED'), 'n', '1');
  r := payapp_sales_resume_blockers();
  PERFORM pg_temp.expect('H2 blockers summed', r, 'paid_unfulfilled_count', '1');
  PERFORM pg_temp.expect('H2 blockers pass key', r, 'pass_paid_unfulfilled_count', '1');
  BEGIN
    PERFORM resume_payment_sales('payapp', 'owner', '재개');
    RAISE EXCEPTION 'FAIL H2 resume allowed';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'PAYMENT_SALES_RESUME_BLOCKED' THEN RAISE; END IF;
    RAISE NOTICE 'ok H2 resume blocked';
  END;
  PERFORM pg_temp.expect('H2 close', close_withdrawn_member_market_pass_order('00000000-0000-0000-0000-00000000000a', o, 'bank_transfer', '송금', 'op-h2'), 'closed', 'true');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H2 healthy', r -> 'market_pass', 'stop_sales', 'false');
  PERFORM pg_temp.expect('H2 alert resolved', pg_temp.open_alert('PASS_PAID_UNFULFILLED'), 'n', '0');
  PERFORM pg_temp.expect('H2 resume ok', resume_payment_sales('payapp', 'owner', '재개'), 'changed', 'true');
END $$;

-- H2b (pay-2) ⓐ 관리자 결제 확인 — 정상(같은 거래에서 부여됨)은 잡지 않고, 확인 뒤 미부여로 남은 주문(보류)은 잡는다
DO $$
DECLARE u uuid := pg_temp.member('h2b'); o uuid; o2 uuid; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H2B', NULL, false);
  PERFORM mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM pg_temp.expect('H2b admin confirm', resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'paid_confirmed', '확인', '1251', now(), NULL, NULL, NULL), 'ok', 'true');
  PERFORM pg_temp.backdate(o, 'admin_paid_confirmed_at', interval '11 minutes');
  PERFORM pg_temp.expect('H2b benign not caught', market_pass_health_snapshot(), 'paid_unfulfilled_count', '0');
  -- 확인 뒤 미부여로 남은 주문(통보 없음·관리자 확인만)을 직접 만든다
  o2 := pg_temp.order_(pg_temp.member('h2b2'), 'PAYAPP_PASS_H2B2', '1252', false);
  ALTER TABLE market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  UPDATE market_pass_orders SET status = 'manual_review', failure_code = 'PAYMENT_FOR_WITHDRAWN_MEMBER',
         admin_paid_confirmed_at = now() - interval '11 minutes', admin_paid_confirmed_by = '00000000-0000-0000-0000-00000000000a' WHERE id = o2;
  ALTER TABLE market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
  r := market_pass_health_snapshot();
  PERFORM pg_temp.expect('H2b held admin-confirmed caught', r, 'paid_unfulfilled_count', '1');
  PERFORM pg_temp.expect('H2b blockers', payapp_sales_resume_blockers(), 'pass_paid_unfulfilled_count', '1');
  -- 10분 안이면 아직 아님
  ALTER TABLE market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  UPDATE market_pass_orders SET admin_paid_confirmed_at = now() WHERE id = o2;
  ALTER TABLE market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
  PERFORM pg_temp.expect('H2b within 10m', market_pass_health_snapshot(), 'paid_unfulfilled_count', '0');
  ALTER TABLE market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  UPDATE market_pass_orders SET closed_without_grant_at = now(), closed_without_grant_method = 'bank_transfer', status = 'failed' WHERE id = o2;
  ALTER TABLE market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $$;

-- M2b (mig-2) 재개 점검이 lock_timeout 을 바꿔 둔 채 끝나지 않는다
DO $$
BEGIN
  PERFORM set_config('lock_timeout', '7s', true);
  PERFORM payapp_sales_resume_blockers();
  PERFORM pg_temp.expect('M2b lock_timeout restored', jsonb_build_object('v', current_setting('lock_timeout')), 'v', '7s');
END $$;

-- H3 ⓒ 돈 위험 manual_review(PAYAPP_READY_CANCEL_FAILED) → 판매 중지(주문별 경보 + 묶음 경보 둘 다) → 미결제 확인 → 정상
DO $$
DECLARE u uuid := pg_temp.member('h3'); o uuid; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H3', NULL, false);
  PERFORM mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H3 stop', r -> 'market_pass', 'money_review_count', '1');
  PERFORM pg_temp.expect('H3 sales off', pg_temp.sales(), 'on', 'false');
  PERFORM pg_temp.expect('H3 group alert', pg_temp.open_alert('PASS_MONEY_REVIEW'), 'n', '1');
  PERFORM pg_temp.expect('H3 order alert', pg_temp.open_alert('PAYAPP_READY_CANCEL_FAILED'), 'n', '1');
  PERFORM pg_temp.expect('H3 facts in progress', member_withdrawal_facts(u, true) -> 'inProgress', 'passOrders', '1');
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'unpaid_confirmed', '결제 안 됨 확인', NULL, NULL, NULL, NULL, NULL);
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H3 healthy', r -> 'market_pass', 'stop_sales', 'false');
  PERFORM pg_temp.expect('H3 group resolved', pg_temp.open_alert('PASS_MONEY_REVIEW'), 'n', '0');
  PERFORM pg_temp.expect('H3 facts clear', member_withdrawal_facts(u, true), 'inProgressTotal', '0');
  PERFORM pg_temp.sales_on();
END $$;

-- H4 ⓑ 취소 표식 10분 미처리 + 기간 active → 판매 중지 → 처리 → 정상. 기간 없는(미결제) 주문의 표식 → 경고만
DO $$
DECLARE u uuid := pg_temp.member('h4'); o uuid; o2 uuid; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H4', '1401', true);
  PERFORM apply_market_pass_feedback('merchant1', '1401', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.backdate(o, 'cancel_feedback_at', interval '11 minutes');
  o2 := pg_temp.order_(u, 'PAYAPP_PASS_H4B', '1402', false);
  PERFORM apply_market_pass_feedback('merchant1', '1402', NULL, NULL, 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.backdate(o2, 'cancel_feedback_at', interval '11 minutes');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H4 active stop', r -> 'market_pass', 'cancel_unprocessed_active_count', '1');
  PERFORM pg_temp.expect('H4 frozen count', r -> 'market_pass', 'cancel_unprocessed_frozen_count', '1');
  PERFORM pg_temp.expect('H4 sales off', pg_temp.sales(), 'on', 'false');
  PERFORM pg_temp.expect('H4 frozen alert', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE_FROZEN'), 'n', '1');
  PERFORM process_market_pass_cancellation(o);
  PERFORM process_market_pass_cancellation(o2);
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H4 healthy', r -> 'market_pass', 'stop_sales', 'false');
  PERFORM pg_temp.expect('H4 stale resolved', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE'), 'n', '0');
  PERFORM pg_temp.expect('H4 frozen resolved', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE_FROZEN'), 'n', '0');
  -- 외부 취소(⑦)는 판매를 끄지 않는다
  PERFORM pg_temp.expect('H4 external cancel no stop', r -> 'market_pass', 'money_review_count', '0');
  PERFORM pg_temp.sales_on();
END $$;

-- H5 ⓓ processing 20분 → 경고(판매 유지) → requeue → 해소 / H6 ⓕ requested 24시간 → 경고 → 철회 → 해소
DO $$
DECLARE u uuid := pg_temp.member('h5'); o uuid; g uuid; rid uuid; o6 uuid; g6 uuid; rid6 uuid; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H5', '1501', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund(u, g, gen_random_uuid()) ->> 'request_id')::uuid;
  PERFORM admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL);
  PERFORM pg_temp.backdate_req(rid, 'last_attempt_at', interval '21 minutes');
  o6 := pg_temp.order_(u, 'PAYAPP_PASS_H6', '1601', true);
  SELECT id INTO g6 FROM market_pass_grants WHERE order_id = o6;
  rid6 := (request_market_pass_refund(u, g6, gen_random_uuid()) ->> 'request_id')::uuid;
  PERFORM pg_temp.backdate_req(rid6, 'requested_at', interval '25 hours');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H5 no stop', r -> 'market_pass', 'stop_sales', 'false');
  PERFORM pg_temp.expect('H5 sales on', pg_temp.sales(), 'on', 'true');
  PERFORM pg_temp.expect('H5 stuck alert', pg_temp.open_alert('PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'), 'n', '1');
  PERFORM pg_temp.expect('H6 waiting alert', pg_temp.open_alert('PASS_REFUND_REQUEST_WAITING'), 'n', '1');
  PERFORM pg_temp.expect('H6 waiting alert no member key',
    (SELECT jsonb_build_object('k', details ? 'payment_order_id' OR details ? 'user_id' OR details ? 'order_id' OR details ? 'mul_no')
       FROM payment_reconciliation_alerts WHERE code = 'PASS_REFUND_REQUEST_WAITING' AND resolved_at IS NULL), 'k', 'false');
  PERFORM pg_temp.expect('H6 facts passRefunds', member_withdrawal_facts(u, true) -> 'inProgress', 'passRefunds', '2');
  PERFORM requeue_stuck_market_pass_refund(rid);
  PERFORM withdraw_market_pass_refund_request(u, rid6);
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H5 stuck resolved', pg_temp.open_alert('PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'), 'n', '0');
  PERFORM pg_temp.expect('H6 waiting resolved', pg_temp.open_alert('PASS_REFUND_REQUEST_WAITING'), 'n', '0');
END $$;

-- H7 ⓔ 콘솔 취소로 닫았는데 승인취소 통보 없음 24시간 → 경고(그 회원 탈퇴 막음) → [취소 요청 확인] → 해소
--    B1 의 B(취소가 A 에 기록됨)는 ⓔ 대상이 아님
DO $$
DECLARE u uuid := pg_temp.member('h7'); o uuid; r jsonb; ua uuid := pg_temp.member('h7a'); ub uuid := pg_temp.member('h7b'); a uuid; b uuid;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_H7', '1701', false);
  PERFORM mark_market_pass_order_terminal(o, 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', o, 'cancel_handled', '콘솔 취소', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
  PERFORM pg_temp.backdate(o, 'closed_without_grant_at', interval '25 hours');
  -- B1: A(관리자 결제 확인, X)·B(var1) — B 를 콘솔 취소로 닫고 X 취소가 A 에 기록
  a := pg_temp.order_(ua, 'PAYAPP_PASS_H7A', NULL, false);
  b := pg_temp.order_(ub, 'PAYAPP_PASS_H7B', NULL, false);
  PERFORM mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', a, 'paid_confirmed', '콘솔', '1799', now(), NULL, NULL, NULL);
  PERFORM apply_market_pass_feedback('merchant1', '1799', NULL, 'PAYAPP_PASS_H7B', 4, 300000, NULL, 1, now(), NULL);
  PERFORM pg_temp.expect('H7 B ref alert', member_withdrawal_facts(ub, true) -> 'inProgress', 'alerts', '0');
  PERFORM apply_market_pass_feedback('merchant1', '1799', NULL, 'PAYAPP_PASS_H7B', 9, 300000, NULL, 1, NULL, now());
  PERFORM pg_temp.expect('H7 B member blocked by B alert', member_withdrawal_facts(ub, true) -> 'inProgress', 'alerts', '1');
  PERFORM resolve_market_pass_order_review('00000000-0000-0000-0000-00000000000a', b, 'cancel_handled', '콘솔 취소', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
  PERFORM pg_temp.backdate(b, 'closed_without_grant_at', interval '25 hours');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H7 alert only for H7', pg_temp.open_alert('PASS_CANCEL_REQUEST_UNCONFIRMED'), 'n', '1');
  PERFORM pg_temp.expect('H7 alert key', (SELECT details FROM payment_reconciliation_alerts WHERE code = 'PASS_CANCEL_REQUEST_UNCONFIRMED' AND resolved_at IS NULL), 'payment_order_id', o::text);
  PERFORM pg_temp.expect('H7 member blocked', member_withdrawal_facts(u, true) -> 'inProgress', 'alerts', '1');
  PERFORM confirm_market_pass_cancel_request('00000000-0000-0000-0000-00000000000a', o, '콘솔 취소 완료 확인', NULL);
  PERFORM pg_temp.expect('H7 member unblocked', member_withdrawal_facts(u, true) -> 'inProgress', 'alerts', '0');
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H7 resolved', pg_temp.open_alert('PASS_CANCEL_REQUEST_UNCONFIRMED'), 'n', '0');
  PERFORM pg_temp.sales_on();
END $$;

-- F 탈퇴 판정
DO $$
DECLARE u1 uuid := pg_temp.member('f1'); u2 uuid := pg_temp.member('f2'); u3 uuid := pg_temp.member('f3'); u4 uuid := pg_temp.member('f4');
  o uuid; g uuid; f jsonb; v_prod uuid := (SELECT id FROM market_pass_products WHERE workspace_subject='korean'); n jsonb;
BEGIN
  -- 동의만 있는 회원 → 완전 삭제 아님
  n := build_market_pass_checkout_notice(v_prod);
  PERFORM record_market_pass_checkout_ack(u1, v_prod, gen_random_uuid(), n ->> 'sha256', repeat('a', 64));
  f := member_withdrawal_facts(u1, true);
  PERFORM pg_temp.expect('F1 ack only hasOrders', f, 'hasOrdersOrAttempts', 'true');
  PERFORM pg_temp.expect('F1 ack only fullDelete', f, 'fullDeleteAllowed', 'false');
  PERFORM pg_temp.expect('F1 not payer', f, 'hadPayment', 'false');
  -- 결제한 회원 → 결제 회원·환불 기간 열림·남은 회원권
  o := pg_temp.order_(u2, 'PAYAPP_PASS_F2', '1901', true);
  f := member_withdrawal_facts(u2, true);
  PERFORM pg_temp.expect('F2 payer', f, 'hadPayment', 'true');
  PERFORM pg_temp.expect('F2 reason', jsonb_build_object('x', f -> 'hadPaymentReasons' ? 'MARKET_PASS_ORDER'), 'x', 'true');
  PERFORM pg_temp.expect('F2 period kind', f -> 'refundPeriodOpen' -> 0, 'kind', 'market_pass');
  PERFORM pg_temp.expect('F2 period inBuffer', f -> 'refundPeriodOpen' -> 0, 'inBuffer', 'false');
  PERFORM pg_temp.expect('F2 self reason', jsonb_build_object('x', f -> 'selfReasons' ? 'REFUND_PERIOD_OPEN'), 'x', 'true');
  PERFORM pg_temp.expect('F2 active passes', jsonb_build_object('n', jsonb_array_length(f -> 'activePasses')), 'n', '1');
  -- 받은 뒤 → 환불 기간 항목 없음
  PERFORM reserve_market_pass_download(u2, '10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', NULL, NULL);
  PERFORM pg_temp.expect('F2 downloaded no period', jsonb_build_object('n', jsonb_array_length(member_withdrawal_facts(u2, true) -> 'refundPeriodOpen')), 'n', '0');
  -- 결제창 미확인(만료·mul_no 있음·8/16/32 아님)
  o := pg_temp.order_(u3, 'PAYAPP_PASS_F3', '1902', false);
  PERFORM mark_market_pass_order_terminal(o, 'ready', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED');
  f := member_withdrawal_facts(u3, true);
  PERFORM pg_temp.expect('F3 unverified', jsonb_build_object('n', jsonb_array_length(f -> 'providerUnverified')), 'n', '1');
  PERFORM pg_temp.expect('F3 fullDelete false', f, 'fullDeleteAllowed', 'false');
  -- 회원을 찾는 키 없는 경보는 막지 않음, payment_order_id 경보는 막음
  PERFORM record_payment_alert('PASS_CLOSED_ORDER_PAID_FEEDBACK', 'warning', 'x', jsonb_build_object('dedupe_key', 'pass_closed_order_paid_feedback:' || o, 'pass_order_uuid', o));
  PERFORM pg_temp.expect('F3 dedupe alert not blocking', member_withdrawal_facts(u3, true) -> 'inProgress', 'alerts', '0');
  PERFORM record_payment_alert('PASS_REFUND_CANCEL_FEEDBACK_IGNORED', 'critical', 'x', jsonb_build_object('payment_order_id', o));
  PERFORM pg_temp.expect('F3 order alert blocking', member_withdrawal_facts(u3, true) -> 'inProgress', 'alerts', '1');
  -- 충전 쪽 보존: 충전 환불 pending_review 회원 → 바탕 함수와 결과가 같음(회원권 키 제외)
  INSERT INTO refund_requests (id, user_id, status) VALUES (gen_random_uuid(), u4, 'pending_review');
  PERFORM pg_temp.expect('F4 charge pending_review still blocks', member_withdrawal_facts(u4, true) -> 'inProgress', 'pointRefunds', '1');
END $$;
-- F6 (m-a) 표시 환불 일수는 M2 market_pass_refund_deadline 과 같은 규칙(설정이 3650 초과·잘못이면 동의 당시 일수)
DO $$
DECLARE u uuid := pg_temp.member('f6'); o uuid; v_old jsonb := (SELECT value FROM system_settings WHERE key = 'market_pass_policy'); f jsonb; v_snap integer;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_F6', '1906', true);
  v_snap := (SELECT refund_days_snapshot FROM market_pass_orders WHERE id = o);
  UPDATE system_settings SET value = value || '{"refundDays": "9999"}' WHERE key = 'market_pass_policy';
  f := member_withdrawal_facts(u, true) -> 'refundPeriodOpen' -> 0;
  PERFORM pg_temp.expect('F6 over 3650 -> snapshot', f, 'refundDays', v_snap::text);
  PERFORM pg_temp.expect('F6 deadline matches M2', jsonb_build_object('same', (f ->> 'deadline')::timestamptz = (SELECT market_pass_refund_deadline(o2.grant_id) FROM market_pass_orders o2 WHERE o2.id = o)), 'same', 'true');
  UPDATE system_settings SET value = value || jsonb_build_object('refundDays', (v_snap + 3)::text) WHERE key = 'market_pass_policy';
  PERFORM pg_temp.expect('F6 longer setting used', member_withdrawal_facts(u, true) -> 'refundPeriodOpen' -> 0, 'refundDays', (v_snap + 3)::text);
  UPDATE system_settings SET value = value || '{"refundDays": "x"}' WHERE key = 'market_pass_policy';
  PERFORM pg_temp.expect('F6 invalid -> snapshot', member_withdrawal_facts(u, true) -> 'refundPeriodOpen' -> 0, 'refundDays', v_snap::text);
  UPDATE system_settings SET value = v_old WHERE key = 'market_pass_policy';
END $$;

-- 충전 키가 바탕과 같은지: 바탕 원문을 pg_temp 로 만들어 같은 회원으로 비교
\i /private/tmp/claude-501/-Users-donald-Documents-project-create-quiz-ai/bcf1afbb-88fd-4a7e-8f80-96dcbcebf86a/scratchpad/pass-m3/base_facts.sql
DO $$
DECLARE u uuid; a jsonb; b jsonb;
BEGIN
  FOR u IN SELECT id FROM profiles LOOP
    a := member_withdrawal_facts(u, true);
    b := public.member_withdrawal_facts_base(u, true);
    -- 회원권이 없는 회원은 회원권 키를 빼면 바탕과 같다
    IF NOT EXISTS (SELECT 1 FROM market_pass_orders o WHERE o.user_id = u) AND NOT EXISTS (SELECT 1 FROM market_pass_checkout_acks k WHERE k.user_id = u) THEN
      IF (a - 'activePasses' || jsonb_build_object('inProgress', (a -> 'inProgress') - 'passRefunds' - 'passOrders')) IS DISTINCT FROM b THEN
        RAISE EXCEPTION 'FAIL F5 charge keys differ for % : % vs %', u, a, b;
      END IF;
    END IF;
  END LOOP;
  RAISE NOTICE 'ok F5 charge-only members equal baseline';
END $$;
DROP FUNCTION public.member_withdrawal_facts_base(uuid, boolean);

-- R 보고서·결제 내역·관리자 목록
DO $$
DECLARE u uuid := pg_temp.member('r1'); o uuid; g uuid; rid uuid; n integer; r jsonb;
BEGIN
  o := pg_temp.order_(u, 'PAYAPP_PASS_R1', '2001', true);
  SELECT id INTO g FROM market_pass_grants WHERE order_id = o;
  rid := (request_market_pass_refund(u, g, gen_random_uuid()) ->> 'request_id')::uuid;
  PERFORM admin_refund_market_pass('00000000-0000-0000-0000-00000000000a', rid, NULL, NULL);
  PERFORM record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:2001', now());
  PERFORM finalize_market_pass_refund(rid, 'payapp-cancel:2001', now(), 'processor');
  SELECT count(*) INTO n FROM report_market_pass_lines(now() - interval '1 day', now() + interval '1 day') x WHERE x.order_id = 'PAYAPP_PASS_R1';
  PERFORM pg_temp.expect('R1 two lines', jsonb_build_object('n', n), 'n', '2');
  SELECT count(*) INTO n FROM report_market_pass_lines(now() - interval '1 day', now() + interval '1 day') x WHERE x.order_id IN ('PAYAPP_PASS_H7', 'PAYAPP_PASS_H7B');
  PERFORM pg_temp.expect('R1 closed orders no lines', jsonb_build_object('n', n), 'n', '0');
  SELECT count(*) INTO n FROM report_market_pass_lines(now() - interval '1 day', now() + interval '1 day') x WHERE x.order_id = 'PAYAPP_PASS_H7A';
  PERFORM pg_temp.expect('R1 B1 A payment only (A not yet refunded)', jsonb_build_object('n', n), 'n', '1');
  PERFORM set_config('request.jwt.claim.sub', u::text, true);
  SELECT count(*) INTO n FROM get_my_market_pass_payments() p WHERE p.refunded_amount = 300000;
  PERFORM pg_temp.expect('G1 my payments', jsonb_build_object('n', n), 'n', '1');
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM process_market_pass_cancellation((SELECT id FROM market_pass_orders WHERE order_id = 'PAYAPP_PASS_H7A'));
  r := list_market_pass_admin(jsonb_build_object('email', 'h5@test'));
  PERFORM pg_temp.expect('L1 products', jsonb_build_object('n', jsonb_array_length(r -> 'products')), 'n', '2');
  PERFORM pg_temp.expect('L1 member grants', jsonb_build_object('x', jsonb_array_length(r -> 'grants') >= 1), 'x', 'true');
  PERFORM pg_temp.expect('L1 manual review list has B1 A', jsonb_build_object('x', (r -> 'manualReviewOrders')::text LIKE '%PAYAPP_PASS_H7A%'), 'x', 'true');
  PERFORM pg_temp.expect('L1 open jobs has A ref', jsonb_build_object('x', (r -> 'openRefundJobs')::text LIKE '%referenceMismatchOrderId%'), 'x', 'true');
  PERFORM pg_temp.expect('L1 refund requests key', jsonb_build_object('x', r ? 'refundRequests' AND r ? 'cancelRequestUnconfirmed' AND r ? 'requestHistory'), 'x', 'true');
END $$;
-- M5 작업
SELECT pg_temp.expect('M5 job', (SELECT to_jsonb(j) FROM cron.job j WHERE jobname = 'market-pass-expiry-reminder'), 'schedule', '7 3,9,15,21 * * *');

-- H8 스냅숏 오류 격리(거래 안에서 스냅숏을 오류 내는 사본으로 바꿈 → 되돌림)
BEGIN;
CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp'
AS $x$ BEGIN RAISE EXCEPTION 'BOOM'; END $x$;
DO $$
DECLARE r jsonb; run jsonb;
BEGIN
  r := enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H8 enforce survives', r -> 'market_pass', 'pass_check_failed', 'true');
  PERFORM pg_temp.expect('H8 failed alert', pg_temp.open_alert('PASS_HEALTH_CHECK_FAILED'), 'n', '1');
  PERFORM pg_temp.expect('H8 sales untouched', pg_temp.sales(), 'on', 'true');
  r := payapp_sales_resume_blockers();
  PERFORM pg_temp.expect('H8 blockers failed', r, 'pass_check_failed', 'true');
  PERFORM pg_temp.expect('H8 blockers block', r, 'money_review_count', '1');
  run := start_payment_reconciliation_run(50);
  RAISE NOTICE 'ok H8 start %', left(run::text, 200);
  IF run ? 'run_id' THEN
    PERFORM pg_temp.expect('H8 finish ok', finish_payment_reconciliation_run((run ->> 'run_id')::uuid, true, NULL, NULL), 'already_completed', 'false');
  END IF;
END $$;
CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public', 'pg_temp'
AS $x$ BEGIN RAISE EXCEPTION USING ERRCODE = '55P03', MESSAGE = 'LOCKED'; END $x$;
DO $$
BEGIN
  PERFORM enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H8 retryable alert', pg_temp.open_alert('PASS_HEALTH_CHECK_RETRYABLE'), 'n', '1');
END $$;
ROLLBACK;
DO $$
BEGIN
  PERFORM enforce_payment_reconciliation_health();
  PERFORM pg_temp.expect('H8 restored healthy', pg_temp.open_alert('PASS_HEALTH_CHECK_FAILED'), 'n', '0');
END $$;
