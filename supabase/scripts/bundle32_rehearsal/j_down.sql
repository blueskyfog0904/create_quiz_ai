-- 32번 묶음 리허설: j — 되돌리기 M4→M3→M2→M1 사본(막힘 조건: 주문·M3 건너뜀·밖 참조·동의·알림 종류·열린 경보, 성공 뒤 바탕 지문)
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle32_rehearsal/generate.mjs 가 원본(마이그레이션·되돌리기)에서 만든다.
-- 실행(운영, 대표 승인 뒤 새벽 — 5분 정각을 피해 한 파일씩): supabase db query --remote --yes -o json --file supabase/scripts/bundle32_rehearsal/j_down.sql
-- 언제(M1·M4 머리말과 같은 창): 탈퇴 처리·관리자 예외 환불이 진행 중이 아닐 때(관리자 화면에서 작업 중인 사람이 없을 때),
--   5분 정각(pg_cron */5 — 대사·점검)을 피해, (미인증 계정 정리 20270101100000 적용 뒤에는) 03:30~03:50 KST 를 피해 — 권장 창 02:30~03:25 KST.
--   j 는 profiles·market_download_events·market_items 를 ROLLBACK 까지 ACCESS EXCLUSIVE 로 쥔다(최대 2.5초) — 위 창을 꼭 지킨다.
-- 결과: 마지막 문장이 언제나 RAISE EXCEPTION 으로 거래를 끝낸다(ROLLBACK). 통과 = 'RH32_RESULT_ROLLBACK …', 실패 = 'RH FAIL […] …'.
--   'REHEARSAL_INVALID_LEASE_HELD'(g 만) = 실제 대사가 리스를 쥐고 있어 무효 — 몇 분 뒤 다시(돈 영향 없음, 실패로 세지 않음).
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL transaction_timeout = '2500ms';
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
INSERT INTO _rh_ctx (k, v) VALUES ('txid', txid_current()::text);
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL) ON COMMIT DROP;
CREATE TEMP TABLE _rh_locks (n serial PRIMARY KEY, test text NOT NULL, lock text NOT NULL) ON COMMIT DROP;
-- 기존 표 = 이 파일이 시작할 때 있던 public 표(새 회원권 표·임시 표는 잠금 대조에서 빠진다)
CREATE TEMP TABLE _rh_rel0 ON COMMIT DROP AS SELECT c.oid FROM pg_class c WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace;
GRANT ALL ON _rh_ctx, _rh_log, _rh_locks, _rh_rel0 TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq, _rh_locks_n_seq TO PUBLIC;

CREATE FUNCTION pg_temp.ctx_set(p_k text, p_v text) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO _rh_ctx (k, v) VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v
$f$;
CREATE FUNCTION pg_temp.ctx(p_k text) RETURNS text LANGUAGE sql AS $f$ SELECT v FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.uid(p_k text) RETURNS uuid LANGUAGE sql AS $f$ SELECT v::uuid FROM _rh_ctx WHERE k = p_k $f$;
-- 이 거래 안인지(문장마다 커밋하는 실행기면 _rh_ctx 가 이미 없어 여기서 멈춘다)
CREATE FUNCTION pg_temp.guard() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF (SELECT v FROM _rh_ctx WHERE k = 'txid') IS DISTINCT FROM txid_current()::text THEN
    RAISE EXCEPTION 'RH FAIL [guard] 리허설 거래 밖에서 실행됨 — 멈춘다';
  END IF;
END $f$;
CREATE FUNCTION pg_temp.fail(p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'RH FAIL [%] %', COALESCE(pg_temp.ctx('case'), '-'), left(p_msg, 1500);
END $f$;
CREATE FUNCTION pg_temp.ok(p_label text, p_got jsonb, p_key text, p_want text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF (p_got ->> p_key) IS DISTINCT FROM p_want THEN
    PERFORM pg_temp.fail(p_label || ': ' || p_key || '=' || COALESCE(p_got ->> p_key, 'NULL') || ' (기대 ' || COALESCE(p_want, 'NULL') || ') 전체=' || COALESCE(left(p_got::text, 900), 'NULL'));
  END IF;
  RETURN p_label;
END $f$;
CREATE FUNCTION pg_temp.yes(p_label text, p_cond boolean) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_label || ' — 거짓');
  END IF;
  RETURN p_label;
END $f$;
-- 동적 SQL 이 오류로 끝나야 한다: 메시지가 p_prefix 로 시작(또는 SQLSTATE 가 p_prefix). 그 문장의 변경은 되돌려진다.
CREATE FUNCTION pg_temp.err(p_label text, p_sql text, p_prefix text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_msg text;
  v_state text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    v_msg := SQLERRM;
    v_state := SQLSTATE;
  END;
  IF v_msg IS NULL THEN
    PERFORM pg_temp.fail(p_label || ' — 오류가 나야 하는데 통과');
  ELSIF left(v_msg, length(p_prefix)) <> p_prefix AND v_state <> p_prefix THEN
    PERFORM pg_temp.fail(p_label || ' — 기대 ' || p_prefix || ', 실제 ' || v_msg || ' [' || v_state || ']');
  END IF;
  RETURN p_label;
END $f$;
CREATE FUNCTION pg_temp.n(p bigint) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$ SELECT jsonb_build_object('n', p) $f$;
CREATE FUNCTION pg_temp.lock_list() RETURNS text[] LANGUAGE sql AS $f$
  SELECT COALESCE(array_agg(DISTINCT c.relname || ':' || l.mode), '{}')
    FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
   WHERE l.pid = pg_backend_pid() AND l.locktype = 'relation' AND l.granted
     AND l.mode IN ('ShareUpdateExclusiveLock', 'ShareLock', 'ShareRowExclusiveLock', 'ExclusiveLock', 'AccessExclusiveLock')
     AND l.relation IN (SELECT r.oid FROM _rh_rel0 r)
$f$;
CREATE FUNCTION pg_temp.mode_rank(p_mode text) RETURNS integer LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE p_mode WHEN 'ShareUpdateExclusiveLock' THEN 4 WHEN 'ShareLock' THEN 5 WHEN 'ShareRowExclusiveLock' THEN 6
                     WHEN 'ExclusiveLock' THEN 7 WHEN 'AccessExclusiveLock' THEN 8 ELSE 0 END
$f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;

-- 시험 계정 역할·상태(이 도우미 밖에서 profiles 를 바꾸지 않는다 — 생성기가 확인)
CREATE FUNCTION pg_temp.set_admin(p_user uuid, p_role text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET is_admin = (p_role IS NOT NULL), admin_role = p_role
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;
CREATE FUNCTION pg_temp.set_perms(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user AND u.email LIKE '%@test.com') THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  DELETE FROM public.admin_permission_grants WHERE user_id = p_user;
  INSERT INTO public.admin_permission_grants (user_id, permission, granted_by)
  SELECT p_user, x, pg_temp.uid('T1') FROM unnest(p_perms) AS x;
END $f$;
CREATE FUNCTION pg_temp.staff(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.set_admin(p_user, 'staff');
  PERFORM pg_temp.set_perms(p_user, p_perms);
END $f$;
-- 경우의 행위자: T1 대표 역할, T2 직원(passes.view·passes.manage·orders.view·members.view)
CREATE FUNCTION pg_temp.actors() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.set_admin(pg_temp.uid('T1'), 'owner');
  PERFORM pg_temp.staff(pg_temp.uid('T2'), ARRAY['passes.view', 'passes.manage', 'orders.view', 'members.view']);
END $f$;
-- 탈퇴한 시험 회원 흉내(거래 안에서만): withdrawn_at + 탈퇴 기록 행(표지 operation_key 'rh32-wd-…')
CREATE FUNCTION pg_temp.mark_withdrawn(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET withdrawn_at = now()
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  INSERT INTO public.withdrawn_member_records (user_id, operation_key, withdrawn_at, method, actor_id, had_payment, result, policy_snapshot)
  VALUES (p_user, 'rh32-wd-' || p_user, now(), 'owner', pg_temp.uid('T1'), true, '{"rh": "rh32"}', '{"rh": "rh32"}');
END $f$;
CREATE FUNCTION pg_temp.delete_test_profile(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  DELETE FROM public.profiles p
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;

-- 회원권 상품·설정
CREATE FUNCTION pg_temp.prod(p_subject text) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT p.id FROM public.market_pass_products p WHERE p.workspace_subject = p_subject);
END $f$;
CREATE FUNCTION pg_temp.rev(p_product uuid) RETURNS integer LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT p.revision FROM public.market_pass_products p WHERE p.id = p_product);
END $f$;
CREATE FUNCTION pg_temp.pol() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_policy');
END $f$;
CREATE FUNCTION pg_temp.save_pol(p_actor uuid, p_values jsonb, p_confirm boolean DEFAULT false) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.save_market_pass_policy(p_actor, (pg_temp.pol() ->> 'version')::integer, p_values, 'rh32 리허설', '{"rh": "rh32"}', p_confirm);
END $f$;
CREATE FUNCTION pg_temp.save_prod(p_actor uuid, p_subject text, p_values jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.save_market_pass_product(p_actor, pg_temp.prod(p_subject), pg_temp.rev(pg_temp.prod(p_subject)), p_values, 'rh32 리허설', '{"rh": "rh32"}');
END $f$;
-- 국어 판매 켜기 + 회원 공개 + 하루 상한(대표 T1)
CREATE FUNCTION pg_temp.open_sales(p_limit integer DEFAULT 30) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  PERFORM pg_temp.actors();
  v := pg_temp.save_prod(pg_temp.uid('T1'), 'korean', '{"salesEnabled": true}');
  IF v ->> 'ok' IS DISTINCT FROM 'true' THEN
    PERFORM pg_temp.fail('국어 판매 켜기 실패: ' || v::text);
  END IF;
  v := pg_temp.save_pol(pg_temp.uid('T1'), jsonb_build_object('openToMembers', true, 'dailyDownloadLimit', p_limit));
  IF v ->> 'ok' IS DISTINCT FROM 'true' THEN
    PERFORM pg_temp.fail('회원권 공개 실패: ' || v::text);
  END IF;
END $f$;

-- 주문·통보 흉내(결제번호는 '3203203' 접두, 주문 번호는 'PAYAPP_PASS_RH32_' 접두)
CREATE FUNCTION pg_temp.mul(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p IS NULL THEN NULL ELSE '3203203' || p END $f$;
CREATE FUNCTION pg_temp.oid_(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p IS NULL THEN NULL ELSE 'PAYAPP_PASS_RH32_' || p END $f$;
-- 동의 → 주문(→ 선점 → 저장 → 결제완료). 반환 = 주문 uuid
CREATE FUNCTION pg_temp.order_(p_user uuid, p_tag text, p_mul text, p_pay boolean, p_subject text DEFAULT 'korean') RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_prod uuid := pg_temp.prod(p_subject);
  v_att uuid := gen_random_uuid();
  n jsonb; a jsonb; o jsonb; f jsonb;
BEGIN
  n := public.build_market_pass_checkout_notice(v_prod);
  a := public.record_market_pass_checkout_ack(p_user, v_prod, v_att, n ->> 'sha256', repeat('a', 64));
  o := public.prepare_market_pass_order(p_user, v_prod, v_att, (a ->> 'ack_id')::uuid, pg_temp.ctx('pm'),
         (SELECT p.price FROM public.market_pass_products p WHERE p.id = v_prod), 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_(p_tag), 30);
  IF o ->> 'order_uuid' IS NULL THEN
    PERFORM pg_temp.fail('주문 만들기 실패(' || p_tag || '): ' || COALESCE(o::text, 'NULL') || ' / 동의 ' || COALESCE(a::text, 'NULL'));
  END IF;
  PERFORM public.begin_market_pass_payapp_request((o ->> 'order_uuid')::uuid);
  IF p_mul IS NOT NULL THEN
    PERFORM public.store_market_pass_payapp_request((o ->> 'order_uuid')::uuid, pg_temp.mul(p_mul), 'https://rh32.invalid/pay');
  END IF;
  IF p_pay THEN
    f := pg_temp.fb(p_mul, p_tag, 4, (SELECT p.price FROM public.market_pass_products p WHERE p.id = v_prod));
    IF f ->> 'result' IS DISTINCT FROM 'fulfilled' THEN
      PERFORM pg_temp.fail('결제완료 흉내 실패(' || p_tag || '): ' || f::text);
    END IF;
  END IF;
  RETURN (o ->> 'order_uuid')::uuid;
END $f$;
-- 페이앱 통보 흉내: 4 = 결제완료(pay_date), 8·16·32 = 요청 취소류, 9·64 = 승인취소(canceldate)
CREATE FUNCTION pg_temp.fb(p_mul text, p_tag text, p_state integer, p_price integer, p_pay_date timestamptz DEFAULT now(), p_pay_type integer DEFAULT 1)
RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.apply_market_pass_feedback(pg_temp.ctx('merchant'), pg_temp.mul(p_mul), NULL, pg_temp.oid_(p_tag), p_state, p_price, NULL, p_pay_type,
    CASE WHEN p_state = 4 THEN p_pay_date END, CASE WHEN p_state IN (9, 64) THEN now() END);
END $f$;
-- 부분취소(70): 새 mul_no·원 mul_no·부분 금액·원금
CREATE FUNCTION pg_temp.fb70(p_mul text, p_orig text, p_price integer, p_orig_price integer, p_tag text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.apply_market_pass_feedback(pg_temp.ctx('merchant'), pg_temp.mul(p_mul), pg_temp.mul(p_orig), pg_temp.oid_(p_tag), 70, p_price, p_orig_price, 1, NULL, now());
END $f$;
CREATE FUNCTION pg_temp.ord(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_orders x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.grt(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_grants x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.req(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_refund_requests x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.grant_of(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT g.id FROM public.market_pass_grants g WHERE g.order_id = p_order);
END $f$;
CREATE FUNCTION pg_temp.req_of(p_order uuid, p_status text) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.id FROM public.market_pass_refund_requests r WHERE r.order_id = p_order AND r.status = p_status ORDER BY r.created_at DESC LIMIT 1);
END $f$;
CREATE FUNCTION pg_temp.request(p_user uuid, p_grant uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb := public.request_market_pass_refund(p_user, p_grant, gen_random_uuid());
BEGIN
  IF v ->> 'request_id' IS NULL THEN
    PERFORM pg_temp.fail('회원 환불 요청 실패: ' || v::text);
  END IF;
  RETURN (v ->> 'request_id')::uuid;
END $f$;
-- 시각 앞당기기(가드 트리거를 거래 안에서만 잠시 끈다 — 새 표라 기존 표 잠금이 아니다)
CREATE FUNCTION pg_temp.backdate(p_order uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  EXECUTE format('UPDATE public.market_pass_orders SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_order;
  ALTER TABLE public.market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $f$;
CREATE FUNCTION pg_temp.backdate_grant(p_grant uuid, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_grants DISABLE TRIGGER market_pass_grants_guard;
  UPDATE public.market_pass_grants SET starts_at = starts_at - p_interval, ends_at = ends_at - p_interval, created_at = created_at - p_interval
   WHERE id = p_grant;
  ALTER TABLE public.market_pass_grants ENABLE TRIGGER market_pass_grants_guard;
END $f$;
CREATE FUNCTION pg_temp.backdate_req(p_req uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_refund_requests DISABLE TRIGGER market_pass_refund_requests_guard;
  EXECUTE format('UPDATE public.market_pass_refund_requests SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_req;
  ALTER TABLE public.market_pass_refund_requests ENABLE TRIGGER market_pass_refund_requests_guard;
END $f$;
CREATE FUNCTION pg_temp.set_order(p_order uuid, p_values jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  UPDATE public.market_pass_orders o SET (status, failure_code, admin_paid_confirmed_at, admin_paid_confirmed_by, closed_without_grant_at, closed_without_grant_method)
    = (SELECT x.status, x.failure_code, x.admin_paid_confirmed_at, x.admin_paid_confirmed_by, x.closed_without_grant_at, x.closed_without_grant_method
         FROM jsonb_populate_record(o, p_values) x)
   WHERE o.id = p_order;
  ALTER TABLE public.market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $f$;
-- 경보(이 거래가 만든 것만 — created_at = 거래 시작 시각 이후)
CREATE FUNCTION pg_temp.open_alert(p_code text) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code = p_code AND a.created_at >= now()));
END $f$;
CREATE FUNCTION pg_temp.codes_of(p_order uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN jsonb_build_object('codes', COALESCE((SELECT string_agg(a.code, ',' ORDER BY a.code) FROM public.payment_reconciliation_alerts a
                                               WHERE a.resolved_at IS NULL AND a.created_at >= now() AND a.details ->> 'payment_order_id' = p_order::text), '-'));
END $f$;
-- 그 기간에 회원권 다운로드 기록 1행(판정을 거짓으로 만드는 사본 — 다운로드 함수가 넣는 열과 같다. 시험 자료 1 의 파일)
CREATE FUNCTION pg_temp.fake_dl(p_grant uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  INSERT INTO public.market_download_events (user_id, item_id, asset_kind, ip_address, workspace_subject, event_target_type,
                                             subproduct_file_id, pass_grant_id, user_agent)
  SELECT g.user_id, pg_temp.uid('K1'), 'subproduct_file', '203.0.113.32', g.workspace_subject, 'pass_file', pg_temp.uid('F1'), g.id, 'rh32 사본'
    FROM public.market_pass_grants g WHERE g.id = p_grant;
END $f$;
-- 거래 안에서 함수 본문을 고친 사본으로 바꾼다(경우가 끝나면 되돌려짐). 고칠 곳이 정확히 한 번 있어야 한다.
CREATE FUNCTION pg_temp.swap_fn(p_sig text, p_from text, p_to text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_def text := pg_get_functiondef(to_regprocedure(p_sig));
BEGIN
  IF array_length(string_to_array(v_def, p_from), 1) <> 2 THEN
    PERFORM pg_temp.fail('사본 만들기: ' || p_sig || ' 에서 고칠 곳이 한 번이 아님');
  END IF;
  EXECUTE replace(v_def, p_from, p_to);
  RETURN v_def;
END $f$;
-- 5-3 '잠금 뒤 다시 읽기' 사이에 다른 세션이 커밋한 변화를 흉내(_rh_ctx 'inject' = 'request:<기간>' | 'withdraw:<요청>' | 'reject:<요청>').
--   처리 함수의 사본이 잠금 없는 읽기와 잠금 뒤 다시 읽기 사이에서 부른다(pg_temp.swap_fn). 직접 불러 '그 변화가 커밋돼 있는 상태'도 만든다.
CREATE FUNCTION pg_temp.rh32_inject() RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.ctx('inject');
  v_kind text := split_part(v, ':', 1);
  v_id uuid := NULLIF(split_part(v, ':', 2), '')::uuid;
BEGIN
  IF v_kind = 'request' THEN
    INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, deadline_at, status, refund_amount)
    SELECT g.user_id, g.id, g.order_id, gen_random_uuid(), 'member_request', now(), public.market_pass_refund_deadline(g.id), 'requested', o.expected_amount
      FROM public.market_pass_grants g JOIN public.market_pass_orders o ON o.id = g.order_id WHERE g.id = v_id;
    UPDATE public.market_pass_grants SET status = 'refund_pending', status_reason = 'rh32_inject', status_changed_at = now() WHERE id = v_id;
  ELSIF v_kind IN ('withdraw', 'reject') THEN
    IF v_kind = 'withdraw' THEN
      UPDATE public.market_pass_refund_requests SET status = 'withdrawn', withdrawn_at = now() WHERE id = v_id;
    ELSE
      UPDATE public.market_pass_refund_requests
         SET status = 'rejected', rejected_at = now(), reject_member_reason = 'rh32 사유입니다', reject_eligible = true, resolved_by = pg_temp.uid('T1')
       WHERE id = v_id;
    END IF;
    PERFORM set_config('market_pass.request_reopen', 'on', true);
    UPDATE public.market_pass_grants SET status = 'active', status_reason = 'rh32_inject', status_changed_at = now()
     WHERE id = (SELECT r.grant_id FROM public.market_pass_refund_requests r WHERE r.id = v_id);
    PERFORM set_config('market_pass.request_reopen', 'off', true);
  ELSE
    RAISE EXCEPTION 'RH FAIL [inject] 모르는 흉내: %', v;
  END IF;
END $f$;
-- 역할을 바꿨다 되돌리기(RESET ROLE 은 로그인 역할로 가므로 쓰지 않는다 — 바꾸기 전 역할로 되돌린다)
CREATE FUNCTION pg_temp.as_role(p_role text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_prev text := current_user;
BEGIN
  EXECUTE format('SET LOCAL ROLE %I', p_role);
  RETURN v_prev;
END $f$;
CREATE FUNCTION pg_temp.back_role(p_prev text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE format('SET LOCAL ROLE %I', p_prev);
END $f$;
CREATE FUNCTION pg_temp.alert_of(p_code text) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(a) FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code = p_code AND a.created_at >= now()
           ORDER BY a.created_at DESC LIMIT 1);
END $f$;
-- 판매 스위치(거래 안에서만 바꾼다 — ROLLBACK 으로 원래대로)
CREATE FUNCTION pg_temp.sales() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT jsonb_build_object('on', c.payapp_accepts_new_orders) FROM public.payment_runtime_config c WHERE c.id = true);
END $f$;
CREATE FUNCTION pg_temp.sales_off() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.payment_runtime_config SET payapp_accepts_new_orders = false WHERE id = true;
END $f$;
-- 충전 쪽이 깨끗할 때만 판매 스위치·재개 결과를 단정한다(파일 시작 때 바탕 재개 점검이 0 이고 스위치가 켜져 있었는지 — setup 이 적어 둠)
CREATE FUNCTION pg_temp.sw(p_label text, p_want text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF pg_temp.ctx('charge_ok') = 'true' THEN
    RETURN pg_temp.ok(p_label, pg_temp.sales(), 'on', p_want);
  END IF;
  RETURN p_label || ' (건너뜀: 파일 시작 때 충전 쪽 재개 막힘이 있었음)';
END $f$;
CREATE FUNCTION pg_temp.resume_ok(p_label text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
  v_msg text;
  v_detail text;
BEGIN
  IF pg_temp.ctx('charge_ok') <> 'true' THEN
    RETURN p_label || ' (건너뜀: 파일 시작 때 충전 쪽 재개 막힘이 있었음)';
  END IF;
  IF (pg_temp.sales() ->> 'on') = 'true' THEN
    PERFORM pg_temp.sales_off();
  END IF;
  BEGIN
    v := public.resume_payment_sales('payapp', 'owner', 'rh32 리허설 재개');
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    PERFORM pg_temp.fail(p_label || ' — 재개 거절: ' || v_msg || ' ' || COALESCE(v_detail, ''));
  END;
  RETURN pg_temp.ok(p_label, v, 'changed', 'true');
END $f$;
-- 재개가 막히는지(DO 하위 EXCEPTION 으로 SQLSTATE·DETAIL 을 읽는다 — 13-4 g 구현 주의). 스위치가 켜져 있으면 먼저 끈다.
CREATE FUNCTION pg_temp.resume_blocked(p_label text, p_detail_key text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_msg text;
  v_detail text;
BEGIN
  IF (pg_temp.sales() ->> 'on') = 'true' THEN
    PERFORM pg_temp.sales_off();
  END IF;
  BEGIN
    PERFORM public.resume_payment_sales('payapp', 'owner', 'rh32 리허설 재개');
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
  END;
  IF v_msg IS DISTINCT FROM 'PAYMENT_SALES_RESUME_BLOCKED' THEN
    PERFORM pg_temp.fail(p_label || ' — 재개가 막히지 않음: ' || COALESCE(v_msg, '통과'));
  END IF;
  IF p_detail_key IS NOT NULL AND (v_detail::jsonb ->> p_detail_key) IS NULL THEN
    PERFORM pg_temp.fail(p_label || ' — DETAIL 에 ' || p_detail_key || ' 없음: ' || COALESCE(v_detail, 'NULL'));
  END IF;
  RETURN p_label;
END $f$;
-- 통보 기록 행 흉내(이 거래 안에서만 — 표지 event_type 'rh32')
CREATE FUNCTION pg_temp.webhook(p_mul text, p_state integer, p_status text, p_code text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  INSERT INTO public.payment_webhook_events (transmission_id, event_type, payload_hash, processing_status, last_error_code)
  VALUES ('payapp:' || pg_temp.mul(p_mul) || ':' || p_state, 'rh32', 'rh32', p_status, p_code);
END $f$;
-- 회원권 키를 뺀 탈퇴 판정(충전 키만 — 바탕과 비교)
CREATE FUNCTION pg_temp.charge_keys(p jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT (p - 'activePasses') || jsonb_build_object('inProgress', (p -> 'inProgress') - 'passRefunds' - 'passOrders')
$f$;
CREATE FUNCTION pg_temp.blocker_charge_keys(p jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT p - 'pass_paid_unfulfilled_count' - 'pass_money_review_count' - 'pass_cancel_unprocessed_active_count' - 'pass_check_failed'
$f$;

-- ===== setup: 시험 계정·가맹점·결제번호 접두·바탕 함수 사본(재정의 전 원문 — 충전 키 비교용) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  i integer;
  v_q bigint;
  v_b jsonb;
BEGIN
  PERFORM pg_temp.guard();
  -- 비관리자·탈퇴 안 함·탈퇴 기록·대기 탈퇴 요청·정지 없는 @test.com 계정(가입 순)
  SELECT COALESCE(array_agg(x.id ORDER BY x.created_at, x.id), '{}') INTO v_pool
    FROM (SELECT p.id, u.created_at
            FROM public.profiles p JOIN auth.users u ON u.id = p.id
           WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE
             AND NOT EXISTS (SELECT 1 FROM public.withdrawn_member_records w WHERE w.user_id = p.id)
             AND NOT EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p.id AND r.status = 'pending')
             AND public.member_active_suspension(p.id) IS NULL) x;
  IF cardinality(v_pool) < 5 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 5) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  FOR i IN 1 .. 5 LOOP
    PERFORM pg_temp.ctx_set('T' || i, v_pool[i]::text);
  END LOOP;
  PERFORM pg_temp.ctx_set('prof0', (SELECT jsonb_agg(jsonb_build_array(p.id, p.is_admin, p.admin_role, p.withdrawn_at) ORDER BY p.id)::text
                                       FROM public.profiles p WHERE p.id = ANY (v_pool[1:5])));
  PERFORM pg_temp.ctx_set('merchant', (SELECT c.payapp_merchant_id FROM public.payment_runtime_config c WHERE c.id = true));
  IF pg_temp.ctx('merchant') IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] payment_runtime_config.payapp_merchant_id 없음';
  END IF;
  PERFORM pg_temp.ctx_set('sw0', (SELECT jsonb_build_array(c.master_accepts_new_orders, c.payapp_accepts_new_orders)::text FROM public.payment_runtime_config c WHERE c.id = true));
  -- 시험 결제번호 접두가 운영 기록과 겹치지 않는다
  IF EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE left(t.provider_transaction_id, 7) = '3203203')
     OR EXISTS (SELECT 1 FROM public.payment_webhook_events w WHERE left(w.transmission_id, 14) = 'payapp:3203203') THEN
    RAISE EXCEPTION 'RH FAIL [setup] 시험 결제번호 접두 3203203 이 운영 기록과 겹친다';
  END IF;
  -- 외부 호출 대기열(pg_net) 행 수 — 끝에서 같아야 한다
  IF to_regclass('net.http_request_queue') IS NOT NULL THEN
    EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_q;
    PERFORM pg_temp.ctx_set('netq0', v_q::text);
  ELSE
    PERFORM pg_temp.ctx_set('netq0', '-');
  END IF;
  -- 바탕 지문 확인 후 pg_temp 사본(재정의 전 원문)
  IF pg_temp.md5_of('public.enforce_payment_reconciliation_health()') <> 'e563ade9c072b09e26844b655e918755'
     OR pg_temp.md5_of('public.payapp_sales_resume_blockers()') <> 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR pg_temp.md5_of('public.member_withdrawal_facts(uuid,boolean)') <> '5515bae5fb739403517db0a5c44bf0a7' THEN
    RAISE EXCEPTION 'RH FAIL [setup] 재정의할 함수 3개가 바탕 지문이 아님(이미 적용됐거나 바뀜)';
  END IF;
  EXECUTE replace(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure),
                  'FUNCTION public.member_withdrawal_facts(', 'FUNCTION pg_temp.base_facts(');
  EXECUTE replace(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure),
                  'FUNCTION public.payapp_sales_resume_blockers(', 'FUNCTION pg_temp.base_blockers(');
  -- 충전 쪽이 깨끗한지(바탕 재개 점검의 수 모두 0·참거짓 모두 거짓·판매 켜짐) — 아니면 판매 스위치·재개 단정을 건너뛴다(회원권 키 단정은 그대로)
  v_b := pg_temp.base_blockers();
  PERFORM pg_temp.ctx_set('charge_ok', (NOT EXISTS (SELECT 1 FROM jsonb_each(v_b) e
                                                     WHERE (jsonb_typeof(e.value) = 'number' AND (e.value #>> '{}')::numeric <> 0)
                                                        OR (jsonb_typeof(e.value) = 'boolean' AND e.value = 'true'::jsonb))
                                         AND (pg_temp.sales() ->> 'on') = 'true')::text);
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 ' || cardinality(v_pool) || '개(필요 5)·가맹점·결제번호 접두 겹침 없음·바탕 지문 3개 확인, 충전 쪽 깨끗함=' || pg_temp.ctx('charge_ok'));
END
$rh_setup$;

-- ===== 사본: M1 light =====
DO $rh_copy_m1$
BEGIN
  PERFORM pg_temp.guard();
  EXECUTE $rh_src_m1$-- 32번 묶음 M1 [기존 표 DDL 1]: 연간 회원권이 기존 표에 더하는 것(계획 docs/plan-bundle32-annual-pass.md 8판 4-1·13-1).
-- 바꾸는 것(추가만 — 옛 코드·옛 함수 영향 없음):
--   1. market_items.pass_excluded boolean NOT NULL DEFAULT false — 상품별 '회원권 제외'(D5). 상수 기본값이라 표를 다시 쓰지 않는다(PG 11+).
--   2. market_download_events.pass_grant_id uuid NULL — 회원권 다운로드가 귀속된 기간 id. FK 는 새 표가 생긴 뒤 M4(20270102103000).
--   3. market_download_events 의 CHECK 2개 교체(이름 그대로): 기록 종류에 'pass_file' 추가, 대상 CHECK 에 pass_file 분기
--      (legacy_asset·subproduct_file 분기는 pass_grant_id IS NULL 을 더함 — 기존 76행은 NULL 이라 통과). asset_kind CHECK 는 그대로이고,
--      pass_file 분기는 asset_kind = 'subproduct_file' 을 함께 요구한다(회원권 기록은 서브상품 파일만).
--   4. system_settings 의 RESTRICTIVE 정책 2개(market_pass_policy·market_pass_content 를 화면 세션이 직접 고치지 못하게 — 기존 14개와 같은 꼴).
--      키 행은 M2 가 넣는다. 정책을 먼저 두어 키가 생기는 순간부터 막힌다.
-- 잠금(계획 13-1 잠금 표): 세 표에 ACCESS EXCLUSIVE 를 거래 끝까지 쥔다 — 그동안 상품 조회·다운로드 기록·설정 읽기가 모두 기다린다.
--   그래서 이 파일은 LOCK 세 개와 DDL 만 하고, 새벽(권장 02:30~03:25 KST — 대표 답 4차)에 짧게 돈다.
--   잠금 순서는 market_download_events → market_items → system_settings 로 고정한다(4판 고침): 지금 다운로드 기록 INSERT 는
--   market_download_events 에 ROW EXCLUSIVE 를 먼저 잡고 문장 끝 FK 검사(market_download_events_item_id_fkey → market_items)에서
--   market_items ROW SHARE 가 필요하다. 반대 순서면 이 파일과 기록 INSERT 가 서로 기다릴 수 있다. 결제 함수는 이 세 표를 이 순서와 반대로 쥐지 않는다.
--   다만 system_settings 를 먼저 읽고 뒤에 market_download_events 를 건드리는 거래는 이 순서와 반대다 — 탈퇴 anonymize_member(정책 설정을 읽은 뒤
--   다운로드 기록을 지움)와 관리자 예외 환불 admin_exception_market_refund(설정을 읽은 뒤 다운로드 기록을 봄). 이 둘이 이 파일과 겹치면 교착이 날 수
--   있고, 희생되는 쪽은 이 파일 자신이나 그 거래 한 건이다(돈 문제 없음 — 다시 하면 된다). 다운로드 한 건도 같다.
-- 적용 전 확인: 탈퇴 처리·관리자 예외 환불이 진행 중이 아닐 것(관리자 화면에서 작업 중인 사람이 없을 때), 권장 창 02:30~03:25 KST.
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s 로 사고가 나도 10초 안에 풀린다(운영 PG 17.11).
-- 파일 안 순서(계획 13-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 바뀌면 안 되는 것만 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20270102100000_market_pass_existing_ddl_1_down.sql(pass_file 기록이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_market_pass_existing_ddl_1$
DECLARE
  -- 바꾸는 제약: 지금 정의(2026-12-07 운영)
  v_con text[][] := ARRAY[
    ARRAY['market_download_events_event_target_type_check',
          'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))'],
    ARRAY['market_download_events_target_check',
          'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))'],
    -- 그대로 두는 제약(바꾸지 않지만 새 기록 종류가 기대는 값)
    ARRAY['market_download_events_asset_kind_check',
          'CHECK ((asset_kind = ANY (ARRAY[''sample''::text, ''pdf''::text, ''hwp''::text, ''zip''::text, ''subproduct_file''::text])))'],
    ARRAY['market_download_events_workspace_subject_check',
          'CHECK ((workspace_subject = ANY (ARRAY[''english''::text, ''korean''::text])))']
  ];
  v_def text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c
     WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = v_con[i][1] AND c.contype = 'c';
    IF v_def IS DISTINCT FROM v_con[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_con[i][1], v_def;
    END IF;
  END LOOP;
  -- 28번 첫 다운로드 트리거는 subproduct_file + order_id 에서만 돈다(pass_file 기록에 영향 없음 — 계획 4-1)
  IF COALESCE((SELECT strpos(pg_get_triggerdef(t.oid),
                 'AFTER INSERT ON public.market_download_events FOR EACH ROW WHEN (((new.event_target_type = ''subproduct_file''::text) AND (new.order_id IS NOT NULL)))')
                 FROM pg_trigger t
                WHERE t.tgrelid = 'public.market_download_events'::regclass AND t.tgname = 'trg_market_download_events_first_download' AND NOT t.tgisinternal), 0) = 0 THEN
    RAISE EXCEPTION 'PRECHECK: trg_market_download_events_first_download changed';
  END IF;
  -- 기록 표 → 상품 FK(잠금 순서의 근거). 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조로 대조한다.
  IF NOT EXISTS (SELECT 1 FROM pg_constraint c
                  WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_item_id_fkey'
                    AND c.contype = 'f' AND c.confrelid = 'public.market_items'::regclass AND c.confdeltype = 'r') THEN
    RAISE EXCEPTION 'PRECHECK: market_download_events_item_id_fkey changed';
  END IF;
  -- 만들 열이 아직 없음
  IF EXISTS (SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public'
                AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded')
                     OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id'))) THEN
    RAISE EXCEPTION 'PRECHECK: pass columns already exist';
  END IF;
  -- 만들 정책 2개가 아직 없음
  IF EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting policies already exist';
  END IF;
  -- 본뜨는 기존 정책 꼴(RESTRICTIVE·UPDATE·public·USING = WITH CHECK)이 그대로 14개(2026-12-07 운영)
  IF (SELECT count(*) FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname LIKE 'system\_settings\_%\_no\_client\_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[] AND p.qual = p.with_check) <> 14 THEN
    RAISE EXCEPTION 'PRECHECK: existing system_settings no_client_write policies changed';
  END IF;
  -- 다음 파일(M2) 전: 설정 키·새 표 없음, 이 묶음 이력 행 없음
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting keys already exist';
  END IF;
  IF to_regclass('public.market_pass_products') IS NOT NULL OR to_regclass('public.market_pass_grants') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: market pass tables already exist (M2 applied?)';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m
              WHERE m.version IN ('20270102100000', '20270102101000', '20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 migration versions already recorded';
  END IF;
END;
$precheck_market_pass_existing_ddl_1$;

-- 1. 잠금(market_download_events → market_items → system_settings, 계획 13-1 교착 분석) -------------------------------------
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;
-- [rh32 light 사본: system_settings 잠금 뺌]

-- 2. 잠근 뒤 다시 확인(사전 확인과 LOCK 사이에 바뀌었을 수 있는 값만) ---------------------------------------------------
DO $recheck_market_pass_existing_ddl_1$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))' THEN
    RAISE EXCEPTION 'RECHECK: market_download_events checks changed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'RECHECK: market pass setting keys already exist';
  END IF;
END;
$recheck_market_pass_existing_ddl_1$;

-- 3. DDL ---------------------------------------------------------------------------------------------------------
-- 3-1. 상품별 '회원권 제외'(D5) — 지금 자료는 모두 포함(false)
ALTER TABLE public.market_items ADD COLUMN pass_excluded boolean NOT NULL DEFAULT false;

-- 3-2. 다운로드 기록에 회원권 기간 id + 새 기록 종류(이미 ACCESS EXCLUSIVE 를 쥐었으므로 NOT VALID 로 나누지 않고 바로 — 76행 검사는 밀리초)
ALTER TABLE public.market_download_events ADD COLUMN pass_grant_id uuid NULL;
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_event_target_type_check,
  ADD CONSTRAINT market_download_events_event_target_type_check
    CHECK (event_target_type = ANY (ARRAY['legacy_asset', 'subproduct_file', 'pass_file']));
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_target_check,
  ADD CONSTRAINT market_download_events_target_check CHECK (
    (event_target_type = 'legacy_asset' AND file_id IS NOT NULL AND subproduct_file_id IS NULL AND pass_grant_id IS NULL)
 OR (event_target_type = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND order_id IS NOT NULL AND entitlement_id IS NOT NULL AND pass_grant_id IS NULL)
 OR (event_target_type = 'pass_file' AND asset_kind = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND pass_grant_id IS NOT NULL
     AND order_id IS NULL AND entitlement_id IS NULL AND purchase_id IS NULL AND file_id IS NULL));

-- [rh32 light 사본: 정책 2개 만들기 뺌]

-- 4. 짧은 VERIFY(이 파일이 바꾼 열·제약·정책만) ---------------------------------------------------------------------
DO $verify_market_pass_existing_ddl_1$
DECLARE
  v_key text;
BEGIN
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE (c.table_schema, c.table_name, c.column_name, c.data_type, c.is_nullable, COALESCE(c.column_default, '-')) IN
             (('public', 'market_items', 'pass_excluded', 'boolean', 'NO', 'false'),
              ('public', 'market_download_events', 'pass_grant_id', 'uuid', 'YES', '-'))) <> 2 THEN
    RAISE EXCEPTION 'VERIFY: pass columns';
  END IF;
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events_event_target_type_check';
  END IF;
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events_target_check';
  END IF;
-- [rh32 light 사본: 정책 VERIFY 뺌]
END;
$verify_market_pass_existing_ddl_1$;
$rh_src_m1$;
  INSERT INTO _rh_log (test, msg) VALUES ('copy', 'M1 light 적용(사본의 사전 확인·VERIFY 통과)');
END
$rh_copy_m1$;

-- ===== 사본: M2 light =====
DO $rh_copy_m2$
BEGIN
  PERFORM pg_temp.guard();
  EXECUTE $rh_src_m2$-- 32번 묶음 M2: 과목별 연간 회원권 핵심 — 새 표 6개·인덱스·RLS·권한·트리거, 상품 행 2개·설정 2키, 도우미·회원권 함수(5-1~5-8 + 대사 배치),
--   관리자 권한 이름 2개·회원 알림 종류 3개(계획 docs/plan-bundle32-annual-pass.md 8판 4-2·4-4~4-6·5-0~5-8·6-8·13-1~13-2).
-- 기존 표는 강하게 잠그지 않는다(계획 13-1 잠금 표): system_settings 에 키 2개 INSERT(ROW EXCLUSIVE)뿐이다. 새 표의 profiles FK 5개와
--   market_download_events.pass_grant_id FK 는 새벽 파일 M4(20270102103000)에서 붙인다(여기서 만들면 참조되는 표에 SHARE ROW EXCLUSIVE 가 걸린다).
-- 재정의하는 기존 함수(서명·성질·실행 권한은 그대로 — VERIFY 가 대조):
--   replace_admin_permission_grants(uuid,uuid,jsonb) — 바탕 1d0618b71a092534084c2498e94fe718(30번 정의) 그대로, 이름 목록에 passes.view·passes.manage 만 더함.
--   member_notification_texts_problem(jsonb)       — 바탕 c310527f7d137dbb2117ac49f897d547 그대로, 종류 3개(marketPassExpiring·marketPassRefundCompleted·
--                                                     marketPassRefundRejected)를 v_kinds·v_optional 에 더하고 marketPassRefundRejected 를 v_locked({사유} 필수·끌 수 없음)에 더함.
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다(지문을 이 글로 다시 잴 수 있게). 본문에 [32번] 같은 표시 주석은 넣지 않는다.
-- 잠금 순서(계획 5-0 — 모든 회원권 함수 공통): ① 환불 작업 행 → ② 회원권 주문 행 → ②' profiles(부여 함수만, FOR NO KEY UPDATE)
--   → ③ 회원·과목 advisory(hashtextextended('market_pass:'||user||':'||subject,0)) → ④ 그 회원·과목 기간 행(starts_at 순 FOR UPDATE).
--   다운로드만 ⓐ hashtextextended('market_pass_dl:'||user,0) → ④ 기간 행 1개 FOR SHARE → 기록 INSERT.
-- 돈·권한이 바뀌는 일의 '다시 판정'은 잠금 문장과 다른 문장에서 센다(READ COMMITTED — 계획 3-6). 판정 함수는 VOLATILE.
-- 서비스 키 RPC 는 safeupdate 가 걸리므로(authenticator rolconfig) 모든 UPDATE·DELETE 에 WHERE 가 있다.
-- M3 참고: 경보 PASS_REFERENCE_MISMATCH_CANCEL(B1 — 다른 주문에 잘못 붙은 결제의 취소, 키 = var1 주문 B 의 payment_order_id)은
--   6-7 ⓒ 판매 중지 목록에 넣지 않는다(B 는 이미 manual_review 코드로 ⓒ 에 걸리거나 결제 증거 없이 끝난 주문 — 돈은 페이앱이 돌려줌).
--   해소는 B 닫기(resolve)·B 가 결제 증거 없이 expired/failed 가 될 때·A 수동 완료 때 이 파일 함수가 한다.
-- 되돌리기: supabase/rollback/20270102101000_market_pass_core_down.sql(주문·기간·pass_file 기록·동의 기록이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_market_pass_core$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-06·07 운영)}
  v_fn text[][] := ARRAY[
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '1d0618b71a092534084c2498e94fe718'],
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547']
  ];
  -- 그대로여야 하는 함수(계획 13-2 중 M2 함수가 부르거나 같은 갈래로 맞춘 것 — 2026-12-07 운영 pg_get_functiondef md5)
  v_same text[][] := ARRAY[
    ARRAY['public.apply_payapp_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '1859412411fc132dacfae4ca7a89eba4'],
    ARRAY['public.process_payapp_cancellation(uuid)', 'e0f752c7759626790a2afb86eab6aee6'],
    ARRAY['public.payapp_fulfill_order_internal(uuid,timestamp with time zone)', '657bbb07ae4b250a2697f21e2aa805e9'],
    ARRAY['public.resolve_payment_order_review(uuid,text,uuid,text,text,timestamp with time zone,text)', 'cbe116d85e140991d5993b5563296b37'],
    ARRAY['public.close_withdrawn_member_held_order(uuid,uuid,text,text,text)', '3dfe530182f3fb1a464cc14cd02c7655'],
    ARRAY['public.begin_payapp_request(uuid)', '679b4474c0dc42de11e5e9a14a7d1d4d'],
    ARRAY['public.claim_point_charge_refund(uuid,uuid,text)', 'd2ff0d91837f27466e471437ab2cdb26'],
    ARRAY['public.requeue_stuck_point_charge_refund(uuid)', 'd2129147f1ed7c465ede85815edb653c'],
    ARRAY['public.record_payment_alert(text,text,text,jsonb)', '80ee3155bf958c47a908fba4b28935e1'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.member_active_suspension(uuid)', '6bde586e0c73985d825ac5aa1b7b27e6'],
    ARRAY['public.member_facing_text_pii_hits(text)', 'e3e505c20aeb37b9ce94af3dab073d90'],
    ARRAY['public.admin_event_on_payment_alert()', '3bd4d1cea79baff5f3df0b74939b6142'],
    ARRAY['public.anonymize_member(uuid,uuid,text,uuid,integer,text,boolean,text,text,boolean,boolean)', '1346d870d3623abae580a011b0484339'],
    ARRAY['public.duplicate_market_item(uuid,text,uuid,text,jsonb)', '95b4d4dd35f6754a37656e7f6ce959b0'],
    ARRAY['public.has_admin_permission(text)', 'ad85a98cc8c9b4ba962ccecb6197fb45'],
    ARRAY['public.coupon_actor_allowed(uuid,text)', '8574c9b590e6ea37fcaf41f5876091cd'],
    -- 다운로드 기록을 종류 구분 없이 세는 함수(계획 2-3 9 — M2 다운로드 함수가 남기는 pass_file 기록도 셈, 바꾸지 않음)
    ARRAY['public.get_market_home_popular_items(text,timestamp with time zone,integer)', 'fd886cd9269061521b2b525689988d44'],
    ARRAY['public.report_market_item_ranking(timestamp with time zone,timestamp with time zone,text,text,integer)', '0329e9c05b5f6e44efb67c3e576492ad']
  ];
  -- 그대로여야 하는 제약 정의(M1 적용 뒤)
  v_con text[][] := ARRAY[
    ARRAY['public.market_download_events', 'market_download_events_event_target_type_check',
          'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))'],
    ARRAY['public.market_download_events', 'market_download_events_target_check',
          'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))'],
    ARRAY['public.market_download_events', 'market_download_events_asset_kind_check',
          'CHECK ((asset_kind = ANY (ARRAY[''sample''::text, ''pdf''::text, ''hwp''::text, ''zip''::text, ''subproduct_file''::text])))'],
    ARRAY['public.market_download_events', 'market_download_events_workspace_subject_check',
          'CHECK ((workspace_subject = ANY (ARRAY[''english''::text, ''korean''::text])))'],
    ARRAY['public.admin_events', 'admin_events_severity_check',
          'CHECK ((severity = ANY (ARRAY[''info''::text, ''warning''::text, ''critical''::text])))'],
    ARRAY['public.admin_events', 'admin_events_delivery_check',
          'CHECK ((delivery = ANY (ARRAY[''full''::text, ''screen''::text])))'],
    ARRAY['public.admin_events', 'admin_events_dedupe_key_key', 'UNIQUE (dedupe_key)'],
    ARRAY['public.withdrawn_member_record_events', 'withdrawn_member_record_events_kind_check',
          'CHECK ((kind = ANY (ARRAY[''late_payment''::text, ''held_order_closed''::text, ''manual_refund''::text, ''market_cash_refund''::text, ''note''::text])))'],
    ARRAY['public.payment_reconciliation_alerts', 'payment_reconciliation_alerts_severity_check',
          'CHECK ((severity = ANY (ARRAY[''warning''::text, ''critical''::text])))'],
    -- 통보 표 CHECK(계획 6-4 — 처리 상태·재시도 수뿐이라 회원권 통보도 그대로 담음, 2026-12-09 운영)
    ARRAY['public.payment_webhook_events', 'payment_webhook_events_processing_status_check',
          'CHECK ((processing_status = ANY (ARRAY[''pending''::text, ''completed''::text, ''ignored''::text, ''failed''::text])))'],
    ARRAY['public.payment_webhook_events', 'payment_webhook_events_provider_retry_count_check',
          'CHECK ((provider_retry_count >= 0))']
  ];
  -- 그대로여야 하는 인덱스 정의(ON CONFLICT 추론 대상·경보 중복 키)
  v_idx text[][] := ARRAY[
    ARRAY['public.withdrawn_member_record_events_ref_key',
          'CREATE UNIQUE INDEX withdrawn_member_record_events_ref_key ON public.withdrawn_member_record_events USING btree (user_id, kind, ref_id) WHERE ((ref_id IS NOT NULL) AND (kind <> ''market_cash_refund''::text))'],
    ARRAY['public.payment_reconciliation_alerts_active_key',
          'CREATE UNIQUE INDEX payment_reconciliation_alerts_active_key ON public.payment_reconciliation_alerts USING btree (code, COALESCE((details ->> ''payment_order_id''::text), (details ->> ''mul_no''::text), (details ->> ''dedupe_key''::text), ''''::text)) WHERE (resolved_at IS NULL)']
  ];
  -- 새 함수 이름(같은 이름의 다른 서명까지 없어야 한다)
  v_new_fn text[] := ARRAY[
    'market_pass_actor_allowed', 'market_pass_policy_valid', 'market_pass_policy_value', 'market_pass_content_valid',
    'market_pass_refund_deadline', 'market_pass_record_alert', 'market_pass_resolve_order_alerts', 'market_pass_rechain',
    'guard_market_pass_product_mutation', 'guard_market_pass_order_mutation', 'guard_market_pass_grant_mutation',
    'guard_market_pass_refund_request_mutation', 'guard_market_pass_append_only',
    'admin_event_on_market_pass_refund_requested', 'admin_event_on_market_pass_refund_withdrawn',
    'build_market_pass_checkout_notice', 'record_market_pass_checkout_ack', 'prepare_market_pass_order',
    'begin_market_pass_payapp_request', 'store_market_pass_payapp_request', 'fail_market_pass_payapp_request',
    'apply_market_pass_feedback', 'market_pass_fulfill_order_internal', 'retry_market_pass_fulfillment',
    'mark_market_pass_order_terminal', 'resolve_market_pass_order_review', 'close_withdrawn_member_market_pass_order',
    'process_market_pass_cancellation', 'reserve_market_pass_download', 'get_market_pass_catalog', 'get_market_pass_status',
    'get_market_pass_refund_eligibility', 'request_market_pass_refund', 'admin_refund_market_pass',
    'withdraw_market_pass_refund_request', 'reject_market_pass_refund_request', 'retry_market_pass_refund',
    'record_market_pass_refund_provider_cancel', 'finalize_market_pass_refund', 'fail_market_pass_refund',
    'requeue_stuck_market_pass_refund', 'complete_manual_market_pass_refund', 'admin_revoke_market_pass',
    'release_market_pass_hold', 'confirm_market_pass_cancel_request', 'claim_market_pass_reminders',
    'mark_market_pass_reminder', 'save_market_pass_product', 'save_market_pass_policy', 'save_market_pass_content',
    'claim_market_pass_reconciliation_batch',
    -- M3 가 만들 이름도 아직 없어야 한다(번호 순서 확인)
    'market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin'
  ];
  v_new_table text[] := ARRAY['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants',
    'market_pass_refund_requests', 'market_pass_reminders'];
  v_md5 text;
  v_def text;
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_fn[i][1];
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % has overloads', v_fn[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_fn[i][1])));
    IF v_md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_fn[i][1], v_md5;
    END IF;
  END LOOP;
  -- 재정의 두 함수의 성질(계획 13-2 7판 — CREATE OR REPLACE 에서 IMMUTABLE·권한을 빠뜨리지 않게 바탕 값을 먼저 확인)
  IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
       WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) IS DISTINCT FROM 'i:false:{postgres=X/postgres}'
     OR (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
          WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'v:true:{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'PRECHECK: redefined function properties changed';
  END IF;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_con, 1) LOOP
    SELECT pg_get_constraintdef(c.oid) INTO v_def
      FROM pg_constraint c WHERE c.conrelid = v_con[i][1]::regclass AND c.conname = v_con[i][2];
    IF v_def IS DISTINCT FROM v_con[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: constraint % changed (%) — M1 (20270102100000) applied?', v_con[i][2], v_def;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_idx, 1) LOOP
    IF to_regclass(v_idx[i][1]) IS NULL OR pg_get_indexdef(to_regclass(v_idx[i][1])) IS DISTINCT FROM v_idx[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: index % changed', v_idx[i][1];
    END IF;
  END LOOP;
-- [rh32 light 사본: M1 적용 확인(정책 포함) 뺌]
  -- 없어야 하는 것: 새 표·새 함수(이름별)·설정 키·권한 행·pass_file 기록·이 묶음 이력 행
  FOREACH v_name IN ARRAY v_new_table LOOP
    IF to_regclass('public.' || v_name) IS NOT NULL THEN
      RAISE EXCEPTION 'PRECHECK: table % already exists', v_name;
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY v_new_fn LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass setting keys already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.admin_permission_grants g WHERE g.permission LIKE 'passes.%') THEN
    RAISE EXCEPTION 'PRECHECK: passes.* permission rows already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PRECHECK: pass_file download events already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102101000', '20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 migration versions already recorded';
  END IF;
  -- 쓰는 기존 객체의 모양: 회원 알림 문구 값에 회원권 종류 없음(시행 스크립트 전), admin_events 열·변경 금지 트리거, 경보 트리거,
  --   profiles·탈퇴 요청·정지 열, 결제 런타임·결제수단·통보 표 열, 마켓 파일 표 열
  IF EXISTS (SELECT 1 FROM public.system_settings s, jsonb_object_keys(COALESCE(s.value -> 'kinds', '{}'::jsonb)) k
              WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN
    RAISE EXCEPTION 'PRECHECK: market pass notification kinds already in member_notification_texts';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND c.table_name = 'admin_events'
         AND c.column_name IN ('kind', 'severity', 'title', 'body', 'link', 'ref_table', 'ref_id', 'required_permission', 'delivery', 'dedupe_key')) <> 10
     OR NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.admin_events'::regclass AND t.tgname = 'prevent_admin_event_mutation' AND NOT t.tgisinternal)
     OR NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.payment_reconciliation_alerts'::regclass AND t.tgname = 'trg_admin_event_payment_alert' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'PRECHECK: admin_events shape or triggers changed';
  END IF;
  -- 통보 표 CHECK 는 위 v_con 의 두 개뿐(계획 6-4)
  IF (SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.payment_webhook_events'::regclass AND c.contype = 'c') <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: payment_webhook_events CHECK constraints changed';
  END IF;
  -- 철회 알림 트리거(admin_event_on_market_pass_refund_withdrawn)가 따르는 충전 환불 알림 트리거 정의(계획 13-2 8판, 2026-12-09 운영)
  --   함수 이름은 search_path 에 따라 스키마가 붙기도 해서 'public.' 을 떼고 대조한다(아래 VERIFY 트리거 대조와 같은 방식).
  IF (SELECT replace(pg_get_triggerdef(t.oid), 'EXECUTE FUNCTION public.', 'EXECUTE FUNCTION ') FROM pg_trigger t
       WHERE t.tgrelid = 'public.refund_requests'::regclass AND t.tgname = 'trg_admin_event_payment_refund_needs_action' AND NOT t.tgisinternal)
     IS DISTINCT FROM 'CREATE TRIGGER trg_admin_event_payment_refund_needs_action AFTER UPDATE ON public.refund_requests FOR EACH ROW WHEN ((((old.status IS DISTINCT FROM new.status) OR (old.origin IS DISTINCT FROM new.origin)) AND (new.status = ANY (ARRAY[''retryable_failed''::text, ''manual_review''::text])))) EXECUTE FUNCTION admin_event_on_payment_refund_needs_action()' THEN
    RAISE EXCEPTION 'PRECHECK: trg_admin_event_payment_refund_needs_action changed';
  END IF;
  -- 서비스 키 RPC 역할의 설정(계획 13-2 8판 — safeupdate 가 걸려 WHERE 없는 UPDATE·DELETE 는 운영 RPC 에서만 실패, 계약 시험 ㉙ 의 전제)
  IF (SELECT r.rolconfig::text FROM pg_roles r WHERE r.rolname = 'authenticator')
     IS DISTINCT FROM '{"session_preload_libraries=supautils, safeupdate",statement_timeout=8s,lock_timeout=8s}' THEN
    RAISE EXCEPTION 'PRECHECK: authenticator rolconfig changed';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND (c.table_name, c.column_name) IN (
         ('profiles', 'is_admin'), ('profiles', 'admin_role'), ('profiles', 'withdrawn_at'), ('profiles', 'email'),
         ('member_withdrawal_requests', 'user_id'), ('member_withdrawal_requests', 'status'),
         ('payment_runtime_config', 'master_accepts_new_orders'), ('payment_runtime_config', 'payapp_accepts_new_orders'), ('payment_runtime_config', 'payapp_merchant_id'),
         ('payment_methods', 'code'), ('payment_methods', 'provider'), ('payment_methods', 'is_enabled'), ('payment_methods', 'provider_pay_types'),
         ('payment_provider_transactions', 'provider_transaction_id'), ('payment_webhook_events', 'transmission_id'), ('payment_webhook_events', 'last_error_code'),
         ('payment_webhook_events', 'processing_status'),
         ('market_subproduct_files', 'subproduct_id'), ('market_subproduct_files', 'file_type_id'), ('market_subproduct_files', 'storage_bucket'), ('market_subproduct_files', 'storage_path'),
         ('market_item_subproducts', 'is_active'), ('market_item_subproducts', 'deleted_at'), ('market_file_types', 'is_active'), ('market_file_types', 'deleted_at'),
         ('withdrawn_member_record_events', 'actor_id'))) <> 26 THEN
    RAISE EXCEPTION 'PRECHECK: referenced columns changed';
  END IF;
  -- 지금 회원 알림 문구 값이 바탕 검사를 통과하는지 적어 둔다(VERIFY 가 새 검사로도 통과하는지 본다)
  PERFORM set_config('market_pass.m2_notification_texts_ok',
    CASE WHEN public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NULL
         THEN 'on' ELSE 'off' END, true);
  -- 새 함수가 쓰는 PostgreSQL 내장 함수(sha256 — pgcrypto 를 쓰지 않는다)
  IF to_regprocedure('pg_catalog.sha256(bytea)') IS NULL OR to_regprocedure('pg_catalog.hashtextextended(text,bigint)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: sha256/hashtextextended missing';
  END IF;
END;
$precheck_market_pass_core$;

-- 1. 새 표(만드는 순서: 상품 → 동의 → 주문 → 기간 → 환불 작업 → 알림 — 계획 4-2) ------------------------------------------------
-- ① 과목별 회원권 상품(과목 열에 english/korean CHECK 를 걸지 않는다 — 형식 CHECK 만, 계획 3-1).
CREATE TABLE public.market_pass_products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_subject text NOT NULL UNIQUE CHECK (workspace_subject ~ '^[a-z][a-z0-9_]{1,31}$'),
  subject_label text NOT NULL CHECK (char_length(btrim(subject_label)) BETWEEN 1 AND 20),
  display_name text NOT NULL CHECK (char_length(btrim(display_name)) BETWEEN 1 AND 60),
  price integer NOT NULL CHECK (price BETWEEN 1000 AND 10000000),
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  sales_enabled boolean NOT NULL DEFAULT false,
  sort_order integer NOT NULL DEFAULT 0,
  revision integer NOT NULL DEFAULT 1 CHECK (revision >= 1),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid NULL
);

-- ⑤ 결제 전 고지 동의(추가 전용). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_checkout_acks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  checkout_attempt_id uuid NOT NULL,
  price integer NOT NULL CHECK (price BETWEEN 1000 AND 10000000),
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  refund_days integer NOT NULL CHECK (refund_days BETWEEN 0 AND 3650),
  daily_limit integer NOT NULL CHECK (daily_limit BETWEEN 1 AND 1000),
  notice_text text NOT NULL CHECK (char_length(notice_text) BETWEEN 1 AND 20000),
  notice_sha256 text NOT NULL CHECK (notice_sha256 ~ '^[0-9a-f]{64}$'),
  terms_sha256 text NOT NULL CHECK (terms_sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, checkout_attempt_id)
);

-- ② 회원권 결제 주문(페이앱 거래 칸 포함 — 주문 1건 = 페이앱 요청 1건). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id text NOT NULL UNIQUE CHECK (order_id ~ '^PAYAPP_PASS_[0-9A-Z_]{1,70}$'),
  user_id uuid NOT NULL,
  checkout_attempt_id uuid NOT NULL,
  request_fingerprint text NOT NULL CHECK (char_length(request_fingerprint) BETWEEN 1 AND 200),
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  workspace_subject text NOT NULL,
  product_name_snapshot text NOT NULL,
  expected_amount integer NOT NULL CHECK (expected_amount BETWEEN 1000 AND 10000000),
  vat_amount integer NOT NULL,
  duration_days_snapshot integer NOT NULL CHECK (duration_days_snapshot BETWEEN 1 AND 3650),
  refund_days_snapshot integer NOT NULL CHECK (refund_days_snapshot BETWEEN 0 AND 3650),
  checkout_ack_id uuid NOT NULL REFERENCES public.market_pass_checkout_acks(id),
  provider text NOT NULL DEFAULT 'payapp' CHECK (provider = 'payapp'),
  provider_environment text NOT NULL DEFAULT 'live' CHECK (provider_environment = 'live'),
  payment_method_code text NOT NULL,
  provider_merchant_id text NOT NULL,
  status text NOT NULL DEFAULT 'preparing' CHECK (status IN
    ('preparing', 'ready_unknown', 'ready', 'fulfillment_pending', 'completed', 'refunded', 'failed', 'expired', 'manual_review')),
  expires_at timestamptz NOT NULL,
  mul_no text NULL UNIQUE CHECK (mul_no ~ '^[0-9]+$'),
  pay_url text NULL,
  request_claimed_at timestamptz NULL,
  paid_feedback_at timestamptz NULL,
  paid_amount integer NULL,
  observed_paid_amount integer NULL,
  pay_type integer NULL,
  approved_at timestamptz NULL,
  cancel_feedback_at timestamptz NULL,
  cancel_amount integer NULL,
  partial_cancel_feedback_at timestamptz NULL,
  partial_cancel_amount integer NULL,
  cancel_processed_at timestamptz NULL,
  partial_cancel_processed_at timestamptz NULL,
  cancel_marker_dismissed_at timestamptz NULL,
  cancel_marker_dismissed_by uuid NULL,
  provider_status text NULL,
  admin_paid_confirmed_at timestamptz NULL,
  admin_paid_confirmed_by uuid NULL,
  closed_without_grant_at timestamptz NULL,
  closed_without_grant_method text NULL CHECK (closed_without_grant_method IS NULL OR closed_without_grant_method IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')),
  closed_without_grant_by uuid NULL,
  cancel_request_confirmed_at timestamptz NULL,
  cancel_request_confirmed_by uuid NULL,
  grant_id uuid NULL UNIQUE,
  fulfillment_attempts integer NOT NULL DEFAULT 0 CHECK (fulfillment_attempts >= 0),
  failure_code text NULL,
  manual_review_reason text NULL,
  -- 다른 회원권 주문(B)의 결제번호가 이 주문(A)에 잘못 붙은 채 그 결제의 취소 통보(var1=B)가 와서 표식을 이 주문에 남겼을 때 B 의 uuid(B1 — 한 번만 씀).
  --   이 값이 있으면 격리 해제를 막고(돈은 B 회원 카드로 돌아감) B 는 '취소됨'+콘솔 취소로만 닫는다.
  reference_mismatch_order_id uuid NULL REFERENCES public.market_pass_orders(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  last_reconciled_at timestamptz NULL,
  reconcile_lease_until timestamptz NULL,
  UNIQUE (user_id, checkout_attempt_id),
  CHECK (vat_amount = round(expected_amount::numeric / 11)::integer),
  CHECK (status <> 'completed' OR grant_id IS NOT NULL),
  CHECK ((admin_paid_confirmed_at IS NULL) = (admin_paid_confirmed_by IS NULL)),
  CHECK (cancel_marker_dismissed_at IS NULL OR (cancel_feedback_at IS NOT NULL AND cancel_marker_dismissed_by IS NOT NULL)),
  CHECK (closed_without_grant_at IS NULL OR (grant_id IS NULL AND closed_without_grant_method IS NOT NULL AND status = 'failed')),
  CHECK ((closed_without_grant_at IS NULL) = (closed_without_grant_method IS NULL)),
  CHECK ((cancel_request_confirmed_at IS NULL) = (cancel_request_confirmed_by IS NULL)),
  CHECK (partial_cancel_amount IS NULL OR partial_cancel_amount BETWEEN 1 AND expected_amount - 1)
);
CREATE INDEX market_pass_orders_user_created_idx ON public.market_pass_orders (user_id, created_at DESC);
CREATE INDEX market_pass_orders_open_idx ON public.market_pass_orders (status, updated_at)
  WHERE status IN ('preparing', 'ready_unknown', 'ready', 'fulfillment_pending', 'manual_review');
-- 미부여 결제(점검 ⓐ — 통보 결제완료 또는 관리자 결제 확인): 식과 조건이 M3 스냅숏 ⓐ 조회와 같다
CREATE INDEX market_pass_orders_paid_unfulfilled_idx ON public.market_pass_orders ((COALESCE(paid_feedback_at, admin_paid_confirmed_at)))
  WHERE grant_id IS NULL AND closed_without_grant_at IS NULL AND (paid_feedback_at IS NOT NULL OR admin_paid_confirmed_at IS NOT NULL);
CREATE INDEX market_pass_orders_cancel_unprocessed_idx ON public.market_pass_orders (cancel_feedback_at)
  WHERE cancel_feedback_at IS NOT NULL AND cancel_processed_at IS NULL;
CREATE INDEX market_pass_orders_partial_unprocessed_idx ON public.market_pass_orders (partial_cancel_feedback_at)
  WHERE partial_cancel_feedback_at IS NOT NULL AND partial_cancel_processed_at IS NULL;
CREATE INDEX market_pass_orders_reference_mismatch_idx ON public.market_pass_orders (reference_mismatch_order_id)
  WHERE reference_mismatch_order_id IS NOT NULL;
CREATE INDEX market_pass_orders_cancel_request_unconfirmed_idx ON public.market_pass_orders (closed_without_grant_at)
  WHERE closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
    AND cancel_feedback_at IS NULL AND cancel_request_confirmed_at IS NULL;

-- ③ 회원권 기간(결제 1건 = 1행). user_id FK(→ profiles ON DELETE CASCADE)는 M4.
CREATE TABLE public.market_pass_grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  workspace_subject text NOT NULL,
  product_id uuid NOT NULL REFERENCES public.market_pass_products(id),
  order_id uuid NOT NULL UNIQUE REFERENCES public.market_pass_orders(id) ON DELETE RESTRICT,
  duration_days integer NOT NULL CHECK (duration_days BETWEEN 1 AND 3650),
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'refund_pending', 'held', 'refunded', 'revoked')),
  status_reason text NULL,
  status_changed_at timestamptz NULL,
  status_changed_by uuid NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);
CREATE INDEX market_pass_grants_user_subject_idx ON public.market_pass_grants (user_id, workspace_subject, starts_at);
ALTER TABLE public.market_pass_orders ADD CONSTRAINT market_pass_orders_grant_id_fkey
  FOREIGN KEY (grant_id) REFERENCES public.market_pass_grants(id) ON DELETE RESTRICT;

-- ④ 회원권 환불 작업(회원 [환불 요청]·외부 취소·부분취소). user_id FK(→ profiles ON DELETE RESTRICT)는 M4.
CREATE TABLE public.market_pass_refund_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  grant_id uuid NOT NULL REFERENCES public.market_pass_grants(id),
  order_id uuid NOT NULL REFERENCES public.market_pass_orders(id),
  request_key uuid NOT NULL,
  origin text NOT NULL CHECK (origin IN ('member_request', 'external_cancel', 'partial_cancel')),
  requested_at timestamptz NOT NULL,
  deadline_at timestamptz NULL,
  processed_by uuid NULL,
  processed_at timestamptz NULL,
  owner_note text NULL CHECK (owner_note IS NULL OR char_length(owner_note) <= 500),
  withdrawn_at timestamptz NULL,
  rejected_at timestamptz NULL,
  reject_member_reason text NULL CHECK (reject_member_reason IS NULL OR char_length(btrim(reject_member_reason)) BETWEEN 1 AND 300),
  reject_eligible boolean NULL,
  status text NOT NULL CHECK (status IN
    ('requested', 'processing', 'retryable_failed', 'manual_required', 'completed', 'dismissed', 'rejected', 'withdrawn')),
  refund_amount integer NOT NULL CHECK (refund_amount BETWEEN 1000 AND 10000000),
  provider_partial_cancel_amount integer NULL,
  console_result text NULL CHECK (console_result IS NULL OR console_result IN ('cancelled', 'not_cancelled')),
  console_checked_at timestamptz NULL,
  console_checked_by uuid NULL,
  provider_cancel_key text NULL UNIQUE,
  provider_cancelled_at timestamptz NULL,
  provider_cancel_succeeded_at timestamptz NULL,
  failure_code text NULL,
  retryable boolean NULL,
  last_attempt_at timestamptz NULL,
  external_method text NULL CHECK (external_method IS NULL OR external_method IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')),
  resolved_by uuid NULL,
  resolved_note text NULL CHECK (resolved_note IS NULL OR char_length(resolved_note) <= 1000),
  completed_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, request_key),
  CHECK (status NOT IN ('requested', 'rejected', 'withdrawn') OR origin = 'member_request'),
  CHECK (processed_by IS NULL OR origin = 'member_request'),
  CHECK ((processed_by IS NULL) = (processed_at IS NULL)),
  CHECK (origin <> 'member_request' OR deadline_at IS NOT NULL),
  CHECK ((status = 'withdrawn') = (withdrawn_at IS NOT NULL)),
  CHECK ((status = 'rejected') = (rejected_at IS NOT NULL)),
  CHECK (status <> 'rejected' OR (reject_member_reason IS NOT NULL AND reject_eligible IS NOT NULL AND resolved_by IS NOT NULL)),
  CHECK ((status = 'completed') = (completed_at IS NOT NULL)),
  CHECK (status <> 'completed' OR provider_cancel_succeeded_at IS NOT NULL OR external_method IS NOT NULL OR provider_cancel_key IS NOT NULL)
);
CREATE UNIQUE INDEX market_pass_refund_requests_one_open ON public.market_pass_refund_requests (grant_id)
  WHERE status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
CREATE INDEX market_pass_refund_requests_order_idx ON public.market_pass_refund_requests (order_id, created_at);
CREATE INDEX market_pass_refund_requests_unconfirmed_cancel_idx ON public.market_pass_refund_requests (completed_at)
  WHERE status = 'completed' AND external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
    AND provider_cancel_succeeded_at IS NULL;

-- ⑥ 만료 알림 중복 방지. user_id FK(→ profiles ON DELETE CASCADE)는 M4.
CREATE TABLE public.market_pass_reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  workspace_subject text NOT NULL,
  expires_at timestamptz NOT NULL,
  days_before integer NOT NULL CHECK (days_before BETWEEN 1 AND 365),
  site_claimed_at timestamptz NULL,
  site_sent_at timestamptz NULL,
  site_skipped boolean NOT NULL DEFAULT false,
  email_claimed_at timestamptz NULL,
  email_sent_at timestamptz NULL,
  email_attempts integer NOT NULL DEFAULT 0 CHECK (email_attempts >= 0),
  email_last_error text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, workspace_subject, expires_at, days_before)
);
CREATE INDEX market_pass_reminders_site_pending_idx ON public.market_pass_reminders (site_claimed_at)
  WHERE site_sent_at IS NULL AND NOT site_skipped;

-- 2. RLS·권한(정책 없음 — 회원·관리자 화면은 새 표를 직접 읽지 않는다. 쓰기는 SECURITY DEFINER 함수만, 계획 4-2 권한 문장) ---------------
ALTER TABLE public.market_pass_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_checkout_acks ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.market_pass_reminders ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders
  FROM PUBLIC, anon, authenticated, service_role;
-- 서비스 키는 읽기만(관리자 계정 삭제 사전 검사 blockingSources 가 orders·checkout_acks·refund_requests 를 센다 — 계획 4-2 7판)
GRANT SELECT ON TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders
  TO service_role;

-- 3. 설정 2키(비밀값 없음 — 로그인 회원 누구나 읽는다. 쓰기는 M1 정책이 막고 함수만 고친다, 계획 4-5) -------------------------------
INSERT INTO public.system_settings (key, value, description) VALUES (
  'market_pass_policy',
  '{"version": 1, "dailyDownloadLimit": 30, "refundDays": 7, "reminderDaysBefore": [30, 7], "maxPriceWon": 300000, "allowedPaymentMethods": ["card"], "openToMembers": false, "emailEnabled": false}'::jsonb,
  '연간 회원권 정책(하루 상한·환불 일수·알림 일수·가격 상한·결제수단·공개·이메일). 바꾸는 길은 관리자 회원권 설정(save_market_pass_policy)뿐 — refundDays 는 스크립트+약관 개정.'
);
-- 회원 문구: 코드에 기본 문구 없음. 초안은 시행 스크립트(20270101_bundle32_content_draft.sql)가 넣는다(계획 12절).
INSERT INTO public.system_settings (key, value, description) VALUES (
  'market_pass_content',
  '{"version": 1}'::jsonb,
  '연간 회원권 회원 화면 문구. 바꾸는 길은 관리자 회원권 문구 편집(save_market_pass_content)뿐 — email.* 은 대표만.'
);

-- 4. 처음 상품 행(초안 데이터 — 이름·가격·기간·판매 여부는 관리자 화면에서 고친다. 판매는 둘 다 꺼진 채, 계획 4-2 ①·D4·D12) -----------
INSERT INTO public.market_pass_products (workspace_subject, subject_label, display_name, price, duration_days, sales_enabled, sort_order)
VALUES ('korean', '국어', '국어 연간 회원권', 300000, 365, false, 1),
       ('english', '영어', '영어 연간 회원권', 300000, 365, false, 2);

-- 5. 도우미(내부용 — 실행 권한은 소유자 postgres 만. 회원권 함수(SECURITY DEFINER)가 부른다) ------------------------------------
-- 5-1. 행위자 확인(잠그지 않는다 — 선례 coupon_actor_allowed 8574c9b5…). has_admin_permission 은 auth.uid() 기준이라 쓰지 않는다(계획 4-6).
--   passes.view → passes.view·orders.view·members.view, passes.manage → + passes.manage, owner → 대표 역할(탈퇴하지 않은 owner)만.
CREATE OR REPLACE FUNCTION public.market_pass_actor_allowed(p_actor uuid, p_permission text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_actor_allowed$
DECLARE
  v_role text;
  v_required text[];
BEGIN
  IF p_actor IS NULL OR p_permission IS NULL THEN
    RETURN false;
  END IF;
  SELECT p.admin_role INTO v_role
    FROM public.profiles p
   WHERE p.id = p_actor AND p.is_admin IS TRUE AND p.withdrawn_at IS NULL;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF p_permission = 'owner' THEN
    RETURN v_role = 'owner';
  END IF;
  v_required := CASE p_permission
    WHEN 'passes.view' THEN ARRAY['passes.view', 'orders.view', 'members.view']
    WHEN 'passes.manage' THEN ARRAY['passes.manage', 'passes.view', 'orders.view', 'members.view']
  END;
  IF v_required IS NULL THEN
    RETURN false;
  END IF;
  IF v_role = 'owner' THEN
    RETURN true;
  END IF;
  RETURN v_role = 'staff'
     AND (SELECT count(DISTINCT g.permission) FROM public.admin_permission_grants g
           WHERE g.user_id = p_actor AND g.permission = ANY (v_required)) = cardinality(v_required);
END;
$fn_market_pass_actor_allowed$;

-- 5-2. 정책 값 검사(계획 4-5). 키 집합이 정확히 이 8개이고 값이 범위 안일 때만 참.
CREATE OR REPLACE FUNCTION public.market_pass_policy_valid(p_value jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_policy_valid$
DECLARE
  v_int_keys text[] := ARRAY['version', 'dailyDownloadLimit', 'refundDays', 'maxPriceWon'];
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k)
        <> ARRAY['allowedPaymentMethods', 'dailyDownloadLimit', 'emailEnabled', 'maxPriceWon', 'openToMembers', 'refundDays', 'reminderDaysBefore', 'version'] THEN
    RETURN false;
  END IF;
  FOREACH v_key IN ARRAY v_int_keys LOOP
    IF jsonb_typeof(p_value -> v_key) <> 'number' OR (p_value ->> v_key) !~ '^[0-9]{1,9}$' THEN
      RETURN false;
    END IF;
  END LOOP;
  IF (p_value ->> 'version')::integer < 1
     OR (p_value ->> 'dailyDownloadLimit')::integer NOT BETWEEN 1 AND 1000
     OR (p_value ->> 'refundDays')::integer NOT BETWEEN 0 AND 3650
     OR (p_value ->> 'maxPriceWon')::integer NOT BETWEEN 1000 AND 10000000 THEN
    RETURN false;
  END IF;
  IF jsonb_typeof(p_value -> 'openToMembers') <> 'boolean' OR jsonb_typeof(p_value -> 'emailEnabled') <> 'boolean' THEN
    RETURN false;
  END IF;
  -- 알림 일수: 0~5개, 각 1~365 정수, 중복 없음
  IF jsonb_typeof(p_value -> 'reminderDaysBefore') <> 'array' OR jsonb_array_length(p_value -> 'reminderDaysBefore') > 5
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_value -> 'reminderDaysBefore') e
                 WHERE jsonb_typeof(e) <> 'number' OR (e #>> '{}') !~ '^[0-9]{1,3}$' OR (e #>> '{}')::integer NOT BETWEEN 1 AND 365)
     OR (SELECT count(DISTINCT e #>> '{}') FROM jsonb_array_elements(p_value -> 'reminderDaysBefore') e) <> jsonb_array_length(p_value -> 'reminderDaysBefore') THEN
    RETURN false;
  END IF;
  -- 결제수단: 1~10개, 결제수단 코드 모양, 중복 없음(존재·켜짐은 주문 함수가 payment_methods 로 본다)
  IF jsonb_typeof(p_value -> 'allowedPaymentMethods') <> 'array'
     OR jsonb_array_length(p_value -> 'allowedPaymentMethods') NOT BETWEEN 1 AND 10
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(p_value -> 'allowedPaymentMethods') e
                 WHERE jsonb_typeof(e) <> 'string' OR (e #>> '{}') !~ '^[a-z][a-z0-9_]{0,39}$')
     OR (SELECT count(DISTINCT e #>> '{}') FROM jsonb_array_elements(p_value -> 'allowedPaymentMethods') e) <> jsonb_array_length(p_value -> 'allowedPaymentMethods') THEN
    RETURN false;
  END IF;
  RETURN true;
END;
$fn_market_pass_policy_valid$;

-- 5-3. 정책 읽기 + 검사. 검사에 걸리면 멈춘다(잘못된 설정으로 주문·다운로드를 받지 않게).
CREATE OR REPLACE FUNCTION public.market_pass_policy_value()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_policy_value$
DECLARE
  v_value jsonb;
BEGIN
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_pass_policy';
  IF NOT FOUND OR NOT public.market_pass_policy_valid(v_value) THEN
    RAISE EXCEPTION 'PASS_POLICY_INVALID';
  END IF;
  RETURN v_value;
END;
$fn_market_pass_policy_value$;

-- 5-4. 회원 문구 값 검사(키 목록은 코드가 정한다 — DB 는 모양만 본다): 객체, version 양의 정수, 글은 문자열(배열·객체 안 포함),
--   글 하나 5,000자·전체 200,000자 이하, 숫자·참거짓·null 은 version 밖에 없음. email.bodyText 는 HTML·주소 문자열 금지(계획 5-8·9-2).
CREATE OR REPLACE FUNCTION public.market_pass_content_valid(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_content_valid$
DECLARE
  v_body text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF jsonb_typeof(p_value -> 'version') <> 'number' OR (p_value ->> 'version') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'version';
  END IF;
  IF char_length(p_value::text) > 200000 THEN
    RETURN 'size';
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_path_query(p_value - 'version', 'strict $.**') v
              WHERE jsonb_typeof(v) NOT IN ('object', 'array', 'string')
                 OR (jsonb_typeof(v) = 'string' AND char_length(v #>> '{}') > 5000)) THEN
    RETURN 'leaf';
  END IF;
  IF p_value ? 'email' THEN
    IF jsonb_typeof(p_value -> 'email') <> 'object'
       OR EXISTS (SELECT 1 FROM jsonb_each(p_value -> 'email') e WHERE jsonb_typeof(e.value) <> 'string') THEN
      RETURN 'email';
    END IF;
    v_body := p_value #>> '{email,bodyText}';
    IF v_body IS NOT NULL AND (v_body ~ '[<>]' OR v_body ~* '(https?:|www\.|//)') THEN
      RETURN 'email.bodyText';
    END IF;
  END IF;
  RETURN NULL;
END;
$fn_market_pass_content_valid$;

-- 5-5. 환불 마감(계획 4-2 ②·7-6 — 규칙이 모이는 곳): 결제 승인 시각(paid_at_effective) 기준,
--   일수 GREATEST(지금 설정 refundDays, 결제 때 동의 일수), 날짜 셈은 자료 환불과 같은 market_refund_deadline(c84efdd6…).
--   설정을 읽지 못하면 동의 일수만 쓴다(회원에게 불리하게 줄지 않음). 결제 사실이 없으면 NULL.
CREATE OR REPLACE FUNCTION public.market_pass_refund_deadline(p_grant_id uuid)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_refund_deadline$
DECLARE
  v_paid_at timestamptz;
  v_snapshot integer;
  v_setting text;
BEGIN
  SELECT COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at), o.refund_days_snapshot
    INTO v_paid_at, v_snapshot
    FROM public.market_pass_grants g
    JOIN public.market_pass_orders o ON o.id = g.order_id
   WHERE g.id = p_grant_id;
  IF v_paid_at IS NULL THEN
    RETURN NULL;
  END IF;
  SELECT s.value ->> 'refundDays' INTO v_setting FROM public.system_settings s WHERE s.key = 'market_pass_policy';
  RETURN public.market_refund_deadline(
    v_paid_at,
    GREATEST(v_snapshot, CASE WHEN v_setting ~ '^[0-9]{1,4}$' AND v_setting::integer <= 3650 THEN v_setting::integer ELSE v_snapshot END));
END;
$fn_market_pass_refund_deadline$;

-- 5-6. 회원권 경보 기록. 문구 끝을 '— 관리자 > 회원권(/admin/passes)에서 대표가 처리'로 고정한다(계획 11-7 — 경보 트리거가 refunds.payment 직원에게도 보낸다).
--   details 에는 경보 중복 키(payment_order_id 또는 dedupe_key)가 꼭 있어야 한다(계획 13-2 payment_reconciliation_alerts_active_key).
CREATE OR REPLACE FUNCTION public.market_pass_record_alert(p_code text, p_severity text, p_message text, p_details jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_record_alert$
BEGIN
  IF p_details IS NULL OR NOT (p_details ? 'payment_order_id' OR p_details ? 'dedupe_key') THEN
    RAISE EXCEPTION 'PASS_ALERT_KEY_MISSING';
  END IF;
  RETURN public.record_payment_alert(p_code, p_severity,
    left(btrim(p_message), 440) || ' — 관리자 > 회원권(/admin/passes)에서 대표가 처리', p_details);
END;
$fn_market_pass_record_alert$;

-- 5-7. 한 주문의 열린 경보 해소(details ->> 'payment_order_id' = 회원권 주문 uuid). p_codes 가 있으면 그 코드만, p_keep_codes 의 코드는 남긴다.
CREATE OR REPLACE FUNCTION public.market_pass_resolve_order_alerts(p_order_uuid uuid, p_codes text[], p_keep_codes text[])
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_resolve_order_alerts$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.payment_reconciliation_alerts a
     SET resolved_at = now()
   WHERE a.resolved_at IS NULL
     AND (a.details ->> 'payment_order_id') = p_order_uuid::text
     AND (p_codes IS NULL OR a.code = ANY (p_codes))
     AND (p_keep_codes IS NULL OR NOT a.code = ANY (p_keep_codes));
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$fn_market_pass_resolve_order_alerts$;

-- 5-8. 뒤 기간 앞당김(계획 3-3·7-4 — Q5 확정). 부르는 쪽이 ③ 회원·과목 잠금과 ④ 기간 행 잠금을 쥔 뒤에만 부른다.
--   살아 있는 기간(active·refund_pending·held) 가운데 아직 시작하지 않은 것을 starts_at 순으로, 이미 시작한 살아 있는 기간의 끝
--   (없거나 지났으면 지금)부터 빈틈 없이 다시 잇는다. 이미 시작한 기간은 옮기지 않는다(다운로드 귀속이 바뀌지 않게). 길이는 그대로.
CREATE OR REPLACE FUNCTION public.market_pass_rechain(p_user_id uuid, p_workspace_subject text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_rechain$
DECLARE
  v_anchor timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_moved integer := 0;
  r record;
BEGIN
  SELECT GREATEST(now(), COALESCE(max(g.ends_at), now())) INTO v_anchor
    FROM public.market_pass_grants g
   WHERE g.user_id = p_user_id AND g.workspace_subject = p_workspace_subject
     AND g.status IN ('active', 'refund_pending', 'held') AND g.starts_at <= now();
  PERFORM set_config('market_pass.rechain', 'on', true);
  FOR r IN
    SELECT g.id, g.starts_at, g.duration_days
      FROM public.market_pass_grants g
     WHERE g.user_id = p_user_id AND g.workspace_subject = p_workspace_subject
       AND g.status IN ('active', 'refund_pending', 'held') AND g.starts_at > now()
     ORDER BY g.starts_at, g.id
  LOOP
    v_start := v_anchor;
    v_end := v_start + make_interval(days => r.duration_days);
    IF r.starts_at IS DISTINCT FROM v_start THEN
      UPDATE public.market_pass_grants SET starts_at = v_start, ends_at = v_end WHERE id = r.id;
      v_moved := v_moved + 1;
    END IF;
    v_anchor := v_end;
  END LOOP;
  PERFORM set_config('market_pass.rechain', 'off', true);
  RETURN v_moved;
END;
$fn_market_pass_rechain$;

-- 6. 트리거(허용된 변경만) --------------------------------------------------------------------------------------
-- 6-1. 상품: 지우기 금지, 과목 열 바꾸기 금지(주문·기간이 과목 글자로 맞춘다).
CREATE OR REPLACE FUNCTION public.guard_market_pass_product_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_product_mutation$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_PRODUCT_DELETE_FORBIDDEN';
  END IF;
  IF NEW.workspace_subject IS DISTINCT FROM OLD.workspace_subject OR NEW.id IS DISTINCT FROM OLD.id OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'PASS_PRODUCT_IMMUTABLE_COLUMN';
  END IF;
  RETURN NEW;
END;
$fn_guard_market_pass_product_mutation$;

-- 6-2. 주문(계획 4-2 ②): 스냅샷 열 변경 금지, 거래 칸·관리자 확인·닫기·해제·확인 기록·grant_id 는 NULL → 값 한 번만(같은 값 다시 쓰기는 허용),
--   상태 전이는 계획 4-2 ② 표(+ 부여 전 취소·부분취소는 어느 미부여 상태에서든 — 5-3 ③·⑪)만, 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_order_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_order_mutation$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_col text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_ORDER_DELETE_FORBIDDEN';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'preparing' OR NEW.grant_id IS NOT NULL OR NEW.mul_no IS NOT NULL OR NEW.paid_feedback_at IS NOT NULL
       OR NEW.admin_paid_confirmed_at IS NOT NULL OR NEW.cancel_feedback_at IS NOT NULL OR NEW.partial_cancel_feedback_at IS NOT NULL
       OR NEW.closed_without_grant_at IS NOT NULL THEN
      RAISE EXCEPTION 'PASS_ORDER_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);
  FOREACH v_col IN ARRAY ARRAY['id', 'order_id', 'user_id', 'checkout_attempt_id', 'request_fingerprint', 'product_id', 'workspace_subject',
      'product_name_snapshot', 'expected_amount', 'vat_amount', 'duration_days_snapshot', 'refund_days_snapshot', 'checkout_ack_id',
      'provider', 'provider_environment', 'payment_method_code', 'provider_merchant_id', 'expires_at', 'created_at'] LOOP
    IF (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_ORDER_SNAPSHOT_IMMUTABLE %', v_col;
    END IF;
  END LOOP;
  FOREACH v_col IN ARRAY ARRAY['mul_no', 'pay_url', 'request_claimed_at', 'paid_feedback_at', 'paid_amount', 'observed_paid_amount', 'pay_type',
      'approved_at', 'cancel_feedback_at', 'cancel_amount', 'partial_cancel_feedback_at', 'partial_cancel_amount', 'cancel_processed_at',
      'partial_cancel_processed_at', 'cancel_marker_dismissed_at', 'cancel_marker_dismissed_by', 'admin_paid_confirmed_at', 'admin_paid_confirmed_by',
      'closed_without_grant_at', 'closed_without_grant_method', 'closed_without_grant_by', 'cancel_request_confirmed_at', 'cancel_request_confirmed_by',
      'grant_id', 'reference_mismatch_order_id'] LOOP
    IF jsonb_typeof(v_old -> v_col) IS DISTINCT FROM 'null' AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_ORDER_WRITE_ONCE %', v_col;
    END IF;
  END LOOP;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status = 'refunded'
       OR OLD.closed_without_grant_at IS NOT NULL
       OR NEW.status = 'preparing'
       OR (NEW.status = 'ready_unknown' AND OLD.status <> 'preparing')
       OR (NEW.status = 'ready' AND OLD.status <> 'ready_unknown')
       OR (NEW.status = 'fulfillment_pending' AND OLD.status NOT IN ('ready_unknown', 'ready', 'expired', 'failed', 'manual_review'))
       OR (NEW.status = 'completed' AND OLD.status NOT IN ('fulfillment_pending', 'manual_review'))
       OR (NEW.status = 'refunded' AND OLD.status NOT IN ('completed', 'manual_review'))
       OR (NEW.status = 'expired' AND OLD.status NOT IN ('preparing', 'ready_unknown', 'ready', 'manual_review'))
       OR (NEW.status = 'failed' AND OLD.status IN ('completed', 'refunded'))
       OR (NEW.status IN ('completed', 'refunded') AND NEW.grant_id IS NULL)
       OR (NEW.status IN ('failed', 'expired') AND NEW.grant_id IS NOT NULL) THEN
      RAISE EXCEPTION 'PASS_ORDER_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
    -- 결제 증거(결제완료 표식·관리자 확인·관측 금액)가 있는 주문을 failed·expired 로 보내려면 취소·부분취소 표식이 있거나
    --   같은 UPDATE 에서 돈을 돌려준 닫기(closed_without_grant_at)를 기록해야 한다(받은 돈이 장부에서 조용히 사라지지 않게)
    IF NEW.status IN ('failed', 'expired')
       AND (NEW.paid_feedback_at IS NOT NULL OR NEW.admin_paid_confirmed_at IS NOT NULL OR NEW.observed_paid_amount IS NOT NULL)
       AND NEW.cancel_feedback_at IS NULL AND NEW.partial_cancel_feedback_at IS NULL
       AND NOT (NEW.closed_without_grant_at IS NOT NULL AND OLD.closed_without_grant_at IS NULL) THEN
      RAISE EXCEPTION 'PASS_ORDER_PAID_TERMINAL_FORBIDDEN % -> %', OLD.status, NEW.status;
    END IF;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$fn_guard_market_pass_order_mutation$;

-- 6-3. 기간(계획 4-2 ③): 회원·과목·상품·주문·길이 변경 금지. starts_at·ends_at 은 앞당김(market_pass.rechain)만, 길이와 맞아야 한다.
--   상태 전이는 계획 표만 — refund_pending → active 는 market_pass.request_reopen, held → refund_pending 은 market_pass.hold_release 를 켠 거래에서만.
--   지우기는 막지 않는다(회원 완전 삭제 CASCADE 가 지운다 — 함수는 지우지 않는다).
CREATE OR REPLACE FUNCTION public.guard_market_pass_grant_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_grant_mutation$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'active' OR NEW.ends_at IS DISTINCT FROM NEW.starts_at + make_interval(days => NEW.duration_days) THEN
      RAISE EXCEPTION 'PASS_GRANT_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.workspace_subject IS DISTINCT FROM OLD.workspace_subject
     OR NEW.product_id IS DISTINCT FROM OLD.product_id OR NEW.order_id IS DISTINCT FROM OLD.order_id
     OR NEW.duration_days IS DISTINCT FROM OLD.duration_days OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'PASS_GRANT_IMMUTABLE_COLUMN';
  END IF;
  IF NEW.starts_at IS DISTINCT FROM OLD.starts_at OR NEW.ends_at IS DISTINCT FROM OLD.ends_at THEN
    IF current_setting('market_pass.rechain', true) IS DISTINCT FROM 'on'
       OR NEW.ends_at IS DISTINCT FROM NEW.starts_at + make_interval(days => NEW.duration_days)
       OR NEW.status NOT IN ('active', 'refund_pending', 'held') THEN
      RAISE EXCEPTION 'PASS_GRANT_PERIOD_CHANGE_FORBIDDEN';
    END IF;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT ((OLD.status, NEW.status) IN (
          ('active', 'refund_pending'), ('active', 'held'), ('active', 'revoked'),
          ('refund_pending', 'refunded'), ('refund_pending', 'held'), ('refund_pending', 'active'),
          ('held', 'refunded'), ('held', 'active'), ('held', 'refund_pending')))
       OR ((OLD.status, NEW.status) = ('refund_pending', 'active') AND current_setting('market_pass.request_reopen', true) IS DISTINCT FROM 'on')
       OR ((OLD.status, NEW.status) = ('held', 'refund_pending') AND current_setting('market_pass.hold_release', true) IS DISTINCT FROM 'on') THEN
      RAISE EXCEPTION 'PASS_GRANT_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
  END IF;
  RETURN NEW;
END;
$fn_guard_market_pass_grant_mutation$;

-- 6-4. 환불 작업(계획 4-2 ④): 회원·기간·주문·멱등키·origin·요청 시각·마감·금액 변경 금지, 한 번만 쓰는 열, 상태 전이 표, 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_refund_request_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_refund_request_mutation$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_col text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_DELETE_FORBIDDEN';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NOT ((NEW.origin = 'member_request' AND NEW.status = 'requested')
            OR (NEW.origin IN ('external_cancel', 'partial_cancel') AND NEW.status = 'manual_required')) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_INSERT_INVALID';
    END IF;
    RETURN NEW;
  END IF;
  v_old := to_jsonb(OLD);
  v_new := to_jsonb(NEW);
  FOREACH v_col IN ARRAY ARRAY['id', 'user_id', 'grant_id', 'order_id', 'request_key', 'origin', 'requested_at', 'deadline_at',
      'refund_amount', 'created_at'] LOOP
    IF (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_IMMUTABLE %', v_col;
    END IF;
  END LOOP;
  FOREACH v_col IN ARRAY ARRAY['processed_by', 'processed_at', 'withdrawn_at', 'rejected_at', 'reject_member_reason', 'reject_eligible',
      'provider_partial_cancel_amount', 'console_result', 'console_checked_at', 'console_checked_by', 'provider_cancel_key',
      'provider_cancelled_at', 'provider_cancel_succeeded_at', 'external_method', 'completed_at'] LOOP
    IF jsonb_typeof(v_old -> v_col) IS DISTINCT FROM 'null' AND (v_old -> v_col) IS DISTINCT FROM (v_new -> v_col) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_WRITE_ONCE %', v_col;
    END IF;
  END LOOP;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF NOT ((OLD.status, NEW.status) IN (
          ('requested', 'processing'), ('requested', 'manual_required'), ('requested', 'completed'),
          ('requested', 'rejected'), ('requested', 'withdrawn'),
          ('processing', 'completed'), ('processing', 'retryable_failed'), ('processing', 'manual_required'),
          ('retryable_failed', 'processing'), ('retryable_failed', 'completed'), ('retryable_failed', 'manual_required'),
          ('manual_required', 'completed'), ('manual_required', 'dismissed'))) THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_STATUS_TRANSITION % -> %', OLD.status, NEW.status;
    END IF;
    IF NEW.status = 'dismissed' AND OLD.origin <> 'external_cancel' THEN
      RAISE EXCEPTION 'PASS_REFUND_REQUEST_STATUS_TRANSITION dismiss %', OLD.origin;
    END IF;
  ELSIF OLD.status IN ('completed', 'dismissed', 'rejected', 'withdrawn') AND v_old IS DISTINCT FROM v_new THEN
    -- 끝난 작업은 고치지 않는다(updated_at 도 그대로)
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_CLOSED';
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$fn_guard_market_pass_refund_request_mutation$;

-- 6-5. 추가 전용(결제 전 고지 동의): 바꾸기·지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_market_pass_append_only()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_pass_append_only$
BEGIN
  RAISE EXCEPTION 'PASS_APPEND_ONLY %', TG_TABLE_NAME;
END;
$fn_guard_market_pass_append_only$;

-- 6-6. 회원 [환불 요청] 접수 → 대표 관리자 알림(계획 5-5 — origin member_request 만, 실패해도 요청은 막지 않음. 회원 이메일·이름 없음).
CREATE OR REPLACE FUNCTION public.admin_event_on_market_pass_refund_requested()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_event_on_market_pass_refund_requested$
DECLARE
  v_label text;
BEGIN
  SELECT p.subject_label INTO v_label
    FROM public.market_pass_grants g JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.id = NEW.grant_id;
  INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
  VALUES (
    'market_pass_refund_requested',
    'warning',
    '회원권 환불 요청',
    format('%s · %s원 · %s', COALESCE(v_label, '-'), to_char(NEW.refund_amount, 'FM999,999,999'),
           to_char(NEW.requested_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')),
    '/admin/passes?tab=refunds',
    'market_pass_refund_requests',
    NEW.id,
    'owner',
    'pass_refund_request:' || NEW.id
  )
  ON CONFLICT (dedupe_key) DO NOTHING;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'admin_event_on_market_pass_refund_requested: % %', SQLSTATE, SQLERRM;
  RETURN NULL;
END;
$fn_admin_event_on_market_pass_refund_requested$;

-- 6-7. 회원 [요청 취소] → 대표 정보 알림(계획 5-5 8판 — requested → withdrawn 일 때만, 실패해도 철회는 막지 않음).
CREATE OR REPLACE FUNCTION public.admin_event_on_market_pass_refund_withdrawn()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_event_on_market_pass_refund_withdrawn$
DECLARE
  v_label text;
BEGIN
  SELECT p.subject_label INTO v_label
    FROM public.market_pass_grants g JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.id = NEW.grant_id;
  INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
  VALUES (
    'market_pass_refund_withdrawn',
    'info',
    '회원권 환불 요청 취소',
    format('%s · 회원이 환불 요청을 취소함 · 요청 %s', COALESCE(v_label, '-'),
           to_char(NEW.requested_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD HH24:MI')),
    '/admin/passes?tab=refunds',
    'market_pass_refund_requests',
    NEW.id,
    'owner',
    'pass_refund_withdraw:' || NEW.id
  )
  ON CONFLICT (dedupe_key) DO NOTHING;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'admin_event_on_market_pass_refund_withdrawn: % %', SQLSTATE, SQLERRM;
  RETURN NULL;
END;
$fn_admin_event_on_market_pass_refund_withdrawn$;

CREATE TRIGGER market_pass_products_guard BEFORE UPDATE OR DELETE ON public.market_pass_products
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_product_mutation();
CREATE TRIGGER market_pass_checkout_acks_append_only BEFORE UPDATE OR DELETE ON public.market_pass_checkout_acks
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_append_only();
CREATE TRIGGER market_pass_orders_guard BEFORE INSERT OR UPDATE OR DELETE ON public.market_pass_orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_order_mutation();
CREATE TRIGGER market_pass_grants_guard BEFORE INSERT OR UPDATE ON public.market_pass_grants
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_grant_mutation();
CREATE TRIGGER market_pass_refund_requests_guard BEFORE INSERT OR UPDATE OR DELETE ON public.market_pass_refund_requests
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_pass_refund_request_mutation();
CREATE TRIGGER admin_event_on_market_pass_refund_requested AFTER INSERT ON public.market_pass_refund_requests
  FOR EACH ROW WHEN (NEW.origin = 'member_request') EXECUTE FUNCTION public.admin_event_on_market_pass_refund_requested();
CREATE TRIGGER admin_event_on_market_pass_refund_withdrawn AFTER UPDATE ON public.market_pass_refund_requests
  FOR EACH ROW WHEN (OLD.status = 'requested' AND NEW.status = 'withdrawn') EXECUTE FUNCTION public.admin_event_on_market_pass_refund_withdrawn();

-- 7. 주문·고지(계획 5-1) ---------------------------------------------------------------------------------------
-- 7-1. 결제 전 고지 정본 문구. market_pass_content.checkout.checkoutItems(문자열 또는 문자열 배열 — 배열은 줄바꿈으로 잇는다)의 자리표시를
--   상품·설정 값으로 채운다: {과목} {가격} {기간} {하루상한} {환불기간}. 화면은 이 글을 그대로 보이고 지문(sha256)을 돌려보낸다.
CREATE OR REPLACE FUNCTION public.build_market_pass_checkout_notice(p_product_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_build_market_pass_checkout_notice$
DECLARE
  v_product public.market_pass_products%ROWTYPE;
  v_policy jsonb;
  v_items jsonb;
  v_text text;
BEGIN
  SELECT * INTO v_product FROM public.market_pass_products WHERE id = p_product_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
  END IF;
  v_policy := public.market_pass_policy_value();
  SELECT s.value #> '{checkout,checkoutItems}' INTO v_items FROM public.system_settings s WHERE s.key = 'market_pass_content';
  IF jsonb_typeof(v_items) = 'string' THEN
    v_text := v_items #>> '{}';
  ELSIF jsonb_typeof(v_items) = 'array' AND jsonb_array_length(v_items) > 0
        AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) e WHERE jsonb_typeof(e) <> 'string') THEN
    SELECT string_agg(e.value #>> '{}', E'\n' ORDER BY e.ordinality) INTO v_text
      FROM jsonb_array_elements(v_items) WITH ORDINALITY AS e(value, ordinality);
  END IF;
  IF NULLIF(btrim(COALESCE(v_text, '')), '') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_MISSING');
  END IF;
  v_text := replace(v_text, '{과목}', v_product.subject_label);
  v_text := replace(v_text, '{가격}', to_char(v_product.price, 'FM999,999,999'));
  v_text := replace(v_text, '{기간}', v_product.duration_days::text);
  v_text := replace(v_text, '{하루상한}', v_policy ->> 'dailyDownloadLimit');
  v_text := replace(v_text, '{환불기간}', v_policy ->> 'refundDays');
  RETURN jsonb_build_object(
    'ok', true,
    'text', v_text,
    'sha256', encode(sha256(convert_to(v_text, 'UTF8')), 'hex'),
    'productId', v_product.id,
    'workspaceSubject', v_product.workspace_subject,
    'price', v_product.price,
    'durationDays', v_product.duration_days,
    'refundDays', (v_policy ->> 'refundDays')::integer,
    'dailyLimit', (v_policy ->> 'dailyDownloadLimit')::integer);
END;
$fn_build_market_pass_checkout_notice$;

-- 7-2. 결제 전 고지 동의 기록(추가 전용). 같은 (회원, 시도)면 기존 행(내용이 다르면 충돌). 지문이 지금 정본과 다르면 새 문구를 돌려준다.
CREATE OR REPLACE FUNCTION public.record_market_pass_checkout_ack(p_user_id uuid, p_product_id uuid, p_checkout_attempt_id uuid, p_notice_sha256 text, p_terms_sha256 text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_market_pass_checkout_ack$
DECLARE
  v_existing public.market_pass_checkout_acks%ROWTYPE;
  v_notice jsonb;
  v_ack_id uuid;
BEGIN
  IF p_user_id IS NULL OR p_product_id IS NULL OR p_checkout_attempt_id IS NULL
     OR p_notice_sha256 IS NULL OR p_notice_sha256 !~ '^[0-9a-f]{64}$'
     OR p_terms_sha256 IS NULL OR p_terms_sha256 !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_existing FROM public.market_pass_checkout_acks a
   WHERE a.user_id = p_user_id AND a.checkout_attempt_id = p_checkout_attempt_id;
  IF FOUND THEN
    IF v_existing.product_id <> p_product_id OR v_existing.notice_sha256 <> p_notice_sha256 OR v_existing.terms_sha256 <> p_terms_sha256 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'ack_id', v_existing.id, 'replay', true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = p_user_id AND p.withdrawn_at IS NULL) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  v_notice := public.build_market_pass_checkout_notice(p_product_id);
  IF NOT (v_notice ->> 'ok')::boolean THEN
    RETURN v_notice;
  END IF;
  IF v_notice ->> 'sha256' <> p_notice_sha256 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_NOTICE_CHANGED', 'notice', v_notice);
  END IF;
  INSERT INTO public.market_pass_checkout_acks (user_id, product_id, checkout_attempt_id, price, duration_days, refund_days, daily_limit,
                                                notice_text, notice_sha256, terms_sha256)
  VALUES (p_user_id, p_product_id, p_checkout_attempt_id, (v_notice ->> 'price')::integer, (v_notice ->> 'durationDays')::integer,
          (v_notice ->> 'refundDays')::integer, (v_notice ->> 'dailyLimit')::integer, v_notice ->> 'text', p_notice_sha256, p_terms_sha256)
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING
  RETURNING id INTO v_ack_id;
  IF v_ack_id IS NULL THEN
    -- 같은 시도가 동시에 들어옴: 먼저 넣은 행을 다시 본다
    SELECT * INTO v_existing FROM public.market_pass_checkout_acks a
     WHERE a.user_id = p_user_id AND a.checkout_attempt_id = p_checkout_attempt_id;
    IF v_existing.product_id <> p_product_id OR v_existing.notice_sha256 <> p_notice_sha256 OR v_existing.terms_sha256 <> p_terms_sha256 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'ack_id', v_existing.id, 'replay', true);
  END IF;
  RETURN jsonb_build_object('ok', true, 'ack_id', v_ack_id, 'replay', false);
END;
$fn_record_market_pass_checkout_ack$;

-- 7-3. 주문 만들기(계획 5-1 prepare). {ok:false} 코드는 아래 목록뿐이다(4-5 checkout.errors.* 와 같은 집합) — 입력 모양 오류는 RAISE.
--   MEMBER_WITHDRAWN · MEMBER_SUSPENDED · PASS_PRODUCT_NOT_FOUND · PASS_SALES_CLOSED · PASS_NOT_OPEN · PASS_PRICE_CHANGED · PASS_PRICE_ABOVE_MAX ·
--   PASS_PAYMENT_METHOD_UNAVAILABLE · PAYMENT_SALES_OFF · PAYMENT_MERCHANT_MISMATCH · PASS_ACK_MISMATCH · PASS_ATTEMPT_PAYLOAD_CONFLICT
--   정지는 범위와 상관없이 모두 막는다(충전 주문 route 와 같이 활성 정지면 결제 API 가 막힌다 — 미들웨어 이용 제한 헤더).
CREATE OR REPLACE FUNCTION public.prepare_market_pass_order(p_user_id uuid, p_product_id uuid, p_checkout_attempt_id uuid, p_ack_id uuid, p_payment_method_code text, p_expected_amount integer, p_request_fingerprint text, p_merchant_id text, p_order_id text, p_ttl_minutes integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_prepare_market_pass_order$
DECLARE
  v_existing public.market_pass_orders%ROWTYPE;
  v_product public.market_pass_products%ROWTYPE;
  v_ack public.market_pass_checkout_acks%ROWTYPE;
  v_runtime public.payment_runtime_config%ROWTYPE;
  v_policy jsonb;
  v_is_admin boolean;
  v_order_uuid uuid;
BEGIN
  IF p_user_id IS NULL OR p_product_id IS NULL OR p_checkout_attempt_id IS NULL OR p_ack_id IS NULL
     OR NULLIF(btrim(p_payment_method_code), '') IS NULL OR p_expected_amount IS NULL
     OR NULLIF(btrim(p_request_fingerprint), '') IS NULL OR char_length(p_request_fingerprint) > 200
     OR p_order_id IS NULL OR p_order_id !~ '^PAYAPP_PASS_[0-9A-Z_]{1,70}$'
     OR p_ttl_minutes IS NULL OR p_ttl_minutes NOT BETWEEN 1 AND 120 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;

  -- 같은 (회원, 시도): 지문이 같으면 그 주문, 다르면 충돌(결제창을 다시 열 때 같은 시도 id 를 쓴다)
  SELECT * INTO v_existing FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id AND o.checkout_attempt_id = p_checkout_attempt_id;
  IF FOUND THEN
    IF v_existing.request_fingerprint <> p_request_fingerprint THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'order_uuid', v_existing.id, 'order_id', v_existing.order_id, 'status', v_existing.status, 'reused', true);
  END IF;

  SELECT p.is_admin IS TRUE INTO v_is_admin
    FROM public.profiles p
   WHERE p.id = p_user_id AND p.withdrawn_at IS NULL;
  IF NOT FOUND
     OR EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id AND r.status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  IF public.member_active_suspension(p_user_id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MEMBER_SUSPENDED');
  END IF;

  -- 상품 행을 FOR SHARE 로 잡아 이 거래 동안 가격·판매 여부가 바뀌지 않게 한다(저장 함수는 FOR UPDATE)
  SELECT * INTO v_product FROM public.market_pass_products WHERE id = p_product_id FOR SHARE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
  END IF;
  IF NOT v_product.sales_enabled THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_SALES_CLOSED');
  END IF;
  v_policy := public.market_pass_policy_value();
  IF NOT ((v_policy ->> 'openToMembers')::boolean OR v_is_admin) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_NOT_OPEN');
  END IF;
  IF v_product.price <> p_expected_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRICE_CHANGED');
  END IF;
  IF v_product.price > (v_policy ->> 'maxPriceWon')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRICE_ABOVE_MAX');
  END IF;
  IF NOT (v_policy -> 'allowedPaymentMethods') ? p_payment_method_code
     OR NOT EXISTS (SELECT 1 FROM public.payment_methods pm
                     WHERE pm.code = p_payment_method_code AND pm.provider = 'payapp' AND pm.is_enabled) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PAYMENT_METHOD_UNAVAILABLE');
  END IF;
  SELECT * INTO v_runtime FROM public.payment_runtime_config WHERE id = true;
  IF NOT FOUND OR NOT v_runtime.master_accepts_new_orders OR NOT v_runtime.payapp_accepts_new_orders THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PAYMENT_SALES_OFF');
  END IF;
  IF v_runtime.payapp_merchant_id IS NULL OR v_runtime.payapp_merchant_id IS DISTINCT FROM p_merchant_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PAYMENT_MERCHANT_MISMATCH');
  END IF;
  SELECT * INTO v_ack FROM public.market_pass_checkout_acks a
   WHERE a.id = p_ack_id AND a.user_id = p_user_id AND a.product_id = p_product_id AND a.checkout_attempt_id = p_checkout_attempt_id;
  IF NOT FOUND
     OR v_ack.price <> v_product.price
     OR v_ack.duration_days <> v_product.duration_days
     OR v_ack.refund_days <> (v_policy ->> 'refundDays')::integer
     OR v_ack.daily_limit <> (v_policy ->> 'dailyDownloadLimit')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_ACK_MISMATCH');
  END IF;

  INSERT INTO public.market_pass_orders (
    order_id, user_id, checkout_attempt_id, request_fingerprint, product_id, workspace_subject, product_name_snapshot,
    expected_amount, vat_amount, duration_days_snapshot, refund_days_snapshot, checkout_ack_id, payment_method_code,
    provider_merchant_id, expires_at
  ) VALUES (
    p_order_id, p_user_id, p_checkout_attempt_id, p_request_fingerprint, v_product.id, v_product.workspace_subject, v_product.display_name,
    v_product.price, round(v_product.price::numeric / 11)::integer, v_product.duration_days, (v_policy ->> 'refundDays')::integer, v_ack.id,
    p_payment_method_code, v_runtime.payapp_merchant_id, now() + make_interval(mins => p_ttl_minutes)
  )
  ON CONFLICT (user_id, checkout_attempt_id) DO NOTHING
  RETURNING id INTO v_order_uuid;
  IF v_order_uuid IS NULL THEN
    SELECT * INTO v_existing FROM public.market_pass_orders o
     WHERE o.user_id = p_user_id AND o.checkout_attempt_id = p_checkout_attempt_id;
    IF v_existing.request_fingerprint <> p_request_fingerprint THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    END IF;
    RETURN jsonb_build_object('ok', true, 'order_uuid', v_existing.id, 'order_id', v_existing.order_id, 'status', v_existing.status, 'reused', true);
  END IF;
  RETURN jsonb_build_object('ok', true, 'order_uuid', v_order_uuid, 'order_id', p_order_id, 'status', 'preparing', 'reused', false);
END;
$fn_prepare_market_pass_order$;

-- 7-4. 페이앱 요청 1회 선점(계획 5-1 begin — 운영 begin_payapp_request 679b4474… 와 같은 갈래). 가격은 다시 보지 않는다(동의한 가격 — C9).
CREATE OR REPLACE FUNCTION public.begin_market_pass_payapp_request(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_begin_market_pass_payapp_request$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_runtime public.payment_runtime_config%ROWTYPE;
  v_withdrawn_at timestamptz;
  v_is_admin boolean;
  v_sales boolean;
  v_policy jsonb;
BEGIN
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  SELECT p.withdrawn_at, p.is_admin IS TRUE INTO v_withdrawn_at, v_is_admin
    FROM public.profiles p WHERE p.id = v_order.user_id FOR SHARE;
  IF NOT FOUND OR v_withdrawn_at IS NOT NULL THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status, 'code', 'MEMBER_WITHDRAWN');
  END IF;
  -- ⑴ 결제창이 이미 열림: 아무것도 바꾸지 않는다
  IF v_order.status IN ('ready', 'ready_unknown') THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status);
  END IF;
  -- ⑵ 선점할 수 없는 주문: 바꾸지 않는다
  IF v_order.status <> 'preparing' OR v_order.expires_at <= now() THEN
    RETURN jsonb_build_object('claimed', false, 'status', v_order.status);
  END IF;
  -- ⑶ 판매 스위치·가맹점·상품 판매·공개·결제수단이 그사이 바뀌었으면 그 주문만 failed
  SELECT * INTO v_runtime FROM public.payment_runtime_config WHERE id = true;
  SELECT pr.sales_enabled INTO v_sales FROM public.market_pass_products pr WHERE pr.id = v_order.product_id;
  v_policy := public.market_pass_policy_value();
  IF v_runtime.id IS NULL OR NOT v_runtime.master_accepts_new_orders OR NOT v_runtime.payapp_accepts_new_orders
     OR v_runtime.payapp_merchant_id IS DISTINCT FROM v_order.provider_merchant_id
     OR v_sales IS NOT TRUE
     OR NOT ((v_policy ->> 'openToMembers')::boolean OR v_is_admin)
     OR NOT (v_policy -> 'allowedPaymentMethods') ? v_order.payment_method_code
     OR NOT EXISTS (SELECT 1 FROM public.payment_methods pm
                     WHERE pm.code = v_order.payment_method_code AND pm.provider = 'payapp' AND pm.is_enabled) THEN
    UPDATE public.market_pass_orders
       SET status = 'failed', failure_code = 'PASS_SALES_CLOSED'
     WHERE id = v_order.id AND status = 'preparing';
    RETURN jsonb_build_object('claimed', false, 'status', 'failed', 'code', 'PASS_SALES_CLOSED');
  END IF;
  -- ⑷ 선점
  UPDATE public.market_pass_orders
     SET status = 'ready_unknown', request_claimed_at = now(), failure_code = NULL
   WHERE id = v_order.id;
  RETURN jsonb_build_object('claimed', true, 'status', 'ready_unknown');
END;
$fn_begin_market_pass_payapp_request$;

-- 7-5. 결제창 요청 결과 저장(mul_no·결제창 주소). 통보가 먼저 같은 mul_no 를 채웠으면 그대로 성공. 다른 값이면 바꾸지 않고 경보.
--   상태는 ready_unknown 일 때만 ready 로(통보가 먼저 와서 바뀐 상태는 건드리지 않는다).
CREATE OR REPLACE FUNCTION public.store_market_pass_payapp_request(p_order_uuid uuid, p_mul_no text, p_pay_url text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_store_market_pass_payapp_request$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
BEGIN
  IF p_order_uuid IS NULL OR p_mul_no IS NULL OR p_mul_no !~ '^[0-9]{1,40}$' OR (p_pay_url IS NOT NULL AND char_length(p_pay_url) > 2000) THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.mul_no IS NOT NULL AND v_order.mul_no <> p_mul_no THEN
    PERFORM public.market_pass_record_alert('PASS_MUL_NO_MISMATCH', 'critical',
      '회원권 결제창 요청의 결제번호가 이미 기록된 번호와 다릅니다. 페이앱 콘솔에서 두 결제를 대조하세요.',
      jsonb_build_object('dedupe_key', 'pass_store_mul_no_mismatch:' || v_order.id, 'pass_order_uuid', v_order.id,
                         'stored_mul_no', v_order.mul_no, 'request_mul_no', p_mul_no, 'source', 'store_market_pass_payapp_request'));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_MUL_NO_MISMATCH', 'status', v_order.status);
  END IF;
  IF v_order.mul_no IS NULL
     AND (EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.mul_no = p_mul_no AND o.id <> v_order.id)
          OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE t.provider = 'payapp' AND t.provider_transaction_id = p_mul_no)) THEN
    PERFORM public.market_pass_record_alert('PASS_MUL_NO_DUPLICATED', 'critical',
      '회원권 결제창 요청의 결제번호가 다른 주문에 이미 있습니다. 페이앱 콘솔에서 결제를 대조하세요.',
      jsonb_build_object('dedupe_key', 'pass_store_mul_no_duplicated:' || v_order.id, 'pass_order_uuid', v_order.id,
                         'request_mul_no', p_mul_no, 'source', 'store_market_pass_payapp_request'));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_MUL_NO_DUPLICATED', 'status', v_order.status);
  END IF;
  UPDATE public.market_pass_orders
     SET mul_no = COALESCE(mul_no, p_mul_no),
         pay_url = COALESCE(pay_url, p_pay_url),
         status = CASE WHEN status = 'ready_unknown' THEN 'ready' ELSE status END
   WHERE id = v_order.id
  RETURNING * INTO v_order;
  RETURN jsonb_build_object('ok', true, 'status', v_order.status);
END;
$fn_store_market_pass_payapp_request$;

-- 7-6. 페이앱 state=0 확정 거절일 때만: ready_unknown·mul_no 없음·결제/취소 표식 없음일 때만 failed(충전 fail_payapp_request 와 같은 가드).
CREATE OR REPLACE FUNCTION public.fail_market_pass_payapp_request(p_order_uuid uuid, p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_fail_market_pass_payapp_request$
DECLARE
  v_changed integer;
BEGIN
  IF p_order_uuid IS NULL OR p_code IS NULL OR p_code !~ '^[A-Z][A-Z0-9_]{0,79}$' THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  PERFORM 1 FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  UPDATE public.market_pass_orders
     SET status = 'failed', failure_code = p_code
   WHERE id = p_order_uuid
     AND status = 'ready_unknown' AND mul_no IS NULL
     AND paid_feedback_at IS NULL AND admin_paid_confirmed_at IS NULL AND observed_paid_amount IS NULL
     AND cancel_feedback_at IS NULL AND partial_cancel_feedback_at IS NULL;
  GET DIAGNOSTICS v_changed = ROW_COUNT;
  IF v_changed = 1 THEN
    PERFORM public.market_pass_resolve_order_alerts(p_order_uuid, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
  END IF;
  RETURN jsonb_build_object('ok', true, 'changed', v_changed = 1);
END;
$fn_fail_market_pass_payapp_request$;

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

-- 8-5. 주문 수동 확인(계획 5-2 resolve — manual_review 주문만, 세 동작). passes.manage. 직원이면 같은 거래에서 대표 알림.
--   공통 거절(이 순서): 상태 → 닫힌 주문 → 탈퇴 보류(late_payment) → 탈퇴 회원 → 허용 코드 → 기간 있음.
--   paid_confirmed: 통보 없는 주문(paid_feedback_at NULL)은 대표만(Q37). 부여 함수 예외는 잡지 않는다(거래 전체 되돌림 — 7판).
--   cancel_handled: 직원은 해제되지 않은 승인취소 표식 + '취소됨' + provider_admin_cancel 만, 그 밖은 대표만(6판).
CREATE OR REPLACE FUNCTION public.resolve_market_pass_order_review(p_actor uuid, p_order_uuid uuid, p_action text, p_note text, p_mul_no text DEFAULT NULL::text, p_paid_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_external_method text DEFAULT NULL::text, p_console_result text DEFAULT NULL::text, p_request_meta jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_resolve_market_pass_order_review$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_is_owner boolean;
  v_order public.market_pass_orders%ROWTYPE;
  v_before_status text;
  v_after_status text;
  v_member_withdrawn boolean;
  v_cancel_marker boolean;
  v_fulfill jsonb;
  v_audit_id uuid;
  v_actor_login text;
BEGIN
  IF p_actor IS NULL OR p_order_uuid IS NULL OR p_action NOT IN ('paid_confirmed', 'unpaid_confirmed', 'cancel_handled')
     OR v_note IS NULL OR char_length(v_note) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');

  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ORDER_NOT_FOUND');
  END IF;
  v_before_status := v_order.status;
  IF v_order.status <> 'manual_review' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_NOT_PENDING');
  END IF;
  IF v_order.closed_without_grant_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ORDER_CLOSED');
  END IF;
  IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
              WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
  END IF;
  v_member_withdrawn := v_order.failure_code = 'PAYMENT_FOR_WITHDRAWN_MEMBER'
    OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_order.user_id AND p.withdrawn_at IS NOT NULL);
  IF v_member_withdrawn THEN
    IF p_action = 'paid_confirmed' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
    ELSIF NOT v_is_owner THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN_OWNER_ONLY');
    END IF;
  END IF;
  IF v_order.grant_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_HAS_GRANT');
  END IF;
  v_cancel_marker := v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL;

  IF p_action = 'paid_confirmed' THEN
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN
         ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_READY_CANCEL_FAILED', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF v_cancel_marker OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PROVIDER_CANCELLED');
    END IF;
    IF v_order.paid_feedback_at IS NOT NULL THEN
      -- 통보로 결제가 확인된 주문: 금액이 맞게 검증된 결제완료가 있으면 입력 없이 부여(관측 금액은 보지 않음 — 5판)
      IF v_order.paid_amount IS DISTINCT FROM v_order.expected_amount OR v_order.mul_no IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_AMOUNT_MISMATCH');
      END IF;
      UPDATE public.market_pass_orders SET status = 'fulfillment_pending' WHERE id = v_order.id;
    ELSE
      -- 통보 없는 주문(관리자가 mul_no·결제 시각을 입력): 대표만(Q37 — 8판)
      IF NOT v_is_owner THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY');
      END IF;
      IF v_order.observed_paid_amount IS NOT NULL AND v_order.observed_paid_amount <> v_order.expected_amount THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_AMOUNT_MISMATCH');
      END IF;
      IF p_mul_no IS NULL OR p_mul_no !~ '^[0-9]{1,40}$' OR p_paid_at IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
      END IF;
      IF v_order.mul_no IS NOT NULL AND v_order.mul_no <> p_mul_no THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_MISMATCH');
      END IF;
      IF EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.mul_no = p_mul_no AND o.id <> v_order.id)
         OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE t.provider = 'payapp' AND t.provider_transaction_id = p_mul_no) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_DUPLICATED');
      END IF;
      -- 공용 페이앱 계정의 사이트 밖 판매 번호를 넣지 않게(운영 통보 표는 transmission_id = payapp:<mul_no>:<pay_state>)
      IF EXISTS (SELECT 1 FROM public.payment_webhook_events w
                  WHERE w.transmission_id LIKE 'payapp:' || p_mul_no || ':%' AND w.last_error_code = 'PAYAPP_FOREIGN_FEEDBACK') THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MUL_NO_FOREIGN');
      END IF;
      IF p_paid_at < v_order.created_at OR p_paid_at > now() THEN
        RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAID_AT_INVALID');
      END IF;
      UPDATE public.market_pass_orders
         SET mul_no = COALESCE(mul_no, p_mul_no), admin_paid_confirmed_at = p_paid_at, admin_paid_confirmed_by = p_actor,
             status = 'fulfillment_pending'
       WHERE id = v_order.id;
    END IF;
    v_fulfill := public.market_pass_fulfill_order_internal(v_order.id);
    v_after_status := CASE WHEN v_fulfill ? 'held' THEN 'manual_review' ELSE 'completed' END;

  ELSIF p_action = 'unpaid_confirmed' THEN
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN ('PAYAPP_READY_CANCEL_FAILED', 'PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF v_order.paid_feedback_at IS NOT NULL OR v_order.admin_paid_confirmed_at IS NOT NULL OR v_order.observed_paid_amount IS NOT NULL
       OR v_order.cancel_feedback_at IS NOT NULL OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_PAYMENT_EVIDENCE');
    END IF;
    UPDATE public.market_pass_orders
       SET status = 'failed', failure_code = 'ADMIN_UNPAID_CONFIRMED', reconcile_lease_until = NULL
     WHERE id = v_order.id;
    v_after_status := 'failed';

  ELSE
    -- cancel_handled: 돈을 돌려준 부여 전 주문 정리
    IF v_order.failure_code IS NULL OR v_order.failure_code NOT IN
         ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_PARTIAL_CANCEL', 'PAYAPP_READY_CANCEL_FAILED',
          'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PASS_FULFILLMENT_NOT_RETRYABLE', 'PAYAPP_CANCEL_HANDLING_FAILED') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ACTION_NOT_ALLOWED');
    END IF;
    IF NOT v_is_owner AND NOT (v_cancel_marker AND p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');
    END IF;
    IF p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
       OR p_console_result IS NULL OR p_console_result NOT IN ('cancelled', 'not_cancelled') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_INPUT_INVALID');
    END IF;
    -- 이 주문의 결제가 다른 주문에 잘못 붙은 채 페이앱에서 취소됐으면(B1·n3) 돈은 이미 카드로 돌아갔다 — '취소됨'+콘솔 취소로만 닫는다
    IF EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.reference_mismatch_order_id = v_order.id)
       AND NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
    END IF;
    IF (v_cancel_marker AND p_console_result <> 'cancelled')
       OR ((v_cancel_marker OR p_console_result = 'cancelled') AND p_external_method <> 'provider_admin_cancel')
       OR (NOT v_cancel_marker AND p_console_result = 'not_cancelled' AND p_external_method NOT IN ('bank_transfer', 'payapp_cancel_request')) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_METHOD_MISMATCH');
    END IF;
    -- 기록됐지만 아직 처리되지 않은 표식이 있으면 5-3 이 처리한 뒤에 닫는다(송금과 겹친 이중 환불 방지)
    IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL)
       OR (v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_CANCEL_PENDING');
    END IF;
    UPDATE public.market_pass_orders
       SET status = 'failed', closed_without_grant_at = now(), closed_without_grant_method = p_external_method,
           closed_without_grant_by = p_actor, reconcile_lease_until = NULL
     WHERE id = v_order.id;
    v_after_status := 'failed';
  END IF;

  -- 해소한 주문의 경보를 닫는다(탈퇴 보류 경보는 대표 닫기가 닫는다)
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, ARRAY['PAYMENT_FOR_WITHDRAWN_MEMBER']);
  v_audit_id := public.record_admin_audit(
    p_actor, 'market_pass_order_review', 'market_pass_order', v_order.id::text, v_order.user_id, v_order.expected_amount, v_note,
    jsonb_build_object('action', p_action, 'order_id', v_order.order_id, 'failure_code', v_order.failure_code,
                       'before_status', v_before_status, 'after_status', v_after_status,
                       'mul_no', COALESCE(v_order.mul_no, p_mul_no), 'paid_at', p_paid_at, 'paid_feedback', v_order.paid_feedback_at IS NOT NULL,
                       'external_method', p_external_method, 'console_result', p_console_result,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_order_review_staff', 'warning', '회원권 주문 수동 확인(직원)',
            left(format('%s: %s · 주문 %s · %s원%s / 사유: %s', left(v_actor_login, 120), p_action, v_order.order_id,
                        to_char(v_order.expected_amount, 'FM999,999,999'),
                        CASE WHEN p_action = 'paid_confirmed'
                             THEN format(' · 입력한 mul_no %s 와 결제 시각을 페이앱 콘솔과 대조하세요', COALESCE(v_order.mul_no, p_mul_no, '-'))
                             ELSE '' END,
                        left(v_note, 200)), 1000),
            '/admin/passes', 'market_pass_orders', v_order.id, 'owner', 'pass_order_review:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'after_status', v_after_status, 'user_id', v_order.user_id);
END;
$fn_resolve_market_pass_order_review$;

-- 8-6. 탈퇴 회원 보류 주문 닫기(계획 5-2 — 대표만, 충전 close_withdrawn_member_held_order 3dfe5301… 와 같은 범위·방법별 가드).
CREATE OR REPLACE FUNCTION public.close_withdrawn_member_market_pass_order(p_actor uuid, p_order_uuid uuid, p_external_method text, p_note text, p_operation_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_close_withdrawn_member_market_pass_order$
DECLARE
  v_order public.market_pass_orders%ROWTYPE;
  v_alerts integer;
BEGIN
  IF p_order_uuid IS NULL OR p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'provider_admin_cancel', 'bank_transfer')
     OR NULLIF(btrim(p_note), '') IS NULL OR char_length(p_note) > 1000
     OR NULLIF(btrim(p_operation_key), '') IS NULL OR char_length(p_operation_key) > 200 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_OWNER_ONLY');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓐ 탈퇴 회원 + 늦은 결제 기록
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_order.user_id AND p.withdrawn_at IS NOT NULL)
     OR NOT EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                     WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓑ 이미 닫음(멱등)
  IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
              WHERE e.user_id = v_order.user_id AND e.kind = 'held_order_closed' AND e.ref_id = v_order.id) THEN
    RETURN jsonb_build_object('ok', true, 'closed', true, 'replay', true, 'status', v_order.status);
  END IF;
  -- ⓒ 보류 주문은 부여 전
  IF v_order.grant_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_INVALID');
  END IF;
  -- ⓓ 방법별 상태 가드
  IF p_external_method = 'bank_transfer' THEN
    IF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    END IF;
    IF NOT (v_order.status = 'manual_review'
            AND v_order.failure_code IN ('PAYMENT_FOR_WITHDRAWN_MEMBER', 'PAYAPP_PARTIAL_CANCEL', 'PAYAPP_CANCEL_HANDLING_FAILED')
            AND v_order.cancel_feedback_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
    IF v_order.failure_code IN ('PAYAPP_PARTIAL_CANCEL', 'PAYAPP_CANCEL_HANDLING_FAILED')
       AND (v_order.partial_cancel_feedback_at IS NULL OR v_order.partial_cancel_processed_at IS NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
  ELSE
    IF v_order.cancel_feedback_at IS NULL OR v_order.cancel_processed_at IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    END IF;
    IF NOT (v_order.status = 'failed'
            OR (v_order.status = 'manual_review' AND v_order.failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED')) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    END IF;
  END IF;
  -- ⓔ 닫기
  UPDATE public.market_pass_orders
     SET status = 'failed', closed_without_grant_at = now(), closed_without_grant_method = p_external_method,
         closed_without_grant_by = p_actor, reconcile_lease_until = NULL
   WHERE id = v_order.id;
  INSERT INTO public.withdrawn_member_record_events (user_id, kind, ref_id, details, actor_id)
  VALUES (v_order.user_id, 'held_order_closed', v_order.id,
          jsonb_build_object('method', p_external_method, 'operation_key', p_operation_key, 'before_status', v_order.status,
                             'failure_code', v_order.failure_code, 'product', 'market_pass'), p_actor)
  ON CONFLICT (user_id, kind, ref_id) WHERE ref_id IS NOT NULL AND kind <> 'market_cash_refund' DO NOTHING;
  v_alerts := public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_withdrawn_order_close', 'market_pass_order', v_order.id::text, v_order.user_id,
    v_order.expected_amount, p_note,
    jsonb_build_object('method', p_external_method, 'order_id', v_order.order_id, 'before_status', v_order.status,
                       'failure_code', v_order.failure_code, 'mul_no', v_order.mul_no, 'partial_cancel_amount', v_order.partial_cancel_amount,
                       'alerts_resolved', v_alerts),
    p_operation_key);
  RETURN jsonb_build_object('ok', true, 'closed', true, 'status', 'failed', 'method', p_external_method, 'alertsResolved', v_alerts);
END;
$fn_close_withdrawn_member_market_pass_order$;

-- 9. 취소 통보 처리(계획 5-3 — 충전 process_payapp_cancellation e0f752c7… 와 같은 틀) --------------------------------------------
--   잠금 없이 표식·열린 작업을 읽고 → ① 열린 작업 → ② 주문 → 다시 읽어 바뀌었으면 40001 → ③ → ④. 표식 하나만 처리한다.
--   결과(완료 집합 — 처리기 6-4): already_refunded · double_refund_suspected · cancelled_before_fulfillment · already_quarantined · refund_finalized ·
--     external_cancel_quarantined · partial_cancel_after_cancel · partial_cancel_unpaid · partial_cancel_quarantined · nothing_to_process · cancel_handling_failed
--   marker: 이번 호출이 처리한 표식('cancel'·'partial_cancel'), 처리할 표식이 없으면 NULL(처리기의 두 번째 호출 조건 — 계약 시험 ⑲).
--   경보는 이 함수가 같은 거래에 남긴다(문구 끝 고정 — 11-7). 환불 완료 회원 알림은 보내지 않고 transitioned·user_id 를 돌려준다.
CREATE OR REPLACE FUNCTION public.process_market_pass_cancellation(p_order_uuid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_process_market_pass_cancellation$
DECLARE
  v_open text[] := ARRAY['requested', 'processing', 'retryable_failed', 'manual_required'];
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_marker text;
  v_pre_grant_id uuid;
  v_pre_request_id uuid;
  v_now_request_id uuid;
  v_admin_only boolean;
  v_cancel_key text;
  v_key_free boolean;
  v_held boolean;
  v_result text;
  v_detail jsonb := '{}'::jsonb;
  v_final jsonb;
  v_alert_code text;
  v_alert_severity text;
  v_alert_message text;
  v_error_state text;
  v_error_message text;
BEGIN
  -- 잠금 없이 읽어 처리할 표식과 잠글 행을 정한다
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_ORDER_NOT_FOUND';
  END IF;
  IF v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL THEN
    v_marker := 'cancel';
  ELSIF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
    v_marker := 'partial_cancel';
  ELSE
    RETURN jsonb_build_object('ok', true, 'result', 'nothing_to_process', 'marker', NULL, 'payment_order_id', v_order.id, 'order_id', v_order.order_id);
  END IF;
  v_pre_grant_id := v_order.grant_id;
  IF v_pre_grant_id IS NOT NULL THEN
    SELECT r.id INTO v_pre_request_id FROM public.market_pass_refund_requests r
     WHERE r.grant_id = v_pre_grant_id AND r.status = ANY (v_open);
  END IF;

  BEGIN
    -- ① 열린 작업 → ② 주문 → 다시 읽기
    IF v_pre_request_id IS NOT NULL THEN
      SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = v_pre_request_id FOR UPDATE;
    END IF;
    SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
    IF v_order.grant_id IS NOT NULL THEN
      SELECT r.id INTO v_now_request_id FROM public.market_pass_refund_requests r
       WHERE r.grant_id = v_order.grant_id AND r.status = ANY (v_open);
    END IF;
    IF v_order.grant_id IS DISTINCT FROM v_pre_grant_id
       OR v_now_request_id IS DISTINCT FROM v_pre_request_id
       OR (v_marker = 'cancel' AND v_order.cancel_processed_at IS NOT NULL)
       OR (v_marker = 'partial_cancel' AND (v_order.partial_cancel_processed_at IS NOT NULL
                                            OR (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_processed_at IS NULL))) THEN
      RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'PASS_CANCELLATION_STATE_CHANGED';
    END IF;
    IF v_pre_request_id IS NULL THEN
      v_request := NULL;
    END IF;
    -- ③ → ④
    IF v_order.grant_id IS NOT NULL THEN
      PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_order.user_id::text || ':' || v_order.workspace_subject, 0));
      PERFORM 1 FROM public.market_pass_grants g
       WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
       ORDER BY g.starts_at, g.id
         FOR UPDATE;
      SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_order.grant_id;
    END IF;
    v_admin_only := v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL;
    v_cancel_key := 'payapp-cancel:' || v_order.mul_no;
    v_key_free := v_order.mul_no IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = v_cancel_key);
    v_held := EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                       WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id);

    IF v_marker = 'cancel' THEN
      IF v_order.status = 'refunded' OR v_grant.status = 'refunded' THEN
        -- ① 우리가 낸 환불이 끝난 뒤의 늦은 통보: 계좌로 돌려준 뒤 페이앱도 취소됐으면 이중 환불 의심
        IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                    WHERE r.order_id = v_order.id AND r.status = 'completed'
                      AND r.external_method = 'bank_transfer' AND r.provider_cancel_key IS NULL) THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'bank_transfer_refund');
        ELSE
          v_result := 'already_refunded';
        END IF;
      ELSIF v_order.closed_without_grant_at IS NOT NULL THEN
        -- ② 닫힌 주문: 다시 열지 않는다
        IF v_order.closed_without_grant_method = 'bank_transfer' THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'closed_order_bank_transfer');
        ELSE
          v_result := 'cancelled_before_fulfillment';
        END IF;
      ELSIF v_order.grant_id IS NULL THEN
        -- ③ 부여 전: 주문 failed(탈퇴 보류 주문도 — 돈은 페이앱이 돌려줌). 탈퇴 보류 경보는 대표 닫기가 닫으므로 남긴다.
        UPDATE public.market_pass_orders
           SET status = 'failed', failure_code = 'PAYAPP_CANCELLED_BEFORE_FULFILLMENT', reconcile_lease_until = NULL
         WHERE id = v_order.id;
        PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, ARRAY['PAYMENT_FOR_WITHDRAWN_MEMBER']);
        v_result := 'cancelled_before_fulfillment';
        v_detail := jsonb_build_object('held_order', v_held);
      ELSIF v_request.id IS NOT NULL AND v_request.origin IN ('external_cancel', 'partial_cancel') THEN
        -- ④ 이미 격리됨
        v_result := 'already_quarantined';
        IF v_admin_only THEN
          v_detail := jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified');
        END IF;
      ELSIF v_request.id IS NOT NULL AND v_admin_only THEN
        -- ⑤ 관리자 결제 확인 주문의 회원 요청: 자동 확정하지 않는다(사람이 넣은 mul_no 라 이 취소가 우리 결제인지 검증되지 않음)
        UPDATE public.market_pass_refund_requests
           SET status = 'manual_required', failure_code = 'PAYAPP_CANCEL_ADMIN_CONFIRMED_UNVERIFIED'
         WHERE id = v_request.id;
        UPDATE public.market_pass_grants
           SET status = 'held', status_reason = 'cancel_admin_confirmed_unverified', status_changed_at = now(), status_changed_by = NULL
         WHERE id = v_grant.id AND status IN ('active', 'refund_pending');
        v_result := 'already_quarantined';
        v_detail := jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified', 'request_id', v_request.id);
      ELSIF v_request.id IS NOT NULL THEN
        -- ⑥ 회원 요청(열린 상태 어느 것이든): 전액 확정(대표 처리 전 콘솔 취소 포함)
        v_final := public.finalize_market_pass_refund(v_request.id, v_cancel_key, COALESCE(v_order.cancel_feedback_at, now()), 'feedback');
        v_result := 'refund_finalized';
        v_detail := jsonb_build_object('request_id', v_request.id, 'transitioned', COALESCE((v_final ->> 'transitioned')::boolean, false),
                                       'user_id', v_order.user_id, 'workspace_subject', v_order.workspace_subject,
                                       'subject_label', v_final ->> 'subject_label', 'amount', v_order.expected_amount);
      ELSIF v_grant.status IN ('active', 'held', 'refund_pending', 'revoked') THEN
        -- ⑦ 외부 취소(기간 active·held — 막고 대표 확인) / ⑧ revoked 기간(기간은 그대로)
        IF v_grant.status IN ('active', 'refund_pending') THEN
          UPDATE public.market_pass_grants
             SET status = 'held', status_reason = 'external_cancel', status_changed_at = now(), status_changed_by = NULL
           WHERE id = v_grant.id;
        END IF;
        INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                        provider_cancel_key, provider_cancelled_at, failure_code)
        VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(), 'external_cancel', now(), 'manual_required', v_order.expected_amount,
                CASE WHEN v_key_free THEN v_cancel_key END, v_order.cancel_feedback_at, 'PAYAPP_EXTERNAL_CANCEL');
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_EXTERNAL_CANCEL',
               manual_review_reason = '페이앱에서 회원권 결제가 취소되어 기간을 막고 대표 확인으로 보냈습니다.'
         WHERE id = v_order.id;
        v_result := 'external_cancel_quarantined';
        v_detail := jsonb_build_object('grant_status', v_grant.status);
        IF v_admin_only THEN
          v_detail := v_detail || jsonb_build_object('reason', 'admin_confirmed_mul_no_unverified');
        END IF;
      ELSE
        RAISE EXCEPTION 'PASS_CANCELLATION_UNHANDLED';
      END IF;
      UPDATE public.market_pass_orders SET cancel_processed_at = COALESCE(cancel_processed_at, now()) WHERE id = v_order.id;
    ELSE
      IF v_order.cancel_processed_at IS NOT NULL THEN
        -- ⑨ 승인취소를 이미 처리한 뒤
        v_result := 'partial_cancel_after_cancel';
        v_detail := jsonb_build_object('partial_cancel_amount', v_order.partial_cancel_amount);
      ELSIF v_order.closed_without_grant_at IS NOT NULL THEN
        -- ⑩ 닫힌 주문
        IF v_order.closed_without_grant_method = 'bank_transfer' THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'closed_order_bank_transfer');
        ELSE
          v_result := 'partial_cancel_unpaid';
        END IF;
      ELSIF v_order.grant_id IS NULL THEN
        -- ⑪ 부여 전(탈퇴 보류 주문도 같음 — 닫기는 대표 close_withdrawn_member_market_pass_order(bank_transfer))
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_PARTIAL_CANCEL', reconcile_lease_until = NULL,
               manual_review_reason = '회원권 기간을 만들기 전에 페이앱 결제가 부분취소되었습니다.'
         WHERE id = v_order.id;
        v_result := 'partial_cancel_quarantined';
        v_detail := jsonb_build_object('held_order', v_held, 'partial_cancel_amount', v_order.partial_cancel_amount);
      ELSIF v_order.status = 'refunded' OR v_grant.status = 'refunded' THEN
        -- ⑪ᵃ 이미 환불이 끝난 뒤의 부분취소
        IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                    WHERE r.order_id = v_order.id AND r.status = 'completed'
                      AND r.external_method IN ('bank_transfer', 'payapp_cancel_request') AND r.provider_cancel_key IS NULL) THEN
          v_result := 'double_refund_suspected';
          v_detail := jsonb_build_object('source', 'manual_refund_then_partial_cancel', 'partial_cancel_amount', v_order.partial_cancel_amount);
        ELSE
          v_result := 'already_refunded';
          v_detail := jsonb_build_object('outcome', 'absorbed_by_refund', 'partial_cancel_amount', v_order.partial_cancel_amount);
        END IF;
      ELSIF v_grant.status IN ('active', 'refund_pending', 'held', 'revoked') THEN
        -- ⑪ᵇ revoked 기간 / ⑫ 부여 뒤 살아 있는 기간: 열린 작업이 있으면 그 작업을 수동 처리로, 없으면 부분취소 작업
        IF v_request.id IS NOT NULL THEN
          UPDATE public.market_pass_refund_requests
             SET status = 'manual_required', failure_code = 'PAYAPP_PARTIAL_CANCEL',
                 provider_partial_cancel_amount = COALESCE(provider_partial_cancel_amount, v_order.partial_cancel_amount)
           WHERE id = v_request.id;
        ELSE
          INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                          provider_partial_cancel_amount, failure_code)
          VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(), 'partial_cancel', now(), 'manual_required', v_order.expected_amount,
                  v_order.partial_cancel_amount, 'PAYAPP_PARTIAL_CANCEL');
        END IF;
        IF v_grant.status IN ('active', 'refund_pending') THEN
          UPDATE public.market_pass_grants
             SET status = 'held', status_reason = 'partial_cancel', status_changed_at = now(), status_changed_by = NULL
           WHERE id = v_grant.id;
        END IF;
        UPDATE public.market_pass_orders
           SET status = 'manual_review', failure_code = 'PAYAPP_PARTIAL_CANCEL',
               manual_review_reason = '회원권 결제가 페이앱에서 부분취소되어 기간을 막고 대표 확인으로 보냈습니다.'
         WHERE id = v_order.id;
        v_result := 'partial_cancel_quarantined';
        v_detail := jsonb_build_object('grant_status', v_grant.status, 'partial_cancel_amount', v_order.partial_cancel_amount);
      ELSE
        RAISE EXCEPTION 'PASS_CANCELLATION_UNHANDLED';
      END IF;
      UPDATE public.market_pass_orders SET partial_cancel_processed_at = COALESCE(partial_cancel_processed_at, now()) WHERE id = v_order.id;
    END IF;
  EXCEPTION
    WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_error_state = RETURNED_SQLSTATE, v_error_message = MESSAGE_TEXT;
      -- 재시도 계열은 삼키지 않는다(일시적 경합이 처리 실패로 판매를 끄지 않게 — 충전 282줄)
      IF v_error_state IN ('40001', '40P01', '55P03') THEN
        RAISE;
      END IF;
      v_result := NULL;
  END;

  IF v_result IS NOT NULL THEN
    IF v_order.reference_mismatch_order_id IS NOT NULL THEN
      v_detail := COALESCE(v_detail, '{}'::jsonb) || jsonb_build_object('reference_mismatch_order_id', v_order.reference_mismatch_order_id);
    END IF;
    v_alert_code := CASE
      WHEN v_result = 'double_refund_suspected' THEN 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
      WHEN v_result = 'already_quarantined' AND v_marker = 'cancel' THEN 'PAYAPP_CANCEL_AFTER_QUARANTINE'
      WHEN v_result = 'external_cancel_quarantined' THEN 'PAYAPP_EXTERNAL_CANCEL'
      WHEN v_result = 'partial_cancel_after_cancel' THEN 'PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL'
      WHEN v_result = 'partial_cancel_quarantined' THEN 'PAYAPP_PARTIAL_CANCEL'
      WHEN v_result = 'already_refunded' AND v_marker = 'partial_cancel' THEN 'PAYAPP_PARTIAL_CANCEL_ABSORBED'
    END;
    IF v_alert_code IS NOT NULL THEN
      v_alert_severity := CASE WHEN v_alert_code IN ('PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL', 'PAYAPP_PARTIAL_CANCEL_ABSORBED') THEN 'warning' ELSE 'critical' END;
      v_alert_message := CASE v_alert_code
        WHEN 'PAYAPP_DOUBLE_REFUND_SUSPECTED' THEN '계좌이체로 돌려준 회원권 결제가 페이앱에서도 취소되었습니다(이중 환불 의심).'
        WHEN 'PAYAPP_CANCEL_AFTER_QUARANTINE' THEN
          CASE WHEN v_detail ? 'reference_mismatch_order_id'
            THEN '다른 회원권 주문의 결제가 관리자 결제 확인으로 이 주문에 잘못 붙어 있었고 그 결제가 페이앱에서 취소되었습니다. 격리 해제하지 말고 콘솔 결과 ''취소됨''으로 수동 완료(콘솔 취소)하세요.'
            WHEN v_detail ->> 'reason' = 'admin_confirmed_mul_no_unverified'
            THEN '관리자가 결제 확인한 회원권 결제가 페이앱에서 승인취소되었습니다. 이 사이트 결제의 취소인지 페이앱 콘솔과 먼저 대조하세요.'
            ELSE '확인 중인 회원권 결제가 페이앱에서 승인취소되었습니다. 전액 환불 기준으로 수동 완료하세요.' END
        WHEN 'PAYAPP_EXTERNAL_CANCEL' THEN
          CASE WHEN v_detail ? 'reference_mismatch_order_id'
            THEN '다른 회원권 주문의 결제가 관리자 결제 확인으로 이 주문에 잘못 붙어 있었고 그 결제가 페이앱에서 취소되어 기간을 막았습니다. 격리 해제하지 말고 콘솔 결과 ''취소됨''으로 수동 완료(콘솔 취소)하세요.'
            WHEN v_detail ->> 'reason' = 'admin_confirmed_mul_no_unverified'
            THEN '관리자가 결제 확인한 회원권 결제가 페이앱에서 승인취소되어 기간을 막았습니다. 이 사이트 결제의 취소인지 페이앱 콘솔과 먼저 대조하세요.'
            ELSE '회원권 결제가 페이앱에서 승인취소되어 기간을 막았습니다. 페이앱 콘솔에서 확인한 뒤 수동 완료하세요.' END
        WHEN 'PAYAPP_PARTIAL_CANCEL_AFTER_CANCEL' THEN '승인취소를 처리한 회원권 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.'
        WHEN 'PAYAPP_PARTIAL_CANCEL' THEN '회원권 결제가 페이앱에서 부분취소되었습니다. 남은 금액을 돌려준 뒤 수동으로 닫으세요.'
        WHEN 'PAYAPP_PARTIAL_CANCEL_ABSORBED' THEN '환불이 끝난 회원권 결제에 부분취소가 통보되었습니다. 실제 환불액을 확인하세요.'
      END;
      PERFORM public.market_pass_record_alert(v_alert_code, v_alert_severity, v_alert_message,
        jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                           'source', 'process_market_pass_cancellation', 'marker', v_marker)
        || (COALESCE(v_detail, '{}'::jsonb) - 'request_id' - 'user_id' - 'transitioned' - 'workspace_subject' - 'subject_label' - 'amount'));
    END IF;
    RETURN jsonb_build_object('ok', true, 'result', v_result, 'marker', v_marker, 'payment_order_id', v_order.id,
                              'order_id', v_order.order_id, 'user_id', v_order.user_id) || v_detail;
  END IF;

  -- 처리 중 예외 대체 경로: 같은 잠금 순서로 다시 잡고 기간을 묶고 확인 대기로 보낸 뒤 처리 시각을 남긴다(충전 338-530줄)
  v_request := NULL;
  v_grant := NULL;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid;
  IF v_order.grant_id IS NOT NULL THEN
    SELECT * INTO v_request FROM public.market_pass_refund_requests r
     WHERE r.grant_id = v_order.grant_id AND r.status = ANY (v_open)
       FOR UPDATE;
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF v_order.grant_id IS NOT NULL THEN
    PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_order.user_id::text || ':' || v_order.workspace_subject, 0));
    PERFORM 1 FROM public.market_pass_grants g
     WHERE g.user_id = v_order.user_id AND g.workspace_subject = v_order.workspace_subject
     ORDER BY g.starts_at, g.id
       FOR UPDATE;
    SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_order.grant_id;
  END IF;
  v_held := EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                     WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id);
  v_cancel_key := 'payapp-cancel:' || v_order.mul_no;
  v_key_free := v_order.mul_no IS NOT NULL
    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = v_cancel_key);
  v_alert_code := 'PAYAPP_CANCEL_HANDLING_FAILED';
  v_detail := jsonb_build_object('error_state', v_error_state);

  IF v_order.closed_without_grant_at IS NOT NULL THEN
    -- 닫힌 주문: 상태 그대로(failed), 처리 시각·경보만
    v_detail := v_detail || jsonb_build_object('closed', true);
    IF v_order.closed_without_grant_method = 'bank_transfer' AND v_marker = 'cancel' THEN
      v_alert_code := 'PAYAPP_DOUBLE_REFUND_SUSPECTED';
    END IF;
  ELSIF v_held AND v_order.grant_id IS NULL THEN
    -- 탈퇴 보류 주문: 상태 그대로, 처리 시각·경보만(닫기는 대표 close_withdrawn_member_market_pass_order)
    v_detail := v_detail || jsonb_build_object('held_order', true);
  ELSIF v_grant.id IS NOT NULL AND v_grant.status <> 'refunded' THEN
    IF v_request.id IS NOT NULL THEN
      -- origin 은 바꾸지 않는다(회원 요청은 member_request 그대로)
      UPDATE public.market_pass_refund_requests
         SET status = 'manual_required', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED',
             provider_partial_cancel_amount = CASE WHEN v_marker = 'partial_cancel'
                                                   THEN COALESCE(provider_partial_cancel_amount, v_order.partial_cancel_amount)
                                                   ELSE provider_partial_cancel_amount END
       WHERE id = v_request.id;
    ELSE
      INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, status, refund_amount,
                                                      provider_cancel_key, provider_cancelled_at, provider_partial_cancel_amount, failure_code)
      VALUES (v_order.user_id, v_grant.id, v_order.id, gen_random_uuid(),
              CASE WHEN v_marker = 'cancel' THEN 'external_cancel' ELSE 'partial_cancel' END,
              now(), 'manual_required', v_order.expected_amount,
              CASE WHEN v_marker = 'cancel' AND v_key_free THEN v_cancel_key END,
              CASE WHEN v_marker = 'cancel' THEN v_order.cancel_feedback_at END,
              CASE WHEN v_marker = 'partial_cancel' THEN v_order.partial_cancel_amount END,
              'PAYAPP_CANCEL_HANDLING_FAILED');
    END IF;
    UPDATE public.market_pass_grants
       SET status = 'held', status_reason = 'cancel_handling_failed', status_changed_at = now(), status_changed_by = NULL
     WHERE id = v_grant.id AND status IN ('active', 'refund_pending');
    IF v_order.status <> 'refunded' THEN
      UPDATE public.market_pass_orders
         SET status = 'manual_review', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED',
             manual_review_reason = left(format('페이앱 취소 통보를 자동으로 처리하지 못했습니다(%s): %s', v_error_state, v_error_message), 500)
       WHERE id = v_order.id;
    END IF;
  ELSIF v_grant.id IS NOT NULL THEN
    -- 기간이 refunded(주문도 refunded): 바꾸지 않는다
    v_detail := v_detail || jsonb_build_object('grant_status', 'refunded');
  ELSIF v_order.status NOT IN ('failed', 'refunded') THEN
    UPDATE public.market_pass_orders
       SET status = 'manual_review', failure_code = 'PAYAPP_CANCEL_HANDLING_FAILED', reconcile_lease_until = NULL,
           manual_review_reason = left(format('페이앱 취소 통보를 자동으로 처리하지 못했습니다(%s): %s', v_error_state, v_error_message), 500)
     WHERE id = v_order.id;
  END IF;
  UPDATE public.market_pass_orders
     SET cancel_processed_at = CASE WHEN v_marker = 'cancel' THEN COALESCE(cancel_processed_at, now()) ELSE cancel_processed_at END,
         partial_cancel_processed_at = CASE WHEN v_marker = 'partial_cancel' THEN COALESCE(partial_cancel_processed_at, now()) ELSE partial_cancel_processed_at END
   WHERE id = v_order.id;
  PERFORM public.market_pass_record_alert(v_alert_code, 'critical',
    CASE WHEN v_alert_code = 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
         THEN '계좌이체로 돌려주고 닫은 회원권 주문이 페이앱에서도 취소되었습니다(이중 환불 의심).'
         ELSE '회원권 취소 처리에 실패해 기간을 묶고 확인 대기로 보냈습니다.' END,
    jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'source', 'process_market_pass_cancellation', 'marker', v_marker) || v_detail);
  RETURN jsonb_build_object('ok', true, 'result', 'cancel_handling_failed', 'marker', v_marker, 'payment_order_id', v_order.id,
                            'order_id', v_order.order_id) || v_detail;
END;
$fn_process_market_pass_cancellation$;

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

-- 11-6. 대표 [재처리](retryable_failed 만). 취소 성공 기록이 있으면 페이앱에 다시 보내지 않고 finalize_only(R19).
--   방어 재확인이 거짓이면 거절만 하지 않고 manual_required(PASS_REFUND_RECHECK_FAILED) + critical(5판). 기한은 다시 보지 않는다.
CREATE OR REPLACE FUNCTION public.retry_market_pass_refund(p_actor uuid, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_retry_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_downloads integer;
BEGIN
  IF p_request_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.origin <> 'member_request' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status <> 'retryable_failed' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RETRY_NOT_PENDING', 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  -- 취소 성공 기록이 있으면 finalize 만(처리기가 finalize_market_pass_refund 를 부른다)
  IF v_request.provider_cancel_succeeded_at IS NOT NULL THEN
    PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_retry', 'market_pass_refund_request', v_request.id::text,
      v_request.user_id, v_request.refund_amount, NULL, jsonb_build_object('mode', 'finalize_only', 'order_id', v_order.order_id), NULL);
    RETURN jsonb_build_object('ok', true, 'finalize_only', true, 'request_id', v_request.id,
                              'cancel_key', COALESCE(v_request.provider_cancel_key, 'payapp-cancel:' || v_order.mul_no),
                              'cancelled_at', COALESCE(v_request.provider_cancelled_at, v_request.provider_cancel_succeeded_at));
  END IF;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_PROVIDER_CANCELLED');
  END IF;
  -- 다음 문장에서 그 기간 다운로드 수(기간은 refund_pending 이라 늘 0 이지만 방어)
  SELECT count(*)::integer INTO v_downloads FROM public.market_download_events e
   WHERE e.pass_grant_id = v_request.grant_id AND e.event_target_type = 'pass_file';
  IF v_grant.status <> 'refund_pending' OR v_order.status <> 'completed' OR v_order.mul_no IS NULL
     OR v_order.paid_feedback_at IS NULL OR v_downloads > 0 THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'manual_required', failure_code = 'PASS_REFUND_RECHECK_FAILED', retryable = false
     WHERE id = v_request.id;
    PERFORM public.market_pass_record_alert('PASS_REFUND_RECHECK_FAILED', 'critical',
      '회원권 환불 재처리의 다시 확인이 맞지 않아 수동 확인으로 보냈습니다. 페이앱 콘솔을 확인한 뒤 수동 완료하세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id,
                         'grant_status', v_grant.status, 'order_status', v_order.status, 'download_count', v_downloads));
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RECHECK_FAILED');
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'processing', last_attempt_at = now(), failure_code = NULL, retryable = NULL
   WHERE id = v_request.id;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_retry', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, NULL, jsonb_build_object('mode', 'provider_cancel', 'order_id', v_order.order_id), NULL);
  RETURN jsonb_build_object('ok', true, 'finalize_only', false, 'request_id', v_request.id, 'mul_no', v_order.mul_no, 'amount', v_request.refund_amount);
END;
$fn_retry_market_pass_refund$;

-- 11-7. 페이앱 전취소 '성공' 응답 기록(처리기가 finalize 전에 별도 짧은 거래로). processing 또는 시도한 적 있는 retryable_failed·manual_required 만.
--   이미 completed(그 사이 대표 수동 완료)면 기록하지 않고, 계좌이체·취소 요청으로 닫혔으면 이중 환불 의심 경보(5판).
CREATE OR REPLACE FUNCTION public.record_market_pass_refund_provider_cancel(p_request_id uuid, p_cancel_key text, p_cancelled_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_market_pass_refund_provider_cancel$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_key_free boolean;
BEGIN
  IF p_request_id IS NULL OR p_cancel_key IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_order.mul_no IS NULL OR p_cancel_key <> 'payapp-cancel:' || v_order.mul_no THEN
    RAISE EXCEPTION 'PASS_REFUND_CANCEL_KEY_MISMATCH';
  END IF;
  IF v_request.status = 'completed' THEN
    IF v_request.external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
      PERFORM public.market_pass_record_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '수동으로 환불을 끝낸 회원권 결제에 페이앱 전취소 성공 응답이 왔습니다(이중 환불 의심).',
        jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id,
                           'source', 'record_market_pass_refund_provider_cancel'));
      RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', 'completed', 'double_refund_suspected', true);
    END IF;
    RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', 'completed');
  END IF;
  IF NOT (v_request.status = 'processing'
          OR (v_request.last_attempt_at IS NOT NULL AND v_request.status IN ('retryable_failed', 'manual_required'))) THEN
    RETURN jsonb_build_object('ok', true, 'recorded', false, 'status', v_request.status);
  END IF;
  v_key_free := NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = p_cancel_key AND r.id <> v_request.id);
  UPDATE public.market_pass_refund_requests
     SET provider_cancel_succeeded_at = COALESCE(provider_cancel_succeeded_at, now()),
         provider_cancel_key = CASE WHEN provider_cancel_key IS NULL AND v_key_free THEN p_cancel_key ELSE provider_cancel_key END,
         provider_cancelled_at = COALESCE(provider_cancelled_at, p_cancelled_at, now())
   WHERE id = v_request.id;
  RETURN jsonb_build_object('ok', true, 'recorded', true, 'status', v_request.status);
END;
$fn_record_market_pass_refund_provider_cancel$;

-- 11-8. 환불 확정(처리기·재처리·통보 ⑥·대사). 받는 작업 상태 = 열린 상태 전체(requested·processing·retryable_failed·manual_required), origin member_request.
--   취소키 = 'payapp-cancel:'||주문 mul_no, 관리자 결제 확인 주문 아님, 취소 증거(성공 기록 또는 통보 경로의 해제 안 된 승인취소 표식),
--   주문 completed·manual_review, 기간 refund_pending·held. 아니면 RAISE. 이미 completed 면 멱등(계좌·취소 요청 수동 완료였으면 이중 환불 의심).
CREATE OR REPLACE FUNCTION public.finalize_market_pass_refund(p_request_id uuid, p_cancel_key text, p_cancelled_at timestamp with time zone, p_via text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_finalize_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_key_free boolean;
  v_label text;
BEGIN
  IF p_request_id IS NULL OR p_cancel_key IS NULL OR p_via IS NULL OR p_via NOT IN ('processor', 'feedback') THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  IF v_request.status = 'completed' THEN
    IF v_request.external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
      PERFORM public.market_pass_record_alert('PAYAPP_DOUBLE_REFUND_SUSPECTED', 'critical',
        '수동으로 환불을 끝낸 회원권 결제에 페이앱 취소가 확정되었습니다(이중 환불 의심).',
        jsonb_build_object('payment_order_id', v_request.order_id, 'request_id', v_request.id, 'source', 'finalize_market_pass_refund'));
      RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'double_refund_suspected', true, 'user_id', v_request.user_id);
    END IF;
    RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'user_id', v_request.user_id);
  END IF;
  IF v_request.status NOT IN ('requested', 'processing', 'retryable_failed', 'manual_required') OR v_request.origin <> 'member_request' THEN
    RAISE EXCEPTION 'PASS_REFUND_NOT_FINALIZABLE';
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_order.mul_no IS NULL OR p_cancel_key <> 'payapp-cancel:' || v_order.mul_no THEN
    RAISE EXCEPTION 'PASS_REFUND_CANCEL_KEY_MISMATCH';
  END IF;
  IF v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_REFUND_ADMIN_CONFIRMED_ONLY';
  END IF;
  IF NOT (v_request.provider_cancel_succeeded_at IS NOT NULL
          OR (p_via = 'feedback' AND v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)) THEN
    RAISE EXCEPTION 'PASS_REFUND_NO_CANCEL_EVIDENCE';
  END IF;
  IF v_order.status NOT IN ('completed', 'manual_review') THEN
    RAISE EXCEPTION 'PASS_REFUND_ORDER_STATE_INVALID';
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  IF v_grant.status NOT IN ('refund_pending', 'held') THEN
    RAISE EXCEPTION 'PASS_REFUND_GRANT_STATE_INVALID';
  END IF;
  v_key_free := NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r WHERE r.provider_cancel_key = p_cancel_key AND r.id <> v_request.id);
  UPDATE public.market_pass_refund_requests
     SET status = 'completed', completed_at = now(),
         provider_cancel_key = CASE WHEN provider_cancel_key IS NULL AND v_key_free THEN p_cancel_key ELSE provider_cancel_key END,
         provider_cancelled_at = COALESCE(provider_cancelled_at, p_cancelled_at, now()),
         failure_code = NULL
   WHERE id = v_request.id;
  UPDATE public.market_pass_grants
     SET status = 'refunded', status_reason = 'refund_finalized_' || p_via, status_changed_at = now(), status_changed_by = NULL
   WHERE id = v_grant.id;
  PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  UPDATE public.market_pass_orders
     SET status = 'refunded',
         cancel_processed_at = CASE WHEN p_via = 'feedback' AND cancel_feedback_at IS NOT NULL THEN COALESCE(cancel_processed_at, now()) ELSE cancel_processed_at END,
         reconcile_lease_until = NULL
   WHERE id = v_order.id;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  SELECT p.subject_label INTO v_label FROM public.market_pass_products p WHERE p.id = v_grant.product_id;
  RETURN jsonb_build_object('ok', true, 'transitioned', true, 'already_completed', false, 'user_id', v_request.user_id,
                            'request_id', v_request.id, 'workspace_subject', v_grant.workspace_subject, 'subject_label', v_label,
                            'amount', v_request.refund_amount);
END;
$fn_finalize_market_pass_refund$;

-- 11-9. 페이앱 전취소 실패 기록(processing 일 때만). 성공 기록이 있으면 retryable_failed(PASS_REFUND_FINALIZE_PENDING).
--   재시도 불가(state=0)는 먼저 승인취소 표식·처리 안 된 취소 통보(payapp:<mul_no>:9·:64)를 다시 본다 — 있으면 실패로 기록하지 않는다.
CREATE OR REPLACE FUNCTION public.fail_market_pass_refund(p_request_id uuid, p_code text, p_retryable boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_fail_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_code text := left(COALESCE(NULLIF(btrim(p_code), ''), 'PAYAPP_CANCEL_FAILED'), 80);
BEGIN
  IF p_request_id IS NULL OR p_retryable IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_REFUND_REQUEST_NOT_FOUND';
  END IF;
  IF v_request.status <> 'processing' THEN
    RETURN jsonb_build_object('ok', true, 'changed', false, 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF v_request.provider_cancel_succeeded_at IS NOT NULL THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'retryable_failed', failure_code = 'PASS_REFUND_FINALIZE_PENDING', retryable = true
     WHERE id = v_request.id;
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'retryable_failed', 'code', 'PASS_REFUND_FINALIZE_PENDING');
  END IF;
  IF p_retryable THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'retryable_failed', failure_code = v_code, retryable = true
     WHERE id = v_request.id;
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'retryable_failed');
  END IF;
  -- 이미 페이앱에서 취소됨: 해제 안 된 승인취소 표식이 있거나, 그 mul_no 의 승인취소 통보가 아직 처리되지 않았음(pending·failed — 재통보·5-3 이 확정)
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
     OR (v_order.mul_no IS NOT NULL AND EXISTS (SELECT 1 FROM public.payment_webhook_events w
                                                 WHERE w.transmission_id IN ('payapp:' || v_order.mul_no || ':9', 'payapp:' || v_order.mul_no || ':64')
                                                   AND w.processing_status NOT IN ('completed', 'ignored'))) THEN
    RETURN jsonb_build_object('ok', true, 'changed', false, 'status', 'cancel_feedback_pending');
  END IF;
  -- 그 mul_no 의 승인취소 통보가 검증 실패로 무시(ignored)됐으면: 페이앱에서는 취소됐을 수 있으므로 대표가 콘솔을 확인하도록 사유를 남긴다
  IF v_order.mul_no IS NOT NULL AND EXISTS (SELECT 1 FROM public.payment_webhook_events w
                                             WHERE w.transmission_id IN ('payapp:' || v_order.mul_no || ':9', 'payapp:' || v_order.mul_no || ':64')
                                               AND w.processing_status = 'ignored') THEN
    UPDATE public.market_pass_refund_requests
       SET status = 'manual_required', failure_code = 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED', retryable = false
     WHERE id = v_request.id;
    PERFORM public.market_pass_record_alert('PASS_REFUND_CANCEL_FEEDBACK_IGNORED', 'critical',
      '회원권 환불의 페이앱 취소가 거절됐는데 같은 결제의 승인취소 통보가 무시된 기록이 있습니다. 페이앱 콘솔에서 취소 여부를 확인한 뒤 수동 완료하세요.',
      jsonb_build_object('payment_order_id', v_order.id, 'order_id', v_order.order_id, 'request_id', v_request.id, 'provider_code', v_code));
    RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'manual_required', 'code', 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED');
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'manual_required', failure_code = v_code, retryable = false
   WHERE id = v_request.id;
  RETURN jsonb_build_object('ok', true, 'changed', true, 'status', 'manual_required');
END;
$fn_fail_market_pass_refund$;

-- 11-10. 대사 전용: 10분 넘게 processing 인 작업을 retryable_failed 로만 돌린다(페이앱 취소를 다시 보내지 않음 — 6-8). 경보도 같은 거래에.
CREATE OR REPLACE FUNCTION public.requeue_stuck_market_pass_refund(p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_requeue_stuck_market_pass_refund$
DECLARE
  v_request public.market_pass_refund_requests%ROWTYPE;
BEGIN
  IF p_request_id IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_request.status <> 'processing' OR v_request.last_attempt_at IS NULL OR v_request.last_attempt_at > now() - interval '10 minutes' THEN
    RETURN jsonb_build_object('changed', false, 'status', v_request.status);
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'retryable_failed', failure_code = 'PASS_REFUND_PROCESSING_STUCK', retryable = true
   WHERE id = v_request.id;
  PERFORM public.market_pass_record_alert('PASS_REFUND_PROCESSING_STUCK', 'warning',
    '회원권 환불이 10분 넘게 처리 중이라 재처리 대기로 돌렸습니다. 페이앱 관리자에서 취소 여부를 확인한 뒤 [재처리]하세요.',
    jsonb_build_object('payment_order_id', v_request.order_id, 'request_id', v_request.id, 'source', 'requeue_stuck_market_pass_refund'));
  RETURN jsonb_build_object('changed', true, 'status', 'retryable_failed');
END;
$fn_requeue_stuck_market_pass_refund$;

-- 11-11. 대표 수동 완료(manual_required, 그리고 retryable_failed 는 '취소됨' + provider_admin_cancel 만). 콘솔 결과 필수 —
--   ⓐ 해제 안 된 승인취소 표식·취소 성공 기록이 있으면 '취소됨'+provider_admin_cancel 만 ⓑ '취소됨'이면 provider_admin_cancel 만
--   ⓒ '취소 안 됨'이면 계좌이체·페이앱 취소 요청만. 회원 요청이 10분 안에 페이앱을 시도했으면 계좌이체·취소 요청 거절(진행 중 전취소와의 경쟁).
CREATE OR REPLACE FUNCTION public.complete_manual_market_pass_refund(p_actor uuid, p_request_id uuid, p_external_method text, p_amount integer, p_note text, p_console_result text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_complete_manual_market_pass_refund$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_grant public.market_pass_grants%ROWTYPE;
  v_cancelled_evidence boolean;
  v_label text;
BEGIN
  IF p_request_id IS NULL OR p_external_method IS NULL OR p_external_method NOT IN ('payapp_cancel_request', 'bank_transfer', 'provider_admin_cancel')
     OR p_console_result IS NULL OR p_console_result NOT IN ('cancelled', 'not_cancelled')
     OR p_amount IS NULL OR v_note IS NULL OR char_length(v_note) > 1000 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_OWNER_ONLY');
  END IF;
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_REQUEST_INVALID');
  END IF;
  IF v_request.status = 'completed' THEN
    RETURN jsonb_build_object('ok', true, 'transitioned', false, 'already_completed', true, 'user_id', v_request.user_id);
  END IF;
  IF v_request.status = 'retryable_failed' THEN
    IF NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_RETRY_PENDING');
    END IF;
  ELSIF v_request.status <> 'manual_required' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_MANUAL_NOT_ALLOWED', 'status', v_request.status);
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;
  IF p_amount <> v_order.expected_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_AMOUNT_MISMATCH');
  END IF;
  -- 진행 중 전취소와의 경쟁 막기(대사 requeue 기준과 같은 10분)
  IF v_request.origin = 'member_request' AND v_request.last_attempt_at IS NOT NULL AND v_request.last_attempt_at > now() - interval '10 minutes'
     AND p_external_method IN ('bank_transfer', 'payapp_cancel_request') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_CANCEL_IN_FLIGHT');
  END IF;
  v_cancelled_evidence := (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL)
                          OR v_request.provider_cancel_succeeded_at IS NOT NULL;
  IF v_cancelled_evidence AND NOT (p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_ALREADY_PROVIDER_CANCELLED');
  END IF;
  IF (p_console_result = 'cancelled' AND p_external_method <> 'provider_admin_cancel')
     OR (p_console_result = 'not_cancelled' AND p_external_method NOT IN ('bank_transfer', 'payapp_cancel_request')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_METHOD_MISMATCH');
  END IF;
  -- 기록됐지만 아직 처리되지 않은 부분취소 표식이 있으면 5-3 이 처리한 뒤에(송금과 겹친 이중 환불 방지)
  IF v_order.partial_cancel_feedback_at IS NOT NULL AND v_order.partial_cancel_processed_at IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_CANCEL_PENDING');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = v_request.grant_id;
  IF v_grant.status NOT IN ('held', 'refund_pending', 'revoked') OR v_order.status NOT IN ('completed', 'manual_review') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REFUND_GRANT_STATE_INVALID', 'grant_status', v_grant.status, 'order_status', v_order.status);
  END IF;
  UPDATE public.market_pass_refund_requests
     SET status = 'completed', completed_at = now(), external_method = p_external_method, console_result = p_console_result,
         console_checked_at = now(), console_checked_by = p_actor, resolved_by = p_actor, resolved_note = v_note
   WHERE id = v_request.id;
  IF v_grant.status IN ('held', 'refund_pending') THEN
    UPDATE public.market_pass_grants
       SET status = 'refunded', status_reason = 'refund_manual_complete', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  END IF;
  UPDATE public.market_pass_orders SET status = 'refunded', reconcile_lease_until = NULL WHERE id = v_order.id;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  -- B1: 다른 주문(B)의 결제가 이 주문에 잘못 붙은 채 취소된 경우, 이 주문을 닫으면 B 쪽 경보도 닫는다(재검토 p1 — B 의 닫기 가드는 열로 계속 남는다)
  IF v_order.reference_mismatch_order_id IS NOT NULL THEN
    PERFORM public.market_pass_resolve_order_alerts(v_order.reference_mismatch_order_id, ARRAY['PASS_REFERENCE_MISMATCH_CANCEL'], NULL);
  END IF;
  PERFORM public.record_admin_audit(p_actor, 'market_pass_refund_manual_complete', 'market_pass_refund_request', v_request.id::text,
    v_request.user_id, v_request.refund_amount, v_note,
    jsonb_build_object('origin', v_request.origin, 'external_method', p_external_method, 'console_result', p_console_result,
                       'console_checked_at', now(), 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'before_status', v_request.status, 'grant_status', v_grant.status,
                       'provider_partial_cancel_amount', v_request.provider_partial_cancel_amount),
    NULL);
  SELECT p.subject_label INTO v_label FROM public.market_pass_products p WHERE p.id = v_grant.product_id;
  RETURN jsonb_build_object('ok', true, 'transitioned', true, 'user_id', v_request.user_id, 'request_id', v_request.id,
                            'workspace_subject', v_grant.workspace_subject, 'subject_label', v_label, 'amount', v_request.refund_amount);
END;
$fn_complete_manual_market_pass_refund$;

-- 12. 관리자 기간 조정(계획 5-6 — 모두 대표만) --------------------------------------------------------------------
-- 12-1. 회수(Q31 — 돈을 돌려주지 않고 active 기간을 revoked). ② 주문(표식 판정 근거) → ③ → ④ → 다음 문장에서 열린 작업 검사. 뒤 기간 앞당김.
CREATE OR REPLACE FUNCTION public.admin_revoke_market_pass(p_actor uuid, p_grant_id uuid, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_revoke_market_pass$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_elig jsonb;
BEGIN
  IF p_grant_id IS NULL OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_OWNER_ONLY');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_GRANT_NOT_FOUND');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_PROVIDER_CANCELLED');
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
              WHERE r.grant_id = v_grant.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_REQUEST_OPEN');
  END IF;
  IF v_grant.status <> 'active' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVOKE_NOT_ACTIVE', 'status', v_grant.status);
  END IF;
  -- 회수 전 환불 판정(기록용 — 화면은 먼저 같은 판정으로 경고를 띄운다)
  v_elig := public.get_market_pass_refund_eligibility(v_grant.id, now(), NULL);
  UPDATE public.market_pass_grants
     SET status = 'revoked', status_reason = 'admin_revoked', status_changed_at = now(), status_changed_by = p_actor
   WHERE id = v_grant.id;
  PERFORM public.market_pass_rechain(v_grant.user_id, v_grant.workspace_subject);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_admin_revoke', 'market_pass_grant', v_grant.id::text, v_grant.user_id,
    v_order.expected_amount, v_reason,
    jsonb_build_object('order_id', v_order.order_id, 'workspace_subject', v_grant.workspace_subject, 'starts_at', v_grant.starts_at,
                       'ends_at', v_grant.ends_at, 'refund_eligible_at_revoke', (v_elig ->> 'eligible')::boolean,
                       'refund_code_at_revoke', v_elig ->> 'code', 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'grant_id', v_grant.id, 'refund_eligible_at_revoke', (v_elig ->> 'eligible')::boolean);
END;
$fn_admin_revoke_market_pass$;

-- 12-2. 격리 해제(대표만 — 관리자 결제 확인 주문에 온 승인취소가 '이 결제 것이 아님'을 콘솔로 확인했을 때만). ① 열린 작업 → ② 주문 → ③ → ④.
--   첫째: 열린 작업이 external_cancel 하나 → 작업 dismissed·기간 held→active·주문 manual_review→completed·표식 해제.
--   둘째(8판): 열린 작업이 5-3 ⑤ 로 묶인 회원 요청 하나(manual_required) → 표식 해제·기간 held→refund_pending(작업 상태는 그대로).
CREATE OR REPLACE FUNCTION public.release_market_pass_hold(p_actor uuid, p_grant_id uuid, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_release_market_pass_hold$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_grant public.market_pass_grants%ROWTYPE;
  v_order public.market_pass_orders%ROWTYPE;
  v_request public.market_pass_refund_requests%ROWTYPE;
  v_pre_request_id uuid;
  v_open_count integer;
  v_case text;
BEGIN
  IF p_grant_id IS NULL OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_OWNER_ONLY');
  END IF;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  SELECT r.id INTO v_pre_request_id FROM public.market_pass_refund_requests r
   WHERE r.grant_id = p_grant_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  IF v_pre_request_id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  -- ① → ② → ③ → ④
  SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = v_pre_request_id FOR UPDATE;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;
  PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || v_grant.user_id::text || ':' || v_grant.workspace_subject, 0));
  PERFORM 1 FROM public.market_pass_grants g
   WHERE g.user_id = v_grant.user_id AND g.workspace_subject = v_grant.workspace_subject
   ORDER BY g.starts_at, g.id
     FOR UPDATE;
  SELECT * INTO v_grant FROM public.market_pass_grants WHERE id = p_grant_id;
  SELECT count(*)::integer INTO v_open_count FROM public.market_pass_refund_requests r
   WHERE r.grant_id = p_grant_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  -- 다른 주문의 결제가 잘못 붙은 채 취소된 주문(B1·n2): 그 취소는 이 주문 결제번호의 것이 맞다 — 해제하면 돈 없이 기간이 살아난다
  IF v_order.reference_mismatch_order_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_REFERENCE_MISMATCH');
  END IF;
  IF v_grant.status <> 'held' OR v_open_count <> 1 OR v_request.status <> 'manual_required'
     OR NOT (v_order.paid_feedback_at IS NULL AND v_order.admin_paid_confirmed_at IS NOT NULL)
     OR v_order.cancel_feedback_at IS NULL OR v_order.cancel_marker_dismissed_at IS NOT NULL OR v_order.cancel_processed_at IS NULL
     OR v_order.partial_cancel_feedback_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  IF v_request.origin = 'external_cancel' THEN
    v_case := 'external_cancel';
    UPDATE public.market_pass_refund_requests
       SET status = 'dismissed', resolved_by = p_actor, resolved_note = v_reason
     WHERE id = v_request.id;
    UPDATE public.market_pass_grants
       SET status = 'active', status_reason = 'hold_released', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    UPDATE public.market_pass_orders
       SET cancel_marker_dismissed_at = now(), cancel_marker_dismissed_by = p_actor,
           status = CASE WHEN status = 'manual_review' THEN 'completed' ELSE status END,
           failure_code = CASE WHEN status = 'manual_review' THEN NULL ELSE failure_code END,
           manual_review_reason = CASE WHEN status = 'manual_review' THEN NULL ELSE manual_review_reason END
     WHERE id = v_order.id;
  ELSIF v_request.origin = 'member_request' THEN
    v_case := 'member_request';
    UPDATE public.market_pass_refund_requests SET resolved_note = v_reason WHERE id = v_request.id;
    PERFORM set_config('market_pass.hold_release', 'on', true);
    UPDATE public.market_pass_grants
       SET status = 'refund_pending', status_reason = 'hold_released_request_open', status_changed_at = now(), status_changed_by = p_actor
     WHERE id = v_grant.id;
    PERFORM set_config('market_pass.hold_release', 'off', true);
    UPDATE public.market_pass_orders
       SET cancel_marker_dismissed_at = now(), cancel_marker_dismissed_by = p_actor
     WHERE id = v_order.id;
  ELSE
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
  END IF;
  PERFORM public.market_pass_resolve_order_alerts(v_order.id, NULL, NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_hold_release', 'market_pass_grant', v_grant.id::text, v_grant.user_id,
    v_order.expected_amount, v_reason,
    jsonb_build_object('case', v_case, 'request_id', v_request.id, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'cancel_feedback_at', v_order.cancel_feedback_at, 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'case', v_case, 'grant_id', v_grant.id,
                            'grant_status', CASE WHEN v_case = 'external_cancel' THEN 'active' ELSE 'refund_pending' END);
END;
$fn_release_market_pass_hold$;

-- 12-3. [취소 요청 확인](7판 — 점검 ⓔ 출구, 대표만). '페이앱 취소 요청'·'콘솔 취소'로 닫았는데 승인취소 통보가 없는 주문에 콘솔 확인 기록만 남긴다.
--   돈·기간·주문 상태는 바꾸지 않는다. 시간 기준(7일·24시간)은 경보에만 쓴다(8판).
CREATE OR REPLACE FUNCTION public.confirm_market_pass_cancel_request(p_actor uuid, p_order_uuid uuid, p_note text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_confirm_market_pass_cancel_request$
DECLARE
  v_note text := NULLIF(btrim(p_note), '');
  v_order public.market_pass_orders%ROWTYPE;
  v_method text;
  v_closed_at timestamptz;
  v_alerts integer;
BEGIN
  IF p_order_uuid IS NULL OR v_note IS NULL OR char_length(v_note) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_OWNER_ONLY');
  END IF;
  SELECT * INTO v_order FROM public.market_pass_orders WHERE id = p_order_uuid FOR UPDATE;
  IF NOT FOUND OR v_order.cancel_request_confirmed_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
  END IF;
  IF v_order.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel') AND v_order.cancel_feedback_at IS NULL THEN
    v_method := v_order.closed_without_grant_method;
    v_closed_at := v_order.closed_without_grant_at;
  ELSE
    SELECT r.external_method, r.completed_at INTO v_method, v_closed_at
      FROM public.market_pass_refund_requests r
     WHERE r.order_id = v_order.id AND r.status = 'completed'
       AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel') AND r.provider_cancel_succeeded_at IS NULL
     ORDER BY r.completed_at DESC
     LIMIT 1;
    IF v_method IS NULL OR NOT (v_order.cancel_feedback_at IS NULL OR v_order.cancel_marker_dismissed_at IS NOT NULL) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
    END IF;
  END IF;
  UPDATE public.market_pass_orders
     SET cancel_request_confirmed_at = now(), cancel_request_confirmed_by = p_actor
   WHERE id = v_order.id;
  v_alerts := public.market_pass_resolve_order_alerts(v_order.id, ARRAY['PASS_CANCEL_REQUEST_UNCONFIRMED'], NULL);
  PERFORM public.record_admin_audit(p_actor, 'market_pass_cancel_request_confirm', 'market_pass_order', v_order.id::text, v_order.user_id,
    v_order.expected_amount, v_note,
    jsonb_build_object('closed_method', v_method, 'closed_at', v_closed_at, 'order_id', v_order.order_id, 'mul_no', v_order.mul_no,
                       'alerts_resolved', v_alerts, 'request', p_request_meta),
    NULL);
  RETURN jsonb_build_object('ok', true, 'closed_method', v_method, 'alertsResolved', v_alerts);
END;
$fn_confirm_market_pass_cancel_request$;

-- 13. 만료 알림(계획 5-7·9절) -----------------------------------------------------------------------------------
-- 13-1. 보낼 알림 고르기. 회원·과목별로 지금 active 기간부터 빈틈 없이 이어진 active 기간의 끝 E 에 대해, 설정 일수 d 마다 now() < E <= now()+d.
--   산 직후(이어진 기간 중 가장 늦게 만든 기간의 created_at 이 E-d 보다 뒤)는 보내지 않고 skipped. 여러 d 가 걸리면 가장 작은 d 만 보내고 큰 d 는 skipped.
--   탈퇴·탈퇴 대기·관리자 계정 제외. 30분 넘게 잡고 안 보낸 행도 다시 돌려준다. 메일은 emailEnabled 일 때만, 사이트 알림을 보낸 행의 실패 3회 미만.
CREATE OR REPLACE FUNCTION public.claim_market_pass_reminders(p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_pass_reminders$
DECLARE
  v_policy jsonb := public.market_pass_policy_value();
  v_days integer[];
  v_email boolean;
  v_rows jsonb := '[]'::jsonb;
  v_count integer := 0;
  r record;
  v_id uuid;
BEGIN
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT array_agg((e #>> '{}')::integer ORDER BY (e #>> '{}')::integer) INTO v_days
    FROM jsonb_array_elements(v_policy -> 'reminderDaysBefore') e;
  v_email := (v_policy ->> 'emailEnabled')::boolean;

  -- 새로 고를 것(사이트): 이어진 만료 시각·일수 후보를 계산해 넣는다(ON CONFLICT 로 한 번만)
  IF v_days IS NOT NULL THEN
    FOR r IN
      WITH RECURSIVE chain AS (
        SELECT g.user_id, g.workspace_subject, g.ends_at, g.created_at AS last_created
          FROM public.market_pass_grants g
         WHERE g.status = 'active' AND g.starts_at <= now() AND g.ends_at > now()
        UNION ALL
        SELECT c.user_id, c.workspace_subject, g.ends_at, GREATEST(c.last_created, g.created_at)
          FROM chain c
          JOIN public.market_pass_grants g
            ON g.user_id = c.user_id AND g.workspace_subject = c.workspace_subject AND g.status = 'active' AND g.starts_at = c.ends_at
      ), ends AS (
        SELECT DISTINCT ON (c.user_id, c.workspace_subject) c.user_id, c.workspace_subject, c.ends_at AS expires_at, c.last_created
          FROM chain c
         ORDER BY c.user_id, c.workspace_subject, c.ends_at DESC
      ), cand AS (
        SELECT e.user_id, e.workspace_subject, e.expires_at, d AS days_before,
               e.last_created > e.expires_at - make_interval(days => d) AS bought_late,
               min(d) FILTER (WHERE e.last_created <= e.expires_at - make_interval(days => d))
                 OVER (PARTITION BY e.user_id, e.workspace_subject) AS send_d
          FROM ends e
          CROSS JOIN unnest(v_days) AS d
         WHERE e.expires_at <= now() + make_interval(days => d)
           AND EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = e.user_id AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE)
           AND NOT EXISTS (SELECT 1 FROM public.member_withdrawal_requests w WHERE w.user_id = e.user_id AND w.status = 'pending')
      )
      SELECT c.* FROM cand c
       WHERE NOT EXISTS (SELECT 1 FROM public.market_pass_reminders m
                          WHERE m.user_id = c.user_id AND m.workspace_subject = c.workspace_subject
                            AND m.expires_at = c.expires_at AND m.days_before = c.days_before)
       ORDER BY c.expires_at, c.days_before
    LOOP
      IF r.send_d IS NOT NULL AND r.days_before = r.send_d AND NOT r.bought_late THEN
        EXIT WHEN v_count >= p_limit;
        INSERT INTO public.market_pass_reminders (user_id, workspace_subject, expires_at, days_before, site_claimed_at)
        VALUES (r.user_id, r.workspace_subject, r.expires_at, r.days_before, now())
        ON CONFLICT (user_id, workspace_subject, expires_at, days_before) DO NOTHING
        RETURNING id INTO v_id;
        IF v_id IS NOT NULL THEN
          v_count := v_count + 1;
          v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', v_id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
            'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', true, 'sendEmail', v_email));
        END IF;
      ELSE
        INSERT INTO public.market_pass_reminders (user_id, workspace_subject, expires_at, days_before, site_skipped)
        VALUES (r.user_id, r.workspace_subject, r.expires_at, r.days_before, true)
        ON CONFLICT (user_id, workspace_subject, expires_at, days_before) DO NOTHING;
      END IF;
    END LOOP;
  END IF;

  -- 잡고 30분 넘게 안 보낸 사이트 알림(아직 만료 전)
  FOR r IN
    SELECT m.* FROM public.market_pass_reminders m
     WHERE m.site_sent_at IS NULL AND NOT m.site_skipped AND m.site_claimed_at < now() - interval '30 minutes' AND m.expires_at > now()
     ORDER BY m.site_claimed_at
     LIMIT GREATEST(p_limit - v_count, 0)
       FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.market_pass_reminders SET site_claimed_at = now() WHERE id = r.id;
    v_count := v_count + 1;
    v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', r.id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
      'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', true, 'sendEmail', v_email AND r.email_sent_at IS NULL));
  END LOOP;

  -- 메일만 다시(사이트는 보냄, 메일 미발송, 실패 3회 미만, 잡은 지 30분 넘음)
  IF v_email THEN
    FOR r IN
      SELECT m.* FROM public.market_pass_reminders m
       WHERE m.site_sent_at IS NOT NULL AND m.email_sent_at IS NULL AND m.email_attempts < 3 AND m.expires_at > now()
         AND (m.email_claimed_at IS NULL OR m.email_claimed_at < now() - interval '30 minutes')
       ORDER BY m.site_sent_at
       LIMIT GREATEST(p_limit - v_count, 0)
         FOR UPDATE SKIP LOCKED
    LOOP
      UPDATE public.market_pass_reminders SET email_claimed_at = now() WHERE id = r.id;
      v_count := v_count + 1;
      v_rows := v_rows || jsonb_build_array(jsonb_build_object('id', r.id, 'userId', r.user_id, 'workspaceSubject', r.workspace_subject,
        'expiresAt', r.expires_at, 'daysBefore', r.days_before, 'sendSite', false, 'sendEmail', true));
    END LOOP;
  END IF;
  RETURN jsonb_build_object('ok', true, 'emailEnabled', v_email, 'rows', v_rows);
END;
$fn_claim_market_pass_reminders$;

-- 13-2. 보낸 결과 기록. 메일 실패는 횟수 +1, 3회째에 관리자 알림(회원 이메일 넣지 않음).
CREATE OR REPLACE FUNCTION public.mark_market_pass_reminder(p_id uuid, p_channel text, p_ok boolean, p_error text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_mark_market_pass_reminder$
DECLARE
  v_row public.market_pass_reminders%ROWTYPE;
BEGIN
  IF p_id IS NULL OR p_channel NOT IN ('site', 'email') OR p_ok IS NULL THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  SELECT * INTO v_row FROM public.market_pass_reminders WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REMINDER_NOT_FOUND');
  END IF;
  IF p_channel = 'site' THEN
    IF p_ok THEN
      UPDATE public.market_pass_reminders SET site_sent_at = COALESCE(site_sent_at, now()) WHERE id = p_id;
    END IF;
    RETURN jsonb_build_object('ok', true);
  END IF;
  IF p_ok THEN
    UPDATE public.market_pass_reminders SET email_sent_at = COALESCE(email_sent_at, now()), email_last_error = NULL WHERE id = p_id;
    RETURN jsonb_build_object('ok', true);
  END IF;
  UPDATE public.market_pass_reminders
     SET email_attempts = email_attempts + 1, email_last_error = left(p_error, 500), email_claimed_at = NULL
   WHERE id = p_id
  RETURNING * INTO v_row;
  IF v_row.email_attempts >= 3 THEN
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_reminder_email_failed', 'warning', '회원권 만료 안내 메일 실패',
            format('%s · 만료 %s · %s일 전 안내 메일을 3번 보내지 못했습니다', v_row.workspace_subject,
                   to_char(v_row.expires_at AT TIME ZONE 'Asia/Seoul', 'YYYY-MM-DD'), v_row.days_before),
            '/admin/passes', 'market_pass_reminders', v_row.id, 'passes.view', 'pass_reminder_email:' || v_row.id)
    ON CONFLICT (dedupe_key) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('ok', true, 'emailAttempts', v_row.email_attempts);
END;
$fn_mark_market_pass_reminder$;

-- 14. 설정·상품 저장(계획 5-8) — 직원이 바꾸면 같은 거래에서 대표 관리자 알림 -------------------------------------------------
-- 14-1. 상품 저장(passes.manage). p_product_id NULL 이면 새 과목 행. 판매 켜기는 그 과목 대상 자료가 1개 이상일 때만(workspace_subject 로 맞춤).
--   p_values 키: workspaceSubject(새 행만) subjectLabel displayName price durationDays salesEnabled sortOrder — 빠진 키는 지금 값 그대로.
CREATE OR REPLACE FUNCTION public.save_market_pass_product(p_actor uuid, p_product_id uuid, p_expected_revision integer, p_values jsonb, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_product$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_is_owner boolean;
  v_policy jsonb;
  v_before public.market_pass_products%ROWTYPE;
  v_after public.market_pass_products%ROWTYPE;
  v_subject text;
  v_label text;
  v_name text;
  v_price integer;
  v_days integer;
  v_sales boolean;
  v_sort integer;
  v_items integer;
  v_audit_id uuid;
  v_actor_login text;
BEGIN
  IF p_values IS NULL OR jsonb_typeof(p_values) <> 'object' OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object')
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_values) k
                 WHERE k NOT IN ('workspaceSubject', 'subjectLabel', 'displayName', 'price', 'durationDays', 'salesEnabled', 'sortOrder')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  v_policy := public.market_pass_policy_value();
  IF (p_values ? 'subjectLabel' AND jsonb_typeof(p_values -> 'subjectLabel') <> 'string')
     OR (p_values ? 'displayName' AND jsonb_typeof(p_values -> 'displayName') <> 'string')
     OR (p_values ? 'price' AND (jsonb_typeof(p_values -> 'price') <> 'number' OR (p_values ->> 'price') !~ '^[0-9]{1,9}$'))
     OR (p_values ? 'durationDays' AND (jsonb_typeof(p_values -> 'durationDays') <> 'number' OR (p_values ->> 'durationDays') !~ '^[0-9]{1,4}$'))
     OR (p_values ? 'salesEnabled' AND jsonb_typeof(p_values -> 'salesEnabled') <> 'boolean')
     OR (p_values ? 'sortOrder' AND (jsonb_typeof(p_values -> 'sortOrder') <> 'number' OR (p_values ->> 'sortOrder') !~ '^-?[0-9]{1,6}$')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;

  IF p_product_id IS NULL THEN
    v_subject := p_values ->> 'workspaceSubject';
    IF v_subject IS NULL OR v_subject !~ '^[a-z][a-z0-9_]{1,31}$'
       OR NOT (p_values ? 'subjectLabel' AND p_values ? 'displayName' AND p_values ? 'price' AND p_values ? 'durationDays') THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
    END IF;
    IF EXISTS (SELECT 1 FROM public.market_pass_products p WHERE p.workspace_subject = v_subject) THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_SUBJECT_EXISTS');
    END IF;
  ELSE
    SELECT * INTO v_before FROM public.market_pass_products WHERE id = p_product_id FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NOT_FOUND');
    END IF;
    IF p_expected_revision IS DISTINCT FROM v_before.revision THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_REVISION_CONFLICT', 'revision', v_before.revision);
    END IF;
    IF p_values ? 'workspaceSubject' AND p_values ->> 'workspaceSubject' IS DISTINCT FROM v_before.workspace_subject THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_SUBJECT_IMMUTABLE');
    END IF;
    v_subject := v_before.workspace_subject;
  END IF;
  v_label := btrim(COALESCE(p_values ->> 'subjectLabel', v_before.subject_label));
  v_name := btrim(COALESCE(p_values ->> 'displayName', v_before.display_name));
  v_price := COALESCE((p_values ->> 'price')::integer, v_before.price);
  v_days := COALESCE((p_values ->> 'durationDays')::integer, v_before.duration_days);
  v_sales := COALESCE((p_values ->> 'salesEnabled')::boolean, v_before.sales_enabled, false);
  v_sort := COALESCE((p_values ->> 'sortOrder')::integer, v_before.sort_order, 0);
  IF char_length(v_label) NOT BETWEEN 1 AND 20 OR char_length(v_name) NOT BETWEEN 1 AND 60
     OR v_price NOT BETWEEN 1000 AND 10000000 OR v_days NOT BETWEEN 1 AND 3650 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_INPUT_INVALID');
  END IF;
  IF v_price > (v_policy ->> 'maxPriceWon')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_PRICE_ABOVE_MAX', 'maxPriceWon', (v_policy ->> 'maxPriceWon')::integer);
  END IF;
  -- 판매를 켤 때만 대상 자료 검사(market_items.subject_code 로 맞추지 않음 — 3-1)
  IF v_sales AND NOT COALESCE(v_before.sales_enabled, false) THEN
    SELECT count(*)::integer INTO v_items FROM public.market_items i
     WHERE i.workspace_subject = v_subject AND i.status = 'published' AND i.is_active AND i.deleted_at IS NULL AND NOT i.pass_excluded;
    IF v_items < 1 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'PASS_PRODUCT_NO_ITEMS');
    END IF;
  END IF;

  IF p_product_id IS NULL THEN
    INSERT INTO public.market_pass_products (workspace_subject, subject_label, display_name, price, duration_days, sales_enabled, sort_order, updated_by)
    VALUES (v_subject, v_label, v_name, v_price, v_days, v_sales, v_sort, p_actor)
    RETURNING * INTO v_after;
  ELSE
    IF v_label = v_before.subject_label AND v_name = v_before.display_name AND v_price = v_before.price AND v_days = v_before.duration_days
       AND v_sales = v_before.sales_enabled AND v_sort = v_before.sort_order THEN
      RETURN jsonb_build_object('ok', true, 'already', true, 'productId', v_before.id, 'revision', v_before.revision);
    END IF;
    UPDATE public.market_pass_products
       SET subject_label = v_label, display_name = v_name, price = v_price, duration_days = v_days, sales_enabled = v_sales,
           sort_order = v_sort, revision = revision + 1, updated_at = now(), updated_by = p_actor
     WHERE id = v_before.id
    RETURNING * INTO v_after;
  END IF;
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_product_update', 'market_pass_product', v_after.id::text, NULL, v_after.price, v_reason,
    jsonb_build_object('before', CASE WHEN v_before.id IS NULL THEN NULL ELSE to_jsonb(v_before) - 'updated_by' END,
                       'after', to_jsonb(v_after) - 'updated_by', 'created', v_before.id IS NULL,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_product_changed', 'warning', '회원권 상품 변경(직원)',
            left(format('%s: %s · %s원 · %s일 · 판매 %s / 사유: %s', left(v_actor_login, 120), v_after.display_name,
                        to_char(v_after.price, 'FM999,999,999'), v_after.duration_days, CASE WHEN v_after.sales_enabled THEN '켬' ELSE '끔' END,
                        left(v_reason, 200)), 1000),
            '/admin/passes', 'market_pass_products', v_after.id, 'owner', 'pass_product:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'productId', v_after.id, 'revision', v_after.revision);
END;
$fn_save_market_pass_product$;

-- 14-2. 정책 저장(passes.manage). openToMembers·emailEnabled 켜기, maxPriceWon 변경은 대표만. maxPriceWon 을 올릴 때는 한도 확인 필수,
--   판매 중 상품 가격보다 낮게 내리지 못한다. refundDays 는 이 함수로 못 바꾼다(스크립트 + 약관 개정). 판 번호(version) 대조.
CREATE OR REPLACE FUNCTION public.save_market_pass_policy(p_actor uuid, p_expected_version integer, p_values jsonb, p_reason text, p_request_meta jsonb, p_confirm_provider_limit boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_policy$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_is_owner boolean;
  v_before jsonb;
  v_after jsonb;
  v_changed text[];
  v_changes text;
  v_actor_login text;
  v_audit_id uuid;
  v_max_sales_price integer;
BEGIN
  IF p_expected_version IS NULL OR p_values IS NULL OR jsonb_typeof(p_values) <> 'object' OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'market_pass_policy' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_POLICY_INVALID';
  END IF;
  IF (v_before ->> 'version') IS DISTINCT FROM p_expected_version::text THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_VERSION_CONFLICT', 'version', (v_before ->> 'version')::integer);
  END IF;
  IF p_values ? 'refundDays' AND (p_values -> 'refundDays') IS DISTINCT FROM (v_before -> 'refundDays') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_REFUND_DAYS_LOCKED');
  END IF;
  v_after := v_before || (p_values - 'version') || jsonb_build_object('version', p_expected_version + 1);
  IF NOT public.market_pass_policy_valid(v_after) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_INVALID');
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_after -> 'allowedPaymentMethods') m
              WHERE NOT EXISTS (SELECT 1 FROM public.payment_methods pm WHERE pm.code = m AND pm.provider = 'payapp')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_PAYMENT_METHOD_UNKNOWN');
  END IF;
  SELECT array_agg(k ORDER BY k) INTO v_changed
    FROM jsonb_object_keys(v_after) AS k
   WHERE k <> 'version' AND (v_before -> k) IS DISTINCT FROM (v_after -> k);
  IF v_changed IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'version', (v_before ->> 'version')::integer);
  END IF;
  -- 대표만: 공개 켜기·메일 켜기·가격 상한 변경
  IF NOT v_is_owner
     AND (((v_after ->> 'openToMembers')::boolean AND NOT (v_before ->> 'openToMembers')::boolean)
          OR ((v_after ->> 'emailEnabled')::boolean AND NOT (v_before ->> 'emailEnabled')::boolean)
          OR (v_after -> 'maxPriceWon') IS DISTINCT FROM (v_before -> 'maxPriceWon')) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_OWNER_ONLY');
  END IF;
  IF (v_after ->> 'maxPriceWon')::integer > (v_before ->> 'maxPriceWon')::integer AND p_confirm_provider_limit IS NOT TRUE THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED');
  END IF;
  SELECT max(p.price) INTO v_max_sales_price FROM public.market_pass_products p WHERE p.sales_enabled;
  IF v_max_sales_price IS NOT NULL AND (v_after ->> 'maxPriceWon')::integer < v_max_sales_price THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_POLICY_MAX_BELOW_PRICE', 'maxSalesPrice', v_max_sales_price);
  END IF;

  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'market_pass_policy';
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_policy_update', 'system_setting', 'market_pass_policy', NULL, NULL, v_reason,
    jsonb_build_object('before', v_before, 'after', v_after, 'changed_keys', to_jsonb(v_changed),
                       'provider_limit_confirmed', p_confirm_provider_limit IS TRUE,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    SELECT string_agg(k || ' ' || COALESCE(v_before ->> k, '-') || '→' || COALESCE(v_after ->> k, '-'), ', ' ORDER BY k)
      INTO v_changes FROM unnest(v_changed) AS k;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_policy_changed', 'warning', '회원권 설정 변경(직원)',
            left(format('%s: %s / 사유: %s', left(v_actor_login, 120), left(v_changes, 300), left(v_reason, 200)), 1000),
            '/admin/passes', 'system_settings', NULL, 'owner', 'pass_policy:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'version', p_expected_version + 1, 'before', v_before, 'after', v_after);
END;
$fn_save_market_pass_policy$;

-- 14-3. 회원 문구 저장(passes.manage). email.* 이 바뀌면 대표만. 글마다 개인정보 모양 검사. 판 번호(version) 대조.
CREATE OR REPLACE FUNCTION public.save_market_pass_content(p_actor uuid, p_expected_version integer, p_value jsonb, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_market_pass_content$
DECLARE
  v_is_owner boolean;
  v_before jsonb;
  v_after jsonb;
  v_problem text;
  v_changed text[];
  v_pii text;
  v_actor_login text;
  v_audit_id uuid;
BEGIN
  IF p_expected_version IS NULL OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_INPUT_INVALID');
  END IF;
  IF NOT public.market_pass_actor_allowed(p_actor, 'passes.manage') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_FORBIDDEN');
  END IF;
  v_is_owner := public.market_pass_actor_allowed(p_actor, 'owner');
  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'market_pass_content' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PASS_CONTENT_INVALID';
  END IF;
  IF (v_before ->> 'version') IS DISTINCT FROM p_expected_version::text THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_VERSION_CONFLICT', 'version', (v_before ->> 'version')::integer);
  END IF;
  v_after := (p_value - 'version') || jsonb_build_object('version', p_expected_version + 1);
  v_problem := public.market_pass_content_valid(v_after);
  IF v_problem IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', CASE WHEN v_problem = 'email.bodyText' THEN 'PASS_CONTENT_EMAIL_INVALID' ELSE 'PASS_CONTENT_INVALID' END,
                              'field', v_problem);
  END IF;
  IF NOT v_is_owner AND (v_after -> 'email') IS DISTINCT FROM (v_before -> 'email') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_EMAIL_OWNER_ONLY');
  END IF;
  SELECT v #>> '{}' INTO v_pii
    FROM jsonb_path_query(v_after, 'strict $.** ? (@.type() == "string")') v
   WHERE cardinality(public.member_facing_text_pii_hits(v #>> '{}')) > 0
   LIMIT 1;
  IF v_pii IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PASS_CONTENT_PII');
  END IF;
  SELECT array_agg(k ORDER BY k) INTO v_changed
    FROM (SELECT jsonb_object_keys(v_after) AS k UNION SELECT jsonb_object_keys(v_before)) keys
   WHERE k <> 'version' AND (v_before -> k) IS DISTINCT FROM (v_after -> k);
  IF v_changed IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'version', (v_before ->> 'version')::integer);
  END IF;
  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'market_pass_content';
  v_audit_id := public.record_admin_audit(p_actor, 'market_pass_content_update', 'system_setting', 'market_pass_content', NULL, NULL, NULL,
    jsonb_build_object('changed_keys', to_jsonb(v_changed), 'version', p_expected_version + 1,
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);
  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('market_pass_content_changed', 'warning', '회원권 회원 문구 변경(직원)',
            left(format('%s: %s', left(v_actor_login, 120), array_to_string(v_changed, ', ')), 1000),
            '/admin/passes', 'system_settings', NULL, 'owner', 'pass_content:' || v_audit_id::text);
  END IF;
  RETURN jsonb_build_object('ok', true, 'version', p_expected_version + 1);
END;
$fn_save_market_pass_content$;

-- 15. 회원권 대사 배치(계획 6-8 — 리스 4분). 미처리 취소 표식(가장 먼저) · fulfillment_pending · 만료된 preparing·ready_unknown·ready 주문과
--   10분 넘게 processing 인 환불 작업 id 를 돌려준다. 상태 변경은 대사 코드가 mark_market_pass_order_terminal(읽은 상태) 등으로 한다.
CREATE OR REPLACE FUNCTION public.claim_market_pass_reconciliation_batch(p_limit integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_pass_reconciliation_batch$
DECLARE
  v_orders jsonb := '[]'::jsonb;
  v_refunds jsonb;
  r record;
BEGIN
  IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  FOR r IN
    SELECT o.id, o.order_id, o.status, o.mul_no, o.expires_at,
           CASE
             WHEN (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
                  OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL) THEN 'cancellation'
             WHEN o.status = 'fulfillment_pending' THEN 'fulfillment'
             WHEN o.status = 'preparing' THEN 'expire_preparing'
             WHEN o.status = 'ready_unknown' THEN 'expire_ready_unknown'
             ELSE 'expire_ready'
           END AS action
      FROM public.market_pass_orders o
     WHERE (o.reconcile_lease_until IS NULL OR o.reconcile_lease_until < now())
       AND ((o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
            OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL)
            OR o.status = 'fulfillment_pending'
            OR (o.status IN ('preparing', 'ready_unknown', 'ready') AND o.expires_at <= now()))
     ORDER BY CASE WHEN (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
                         OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL) THEN 0 ELSE 1 END,
              o.updated_at
     LIMIT p_limit
       FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE public.market_pass_orders
       SET reconcile_lease_until = now() + interval '4 minutes', last_reconciled_at = now()
     WHERE id = r.id;
    v_orders := v_orders || jsonb_build_array(jsonb_build_object('orderUuid', r.id, 'orderId', r.order_id, 'status', r.status,
      'action', r.action, 'mulNo', r.mul_no, 'expiresAt', r.expires_at));
  END LOOP;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('requestId', x.id, 'lastAttemptAt', x.last_attempt_at) ORDER BY x.last_attempt_at), '[]'::jsonb)
    INTO v_refunds
    FROM (SELECT q.id, q.last_attempt_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'processing' AND q.last_attempt_at <= now() - interval '10 minutes'
           ORDER BY q.last_attempt_at
           LIMIT p_limit) x;
  RETURN jsonb_build_object('orders', v_orders, 'stuckRefunds', v_refunds);
END;
$fn_claim_market_pass_reconciliation_batch$;

-- 16. 재정의(바탕 원문 그대로, 계획 4-6·9-1 이 말한 곳만 바꿈 — CREATE OR REPLACE 는 성질·권한을 남긴다, VERIFY 가 대조) ---------------------
-- 16-1. 권한 교체 함수: 30번 정의(1d0618b7…) 그대로, 이름 목록 끝에 passes.view·passes.manage 만 더했다(Q13 — 26개).
CREATE OR REPLACE FUNCTION public.replace_admin_permission_grants(p_actor_id uuid, p_user_id uuid, p_grants jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_replace_admin_permission_grants$
DECLARE
  v_is_admin boolean;
  v_role text;
  v_email text;
  v_before jsonb;
  v_after jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_user_id IS NULL OR p_grants IS NULL OR jsonb_typeof(p_grants) <> 'array' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF p_actor_id = p_user_id THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_SELF_NOT_ALLOWED';
  END IF;
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE jsonb_typeof(g) <> 'object'
        OR jsonb_typeof(g -> 'permission') IS DISTINCT FROM 'string'
        OR btrim(g ->> 'permission') = ''
        OR (g ? 'limits' AND jsonb_typeof(g -> 'limits') <> 'object')
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF (SELECT count(DISTINCT btrim(g ->> 'permission')) <> count(*) FROM jsonb_array_elements(p_grants) AS g) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 한도 값은 1 이상 2147483647 이하의 정수만(앱 ADMIN_PERMISSION_LIMIT_MAX와 같은 값). 지급 함수가 integer로 비교한다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g,
           jsonb_each(COALESCE(g -> 'limits', '{}'::jsonb)) AS l(limit_key, limit_value)
     WHERE jsonb_typeof(l.limit_value) <> 'number'
        OR (l.limit_value #>> '{}')::numeric <> trunc((l.limit_value #>> '{}')::numeric)
        OR (l.limit_value #>> '{}')::numeric < 1
        OR (l.limit_value #>> '{}')::numeric > 2147483647
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 코드 목록(src/lib/admin-permissions.ts ADMIN_PERMISSIONS)과 같은 이름만 받는다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE NOT (btrim(g ->> 'permission') = ANY (ARRAY[
       'support.manage', 'content.manage', 'orders.view', 'members.view', 'credits.view',
       'credits.grant', 'credits.revoke', 'refunds.market', 'refunds.payment',
       'products.edit', 'products.delete', 'storefront.edit', 'reviews.manage',
       'pricing.manage', 'site.manage', 'reports.view', 'credits.limits.manage',
       'members.memo', 'members.suspend', 'purchase.periods.manage',
       'coupons.view', 'coupons.distribute', 'coupons.manage', 'coupons.limits.manage',
       'passes.view', 'passes.manage'
     ]::text[]))
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_UNKNOWN';
  END IF;

  -- 행위자 확인은 행을 잠그며 한다(FOR SHARE): 확인한 직후 그 대표가 삭제·강등되는 틈을 막는다.
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_ACTOR_NOT_OWNER';
  END IF;

  -- 잠금: 권한 행 → 프로필 행. 같은 계정의 동시 저장·해제는 프로필 행에서 차례를 기다린다.
  PERFORM 1 FROM public.admin_permission_grants g WHERE g.user_id = p_user_id FOR UPDATE;
  SELECT p.is_admin, p.admin_role, p.email
    INTO v_is_admin, v_role, v_email
    FROM public.profiles p
   WHERE p.id = p_user_id
     FOR UPDATE;
  IF NOT FOUND OR v_is_admin IS NOT TRUE OR v_role IS DISTINCT FROM 'staff' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_TARGET_NOT_STAFF';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_before
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  DELETE FROM public.admin_permission_grants g WHERE g.user_id = p_user_id;

  INSERT INTO public.admin_permission_grants (user_id, permission, limits, granted_by)
  SELECT p_user_id, btrim(g ->> 'permission'), COALESCE(g -> 'limits', '{}'::jsonb), p_actor_id
    FROM jsonb_array_elements(p_grants) AS g;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_after
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  PERFORM public.record_admin_audit(
    p_actor_id,
    'admin_permissions_replace',
    'admin_account',
    p_user_id::text,
    NULL,
    NULL,
    NULL,
    jsonb_build_object('target_email', v_email, 'before', v_before, 'after', v_after),
    NULL
  );

  RETURN jsonb_build_object('before', v_before, 'after', v_after);
END;
$fn_replace_admin_permission_grants$;

-- 16-2. 회원 알림 문구 검사: 16번·28번 정의(c310527f…) 그대로, 회원권 종류 3개를 v_kinds·v_optional 끝에 더하고(값에 없어도 됨 —
--   시행 스크립트가 넣고 끄기 스크립트가 지운다) marketPassRefundRejected 를 v_locked({사유} 필수·끌 수 없음)에 더했다(9-1 8판).
--   코드 MEMBER_NOTIFICATION_KIND_KEYS·MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 도 같은 순서로 끝에 더해야 한다(계약 시험이 대조).
CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서). [28번] 끝의 두 종류를 더했다.
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected', 'marketDownloadHoldExpiring', 'marketDownloadAfterExpiring',
    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- [28번] 값에 없어도 되는 종류(MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 와 같은 목록). 없으면 보내지 않는다. 있으면 다른 종류와 같은 검사를 받는다.
  v_optional text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring',
    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- 끌 수 없고 내용에 {사유}가 꼭 있어야 하는 종류(Q2)
  v_locked text[] := ARRAY['creditRevoked', 'marketRefundRejected', 'chargeRefundRejected', 'marketPassRefundRejected'];
  -- 내용 없이 제목만 두는 종류(내용은 marketRefundMessage 문장 4개로 만든다)
  v_title_only text[] := ARRAY['marketRefundApproved', 'marketRefundException'];
  v_categories text[] := ARRAY['compensation', 'event', 'refund', 'other'];
  v_market text[] := ARRAY['base', 'reissued', 'missing', 'unknown'];
  v_broadcast text[] := ARRAY['memberLabel', 'allMembersDailyLimit', 'selfTestDailyLimit', 'notAdvertisingStatement',
    'notAdvertisingStatementVersion', 'redactedText'];
  v_kind text;
  v_item jsonb;
  v_text text;
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k) <> ARRAY['broadcast', 'kinds', 'marketRefundMessage', 'revision'] THEN
    RETURN 'keys';
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' OR (p_value ->> 'revision') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'revision';
  END IF;
  -- [28번] 모르는 키가 없고, 값에 없어도 되는 종류 말고는 모두 있어야 한다
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_value -> 'kinds') k WHERE NOT k = ANY (v_kinds))
     OR EXISTS (SELECT 1 FROM unnest(v_kinds) k WHERE NOT k = ANY (v_optional) AND NOT (p_value -> 'kinds') ? k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
    CONTINUE WHEN v_kind = ANY (v_optional) AND NOT (p_value -> 'kinds') ? v_kind;
    v_item := p_value -> 'kinds' -> v_kind;
    IF jsonb_typeof(v_item) <> 'object'
       OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k)
          <> (CASE WHEN v_kind = ANY (v_title_only) THEN ARRAY['enabled', 'title']
                   WHEN v_kind = 'creditGranted' THEN ARRAY['categoryLabels', 'enabled', 'message', 'title']
                   ELSE ARRAY['enabled', 'message', 'title'] END) THEN
      RETURN 'kinds.' || v_kind;
    END IF;
    IF jsonb_typeof(v_item -> 'enabled') <> 'boolean' OR (v_kind = ANY (v_locked) AND (v_item -> 'enabled') <> 'true'::jsonb) THEN
      RETURN 'kinds.' || v_kind || '.enabled';
    END IF;
    v_text := CASE WHEN jsonb_typeof(v_item -> 'title') = 'string' THEN v_item ->> 'title' END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 100 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.' || v_kind || '.title';
    END IF;
    IF NOT v_kind = ANY (v_title_only) THEN
      v_text := CASE WHEN jsonb_typeof(v_item -> 'message') = 'string' THEN v_item ->> 'message' END;
      IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 OR (v_kind = ANY (v_locked) AND strpos(v_text, '{사유}') = 0) THEN
        RETURN 'kinds.' || v_kind || '.message';
      END IF;
    END IF;
  END LOOP;
  v_item := p_value #> '{kinds,creditGranted,categoryLabels}';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_categories) k ORDER BY k) THEN
    RETURN 'kinds.creditGranted.categoryLabels';
  END IF;
  FOREACH v_key IN ARRAY v_categories LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 20 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.creditGranted.categoryLabels.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'marketRefundMessage';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_market) k ORDER BY k) THEN
    RETURN 'marketRefundMessage';
  END IF;
  FOREACH v_key IN ARRAY v_market LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 300 OR v_text ~ '[\r\n]' THEN
      RETURN 'marketRefundMessage.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'broadcast';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_broadcast) k ORDER BY k) THEN
    RETURN 'broadcast';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'memberLabel') = 'string' THEN v_item ->> 'memberLabel' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 10 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.memberLabel';
  END IF;
  IF jsonb_typeof(v_item -> 'allMembersDailyLimit') <> 'number' OR (v_item ->> 'allMembersDailyLimit') !~ '^[1-5]$' THEN
    RETURN 'broadcast.allMembersDailyLimit';
  END IF;
  IF jsonb_typeof(v_item -> 'selfTestDailyLimit') <> 'number' OR (v_item ->> 'selfTestDailyLimit') !~ '^([1-9]|[1-4][0-9]|50)$' THEN
    RETURN 'broadcast.selfTestDailyLimit';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'notAdvertisingStatement') = 'string' THEN v_item ->> 'notAdvertisingStatement' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 THEN
    RETURN 'broadcast.notAdvertisingStatement';
  END IF;
  IF jsonb_typeof(v_item -> 'notAdvertisingStatementVersion') <> 'number' OR (v_item ->> 'notAdvertisingStatementVersion') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'broadcast.notAdvertisingStatementVersion';
  END IF;
  -- 가림 문구는 기록 표 제목 칸(60자·한 줄)에 들어간다
  v_text := CASE WHEN jsonb_typeof(v_item -> 'redactedText') = 'string' THEN v_item ->> 'redactedText' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 60 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.redactedText';
  END IF;
  RETURN NULL;
END;
$fn_member_notification_texts_problem$;

-- 17. 함수 실행 권한(계획 4-2·5-0): 회원권 RPC 는 service_role 만, 도우미·트리거·부여·판정 함수는 소유자(postgres)만 ---------------------
--   (authenticated EXECUTE 예외 get_my_market_pass_payments() 는 M3 가 만든다)
REVOKE ALL ON FUNCTION
  public.market_pass_actor_allowed(uuid, text), public.market_pass_policy_valid(jsonb), public.market_pass_policy_value(),
  public.market_pass_content_valid(jsonb), public.market_pass_refund_deadline(uuid), public.market_pass_record_alert(text, text, text, jsonb),
  public.market_pass_resolve_order_alerts(uuid, text[], text[]), public.market_pass_rechain(uuid, text),
  public.guard_market_pass_product_mutation(), public.guard_market_pass_order_mutation(), public.guard_market_pass_grant_mutation(),
  public.guard_market_pass_refund_request_mutation(), public.guard_market_pass_append_only(),
  public.admin_event_on_market_pass_refund_requested(), public.admin_event_on_market_pass_refund_withdrawn(),
  public.market_pass_fulfill_order_internal(uuid), public.get_market_pass_refund_eligibility(uuid, timestamptz, uuid),
  public.build_market_pass_checkout_notice(uuid), public.record_market_pass_checkout_ack(uuid, uuid, uuid, text, text),
  public.prepare_market_pass_order(uuid, uuid, uuid, uuid, text, integer, text, text, text, integer),
  public.begin_market_pass_payapp_request(uuid), public.store_market_pass_payapp_request(uuid, text, text),
  public.fail_market_pass_payapp_request(uuid, text),
  public.apply_market_pass_feedback(text, text, text, text, integer, integer, integer, integer, timestamptz, timestamptz),
  public.retry_market_pass_fulfillment(uuid), public.mark_market_pass_order_terminal(uuid, text, text, text),
  public.resolve_market_pass_order_review(uuid, uuid, text, text, text, timestamptz, text, text, jsonb),
  public.close_withdrawn_member_market_pass_order(uuid, uuid, text, text, text),
  public.process_market_pass_cancellation(uuid),
  public.reserve_market_pass_download(uuid, uuid, uuid, text, text), public.get_market_pass_catalog(), public.get_market_pass_status(uuid),
  public.request_market_pass_refund(uuid, uuid, uuid), public.admin_refund_market_pass(uuid, uuid, text, jsonb),
  public.withdraw_market_pass_refund_request(uuid, uuid),
  public.reject_market_pass_refund_request(uuid, uuid, text, text, boolean, boolean, jsonb),
  public.retry_market_pass_refund(uuid, uuid), public.record_market_pass_refund_provider_cancel(uuid, text, timestamptz),
  public.finalize_market_pass_refund(uuid, text, timestamptz, text), public.fail_market_pass_refund(uuid, text, boolean),
  public.requeue_stuck_market_pass_refund(uuid), public.complete_manual_market_pass_refund(uuid, uuid, text, integer, text, text),
  public.admin_revoke_market_pass(uuid, uuid, text, jsonb), public.release_market_pass_hold(uuid, uuid, text, jsonb),
  public.confirm_market_pass_cancel_request(uuid, uuid, text, jsonb),
  public.claim_market_pass_reminders(integer), public.mark_market_pass_reminder(uuid, text, boolean, text),
  public.save_market_pass_product(uuid, uuid, integer, jsonb, text, jsonb),
  public.save_market_pass_policy(uuid, integer, jsonb, text, jsonb, boolean),
  public.save_market_pass_content(uuid, integer, jsonb, jsonb),
  public.claim_market_pass_reconciliation_batch(integer)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION
  public.build_market_pass_checkout_notice(uuid), public.record_market_pass_checkout_ack(uuid, uuid, uuid, text, text),
  public.prepare_market_pass_order(uuid, uuid, uuid, uuid, text, integer, text, text, text, integer),
  public.begin_market_pass_payapp_request(uuid), public.store_market_pass_payapp_request(uuid, text, text),
  public.fail_market_pass_payapp_request(uuid, text),
  public.apply_market_pass_feedback(text, text, text, text, integer, integer, integer, integer, timestamptz, timestamptz),
  public.retry_market_pass_fulfillment(uuid), public.mark_market_pass_order_terminal(uuid, text, text, text),
  public.resolve_market_pass_order_review(uuid, uuid, text, text, text, timestamptz, text, text, jsonb),
  public.close_withdrawn_member_market_pass_order(uuid, uuid, text, text, text),
  public.process_market_pass_cancellation(uuid),
  public.reserve_market_pass_download(uuid, uuid, uuid, text, text), public.get_market_pass_catalog(), public.get_market_pass_status(uuid),
  public.request_market_pass_refund(uuid, uuid, uuid), public.admin_refund_market_pass(uuid, uuid, text, jsonb),
  public.withdraw_market_pass_refund_request(uuid, uuid),
  public.reject_market_pass_refund_request(uuid, uuid, text, text, boolean, boolean, jsonb),
  public.retry_market_pass_refund(uuid, uuid), public.record_market_pass_refund_provider_cancel(uuid, text, timestamptz),
  public.finalize_market_pass_refund(uuid, text, timestamptz, text), public.fail_market_pass_refund(uuid, text, boolean),
  public.requeue_stuck_market_pass_refund(uuid), public.complete_manual_market_pass_refund(uuid, uuid, text, integer, text, text),
  public.admin_revoke_market_pass(uuid, uuid, text, jsonb), public.release_market_pass_hold(uuid, uuid, text, jsonb),
  public.confirm_market_pass_cancel_request(uuid, uuid, text, jsonb),
  public.claim_market_pass_reminders(integer), public.mark_market_pass_reminder(uuid, text, boolean, text),
  public.save_market_pass_product(uuid, uuid, integer, jsonb, text, jsonb),
  public.save_market_pass_policy(uuid, integer, jsonb, text, jsonb, boolean),
  public.save_market_pass_content(uuid, integer, jsonb, jsonb),
  public.claim_market_pass_reconciliation_batch(integer)
  TO service_role;

-- 18. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_core$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'|'internal'} — 새 함수 51개 + 재정의 2개(지문은 이 파일 글로 다시 잰 값과 같다)
  v_fn text[][] := ARRAY[
    ARRAY['public.admin_event_on_market_pass_refund_requested()', '926c00654493f591ec5482b62fd624af', 'definer', 'internal'],
    ARRAY['public.admin_event_on_market_pass_refund_withdrawn()', '67ea1f2127d85fd6170e88eeecde24ac', 'definer', 'internal'],
    ARRAY['public.admin_refund_market_pass(uuid,uuid,text,jsonb)', 'a2cc15fe68952af8c648e040e95bf089', 'definer', 'service_role'],
    ARRAY['public.admin_revoke_market_pass(uuid,uuid,text,jsonb)', '48aab9b2d9f97b2f7bb18328f659d1bb', 'definer', 'service_role'],
    ARRAY['public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '6ae1d1c81b8e51410cc3db70057d0723', 'definer', 'service_role'],
    ARRAY['public.begin_market_pass_payapp_request(uuid)', '51b0bcb793f3a901cdd59342e4596fd9', 'definer', 'service_role'],
    ARRAY['public.build_market_pass_checkout_notice(uuid)', 'f5dfe9bc73ec7373a52ec1cb996d9722', 'definer', 'service_role'],
    ARRAY['public.claim_market_pass_reconciliation_batch(integer)', '7b4a4fb71badd375ded5468fdd61ca11', 'definer', 'service_role'],
    ARRAY['public.claim_market_pass_reminders(integer)', '4563042fe7f54fcc713381fd3bff2780', 'definer', 'service_role'],
    ARRAY['public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text)', 'cb48e7220738dffd459f7b2728161609', 'definer', 'service_role'],
    ARRAY['public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text)', '449ab9ffd95d1ddb17fc138e4a11fabe', 'definer', 'service_role'],
    ARRAY['public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb)', '908dec6ea44d144f63e9049097167cb4', 'definer', 'service_role'],
    ARRAY['public.fail_market_pass_payapp_request(uuid,text)', 'f6900863e7ed6937df6d9fa06512b5f7', 'definer', 'service_role'],
    ARRAY['public.fail_market_pass_refund(uuid,text,boolean)', 'da49cca61ce818fdcc058e97617fd92d', 'definer', 'service_role'],
    ARRAY['public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text)', 'fbf2c5192776102e64b0712162563330', 'definer', 'service_role'],
    ARRAY['public.get_market_pass_catalog()', '893c4448cd161c7618ae144a682f428c', 'definer', 'service_role'],
    ARRAY['public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)', 'eae77a182b5fc9f74a1bc23754206882', 'invoker', 'internal'],
    ARRAY['public.get_market_pass_status(uuid)', '14dc32c3b4ceefc53c5a8d6e8e4cea98', 'definer', 'service_role'],
    ARRAY['public.guard_market_pass_append_only()', '279b39b4d606f299d43989e49a551b28', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_grant_mutation()', 'fec659868210ec74a78220a00e35d8f9', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_order_mutation()', 'c4b1a02460f4bc1d177f4f14a6bc3a8b', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_product_mutation()', '6e5049cb2bbc4e4bf1a17ff73e95c989', 'invoker', 'internal'],
    ARRAY['public.guard_market_pass_refund_request_mutation()', '7a86ef25182837387aec8633ea043bcb', 'invoker', 'internal'],
    ARRAY['public.mark_market_pass_order_terminal(uuid,text,text,text)', 'a42814a285bba9de42d3f2cd806d531b', 'definer', 'service_role'],
    ARRAY['public.mark_market_pass_reminder(uuid,text,boolean,text)', 'b9c6011ddfeede917914477ac183c354', 'definer', 'service_role'],
    ARRAY['public.market_pass_actor_allowed(uuid,text)', '42dadbe6931e0da4af9545efd82643a4', 'invoker', 'internal'],
    ARRAY['public.market_pass_content_valid(jsonb)', 'f704fa5bd9b3650e51fb88fe788a0590', 'invoker', 'internal'],
    ARRAY['public.market_pass_fulfill_order_internal(uuid)', 'f71a47c35e72e3eebc1a4e9d0802359e', 'invoker', 'internal'],
    ARRAY['public.market_pass_policy_valid(jsonb)', '50f980e7673abe547a4979eb57c3202a', 'invoker', 'internal'],
    ARRAY['public.market_pass_policy_value()', '2365a578ae56bcc878ad39e0e360f473', 'invoker', 'internal'],
    ARRAY['public.market_pass_rechain(uuid,text)', '6eecb21ccdbc3de5bb209f5ebc607191', 'invoker', 'internal'],
    ARRAY['public.market_pass_record_alert(text,text,text,jsonb)', 'f8e8f8a32b67ebc6131eed2ad58e34b9', 'invoker', 'internal'],
    ARRAY['public.market_pass_refund_deadline(uuid)', '42c2838b8d23edea4e9cec5ecb32a63d', 'invoker', 'internal'],
    ARRAY['public.market_pass_resolve_order_alerts(uuid,text[],text[])', 'f5f8e72fe0521f54385b1be55e9d3aae', 'invoker', 'internal'],
    ARRAY['public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer)', 'ce805124a7c2de5e0956e94a50d52661', 'definer', 'service_role'],
    ARRAY['public.process_market_pass_cancellation(uuid)', '0b1c99eea5768874601fa1f6245cbc2c', 'definer', 'service_role'],
    ARRAY['public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text)', 'e33b8b1021d7c0bc6826e7e0854a572d', 'definer', 'service_role'],
    ARRAY['public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone)', '142ea92cfddf2474814cb165981618fb', 'definer', 'service_role'],
    ARRAY['public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb)', '7fe0a35b746f6775cbb7bfaae97bd2c0', 'definer', 'service_role'],
    ARRAY['public.release_market_pass_hold(uuid,uuid,text,jsonb)', '509caa181ff143829c93ae391c962f5d', 'definer', 'service_role'],
    ARRAY['public.request_market_pass_refund(uuid,uuid,uuid)', 'd6a81ce41640f916742e2dd6ffd17b7e', 'definer', 'service_role'],
    ARRAY['public.requeue_stuck_market_pass_refund(uuid)', '14e8065dbadd7f56b839586e9543a97c', 'definer', 'service_role'],
    ARRAY['public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'bfb4af3fdd192578d92d47298601a13a', 'definer', 'service_role'],
    ARRAY['public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb)', '47fddc59a3c08472a78d554ade629108', 'definer', 'service_role'],
    ARRAY['public.retry_market_pass_fulfillment(uuid)', '715ff304d8d0cd818c58ff591e441afd', 'definer', 'service_role'],
    ARRAY['public.retry_market_pass_refund(uuid,uuid)', 'd15170b77dcbd107178a775a7c621d14', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_content(uuid,integer,jsonb,jsonb)', '66c126f69fa98e15bd81bd3c585c1c8f', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean)', '1114fd792768582efe37506da3b5a177', 'definer', 'service_role'],
    ARRAY['public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb)', 'e5844bf7da97618793e28388a3b611f2', 'definer', 'service_role'],
    ARRAY['public.store_market_pass_payapp_request(uuid,text,text)', '2ed30b4788c8138cf462882a993cc610', 'definer', 'service_role'],
    ARRAY['public.withdraw_market_pass_refund_request(uuid,uuid)', '79efa01227e27bb94d2e541530f5bdbd', 'definer', 'service_role'],
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4', 'invoker', 'internal'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '80690faa489e0986ba6e53754b74d3f6', 'definer', 'service_role']
  ];
  v_table text[] := ARRAY['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants',
    'market_pass_refund_requests', 'market_pass_reminders'];
  -- 트리거 전체 정의(WHEN 절 포함). 함수 이름은 search_path 에 따라 public. 이 붙기도 해서 비교 전에 뗀다.
  v_trigger text[][] := ARRAY[
    ARRAY['public.market_pass_products', 'market_pass_products_guard',
          'CREATE TRIGGER market_pass_products_guard BEFORE DELETE OR UPDATE ON public.market_pass_products FOR EACH ROW EXECUTE FUNCTION guard_market_pass_product_mutation()'],
    ARRAY['public.market_pass_checkout_acks', 'market_pass_checkout_acks_append_only',
          'CREATE TRIGGER market_pass_checkout_acks_append_only BEFORE DELETE OR UPDATE ON public.market_pass_checkout_acks FOR EACH ROW EXECUTE FUNCTION guard_market_pass_append_only()'],
    ARRAY['public.market_pass_orders', 'market_pass_orders_guard',
          'CREATE TRIGGER market_pass_orders_guard BEFORE INSERT OR DELETE OR UPDATE ON public.market_pass_orders FOR EACH ROW EXECUTE FUNCTION guard_market_pass_order_mutation()'],
    ARRAY['public.market_pass_grants', 'market_pass_grants_guard',
          'CREATE TRIGGER market_pass_grants_guard BEFORE INSERT OR UPDATE ON public.market_pass_grants FOR EACH ROW EXECUTE FUNCTION guard_market_pass_grant_mutation()'],
    ARRAY['public.market_pass_refund_requests', 'market_pass_refund_requests_guard',
          'CREATE TRIGGER market_pass_refund_requests_guard BEFORE INSERT OR DELETE OR UPDATE ON public.market_pass_refund_requests FOR EACH ROW EXECUTE FUNCTION guard_market_pass_refund_request_mutation()'],
    ARRAY['public.market_pass_refund_requests', 'admin_event_on_market_pass_refund_requested',
          'CREATE TRIGGER admin_event_on_market_pass_refund_requested AFTER INSERT ON public.market_pass_refund_requests FOR EACH ROW WHEN ((new.origin = ''member_request''::text)) EXECUTE FUNCTION admin_event_on_market_pass_refund_requested()'],
    ARRAY['public.market_pass_refund_requests', 'admin_event_on_market_pass_refund_withdrawn',
          'CREATE TRIGGER admin_event_on_market_pass_refund_withdrawn AFTER UPDATE ON public.market_pass_refund_requests FOR EACH ROW WHEN (((old.status = ''requested''::text) AND (new.status = ''withdrawn''::text))) EXECUTE FUNCTION admin_event_on_market_pass_refund_withdrawn()']
  ];
  v_name text;
  v_expected text;
  v_proc record;
  i integer;
BEGIN
  IF array_length(v_fn, 1) <> 53 THEN
    RAISE EXCEPTION 'VERIFY: function list size';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.prosecdef IS DISTINCT FROM (v_fn[i][3] = 'definer') OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}' THEN
      RAISE EXCEPTION 'VERIFY: % security/search_path', v_fn[i][1];
    END IF;
    -- PUBLIC·anon·authenticated 에 EXECUTE 없음(새 함수 중 authenticated 예외는 M3 의 get_my_market_pass_payments 하나뿐)
    v_expected := CASE v_fn[i][4] WHEN 'service_role' THEN '{postgres=X/postgres,service_role=X/postgres}' ELSE '{postgres=X/postgres}' END;
    IF v_proc.acl IS DISTINCT FROM v_expected THEN
      RAISE EXCEPTION 'VERIFY: % ACL (%)', v_fn[i][1], v_proc.acl;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 성질: 판정 함수는 VOLATILE(3-6 — STABLE 이면 기다리던 다운로드 기록을 놓친다), 재정의 두 함수는 바탕과 같음(13-2 7판)
  IF (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)'::regprocedure) <> 'v'
     OR (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) <> 'i'
     OR (SELECT p.provolatile FROM pg_proc p WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) <> 'v' THEN
    RAISE EXCEPTION 'VERIFY: function volatility';
  END IF;
  -- 새 표: RLS 켬·정책 없음·ACL(서비스 키는 읽기만 — anon·authenticated 없음, 예외 없음)
  FOREACH v_name IN ARRAY v_table LOOP
    IF NOT (SELECT c.relrowsecurity FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass)
       OR EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = v_name)
       OR (SELECT c.relacl::text FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass) IS DISTINCT FROM '{postgres=arwdDxtm/postgres,service_role=r/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: table % RLS/ACL', v_name;
    END IF;
  END LOOP;
  -- 트리거
  FOR i IN 1 .. array_length(v_trigger, 1) LOOP
    IF (SELECT replace(pg_get_triggerdef(t.oid), 'EXECUTE FUNCTION public.', 'EXECUTE FUNCTION ') FROM pg_trigger t
         WHERE t.tgrelid = v_trigger[i][1]::regclass AND t.tgname = v_trigger[i][2] AND NOT t.tgisinternal) IS DISTINCT FROM v_trigger[i][3] THEN
      RAISE EXCEPTION 'VERIFY: trigger %', v_trigger[i][2];
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_trigger t
       WHERE NOT t.tgisinternal AND t.tgrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)) <> array_length(v_trigger, 1) THEN
    RAISE EXCEPTION 'VERIFY: unexpected triggers on market pass tables';
  END IF;
  -- 새 표에서 기존 표로 가는 FK 는 M2 에 없다(profiles·market_download_events FK 는 M4)
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.conrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)
                AND c.confrelid NOT IN (SELECT ('public.' || x)::regclass FROM unnest(v_table) x))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.contype = 'f' AND c.conrelid = 'public.market_download_events'::regclass
                  AND c.confrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)) THEN
    RAISE EXCEPTION 'VERIFY: foreign key between market pass tables and existing tables';
  END IF;
  -- 열린 환불 작업 유일 인덱스(열린 상태 집합 정본 — 4-2 ④)
  IF pg_get_indexdef('public.market_pass_refund_requests_one_open'::regclass)
     IS DISTINCT FROM 'CREATE UNIQUE INDEX market_pass_refund_requests_one_open ON public.market_pass_refund_requests USING btree (grant_id) WHERE (status = ANY (ARRAY[''requested''::text, ''processing''::text, ''retryable_failed''::text, ''manual_required''::text]))' THEN
    RAISE EXCEPTION 'VERIFY: one open refund request index';
  END IF;
  -- 설정 2키: 정책 검사 통과·공개 꺼짐·메일 꺼짐, 문구는 version 만
  IF (public.market_pass_policy_value() ->> 'openToMembers') IS DISTINCT FROM 'false'
     OR (public.market_pass_policy_value() ->> 'emailEnabled') IS DISTINCT FROM 'false'
     OR (SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_content') IS DISTINCT FROM '{"version": 1}'::jsonb
     OR public.market_pass_content_valid((SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_content')) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: market pass settings';
  END IF;
  -- 상품 2행: 국어·영어 판매 꺼짐
  IF (SELECT string_agg(p.workspace_subject || ':' || p.price || ':' || p.duration_days || ':' || p.sales_enabled::text, ',' ORDER BY p.sort_order)
        FROM public.market_pass_products p) IS DISTINCT FROM 'korean:300000:365:false,english:300000:365:false' THEN
    RAISE EXCEPTION 'VERIFY: market pass products';
  END IF;
  -- 권한 이름 26개(바탕 24 + passes.* 2)
  IF array_length(regexp_split_to_array(substring(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)
        FROM 'ANY \(ARRAY\[(.*?)\]::text\[\]\)'), ','), 1) <> 26 THEN
    RAISE EXCEPTION 'VERIFY: permission list';
  END IF;
  -- 지금 회원 알림 문구 값이 새 검사로도 그대로 통과(종류를 더했을 뿐 — 값은 시행 스크립트 전이라 회원권 종류 없음)
  IF current_setting('market_pass.m2_notification_texts_ok', true) = 'on'
     AND public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts no longer passes';
  END IF;
END;
$verify_market_pass_core$;
$rh_src_m2$;
  INSERT INTO _rh_log (test, msg) VALUES ('copy', 'M2 light 적용(사본의 사전 확인·VERIFY 통과)');
END
$rh_copy_m2$;

-- ===== 사본: M3 =====
DO $rh_copy_m3$
BEGIN
  PERFORM pg_temp.guard();
  EXECUTE $rh_src_m3$-- 32번 묶음 M3: 결제 공통 장치에 회원권을 잇는다 — 점검 스냅숏(내부)·판매 보고서 줄·회원 결제 내역·관리자 목록(새 함수 4개),
--   자동 점검·재개 점검·탈퇴 판정 재정의(계획 docs/plan-bundle32-annual-pass.md 8판 5-9·6-7·7-7·11-5·11-6·13-1~13-3, 대표 답 4차 ⓕ 24시간).
-- 재정의(바탕 원문 그대로 두고 바뀐 곳만 '-- [32번] 시작' … '-- [32번] 끝' 표지 구역에 넣었다. 고친 바탕 줄은 구역 안에 '-- [32번 원래] <바탕 줄>' 로 남긴다 —
--   원래 줄의 접두어를 벗기고 → 구역의 나머지 줄을 지우고 → 표지 줄을 지우면 바탕 원문과 글자까지 같다. VERIFY 가 적용 뒤 pg_get_functiondef 로 이 절차를 돈다):
--   enforce_payment_reconciliation_health()          바탕 e563ade9c072b09e26844b655e918755 — 충전 판정·스위치 변경 뒤, 마지막 RETURN 앞에 회원권 격리 블록.
--                                                     오류가 나도 enforce·finish_payment_reconciliation_run 을 되돌리지 않는다(경보만, 판매는 끄지 않음).
--   payapp_sales_resume_blockers()                   바탕 edbb1eb553719198ffa9f9bc0d3aca4c — 기존 키 세 개에 회원권 수를 더한다(resume_payment_sales 는 기존 키만 읽음).
--   member_withdrawal_facts(uuid,boolean)            바탕 5515bae5fb739403517db0a5c44bf0a7 — 회원권 주문 uuid·주문번호·mul_no 를 경보·통보 판정에 합치고,
--                                                     v_has_orders·MARKET_PASS_ORDER·passRefunds·passOrders·refundPeriodOpen·providerUnverified·activePasses 를 더한다.
--                                                     충전 쪽 줄은 한 글자도 바꾸지 않았다(특히 refund_requests 의 'pending_review').
-- 회원권 경보와 이 파일(M2 함수가 남기는 경보 포함 — M2 머리말):
--   · details.payment_order_id = 회원권 주문 uuid(또는 order_id = 주문번호·mul_no)인 경보는 v_order_id_texts·v_order_keys·v_mul_nos 를 거쳐
--     그 주문 회원의 탈퇴를 막는다 — PASS_REFUND_CANCEL_FEEDBACK_IGNORED, preparing 결제의 PAYAPP_FEEDBACK_MISMATCH,
--     PASS_REFERENCE_MISMATCH_CANCEL(var1 주문 B 의 회원), B 의 PAYAPP_DOUBLE_REFUND_SUSPECTED, PASS_CANCEL_REQUEST_UNCONFIRMED(ⓔ) 등.
--   · dedupe_key·pass_order_uuid·pass_request_id 만 담는 경보는 탈퇴를 막지 않는다 — PASS_HELD_OR_CLOSED_ORDER_FEEDBACK_MISMATCH,
--     PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK, PASS_CLOSED_ORDER_PAID_FEEDBACK, store 의 PASS_MUL_NO_MISMATCH·PASS_MUL_NO_DUPLICATED,
--     이 파일의 묶음 경보(PASS_PAID_UNFULFILLED·PASS_MONEY_REVIEW·PASS_CANCEL_MARKER_STALE(_FROZEN)·PASS_HEALTH_CHECK_*)와 ⓓ·ⓕ.
--   · 판매를 끄는 것은 ⓐ 미부여 결제·ⓑ 취소 표식 미처리(기간 active)·ⓒ 돈 위험 manual_review 코드뿐이다. PASS_REFERENCE_MISMATCH_CANCEL·
--     PAYAPP_EXTERNAL_CANCEL·PAYMENT_FOR_WITHDRAWN_MEMBER 는 ⓒ 목록에 없다.
--   · mark_market_pass_order_terminal(M2)이 manual_review 로 보낼 때 남기는 주문별 경보(PAYAPP_READY_CANCEL_FAILED 등)와 ⓒ 의 묶음 경보 PASS_MONEY_REVIEW
--     는 코드·키가 달라 둘 다 남는다(충전도 주문별 경보 + 묶음 PAYAPP_MONEY_RISK_REVIEW). 판매 중지는 ⓒ 한 번뿐이다.
--   · 잘못 붙은 결제(B1 — reference_mismatch_order_id): A 는 ⑦ 의 PAYAPP_EXTERNAL_CANCEL(ⓒ 밖), B 는 manual_review(PAYAPP_FEEDBACK_MISMATCH)면 ⓒ 로
--     판매를 끈다(대표가 B 를 '취소됨'+콘솔 취소로 닫을 때까지). ⓔ 는 결제 취소가 A 에 기록된 B 를 '확인됨'으로 본다.
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다. 기존 표는 잠그지 않는다(재정의 함수 호출이 잠깐 기다린다).
-- 되돌리기: supabase/rollback/20270102102000_market_pass_payment_hooks_down.sql(회원권 주문이 있으면 멈춘다 — 계획 13-3).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_market_pass_payment_hooks$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-07 운영), 성질 provolatile:prosecdef:proacl}
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', 'e563ade9c072b09e26844b655e918755', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.payapp_sales_resume_blockers()', 'edbb1eb553719198ffa9f9bc0d3aca4c', 's:true:{postgres=X/postgres}'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7', 's:false:{postgres=X/postgres}']
  ];
  -- 그대로여야 하는 함수(계획 13-2 — 재정의 함수의 호출처·호출 대상, 2026-12-07 운영)
  v_same text[][] := ARRAY[
    ARRAY['public.resume_payment_sales(text,text,text)', 'e7b96a67c126f1a3487195d92f4c419b'],
    ARRAY['public.finish_payment_reconciliation_run(uuid,boolean,text,text)', 'd9d754c1300c8641329367eccfcbcae8'],
    ARRAY['public.start_payment_reconciliation_run(integer)', '3c2067d65937d6923c0a71cd0bd11aee'],
    ARRAY['public.record_payment_alert(text,text,text,jsonb)', '80ee3155bf958c47a908fba4b28935e1'],
    ARRAY['public.admin_event_on_payment_alert()', '3bd4d1cea79baff5f3df0b74939b6142'],
    ARRAY['public.payment_reconciliation_backlog_count()', '10f3f57e2ab0d61a2077b0275cf02944'],
    ARRAY['public.claim_payment_reconciliation_batch(uuid,integer)', '26567994cbcc1d09c913cc217f07b945'],
    ARRAY['public.report_payment_lines(timestamp with time zone,timestamp with time zone)', 'eea284e02f0e13853fbd9364c2e571eb'],
    ARRAY['public.report_charge_daily(timestamp with time zone,timestamp with time zone)', '461efe8a5817b91bcf1221be8a4ea9ba'],
    ARRAY['public.get_my_payment_history()', '52fbe28515d3f5900665fab810423029'],
    ARRAY['public.anonymize_member(uuid,uuid,text,uuid,integer,text,boolean,text,text,boolean,boolean)', '1346d870d3623abae580a011b0484339'],
    ARRAY['public.member_withdrawal_policy_days(text)', '1d0423cf3639ed71564149ffe632f733'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d']
  ];
  v_new_fn text[] := ARRAY['market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin'];
  v_md5 text;
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_fn[i][1];
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % has overloads', v_fn[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_fn[i][1])));
    IF v_md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_fn[i][1], v_md5;
    END IF;
    IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]))
       IS DISTINCT FROM v_fn[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: % properties changed', v_fn[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 앞 파일(M2) 적용됨: 회원권 표·M2 함수, 그리고 M4 는 아직(번호 순서)
  IF to_regclass('public.market_pass_orders') IS NULL OR to_regclass('public.market_pass_refund_requests') IS NULL
     OR to_regprocedure('public.market_pass_refund_deadline(uuid)') IS NULL
     OR to_regprocedure('public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)') IS NULL
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public' AND c.table_name = 'market_pass_orders'
                     AND c.column_name = 'reference_mismatch_order_id') THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  FOREACH v_name IN ARRAY v_new_fn LOOP
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102102000', '20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M3+ versions already recorded';
  END IF;
  -- 점검 함수의 운영 호출처: 대사 종료(finish)만 함수에서 부른다(계획 6-7 4판 — 다른 함수가 부르면 격리 판단이 달라진다)
  IF (SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%enforce_payment_reconciliation_health(%'
         AND p.proname <> 'enforce_payment_reconciliation_health') IS DISTINCT FROM 'finish_payment_reconciliation_run'
     OR (SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p
          WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%payapp_sales_resume_blockers(%'
            AND p.proname <> 'payapp_sales_resume_blockers') IS DISTINCT FROM 'resume_payment_sales' THEN
    RAISE EXCEPTION 'PRECHECK: callers of health/resume blockers changed';
  END IF;
END;
$precheck_market_pass_payment_hooks$;

-- 1. 회원권 점검 스냅숏(내부 — postgres 만, STABLE: 읽기만, 계획 6-7 ⓐ~ⓕ). 판매를 꺼야 하는지·경보 후보를 jsonb 로 돌려준다.
--   부분 인덱스(미부여 결제·미처리 취소 표식·열린 주문·열린 환불 작업)를 타는 조회만 쓴다.
--   ⓐⓑⓒ 경보는 주문별이 아니라 묶음 경보(dedupe_key 고정 — 충전 PAYAPP_PAID_UNFULFILLED 와 같은 꼴, 회원을 찾는 키 없음)이고 조건이 0 이 되면
--   점검이 해소한다. 주문별 경보는 M2 함수가 이미 남긴다(mark_market_pass_order_terminal 의 PAYAPP_READY_CANCEL_FAILED 등 — 겹쳐도 코드·키가 달라 둘 다 남음).
--   PASS_REFERENCE_MISMATCH_CANCEL 은 판매 중지 조건이 아니다(그 B 주문은 ⓒ 의 실패 코드로 이미 걸리거나 결제 증거 없이 끝난 주문).
CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_pass_health_snapshot$
DECLARE
  v_suffix text := ' — 관리자 > 회원권(/admin/passes)에서 대표가 처리';
  v_unfulfilled integer;
  v_unfulfilled_ids jsonb;
  v_money integer;
  v_money_ids jsonb;
  v_cancel_active integer;
  v_cancel_frozen integer;
  v_cancel_ids jsonb;
  v_alerts jsonb := '[]'::jsonb;
  v_stop_code text;
BEGIN
  -- ⓐ 결제가 확인됐는데(통보 결제완료 또는 관리자 결제 확인) 10분 넘게 미부여(상태가 아니라 취소 표식·닫힘으로 거른다 — 탈퇴 보류 주문 포함).
  --   관리자 결제 확인은 같은 거래에서 부여하므로 정상이면 미부여로 남지 않는다 — 남는 것은 그 사이 탈퇴해 보류된 주문뿐(ⓒ 밖이라 여기서 잡는다).
  SELECT count(*)::integer, COALESCE(jsonb_agg(o.id ORDER BY o.paid_at) FILTER (WHERE o.rn <= 20), '[]'::jsonb)
    INTO v_unfulfilled, v_unfulfilled_ids
    FROM (SELECT x.id, COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at) AS paid_at,
                 row_number() OVER (ORDER BY COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at)) AS rn
            FROM public.market_pass_orders x
           WHERE x.grant_id IS NULL AND x.closed_without_grant_at IS NULL
             AND (x.paid_feedback_at IS NOT NULL OR x.admin_paid_confirmed_at IS NOT NULL)
             AND COALESCE(x.paid_feedback_at, x.admin_paid_confirmed_at) <= now() - interval '10 minutes'
             AND x.cancel_feedback_at IS NULL AND x.partial_cancel_feedback_at IS NULL) o;
  -- ⓒ 돈 위험 수동 확인(PAYAPP_EXTERNAL_CANCEL·PAYMENT_FOR_WITHDRAWN_MEMBER 는 넣지 않는다)
  SELECT count(*)::integer, COALESCE(jsonb_agg(o.id ORDER BY o.updated_at) FILTER (WHERE o.rn <= 20), '[]'::jsonb)
    INTO v_money, v_money_ids
    FROM (SELECT x.id, x.updated_at, row_number() OVER (ORDER BY x.updated_at) AS rn
            FROM public.market_pass_orders x
           WHERE x.status = 'manual_review'
             AND x.failure_code IN ('PAYAPP_FEEDBACK_MISMATCH', 'PASS_MUL_NO_DUPLICATED', 'PAYAPP_PARTIAL_CANCEL',
                                    'PAYAPP_READY_CANCEL_FAILED', 'PASS_FULFILLMENT_RETRY_EXHAUSTED', 'PAYAPP_CANCEL_HANDLING_FAILED')) o;
  -- ⓑ 취소 표식 10분 넘게 미처리: 기간이 active 일 때만 판매 중지, 그 밖(기간 없음·refund_pending·held·revoked·refunded)은 경고만
  SELECT count(*) FILTER (WHERE g.status = 'active')::integer,
         count(*) FILTER (WHERE g.status IS DISTINCT FROM 'active')::integer,
         COALESCE(jsonb_agg(o.id) FILTER (WHERE g.status = 'active'), '[]'::jsonb)
    INTO v_cancel_active, v_cancel_frozen, v_cancel_ids
    FROM (SELECT x.id, x.grant_id FROM public.market_pass_orders x
           WHERE x.cancel_feedback_at IS NOT NULL AND x.cancel_processed_at IS NULL AND x.cancel_feedback_at <= now() - interval '10 minutes'
          UNION
          SELECT x.id, x.grant_id FROM public.market_pass_orders x
           WHERE x.partial_cancel_feedback_at IS NOT NULL AND x.partial_cancel_processed_at IS NULL
             AND x.partial_cancel_feedback_at <= now() - interval '10 minutes') o
    LEFT JOIN public.market_pass_grants g ON g.id = o.grant_id;

  IF v_unfulfilled > 0 THEN
    v_stop_code := 'PASS_PAID_UNFULFILLED';
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_PAID_UNFULFILLED', 'severity', 'critical',
      'message', '결제완료가 기록됐지만 10분 넘게 회원권 기간이 부여되지 않은 주문이 있어 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:paid_unfulfilled', 'count', v_unfulfilled, 'pass_order_uuids', v_unfulfilled_ids)));
  END IF;
  IF v_cancel_active > 0 THEN
    v_stop_code := COALESCE(v_stop_code, 'PASS_CANCEL_MARKER_STALE');
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_CANCEL_MARKER_STALE', 'severity', 'critical',
      'message', '페이앱 취소 통보 처리가 10분 넘게 끝나지 않았고 회원권 기간이 이용 중이라 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:cancel_marker_stale', 'count', v_cancel_active, 'pass_order_uuids', v_cancel_ids)));
  END IF;
  IF v_money > 0 THEN
    v_stop_code := COALESCE(v_stop_code, 'PASS_MONEY_REVIEW');
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_MONEY_REVIEW', 'severity', 'critical',
      'message', '돈이 걸린 회원권 주문 수동 확인이 있어 페이앱 판매를 멈췄습니다' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:money_review', 'count', v_money, 'pass_order_uuids', v_money_ids)));
  END IF;
  IF v_cancel_frozen > 0 THEN
    v_alerts := v_alerts || jsonb_build_array(jsonb_build_object('code', 'PASS_CANCEL_MARKER_STALE_FROZEN', 'severity', 'warning',
      'message', '페이앱 취소 통보 처리가 10분 넘게 끝나지 않은 회원권 주문이 있습니다(기간은 이미 막혀 있거나 없음)' || v_suffix,
      'details', jsonb_build_object('dedupe_key', 'pass_health:cancel_marker_stale_frozen', 'count', v_cancel_frozen)));
  END IF;
  -- ⓓ 20분 넘게 processing 인 환불(대사의 10분 재처리 대기 전환이 멈춤) — 요청마다, 회원을 찾는 키 없음
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_REFUND_PROCESSING_STUCK_UNREQUEUED', 'severity', 'warning',
           'message', '회원권 환불이 20분 넘게 처리 중입니다(회원권 대사가 멈췄을 수 있음). 페이앱 관리자에서 취소 여부를 확인하세요' || v_suffix,
           'details', jsonb_build_object('dedupe_key', 'pass_refund_stuck_unrequeued:' || r.id, 'pass_request_id', r.id, 'last_attempt_at', r.last_attempt_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT q.id, q.last_attempt_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'processing' AND q.last_attempt_at <= now() - interval '20 minutes'
           ORDER BY q.last_attempt_at LIMIT 50) r;
  -- ⓔ 돈을 돌려줬다고 닫았는데 승인취소 통보로 확인되지 않음(취소 요청 7일·콘솔 취소 24시간 — 점검 규칙값). 주문별(payment_order_id —
  --   열린 동안 그 회원 탈퇴를 막는다, 대표 [취소 요청 확인]으로 풀림). B1: 이 주문의 결제 취소가 다른 주문(A)에 기록됐으면 확인된 것으로 본다.
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_CANCEL_REQUEST_UNCONFIRMED', 'severity', 'warning',
           'message', '돌려준 것으로 닫은 회원권 결제가 페이앱 승인취소 통보로 확인되지 않았습니다. 페이앱 콘솔을 확인한 뒤 [취소 요청 확인]으로 기록하세요' || v_suffix,
           'details', jsonb_build_object('payment_order_id', c.id, 'mul_no', c.mul_no, 'closed_method', c.method, 'closed_at', c.closed_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT u.* FROM (
          SELECT o.id, o.mul_no, o.closed_without_grant_method AS method, o.closed_without_grant_at AS closed_at
            FROM public.market_pass_orders o
           WHERE o.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
             AND o.cancel_feedback_at IS NULL AND o.cancel_request_confirmed_at IS NULL
             AND o.closed_without_grant_at <= now() - CASE o.closed_without_grant_method WHEN 'payapp_cancel_request' THEN interval '7 days' ELSE interval '24 hours' END
             AND NOT EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id AND a.cancel_feedback_at IS NOT NULL)
          UNION
          SELECT o.id, o.mul_no, r.external_method, r.completed_at
            FROM public.market_pass_refund_requests r
            JOIN public.market_pass_orders o ON o.id = r.order_id
           WHERE r.status = 'completed' AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
             AND r.provider_cancel_succeeded_at IS NULL
             AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
             AND o.cancel_request_confirmed_at IS NULL
             AND r.completed_at <= now() - CASE r.external_method WHEN 'payapp_cancel_request' THEN interval '7 days' ELSE interval '24 hours' END
          ) u ORDER BY u.closed_at LIMIT 50) c;
  -- ⓕ 회원 [환불 요청]이 24시간 넘게 requested(점검 규칙값 — 대표 답 4차). 회원·주문·mul_no 키 없음(탈퇴는 inProgress.passRefunds 가 막음)
  SELECT v_alerts || COALESCE(jsonb_agg(jsonb_build_object('code', 'PASS_REFUND_REQUEST_WAITING', 'severity', 'warning',
           'message', '회원권 환불 요청이 24시간 넘게 처리되지 않았습니다' || v_suffix,
           'details', jsonb_build_object('dedupe_key', 'pass_refund_request_waiting:' || w.id, 'pass_request_id', w.id, 'requested_at', w.requested_at))), '[]'::jsonb)
    INTO v_alerts
    FROM (SELECT q.id, q.requested_at FROM public.market_pass_refund_requests q
           WHERE q.status = 'requested' AND q.requested_at <= now() - interval '24 hours'
           ORDER BY q.requested_at LIMIT 50) w;

  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_unfulfilled,
    'money_review_count', v_money,
    'cancel_unprocessed_active_count', v_cancel_active,
    'cancel_unprocessed_frozen_count', v_cancel_frozen,
    'stop_sales', v_unfulfilled > 0 OR v_money > 0 OR v_cancel_active > 0,
    'stop_code', v_stop_code,
    'alerts', v_alerts);
END;
$fn_market_pass_health_snapshot$;

-- 2. 판매 보고서 '회원권' 구역 줄(계획 5-9·11-6 — 23번 report_payment_lines 와 같은 열 이름·순서에 과목 열을 끝에 더함).
--   결제 줄(pass_payment) = 기간을 부여한 주문(결제 시각 paid_at_effective = COALESCE(approved_at, paid_feedback_at, admin_paid_confirmed_at)),
--   환불 줄(pass_refund) = 완료된 환불 작업 전부(회원 요청·외부 취소·부분취소 — 환불 시각 completed_at). requested·rejected·withdrawn·dismissed 는 줄이 아니다.
--   부여 없이 닫은 주문은 결제·환불 줄 모두 없다(받은 돈을 그대로 돌려줌). plan_name 열에는 상품명 스냅샷을 담는다(CSV 열 모양을 충전과 맞춤).
CREATE OR REPLACE FUNCTION public.report_market_pass_lines(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS TABLE(line_kind text, order_id text, payment_request_id text, payment_method_code text, payment_method_label text, plan_name text, order_status text, amount integer, vat integer, supply_amount integer, paid_at timestamp with time zone, refunded_at timestamp with time zone, refund_origin text, external_method text, workspace_subject text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_market_pass_lines$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '366 days' THEN
    RAISE EXCEPTION 'SALES_REPORT_PERIOD_INVALID';
  END IF;
  RETURN QUERY
  SELECT x.line_kind, x.order_id, x.payment_request_id, x.payment_method_code, x.payment_method_label, x.plan_name, x.order_status,
         x.amount, x.vat, x.amount - x.vat, x.paid_at, x.refunded_at, x.refund_origin, x.external_method, x.workspace_subject
    FROM (
      SELECT 'pass_payment'::text AS line_kind, o.order_id, o.mul_no AS payment_request_id, o.payment_method_code,
             COALESCE(pm.label, o.payment_method_code) AS payment_method_label, o.product_name_snapshot AS plan_name, o.status AS order_status,
             o.expected_amount AS amount, o.vat_amount AS vat, COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) AS paid_at,
             NULL::timestamptz AS refunded_at, NULL::text AS refund_origin, NULL::text AS external_method, o.workspace_subject,
             COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) AS sort_at
        FROM public.market_pass_orders o
        LEFT JOIN public.payment_methods pm ON pm.code = o.payment_method_code AND pm.provider = o.provider
       WHERE o.grant_id IS NOT NULL
         AND COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) >= p_from
         AND COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) < p_to
      UNION ALL
      SELECT 'pass_refund'::text, o.order_id, o.mul_no, o.payment_method_code,
             COALESCE(pm.label, o.payment_method_code), o.product_name_snapshot, o.status,
             r.refund_amount, round(r.refund_amount::numeric / 11)::integer, COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
             r.completed_at, r.origin, r.external_method, o.workspace_subject, r.completed_at
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.payment_methods pm ON pm.code = o.payment_method_code AND pm.provider = o.provider
       WHERE r.status = 'completed' AND r.completed_at >= p_from AND r.completed_at < p_to
    ) x
   ORDER BY x.sort_at, x.line_kind, x.order_id;
END;
$fn_report_market_pass_lines$;

-- 3. 회원 본인 회원권 결제 내역(새 함수 중 유일한 authenticated EXECUTE — 4-2. auth.uid() 본인).
--   반환 열(못 박음): 주문 uuid·주문번호·상품명·과목·금액·상태·결제 시각·환불액·환불 시각. mul_no·pay_url·request_fingerprint·회원 id 없음.
--   기간을 부여한 주문만(충전 get_my_payment_history 가 지급된 결제만 보이는 것과 같음).
CREATE OR REPLACE FUNCTION public.get_my_market_pass_payments()
 RETURNS TABLE(id uuid, order_id text, product_name text, workspace_subject text, amount integer, status text, paid_at timestamp with time zone, refunded_amount integer, refunded_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_my_market_pass_payments$
  SELECT o.id, o.order_id, o.product_name_snapshot, o.workspace_subject, o.expected_amount, o.status,
         COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
         COALESCE((SELECT sum(r.refund_amount) FROM public.market_pass_refund_requests r
                    WHERE r.order_id = o.id AND r.status = 'completed'), 0)::integer,
         (SELECT max(r.completed_at) FROM public.market_pass_refund_requests r WHERE r.order_id = o.id AND r.status = 'completed')
    FROM public.market_pass_orders o
   WHERE o.user_id = (SELECT auth.uid())
     AND o.grant_id IS NOT NULL
   ORDER BY COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at) DESC;
$fn_get_my_market_pass_payments$;

-- 4. 관리자 목록(서비스 키 — 화면 가드 passes.view 는 route 가 본다, 5-9·11-5). 필터 p_filters:
--   email(포함 검색)·userId·workspaceSubject·grantStatus·limit(1~200, 기본 50)·offset. 돌려주는 것:
--   products(대상 자료 수·'판매 중 · 대상 0개' 경고), refundRequests(requested — 요청 시각 순·지금 처리 모드 판정·ⓕ 경보 열림),
--   openRefundJobs(그 밖 열린 작업), manualReviewOrders(관측 금액·통보 여부·잘못 붙은 결제(B1) 표시·탈퇴 보류 여부),
--   cancelRequestUnconfirmed(ⓔ 대상 — 시간 기준 없이, 경보 열림 여부), grants(필터 목록 — 다운로드 수·지금 환불 가능·뒤 기간 대기),
--   requestHistory(필터 회원의 철회·거절 이력 — 거절 때 판정 결과·회원에게 보인 사유).
CREATE OR REPLACE FUNCTION public.list_market_pass_admin(p_filters jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_market_pass_admin$
DECLARE
  v_filters jsonb := COALESCE(p_filters, '{}'::jsonb);
  v_email text := NULLIF(btrim(v_filters ->> 'email'), '');
  v_user uuid;
  v_subject text := NULLIF(btrim(v_filters ->> 'workspaceSubject'), '');
  v_status text := NULLIF(btrim(v_filters ->> 'grantStatus'), '');
  v_limit integer := 50;
  v_offset integer := 0;
  v_result jsonb;
BEGIN
  IF jsonb_typeof(v_filters) <> 'object'
     OR (v_filters ? 'userId' AND (v_filters ->> 'userId') !~ '^[0-9a-fA-F-]{36}$')
     OR (v_filters ? 'limit' AND (v_filters ->> 'limit') !~ '^[0-9]{1,3}$')
     OR (v_filters ? 'offset' AND (v_filters ->> 'offset') !~ '^[0-9]{1,6}$')
     OR (v_email IS NOT NULL AND char_length(v_email) > 200) THEN
    RAISE EXCEPTION 'PASS_INPUT_INVALID';
  END IF;
  v_user := (v_filters ->> 'userId')::uuid;
  IF v_filters ? 'limit' THEN v_limit := LEAST(GREATEST((v_filters ->> 'limit')::integer, 1), 200); END IF;
  IF v_filters ? 'offset' THEN v_offset := (v_filters ->> 'offset')::integer; END IF;

  SELECT jsonb_build_object(
    'products', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('productId', p.id, 'workspaceSubject', p.workspace_subject, 'subjectLabel', p.subject_label,
               'displayName', p.display_name, 'price', p.price, 'durationDays', p.duration_days, 'salesEnabled', p.sales_enabled,
               'sortOrder', p.sort_order, 'revision', p.revision, 'updatedAt', p.updated_at, 'itemCount', c.n,
               'salesWithoutItems', p.sales_enabled AND c.n = 0) ORDER BY p.sort_order, p.workspace_subject)
        FROM public.market_pass_products p
        CROSS JOIN LATERAL (SELECT count(*)::integer AS n FROM public.market_items i
                             WHERE i.workspace_subject = p.workspace_subject AND i.status = 'published' AND i.is_active
                               AND i.deleted_at IS NULL AND NOT i.pass_excluded) c), '[]'::jsonb),
    'refundRequests', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'userId', r.user_id, 'email', pr.email, 'workspaceSubject', g.workspace_subject,
               'amount', r.refund_amount, 'orderId', o.order_id, 'paidAt', COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
               'requestedAt', r.requested_at, 'deadlineAt', r.deadline_at, 'grantId', g.id, 'grantStartsAt', g.starts_at, 'grantEndsAt', g.ends_at,
               'adminConfirmedOnly', o.paid_feedback_at IS NULL AND o.admin_paid_confirmed_at IS NOT NULL,
               'eligibility', public.get_market_pass_refund_eligibility(r.grant_id, r.requested_at, r.id),
               'waitingAlertOpen', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
                                            WHERE a.resolved_at IS NULL AND a.code = 'PASS_REFUND_REQUEST_WAITING'
                                              AND a.details ->> 'pass_request_id' = r.id::text)) ORDER BY r.requested_at)
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_grants g ON g.id = r.grant_id
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.profiles pr ON pr.id = r.user_id
       WHERE r.status = 'requested'), '[]'::jsonb),
    'openRefundJobs', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'userId', r.user_id, 'email', pr.email, 'origin', r.origin, 'status', r.status,
               'failureCode', r.failure_code, 'amount', r.refund_amount, 'providerPartialCancelAmount', r.provider_partial_cancel_amount,
               'requestedAt', r.requested_at, 'processedAt', r.processed_at, 'lastAttemptAt', r.last_attempt_at,
               'providerCancelSucceededAt', r.provider_cancel_succeeded_at, 'orderId', o.order_id, 'orderUuid', o.id, 'mulNo', o.mul_no,
               'grantId', g.id, 'grantStatus', g.status, 'workspaceSubject', g.workspace_subject,
               'cancelMarker', o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL,
               'partialCancelMarker', o.partial_cancel_feedback_at IS NOT NULL,
               'referenceMismatchOrderId', o.reference_mismatch_order_id) ORDER BY r.created_at)
        FROM public.market_pass_refund_requests r
        JOIN public.market_pass_grants g ON g.id = r.grant_id
        JOIN public.market_pass_orders o ON o.id = r.order_id
        LEFT JOIN public.profiles pr ON pr.id = r.user_id
       WHERE r.status IN ('processing', 'retryable_failed', 'manual_required')), '[]'::jsonb),
    'manualReviewOrders', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('orderUuid', o.id, 'orderId', o.order_id, 'userId', o.user_id, 'email', pr.email,
               'workspaceSubject', o.workspace_subject, 'amount', o.expected_amount, 'failureCode', o.failure_code, 'reason', o.manual_review_reason,
               'mulNo', o.mul_no, 'observedPaidAmount', o.observed_paid_amount, 'paidFeedbackAt', o.paid_feedback_at, 'paidAmount', o.paid_amount,
               'adminPaidConfirmedAt', o.admin_paid_confirmed_at, 'hasGrant', o.grant_id IS NOT NULL,
               'cancelMarker', o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL,
               'partialCancelMarker', o.partial_cancel_feedback_at IS NOT NULL,
               'referenceMismatchOrderId', o.reference_mismatch_order_id,
               'paymentAttachedToOtherOrder', EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id),
               'withdrawnHold', EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e
                                         WHERE e.user_id = o.user_id AND e.kind = 'late_payment' AND e.ref_id = o.id),
               'memberWithdrawn', pr.withdrawn_at IS NOT NULL, 'updatedAt', o.updated_at) ORDER BY o.updated_at)
        FROM public.market_pass_orders o
        LEFT JOIN public.profiles pr ON pr.id = o.user_id
       WHERE o.status = 'manual_review'), '[]'::jsonb),
    'cancelRequestUnconfirmed', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('orderUuid', c.id, 'orderId', c.order_id, 'mulNo', c.mul_no, 'closedMethod', c.method,
               'closedAt', c.closed_at, 'alertOpen', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
                                                             WHERE a.resolved_at IS NULL AND a.code = 'PASS_CANCEL_REQUEST_UNCONFIRMED'
                                                               AND a.details ->> 'payment_order_id' = c.id::text)) ORDER BY c.closed_at)
        FROM (SELECT o.id, o.order_id, o.mul_no, o.closed_without_grant_method AS method, o.closed_without_grant_at AS closed_at
                FROM public.market_pass_orders o
               WHERE o.closed_without_grant_method IN ('payapp_cancel_request', 'provider_admin_cancel')
                 AND o.cancel_feedback_at IS NULL AND o.cancel_request_confirmed_at IS NULL
                 AND NOT EXISTS (SELECT 1 FROM public.market_pass_orders a WHERE a.reference_mismatch_order_id = o.id AND a.cancel_feedback_at IS NOT NULL)
              UNION
              SELECT o.id, o.order_id, o.mul_no, r.external_method, r.completed_at
                FROM public.market_pass_refund_requests r
                JOIN public.market_pass_orders o ON o.id = r.order_id
               WHERE r.status = 'completed' AND r.external_method IN ('payapp_cancel_request', 'provider_admin_cancel')
                 AND r.provider_cancel_succeeded_at IS NULL
                 AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
                 AND o.cancel_request_confirmed_at IS NULL) c), '[]'::jsonb),
    'grants', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('grantId', g.id, 'userId', g.user_id, 'email', pr.email, 'workspaceSubject', g.workspace_subject,
               'status', g.status, 'statusReason', g.status_reason, 'startsAt', g.starts_at, 'endsAt', g.ends_at, 'durationDays', g.duration_days,
               'orderUuid', o.id, 'orderId', o.order_id, 'orderStatus', o.status, 'mulNo', o.mul_no, 'amount', o.expected_amount,
               'paidAt', COALESCE(o.approved_at, o.paid_feedback_at, o.admin_paid_confirmed_at),
               'downloadCount', (SELECT count(*) FROM public.market_download_events e WHERE e.pass_grant_id = g.id AND e.event_target_type = 'pass_file'),
               'refundNow', public.get_market_pass_refund_eligibility(g.id, now(), NULL),
               'waitingBehindHold', g.starts_at > now() AND g.status = 'active'
                                    AND EXISTS (SELECT 1 FROM public.market_pass_grants h
                                                 WHERE h.user_id = g.user_id AND h.workspace_subject = g.workspace_subject
                                                   AND h.status IN ('refund_pending', 'held') AND h.starts_at < g.starts_at))
             ORDER BY g.starts_at DESC)
        FROM (SELECT gg.* FROM public.market_pass_grants gg
                LEFT JOIN public.profiles pp ON pp.id = gg.user_id
               WHERE (v_user IS NULL OR gg.user_id = v_user)
                 AND (v_email IS NULL OR strpos(lower(COALESCE(pp.email, '')), lower(v_email)) > 0)
                 AND (v_subject IS NULL OR gg.workspace_subject = v_subject)
                 AND (v_status IS NULL OR gg.status = v_status)
               ORDER BY gg.starts_at DESC
               LIMIT v_limit OFFSET v_offset) g
        JOIN public.market_pass_orders o ON o.id = g.order_id
        LEFT JOIN public.profiles pr ON pr.id = g.user_id), '[]'::jsonb),
    'requestHistory', CASE WHEN v_user IS NULL AND v_email IS NULL THEN '[]'::jsonb ELSE COALESCE((
      SELECT jsonb_agg(jsonb_build_object('requestId', r.id, 'grantId', r.grant_id, 'origin', r.origin, 'status', r.status,
               'requestedAt', r.requested_at, 'withdrawnAt', r.withdrawn_at, 'rejectedAt', r.rejected_at, 'rejectEligible', r.reject_eligible,
               'rejectMemberReason', r.reject_member_reason, 'completedAt', r.completed_at, 'externalMethod', r.external_method,
               'consoleResult', r.console_result, 'processedBy', r.processed_by, 'resolvedBy', r.resolved_by) ORDER BY r.created_at DESC)
        FROM public.market_pass_refund_requests r
        LEFT JOIN public.profiles pp ON pp.id = r.user_id
       WHERE (v_user IS NULL OR r.user_id = v_user)
         AND (v_email IS NULL OR strpos(lower(COALESCE(pp.email, '')), lower(v_email)) > 0)), '[]'::jsonb) END)
    INTO v_result;
  RETURN v_result;
END;
$fn_list_market_pass_admin$;

-- 5. 재정의 ①: 자동 점검(계획 6-7) — 바탕 e563ade9… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.enforce_payment_reconciliation_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_enforce_payment_reconciliation_health$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_stale_count integer;
  v_manual_count integer;
  v_backlog integer;
  v_scheduler_stale boolean;
  v_should_disable boolean;
  v_code text;
  v_message text;
  v_kakao_marker_active_count integer;
  v_kakao_marker_frozen_count integer;
  v_kakao_marker_disable boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
  v_payapp_cancel_frozen_count integer;
  v_payapp_scheduler_unhealthy boolean;
  v_payapp_disable boolean;
  v_payapp_code text;
  v_feedback_ack timestamptz;
  v_feedback_unprocessed_count integer;
  v_feedback_latest timestamptz;
-- [32번] 시작
  v_pass jsonb;
  v_pass_stop boolean := false;
  v_alert jsonb;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  SELECT COUNT(*)::integer
    INTO v_stale_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status IN ('confirming', 'fulfillment_pending')
     AND updated_at <= now() - interval '10 minutes';

  SELECT COUNT(*)::integer
    INTO v_manual_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status = 'manual_review';

  v_backlog := public.payment_reconciliation_backlog_count();
  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );
  v_should_disable := v_stale_count > 0
    OR v_manual_count > 0
    OR v_scheduler_stale
    OR v_scheduler.consecutive_failures >= 3;

  IF v_stale_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_STALE_PAYMENT';
    v_message := '10분 이상 완료되지 않은 카카오페이 승인 또는 지급 건이 있습니다.';
  ELSIF v_manual_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_MANUAL_REVIEW';
    v_message := '카카오페이 대사 수동 확인 건이 있습니다.';
  ELSIF v_scheduler.consecutive_failures >= 3 THEN
    v_code := 'PAYMENT_RECONCILIATION_REPEATED_FAILURE';
    v_message := '결제 대사 작업이 3회 연속 실패했습니다.';
  ELSIF v_scheduler_stale THEN
    v_code := 'PAYMENT_RECONCILIATION_SCHEDULER_STALE';
    v_message := '결제 대사 성공 기록이 15분 이상 갱신되지 않았습니다.';
  END IF;

  IF v_should_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_code
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (
      code,
      severity,
      message,
      details
    )
    SELECT
      v_code,
      'critical',
      v_message,
      jsonb_build_object(
        'stale_count', v_stale_count,
        'manual_review_count', v_manual_count,
        'backlog', v_backlog,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    WHERE NOT EXISTS (
      SELECT 1
        FROM public.payment_reconciliation_alerts pra
       WHERE pra.code = v_code
         AND pra.resolved_at IS NULL
    );
  END IF;

  -- 카카오 부분취소 표식 블록: 미처리 표식 + 크레딧 사용 가능이 10분을 넘으면 카카오 판매를 끈다.
  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_kakao_marker_active_count, v_kakao_marker_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'kakaopay'
     AND ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
     AND ppt.partial_cancel_processed_at IS NULL;

  v_kakao_marker_disable := v_kakao_marker_active_count > 0;

  IF v_kakao_marker_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = 'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED'
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED',
      'critical',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object('count', v_kakao_marker_active_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  ELSIF v_kakao_marker_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있음).',
      jsonb_build_object('count', v_kakao_marker_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 페이앱 블록: 돈이 걸린 위험만 판매를 끈다.
  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_payapp_cancel_active_count, v_payapp_cancel_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

  v_payapp_scheduler_unhealthy := v_scheduler_stale OR v_scheduler.consecutive_failures >= 3;

  v_payapp_disable := v_payapp_unfulfilled_count > 0
    OR v_payapp_money_review_count > 0
    OR v_payapp_cancel_active_count > 0
    OR v_payapp_scheduler_unhealthy;

  -- change_ticket에 남길 첫 code. 경보는 아래에서 조건마다 따로 남긴다.
  IF v_payapp_unfulfilled_count > 0 THEN
    v_payapp_code := 'PAYAPP_PAID_UNFULFILLED';
  ELSIF v_payapp_cancel_active_count > 0 THEN
    v_payapp_code := 'PAYAPP_CANCEL_UNPROCESSED';
  ELSIF v_payapp_money_review_count > 0 THEN
    v_payapp_code := 'PAYAPP_MONEY_RISK_REVIEW';
  ELSIF v_payapp_scheduler_unhealthy THEN
    v_payapp_code := 'PAYAPP_RECONCILIATION_UNHEALTHY';
  END IF;

  IF v_payapp_disable THEN
    UPDATE public.payment_runtime_config
       SET payapp_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_payapp_code
     WHERE id = true
       AND payapp_accepts_new_orders = true;
  END IF;

  -- 스케줄러 이상은 기존 블록이 이미 경보를 남기므로 돈 위험 조건만 페이앱 경보로 남긴다.
  -- 조건마다 따로 남겨 한 조건이 다른 조건(특히 취소 미처리)을 가리지 않게 한다.
  IF v_payapp_unfulfilled_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_PAID_UNFULFILLED',
      'critical',
      '결제완료가 기록됐지만 10분 넘게 크레딧이 지급되지 않은 페이앱 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_active_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED',
      'critical',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_money_review_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_MONEY_RISK_REVIEW',
      'critical',
      '돈이 걸린 페이앱 수동 확인 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있거나 지급 전).',
      jsonb_build_object('count', v_payapp_cancel_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 기록되지 않은 페이앱 통보: 경보만 남기고 판매는 끄지 않는다.
  -- 이미 확인(해소)된 경보가 덮은 시각 이후만 센다. 해소하면 다시 울리지 않는다.
  SELECT MAX((details->>'latest_received_at')::timestamptz)
    INTO v_feedback_ack
    FROM public.payment_reconciliation_alerts
   WHERE code = 'PAYAPP_FEEDBACK_UNPROCESSED';

  -- pending·failed는 payment_webhook_events_pending_idx, 표식 없이 ignored로 닫힌 취소 계열 통보는
  -- payment_webhook_events_ignored_cancel_idx를 타도록 두 부분으로 나눈다.
  -- PROCESS: 실패는 표식이 이미 커밋된 경우라 취소 미처리 점검과 대사가 다룬다. 사이트 밖 통보는 뺀다.
  SELECT COUNT(*)::integer, MAX(e.received_at)
    INTO v_feedback_unprocessed_count, v_feedback_latest
    FROM (
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status IN ('pending', 'failed')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND (pwe.processing_status = 'pending'
              OR COALESCE(pwe.last_error_code, '') NOT LIKE 'PROCESS:%')
      UNION ALL
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status = 'ignored'
         AND pwe.event_type IN ('PAYAPP_PAY_STATE_9', 'PAYAPP_PAY_STATE_64', 'PAYAPP_PAY_STATE_70', 'PAYAPP_PAY_STATE_71')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND COALESCE(pwe.last_error_code, '') <> 'PAYAPP_FOREIGN_FEEDBACK'
    ) e;

  IF v_feedback_unprocessed_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES ('PAYAPP_FEEDBACK_UNPROCESSED', 'critical',
            '30분 넘게 처리되지 않은 페이앱 통보가 있습니다. 페이앱 관리자 내역과 대조하세요.',
            jsonb_build_object('count', v_feedback_unprocessed_count, 'latest_received_at', v_feedback_latest))
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

-- [32번] 시작
  -- 회원권 점검 격리 블록(계획 6-7): 충전 판정·스위치 변경 뒤에만, 어떤 오류도 enforce·finish 를 되돌리지 않게 바깥 블록으로 감싼다.
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    -- (1) 스냅숏 읽기와 판정 값 꺼내기 — 실패하면 회원권 판정 없음으로 보고 경보만
    BEGIN
      v_pass := public.market_pass_health_snapshot();
      v_pass_stop := COALESCE((v_pass ->> 'stop_sales')::boolean, false);
      IF jsonb_typeof(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) <> 'array' THEN
        RAISE EXCEPTION 'PASS_HEALTH_SNAPSHOT_SHAPE_INVALID';
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_pass := jsonb_build_object('pass_check_failed', true, 'sqlstate', SQLSTATE,
                                   'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      v_pass_stop := false;
    END;
    -- (2) 판매 끄기 — 스냅숏이 정상이고 끄라고 할 때만(충전 블록과 같은 문장 모양). 실패해도 (3) 경보는 남긴다
    IF v_pass_stop THEN
      BEGIN
        UPDATE public.payment_runtime_config
           SET payapp_accepts_new_orders = false,
               changed_at = now(),
               changed_by = 'payment_reconciliation_health',
               change_ticket = COALESCE(v_pass ->> 'stop_code', 'PASS_HEALTH_STOP')
         WHERE id = true
           AND payapp_accepts_new_orders = true;
      EXCEPTION WHEN OTHERS THEN
        v_pass := v_pass || jsonb_build_object('stop_sales_failed', true, 'stop_sales_sqlstate', SQLSTATE,
                                               'retryable', SQLSTATE IN ('40001', '40P01', '55P03'));
      END;
    END IF;
    -- (3) 경보 — 후보 목록 읽기(jsonb_array_elements)도 하위 블록 안(14-1 ㉙ 6판), 후보마다 따로 하위 블록
    IF NOT (v_pass ? 'pass_check_failed') THEN
      BEGIN
        FOR v_alert IN SELECT e.value FROM jsonb_array_elements(COALESCE(v_pass -> 'alerts', '[]'::jsonb)) AS e LOOP
          BEGIN
            PERFORM public.record_payment_alert(v_alert ->> 'code', v_alert ->> 'severity', v_alert ->> 'message', v_alert -> 'details');
          EXCEPTION WHEN OTHERS THEN
            RAISE WARNING 'PASS_HEALTH_ALERT_FAILED % %', v_alert ->> 'code', SQLSTATE;
          END;
        END LOOP;
      EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'PASS_HEALTH_ALERT_LIST_FAILED %', SQLSTATE;
      END;
    END IF;
    -- (4) 점검 실패 경보 / 정상이면 해소(경보마다 그 조건을 다시 본다 — 스냅숏 목록과의 차집합이 아님)
    BEGIN
      IF (v_pass ? 'pass_check_failed') OR (v_pass ? 'stop_sales_failed') THEN
        PERFORM public.record_payment_alert(
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'PASS_HEALTH_CHECK_RETRYABLE' ELSE 'PASS_HEALTH_CHECK_FAILED' END,
          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'warning' ELSE 'critical' END,
          '회원권 자동 점검이 실패하고 있습니다 — 고칠 때까지 관리자 > 회원권 ''상품'' 탭에서 회원권 판매를 끄는 것을 검토하세요(대표가 처리) — 관리자 > 회원권(/admin/passes)에서 대표가 처리',
          jsonb_build_object('dedupe_key', CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false)
                                                THEN 'pass_health_check_retryable' ELSE 'pass_health_check_failed' END,
                             'sqlstate', COALESCE(v_pass ->> 'sqlstate', v_pass ->> 'stop_sales_sqlstate'),
                             'retryable', COALESCE((v_pass ->> 'retryable')::boolean, false),
                             'stop_sales_failed', v_pass ? 'stop_sales_failed'));
      ELSE
        UPDATE public.payment_reconciliation_alerts a
           SET resolved_at = now()
         WHERE a.resolved_at IS NULL
           AND (a.code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE')
                OR (a.code = 'PASS_PAID_UNFULFILLED' AND (v_pass ->> 'paid_unfulfilled_count')::integer = 0)
                OR (a.code = 'PASS_MONEY_REVIEW' AND (v_pass ->> 'money_review_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE' AND (v_pass ->> 'cancel_unprocessed_active_count')::integer = 0)
                OR (a.code = 'PASS_CANCEL_MARKER_STALE_FROZEN' AND (v_pass ->> 'cancel_unprocessed_frozen_count')::integer = 0)
                OR (a.code = 'PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'processing'
                                       AND r.last_attempt_at <= now() - interval '20 minutes'))
                OR (a.code = 'PASS_REFUND_REQUEST_WAITING'
                    AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                                     WHERE r.id::text = a.details ->> 'pass_request_id' AND r.status = 'requested'))
                OR (a.code = 'PASS_CANCEL_REQUEST_UNCONFIRMED'
                    AND EXISTS (SELECT 1 FROM public.market_pass_orders o
                                 WHERE o.id::text = a.details ->> 'payment_order_id'
                                   AND ((o.cancel_feedback_at IS NOT NULL AND o.cancel_marker_dismissed_at IS NULL)
                                        OR o.cancel_request_confirmed_at IS NOT NULL
                                        OR EXISTS (SELECT 1 FROM public.market_pass_orders x
                                                    WHERE x.reference_mismatch_order_id = o.id AND x.cancel_feedback_at IS NOT NULL)))));
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'PASS_HEALTH_RESULT_RECORD_FAILED %', SQLSTATE;
    END;
    PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'PASS_HEALTH_BLOCK_FAILED %', SQLSTATE;
  END;
-- [32번] 끝
  RETURN jsonb_build_object(
    'healthy', NOT (v_should_disable OR v_kakao_marker_disable),
    'backlog', v_backlog,
    'stale_count', v_stale_count,
    'manual_review_count', v_manual_count,
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_started_at', v_scheduler.last_started_at,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'kakaopay_disabled', v_should_disable OR v_kakao_marker_disable,
-- [32번] 시작
-- [32번 원래]     'payapp_disabled', v_payapp_disable
-- [32번 원래]   );
    'payapp_disabled', v_payapp_disable,
    'market_pass', v_pass
  );
-- [32번] 끝
END;
$fn_enforce_payment_reconciliation_health$;

-- 5. 재정의 ②: 재개 점검(계획 6-7) — 바탕 edbb1eb5… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.payapp_sales_resume_blockers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_payapp_sales_resume_blockers$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_scheduler_stale boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
-- [32번] 시작
  v_pass jsonb;
  v_pass_unfulfilled integer := 0;
  v_pass_money_review integer := 0;
  v_pass_cancel_active integer := 0;
  v_pass_check_failed boolean := false;
  v_saved_lock_timeout text;
-- [32번] 끝
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );

  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer
    INTO v_payapp_cancel_active_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

-- [32번] 시작
  -- 회원권 재개 점검(계획 6-7): 스냅숏 하위 블록만(STABLE — 표 쓰기 없음). 실패하면 막힘으로 센다(money_review_count +1).
  --   점검과 같이 이 하위 블록만 lock_timeout 2초 — 잠금 대기를 55P03 으로 끝내 아래 처리부가 잡게 한다(statement_timeout 의 57014 는 못 잡으므로).
  v_saved_lock_timeout := current_setting('lock_timeout');
  BEGIN
    PERFORM set_config('lock_timeout', '2s', true);
    v_pass := public.market_pass_health_snapshot();
    v_pass_unfulfilled := COALESCE((v_pass ->> 'paid_unfulfilled_count')::integer, 0);
    v_pass_money_review := COALESCE((v_pass ->> 'money_review_count')::integer, 0);
    v_pass_cancel_active := COALESCE((v_pass ->> 'cancel_unprocessed_active_count')::integer, 0);
  EXCEPTION WHEN OTHERS THEN
    v_pass_check_failed := true;
    v_pass_unfulfilled := 0;
    v_pass_money_review := 0;
    v_pass_cancel_active := 0;
  END;
  PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);
  -- resume_payment_sales 는 기존 키 4개만 읽으므로 기존 값에 회원권 수를 더한다
  v_payapp_unfulfilled_count := v_payapp_unfulfilled_count + v_pass_unfulfilled;
  v_payapp_money_review_count := v_payapp_money_review_count + v_pass_money_review + CASE WHEN v_pass_check_failed THEN 1 ELSE 0 END;
  v_payapp_cancel_active_count := v_payapp_cancel_active_count + v_pass_cancel_active;
-- [32번] 끝
  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,
    'money_review_count', v_payapp_money_review_count,
    'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
    -- 점검 작업 기록 행이 없으면 건강하다고 볼 근거가 없으므로 막는다.
    'scheduler_unhealthy', COALESCE(v_scheduler_stale OR v_scheduler.consecutive_failures >= 3, true),
-- [32번] 시작
-- [32번 원래]     'consecutive_failures', v_scheduler.consecutive_failures,
-- [32번 원래]     'last_succeeded_at', v_scheduler.last_succeeded_at
-- [32번 원래]   );
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'pass_paid_unfulfilled_count', v_pass_unfulfilled,
    'pass_money_review_count', v_pass_money_review,
    'pass_cancel_unprocessed_active_count', v_pass_cancel_active,
    'pass_check_failed', v_pass_check_failed
  );
-- [32번] 끝
END;
$fn_payapp_sales_resume_blockers$;

-- 5. 재정의 ③: 탈퇴 판정(계획 7-7) — 바탕 5515bae5… 에 [32번] 구역만 더함
CREATE OR REPLACE FUNCTION public.member_withdrawal_facts(p_user_id uuid, p_ticket_retention_agreed boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_withdrawal_facts$
DECLARE
  v_policy jsonb := public.member_withdrawal_policy();
  v_now timestamptz := now();
  v_profile public.profiles%ROWTYPE;
  v_order_ids uuid[];
  v_order_id_texts text[];
  v_order_keys text[];
  v_mul_nos text[];
  v_paid_reasons text[] := ARRAY[]::text[];
  v_had_payment boolean;
  v_has_orders boolean;
  v_in_orders integer;
  v_in_attempts integer;
  v_in_markers integer;
  v_in_webhooks integer;
  v_in_point_refunds integer;
  v_in_market_refunds integer;
  v_in_sources integer;
  v_in_alerts integer;
  v_in_jobs integer;
  v_in_total integer;
  v_open_periods jsonb := '[]'::jsonb;
  v_unverified jsonb;
  v_redaction jsonb := '[]'::jsonb;
  v_slugs text[];
  v_keywords text[];
  v_account_at timestamptz;
  v_quiet integer := public.member_withdrawal_policy_days('selfWithdrawOrderQuietDays');
  v_buffer integer := public.member_withdrawal_policy_days('withdrawRefundDeadlineBufferDays');
  v_setting_days integer := public.point_charge_refund_days();
  v_src record;
  v_order public.payment_orders%ROWTYPE;
  v_root_created timestamptz;
  v_ack_days integer;
  v_days integer;
  v_deadline timestamptz;
  v_until timestamptz;
  v_breakdown jsonb := '[]'::jsonb;
  v_total integer := 0;
  v_paid integer := 0;
  v_free integer := 0;
  v_expired integer := 0;
  v_cash integer := 0;
  v_cash_unknown boolean := false;
  v_is_paid boolean;
  v_value integer;
  v_last_activity timestamptz;
  v_quiet_until timestamptz;
  v_recent boolean;
  v_last_payment timestamptz;
  v_last_market timestamptz;
  v_last_ticket timestamptz;
  v_refund_tickets uuid[];
  v_ticket_count integer;
  v_pending_tickets integer;
  v_open_request uuid;
  v_has_request boolean;
  v_marketing_agreed boolean;
  v_self_enabled boolean;
  v_self_reasons text[] := ARRAY[]::text[];
  v_request_reasons text[] := ARRAY[]::text[];
  v_retain_tickets boolean;
-- [32번] 시작
  v_in_pass_refunds integer;
  v_in_pass_orders integer;
  v_active_passes jsonb;
  v_pass_unverified jsonb;
-- [32번] 끝
BEGIN
  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('userId', p_user_id, 'exists', false);
  END IF;

  SELECT COALESCE(array_agg(o.id), '{}'), COALESCE(array_agg(o.id::text), '{}'), COALESCE(array_agg(o.order_id), '{}')
    INTO v_order_ids, v_order_id_texts, v_order_keys
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id;
  SELECT COALESCE(array_agg(t.provider_transaction_id) FILTER (WHERE t.provider_transaction_id IS NOT NULL), '{}')
    INTO v_mul_nos
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids);
  v_has_orders := cardinality(v_order_ids) > 0
    OR EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p_user_id);
-- [32번] 시작
  -- 회원권 주문의 uuid·주문번호·mul_no 를 경보·통보 판정에 합친다(7-7). 회원권 주문·동의 행이 있으면 완전 삭제 대신 익명화(RESTRICT FK).
  SELECT v_order_id_texts || COALESCE(array_agg(o.id::text), '{}'),
         v_order_keys || COALESCE(array_agg(o.order_id), '{}'),
         v_mul_nos || COALESCE(array_agg(o.mul_no) FILTER (WHERE o.mul_no IS NOT NULL), '{}')
    INTO v_order_id_texts, v_order_keys, v_mul_nos
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id;
  v_has_orders := v_has_orders
    OR EXISTS (SELECT 1 FROM public.market_pass_orders o WHERE o.user_id = p_user_id)
    OR EXISTS (SELECT 1 FROM public.market_pass_checkout_acks a WHERE a.user_id = p_user_id);
-- [32번] 끝

  -- 결제 회원(had_payment)
  IF EXISTS (
    SELECT 1 FROM public.payment_orders o
     WHERE o.user_id = p_user_id
       AND (o.status IN ('completed', 'refunded', 'cancel_pending', 'fulfillment_pending', 'confirming', 'manual_review')
            OR o.approved_at IS NOT NULL
            OR o.canceled_at IS NOT NULL
            OR EXISTS (SELECT 1 FROM public.payment_history h WHERE h.payment_order_id = o.id)
            OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t
                        WHERE t.payment_order_id = o.id
                          AND (t.paid_feedback_recorded_at IS NOT NULL OR t.admin_paid_confirmed_at IS NOT NULL
                               OR t.cancel_feedback_recorded_at IS NOT NULL OR t.partial_cancel_feedback_recorded_at IS NOT NULL)))
  ) THEN
    v_paid_reasons := v_paid_reasons || 'MONEY_ORDER'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_history h WHERE h.user_id = p_user_id AND h.amount > 0) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_HISTORY'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase') THEN
    v_paid_reasons := v_paid_reasons || 'PLAN_PURCHASE_SOURCE'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_orders o
              WHERE o.user_id = p_user_id AND o.failure_code IN ('PAYAPP_FEEDBACK_MISMATCH', 'PAYAPP_MUL_NO_CONFLICT')) THEN
    v_paid_reasons := v_paid_reasons || 'FEEDBACK_VERIFICATION_FAILED'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_admin_actions paa WHERE paa.payment_order_id = ANY (v_order_ids)) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_ADMIN_ACTION'::text;
  END IF;
-- [32번] 시작
  IF EXISTS (SELECT 1 FROM public.market_pass_orders o
              WHERE o.user_id = p_user_id
                AND (o.status IN ('completed', 'refunded', 'fulfillment_pending', 'manual_review')
                     OR o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL OR o.observed_paid_amount IS NOT NULL
                     OR o.cancel_feedback_at IS NOT NULL OR o.partial_cancel_feedback_at IS NOT NULL)) THEN
    v_paid_reasons := v_paid_reasons || 'MARKET_PASS_ORDER'::text;
  END IF;
-- [32번] 끝
  v_had_payment := cardinality(v_paid_reasons) > 0;
  v_retain_tickets := v_had_payment OR p_ticket_retention_agreed IS NOT FALSE;

  -- 진행 중(종류별)
  SELECT count(*)::integer INTO v_in_orders
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired');
  SELECT count(*)::integer INTO v_in_attempts
    FROM public.checkout_attempts a
   WHERE a.user_id = p_user_id
     AND a.status IN ('claimed', 'manual_review')
     AND ((a.payment_order_id IS NULL AND a.expires_at > v_now)
          OR EXISTS (SELECT 1 FROM public.payment_orders o
                      WHERE o.id = a.payment_order_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired')));
  SELECT count(*)::integer INTO v_in_markers
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids)
     AND ((t.cancel_feedback_recorded_at IS NOT NULL AND t.cancel_processed_at IS NULL)
          OR (t.partial_cancel_feedback_recorded_at IS NOT NULL AND t.partial_cancel_processed_at IS NULL));
  SELECT count(*)::integer INTO v_in_webhooks
    FROM public.payment_webhook_events w
   WHERE w.processing_status IN ('pending', 'failed')
     AND w.transmission_id LIKE 'payapp:%'
     AND split_part(w.transmission_id, ':', 2) = ANY (v_mul_nos);
  SELECT count(*)::integer INTO v_in_point_refunds
    FROM public.refund_requests rr
   WHERE rr.user_id = p_user_id AND rr.status IN ('pending_review', 'processing', 'retryable_failed', 'manual_review');
  SELECT count(*)::integer INTO v_in_market_refunds
    FROM public.market_refund_requests mr
   WHERE mr.user_id = p_user_id AND mr.status = 'pending';
  SELECT count(*)::integer INTO v_in_sources
    FROM public.credit_sources s
   WHERE s.user_id = p_user_id
     AND (s.status = 'pending_refund'
          OR (s.source_category = 'system_refund'
              AND COALESCE((SELECT r.root_in_progress FROM public.credit_source_paid_root(s.id) r LIMIT 1), false)));
  SELECT count(*)::integer INTO v_in_alerts
    FROM public.payment_reconciliation_alerts a
   WHERE a.resolved_at IS NULL
     AND ((a.details ->> 'payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'order_payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'orig_mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'order_id') = ANY (v_order_keys)
          OR (a.details ->> 'user_id') = p_user_id::text);
  SELECT count(*)::integer INTO v_in_jobs
    FROM public.generate_listboard_generation_jobs j
   WHERE j.user_id = p_user_id AND j.status IN ('queued', 'running');
  v_in_total := v_in_orders + v_in_attempts + v_in_markers + v_in_webhooks + v_in_point_refunds
    + v_in_market_refunds + v_in_sources + v_in_alerts + v_in_jobs;
-- [32번] 시작
  -- 회원권: 열린 환불 작업(정본 네 상태 — requested 포함)과 진행 중 주문(부여 대기·수동 확인·미처리 취소 표식)
  SELECT count(*)::integer INTO v_in_pass_refunds
    FROM public.market_pass_refund_requests r
   WHERE r.user_id = p_user_id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required');
  SELECT count(*)::integer INTO v_in_pass_orders
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND (o.status IN ('fulfillment_pending', 'manual_review')
          OR (o.cancel_feedback_at IS NOT NULL AND o.cancel_processed_at IS NULL)
          OR (o.partial_cancel_feedback_at IS NOT NULL AND o.partial_cancel_processed_at IS NULL));
  v_in_total := v_in_total + v_in_pass_refunds + v_in_pass_orders;
-- [32번] 끝

  -- 크레딧(원천별, 만료 순)과 환불 기간이 남은 유료 충전 건
  FOR v_src IN
    SELECT s.id, s.source_category, s.status, s.remaining_credits, s.expires_at, s.created_at, s.payment_order_id,
           r.root_source_id, r.payment_order_id AS root_order_id
      FROM public.credit_sources s
      LEFT JOIN LATERAL (SELECT x.root_source_id, x.payment_order_id FROM public.credit_source_paid_root(s.id) x LIMIT 1) r ON true
     WHERE s.user_id = p_user_id AND s.remaining_credits > 0
     ORDER BY s.expires_at NULLS LAST, s.id
  LOOP
    v_is_paid := v_src.root_source_id IS NOT NULL OR v_src.source_category = 'plan_purchase';
    IF v_src.expires_at IS NOT NULL AND v_src.expires_at <= v_now THEN
      v_expired := v_expired + v_src.remaining_credits;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', 0, 'expired_cleared', v_src.remaining_credits,
        'expires_at', v_src.expires_at, 'cash_value', NULL));
    ELSE
      v_total := v_total + v_src.remaining_credits;
      v_value := NULL;
      IF v_is_paid THEN
        v_paid := v_paid + v_src.remaining_credits;
        v_value := public.point_charge_cash_value(v_src.id, v_src.remaining_credits);
        IF v_value IS NULL THEN
          v_cash_unknown := true;
        ELSE
          v_cash := v_cash + v_value;
        END IF;
      ELSE
        v_free := v_free + v_src.remaining_credits;
      END IF;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', v_src.remaining_credits, 'expired_cleared', 0,
        'expires_at', v_src.expires_at, 'cash_value', v_value));
    END IF;

    IF v_is_paid THEN
      -- eligibility 와 같은 식: 뿌리 주문·뿌리 원천 기준, 일수 COALESCE(GREATEST(설정, 결제 전 동의), 7)
      v_order := NULL;
      SELECT * INTO v_order FROM public.payment_orders o WHERE o.id = COALESCE(v_src.root_order_id, v_src.payment_order_id);
      SELECT c.created_at INTO v_root_created FROM public.credit_sources c WHERE c.id = COALESCE(v_src.root_source_id, v_src.id);
      v_ack_days := NULL;
      SELECT a.refund_days INTO v_ack_days
        FROM public.checkout_attempts ca
        JOIN public.point_charge_checkout_acks a
          ON a.user_id = ca.user_id AND a.checkout_attempt_id = ca.checkout_attempt_id
       WHERE ca.id = v_order.checkout_attempt_id;
      v_days := COALESCE(GREATEST(v_setting_days, v_ack_days), 7);
      v_deadline := public.point_charge_refund_deadline(GREATEST(v_order.approved_at, v_root_created), v_days);
      v_until := CASE WHEN v_deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE v_deadline + make_interval(days => v_buffer) END;
      IF v_until IS NULL OR v_until > v_now THEN
        v_open_periods := v_open_periods || jsonb_build_array(jsonb_build_object(
          'sourceId', v_src.id, 'rootSourceId', COALESCE(v_src.root_source_id, v_src.id), 'paymentOrderId', v_order.id,
          'deadline', v_deadline, 'blockedUntil', v_until, 'refundDays', v_days,
          'inBuffer', v_deadline IS NOT NULL AND v_deadline <= v_now));
      END IF;
    END IF;
  END LOOP;

  -- 페이앱 요청 미확인 주문
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_unverified
    FROM public.payment_orders o
    JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND t.provider_transaction_id IS NOT NULL
     AND COALESCE(t.provider_status, '') NOT IN ('8', '16', '32');
-- [32번] 시작
  -- 회원권: 결제창 미확인 주문(충전과 같은 식), 환불 기간이 남은 기간(기한 말고 나머지 조건 충족 + blockedUntil > now — 충전과 같은 버퍼),
  --   남은 회원권(정보용)
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_pass_unverified
    FROM public.market_pass_orders o
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND o.mul_no IS NOT NULL
     AND COALESCE(o.provider_status, '') NOT IN ('8', '16', '32');
  v_unverified := v_unverified || v_pass_unverified;
  SELECT v_open_periods || COALESCE(jsonb_agg(jsonb_build_object(
           'sourceId', x.id::text, 'rootSourceId', x.id::text, 'paymentOrderId', x.order_id,
           'deadline', x.deadline, 'blockedUntil', x.until, 'refundDays', x.days,
           'inBuffer', x.deadline IS NOT NULL AND x.deadline <= v_now, 'kind', 'market_pass') ORDER BY x.deadline, x.id), '[]'::jsonb)
    INTO v_open_periods
    FROM (SELECT g.id, g.order_id, d.deadline,
                 CASE WHEN d.deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE d.deadline + make_interval(days => v_buffer) END AS until,
                 GREATEST(o.refund_days_snapshot,
                          CASE WHEN (SELECT s.value ->> 'refundDays' FROM public.system_settings s WHERE s.key = 'market_pass_policy') ~ '^[0-9]{1,4}$'
                                    AND (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy') <= 3650
                               THEN (SELECT (s.value ->> 'refundDays')::integer FROM public.system_settings s WHERE s.key = 'market_pass_policy')
                               ELSE o.refund_days_snapshot END) AS days
            FROM public.market_pass_grants g
            JOIN public.market_pass_orders o ON o.id = g.order_id
            CROSS JOIN LATERAL (SELECT public.market_pass_refund_deadline(g.id) AS deadline) d
           WHERE g.user_id = p_user_id
             AND g.status = 'active'
             AND o.status = 'completed'
             AND (o.paid_feedback_at IS NOT NULL OR o.admin_paid_confirmed_at IS NOT NULL)
             AND (o.cancel_feedback_at IS NULL OR o.cancel_marker_dismissed_at IS NOT NULL)
             AND o.partial_cancel_feedback_at IS NULL
             AND NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests r
                              WHERE r.grant_id = g.id AND r.status IN ('requested', 'processing', 'retryable_failed', 'manual_required'))
             AND NOT EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id = g.id AND e.event_target_type = 'pass_file')) x
   WHERE x.until IS NULL OR x.until > v_now;
  SELECT COALESCE(jsonb_agg(jsonb_build_object('workspaceSubject', g.workspace_subject, 'subjectLabel', p.subject_label,
                                               'status', g.status, 'startsAt', g.starts_at, 'endsAt', g.ends_at) ORDER BY g.starts_at), '[]'::jsonb)
    INTO v_active_passes
    FROM public.market_pass_grants g
    JOIN public.market_pass_products p ON p.id = g.product_id
   WHERE g.user_id = p_user_id AND g.status IN ('active', 'refund_pending', 'held') AND g.ends_at > v_now;
-- [32번] 끝

  -- 문의
  v_slugs := ARRAY(SELECT jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionRefundCategorySlugs') = 'array'
                                                         THEN v_policy -> 'redactionRefundCategorySlugs' ELSE '[]'::jsonb END));
  v_keywords := ARRAY(SELECT k FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionAccountRequestKeywords') = 'array'
                                                                  THEN v_policy -> 'redactionAccountRequestKeywords' ELSE '[]'::jsonb END) AS k
                       WHERE btrim(k) <> '');
  -- [13번] (가) 계좌 요청 시각: 지금 답변과 답변 수정 이력(그때 회원이 보던 글·보이기 시작한 시각)을 함께 본다.
  SELECT min(x.at) INTO v_account_at
    FROM (SELECT t.responded_at AS at
            FROM public.support_tickets t
           WHERE t.user_id = p_user_id
             AND t.responded_at IS NOT NULL
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(COALESCE(t.admin_response, ''), k) > 0)
          UNION ALL
          SELECT ar.previous_shown_at
            FROM public.support_ticket_answer_revisions ar
            JOIN public.support_tickets t ON t.id = ar.ticket_id
           WHERE t.user_id = p_user_id
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(ar.previous_response, k) > 0)) x;

  SELECT count(*)::integer,
         count(*) FILTER (WHERE t.status IN ('pending', 'in_progress'))::integer,
         max(GREATEST(t.responded_at, t.response_edited_at, t.member_updated_at, t.created_at)) -- [13번] (다) 답변 수정 시각
    INTO v_ticket_count, v_pending_tickets, v_last_ticket
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id;

  SELECT COALESCE(array_agg(t.id ORDER BY t.created_at), '{}') INTO v_refund_tickets
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id
     AND (COALESCE(t.category_snapshot ->> 'slug', (SELECT c.slug FROM public.support_ticket_categories c WHERE c.id = t.category_id)) = ANY (v_slugs)
          OR EXISTS (SELECT 1 FROM public.market_refund_requests mr WHERE mr.support_ticket_id = t.id));

  -- 가림 확인 필요(확인 뒤 회원이 고쳤거나 답변이 달렸으면 다시 필요)
  IF v_retain_tickets THEN
    WITH tk AS (
      SELECT t.*,
             (t.id = ANY (v_refund_tickets)) AS refund_related,
             (v_account_at IS NOT NULL AND (t.created_at > v_account_at OR t.member_updated_at > v_account_at)) AS after_account,
             (t.redaction_reviewed_at IS NOT NULL
              AND t.redaction_reviewed_at >= COALESCE(GREATEST(t.member_updated_at, t.responded_at, t.response_edited_at), '-infinity'::timestamptz)) AS reviewed -- [13번] 수정 시각
        FROM public.support_tickets t
       WHERE t.user_id = p_user_id
    ), items AS (
      SELECT 'support_ticket'::text AS kind, tk.id, tk.created_at,
             left(regexp_replace(tk.subject, '\s+', ' ', 'g'), 30) AS preview,
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(tk.subject) OR public.member_text_has_long_number(tk.message)
                         OR public.member_text_has_long_number(tk.admin_response) THEN 'LONG_NUMBER' END], NULL) AS reasons
        FROM tk
       WHERE NOT tk.reviewed
      UNION ALL
      SELECT 'support_ticket_revision', rv.id, rv.created_at,
             left(regexp_replace(COALESCE(rv.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(rv.subject) OR public.member_text_has_long_number(rv.message) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_revisions rv
        JOIN tk ON tk.id = rv.ticket_id
       WHERE rv.redaction_reviewed_at IS NULL
      -- [13번] (나) 답변 수정 이력: 부모 문의의 환불 관련·계좌 요청 뒤, 이전 답변·수정 사유의 긴 숫자
      UNION ALL
      SELECT 'support_ticket_answer_revision', ar.id, ar.created_at,
             left(regexp_replace(COALESCE(tk.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(ar.previous_response) OR public.member_text_has_long_number(ar.reason) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_answer_revisions ar
        JOIN tk ON tk.id = ar.ticket_id
       WHERE ar.redaction_reviewed_at IS NULL
      UNION ALL
      SELECT 'refund_request', rr.id, rr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.refund_requests rr
       WHERE v_had_payment
         AND rr.user_id = p_user_id
         AND (rr.redaction_reviewed_at IS NULL OR rr.redaction_reviewed_at < rr.updated_at)
         AND (public.member_text_has_long_number(rr.reason) OR public.member_text_has_long_number(rr.admin_note)
              OR public.member_text_has_long_number(rr.member_reject_reason)) -- [16번] 회원에게 보낸 거절 사유
      UNION ALL
      SELECT 'market_refund_request', mr.id, mr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.market_refund_requests mr
       WHERE v_had_payment
         AND mr.user_id = p_user_id
         AND (mr.redaction_reviewed_at IS NULL OR mr.redaction_reviewed_at < mr.updated_at)
         AND (public.member_text_has_long_number(mr.reason) OR public.member_text_has_long_number(mr.admin_note))
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object('kind', i.kind, 'id', i.id, 'preview', i.preview, 'reasons', to_jsonb(i.reasons))
                              ORDER BY i.created_at, i.id), '[]'::jsonb)
      INTO v_redaction
      FROM items i
     WHERE cardinality(i.reasons) > 0;
  END IF;

  -- 사건 시각
  SELECT GREATEST(max(o.created_at), max(o.approved_at), max(o.canceled_at),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at))
    INTO v_last_activity
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_activity IS NULL THEN
    SELECT max(a.created_at) INTO v_last_activity FROM public.checkout_attempts a WHERE a.user_id = p_user_id;
  END IF;
  v_quiet_until := CASE WHEN v_last_activity IS NULL THEN NULL
                        WHEN v_quiet IS NULL THEN 'infinity'::timestamptz
                        ELSE v_last_activity + make_interval(days => v_quiet) END;
  v_recent := v_quiet_until IS NOT NULL AND v_quiet_until > v_now;

  SELECT GREATEST(max(o.approved_at), max(o.canceled_at),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at),
                  (SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
    INTO v_last_payment
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_payment IS NULL THEN
    SELECT GREATEST((SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                    (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
      INTO v_last_payment;
  END IF;
  SELECT GREATEST((SELECT max(mo.created_at) FROM public.market_purchase_orders mo WHERE mo.user_id = p_user_id),
                  (SELECT max(mr.processed_at) FROM public.market_refund_requests mr WHERE mr.user_id = p_user_id))
    INTO v_last_market;

  -- 요청·마케팅·스위치
  SELECT r.id INTO v_open_request FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id AND r.status = 'pending';
  v_has_request := EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id);
  SELECT c.agreed INTO v_marketing_agreed
    FROM public.user_consents c
    JOIN public.signup_consent_items i ON i.id = c.item_id
   WHERE c.user_id = p_user_id
     AND i.key = (v_policy ->> 'marketingConsentItemKey')
   ORDER BY c.seq DESC
   LIMIT 1;
  v_self_enabled := COALESCE((v_policy -> 'selfAnonymizeEnabled') = 'true'::jsonb, false);

  -- 스스로 익명화·결제 회원 탈퇴 요청 가능 여부와 이유
  IF v_profile.is_admin IS TRUE THEN
    v_self_reasons := v_self_reasons || 'ADMIN'::text;
    v_request_reasons := v_request_reasons || 'ADMIN'::text;
  END IF;
  IF v_profile.withdrawn_at IS NOT NULL THEN
    v_self_reasons := v_self_reasons || 'WITHDRAWN'::text;
    v_request_reasons := v_request_reasons || 'WITHDRAWN'::text;
  END IF;
  IF NOT v_self_enabled THEN
    v_self_reasons := v_self_reasons || 'DISABLED'::text;
    v_request_reasons := v_request_reasons || 'DISABLED'::text;
  END IF;
  IF v_had_payment THEN
    v_self_reasons := v_self_reasons || 'PAYER'::text;
  ELSE
    v_request_reasons := v_request_reasons || 'NOT_PAYER'::text;
  END IF;
  IF v_in_total > 0 THEN
    v_self_reasons := v_self_reasons || 'IN_PROGRESS'::text;
    v_request_reasons := v_request_reasons || 'IN_PROGRESS'::text;
  END IF;
  IF jsonb_array_length(v_open_periods) > 0 THEN
    v_self_reasons := v_self_reasons || 'REFUND_PERIOD_OPEN'::text;
    v_request_reasons := v_request_reasons || 'REFUND_PERIOD_OPEN'::text;
  END IF;
  IF jsonb_array_length(v_unverified) > 0 THEN
    v_self_reasons := v_self_reasons || 'PROVIDER_UNVERIFIED'::text;
  END IF;
  IF jsonb_array_length(v_redaction) > 0 THEN
    v_self_reasons := v_self_reasons || 'REDACTION_REQUIRED'::text;
  END IF;
  IF v_recent THEN
    v_self_reasons := v_self_reasons || 'RECENT_PAYMENT_ACTIVITY'::text;
  END IF;
  IF v_open_request IS NOT NULL THEN
    v_request_reasons := v_request_reasons || 'REQUEST_PENDING'::text;
  END IF;
  -- 원 환산을 계산할 수 없는 유료 원천(주문 없는 옛 plan_purchase 등): 화면에서는 받지 않고 대표가 결제 내역으로 금액을 확인해 처리한다.
  IF v_cash_unknown THEN
    v_self_reasons := v_self_reasons || 'CASH_VALUE_UNKNOWN'::text;
    v_request_reasons := v_request_reasons || 'CASH_VALUE_UNKNOWN'::text;
  END IF;

  RETURN jsonb_build_object(
    'userId', p_user_id,
    'exists', true,
    'isAdmin', v_profile.is_admin IS TRUE,
    'withdrawnAt', v_profile.withdrawn_at,
    'provider', v_profile.provider,
    'hadPayment', v_had_payment,
    'hadPaymentReasons', to_jsonb(v_paid_reasons),
    'hasOrdersOrAttempts', v_has_orders,
    'hasRequestHistory', v_has_request,
    'openRequestId', v_open_request,
    'ticketCount', v_ticket_count,
    'pendingTicketCount', v_pending_tickets,
    'ticketRetentionAgreed', p_ticket_retention_agreed,
-- [32번] 시작
-- [32번 원래]     'inProgress', jsonb_build_object(
-- [32번 원래]       'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
-- [32번 원래]       'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
-- [32번 원래]       'alerts', v_in_alerts, 'generationJobs', v_in_jobs),
    'inProgress', jsonb_build_object(
      'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
      'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
      'alerts', v_in_alerts, 'generationJobs', v_in_jobs, 'passRefunds', v_in_pass_refunds, 'passOrders', v_in_pass_orders),
    'activePasses', v_active_passes,
-- [32번] 끝
    'inProgressTotal', v_in_total,
    'refundPeriodOpen', v_open_periods,
    'providerUnverified', v_unverified,
    'redactionRequired', v_redaction,
    'refundTicketIds', to_jsonb(v_refund_tickets),
    'lastPaymentActivityAt', v_last_activity,
    'quietUntil', v_quiet_until,
    'lastPaymentEventAt', v_last_payment,
    'lastMarketEventAt', v_last_market,
    'lastTicketEventAt', v_last_ticket,
    'balance', jsonb_build_object(
      'spendable', (public.get_credit_balance_snapshot(p_user_id) ->> 'spendable_balance')::integer,
      'forfeitTotal', v_total, 'forfeitPaid', v_paid, 'forfeitFree', v_free, 'expired', v_expired,
      'paidCashValue', v_cash, 'paidCashValueUnknown', v_cash_unknown, 'breakdown', v_breakdown),
    'marketingAgreed', COALESCE(v_marketing_agreed, false),
    'selfAnonymizeEnabled', v_self_enabled,
    'fullDeleteAllowed', v_profile.is_admin IS NOT TRUE AND v_profile.withdrawn_at IS NULL AND NOT v_had_payment
                         AND NOT v_has_orders AND NOT v_has_request
                         AND (v_ticket_count = 0 OR p_ticket_retention_agreed IS FALSE),
    'selfAllowed', cardinality(v_self_reasons) = 0,
    'selfReasons', to_jsonb(v_self_reasons),
    'requestAllowed', cardinality(v_request_reasons) = 0,
    'requestReasons', to_jsonb(v_request_reasons)
  );
END;
$fn_member_withdrawal_facts$;

-- 6. 함수 실행 권한: 스냅숏은 소유자(postgres)만, 보고서·관리자 목록은 service_role 만, 회원 결제 내역만 authenticated(4-2 예외 하나) ----------
--   재정의 세 함수는 CREATE OR REPLACE 가 권한·성질을 그대로 둔다(VERIFY 가 바탕 값과 대조).
REVOKE ALL ON FUNCTION
  public.market_pass_health_snapshot(), public.report_market_pass_lines(timestamptz, timestamptz),
  public.get_my_market_pass_payments(), public.list_market_pass_admin(jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.report_market_pass_lines(timestamptz, timestamptz), public.list_market_pass_admin(jsonb) TO service_role;
GRANT EXECUTE ON FUNCTION public.get_my_market_pass_payments() TO authenticated, service_role;

-- 7. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_market_pass_payment_hooks$
DECLARE
  -- {서명, 이 파일의 지문, provolatile:prosecdef:proacl}
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', '1b54b9575e194b64c9ae4f22f3eae369', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.get_my_market_pass_payments()', 'c2e3f822c33b931d9dffeea9788be835', 's:true:{postgres=X/postgres,authenticated=X/postgres,service_role=X/postgres}'],
    ARRAY['public.list_market_pass_admin(jsonb)', '2f614ec44a234e1897a02d4a44725d88', 'v:true:{postgres=X/postgres,service_role=X/postgres}'],
    ARRAY['public.market_pass_health_snapshot()', '2e7f820434bec35084f9cdbc5c6f9729', 's:true:{postgres=X/postgres}'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', 'cebbff01644aa16ccf81468687d2c9d7', 's:false:{postgres=X/postgres}'],
    ARRAY['public.payapp_sales_resume_blockers()', '02bb9d8204fac54b8cb5c2c9e3506553', 's:true:{postgres=X/postgres}'],
    ARRAY['public.report_market_pass_lines(timestamp with time zone,timestamp with time zone)', '29bbffcba7f4c8006b1ac35e1690452c', 's:true:{postgres=X/postgres,service_role=X/postgres}']
  ];
  -- 재정의 함수: {서명, 바탕 지문} — 표지 구역을 걷어 낸 글이 바탕과 같아야 한다
  v_base text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', 'e563ade9c072b09e26844b655e918755'],
    ARRAY['public.payapp_sales_resume_blockers()', 'edbb1eb553719198ffa9f9bc0d3aca4c'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7']
  ];
  v_proc record;
  v_restored text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT md5(pg_get_functiondef(p.oid)) AS md5, p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text AS props,
           p.proconfig::text AS config
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.props IS DISTINCT FROM v_fn[i][3] OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}' THEN
      RAISE EXCEPTION 'VERIFY: % properties (%)', v_fn[i][1], v_proc.props;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 표지 구역 대조: ⑴ '-- [32번 원래] ' 접두어를 벗긴 줄은 남기고 ⑵ 구역의 나머지 줄을 지우고 ⑶ 표지 줄을 지운 글 = 바탕
  FOR i IN 1 .. array_length(v_base, 1) LOOP
    SELECT string_agg(CASE WHEN l.line LIKE '-- [32번 원래] %' THEN substr(l.line, char_length('-- [32번 원래] ') + 1) ELSE l.line END, E'\n' ORDER BY l.n)
      INTO v_restored
      FROM (SELECT s.line, s.n,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 시작' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS starts,
                   sum(CASE WHEN btrim(s.line) = '-- [32번] 끝' THEN 1 ELSE 0 END) OVER (ORDER BY s.n) AS ends
              FROM regexp_split_to_table(pg_get_functiondef(to_regprocedure(v_base[i][1])), E'\n') WITH ORDINALITY AS s(line, n)) l
     WHERE btrim(l.line) NOT IN ('-- [32번] 시작', '-- [32번] 끝')
       AND (l.starts = l.ends OR l.line LIKE '-- [32번 원래] %');
    IF md5(v_restored) IS DISTINCT FROM v_base[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % does not reduce to the baseline (%)', v_base[i][1], md5(v_restored);
    END IF;
  END LOOP;
  -- 스냅숏은 쓰지 않는다(STABLE 재개 점검 안에서도 부름 — 계약 시험 ㉙ 과 같은 확인)
  IF (SELECT p.prosrc FROM pg_proc p WHERE p.oid = 'public.market_pass_health_snapshot()'::regprocedure) ~* '\m(insert|update|delete)\M' THEN
    RAISE EXCEPTION 'VERIFY: market_pass_health_snapshot writes';
  END IF;
  -- 격리 블록 안 lock_timeout 2초(계획 6-7)
  IF strpos(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure), 'PERFORM set_config(''lock_timeout'', ''2s'', true);') = 0 THEN
    RAISE EXCEPTION 'VERIFY: enforce lock_timeout block';
  END IF;
  -- 지금 점검이 오류 없이 돈다(읽기만 — 재개 점검과 스냅숏)
  PERFORM public.payapp_sales_resume_blockers();
  PERFORM public.market_pass_health_snapshot();
END;
$verify_market_pass_payment_hooks$;
$rh_src_m3$;
  INSERT INTO _rh_log (test, msg) VALUES ('copy', 'M3 적용(사본의 사전 확인·VERIFY 통과)');
END
$rh_copy_m3$;

-- ===== 사본: M4 전체(profiles FK 포함) =====
DO $rh_copy_m4$
BEGIN
  PERFORM pg_temp.guard();
  EXECUTE $rh_src_m4$-- 32번 묶음 M4 [기존 표 DDL 2]: 다운로드 기록 → 회원권 기간 FK·인덱스 2개, 새 표 5개 → profiles FK(계획 docs/plan-bundle32-annual-pass.md 8판 4-3·13-1).
-- 만드는 것:
--   market_download_events_pass_grant_id_fkey(pass_grant_id → market_pass_grants ON DELETE CASCADE — SET NULL 이면 pass_file CHECK 에 걸린다.
--     기간 행은 회원 완전 삭제 CASCADE 때만 지워지고 그때 기록도 user_id CASCADE 로 함께 지워진다).
--   idx_market_download_events_pass_grant(환불 판정 '그 기간 0건'), idx_market_download_events_pass_user_created(하루 상한 — 과목마다 서로 다른 자료 수).
--   새 표 5개의 profiles FK(M2 거래 내내 profiles 를 잠그지 않게 여기로 옮김 — 계획 4-3):
--     orders RESTRICT(결제 기록 보존) · grants CASCADE · refund_requests RESTRICT · checkout_acks RESTRICT(결제 증빙) · reminders CASCADE.
-- 잠금(계획 13-1 잠금 표): FK 추가는 참조하는 표·참조되는 표에 SHARE ROW EXCLUSIVE 를, CREATE INDEX 는 SHARE 를 거래 끝까지 쥔다 —
--   그동안 다운로드 기록 INSERT·profiles 쓰기(충전 지급의 UPDATE profiles·가입·자료 구매)가 기다린다(읽기는 된다). 그래서 새벽에 짧게 돈다.
--   잠금 순서는 market_download_events → profiles → 새 표(4판 고침): 탈퇴 anonymize_member 의 비결제 분기가 다운로드 기록을 먼저 지우고
--   (20261126100000_member_withdrawal.sql DELETE FROM public.market_download_events) 뒤에 profiles 를 고친다(UPDATE — 이 파일의 SHARE ROW EXCLUSIVE 와 충돌).
--   다운로드 기록 INSERT 는 profiles 에 행 잠금(KEY SHARE)만 잡고, 충전 지급은 profiles 를 쥔 채 다운로드 기록을 쓰지 않는다.
--   반대 순서로 도는 거래도 있다: profiles 행 삭제의 CASCADE(완전 삭제·auth.admin.deleteUser·미인증 계정 정리 cron 03:40 KST —
--   20270101100000_unconfirmed_signup_cleanup)는 profiles 를 먼저 잡고 CASCADE 로 market_download_events 를 지운다. 겹치면 이 파일 또는 그 삭제 한 건이
--   교착 희생된다(돈 문제 없음). 그래서 03:30~03:50 KST 를 피하고 탈퇴 처리가 진행 중이 아닐 때 돈다(권장 창 02:30~03:25 KST).
--   5분 정각(pg_cron */5 — 대사·점검)도 피한다: 새 표를 잠그는 동안 점검의 회원권 스냅숏이 2초 안에 잠금을 못 얻으면
--   warning PASS_HEALTH_CHECK_RETRYABLE 경보가 한 줄 생긴다(판매 영향 없음 — 다음 정상 점검이 닫는다).
--   새 표는 M2~M4 사이에 행이 생기지 않는다(판매 꺼짐·코드 2차 전) → FK 검사는 즉시 끝난다. 행이 있으면 먼저 원인을 보도록 멈춘다.
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s.
-- 파일 안 순서(계획 13-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 행 수 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20270102103000_market_pass_existing_ddl_2_down.sql(새벽에만).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_market_pass_existing_ddl_2$
DECLARE
  v_table text;
  v_has_rows boolean;
BEGIN
  -- 앞 파일(M2·M3) 적용됨
  IF to_regclass('public.market_pass_grants') IS NULL OR to_regclass('public.market_pass_orders') IS NULL
     OR to_regclass('public.market_pass_refund_requests') IS NULL OR to_regclass('public.market_pass_checkout_acks') IS NULL
     OR to_regclass('public.market_pass_reminders') IS NULL
     OR to_regprocedure('public.market_pass_fulfill_order_internal(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = 'market_pass_health_snapshot') THEN
    RAISE EXCEPTION 'PRECHECK: M3 (20270102102000) not applied';
  END IF;
  -- 이 파일 미적용: 만들 FK·인덱스가 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
                AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                   'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_pass_grant_id_fkey')
     OR to_regclass('public.idx_market_download_events_pass_grant') IS NOT NULL
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M4 objects already exist';
  END IF;
  -- 참조할 열이 각 표의 기본 키, 기록 표의 열이 M1 정의 그대로
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.profiles'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.market_pass_grants'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR NOT EXISTS (SELECT 1 FROM information_schema.columns c
                     WHERE c.table_schema = 'public' AND c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id' AND c.data_type = 'uuid') THEN
    RAISE EXCEPTION 'PRECHECK: referenced keys or columns changed';
  END IF;
  -- profiles FK 를 거는 새 표 5개에 행이 없어야 한다(상품표는 M2 가 넣은 2행이라 대상이 아님 — 8판)
  FOREACH v_table IN ARRAY ARRAY['market_pass_orders', 'market_pass_grants', 'market_pass_refund_requests', 'market_pass_checkout_acks', 'market_pass_reminders'] LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I)', v_table) INTO STRICT v_has_rows;
    IF v_has_rows THEN
      RAISE EXCEPTION 'PRECHECK: % has rows before M4 — check the cause first', v_table;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PRECHECK: pass_file download events exist before M4';
  END IF;
  IF EXISTS (SELECT 1 FROM supabase_migrations.schema_migrations m WHERE m.version IN ('20270102103000', '20270102110000')) THEN
    RAISE EXCEPTION 'PRECHECK: bundle 32 M4/M5 versions already recorded';
  END IF;
END;
$precheck_market_pass_existing_ddl_2$;

-- 1. 잠금(market_download_events → profiles → 새 표, 계획 13-1 교착 분석) -----------------------------------------------
LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,
  public.market_pass_checkout_acks, public.market_pass_reminders IN SHARE ROW EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: 새 표 5개 행 0·고아 참조 없음 ----------------------------------------------------------------
DO $recheck_market_pass_existing_ddl_2$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) OR EXISTS (SELECT 1 FROM public.market_pass_grants)
     OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests) OR EXISTS (SELECT 1 FROM public.market_pass_checkout_acks)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders)
     OR EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'RECHECK: new table has rows before M4 — check the cause first';
  END IF;
END;
$recheck_market_pass_existing_ddl_2$;

-- 3. DDL(market_download_events → profiles 순서) ----------------------------------------------------------------
ALTER TABLE public.market_download_events ADD CONSTRAINT market_download_events_pass_grant_id_fkey
  FOREIGN KEY (pass_grant_id) REFERENCES public.market_pass_grants(id) ON DELETE CASCADE;
CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events (pass_grant_id)
  WHERE event_target_type = 'pass_file';
CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events (user_id, workspace_subject, created_at DESC, item_id)
  WHERE event_target_type = 'pass_file';
ALTER TABLE public.market_pass_orders          ADD CONSTRAINT market_pass_orders_user_id_fkey          FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_grants          ADD CONSTRAINT market_pass_grants_user_id_fkey          FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;
ALTER TABLE public.market_pass_refund_requests ADD CONSTRAINT market_pass_refund_requests_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_checkout_acks   ADD CONSTRAINT market_pass_checkout_acks_user_id_fkey   FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;
ALTER TABLE public.market_pass_reminders       ADD CONSTRAINT market_pass_reminders_user_id_fkey       FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

-- 4. 짧은 VERIFY(이 파일이 만든 FK·인덱스만) ------------------------------------------------------------------------
DO $verify_market_pass_existing_ddl_2$
BEGIN
  -- 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조(이름·표·참조 표·열·ON DELETE·검증됨)로 대조한다
  IF (SELECT string_agg(c.conname || ':' || t.relname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                        ',' ORDER BY c.conname)
        FROM pg_constraint c
        JOIN pg_class t ON t.oid = c.conrelid
        JOIN pg_class r ON r.oid = c.confrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
       WHERE c.contype = 'f'
         AND ((c.confrelid = 'public.profiles'::regclass
               AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                  'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
              OR c.conname = 'market_download_events_pass_grant_id_fkey'))
     IS DISTINCT FROM 'market_download_events_pass_grant_id_fkey:market_download_events:market_pass_grants:pass_grant_id:c:true,'
                      || 'market_pass_checkout_acks_user_id_fkey:market_pass_checkout_acks:profiles:user_id:r:true,'
                      || 'market_pass_grants_user_id_fkey:market_pass_grants:profiles:user_id:c:true,'
                      || 'market_pass_orders_user_id_fkey:market_pass_orders:profiles:user_id:r:true,'
                      || 'market_pass_refund_requests_user_id_fkey:market_pass_refund_requests:profiles:user_id:r:true,'
                      || 'market_pass_reminders_user_id_fkey:market_pass_reminders:profiles:user_id:c:true' THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 foreign keys';
  END IF;
  IF pg_get_indexdef('public.idx_market_download_events_pass_grant'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events USING btree (pass_grant_id) WHERE (event_target_type = ''pass_file''::text)'
     OR pg_get_indexdef('public.idx_market_download_events_pass_user_created'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events USING btree (user_id, workspace_subject, created_at DESC, item_id) WHERE (event_target_type = ''pass_file''::text)' THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 indexes';
  END IF;
END;
$verify_market_pass_existing_ddl_2$;
$rh_src_m4$;
  INSERT INTO _rh_log (test, msg) VALUES ('copy', 'M4 전체(profiles FK 포함) 적용(사본의 사전 확인·VERIFY 통과)');
END
$rh_copy_m4$;

-- ===== 되돌리기 사본(문자열로만 둔다 — 경우 안에서 실행) =====
DO $rh_sources$
BEGIN
  PERFORM pg_temp.guard();
  PERFORM pg_temp.ctx_set('src_d4', $rh_src_src_d4$-- 32번 묶음 M4 되돌리기: 다운로드 기록 → 회원권 기간 FK·인덱스 2개, 새 표 5개 → profiles FK 를 없앤다
--   (supabase/migrations/20270102103000_market_pass_existing_ddl_2.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): … → M5 down → M4 down(이 파일) → M3 down → M2 down → M1 down.
-- 데이터 면에서는 언제든 안전하다(FK·인덱스만 없어짐). 다만 되돌리기 조건(주문 0건 등)은 M2 down 이 본다.
-- 잠금: FK DROP 은 참조하는 표와 참조되는 표를 모두 ACCESS EXCLUSIVE 로 잠근다 — 다운로드 기록·profiles 의 읽기·쓰기가 모두 기다리므로 새벽에만, 10초 상한.
--   ACCESS EXCLUSIVE 는 profiles 의 행 잠금(FOR UPDATE)과도 충돌한다. 탈퇴 anonymize_member·관리자 예외 환불 admin_exception_market_refund 는
--   profiles 를 FOR UPDATE 로 잡은 뒤 다운로드 기록을 건드리므로 이 파일(다운로드 기록 → profiles)과 순서가 반대다. profiles 행 삭제의 CASCADE
--   (완전 삭제·auth.admin.deleteUser·미인증 계정 정리 cron 03:40 KST)도 profiles → 다운로드 기록 순서다. 겹치면 이 파일 또는 그 거래 한 건이 교착
--   희생된다(돈 문제 없음 — 다시 하면 된다). 그래서 03:30~03:50 KST 를 피하고, 탈퇴·관리자 예외 환불이 진행 중이 아닐 때만 돈다.
--   5분 정각(pg_cron */5 — 대사·점검)도 피한다: 새 표를 잠그는 동안 점검의 회원권 스냅숏이 잠금을 못 얻으면 PASS_HEALTH_CHECK_RETRYABLE 경보가
--   한 줄 생길 수 있다(판매 영향 없음 — 다음 정상 점검 또는 M3 down 이 닫는다).
--   순서를 profiles 먼저로 바꾸지 않는 이유: 다운로드 기록 INSERT 가 market_download_events 를 쥔 채 profiles KEY SHARE 를 기다리는 흔한 경로와 반대가 되기 때문.
-- 바꾸기 전에 지금 FK·인덱스가 M4 가 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인(잠금 없이): 지금 FK·인덱스가 M4 가 만든 그대로
DO $precheck_market_pass_existing_ddl_2_down$
BEGIN
  IF to_regclass('public.market_pass_grants') IS NULL
     OR (SELECT string_agg(c.conname || ':' || t.relname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                           ',' ORDER BY c.conname)
           FROM pg_constraint c
           JOIN pg_class t ON t.oid = c.conrelid
           JOIN pg_class r ON r.oid = c.confrelid
           JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
          WHERE c.contype = 'f'
            AND ((c.confrelid = 'public.profiles'::regclass
                  AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                     'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
                 OR c.conname = 'market_download_events_pass_grant_id_fkey'))
        IS DISTINCT FROM 'market_download_events_pass_grant_id_fkey:market_download_events:market_pass_grants:pass_grant_id:c:true,'
                         || 'market_pass_checkout_acks_user_id_fkey:market_pass_checkout_acks:profiles:user_id:r:true,'
                         || 'market_pass_grants_user_id_fkey:market_pass_grants:profiles:user_id:c:true,'
                         || 'market_pass_orders_user_id_fkey:market_pass_orders:profiles:user_id:r:true,'
                         || 'market_pass_refund_requests_user_id_fkey:market_pass_refund_requests:profiles:user_id:r:true,'
                         || 'market_pass_reminders_user_id_fkey:market_pass_reminders:profiles:user_id:c:true' THEN
    RAISE EXCEPTION 'PRECHECK: foreign keys are not the bundle 32 M4 definition';
  END IF;
  IF to_regclass('public.idx_market_download_events_pass_grant') IS NULL
     OR pg_get_indexdef('public.idx_market_download_events_pass_grant'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_grant ON public.market_download_events USING btree (pass_grant_id) WHERE (event_target_type = ''pass_file''::text)'
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NULL
     OR pg_get_indexdef('public.idx_market_download_events_pass_user_created'::regclass)
       IS DISTINCT FROM 'CREATE INDEX idx_market_download_events_pass_user_created ON public.market_download_events USING btree (user_id, workspace_subject, created_at DESC, item_id) WHERE (event_target_type = ''pass_file''::text)' THEN
    RAISE EXCEPTION 'PRECHECK: indexes are not the bundle 32 M4 definition';
  END IF;
END;
$precheck_market_pass_existing_ddl_2_down$;

-- 1. 잠금(market_download_events → profiles → 새 표 — 위 머리말의 교착 분석. 03:30~03:50 KST·탈퇴/관리자 예외 환불 진행 중에는 돌리지 않는다)
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,
  public.market_pass_checkout_acks, public.market_pass_reminders IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인
DO $recheck_market_pass_existing_ddl_2_down$
BEGIN
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.contype = 'f'
         AND c.conname IN ('market_download_events_pass_grant_id_fkey', 'market_pass_orders_user_id_fkey', 'market_pass_grants_user_id_fkey',
                           'market_pass_refund_requests_user_id_fkey', 'market_pass_checkout_acks_user_id_fkey', 'market_pass_reminders_user_id_fkey')) <> 6 THEN
    RAISE EXCEPTION 'RECHECK: bundle 32 M4 foreign keys changed';
  END IF;
END;
$recheck_market_pass_existing_ddl_2_down$;

-- 3. DDL(M4 와 같은 순서)
ALTER TABLE public.market_download_events DROP CONSTRAINT market_download_events_pass_grant_id_fkey;
DROP INDEX public.idx_market_download_events_pass_grant;
DROP INDEX public.idx_market_download_events_pass_user_created;
ALTER TABLE public.market_pass_orders DROP CONSTRAINT market_pass_orders_user_id_fkey;
ALTER TABLE public.market_pass_grants DROP CONSTRAINT market_pass_grants_user_id_fkey;
ALTER TABLE public.market_pass_refund_requests DROP CONSTRAINT market_pass_refund_requests_user_id_fkey;
ALTER TABLE public.market_pass_checkout_acks DROP CONSTRAINT market_pass_checkout_acks_user_id_fkey;
ALTER TABLE public.market_pass_reminders DROP CONSTRAINT market_pass_reminders_user_id_fkey;

-- 4. 짧은 VERIFY
DO $verify_market_pass_existing_ddl_2_down$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f'
                AND ((c.confrelid = 'public.profiles'::regclass
                      AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                         'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
                     OR c.conname = 'market_download_events_pass_grant_id_fkey'))
     OR to_regclass('public.idx_market_download_events_pass_grant') IS NOT NULL
     OR to_regclass('public.idx_market_download_events_pass_user_created') IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M4 objects still exist';
  END IF;
END;
$verify_market_pass_existing_ddl_2_down$;
$rh_src_src_d4$);
  PERFORM pg_temp.ctx_set('src_d3', $rh_src_src_d3$-- 32번 묶음 M3 되돌리기: 자동 점검·재개 점검·탈퇴 판정을 바탕 정의로 되돌리고 새 함수 4개를 없앤다
--   (supabase/migrations/20270102102000_market_pass_payment_hooks.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): ① 판매 끔·헤더 링크 삭제 → ①' 알림 종류 값 제거 → ② 코드를 32번 전으로 → ③ M5 down → M4 down → M3 down(이 파일) → M2 down → M1 down.
-- 회원권 주문이 하나라도 있으면 멈춘다(PASS_DOWN_BLOCKED_HAS_ORDERS — 그 뒤에는 되돌리기 대신 판매 끄기 + 앞으로 고치기, 13-3).
-- 마지막 단계로 열린 회원권 점검 경보(PASS_HEALTH_CHECK_FAILED·PASS_HEALTH_CHECK_RETRYABLE·PASS_RECONCILE_FAILED)를 닫는다(되돌린 뒤 해소할 코드가 없으므로).
--   그 밖의 PASS_% 경보가 열려 있으면 주문 관련 경보라 조건 위반 — PASS_DOWN_BLOCKED_OPEN_ALERTS 로 멈춘다.
-- 바꾸기 전에 지금 정의가 이 묶음이 만든 지문인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음). 끝에 바탕 지문(e563…·edbb…·5515…)을 VERIFY 한다.
-- 실행 시각: 5분 정각(pg_cron */5 — 대사 payment-reconciliation-http-5m·점검 payment-reconciliation-health-5m)을 피한다.
--   이 파일이 점검 함수를 바꾸는 순간 점검이 겹치면 잠금을 기다리거나 회원권 점검 경보(PASS_HEALTH_CHECK_RETRYABLE)가 한 줄 생길 수 있다.
--   그 경보는 아래 3 에서 닫고 끝의 VERIFY 가 '열린 PASS_% 경보 0' 을 확인하지만, VERIFY 는 커밋 전에 돈다 — 이 파일보다 먼저 시작해
--   옛 점검 함수로 돌던 실행이 이 파일 커밋 뒤에 경보를 남기면 VERIFY 는 그것을 보지 못한다(되돌린 뒤의 점검 함수는 PASS_ 경보를 만들지 않는다).
--   그래서 적용(커밋) 뒤 확인 단계로 다음이 0 인지 본다:
--     SELECT count(*) FROM public.payment_reconciliation_alerts WHERE resolved_at IS NULL AND code LIKE 'PASS\_%';
--   0 이 아니면 그 줄은 PASS_HEALTH_CHECK_FAILED·PASS_HEALTH_CHECK_RETRYABLE·PASS_RECONCILE_FAILED 중 하나여야 한다 — 5분 정각을 피해
--   resolved_at 을 채워 닫고 다시 0 인지 확인한다(그 밖의 코드면 멈추고 원인을 본다).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인
DO $precheck_market_pass_payment_hooks_down$
DECLARE
  -- M3 가 만든 함수(재정의 3개 포함)의 지문
  v_fn text[][] := ARRAY[
    ARRAY['public.enforce_payment_reconciliation_health()', '1b54b9575e194b64c9ae4f22f3eae369'],
    ARRAY['public.get_my_market_pass_payments()', 'c2e3f822c33b931d9dffeea9788be835'],
    ARRAY['public.list_market_pass_admin(jsonb)', '2f614ec44a234e1897a02d4a44725d88'],
    ARRAY['public.market_pass_health_snapshot()', '2e7f820434bec35084f9cdbc5c6f9729'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', 'cebbff01644aa16ccf81468687d2c9d7'],
    ARRAY['public.payapp_sales_resume_blockers()', '02bb9d8204fac54b8cb5c2c9e3506553'],
    ARRAY['public.report_market_pass_lines(timestamp with time zone,timestamp with time zone)', '29bbffcba7f4c8006b1ac35e1690452c']
  ];
  i integer;
BEGIN
  IF to_regclass('public.market_pass_orders') IS NOT NULL AND EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'market-pass-expiry-reminder') THEN
    RAISE EXCEPTION 'PRECHECK: run M5 down (20270102110000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conname = 'market_download_events_pass_grant_id_fkey') THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20270102103000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 32 M3 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
              WHERE a.resolved_at IS NULL AND a.code LIKE 'PASS\_%'
                AND a.code NOT IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE', 'PASS_RECONCILE_FAILED')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_OPEN_ALERTS';
  END IF;
END;
$precheck_market_pass_payment_hooks_down$;

-- 1. 재정의 세 함수를 바탕 원문으로(CREATE OR REPLACE — 성질·권한은 그대로)
CREATE OR REPLACE FUNCTION public.enforce_payment_reconciliation_health()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_enforce_payment_reconciliation_health$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_stale_count integer;
  v_manual_count integer;
  v_backlog integer;
  v_scheduler_stale boolean;
  v_should_disable boolean;
  v_code text;
  v_message text;
  v_kakao_marker_active_count integer;
  v_kakao_marker_frozen_count integer;
  v_kakao_marker_disable boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
  v_payapp_cancel_frozen_count integer;
  v_payapp_scheduler_unhealthy boolean;
  v_payapp_disable boolean;
  v_payapp_code text;
  v_feedback_ack timestamptz;
  v_feedback_unprocessed_count integer;
  v_feedback_latest timestamptz;
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  SELECT COUNT(*)::integer
    INTO v_stale_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status IN ('confirming', 'fulfillment_pending')
     AND updated_at <= now() - interval '10 minutes';

  SELECT COUNT(*)::integer
    INTO v_manual_count
    FROM public.payment_orders
   WHERE provider = 'kakaopay'
     AND status = 'manual_review';

  v_backlog := public.payment_reconciliation_backlog_count();
  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );
  v_should_disable := v_stale_count > 0
    OR v_manual_count > 0
    OR v_scheduler_stale
    OR v_scheduler.consecutive_failures >= 3;

  IF v_stale_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_STALE_PAYMENT';
    v_message := '10분 이상 완료되지 않은 카카오페이 승인 또는 지급 건이 있습니다.';
  ELSIF v_manual_count > 0 THEN
    v_code := 'PAYMENT_RECONCILIATION_MANUAL_REVIEW';
    v_message := '카카오페이 대사 수동 확인 건이 있습니다.';
  ELSIF v_scheduler.consecutive_failures >= 3 THEN
    v_code := 'PAYMENT_RECONCILIATION_REPEATED_FAILURE';
    v_message := '결제 대사 작업이 3회 연속 실패했습니다.';
  ELSIF v_scheduler_stale THEN
    v_code := 'PAYMENT_RECONCILIATION_SCHEDULER_STALE';
    v_message := '결제 대사 성공 기록이 15분 이상 갱신되지 않았습니다.';
  END IF;

  IF v_should_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_code
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (
      code,
      severity,
      message,
      details
    )
    SELECT
      v_code,
      'critical',
      v_message,
      jsonb_build_object(
        'stale_count', v_stale_count,
        'manual_review_count', v_manual_count,
        'backlog', v_backlog,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    WHERE NOT EXISTS (
      SELECT 1
        FROM public.payment_reconciliation_alerts pra
       WHERE pra.code = v_code
         AND pra.resolved_at IS NULL
    );
  END IF;

  -- 카카오 부분취소 표식 블록: 미처리 표식 + 크레딧 사용 가능이 10분을 넘으면 카카오 판매를 끈다.
  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_kakao_marker_active_count, v_kakao_marker_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'kakaopay'
     AND ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
     AND ppt.partial_cancel_processed_at IS NULL;

  v_kakao_marker_disable := v_kakao_marker_active_count > 0;

  IF v_kakao_marker_disable THEN
    UPDATE public.payment_runtime_config
       SET kakaopay_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = 'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED'
     WHERE id = true
       AND kakaopay_accepts_new_orders = true;

    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED',
      'critical',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object('count', v_kakao_marker_active_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  ELSIF v_kakao_marker_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'KAKAOPAY_PARTIAL_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '카카오페이 부분취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있음).',
      jsonb_build_object('count', v_kakao_marker_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 페이앱 블록: 돈이 걸린 위험만 판매를 끈다.
  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer,
    COUNT(*) FILTER (WHERE cs.status IS DISTINCT FROM 'active')::integer
    INTO v_payapp_cancel_active_count, v_payapp_cancel_frozen_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

  v_payapp_scheduler_unhealthy := v_scheduler_stale OR v_scheduler.consecutive_failures >= 3;

  v_payapp_disable := v_payapp_unfulfilled_count > 0
    OR v_payapp_money_review_count > 0
    OR v_payapp_cancel_active_count > 0
    OR v_payapp_scheduler_unhealthy;

  -- change_ticket에 남길 첫 code. 경보는 아래에서 조건마다 따로 남긴다.
  IF v_payapp_unfulfilled_count > 0 THEN
    v_payapp_code := 'PAYAPP_PAID_UNFULFILLED';
  ELSIF v_payapp_cancel_active_count > 0 THEN
    v_payapp_code := 'PAYAPP_CANCEL_UNPROCESSED';
  ELSIF v_payapp_money_review_count > 0 THEN
    v_payapp_code := 'PAYAPP_MONEY_RISK_REVIEW';
  ELSIF v_payapp_scheduler_unhealthy THEN
    v_payapp_code := 'PAYAPP_RECONCILIATION_UNHEALTHY';
  END IF;

  IF v_payapp_disable THEN
    UPDATE public.payment_runtime_config
       SET payapp_accepts_new_orders = false,
           changed_at = now(),
           changed_by = 'payment_reconciliation_health',
           change_ticket = v_payapp_code
     WHERE id = true
       AND payapp_accepts_new_orders = true;
  END IF;

  -- 스케줄러 이상은 기존 블록이 이미 경보를 남기므로 돈 위험 조건만 페이앱 경보로 남긴다.
  -- 조건마다 따로 남겨 한 조건이 다른 조건(특히 취소 미처리)을 가리지 않게 한다.
  IF v_payapp_unfulfilled_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_PAID_UNFULFILLED',
      'critical',
      '결제완료가 기록됐지만 10분 넘게 크레딧이 지급되지 않은 페이앱 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_active_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED',
      'critical',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았고 크레딧을 쓸 수 있는 상태입니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_money_review_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_MONEY_RISK_REVIEW',
      'critical',
      '돈이 걸린 페이앱 수동 확인 건이 있습니다.',
      jsonb_build_object(
        'paid_unfulfilled_count', v_payapp_unfulfilled_count,
        'money_review_count', v_payapp_money_review_count,
        'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
        'consecutive_failures', v_scheduler.consecutive_failures,
        'last_succeeded_at', v_scheduler.last_succeeded_at
      )
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  IF v_payapp_cancel_frozen_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES (
      'PAYAPP_CANCEL_UNPROCESSED_FROZEN',
      'warning',
      '페이앱 취소 처리가 10분 넘게 끝나지 않았습니다(크레딧은 묶여 있거나 지급 전).',
      jsonb_build_object('count', v_payapp_cancel_frozen_count)
    )
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  -- 기록되지 않은 페이앱 통보: 경보만 남기고 판매는 끄지 않는다.
  -- 이미 확인(해소)된 경보가 덮은 시각 이후만 센다. 해소하면 다시 울리지 않는다.
  SELECT MAX((details->>'latest_received_at')::timestamptz)
    INTO v_feedback_ack
    FROM public.payment_reconciliation_alerts
   WHERE code = 'PAYAPP_FEEDBACK_UNPROCESSED';

  -- pending·failed는 payment_webhook_events_pending_idx, 표식 없이 ignored로 닫힌 취소 계열 통보는
  -- payment_webhook_events_ignored_cancel_idx를 타도록 두 부분으로 나눈다.
  -- PROCESS: 실패는 표식이 이미 커밋된 경우라 취소 미처리 점검과 대사가 다룬다. 사이트 밖 통보는 뺀다.
  SELECT COUNT(*)::integer, MAX(e.received_at)
    INTO v_feedback_unprocessed_count, v_feedback_latest
    FROM (
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status IN ('pending', 'failed')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND (pwe.processing_status = 'pending'
              OR COALESCE(pwe.last_error_code, '') NOT LIKE 'PROCESS:%')
      UNION ALL
      SELECT pwe.received_at
        FROM public.payment_webhook_events pwe
       WHERE pwe.processing_status = 'ignored'
         AND pwe.event_type IN ('PAYAPP_PAY_STATE_9', 'PAYAPP_PAY_STATE_64', 'PAYAPP_PAY_STATE_70', 'PAYAPP_PAY_STATE_71')
         AND pwe.transmission_id LIKE 'payapp:%'
         AND pwe.received_at <= now() - interval '30 minutes'
         AND pwe.received_at > COALESCE(v_feedback_ack, '-infinity'::timestamptz)
         AND COALESCE(pwe.last_error_code, '') <> 'PAYAPP_FOREIGN_FEEDBACK'
    ) e;

  IF v_feedback_unprocessed_count > 0 THEN
    INSERT INTO public.payment_reconciliation_alerts (code, severity, message, details)
    VALUES ('PAYAPP_FEEDBACK_UNPROCESSED', 'critical',
            '30분 넘게 처리되지 않은 페이앱 통보가 있습니다. 페이앱 관리자 내역과 대조하세요.',
            jsonb_build_object('count', v_feedback_unprocessed_count, 'latest_received_at', v_feedback_latest))
    ON CONFLICT (code, (COALESCE(details ->> 'payment_order_id', details ->> 'mul_no', details ->> 'dedupe_key', ''))) WHERE resolved_at IS NULL DO NOTHING;
  END IF;

  RETURN jsonb_build_object(
    'healthy', NOT (v_should_disable OR v_kakao_marker_disable),
    'backlog', v_backlog,
    'stale_count', v_stale_count,
    'manual_review_count', v_manual_count,
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_started_at', v_scheduler.last_started_at,
    'last_succeeded_at', v_scheduler.last_succeeded_at,
    'kakaopay_disabled', v_should_disable OR v_kakao_marker_disable,
    'payapp_disabled', v_payapp_disable
  );
END;
$fn_enforce_payment_reconciliation_health$;

CREATE OR REPLACE FUNCTION public.payapp_sales_resume_blockers()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_payapp_sales_resume_blockers$
DECLARE
  v_scheduler public.payment_reconciliation_scheduler%ROWTYPE;
  v_scheduler_stale boolean;
  v_payapp_unfulfilled_count integer;
  v_payapp_money_review_count integer;
  v_payapp_cancel_active_count integer;
BEGIN
  SELECT *
    INTO v_scheduler
    FROM public.payment_reconciliation_scheduler
   WHERE id = 1;

  v_scheduler_stale := v_scheduler.last_started_at IS NOT NULL
    AND (
      v_scheduler.last_succeeded_at IS NULL
      OR v_scheduler.last_succeeded_at <= now() - interval '15 minutes'
    );

  SELECT COUNT(*)::integer
    INTO v_payapp_unfulfilled_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND ppt.paid_feedback_recorded_at <= now() - interval '10 minutes'
     AND po.source_id IS NULL
     -- [10번] 시작
-- [10번 원래]      AND ppt.cancel_feedback_recorded_at IS NULL
-- [10번 원래]      AND ppt.partial_cancel_feedback_recorded_at IS NULL;
     AND ppt.cancel_feedback_recorded_at IS NULL
     AND ppt.partial_cancel_feedback_recorded_at IS NULL
     AND NOT EXISTS ( SELECT 1 FROM public.withdrawn_member_record_events wre WHERE wre.kind = 'held_order_closed' AND wre.ref_id = po.id );
     -- [10번] 끝

  SELECT COUNT(*)::integer
    INTO v_payapp_money_review_count
    FROM public.payment_orders po
   WHERE po.provider = 'payapp'
     AND po.status = 'manual_review'
     AND po.failure_code IN (
       'PAYAPP_FEEDBACK_MISMATCH',
       'PAYAPP_MUL_NO_CONFLICT',
       'PAYAPP_PARTIAL_CANCEL',
       'PAYAPP_READY_CANCEL_FAILED',
       'PAYAPP_FULFILLMENT_RETRY_EXHAUSTED',
       'PAYAPP_CANCEL_HANDLING_FAILED'
     );

  SELECT
    COUNT(*) FILTER (WHERE cs.status = 'active')::integer
    INTO v_payapp_cancel_active_count
    FROM public.payment_orders po
    JOIN public.payment_provider_transactions ppt ON ppt.payment_order_id = po.id
    LEFT JOIN public.credit_sources cs ON cs.payment_order_id = po.id
   WHERE po.provider = 'payapp'
     AND (
       (ppt.cancel_feedback_recorded_at <= now() - interval '10 minutes'
        AND ppt.cancel_processed_at IS NULL)
       OR (ppt.partial_cancel_feedback_recorded_at <= now() - interval '10 minutes'
           AND ppt.partial_cancel_processed_at IS NULL)
     );

  RETURN jsonb_build_object(
    'paid_unfulfilled_count', v_payapp_unfulfilled_count,
    'money_review_count', v_payapp_money_review_count,
    'cancel_unprocessed_active_count', v_payapp_cancel_active_count,
    -- 점검 작업 기록 행이 없으면 건강하다고 볼 근거가 없으므로 막는다.
    'scheduler_unhealthy', COALESCE(v_scheduler_stale OR v_scheduler.consecutive_failures >= 3, true),
    'consecutive_failures', v_scheduler.consecutive_failures,
    'last_succeeded_at', v_scheduler.last_succeeded_at
  );
END;
$fn_payapp_sales_resume_blockers$;

CREATE OR REPLACE FUNCTION public.member_withdrawal_facts(p_user_id uuid, p_ticket_retention_agreed boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_withdrawal_facts$
DECLARE
  v_policy jsonb := public.member_withdrawal_policy();
  v_now timestamptz := now();
  v_profile public.profiles%ROWTYPE;
  v_order_ids uuid[];
  v_order_id_texts text[];
  v_order_keys text[];
  v_mul_nos text[];
  v_paid_reasons text[] := ARRAY[]::text[];
  v_had_payment boolean;
  v_has_orders boolean;
  v_in_orders integer;
  v_in_attempts integer;
  v_in_markers integer;
  v_in_webhooks integer;
  v_in_point_refunds integer;
  v_in_market_refunds integer;
  v_in_sources integer;
  v_in_alerts integer;
  v_in_jobs integer;
  v_in_total integer;
  v_open_periods jsonb := '[]'::jsonb;
  v_unverified jsonb;
  v_redaction jsonb := '[]'::jsonb;
  v_slugs text[];
  v_keywords text[];
  v_account_at timestamptz;
  v_quiet integer := public.member_withdrawal_policy_days('selfWithdrawOrderQuietDays');
  v_buffer integer := public.member_withdrawal_policy_days('withdrawRefundDeadlineBufferDays');
  v_setting_days integer := public.point_charge_refund_days();
  v_src record;
  v_order public.payment_orders%ROWTYPE;
  v_root_created timestamptz;
  v_ack_days integer;
  v_days integer;
  v_deadline timestamptz;
  v_until timestamptz;
  v_breakdown jsonb := '[]'::jsonb;
  v_total integer := 0;
  v_paid integer := 0;
  v_free integer := 0;
  v_expired integer := 0;
  v_cash integer := 0;
  v_cash_unknown boolean := false;
  v_is_paid boolean;
  v_value integer;
  v_last_activity timestamptz;
  v_quiet_until timestamptz;
  v_recent boolean;
  v_last_payment timestamptz;
  v_last_market timestamptz;
  v_last_ticket timestamptz;
  v_refund_tickets uuid[];
  v_ticket_count integer;
  v_pending_tickets integer;
  v_open_request uuid;
  v_has_request boolean;
  v_marketing_agreed boolean;
  v_self_enabled boolean;
  v_self_reasons text[] := ARRAY[]::text[];
  v_request_reasons text[] := ARRAY[]::text[];
  v_retain_tickets boolean;
BEGIN
  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('userId', p_user_id, 'exists', false);
  END IF;

  SELECT COALESCE(array_agg(o.id), '{}'), COALESCE(array_agg(o.id::text), '{}'), COALESCE(array_agg(o.order_id), '{}')
    INTO v_order_ids, v_order_id_texts, v_order_keys
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id;
  SELECT COALESCE(array_agg(t.provider_transaction_id) FILTER (WHERE t.provider_transaction_id IS NOT NULL), '{}')
    INTO v_mul_nos
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids);
  v_has_orders := cardinality(v_order_ids) > 0
    OR EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p_user_id);

  -- 결제 회원(had_payment)
  IF EXISTS (
    SELECT 1 FROM public.payment_orders o
     WHERE o.user_id = p_user_id
       AND (o.status IN ('completed', 'refunded', 'cancel_pending', 'fulfillment_pending', 'confirming', 'manual_review')
            OR o.approved_at IS NOT NULL
            OR o.canceled_at IS NOT NULL
            OR EXISTS (SELECT 1 FROM public.payment_history h WHERE h.payment_order_id = o.id)
            OR EXISTS (SELECT 1 FROM public.payment_provider_transactions t
                        WHERE t.payment_order_id = o.id
                          AND (t.paid_feedback_recorded_at IS NOT NULL OR t.admin_paid_confirmed_at IS NOT NULL
                               OR t.cancel_feedback_recorded_at IS NOT NULL OR t.partial_cancel_feedback_recorded_at IS NOT NULL)))
  ) THEN
    v_paid_reasons := v_paid_reasons || 'MONEY_ORDER'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_history h WHERE h.user_id = p_user_id AND h.amount > 0) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_HISTORY'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase') THEN
    v_paid_reasons := v_paid_reasons || 'PLAN_PURCHASE_SOURCE'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_orders o
              WHERE o.user_id = p_user_id AND o.failure_code IN ('PAYAPP_FEEDBACK_MISMATCH', 'PAYAPP_MUL_NO_CONFLICT')) THEN
    v_paid_reasons := v_paid_reasons || 'FEEDBACK_VERIFICATION_FAILED'::text;
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_admin_actions paa WHERE paa.payment_order_id = ANY (v_order_ids)) THEN
    v_paid_reasons := v_paid_reasons || 'PAYMENT_ADMIN_ACTION'::text;
  END IF;
  v_had_payment := cardinality(v_paid_reasons) > 0;
  v_retain_tickets := v_had_payment OR p_ticket_retention_agreed IS NOT FALSE;

  -- 진행 중(종류별)
  SELECT count(*)::integer INTO v_in_orders
    FROM public.payment_orders o
   WHERE o.user_id = p_user_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired');
  SELECT count(*)::integer INTO v_in_attempts
    FROM public.checkout_attempts a
   WHERE a.user_id = p_user_id
     AND a.status IN ('claimed', 'manual_review')
     AND ((a.payment_order_id IS NULL AND a.expires_at > v_now)
          OR EXISTS (SELECT 1 FROM public.payment_orders o
                      WHERE o.id = a.payment_order_id AND o.status NOT IN ('completed', 'refunded', 'failed', 'expired')));
  SELECT count(*)::integer INTO v_in_markers
    FROM public.payment_provider_transactions t
   WHERE t.payment_order_id = ANY (v_order_ids)
     AND ((t.cancel_feedback_recorded_at IS NOT NULL AND t.cancel_processed_at IS NULL)
          OR (t.partial_cancel_feedback_recorded_at IS NOT NULL AND t.partial_cancel_processed_at IS NULL));
  SELECT count(*)::integer INTO v_in_webhooks
    FROM public.payment_webhook_events w
   WHERE w.processing_status IN ('pending', 'failed')
     AND w.transmission_id LIKE 'payapp:%'
     AND split_part(w.transmission_id, ':', 2) = ANY (v_mul_nos);
  SELECT count(*)::integer INTO v_in_point_refunds
    FROM public.refund_requests rr
   WHERE rr.user_id = p_user_id AND rr.status IN ('pending_review', 'processing', 'retryable_failed', 'manual_review');
  SELECT count(*)::integer INTO v_in_market_refunds
    FROM public.market_refund_requests mr
   WHERE mr.user_id = p_user_id AND mr.status = 'pending';
  SELECT count(*)::integer INTO v_in_sources
    FROM public.credit_sources s
   WHERE s.user_id = p_user_id
     AND (s.status = 'pending_refund'
          OR (s.source_category = 'system_refund'
              AND COALESCE((SELECT r.root_in_progress FROM public.credit_source_paid_root(s.id) r LIMIT 1), false)));
  SELECT count(*)::integer INTO v_in_alerts
    FROM public.payment_reconciliation_alerts a
   WHERE a.resolved_at IS NULL
     AND ((a.details ->> 'payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'order_payment_order_id') = ANY (v_order_id_texts)
          OR (a.details ->> 'mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'orig_mul_no') = ANY (v_mul_nos)
          OR (a.details ->> 'order_id') = ANY (v_order_keys)
          OR (a.details ->> 'user_id') = p_user_id::text);
  SELECT count(*)::integer INTO v_in_jobs
    FROM public.generate_listboard_generation_jobs j
   WHERE j.user_id = p_user_id AND j.status IN ('queued', 'running');
  v_in_total := v_in_orders + v_in_attempts + v_in_markers + v_in_webhooks + v_in_point_refunds
    + v_in_market_refunds + v_in_sources + v_in_alerts + v_in_jobs;

  -- 크레딧(원천별, 만료 순)과 환불 기간이 남은 유료 충전 건
  FOR v_src IN
    SELECT s.id, s.source_category, s.status, s.remaining_credits, s.expires_at, s.created_at, s.payment_order_id,
           r.root_source_id, r.payment_order_id AS root_order_id
      FROM public.credit_sources s
      LEFT JOIN LATERAL (SELECT x.root_source_id, x.payment_order_id FROM public.credit_source_paid_root(s.id) x LIMIT 1) r ON true
     WHERE s.user_id = p_user_id AND s.remaining_credits > 0
     ORDER BY s.expires_at NULLS LAST, s.id
  LOOP
    v_is_paid := v_src.root_source_id IS NOT NULL OR v_src.source_category = 'plan_purchase';
    IF v_src.expires_at IS NOT NULL AND v_src.expires_at <= v_now THEN
      v_expired := v_expired + v_src.remaining_credits;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', 0, 'expired_cleared', v_src.remaining_credits,
        'expires_at', v_src.expires_at, 'cash_value', NULL));
    ELSE
      v_total := v_total + v_src.remaining_credits;
      v_value := NULL;
      IF v_is_paid THEN
        v_paid := v_paid + v_src.remaining_credits;
        v_value := public.point_charge_cash_value(v_src.id, v_src.remaining_credits);
        IF v_value IS NULL THEN
          v_cash_unknown := true;
        ELSE
          v_cash := v_cash + v_value;
        END IF;
      ELSE
        v_free := v_free + v_src.remaining_credits;
      END IF;
      v_breakdown := v_breakdown || jsonb_build_array(jsonb_build_object(
        'source_id', v_src.id, 'category', v_src.source_category, 'paid', v_is_paid, 'paid_root_id', v_src.root_source_id,
        'credits', v_src.remaining_credits, 'forfeited', v_src.remaining_credits, 'expired_cleared', 0,
        'expires_at', v_src.expires_at, 'cash_value', v_value));
    END IF;

    IF v_is_paid THEN
      -- eligibility 와 같은 식: 뿌리 주문·뿌리 원천 기준, 일수 COALESCE(GREATEST(설정, 결제 전 동의), 7)
      v_order := NULL;
      SELECT * INTO v_order FROM public.payment_orders o WHERE o.id = COALESCE(v_src.root_order_id, v_src.payment_order_id);
      SELECT c.created_at INTO v_root_created FROM public.credit_sources c WHERE c.id = COALESCE(v_src.root_source_id, v_src.id);
      v_ack_days := NULL;
      SELECT a.refund_days INTO v_ack_days
        FROM public.checkout_attempts ca
        JOIN public.point_charge_checkout_acks a
          ON a.user_id = ca.user_id AND a.checkout_attempt_id = ca.checkout_attempt_id
       WHERE ca.id = v_order.checkout_attempt_id;
      v_days := COALESCE(GREATEST(v_setting_days, v_ack_days), 7);
      v_deadline := public.point_charge_refund_deadline(GREATEST(v_order.approved_at, v_root_created), v_days);
      v_until := CASE WHEN v_deadline IS NULL OR v_buffer IS NULL THEN NULL ELSE v_deadline + make_interval(days => v_buffer) END;
      IF v_until IS NULL OR v_until > v_now THEN
        v_open_periods := v_open_periods || jsonb_build_array(jsonb_build_object(
          'sourceId', v_src.id, 'rootSourceId', COALESCE(v_src.root_source_id, v_src.id), 'paymentOrderId', v_order.id,
          'deadline', v_deadline, 'blockedUntil', v_until, 'refundDays', v_days,
          'inBuffer', v_deadline IS NOT NULL AND v_deadline <= v_now));
      END IF;
    END IF;
  END LOOP;

  -- 페이앱 요청 미확인 주문
  SELECT COALESCE(jsonb_agg(o.id ORDER BY o.created_at), '[]'::jsonb) INTO v_unverified
    FROM public.payment_orders o
    JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id
     AND o.status = 'expired'
     AND o.failure_code IN ('PAYAPP_REQUEST_OUTCOME_EXPIRED', 'PAYAPP_READY_CANCEL_FAILED')
     AND t.provider_transaction_id IS NOT NULL
     AND COALESCE(t.provider_status, '') NOT IN ('8', '16', '32');

  -- 문의
  v_slugs := ARRAY(SELECT jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionRefundCategorySlugs') = 'array'
                                                         THEN v_policy -> 'redactionRefundCategorySlugs' ELSE '[]'::jsonb END));
  v_keywords := ARRAY(SELECT k FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(v_policy -> 'redactionAccountRequestKeywords') = 'array'
                                                                  THEN v_policy -> 'redactionAccountRequestKeywords' ELSE '[]'::jsonb END) AS k
                       WHERE btrim(k) <> '');
  -- [13번] (가) 계좌 요청 시각: 지금 답변과 답변 수정 이력(그때 회원이 보던 글·보이기 시작한 시각)을 함께 본다.
  SELECT min(x.at) INTO v_account_at
    FROM (SELECT t.responded_at AS at
            FROM public.support_tickets t
           WHERE t.user_id = p_user_id
             AND t.responded_at IS NOT NULL
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(COALESCE(t.admin_response, ''), k) > 0)
          UNION ALL
          SELECT ar.previous_shown_at
            FROM public.support_ticket_answer_revisions ar
            JOIN public.support_tickets t ON t.id = ar.ticket_id
           WHERE t.user_id = p_user_id
             AND EXISTS (SELECT 1 FROM unnest(v_keywords) AS k WHERE strpos(ar.previous_response, k) > 0)) x;

  SELECT count(*)::integer,
         count(*) FILTER (WHERE t.status IN ('pending', 'in_progress'))::integer,
         max(GREATEST(t.responded_at, t.response_edited_at, t.member_updated_at, t.created_at)) -- [13번] (다) 답변 수정 시각
    INTO v_ticket_count, v_pending_tickets, v_last_ticket
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id;

  SELECT COALESCE(array_agg(t.id ORDER BY t.created_at), '{}') INTO v_refund_tickets
    FROM public.support_tickets t
   WHERE t.user_id = p_user_id
     AND (COALESCE(t.category_snapshot ->> 'slug', (SELECT c.slug FROM public.support_ticket_categories c WHERE c.id = t.category_id)) = ANY (v_slugs)
          OR EXISTS (SELECT 1 FROM public.market_refund_requests mr WHERE mr.support_ticket_id = t.id));

  -- 가림 확인 필요(확인 뒤 회원이 고쳤거나 답변이 달렸으면 다시 필요)
  IF v_retain_tickets THEN
    WITH tk AS (
      SELECT t.*,
             (t.id = ANY (v_refund_tickets)) AS refund_related,
             (v_account_at IS NOT NULL AND (t.created_at > v_account_at OR t.member_updated_at > v_account_at)) AS after_account,
             (t.redaction_reviewed_at IS NOT NULL
              AND t.redaction_reviewed_at >= COALESCE(GREATEST(t.member_updated_at, t.responded_at, t.response_edited_at), '-infinity'::timestamptz)) AS reviewed -- [13번] 수정 시각
        FROM public.support_tickets t
       WHERE t.user_id = p_user_id
    ), items AS (
      SELECT 'support_ticket'::text AS kind, tk.id, tk.created_at,
             left(regexp_replace(tk.subject, '\s+', ' ', 'g'), 30) AS preview,
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(tk.subject) OR public.member_text_has_long_number(tk.message)
                         OR public.member_text_has_long_number(tk.admin_response) THEN 'LONG_NUMBER' END], NULL) AS reasons
        FROM tk
       WHERE NOT tk.reviewed
      UNION ALL
      SELECT 'support_ticket_revision', rv.id, rv.created_at,
             left(regexp_replace(COALESCE(rv.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(rv.subject) OR public.member_text_has_long_number(rv.message) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_revisions rv
        JOIN tk ON tk.id = rv.ticket_id
       WHERE rv.redaction_reviewed_at IS NULL
      -- [13번] (나) 답변 수정 이력: 부모 문의의 환불 관련·계좌 요청 뒤, 이전 답변·수정 사유의 긴 숫자
      UNION ALL
      SELECT 'support_ticket_answer_revision', ar.id, ar.created_at,
             left(regexp_replace(COALESCE(tk.subject, ''), '\s+', ' ', 'g'), 30),
             array_remove(ARRAY[
               CASE WHEN tk.refund_related THEN 'REFUND_RELATED' END,
               CASE WHEN tk.after_account THEN 'AFTER_ACCOUNT_REQUEST' END,
               CASE WHEN public.member_text_has_long_number(ar.previous_response) OR public.member_text_has_long_number(ar.reason) THEN 'LONG_NUMBER' END], NULL)
        FROM public.support_ticket_answer_revisions ar
        JOIN tk ON tk.id = ar.ticket_id
       WHERE ar.redaction_reviewed_at IS NULL
      UNION ALL
      SELECT 'refund_request', rr.id, rr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.refund_requests rr
       WHERE v_had_payment
         AND rr.user_id = p_user_id
         AND (rr.redaction_reviewed_at IS NULL OR rr.redaction_reviewed_at < rr.updated_at)
         AND (public.member_text_has_long_number(rr.reason) OR public.member_text_has_long_number(rr.admin_note)
              OR public.member_text_has_long_number(rr.member_reject_reason)) -- [16번] 회원에게 보낸 거절 사유
      UNION ALL
      SELECT 'market_refund_request', mr.id, mr.created_at, NULL::text,
             ARRAY['LONG_NUMBER']::text[]
        FROM public.market_refund_requests mr
       WHERE v_had_payment
         AND mr.user_id = p_user_id
         AND (mr.redaction_reviewed_at IS NULL OR mr.redaction_reviewed_at < mr.updated_at)
         AND (public.member_text_has_long_number(mr.reason) OR public.member_text_has_long_number(mr.admin_note))
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object('kind', i.kind, 'id', i.id, 'preview', i.preview, 'reasons', to_jsonb(i.reasons))
                              ORDER BY i.created_at, i.id), '[]'::jsonb)
      INTO v_redaction
      FROM items i
     WHERE cardinality(i.reasons) > 0;
  END IF;

  -- 사건 시각
  SELECT GREATEST(max(o.created_at), max(o.approved_at), max(o.canceled_at),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at))
    INTO v_last_activity
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_activity IS NULL THEN
    SELECT max(a.created_at) INTO v_last_activity FROM public.checkout_attempts a WHERE a.user_id = p_user_id;
  END IF;
  v_quiet_until := CASE WHEN v_last_activity IS NULL THEN NULL
                        WHEN v_quiet IS NULL THEN 'infinity'::timestamptz
                        ELSE v_last_activity + make_interval(days => v_quiet) END;
  v_recent := v_quiet_until IS NOT NULL AND v_quiet_until > v_now;

  SELECT GREATEST(max(o.approved_at), max(o.canceled_at),
                  max(t.paid_feedback_recorded_at), max(t.cancel_feedback_recorded_at),
                  max(t.partial_cancel_feedback_recorded_at), max(t.admin_paid_confirmed_at),
                  (SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                  (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
    INTO v_last_payment
    FROM public.payment_orders o
    LEFT JOIN public.payment_provider_transactions t ON t.payment_order_id = o.id
   WHERE o.user_id = p_user_id;
  IF v_last_payment IS NULL THEN
    SELECT GREATEST((SELECT max(rr.processed_at) FROM public.refund_requests rr WHERE rr.user_id = p_user_id),
                    (SELECT max(a.created_at) FROM public.checkout_attempts a WHERE a.user_id = p_user_id))
      INTO v_last_payment;
  END IF;
  SELECT GREATEST((SELECT max(mo.created_at) FROM public.market_purchase_orders mo WHERE mo.user_id = p_user_id),
                  (SELECT max(mr.processed_at) FROM public.market_refund_requests mr WHERE mr.user_id = p_user_id))
    INTO v_last_market;

  -- 요청·마케팅·스위치
  SELECT r.id INTO v_open_request FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id AND r.status = 'pending';
  v_has_request := EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p_user_id);
  SELECT c.agreed INTO v_marketing_agreed
    FROM public.user_consents c
    JOIN public.signup_consent_items i ON i.id = c.item_id
   WHERE c.user_id = p_user_id
     AND i.key = (v_policy ->> 'marketingConsentItemKey')
   ORDER BY c.seq DESC
   LIMIT 1;
  v_self_enabled := COALESCE((v_policy -> 'selfAnonymizeEnabled') = 'true'::jsonb, false);

  -- 스스로 익명화·결제 회원 탈퇴 요청 가능 여부와 이유
  IF v_profile.is_admin IS TRUE THEN
    v_self_reasons := v_self_reasons || 'ADMIN'::text;
    v_request_reasons := v_request_reasons || 'ADMIN'::text;
  END IF;
  IF v_profile.withdrawn_at IS NOT NULL THEN
    v_self_reasons := v_self_reasons || 'WITHDRAWN'::text;
    v_request_reasons := v_request_reasons || 'WITHDRAWN'::text;
  END IF;
  IF NOT v_self_enabled THEN
    v_self_reasons := v_self_reasons || 'DISABLED'::text;
    v_request_reasons := v_request_reasons || 'DISABLED'::text;
  END IF;
  IF v_had_payment THEN
    v_self_reasons := v_self_reasons || 'PAYER'::text;
  ELSE
    v_request_reasons := v_request_reasons || 'NOT_PAYER'::text;
  END IF;
  IF v_in_total > 0 THEN
    v_self_reasons := v_self_reasons || 'IN_PROGRESS'::text;
    v_request_reasons := v_request_reasons || 'IN_PROGRESS'::text;
  END IF;
  IF jsonb_array_length(v_open_periods) > 0 THEN
    v_self_reasons := v_self_reasons || 'REFUND_PERIOD_OPEN'::text;
    v_request_reasons := v_request_reasons || 'REFUND_PERIOD_OPEN'::text;
  END IF;
  IF jsonb_array_length(v_unverified) > 0 THEN
    v_self_reasons := v_self_reasons || 'PROVIDER_UNVERIFIED'::text;
  END IF;
  IF jsonb_array_length(v_redaction) > 0 THEN
    v_self_reasons := v_self_reasons || 'REDACTION_REQUIRED'::text;
  END IF;
  IF v_recent THEN
    v_self_reasons := v_self_reasons || 'RECENT_PAYMENT_ACTIVITY'::text;
  END IF;
  IF v_open_request IS NOT NULL THEN
    v_request_reasons := v_request_reasons || 'REQUEST_PENDING'::text;
  END IF;
  -- 원 환산을 계산할 수 없는 유료 원천(주문 없는 옛 plan_purchase 등): 화면에서는 받지 않고 대표가 결제 내역으로 금액을 확인해 처리한다.
  IF v_cash_unknown THEN
    v_self_reasons := v_self_reasons || 'CASH_VALUE_UNKNOWN'::text;
    v_request_reasons := v_request_reasons || 'CASH_VALUE_UNKNOWN'::text;
  END IF;

  RETURN jsonb_build_object(
    'userId', p_user_id,
    'exists', true,
    'isAdmin', v_profile.is_admin IS TRUE,
    'withdrawnAt', v_profile.withdrawn_at,
    'provider', v_profile.provider,
    'hadPayment', v_had_payment,
    'hadPaymentReasons', to_jsonb(v_paid_reasons),
    'hasOrdersOrAttempts', v_has_orders,
    'hasRequestHistory', v_has_request,
    'openRequestId', v_open_request,
    'ticketCount', v_ticket_count,
    'pendingTicketCount', v_pending_tickets,
    'ticketRetentionAgreed', p_ticket_retention_agreed,
    'inProgress', jsonb_build_object(
      'orders', v_in_orders, 'attempts', v_in_attempts, 'cancelMarkers', v_in_markers, 'webhookEvents', v_in_webhooks,
      'pointRefunds', v_in_point_refunds, 'marketRefunds', v_in_market_refunds, 'pendingSources', v_in_sources,
      'alerts', v_in_alerts, 'generationJobs', v_in_jobs),
    'inProgressTotal', v_in_total,
    'refundPeriodOpen', v_open_periods,
    'providerUnverified', v_unverified,
    'redactionRequired', v_redaction,
    'refundTicketIds', to_jsonb(v_refund_tickets),
    'lastPaymentActivityAt', v_last_activity,
    'quietUntil', v_quiet_until,
    'lastPaymentEventAt', v_last_payment,
    'lastMarketEventAt', v_last_market,
    'lastTicketEventAt', v_last_ticket,
    'balance', jsonb_build_object(
      'spendable', (public.get_credit_balance_snapshot(p_user_id) ->> 'spendable_balance')::integer,
      'forfeitTotal', v_total, 'forfeitPaid', v_paid, 'forfeitFree', v_free, 'expired', v_expired,
      'paidCashValue', v_cash, 'paidCashValueUnknown', v_cash_unknown, 'breakdown', v_breakdown),
    'marketingAgreed', COALESCE(v_marketing_agreed, false),
    'selfAnonymizeEnabled', v_self_enabled,
    'fullDeleteAllowed', v_profile.is_admin IS NOT TRUE AND v_profile.withdrawn_at IS NULL AND NOT v_had_payment
                         AND NOT v_has_orders AND NOT v_has_request
                         AND (v_ticket_count = 0 OR p_ticket_retention_agreed IS FALSE),
    'selfAllowed', cardinality(v_self_reasons) = 0,
    'selfReasons', to_jsonb(v_self_reasons),
    'requestAllowed', cardinality(v_request_reasons) = 0,
    'requestReasons', to_jsonb(v_request_reasons)
  );
END;
$fn_member_withdrawal_facts$;

-- 2. 새 함수
DROP FUNCTION public.list_market_pass_admin(jsonb);
DROP FUNCTION public.get_my_market_pass_payments();
DROP FUNCTION public.report_market_pass_lines(timestamptz, timestamptz);
DROP FUNCTION public.market_pass_health_snapshot();

-- 3. 열린 회원권 점검 경보 정리(되돌린 뒤 해소할 코드가 없음)
DO $close_market_pass_health_alerts$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.payment_reconciliation_alerts
     SET resolved_at = now(), details = details || '{"resolved_by": "bundle32_rollback"}'::jsonb
   WHERE resolved_at IS NULL AND code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_HEALTH_CHECK_RETRYABLE', 'PASS_RECONCILE_FAILED');
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RAISE NOTICE 'closed market pass health alerts: %', v_count;
END;
$close_market_pass_health_alerts$;

-- 4. VERIFY
DO $verify_market_pass_payment_hooks_down$
BEGIN
  IF md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'
     OR md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7' THEN
    RAISE EXCEPTION 'VERIFY: redefined functions not restored';
  END IF;
  IF (SELECT string_agg(p.proname || ':' || p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text, ',' ORDER BY p.proname) FROM pg_proc p
       WHERE p.pronamespace = 'public'::regnamespace
         AND p.proname IN ('enforce_payment_reconciliation_health', 'payapp_sales_resume_blockers', 'member_withdrawal_facts'))
     IS DISTINCT FROM 'enforce_payment_reconciliation_health:v:true:{postgres=X/postgres,service_role=X/postgres},'
                      || 'member_withdrawal_facts:s:false:{postgres=X/postgres},payapp_sales_resume_blockers:s:true:{postgres=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: redefined function properties';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
              AND p.proname IN ('market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin')) THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M3 functions still exist';
  END IF;
  -- 되돌린 뒤 열린 회원권 경보가 하나도 없어야 한다(해소할 코드가 없어 /admin/refunds 에 영구히 남으므로)
  IF EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code LIKE 'PASS\_%') THEN
    RAISE EXCEPTION 'VERIFY: open PASS_%% alerts remain after rollback';
  END IF;
END;
$verify_market_pass_payment_hooks_down$;
$rh_src_src_d3$);
  PERFORM pg_temp.ctx_set('src_d2', $rh_src_src_d2$-- 32번 묶음 M2 되돌리기: 회원권 새 표 6개·함수·트리거·설정 2키를 없애고, 권한 교체 함수·회원 알림 문구 검사를 바탕 정의로
--   (supabase/migrations/20270102101000_market_pass_core.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): ① 판매 끔·헤더 링크 삭제 → ①' 알림 종류 값 제거 스크립트(20270101_bundle32_notifications_off.sql)
--   → ② 코드를 32번 전으로 되돌려 배포·확인 → ③ M5 down → M4 down → M3 down(재정의 함수 3개를 바탕으로 + 열린 회원권 경보 정리)
--   → M2 down(이 파일) → M1 down.
-- 하나라도 어긋나면 멈춘다(계획 13-3):
--   회원권 주문 0건(PASS_DOWN_BLOCKED_HAS_ORDERS) · 기간 0건 · pass_file 기록 0건 · 고지 동의 0건(PASS_DOWN_BLOCKED_HAS_ACKS — 결제 증빙이라 조용히
--   지우지 않는다. 있으면 대표가 내보내기 뒤 삭제를 승인한 별도 스크립트로 처리) · 알림 문구 값에 회원권 종류 없음(PASS_DOWN_BLOCKED_NOTIFICATION_KINDS
--   — ①' 를 먼저) · M3 재정의 함수 3개가 바탕 지문으로 돌아옴(PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED) · market_pass_ 를 본문에 담은 함수가 이 묶음
--   함수 밖에 없음(PASS_DOWN_BLOCKED_FOREIGN_REFERENCE — plpgsql 은 표 참조를 의존성으로 추적하지 않아 DROP TABLE 이 그대로 성공하므로).
-- 지우지 않는 것(28·30번 down 관례): admin_permission_grants 의 passes.* 권한 행, admin_events 의 회원권 알림 행(추가 전용 표),
--   admin_audit_log 의 회원권 작업 기록, payment_reconciliation_alerts 의 회원권 경보(주문 0건이면 M3 down 이 정리한 점검 경보뿐), 이력 표의 행.
--   passes.* 행이 남으면 옛 replace_admin_permission_grants 로 그 직원 권한을 저장할 때 거절될 수 있다 — 끝난 뒤 '관리자 권한 화면에서 passes.* 를
--   가진 직원 한 명을 저장해 보기 — 막히면 그 행을 지울지 대표 확인'(계획 13-3 8판).
-- 바꾸기 전에 지금 정의가 M2 가 만든 지문인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음). 기존 표를 강하게 잠그지 않는다(설정 키 DELETE — ROW EXCLUSIVE).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인
DO $precheck_market_pass_core_down$
DECLARE
  -- M2 가 만든 함수(재정의 2개 포함)의 지문
  v_fn text[][] := ARRAY[
    ARRAY['public.admin_event_on_market_pass_refund_requested()', '926c00654493f591ec5482b62fd624af'],
    ARRAY['public.admin_event_on_market_pass_refund_withdrawn()', '67ea1f2127d85fd6170e88eeecde24ac'],
    ARRAY['public.admin_refund_market_pass(uuid,uuid,text,jsonb)', 'a2cc15fe68952af8c648e040e95bf089'],
    ARRAY['public.admin_revoke_market_pass(uuid,uuid,text,jsonb)', '48aab9b2d9f97b2f7bb18328f659d1bb'],
    ARRAY['public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '6ae1d1c81b8e51410cc3db70057d0723'],
    ARRAY['public.begin_market_pass_payapp_request(uuid)', '51b0bcb793f3a901cdd59342e4596fd9'],
    ARRAY['public.build_market_pass_checkout_notice(uuid)', 'f5dfe9bc73ec7373a52ec1cb996d9722'],
    ARRAY['public.claim_market_pass_reconciliation_batch(integer)', '7b4a4fb71badd375ded5468fdd61ca11'],
    ARRAY['public.claim_market_pass_reminders(integer)', '4563042fe7f54fcc713381fd3bff2780'],
    ARRAY['public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text)', 'cb48e7220738dffd459f7b2728161609'],
    ARRAY['public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text)', '449ab9ffd95d1ddb17fc138e4a11fabe'],
    ARRAY['public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb)', '908dec6ea44d144f63e9049097167cb4'],
    ARRAY['public.fail_market_pass_payapp_request(uuid,text)', 'f6900863e7ed6937df6d9fa06512b5f7'],
    ARRAY['public.fail_market_pass_refund(uuid,text,boolean)', 'da49cca61ce818fdcc058e97617fd92d'],
    ARRAY['public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text)', 'fbf2c5192776102e64b0712162563330'],
    ARRAY['public.get_market_pass_catalog()', '893c4448cd161c7618ae144a682f428c'],
    ARRAY['public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid)', 'eae77a182b5fc9f74a1bc23754206882'],
    ARRAY['public.get_market_pass_status(uuid)', '14dc32c3b4ceefc53c5a8d6e8e4cea98'],
    ARRAY['public.guard_market_pass_append_only()', '279b39b4d606f299d43989e49a551b28'],
    ARRAY['public.guard_market_pass_grant_mutation()', 'fec659868210ec74a78220a00e35d8f9'],
    ARRAY['public.guard_market_pass_order_mutation()', 'c4b1a02460f4bc1d177f4f14a6bc3a8b'],
    ARRAY['public.guard_market_pass_product_mutation()', '6e5049cb2bbc4e4bf1a17ff73e95c989'],
    ARRAY['public.guard_market_pass_refund_request_mutation()', '7a86ef25182837387aec8633ea043bcb'],
    ARRAY['public.mark_market_pass_order_terminal(uuid,text,text,text)', 'a42814a285bba9de42d3f2cd806d531b'],
    ARRAY['public.mark_market_pass_reminder(uuid,text,boolean,text)', 'b9c6011ddfeede917914477ac183c354'],
    ARRAY['public.market_pass_actor_allowed(uuid,text)', '42dadbe6931e0da4af9545efd82643a4'],
    ARRAY['public.market_pass_content_valid(jsonb)', 'f704fa5bd9b3650e51fb88fe788a0590'],
    ARRAY['public.market_pass_fulfill_order_internal(uuid)', 'f71a47c35e72e3eebc1a4e9d0802359e'],
    ARRAY['public.market_pass_policy_valid(jsonb)', '50f980e7673abe547a4979eb57c3202a'],
    ARRAY['public.market_pass_policy_value()', '2365a578ae56bcc878ad39e0e360f473'],
    ARRAY['public.market_pass_rechain(uuid,text)', '6eecb21ccdbc3de5bb209f5ebc607191'],
    ARRAY['public.market_pass_record_alert(text,text,text,jsonb)', 'f8e8f8a32b67ebc6131eed2ad58e34b9'],
    ARRAY['public.market_pass_refund_deadline(uuid)', '42c2838b8d23edea4e9cec5ecb32a63d'],
    ARRAY['public.market_pass_resolve_order_alerts(uuid,text[],text[])', 'f5f8e72fe0521f54385b1be55e9d3aae'],
    ARRAY['public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer)', 'ce805124a7c2de5e0956e94a50d52661'],
    ARRAY['public.process_market_pass_cancellation(uuid)', '0b1c99eea5768874601fa1f6245cbc2c'],
    ARRAY['public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text)', 'e33b8b1021d7c0bc6826e7e0854a572d'],
    ARRAY['public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone)', '142ea92cfddf2474814cb165981618fb'],
    ARRAY['public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb)', '7fe0a35b746f6775cbb7bfaae97bd2c0'],
    ARRAY['public.release_market_pass_hold(uuid,uuid,text,jsonb)', '509caa181ff143829c93ae391c962f5d'],
    ARRAY['public.request_market_pass_refund(uuid,uuid,uuid)', 'd6a81ce41640f916742e2dd6ffd17b7e'],
    ARRAY['public.requeue_stuck_market_pass_refund(uuid)', '14e8065dbadd7f56b839586e9543a97c'],
    ARRAY['public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'bfb4af3fdd192578d92d47298601a13a'],
    ARRAY['public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb)', '47fddc59a3c08472a78d554ade629108'],
    ARRAY['public.retry_market_pass_fulfillment(uuid)', '715ff304d8d0cd818c58ff591e441afd'],
    ARRAY['public.retry_market_pass_refund(uuid,uuid)', 'd15170b77dcbd107178a775a7c621d14'],
    ARRAY['public.save_market_pass_content(uuid,integer,jsonb,jsonb)', '66c126f69fa98e15bd81bd3c585c1c8f'],
    ARRAY['public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean)', '1114fd792768582efe37506da3b5a177'],
    ARRAY['public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb)', 'e5844bf7da97618793e28388a3b611f2'],
    ARRAY['public.store_market_pass_payapp_request(uuid,text,text)', '2ed30b4788c8138cf462882a993cc610'],
    ARRAY['public.withdraw_market_pass_refund_request(uuid,uuid)', '79efa01227e27bb94d2e541530f5bdbd'],
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '80690faa489e0986ba6e53754b74d3f6']
  ];
  v_names text[];
  v_foreign text;
  i integer;
BEGIN
  IF to_regclass('public.market_pass_orders') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20270102101000) not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s, jsonb_object_keys(COALESCE(s.value -> 'kinds', '{}'::jsonb)) k
              WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS';
  END IF;
  -- M3 down 이 끝났다: 재정의 함수 3개가 바탕 지문, M3 새 함수 없음
  IF to_regprocedure('public.enforce_payment_reconciliation_health()') IS NULL
     OR md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'
     OR to_regprocedure('public.payapp_sales_resume_blockers()') IS NULL
     OR md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR to_regprocedure('public.member_withdrawal_facts(uuid,boolean)') IS NULL
     OR md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7'
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                 AND p.proname IN ('market_pass_health_snapshot', 'report_market_pass_lines', 'get_my_market_pass_payments', 'list_market_pass_admin')) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED';
  END IF;
  -- M4 down 이 끝났다: 새 표 → profiles FK·기록 표 → 기간 FK 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
                AND c.conrelid IN ('public.market_pass_orders'::regclass, 'public.market_pass_grants'::regclass, 'public.market_pass_refund_requests'::regclass,
                                   'public.market_pass_checkout_acks'::regclass, 'public.market_pass_reminders'::regclass))
     OR EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_pass_grant_id_fkey') THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20270102103000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 32 M2 definition', v_fn[i][1];
    END IF;
  END LOOP;
  -- 이 묶음 함수 밖에서 회원권 표·함수를 부르는 함수가 없어야 한다
  SELECT array_agg(split_part(substr(v_fn[s.n][1], 8), '(', 1)) INTO v_names FROM generate_subscripts(v_fn, 1) AS s(n);
  SELECT string_agg(p.proname, ', ') INTO v_foreign
    FROM pg_proc p
   WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%market\_pass\_%' AND NOT p.proname = ANY (v_names);
  IF v_foreign IS NOT NULL THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE (%)', v_foreign;
  END IF;
END;
$precheck_market_pass_core_down$;

-- 0-1. 새 표를 잠근 뒤 다시 확인(사전 확인과 DROP 사이에 행이 생기지 않았는지 — 새 표만 잠근다, 기존 표 잠금 없음)
LOCK TABLE public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,
  public.market_pass_refund_requests, public.market_pass_reminders IN ACCESS EXCLUSIVE MODE;
DO $recheck_market_pass_core_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_grants) OR EXISTS (SELECT 1 FROM public.market_pass_refund_requests)
     OR EXISTS (SELECT 1 FROM public.market_pass_reminders) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_GRANTS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
END;
$recheck_market_pass_core_down$;

-- 1. 권한 교체 함수: 바탕(30번 정의 1d0618b7…) 그대로
CREATE OR REPLACE FUNCTION public.replace_admin_permission_grants(p_actor_id uuid, p_user_id uuid, p_grants jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_replace_admin_permission_grants$
DECLARE
  v_is_admin boolean;
  v_role text;
  v_email text;
  v_before jsonb;
  v_after jsonb;
BEGIN
  IF p_actor_id IS NULL OR p_user_id IS NULL OR p_grants IS NULL OR jsonb_typeof(p_grants) <> 'array' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF p_actor_id = p_user_id THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_SELF_NOT_ALLOWED';
  END IF;
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE jsonb_typeof(g) <> 'object'
        OR jsonb_typeof(g -> 'permission') IS DISTINCT FROM 'string'
        OR btrim(g ->> 'permission') = ''
        OR (g ? 'limits' AND jsonb_typeof(g -> 'limits') <> 'object')
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  IF (SELECT count(DISTINCT btrim(g ->> 'permission')) <> count(*) FROM jsonb_array_elements(p_grants) AS g) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 한도 값은 1 이상 2147483647 이하의 정수만(앱 ADMIN_PERMISSION_LIMIT_MAX와 같은 값). 지급 함수가 integer로 비교한다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g,
           jsonb_each(COALESCE(g -> 'limits', '{}'::jsonb)) AS l(limit_key, limit_value)
     WHERE jsonb_typeof(l.limit_value) <> 'number'
        OR (l.limit_value #>> '{}')::numeric <> trunc((l.limit_value #>> '{}')::numeric)
        OR (l.limit_value #>> '{}')::numeric < 1
        OR (l.limit_value #>> '{}')::numeric > 2147483647
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_INVALID_ARGUMENT';
  END IF;
  -- 코드 목록(src/lib/admin-permissions.ts ADMIN_PERMISSIONS)과 같은 이름만 받는다.
  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_grants) AS g
     WHERE NOT (btrim(g ->> 'permission') = ANY (ARRAY[
       'support.manage', 'content.manage', 'orders.view', 'members.view', 'credits.view',
       'credits.grant', 'credits.revoke', 'refunds.market', 'refunds.payment',
       'products.edit', 'products.delete', 'storefront.edit', 'reviews.manage',
       'pricing.manage', 'site.manage', 'reports.view', 'credits.limits.manage',
       'members.memo', 'members.suspend', 'purchase.periods.manage',
       'coupons.view', 'coupons.distribute', 'coupons.manage', 'coupons.limits.manage'
     ]::text[]))
  ) THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_UNKNOWN';
  END IF;

  -- 행위자 확인은 행을 잠그며 한다(FOR SHARE): 확인한 직후 그 대표가 삭제·강등되는 틈을 막는다.
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_ACTOR_NOT_OWNER';
  END IF;

  -- 잠금: 권한 행 → 프로필 행. 같은 계정의 동시 저장·해제는 프로필 행에서 차례를 기다린다.
  PERFORM 1 FROM public.admin_permission_grants g WHERE g.user_id = p_user_id FOR UPDATE;
  SELECT p.is_admin, p.admin_role, p.email
    INTO v_is_admin, v_role, v_email
    FROM public.profiles p
   WHERE p.id = p_user_id
     FOR UPDATE;
  IF NOT FOUND OR v_is_admin IS NOT TRUE OR v_role IS DISTINCT FROM 'staff' THEN
    RAISE EXCEPTION 'ADMIN_PERMISSION_TARGET_NOT_STAFF';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_before
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  DELETE FROM public.admin_permission_grants g WHERE g.user_id = p_user_id;

  INSERT INTO public.admin_permission_grants (user_id, permission, limits, granted_by)
  SELECT p_user_id, btrim(g ->> 'permission'), COALESCE(g -> 'limits', '{}'::jsonb), p_actor_id
    FROM jsonb_array_elements(p_grants) AS g;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('permission', g.permission, 'limits', g.limits) ORDER BY g.permission), '[]'::jsonb)
    INTO v_after
    FROM public.admin_permission_grants g
   WHERE g.user_id = p_user_id;

  PERFORM public.record_admin_audit(
    p_actor_id,
    'admin_permissions_replace',
    'admin_account',
    p_user_id::text,
    NULL,
    NULL,
    NULL,
    jsonb_build_object('target_email', v_email, 'before', v_before, 'after', v_after),
    NULL
  );

  RETURN jsonb_build_object('before', v_before, 'after', v_after);
END;
$fn_replace_admin_permission_grants$;

-- 2. 회원 알림 문구 검사: 바탕(c310527f…) 그대로
CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서). [28번] 끝의 두 종류를 더했다.
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected', 'marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  -- [28번] 값에 없어도 되는 종류(MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 와 같은 목록). 없으면 보내지 않는다. 있으면 다른 종류와 같은 검사를 받는다.
  v_optional text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  -- 끌 수 없고 내용에 {사유}가 꼭 있어야 하는 종류(Q2)
  v_locked text[] := ARRAY['creditRevoked', 'marketRefundRejected', 'chargeRefundRejected'];
  -- 내용 없이 제목만 두는 종류(내용은 marketRefundMessage 문장 4개로 만든다)
  v_title_only text[] := ARRAY['marketRefundApproved', 'marketRefundException'];
  v_categories text[] := ARRAY['compensation', 'event', 'refund', 'other'];
  v_market text[] := ARRAY['base', 'reissued', 'missing', 'unknown'];
  v_broadcast text[] := ARRAY['memberLabel', 'allMembersDailyLimit', 'selfTestDailyLimit', 'notAdvertisingStatement',
    'notAdvertisingStatementVersion', 'redactedText'];
  v_kind text;
  v_item jsonb;
  v_text text;
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k) <> ARRAY['broadcast', 'kinds', 'marketRefundMessage', 'revision'] THEN
    RETURN 'keys';
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' OR (p_value ->> 'revision') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'revision';
  END IF;
  -- [28번] 모르는 키가 없고, 값에 없어도 되는 종류 말고는 모두 있어야 한다
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_value -> 'kinds') k WHERE NOT k = ANY (v_kinds))
     OR EXISTS (SELECT 1 FROM unnest(v_kinds) k WHERE NOT k = ANY (v_optional) AND NOT (p_value -> 'kinds') ? k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
    CONTINUE WHEN v_kind = ANY (v_optional) AND NOT (p_value -> 'kinds') ? v_kind;
    v_item := p_value -> 'kinds' -> v_kind;
    IF jsonb_typeof(v_item) <> 'object'
       OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k)
          <> (CASE WHEN v_kind = ANY (v_title_only) THEN ARRAY['enabled', 'title']
                   WHEN v_kind = 'creditGranted' THEN ARRAY['categoryLabels', 'enabled', 'message', 'title']
                   ELSE ARRAY['enabled', 'message', 'title'] END) THEN
      RETURN 'kinds.' || v_kind;
    END IF;
    IF jsonb_typeof(v_item -> 'enabled') <> 'boolean' OR (v_kind = ANY (v_locked) AND (v_item -> 'enabled') <> 'true'::jsonb) THEN
      RETURN 'kinds.' || v_kind || '.enabled';
    END IF;
    v_text := CASE WHEN jsonb_typeof(v_item -> 'title') = 'string' THEN v_item ->> 'title' END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 100 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.' || v_kind || '.title';
    END IF;
    IF NOT v_kind = ANY (v_title_only) THEN
      v_text := CASE WHEN jsonb_typeof(v_item -> 'message') = 'string' THEN v_item ->> 'message' END;
      IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 OR (v_kind = ANY (v_locked) AND strpos(v_text, '{사유}') = 0) THEN
        RETURN 'kinds.' || v_kind || '.message';
      END IF;
    END IF;
  END LOOP;
  v_item := p_value #> '{kinds,creditGranted,categoryLabels}';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_categories) k ORDER BY k) THEN
    RETURN 'kinds.creditGranted.categoryLabels';
  END IF;
  FOREACH v_key IN ARRAY v_categories LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 20 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.creditGranted.categoryLabels.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'marketRefundMessage';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_market) k ORDER BY k) THEN
    RETURN 'marketRefundMessage';
  END IF;
  FOREACH v_key IN ARRAY v_market LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 300 OR v_text ~ '[\r\n]' THEN
      RETURN 'marketRefundMessage.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'broadcast';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_broadcast) k ORDER BY k) THEN
    RETURN 'broadcast';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'memberLabel') = 'string' THEN v_item ->> 'memberLabel' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 10 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.memberLabel';
  END IF;
  IF jsonb_typeof(v_item -> 'allMembersDailyLimit') <> 'number' OR (v_item ->> 'allMembersDailyLimit') !~ '^[1-5]$' THEN
    RETURN 'broadcast.allMembersDailyLimit';
  END IF;
  IF jsonb_typeof(v_item -> 'selfTestDailyLimit') <> 'number' OR (v_item ->> 'selfTestDailyLimit') !~ '^([1-9]|[1-4][0-9]|50)$' THEN
    RETURN 'broadcast.selfTestDailyLimit';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'notAdvertisingStatement') = 'string' THEN v_item ->> 'notAdvertisingStatement' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 THEN
    RETURN 'broadcast.notAdvertisingStatement';
  END IF;
  IF jsonb_typeof(v_item -> 'notAdvertisingStatementVersion') <> 'number' OR (v_item ->> 'notAdvertisingStatementVersion') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'broadcast.notAdvertisingStatementVersion';
  END IF;
  -- 가림 문구는 기록 표 제목 칸(60자·한 줄)에 들어간다
  v_text := CASE WHEN jsonb_typeof(v_item -> 'redactedText') = 'string' THEN v_item ->> 'redactedText' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 60 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.redactedText';
  END IF;
  RETURN NULL;
END;
$fn_member_notification_texts_problem$;

-- 3. 새 표(트리거 포함 — 서로 가리키는 FK 가 있어 한 문장으로)와 설정 2키
DROP TABLE public.market_pass_reminders, public.market_pass_refund_requests, public.market_pass_grants, public.market_pass_orders,
  public.market_pass_checkout_acks, public.market_pass_products;
DELETE FROM public.system_settings WHERE key IN ('market_pass_policy', 'market_pass_content');

-- 4. 새 함수
DROP FUNCTION
  public.admin_event_on_market_pass_refund_requested(),
  public.admin_event_on_market_pass_refund_withdrawn(),
  public.admin_refund_market_pass(uuid,uuid,text,jsonb),
  public.admin_revoke_market_pass(uuid,uuid,text,jsonb),
  public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone),
  public.begin_market_pass_payapp_request(uuid),
  public.build_market_pass_checkout_notice(uuid),
  public.claim_market_pass_reconciliation_batch(integer),
  public.claim_market_pass_reminders(integer),
  public.close_withdrawn_member_market_pass_order(uuid,uuid,text,text,text),
  public.complete_manual_market_pass_refund(uuid,uuid,text,integer,text,text),
  public.confirm_market_pass_cancel_request(uuid,uuid,text,jsonb),
  public.fail_market_pass_payapp_request(uuid,text),
  public.fail_market_pass_refund(uuid,text,boolean),
  public.finalize_market_pass_refund(uuid,text,timestamp with time zone,text),
  public.get_market_pass_catalog(),
  public.get_market_pass_refund_eligibility(uuid,timestamp with time zone,uuid),
  public.get_market_pass_status(uuid),
  public.guard_market_pass_append_only(),
  public.guard_market_pass_grant_mutation(),
  public.guard_market_pass_order_mutation(),
  public.guard_market_pass_product_mutation(),
  public.guard_market_pass_refund_request_mutation(),
  public.mark_market_pass_order_terminal(uuid,text,text,text),
  public.mark_market_pass_reminder(uuid,text,boolean,text),
  public.market_pass_actor_allowed(uuid,text),
  public.market_pass_content_valid(jsonb),
  public.market_pass_fulfill_order_internal(uuid),
  public.market_pass_policy_valid(jsonb),
  public.market_pass_policy_value(),
  public.market_pass_rechain(uuid,text),
  public.market_pass_record_alert(text,text,text,jsonb),
  public.market_pass_refund_deadline(uuid),
  public.market_pass_resolve_order_alerts(uuid,text[],text[]),
  public.prepare_market_pass_order(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer),
  public.process_market_pass_cancellation(uuid),
  public.record_market_pass_checkout_ack(uuid,uuid,uuid,text,text),
  public.record_market_pass_refund_provider_cancel(uuid,text,timestamp with time zone),
  public.reject_market_pass_refund_request(uuid,uuid,text,text,boolean,boolean,jsonb),
  public.release_market_pass_hold(uuid,uuid,text,jsonb),
  public.request_market_pass_refund(uuid,uuid,uuid),
  public.requeue_stuck_market_pass_refund(uuid),
  public.reserve_market_pass_download(uuid,uuid,uuid,text,text),
  public.resolve_market_pass_order_review(uuid,uuid,text,text,text,timestamp with time zone,text,text,jsonb),
  public.retry_market_pass_fulfillment(uuid),
  public.retry_market_pass_refund(uuid,uuid),
  public.save_market_pass_content(uuid,integer,jsonb,jsonb),
  public.save_market_pass_policy(uuid,integer,jsonb,text,jsonb,boolean),
  public.save_market_pass_product(uuid,uuid,integer,jsonb,text,jsonb),
  public.store_market_pass_payapp_request(uuid,text,text),
  public.withdraw_market_pass_refund_request(uuid,uuid);

-- 5. VERIFY
DO $verify_market_pass_core_down$
BEGIN
  IF md5(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM '1d0618b71a092534084c2498e94fe718'
     OR md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure)) IS DISTINCT FROM 'c310527f7d137dbb2117ac49f897d547' THEN
    RAISE EXCEPTION 'VERIFY: redefined functions not restored';
  END IF;
  IF (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
       WHERE p.oid = 'public.member_notification_texts_problem(jsonb)'::regprocedure) IS DISTINCT FROM 'i:false:{postgres=X/postgres}'
     OR (SELECT p.provolatile::text || ':' || p.prosecdef::text || ':' || p.proacl::text FROM pg_proc p
          WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure) IS DISTINCT FROM 'v:true:{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: redefined function properties';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relname LIKE 'market\_pass\_%')
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE '%market\_pass%')
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'VERIFY: market pass objects still exist';
  END IF;
END;
$verify_market_pass_core_down$;
$rh_src_src_d2$);
  PERFORM pg_temp.ctx_set('src_d1', $rh_src_src_d1$-- 32번 묶음 M1 되돌리기: market_items.pass_excluded·market_download_events.pass_grant_id 열을 없애고 CHECK 2개를 바탕 정의로, 설정 쓰기 막기 정책 2개를 없앤다
--   (supabase/migrations/20270102100000_market_pass_existing_ddl_1.sql 의 반대, 계획 docs/plan-bundle32-annual-pass.md 8판 13-3).
-- 되돌리기 순서(계획 13-3): … → M4 down → M3 down → M2 down → M1 down(이 파일, 맨 끝).
-- pass_file 기록이 하나라도 있으면 멈춘다(CHECK 를 되돌릴 수 없다 — PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS).
-- '회원권 제외'로 표시한 상품이 있으면 그 표시는 열과 함께 사라진다(NOTICE 로 수를 보인다 — 다시 적용하면 모두 포함으로 시작).
-- 잠금: M1 과 같은 순서(market_download_events → market_items → system_settings, ACCESS EXCLUSIVE) — 새벽에만, 10초 상한.
--   system_settings 를 먼저 읽고 뒤에 market_download_events 를 건드리는 탈퇴 anonymize_member·관리자 예외 환불 admin_exception_market_refund 와는
--   교착 희생이 생길 수 있다(이 파일 또는 그 거래 한 건 — 돈 문제 없음, 다시 하면 된다). 실행 전 탈퇴·관리자 예외 환불이 진행 중이 아닐 것.
-- 바꾸기 전에 지금 열·제약·정책이 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮지 않음).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';

-- 0. 사전 확인(잠금 없이)
DO $precheck_market_pass_existing_ddl_1_down$
DECLARE
  v_key text;
  v_excluded integer;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text, ''pass_file''::text])))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL) AND (pass_grant_id IS NULL)) OR ((event_target_type = ''pass_file''::text) AND (asset_kind = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (pass_grant_id IS NOT NULL) AND (order_id IS NULL) AND (entitlement_id IS NULL) AND (purchase_id IS NULL) AND (file_id IS NULL))))' THEN
    RAISE EXCEPTION 'PRECHECK: market_download_events checks are not the bundle 32 M1 definition';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE (c.table_schema, c.table_name, c.column_name, c.data_type) IN
             (('public', 'market_items', 'pass_excluded', 'boolean'), ('public', 'market_download_events', 'pass_grant_id', 'uuid'))) <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: pass columns are not the bundle 32 M1 definition';
  END IF;
-- [rh32 light 사본: 정책 사전 확인 뺌]
  -- M2 down 이 먼저 돌았다: 회원권 표·설정 키 없음
  IF to_regclass('public.market_pass_grants') IS NOT NULL OR to_regclass('public.market_pass_products') IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content')) THEN
    RAISE EXCEPTION 'PRECHECK: run M2 down (20270102101000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
  SELECT count(*)::integer INTO v_excluded FROM public.market_items i WHERE i.pass_excluded;
  RAISE NOTICE 'market_items.pass_excluded = true rows dropped with the column: %', v_excluded;
END;
$precheck_market_pass_existing_ddl_1_down$;

-- 1. 잠금(M1 과 같은 순서)
LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;
-- [rh32 light 사본: system_settings 잠금 뺌]

-- 2. 잠근 뒤 다시 확인: pass_file 기록 0건
DO $recheck_market_pass_existing_ddl_1_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL) THEN
    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';
  END IF;
END;
$recheck_market_pass_existing_ddl_1_down$;

-- 3. DDL(CHECK 를 바탕으로 되돌린 뒤 열을 지운다 — 새 CHECK 가 pass_grant_id 를 참조하므로)
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_target_check,
  ADD CONSTRAINT market_download_events_target_check CHECK (
    (event_target_type = 'legacy_asset' AND file_id IS NOT NULL AND subproduct_file_id IS NULL)
 OR (event_target_type = 'subproduct_file' AND subproduct_file_id IS NOT NULL AND order_id IS NOT NULL AND entitlement_id IS NOT NULL));
ALTER TABLE public.market_download_events
  DROP CONSTRAINT market_download_events_event_target_type_check,
  ADD CONSTRAINT market_download_events_event_target_type_check
    CHECK (event_target_type = ANY (ARRAY['legacy_asset', 'subproduct_file']));
ALTER TABLE public.market_download_events DROP COLUMN pass_grant_id;
ALTER TABLE public.market_items DROP COLUMN pass_excluded;
-- [rh32 light 사본: 정책 DROP 뺌]

-- 4. 짧은 VERIFY(바탕 정의 그대로)
DO $verify_market_pass_existing_ddl_1_down$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_event_target_type_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((event_target_type = ANY (ARRAY[''legacy_asset''::text, ''subproduct_file''::text])))'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
          WHERE c.conrelid = 'public.market_download_events'::regclass AND c.conname = 'market_download_events_target_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((((event_target_type = ''legacy_asset''::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = ''subproduct_file''::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL))))' THEN
    RAISE EXCEPTION 'VERIFY: market_download_events checks';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns c
              WHERE c.table_schema = 'public'
                AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded')
                     OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id')))
     OR EXISTS (SELECT 1 FROM pg_policies p
                 WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                   AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) THEN
    RAISE EXCEPTION 'VERIFY: bundle 32 M1 objects still exist';
  END IF;
END;
$verify_market_pass_existing_ddl_1_down$;
$rh_src_src_d1$);
END
$rh_sources$;
CREATE FUNCTION pg_temp.run_src(p_key text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE pg_temp.ctx(p_key);
END $f$;

-- ===== 시험 자료·회원 문구(사본 뒤) =====
DO $rh_fixture$
DECLARE
  v_cat uuid;
  v_ft uuid;
  v_item uuid;
  v_sub uuid;
  v_file uuid;
  i integer;
BEGIN
  PERFORM pg_temp.guard();
  SELECT c.id INTO v_cat FROM public.market_subproduct_categories c WHERE c.workspace_subject = 'korean' ORDER BY c.id LIMIT 1;
  SELECT t.id INTO v_ft FROM public.market_file_types t WHERE t.workspace_subject = 'korean' ORDER BY t.id LIMIT 1;
  IF v_cat IS NULL OR v_ft IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [fixture] 국어 분류·파일 종류 없음';
  END IF;
  FOR i IN 1 .. 4 LOOP
    INSERT INTO public.market_items (title, status, workspace_subject, subject_code)
    VALUES ('rh32 리허설 자료 ' || i, 'published', 'korean', 'korean') RETURNING id INTO v_item;
    INSERT INTO public.market_item_subproducts (item_id, workspace_subject, category_id, title)
    VALUES (v_item, 'korean', v_cat, 'rh32 리허설') RETURNING id INTO v_sub;
    INSERT INTO public.market_subproduct_files (item_id, subproduct_id, workspace_subject, file_type_id, storage_bucket, storage_path, original_file_name)
    VALUES (v_item, v_sub, 'korean', v_ft, 'rh32', 'rh32/' || i || '/a', 'rh32.pdf') RETURNING id INTO v_file;
    PERFORM pg_temp.ctx_set('K' || i, v_item::text);
    PERFORM pg_temp.ctx_set('S' || i, v_sub::text);
    PERFORM pg_temp.ctx_set('F' || i, v_file::text);
    INSERT INTO public.market_subproduct_files (item_id, subproduct_id, workspace_subject, file_type_id, storage_bucket, storage_path, original_file_name)
    VALUES (v_item, v_sub, 'korean', v_ft, 'rh32', 'rh32/' || i || '/b', 'rh32b.pdf') RETURNING id INTO v_file;
    PERFORM pg_temp.ctx_set('F' || i || 'b', v_file::text);
  END LOOP;
  UPDATE public.system_settings
     SET value = value || '{"checkout": {"checkoutItems": ["{과목} 회원권 {가격}원 · {기간}일", "하루 {하루상한}개 · 환불 {환불기간}일"]}}'::jsonb
   WHERE key = 'market_pass_content';
  -- 결제수단: 정책 허용 목록 중 켜진 페이앱 수단
  PERFORM pg_temp.ctx_set('pm', (SELECT m FROM jsonb_array_elements_text(public.market_pass_policy_value() -> 'allowedPaymentMethods') m
                                  WHERE EXISTS (SELECT 1 FROM public.payment_methods pm WHERE pm.code = m AND pm.provider = 'payapp' AND pm.is_enabled)
                                  ORDER BY m LIMIT 1));
  IF pg_temp.ctx('pm') IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [fixture] 회원권 정책이 허용한 켜진 페이앱 결제수단 없음';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('fixture', '시험 자료 4개(파일 각 2개)·회원 문구·결제수단 준비');
END
$rh_fixture$;

DO $rh_j1$
#variable_conflict use_column
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_owner uuid := pg_temp.uid('T1'); v_staff uuid := pg_temp.uid('T2');
  v_m1 uuid := pg_temp.uid('T3'); v_m2 uuid := pg_temp.uid('T4'); v_m3 uuid := pg_temp.uid('T5');
  v_k1 uuid := pg_temp.uid('K1'); v_k2 uuid := pg_temp.uid('K2'); v_k3 uuid := pg_temp.uid('K3'); v_k4 uuid := pg_temp.uid('K4');
  v_f1 uuid := pg_temp.uid('F1'); v_f2 uuid := pg_temp.uid('F2'); v_f3 uuid := pg_temp.uid('F3'); v_f4 uuid := pg_temp.uid('F4');
  v_f1b uuid := pg_temp.uid('F1b'); v_f3b uuid := pg_temp.uid('F3b');
  v_prod uuid; v_en uuid;
  o uuid; o2 uuid; o3 uuid; o4 uuid; a uuid; b uuid;
  g uuid; g1 uuid; g2 uuid; g3 uuid; ga uuid; rid uuid; rid2 uuid; rid3 uuid; rid4 uuid; v_id uuid;
  r jsonb; r2 jsonb; f jsonb; n jsonb; ak jsonb; oj jsonb;
  v_x bigint; v_y bigint; v_t timestamptz; v_t2 timestamptz; v_s text; v_b boolean;
BEGIN
  PERFORM pg_temp.guard();
  BEGIN
    PERFORM pg_temp.ctx_set('case', 'J1');
    v_prod := pg_temp.prod('korean');
    v_en := pg_temp.prod('english');

    PERFORM pg_temp.open_sales(30);
    o := pg_temp.order_(v_m1, 'J1A', '7101', true);
    PERFORM public.reserve_market_pass_download(v_m1, v_k1, v_f1, '203.0.113.32', 'rh32');
    PERFORM pg_temp.run_src('src_d4');
    v_log := v_log || 'M4 down(주문 있어도 FK 만)'::text;
    v_log := v_log || pg_temp.err('주문 있음 → M3 down 멈춤', 'SELECT pg_temp.run_src(''src_d3'')', 'PASS_DOWN_BLOCKED_HAS_ORDERS');
    v_log := v_log || pg_temp.err('M3 down 건너뛰고 M2 down → PASS_DOWN_BLOCKED_HAS_ORDERS(주문 먼저)', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HAS_ORDERS');
    v_log := v_log || pg_temp.err('M2 down 전이면 M1 down 도 멈춤', 'SELECT pg_temp.run_src(''src_d1'')', 'PRECHECK: run M2 down (20270102101000) first');
    v_log := v_log || pg_temp.yes('멈춘 뒤 표·기간·기록 그대로', to_regclass('public.market_pass_orders') IS NOT NULL
      AND (SELECT count(*) FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' AND e.user_id = v_m1) = 1);
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'J1', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'J1', x FROM unnest(v_locks) x;
END
$rh_j1$;

DO $rh_j2$
#variable_conflict use_column
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_owner uuid := pg_temp.uid('T1'); v_staff uuid := pg_temp.uid('T2');
  v_m1 uuid := pg_temp.uid('T3'); v_m2 uuid := pg_temp.uid('T4'); v_m3 uuid := pg_temp.uid('T5');
  v_k1 uuid := pg_temp.uid('K1'); v_k2 uuid := pg_temp.uid('K2'); v_k3 uuid := pg_temp.uid('K3'); v_k4 uuid := pg_temp.uid('K4');
  v_f1 uuid := pg_temp.uid('F1'); v_f2 uuid := pg_temp.uid('F2'); v_f3 uuid := pg_temp.uid('F3'); v_f4 uuid := pg_temp.uid('F4');
  v_f1b uuid := pg_temp.uid('F1b'); v_f3b uuid := pg_temp.uid('F3b');
  v_prod uuid; v_en uuid;
  o uuid; o2 uuid; o3 uuid; o4 uuid; a uuid; b uuid;
  g uuid; g1 uuid; g2 uuid; g3 uuid; ga uuid; rid uuid; rid2 uuid; rid3 uuid; rid4 uuid; v_id uuid;
  r jsonb; r2 jsonb; f jsonb; n jsonb; ak jsonb; oj jsonb;
  v_x bigint; v_y bigint; v_t timestamptz; v_t2 timestamptz; v_s text; v_b boolean;
BEGIN
  PERFORM pg_temp.guard();
  BEGIN
    PERFORM pg_temp.ctx_set('case', 'J2');
    v_prod := pg_temp.prod('korean');
    v_en := pg_temp.prod('english');

    PERFORM pg_temp.run_src('src_d4');
    v_log := v_log || 'M4 down'::text;
    v_log := v_log || pg_temp.err('M3 down 을 건너뛰고 M2 down → PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED');
    -- 열린 PASS_HEALTH_CHECK_FAILED·PASS_RECONCILE_FAILED → M3 down 이 닫음 / 그 밖 PASS_ 열린 경보 → 멈춤
    PERFORM public.record_payment_alert('PASS_PAID_UNFULFILLED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'rh32-j2'));
    v_log := v_log || pg_temp.err('그 밖 PASS_ 열린 경보 → PASS_DOWN_BLOCKED_OPEN_ALERTS', 'SELECT pg_temp.run_src(''src_d3'')', 'PASS_DOWN_BLOCKED_OPEN_ALERTS');
    UPDATE public.payment_reconciliation_alerts SET resolved_at = now() WHERE code = 'PASS_PAID_UNFULFILLED' AND details ->> 'dedupe_key' = 'rh32-j2' AND resolved_at IS NULL;
    PERFORM public.record_payment_alert('PASS_HEALTH_CHECK_FAILED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'pass_health_check_failed'));
    PERFORM public.record_payment_alert('PASS_RECONCILE_FAILED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'pass_reconcile_failed'));
    PERFORM pg_temp.run_src('src_d3');
    v_log := v_log || 'M3 down(점검 경보 2개가 열린 채)'::text;
    v_log := v_log || pg_temp.ok('M3 down 이 두 경보를 닫음', pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts a
      WHERE a.resolved_at IS NULL AND a.code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_RECONCILE_FAILED'))), 'n', '0');
    -- 이 묶음 밖 이름의 함수가 market_pass_ 를 참조 → M2 down 멈춤
    EXECUTE 'CREATE FUNCTION public.rh32_foreign_ref() RETURNS bigint LANGUAGE sql AS $x$ SELECT count(*) FROM public.market_pass_orders $x$';
    v_log := v_log || pg_temp.err('밖 참조 함수 → PASS_DOWN_BLOCKED_FOREIGN_REFERENCE', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE');
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'J2', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'J2', x FROM unnest(v_locks) x;
END
$rh_j2$;

DO $rh_j3$
#variable_conflict use_column
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_owner uuid := pg_temp.uid('T1'); v_staff uuid := pg_temp.uid('T2');
  v_m1 uuid := pg_temp.uid('T3'); v_m2 uuid := pg_temp.uid('T4'); v_m3 uuid := pg_temp.uid('T5');
  v_k1 uuid := pg_temp.uid('K1'); v_k2 uuid := pg_temp.uid('K2'); v_k3 uuid := pg_temp.uid('K3'); v_k4 uuid := pg_temp.uid('K4');
  v_f1 uuid := pg_temp.uid('F1'); v_f2 uuid := pg_temp.uid('F2'); v_f3 uuid := pg_temp.uid('F3'); v_f4 uuid := pg_temp.uid('F4');
  v_f1b uuid := pg_temp.uid('F1b'); v_f3b uuid := pg_temp.uid('F3b');
  v_prod uuid; v_en uuid;
  o uuid; o2 uuid; o3 uuid; o4 uuid; a uuid; b uuid;
  g uuid; g1 uuid; g2 uuid; g3 uuid; ga uuid; rid uuid; rid2 uuid; rid3 uuid; rid4 uuid; v_id uuid;
  r jsonb; r2 jsonb; f jsonb; n jsonb; ak jsonb; oj jsonb;
  v_x bigint; v_y bigint; v_t timestamptz; v_t2 timestamptz; v_s text; v_b boolean;
BEGIN
  PERFORM pg_temp.guard();
  BEGIN
    PERFORM pg_temp.ctx_set('case', 'J3');
    v_prod := pg_temp.prod('korean');
    v_en := pg_temp.prod('english');

    -- 동의 기록만(주문 0) → PASS_DOWN_BLOCKED_HAS_ACKS / 알림 종류 값 → PASS_DOWN_BLOCKED_NOTIFICATION_KINDS → 빼면 M2·M1 down 통과
    PERFORM pg_temp.open_sales(30);
    n := public.build_market_pass_checkout_notice(v_prod);
    PERFORM public.record_market_pass_checkout_ack(v_m1, v_prod, gen_random_uuid(), n ->> 'sha256', repeat('a', 64));
    PERFORM pg_temp.run_src('src_d4');
    v_log := v_log || 'M4 down'::text;
    PERFORM pg_temp.run_src('src_d3');
    v_log := v_log || 'M3 down(주문 0)'::text;
    v_log := v_log || pg_temp.err('동의 기록만 → PASS_DOWN_BLOCKED_HAS_ACKS', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HAS_ACKS');
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'J3', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'J3', x FROM unnest(v_locks) x;
END
$rh_j3$;

DO $rh_j4$
#variable_conflict use_column
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_owner uuid := pg_temp.uid('T1'); v_staff uuid := pg_temp.uid('T2');
  v_m1 uuid := pg_temp.uid('T3'); v_m2 uuid := pg_temp.uid('T4'); v_m3 uuid := pg_temp.uid('T5');
  v_k1 uuid := pg_temp.uid('K1'); v_k2 uuid := pg_temp.uid('K2'); v_k3 uuid := pg_temp.uid('K3'); v_k4 uuid := pg_temp.uid('K4');
  v_f1 uuid := pg_temp.uid('F1'); v_f2 uuid := pg_temp.uid('F2'); v_f3 uuid := pg_temp.uid('F3'); v_f4 uuid := pg_temp.uid('F4');
  v_f1b uuid := pg_temp.uid('F1b'); v_f3b uuid := pg_temp.uid('F3b');
  v_prod uuid; v_en uuid;
  o uuid; o2 uuid; o3 uuid; o4 uuid; a uuid; b uuid;
  g uuid; g1 uuid; g2 uuid; g3 uuid; ga uuid; rid uuid; rid2 uuid; rid3 uuid; rid4 uuid; v_id uuid;
  r jsonb; r2 jsonb; f jsonb; n jsonb; ak jsonb; oj jsonb;
  v_x bigint; v_y bigint; v_t timestamptz; v_t2 timestamptz; v_s text; v_b boolean;
BEGIN
  PERFORM pg_temp.guard();
  BEGIN
    PERFORM pg_temp.ctx_set('case', 'J4');
    v_prod := pg_temp.prod('korean');
    v_en := pg_temp.prod('english');

    PERFORM pg_temp.run_src('src_d4');
    v_log := v_log || 'M4 down'::text;
    PERFORM pg_temp.run_src('src_d3');
    v_log := v_log || 'M3 down'::text;
    UPDATE public.system_settings SET value = jsonb_set(COALESCE(value, '{}'::jsonb), '{kinds}', COALESCE(value -> 'kinds', '{}'::jsonb) || '{"marketPassExpiring": {"rh": "rh32"}}'::jsonb)
     WHERE key = 'member_notification_texts';
    v_log := v_log || pg_temp.yes('알림 문구 설정 행 있음(운영)', FOUND);
    v_log := v_log || pg_temp.err('회원권 알림 종류 값 → PASS_DOWN_BLOCKED_NOTIFICATION_KINDS', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS');
    UPDATE public.system_settings SET value = jsonb_set(value, '{kinds}', (value -> 'kinds') - 'marketPassExpiring') WHERE key = 'member_notification_texts';
    PERFORM pg_temp.run_src('src_d2');
    v_log := v_log || 'M2 down(끄기 흉내 뒤)'::text;
    PERFORM pg_temp.run_src('src_d1');
    v_log := v_log || 'M1 down(light)'::text;
    v_log := v_log || pg_temp.yes('되돌린 뒤 바탕 지문(재정의 함수 5개)',
      left(pg_temp.md5_of('public.replace_admin_permission_grants(uuid,uuid,jsonb)'), 8) = '1d0618b7'
      AND
      left(pg_temp.md5_of('public.member_notification_texts_problem(jsonb)'), 8) = 'c310527f'
      AND
      pg_temp.md5_of('public.enforce_payment_reconciliation_health()') = 'e563ade9c072b09e26844b655e918755'
      AND
      pg_temp.md5_of('public.payapp_sales_resume_blockers()') = 'edbb1eb553719198ffa9f9bc0d3aca4c'
      AND
      pg_temp.md5_of('public.member_withdrawal_facts(uuid,boolean)') = '5515bae5fb739403517db0a5c44bf0a7');
    v_log := v_log || pg_temp.yes('되돌린 뒤 표·설정 키·열 없음', to_regclass('public.market_pass_orders') IS NULL AND to_regclass('public.market_pass_products') IS NULL
      AND NOT EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content'))
      AND NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public'
                       AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded') OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id'))));
    v_log := v_log || pg_temp.yes('충전 키: 되돌린 재개 점검·탈퇴 판정 = 바탕', public.payapp_sales_resume_blockers() = pg_temp.base_blockers()
      AND NOT EXISTS (SELECT 1 FROM unnest(ARRAY[v_m1, v_m2, v_m3]) u WHERE public.member_withdrawal_facts(u, true) IS DISTINCT FROM pg_temp.base_facts(u, true)));
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'J4', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'J4', x FROM unnest(v_locks) x;
END
$rh_j4$;

-- ===== Z: 경우 밖에 남은 리허설 흔적 없음·외부 호출 대기열 그대로(ROLLBACK 전) =====
DO $rh_leftover$
DECLARE
  v_q bigint;
BEGIN
  PERFORM pg_temp.guard();
  IF to_regclass('public.market_pass_orders') IS NOT NULL THEN
    EXECUTE 'SELECT (SELECT count(*) FROM public.market_pass_orders) + (SELECT count(*) FROM public.market_pass_grants)'
         || ' + (SELECT count(*) FROM public.market_pass_checkout_acks) + (SELECT count(*) FROM public.market_pass_refund_requests)'
         || ' + (SELECT count(*) FROM public.market_pass_reminders)' INTO v_q;
    IF v_q <> 0 THEN
      RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 회원권 행이 남음(%)', v_q;
    END IF;
  END IF;
  IF (SELECT jsonb_agg(jsonb_build_array(p.id, p.is_admin, p.admin_role, p.withdrawn_at) ORDER BY p.id)::text
        FROM public.profiles p WHERE p.id IN (SELECT c.v::uuid FROM _rh_ctx c WHERE c.k IN ('T1', 'T2', 'T3', 'T4', 'T5'))) IS DISTINCT FROM pg_temp.ctx('prof0')
     OR (SELECT jsonb_build_array(c.master_accepts_new_orders, c.payapp_accepts_new_orders)::text FROM public.payment_runtime_config c WHERE c.id = true)
        IS DISTINCT FROM pg_temp.ctx('sw0')
     OR EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.created_at >= now())
     OR EXISTS (SELECT 1 FROM public.admin_events e WHERE e.created_at >= now())
     OR EXISTS (SELECT 1 FROM public.payment_webhook_events w WHERE w.event_type = 'rh32') THEN
    RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 시험 계정 역할·판매 스위치·경보·관리자 알림·통보 흉내가 남음';
  END IF;
  IF pg_temp.ctx('netq0') <> '-' THEN
    EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_q;
    IF v_q::text <> pg_temp.ctx('netq0') THEN
      RAISE EXCEPTION 'RH FAIL [Z] 외부 호출 대기열(net.http_request_queue)이 바뀜(% → %)', pg_temp.ctx('netq0'), v_q;
    END IF;
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('Z', '경우 밖 흔적 없음: 회원권 행 0·시험 계정 역할 그대로·판매 스위치 그대로·이 거래의 경보·관리자 알림 0·외부 호출 대기열 그대로');
END
$rh_leftover$;

-- ===== 잠금·시간(13-4: 기존 표 잠금 = 기대 목록, 걸린 시간 ≤ 2.5초) → 결과를 실은 RAISE 로 거래를 끝낸다 =====
DO $rh_finish$
DECLARE
  v_expected constant text := 'market_download_events:AccessExclusiveLock, market_items:AccessExclusiveLock, profiles:AccessExclusiveLock';
  v_raw text;
  v_eff text;
  v_ms numeric;
  v_n integer;
  v_detail text;
BEGIN
  PERFORM pg_temp.guard();
  INSERT INTO _rh_locks (test, lock) SELECT 'top', x FROM unnest(pg_temp.lock_list()) x;
  SELECT string_agg(DISTINCT l.lock, ', ' ORDER BY l.lock) INTO v_raw FROM _rh_locks l;
  SELECT string_agg(t.rel || ':' || t.mode, ', ' ORDER BY t.rel) INTO v_eff
    FROM (SELECT split_part(l.lock, ':', 1) AS rel,
                 (array_agg(split_part(l.lock, ':', 2) ORDER BY pg_temp.mode_rank(split_part(l.lock, ':', 2)) DESC))[1] AS mode
            FROM _rh_locks l GROUP BY 1) t;
  v_ms := round(extract(epoch FROM clock_timestamp() - now()) * 1000);
  IF v_eff IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 'RH FAIL [locks] 기존 표 잠금이 기대와 다름: % / 기대 % / 전체 %', COALESCE(v_eff, '없음'), v_expected, COALESCE(v_raw, '');
  END IF;
  IF v_ms > 2500 THEN
    RAISE EXCEPTION 'RH FAIL [time] 2.5초 넘음(%ms) — 파일을 나눈다', v_ms;
  END IF;
  SELECT count(*) INTO v_n FROM _rh_log;
  SELECT string_agg(l.n || '. [' || l.test || '] ' || l.msg, chr(10) ORDER BY l.n) INTO v_detail FROM _rh_log l;
  RAISE EXCEPTION 'RH32_RESULT_ROLLBACK j_down.sql: 확인 %건 모두 통과 · 걸린 시간 %ms · 기존 표 잠금 % — 거래는 되돌린다%', v_n, v_ms, v_eff, chr(10) || v_detail
    USING DETAIL = v_detail;
END
$rh_finish$;
ROLLBACK;
