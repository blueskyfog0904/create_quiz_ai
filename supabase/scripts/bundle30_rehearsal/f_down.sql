-- 30번 묶음 리허설: f — 되돌리기 M4→M3→M2→M1(쿠폰 행이 있으면 멈춤, 없으면 성공·권한 행은 남음)
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle30_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle30_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: 결제가 한가한 새벽(KST 01:00~03:00, pg_cron 시각을 비켜), 8-5 2 의 한가한지 조회 바로 뒤에 한 파일씩(credit_sources 를 ROLLBACK 까지 ACCESS EXCLUSIVE — 10초 상한).
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
SET LOCAL transaction_timeout = '10s';
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL, payload jsonb) ON COMMIT DROP;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
CREATE TEMP TABLE _rh_locks (n serial PRIMARY KEY, test text NOT NULL, lock text NOT NULL) ON COMMIT DROP;
-- 기존 표 = 이 파일이 시작할 때 있던 public 표(새 쿠폰 표·임시 표는 잠금 대조에서 빠진다)
CREATE TEMP TABLE _rh_rel0 ON COMMIT DROP AS SELECT c.oid FROM pg_class c WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace;
GRANT ALL ON _rh_log, _rh_ctx, _rh_locks, _rh_rel0 TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq, _rh_locks_n_seq TO PUBLIC;

CREATE FUNCTION pg_temp.ctx_set(p_k text, p_v text) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO _rh_ctx (k, v) VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v
$f$;
CREATE FUNCTION pg_temp.ctx(p_k text) RETURNS text LANGUAGE sql AS $f$ SELECT v FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.uid(p_k text) RETURNS uuid LANGUAGE sql AS $f$ SELECT v::uuid FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.fail(p_test text, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'RH FAIL [%] %', p_test, left(p_msg, 850);
END $f$;
-- 동적 SQL 을 실행하고 'OK' 또는 'ERR 메시지 [SQLSTATE]' 를 돌려준다. 실패하면 그 문장의 변경은 되돌려진다.
CREATE FUNCTION pg_temp.try_sql(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE p_sql;
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300) || ' [' || SQLSTATE || ']';
END $f$;
CREATE FUNCTION pg_temp.try_json(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  EXECUTE p_sql INTO v;
  RETURN 'OK ' || coalesce(v::text, 'null');
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300) || ' [' || SQLSTATE || ']';
END $f$;
-- 서비스 키 역할로 부르기(route 가 서비스 키로 부르는 함수 — 계획 8-4 역할)
CREATE FUNCTION pg_temp.svc(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  SET LOCAL ROLE service_role;
  v := pg_temp.try_json(p_sql);
  RESET ROLE;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.svc_sql(p_sql text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  SET LOCAL ROLE service_role;
  v := pg_temp.try_sql(p_sql);
  RESET ROLE;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.js(p text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p LIKE 'OK %' THEN substr(p, 4)::jsonb END $f$;
-- 결과 요약: 'ERR …' 그대로, {ok:false, code} → 'FAIL code', {already:true} → 'ALREADY', {ok:true} → 'OK', 그 밖의 값은 원문
CREATE FUNCTION pg_temp.oc(p text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  IF p IS NULL OR p NOT LIKE 'OK %' THEN
    RETURN p;
  END IF;
  v := substr(p, 4)::jsonb;
  IF jsonb_typeof(v) <> 'object' THEN
    RETURN p;
  ELSIF v ->> 'ok' = 'false' THEN
    RETURN 'FAIL ' || coalesce(v ->> 'code', '?');
  ELSIF v ->> 'already' = 'true' THEN
    RETURN 'ALREADY';
  ELSIF v ->> 'ok' = 'true' THEN
    RETURN 'OK';
  END IF;
  RETURN p;
END $f$;
CREATE FUNCTION pg_temp.want(p_raw text, p_prefix text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.oc(p_raw);
BEGIN
  IF v IS NULL OR v NOT LIKE p_prefix || '%' THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 "' || p_prefix || '", 실제 "' || left(coalesce(p_raw, 'NULL'), 400) || '"');
  END IF;
  RETURN p_msg || ' → ' || CASE WHEN v LIKE 'OK {%' OR v LIKE 'OK [%' THEN 'OK' ELSE left(v, 120) END;
END $f$;
CREATE FUNCTION pg_temp.ensure(p_cond boolean, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_test, p_msg);
  END IF;
  RETURN p_msg;
END $f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;
-- 이 거래가 지금 쥔 기존 표 잠금(ShareUpdateExclusive 이상)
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
CREATE FUNCTION pg_temp.strip_key(p jsonb, p_key text) RETURNS jsonb LANGUAGE plpgsql IMMUTABLE AS $f$
BEGIN
  IF jsonb_typeof(p) = 'object' THEN
    RETURN COALESCE((SELECT jsonb_object_agg(e.k, pg_temp.strip_key(e.v, p_key)) FROM jsonb_each(p) AS e(k, v) WHERE e.k <> p_key), '{}'::jsonb);
  ELSIF jsonb_typeof(p) = 'array' THEN
    RETURN COALESCE((SELECT jsonb_agg(pg_temp.strip_key(a.v, p_key) ORDER BY a.i) FROM jsonb_array_elements(p) WITH ORDINALITY AS a(v, i)), '[]'::jsonb);
  END IF;
  RETURN p;
END $f$;

-- 시험 계정 역할·상태(이 도우미 밖에서 profiles 를 바꾸지 않는다 — 생성기가 확인)
CREATE FUNCTION pg_temp.set_admin(p_user uuid, p_role text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET is_admin = (p_role IS NOT NULL), admin_role = p_role
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;
CREATE FUNCTION pg_temp.mark_withdrawn(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET withdrawn_at = now()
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
-- 거래 행 하나 + 잔액 재계산(가짜 충전·가짜 구매가 원장과 profiles.credits 를 맞춰 두게)
CREATE FUNCTION pg_temp.ledger(p_user uuid, p_type text, p_amount integer, p_source uuid, p_resource text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v_balance integer;
BEGIN
  SELECT COALESCE(sum(s.remaining_credits), 0)::integer INTO v_balance
    FROM public.credit_sources s
   WHERE s.user_id = p_user AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now());
  UPDATE public.profiles p SET credits = v_balance
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [ledger] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type)
  VALUES (p_user, p_type, p_amount, v_balance, 'rh30 리허설', p_source, p_resource);
END $f$;
CREATE FUNCTION pg_temp.delete_test_profile(p_user uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user AND u.email LIKE '%@test.com') THEN
    RAISE EXCEPTION 'RH FAIL [delete] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  RETURN pg_temp.svc_sql(format('DELETE FROM public.profiles WHERE id = %L::uuid', p_user));
END $f$;

-- 쿠폰 설정(거래 안에서 postgres 로 — 기존 키만 바꾼다)
CREATE FUNCTION pg_temp.policy() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.value FROM public.system_settings s WHERE s.key = 'coupon_policy');
END $f$;
CREATE FUNCTION pg_temp.policy_patch(p jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.system_settings SET value = value || p WHERE key = 'coupon_policy';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [policy] coupon_policy 없음';
  END IF;
END $f$;

-- 쿠폰 함수 부르기(서비스 키 역할, 메타 {"rh":"rh30"})
CREATE FUNCTION pg_temp.create_sql(p_actor uuid, p_kind text, p_credits integer, p_max integer, p_count integer, p_validity integer, p_once boolean, p_key text)
RETURNS text LANGUAGE sql AS $f$
  SELECT format('SELECT public.create_coupon(%L::uuid, %L, %L, %s, %s, %s, %s, %s, NULL, NULL, %L, %L, %L::jsonb)',
    p_actor, p_kind, 'rh30 리허설 쿠폰', p_credits, COALESCE(p_max::text, 'NULL'), COALESCE(p_count::text, 'NULL'),
    COALESCE(p_validity::text, 'NULL'), COALESCE(p_once::text, 'NULL'), 'rh30', p_key, '{"rh": "rh30"}')
$f$;
CREATE FUNCTION pg_temp.new_coupon(p_actor uuid, p_kind text, p_credits integer, p_n integer, p_validity integer DEFAULT 30, p_once boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  v := pg_temp.svc(pg_temp.create_sql(p_actor, p_kind, p_credits, CASE WHEN p_kind = 'shared' THEN p_n END,
                                      CASE WHEN p_kind = 'single_use' THEN p_n END, p_validity, p_once, 'rh30-c-' || gen_random_uuid()));
  IF pg_temp.oc(v) IS DISTINCT FROM 'OK' THEN
    PERFORM pg_temp.fail('coupon', '쿠폰 만들기 실패: ' || left(v, 300));
  END IF;
  RETURN (pg_temp.js(v) ->> 'coupon_id')::uuid;
END $f$;
CREATE FUNCTION pg_temp.shared_code(p_coupon uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT k.code FROM public.coupon_codes k WHERE k.coupon_id = p_coupon AND k.status = 'shared');
END $f$;
CREATE FUNCTION pg_temp.unused_code() RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  LOOP
    v := public.coupon_generate_code();
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.coupon_codes k WHERE k.code = v);
  END LOOP;
  RETURN v;
END $f$;
CREATE FUNCTION pg_temp.redeem(p_user uuid, p_code text, p_key uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.redeem_coupon(%L::uuid, %L, %L::uuid, %L::jsonb)', p_user, p_code, p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.take(p_actor uuid, p_coupon uuid, p_count integer, p_key text, p_admin uuid DEFAULT NULL, p_name text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.take_coupon_codes(%L::uuid, %L::uuid, %s, %L, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_count, 'rh30 배포 메모', p_admin, p_name, p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.gen(p_actor uuid, p_coupon uuid, p_count integer) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.generate_coupon_codes(%L::uuid, %L::uuid, %s, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_count, 'rh30', 'rh30-g-' || gen_random_uuid(), '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.cancel(p_actor uuid, p_ids uuid[]) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.cancel_coupon_code_distribution(%L::uuid, %L::uuid[], %L, %L::jsonb)',
    p_actor, p_ids, 'rh30 배포 취소', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.reveal(p_actor uuid, p_coupon uuid, p_distribution uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.reveal_taken_coupon_codes(%L::uuid, %L::uuid, %L::uuid, %L::jsonb)',
    p_actor, p_coupon, p_distribution, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.assign(p_actor uuid, p_distribution uuid, p_revision integer, p_admin uuid, p_name text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_distribution_assignee(%L::uuid, %L::uuid, %s, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_distribution, p_revision, p_admin, p_name, 'rh30 담당 변경', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.status(p_actor uuid, p_coupon uuid, p_action text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_status(%L::uuid, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_action, 'rh30', '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.revoke(p_actor uuid, p_coupon uuid, p_redemption uuid, p_key text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.revoke_coupon_credits(%L::uuid, %L::uuid, %L::uuid, %L, %L, %L::jsonb)',
    p_actor, p_coupon, p_redemption, 'rh30 회수', p_key, '{"rh": "rh30"}'));
END $f$;
CREATE FUNCTION pg_temp.preview(p_actor uuid, p_coupon uuid, p_redemption uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.preview_coupon_revoke(%L::uuid, %L::uuid, %L::uuid)', p_actor, p_coupon, p_redemption));
END $f$;
CREATE FUNCTION pg_temp.set_policy(p_actor uuid, p_version integer, p_value jsonb) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.set_coupon_policy(%L::uuid, %s, %L::jsonb, %L, %L::jsonb)',
    p_actor, p_version, p_value, 'rh30 상한 변경', '{"rh": "rh30"}'));
END $f$;
-- 직원 하루 내보내기 합(쿠폰 함수와 같은 식)
CREATE FUNCTION pg_temp.day_used(p_actor uuid) RETURNS bigint LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT COALESCE(sum(a.amount), 0) FROM public.admin_audit_log a
           WHERE a.actor_id = p_actor
             AND ((a.action = 'coupon_create' AND a.details ->> 'kind' = 'shared') OR a.action = 'coupon_codes_take')
             AND a.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul'));
END $f$;
CREATE FUNCTION pg_temp.redemption(p_coupon uuid, p_user uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.id FROM public.coupon_redemptions r WHERE r.coupon_id = p_coupon AND r.user_id = p_user ORDER BY r.redeemed_at, r.id LIMIT 1);
END $f$;
CREATE FUNCTION pg_temp.src(p_redemption uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.credit_source_id FROM public.coupon_redemptions r WHERE r.id = p_redemption);
END $f$;
CREATE FUNCTION pg_temp.rem(p_source uuid) RETURNS integer LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.remaining_credits FROM public.credit_sources s WHERE s.id = p_source);
END $f$;
CREATE FUNCTION pg_temp.reissued_of(p_source uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT l.source_id FROM public.market_refund_reissued_sources l WHERE l.original_source_id = p_source ORDER BY l.created_at, l.source_id LIMIT 1);
END $f$;

-- 가짜 충전(유료 원천 365일): 가짜 요금제 → 주문 만들기(서비스 키) → 완료·결제사 결제 통보 표시 → 원천·거래 행. 표지: 요금제 이름·주문 번호 'rh30-…'
CREATE FUNCTION pg_temp.fake_charge(p_user uuid, p_credits integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_plan uuid;
  v_key uuid := gen_random_uuid();
  v_order uuid;
  v_source uuid;
  v_r text;
BEGIN
  INSERT INTO public.pricing_plans (name, credits, price, is_active, sort_order)
  VALUES ('rh30 리허설 요금제', p_credits, p_credits, false, 9999) RETURNING id INTO v_plan;
  v_r := pg_temp.svc_sql(format('SELECT public.prepare_payment_order(%L::uuid, %L::uuid, %L, %L::uuid, %L, %L, %s, %s, %L, %L, %L, %L, %L, now() + interval %L, 0, %s, NULL, %L)',
    p_user, v_key, 'payapp', v_plan, 'rh30-' || v_key, 'rh30 리허설 요금제', p_credits, p_credits, 'live', 'rh30', 'rh30-' || v_key,
    'rh30-c-' || v_key, 'rh30-x-' || v_key, '30 minutes', round(p_credits::numeric / 11)::integer, pg_temp.ctx('pm')));
  IF v_r <> 'OK' THEN
    PERFORM pg_temp.fail('charge', '가짜 충전 주문 만들기 실패: ' || v_r);
  END IF;
  SELECT o.id INTO v_order FROM public.payment_orders o WHERE o.order_id = 'rh30-' || v_key;
  UPDATE public.payment_orders SET status = 'completed', approved_at = now() WHERE id = v_order;
  INSERT INTO public.payment_provider_transactions (payment_order_id, provider, provider_merchant_id, provider_transaction_id, paid_amount, paid_feedback_recorded_at)
  VALUES (v_order, 'payapp', 'rh30', 'rh30-' || v_key, p_credits, now());
  INSERT INTO public.credit_sources (user_id, plan_id, initial_credits, remaining_credits, status, source_category, payment_order_id, expires_at)
  VALUES (p_user, v_plan, p_credits, p_credits, 'active', 'plan_purchase', v_order, now() + interval '365 days') RETURNING id INTO v_source;
  PERFORM pg_temp.ledger(p_user, 'purchase', p_credits, v_source, 'rh30_charge');
  RETURN v_source;
END $f$;
-- 자료 구매: 실제 차감 함수 consume_credits(만료 빠른 원천부터) + 주문 행(credit_consumptions = 차감 결과). 상품은 setup 이 고른 기존 상품.
CREATE FUNCTION pg_temp.buy(p_user uuid, p_amount integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
  v_id uuid := gen_random_uuid();
BEGIN
  v := public.consume_credits(p_user, p_amount, 'market_purchase_subproduct_v2', pg_temp.uid('item'), 'rh30 리허설 구매');
  INSERT INTO public.market_purchase_orders (id, workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, credit_consumptions, status)
  VALUES (v_id, pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), 'subproduct', 'rh30-' || v_id, p_amount, p_amount, v -> 'consumptions', 'completed');
  RETURN v_id;
END $f$;
-- 원천을 정해 차감한 주문(보고 시험용 — 차감 순서와 무관하게 몫을 고정). p_parts = [{"s": 원천, "a": 양}], p_key = 'source_id' | 'sourceId'
CREATE FUNCTION pg_temp.buy_from(p_user uuid, p_parts jsonb, p_key text) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid := gen_random_uuid();
  v_part jsonb;
  v_total integer := 0;
  v_cons jsonb := '[]'::jsonb;
BEGIN
  FOR v_part IN SELECT x FROM jsonb_array_elements(p_parts) AS x LOOP
    UPDATE public.credit_sources SET remaining_credits = remaining_credits - (v_part ->> 'a')::integer WHERE id = (v_part ->> 's')::uuid;
    INSERT INTO public.credit_consumption (user_id, source_id, amount, resource_type, resource_id, description)
    VALUES (p_user, (v_part ->> 's')::uuid, (v_part ->> 'a')::integer, 'market_purchase_subproduct_v2', pg_temp.uid('item'), 'rh30 리허설 구매');
    v_cons := v_cons || jsonb_build_array(jsonb_build_object(p_key, v_part ->> 's', 'amount', (v_part ->> 'a')::integer));
    v_total := v_total + (v_part ->> 'a')::integer;
  END LOOP;
  INSERT INTO public.market_purchase_orders (id, workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, credit_consumptions, status)
  VALUES (v_id, pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), 'subproduct', 'rh30-' || v_id, v_total, v_total, v_cons, 'completed');
  PERFORM pg_temp.ledger(p_user, 'consume', -v_total, NULL, 'market_purchase_subproduct_v2');
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.refund_req(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_refund_requests (workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status, refund_kind, reason)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'v2_order', o.id, o.charged_credits, 'pending', 'full', 'rh30'
    FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.approve(p_request uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.approve_market_refund(%L::uuid, %L::uuid, %L, NULL)', p_request, pg_temp.uid('T1'), 'rh30'));
END $f$;
CREATE FUNCTION pg_temp.settle(p_request uuid, p_items jsonb) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.settle_market_refund_by_owner(%L::uuid, %L::uuid, %L::jsonb, %L, NULL)',
    p_request, pg_temp.uid('T1'), p_items, 'rh30'));
END $f$;
CREATE FUNCTION pg_temp.split(p_order uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.market_order_credit_origin_split(%L::uuid)', p_order));
END $f$;
CREATE FUNCTION pg_temp.flow(p_from timestamptz, p_to timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.svc(format('SELECT public.report_credit_flow(%L::timestamptz, %L::timestamptz)', p_from, p_to));
BEGIN
  IF v NOT LIKE 'OK %' THEN
    PERFORM pg_temp.fail('flow', 'report_credit_flow 실패: ' || v);
  END IF;
  RETURN pg_temp.js(v);
END $f$;
CREATE FUNCTION pg_temp.flow_line(p_flow jsonb, p_line text, p_category text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT x FROM jsonb_array_elements(p_flow -> 'lines') AS x
   WHERE x ->> 'line' = p_line AND (x ->> 'category') IS NOT DISTINCT FROM p_category LIMIT 1
$f$;
-- 대시보드(report_market_daily) 기간 합: 구매 n·c·couponC, 환불 n·c·couponC(두 과목·모든 날)
CREATE FUNCTION pg_temp.daily_tot(p_from timestamptz, p_to timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE
  v text;
BEGIN
  v := pg_temp.svc(format('WITH r AS (SELECT * FROM public.report_market_daily(%L::timestamptz, %L::timestamptz, NULL)), '
    || 'p AS (SELECT k.v FROM r, jsonb_each(r.purchases) AS s(code, body), jsonb_each(s.body) AS k(kind, v)), '
    || 'f AS (SELECT s.body AS v FROM r, jsonb_each(r.refunds) AS s(code, body)) '
    || 'SELECT jsonb_build_object(''pn'', (SELECT COALESCE(sum((p.v ->> ''n'')::bigint), 0) FROM p), ''pc'', (SELECT COALESCE(sum((p.v ->> ''c'')::bigint), 0) FROM p), '
    || '''pcc'', (SELECT COALESCE(sum((p.v ->> ''couponC'')::bigint), 0) FROM p), ''rn'', (SELECT COALESCE(sum((f.v ->> ''n'')::bigint), 0) FROM f), '
    || '''rc'', (SELECT COALESCE(sum((f.v ->> ''c'')::bigint), 0) FROM f), ''rcc'', (SELECT COALESCE(sum((f.v ->> ''couponC'')::bigint), 0) FROM f))',
    p_from, p_to));
  IF v NOT LIKE 'OK %' THEN
    PERFORM pg_temp.fail('daily', 'report_market_daily 실패: ' || v);
  END IF;
  RETURN pg_temp.js(v);
END $f$;
-- 탈퇴(비결제): 대표가 기록한 이메일 요청(동의 금액 = 지금 소멸 대상) → 대표 익명화(서비스 키)
CREATE FUNCTION pg_temp.withdraw_request(p_user uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_total integer := (public.member_withdrawal_facts(p_user, false) -> 'balance' ->> 'forfeitTotal')::integer;
  v_id uuid;
BEGIN
  INSERT INTO public.member_withdrawal_requests (user_id, channel, requester_kind, notice_text, notice_sha256, expected_balance,
                                                 expected_forfeit_paid, expected_forfeit_free, recorded_by, status)
  VALUES (p_user, 'email', 'self', 'rh30 리허설 탈퇴 고지', repeat('0', 64), v_total, 0, v_total, pg_temp.uid('T1'), 'pending')
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.anonymize(p_user uuid, p_request uuid) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.svc(format('SELECT public.anonymize_member(%L::uuid, %L::uuid, %L, %L::uuid, NULL, NULL, false, %L, %L, NULL, true)',
    pg_temp.uid('T1'), p_user, 'owner', p_request, 'rh30', 'rh30-wd-' || gen_random_uuid()));
END $f$;
SELECT pg_temp.ctx_set('src_d4', $rh_src_src_d4$-- 30번 묶음 M4 되돌리기: 쿠폰 수령 표 → 원천·회원 FK 2개를 없앤다(supabase/migrations/20261230103000_coupon_existing_ddl_2.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3 — 23·28번 관례): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포하고 운영에 나간 것을 확인 → ③ M4 down → M3 down → M2 down → M1 down.
-- 잠금: FK DROP 은 참조되는 표도 ACCESS EXCLUSIVE 로 잠근다 — 두 표의 읽기·쓰기가 모두 기다리므로 새벽에만, 10초 상한.
--   순서는 profiles → 원천(계획 8-1 교착 분석): 결제 반영·자료 구매·자료 환불 승인은 profiles FOR UPDATE 를 먼저 잡으므로, profiles 를 먼저 잠그면
--   그쪽은 아무것도 쥐지 않은 채 기다리기만 한다(반대 순서면 결제 반영이 'profiles 쥠 → 원천 대기' 로 교착 희생자가 된다).
-- 바꾸기 전에 지금 FK 가 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(남의 변경을 덮어쓰지 않게 — 29번 down 관례). 데이터 면에서는 언제든 안전(FK 만 없어짐).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례 — 다시 적용할 때 같은 거래에서 그 버전 행을 지운 뒤 넣는다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인(잠금 없이): 지금 FK 가 M4 가 만든 그대로
DO $precheck_coupon_existing_ddl_2_down$
BEGIN
  IF to_regclass('public.coupon_redemptions') IS NULL
     OR (SELECT string_agg(c.conname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                           ',' ORDER BY c.conname)
           FROM pg_constraint c
           JOIN pg_class r ON r.oid = c.confrelid
           JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
          WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
            AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass))
        IS DISTINCT FROM 'coupon_redemptions_credit_source_id_fkey:credit_sources:credit_source_id:n:true,'
                         || 'coupon_redemptions_user_id_fkey:profiles:user_id:n:true' THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions foreign keys are not the bundle 30 M4 definition';
  END IF;
END;
$precheck_coupon_existing_ddl_2_down$;

-- 1. 잠금(profiles → 원천)
LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인
DO $recheck_coupon_existing_ddl_2_down$
BEGIN
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
         AND c.conname IN ('coupon_redemptions_user_id_fkey', 'coupon_redemptions_credit_source_id_fkey')) <> 2 THEN
    RAISE EXCEPTION 'RECHECK: coupon_redemptions foreign keys changed';
  END IF;
END;
$recheck_coupon_existing_ddl_2_down$;

-- 3. DDL(profiles → 원천 순서)
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_user_id_fkey;
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_credit_source_id_fkey;

-- 4. 짧은 VERIFY
DO $verify_coupon_existing_ddl_2_down$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'VERIFY: coupon_redemptions foreign keys still exist';
  END IF;
END;
$verify_coupon_existing_ddl_2_down$;
$rh_src_src_d4$);
SELECT pg_temp.ctx_set('src_d3', $rh_src_src_d3$-- 30번 묶음 M3 되돌리기: 보고 함수 2개를 30번 전 정의로, 계통 도우미 2개·계통 나눔 1개를 없앤다(supabase/migrations/20261230102000_coupon_reports.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down(이 파일) → M2 down → M1 down.
-- 기존 표를 잠그지 않는다(함수만). 언제든 안전(보고만).
-- 바꾸기 전에 지금 정의가 M3 가 만든 지문인지 확인하고, 다르면 멈춘다(그 사이 다른 묶음이 고쳤으면 바탕 정의로 덮어쓰지 않게 — 29번 down 관례).
-- 바탕 정의는 운영 정의(2026-12-03 pg_get_functiondef) 그대로다(report_credit_flow 3a630c89…, report_market_daily 2fcea147… — VERIFY 가 대조).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인: 지금 정의가 M3 의 새 지문, M4 는 이미 되돌려짐
DO $precheck_coupon_reports_down$
DECLARE
  v_fn text[][] := ARRAY[
    ARRAY['public.credit_source_origin_category(uuid)', 'da06465bbff8a0ef72d1348f23cf7835'],
    ARRAY['public.list_coupon_lineage_sources(uuid)', '6d0eb04fd1cbf738f1a870661b2cccc4'],
    ARRAY['public.market_order_credit_origin_split(uuid)', '93ce6527cfc92aa65859d1ed18baa766'],
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', 'cca4f67eb5af6361c94db13ea48e5560'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2745a0222e17b7c8d109a13d06288699']
  ];
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 30 M3 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20261230103000) first';
  END IF;
END;
$precheck_coupon_reports_down$;

-- 1. 보고 함수 2개를 바탕 정의로(서명 그대로 — 실행 권한은 그대로 남는다)
CREATE OR REPLACE FUNCTION public.report_credit_flow(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_credit_flow$
DECLARE
  v_lines jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_balance jsonb;
  v_ledger_usage bigint;
  v_order_usage bigint;
  v_alloc_reissued bigint;
  v_linked_reissued bigint;
  v_audit_revokes bigint;
  v_ledger_revokes bigint;
  v_generation bigint;
  v_revoke_credits bigint;
  v_withdraw_cleared bigint;
  v_expire_to timestamptz := LEAST(p_to, now());
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '366 days' THEN
    RAISE EXCEPTION 'SALES_REPORT_PERIOD_INVALID';
  END IF;

  -- 지급(출처 initial_credits, 분류별)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'grant', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT s.source_category, count(*) AS n, sum(s.initial_credits) AS credits
              FROM public.credit_sources s WHERE s.created_at >= p_from AND s.created_at < p_to GROUP BY s.source_category) g), '[]'::jsonb);

  -- 자료 환불(승인, 처리 시각): 새 방식은 allocated_items 의 restored·reissued·unrecovered, 옛 방식(나눔 없음)은 approved_refund_credits
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', g.line, 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.line, g.workspace_subject)
      FROM (
        SELECT v.line, r.workspace_subject, count(DISTINCT r.id) AS n, sum(v.credits) AS credits
          FROM public.market_refund_requests r
          CROSS JOIN LATERAL jsonb_array_elements(r.allocated_items) x
          CROSS JOIN LATERAL (VALUES ('market_refund_restored', COALESCE((x ->> 'restored')::integer, 0)),
                                     ('market_refund_reissued', COALESCE((x ->> 'reissued')::integer, 0)),
                                     ('market_refund_unrecovered', COALESCE((x ->> 'unrecovered')::integer, 0))) v(line, credits)
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND jsonb_typeof(r.allocated_items) = 'array' AND jsonb_array_length(r.allocated_items) > 0
         GROUP BY v.line, r.workspace_subject
        HAVING sum(v.credits) <> 0
        UNION ALL
        SELECT 'market_refund_legacy', r.workspace_subject, count(*), sum(COALESCE(r.approved_refund_credits, 0))
          FROM public.market_refund_requests r
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND (r.allocated_items IS NULL OR jsonb_typeof(r.allocated_items) <> 'array' OR jsonb_array_length(r.allocated_items) = 0)
         GROUP BY r.workspace_subject) g), '[]'::jsonb);

  -- 자료 구매 사용: 원장 기준 합계 + 주문 표(실패 제외) 과목·구매 방식 나눔 + 차이
  SELECT COALESCE(sum(-t.amount), 0) INTO v_ledger_usage
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_ledger', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', v_ledger_usage));
  SELECT COALESCE(sum(o.charged_credits), 0) INTO v_order_usage
    FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to;
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'market_usage_order', 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', g.purchase_type,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.workspace_subject, g.purchase_type)
      FROM (SELECT o.workspace_subject, o.purchase_type, count(*) AS n, sum(o.charged_credits) AS credits
              FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to
             GROUP BY o.workspace_subject, o.purchase_type) g), '[]'::jsonb);
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_without_order', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_ledger_usage - v_order_usage));

  -- 충전 환불 회수(원장 refund_request 음수 행 = 실제 회수량, 자동·수동 모두), 원천 분류별
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'charge_refund_recovered', 'category', g.category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.category)
      FROM (SELECT COALESCE(s.source_category, 'unknown_source') AS category, count(*) AS n, sum(-t.amount) AS credits
              FROM public.credit_transactions t LEFT JOIN public.credit_sources s ON s.id = t.source_id
             WHERE t.type = 'refund' AND t.resource_type = 'refund_request' AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to
             GROUP BY 1) g), '[]'::jsonb);

  -- 관리자 회수(작업 기록 credit_revoke), 원장 회수 행 수와 대조
  SELECT count(*), COALESCE(sum(a.amount), 0) INTO v_audit_revokes, v_revoke_credits
    FROM public.admin_audit_log a WHERE a.action = 'credit_revoke' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'admin_revoke', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', v_audit_revokes, 'credits', v_revoke_credits));
  SELECT count(*) INTO v_ledger_revokes
    FROM public.credit_transactions t
   WHERE t.type = 'refund' AND t.resource_type IS NULL AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to;

  -- 만료 소멸: 만료 시점 잔량 = 지금 잔량 + 수동 충전 환불이 정리한 만료분(payment_admin_actions.details.sources[].expired_cleared)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'expired', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT s.source_category, count(*) FILTER (WHERE s.remaining_credits + COALESCE(c.cleared, 0) > 0) AS n,
                   sum(s.remaining_credits + COALESCE(c.cleared, 0)) AS credits
              FROM public.credit_sources s
              LEFT JOIN LATERAL (
                SELECT sum(COALESCE((x ->> 'expired_cleared')::integer, 0)) AS cleared
                  FROM public.payment_admin_actions a
                  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(a.details -> 'sources') = 'array' THEN a.details -> 'sources' ELSE '[]'::jsonb END) x
                 WHERE a.action = 'manual_refund_completed' AND x ->> 'source_id' = s.id::text) c ON true
             WHERE s.expires_at >= p_from AND s.expires_at < v_expire_to
             GROUP BY s.source_category
            HAVING sum(s.remaining_credits + COALESCE(c.cleared, 0)) > 0) g), '[]'::jsonb);

  -- 탈퇴 때 정리된 만료 잔량(탈퇴 처리 시각 기준)
  SELECT COALESCE(sum(COALESCE((a.details ->> 'expired_cleared')::integer, 0)), 0) INTO v_withdraw_cleared
    FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_expired_cleared', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to
                AND COALESCE((a.details ->> 'expired_cleared')::integer, 0) > 0),
    'credits', v_withdraw_cleared));

  -- 탈퇴 소멸(원장 withdrawal_forfeit, 음수 행)
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_forfeit', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'withdrawal_forfeit' AND t.amount <> 0 AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', (SELECT COALESCE(sum(-t.amount), 0) FROM public.credit_transactions t
                 WHERE t.type = 'withdrawal_forfeit' AND t.created_at >= p_from AND t.created_at < p_to)));

  -- 생성 기능 사용(자료 구매 외 consume — 꺼진 기능)
  SELECT COALESCE(sum(-t.amount), 0) INTO v_generation
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND (t.resource_type IS NULL OR t.resource_type NOT LIKE 'market_purchase%') AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'generation_usage', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_generation));

  -- 잔액(부르는 시각)
  SELECT jsonb_build_object(
           'active', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'active'), 0),
           'pendingRefund', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'pending_refund'), 0),
           'at', now())
    INTO v_balance
    FROM public.credit_sources s
   WHERE s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now());

  -- 대조 경고
  SELECT COALESCE(sum(COALESCE((x ->> 'reissued')::integer, 0)), 0) INTO v_alloc_reissued
    FROM public.market_refund_requests r
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
   WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to;
  SELECT COALESCE(sum(s.initial_credits), 0) INTO v_linked_reissued
    FROM public.market_refund_reissued_sources l JOIN public.credit_sources s ON s.id = l.source_id
   WHERE l.created_at >= p_from AND l.created_at < p_to;
  IF v_alloc_reissued <> v_linked_reissued THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'reissue_mismatch', 'allocated', v_alloc_reissued, 'linked', v_linked_reissued));
  END IF;
  IF v_ledger_usage <> v_order_usage THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'usage_without_order', 'credits', v_ledger_usage - v_order_usage));
  END IF;
  IF v_audit_revokes <> v_ledger_revokes THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'revoke_count_mismatch', 'audit', v_audit_revokes, 'ledger', v_ledger_revokes));
  END IF;
  IF v_generation <> 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'generation_usage', 'credits', v_generation));
  END IF;
  IF v_withdraw_cleared > 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'expired_undercount', 'credits', v_withdraw_cleared));
  END IF;

  RETURN jsonb_build_object('lines', v_lines, 'balance', v_balance, 'warnings', v_warnings);
END;
$fn_report_credit_flow$;

CREATE OR REPLACE FUNCTION public.report_market_daily(p_from timestamp with time zone, p_to timestamp with time zone, p_subject text)
 RETURNS TABLE(day date, purchases jsonb, refunds jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_market_daily$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '367 days' THEN
    RAISE EXCEPTION 'DASHBOARD_PERIOD_INVALID';
  END IF;
  IF p_subject IS NOT NULL AND p_subject NOT IN ('korean', 'english') THEN
    RAISE EXCEPTION 'DASHBOARD_SUBJECT_INVALID';
  END IF;

  RETURN QUERY
  WITH kst_days AS (
    SELECT g::date AS kst_day
      FROM generate_series((p_from AT TIME ZONE 'Asia/Seoul')::date, ((p_to - interval '1 microsecond') AT TIME ZONE 'Asia/Seoul')::date, interval '1 day') g
  ), subjects AS (
    SELECT s.code FROM unnest(ARRAY['korean', 'english']) AS s(code) WHERE p_subject IS NULL OR s.code = p_subject
  ), buy AS (
    SELECT (o.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, o.workspace_subject AS code,
           CASE WHEN o.purchase_type IN ('subproduct', 'bundle') THEN o.purchase_type ELSE 'legacy' END AS kind,
           count(*)::integer AS n, COALESCE(sum(o.charged_credits), 0)::bigint AS c
      FROM public.market_purchase_orders o
     WHERE o.status IN ('completed', 'refunded', 'revoked')
       AND o.created_at >= p_from AND o.created_at < p_to
       AND (p_subject IS NULL OR o.workspace_subject = p_subject)
     GROUP BY 1, 2, 3
  ), ref AS (
    SELECT (r.processed_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, r.workspace_subject AS code,
           count(*)::integer AS n, COALESCE(sum(r.approved_refund_credits), 0)::bigint AS c
      FROM public.market_refund_requests r
     WHERE r.status = 'approved'
       AND r.processed_at >= p_from AND r.processed_at < p_to
       AND (p_subject IS NULL OR r.workspace_subject = p_subject)
     GROUP BY 1, 2
  )
  SELECT d.kst_day,
         (SELECT jsonb_object_agg(sj.code,
                   jsonb_build_object(
                     'subproduct', jsonb_build_object('n', COALESCE(sp.n, 0), 'c', COALESCE(sp.c, 0)),
                     'bundle', jsonb_build_object('n', COALESCE(bd.n, 0), 'c', COALESCE(bd.c, 0)))
                   || CASE WHEN lg.n IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('legacy', jsonb_build_object('n', lg.n, 'c', lg.c)) END)
            FROM subjects sj
            LEFT JOIN buy sp ON sp.kst_day = d.kst_day AND sp.code = sj.code AND sp.kind = 'subproduct'
            LEFT JOIN buy bd ON bd.kst_day = d.kst_day AND bd.code = sj.code AND bd.kind = 'bundle'
            LEFT JOIN buy lg ON lg.kst_day = d.kst_day AND lg.code = sj.code AND lg.kind = 'legacy'),
         (SELECT jsonb_object_agg(sj.code, jsonb_build_object('n', COALESCE(x.n, 0), 'c', COALESCE(x.c, 0)))
            FROM subjects sj
            LEFT JOIN ref x ON x.kst_day = d.kst_day AND x.code = sj.code)
    FROM kst_days d
   ORDER BY d.kst_day;
END;
$fn_report_market_daily$;

-- 2. 새 함수 없애기
DROP FUNCTION public.market_order_credit_origin_split(uuid);
DROP FUNCTION public.list_coupon_lineage_sources(uuid);
DROP FUNCTION public.credit_source_origin_category(uuid);

-- 3. VERIFY
DO $verify_coupon_reports_down$
DECLARE
  v_fn text[][] := ARRAY[
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', '3a630c89da13d32af5bab179d550369c'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2fcea147de00247be1a9043335a2cd51']
  ];
  v_name text;
  v_proc record;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND OR v_proc.md5 IS DISTINCT FROM v_fn[i][2] OR v_proc.prosecdef
       OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}'
       OR v_proc.acl IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: % not restored', v_fn[i][1];
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY ARRAY['credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'VERIFY: function % still exists', v_name;
    END IF;
  END LOOP;
END;
$verify_coupon_reports_down$;
$rh_src_src_d3$);
SELECT pg_temp.ctx_set('src_d2', $rh_src_src_d2$-- 30번 묶음 M2 되돌리기: 쿠폰 표 9개·함수·트리거·설정 2키를 없애고 권한 교체 함수를 28번 정의로(supabase/migrations/20261230101000_coupon_core.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down → M2 down(이 파일) → M1 down.
-- 쿠폰 지급이 하나라도 있으면 멈춘다(COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS) — 원장에 쿠폰 원천이 남은 채 함수만 지우면 회수 수단이 사라진다.
--   시험 쿠폰을 한 번이라도 받으면 이 파일은 영구히 막힌다(원장은 추가 전용 — 계획 8-3). 그 뒤의 대응은 스위치 끄기·중지·회수·코드 수정뿐이다.
-- 지우지 않는 것(28번 down 관례): admin_permission_grants 의 coupons.* 권한 행(coupons.limits.manage 포함 — 옛 코드는 모르는 권한 값을 무시한다),
--   admin_events 의 coupon_policy_changed 행(추가 전용 표), admin_audit_log 의 쿠폰 작업 기록. 그래서 이 파일은 행위자가 필요 없고 작업 기록도 남기지 않는다.
--   다시 적용하면 남아 있던 coupons.* 권한이 그대로 살아난다 — 실행 기록에 적는다.
-- 바꾸기 전에 지금 정의가 M2 가 만든 지문인지 확인하고, 다르면 멈춘다(29번 down 관례). 기존 표를 강하게 잠그지 않는다(설정 키 DELETE — ROW EXCLUSIVE).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인
DO $precheck_coupon_core_down$
DECLARE
  -- M2 가 만든 함수(권한 교체 함수 포함)의 지문
  v_fn text[][] := ARRAY[
    ARRAY['public.coupon_normalize_code(text)', 'c93ef7cca155ac9d176a9c1dfe50f66f'],
    ARRAY['public.coupon_generate_code()', '870233ad1c3eb1a319910d73795fb9d2'],
    ARRAY['public.coupon_policy_valid(jsonb)', '324364612dff704b0861d2f604b8dc9d'],
    ARRAY['public.coupon_policy_value()', '1f84d9f21e2db8db5578a4c495f32628'],
    ARRAY['public.coupon_revoke_batch_size()', '73274a1def80a24b48d948cd8d371c73'],
    ARRAY['public.coupon_content_value()', 'e002b594ae2f85375dacb7a2b3f5ac72'],
    ARRAY['public.coupon_content_valid(jsonb)', '4f51d796146b14fee85cad6affca3e8d'],
    ARRAY['public.coupon_ledger_description(text,integer)', '6b9438714997380516df9660dc041ffa'],
    ARRAY['public.coupon_actor_allowed(uuid,text)', '8574c9b590e6ea37fcaf41f5876091cd'],
    ARRAY['public.coupon_actor_is_owner(uuid)', '9e82b6c01e373854657156ed108bda16'],
    ARRAY['public.coupon_record_attempt(uuid,text,text,uuid)', '4f925329fdaed595ec023409e488eec9'],
    ARRAY['public.coupon_insert_codes(uuid,uuid,integer,text)', 'bd592c83f251b41ff535d9a583cd3765'],
    ARRAY['public.coupon_create_existing(text,uuid,text,text,integer,integer,integer,boolean)', 'fffd91b16d5145409bbe41e9611c1135'],
    ARRAY['public.coupon_take_existing(text,uuid,uuid,integer,uuid,text)', '5cb5a5fbf93c5ee34359c65c8a443e90'],
    ARRAY['public.coupon_revoke_existing(text,uuid,uuid,uuid)', '901f302f968be8b3e54dc69f37ce594f'],
    ARRAY['public.guard_coupon_code_mutation()', '8f7da197f1598f5be3cab7cdf6cb259f'],
    ARRAY['public.guard_coupon_distribution_mutation()', '957c74d7bf710fef40632472dc9a9c05'],
    ARRAY['public.guard_coupon_redemption_mutation()', '45303bca8f5f439f2332754e2fb4a997'],
    ARRAY['public.guard_coupon_append_only()', 'c86d22e72757b761f1716e0840a26475'],
    ARRAY['public.create_coupon(uuid,text,text,integer,integer,integer,integer,boolean,timestamp with time zone,timestamp with time zone,text,text,jsonb)', '79f239de40601765fcb6f422462bde38'],
    ARRAY['public.generate_coupon_codes(uuid,uuid,integer,text,text,jsonb)', '40f44f74fa931838b05d451bb95d4221'],
    ARRAY['public.take_coupon_codes(uuid,uuid,integer,text,uuid,text,text,jsonb)', 'c0fa51018cec5c5c2ecfd5b4e07be06e'],
    ARRAY['public.set_coupon_distribution_assignee(uuid,uuid,integer,uuid,text,text,jsonb)', 'fb47a9ef49333f3b561968eb83f18d89'],
    ARRAY['public.cancel_coupon_code_distribution(uuid,uuid[],text,jsonb)', '506b0d42761156262a0941c5ea590e86'],
    ARRAY['public.reveal_taken_coupon_codes(uuid,uuid,uuid,jsonb)', 'c84cf6d9e0be3031d7635fb63a9a9103'],
    ARRAY['public.set_coupon_status(uuid,uuid,text,text,jsonb)', '404852d7987bdb7058e5a89851be6d9c'],
    ARRAY['public.revoke_coupon_credits(uuid,uuid,uuid,text,text,jsonb)', '835d511a18195a6f656cb66ed2b723ae'],
    ARRAY['public.set_coupon_policy(uuid,integer,jsonb,text,jsonb)', '34e667d283cc321befadd242d07ebee7'],
    ARRAY['public.save_coupon_content(uuid,integer,jsonb,jsonb)', '8679d4a7db9e948539f12095545eb496'],
    ARRAY['public.redeem_coupon(uuid,text,uuid,jsonb)', '171b7e24a1316db33a4ba6b514f36494'],
    ARRAY['public.get_coupon_detail(uuid,uuid)', 'e1d940ea7fc94cbe54c8516a0f98a903'],
    ARRAY['public.list_coupon_distributions(uuid,uuid,integer,integer)', 'd9a2be4ef825424b7887e029248e1101'],
    ARRAY['public.list_coupon_codes(uuid,uuid,text,text,integer,integer)', '7aa347a6499c1cc820143926b95c2465'],
    ARRAY['public.preview_coupon_revoke(uuid,uuid,uuid)', '8d1f742d8acf94c4c56ca857cca27a42'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '1d0618b71a092534084c2498e94fe718']
  ];
  i integer;
BEGIN
  IF to_regclass('public.coupon_redemptions') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20261230101000) not applied';
  END IF;
  IF EXISTS (SELECT 1 FROM public.coupon_redemptions) THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS';
  END IF;
  -- M4·M3 가 먼저 되돌려졌다: 수령 표에서 기존 표로 가는 FK 없음(5회차 minor), M3 함수 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: run M4 down (20261230103000) first';
  END IF;
  IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
       WHERE n.nspname = 'public' AND p.proname IN ('credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split')) <> 0 THEN
    RAISE EXCEPTION 'PRECHECK: run M3 down (20261230102000) first';
  END IF;
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % is not the bundle 30 M2 definition', v_fn[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS';
  END IF;
END;
$precheck_coupon_core_down$;

-- 1. 권한 교체 함수: 28번 정의(aa41cfbf…) 그대로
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
       'members.memo', 'members.suspend', 'purchase.periods.manage'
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

-- 2. 서로 참조하는 FK 2개 → 표(만든 역순 — 배정 이력은 배포보다 먼저)
ALTER TABLE public.coupon_codes DROP CONSTRAINT coupon_codes_redemption_id_fkey;
ALTER TABLE public.coupon_redemptions DROP CONSTRAINT coupon_redemptions_revocation_id_fkey;
DROP TABLE public.coupon_redeem_attempts;
DROP TABLE public.coupon_revocation_items;
DROP TABLE public.coupon_revocations;
DROP TABLE public.coupon_redemptions;
DROP TABLE public.coupon_codes;
DROP TABLE public.coupon_distribution_assignments;
DROP TABLE public.coupon_distributions;
DROP TABLE public.coupon_code_batches;
DROP TABLE public.coupons;

-- 3. 함수(표의 트리거가 먼저 사라졌으므로 트리거 함수도 지울 수 있다)
DROP FUNCTION public.preview_coupon_revoke(uuid,uuid,uuid);
DROP FUNCTION public.list_coupon_codes(uuid,uuid,text,text,integer,integer);
DROP FUNCTION public.list_coupon_distributions(uuid,uuid,integer,integer);
DROP FUNCTION public.get_coupon_detail(uuid,uuid);
DROP FUNCTION public.redeem_coupon(uuid,text,uuid,jsonb);
DROP FUNCTION public.save_coupon_content(uuid,integer,jsonb,jsonb);
DROP FUNCTION public.set_coupon_policy(uuid,integer,jsonb,text,jsonb);
DROP FUNCTION public.revoke_coupon_credits(uuid,uuid,uuid,text,text,jsonb);
DROP FUNCTION public.set_coupon_status(uuid,uuid,text,text,jsonb);
DROP FUNCTION public.reveal_taken_coupon_codes(uuid,uuid,uuid,jsonb);
DROP FUNCTION public.cancel_coupon_code_distribution(uuid,uuid[],text,jsonb);
DROP FUNCTION public.set_coupon_distribution_assignee(uuid,uuid,integer,uuid,text,text,jsonb);
DROP FUNCTION public.take_coupon_codes(uuid,uuid,integer,text,uuid,text,text,jsonb);
DROP FUNCTION public.generate_coupon_codes(uuid,uuid,integer,text,text,jsonb);
DROP FUNCTION public.create_coupon(uuid,text,text,integer,integer,integer,integer,boolean,timestamp with time zone,timestamp with time zone,text,text,jsonb);
DROP FUNCTION public.guard_coupon_append_only();
DROP FUNCTION public.guard_coupon_redemption_mutation();
DROP FUNCTION public.guard_coupon_distribution_mutation();
DROP FUNCTION public.guard_coupon_code_mutation();
DROP FUNCTION public.coupon_revoke_existing(text,uuid,uuid,uuid);
DROP FUNCTION public.coupon_take_existing(text,uuid,uuid,integer,uuid,text);
DROP FUNCTION public.coupon_create_existing(text,uuid,text,text,integer,integer,integer,boolean);
DROP FUNCTION public.coupon_insert_codes(uuid,uuid,integer,text);
DROP FUNCTION public.coupon_record_attempt(uuid,text,text,uuid);
DROP FUNCTION public.coupon_actor_is_owner(uuid);
DROP FUNCTION public.coupon_actor_allowed(uuid,text);
DROP FUNCTION public.coupon_ledger_description(text,integer);
DROP FUNCTION public.coupon_content_valid(jsonb);
DROP FUNCTION public.coupon_content_value();
DROP FUNCTION public.coupon_revoke_batch_size();
DROP FUNCTION public.coupon_policy_value();
DROP FUNCTION public.coupon_policy_valid(jsonb);
DROP FUNCTION public.coupon_generate_code();
DROP FUNCTION public.coupon_normalize_code(text);

-- 4. 설정 2키(쓰기 막기 정책은 M1 down 이 없앤다)
DELETE FROM public.system_settings WHERE key IN ('coupon_policy', 'coupon_content');

-- 5. VERIFY
DO $verify_coupon_core_down$
DECLARE
  v_name text;
BEGIN
  IF md5(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)) IS DISTINCT FROM 'aa41cfbf523fc1a4f93aac37641476a9'
     OR (SELECT p.proacl::text FROM pg_proc p WHERE p.oid = 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)
        IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: replace_admin_permission_grants not restored';
  END IF;
  FOREACH v_name IN ARRAY ARRAY['coupons', 'coupon_codes', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments',
                                'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts'] LOOP
    IF to_regclass('public.' || v_name) IS NOT NULL THEN
      RAISE EXCEPTION 'VERIFY: table % still exists', v_name;
    END IF;
  END LOOP;
  FOREACH v_name IN ARRAY ARRAY['coupon_normalize_code', 'coupon_generate_code', 'coupon_policy_valid', 'coupon_policy_value', 'coupon_revoke_batch_size', 'coupon_content_value', 'coupon_content_valid', 'coupon_ledger_description', 'coupon_actor_allowed', 'coupon_actor_is_owner', 'coupon_record_attempt', 'coupon_insert_codes', 'coupon_create_existing', 'coupon_take_existing', 'coupon_revoke_existing', 'guard_coupon_code_mutation', 'guard_coupon_distribution_mutation', 'guard_coupon_redemption_mutation', 'guard_coupon_append_only', 'create_coupon', 'generate_coupon_codes', 'take_coupon_codes', 'set_coupon_distribution_assignee', 'cancel_coupon_code_distribution', 'reveal_taken_coupon_codes', 'set_coupon_status', 'revoke_coupon_credits', 'set_coupon_policy', 'save_coupon_content', 'redeem_coupon', 'get_coupon_detail', 'list_coupon_distributions', 'list_coupon_codes', 'preview_coupon_revoke'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'VERIFY: function % still exists', v_name;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'VERIFY: coupon setting keys still exist';
  END IF;
END;
$verify_coupon_core_down$;
$rh_src_src_d2$);
SELECT pg_temp.ctx_set('src_d1', $rh_src_src_d1$-- 30번 묶음 M1 되돌리기: 원천 분류 'coupon' 을 빼고 쿠폰 설정 쓰기 막기 정책 2개를 없앤다(supabase/migrations/20261230100000_coupon_existing_ddl_1.sql 의 반대, 계획 8-3).
-- 되돌리기 순서(계획 8-3): ① redeemEnabled=false → ② 코드를 30번 전으로 되돌려 배포·확인 → ③ M4 down → M3 down → M2 down → M1 down(이 파일, 맨 끝).
-- 쿠폰 원천이 하나라도 있으면 멈춘다(CHECK 를 되돌릴 수 없다 — 원장은 추가 전용). 시험 쿠폰을 한 번이라도 받으면 이 파일은 영구히 막힌다(계획 8-3).
-- 잠금: M1 과 같은 순서(원천 → 설정, ACCESS EXCLUSIVE) — 새벽에만, 10초 상한.
-- 바꾸기 전에 지금 제약·정책이 이 묶음이 만든 그대로인지 확인하고, 다르면 멈춘다(29번 down 관례).
-- 이력 표(supabase_migrations.schema_migrations)의 행은 지우지 않는다(13번 down 관례).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인(잠금 없이)
DO $precheck_coupon_existing_ddl_1_down$
DECLARE
  v_key text;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text, ''coupon''::text])))' THEN
    RAISE EXCEPTION 'PRECHECK: credit_sources_source_category_check is not the bundle 30 M1 definition';
  END IF;
-- [rh30 light 사본: 정책 사전 확인 뺌]
  -- M2 down 이 먼저 돌았다: 쿠폰 표·설정 키 없음
  IF to_regclass('public.coupons') IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'PRECHECK: run M2 down (20261230101000) first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES';
  END IF;
END;
$precheck_coupon_existing_ddl_1_down$;

-- 1. 잠금(원천 → 설정, M1 과 같은 순서)
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
-- [rh30 light 사본: system_settings 잠금 뺌]

-- 2. 잠근 뒤 다시 확인: 쿠폰 원천 0건
DO $recheck_coupon_existing_ddl_1_down$
BEGIN
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES';
  END IF;
END;
$recheck_coupon_existing_ddl_1_down$;

-- 3. DDL
ALTER TABLE public.credit_sources
  DROP CONSTRAINT credit_sources_source_category_check,
  ADD CONSTRAINT credit_sources_source_category_check
    CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown']));
-- [rh30 light 사본: 정책 DROP 뺌]

-- 4. 짧은 VERIFY
DO $verify_coupon_existing_ddl_1_down$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: credit_sources_source_category_check';
  END IF;
-- [rh30 light 사본: 정책 VERIFY 뺌]
END;
$verify_coupon_existing_ddl_1_down$;
$rh_src_src_d1$);

-- ===== 계정(@test.com 시험 계정)(읽기만) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  v_n uuid;
  v_u uuid;
  v_item record;
  v_pm text;
  i integer;
BEGIN
  -- 비관리자·탈퇴 안 한 @test.com 계정. 결제·결제 시도가 없는 계정을 뒤로 둔다(대표 역할 T1 이 비결제 계정이 되지 않게).
  SELECT COALESCE(array_agg(x.id ORDER BY x.nonpay, x.created_at, x.id), '{}') INTO v_pool
    FROM (SELECT p.id, u.created_at,
                 (NOT EXISTS (SELECT 1 FROM public.payment_orders o WHERE o.user_id = p.id)
                  AND NOT EXISTS (SELECT 1 FROM public.checkout_attempts a WHERE a.user_id = p.id)) AS nonpay
            FROM public.profiles p JOIN auth.users u ON u.id = p.id
           WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE) x;
  IF cardinality(v_pool) < 2 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 2) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  FOR i IN 1 .. LEAST(cardinality(v_pool), 5) LOOP
    PERFORM pg_temp.ctx_set('T' || i, v_pool[i]::text);
  END LOOP;
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 ' || cardinality(v_pool) || '개(필요 2) 확인');
END
$rh_setup$;

-- ===== 사본: M1 light =====
-- 30번 묶음 M1 [기존 표 DDL 1]: 쿠폰 원천 분류 값 추가 + 쿠폰 설정 키 쓰기 막기 정책(계획 docs/plan-bundle30-coupon.md 4-1·4-4·8-1).
-- 바꾸는 것(추가만 — 옛 코드·옛 함수 영향 없음):
--   1. credit_sources_source_category_check 에 'coupon' 을 더한다(이름 그대로, 기존 5개 값 그대로).
--   2. system_settings 의 RESTRICTIVE 정책 2개(쿠폰 설정 키 coupon_policy·coupon_content 를 화면 세션이 직접 고치지 못하게 — 기존 12개와 같은 꼴).
--      키 행은 M2 가 넣는다. 정책을 먼저 두어 키가 생기는 순간부터 막힌다.
-- 잠금(계획 8-1): 두 표에 ACCESS EXCLUSIVE 를 거래 끝까지 쥔다 — 그동안 원장·설정 읽기가 모두 기다린다.
--   그래서 이 파일은 두 LOCK 과 세 문장만 하고, 결제가 한가한 새벽(KST 01:00~03:00, pg_cron 시각을 비켜)에 짧게 돈다.
--   잠금 순서는 원천 → 설정으로 고정한다. 결제 취소 process_payapp_cancellation(e0f752c7…)·충전 환불 자격·거절이 원천 → 설정 순서라
--   그쪽이 교착 희생자가 되지 않게 한다(희생될 수 있는 쪽은 이 파일 자신, 또는 설정을 먼저 읽고 원천에 닿는 탈퇴·환불 기한 계산·관리자 지급 — 모두 다시 하면 된다).
--   운영 deadlock_timeout 1s < lock_timeout 2s. transaction_timeout 10s 로 사고가 나도 10초 안에 풀린다(운영 PG 17.11).
-- 파일 안 순서(계획 8-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 바뀌면 안 되는 것만 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20261230100000_coupon_existing_ddl_1_down.sql(쿠폰 원천이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_coupon_existing_ddl_1$
DECLARE
  v_def text;
BEGIN
  -- 바꾸는 제약: 지금 정의가 정확히 5개 값(2026-12-02 운영)
  SELECT pg_get_constraintdef(c.oid) INTO v_def
    FROM pg_constraint c
   WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c';
  IF v_def IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'PRECHECK: credit_sources_source_category_check changed (%)', v_def;
  END IF;
  -- 만들 정책 2개가 아직 없음
  IF EXISTS (SELECT 1 FROM pg_policies p
              WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                AND p.policyname IN ('system_settings_coupon_policy_no_client_write', 'system_settings_coupon_content_no_client_write')) THEN
    RAISE EXCEPTION 'PRECHECK: coupon setting policies already exist';
  END IF;
  -- 본뜨는 기존 정책 꼴(RESTRICTIVE·UPDATE·public·USING = WITH CHECK)이 그대로 12개
  IF (SELECT count(*) FROM pg_policies p
       WHERE p.schemaname = 'public' AND p.tablename = 'system_settings' AND p.policyname LIKE 'system\_settings\_%\_no\_client\_write'
         AND p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[] AND p.qual = p.with_check) <> 12 THEN
    RAISE EXCEPTION 'PRECHECK: existing system_settings no_client_write policies changed';
  END IF;
  -- 다음 파일(M2) 전: 쿠폰 설정 키·쿠폰 표 없음
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'PRECHECK: coupon setting keys already exist';
  END IF;
  IF to_regclass('public.coupons') IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: coupon tables already exist (M2 applied?)';
  END IF;
END;
$precheck_coupon_existing_ddl_1$;

-- 1. 잠금(원천 → 설정, 계획 8-1 교착 분석) -------------------------------------------------------------------------
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
-- [rh30 light 사본: system_settings 잠금 뺌]

-- 2. 잠근 뒤 다시 확인(사전 확인과 LOCK 사이에 바뀌었을 수 있는 값만) ---------------------------------------------------
DO $recheck_coupon_existing_ddl_1$
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c')
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text])))' THEN
    RAISE EXCEPTION 'RECHECK: credit_sources_source_category_check changed';
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'RECHECK: coupon credit sources already exist';
  END IF;
END;
$recheck_coupon_existing_ddl_1$;

-- 3. DDL ---------------------------------------------------------------------------------------------------------
-- 3-1. 분류 CHECK(이미 ACCESS EXCLUSIVE 를 쥐었으므로 NOT VALID 로 나누지 않고 바로 — 운영 46행 검사는 밀리초)
ALTER TABLE public.credit_sources
  DROP CONSTRAINT credit_sources_source_category_check,
  ADD CONSTRAINT credit_sources_source_category_check
    CHECK (source_category = ANY (ARRAY['plan_purchase', 'admin_grant', 'system_refund', 'bonus', 'legacy_unknown', 'coupon']));

-- [rh30 light 사본: 정책 2개 만들기 뺌]

-- 4. 짧은 VERIFY(이 파일이 바꾼 제약·정책만) ---------------------------------------------------------------------------
DO $verify_coupon_existing_ddl_1$
DECLARE
  v_key text;
BEGIN
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c
       WHERE c.conrelid = 'public.credit_sources'::regclass AND c.conname = 'credit_sources_source_category_check' AND c.contype = 'c' AND c.convalidated)
     IS DISTINCT FROM 'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text, ''coupon''::text])))' THEN
    RAISE EXCEPTION 'VERIFY: credit_sources_source_category_check';
  END IF;
-- [rh30 light 사본: 정책 VERIFY 뺌]
END;
$verify_coupon_existing_ddl_1$;


-- ===== 사본: M2 light =====
-- 30번 묶음 M2: 쿠폰 핵심 — 새 표 9개·트리거·RLS·권한, 설정 2키, 도우미·쿠폰 함수, 관리자 권한 이름 4개(계획 docs/plan-bundle30-coupon.md 4-2~4-5·5-0~5-10·8-1).
-- 기존 표는 강하게 잠그지 않는다(계획 8-1 잠금 표): system_settings 에 키 2개 INSERT(ROW EXCLUSIVE)뿐이고, profiles·credit_sources 를 참조하는
--   FK 2개는 새벽 파일 M4 에서 붙인다(여기서 만들면 참조되는 표에 SHARE ROW EXCLUSIVE 가 걸려 M2 거래 내내 크레딧 쓰기가 멈춘다).
-- 재정의하는 기존 함수: replace_admin_permission_grants(28번 정의 aa41cfbf… 그대로, 이름 목록에 coupons.* 4개만 더함 — 2026-12-03 대표 답 Q7 로
--   coupons.limits.manage 포함). 서명·SECURITY DEFINER·search_path·실행 권한은 그대로(CREATE OR REPLACE 는 권한을 남긴다 — VERIFY 가 대조).
-- 2026-12-03 대표 답(계획 1-2): Q5 — 가져간 계정(로그인 ID 자동 기록, 고칠 수 없음)과 따로 '담당(배정)'(관리자 계정 또는 이름)을 두고 바꿀 수 있다
--   (set_coupon_distribution_assignee, 이력 표 coupon_distribution_assignments). 배정은 기록·표시용 — 다시 보기·배포 취소·하루 상한은 실행자 기준.
--   Q7 — 상한 설정 coupon_policy 는 대표 또는 coupons.limits.manage 를 받은 직원이 바꾸고, 직원이 바꾸면 같은 거래에서 대표 알림(admin_events).
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다(계약 시험이 이 글로 지문을 다시 잰다 — tests/bundle30-coupon-db-contract.test.mjs).
--   본문에는 [30번] 같은 표시 주석을 넣지 않는다(넣으면 지문이 VERIFY 값과 달라진다).
-- 잠금 순서(모든 쿠폰 함수 공통, 계획 5-0): 설정 행 FOR SHARE → advisory(받기 30001·직원 하루 총량 30002) → 쿠폰 행 → 번호 행 → profiles → 원천(id 순).
--   담당 배정 변경은 배포 행 하나만, 상한 설정은 설정 행 하나만 잠근다.
-- 되돌리기: supabase/rollback/20261230101000_coupon_core_down.sql(쿠폰 지급이 하나라도 있으면 멈춘다).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_coupon_core$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-03 운영)}
  v_fn text[][] := ARRAY[
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9']
  ];
  -- 그대로여야 하는 함수(계획 6-1 표 14개·그 아래 목록·5-0 잠금 순서 (나)·8-2 — 2026-12-03 운영 pg_get_functiondef md5)
  v_same text[][] := ARRAY[
    ARRAY['public.add_withdrawn_member_event(uuid,uuid,text,uuid,jsonb)', 'af7f372c04cc9669473aecc6551f64f8'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.anonymize_member(uuid,uuid,text,uuid,integer,text,boolean,text,text,boolean,boolean)', '1346d870d3623abae580a011b0484339'],
    ARRAY['public.apply_payapp_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', '1859412411fc132dacfae4ca7a89eba4'],
    ARRAY['public.approve_market_partial_refund(uuid,uuid,text,integer)', '222c7849cfe61fbc81328c75be6a1f27'],
    ARRAY['public.approve_market_refund(uuid,uuid,text,integer)', '5039e98d8060a72f40b93e5f4db00417'],
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.claim_point_charge_refund(uuid,uuid,text)', 'd2ff0d91837f27466e471437ab2cdb26'],
    ARRAY['public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)', 'cb3000ac1d369700ba46b23dd97e56a3'],
    ARRAY['public.consume_credits(uuid,integer,text,uuid,text)', '2c2398857d424d5522462517e26479c0'],
    ARRAY['public.credit_source_paid_root(uuid)', '8e2c5a70f1892764039711586ae74a4d'],
    ARRAY['public.credit_source_reissued_descendants(uuid)', '164afc1ffe5c0d643efefa39fd3d9bcf'],
    ARRAY['public.finalize_kakaopay_payment(uuid,text,text,text,text,text,timestamp with time zone)', 'b5497ec79687ae3a17bf935bd256d378'],
    ARRAY['public.finalize_point_charge_refund(uuid,text,timestamp with time zone,text)', '1503dbe6cde53241b7ab2e2ed17be814'],
    ARRAY['public.get_credit_balance_snapshot(uuid)', '1c30e49ad8edb7b767af6356bda2ef8d'],
    ARRAY['public.get_manual_refund_recovery_preview(uuid)', '800850daa6d214a8a158dc0d388009ed'],
    ARRAY['public.get_point_charge_refund_eligibility(uuid,uuid)', '60fc28afe44e7be776c189265e87b6ec'],
    ARRAY['public.grant_admin_credits(uuid,uuid,integer,text,text,jsonb,text)', 'dc251535d674a072f1b36ab3d78a864d'],
    ARRAY['public.guard_market_refund_reissued_sources_mutation()', '81e1a184e3d0f10bbf3b9b265f63ce17'],
    ARRAY['public.guard_withdrawn_member_credit_source()', '9c10c43fe111bc071f1132909b516ea4'],
    ARRAY['public.keep_admin_owner()', 'e068422354e723d0b0b6eecca4ae32c3'],
    ARRAY['public.market_refund_allocate(uuid,integer,uuid[])', '5987e703f9e4be0410f44a97e0cff826'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_refund_settle(uuid,uuid,jsonb,text)', '7682e64882413f0d31a943e3c515a492'],
    ARRAY['public.member_active_suspension(uuid)', '6bde586e0c73985d825ac5aa1b7b27e6'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.member_withdrawal_facts(uuid,boolean)', '5515bae5fb739403517db0a5c44bf0a7'],
    ARRAY['public.payapp_fulfill_order_internal(uuid,timestamp with time zone)', '657bbb07ae4b250a2697f21e2aa805e9'],
    ARRAY['public.point_charge_cash_value(uuid,integer)', '0210c97c6f230c2b57e7ce000f8edf67'],
    ARRAY['public.point_charge_hold_reissued(uuid,uuid)', '8862296d46f9d774e1fad5baa4bdc52c'],
    ARRAY['public.point_charge_refund_days()', '7ab4d40c1634ade20de86517fa13cd40'],
    ARRAY['public.point_charge_refund_deadline(timestamp with time zone,integer)', 'a9756c29bf0bf6c5e819896715dcfcd0'],
    ARRAY['public.process_payapp_cancellation(uuid)', 'e0f752c7759626790a2afb86eab6aee6'],
    ARRAY['public.quarantine_external_provider_cancellation(uuid,text,timestamp with time zone,text)', '1836e0a7859ff7e49bd3af0693655a30'],
    ARRAY['public.quarantine_kakaopay_partial_cancellation(uuid,text,integer)', '2907ff25ef4f84f3507713363528f09f'],
    ARRAY['public.quarantine_payapp_partial_cancellation(uuid)', '1b5587b64788d8b7ac8be0c5d5fcd2be'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77'],
    ARRAY['public.refund_credits(uuid,integer,text,uuid,text,jsonb,integer)', 'bdfb58486f758ba173fae2691b0f4385'],
    ARRAY['public.reject_point_charge_refund(uuid,uuid,text,boolean,text)', '054283a578d4f96e61a4a30a1462e892'],
    ARRAY['public.report_credit_usage_value(timestamp with time zone,timestamp with time zone)', '7c756ce16be85b5e869be58798636e6b'],
    ARRAY['public.request_point_charge_refund(uuid,uuid,text)', 'c73ccb6ce327baa49ff8d327150ee32f'],
    ARRAY['public.resolve_payment_order_review(uuid,text,uuid,text,text,timestamp with time zone,text)', 'cbe116d85e140991d5993b5563296b37'],
    ARRAY['public.retry_payapp_fulfillment(uuid)', '93cde859327328f598e71059dcc04e6d'],
    ARRAY['public.revoke_admin_credits(uuid,uuid,integer,text,text)', '8c1f5e5e316c18b48556c18ca9bad86f'],
    ARRAY['public.settle_market_refund_by_owner(uuid,uuid,jsonb,text,integer)', '2ac88461650e13da79673e362ba0e677']
  ];
  -- 그대로여야 하는 제약 정의(M1 적용 뒤)
  v_con text[][] := ARRAY[
    ARRAY['public.credit_sources', 'credit_sources_source_category_check',
          'CHECK ((source_category = ANY (ARRAY[''plan_purchase''::text, ''admin_grant''::text, ''system_refund''::text, ''bonus''::text, ''legacy_unknown''::text, ''coupon''::text])))'],
    ARRAY['public.credit_sources', 'credit_sources_status_check',
          'CHECK ((status = ANY (ARRAY[''active''::text, ''pending_refund''::text, ''refunded''::text])))'],
    ARRAY['public.credit_transactions', 'credit_transactions_type_check',
          'CHECK ((type = ANY (ARRAY[''purchase''::text, ''consume''::text, ''refund''::text, ''admin_grant''::text, ''bonus''::text, ''withdrawal_forfeit''::text])))'],
    ARRAY['public.admin_events', 'admin_events_severity_check',
          'CHECK ((severity = ANY (ARRAY[''info''::text, ''warning''::text, ''critical''::text])))'],
    ARRAY['public.admin_events', 'admin_events_delivery_check',
          'CHECK ((delivery = ANY (ARRAY[''full''::text, ''screen''::text])))'],
    ARRAY['public.admin_events', 'admin_events_dedupe_key_key', 'UNIQUE (dedupe_key)']
  ];
  -- 새 함수 이름(같은 이름의 다른 서명까지 없어야 한다 — to_regprocedure 는 정확한 서명만 본다)
  v_new_fn text[] := ARRAY[
    'coupon_normalize_code', 'coupon_generate_code', 'coupon_policy_valid', 'coupon_policy_value', 'coupon_revoke_batch_size',
    'coupon_content_value', 'coupon_content_valid', 'coupon_ledger_description', 'coupon_actor_allowed', 'coupon_actor_is_owner',
    'coupon_record_attempt', 'coupon_insert_codes', 'coupon_create_existing', 'coupon_take_existing', 'coupon_revoke_existing',
    'guard_coupon_code_mutation', 'guard_coupon_distribution_mutation', 'guard_coupon_redemption_mutation', 'guard_coupon_append_only',
    'create_coupon', 'generate_coupon_codes', 'take_coupon_codes', 'set_coupon_distribution_assignee', 'cancel_coupon_code_distribution',
    'reveal_taken_coupon_codes', 'redeem_coupon', 'set_coupon_status', 'revoke_coupon_credits', 'set_coupon_policy', 'save_coupon_content',
    'get_coupon_detail', 'list_coupon_distributions', 'list_coupon_codes', 'preview_coupon_revoke',
    'credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split'
  ];
  v_new_table text[] := ARRAY['coupons', 'coupon_codes', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments',
    'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts'];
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
      RAISE EXCEPTION 'PRECHECK: constraint % changed (%)', v_con[i][2], v_def;
    END IF;
  END LOOP;
  -- credit_sources 를 참조하는 FK 6개의 ON DELETE 규칙(계획 2-6·4-2 ⑧ — 새 표의 원천 참조가 SET NULL 이거나 FK 없음이어야 하는 근거)
  IF (SELECT string_agg(r.relname || ':' || c.confdeltype::text, ',' ORDER BY r.relname)
        FROM pg_constraint c JOIN pg_class r ON r.oid = c.conrelid
       WHERE c.confrelid = 'public.credit_sources'::regclass AND c.contype = 'f')
     IS DISTINCT FROM 'credit_consumption:c,credit_transactions:n,market_refund_reissued_sources:c,payment_history:n,payment_orders:r,refund_requests:c' THEN
    RAISE EXCEPTION 'PRECHECK: foreign keys to credit_sources changed';
  END IF;
-- [rh30 light 사본: M1 정책 2개 있음 확인 뺌]
  -- 없어야 하는 것: 새 표·새 함수(이름별)·설정 키·쿠폰 원천·쿠폰 권한 행·직원 변경 알림 행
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
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')) THEN
    RAISE EXCEPTION 'PRECHECK: coupon setting keys already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.source_category = 'coupon') THEN
    RAISE EXCEPTION 'PRECHECK: coupon credit sources already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.admin_permission_grants g WHERE g.permission LIKE 'coupons.%') THEN
    RAISE EXCEPTION 'PRECHECK: coupons.* permission rows already exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.admin_events e WHERE e.kind = 'coupon_policy_changed') THEN
    RAISE EXCEPTION 'PRECHECK: coupon_policy_changed admin events already exist';
  END IF;
  -- 쓰는 기존 객체의 모양: pgcrypto(extensions 스키마), admin_events 열·트리거, profiles·탈퇴 요청 열
  IF NOT EXISTS (SELECT 1 FROM pg_extension e WHERE e.extname = 'pgcrypto' AND e.extnamespace = 'extensions'::regnamespace)
     OR to_regprocedure('extensions.gen_random_bytes(integer)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: pgcrypto gen_random_bytes not in schema extensions';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND c.table_name = 'admin_events'
         AND c.column_name IN ('kind', 'severity', 'title', 'body', 'link', 'ref_table', 'ref_id', 'required_permission', 'delivery', 'dedupe_key')) <> 10
     OR (SELECT c.is_nullable FROM information_schema.columns c
          WHERE c.table_schema = 'public' AND c.table_name = 'admin_events' AND c.column_name = 'required_permission') <> 'NO'
     OR (SELECT c.column_default FROM information_schema.columns c
          WHERE c.table_schema = 'public' AND c.table_name = 'admin_events' AND c.column_name = 'delivery') IS DISTINCT FROM '''full''::text' THEN
    RAISE EXCEPTION 'PRECHECK: admin_events columns changed';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.admin_events'::regclass AND t.tgname = 'prevent_admin_event_mutation' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'PRECHECK: admin_events mutation guard missing';
  END IF;
  IF (SELECT count(*) FROM information_schema.columns c
       WHERE c.table_schema = 'public' AND c.table_name = 'profiles' AND c.column_name IN ('is_admin', 'admin_role', 'withdrawn_at', 'email', 'credits')) <> 5
     OR (SELECT count(*) FROM information_schema.columns c
          WHERE c.table_schema = 'public' AND c.table_name = 'member_withdrawal_requests' AND c.column_name IN ('user_id', 'status')) <> 2 THEN
    RAISE EXCEPTION 'PRECHECK: profiles or member_withdrawal_requests columns changed';
  END IF;
END;
$precheck_coupon_core$;

-- 1. 새 표(만드는 순서 — 계획 4-2 ⑧ 아래) ------------------------------------------------------------------------------
-- ① 쿠폰 1개
CREATE TABLE public.coupons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind text NOT NULL CONSTRAINT coupons_kind_check CHECK (kind IN ('shared', 'single_use')),
  name text NOT NULL CONSTRAINT coupons_name_check CHECK (char_length(name) BETWEEN 1 AND 60 AND name = btrim(name) AND name !~ '[[:cntrl:]]'),
  credits_per_redemption integer NOT NULL CONSTRAINT coupons_credits_check CHECK (credits_per_redemption > 0),
  max_redemptions integer NOT NULL CONSTRAINT coupons_max_redemptions_check CHECK (max_redemptions >= 0),
  validity_days integer NOT NULL CONSTRAINT coupons_validity_days_check CHECK (validity_days BETWEEN 1 AND 300),
  one_per_member boolean NOT NULL DEFAULT true,
  redeem_starts_at timestamptz NOT NULL DEFAULT now(),
  redeem_ends_at timestamptz,
  status text NOT NULL DEFAULT 'active' CONSTRAINT coupons_status_check CHECK (status IN ('active', 'paused', 'ended')),
  redeemed_count integer NOT NULL DEFAULT 0,
  redeemed_credits bigint NOT NULL DEFAULT 0 CONSTRAINT coupons_redeemed_credits_check CHECK (redeemed_credits >= 0),
  revoked_credits bigint NOT NULL DEFAULT 0 CONSTRAINT coupons_revoked_credits_check CHECK (revoked_credits >= 0),
  created_by uuid NOT NULL,
  created_by_login text NOT NULL,
  create_operation_key text NOT NULL CONSTRAINT coupons_create_operation_key_key UNIQUE
    CONSTRAINT coupons_create_operation_key_check CHECK (char_length(create_operation_key) BETWEEN 1 AND 120),
  status_changed_at timestamptz,
  status_changed_by uuid,
  status_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT coupons_one_per_member_check CHECK (kind = 'single_use' OR one_per_member),
  CONSTRAINT coupons_period_check CHECK (redeem_ends_at IS NULL OR redeem_ends_at > redeem_starts_at),
  CONSTRAINT coupons_redeemed_count_check CHECK (redeemed_count >= 0 AND redeemed_count <= max_redemptions),
  CONSTRAINT coupons_total_check CHECK (credits_per_redemption::bigint * max_redemptions <= 2000000000),
  CONSTRAINT coupons_status_change_check CHECK ((status_changed_at IS NULL) = (status_changed_by IS NULL)
    AND (status_changed_at IS NULL) = (status_reason IS NULL))
);

-- ③ 1회용 번호 생성 묶음
CREATE TABLE public.coupon_code_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coupon_id uuid NOT NULL REFERENCES public.coupons(id),
  count integer NOT NULL CONSTRAINT coupon_code_batches_count_check CHECK (count > 0),
  created_by uuid NOT NULL,
  created_by_login text NOT NULL,
  operation_key text NOT NULL CONSTRAINT coupon_code_batches_operation_key_key UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ④ 가져감(배포) 기록 — 실행자 열은 고칠 수 없고, 담당(배정) 열만 판 번호를 올리며 바뀐다(트리거)
CREATE TABLE public.coupon_distributions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coupon_id uuid NOT NULL REFERENCES public.coupons(id),
  actor_id uuid NOT NULL,
  actor_login text NOT NULL,
  count integer NOT NULL CONSTRAINT coupon_distributions_count_check CHECK (count > 0),
  note text NOT NULL CONSTRAINT coupon_distributions_note_check CHECK (char_length(note) BETWEEN 1 AND 200 AND note = btrim(note)),
  operation_key text NOT NULL CONSTRAINT coupon_distributions_operation_key_key UNIQUE,
  audit_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  assignee_admin_id uuid,
  assignee_admin_login text,
  assignee_name text,
  assignment_revision integer NOT NULL DEFAULT 0 CONSTRAINT coupon_distributions_revision_check CHECK (assignment_revision >= 0),
  assignment_changed_at timestamptz,
  assignment_changed_by uuid,
  CONSTRAINT coupon_distributions_assignee_login_check CHECK ((assignee_admin_id IS NULL) = (assignee_admin_login IS NULL)),
  CONSTRAINT coupon_distributions_assignee_one_check CHECK (NOT (assignee_admin_id IS NOT NULL AND assignee_name IS NOT NULL)),
  CONSTRAINT coupon_distributions_assignee_name_check CHECK (assignee_name IS NULL
    OR (char_length(assignee_name) BETWEEN 1 AND 40 AND assignee_name = btrim(assignee_name) AND assignee_name !~ '[[:cntrl:]]')),
  CONSTRAINT coupon_distributions_assignment_change_check CHECK ((assignment_revision = 0) = (assignment_changed_at IS NULL)
    AND (assignment_changed_at IS NULL) = (assignment_changed_by IS NULL))
);
CREATE INDEX coupon_distributions_coupon_idx ON public.coupon_distributions (coupon_id, created_at);
CREATE INDEX coupon_distributions_assignee_idx ON public.coupon_distributions (assignee_admin_id) WHERE assignee_admin_id IS NOT NULL;

-- ④-2 담당 배정 변경 이력(추가 전용)
CREATE TABLE public.coupon_distribution_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  distribution_id uuid NOT NULL REFERENCES public.coupon_distributions(id),
  revision integer NOT NULL CONSTRAINT coupon_distribution_assignments_revision_check CHECK (revision >= 1),
  before_admin_id uuid,
  before_admin_login text,
  before_name text,
  after_admin_id uuid,
  after_admin_login text,
  after_name text,
  actor_id uuid NOT NULL,
  actor_login text NOT NULL,
  reason text CONSTRAINT coupon_distribution_assignments_reason_check CHECK (reason IS NULL OR char_length(reason) BETWEEN 1 AND 500),
  audit_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT coupon_distribution_assignments_revision_key UNIQUE (distribution_id, revision),
  CONSTRAINT coupon_distribution_assignments_before_check CHECK ((before_admin_id IS NULL) = (before_admin_login IS NULL)
    AND NOT (before_admin_id IS NOT NULL AND before_name IS NOT NULL)),
  CONSTRAINT coupon_distribution_assignments_after_check CHECK ((after_admin_id IS NULL) = (after_admin_login IS NULL)
    AND NOT (after_admin_id IS NOT NULL AND after_name IS NOT NULL))
);

-- ② 번호(서비스 키도 읽지 못한다 — 함수로만). redemption_id FK 는 수령 표를 만든 뒤 붙인다(두 표가 서로를 참조).
CREATE TABLE public.coupon_codes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coupon_id uuid NOT NULL REFERENCES public.coupons(id),
  code text NOT NULL CONSTRAINT coupon_codes_code_key UNIQUE
    CONSTRAINT coupon_codes_code_check CHECK (code ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$'),
  code_hint text NOT NULL,
  status text NOT NULL CONSTRAINT coupon_codes_status_check CHECK (status IN ('shared', 'available', 'distributed', 'redeemed', 'void')),
  batch_id uuid REFERENCES public.coupon_code_batches(id),
  distribution_id uuid REFERENCES public.coupon_distributions(id),
  distributed_by uuid,
  distributed_by_login text,
  distributed_at timestamptz,
  redeemed_at timestamptz,
  redemption_id uuid,
  voided_at timestamptz,
  voided_by uuid,
  void_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT coupon_codes_hint_check CHECK (code_hint = right(code, 4)),
  CONSTRAINT coupon_codes_state_check CHECK (CASE status
    WHEN 'shared' THEN batch_id IS NULL
      AND distribution_id IS NULL AND distributed_by IS NULL AND distributed_by_login IS NULL AND distributed_at IS NULL
      AND redeemed_at IS NULL AND redemption_id IS NULL AND voided_at IS NULL AND voided_by IS NULL AND void_reason IS NULL
    WHEN 'available' THEN batch_id IS NOT NULL
      AND distribution_id IS NULL AND distributed_by IS NULL AND distributed_by_login IS NULL AND distributed_at IS NULL
      AND redeemed_at IS NULL AND redemption_id IS NULL AND voided_at IS NULL AND voided_by IS NULL AND void_reason IS NULL
    WHEN 'distributed' THEN batch_id IS NOT NULL
      AND distribution_id IS NOT NULL AND distributed_by IS NOT NULL AND distributed_by_login IS NOT NULL AND distributed_at IS NOT NULL
      AND redeemed_at IS NULL AND redemption_id IS NULL AND voided_at IS NULL AND voided_by IS NULL AND void_reason IS NULL
    WHEN 'redeemed' THEN batch_id IS NOT NULL
      AND distribution_id IS NOT NULL AND distributed_by IS NOT NULL AND distributed_by_login IS NOT NULL AND distributed_at IS NOT NULL
      AND redeemed_at IS NOT NULL AND redemption_id IS NOT NULL AND voided_at IS NULL AND voided_by IS NULL AND void_reason IS NULL
    WHEN 'void' THEN batch_id IS NOT NULL
      AND distribution_id IS NOT NULL AND distributed_by IS NOT NULL AND distributed_by_login IS NOT NULL AND distributed_at IS NOT NULL
      AND redeemed_at IS NULL AND redemption_id IS NULL AND voided_at IS NOT NULL AND voided_by IS NOT NULL AND void_reason IS NOT NULL
    ELSE false END)
);
CREATE INDEX coupon_codes_coupon_status_idx ON public.coupon_codes (coupon_id, status);
CREATE UNIQUE INDEX coupon_codes_one_shared_idx ON public.coupon_codes (coupon_id) WHERE status = 'shared';
CREATE INDEX coupon_codes_distribution_idx ON public.coupon_codes (distribution_id) WHERE distribution_id IS NOT NULL;

-- ⑤ 사용(수령) 기록. user_id·credit_source_id 의 FK(ON DELETE SET NULL)는 M4 에서 붙인다.
CREATE TABLE public.coupon_redemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coupon_id uuid NOT NULL REFERENCES public.coupons(id),
  coupon_code_id uuid NOT NULL REFERENCES public.coupon_codes(id),
  code_hint text NOT NULL CONSTRAINT coupon_redemptions_code_hint_check CHECK (code_hint ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{4}$'),
  distribution_id uuid REFERENCES public.coupon_distributions(id),
  user_id uuid,
  credit_source_id uuid,
  credits integer NOT NULL CONSTRAINT coupon_redemptions_credits_check CHECK (credits > 0),
  expires_at timestamptz NOT NULL,
  enforce_once boolean NOT NULL,
  request_key uuid NOT NULL,
  redeemed_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  revocation_id uuid,
  revoked_credits integer,
  CONSTRAINT coupon_redemptions_revoked_check CHECK ((revoked_at IS NULL) = (revocation_id IS NULL)
    AND (revoked_at IS NULL) = (revoked_credits IS NULL) AND (revoked_credits IS NULL OR revoked_credits >= 0))
);
CREATE UNIQUE INDEX coupon_redemptions_once_idx ON public.coupon_redemptions (coupon_id, user_id) WHERE enforce_once AND user_id IS NOT NULL;
CREATE UNIQUE INDEX coupon_redemptions_request_idx ON public.coupon_redemptions (user_id, request_key) WHERE user_id IS NOT NULL;
CREATE UNIQUE INDEX coupon_redemptions_source_idx ON public.coupon_redemptions (credit_source_id) WHERE credit_source_id IS NOT NULL;
CREATE INDEX coupon_redemptions_code_idx ON public.coupon_redemptions (coupon_code_id);
CREATE INDEX coupon_redemptions_coupon_idx ON public.coupon_redemptions (coupon_id, redeemed_at);
CREATE INDEX coupon_redemptions_user_idx ON public.coupon_redemptions (user_id, coupon_id);
CREATE INDEX coupon_redemptions_distribution_idx ON public.coupon_redemptions (distribution_id) WHERE distribution_id IS NOT NULL;

ALTER TABLE public.coupon_codes
  ADD CONSTRAINT coupon_codes_redemption_id_fkey FOREIGN KEY (redemption_id) REFERENCES public.coupon_redemptions(id);

-- ⑥ 회수 작업(추가 전용)
CREATE TABLE public.coupon_revocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  coupon_id uuid NOT NULL REFERENCES public.coupons(id),
  scope text NOT NULL CONSTRAINT coupon_revocations_scope_check CHECK (scope IN ('coupon', 'redemption')),
  redemption_id uuid REFERENCES public.coupon_redemptions(id),
  actor_id uuid NOT NULL,
  actor_login text NOT NULL,
  reason text NOT NULL CONSTRAINT coupon_revocations_reason_check CHECK (char_length(reason) BETWEEN 1 AND 500),
  operation_key text NOT NULL CONSTRAINT coupon_revocations_operation_key_key UNIQUE,
  total_redemptions integer NOT NULL CONSTRAINT coupon_revocations_total_check CHECK (total_redemptions > 0),
  revoked_credits bigint NOT NULL CONSTRAINT coupon_revocations_revoked_check CHECK (revoked_credits >= 0),
  unrecoverable_credits bigint NOT NULL CONSTRAINT coupon_revocations_unrecoverable_check CHECK (unrecoverable_credits >= 0),
  expired_credits bigint NOT NULL CONSTRAINT coupon_revocations_expired_check CHECK (expired_credits >= 0),
  remaining_redemptions integer NOT NULL CONSTRAINT coupon_revocations_remaining_check CHECK (remaining_redemptions >= 0),
  audit_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT coupon_revocations_scope_target_check CHECK ((scope = 'redemption') = (redemption_id IS NOT NULL))
);
CREATE INDEX coupon_revocations_coupon_idx ON public.coupon_revocations (coupon_id, created_at);

ALTER TABLE public.coupon_redemptions
  ADD CONSTRAINT coupon_redemptions_revocation_id_fkey FOREIGN KEY (revocation_id) REFERENCES public.coupon_revocations(id);

-- 회수 항목. source_id 는 FK 없는 원천 id 스냅샷(탈퇴의 원천 삭제를 막지 않게 — 계획 4-2 ⑥).
CREATE TABLE public.coupon_revocation_items (
  revocation_id uuid NOT NULL REFERENCES public.coupon_revocations(id),
  redemption_id uuid NOT NULL REFERENCES public.coupon_redemptions(id),
  source_id uuid NOT NULL,
  source_role text NOT NULL CONSTRAINT coupon_revocation_items_role_check CHECK (source_role IN ('coupon', 'reissued')),
  was_expired boolean NOT NULL,
  revoked_credits integer NOT NULL CONSTRAINT coupon_revocation_items_revoked_check CHECK (revoked_credits >= 0),
  remaining_after integer NOT NULL CONSTRAINT coupon_revocation_items_remaining_check CHECK (remaining_after >= 0),
  PRIMARY KEY (revocation_id, source_id)
);
CREATE INDEX coupon_revocation_items_redemption_idx ON public.coupon_revocation_items (redemption_id);

-- ⑦ 회원 입력 기록(실패·제한, 추가 전용). 입력한 글자는 저장하지 않는다(남의 번호일 수 있음).
CREATE TABLE public.coupon_redeem_attempts (
  id bigserial PRIMARY KEY,
  user_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  result_code text NOT NULL,
  reason text NOT NULL CONSTRAINT coupon_redeem_attempts_reason_check CHECK (reason IN ('format', 'not_found', 'not_distributed', 'void', 'used',
    'paused', 'ended', 'not_started', 'expired_period', 'exhausted', 'already_other_code', 'rate_limited')),
  coupon_id uuid,
  counted boolean NOT NULL,
  CONSTRAINT coupon_redeem_attempts_counted_check CHECK (counted = (reason IN ('format', 'not_found', 'not_distributed', 'void', 'used', 'already_other_code')))
);
CREATE INDEX coupon_redeem_attempts_user_idx ON public.coupon_redeem_attempts (user_id, created_at);
CREATE INDEX coupon_redeem_attempts_coupon_idx ON public.coupon_redeem_attempts (coupon_id, created_at) WHERE coupon_id IS NOT NULL;

-- 2. RLS·권한(정책 없음 — 쓰기는 SECURITY DEFINER 함수만, coupon_codes 는 서비스 키도 읽지 못한다) -------------------------------
ALTER TABLE public.coupons ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_code_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_distributions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_distribution_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_redemptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_revocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_revocation_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.coupon_redeem_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.coupons, public.coupon_code_batches, public.coupon_distributions, public.coupon_distribution_assignments,
  public.coupon_codes, public.coupon_redemptions, public.coupon_revocations, public.coupon_revocation_items, public.coupon_redeem_attempts
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.coupons, public.coupon_code_batches, public.coupon_distributions, public.coupon_distribution_assignments,
  public.coupon_redemptions, public.coupon_revocations, public.coupon_revocation_items, public.coupon_redeem_attempts
  TO service_role;
-- 운영 기본 권한(pg_default_acl)이 public 시퀀스에 anon·authenticated·service_role rwU 를 주므로 시퀀스도 거둔다.
REVOKE ALL ON SEQUENCE public.coupon_redeem_attempts_id_seq FROM PUBLIC, anon, authenticated, service_role;

-- 3. 설정 2키(비밀값 없음 — 로그인 회원 누구나 읽는다. 쓰기는 M1 의 정책이 막고 함수만 고친다) --------------------------------
-- coupon_policy: 2026-12-03 대표 답 Q7 — 기본값은 계획 제안값 그대로. redeemEnabled 처음 값 false(대표가 확인 뒤 켬).
INSERT INTO public.system_settings (key, value, description) VALUES (
  'coupon_policy',
  '{"version": 1, "redeemEnabled": false, "maxCreditsPerRedemption": 10000, "maxTotalCreditsPerCoupon": 1000000, "staffDailyTotalCredits": 50000, "maxCodesPerBatch": 500, "maxTakePerAction": 100, "defaultValidityDays": 30, "maxValidityDays": 90, "failLimit": 5, "failWindowMinutes": 15, "revokeBatchSize": 500}'::jsonb,
  '쿠폰 상한·회원 입력 스위치. 바꾸는 길은 관리자 쿠폰 설정(대표 또는 coupons.limits.manage — 직원이 바꾸면 대표 알림)뿐.'
);
-- coupon_content: 회원 화면 문구 초안(계획 7-4 + 구현 기록 U1 4번 — 대표가 클라이언트와 정해 관리자 화면에서 고친다). 키 목록은 src/lib/coupon-content.ts 와 같다.
INSERT INTO public.system_settings (key, value, description) VALUES (
  'coupon_content', '{
  "revision": 1,
  "member": {
    "cardTitle": "쿠폰 등록",
    "cardDescription": "받은 쿠폰 번호를 넣으면 크레딧이 바로 들어와요. 쿠폰 크레딧은 유효기간이 있고, 유효기간이 짧은 크레딧부터 쓰여요. 현금으로 환불되지 않아요.",
    "inputLabel": "쿠폰 번호",
    "inputPlaceholder": "예: ABCD-EFGH-JKMN",
    "submitLabel": "등록",
    "success": "{쿠폰이름} 쿠폰으로 크레딧 {크레딧}개를 받았어요. {만료일}까지 쓸 수 있어요.",
    "sourceLabel": "쿠폰",
    "filterLabel": "쿠폰",
    "revokedSourceLabel": "쿠폰 / 회수",
    "revokedBadge": "회수됨",
    "refundBlocked": "쿠폰으로 받은 크레딧은 환불 대상이 아니에요."
  },
  "ledger": {
    "grantDescription": "쿠폰으로 크레딧 {크레딧}개 받음",
    "revokeDescription": "쿠폰 크레딧 {크레딧}개 회수"
  },
  "admin": {
    "withdrawnCashRefundNotice": "이 주문의 크레딧 중 쿠폰·무상으로 받은 몫은 현금 정산 대상이 아니에요. 유상(충전) 몫만 정산 금액에 넣어 주세요.",
    "withdrawnCashRefundConfirm": "쿠폰·무상 크레딧으로 산 몫은 현금 정산 대상이 아니에요 — 정산 금액에서 뺐습니다",
    "withdrawnCashRefundOriginUnknown": "크레딧 출처를 확인하지 못했어요. 쿠폰으로 산 몫이 있을 수 있어요."
  },
  "errors": {
    "COUPON_DISABLED": "지금은 쿠폰을 등록할 수 없어요. 잠시 뒤 다시 시도해 주세요.",
    "COUPON_RATE_LIMITED": "잘못된 번호를 여러 번 넣어 잠시 등록이 막혔어요. {분}분 뒤에 다시 시도해 주세요.",
    "COUPON_CODE_FORMAT": "쿠폰 번호 형식이 맞지 않아요. 받은 번호 12자리를 다시 확인해 주세요.",
    "COUPON_CODE_INVALID": "사용할 수 없는 쿠폰 번호예요. 번호를 다시 확인해 주세요.",
    "COUPON_CODE_USED": "이미 사용된 쿠폰 번호예요.",
    "COUPON_UNAVAILABLE": "지금은 사용할 수 없는 쿠폰이에요(사용 기간이 아니거나 중지된 쿠폰).",
    "COUPON_EXHAUSTED": "준비된 수량이 모두 사용된 쿠폰이에요.",
    "COUPON_ALREADY_REDEEMED": "이미 받은 쿠폰이에요.",
    "COUPON_MEMBER_NOT_ELIGIBLE": "이 계정으로는 쿠폰을 등록할 수 없어요. 고객센터로 문의해 주세요.",
    "COUPON_MEMBER_WITHDRAWAL_PENDING": "탈퇴 요청 처리 중에는 쿠폰을 등록할 수 없어요.",
    "COUPON_REQUEST_CONFLICT": "요청을 처리하지 못했어요. 화면을 새로 고친 뒤 다시 시도해 주세요."
  }
}'::jsonb,
  '쿠폰 회원 화면 문구(초안). 바꾸는 길은 관리자 쿠폰 설정의 문구 편집(coupons.manage)뿐.'
);

-- 4. 도우미(내부용 — 실행 권한은 소유자 postgres 만. 쿠폰 함수(SECURITY DEFINER)가 부른다) ------------------------------------
-- 4-1. 번호 정규화(src/lib/coupon-code.ts 와 같은 규칙 — 같은 예시 표 tests/helpers/coupon-code-examples.mjs):
--   공백(스페이스·탭·CR·LF·NBSP·전각 공백)과 하이픈 모양 글자를 지우고, ASCII 소문자만 대문자로, 30자 글자로 된 12자가 아니면 NULL.
CREATE OR REPLACE FUNCTION public.coupon_normalize_code(p_input text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_normalize_code$
  SELECT CASE WHEN v.value ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$' THEN v.value END
    FROM (SELECT translate(regexp_replace(p_input, '[ \t\r\n 　‐-—−－-]', '', 'g'),
                           'abcdefghijklmnopqrstuvwxyz', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ') AS value) v
$fn_coupon_normalize_code$;

-- 4-2. 번호 만들기: 30자 글자에서 치우침 없이(바이트 240 이상은 버림 — 240 = 30 × 8) 12자.
CREATE OR REPLACE FUNCTION public.coupon_generate_code()
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_generate_code$
DECLARE
  v_alphabet constant text := '23456789ABCDEFGHJKMNPQRSTVWXYZ';
  v_code text := '';
  v_bytes bytea;
  v_byte integer;
  i integer;
BEGIN
  WHILE char_length(v_code) < 12 LOOP
    v_bytes := extensions.gen_random_bytes(16);
    FOR i IN 0 .. 15 LOOP
      v_byte := get_byte(v_bytes, i);
      IF v_byte < 240 AND char_length(v_code) < 12 THEN
        v_code := v_code || substr(v_alphabet, (v_byte % 30) + 1, 1);
      END IF;
    END LOOP;
  END LOOP;
  RETURN v_code;
END;
$fn_coupon_generate_code$;

-- 4-3. 상한 설정 검사(계획 4-4). 설정 함수와 사용 함수가 같은 검사를 쓴다.
CREATE OR REPLACE FUNCTION public.coupon_policy_valid(p_value jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_policy_valid$
DECLARE
  v_keys constant text[] := ARRAY['version', 'redeemEnabled', 'maxCreditsPerRedemption', 'maxTotalCreditsPerCoupon', 'staffDailyTotalCredits',
    'maxCodesPerBatch', 'maxTakePerAction', 'defaultValidityDays', 'maxValidityDays', 'failLimit', 'failWindowMinutes', 'revokeBatchSize'];
  v_key text;
  v_num numeric;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN false;
  END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(p_value)) <> cardinality(v_keys) OR NOT (p_value ?& v_keys) THEN
    RETURN false;
  END IF;
  IF jsonb_typeof(p_value -> 'redeemEnabled') <> 'boolean' THEN
    RETURN false;
  END IF;
  FOREACH v_key IN ARRAY v_keys LOOP
    CONTINUE WHEN v_key = 'redeemEnabled';
    IF jsonb_typeof(p_value -> v_key) <> 'number' THEN
      RETURN false;
    END IF;
    v_num := (p_value ->> v_key)::numeric;
    IF v_num <> trunc(v_num) OR v_num < 1 OR v_num > 2147483647 THEN
      RETURN false;
    END IF;
  END LOOP;
  RETURN (p_value ->> 'defaultValidityDays')::numeric <= (p_value ->> 'maxValidityDays')::numeric
     AND (p_value ->> 'maxValidityDays')::numeric <= 300
     AND (p_value ->> 'maxValidityDays')::numeric + COALESCE(public.point_charge_refund_days(), 7) + 1 < 365
     AND (p_value ->> 'maxCreditsPerRedemption')::numeric <= (p_value ->> 'maxTotalCreditsPerCoupon')::numeric
     AND (p_value ->> 'maxTotalCreditsPerCoupon')::numeric <= 100000000
     AND (p_value ->> 'maxCodesPerBatch')::numeric <= 5000
     AND (p_value ->> 'maxTakePerAction')::numeric <= 5000
     AND (p_value ->> 'failWindowMinutes')::numeric <= 1440
     AND (p_value ->> 'revokeBatchSize')::numeric <= 2000;
END;
$fn_coupon_policy_valid$;

-- 4-4. 상한 설정 읽기 + 검사. 내보내는 함수(만들기·번호 추가·가져가기·받기)만 부른다 — 중지·회수·읽기·배포 취소·다시 보기는 부르지 않는다(계획 4-4).
CREATE OR REPLACE FUNCTION public.coupon_policy_value()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_policy_value$
DECLARE
  v_value jsonb;
BEGIN
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'coupon_policy';
  IF NOT FOUND OR NOT public.coupon_policy_valid(v_value) THEN
    RAISE EXCEPTION 'COUPON_POLICY_INVALID';
  END IF;
  RETURN v_value;
END;
$fn_coupon_policy_value$;

-- 4-5. 회수 한 회차 크기만 읽는다(불변식 검사 없음 — 유출 대응 도구가 설정 불변식에 묶이지 않게, 계획 4-4).
CREATE OR REPLACE FUNCTION public.coupon_revoke_batch_size()
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_revoke_batch_size$
DECLARE
  v_value jsonb;
  v_num numeric;
BEGIN
  SELECT s.value -> 'revokeBatchSize' INTO v_value FROM public.system_settings s WHERE s.key = 'coupon_policy';
  IF v_value IS NULL OR jsonb_typeof(v_value) <> 'number' THEN
    RAISE EXCEPTION 'COUPON_POLICY_INVALID';
  END IF;
  v_num := (v_value #>> '{}')::numeric;
  IF v_num <> trunc(v_num) OR v_num < 1 OR v_num > 2000 THEN
    RAISE EXCEPTION 'COUPON_POLICY_INVALID';
  END IF;
  RETURN v_num::integer;
END;
$fn_coupon_revoke_batch_size$;

-- 4-6. 회원 문구 읽기(없으면 NULL).
CREATE OR REPLACE FUNCTION public.coupon_content_value()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_content_value$
  SELECT s.value FROM public.system_settings s WHERE s.key = 'coupon_content'
$fn_coupon_content_value$;

-- 4-7. 회원 문구 검사(src/lib/coupon-content.ts validateCouponContent 와 같은 규칙 — 구현 기록 U1 2번).
--   맨 위 키·묶음별 키 목록이 정확히 같고, 값은 앞뒤 공백을 뺀 1~300자·제어 문자 없음, {…} 자리표시는 키별 허용표만.
CREATE OR REPLACE FUNCTION public.coupon_content_valid(p_value jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_content_valid$
DECLARE
  v_groups constant text[] := ARRAY['member', 'ledger', 'admin', 'errors'];
  v_member constant text[] := ARRAY['cardTitle', 'cardDescription', 'inputLabel', 'inputPlaceholder', 'submitLabel', 'success',
    'sourceLabel', 'filterLabel', 'revokedSourceLabel', 'revokedBadge', 'refundBlocked'];
  v_ledger constant text[] := ARRAY['grantDescription', 'revokeDescription'];
  v_admin constant text[] := ARRAY['withdrawnCashRefundNotice', 'withdrawnCashRefundConfirm', 'withdrawnCashRefundOriginUnknown'];
  v_errors constant text[] := ARRAY['COUPON_DISABLED', 'COUPON_RATE_LIMITED', 'COUPON_CODE_FORMAT', 'COUPON_CODE_INVALID', 'COUPON_CODE_USED',
    'COUPON_UNAVAILABLE', 'COUPON_EXHAUSTED', 'COUPON_ALREADY_REDEEMED', 'COUPON_MEMBER_NOT_ELIGIBLE', 'COUPON_MEMBER_WITHDRAWAL_PENDING',
    'COUPON_REQUEST_CONFLICT'];
  v_placeholders constant jsonb := '{"member.success": ["{쿠폰이름}", "{크레딧}", "{만료일}"], "ledger.grantDescription": ["{크레딧}"], "ledger.revokeDescription": ["{크레딧}"], "errors.COUPON_RATE_LIMITED": ["{분}"]}';
  v_space constant text := '[    -     　﻿]';
  v_group text;
  v_keys text[];
  v_key text;
  v_text text;
  v_trimmed text;
  v_token text;
  v_num numeric;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN false;
  END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(p_value)) <> 5 OR NOT (p_value ?& ARRAY['revision', 'member', 'ledger', 'admin', 'errors']) THEN
    RETURN false;
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' THEN
    RETURN false;
  END IF;
  v_num := (p_value ->> 'revision')::numeric;
  IF v_num <> trunc(v_num) OR v_num < 1 OR v_num > 2147483647 THEN
    RETURN false;
  END IF;
  FOREACH v_group IN ARRAY v_groups LOOP
    v_keys := CASE v_group WHEN 'member' THEN v_member WHEN 'ledger' THEN v_ledger WHEN 'admin' THEN v_admin ELSE v_errors END;
    IF jsonb_typeof(p_value -> v_group) <> 'object' THEN
      RETURN false;
    END IF;
    IF (SELECT count(*) FROM jsonb_object_keys(p_value -> v_group)) <> cardinality(v_keys) OR NOT ((p_value -> v_group) ?& v_keys) THEN
      RETURN false;
    END IF;
    FOREACH v_key IN ARRAY v_keys LOOP
      IF jsonb_typeof(p_value -> v_group -> v_key) <> 'string' THEN
        RETURN false;
      END IF;
      v_text := p_value -> v_group ->> v_key;
      v_trimmed := regexp_replace(v_text, '^' || v_space || '+|' || v_space || '+$', '', 'g');
      IF v_trimmed = '' OR char_length(v_trimmed) > 300 OR v_text ~ '[\x01-\x1f\x7f]' THEN
        RETURN false;
      END IF;
      FOR v_token IN SELECT m[1] FROM regexp_matches(v_text, '(\{[^{}]*\})', 'g') AS m LOOP
        IF NOT COALESCE((v_placeholders -> (v_group || '.' || v_key)) ? v_token, false) THEN
          RETURN false;
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
  RETURN true;
END;
$fn_coupon_content_valid$;

-- 4-8. 원장 설명(문구 ledger.* 의 {크레딧} 치환). 문구를 못 읽으면 NULL — 지급·회수는 멈추지 않는다(5회차 minor 5-6 15번).
CREATE OR REPLACE FUNCTION public.coupon_ledger_description(p_key text, p_credits integer)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_ledger_description$
  SELECT CASE WHEN jsonb_typeof(c.value -> 'ledger' -> p_key) = 'string' AND btrim(c.value -> 'ledger' ->> p_key) <> ''
              THEN replace(btrim(c.value -> 'ledger' ->> p_key), '{크레딧}', to_char(p_credits, 'FM999,999,999,990')) END
    FROM (SELECT public.coupon_content_value() AS value) c
$fn_coupon_ledger_description$;

-- 4-9. 행위자 확인(잠그지 않는다 — 선례 member_suspension_actor_allowed). 대표는 참, 직원은 그 권한과 requires(평평한 목록)가 모두 있을 때.
--   requires(계획 4-5): coupons.view → members.view, coupons.distribute·coupons.manage·coupons.limits.manage → members.view·coupons.view.
CREATE OR REPLACE FUNCTION public.coupon_actor_allowed(p_actor uuid, p_permission text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_actor_allowed$
DECLARE
  v_role text;
  v_required text[];
BEGIN
  v_required := CASE p_permission
    WHEN 'coupons.view' THEN ARRAY['coupons.view', 'members.view']
    WHEN 'coupons.distribute' THEN ARRAY['coupons.distribute', 'members.view', 'coupons.view']
    WHEN 'coupons.manage' THEN ARRAY['coupons.manage', 'members.view', 'coupons.view']
    WHEN 'coupons.limits.manage' THEN ARRAY['coupons.limits.manage', 'members.view', 'coupons.view']
  END;
  IF p_actor IS NULL OR v_required IS NULL THEN
    RETURN false;
  END IF;
  SELECT p.admin_role INTO v_role
    FROM public.profiles p
   WHERE p.id = p_actor AND p.is_admin IS TRUE AND p.withdrawn_at IS NULL;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF v_role = 'owner' THEN
    RETURN true;
  END IF;
  RETURN v_role = 'staff'
     AND (SELECT count(DISTINCT g.permission) FROM public.admin_permission_grants g
           WHERE g.user_id = p_actor AND g.permission = ANY (v_required)) = cardinality(v_required);
END;
$fn_coupon_actor_allowed$;

-- 4-10. 대표인지(지금 대표 계정 — 탈퇴하지 않은 owner).
CREATE OR REPLACE FUNCTION public.coupon_actor_is_owner(p_actor uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_actor_is_owner$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
     WHERE p.id = p_actor AND p.is_admin IS TRUE AND p.admin_role = 'owner' AND p.withdrawn_at IS NULL
  )
$fn_coupon_actor_is_owner$;

-- 4-11. 받기 실패 기록. counted 는 reason 으로 정해진다(표 CHECK 와 같은 목록 — 계획 4-2 ⑦).
CREATE OR REPLACE FUNCTION public.coupon_record_attempt(p_user_id uuid, p_result_code text, p_reason text, p_coupon_id uuid)
 RETURNS void
 LANGUAGE sql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_record_attempt$
  INSERT INTO public.coupon_redeem_attempts (user_id, result_code, reason, coupon_id, counted)
  VALUES (p_user_id, p_result_code, p_reason, p_coupon_id,
          p_reason IN ('format', 'not_found', 'not_distributed', 'void', 'used', 'already_other_code'))
$fn_coupon_record_attempt$;

-- 4-12. 번호 넣기(만들기·번호 추가가 함께 쓴다). 글자가 겹치면 다시 뽑고, 너무 많이 겹치면 멈춘다.
CREATE OR REPLACE FUNCTION public.coupon_insert_codes(p_coupon_id uuid, p_batch_id uuid, p_count integer, p_status text)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_insert_codes$
DECLARE
  v_inserted integer := 0;
  v_attempts integer := 0;
  v_code text;
  v_rows integer;
BEGIN
  WHILE v_inserted < p_count LOOP
    v_attempts := v_attempts + 1;
    IF v_attempts > p_count + 20 THEN
      RAISE EXCEPTION 'COUPON_CODE_GENERATION_FAILED';
    END IF;
    v_code := public.coupon_generate_code();
    INSERT INTO public.coupon_codes (coupon_id, code, code_hint, status, batch_id)
    VALUES (p_coupon_id, v_code, right(v_code, 4), p_status, p_batch_id)
    ON CONFLICT (code) DO NOTHING;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    v_inserted := v_inserted + v_rows;
  END LOOP;
  RETURN v_inserted;
END;
$fn_coupon_insert_codes$;

-- 4-13. 만들기 멱등: 같은 키의 쿠폰이 있으면 내용 대조(같으면 already, 다르면 충돌). 없으면 NULL.
CREATE OR REPLACE FUNCTION public.coupon_create_existing(p_operation_key text, p_actor uuid, p_kind text, p_name text, p_credits integer, p_max integer, p_validity_days integer, p_one_per_member boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_create_existing$
DECLARE
  v_coupon public.coupons%ROWTYPE;
  v_first_count integer;
BEGIN
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.create_operation_key = p_operation_key;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  SELECT b.count INTO v_first_count FROM public.coupon_code_batches b WHERE b.operation_key = 'create:' || p_operation_key;
  IF v_coupon.created_by IS DISTINCT FROM p_actor OR v_coupon.kind IS DISTINCT FROM p_kind OR v_coupon.name IS DISTINCT FROM p_name
     OR v_coupon.credits_per_redemption IS DISTINCT FROM p_credits OR v_coupon.one_per_member IS DISTINCT FROM p_one_per_member
     OR (p_validity_days IS NOT NULL AND v_coupon.validity_days IS DISTINCT FROM p_validity_days)
     OR (p_kind = 'shared' AND v_coupon.max_redemptions IS DISTINCT FROM p_max)
     OR (p_kind = 'single_use' AND v_first_count IS DISTINCT FROM p_max) THEN
    RAISE EXCEPTION 'COUPON_IDEMPOTENCY_CONFLICT';
  END IF;
  RETURN jsonb_build_object('ok', true, 'already', true, 'coupon_id', v_coupon.id);
END;
$fn_coupon_create_existing$;

-- 4-14. 가져가기 멱등: 같은 키의 배포가 있으면 행위자·쿠폰·개수·처음 담당 값 대조. 번호 원문은 돌려주지 않는다(화면은 '다시 보기'로 — 계획 5-3 2).
CREATE OR REPLACE FUNCTION public.coupon_take_existing(p_operation_key text, p_actor uuid, p_coupon_id uuid, p_count integer, p_assignee_admin_id uuid, p_assignee_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_take_existing$
DECLARE
  v_distribution public.coupon_distributions%ROWTYPE;
  v_first_admin_id uuid;
  v_first_name text;
BEGIN
  SELECT d.* INTO v_distribution FROM public.coupon_distributions d WHERE d.operation_key = p_operation_key;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF v_distribution.assignment_revision = 0 THEN
    v_first_admin_id := v_distribution.assignee_admin_id;
    v_first_name := v_distribution.assignee_name;
  ELSE
    SELECT a.before_admin_id, a.before_name INTO v_first_admin_id, v_first_name
      FROM public.coupon_distribution_assignments a
     WHERE a.distribution_id = v_distribution.id AND a.revision = 1;
  END IF;
  IF v_distribution.actor_id IS DISTINCT FROM p_actor OR v_distribution.coupon_id IS DISTINCT FROM p_coupon_id
     OR v_distribution.count IS DISTINCT FROM p_count
     OR v_first_admin_id IS DISTINCT FROM p_assignee_admin_id OR v_first_name IS DISTINCT FROM p_assignee_name THEN
    RAISE EXCEPTION 'COUPON_IDEMPOTENCY_CONFLICT';
  END IF;
  RETURN jsonb_build_object('ok', true, 'already', true, 'distribution_id', v_distribution.id, 'count', v_distribution.count);
END;
$fn_coupon_take_existing$;

-- 4-15. 회수 멱등: 같은 키의 회수가 있으면 내용 대조 뒤 저장된 결과(회원별 회수량 포함). 없으면 NULL.
CREATE OR REPLACE FUNCTION public.coupon_revoke_existing(p_operation_key text, p_actor uuid, p_coupon_id uuid, p_redemption_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_coupon_revoke_existing$
DECLARE
  v_revocation public.coupon_revocations%ROWTYPE;
BEGIN
  SELECT r.* INTO v_revocation FROM public.coupon_revocations r WHERE r.operation_key = p_operation_key;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF v_revocation.actor_id IS DISTINCT FROM p_actor OR v_revocation.coupon_id IS DISTINCT FROM p_coupon_id
     OR v_revocation.redemption_id IS DISTINCT FROM p_redemption_id THEN
    RAISE EXCEPTION 'COUPON_IDEMPOTENCY_CONFLICT';
  END IF;
  RETURN jsonb_build_object(
    'ok', true, 'already', true, 'revocation_id', v_revocation.id,
    'revoked', v_revocation.revoked_credits, 'unrecoverable', v_revocation.unrecoverable_credits, 'expired', v_revocation.expired_credits,
    'redemptions', v_revocation.total_redemptions,
    'partial', v_revocation.remaining_redemptions > 0, 'remaining', v_revocation.remaining_redemptions,
    'affected', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('userId', x.user_id, 'revoked', x.revoked) ORDER BY x.user_id)
        FROM (SELECT d.user_id, sum(d.revoked_credits) AS revoked
                FROM public.coupon_redemptions d
               WHERE d.revocation_id = v_revocation.id AND d.user_id IS NOT NULL
               GROUP BY d.user_id
              HAVING sum(d.revoked_credits) > 0) x), '[]'::jsonb));
END;
$fn_coupon_revoke_existing$;

-- 5. 트리거(추가 전용·허용된 변경만) --------------------------------------------------------------------------------
-- 5-1. 번호: 글자·쿠폰·묶음은 바꿀 수 없고, 상태는 available→distributed, distributed→redeemed·void 만. 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_coupon_code_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_coupon_code_mutation$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'COUPON_CODE_APPEND_ONLY';
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.coupon_id IS DISTINCT FROM OLD.coupon_id OR NEW.code IS DISTINCT FROM OLD.code
     OR NEW.code_hint IS DISTINCT FROM OLD.code_hint OR NEW.batch_id IS DISTINCT FROM OLD.batch_id OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'COUPON_CODE_APPEND_ONLY';
  END IF;
  IF NOT ((OLD.status = 'available' AND NEW.status = 'distributed')
       OR (OLD.status = 'distributed' AND NEW.status IN ('redeemed', 'void'))) THEN
    RAISE EXCEPTION 'COUPON_CODE_APPEND_ONLY';
  END IF;
  IF OLD.status = 'distributed'
     AND (NEW.distribution_id IS DISTINCT FROM OLD.distribution_id OR NEW.distributed_by IS DISTINCT FROM OLD.distributed_by
          OR NEW.distributed_by_login IS DISTINCT FROM OLD.distributed_by_login OR NEW.distributed_at IS DISTINCT FROM OLD.distributed_at) THEN
    RAISE EXCEPTION 'COUPON_CODE_APPEND_ONLY';
  END IF;
  RETURN NEW;
END;
$fn_guard_coupon_code_mutation$;

-- 5-2. 배포: 지우기 금지. 바꿀 수 있는 것은 담당(배정) 열뿐이고, 판 번호가 정확히 1 올라야 한다(실행자·개수·메모·키·작업 기록·시각은 그대로).
CREATE OR REPLACE FUNCTION public.guard_coupon_distribution_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_coupon_distribution_mutation$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'COUPON_DISTRIBUTION_APPEND_ONLY';
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.coupon_id IS DISTINCT FROM OLD.coupon_id
     OR NEW.actor_id IS DISTINCT FROM OLD.actor_id OR NEW.actor_login IS DISTINCT FROM OLD.actor_login
     OR NEW.count IS DISTINCT FROM OLD.count OR NEW.note IS DISTINCT FROM OLD.note
     OR NEW.operation_key IS DISTINCT FROM OLD.operation_key OR NEW.audit_id IS DISTINCT FROM OLD.audit_id
     OR NEW.created_at IS DISTINCT FROM OLD.created_at
     OR NEW.assignment_revision IS DISTINCT FROM OLD.assignment_revision + 1 THEN
    RAISE EXCEPTION 'COUPON_DISTRIBUTION_APPEND_ONLY';
  END IF;
  RETURN NEW;
END;
$fn_guard_coupon_distribution_mutation$;

-- 5-3. 수령: 지우기 금지. 바꿀 수 있는 것은 회수 열(한 번만)과 FK 의 SET NULL(user_id·credit_source_id 가 값 → NULL)뿐.
--   M4 의 FK(ON DELETE SET NULL)도 이 트리거를 거치므로 그 경우를 통과시킨다(탈퇴가 막히지 않게 — 계획 4-2 ⑤).
CREATE OR REPLACE FUNCTION public.guard_coupon_redemption_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_coupon_redemption_mutation$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'COUPON_REDEMPTION_APPEND_ONLY';
  END IF;
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.coupon_id IS DISTINCT FROM OLD.coupon_id OR NEW.coupon_code_id IS DISTINCT FROM OLD.coupon_code_id
     OR NEW.code_hint IS DISTINCT FROM OLD.code_hint OR NEW.distribution_id IS DISTINCT FROM OLD.distribution_id
     OR NEW.credits IS DISTINCT FROM OLD.credits OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
     OR NEW.enforce_once IS DISTINCT FROM OLD.enforce_once OR NEW.request_key IS DISTINCT FROM OLD.request_key
     OR NEW.redeemed_at IS DISTINCT FROM OLD.redeemed_at
     OR (NEW.user_id IS DISTINCT FROM OLD.user_id AND NEW.user_id IS NOT NULL)
     OR (NEW.credit_source_id IS DISTINCT FROM OLD.credit_source_id AND NEW.credit_source_id IS NOT NULL)
     OR (OLD.revoked_at IS NOT NULL
         AND (NEW.revoked_at IS DISTINCT FROM OLD.revoked_at OR NEW.revocation_id IS DISTINCT FROM OLD.revocation_id
              OR NEW.revoked_credits IS DISTINCT FROM OLD.revoked_credits)) THEN
    RAISE EXCEPTION 'COUPON_REDEMPTION_APPEND_ONLY';
  END IF;
  RETURN NEW;
END;
$fn_guard_coupon_redemption_mutation$;

-- 5-4. 추가 전용 표(묶음·배정 이력·회수·회수 항목·입력 기록)와 쿠폰 행 지우기 금지.
CREATE OR REPLACE FUNCTION public.guard_coupon_append_only()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_coupon_append_only$
BEGIN
  RAISE EXCEPTION 'COUPON_APPEND_ONLY %', TG_TABLE_NAME;
  RETURN NULL;
END;
$fn_guard_coupon_append_only$;

CREATE TRIGGER coupon_codes_guard BEFORE UPDATE OR DELETE ON public.coupon_codes
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_code_mutation();
CREATE TRIGGER coupon_distributions_guard BEFORE UPDATE OR DELETE ON public.coupon_distributions
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_distribution_mutation();
CREATE TRIGGER coupon_redemptions_guard BEFORE UPDATE OR DELETE ON public.coupon_redemptions
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_redemption_mutation();
CREATE TRIGGER coupons_no_delete BEFORE DELETE ON public.coupons
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();
CREATE TRIGGER coupon_code_batches_append_only BEFORE UPDATE OR DELETE ON public.coupon_code_batches
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();
CREATE TRIGGER coupon_distribution_assignments_append_only BEFORE UPDATE OR DELETE ON public.coupon_distribution_assignments
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();
CREATE TRIGGER coupon_revocations_append_only BEFORE UPDATE OR DELETE ON public.coupon_revocations
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();
CREATE TRIGGER coupon_revocation_items_append_only BEFORE UPDATE OR DELETE ON public.coupon_revocation_items
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();
CREATE TRIGGER coupon_redeem_attempts_append_only BEFORE UPDATE OR DELETE ON public.coupon_redeem_attempts
  FOR EACH ROW EXECUTE FUNCTION public.guard_coupon_append_only();

-- 6. 관리자 함수(서비스 키 RPC — 행위자 id 는 route 가 세션에서 꺼내 넣는다) --------------------------------------------------
-- 6-1. 만들기(계획 5-1). 직원의 공용 쿠폰 만들기는 직원 하루 내보내기 총량(4-4 (가)+(나))에 든다. 직원은 회원당 1번을 끌 수 없다.
CREATE OR REPLACE FUNCTION public.create_coupon(p_actor uuid, p_kind text, p_name text, p_credits integer, p_max_redemptions integer, p_code_count integer, p_validity_days integer, p_one_per_member boolean, p_redeem_starts_at timestamp with time zone, p_redeem_ends_at timestamp with time zone, p_reason text, p_operation_key text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_create_coupon$
DECLARE
  v_name text := btrim(p_name);
  v_reason text := NULLIF(btrim(p_reason), '');
  v_key text := btrim(p_operation_key);
  v_one_per_member boolean := COALESCE(p_one_per_member, true);
  v_starts timestamptz := COALESCE(p_redeem_starts_at, now());
  v_max integer;
  v_is_owner boolean;
  v_policy jsonb;
  v_validity integer;
  v_total bigint;
  v_used bigint;
  v_limit bigint;
  v_existing jsonb;
  v_actor_login text;
  v_coupon_id uuid;
  v_batch_id uuid;
BEGIN
  IF p_actor IS NULL OR p_kind IS NULL OR p_kind NOT IN ('shared', 'single_use')
     OR v_name IS NULL OR char_length(v_name) NOT BETWEEN 1 AND 60 OR v_name ~ '[[:cntrl:]]'
     OR p_credits IS NULL OR p_credits < 1
     OR (p_validity_days IS NOT NULL AND p_validity_days NOT BETWEEN 1 AND 300)
     OR (p_redeem_ends_at IS NOT NULL AND p_redeem_ends_at <= v_starts)
     OR v_reason IS NULL OR char_length(v_reason) > 500
     OR v_key IS NULL OR char_length(v_key) NOT BETWEEN 1 AND 120
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF p_kind = 'shared' THEN
    IF p_max_redemptions IS NULL OR p_max_redemptions < 1 OR p_code_count IS NOT NULL OR NOT v_one_per_member THEN
      RAISE EXCEPTION 'COUPON_INPUT_INVALID';
    END IF;
    v_max := p_max_redemptions;
  ELSE
    IF p_code_count IS NULL OR p_code_count < 1 OR p_max_redemptions IS NOT NULL THEN
      RAISE EXCEPTION 'COUPON_INPUT_INVALID';
    END IF;
    v_max := p_code_count;
  END IF;

  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  v_is_owner := public.coupon_actor_is_owner(p_actor);
  IF NOT v_is_owner AND NOT v_one_per_member THEN
    RAISE EXCEPTION 'COUPON_ONE_PER_MEMBER_OWNER_ONLY';
  END IF;

  v_existing := public.coupon_create_existing(v_key, p_actor, p_kind, v_name, p_credits, v_max, p_validity_days, v_one_per_member);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;

  PERFORM 1 FROM public.system_settings s WHERE s.key = 'coupon_policy' FOR SHARE;
  v_policy := public.coupon_policy_value();
  v_validity := COALESCE(p_validity_days, (v_policy ->> 'defaultValidityDays')::integer);
  v_total := p_credits::bigint * v_max;
  IF p_credits > (v_policy ->> 'maxCreditsPerRedemption')::bigint THEN
    RAISE EXCEPTION 'COUPON_CREDITS_OVER_LIMIT limit=%', v_policy ->> 'maxCreditsPerRedemption';
  END IF;
  IF v_total > (v_policy ->> 'maxTotalCreditsPerCoupon')::bigint THEN
    RAISE EXCEPTION 'COUPON_TOTAL_OVER_LIMIT limit=%', v_policy ->> 'maxTotalCreditsPerCoupon';
  END IF;
  IF v_validity > (v_policy ->> 'maxValidityDays')::integer THEN
    RAISE EXCEPTION 'COUPON_VALIDITY_OVER_LIMIT limit=%', v_policy ->> 'maxValidityDays';
  END IF;
  IF p_kind = 'single_use' AND p_code_count > (v_policy ->> 'maxCodesPerBatch')::integer THEN
    RAISE EXCEPTION 'COUPON_BATCH_OVER_LIMIT limit=%', v_policy ->> 'maxCodesPerBatch';
  END IF;

  IF NOT v_is_owner AND p_kind = 'shared' THEN
    PERFORM pg_advisory_xact_lock(30002, hashtext(p_actor::text));
  END IF;
  v_existing := public.coupon_create_existing(v_key, p_actor, p_kind, v_name, p_credits, v_max, p_validity_days, v_one_per_member);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;
  IF NOT v_is_owner AND p_kind = 'shared' THEN
    v_limit := (v_policy ->> 'staffDailyTotalCredits')::bigint;
    SELECT COALESCE(sum(a.amount), 0) INTO v_used
      FROM public.admin_audit_log a
     WHERE a.actor_id = p_actor
       AND ((a.action = 'coupon_create' AND a.details ->> 'kind' = 'shared') OR a.action = 'coupon_codes_take')
       AND a.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul');
    IF v_used + v_total > v_limit THEN
      RAISE EXCEPTION 'COUPON_STAFF_DAILY_LIMIT remaining=%', GREATEST(v_limit - v_used, 0);
    END IF;
  END IF;

  SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
  BEGIN
    INSERT INTO public.coupons (kind, name, credits_per_redemption, max_redemptions, validity_days, one_per_member,
                                redeem_starts_at, redeem_ends_at, created_by, created_by_login, create_operation_key)
    VALUES (p_kind, v_name, p_credits, v_max, v_validity, v_one_per_member, v_starts, p_redeem_ends_at, p_actor, v_actor_login, v_key)
    RETURNING id INTO v_coupon_id;
  EXCEPTION WHEN unique_violation THEN
    v_existing := public.coupon_create_existing(v_key, p_actor, p_kind, v_name, p_credits, v_max, p_validity_days, v_one_per_member);
    IF v_existing IS NOT NULL THEN
      RETURN v_existing;
    END IF;
    RAISE;
  END;

  IF p_kind = 'shared' THEN
    PERFORM public.coupon_insert_codes(v_coupon_id, NULL, 1, 'shared');
  ELSE
    INSERT INTO public.coupon_code_batches (coupon_id, count, created_by, created_by_login, operation_key)
    VALUES (v_coupon_id, p_code_count, p_actor, v_actor_login, 'create:' || v_key)
    RETURNING id INTO v_batch_id;
    PERFORM public.coupon_insert_codes(v_coupon_id, v_batch_id, p_code_count, 'available');
  END IF;

  PERFORM public.record_admin_audit(
    p_actor, 'coupon_create', 'coupon', v_coupon_id::text, NULL, v_total::integer, v_reason,
    jsonb_build_object('name', v_name, 'kind', p_kind, 'credits', p_credits, 'max_redemptions', v_max, 'validity_days', v_validity,
                       'code_count', p_code_count, 'one_per_member', v_one_per_member, 'redeem_starts_at', v_starts,
                       'redeem_ends_at', p_redeem_ends_at, 'batch_id', v_batch_id, 'operation_key', v_key, 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'coupon_id', v_coupon_id);
END;
$fn_create_coupon$;

-- 6-2. 1회용 번호 추가(계획 5-2). 직원 하루 총량은 세지 않는다(번호는 가져갈 때 센다) — 그래서 advisory 를 잡지 않는다.
CREATE OR REPLACE FUNCTION public.generate_coupon_codes(p_actor uuid, p_coupon_id uuid, p_count integer, p_reason text, p_operation_key text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_generate_coupon_codes$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_key text := btrim(p_operation_key);
  v_batch public.coupon_code_batches%ROWTYPE;
  v_coupon public.coupons%ROWTYPE;
  v_policy jsonb;
  v_actor_login text;
  v_batch_id uuid;
BEGIN
  IF p_actor IS NULL OR p_coupon_id IS NULL OR p_count IS NULL OR p_count < 1
     OR v_reason IS NULL OR char_length(v_reason) > 500
     OR v_key IS NULL OR char_length(v_key) NOT BETWEEN 1 AND 120 OR v_key LIKE 'create:%'
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;

  SELECT b.* INTO v_batch FROM public.coupon_code_batches b WHERE b.operation_key = v_key;
  IF FOUND THEN
    IF v_batch.coupon_id IS DISTINCT FROM p_coupon_id OR v_batch.count IS DISTINCT FROM p_count OR v_batch.created_by IS DISTINCT FROM p_actor THEN
      RAISE EXCEPTION 'COUPON_IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN jsonb_build_object('ok', true, 'already', true, 'batch_id', v_batch.id, 'count', v_batch.count);
  END IF;

  PERFORM 1 FROM public.system_settings s WHERE s.key = 'coupon_policy' FOR SHARE;
  v_policy := public.coupon_policy_value();
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;
  SELECT b.* INTO v_batch FROM public.coupon_code_batches b WHERE b.operation_key = v_key;
  IF FOUND THEN
    IF v_batch.coupon_id IS DISTINCT FROM p_coupon_id OR v_batch.count IS DISTINCT FROM p_count OR v_batch.created_by IS DISTINCT FROM p_actor THEN
      RAISE EXCEPTION 'COUPON_IDEMPOTENCY_CONFLICT';
    END IF;
    RETURN jsonb_build_object('ok', true, 'already', true, 'batch_id', v_batch.id, 'count', v_batch.count);
  END IF;
  IF v_coupon.kind <> 'single_use' THEN
    RAISE EXCEPTION 'COUPON_KIND_MISMATCH';
  END IF;
  IF v_coupon.status = 'ended' THEN
    RAISE EXCEPTION 'COUPON_ENDED';
  END IF;
  IF p_count > (v_policy ->> 'maxCodesPerBatch')::integer THEN
    RAISE EXCEPTION 'COUPON_BATCH_OVER_LIMIT limit=%', v_policy ->> 'maxCodesPerBatch';
  END IF;
  IF (v_coupon.max_redemptions::bigint + p_count) * v_coupon.credits_per_redemption > (v_policy ->> 'maxTotalCreditsPerCoupon')::bigint THEN
    RAISE EXCEPTION 'COUPON_TOTAL_OVER_LIMIT limit=%', v_policy ->> 'maxTotalCreditsPerCoupon';
  END IF;

  SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
  INSERT INTO public.coupon_code_batches (coupon_id, count, created_by, created_by_login, operation_key)
  VALUES (p_coupon_id, p_count, p_actor, v_actor_login, v_key)
  RETURNING id INTO v_batch_id;
  PERFORM public.coupon_insert_codes(p_coupon_id, v_batch_id, p_count, 'available');
  UPDATE public.coupons
     SET max_redemptions = max_redemptions + p_count, updated_at = now()
   WHERE id = p_coupon_id;

  PERFORM public.record_admin_audit(
    p_actor, 'coupon_codes_generate', 'coupon', p_coupon_id::text, NULL, (v_coupon.credits_per_redemption::bigint * p_count)::integer, v_reason,
    jsonb_build_object('name', v_coupon.name, 'batch_id', v_batch_id, 'count', p_count, 'credits_per_redemption', v_coupon.credits_per_redemption,
                       'operation_key', v_key, 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'batch_id', v_batch_id, 'count', p_count);
END;
$fn_generate_coupon_codes$;

-- 6-3. 가져가기(배포, 계획 5-3·3-7). 아직 아무도 안 가져간 번호만 고르고(SKIP LOCKED + 상태 조건), 번호 원문은 이 응답에서만 돌려준다.
--   담당(배정)은 선택 — 관리자 계정(활성 관리자) 또는 이름(1~40자) 하나. 배정은 권한·하루 상한에 끼지 않는다(실행자 기준).
CREATE OR REPLACE FUNCTION public.take_coupon_codes(p_actor uuid, p_coupon_id uuid, p_count integer, p_note text, p_assignee_admin_id uuid, p_assignee_name text, p_operation_key text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_take_coupon_codes$
DECLARE
  v_note text := btrim(p_note);
  v_key text := btrim(p_operation_key);
  v_assignee_name text := NULLIF(btrim(p_assignee_name), '');
  v_assignee_login text;
  v_assignee jsonb;
  v_is_owner boolean;
  v_policy jsonb;
  v_coupon public.coupons%ROWTYPE;
  v_existing jsonb;
  v_amount bigint;
  v_used bigint;
  v_limit bigint;
  v_ids uuid[];
  v_available integer;
  v_rows integer;
  v_actor_login text;
  v_distribution_id uuid := gen_random_uuid();
  v_audit_id uuid;
  v_codes jsonb;
BEGIN
  IF p_actor IS NULL OR p_coupon_id IS NULL OR p_count IS NULL OR p_count < 1
     OR v_note IS NULL OR char_length(v_note) NOT BETWEEN 1 AND 200 OR v_note ~ '[[:cntrl:]]'
     OR v_key IS NULL OR char_length(v_key) NOT BETWEEN 1 AND 120
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.distribute') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  IF (p_assignee_admin_id IS NOT NULL AND v_assignee_name IS NOT NULL)
     OR (v_assignee_name IS NOT NULL AND (char_length(v_assignee_name) > 40 OR v_assignee_name ~ '[[:cntrl:]]')) THEN
    RAISE EXCEPTION 'COUPON_ASSIGNEE_INVALID';
  END IF;
  IF p_assignee_admin_id IS NOT NULL THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_assignee_login
      FROM public.profiles p
     WHERE p.id = p_assignee_admin_id AND p.is_admin IS TRUE AND p.withdrawn_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'COUPON_ASSIGNEE_INVALID';
    END IF;
  END IF;
  v_is_owner := public.coupon_actor_is_owner(p_actor);

  v_existing := public.coupon_take_existing(v_key, p_actor, p_coupon_id, p_count, p_assignee_admin_id, v_assignee_name);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;

  PERFORM 1 FROM public.system_settings s WHERE s.key = 'coupon_policy' FOR SHARE;
  v_policy := public.coupon_policy_value();
  IF NOT v_is_owner THEN
    PERFORM pg_advisory_xact_lock(30002, hashtext(p_actor::text));
  END IF;
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;
  v_existing := public.coupon_take_existing(v_key, p_actor, p_coupon_id, p_count, p_assignee_admin_id, v_assignee_name);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;
  IF v_coupon.kind <> 'single_use' THEN
    RAISE EXCEPTION 'COUPON_KIND_MISMATCH';
  END IF;
  IF v_coupon.status <> 'active' OR (v_coupon.redeem_ends_at IS NOT NULL AND v_coupon.redeem_ends_at <= now()) THEN
    RAISE EXCEPTION 'COUPON_NOT_ACTIVE';
  END IF;
  IF p_count > (v_policy ->> 'maxTakePerAction')::integer THEN
    RAISE EXCEPTION 'COUPON_TAKE_OVER_LIMIT limit=%', v_policy ->> 'maxTakePerAction';
  END IF;
  v_amount := v_coupon.credits_per_redemption::bigint * p_count;
  IF NOT v_is_owner THEN
    v_limit := (v_policy ->> 'staffDailyTotalCredits')::bigint;
    SELECT COALESCE(sum(a.amount), 0) INTO v_used
      FROM public.admin_audit_log a
     WHERE a.actor_id = p_actor
       AND ((a.action = 'coupon_create' AND a.details ->> 'kind' = 'shared') OR a.action = 'coupon_codes_take')
       AND a.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul');
    IF v_used + v_amount > v_limit THEN
      RAISE EXCEPTION 'COUPON_STAFF_DAILY_LIMIT remaining=%', GREATEST(v_limit - v_used, 0);
    END IF;
  END IF;

  SELECT array_agg(x.id ORDER BY x.id) INTO v_ids
    FROM (SELECT k.id FROM public.coupon_codes k
           WHERE k.coupon_id = p_coupon_id AND k.status = 'available'
           ORDER BY k.id
           LIMIT p_count
             FOR UPDATE SKIP LOCKED) x;
  IF COALESCE(cardinality(v_ids), 0) < p_count THEN
    SELECT count(*) INTO v_available FROM public.coupon_codes k WHERE k.coupon_id = p_coupon_id AND k.status = 'available';
    RAISE EXCEPTION 'COUPON_CODES_NOT_ENOUGH available=%', v_available;
  END IF;

  SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
  v_assignee := CASE
    WHEN p_assignee_admin_id IS NOT NULL THEN jsonb_build_object('admin_id', p_assignee_admin_id, 'admin_login', v_assignee_login, 'name', NULL)
    WHEN v_assignee_name IS NOT NULL THEN jsonb_build_object('admin_id', NULL, 'admin_login', NULL, 'name', v_assignee_name)
  END;
  v_audit_id := public.record_admin_audit(
    p_actor, 'coupon_codes_take', 'coupon', p_coupon_id::text, NULL, v_amount::integer, NULL,
    jsonb_build_object('name', v_coupon.name, 'distribution_id', v_distribution_id, 'count', p_count,
                       'credits_per_redemption', v_coupon.credits_per_redemption, 'note', v_note, 'assignee', v_assignee,
                       'operation_key', v_key, 'request', p_request_meta),
    NULL);
  INSERT INTO public.coupon_distributions (id, coupon_id, actor_id, actor_login, count, note, operation_key, audit_id,
                                           assignee_admin_id, assignee_admin_login, assignee_name)
  VALUES (v_distribution_id, p_coupon_id, p_actor, v_actor_login, p_count, v_note, v_key, v_audit_id,
          p_assignee_admin_id, v_assignee_login, v_assignee_name);
  UPDATE public.coupon_codes
     SET status = 'distributed', distribution_id = v_distribution_id, distributed_by = p_actor,
         distributed_by_login = v_actor_login, distributed_at = now()
   WHERE id = ANY (v_ids) AND status = 'available';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> p_count THEN
    RAISE EXCEPTION 'COUPON_CODES_NOT_ENOUGH available=%', v_rows;
  END IF;

  SELECT jsonb_agg(jsonb_build_object('id', k.id, 'code', substr(k.code, 1, 4) || '-' || substr(k.code, 5, 4) || '-' || substr(k.code, 9, 4)) ORDER BY k.id)
    INTO v_codes
    FROM public.coupon_codes k
   WHERE k.id = ANY (v_ids);

  RETURN jsonb_build_object('ok', true, 'distribution_id', v_distribution_id, 'codes', v_codes, 'count', p_count, 'assignee', v_assignee);
END;
$fn_take_coupon_codes$;

-- 6-4. 담당 배정 변경(계획 5-3-1 — 2026-12-03 대표 답 Q5). 배포 행 하나만 잠근다. 실행자 본인(distribute)·manage·대표만.
CREATE OR REPLACE FUNCTION public.set_coupon_distribution_assignee(p_actor uuid, p_distribution_id uuid, p_expected_revision integer, p_assignee_admin_id uuid, p_assignee_name text, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_set_coupon_distribution_assignee$
DECLARE
  v_assignee_name text := NULLIF(btrim(p_assignee_name), '');
  v_reason text := NULLIF(btrim(p_reason), '');
  v_distribution public.coupon_distributions%ROWTYPE;
  v_assignee_login text;
  v_actor_login text;
  v_coupon_name text;
  v_revision integer;
  v_before jsonb;
  v_after jsonb;
  v_audit_id uuid;
BEGIN
  IF p_actor IS NULL OR p_distribution_id IS NULL OR p_expected_revision IS NULL OR p_expected_revision < 0
     OR (v_reason IS NOT NULL AND char_length(v_reason) > 500)
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF (p_assignee_admin_id IS NOT NULL AND v_assignee_name IS NOT NULL)
     OR (v_assignee_name IS NOT NULL AND (char_length(v_assignee_name) > 40 OR v_assignee_name ~ '[[:cntrl:]]')) THEN
    RAISE EXCEPTION 'COUPON_ASSIGNEE_INVALID';
  END IF;

  SELECT d.* INTO v_distribution FROM public.coupon_distributions d WHERE d.id = p_distribution_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_DISTRIBUTION_NOT_FOUND';
  END IF;
  IF NOT ((v_distribution.actor_id = p_actor AND public.coupon_actor_allowed(p_actor, 'coupons.distribute'))
          OR public.coupon_actor_allowed(p_actor, 'coupons.manage')) THEN
    RAISE EXCEPTION 'COUPON_ASSIGNMENT_FORBIDDEN';
  END IF;

  v_before := CASE
    WHEN v_distribution.assignee_admin_id IS NOT NULL THEN
      jsonb_build_object('admin_id', v_distribution.assignee_admin_id, 'admin_login', v_distribution.assignee_admin_login, 'name', NULL)
    WHEN v_distribution.assignee_name IS NOT NULL THEN
      jsonb_build_object('admin_id', NULL, 'admin_login', NULL, 'name', v_distribution.assignee_name)
  END;
  IF v_distribution.assignee_admin_id IS NOT DISTINCT FROM p_assignee_admin_id AND v_distribution.assignee_name IS NOT DISTINCT FROM v_assignee_name THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'distribution_id', v_distribution.id,
                              'revision', v_distribution.assignment_revision, 'assignee', v_before);
  END IF;
  IF v_distribution.assignment_revision <> p_expected_revision THEN
    RAISE EXCEPTION 'COUPON_ASSIGNMENT_REVISION_CONFLICT revision=%', v_distribution.assignment_revision;
  END IF;
  IF p_assignee_admin_id IS NOT NULL THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_assignee_login
      FROM public.profiles p
     WHERE p.id = p_assignee_admin_id AND p.is_admin IS TRUE AND p.withdrawn_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'COUPON_ASSIGNEE_INVALID';
    END IF;
  END IF;

  v_revision := v_distribution.assignment_revision + 1;
  v_after := CASE
    WHEN p_assignee_admin_id IS NOT NULL THEN jsonb_build_object('admin_id', p_assignee_admin_id, 'admin_login', v_assignee_login, 'name', NULL)
    WHEN v_assignee_name IS NOT NULL THEN jsonb_build_object('admin_id', NULL, 'admin_login', NULL, 'name', v_assignee_name)
  END;
  SELECT c.name INTO v_coupon_name FROM public.coupons c WHERE c.id = v_distribution.coupon_id;
  SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;

  v_audit_id := public.record_admin_audit(
    p_actor, 'coupon_distribution_assign', 'coupon', v_distribution.coupon_id::text, NULL, NULL, v_reason,
    jsonb_build_object('name', v_coupon_name, 'distribution_id', v_distribution.id, 'revision', v_revision,
                       'before', v_before, 'after', v_after, 'request', p_request_meta),
    NULL);
  INSERT INTO public.coupon_distribution_assignments (distribution_id, revision, before_admin_id, before_admin_login, before_name,
                                                      after_admin_id, after_admin_login, after_name, actor_id, actor_login, reason, audit_id)
  VALUES (v_distribution.id, v_revision, v_distribution.assignee_admin_id, v_distribution.assignee_admin_login, v_distribution.assignee_name,
          p_assignee_admin_id, v_assignee_login, v_assignee_name, p_actor, COALESCE(v_actor_login, p_actor::text), v_reason, v_audit_id);
  UPDATE public.coupon_distributions
     SET assignee_admin_id = p_assignee_admin_id, assignee_admin_login = v_assignee_login, assignee_name = v_assignee_name,
         assignment_revision = v_revision, assignment_changed_at = now(), assignment_changed_by = p_actor
   WHERE id = v_distribution.id;

  RETURN jsonb_build_object('ok', true, 'distribution_id', v_distribution.id, 'revision', v_revision, 'assignee', v_after);
END;
$fn_set_coupon_distribution_assignee$;

-- 6-5. 배포 취소 = 폐기(계획 5-4). 내가 가져간 번호는 distribute·manage, 남의 번호는 manage·대표만.
CREATE OR REPLACE FUNCTION public.cancel_coupon_code_distribution(p_actor uuid, p_code_ids uuid[], p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_cancel_coupon_code_distribution$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_can_manage boolean;
  v_coupon_ids uuid[];
  v_coupon public.coupons%ROWTYPE;
  v_code record;
  v_void_ids uuid[] := ARRAY[]::uuid[];
  v_hints text[] := ARRAY[]::text[];
  v_skipped integer := 0;
  v_rows integer;
BEGIN
  IF p_actor IS NULL OR p_code_ids IS NULL OR cardinality(p_code_ids) NOT BETWEEN 1 AND 5000 OR array_position(p_code_ids, NULL) IS NOT NULL
     OR (SELECT count(DISTINCT x) FROM unnest(p_code_ids) x) <> cardinality(p_code_ids)
     OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  v_can_manage := public.coupon_actor_allowed(p_actor, 'coupons.manage');
  IF NOT (v_can_manage OR public.coupon_actor_allowed(p_actor, 'coupons.distribute')) THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;

  SELECT array_agg(DISTINCT k.coupon_id) INTO v_coupon_ids FROM public.coupon_codes k WHERE k.id = ANY (p_code_ids);
  IF COALESCE(cardinality(v_coupon_ids), 0) <> 1
     OR (SELECT count(*) FROM public.coupon_codes k WHERE k.id = ANY (p_code_ids)) <> cardinality(p_code_ids) THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = v_coupon_ids[1] FOR UPDATE;

  FOR v_code IN
    SELECT k.id, k.status, k.distributed_by, k.void_reason, k.code_hint
      FROM public.coupon_codes k
     WHERE k.id = ANY (p_code_ids)
     ORDER BY k.id
       FOR UPDATE
  LOOP
    IF v_code.status = 'void' AND v_code.void_reason = v_reason THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;
    IF v_code.status <> 'distributed' THEN
      RAISE EXCEPTION 'COUPON_CODE_NOT_CANCELLABLE';
    END IF;
    IF v_code.distributed_by IS DISTINCT FROM p_actor AND NOT v_can_manage THEN
      RAISE EXCEPTION 'COUPON_CODE_NOT_YOURS';
    END IF;
    v_void_ids := v_void_ids || v_code.id;
    v_hints := v_hints || v_code.code_hint;
  END LOOP;

  IF cardinality(v_void_ids) = 0 THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'voided', 0, 'skipped', v_skipped);
  END IF;
  UPDATE public.coupon_codes
     SET status = 'void', voided_at = now(), voided_by = p_actor, void_reason = v_reason
   WHERE id = ANY (v_void_ids) AND status = 'distributed';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> cardinality(v_void_ids) THEN
    RAISE EXCEPTION 'COUPON_CODE_NOT_CANCELLABLE';
  END IF;
  UPDATE public.coupons
     SET max_redemptions = max_redemptions - v_rows, updated_at = now()
   WHERE id = v_coupon.id;

  PERFORM public.record_admin_audit(
    p_actor, 'coupon_codes_distribution_cancel', 'coupon', v_coupon.id::text, NULL, NULL, v_reason,
    jsonb_build_object('name', v_coupon.name, 'count', v_rows, 'code_hints', to_jsonb(v_hints), 'skipped', v_skipped, 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'voided', v_rows, 'skipped', v_skipped);
END;
$fn_cancel_coupon_code_distribution$;

-- 6-6. 내가 가져간(아직 안 쓴) 번호 다시 보기(계획 5-5). 대표도 자기가 가져간 번호만(Q17). 매번 작업 기록.
CREATE OR REPLACE FUNCTION public.reveal_taken_coupon_codes(p_actor uuid, p_coupon_id uuid, p_distribution_id uuid, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_reveal_taken_coupon_codes$
DECLARE
  v_name text;
  v_codes jsonb;
  v_count integer;
BEGIN
  IF p_actor IS NULL OR p_coupon_id IS NULL
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.distribute') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  SELECT c.name INTO v_name FROM public.coupons c WHERE c.id = p_coupon_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;

  SELECT jsonb_agg(jsonb_build_object('id', k.id, 'code', substr(k.code, 1, 4) || '-' || substr(k.code, 5, 4) || '-' || substr(k.code, 9, 4),
                                      'distributionId', k.distribution_id, 'distributedAt', k.distributed_at)
                   ORDER BY k.distributed_at, k.id),
         count(*)
    INTO v_codes, v_count
    FROM public.coupon_codes k
   WHERE k.coupon_id = p_coupon_id AND k.status = 'distributed' AND k.distributed_by = p_actor
     AND (p_distribution_id IS NULL OR k.distribution_id = p_distribution_id);

  PERFORM public.record_admin_audit(
    p_actor, 'coupon_codes_reveal', 'coupon', p_coupon_id::text, NULL, NULL, NULL,
    jsonb_build_object('name', v_name, 'distribution_id', p_distribution_id, 'count', v_count, 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'codes', COALESCE(v_codes, '[]'::jsonb), 'count', v_count);
END;
$fn_reveal_taken_coupon_codes$;

-- 6-7. 중지·재개·종료(계획 5-7). 설정을 읽지 않는다(유출 대응 도구). 대표가 마지막으로 멈춘 쿠폰은 대표만 재개(Q19).
CREATE OR REPLACE FUNCTION public.set_coupon_status(p_actor uuid, p_coupon_id uuid, p_action text, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_set_coupon_status$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_coupon public.coupons%ROWTYPE;
  v_after text;
BEGIN
  IF p_actor IS NULL OR p_coupon_id IS NULL OR p_action IS NULL OR p_action NOT IN ('pause', 'resume', 'end')
     OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;
  v_after := CASE p_action WHEN 'pause' THEN 'paused' WHEN 'resume' THEN 'active' ELSE 'ended' END;
  IF v_coupon.status = v_after THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'status', v_coupon.status);
  END IF;
  IF v_coupon.status = 'ended' THEN
    RAISE EXCEPTION 'COUPON_ENDED';
  END IF;
  IF p_action = 'resume' AND NOT public.coupon_actor_is_owner(p_actor)
     AND v_coupon.status_changed_by IS NOT NULL AND public.coupon_actor_is_owner(v_coupon.status_changed_by) THEN
    RAISE EXCEPTION 'COUPON_RESUME_OWNER_ONLY';
  END IF;

  UPDATE public.coupons
     SET status = v_after, status_changed_at = now(), status_changed_by = p_actor, status_reason = v_reason, updated_at = now()
   WHERE id = p_coupon_id;
  PERFORM public.record_admin_audit(
    p_actor, 'coupon_status_change', 'coupon', p_coupon_id::text, NULL, NULL, v_reason,
    jsonb_build_object('name', v_coupon.name, 'action', p_action, 'before', v_coupon.status, 'after', v_after, 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'status', v_after);
END;
$fn_set_coupon_status$;

-- 6-8. 지급분 회수(계획 5-8·3-5). 쿠폰 원천과 자료 환불 재지급 자손까지 남은 몫 0·status refunded. 설정 불변식은 보지 않고 회차 크기만 읽는다.
--   회원 한 명 안의 순서(계획 3-3 — 바꾸지 말 것): ⓐ 원천 UPDATE 를 모두 → ⓑ 잔액 재계산·profiles.credits → ⓒ 회수 거래 행(balance_after = ⓑ 의 최종 잔액).
--   회수 기록 행은 추가 전용이고 항목·수령 행이 그 행을 참조하므로, 기록 행·항목·수령 표시는 회원 루프 뒤에 한 번에 넣는다(구현 기록 U2).
CREATE OR REPLACE FUNCTION public.revoke_coupon_credits(p_actor uuid, p_coupon_id uuid, p_redemption_id uuid, p_reason text, p_operation_key text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_revoke_coupon_credits$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_key text := btrim(p_operation_key);
  v_existing jsonb;
  v_coupon public.coupons%ROWTYPE;
  v_batch integer;
  v_target_ids uuid[];
  v_target_users uuid[];
  v_total_targets integer;
  v_member record;
  v_redemption record;
  v_source record;
  v_profile_found boolean;
  v_now timestamptz := now();
  v_revocation_id uuid := gen_random_uuid();
  v_member_balance integer;
  v_member_revoked bigint;
  v_member_tx_sources uuid[];
  v_member_tx_amounts integer[];
  v_member_tx_redemptions uuid[];
  v_redemption_revoked integer;
  v_redemption_expired integer;
  v_take integer;
  v_expired boolean;
  v_item_redemptions uuid[] := ARRAY[]::uuid[];
  v_item_sources uuid[] := ARRAY[]::uuid[];
  v_item_roles text[] := ARRAY[]::text[];
  v_item_expired boolean[] := ARRAY[]::boolean[];
  v_item_revoked integer[] := ARRAY[]::integer[];
  v_item_remaining integer[] := ARRAY[]::integer[];
  v_done_ids uuid[] := ARRAY[]::uuid[];
  v_done_revoked integer[] := ARRAY[]::integer[];
  v_total_revoked bigint := 0;
  v_total_expired bigint := 0;
  v_total_credits bigint := 0;
  v_affected jsonb := '[]'::jsonb;
  v_actor_login text;
  v_audit_id uuid;
  i integer;
BEGIN
  IF p_actor IS NULL OR p_coupon_id IS NULL OR v_reason IS NULL OR char_length(v_reason) > 500
     OR v_key IS NULL OR char_length(v_key) NOT BETWEEN 1 AND 120
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;

  v_existing := public.coupon_revoke_existing(v_key, p_actor, p_coupon_id, p_redemption_id);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;

  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = p_coupon_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;
  v_existing := public.coupon_revoke_existing(v_key, p_actor, p_coupon_id, p_redemption_id);
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;
  IF p_redemption_id IS NULL AND v_coupon.status = 'active' THEN
    RAISE EXCEPTION 'COUPON_NOT_ACTIVE';
  END IF;
  IF p_redemption_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.coupon_redemptions r WHERE r.id = p_redemption_id AND r.coupon_id = p_coupon_id AND r.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'COUPON_REVOKE_NOT_FOUND';
  END IF;
  v_batch := public.coupon_revoke_batch_size();

  -- 대상 수령 목록(id·user_id 만, 잠그지 않음)
  SELECT count(*) INTO v_total_targets
    FROM public.coupon_redemptions r
   WHERE r.coupon_id = p_coupon_id AND r.revoked_at IS NULL AND (p_redemption_id IS NULL OR r.id = p_redemption_id);
  SELECT array_agg(t.id ORDER BY t.user_id NULLS LAST, t.id), array_agg(t.user_id ORDER BY t.user_id NULLS LAST, t.id)
    INTO v_target_ids, v_target_users
    FROM (SELECT r.id, r.user_id FROM public.coupon_redemptions r
           WHERE r.coupon_id = p_coupon_id AND r.revoked_at IS NULL AND (p_redemption_id IS NULL OR r.id = p_redemption_id)
           ORDER BY r.user_id NULLS LAST, r.id
           LIMIT v_batch) t;
  IF COALESCE(cardinality(v_target_ids), 0) = 0 THEN
    RAISE EXCEPTION 'COUPON_REVOKE_NOT_FOUND';
  END IF;

  FOR v_member IN
    SELECT t.user_id, array_agg(t.id ORDER BY t.id) AS ids
      FROM unnest(v_target_ids, v_target_users) AS t(id, user_id)
     GROUP BY t.user_id
     ORDER BY t.user_id NULLS LAST
  LOOP
    v_profile_found := false;
    IF v_member.user_id IS NOT NULL THEN
      PERFORM 1 FROM public.profiles p WHERE p.id = v_member.user_id FOR UPDATE;
      v_profile_found := FOUND;
    END IF;
    v_member_revoked := 0;
    v_member_tx_sources := ARRAY[]::uuid[];
    v_member_tx_amounts := ARRAY[]::integer[];
    v_member_tx_redemptions := ARRAY[]::uuid[];

    -- 잠근 뒤 수령 id 로 다시 읽는다(user_id 로 다시 읽지 않는다 — 그 사이 완전 삭제로 user_id 가 NULL 이 됐을 수 있다)
    FOR v_redemption IN
      SELECT r.id, r.credit_source_id, r.credits
        FROM public.coupon_redemptions r
       WHERE r.id = ANY (v_member.ids) AND r.revoked_at IS NULL
       ORDER BY r.id
    LOOP
      v_redemption_revoked := 0;
      v_redemption_expired := 0;
      v_total_credits := v_total_credits + v_redemption.credits;
      -- ⓐ 원천 없음(삭제·완전 삭제·회원 없음)이면 회수량 0 — RAISE 하지 않는다
      IF v_profile_found AND v_redemption.credit_source_id IS NOT NULL THEN
        FOR v_source IN
          SELECT s.id, s.remaining_credits, s.status, s.expires_at
            FROM public.credit_sources s
           WHERE s.user_id = v_member.user_id
             AND (s.id = v_redemption.credit_source_id
                  OR s.id IN (SELECT d.id FROM public.credit_source_reissued_descendants(v_redemption.credit_source_id) AS d(id)))
           ORDER BY s.id
             FOR UPDATE
        LOOP
          v_expired := v_source.expires_at IS NOT NULL AND v_source.expires_at <= v_now;
          v_take := CASE WHEN NOT v_expired AND v_source.status IN ('active', 'pending_refund') THEN v_source.remaining_credits ELSE 0 END;
          UPDATE public.credit_sources
             SET remaining_credits = remaining_credits - v_take, status = 'refunded', updated_at = v_now
           WHERE id = v_source.id;
          IF v_expired THEN
            v_redemption_expired := v_redemption_expired + v_source.remaining_credits;
          END IF;
          v_redemption_revoked := v_redemption_revoked + v_take;
          v_item_redemptions := v_item_redemptions || v_redemption.id;
          v_item_sources := v_item_sources || v_source.id;
          v_item_roles := v_item_roles || CASE WHEN v_source.id = v_redemption.credit_source_id THEN 'coupon' ELSE 'reissued' END;
          v_item_expired := v_item_expired || v_expired;
          v_item_revoked := v_item_revoked || v_take;
          v_item_remaining := v_item_remaining || (v_source.remaining_credits - v_take);
          IF v_take > 0 THEN
            v_member_tx_sources := v_member_tx_sources || v_source.id;
            v_member_tx_amounts := v_member_tx_amounts || v_take;
            v_member_tx_redemptions := v_member_tx_redemptions || v_redemption.id;
          END IF;
        END LOOP;
      END IF;
      v_done_ids := v_done_ids || v_redemption.id;
      v_done_revoked := v_done_revoked || v_redemption_revoked;
      v_member_revoked := v_member_revoked + v_redemption_revoked;
      v_total_expired := v_total_expired + v_redemption_expired;
    END LOOP;

    IF v_profile_found THEN
      -- ⓑ 잔액 재계산(get_credit_balance_snapshot 의 ledger 식) → profiles.credits
      SELECT COALESCE(SUM(s.remaining_credits), 0)::integer INTO v_member_balance
        FROM public.credit_sources s
       WHERE s.user_id = v_member.user_id AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > v_now);
      UPDATE public.profiles SET credits = v_member_balance WHERE id = v_member.user_id;
      -- ⓒ 회수 거래 행(그 회원의 모든 행에 같은 최종 잔액)
      FOR i IN 1 .. COALESCE(cardinality(v_member_tx_sources), 0) LOOP
        INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type, resource_id, operation_key)
        VALUES (v_member.user_id, 'refund', -v_member_tx_amounts[i], v_member_balance,
                public.coupon_ledger_description('revokeDescription', v_member_tx_amounts[i]), v_member_tx_sources[i],
                'coupon_revoke', v_member_tx_redemptions[i], 'coupon_revoke:' || v_revocation_id::text || ':' || v_member_tx_sources[i]::text);
      END LOOP;
      IF v_member_revoked > 0 THEN
        v_affected := v_affected || jsonb_build_array(jsonb_build_object('userId', v_member.user_id, 'revoked', v_member_revoked));
      END IF;
    END IF;
    v_total_revoked := v_total_revoked + v_member_revoked;
  END LOOP;

  SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
  v_audit_id := public.record_admin_audit(
    p_actor, 'coupon_revoke', 'coupon', p_coupon_id::text,
    CASE WHEN p_redemption_id IS NOT NULL THEN v_target_users[1] END,
    v_total_revoked::integer, v_reason,
    jsonb_build_object('name', v_coupon.name, 'scope', CASE WHEN p_redemption_id IS NULL THEN 'coupon' ELSE 'redemption' END,
                       'redemptions', cardinality(v_done_ids), 'revoked', v_total_revoked,
                       'unrecoverable', GREATEST(v_total_credits - v_total_revoked - v_total_expired, 0), 'expired', v_total_expired,
                       'revocation_id', v_revocation_id, 'remaining', v_total_targets - cardinality(v_done_ids),
                       'operation_key', v_key, 'request', p_request_meta),
    NULL);
  INSERT INTO public.coupon_revocations (id, coupon_id, scope, redemption_id, actor_id, actor_login, reason, operation_key,
                                         total_redemptions, revoked_credits, unrecoverable_credits, expired_credits, remaining_redemptions, audit_id)
  VALUES (v_revocation_id, p_coupon_id, CASE WHEN p_redemption_id IS NULL THEN 'coupon' ELSE 'redemption' END, p_redemption_id,
          p_actor, COALESCE(v_actor_login, p_actor::text), v_reason, v_key, cardinality(v_done_ids), v_total_revoked,
          GREATEST(v_total_credits - v_total_revoked - v_total_expired, 0), v_total_expired,
          v_total_targets - cardinality(v_done_ids), v_audit_id);
  INSERT INTO public.coupon_revocation_items (revocation_id, redemption_id, source_id, source_role, was_expired, revoked_credits, remaining_after)
  SELECT v_revocation_id, t.redemption_id, t.source_id, t.role, t.expired, t.revoked, t.remaining
    FROM unnest(v_item_redemptions, v_item_sources, v_item_roles, v_item_expired, v_item_revoked, v_item_remaining)
         AS t(redemption_id, source_id, role, expired, revoked, remaining);
  UPDATE public.coupon_redemptions r
     SET revoked_at = v_now, revocation_id = v_revocation_id, revoked_credits = t.revoked
    FROM unnest(v_done_ids, v_done_revoked) AS t(id, revoked)
   WHERE r.id = t.id AND r.revoked_at IS NULL;
  UPDATE public.coupons
     SET revoked_credits = revoked_credits + v_total_revoked, updated_at = v_now
   WHERE id = p_coupon_id;

  RETURN jsonb_build_object(
    'ok', true, 'revocation_id', v_revocation_id, 'revoked', v_total_revoked,
    'unrecoverable', GREATEST(v_total_credits - v_total_revoked - v_total_expired, 0), 'expired', v_total_expired,
    'redemptions', cardinality(v_done_ids),
    'partial', v_total_targets > cardinality(v_done_ids), 'remaining', v_total_targets - cardinality(v_done_ids),
    'affected', v_affected);
END;
$fn_revoke_coupon_credits$;

-- 6-9. 상한 설정(계획 5-9 — 2026-12-03 대표 답 Q7). 대표 또는 coupons.limits.manage 직원. 판 번호·사유 필수·작업 기록 전/후.
--   직원이 바꾸면 같은 거래에서 대표 알림(admin_events, required_permission 'owner') — 알림을 못 남기면 변경도 롤백된다.
--   선례 set_admin_credit_grant_limits(9726af99…)와 같은 꼴에 탈퇴 관리자 거부·판 번호·사유·대표 알림을 더했다.
CREATE OR REPLACE FUNCTION public.set_coupon_policy(p_actor uuid, p_expected_version integer, p_value jsonb, p_reason text, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_set_coupon_policy$
DECLARE
  v_reason text := NULLIF(btrim(p_reason), '');
  v_is_owner boolean;
  v_before jsonb;
  v_after jsonb;
  v_changed text[];
  v_changes text;
  v_actor_login text;
  v_audit_id uuid;
BEGIN
  IF p_actor IS NULL OR p_expected_version IS NULL OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR v_reason IS NULL OR char_length(v_reason) > 500
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.limits.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  v_is_owner := public.coupon_actor_is_owner(p_actor);

  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'coupon_policy' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_POLICY_INVALID';
  END IF;
  IF (v_before ->> 'version') IS DISTINCT FROM p_expected_version::text THEN
    RAISE EXCEPTION 'COUPON_POLICY_VERSION_CONFLICT version=%', v_before ->> 'version';
  END IF;
  v_after := (p_value - 'version') || jsonb_build_object('version', p_expected_version + 1);
  IF NOT public.coupon_policy_valid(v_after) THEN
    RAISE EXCEPTION 'COUPON_POLICY_INVALID';
  END IF;
  SELECT array_agg(k.key ORDER BY k.key) INTO v_changed
    FROM jsonb_object_keys(v_after) AS k(key)
   WHERE k.key <> 'version' AND (v_before -> k.key) IS DISTINCT FROM (v_after -> k.key);
  IF v_changed IS NULL THEN
    RETURN jsonb_build_object('ok', true, 'already', true, 'version', (v_before ->> 'version')::integer, 'before', v_before, 'after', v_before);
  END IF;

  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'coupon_policy';
  v_audit_id := public.record_admin_audit(
    p_actor, 'coupon_policy_update', 'system_setting', 'coupon_policy', NULL, NULL, v_reason,
    jsonb_build_object('before', v_before, 'after', v_after, 'changed_keys', to_jsonb(v_changed),
                       'actor_role', CASE WHEN v_is_owner THEN 'owner' ELSE 'staff' END, 'request', p_request_meta),
    NULL);

  IF NOT v_is_owner THEN
    SELECT COALESCE(p.email, p.id::text) INTO v_actor_login FROM public.profiles p WHERE p.id = p_actor;
    SELECT string_agg(k || ' ' || COALESCE(v_before ->> k, '-') || '→' || COALESCE(v_after ->> k, '-'), ', ' ORDER BY k)
      INTO v_changes
      FROM unnest(v_changed) AS k;
    INSERT INTO public.admin_events (kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)
    VALUES ('coupon_policy_changed', 'warning', '쿠폰 상한 설정 변경(직원)',
            format('%s: %s / 사유: %s', left(v_actor_login, 120), left(v_changes, 300), left(v_reason, 200)),
            '/admin/coupons/settings', 'system_settings', NULL, 'owner', 'coupon_policy:' || v_audit_id::text);
  END IF;

  RETURN jsonb_build_object('ok', true, 'version', p_expected_version + 1, 'before', v_before, 'after', v_after);
END;
$fn_set_coupon_policy$;

-- 6-10. 회원 문구 저장(계획 5-9 — 편집 권한은 그대로 coupons.manage). 판 번호 대조 → 검사 → 저장 → 작업 기록.
CREATE OR REPLACE FUNCTION public.save_coupon_content(p_actor uuid, p_expected_revision integer, p_value jsonb, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_coupon_content$
DECLARE
  v_before jsonb;
  v_after jsonb;
  v_changed text[];
BEGIN
  IF p_actor IS NULL OR p_expected_revision IS NULL OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'coupon_content' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_CONTENT_INVALID';
  END IF;
  IF (v_before ->> 'revision') IS DISTINCT FROM p_expected_revision::text THEN
    RAISE EXCEPTION 'COUPON_CONTENT_REVISION_CONFLICT revision=%', v_before ->> 'revision';
  END IF;
  v_after := (p_value - 'revision') || jsonb_build_object('revision', p_expected_revision + 1);
  IF NOT public.coupon_content_valid(v_after) THEN
    RAISE EXCEPTION 'COUPON_CONTENT_INVALID';
  END IF;
  SELECT array_agg(g.key || '.' || t.key ORDER BY g.key, t.key) INTO v_changed
    FROM jsonb_each(v_after - 'revision') AS g(key, value), jsonb_each_text(g.value) AS t(key, value)
   WHERE (v_before -> g.key ->> t.key) IS DISTINCT FROM t.value;

  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'coupon_content';
  PERFORM public.record_admin_audit(
    p_actor, 'coupon_content_update', 'system_setting', 'coupon_content', NULL, NULL, NULL,
    jsonb_build_object('before_revision', v_before -> 'revision', 'after_revision', v_after -> 'revision',
                       'changed_keys', COALESCE(to_jsonb(v_changed), '[]'::jsonb), 'request', p_request_meta),
    NULL);

  RETURN jsonb_build_object('ok', true, 'revision', p_expected_revision + 1);
END;
$fn_save_coupon_content$;

-- 7. 회원 받기(계획 5-6). 업무상 실패는 RAISE 하지 않고 {ok:false, code} 로 돌려주며 커밋한다(실패 기록을 남기려고 — 3-6).
CREATE OR REPLACE FUNCTION public.redeem_coupon(p_user_id uuid, p_code text, p_request_key uuid, p_request_meta jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_redeem_coupon$
DECLARE
  v_code text;
  v_existing record;
  v_profile record;
  v_policy jsonb;
  v_window interval;
  v_fail_count integer;
  v_oldest timestamptz;
  v_code_id uuid;
  v_coupon_id uuid;
  v_coupon public.coupons%ROWTYPE;
  v_code_row public.coupon_codes%ROWTYPE;
  v_owner uuid;
  v_withdrawn_at timestamptz;
  v_now timestamptz := now();
  v_redemption_id uuid;
  v_source_id uuid;
  v_expires_at timestamptz;
  v_balance integer;
  v_rows integer;
BEGIN
  IF p_user_id IS NULL OR p_request_key IS NULL
     OR (p_request_meta IS NOT NULL AND jsonb_typeof(p_request_meta) <> 'object') THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;

  -- 2. 같은 회원의 입력을 한 줄로(연타·여러 탭)
  PERFORM pg_advisory_xact_lock(30001, hashtext(p_user_id::text));
  v_code := public.coupon_normalize_code(p_code);

  -- 3. 같은 요청 재전송(성공한 수령만 요청 키로 남는다)
  SELECT r.id, r.credits, r.expires_at, r.revoked_at, c.name AS coupon_name, k.code
    INTO v_existing
    FROM public.coupon_redemptions r
    JOIN public.coupons c ON c.id = r.coupon_id
    JOIN public.coupon_codes k ON k.id = r.coupon_code_id
   WHERE r.user_id = p_user_id AND r.request_key = p_request_key;
  IF FOUND THEN
    IF v_code IS NOT DISTINCT FROM v_existing.code THEN
      SELECT COALESCE(SUM(s.remaining_credits), 0)::integer INTO v_balance
        FROM public.credit_sources s
       WHERE s.user_id = p_user_id AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > v_now);
      RETURN jsonb_build_object('ok', true, 'already', true, 'redemption_id', v_existing.id, 'couponName', v_existing.coupon_name,
                                'credits', v_existing.credits, 'expiresAt', v_existing.expires_at,
                                'revoked', v_existing.revoked_at IS NOT NULL, 'newBalance', v_balance);
    END IF;
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_REQUEST_CONFLICT');
  END IF;

  -- 4. 회원 자격(잠그지 않고 읽는다 — 세지도 기록하지도 않는다)
  SELECT p.is_admin, p.withdrawn_at INTO v_profile FROM public.profiles p WHERE p.id = p_user_id;
  IF NOT FOUND OR v_profile.is_admin IS TRUE OR v_profile.withdrawn_at IS NOT NULL
     OR public.member_active_suspension(p_user_id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_MEMBER_NOT_ELIGIBLE');
  END IF;
  -- 탈퇴 요청 대기 중이면 받지 못한다(Q18 — anonymize_member 가 요청 뒤 새 무상 원천을 MEMBER_WITHDRAW_NEW_CHARGE 로 거절하므로).
  --   문구를 따로 두려고 결과 코드를 나눴다(5회차 minor·구현 기록 U1 3번).
  IF EXISTS (SELECT 1 FROM public.member_withdrawal_requests w WHERE w.user_id = p_user_id AND w.status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_MEMBER_WITHDRAWAL_PENDING');
  END IF;

  -- 5. 설정(검사 실패도 회원에게는 COUPON_DISABLED — 세지 않음)
  BEGIN
    v_policy := public.coupon_policy_value();
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM = 'COUPON_POLICY_INVALID' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'COUPON_DISABLED');
    END IF;
    RAISE;
  END;
  IF (v_policy -> 'redeemEnabled') IS DISTINCT FROM 'true'::jsonb THEN
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_DISABLED');
  END IF;

  -- 6. 실패 제한(이때는 번호를 조회하지 않는다)
  v_window := make_interval(mins => (v_policy ->> 'failWindowMinutes')::integer);
  SELECT count(*) INTO v_fail_count
    FROM public.coupon_redeem_attempts a
   WHERE a.user_id = p_user_id AND a.counted AND a.created_at > v_now - v_window;
  IF v_fail_count >= (v_policy ->> 'failLimit')::integer THEN
    SELECT a.created_at INTO v_oldest
      FROM public.coupon_redeem_attempts a
     WHERE a.user_id = p_user_id AND a.counted AND a.created_at > v_now - v_window
     ORDER BY a.created_at, a.id
    OFFSET v_fail_count - (v_policy ->> 'failLimit')::integer
     LIMIT 1;
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_RATE_LIMITED', 'rate_limited', NULL);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_RATE_LIMITED',
                              'retryAfterMinutes', GREATEST(1, ceil(extract(epoch FROM (v_oldest + v_window - v_now)) / 60))::integer);
  END IF;

  -- 7. 형식
  IF v_code IS NULL THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_CODE_FORMAT', 'format', NULL);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_CODE_FORMAT');
  END IF;

  -- 8. 번호 조회(잠그지 않고 쿠폰 id 만)
  SELECT k.id, k.coupon_id INTO v_code_id, v_coupon_id FROM public.coupon_codes k WHERE k.code = v_code;
  IF NOT FOUND THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_CODE_INVALID', 'not_found', NULL);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_CODE_INVALID');
  END IF;

  -- 9. 쿠폰 행 → 번호 행 잠금 뒤 판정(순서: 번호 상태 → 같은 공용 번호 재입력 → 쿠폰 상태 → 소진 → 같은 쿠폰의 다른 번호)
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = v_coupon_id FOR UPDATE;
  SELECT k.* INTO v_code_row FROM public.coupon_codes k WHERE k.id = v_code_id FOR UPDATE;
  -- (a) 번호 상태
  IF v_code_row.status = 'available' THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_CODE_INVALID', 'not_distributed', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_CODE_INVALID');
  ELSIF v_code_row.status = 'void' THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_CODE_INVALID', 'void', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_CODE_INVALID');
  ELSIF v_code_row.status = 'redeemed' THEN
    SELECT r.user_id INTO v_owner FROM public.coupon_redemptions r WHERE r.id = v_code_row.redemption_id;
    IF v_owner = p_user_id THEN
      RETURN jsonb_build_object('ok', false, 'code', 'COUPON_ALREADY_REDEEMED');
    END IF;
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_CODE_USED', 'used', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_CODE_USED');
  END IF;
  -- (b) 같은 공용 번호 재입력(세지도 기록하지도 않는다)
  IF v_coupon.kind = 'shared'
     AND EXISTS (SELECT 1 FROM public.coupon_redemptions r WHERE r.coupon_id = v_coupon.id AND r.user_id = p_user_id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_ALREADY_REDEEMED');
  END IF;
  -- (c) 쿠폰 상태·사용 기간(세지 않음)
  IF v_coupon.status = 'paused' THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_UNAVAILABLE', 'paused', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_UNAVAILABLE');
  ELSIF v_coupon.status = 'ended' THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_UNAVAILABLE', 'ended', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_UNAVAILABLE');
  ELSIF v_coupon.redeem_starts_at > v_now THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_UNAVAILABLE', 'not_started', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_UNAVAILABLE');
  ELSIF v_coupon.redeem_ends_at IS NOT NULL AND v_coupon.redeem_ends_at <= v_now THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_UNAVAILABLE', 'expired_period', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_UNAVAILABLE');
  END IF;
  -- (d) 공용 소진(세지 않음)
  IF v_coupon.kind = 'shared' AND v_coupon.redeemed_count >= v_coupon.max_redemptions THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_EXHAUSTED', 'exhausted', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_EXHAUSTED');
  END IF;
  -- (e) 1회용·회원당 1번 쿠폰을 같은 쿠폰의 다른 번호로 이미 받음(센다 — 유효 번호 판별 통로를 막는다)
  IF v_coupon.kind = 'single_use' AND v_coupon.one_per_member
     AND EXISTS (SELECT 1 FROM public.coupon_redemptions r WHERE r.coupon_id = v_coupon.id AND r.user_id = p_user_id) THEN
    PERFORM public.coupon_record_attempt(p_user_id, 'COUPON_ALREADY_REDEEMED', 'already_other_code', v_coupon.id);
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_ALREADY_REDEEMED');
  END IF;

  -- 10. 회원 잠금. 자격 검사 뒤 완전 삭제·탈퇴가 커밋됐으면 지급하지 않는다(세지 않음 — 5회차 minor 5-6 10번)
  SELECT p.withdrawn_at INTO v_withdrawn_at FROM public.profiles p WHERE p.id = p_user_id FOR UPDATE;
  IF NOT FOUND OR v_withdrawn_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'COUPON_MEMBER_NOT_ELIGIBLE');
  END IF;

  -- 11. 원천(분류 coupon, 만료 반드시 — 3-2)
  v_redemption_id := gen_random_uuid();
  v_expires_at := v_now + make_interval(days => v_coupon.validity_days);
  INSERT INTO public.credit_sources (user_id, plan_id, initial_credits, remaining_credits, status, source_category, payment_order_id, expires_at)
  VALUES (p_user_id, NULL, v_coupon.credits_per_redemption, v_coupon.credits_per_redemption, 'active', 'coupon', NULL, v_expires_at)
  RETURNING id INTO v_source_id;

  -- 12. 수령 행(번호 끝 4자리·배포 id 스냅샷). 부분 UNIQUE(coupon_id, user_id) 가 같은 회원 중복의 마지막 방어.
  INSERT INTO public.coupon_redemptions (id, coupon_id, coupon_code_id, code_hint, distribution_id, user_id, credit_source_id,
                                         credits, expires_at, enforce_once, request_key)
  VALUES (v_redemption_id, v_coupon.id, v_code_row.id, v_code_row.code_hint, v_code_row.distribution_id, p_user_id, v_source_id,
          v_coupon.credits_per_redemption, v_expires_at, v_coupon.one_per_member, p_request_key);

  -- 13. 1회용 번호는 사용됨으로
  IF v_coupon.kind = 'single_use' THEN
    UPDATE public.coupon_codes
       SET status = 'redeemed', redeemed_at = v_now, redemption_id = v_redemption_id
     WHERE id = v_code_row.id AND status = 'distributed';
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
      RAISE EXCEPTION 'COUPON_CODE_STATE_CHANGED';
    END IF;
  END IF;

  -- 14. 쿠폰 카운터
  UPDATE public.coupons
     SET redeemed_count = redeemed_count + 1, redeemed_credits = redeemed_credits + v_coupon.credits_per_redemption, updated_at = v_now
   WHERE id = v_coupon.id;

  -- 15. 잔액 재계산 → profiles.credits → 거래 행
  SELECT COALESCE(SUM(s.remaining_credits), 0)::integer INTO v_balance
    FROM public.credit_sources s
   WHERE s.user_id = p_user_id AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > v_now);
  UPDATE public.profiles SET credits = v_balance WHERE id = p_user_id;
  INSERT INTO public.credit_transactions (user_id, type, amount, balance_after, description, source_id, resource_type, resource_id, operation_key)
  VALUES (p_user_id, 'purchase', v_coupon.credits_per_redemption, v_balance,
          public.coupon_ledger_description('grantDescription', v_coupon.credits_per_redemption),
          v_source_id, 'coupon_redemption', v_redemption_id, 'coupon_redeem:' || v_redemption_id::text);

  RETURN jsonb_build_object('ok', true, 'redemption_id', v_redemption_id, 'couponName', v_coupon.name,
                            'credits', v_coupon.credits_per_redemption, 'expiresAt', v_expires_at, 'newBalance', v_balance);
END;
$fn_redeem_coupon$;

-- 8. 관리자 읽기 함수(번호 표를 서비스 키가 못 읽으므로 — 계획 5-10). 설정을 읽지 않고 작업 기록도 남기지 않는다.
-- 8-1. 쿠폰 상세: 쿠폰 행 + 번호 상태별 개수 + 공용 번호(공용만) + 미배포 입력 시도 수 + 최근 24시간 실패 수 + 마지막 중지자.
CREATE OR REPLACE FUNCTION public.get_coupon_detail(p_actor uuid, p_coupon_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_get_coupon_detail$
DECLARE
  v_coupon public.coupons%ROWTYPE;
  v_shared_code text;
BEGIN
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.view') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  SELECT c.* INTO v_coupon FROM public.coupons c WHERE c.id = p_coupon_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'COUPON_NOT_FOUND';
  END IF;
  IF v_coupon.kind = 'shared' THEN
    SELECT substr(k.code, 1, 4) || '-' || substr(k.code, 5, 4) || '-' || substr(k.code, 9, 4) INTO v_shared_code
      FROM public.coupon_codes k WHERE k.coupon_id = p_coupon_id AND k.status = 'shared';
  END IF;
  RETURN jsonb_build_object(
    'coupon', to_jsonb(v_coupon),
    'sharedCode', v_shared_code,
    'codeCounts', COALESCE((SELECT jsonb_object_agg(x.status, x.n) FROM (
                     SELECT k.status, count(*) AS n FROM public.coupon_codes k WHERE k.coupon_id = p_coupon_id GROUP BY k.status) x), '{}'::jsonb),
    'notDistributedAttempts', (SELECT count(*) FROM public.coupon_redeem_attempts a WHERE a.coupon_id = p_coupon_id AND a.reason = 'not_distributed'),
    'recentFailures', (SELECT count(*) FROM public.coupon_redeem_attempts a
                        WHERE a.coupon_id = p_coupon_id AND a.counted AND a.created_at > now() - interval '24 hours'),
    'statusChangedByLogin', (SELECT p.email FROM public.profiles p WHERE p.id = v_coupon.status_changed_by),
    'statusChangedByOwner', COALESCE(public.coupon_actor_is_owner(v_coupon.status_changed_by), false));
END;
$fn_get_coupon_detail$;

-- 8-2. 배포 기록 탭: 배포 행(담당·판 번호·가져간 계정·메모) + 배포마다 사용·폐기·남은 번호 수. 번호 원문·끝 4자리는 넣지 않는다.
CREATE OR REPLACE FUNCTION public.list_coupon_distributions(p_actor uuid, p_coupon_id uuid, p_limit integer, p_offset integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_coupon_distributions$
BEGIN
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.view') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  IF p_coupon_id IS NULL OR COALESCE(p_limit, 50) NOT BETWEEN 1 AND 200 OR COALESCE(p_offset, 0) < 0 THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  RETURN jsonb_build_object(
    'total', (SELECT count(*) FROM public.coupon_distributions d WHERE d.coupon_id = p_coupon_id),
    'rows', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', d.id, 'createdAt', d.created_at, 'actorId', d.actor_id, 'actorLogin', d.actor_login, 'count', d.count, 'note', d.note,
               'assigneeAdminId', d.assignee_admin_id, 'assigneeAdminLogin', d.assignee_admin_login, 'assigneeName', d.assignee_name,
               'assignmentRevision', d.assignment_revision, 'assignmentChangedAt', d.assignment_changed_at,
               'redeemed', (SELECT count(*) FROM public.coupon_codes k WHERE k.distribution_id = d.id AND k.status = 'redeemed'),
               'voided', (SELECT count(*) FROM public.coupon_codes k WHERE k.distribution_id = d.id AND k.status = 'void'),
               'remaining', (SELECT count(*) FROM public.coupon_codes k WHERE k.distribution_id = d.id AND k.status = 'distributed'))
             ORDER BY d.created_at DESC, d.id)
        FROM (SELECT * FROM public.coupon_distributions x WHERE x.coupon_id = p_coupon_id
               ORDER BY x.created_at DESC, x.id LIMIT COALESCE(p_limit, 50) OFFSET COALESCE(p_offset, 0)) d), '[]'::jsonb));
END;
$fn_list_coupon_distributions$;

-- 8-3. 번호 목록(가림 표시용 끝 4자리·상태·담당·가져간 계정·메모·사용·폐기). p_hint 는 끝 4자리 거르기(정규화 뒤 4자가 아니면 무시 — CS, 1-3).
CREATE OR REPLACE FUNCTION public.list_coupon_codes(p_actor uuid, p_coupon_id uuid, p_status text, p_hint text, p_limit integer, p_offset integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_coupon_codes$
DECLARE
  v_hint text := upper(regexp_replace(COALESCE(p_hint, ''), '[\s-]', '', 'g'));
BEGIN
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.view') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  IF p_coupon_id IS NULL OR (p_status IS NOT NULL AND p_status NOT IN ('shared', 'available', 'distributed', 'redeemed', 'void'))
     OR COALESCE(p_limit, 50) NOT BETWEEN 1 AND 200 OR COALESCE(p_offset, 0) < 0 THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF v_hint !~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{4}$' THEN
    v_hint := NULL;
  END IF;
  RETURN jsonb_build_object(
    'total', (SELECT count(*) FROM public.coupon_codes k
               WHERE k.coupon_id = p_coupon_id AND (p_status IS NULL OR k.status = p_status) AND (v_hint IS NULL OR k.code_hint = v_hint)),
    'rows', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'id', k.id, 'codeHint', k.code_hint, 'status', k.status, 'createdAt', k.created_at,
               'distributionId', k.distribution_id, 'distributedAt', k.distributed_at, 'distributedByLogin', k.distributed_by_login,
               'note', d.note, 'assigneeAdminLogin', d.assignee_admin_login, 'assigneeName', d.assignee_name,
               'redeemedAt', k.redeemed_at, 'voidedAt', k.voided_at, 'voidReason', k.void_reason)
             ORDER BY k.created_at, k.id)
        FROM (SELECT * FROM public.coupon_codes x
               WHERE x.coupon_id = p_coupon_id AND (p_status IS NULL OR x.status = p_status) AND (v_hint IS NULL OR x.code_hint = v_hint)
               ORDER BY x.created_at, x.id LIMIT COALESCE(p_limit, 50) OFFSET COALESCE(p_offset, 0)) k
        LEFT JOIN public.coupon_distributions d ON d.id = k.distribution_id), '[]'::jsonb));
END;
$fn_list_coupon_codes$;

-- 8-4. 회수 미리보기(잠그지 않음 — 실제 회수량은 회수 함수가 잠근 뒤 다시 계산한다). 자손 함수는 운영 ACL {postgres} 라 여기서 부른다.
CREATE OR REPLACE FUNCTION public.preview_coupon_revoke(p_actor uuid, p_coupon_id uuid, p_redemption_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_preview_coupon_revoke$
DECLARE
  v_targets integer;
  v_credits bigint;
  v_coupon_left bigint;
  v_reissued_left bigint;
  v_expired bigint;
  v_batch integer;
BEGIN
  IF NOT public.coupon_actor_allowed(p_actor, 'coupons.manage') THEN
    RAISE EXCEPTION 'COUPON_ACTOR_FORBIDDEN';
  END IF;
  IF p_coupon_id IS NULL THEN
    RAISE EXCEPTION 'COUPON_INPUT_INVALID';
  END IF;
  IF p_redemption_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.coupon_redemptions r WHERE r.id = p_redemption_id AND r.coupon_id = p_coupon_id AND r.revoked_at IS NULL) THEN
    RAISE EXCEPTION 'COUPON_REVOKE_NOT_FOUND';
  END IF;
  v_batch := public.coupon_revoke_batch_size();

  WITH targets AS (
    SELECT r.id, r.credits, r.credit_source_id, r.user_id
      FROM public.coupon_redemptions r
     WHERE r.coupon_id = p_coupon_id AND r.revoked_at IS NULL AND (p_redemption_id IS NULL OR r.id = p_redemption_id)
  ), sources AS (
    SELECT t.id AS redemption_id, s.id, s.remaining_credits, s.status, s.expires_at, (s.id = t.credit_source_id) AS is_coupon
      FROM targets t
      JOIN public.credit_sources s ON s.user_id = t.user_id
       AND (s.id = t.credit_source_id OR s.id IN (SELECT d.id FROM public.credit_source_reissued_descendants(t.credit_source_id) AS d(id)))
     WHERE t.credit_source_id IS NOT NULL
  )
  SELECT (SELECT count(*) FROM targets), (SELECT COALESCE(sum(x.credits), 0) FROM targets x),
         COALESCE(sum(s.remaining_credits) FILTER (WHERE s.is_coupon AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now())), 0),
         COALESCE(sum(s.remaining_credits) FILTER (WHERE NOT s.is_coupon AND s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now())), 0),
         COALESCE(sum(s.remaining_credits) FILTER (WHERE s.expires_at IS NOT NULL AND s.expires_at <= now()), 0)
    INTO v_targets, v_credits, v_coupon_left, v_reissued_left, v_expired
    FROM sources s;

  RETURN jsonb_build_object(
    'redemptions', v_targets, 'credits', v_credits,
    'recoverable', v_coupon_left + v_reissued_left, 'recoverableReissued', v_reissued_left,
    'expired', v_expired, 'unrecoverable', GREATEST(v_credits - v_coupon_left - v_reissued_left - v_expired, 0),
    'batchSize', v_batch, 'rounds', CASE WHEN v_targets = 0 THEN 0 ELSE ceil(v_targets::numeric / v_batch)::integer END);
END;
$fn_preview_coupon_revoke$;

-- 9. 함수 실행 권한(계획 5-0): 관리자·회원 함수는 service_role 만, 도우미·트리거 함수는 소유자(postgres)만 ----------------------------
REVOKE ALL ON FUNCTION
  public.coupon_normalize_code(text), public.coupon_generate_code(), public.coupon_policy_valid(jsonb), public.coupon_policy_value(),
  public.coupon_revoke_batch_size(), public.coupon_content_value(), public.coupon_content_valid(jsonb), public.coupon_ledger_description(text, integer),
  public.coupon_actor_allowed(uuid, text), public.coupon_actor_is_owner(uuid), public.coupon_record_attempt(uuid, text, text, uuid),
  public.coupon_insert_codes(uuid, uuid, integer, text),
  public.coupon_create_existing(text, uuid, text, text, integer, integer, integer, boolean),
  public.coupon_take_existing(text, uuid, uuid, integer, uuid, text), public.coupon_revoke_existing(text, uuid, uuid, uuid),
  public.guard_coupon_code_mutation(), public.guard_coupon_distribution_mutation(), public.guard_coupon_redemption_mutation(),
  public.guard_coupon_append_only(),
  public.create_coupon(uuid, text, text, integer, integer, integer, integer, boolean, timestamptz, timestamptz, text, text, jsonb),
  public.generate_coupon_codes(uuid, uuid, integer, text, text, jsonb),
  public.take_coupon_codes(uuid, uuid, integer, text, uuid, text, text, jsonb),
  public.set_coupon_distribution_assignee(uuid, uuid, integer, uuid, text, text, jsonb),
  public.cancel_coupon_code_distribution(uuid, uuid[], text, jsonb),
  public.reveal_taken_coupon_codes(uuid, uuid, uuid, jsonb),
  public.redeem_coupon(uuid, text, uuid, jsonb),
  public.set_coupon_status(uuid, uuid, text, text, jsonb),
  public.revoke_coupon_credits(uuid, uuid, uuid, text, text, jsonb),
  public.set_coupon_policy(uuid, integer, jsonb, text, jsonb),
  public.save_coupon_content(uuid, integer, jsonb, jsonb),
  public.get_coupon_detail(uuid, uuid),
  public.list_coupon_distributions(uuid, uuid, integer, integer),
  public.list_coupon_codes(uuid, uuid, text, text, integer, integer),
  public.preview_coupon_revoke(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION
  public.create_coupon(uuid, text, text, integer, integer, integer, integer, boolean, timestamptz, timestamptz, text, text, jsonb),
  public.generate_coupon_codes(uuid, uuid, integer, text, text, jsonb),
  public.take_coupon_codes(uuid, uuid, integer, text, uuid, text, text, jsonb),
  public.set_coupon_distribution_assignee(uuid, uuid, integer, uuid, text, text, jsonb),
  public.cancel_coupon_code_distribution(uuid, uuid[], text, jsonb),
  public.reveal_taken_coupon_codes(uuid, uuid, uuid, jsonb),
  public.redeem_coupon(uuid, text, uuid, jsonb),
  public.set_coupon_status(uuid, uuid, text, text, jsonb),
  public.revoke_coupon_credits(uuid, uuid, uuid, text, text, jsonb),
  public.set_coupon_policy(uuid, integer, jsonb, text, jsonb),
  public.save_coupon_content(uuid, integer, jsonb, jsonb),
  public.get_coupon_detail(uuid, uuid),
  public.list_coupon_distributions(uuid, uuid, integer, integer),
  public.list_coupon_codes(uuid, uuid, text, text, integer, integer),
  public.preview_coupon_revoke(uuid, uuid, uuid)
  TO service_role;

-- 10. 권한 교체 함수: 28번 정의(aa41cfbf…) 그대로, 권한 이름 목록에 coupons.* 4개만 더했다(계획 4-5 — 대표만 부여·자기 부여 금지는 그대로).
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

-- 11. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_coupon_core$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'|'internal'}
  v_fn text[][] := ARRAY[
    ARRAY['public.coupon_normalize_code(text)', 'c93ef7cca155ac9d176a9c1dfe50f66f', 'invoker', 'internal'],
    ARRAY['public.coupon_generate_code()', '870233ad1c3eb1a319910d73795fb9d2', 'invoker', 'internal'],
    ARRAY['public.coupon_policy_valid(jsonb)', '324364612dff704b0861d2f604b8dc9d', 'invoker', 'internal'],
    ARRAY['public.coupon_policy_value()', '1f84d9f21e2db8db5578a4c495f32628', 'invoker', 'internal'],
    ARRAY['public.coupon_revoke_batch_size()', '73274a1def80a24b48d948cd8d371c73', 'invoker', 'internal'],
    ARRAY['public.coupon_content_value()', 'e002b594ae2f85375dacb7a2b3f5ac72', 'invoker', 'internal'],
    ARRAY['public.coupon_content_valid(jsonb)', '4f51d796146b14fee85cad6affca3e8d', 'invoker', 'internal'],
    ARRAY['public.coupon_ledger_description(text,integer)', '6b9438714997380516df9660dc041ffa', 'invoker', 'internal'],
    ARRAY['public.coupon_actor_allowed(uuid,text)', '8574c9b590e6ea37fcaf41f5876091cd', 'invoker', 'internal'],
    ARRAY['public.coupon_actor_is_owner(uuid)', '9e82b6c01e373854657156ed108bda16', 'invoker', 'internal'],
    ARRAY['public.coupon_record_attempt(uuid,text,text,uuid)', '4f925329fdaed595ec023409e488eec9', 'invoker', 'internal'],
    ARRAY['public.coupon_insert_codes(uuid,uuid,integer,text)', 'bd592c83f251b41ff535d9a583cd3765', 'invoker', 'internal'],
    ARRAY['public.coupon_create_existing(text,uuid,text,text,integer,integer,integer,boolean)', 'fffd91b16d5145409bbe41e9611c1135', 'invoker', 'internal'],
    ARRAY['public.coupon_take_existing(text,uuid,uuid,integer,uuid,text)', '5cb5a5fbf93c5ee34359c65c8a443e90', 'invoker', 'internal'],
    ARRAY['public.coupon_revoke_existing(text,uuid,uuid,uuid)', '901f302f968be8b3e54dc69f37ce594f', 'invoker', 'internal'],
    ARRAY['public.guard_coupon_code_mutation()', '8f7da197f1598f5be3cab7cdf6cb259f', 'invoker', 'internal'],
    ARRAY['public.guard_coupon_distribution_mutation()', '957c74d7bf710fef40632472dc9a9c05', 'invoker', 'internal'],
    ARRAY['public.guard_coupon_redemption_mutation()', '45303bca8f5f439f2332754e2fb4a997', 'invoker', 'internal'],
    ARRAY['public.guard_coupon_append_only()', 'c86d22e72757b761f1716e0840a26475', 'invoker', 'internal'],
    ARRAY['public.create_coupon(uuid,text,text,integer,integer,integer,integer,boolean,timestamp with time zone,timestamp with time zone,text,text,jsonb)', '79f239de40601765fcb6f422462bde38', 'definer', 'service_role'],
    ARRAY['public.generate_coupon_codes(uuid,uuid,integer,text,text,jsonb)', '40f44f74fa931838b05d451bb95d4221', 'definer', 'service_role'],
    ARRAY['public.take_coupon_codes(uuid,uuid,integer,text,uuid,text,text,jsonb)', 'c0fa51018cec5c5c2ecfd5b4e07be06e', 'definer', 'service_role'],
    ARRAY['public.set_coupon_distribution_assignee(uuid,uuid,integer,uuid,text,text,jsonb)', 'fb47a9ef49333f3b561968eb83f18d89', 'definer', 'service_role'],
    ARRAY['public.cancel_coupon_code_distribution(uuid,uuid[],text,jsonb)', '506b0d42761156262a0941c5ea590e86', 'definer', 'service_role'],
    ARRAY['public.reveal_taken_coupon_codes(uuid,uuid,uuid,jsonb)', 'c84cf6d9e0be3031d7635fb63a9a9103', 'definer', 'service_role'],
    ARRAY['public.set_coupon_status(uuid,uuid,text,text,jsonb)', '404852d7987bdb7058e5a89851be6d9c', 'definer', 'service_role'],
    ARRAY['public.revoke_coupon_credits(uuid,uuid,uuid,text,text,jsonb)', '835d511a18195a6f656cb66ed2b723ae', 'definer', 'service_role'],
    ARRAY['public.set_coupon_policy(uuid,integer,jsonb,text,jsonb)', '34e667d283cc321befadd242d07ebee7', 'definer', 'service_role'],
    ARRAY['public.save_coupon_content(uuid,integer,jsonb,jsonb)', '8679d4a7db9e948539f12095545eb496', 'definer', 'service_role'],
    ARRAY['public.redeem_coupon(uuid,text,uuid,jsonb)', '171b7e24a1316db33a4ba6b514f36494', 'definer', 'service_role'],
    ARRAY['public.get_coupon_detail(uuid,uuid)', 'e1d940ea7fc94cbe54c8516a0f98a903', 'definer', 'service_role'],
    ARRAY['public.list_coupon_distributions(uuid,uuid,integer,integer)', 'd9a2be4ef825424b7887e029248e1101', 'definer', 'service_role'],
    ARRAY['public.list_coupon_codes(uuid,uuid,text,text,integer,integer)', '7aa347a6499c1cc820143926b95c2465', 'definer', 'service_role'],
    ARRAY['public.preview_coupon_revoke(uuid,uuid,uuid)', '8d1f742d8acf94c4c56ca857cca27a42', 'definer', 'service_role'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '1d0618b71a092534084c2498e94fe718', 'definer', 'service_role']
  ];
  v_table text[] := ARRAY['coupons', 'coupon_code_batches', 'coupon_distributions', 'coupon_distribution_assignments', 'coupon_codes',
    'coupon_redemptions', 'coupon_revocations', 'coupon_revocation_items', 'coupon_redeem_attempts'];
  v_trigger text[][] := ARRAY[
    ARRAY['public.coupon_codes', 'coupon_codes_guard', 'guard_coupon_code_mutation'],
    ARRAY['public.coupon_distributions', 'coupon_distributions_guard', 'guard_coupon_distribution_mutation'],
    ARRAY['public.coupon_redemptions', 'coupon_redemptions_guard', 'guard_coupon_redemption_mutation'],
    ARRAY['public.coupons', 'coupons_no_delete', 'guard_coupon_append_only'],
    ARRAY['public.coupon_code_batches', 'coupon_code_batches_append_only', 'guard_coupon_append_only'],
    ARRAY['public.coupon_distribution_assignments', 'coupon_distribution_assignments_append_only', 'guard_coupon_append_only'],
    ARRAY['public.coupon_revocations', 'coupon_revocations_append_only', 'guard_coupon_append_only'],
    ARRAY['public.coupon_revocation_items', 'coupon_revocation_items_append_only', 'guard_coupon_append_only'],
    ARRAY['public.coupon_redeem_attempts', 'coupon_redeem_attempts_append_only', 'guard_coupon_append_only']
  ];
  v_name text;
  v_expected text;
  v_proc record;
  i integer;
BEGIN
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
    v_expected := CASE v_fn[i][4] WHEN 'service_role' THEN '{postgres=X/postgres,service_role=X/postgres}' ELSE '{postgres=X/postgres}' END;
    IF v_proc.acl IS DISTINCT FROM v_expected THEN
      RAISE EXCEPTION 'VERIFY: % ACL (%)', v_fn[i][1], v_proc.acl;
    END IF;
  END LOOP;
  -- 같은 이름의 다른 서명(오버로드) 없음
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
  -- 새 표: RLS 켬·정책 없음·ACL(서비스 키는 읽기만, 번호 표는 서비스 키도 없음)
  FOREACH v_name IN ARRAY v_table LOOP
    v_expected := CASE WHEN v_name = 'coupon_codes' THEN '{postgres=arwdDxtm/postgres}' ELSE '{postgres=arwdDxtm/postgres,service_role=r/postgres}' END;
    IF NOT (SELECT c.relrowsecurity FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass)
       OR EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = v_name)
       OR (SELECT c.relacl::text FROM pg_class c WHERE c.oid = ('public.' || v_name)::regclass) IS DISTINCT FROM v_expected THEN
      RAISE EXCEPTION 'VERIFY: table % RLS/ACL', v_name;
    END IF;
  END LOOP;
  IF (SELECT c.relacl::text FROM pg_class c WHERE c.oid = 'public.coupon_redeem_attempts_id_seq'::regclass) IS DISTINCT FROM '{postgres=rwU/postgres}' THEN
    RAISE EXCEPTION 'VERIFY: sequence ACL';
  END IF;
  -- 트리거
  FOR i IN 1 .. array_length(v_trigger, 1) LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                    WHERE t.tgrelid = v_trigger[i][1]::regclass AND t.tgname = v_trigger[i][2] AND NOT t.tgisinternal
                      AND t.tgfoid = to_regprocedure('public.' || v_trigger[i][3] || '()')) THEN
      RAISE EXCEPTION 'VERIFY: trigger %', v_trigger[i][2];
    END IF;
  END LOOP;
  -- 새 표에서 profiles·credit_sources 로 가는 FK 는 M2 에 없다(M4 에서 SET NULL 2개만 — 계획 4-2 ⑧)
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.contype = 'f' AND c.conrelid = ANY (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)
                AND c.confrelid NOT IN (SELECT ('public.' || x)::regclass FROM unnest(v_table) x)) THEN
    RAISE EXCEPTION 'VERIFY: foreign key from coupon tables to existing tables';
  END IF;
  -- 담당 배정 CHECK 4개·이력 UNIQUE
  IF (SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.coupon_distributions'::regclass AND c.contype = 'c'
        AND c.conname IN ('coupon_distributions_assignee_login_check', 'coupon_distributions_assignee_one_check',
                          'coupon_distributions_assignee_name_check', 'coupon_distributions_assignment_change_check')) <> 4
     OR NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conrelid = 'public.coupon_distribution_assignments'::regclass
                     AND c.conname = 'coupon_distribution_assignments_revision_key' AND c.contype = 'u') THEN
    RAISE EXCEPTION 'VERIFY: distribution assignment constraints';
  END IF;
  -- 설정 2키: 상한은 검사 통과·회원 입력 꺼짐, 문구는 검사 통과
  IF (public.coupon_policy_value() -> 'redeemEnabled') IS DISTINCT FROM 'false'::jsonb THEN
    RAISE EXCEPTION 'VERIFY: coupon_policy';
  END IF;
  IF NOT public.coupon_content_valid((SELECT s.value FROM public.system_settings s WHERE s.key = 'coupon_content')) THEN
    RAISE EXCEPTION 'VERIFY: coupon_content';
  END IF;
  -- 권한 이름 24개(바탕 20 + coupons.* 4)
  IF array_length(regexp_split_to_array(substring(pg_get_functiondef('public.replace_admin_permission_grants(uuid,uuid,jsonb)'::regprocedure)
        FROM 'ANY \(ARRAY\[(.*?)\]::text\[\]\)'), ','), 1) <> 24 THEN
    RAISE EXCEPTION 'VERIFY: permission list';
  END IF;
END;
$verify_coupon_core$;


-- ===== 사본: M3 =====
-- 30번 묶음 M3: 쿠폰 계통 보고 — 계통 도우미 2개·탈퇴 회원 현금 정산용 계통 나눔 1개, 보고 함수 2개 재정의(계획 docs/plan-bundle30-coupon.md 5-0·6-3·6-4·6-6).
-- 기존 표는 잠그지 않는다(함수 재정의만 — 계획 8-1). 재정의는 모두 키·줄 추가만이라 옛 코드가 그대로 돈다.
--   report_credit_flow(3a630c89… → 새 값): 지급·만료 줄에서 '뿌리가 쿠폰인 system_refund' 를 coupon_reissue 로 따로 묶고, 쿠폰 회수 줄 coupon_revoke
--     (원장 resource_type 'coupon_revoke' 음수 행 — 0건이면 줄 없음, 크레딧은 다른 회수 줄처럼 양수)와 잔액 키 coupon(미사용 쿠폰 크레딧, Q9)을 더한다.
--     자료 사용·자료 환불·탈퇴 소멸 줄은 나누지 않는다(Q13). revoke_count_mismatch 는 그대로(쿠폰 회수는 resource_type 이 있어 세지 않음).
--   report_market_daily(2fcea147… → 새 값): purchases[과목][종류]·refunds[과목] 에 couponC(쿠폰 계통 몫)를 더한다. 환불 couponC 는 restored + reissued
--     (미지급 unrecovered 는 뺀다 — 같은 함수의 환불 c 가 approved_refund_credits = 복구 + 재지급이므로).
--   두 함수의 서명·SECURITY INVOKER·STABLE·search_path·실행 권한(postgres·service_role)은 그대로(VERIFY 가 대조).
-- 함수 머리말은 pg_get_functiondef 꼴로 적는다(계약 시험이 이 글로 지문을 다시 잰다). 본문에 [30번] 표시 주석을 넣지 않는다.
-- 원천 id 식은 운영 market_refund_allocate(5987e703…)와 같게 NULLIF(COALESCE(e->>'source_id', e->>'sourceId'), '')::uuid(두 키 모두).
-- 되돌리기: supabase/rollback/20261230102000_coupon_reports_down.sql(두 보고 함수를 바탕 정의로 — 언제든 안전).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인 ---------------------------------------------------------------------------------------------------
DO $precheck_coupon_reports$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-12-03 운영)}
  v_fn text[][] := ARRAY[
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', '3a630c89da13d32af5bab179d550369c'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2fcea147de00247be1a9043335a2cd51']
  ];
  -- 기대는 함수(계통·환불 배정·현금 정산 기록의 모양 — 2026-12-03 운영)
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_allocate(uuid,integer,uuid[])', '5987e703f9e4be0410f44a97e0cff826'],
    ARRAY['public.market_refund_settle(uuid,uuid,jsonb,text)', '7682e64882413f0d31a943e3c515a492'],
    ARRAY['public.settle_market_refund_by_owner(uuid,uuid,jsonb,text,integer)', '2ac88461650e13da79673e362ba0e677'],
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.credit_source_reissued_descendants(uuid)', '164afc1ffe5c0d643efefa39fd3d9bcf'],
    ARRAY['public.credit_source_paid_root(uuid)', '8e2c5a70f1892764039711586ae74a4d'],
    ARRAY['public.report_credit_usage_value(timestamp with time zone,timestamp with time zone)', '7c756ce16be85b5e869be58798636e6b'],
    ARRAY['public.add_withdrawn_member_event(uuid,uuid,text,uuid,jsonb)', 'af7f372c04cc9669473aecc6551f64f8']
  ];
  v_name text;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    IF to_regprocedure(v_fn[i][1]) IS NULL
       OR (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'PRECHECK: % missing or overloaded', v_fn[i][1];
    END IF;
    IF md5(pg_get_functiondef(to_regprocedure(v_fn[i][1]))) IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_fn[i][1];
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL
       OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) IS DISTINCT FROM v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 앞 파일(M2) 적용됨, 이 파일 미적용
  IF to_regclass('public.coupon_redemptions') IS NULL OR to_regprocedure('public.redeem_coupon(uuid,text,uuid,jsonb)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2 (20261230101000) not applied';
  END IF;
  FOREACH v_name IN ARRAY ARRAY['credit_source_origin_category', 'list_coupon_lineage_sources', 'market_order_credit_origin_split'] LOOP
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'public' AND p.proname = v_name) <> 0 THEN
      RAISE EXCEPTION 'PRECHECK: function % already exists', v_name;
    END IF;
  END LOOP;
  -- 현금 정산 기록 표는 postgres 만 읽는다(그래서 계통 나눔 함수는 SECURITY DEFINER — 계획 6-6), 재지급 연결 표는 서비스 키가 읽는다(계통 도우미는 INVOKER)
  IF (SELECT c.relacl::text FROM pg_class c WHERE c.oid = 'public.withdrawn_member_record_events'::regclass) IS DISTINCT FROM '{postgres=arwdDxtm/postgres}'
     OR NOT has_table_privilege('service_role', 'public.market_refund_reissued_sources', 'SELECT')
     OR NOT has_table_privilege('service_role', 'public.credit_sources', 'SELECT') THEN
    RAISE EXCEPTION 'PRECHECK: table privileges changed';
  END IF;
END;
$precheck_coupon_reports$;

-- 1. 계통 도우미 ---------------------------------------------------------------------------------------------------
-- 1-1. 재지급 연결(market_refund_reissued_sources: source_id → original_source_id)을 위로 최대 20단계 따라가 맨 위 원천의 분류.
--   연결이 없으면 자기 분류. 위쪽 원천 행이 이미 지워졌으면(끊긴 연결 — original_source_id 에는 FK 가 없다) 마지막으로 찾은(존재하는) 원천의 분류.
--   시작 원천 자체가 없으면 NULL. 보고 함수(INVOKER)가 service_role 로 부르므로 실행 권한은 postgres·service_role.
CREATE OR REPLACE FUNCTION public.credit_source_origin_category(p_source_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_credit_source_origin_category$
DECLARE
  v_category text;
  v_current uuid := p_source_id;
  v_parent uuid;
  v_parent_category text;
  v_depth integer := 0;
BEGIN
  SELECT s.source_category INTO v_category FROM public.credit_sources s WHERE s.id = p_source_id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  WHILE v_depth < 20 LOOP
    SELECT l.original_source_id INTO v_parent FROM public.market_refund_reissued_sources l WHERE l.source_id = v_current;
    EXIT WHEN NOT FOUND OR v_parent IS NULL;
    SELECT s.source_category INTO v_parent_category FROM public.credit_sources s WHERE s.id = v_parent;
    EXIT WHEN NOT FOUND;
    v_category := v_parent_category;
    v_current := v_parent;
    v_depth := v_depth + 1;
  END LOOP;
  RETURN v_category;
END;
$fn_credit_source_origin_category$;

-- 1-2. 한 회원의 쿠폰 계통 원천(쿠폰 원천 + 뿌리가 쿠폰인 재지급 원천)과 그 쿠폰 id(맨 위 쿠폰 원천의 수령 행 — 못 찾으면 NULL).
--   회원 크레딧 화면·관리자 회원 상세가 서버에서 서비스 키로 부른다(재지급 연결 표는 회원 세션으로 읽을 수 없다). 회원 id 는 서버가 세션에서 넣는다.
CREATE OR REPLACE FUNCTION public.list_coupon_lineage_sources(p_user_id uuid)
 RETURNS TABLE(source_id uuid, coupon_id uuid)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_list_coupon_lineage_sources$
  WITH RECURSIVE up(start_id, cur_id, depth) AS (
    SELECT s.id, s.id, 0
      FROM public.credit_sources s
     WHERE s.user_id = p_user_id AND s.source_category IN ('coupon', 'system_refund')
    UNION ALL
    SELECT u.start_id, l.original_source_id, u.depth + 1
      FROM up u
      JOIN public.market_refund_reissued_sources l ON l.source_id = u.cur_id
      JOIN public.credit_sources p ON p.id = l.original_source_id
     WHERE u.depth < 20
  ), top AS (
    SELECT DISTINCT ON (u.start_id) u.start_id, u.cur_id
      FROM up u
     ORDER BY u.start_id, u.depth DESC
  )
  SELECT t.start_id, r.coupon_id
    FROM top t
    JOIN public.credit_sources s ON s.id = t.cur_id
    LEFT JOIN public.coupon_redemptions r ON r.credit_source_id = t.cur_id
   WHERE s.source_category = 'coupon'
$fn_list_coupon_lineage_sources$;

-- 2. 탈퇴한 결제 회원 자료 주문의 현금 정산 양식용 계통 나눔(계획 6-6). 기존 DB 함수는 바꾸지 않는다.
--   계통: paid = 뿌리 plan_purchase, coupon = 뿌리 coupon, otherFree = 그 밖의 무상(admin_grant·bonus·legacy_unknown·연결 없는 system_refund),
--   unknown = 원천 id 가 없거나 원천 행이 없는 몫. 계통마다 {consumed, refunded, remaining}(remaining 합 = charged − committed 가 되게 unknown 에 차이를 더함).
--   현금 정산 기록 표(withdrawn_member_record_events)가 postgres 만 읽으므로 SECURITY DEFINER, 실행은 service_role 만.
CREATE OR REPLACE FUNCTION public.market_order_credit_origin_split(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_order_credit_origin_split$
DECLARE
  v_order record;
  v_c_paid bigint;
  v_c_coupon bigint;
  v_c_other bigint;
  v_c_unknown bigint;
  v_r_paid bigint;
  v_r_coupon bigint;
  v_r_other bigint;
  v_r_unknown bigint;
  v_known_taken bigint;
  v_left_paid bigint;
  v_left_coupon bigint;
  v_left_other bigint;
  v_left_unknown bigint;
  v_prior_count integer;
  v_prior_won bigint;
BEGIN
  SELECT o.charged_credits, o.refund_committed_credits, o.credit_consumptions INTO v_order
    FROM public.market_purchase_orders o WHERE o.id = p_order_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'MARKET_ORDER_NOT_FOUND';
  END IF;

  -- 쓴 몫: 주문의 원천별 차감(credit_consumptions)을 계통으로
  SELECT COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'paid'), 0), COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'coupon'), 0),
         COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'otherFree'), 0), COALESCE(sum(t.amount) FILTER (WHERE t.bucket = 'unknown'), 0)
    INTO v_c_paid, v_c_coupon, v_c_other, v_c_unknown
    FROM (SELECT COALESCE((e ->> 'amount')::integer, 0) AS amount,
                 CASE WHEN k.category IS NULL THEN 'unknown' WHEN k.category = 'plan_purchase' THEN 'paid'
                      WHEN k.category = 'coupon' THEN 'coupon' ELSE 'otherFree' END AS bucket
            FROM jsonb_array_elements(CASE WHEN jsonb_typeof(v_order.credit_consumptions) = 'array' THEN v_order.credit_consumptions ELSE '[]'::jsonb END) e
            CROSS JOIN LATERAL (SELECT public.credit_source_origin_category(NULLIF(COALESCE(e ->> 'source_id', e ->> 'sourceId'), '')::uuid) AS category) k) t;

  -- 이미 환불된 몫: 승인된 자료 환불 요청의 배정 항목 taken(복구·재지급·미지급 — market_refund_allocate 의 prior 와 같은 조건)을 계통으로.
  --   원천 id 가 없는 항목과 배정 도입 전 옛 요청 몫(committed − 원천 id 가 있는 taken 합)은 unknown.
  SELECT COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'paid'), 0), COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'coupon'), 0),
         COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'otherFree'), 0), COALESCE(sum(t.taken) FILTER (WHERE t.bucket = 'unknown'), 0),
         COALESCE(sum(t.taken), 0)
    INTO v_r_paid, v_r_coupon, v_r_other, v_r_unknown, v_known_taken
    FROM (SELECT COALESCE((x ->> 'taken')::integer, 0) AS taken,
                 CASE WHEN k.category IS NULL THEN 'unknown' WHEN k.category = 'plan_purchase' THEN 'paid'
                      WHEN k.category = 'coupon' THEN 'coupon' ELSE 'otherFree' END AS bucket
            FROM public.market_refund_requests r
            CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
            CROSS JOIN LATERAL (SELECT public.credit_source_origin_category(NULLIF(x ->> 'source_id', '')::uuid) AS category) k
           WHERE r.order_id = p_order_id AND r.status = 'approved' AND NULLIF(x ->> 'source_id', '') IS NOT NULL) t;
  v_r_unknown := v_r_unknown + GREATEST(v_order.refund_committed_credits - v_known_taken, 0);

  v_left_paid := GREATEST(v_c_paid - v_r_paid, 0);
  v_left_coupon := GREATEST(v_c_coupon - v_r_coupon, 0);
  v_left_other := GREATEST(v_c_other - v_r_other, 0);
  v_left_unknown := GREATEST(v_c_unknown - v_r_unknown, 0);
  v_left_unknown := v_left_unknown
    + GREATEST(v_order.charged_credits - v_order.refund_committed_credits - (v_left_paid + v_left_coupon + v_left_other + v_left_unknown), 0);

  -- 같은 주문에 앞서 남긴 현금 정산 기록(원)
  SELECT count(*), COALESCE(sum(CASE WHEN jsonb_typeof(w.details -> 'amount_won') = 'number' THEN (w.details ->> 'amount_won')::numeric ELSE 0 END), 0)::bigint
    INTO v_prior_count, v_prior_won
    FROM public.withdrawn_member_record_events w
   WHERE w.kind = 'market_cash_refund' AND w.ref_id = p_order_id;

  RETURN jsonb_build_object(
    'paid', jsonb_build_object('consumed', v_c_paid, 'refunded', v_r_paid, 'remaining', v_left_paid),
    'coupon', jsonb_build_object('consumed', v_c_coupon, 'refunded', v_r_coupon, 'remaining', v_left_coupon),
    'otherFree', jsonb_build_object('consumed', v_c_other, 'refunded', v_r_other, 'remaining', v_left_other),
    'unknown', jsonb_build_object('consumed', v_c_unknown, 'refunded', v_r_unknown, 'remaining', v_left_unknown),
    'chargedCredits', v_order.charged_credits,
    'committedCredits', v_order.refund_committed_credits,
    'priorCashRefunds', jsonb_build_object('count', v_prior_count, 'amountWon', v_prior_won));
END;
$fn_market_order_credit_origin_split$;

-- 3. 보고 함수 재정의(서명 그대로 — CREATE OR REPLACE 라 실행 권한은 그대로 남는다). 본문은 운영 정의(2026-12-03 pg_get_functiondef)에서 바꾼 곳만 다르다.
CREATE OR REPLACE FUNCTION public.report_credit_flow(p_from timestamp with time zone, p_to timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_credit_flow$
DECLARE
  v_lines jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_balance jsonb;
  v_ledger_usage bigint;
  v_order_usage bigint;
  v_alloc_reissued bigint;
  v_linked_reissued bigint;
  v_audit_revokes bigint;
  v_ledger_revokes bigint;
  v_generation bigint;
  v_revoke_credits bigint;
  v_withdraw_cleared bigint;
  v_expire_to timestamptz := LEAST(p_to, now());
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '366 days' THEN
    RAISE EXCEPTION 'SALES_REPORT_PERIOD_INVALID';
  END IF;

  -- 지급(출처 initial_credits, 분류별 — 뿌리가 쿠폰인 자료 환불 재지급은 coupon_reissue 로 따로)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'grant', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT c.source_category, count(*) AS n, sum(c.initial_credits) AS credits
              FROM (SELECT CASE WHEN s.source_category <> 'system_refund' THEN s.source_category
                                WHEN public.credit_source_origin_category(s.id) = 'coupon' THEN 'coupon_reissue'
                                ELSE s.source_category END AS source_category,
                           s.initial_credits
                      FROM public.credit_sources s WHERE s.created_at >= p_from AND s.created_at < p_to) c
             GROUP BY c.source_category) g), '[]'::jsonb);

  -- 자료 환불(승인, 처리 시각): 새 방식은 allocated_items 의 restored·reissued·unrecovered, 옛 방식(나눔 없음)은 approved_refund_credits
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', g.line, 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.line, g.workspace_subject)
      FROM (
        SELECT v.line, r.workspace_subject, count(DISTINCT r.id) AS n, sum(v.credits) AS credits
          FROM public.market_refund_requests r
          CROSS JOIN LATERAL jsonb_array_elements(r.allocated_items) x
          CROSS JOIN LATERAL (VALUES ('market_refund_restored', COALESCE((x ->> 'restored')::integer, 0)),
                                     ('market_refund_reissued', COALESCE((x ->> 'reissued')::integer, 0)),
                                     ('market_refund_unrecovered', COALESCE((x ->> 'unrecovered')::integer, 0))) v(line, credits)
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND jsonb_typeof(r.allocated_items) = 'array' AND jsonb_array_length(r.allocated_items) > 0
         GROUP BY v.line, r.workspace_subject
        HAVING sum(v.credits) <> 0
        UNION ALL
        SELECT 'market_refund_legacy', r.workspace_subject, count(*), sum(COALESCE(r.approved_refund_credits, 0))
          FROM public.market_refund_requests r
         WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to
           AND (r.allocated_items IS NULL OR jsonb_typeof(r.allocated_items) <> 'array' OR jsonb_array_length(r.allocated_items) = 0)
         GROUP BY r.workspace_subject) g), '[]'::jsonb);

  -- 자료 구매 사용: 원장 기준 합계 + 주문 표(실패 제외) 과목·구매 방식 나눔 + 차이
  SELECT COALESCE(sum(-t.amount), 0) INTO v_ledger_usage
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_ledger', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'consume' AND t.resource_type LIKE 'market_purchase%' AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', v_ledger_usage));
  SELECT COALESCE(sum(o.charged_credits), 0) INTO v_order_usage
    FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to;
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'market_usage_order', 'category', NULL, 'subject', g.workspace_subject, 'purchaseType', g.purchase_type,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.workspace_subject, g.purchase_type)
      FROM (SELECT o.workspace_subject, o.purchase_type, count(*) AS n, sum(o.charged_credits) AS credits
              FROM public.market_purchase_orders o WHERE o.status <> 'failed' AND o.created_at >= p_from AND o.created_at < p_to
             GROUP BY o.workspace_subject, o.purchase_type) g), '[]'::jsonb);
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'market_usage_without_order', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_ledger_usage - v_order_usage));

  -- 충전 환불 회수(원장 refund_request 음수 행 = 실제 회수량, 자동·수동 모두), 원천 분류별
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'charge_refund_recovered', 'category', g.category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.category)
      FROM (SELECT COALESCE(s.source_category, 'unknown_source') AS category, count(*) AS n, sum(-t.amount) AS credits
              FROM public.credit_transactions t LEFT JOIN public.credit_sources s ON s.id = t.source_id
             WHERE t.type = 'refund' AND t.resource_type = 'refund_request' AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to
             GROUP BY 1) g), '[]'::jsonb);

  -- 관리자 회수(작업 기록 credit_revoke), 원장 회수 행 수와 대조
  SELECT count(*), COALESCE(sum(a.amount), 0) INTO v_audit_revokes, v_revoke_credits
    FROM public.admin_audit_log a WHERE a.action = 'credit_revoke' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'admin_revoke', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', v_audit_revokes, 'credits', v_revoke_credits));
  SELECT count(*) INTO v_ledger_revokes
    FROM public.credit_transactions t
   WHERE t.type = 'refund' AND t.resource_type IS NULL AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to;

  -- 쿠폰 회수(원장 resource_type 'coupon_revoke' 음수 행 = 실제 회수량). 0건이면 줄을 넣지 않는다.
  v_lines := v_lines || COALESCE((
    SELECT jsonb_build_array(jsonb_build_object('line', 'coupon_revoke', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
                                                'count', count(*), 'credits', sum(-t.amount)))
      FROM public.credit_transactions t
     WHERE t.type = 'refund' AND t.resource_type = 'coupon_revoke' AND t.amount < 0 AND t.created_at >= p_from AND t.created_at < p_to
    HAVING count(*) > 0), '[]'::jsonb);

  -- 만료 소멸: 만료 시점 잔량 = 지금 잔량 + 수동 충전 환불이 정리한 만료분(payment_admin_actions.details.sources[].expired_cleared)
  v_lines := v_lines || COALESCE((
    SELECT jsonb_agg(jsonb_build_object('line', 'expired', 'category', g.source_category, 'subject', NULL, 'purchaseType', NULL,
                                        'count', g.n, 'credits', g.credits) ORDER BY g.source_category)
      FROM (SELECT o.source_category, count(*) FILTER (WHERE s.remaining_credits + COALESCE(c.cleared, 0) > 0) AS n,
                   sum(s.remaining_credits + COALESCE(c.cleared, 0)) AS credits
              FROM public.credit_sources s
              LEFT JOIN LATERAL (
                SELECT sum(COALESCE((x ->> 'expired_cleared')::integer, 0)) AS cleared
                  FROM public.payment_admin_actions a
                  CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(a.details -> 'sources') = 'array' THEN a.details -> 'sources' ELSE '[]'::jsonb END) x
                 WHERE a.action = 'manual_refund_completed' AND x ->> 'source_id' = s.id::text) c ON true
              CROSS JOIN LATERAL (
                SELECT CASE WHEN s.source_category <> 'system_refund' THEN s.source_category
                            WHEN public.credit_source_origin_category(s.id) = 'coupon' THEN 'coupon_reissue'
                            ELSE s.source_category END AS source_category) o
             WHERE s.expires_at >= p_from AND s.expires_at < v_expire_to
             GROUP BY o.source_category
            HAVING sum(s.remaining_credits + COALESCE(c.cleared, 0)) > 0) g), '[]'::jsonb);

  -- 탈퇴 때 정리된 만료 잔량(탈퇴 처리 시각 기준)
  SELECT COALESCE(sum(COALESCE((a.details ->> 'expired_cleared')::integer, 0)), 0) INTO v_withdraw_cleared
    FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_expired_cleared', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.admin_audit_log a WHERE a.action = 'member_withdraw' AND a.created_at >= p_from AND a.created_at < p_to
                AND COALESCE((a.details ->> 'expired_cleared')::integer, 0) > 0),
    'credits', v_withdraw_cleared));

  -- 탈퇴 소멸(원장 withdrawal_forfeit, 음수 행)
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'withdrawal_forfeit', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', (SELECT count(*) FROM public.credit_transactions t
               WHERE t.type = 'withdrawal_forfeit' AND t.amount <> 0 AND t.created_at >= p_from AND t.created_at < p_to),
    'credits', (SELECT COALESCE(sum(-t.amount), 0) FROM public.credit_transactions t
                 WHERE t.type = 'withdrawal_forfeit' AND t.created_at >= p_from AND t.created_at < p_to)));

  -- 생성 기능 사용(자료 구매 외 consume — 꺼진 기능)
  SELECT COALESCE(sum(-t.amount), 0) INTO v_generation
    FROM public.credit_transactions t
   WHERE t.type = 'consume' AND (t.resource_type IS NULL OR t.resource_type NOT LIKE 'market_purchase%') AND t.created_at >= p_from AND t.created_at < p_to;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object('line', 'generation_usage', 'category', NULL, 'subject', NULL, 'purchaseType', NULL,
    'count', NULL, 'credits', v_generation));

  -- 잔액(부르는 시각)
  SELECT jsonb_build_object(
           'active', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'active'), 0),
           'pendingRefund', COALESCE(sum(s.remaining_credits) FILTER (WHERE s.status = 'pending_refund'), 0),
           'coupon', COALESCE(sum(s.remaining_credits) FILTER (
             WHERE s.status = 'active'
               AND CASE WHEN s.source_category = 'coupon' THEN true
                        WHEN s.source_category = 'system_refund' THEN public.credit_source_origin_category(s.id) = 'coupon'
                        ELSE false END), 0),
           'at', now())
    INTO v_balance
    FROM public.credit_sources s
   WHERE s.status IN ('active', 'pending_refund') AND (s.expires_at IS NULL OR s.expires_at > now());

  -- 대조 경고
  SELECT COALESCE(sum(COALESCE((x ->> 'reissued')::integer, 0)), 0) INTO v_alloc_reissued
    FROM public.market_refund_requests r
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
   WHERE r.status = 'approved' AND r.processed_at >= p_from AND r.processed_at < p_to;
  SELECT COALESCE(sum(s.initial_credits), 0) INTO v_linked_reissued
    FROM public.market_refund_reissued_sources l JOIN public.credit_sources s ON s.id = l.source_id
   WHERE l.created_at >= p_from AND l.created_at < p_to;
  IF v_alloc_reissued <> v_linked_reissued THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'reissue_mismatch', 'allocated', v_alloc_reissued, 'linked', v_linked_reissued));
  END IF;
  IF v_ledger_usage <> v_order_usage THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'usage_without_order', 'credits', v_ledger_usage - v_order_usage));
  END IF;
  IF v_audit_revokes <> v_ledger_revokes THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'revoke_count_mismatch', 'audit', v_audit_revokes, 'ledger', v_ledger_revokes));
  END IF;
  IF v_generation <> 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'generation_usage', 'credits', v_generation));
  END IF;
  IF v_withdraw_cleared > 0 THEN
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'expired_undercount', 'credits', v_withdraw_cleared));
  END IF;

  RETURN jsonb_build_object('lines', v_lines, 'balance', v_balance, 'warnings', v_warnings);
END;
$fn_report_credit_flow$;

CREATE OR REPLACE FUNCTION public.report_market_daily(p_from timestamp with time zone, p_to timestamp with time zone, p_subject text)
 RETURNS TABLE(day date, purchases jsonb, refunds jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_report_market_daily$
BEGIN
  IF p_from IS NULL OR p_to IS NULL OR p_from >= p_to OR p_to - p_from > interval '367 days' THEN
    RAISE EXCEPTION 'DASHBOARD_PERIOD_INVALID';
  END IF;
  IF p_subject IS NOT NULL AND p_subject NOT IN ('korean', 'english') THEN
    RAISE EXCEPTION 'DASHBOARD_SUBJECT_INVALID';
  END IF;

  RETURN QUERY
  WITH kst_days AS (
    SELECT g::date AS kst_day
      FROM generate_series((p_from AT TIME ZONE 'Asia/Seoul')::date, ((p_to - interval '1 microsecond') AT TIME ZONE 'Asia/Seoul')::date, interval '1 day') g
  ), subjects AS (
    SELECT s.code FROM unnest(ARRAY['korean', 'english']) AS s(code) WHERE p_subject IS NULL OR s.code = p_subject
  ), buy AS (
    SELECT (o.created_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, o.workspace_subject AS code,
           CASE WHEN o.purchase_type IN ('subproduct', 'bundle') THEN o.purchase_type ELSE 'legacy' END AS kind,
           count(*)::integer AS n, COALESCE(sum(o.charged_credits), 0)::bigint AS c, COALESCE(sum(oc.coupon_c), 0)::bigint AS cc
      FROM public.market_purchase_orders o
      CROSS JOIN LATERAL (
        SELECT COALESCE(sum(COALESCE((e ->> 'amount')::integer, 0)), 0) AS coupon_c
          FROM jsonb_array_elements(CASE WHEN jsonb_typeof(o.credit_consumptions) = 'array' THEN o.credit_consumptions ELSE '[]'::jsonb END) e
         WHERE public.credit_source_origin_category(NULLIF(COALESCE(e ->> 'source_id', e ->> 'sourceId'), '')::uuid) = 'coupon') oc
     WHERE o.status IN ('completed', 'refunded', 'revoked')
       AND o.created_at >= p_from AND o.created_at < p_to
       AND (p_subject IS NULL OR o.workspace_subject = p_subject)
     GROUP BY 1, 2, 3
  ), ref AS (
    SELECT (r.processed_at AT TIME ZONE 'Asia/Seoul')::date AS kst_day, r.workspace_subject AS code,
           count(*)::integer AS n, COALESCE(sum(r.approved_refund_credits), 0)::bigint AS c, COALESCE(sum(rc.coupon_c), 0)::bigint AS cc
      FROM public.market_refund_requests r
      CROSS JOIN LATERAL (
        SELECT COALESCE(sum(COALESCE((x ->> 'restored')::integer, 0) + COALESCE((x ->> 'reissued')::integer, 0)), 0) AS coupon_c
          FROM jsonb_array_elements(CASE WHEN jsonb_typeof(r.allocated_items) = 'array' THEN r.allocated_items ELSE '[]'::jsonb END) x
         WHERE public.credit_source_origin_category(NULLIF(x ->> 'source_id', '')::uuid) = 'coupon') rc
     WHERE r.status = 'approved'
       AND r.processed_at >= p_from AND r.processed_at < p_to
       AND (p_subject IS NULL OR r.workspace_subject = p_subject)
     GROUP BY 1, 2
  )
  SELECT d.kst_day,
         (SELECT jsonb_object_agg(sj.code,
                   jsonb_build_object(
                     'subproduct', jsonb_build_object('n', COALESCE(sp.n, 0), 'c', COALESCE(sp.c, 0), 'couponC', COALESCE(sp.cc, 0)),
                     'bundle', jsonb_build_object('n', COALESCE(bd.n, 0), 'c', COALESCE(bd.c, 0), 'couponC', COALESCE(bd.cc, 0)))
                   || CASE WHEN lg.n IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('legacy', jsonb_build_object('n', lg.n, 'c', lg.c, 'couponC', lg.cc)) END)
            FROM subjects sj
            LEFT JOIN buy sp ON sp.kst_day = d.kst_day AND sp.code = sj.code AND sp.kind = 'subproduct'
            LEFT JOIN buy bd ON bd.kst_day = d.kst_day AND bd.code = sj.code AND bd.kind = 'bundle'
            LEFT JOIN buy lg ON lg.kst_day = d.kst_day AND lg.code = sj.code AND lg.kind = 'legacy'),
         (SELECT jsonb_object_agg(sj.code, jsonb_build_object('n', COALESCE(x.n, 0), 'c', COALESCE(x.c, 0), 'couponC', COALESCE(x.cc, 0)))
            FROM subjects sj
            LEFT JOIN ref x ON x.kst_day = d.kst_day AND x.code = sj.code)
    FROM kst_days d
   ORDER BY d.kst_day;
END;
$fn_report_market_daily$;

-- 4. 실행 권한: 새 함수는 service_role 만(계통 도우미는 보고 함수가 INVOKER 로 부르므로 service_role 에도) ----------------------------------
REVOKE ALL ON FUNCTION public.credit_source_origin_category(uuid), public.list_coupon_lineage_sources(uuid), public.market_order_credit_origin_split(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.credit_source_origin_category(uuid), public.list_coupon_lineage_sources(uuid), public.market_order_credit_origin_split(uuid)
  TO service_role;

-- 5. VERIFY -----------------------------------------------------------------------------------------------------
DO $verify_coupon_reports$
DECLARE
  -- {서명, 지문, 'definer'|'invoker', 'service_role'}
  v_fn text[][] := ARRAY[
    ARRAY['public.credit_source_origin_category(uuid)', 'da06465bbff8a0ef72d1348f23cf7835', 'invoker', 'service_role'],
    ARRAY['public.list_coupon_lineage_sources(uuid)', '6d0eb04fd1cbf738f1a870661b2cccc4', 'invoker', 'service_role'],
    ARRAY['public.market_order_credit_origin_split(uuid)', '93ce6527cfc92aa65859d1ed18baa766', 'definer', 'service_role'],
    ARRAY['public.report_credit_flow(timestamp with time zone,timestamp with time zone)', 'cca4f67eb5af6361c94db13ea48e5560', 'invoker', 'service_role'],
    ARRAY['public.report_market_daily(timestamp with time zone,timestamp with time zone,text)', '2745a0222e17b7c8d109a13d06288699', 'invoker', 'service_role']
  ];
  v_proc record;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_fn, 1) LOOP
    SELECT p.prosecdef, p.provolatile, p.proconfig::text AS config, p.proacl::text AS acl, md5(pg_get_functiondef(p.oid)) AS md5
      INTO v_proc
      FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn[i][1]);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'VERIFY: % missing', v_fn[i][1];
    END IF;
    IF v_proc.md5 IS DISTINCT FROM v_fn[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_fn[i][1], v_proc.md5;
    END IF;
    IF v_proc.prosecdef IS DISTINCT FROM (v_fn[i][3] = 'definer') OR v_proc.provolatile <> 's'
       OR v_proc.config IS DISTINCT FROM '{"search_path=public, pg_temp"}'
       OR v_proc.acl IS DISTINCT FROM '{postgres=X/postgres,service_role=X/postgres}' THEN
      RAISE EXCEPTION 'VERIFY: % attributes (% %)', v_fn[i][1], v_proc.config, v_proc.acl;
    END IF;
    IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = split_part(substr(v_fn[i][1], 8), '(', 1)) <> 1 THEN
      RAISE EXCEPTION 'VERIFY: % has overloads', v_fn[i][1];
    END IF;
  END LOOP;
END;
$verify_coupon_reports$;


-- ===== 사본: M4 =====
-- 30번 묶음 M4 [기존 표 DDL 2]: 쿠폰 수령 표 → 원천·회원 FK 2개(ON DELETE SET NULL)(계획 docs/plan-bundle30-coupon.md 4-2 ⑤·⑧·8-1).
-- 왜 SET NULL 인가: 비결제 회원 익명화(anonymize_member)는 원천을 DELETE 하고, 완전 삭제는 profiles 를 DELETE 해 원천이 CASCADE 로 지워진다.
--   RESTRICT 면 탈퇴가 실패한다. 수령 행은 남겨 쿠폰 사용 수·총량 셈을 지킨다(수령 표 보호 트리거가 값 → NULL 변경만 허용 — M2).
-- profiles·credit_sources 를 참조하는 새 FK 는 이 두 개뿐이다(계약 시험 ⑧).
-- 잠금(계획 8-1): FK 추가는 참조되는 표에 SHARE ROW EXCLUSIVE 를 걸고 거래 끝까지 쥔다 — 그동안 두 표의 INSERT·UPDATE·DELETE(차감·결제 반영·자료 환불·
--   로그인 시 프로필 갱신)가 기다린다(읽기·FOR UPDATE 는 된다). 그래서 새벽에 짧게(빈 표라 검사는 밀리초) 돈다.
--   순서는 원천 → profiles 로 고정한다. 두 표를 모두 쓰는 운영 함수는 전부 원천을 먼저 쓰고 profiles 를 나중에 쓴다(payapp_fulfill_order_internal·
--   grant_admin_credits·consume_credits·refund_credits·market_refund_settle·anonymize_member 등 — 2026-12-02 원문 위치 조회). 반대 순서면 결제 반영이
--   'profiles FOR UPDATE → 원천 INSERT → profiles UPDATE 대기(먼저 기다림)' 로 교착 희생자가 된다. 희생될 수 있는 쪽은 profiles 를 먼저 지우는
--   완전 삭제(관리자 탈퇴 처리 — 다시 하면 된다)뿐이다.
-- 파일 안 순서(계획 8-1): 시간 제한 → 사전 확인(잠금 없이) → LOCK → 잠근 뒤 고아 참조 다시 확인 → DDL → 짧은 VERIFY.
-- 되돌리기: supabase/rollback/20261230103000_coupon_existing_ddl_2_down.sql(두 표의 읽기까지 막으므로 새벽에만).
-- 이 파일은 이력 표(supabase_migrations.schema_migrations)를 쓰지 않는다(적용 절차가 기록한다 — 계획 8-5 2).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

-- 0. 사전 확인(잠금 없이) ---------------------------------------------------------------------------------------
DO $precheck_coupon_existing_ddl_2$
BEGIN
  -- 앞 파일(M2·M3) 적용됨
  IF to_regclass('public.coupon_redemptions') IS NULL
     OR to_regprocedure('public.credit_source_origin_category(uuid)') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: M2/M3 (20261230101000·20261230102000) not applied';
  END IF;
  -- 이 파일 미적용: 수령 표에서 기존 표로 가는 FK 가 없음
  IF EXISTS (SELECT 1 FROM pg_constraint c
              WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
                AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass)) THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions foreign keys already exist';
  END IF;
  -- 참조할 열이 각 표의 기본 키
  IF (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.credit_sources'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)'
     OR (SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.profiles'::regclass AND c.contype = 'p') IS DISTINCT FROM 'PRIMARY KEY (id)' THEN
    RAISE EXCEPTION 'PRECHECK: primary keys changed';
  END IF;
  -- FK 의 SET NULL 을 수령 표 보호 트리거가 받아 준다(M2)
  IF NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = 'public.coupon_redemptions'::regclass AND t.tgname = 'coupon_redemptions_guard' AND NOT t.tgisinternal) THEN
    RAISE EXCEPTION 'PRECHECK: coupon_redemptions guard trigger missing';
  END IF;
END;
$precheck_coupon_existing_ddl_2$;

-- 1. 잠금(원천 → profiles, 계획 8-1 교착 분석) ---------------------------------------------------------------------
LOCK TABLE public.credit_sources IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;

-- 2. 잠근 뒤 다시 확인: 고아 참조 0건(redeemEnabled=false 라 보통 수령 행 자체가 없다) -------------------------------------------
DO $recheck_coupon_existing_ddl_2$
BEGIN
  IF EXISTS (SELECT 1 FROM public.coupon_redemptions r
              WHERE r.credit_source_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.credit_sources s WHERE s.id = r.credit_source_id))
     OR EXISTS (SELECT 1 FROM public.coupon_redemptions r
                 WHERE r.user_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = r.user_id)) THEN
    RAISE EXCEPTION 'RECHECK: coupon_redemptions has orphan references';
  END IF;
END;
$recheck_coupon_existing_ddl_2$;

-- 3. DDL(원천 → profiles 순서) ------------------------------------------------------------------------------------
ALTER TABLE public.coupon_redemptions
  ADD CONSTRAINT coupon_redemptions_credit_source_id_fkey FOREIGN KEY (credit_source_id) REFERENCES public.credit_sources(id) ON DELETE SET NULL;
ALTER TABLE public.coupon_redemptions
  ADD CONSTRAINT coupon_redemptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- 4. 짧은 VERIFY(이 파일이 만든 FK 만) ------------------------------------------------------------------------------
DO $verify_coupon_existing_ddl_2$
BEGIN
  -- 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서 구조(이름·참조 표·열·ON DELETE)로 대조한다
  IF (SELECT string_agg(c.conname || ':' || r.relname || ':' || a.attname || ':' || c.confdeltype::text || ':' || c.convalidated::text,
                        ',' ORDER BY c.conname)
        FROM pg_constraint c
        JOIN pg_class r ON r.oid = c.confrelid
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
       WHERE c.conrelid = 'public.coupon_redemptions'::regclass AND c.contype = 'f'
         AND c.confrelid IN ('public.credit_sources'::regclass, 'public.profiles'::regclass))
     IS DISTINCT FROM 'coupon_redemptions_credit_source_id_fkey:credit_sources:credit_source_id:n:true,'
                      || 'coupon_redemptions_user_id_fkey:profiles:user_id:n:true' THEN
    RAISE EXCEPTION 'VERIFY: coupon_redemptions foreign keys';
  END IF;
END;
$verify_coupon_existing_ddl_2$;


DO $rh_f1$
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_r text; v_r2 text;
  v_j jsonb; v_j2 jsonb; v_j3 jsonb;
  v_t1 uuid := pg_temp.uid('T1'); v_t2 uuid := pg_temp.uid('T2'); v_t3 uuid := pg_temp.uid('T3');
  v_t4 uuid := pg_temp.uid('T4'); v_t5 uuid := pg_temp.uid('T5');
  v_u uuid := pg_temp.uid('U'); v_n uuid := pg_temp.uid('N');
  v_c1 uuid; v_c2 uuid; v_c3 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid;
  v_k1 uuid := gen_random_uuid(); v_k2 uuid := gen_random_uuid();
  v_key text; v_code text; v_code2 text;
  v_id1 uuid; v_id2 uuid; v_id3 uuid;
  v_s1 uuid; v_s2 uuid; v_s3 uuid; v_sp uuid;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid;
  v_q1 uuid; v_q2 uuid;
  v_x bigint; v_x2 bigint; v_i integer;
  v_at timestamptz;
  v_from timestamptz := now() - interval '2 days';
  v_to timestamptz := now() + interval '1 day';
BEGIN
  BEGIN

    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.policy_patch('{"redeemEnabled": true}');
    v_c1 := pg_temp.new_coupon(v_t1, 'shared', 1000, 3);
    v_log := v_log || pg_temp.want(pg_temp.redeem(v_t2, pg_temp.shared_code(v_c1), gen_random_uuid()), 'OK', 'F1', '쿠폰 지급 1건');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d4')), 'OK', 'F1', 'M4 down(FK 2개)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d3')), 'OK', 'F1', 'M3 down(보고 바탕 정의)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d2')), 'ERR COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS', 'F1', '쿠폰 행이 있으면 M2 down 이 멈춤');
    v_log := v_log || pg_temp.ensure(to_regclass('public.coupons') IS NOT NULL AND (SELECT count(*) FROM public.coupon_redemptions) = 1, 'F1', '멈춘 뒤 쿠폰 표·수령 그대로');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d1')), 'ERR PRECHECK: run M2 down (20261230101000) first', 'F1', 'M2 down 전이면 M1 down 도 멈춤');
    RESET ROLE;
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'F1', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'F1', x FROM unnest(v_locks) x;
END
$rh_f1$;

DO $rh_f2$
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_r text; v_r2 text;
  v_j jsonb; v_j2 jsonb; v_j3 jsonb;
  v_t1 uuid := pg_temp.uid('T1'); v_t2 uuid := pg_temp.uid('T2'); v_t3 uuid := pg_temp.uid('T3');
  v_t4 uuid := pg_temp.uid('T4'); v_t5 uuid := pg_temp.uid('T5');
  v_u uuid := pg_temp.uid('U'); v_n uuid := pg_temp.uid('N');
  v_c1 uuid; v_c2 uuid; v_c3 uuid;
  v_d1 uuid; v_d2 uuid; v_d3 uuid;
  v_k1 uuid := gen_random_uuid(); v_k2 uuid := gen_random_uuid();
  v_key text; v_code text; v_code2 text;
  v_id1 uuid; v_id2 uuid; v_id3 uuid;
  v_s1 uuid; v_s2 uuid; v_s3 uuid; v_sp uuid;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid;
  v_q1 uuid; v_q2 uuid;
  v_x bigint; v_x2 bigint; v_i integer;
  v_at timestamptz;
  v_from timestamptz := now() - interval '2 days';
  v_to timestamptz := now() + interval '1 day';
BEGIN
  BEGIN

    PERFORM pg_temp.set_admin(v_t1, 'owner');
    PERFORM pg_temp.staff(v_t2, ARRAY['coupons.view', 'members.view']);
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d4')), 'OK', 'F2', 'M4 down');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d3')), 'OK', 'F2', 'M3 down');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d2')), 'OK', 'F2', 'M2 down(쿠폰 행 없음)');
    v_log := v_log || pg_temp.want(pg_temp.try_sql(pg_temp.ctx('src_d1')), 'OK', 'F2', 'M1 down(CHECK 구역 — light)');
    v_log := v_log || pg_temp.ensure(to_regclass('public.coupons') IS NULL AND to_regclass('public.coupon_redemptions') IS NULL
      AND NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
                       AND p.proname IN ('redeem_coupon', 'credit_source_origin_category', 'set_coupon_policy', 'coupon_normalize_code'))
      AND NOT EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('coupon_policy', 'coupon_content')), 'F2', '쿠폰 표·함수·설정 키 없음');
    v_log := v_log || pg_temp.ensure((SELECT pg_get_constraintdef(c.oid) FROM pg_constraint c WHERE c.conrelid = 'public.credit_sources'::regclass
        AND c.conname = 'credit_sources_source_category_check') NOT LIKE '%coupon%'
      AND pg_temp.md5_of('public.report_credit_flow(timestamp with time zone,timestamp with time zone)') = '3a630c89da13d32af5bab179d550369c'
      AND pg_temp.md5_of('public.report_market_daily(timestamp with time zone,timestamp with time zone,text)') = '2fcea147de00247be1a9043335a2cd51'
      AND pg_temp.md5_of('public.replace_admin_permission_grants(uuid,uuid,jsonb)') = 'aa41cfbf523fc1a4f93aac37641476a9', 'F2',
      '분류 CHECK·보고 함수 2개·권한 교체 함수가 바탕 값으로');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_permission_grants g WHERE g.user_id = v_t2 AND g.permission = 'coupons.view') = 1, 'F2',
      'coupons.* 권한 행은 남음(28번 down 관례)');
    RESET ROLE;
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'F2', m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT 'F2', x FROM unnest(v_locks) x;
END
$rh_f2$;

-- ===== Z: 경우 밖에 남은 리허설 흔적 없음(ROLLBACK 전) =====
DO $rh_leftover$
BEGIN
  IF (SELECT count(*) FROM public.coupons) <> 0 OR (SELECT count(*) FROM public.coupon_redemptions) <> 0
     OR (SELECT count(*) FROM public.credit_sources s WHERE s.source_category = 'coupon') <> 0
     OR (SELECT count(*) FROM public.admin_permission_grants g WHERE left(g.permission, 8) = 'coupons.') <> 0
     OR (SELECT count(*) FROM public.profiles p
          WHERE p.id IN (SELECT c.v::uuid FROM _rh_ctx c WHERE c.k IN ('T1', 'T2', 'T3', 'T4', 'T5', 'N', 'U'))
            AND (p.is_admin IS TRUE OR p.withdrawn_at IS NOT NULL)) <> 0
     OR (SELECT count(*) FROM public.pricing_plans pp WHERE pp.name = 'rh30 리허설 요금제') <> 0
     OR (SELECT count(*) FROM public.payment_orders o WHERE o.order_id LIKE 'rh30-%') <> 0
     OR (SELECT count(*) FROM public.market_refund_requests r WHERE r.reason = 'rh30') <> 0
     OR (SELECT count(*) FROM public.admin_events e WHERE e.kind = 'coupon_policy_changed') <> 0
     OR (SELECT s.value -> 'redeemEnabled' FROM public.system_settings s WHERE s.key = 'coupon_policy') IS DISTINCT FROM 'false'::jsonb THEN
    RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 남은 리허설 행·바뀐 역할·설정이 있다';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('Z', '경우 밖 흔적 없음: 쿠폰·수령·쿠폰 원천·coupons.* 권한 행 0, 시험 계정 역할 그대로, 가짜 요금제·주문·환불 요청·대표 알림 0, 회원 입력 꺼짐');
END
$rh_leftover$;

-- ===== 잠금·시간(계획 8-4 통과 기준: 기존 표 잠금 = 기대 목록, 걸린 시간 ≤ 10초) =====
DO $rh_finish$
DECLARE
  v_expected constant text := 'credit_sources:AccessExclusiveLock, profiles:AccessExclusiveLock';
  v_raw text;
  v_eff text;
  v_ms numeric;
BEGIN
  INSERT INTO _rh_locks (test, lock) SELECT 'top', x FROM unnest(pg_temp.lock_list()) x;
  SELECT string_agg(DISTINCT l.lock, ', ' ORDER BY l.lock) INTO v_raw FROM _rh_locks l;
  SELECT string_agg(t.rel || ':' || t.mode, ', ' ORDER BY t.rel) INTO v_eff
    FROM (SELECT split_part(l.lock, ':', 1) AS rel,
                 (array_agg(split_part(l.lock, ':', 2) ORDER BY pg_temp.mode_rank(split_part(l.lock, ':', 2)) DESC))[1] AS mode
            FROM _rh_locks l GROUP BY 1) t;
  v_ms := round(extract(epoch FROM clock_timestamp() - now()) * 1000);
  INSERT INTO _rh_log (test, msg, payload) VALUES ('locks', '기존 표 잠금(표별 가장 강한 단계): ' || COALESCE(v_eff, '없음'),
    jsonb_build_object('raw', v_raw, 'effective', v_eff, 'expected', v_expected));
  INSERT INTO _rh_log (test, msg, payload) VALUES ('time', '걸린 시간 ' || v_ms || 'ms(ROLLBACK 전)', jsonb_build_object('ms', v_ms));
  IF v_eff IS DISTINCT FROM v_expected THEN
    PERFORM pg_temp.fail('locks', '기존 표 잠금이 기대와 다름: ' || COALESCE(v_eff, '없음') || ' / 기대 ' || v_expected || ' / 전체 ' || COALESCE(v_raw, ''));
  END IF;
  IF v_ms > 10000 THEN
    PERFORM pg_temp.fail('time', '10초 넘음(' || v_ms || 'ms) — 경우를 나눈다');
  END IF;
END
$rh_finish$;

SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
