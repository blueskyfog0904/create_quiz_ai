-- 28번 묶음 리허설: E — 기한 하루 전 알림: 적용 직후(E0)·고르기·잡기·풀기(E1)·예약 실행·스크립트의 알림 블록·down(E2)
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle28_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle28_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: 결제가 한가한 시간에(28번 본 마이그레이션과 알림 틀을 함께 적용해 주문·동의 기록 표를 ROLLBACK 까지 잠근다 — 한 호출 10초 제한). 이력 표는 쓰지 않는다.
BEGIN;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
SET LOCAL transaction_timeout = '10s';
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL, payload jsonb) ON COMMIT DROP;
CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
GRANT ALL ON _rh_log, _rh_ctx TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq TO PUBLIC;

CREATE FUNCTION pg_temp.ctx_set(p_k text, p_v text) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO _rh_ctx (k, v) VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v
$f$;
CREATE FUNCTION pg_temp.ctx(p_k text) RETURNS text LANGUAGE sql AS $f$ SELECT v FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.uid(p_k text) RETURNS uuid LANGUAGE sql AS $f$ SELECT v::uuid FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.fail(p_test text, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'RH FAIL [%] %', p_test, left(p_msg, 850);
END $f$;
-- 동적 SQL 을 실행하고 'OK' 또는 'ERR 메시지'(앞 300자)를 돌려준다. 실패하면 그 문장의 변경은 되돌려진다.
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
CREATE FUNCTION pg_temp.expect(p_actual text, p_prefix text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_actual IS NULL OR p_actual NOT LIKE p_prefix || '%' THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 "' || p_prefix || '", 실제 "' || left(coalesce(p_actual, 'NULL'), 400) || '"');
  END IF;
  RETURN p_msg || ' → ' || left(p_actual, 160);
END $f$;
-- 함수 응답(jsonb)의 code 가 기대와 같은지
CREATE FUNCTION pg_temp.code(p_result jsonb, p_code text, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF COALESCE(p_result ->> 'code', CASE WHEN (p_result ->> 'ok') = 'true' THEN 'OK' END) IS DISTINCT FROM p_code THEN
    PERFORM pg_temp.fail(p_test, p_msg || ' — 기대 ' || p_code || ', 실제 ' || left(coalesce(p_result::text, 'NULL'), 400));
  END IF;
  RETURN p_msg || ' → ' || p_code;
END $f$;
CREATE FUNCTION pg_temp.ensure(p_cond boolean, p_test text, p_msg text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_test, p_msg);
  END IF;
  RETURN p_msg;
END $f$;
CREATE FUNCTION pg_temp.subst_once(p_src text, p_from text, p_to text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_from = '' OR (length(p_src) - length(replace(p_src, p_from, ''))) / length(p_from) <> 1 THEN
    RAISE EXCEPTION 'RH FAIL copy line not found exactly once: %', left(p_from, 200);
  END IF;
  RETURN replace(p_src, p_from, p_to);
END $f$;
-- 스크립트 DO 블록의 상수 줄을 바꿔 실행한다. p_pairs = {줄, 바꿀 줄, 줄, 바꿀 줄, …}
CREATE FUNCTION pg_temp.run_script(p_src text, VARIADIC p_pairs text[]) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_sql text := p_src;
  i integer := 1;
BEGIN
  WHILE i < cardinality(p_pairs) LOOP
    v_sql := pg_temp.subst_once(v_sql, p_pairs[i], p_pairs[i + 1]);
    i := i + 2;
  END LOOP;
  RETURN pg_temp.try_sql(v_sql);
END $f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;
CREATE FUNCTION pg_temp.policy() RETURNS jsonb LANGUAGE sql AS $f$ SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy' $f$;
CREATE FUNCTION pg_temp.set_policy(p_value jsonb) RETURNS void LANGUAGE sql AS $f$
  UPDATE public.system_settings SET value = p_value WHERE key = 'market_purchase_policy'
$f$;
CREATE FUNCTION pg_temp.policy_md5() RETURNS text LANGUAGE sql AS $f$ SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy' $f$;
-- 자료 동의 지문(2판 묶음) — 닫혀 있으면 NULL
CREATE FUNCTION pg_temp.fp(p_value jsonb) RETURNS text LANGUAGE sql AS $f$
  SELECT public.build_checkout_consent_v2('market', p_value, (p_value ->> 'refundDays')::integer) -> 'details' ->> 'noticeSha256'
$f$;
-- 두 일수를 켠 정책 값(시험용): 지금 값에 두 일수와 다운로드 기간 요약 줄만 더한다
CREATE FUNCTION pg_temp.policy_on(p_hold jsonb, p_after jsonb) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT v || jsonb_build_object('downloadHoldDays', p_hold, 'downloadAfterDays', p_after,
    'consentSummary', (v -> 'consentSummary') || jsonb_build_object('downloadPeriod', '보관 {자료보관기간} 받은 뒤 {자료다운로드기간}'))
    FROM (SELECT pg_temp.policy() AS v) s
$f$;
-- 마감 식(환불과 같은 식): 기준 시각의 한국 날짜 다음 날부터 N 일째 되는 날 24:00
CREATE FUNCTION pg_temp.deadline(p_at timestamptz, p_days integer) RETURNS timestamptz LANGUAGE sql AS $f$
  SELECT ((((p_at AT TIME ZONE 'Asia/Seoul')::date + p_days + 1)::timestamp) AT TIME ZONE 'Asia/Seoul')
$f$;
-- 고른 날의 24:00(한국 시간)
CREATE FUNCTION pg_temp.day_end(p_day date) RETURNS timestamptz LANGUAGE sql AS $f$ SELECT ((p_day + 1)::timestamp AT TIME ZONE 'Asia/Seoul') $f$;
CREATE FUNCTION pg_temp.ord(p_id uuid) RETURNS public.market_purchase_orders LANGUAGE sql AS $f$
  SELECT o FROM public.market_purchase_orders o WHERE o.id = p_id
$f$;
-- 가짜 주문: 결제 묶음 + (p_ack 이면) 동의 기록 + 주문. 세 숫자는 주문 값 채우기 트리거가 동의 기록에서 읽어 넣는다.
CREATE FUNCTION pg_temp.fake_order(p_user uuid, p_type text, p_created timestamptz, p_refund integer, p_hold integer, p_after integer,
                                   p_ack boolean DEFAULT true)
RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_key uuid := gen_random_uuid();
  v_batch uuid;
  v_id uuid;
BEGIN
  INSERT INTO public.market_checkout_batches (user_id, mode, idempotency_key, request_payload, total_credits, result_payload, created_at)
  VALUES (p_user, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb, p_created) RETURNING id INTO v_batch;
  IF p_ack THEN
    INSERT INTO public.market_purchase_notice_acks (user_id, idempotency_key, notice_sha256, notice_text, refund_days,
                                                    download_hold_days, download_after_days)
    VALUES (p_user, v_key, repeat('a', 64), 'rh28', p_refund, p_hold, p_after);
  END IF;
  INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key, original_price_credits,
                                             charged_credits, checkout_batch_id, created_at)
  VALUES (pg_temp.ctx('subject'), p_user, pg_temp.uid('item'), p_type, 'rh28-' || v_key::text, 10, 10, v_batch, p_created)
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 가짜 다운로드 기록(유료 파일 기록 꼴). 권리 행은 active 가 아닌 것으로 만들어 유일 색인과 부딪치지 않는다.
CREATE FUNCTION pg_temp.fake_entitlement(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_entitlements (workspace_subject, user_id, item_id, scope, source_order_id, status)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'item', o.id, 'refunded' FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.download_sql(p_order uuid, p_entitlement uuid, p_at timestamptz) RETURNS text LANGUAGE sql AS $f$
  SELECT format('INSERT INTO public.market_download_events (user_id, item_id, asset_kind, workspace_subject, event_target_type, order_id, '
    || 'entitlement_id, subproduct_file_id, created_at) SELECT o.user_id, o.item_id, %L, o.workspace_subject, %L, o.id, %L::uuid, %L::uuid, %L::timestamptz '
    || 'FROM public.market_purchase_orders o WHERE o.id = %L::uuid', 'subproduct_file', 'subproduct_file', p_entitlement, pg_temp.ctx('file'), p_at, p_order)
$f$;
CREATE FUNCTION pg_temp.fake_request(p_order uuid, p_created timestamptz) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_refund_requests (workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status,
                                             reason, created_at)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'v2_order', o.id, 10, 'pending', 'rh28', p_created
    FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
-- 환불 거부 UPDATE(TS 가 서비스 키로 하는 꼴 그대로 — src/lib/market-refunds.ts rejectMarketRefund)
CREATE FUNCTION pg_temp.reject_sql(p_request uuid, p_status text DEFAULT 'rejected') RETURNS text LANGUAGE sql AS $f$
  SELECT format('UPDATE public.market_refund_requests SET status = %L, reject_code = %L, admin_note = %L, processed_by = %L::uuid, processed_at = now() '
    || 'WHERE id = %L::uuid AND status = %L', p_status, 'OTHER', 'rh28', pg_temp.ctx('owner'), p_request, 'pending')
$f$;

-- 시행 스크립트가 보는 약관 상태·옛 환불 기간 표현을 거래 안에서만 맞춘다(약관 개정이 시행되고 대표가 글을 고친 뒤의 모습).
--   조항 글 조각은 시행 스크립트 상수와 같은 글이다. 약관 고지 기간이라 본문이 잠겨 있으면 'ERR …'를 돌려주고, 그 경우는 건너뛴다.
CREATE FUNCTION pg_temp.terms_ready(p_days integer) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}',
      to_jsonb((value -> 'policyDocuments' -> 'serviceTerms' ->> 'content') || chr(10) || '구매 자료를 받을 수 있는 기간은 다음과 같으며, 일수는 상품 화면과 결제 화면에 표시합니다.')),
      '{policyDocuments,refundPolicy,content}', to_jsonb(replace(value -> 'policyDocuments' -> 'refundPolicy' ->> 'content',
        format('받지 않은 자료는 구매일 다음 날부터 %s일째 되는 날 24시까지 환불을 신청할 수 있습니다.', p_days),
        '받지 않은 자료는 구매일 다음 날부터 7일째 되는 날 24시까지 환불을 신청할 수 있습니다.')))
   WHERE key = 'site_footer_content';
  UPDATE public.system_settings SET value = jsonb_set(value, '{refund_items}', replace((value -> 'refund_items')::text, '30일째 되는 날까지', '안내된 환불 기간까지')::jsonb)
   WHERE key = 'pricing_page_content';
  UPDATE public.system_settings SET value = jsonb_set(value, '{texts}', replace((value -> 'texts')::text, '구매 뒤 30일 안', '구매할 때 안내된 환불 기간 안')::jsonb)
   WHERE key = 'member_suspension_policy';
  RETURN 'OK';
EXCEPTION WHEN OTHERS THEN
  RETURN 'ERR ' || left(SQLERRM, 300);
END $f$;

SELECT pg_temp.ctx_set('src_migration', $rh_src_migration$-- 28번 묶음: 구매 자료 다운로드 기간(보관 일수·받은 뒤 일수)과 환불 기간의 주문 고정(계획 docs/plan-bundle28-download-period.md 3절·7-2·7-3·9절·12-1 — 4판에서 3-5 의 거부 뒤 연장만 고쳤다. 기간 숫자는 이 파일에 없다).
-- 만드는 것:
--   1. 열: market_purchase_orders(refund_period_days·download_hold_days·download_after_days·download_first_at·download_expires_at),
--      market_purchase_notice_acks(download_hold_days·download_after_days). 모두 NULL 허용·기본값 없음(표를 다시 쓰지 않는다). 열은 down 이 지우지 않는다(증빙).
--   2. 기존 주문의 refund_period_days 채우기: 그 주문의 동의 기록이 있으면 기록의 refund_days, 없으면 적용 시점의 설정 값(숫자를 이 파일에 적지 않는다).
--      다운로드 열 네 개는 기존 주문에 채우지 않는다(이미 산 자료는 기한 없음 — 계획 4절).
--   3. 새 함수: 설정 읽기 market_purchase_download_hold_days·market_purchase_download_after_days(내부용),
--      트리거 함수 4개(모두 SECURITY DEFINER — 서비스 키의 쓰기에서 돌고, 그 역할은 market_refund_deadline 을 실행할 수 없다. 계획 3-8),
--      admin_extend_market_download(관리자 [기한 다시 열기], service_role 만).
--   4. 트리거 4개: 주문 BEFORE INSERT(값 채우기), 다운로드 기록 AFTER INSERT(처음 받을 때 찍기), 주문 BEFORE UPDATE(찍힌 값 가드),
--      환불 요청 AFTER UPDATE OF status(환불 없이 끝나면 막혀 있던 시간만큼 기한 연장 — 끝난 날부터 그 주문의 일수로 다시 센 기한보다 이르지 않게. 4판).
--   5. 재정의(서명·권한 그대로, 운영 정의에서 필요한 곳만 바꿈): build_checkout_consent_v2·record_purchase_notice_ack(새 자리표시 둘·요약 줄
--      downloadPeriod·합계 한도 340·두 일수 기록·옛 키 다시 쓰기 막기), market_partial_refund_calc·admin_exception_market_refund·member_refund_deadlines
--      (환불 기간을 주문에 고정된 값으로), replace_admin_permission_grants(권한 이름 purchase.periods.manage).
-- 설정 값은 바꾸지 않는다(두 일수 없음 = 기간 없음, 환불 기간 그대로). 이 파일만 적용한 상태에서는 회원 화면·결제·환불·다운로드가 지금과 같다:
--   새 동의 함수는 지금 저장된 값에 지금과 같은 원문·지문을 내고(VERIFY 가 적용 전·뒤 지문을 대조), 새 주문의 다운로드 열은 NULL, 환불 기간은 동의한 값이다.
-- 순서: 이 묶음은 DB 가 먼저다(새 코드가 주문의 새 열을 읽는다 — 계획 12-4). 이 파일 적용 → 준비 스크립트 → 코드 배포 → (약관 시행 뒤) 시행 스크립트.
-- 함수 지문은 md5(pg_get_functiondef(oid)) — 9~12번과 같은 측정. 사전 값이 다르면 멈춘다(바탕 값이나 이 파일의 새 값만 받는다).
-- 잠금: 주문·동의 기록 표에 ACCESS EXCLUSIVE(열 추가 — 거래 끝까지 읽기도 막음), 다운로드 기록·환불 요청 표에 SHARE ROW EXCLUSIVE(트리거).
--   결제·환불 승인·관리자 구매 고지 저장·권한 저장이 없는 한가한 시간에 짧게 적용하고, 잡지 못하면(lock_timeout 3초) 전체가 취소된다.
-- 다시 적용: down 없이 같은 파일을 다시 실행해도 멈추지 않는다(IF NOT EXISTS·CREATE OR REPLACE, 사전 검사가 이 파일의 새 값도 받는다).
-- 되돌리기: supabase/rollback/20261228100000_market_download_period_down.sql(끄기 스크립트 → 코드 되돌리기 → down 순서, 계획 12-5).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
-- 잠그는 순서: 환불 요청 → 다운로드 기록 → 동의 기록 → 주문(앱이 잡는 순서와 같게 — 자식 표 다음에 주문)
LOCK TABLE public.market_refund_requests IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_purchase_notice_acks IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_purchase_orders IN ACCESS EXCLUSIVE MODE;

-- 0. 사전 점검과 적용 전 값 적어 두기 ---------------------------------------------------------------------------
DROP TABLE IF EXISTS pg_temp._b28_before;
DROP TABLE IF EXISTS pg_temp._b28_deadlines;
CREATE TEMP TABLE _b28_before (k text PRIMARY KEY, v text) ON COMMIT DROP;
CREATE TEMP TABLE _b28_deadlines (order_id uuid PRIMARY KEY, deadline timestamptz) ON COMMIT DROP;

DO $precheck_market_download_period$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-11-30 운영), 이 파일의 새 값}
  v_changed text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '3fd97051955741db213297804131c1e3', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', '9d2cb23a7aa16e45970525248bcc4435', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'fcead81dd4a7ca09a1da004b69bbd545', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'af93b0e327efbf8ccaaef88994a84785', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', 'ffa91d2e37f149d09e943000d238622b', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '2aec7f5608ff1245649fce57f2087a17', 'aa41cfbf523fc1a4f93aac37641476a9']
  ];
  -- 그대로여야 함(계획 12-1 의 7. 새 트리거·함수가 부르거나, 28번이 고치지 않기로 한 결제·환불 함수)
  v_same text[][] := ARRAY[
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.evaluate_market_targets(uuid,jsonb)', '56f84c9673e7663b5f14c10d2bf890d9'],
    ARRAY['public.approve_market_refund(uuid,uuid,text,integer)', '5039e98d8060a72f40b93e5f4db00417'],
    ARRAY['public.market_rebuild_order_entitlements(uuid,uuid)', 'b31aa97574df6a44a3be23e83bd10ecd'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_purchase_refund_days()', '5d4030e7bedbace6189cefed80c3d27b'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a'],
    ARRAY['public.build_market_cart_texts(jsonb)', '604251e0a0b5f85b58aaeccb0c593d05'],
    ARRAY['public.record_point_charge_checkout_ack(uuid,uuid,uuid,integer,integer,text)', '4b23fdf6b9c7bcf76e39ee5b7b1a629f'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_md5 text;
  v_has_columns boolean;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_changed, 1) LOOP
    IF to_regprocedure(v_changed[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_changed[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_changed[i][1])));
    IF v_md5 IS DISTINCT FROM v_changed[i][2] AND v_md5 IS DISTINCT FROM v_changed[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_changed[i][1], v_md5;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_same[i][1],
        CASE WHEN to_regprocedure(v_same[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) END;
    END IF;
  END LOOP;
  -- 기존 주문의 환불 기간을 채울 값(설정)이 읽혀야 한다
  IF public.market_purchase_refund_days() IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_purchase_policy.refundDays is not readable';
  END IF;
  IF to_regclass('public.market_checkout_batches') IS NULL OR to_regclass('public.support_tickets') IS NULL
     OR to_regclass('public.admin_permission_grants') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_checkout_batches / support_tickets / admin_permission_grants missing';
  END IF;

  -- 적용 전 값(VERIFY 가 적용 뒤와 대조한다): 자료·충전 동의 지문, 다운로드 열에 값이 있는 행 수, 완료 주문의 환불 마감
  INSERT INTO _b28_before (k, v)
  SELECT 'market_notice_sha256',
         public.build_checkout_consent_v2('market', s.value, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256'
    FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  INSERT INTO _b28_before (k, v)
  SELECT 'point_notice_sha256',
         public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
    FROM public.system_settings s WHERE s.key = 'point_charge_policy';
  v_has_columns := (SELECT count(*) FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
                       AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days', 'download_first_at',
                                           'download_expires_at')) = 5;
  IF v_has_columns THEN
    -- 다시 적용: 열이 이미 있다(28번 함수가 주문의 값으로 세고 있었다)
    EXECUTE $q$INSERT INTO _b28_before (k, v)
               SELECT 'download_rows', count(*)::text FROM public.market_purchase_orders
                WHERE download_hold_days IS NOT NULL OR download_after_days IS NOT NULL OR download_first_at IS NOT NULL
                   OR download_expires_at IS NOT NULL$q$;
    EXECUTE $q$INSERT INTO _b28_deadlines (order_id, deadline)
               SELECT o.id, public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, public.market_purchase_refund_days()))
                 FROM public.market_purchase_orders o WHERE o.status = 'completed'$q$;
  ELSE
    INSERT INTO _b28_before (k, v) VALUES ('download_rows', '0');
    INSERT INTO _b28_deadlines (order_id, deadline)
    SELECT o.id, public.market_refund_deadline(o.created_at, public.market_purchase_refund_days())
      FROM public.market_purchase_orders o WHERE o.status = 'completed';
  END IF;
END;
$precheck_market_download_period$;

-- [28번] 시작 ---------------------------------------------------------------------------------------------------
-- 1. 열과 제약(계획 3-1) ----------------------------------------------------------------------------------------
ALTER TABLE public.market_purchase_orders
  ADD COLUMN IF NOT EXISTS refund_period_days integer,
  ADD COLUMN IF NOT EXISTS download_hold_days integer,
  ADD COLUMN IF NOT EXISTS download_after_days integer,
  ADD COLUMN IF NOT EXISTS download_first_at timestamptz,
  ADD COLUMN IF NOT EXISTS download_expires_at timestamptz;
ALTER TABLE public.market_purchase_notice_acks
  ADD COLUMN IF NOT EXISTS download_hold_days integer,
  ADD COLUMN IF NOT EXISTS download_after_days integer;

DO $add_download_period_checks$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_orders'::regclass
                  AND conname = 'market_purchase_orders_refund_period_days_check') THEN
    ALTER TABLE public.market_purchase_orders
      ADD CONSTRAINT market_purchase_orders_refund_period_days_check
      CHECK (refund_period_days IS NULL OR refund_period_days BETWEEN 1 AND 3650);
  END IF;
  -- 보관 일수·받은 뒤 일수·기한은 셋 다 NULL(기한 없음)이거나 셋 다 값. download_first_at 은 묶지 않는다(끄기 뒤 푼 주문에도 기록으로 남는다).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_orders'::regclass
                  AND conname = 'market_purchase_orders_download_period_check') THEN
    ALTER TABLE public.market_purchase_orders
      ADD CONSTRAINT market_purchase_orders_download_period_check
      CHECK (num_nonnulls(download_hold_days, download_after_days, download_expires_at) IN (0, 3)
             AND (download_hold_days IS NULL OR download_hold_days BETWEEN 1 AND 3650)
             AND (download_after_days IS NULL OR download_after_days BETWEEN 1 AND 3650));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_notice_acks'::regclass
                  AND conname = 'market_purchase_notice_acks_download_days_check') THEN
    ALTER TABLE public.market_purchase_notice_acks
      ADD CONSTRAINT market_purchase_notice_acks_download_days_check
      CHECK (num_nonnulls(download_hold_days, download_after_days) IN (0, 2)
             AND (download_hold_days IS NULL OR download_hold_days BETWEEN 1 AND 3650)
             AND (download_after_days IS NULL OR download_after_days BETWEEN 1 AND 3650));
  END IF;
END;
$add_download_period_checks$;

COMMENT ON COLUMN public.market_purchase_orders.refund_period_days IS '28번: 그 주문의 환불 기간(일). 구매 때 동의한 값으로 고정(기존 주문은 적용 시점의 값).';
COMMENT ON COLUMN public.market_purchase_orders.download_hold_days IS '28번: 그 주문의 보관 일수(처음 받기 전 기한). NULL 이면 기간 없는 주문.';
COMMENT ON COLUMN public.market_purchase_orders.download_after_days IS '28번: 그 주문의 받은 뒤 일수(처음 받은 뒤 기한). NULL 이면 기간 없는 주문.';
COMMENT ON COLUMN public.market_purchase_orders.download_first_at IS '28번: 이 주문의 자료를 처음 받은 시각(다운로드 기록 트리거가 한 번 찍는다).';
COMMENT ON COLUMN public.market_purchase_orders.download_expires_at IS '28번: 지금 유효한 다운로드 기한. NULL 이면 기한 없음. 처음 받을 때 다시 찍히고 그 뒤에는 늦추기만 한다.';
COMMENT ON COLUMN public.market_purchase_notice_acks.download_hold_days IS '28번: 동의한 글에 채운 보관 일수(기간이 없던 때의 동의는 NULL).';
COMMENT ON COLUMN public.market_purchase_notice_acks.download_after_days IS '28번: 동의한 글에 채운 받은 뒤 일수(기간이 없던 때의 동의는 NULL).';

-- 2. 기존 주문의 환불 기간 채우기(계획 4절·7-2). 가드 트리거를 만들기 전에 한다(다시 적용 때는 빈 행만 — 가드가 NULL → 값은 허용).
--    이 UPDATE 는 updated_at 트리거 때문에 그 주문들의 updated_at 을 적용 시각으로 바꾼다.
UPDATE public.market_purchase_orders o
   SET refund_period_days = COALESCE(
         (SELECT a.refund_days
            FROM public.market_checkout_batches b
            JOIN public.market_purchase_notice_acks a ON a.user_id = b.user_id AND a.idempotency_key = b.idempotency_key
           WHERE b.id = o.checkout_batch_id),
         public.market_purchase_refund_days())
 WHERE o.refund_period_days IS NULL;

-- 3. 새 함수 ----------------------------------------------------------------------------------------------------
-- 3-1. 설정 읽기(market_purchase_refund_days 와 같은 꼴 — 1~3650 정수가 아니거나 없으면 NULL). 내부용이라 실행 권한은 아무에게도 주지 않는다.
CREATE OR REPLACE FUNCTION public.market_purchase_download_hold_days()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_download_hold_days$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'downloadHoldDays') = 'number'
            AND (s.value ->> 'downloadHoldDays')::numeric = trunc((s.value ->> 'downloadHoldDays')::numeric)
            AND (s.value ->> 'downloadHoldDays')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'downloadHoldDays')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_purchase_policy'
$fn_market_purchase_download_hold_days$;

CREATE OR REPLACE FUNCTION public.market_purchase_download_after_days()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_download_after_days$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'downloadAfterDays') = 'number'
            AND (s.value ->> 'downloadAfterDays')::numeric = trunc((s.value ->> 'downloadAfterDays')::numeric)
            AND (s.value ->> 'downloadAfterDays')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'downloadAfterDays')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_purchase_policy'
$fn_market_purchase_download_after_days$;

-- 3-2. 주문이 생길 때 세 숫자와 보관 기한을 채운다(계획 3-2). 결제 함수 checkout_market_selection 은 고치지 않는다.
CREATE OR REPLACE FUNCTION public.market_purchase_orders_fill_periods()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_orders_fill_periods$
DECLARE
  v_found boolean := false;
  v_refund integer;
  v_hold integer;
  v_after integer;
BEGIN
  -- ① 그 결제의 동의 기록(주문 → 결제 묶음 → 동의 기록)이 있으면 기록의 값을 그대로 쓴다. 다운로드 두 일수가 NULL 이면 NULL(기한 없음)이다.
  --    지금 설정으로 메우지 않는다 — 주문에는 회원이 보고 동의한 숫자가 들어가야 한다(COALESCE(기록의 일수, 지금 설정) 으로 고치면 안 된다).
  IF NEW.checkout_batch_id IS NOT NULL THEN
    SELECT a.refund_days, a.download_hold_days, a.download_after_days INTO v_refund, v_hold, v_after
      FROM public.market_checkout_batches b
      JOIN public.market_purchase_notice_acks a ON a.user_id = b.user_id AND a.idempotency_key = b.idempotency_key
     WHERE b.id = NEW.checkout_batch_id;
    v_found := FOUND;
  END IF;
  -- ② 동의 기록이 없을 때만 그 순간의 설정 값을 쓴다(지금은 결제 route 가 동의 기록을 강제해 쓰일 일이 없다).
  --    주의: 옛 날짜(created_at)로 주문을 만드는 이전·백필 INSERT 가 이 갈래를 타면 기한이 '옛 구매일 + 보관 일수'로 계산돼
  --    만들자마자 다운로드 기간이 끝난 주문이 된다. 그런 INSERT 를 만들 때는 다운로드 세 열을 어떻게 둘지 그 작업에서 따로 정한다.
  IF NOT v_found THEN
    v_refund := public.market_purchase_refund_days();
    v_hold := public.market_purchase_download_hold_days();
    v_after := public.market_purchase_download_after_days();
  END IF;
  -- 두 다운로드 일수 가운데 하나라도 NULL 이면 둘 다 NULL 로 본다(설정이 깨져 하나만 읽혀도 '셋 다 NULL 이거나 셋 다 값' 제약에 걸리지 않게).
  IF v_hold IS NULL OR v_after IS NULL THEN
    v_hold := NULL;
    v_after := NULL;
  END IF;
  NEW.refund_period_days := v_refund;
  NEW.download_hold_days := v_hold;
  NEW.download_after_days := v_after;
  NEW.download_first_at := NULL;
  NEW.download_expires_at := CASE WHEN v_hold IS NOT NULL THEN public.market_refund_deadline(NEW.created_at, v_hold) END;
  RETURN NEW;
END;
$fn_market_purchase_orders_fill_periods$;

-- 3-3. 처음 받을 때 주문에 시각과 '받은 날 + 받은 뒤 일수' 기한을 찍는다(계획 3-3). 이미 받았거나 기간 없는 주문이면 0줄이라 아무 일도 없다.
--    같은 주문의 기록이 거의 동시에 들어오면 뒤쪽은 주문 행 잠금을 기다렸다가 바뀐 행으로 조건을 다시 봐 0줄이 된다.
CREATE OR REPLACE FUNCTION public.market_download_events_mark_first_download()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_events_mark_first_download$
BEGIN
  UPDATE public.market_purchase_orders o
     SET download_first_at = NEW.created_at,
         download_expires_at = public.market_refund_deadline(NEW.created_at, o.download_after_days)
   WHERE o.id = NEW.order_id
     AND o.download_first_at IS NULL
     AND o.download_after_days IS NOT NULL;
  RETURN NULL;
END;
$fn_market_download_events_mark_first_download$;

-- 3-4. 찍힌 값 가드(계획 3-4): '산 뒤에 줄이지 않는다'를 DB 에서도 지킨다. 새 열을 건드리지 않는 UPDATE(상태·환불 누계)는 그대로 통과한다.
CREATE OR REPLACE FUNCTION public.guard_market_purchase_orders_periods()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_purchase_orders_periods$
BEGIN
  -- 환불 기간: NULL → 값(채우기)만
  IF NEW.refund_period_days IS DISTINCT FROM OLD.refund_period_days AND OLD.refund_period_days IS NOT NULL THEN
    RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: refund_period_days';
  END IF;
  -- 처음 받은 시각: NULL → 값 한 번
  IF NEW.download_first_at IS DISTINCT FROM OLD.download_first_at AND OLD.download_first_at IS NOT NULL THEN
    RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_first_at';
  END IF;
  -- 두 일수: 그대로 두거나, 기한과 함께 세 열을 NULL 로 푸는 것만(끄기 뒤 대표 승인 UPDATE). 다른 숫자·기간 없는 주문에 값 넣기는 거절
  IF NEW.download_hold_days IS DISTINCT FROM OLD.download_hold_days
     OR NEW.download_after_days IS DISTINCT FROM OLD.download_after_days THEN
    IF NEW.download_hold_days IS NOT NULL OR NEW.download_after_days IS NOT NULL OR NEW.download_expires_at IS NOT NULL THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download days';
    END IF;
    RETURN NEW;
  END IF;
  -- 기한: 처음 받는 같은 UPDATE 에서는 '받은 날 + 받은 뒤 일수' 이상이면 통과(앞당겨져도 규칙상 정상), 그 밖에는 늦추기만
  IF NEW.download_expires_at IS DISTINCT FROM OLD.download_expires_at THEN
    IF OLD.download_expires_at IS NULL OR NEW.download_expires_at IS NULL THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at';
    END IF;
    IF OLD.download_first_at IS NULL AND NEW.download_first_at IS NOT NULL THEN
      IF NEW.download_expires_at < public.market_refund_deadline(NEW.download_first_at, NEW.download_after_days) THEN
        RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at before first download deadline';
      END IF;
    ELSIF NEW.download_expires_at < OLD.download_expires_at THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at cannot move earlier';
    END IF;
  END IF;
  RETURN NEW;
END;
$fn_guard_market_purchase_orders_periods$;

-- 3-5. 환불 신청이 환불 없이 끝나면(거부·취소·실패) 심사로 막혀 있던 시간만큼 기한을 늦춘다(계획 7-3).
--    새 기한 = 아래 둘 가운데 늦은 쪽. 한 문장 UPDATE 라 그 순간의 주문 행으로 계산한다
--    (처음 받기 찍기와 겹쳐도 옛 기한으로 계산한 값이 덮어쓰지 않는다). 기한 없는 주문·끝난 뒤의 신청·없는 주문은 0줄이라 조용히 끝난다.
--      ⓐ (지금 기한 + (끝난 시각 − 요청 created_at))이 든 한국 날짜의 24:00
--      ⓑ 끝난 날을 기준일로 다시 센 기한: 아직 받지 않은 주문은 그 주문의 보관 일수, 받은 주문은 받은 뒤 일수(4판 — 계획 7-3 '끝난 날부터 다시 세는 바닥').
--         보관 일수와 환불 기간이 같으면 환불 마감과 보관 기한이 같은 시각이라, 마지막 날에 신청해 기한 뒤에 거부된 주문은 ⓐ 만으로는
--         신청할 때 남아 있던 몇 분~몇 시간만 되돌려받는다. ⓑ 가 그 주문에 고정된 일수만큼을 보장한다(직원의 [기한 다시 열기] 한도와 같은 길이).
CREATE OR REPLACE FUNCTION public.market_refund_requests_extend_download()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_refund_requests_extend_download$
BEGIN
  UPDATE public.market_purchase_orders o
     SET download_expires_at = GREATEST(
           ((((o.download_expires_at + GREATEST(now() - NEW.created_at, interval '0')) AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp
             AT TIME ZONE 'Asia/Seoul'),
           public.market_refund_deadline(now(), CASE WHEN o.download_first_at IS NULL THEN o.download_hold_days ELSE o.download_after_days END))
   WHERE o.id = NEW.order_id
     AND o.status = 'completed'
     AND o.download_expires_at IS NOT NULL
     AND NEW.created_at < o.download_expires_at;
  RETURN NULL;
END;
$fn_market_refund_requests_extend_download$;

-- 3-6. 관리자 [기한 다시 열기](계획 6-3). download_expires_at 만 늦춘다(download_first_at 은 건드리지 않는다).
--    권한 확인은 예외 환불 함수와 같은 방식: 대표이거나 refunds.market 권한 행이 있는 관리자. 직원은 한 번에
--    '오늘 + 그 주문의 받은 뒤 일수'(받지 않은 주문이면 보관 일수)까지, 대표는 오늘부터 3650일까지. 본인 주문은 거절.
--    응답: {ok: true, order_id, expires_before, expires_after, started} | {ok: false, code[, details]}.
CREATE OR REPLACE FUNCTION public.admin_extend_market_download(p_admin_id uuid, p_order_id uuid, p_expected_expires_at timestamp with time zone, p_new_last_day date, p_reason text, p_support_ticket_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_extend_market_download$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_is_owner boolean;
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_started boolean;
  v_max_day date;
  v_new timestamptz;
BEGIN
  IF p_admin_id IS NULL OR p_order_id IS NULL OR p_expected_expires_at IS NULL OR p_new_last_day IS NULL
     OR char_length(v_reason) < 5 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
  END IF;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  END IF;
  IF v_order.user_id = p_admin_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'SELF_TARGET');
  END IF;

  SELECT (p.is_admin IS TRUE AND p.admin_role = 'owner') INTO v_is_owner FROM public.profiles p WHERE p.id = p_admin_id;
  v_is_owner := COALESCE(v_is_owner, false);
  IF NOT v_is_owner THEN
    PERFORM 1 FROM public.admin_permission_grants g
      WHERE g.user_id = p_admin_id AND g.permission = 'refunds.market' FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
    END IF;
  END IF;

  IF v_order.status <> 'completed' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_ELIGIBLE', 'details', jsonb_build_object('status', v_order.status));
  END IF;
  -- 기한 없는 주문(시행 전 구매)은 대상이 아니다
  IF v_order.download_expires_at IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NO_DOWNLOAD_PERIOD');
  END IF;
  -- 낙관적 잠금: 화면이 본 기한과 지금 기한이 같을 때만
  IF v_order.download_expires_at IS DISTINCT FROM p_expected_expires_at THEN
    RETURN jsonb_build_object('ok', false, 'code', 'EXPIRES_CHANGED', 'details',
      jsonb_build_object('expires_at', v_order.download_expires_at));
  END IF;
  IF p_support_ticket_id IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM public.support_tickets t WHERE t.id = p_support_ticket_id AND t.user_id = v_order.user_id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
  END IF;

  -- 새 기한 = 고른 날의 24:00(한국 시간). 지금 기한과 지금 시각보다 뒤여야 한다(늦추기만).
  v_new := ((p_new_last_day + 1)::timestamp AT TIME ZONE 'Asia/Seoul');
  IF NOT (v_new > v_order.download_expires_at AND v_new > now()) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NEW_DAY_INVALID', 'details',
      jsonb_build_object('expires_at', v_order.download_expires_at));
  END IF;
  v_started := v_order.download_first_at IS NOT NULL;
  v_max_day := v_today + CASE WHEN v_is_owner THEN 3650
                              WHEN v_started THEN v_order.download_after_days
                              ELSE v_order.download_hold_days END;
  IF p_new_last_day > v_max_day THEN
    RETURN jsonb_build_object('ok', false, 'code', 'LIMIT_EXCEEDED', 'details', jsonb_build_object('max_last_day', v_max_day));
  END IF;

  UPDATE public.market_purchase_orders SET download_expires_at = v_new WHERE id = v_order.id;
  PERFORM public.record_admin_audit(p_admin_id, 'market_download_extend', 'market_purchase_order', v_order.id::text,
    v_order.user_id, NULL, v_reason,
    jsonb_build_object('order_id', v_order.id, 'expires_before', v_order.download_expires_at, 'expires_after', v_new,
                       'started', v_started, 'reason_length', char_length(v_reason), 'support_ticket_id', p_support_ticket_id),
    NULL);
  RETURN jsonb_build_object('ok', true, 'order_id', v_order.id, 'expires_before', v_order.download_expires_at,
                            'expires_after', v_new, 'started', v_started);
END;
$fn_admin_extend_market_download$;

-- 실행 권한: 설정 읽기·트리거 함수는 아무에게도 주지 않는다(트리거가 도는 데에는 쓰는 역할의 실행 권한이 필요하지 않다 — 계획 3-8).
REVOKE ALL ON FUNCTION public.market_purchase_download_hold_days() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_purchase_download_after_days() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_purchase_orders_fill_periods() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_events_mark_first_download() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.guard_market_purchase_orders_periods() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_refund_requests_extend_download() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_extend_market_download(uuid, uuid, timestamptz, date, text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_extend_market_download(uuid, uuid, timestamptz, date, text, uuid) TO service_role;

-- 4. 트리거 4개(계획 12-1 의 4) -----------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_market_purchase_orders_fill_periods ON public.market_purchase_orders;
CREATE TRIGGER trg_market_purchase_orders_fill_periods
  BEFORE INSERT ON public.market_purchase_orders
  FOR EACH ROW EXECUTE FUNCTION public.market_purchase_orders_fill_periods();

DROP TRIGGER IF EXISTS guard_market_purchase_orders_periods ON public.market_purchase_orders;
CREATE TRIGGER guard_market_purchase_orders_periods
  BEFORE UPDATE ON public.market_purchase_orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_purchase_orders_periods();

DROP TRIGGER IF EXISTS trg_market_download_events_first_download ON public.market_download_events;
CREATE TRIGGER trg_market_download_events_first_download
  AFTER INSERT ON public.market_download_events
  FOR EACH ROW WHEN (NEW.event_target_type = 'subproduct_file' AND NEW.order_id IS NOT NULL)
  EXECUTE FUNCTION public.market_download_events_mark_first_download();

DROP TRIGGER IF EXISTS trg_market_refund_requests_extend_download ON public.market_refund_requests;
CREATE TRIGGER trg_market_refund_requests_extend_download
  AFTER UPDATE OF status ON public.market_refund_requests
  FOR EACH ROW WHEN (OLD.status = 'pending' AND NEW.status IN ('rejected', 'canceled', 'failed') AND NEW.order_id IS NOT NULL)
  EXECUTE FUNCTION public.market_refund_requests_extend_download();

-- 5. 재정의(서명 그대로 — CREATE OR REPLACE 라 실행 권한은 그대로 남는다). 본문은 운영 정의(2026-11-30 pg_get_functiondef)에서 [28번] 표시한 곳만 바꿨다.
-- 5-1. 2판 묶음: 자료에 두 다운로드 일수가 있으면 요약 줄 downloadPeriod(맨 앞, 두 자리표시 필수)·자리표시 {자료보관기간}·{자료다운로드기간},
--      합계 한도 220 → 340, 묶음(details)에 downloadHoldDays·downloadAfterDays(두 일수가 있을 때만 키가 있다). 두 일수가 없으면 28번 전과 같은 결과다.
CREATE OR REPLACE FUNCTION public.build_checkout_consent_v2(p_kind text, p_value jsonb, p_refund_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_build_checkout_consent_v2$
DECLARE
  c_years constant text := '1';
  v_days text;
  -- [28번] 시작: 두 다운로드 일수. 채울 글자 v_hold·v_after 는 두 일수가 없으면 자리표시 그대로다(채우지 않음 → 아래 중괄호 검사에 걸려 닫힌다)
  v_hold_numeric numeric;
  v_after_numeric numeric;
  v_hold_days integer;
  v_after_days integer;
  v_hold text := '{자료보관기간}';
  v_after text := '{자료다운로드기간}';
  v_role_ph2 text[];
  -- [28번] 끝
  v_roles text[];
  v_required boolean[];
  v_role_ph text[];
  v_targets text[];
  v_required_targets text[];
  v_summary jsonb;
  v_items jsonb;
  v_item jsonb;
  v_target_json jsonb;
  v_key text;
  v_view text;
  v_link text;
  v_line text;
  v_body text;
  v_total integer := 0;
  v_one_line text[] := '{}';
  v_one_line_max integer[] := '{}';
  v_keys text[] := '{}';
  v_used_targets text[] := '{}';
  v_used_links text[] := '{}';
  v_summary_out jsonb := '[]'::jsonb;
  v_items_out jsonb := '[]'::jsonb;
  v_texts_out jsonb;
  v_lines text[];
  v_footer jsonb;
  v_doc jsonb;
  v_text text;
  v_details jsonb;
  i integer;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('market', 'point_charge') OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR p_refund_days IS NULL OR p_refund_days <= 0 THEN
    RETURN NULL;
  END IF;
  v_days := p_refund_days::text;
  IF p_kind = 'market' THEN
    -- [28번] 시작: 두 다운로드 일수(보관·받은 뒤). 둘 다 없음 → 기간 없음, 둘 다 숫자·정수·1~3650 → 값, 그 밖(하나만 있음·틀린 값) → 닫힘.
    --   글자로 바꿀 때는 정수로 바꾼 뒤에 한다(jsonb 7.0 → '7' — TS 와 같은 글자).
    IF (p_value ? 'downloadHoldDays') OR (p_value ? 'downloadAfterDays') THEN
      IF jsonb_typeof(p_value -> 'downloadHoldDays') IS DISTINCT FROM 'number'
         OR jsonb_typeof(p_value -> 'downloadAfterDays') IS DISTINCT FROM 'number' THEN
        RETURN NULL;
      END IF;
      v_hold_numeric := (p_value ->> 'downloadHoldDays')::numeric;
      v_after_numeric := (p_value ->> 'downloadAfterDays')::numeric;
      IF v_hold_numeric <> trunc(v_hold_numeric) OR v_hold_numeric < 1 OR v_hold_numeric > 3650
         OR v_after_numeric <> trunc(v_after_numeric) OR v_after_numeric < 1 OR v_after_numeric > 3650 THEN
        RETURN NULL;
      END IF;
      v_hold_days := v_hold_numeric::integer;
      v_after_days := v_after_numeric::integer;
      v_hold := v_hold_days::text;
      v_after := v_after_days::text;
    END IF;
    IF v_hold_days IS NOT NULL THEN
      -- 두 일수가 있으면 다운로드 기간 줄이 맨 앞·필수이고 두 자리표시가 모두 있어야 한다. 없으면 이 줄은 모르는 키라 거절된다.
      v_roles := ARRAY['downloadPeriod', 'refundPeriod', 'restriction', 'note'];
      v_required := ARRAY[true, true, true, false];
      v_role_ph := ARRAY['{자료보관기간}', '{자료환불기간}', '', ''];
      v_role_ph2 := ARRAY['{자료다운로드기간}', '', '', ''];
    ELSE
      v_roles := ARRAY['refundPeriod', 'restriction', 'note'];
      v_required := ARRAY[true, true, false];
      v_role_ph := ARRAY['{자료환불기간}', '', ''];
      v_role_ph2 := ARRAY['', '', ''];
    END IF;
    -- [28번] 끝
    v_targets := ARRAY['confirmNotice', 'usageScopeNotice', 'downloadPeriodNotice'];
    v_required_targets := ARRAY['confirmNotice'];
  ELSE
    v_roles := ARRAY['refundPeriod', 'restriction', 'validity', 'minor', 'note'];
    v_required := ARRAY[true, true, true, true, false];
    v_role_ph := ARRAY['{충전환불기간}', '', '{충전유효기간}', '', ''];
    v_role_ph2 := ARRAY['', '', '', '', '']; -- [28번]
    v_targets := ARRAY['checkoutItems.product', 'checkoutItems.validity', 'checkoutItems.refund', 'checkoutItems.restriction',
                       'checkoutItems.otherCases', 'minorNotice'];
    v_required_targets := v_targets;
  END IF;

  -- (a) 제목(한 줄 규칙은 아래 (S1) 에서 함께)
  IF jsonb_typeof(p_value -> 'consentTitle') IS DISTINCT FROM 'string' THEN
    RETURN NULL;
  END IF;
  IF strpos(p_value ->> 'consentTitle', '[필수]') > 0 THEN
    RETURN NULL;
  END IF;
  v_one_line := v_one_line || (p_value ->> 'consentTitle');
  v_one_line_max := v_one_line_max || 26;

  -- (b) 요약 줄: 객체, 모르는 키 없음, 역할 순서, 선택 역할은 키가 없을 때만 빠짐
  v_summary := p_value -> 'consentSummary';
  IF jsonb_typeof(v_summary) IS DISTINCT FROM 'object' THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(v_summary) k WHERE NOT (k = ANY (v_roles))) THEN
    RETURN NULL;
  END IF;
  FOR i IN 1 .. array_length(v_roles, 1) LOOP
    IF NOT (v_summary ? v_roles[i]) THEN
      IF v_required[i] THEN
        RETURN NULL;
      END IF;
      CONTINUE;
    END IF;
    IF jsonb_typeof(v_summary -> v_roles[i]) IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_line := v_summary ->> v_roles[i];
    IF v_role_ph[i] <> '' AND strpos(v_line, v_role_ph[i]) = 0 THEN
      RETURN NULL;
    END IF;
    -- [28번] 둘째 필수 자리표시(다운로드 기간 줄의 {자료다운로드기간})
    IF v_role_ph2[i] <> '' AND strpos(v_line, v_role_ph2[i]) = 0 THEN
      RETURN NULL;
    END IF;
    v_one_line := v_one_line || v_line;
    v_one_line_max := v_one_line_max || 120;
    v_total := v_total + char_length(v_line);
    v_summary_out := v_summary_out || to_jsonb(CASE p_kind
      WHEN 'market' THEN replace(replace(replace(v_line, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
      ELSE replace(replace(v_line, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
  END LOOP;
  IF p_kind = 'market' AND v_total > 340 THEN -- [28번] 220 → 340(다운로드 기간 줄)
    RETURN NULL;
  END IF;

  -- (d)(e) 항목: 1~6개, 정확한 키 모양, key 규칙·중복 없음, textKeys 1~6개·전체 중복 없음·가리킬 수 있는 본문만, link 는 각각 한 번까지
  v_items := p_value -> 'consentItems';
  IF jsonb_typeof(v_items) IS DISTINCT FROM 'array' OR jsonb_array_length(v_items) < 1 OR jsonb_array_length(v_items) > 6 THEN
    RETURN NULL;
  END IF;
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    IF jsonb_typeof(v_item) IS DISTINCT FROM 'object' OR jsonb_typeof(v_item -> 'view') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_view := v_item ->> 'view';
    IF v_view NOT IN ('text', 'link')
       OR (SELECT string_agg(k COLLATE "C", ',' ORDER BY k COLLATE "C") FROM jsonb_object_keys(v_item) k)
          IS DISTINCT FROM (CASE v_view WHEN 'text' THEN 'key,label,textKeys,view' ELSE 'key,label,link,view' END) THEN
      RETURN NULL;
    END IF;
    IF jsonb_typeof(v_item -> 'key') IS DISTINCT FROM 'string' OR jsonb_typeof(v_item -> 'label') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_key := v_item ->> 'key';
    IF v_key !~ '^[a-z][A-Za-z0-9]{0,29}$' OR v_key = ANY (v_keys) THEN
      RETURN NULL;
    END IF;
    v_keys := v_keys || v_key;
    v_one_line := v_one_line || (v_item ->> 'label');
    v_one_line_max := v_one_line_max || 30;
    IF v_view = 'text' THEN
      IF jsonb_typeof(v_item -> 'textKeys') IS DISTINCT FROM 'array'
         OR jsonb_array_length(v_item -> 'textKeys') < 1 OR jsonb_array_length(v_item -> 'textKeys') > 6 THEN
        RETURN NULL;
      END IF;
      v_texts_out := '[]'::jsonb;
      FOR v_target_json IN SELECT t.value FROM jsonb_array_elements(v_item -> 'textKeys') WITH ORDINALITY AS t(value, n) ORDER BY t.n LOOP
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' OR NOT ((v_target_json #>> '{}') = ANY (v_targets))
           OR (v_target_json #>> '{}') = ANY (v_used_targets) THEN
          RETURN NULL;
        END IF;
        v_used_targets := v_used_targets || (v_target_json #>> '{}');
        -- (e) 정해진 잎만 읽는다(일반 경로 풀이 금지)
        v_target_json := CASE v_target_json #>> '{}'
          WHEN 'confirmNotice' THEN p_value -> 'confirmNotice'
          WHEN 'usageScopeNotice' THEN p_value -> 'usageScopeNotice'
          WHEN 'downloadPeriodNotice' THEN p_value -> 'downloadPeriodNotice'
          WHEN 'checkoutItems.product' THEN p_value -> 'checkoutItems' -> 'product'
          WHEN 'checkoutItems.validity' THEN p_value -> 'checkoutItems' -> 'validity'
          WHEN 'checkoutItems.refund' THEN p_value -> 'checkoutItems' -> 'refund'
          WHEN 'checkoutItems.restriction' THEN p_value -> 'checkoutItems' -> 'restriction'
          WHEN 'checkoutItems.otherCases' THEN p_value -> 'checkoutItems' -> 'otherCases'
          WHEN 'minorNotice' THEN p_value -> 'minorNotice'
        END;
        -- (S) 본문: 글자, 비지 않음, 채운 뒤 중괄호 없음(LF 는 허용)
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' THEN
          RETURN NULL;
        END IF;
        v_body := v_target_json #>> '{}';
        IF v_body !~ '[^ \t\n\r]' THEN
          RETURN NULL;
        END IF;
        IF (CASE p_kind WHEN 'market' THEN replace(replace(replace(v_body, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
            ELSE replace(replace(v_body, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]' THEN
          RETURN NULL;
        END IF;
        v_texts_out := v_texts_out || to_jsonb(CASE p_kind
          WHEN 'market' THEN replace(replace(replace(v_body, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
          ELSE replace(replace(v_body, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
      END LOOP;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(replace(replace(v_item ->> 'label', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'text',
        'texts', v_texts_out));
    ELSE
      IF jsonb_typeof(v_item -> 'link') IS DISTINCT FROM 'string' THEN
        RETURN NULL;
      END IF;
      v_link := v_item ->> 'link';
      IF v_link NOT IN ('refundPolicy', 'serviceTerms') OR v_link = ANY (v_used_links) THEN
        RETURN NULL;
      END IF;
      v_used_links := v_used_links || v_link;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(replace(replace(v_item ->> 'label', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'link',
        'link', v_link));
    END IF;
  END LOOP;

  -- (f) 포함: 필수 본문과 두 링크
  IF NOT (v_required_targets <@ v_used_targets) OR NOT (ARRAY['refundPolicy', 'serviceTerms'] <@ v_used_links) THEN
    RETURN NULL;
  END IF;

  -- (S)(S1)(c) 한 줄 칸(제목·요약 줄·항목 이름): 1~최대 글자(채우기 전 코드포인트), 비지 않음, LF 없음, 채운 뒤 중괄호 없음, 숫자·기간 낱말 없음
  FOR i IN 1 .. array_length(v_one_line, 1) LOOP
    v_line := v_one_line[i];
    IF char_length(v_line) < 1 OR char_length(v_line) > v_one_line_max[i]
       OR v_line !~ '[^ \t\n\r]'
       OR strpos(v_line, chr(10)) > 0
       OR (CASE p_kind WHEN 'market' THEN replace(replace(replace(v_line, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
           ELSE replace(replace(v_line, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]'
       OR v_line ~ '[0-9０-９]'
       OR v_line ~ '([일이삼사오육칠팔구십백]+|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열|스무|서른)[ \t\n]*(일째|일|년|개월|달|주일|주|시간)'
       OR v_line ~ '(하루|이틀|사흘|나흘|열흘|보름|한 해)' THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- (g) 링크 문서가 보여야 함: 원본 객체, enabled 정확히 true, label·content 비지 않은 글자, 사본 하나 이상
  SELECT s.value INTO v_footer FROM public.system_settings s WHERE s.key = 'site_footer_content';
  FOREACH v_link IN ARRAY ARRAY['refundPolicy', 'serviceTerms'] LOOP
    v_doc := v_footer -> 'policyDocuments' -> v_link;
    IF jsonb_typeof(v_doc) IS DISTINCT FROM 'object'
       OR (v_doc -> 'enabled') IS DISTINCT FROM 'true'::jsonb
       OR jsonb_typeof(v_doc -> 'label') IS DISTINCT FROM 'string' OR (v_doc ->> 'label') !~ '[^ \t\n\r]'
       OR jsonb_typeof(v_doc -> 'content') IS DISTINCT FROM 'string' OR (v_doc ->> 'content') !~ '[^ \t\n\r]'
       OR NOT EXISTS (SELECT 1 FROM public.policy_document_snapshots d WHERE d.doc_key = v_link) THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- 원문(5-1): 제목, 요약 줄, 항목마다 이름 + (본문들 | '링크:' + 키), LF 로 잇는다(끝 LF 없음, trim·정규화 없음)
  v_lines := ARRAY[CASE p_kind WHEN 'market' THEN replace(replace(replace(p_value ->> 'consentTitle', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                   ELSE replace(replace(p_value ->> 'consentTitle', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END];
  v_lines := v_lines || ARRAY(SELECT e.value #>> '{}' FROM jsonb_array_elements(v_summary_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n);
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    v_lines := v_lines || (v_item ->> 'label');
    IF v_item ->> 'view' = 'text' THEN
      v_lines := v_lines || ARRAY(SELECT t.value #>> '{}' FROM jsonb_array_elements(v_item -> 'texts') WITH ORDINALITY AS t(value, n) ORDER BY t.n);
    ELSE
      v_lines := v_lines || ('링크:' || (v_item ->> 'link'));
    END IF;
  END LOOP;
  v_text := array_to_string(v_lines, chr(10));
  v_details := jsonb_build_object(
    'consentFormat', 2,
    'consentTitle', v_lines[1],
    'consentSummary', v_summary_out,
    'consentItems', v_items_out,
    'noticeSha256', encode(sha256(convert_to(v_text, 'UTF8')), 'hex'),
    'refundDays', p_refund_days);
  -- [28번] 두 일수가 있을 때만 묶음에 싣는다(없으면 키도 없다 — 지금 저장된 값의 묶음은 28번 전과 글자 하나 다르지 않다)
  IF v_hold_days IS NOT NULL THEN
    v_details := v_details || jsonb_build_object('downloadHoldDays', v_hold_days, 'downloadAfterDays', v_after_days);
  END IF;
  RETURN jsonb_build_object('text', v_text, 'details', v_details);
END;
$fn_build_checkout_consent_v2$;

-- 5-2. 자료 동의 기록: 두 일수 검사(하나만 있거나 틀리면 NOTICE_POLICY_UNAVAILABLE)·기록, 1판 갈래의 두 자리표시,
--      같은 키·같은 지문 다시 통과 갈래(②)는 그 키의 결제 묶음이 있으면 설정을 읽지 않고 통과, 없으면 기록의 세 숫자가 지금 설정과 같을 때만 통과.
CREATE OR REPLACE FUNCTION public.record_purchase_notice_ack(p_user_id uuid, p_idempotency_key uuid, p_notice_sha256 text, p_cart_texts_sha256 text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_purchase_notice_ack$
DECLARE
  v_existing_sha text;
  v_value jsonb;
  v_days_numeric numeric;
  v_days integer;
  v_label text;
  v_notice text;
  v_text text;
  v_sha text;
  v_inserted_id uuid;
  v_details jsonb;
  -- [11번] 시작
  v_existing_format smallint;
  v_existing_cart text;
  v_format smallint;
  v_built jsonb;
  v_cart jsonb;
  v_refund_doc text;
  v_terms_doc text;
  -- [11번] 끝
  -- [28번] 시작
  v_same_key boolean := false;
  v_existing_refund integer;
  v_existing_hold integer;
  v_existing_after integer;
  v_hold_numeric numeric;
  v_after_numeric numeric;
  v_hold integer;
  v_after integer;
  -- [28번] 끝
BEGIN
  -- ① 입력 검사
  IF p_user_id IS NULL OR p_idempotency_key IS NULL OR p_notice_sha256 IS NULL OR p_notice_sha256 !~ '^[0-9a-f]{64}$'
     -- [11번] 시작
     OR (p_cart_texts_sha256 IS NOT NULL AND p_cart_texts_sha256 !~ '^[0-9a-f]{64}$') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_INPUT_INVALID', 'consentFormat', NULL);
    -- [11번] 끝
  END IF;

  -- ② 같은 키로 이미 기록했고 지문이 같으면 그대로 통과(402 뒤 다시 누르기, 503 뒤 재시도)
  -- [11번] 장바구니 문구 지문도 같아야 한다(NULL 끼리도 같음 — 옛 코드의 재시도가 replay 로 끝나게)
  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256',
         a.refund_days, a.download_hold_days, a.download_after_days
    INTO v_existing_sha, v_existing_format, v_existing_cart, v_existing_refund, v_existing_hold, v_existing_after
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF FOUND AND v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    -- [28번] 시작: 이미 끝난 결제의 재시도(그 키의 결제 묶음이 있음)는 지금처럼 설정을 읽지 않고 통과한다(설정이 깨진 날에도 영수증 재조회가 된다).
    --   묶음이 아직 없으면 아래 ③ 에서 지금 설정을 읽은 뒤 ②-2 에서 기록의 세 숫자(환불·보관·받은 뒤)가 지금 설정과 같을 때만 통과시킨다
    --   (시행 전에 만들어 둔 키로 시행 뒤에 옛 조건의 주문을 만드는 길을 막는다 — 계획 9-2·15절 8).
    IF EXISTS (SELECT 1 FROM public.market_checkout_batches b
                WHERE b.user_id = p_user_id AND b.idempotency_key = p_idempotency_key) THEN
      RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
    END IF;
    v_same_key := true;
    -- [28번] 끝
  END IF;

  -- ③ 지금 정책: 판(consentFormat), refundDays 는 숫자·정수·양수
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  -- [11번] 시작: 판 — 없거나 숫자 1 → 1, 숫자 2 → 2, 그 밖 → 닫힘(consentFormat null)
  v_format := CASE
    WHEN v_value IS NULL OR jsonb_typeof(v_value) <> 'object' THEN NULL
    WHEN NOT (v_value ? 'consentFormat') THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 1 THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 2 THEN 2
  END;
  IF v_format IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', NULL);
  END IF;
  -- [11번] 끝
  IF jsonb_typeof(v_value -> 'refundDays') IS DISTINCT FROM 'number' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days_numeric := (v_value ->> 'refundDays')::numeric;
  IF v_days_numeric <> trunc(v_days_numeric) OR v_days_numeric <= 0 OR v_days_numeric > 3650 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days := v_days_numeric::integer;
  -- [28번] 시작: 두 다운로드 일수. 둘 다 없음 → NULL(기간 없음), 둘 다 숫자·정수·1~3650 → 값, 그 밖(하나만 있음·틀린 값) → 구매를 닫는다
  IF (v_value ? 'downloadHoldDays') OR (v_value ? 'downloadAfterDays') THEN
    IF jsonb_typeof(v_value -> 'downloadHoldDays') IS DISTINCT FROM 'number'
       OR jsonb_typeof(v_value -> 'downloadAfterDays') IS DISTINCT FROM 'number' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
    END IF;
    v_hold_numeric := (v_value ->> 'downloadHoldDays')::numeric;
    v_after_numeric := (v_value ->> 'downloadAfterDays')::numeric;
    IF v_hold_numeric <> trunc(v_hold_numeric) OR v_hold_numeric < 1 OR v_hold_numeric > 3650
       OR v_after_numeric <> trunc(v_after_numeric) OR v_after_numeric < 1 OR v_after_numeric > 3650 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
    END IF;
    v_hold := v_hold_numeric::integer;
    v_after := v_after_numeric::integer;
  END IF;
  -- ②-2 같은 키·같은 지문인데 결제 묶음이 아직 없는 재시도: 기록의 세 숫자가 지금 설정과 같을 때만 통과(NULL 끼리는 같다).
  --   다르면 아래로 흘려보내 ④ 가 지금 글을 실은 NOTICE_KEY_CONFLICT 를 돌려준다(화면이 새 키로 다시 동의받는다).
  IF v_same_key AND v_existing_refund IS NOT DISTINCT FROM v_days AND v_existing_hold IS NOT DISTINCT FROM v_hold
     AND v_existing_after IS NOT DISTINCT FROM v_after THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;
  -- [28번] 끝
  -- [11번] 시작: 장바구니 문구(판과 관계없음)
  v_cart := public.build_market_cart_texts(v_value);
  IF v_format = 2 THEN
    -- 2판: 묶음(문구·링크 문서 검사 포함)과 두 문서 지문. 사본이 없으면 NULL 로 두지 않고 닫는다.
    v_built := public.build_checkout_consent_v2('market', v_value, v_days);
    SELECT d.content_sha256 INTO v_refund_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'refundPolicy' ORDER BY d.seq DESC LIMIT 1;
    SELECT d.content_sha256 INTO v_terms_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'serviceTerms' ORDER BY d.seq DESC LIMIT 1;
    IF v_built IS NULL OR v_refund_doc IS NULL OR v_terms_doc IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 2);
    END IF;
    v_text := v_built ->> 'text';
    v_details := v_built -> 'details';
    v_sha := v_details ->> 'noticeSha256';
  ELSE
  -- [11번] 끝
    -- 1판: 두 문구는 비어 있지 않은 글자(지금 규칙 그대로)
    IF jsonb_typeof(v_value -> 'checkboxLabel') IS DISTINCT FROM 'string'
       OR jsonb_typeof(v_value -> 'confirmNotice') IS DISTINCT FROM 'string' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_label := replace(v_value ->> 'checkboxLabel', '{자료환불기간}', v_days::text);
    v_notice := replace(v_value ->> 'confirmNotice', '{자료환불기간}', v_days::text);
    -- [28번] 시작: 두 일수가 있으면 체크 문구에 두 자리표시가 모두 있어야 하고(1판에서도 본 글 = 기록된 글), 두 글에 채운다
    IF v_hold IS NOT NULL THEN
      IF strpos(v_value ->> 'checkboxLabel', '{자료보관기간}') = 0 OR strpos(v_value ->> 'checkboxLabel', '{자료다운로드기간}') = 0 THEN
        RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
      END IF;
      v_label := replace(replace(v_label, '{자료보관기간}', v_hold::text), '{자료다운로드기간}', v_after::text);
      v_notice := replace(replace(v_notice, '{자료보관기간}', v_hold::text), '{자료다운로드기간}', v_after::text);
    END IF;
    -- [28번] 끝
    IF btrim(v_label) = '' OR btrim(v_notice) = '' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_text := v_label || chr(10) || v_notice;
    v_sha := encode(sha256(convert_to(v_text, 'UTF8')), 'hex');
    v_details := jsonb_build_object('checkboxLabel', v_label, 'confirmNotice', v_notice, 'noticeSha256', v_sha, 'refundDays', v_days,
                                    'consentFormat', 1);
    -- [28번] 두 일수가 있을 때만 싣는다(2판 묶음과 같은 규칙)
    IF v_hold IS NOT NULL THEN
      v_details := v_details || jsonb_build_object('downloadHoldDays', v_hold, 'downloadAfterDays', v_after);
    END IF;
  END IF;

  -- ④ 같은 키를 다른 화면(지문)으로 다시 쓰면 거절 — 화면은 새 키를 만든다
  IF v_existing_sha IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;

  -- ⑤ 화면에 보인 문구가 지금 문구와 다르면 거절
  IF v_sha <> p_notice_sha256 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 시작: 화면에 보인 장바구니 문구가 지금 문구와 다르거나 지금 문구가 규칙 위반이면 기록하지 않고 거절(인자 NULL = 옛 코드는 지금처럼 기록)
  IF p_cart_texts_sha256 IS NOT NULL AND (v_cart IS NULL OR (v_cart ->> 'cartTextsSha256') <> p_cart_texts_sha256) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 끝

  -- ⑥ 기록
  INSERT INTO public.market_purchase_notice_acks (user_id, idempotency_key, notice_sha256, notice_text, refund_days,
                                                  consent_format, refund_policy_sha256, terms_policy_sha256, consent_details,
                                                  download_hold_days, download_after_days) -- [28번] 두 일수
  VALUES (p_user_id, p_idempotency_key, v_sha, v_text, v_days,
          v_format, CASE WHEN v_format = 2 THEN v_refund_doc END, CASE WHEN v_format = 2 THEN v_terms_doc END,
          CASE WHEN v_format = 2
               THEN jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END,
                                       'consent', v_details - 'noticeSha256' - 'plan')
               ELSE jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END) END,
          v_hold, v_after)
  ON CONFLICT (user_id, idempotency_key) DO NOTHING
  RETURNING id INTO v_inserted_id;
  IF v_inserted_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'replay', false, 'consentFormat', v_format);
  END IF;

  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256'
    INTO v_existing_sha, v_existing_format, v_existing_cart
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;
  RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
END;
$fn_record_purchase_notice_ack$;

-- 5-3. 부분 환불 판정: 환불 기간을 그 주문에 고정된 값으로(계획 7-2).
CREATE OR REPLACE FUNCTION public.market_partial_refund_calc(p_order_id uuid, p_base_time timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_partial_refund_calc$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_days integer;
  v_deadline timestamptz;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
BEGIN
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND OR v_order.status <> 'completed' OR v_order.purchase_type <> 'bundle' THEN
    RETURN jsonb_build_object('code', 'NOT_ELIGIBLE');
  END IF;
  -- [28번] 환불 기간은 그 주문에 고정된 값(구매 때 동의한 값). 값이 빈 주문만 지금 설정으로 센다.
  v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
  IF v_days IS NULL THEN
    RETURN jsonb_build_object('code', 'POLICY_UNAVAILABLE');
  END IF;
  v_deadline := public.market_refund_deadline(v_order.created_at, v_days);
  IF NOT (p_base_time < v_deadline) THEN
    RETURN jsonb_build_object('code', 'REFUND_PERIOD_EXPIRED', 'deadline', v_deadline);
  END IF;
  v_state := public.market_bundle_refund_state(p_order_id);
  IF jsonb_array_length(v_state -> 'composition') = 0 OR (v_state ->> 'list_sum')::integer <= 0 THEN
    RETURN jsonb_build_object('code', 'COMPOSITION_UNKNOWN');
  END IF;
  IF (v_state ->> 'download_count')::integer = 0 AND v_order.refund_committed_credits = 0 THEN
    RETURN jsonb_build_object('code', 'FULL_REFUND_AVAILABLE', 'deadline', v_deadline);
  END IF;
  SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_targets
    FROM jsonb_array_elements(v_state -> 'composition') e
   WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'provided')))
     AND NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
  IF cardinality(v_targets) = 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  v_amount := public.market_bundle_refund_amount(p_order_id, v_targets);
  IF v_amount <= 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  RETURN jsonb_build_object('code', 'OK', 'targets', to_jsonb(v_targets), 'amount', v_amount, 'deadline', v_deadline,
                            'provided', v_state -> 'provided', 'state', v_state);
END;
$fn_market_partial_refund_calc$;

-- 5-4. 예외 환불(고객센터 접수 단순 변심의 기간 판정 두 곳): 같은 값.
CREATE OR REPLACE FUNCTION public.admin_exception_market_refund(p_admin_id uuid, p_order_id uuid, p_claim_type text, p_claim_channel text, p_subproduct_ids uuid[], p_expected_credits integer, p_expected_committed integer, p_reason text, p_support_ticket_id uuid, p_ticket_revision_id uuid, p_claim_received_at timestamp with time zone, p_confirmed_refund_credits integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_exception_market_refund$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_is_owner boolean;
  v_limits jsonb;
  v_per_request numeric;
  v_base timestamptz;
  v_ticket public.support_tickets%ROWTYPE;
  v_ticket_snapshot jsonb;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
  v_calc jsonb;
  v_days integer;
  v_plan jsonb;
  v_request_id uuid;
  v_settle jsonb;
  v_remaining uuid[];
BEGIN
  IF p_claim_type NOT IN ('defect', 'withdrawal') OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
  END IF;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  END IF;
  IF v_order.user_id = p_admin_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'SELF_TARGET');
  END IF;
  PERFORM 1 FROM public.profiles WHERE id = v_order.user_id FOR UPDATE;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id FOR UPDATE;
  PERFORM 1 FROM public.market_purchase_lines WHERE order_id = v_order.id FOR UPDATE;

  SELECT (p.is_admin IS TRUE AND p.admin_role = 'owner') INTO v_is_owner FROM public.profiles p WHERE p.id = p_admin_id;
  v_is_owner := COALESCE(v_is_owner, false);
  IF NOT v_is_owner THEN
    SELECT g.limits INTO v_limits FROM public.admin_permission_grants g
     WHERE g.user_id = p_admin_id AND g.permission = 'refunds.market' FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
    END IF;
  END IF;

  IF v_order.status <> 'completed' OR v_order.refund_committed_credits <> COALESCE(p_expected_committed, -1) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('committed', v_order.refund_committed_credits, 'status', v_order.status));
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_refund_requests WHERE order_id = v_order.id AND status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PENDING_REQUEST_EXISTS');
  END IF;
  IF v_order.purchase_type = 'subproduct' AND public.market_order_upgrade_blocker(v_order.id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'UPGRADE_BASE_ORDER');
  END IF;

  -- 접수 시각
  IF p_claim_type = 'withdrawal' THEN
    IF p_claim_channel = 'ticket' THEN
      SELECT * INTO v_ticket FROM public.support_tickets WHERE id = p_support_ticket_id;
      IF NOT FOUND OR v_ticket.user_id <> v_order.user_id THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      IF p_ticket_revision_id IS NOT NULL THEN
        SELECT written_at INTO v_base FROM public.support_ticket_revisions
         WHERE id = p_ticket_revision_id AND ticket_id = v_ticket.id;
        IF NOT FOUND THEN
          RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
        END IF;
      ELSE
        v_base := COALESCE(v_ticket.member_updated_at, v_ticket.created_at);
      END IF;
      IF v_base < v_order.created_at THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      SELECT jsonb_build_object(
               'ticket_id', v_ticket.id, 'created_at', v_ticket.created_at, 'member_updated_at', v_ticket.member_updated_at,
               'subject', v_ticket.subject, 'message', v_ticket.message, 'category_id', v_ticket.category_id,
               'revisions', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'subject', r.subject, 'message', r.message,
                                                                       'category_id', r.category_id, 'written_at', r.written_at)
                                                    ORDER BY r.written_at)
                                        FROM public.support_ticket_revisions r WHERE r.ticket_id = v_ticket.id), '[]'::jsonb))
        INTO v_ticket_snapshot;
    ELSIF p_claim_channel IN ('email', 'phone') THEN
      IF NOT v_is_owner THEN
        RETURN jsonb_build_object('ok', false, 'code', 'OWNER_ONLY');
      END IF;
      IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
        RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
      END IF;
      v_base := p_claim_received_at;
    ELSE
      RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
    END IF;
    -- TARGET_CHANGED 로 거부된 앞 부분 신청이 더 이르면 그 시각
    v_base := LEAST(v_base, COALESCE((SELECT min(COALESCE(r.claim_received_at, r.created_at)) FROM public.market_refund_requests r
                                       WHERE r.order_id = v_order.id AND r.status = 'rejected' AND r.reject_code = 'TARGET_CHANGED'), v_base));
  ELSE
    IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
    END IF;
    v_base := p_claim_received_at;
  END IF;

  -- 대상·금액
  IF v_order.purchase_type = 'subproduct' THEN
    IF p_claim_type = 'withdrawal' THEN
      -- [28번] 환불 기간은 그 주문에 고정된 값(값이 빈 주문만 지금 설정)
      v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
      IF v_days IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
      END IF;
      IF EXISTS (SELECT 1 FROM public.market_download_events WHERE order_id = v_order.id) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'ALREADY_DOWNLOADED');
      END IF;
      IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
      END IF;
    END IF;
    v_targets := NULL;
    v_amount := v_order.charged_credits - v_order.refund_committed_credits;
  ELSE
    v_state := public.market_bundle_refund_state(v_order.id);
    IF jsonb_array_length(v_state -> 'composition') = 0 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'COMPOSITION_UNKNOWN');
    END IF;
    SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_remaining
      FROM jsonb_array_elements(v_state -> 'composition') e
     WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
    IF p_claim_type = 'withdrawal' THEN
      IF (v_state ->> 'download_count')::integer = 0 THEN
        -- [28번] 환불 기간은 그 주문에 고정된 값(값이 빈 주문만 지금 설정)
        v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
        IF v_days IS NULL THEN
          RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
        END IF;
        IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
          RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
        END IF;
        v_targets := v_remaining;
      ELSE
        v_calc := public.market_partial_refund_calc(v_order.id, v_base);
        IF v_calc ->> 'code' <> 'OK' THEN
          RETURN jsonb_build_object('ok', false, 'code', v_calc ->> 'code', 'details', v_calc - 'state');
        END IF;
        v_targets := ARRAY(SELECT jsonb_array_elements_text(v_calc -> 'targets'))::uuid[];
      END IF;
    ELSE
      IF p_subproduct_ids IS NULL OR cardinality(p_subproduct_ids) = 0 OR NOT (p_subproduct_ids <@ v_remaining) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TARGET_INVALID');
      END IF;
      v_targets := p_subproduct_ids;
    END IF;
    v_amount := public.market_bundle_refund_amount(v_order.id, v_targets);
  END IF;

  IF v_amount IS NULL OR v_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTHING_TO_REFUND');
  END IF;
  IF p_expected_credits IS DISTINCT FROM v_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('amount', v_amount, 'targets', to_jsonb(v_targets), 'committed', v_order.refund_committed_credits));
  END IF;
  IF p_claim_type = 'defect' AND NOT v_is_owner THEN
    v_per_request := CASE WHEN jsonb_typeof(v_limits -> 'per_request') = 'number' THEN (v_limits ->> 'per_request')::numeric END;
    IF v_per_request IS NULL OR v_order.refund_committed_credits + v_amount > v_per_request THEN
      RETURN jsonb_build_object('ok', false, 'code', 'ADMIN_LIMIT_EXCEEDED');
    END IF;
  END IF;

  v_plan := public.market_refund_allocate(v_order.id, v_amount);
  IF v_plan ->> 'code' NOT IN ('OK', 'NEEDS_OWNER') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'TARGET_CHANGED');
  END IF;
  IF v_plan ->> 'code' = 'OK' AND (v_plan ->> 'unrecovered')::integer > 0
     AND p_confirmed_refund_credits IS DISTINCT FROM (v_plan ->> 'restorable')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MARKET_REFUND_SHORTFALL', 'details', v_plan);
  END IF;

  INSERT INTO public.market_refund_requests (
    workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status, reason,
    eligibility_snapshot, refund_kind, refund_subproduct_ids, requested_by, support_ticket_id, claim_received_at,
    claim_type, claim_channel)
  VALUES (v_order.workspace_subject, v_order.user_id, v_order.item_id, 'v2_order', v_order.id, v_amount,
          CASE WHEN v_plan ->> 'code' = 'NEEDS_OWNER' THEN 'pending' ELSE 'approved' END, btrim(p_reason),
          jsonb_build_object('kind', 'exception', 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                             'base_time', v_base, 'targets', to_jsonb(v_targets), 'state', v_state, 'calc', v_calc,
                             'ticket', v_ticket_snapshot, 'judged_at', now()),
          'exception', v_targets, p_admin_id, p_support_ticket_id, v_base, p_claim_type, p_claim_channel)
  RETURNING id INTO v_request_id;

  IF v_plan ->> 'code' = 'NEEDS_OWNER' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NEEDS_OWNER', 'request_id', v_request_id, 'details', v_plan);
  END IF;

  v_settle := public.market_refund_settle(v_request_id, p_admin_id, v_plan, btrim(p_reason));
  IF v_order.purchase_type = 'subproduct' THEN
    UPDATE public.market_entitlements SET status = 'refunded' WHERE source_order_id = v_order.id AND status = 'active';
  END IF;
  PERFORM public.market_rebuild_order_entitlements(v_order.user_id, v_order.item_id);
  PERFORM public.record_admin_audit(p_admin_id, 'market_refund_exception', 'market_refund_request', v_request_id::text,
    v_order.user_id, (v_settle ->> 'restored')::integer + (v_settle ->> 'reissued')::integer, btrim(p_reason),
    jsonb_build_object('order_id', v_order.id, 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                       'requested', v_amount, 'targets', to_jsonb(v_targets), 'unrecovered', (v_settle ->> 'unrecovered')::integer),
    NULL);
  RETURN jsonb_build_object('ok', true, 'request_id', v_request_id, 'amount', v_amount,
                            'new_balance', (v_settle ->> 'new_balance')::integer, 'shortfall', (v_settle ->> 'unrecovered')::integer);
END;
$fn_admin_exception_market_refund$;

-- 5-5. 정지 안내의 자료 환불 마감: 주문마다 그 주문의 값.
CREATE OR REPLACE FUNCTION public.member_refund_deadlines(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_refund_deadlines$
DECLARE
  v_facts jsonb;
  v_expiry timestamptz;
  v_charge timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_material timestamptz;
BEGIN
  v_facts := public.member_withdrawal_facts(p_user_id, true);
  IF v_facts IS NULL OR (v_facts ->> 'exists') IS DISTINCT FROM 'true' THEN
    RETURN NULL;
  END IF;
  SELECT min((b.e ->> 'expires_at')::timestamptz) INTO v_expiry
    FROM jsonb_array_elements(v_facts -> 'balance' -> 'breakdown') AS b(e)
   WHERE (b.e ->> 'paid')::boolean AND (b.e ->> 'forfeited')::integer > 0;
  SELECT min((x.e ->> 'refundable_until')::timestamptz) INTO v_charge
    FROM public.credit_sources s,
         LATERAL (SELECT public.get_point_charge_refund_eligibility(p_user_id, s.id) AS e) x
   WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase' AND s.remaining_credits > 0
     AND (x.e -> 'allowed') = 'true'::jsonb;
  -- [28번] 주문마다 그 주문에 고정된 환불 기간으로 센다. 값이 빈 주문만 지금 설정(v_days)이고, 둘 다 없으면 마감이 NULL 이라 빠진다.
  SELECT min(public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, v_days))) INTO v_material
    FROM public.market_purchase_orders o
   WHERE o.user_id = p_user_id AND o.status = 'completed'
     AND (o.purchase_type = 'bundle'
          OR (COALESCE(o.refund_committed_credits, 0) = 0
              AND NOT EXISTS (SELECT 1 FROM public.market_download_events d WHERE d.order_id = o.id)
              AND NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status IN ('pending', 'approved'))))
     AND public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, v_days)) > now();
  RETURN jsonb_build_object(
    'paidBalance', COALESCE((v_facts -> 'balance' ->> 'forfeitPaid')::integer, 0),
    'earliestCreditExpiry', v_expiry,
    'chargeRefundUntil', v_charge,
    'materialRefundUntil', v_material);
END;
$fn_member_refund_deadlines$;

-- 5-6. 권한 교체 함수: 20261214100000 정의 그대로, 권한 이름 목록에 purchase.periods.manage 만 더했다(계획 2-3).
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
-- [28번] 끝 -----------------------------------------------------------------------------------------------------

-- 7. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_market_download_period$
DECLARE
  -- 다시 정의한 함수 6개와 새 함수 7개의 지문(이 파일의 정의)
  v_md5 text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9'],
    ARRAY['public.market_purchase_download_hold_days()', '1f0983b54b16c9260a01ca64cb03acc1'],
    ARRAY['public.market_purchase_download_after_days()', 'add18887ee57d9aa610032aecd2974b4'],
    ARRAY['public.market_purchase_orders_fill_periods()', 'f25939bf34ae077fae2d08b17d71675c'],
    ARRAY['public.market_download_events_mark_first_download()', '8c0591f9890503a9e6b423d5357d5b2f'],
    ARRAY['public.guard_market_purchase_orders_periods()', 'ec41455f2e10ae7c75487d9c20599626'],
    ARRAY['public.market_refund_requests_extend_download()', '6691b3af797aca9c2fc61fd80fba9a9f'],
    ARRAY['public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)', 'cd4bd6ce1a944a630fed6ee10cf6db37']
  ];
  -- 그대로여야 할 함수(사전 점검과 같은 목록)
  v_same text[][] := ARRAY[
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.evaluate_market_targets(uuid,jsonb)', '56f84c9673e7663b5f14c10d2bf890d9'],
    ARRAY['public.approve_market_refund(uuid,uuid,text,integer)', '5039e98d8060a72f40b93e5f4db00417'],
    ARRAY['public.market_rebuild_order_entitlements(uuid,uuid)', 'b31aa97574df6a44a3be23e83bd10ecd'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_purchase_refund_days()', '5d4030e7bedbace6189cefed80c3d27b'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a'],
    ARRAY['public.build_market_cart_texts(jsonb)', '604251e0a0b5f85b58aaeccb0c593d05'],
    ARRAY['public.record_point_charge_checkout_ack(uuid,uuid,uuid,integer,integer,text)', '4b23fdf6b9c7bcf76e39ee5b7b1a629f'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  -- 트리거: {표, 이름, 함수, tgtype(행 1 + BEFORE 2 + INSERT 4 + UPDATE 16)}
  v_triggers text[][] := ARRAY[
    ARRAY['public.market_purchase_orders', 'trg_market_purchase_orders_fill_periods', 'public.market_purchase_orders_fill_periods()', '7'],
    ARRAY['public.market_purchase_orders', 'guard_market_purchase_orders_periods', 'public.guard_market_purchase_orders_periods()', '19'],
    ARRAY['public.market_download_events', 'trg_market_download_events_first_download', 'public.market_download_events_mark_first_download()', '5'],
    ARRAY['public.market_refund_requests', 'trg_market_refund_requests_extend_download', 'public.market_refund_requests_extend_download()', '17']
  ];
  v_fn text;
  v_def text;
  i integer;
BEGIN
  -- 열 7개와 제약 3개
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public'
         AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                          'download_first_at', 'download_expires_at'))
           OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) <> 7 THEN
    RAISE EXCEPTION 'VERIFY: columns';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public'
                AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                                 'download_first_at', 'download_expires_at'))
                  OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))
                AND (is_nullable <> 'YES' OR column_default IS NOT NULL)) THEN
    RAISE EXCEPTION 'VERIFY: new columns must be nullable without default';
  END IF;
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.contype = 'c' AND c.convalidated
         AND ((c.conrelid = 'public.market_purchase_orders'::regclass
               AND c.conname IN ('market_purchase_orders_refund_period_days_check', 'market_purchase_orders_download_period_check'))
           OR (c.conrelid = 'public.market_purchase_notice_acks'::regclass
               AND c.conname = 'market_purchase_notice_acks_download_days_check'))) <> 3 THEN
    RAISE EXCEPTION 'VERIFY: check constraints';
  END IF;

  -- 트리거 4개: 켜져 있고, 표·때(행 단위 BEFORE/AFTER, INSERT/UPDATE)·함수가 이 파일과 같다
  FOR i IN 1 .. array_length(v_triggers, 1) LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                    WHERE t.tgrelid = v_triggers[i][1]::regclass AND t.tgname = v_triggers[i][2] AND NOT t.tgisinternal
                      AND t.tgenabled = 'O' AND t.tgfoid = to_regprocedure(v_triggers[i][3]) AND t.tgtype = v_triggers[i][4]::smallint) THEN
      RAISE EXCEPTION 'VERIFY: trigger %', v_triggers[i][2];
    END IF;
  END LOOP;
  -- 조건(WHEN)과 대상 열: 다운로드 기록은 유료 파일 기록만, 환불 요청은 status 가 바뀔 때 pending 에서 환불 없이 끝난 경우만
  SELECT pg_get_triggerdef(t.oid) INTO v_def FROM pg_trigger t
   WHERE t.tgrelid = 'public.market_download_events'::regclass AND t.tgname = 'trg_market_download_events_first_download';
  IF v_def NOT LIKE '%WHEN (%event_target_type = ''subproduct_file''%order_id IS NOT NULL%' THEN
    RAISE EXCEPTION 'VERIFY: first download trigger condition (%)', v_def;
  END IF;
  SELECT pg_get_triggerdef(t.oid) INTO v_def FROM pg_trigger t
   WHERE t.tgrelid = 'public.market_refund_requests'::regclass AND t.tgname = 'trg_market_refund_requests_extend_download';
  IF v_def NOT LIKE '%AFTER UPDATE OF status ON%WHEN (%status = ''pending''%''rejected''%''canceled''%''failed''%order_id IS NOT NULL%' THEN
    RAISE EXCEPTION 'VERIFY: refund request trigger condition (%)', v_def;
  END IF;

  -- 권한·DEFINER(함수 이름별): 트리거 함수 4개는 SECURITY DEFINER + search_path 고정, 실행 권한은 아무에게도 없다
  FOREACH v_fn IN ARRAY ARRAY['public.market_purchase_orders_fill_periods()', 'public.market_download_events_mark_first_download()',
                              'public.guard_market_purchase_orders_periods()', 'public.market_refund_requests_extend_download()'] LOOP
    IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
       OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig)) THEN
      RAISE EXCEPTION 'VERIFY: % must be SECURITY DEFINER with fixed search_path', v_fn;
    END IF;
    IF has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must not be executable by PUBLIC or API roles', v_fn;
    END IF;
  END LOOP;
  -- 기한 다시 열기: SECURITY DEFINER + search_path 고정, service_role 만
  v_fn := 'public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)';
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
     OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
     OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                 AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
    RAISE EXCEPTION 'VERIFY: admin_extend_market_download must be SECURITY DEFINER, service_role only';
  END IF;
  -- 설정 읽기 두 함수: 내부용(search_path 고정, API 역할 실행 권한 없음)
  FOREACH v_fn IN ARRAY ARRAY['public.market_purchase_download_hold_days()', 'public.market_purchase_download_after_days()'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be internal with fixed search_path', v_fn;
    END IF;
  END LOOP;
  -- 다시 정의한 함수의 실행 권한은 그대로: 동의·예외 환불·정지 마감·권한 교체는 service_role 만, 묶음·부분 환불 판정은 내부용
  FOREACH v_fn IN ARRAY ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)',
                              'public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)',
                              'public.member_refund_deadlines(uuid)', 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'] LOOP
    IF NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
       OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE THEN
      RAISE EXCEPTION 'VERIFY: % EXECUTE must be service_role only (SECURITY DEFINER)', v_fn;
    END IF;
  END LOOP;
  FOREACH v_fn IN ARRAY ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)',
                              'public.market_partial_refund_calc(uuid,timestamp with time zone)'] LOOP
    IF has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'VERIFY: % must stay internal', v_fn;
    END IF;
  END LOOP;

  -- 함수 지문: 새 값 13개, 그대로 10개
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_md5[i][1],
        CASE WHEN to_regprocedure(v_md5[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) END;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % changed', v_same[i][1];
    END IF;
  END LOOP;

  -- 자료·충전 두 정책의 동의 지문이 적용 전과 같다(새 함수는 지금 저장된 값에 지금과 같은 원문을 낸다)
  IF (SELECT public.build_checkout_consent_v2('market', s.value, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'market_purchase_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'market_notice_sha256') THEN
    RAISE EXCEPTION 'VERIFY: market consent fingerprint changed';
  END IF;
  IF (SELECT public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'point_charge_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'point_notice_sha256') THEN
    RAISE EXCEPTION 'VERIFY: point charge consent fingerprint changed';
  END IF;

  -- 이번 적용이 기존 행의 다운로드 열을 채우지 않았다(값이 있는 행 수가 적용 전과 같다 — '모든 행이 NULL'로 보면 시행 뒤 다시 적용에서 멈춘다)
  IF (SELECT count(*)::text FROM public.market_purchase_orders
       WHERE download_hold_days IS NOT NULL OR download_after_days IS NOT NULL OR download_first_at IS NOT NULL
          OR download_expires_at IS NOT NULL)
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'download_rows') THEN
    RAISE EXCEPTION 'VERIFY: download columns were filled on existing orders';
  END IF;
  -- 환불 기간이 빈 주문 0건
  IF EXISTS (SELECT 1 FROM public.market_purchase_orders WHERE refund_period_days IS NULL) THEN
    RAISE EXCEPTION 'VERIFY: orders without refund_period_days';
  END IF;
  -- 모든 완료 주문의 환불 마감이 적용 전(그때 판정이 쓰던 값)과 적용 뒤(주문의 값) 같다
  IF EXISTS (SELECT 1 FROM public.market_purchase_orders o
              LEFT JOIN _b28_deadlines d ON d.order_id = o.id
              WHERE o.status = 'completed'
                AND public.market_refund_deadline(o.created_at, o.refund_period_days) IS DISTINCT FROM d.deadline) THEN
    RAISE EXCEPTION 'VERIFY: refund deadline changed for a completed order';
  END IF;
  -- 설정 값은 건드리지 않았다(환불 기간이 읽힌다)
  IF public.market_purchase_refund_days() IS NULL THEN
    RAISE EXCEPTION 'VERIFY: refundDays not readable';
  END IF;
END;
$verify_market_download_period$;

NOTIFY pgrst, 'reload schema';
$rh_src_migration$);
SELECT pg_temp.ctx_set('src_down', $rh_src_down$-- 28번 묶음 되돌리기: supabase/migrations/20261228100000_market_download_period.sql 의 함수·트리거만 걷어 낸다(계획 docs/plan-bundle28-download-period.md 12-1 의 10·12-5).
-- 하는 일: 트리거 4개와 새 함수 7개를 지우고, 다시 정의한 함수 6개를 28번 전 정의(2026-11-30 운영 값)로 되돌린다.
-- 남기는 것: 열 7개와 이미 찍힌 값(증빙이고, 새 코드가 운영에 있는 동안 열이 사라지면 권리 조회가 깨진다). 제약 3개도 남긴다.
--   새 권한 purchase.periods.manage 를 받은 행도 남는다(옛 코드는 모르는 권한 값을 무시한다).
-- 순서(계획 12-5 — 바꾸면 안 된다): ① 끄기 스크립트(값 먼저) → ② 코드를 28번 전으로 되돌리고 운영에 나간 것을 확인 → ③ 이 파일.
--   Vercel 에서 28번 이전 배포로 바로 되돌리는 것도 ②다. 값이 켜진 채 옛 코드·옛 함수가 되면 결제가 닫히고 환불 기간이 지금 값으로 세어진다.
-- 사전 검사(하나라도 걸리면 멈춘다):
--   ⓪ 다시 정의한 함수 6개가 28번 값임(다르면 뒤 묶음이 다시 정의한 것)
--   ① 두 다운로드 일수가 켜져 있음(먼저 끄기 스크립트)
--   ② 설정의 요약 합계가 220자를 넘거나, 요약 줄 downloadPeriod·새 자리표시가 남아 있음(옛 함수와 옛 코드로는 묶음이 만들어지지 않아 결제가 닫힌다)
--   ③ 설정의 refundDays 가 '환불 기간이 아직 남은 완료 주문'의 고정 값 가운데 가장 큰 값보다 작음(옛 환불 함수는 지금 값으로 세어 그 주문의 기간이 줄어든다)
-- 알아 둘 것: 트리거가 없는 동안 처음 받은 주문은 download_first_at 이 비어 있다가 다시 적용한 뒤 다음 받기 때 찍힌다(회원에게 유리한 쪽이라 그대로 둔다).
-- 28번이 적용된 채 아래 옛 되돌리기 파일을 돌릴 일이 생기면 이 파일이 먼저다(28번이 다시 정의한 함수·기대는 표를 건드린다):
--   7번 20261123100000_market_purchase_notice_down.sql(동의 기록 표·설정 행을 지움 — 사전 검사 없이 돈다), 8번 20261124100000_market_material_refund_down.sql
--   (admin_exception_market_refund 를 지움), 권한 20261117120000_admin_permission_grants_replace_down.sql(replace_admin_permission_grants 를 지움 — 사전 검사 없이 돈다).
--   이 셋은 스스로 멈추지 않으므로 사람이 순서를 지킨다. 11번·12번 down 과 20261118120000 down 은 28번 값에서 사전 검사로 멈춘다(그것이 맞다).
-- 이 파일은 이력 행을 지우지 않는다(supabase_migrations.schema_migrations 의 '20261228100000' 행은 적용 절차에서 따로 다룬다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
-- 잠그는 순서는 적용 때와 같다
LOCK TABLE public.market_refund_requests IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_purchase_orders IN SHARE ROW EXCLUSIVE MODE;

DROP TABLE IF EXISTS pg_temp._b28_down_before;
CREATE TEMP TABLE _b28_down_before (k text PRIMARY KEY, v text) ON COMMIT DROP;

DO $down_precheck_market_download_period$
DECLARE
  -- {서명, 28번 값}
  v_changed text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9']
  ];
  v_value jsonb;
  v_days integer;
  v_total integer;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_changed, 1) LOOP
    IF to_regprocedure(v_changed[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_changed[i][1]))) <> v_changed[i][2] THEN
      RAISE EXCEPTION 'DOWN PRECHECK: % is not the bundle 28 definition (%)', v_changed[i][1],
        CASE WHEN to_regprocedure(v_changed[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_changed[i][1]))) END;
    END IF;
  END LOOP;
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  IF v_value IS NULL OR jsonb_typeof(v_value) <> 'object' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: market_purchase_policy missing';
  END IF;
  -- ① 두 일수가 켜져 있으면 먼저 끄기 스크립트
  IF (v_value ? 'downloadHoldDays') OR (v_value ? 'downloadAfterDays') THEN
    RAISE EXCEPTION 'DOWN PRECHECK: download period is on — run the bundle 28 off script first';
  END IF;
  -- ② 옛 함수·옛 코드로도 2판 묶음이 만들어져야 한다: 요약 합계 220자 이하, 요약 줄 downloadPeriod 없음, 새 자리표시 없음
  SELECT COALESCE(sum(char_length(e.value)), 0) INTO v_total
    FROM jsonb_each_text(CASE WHEN jsonb_typeof(v_value -> 'consentSummary') = 'object' THEN v_value -> 'consentSummary' ELSE '{}'::jsonb END) e;
  IF v_total > 220 THEN
    RAISE EXCEPTION 'DOWN PRECHECK: consent summary total % > 220', v_total;
  END IF;
  IF (v_value -> 'consentSummary') ? 'downloadPeriod'
     OR strpos(v_value::text, '{자료보관기간}') > 0 OR strpos(v_value::text, '{자료다운로드기간}') > 0 THEN
    RAISE EXCEPTION 'DOWN PRECHECK: downloadPeriod summary line or new placeholders remain in market_purchase_policy';
  END IF;
  -- ③ 환불 기간이 아직 남은 완료 주문의 고정 값보다 설정 값이 작으면, 옛 환불 함수가 그 주문의 기간을 줄인다
  v_days := public.market_purchase_refund_days();
  IF v_days IS NULL THEN
    RAISE EXCEPTION 'DOWN PRECHECK: refundDays is not readable';
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_purchase_orders o
              WHERE o.status = 'completed' AND o.refund_period_days IS NOT NULL AND o.refund_period_days > v_days
                AND public.market_refund_deadline(o.created_at, o.refund_period_days) > now()) THEN
    RAISE EXCEPTION 'DOWN PRECHECK: refundDays % is shorter than the fixed refund period of an order still inside its period', v_days;
  END IF;
  -- 되돌린 뒤 대조할 값: 자료·충전 동의 지문
  INSERT INTO _b28_down_before (k, v)
  SELECT 'market_notice_sha256', public.build_checkout_consent_v2('market', v_value, v_days) -> 'details' ->> 'noticeSha256';
  INSERT INTO _b28_down_before (k, v)
  SELECT 'point_notice_sha256',
         public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
    FROM public.system_settings s WHERE s.key = 'point_charge_policy';
END;
$down_precheck_market_download_period$;

-- 1. 트리거 4개 ---------------------------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_market_refund_requests_extend_download ON public.market_refund_requests;
DROP TRIGGER IF EXISTS trg_market_download_events_first_download ON public.market_download_events;
DROP TRIGGER IF EXISTS guard_market_purchase_orders_periods ON public.market_purchase_orders;
DROP TRIGGER IF EXISTS trg_market_purchase_orders_fill_periods ON public.market_purchase_orders;

-- 2. 다시 정의한 함수 6개를 28번 전 정의로(서명 그대로 — 실행 권한은 그대로 남는다) ---------------------------------------
CREATE OR REPLACE FUNCTION public.build_checkout_consent_v2(p_kind text, p_value jsonb, p_refund_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_build_checkout_consent_v2$
DECLARE
  c_years constant text := '1';
  v_days text;
  v_roles text[];
  v_required boolean[];
  v_role_ph text[];
  v_targets text[];
  v_required_targets text[];
  v_summary jsonb;
  v_items jsonb;
  v_item jsonb;
  v_target_json jsonb;
  v_key text;
  v_view text;
  v_link text;
  v_line text;
  v_body text;
  v_total integer := 0;
  v_one_line text[] := '{}';
  v_one_line_max integer[] := '{}';
  v_keys text[] := '{}';
  v_used_targets text[] := '{}';
  v_used_links text[] := '{}';
  v_summary_out jsonb := '[]'::jsonb;
  v_items_out jsonb := '[]'::jsonb;
  v_texts_out jsonb;
  v_lines text[];
  v_footer jsonb;
  v_doc jsonb;
  v_text text;
  v_details jsonb;
  i integer;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('market', 'point_charge') OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR p_refund_days IS NULL OR p_refund_days <= 0 THEN
    RETURN NULL;
  END IF;
  v_days := p_refund_days::text;
  IF p_kind = 'market' THEN
    v_roles := ARRAY['refundPeriod', 'restriction', 'note'];
    v_required := ARRAY[true, true, false];
    v_role_ph := ARRAY['{자료환불기간}', '', ''];
    v_targets := ARRAY['confirmNotice', 'usageScopeNotice', 'downloadPeriodNotice'];
    v_required_targets := ARRAY['confirmNotice'];
  ELSE
    v_roles := ARRAY['refundPeriod', 'restriction', 'validity', 'minor', 'note'];
    v_required := ARRAY[true, true, true, true, false];
    v_role_ph := ARRAY['{충전환불기간}', '', '{충전유효기간}', '', ''];
    v_targets := ARRAY['checkoutItems.product', 'checkoutItems.validity', 'checkoutItems.refund', 'checkoutItems.restriction',
                       'checkoutItems.otherCases', 'minorNotice'];
    v_required_targets := v_targets;
  END IF;

  -- (a) 제목(한 줄 규칙은 아래 (S1) 에서 함께)
  IF jsonb_typeof(p_value -> 'consentTitle') IS DISTINCT FROM 'string' THEN
    RETURN NULL;
  END IF;
  IF strpos(p_value ->> 'consentTitle', '[필수]') > 0 THEN
    RETURN NULL;
  END IF;
  v_one_line := v_one_line || (p_value ->> 'consentTitle');
  v_one_line_max := v_one_line_max || 26;

  -- (b) 요약 줄: 객체, 모르는 키 없음, 역할 순서, 선택 역할은 키가 없을 때만 빠짐
  v_summary := p_value -> 'consentSummary';
  IF jsonb_typeof(v_summary) IS DISTINCT FROM 'object' THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(v_summary) k WHERE NOT (k = ANY (v_roles))) THEN
    RETURN NULL;
  END IF;
  FOR i IN 1 .. array_length(v_roles, 1) LOOP
    IF NOT (v_summary ? v_roles[i]) THEN
      IF v_required[i] THEN
        RETURN NULL;
      END IF;
      CONTINUE;
    END IF;
    IF jsonb_typeof(v_summary -> v_roles[i]) IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_line := v_summary ->> v_roles[i];
    IF v_role_ph[i] <> '' AND strpos(v_line, v_role_ph[i]) = 0 THEN
      RETURN NULL;
    END IF;
    v_one_line := v_one_line || v_line;
    v_one_line_max := v_one_line_max || 120;
    v_total := v_total + char_length(v_line);
    v_summary_out := v_summary_out || to_jsonb(CASE p_kind
      WHEN 'market' THEN replace(v_line, '{자료환불기간}', v_days)
      ELSE replace(replace(v_line, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
  END LOOP;
  IF p_kind = 'market' AND v_total > 220 THEN
    RETURN NULL;
  END IF;

  -- (d)(e) 항목: 1~6개, 정확한 키 모양, key 규칙·중복 없음, textKeys 1~6개·전체 중복 없음·가리킬 수 있는 본문만, link 는 각각 한 번까지
  v_items := p_value -> 'consentItems';
  IF jsonb_typeof(v_items) IS DISTINCT FROM 'array' OR jsonb_array_length(v_items) < 1 OR jsonb_array_length(v_items) > 6 THEN
    RETURN NULL;
  END IF;
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    IF jsonb_typeof(v_item) IS DISTINCT FROM 'object' OR jsonb_typeof(v_item -> 'view') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_view := v_item ->> 'view';
    IF v_view NOT IN ('text', 'link')
       OR (SELECT string_agg(k COLLATE "C", ',' ORDER BY k COLLATE "C") FROM jsonb_object_keys(v_item) k)
          IS DISTINCT FROM (CASE v_view WHEN 'text' THEN 'key,label,textKeys,view' ELSE 'key,label,link,view' END) THEN
      RETURN NULL;
    END IF;
    IF jsonb_typeof(v_item -> 'key') IS DISTINCT FROM 'string' OR jsonb_typeof(v_item -> 'label') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_key := v_item ->> 'key';
    IF v_key !~ '^[a-z][A-Za-z0-9]{0,29}$' OR v_key = ANY (v_keys) THEN
      RETURN NULL;
    END IF;
    v_keys := v_keys || v_key;
    v_one_line := v_one_line || (v_item ->> 'label');
    v_one_line_max := v_one_line_max || 30;
    IF v_view = 'text' THEN
      IF jsonb_typeof(v_item -> 'textKeys') IS DISTINCT FROM 'array'
         OR jsonb_array_length(v_item -> 'textKeys') < 1 OR jsonb_array_length(v_item -> 'textKeys') > 6 THEN
        RETURN NULL;
      END IF;
      v_texts_out := '[]'::jsonb;
      FOR v_target_json IN SELECT t.value FROM jsonb_array_elements(v_item -> 'textKeys') WITH ORDINALITY AS t(value, n) ORDER BY t.n LOOP
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' OR NOT ((v_target_json #>> '{}') = ANY (v_targets))
           OR (v_target_json #>> '{}') = ANY (v_used_targets) THEN
          RETURN NULL;
        END IF;
        v_used_targets := v_used_targets || (v_target_json #>> '{}');
        -- (e) 정해진 잎만 읽는다(일반 경로 풀이 금지)
        v_target_json := CASE v_target_json #>> '{}'
          WHEN 'confirmNotice' THEN p_value -> 'confirmNotice'
          WHEN 'usageScopeNotice' THEN p_value -> 'usageScopeNotice'
          WHEN 'downloadPeriodNotice' THEN p_value -> 'downloadPeriodNotice'
          WHEN 'checkoutItems.product' THEN p_value -> 'checkoutItems' -> 'product'
          WHEN 'checkoutItems.validity' THEN p_value -> 'checkoutItems' -> 'validity'
          WHEN 'checkoutItems.refund' THEN p_value -> 'checkoutItems' -> 'refund'
          WHEN 'checkoutItems.restriction' THEN p_value -> 'checkoutItems' -> 'restriction'
          WHEN 'checkoutItems.otherCases' THEN p_value -> 'checkoutItems' -> 'otherCases'
          WHEN 'minorNotice' THEN p_value -> 'minorNotice'
        END;
        -- (S) 본문: 글자, 비지 않음, 채운 뒤 중괄호 없음(LF 는 허용)
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' THEN
          RETURN NULL;
        END IF;
        v_body := v_target_json #>> '{}';
        IF v_body !~ '[^ \t\n\r]' THEN
          RETURN NULL;
        END IF;
        IF (CASE p_kind WHEN 'market' THEN replace(v_body, '{자료환불기간}', '')
            ELSE replace(replace(v_body, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]' THEN
          RETURN NULL;
        END IF;
        v_texts_out := v_texts_out || to_jsonb(CASE p_kind
          WHEN 'market' THEN replace(v_body, '{자료환불기간}', v_days)
          ELSE replace(replace(v_body, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
      END LOOP;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(v_item ->> 'label', '{자료환불기간}', v_days)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'text',
        'texts', v_texts_out));
    ELSE
      IF jsonb_typeof(v_item -> 'link') IS DISTINCT FROM 'string' THEN
        RETURN NULL;
      END IF;
      v_link := v_item ->> 'link';
      IF v_link NOT IN ('refundPolicy', 'serviceTerms') OR v_link = ANY (v_used_links) THEN
        RETURN NULL;
      END IF;
      v_used_links := v_used_links || v_link;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(v_item ->> 'label', '{자료환불기간}', v_days)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'link',
        'link', v_link));
    END IF;
  END LOOP;

  -- (f) 포함: 필수 본문과 두 링크
  IF NOT (v_required_targets <@ v_used_targets) OR NOT (ARRAY['refundPolicy', 'serviceTerms'] <@ v_used_links) THEN
    RETURN NULL;
  END IF;

  -- (S)(S1)(c) 한 줄 칸(제목·요약 줄·항목 이름): 1~최대 글자(채우기 전 코드포인트), 비지 않음, LF 없음, 채운 뒤 중괄호 없음, 숫자·기간 낱말 없음
  FOR i IN 1 .. array_length(v_one_line, 1) LOOP
    v_line := v_one_line[i];
    IF char_length(v_line) < 1 OR char_length(v_line) > v_one_line_max[i]
       OR v_line !~ '[^ \t\n\r]'
       OR strpos(v_line, chr(10)) > 0
       OR (CASE p_kind WHEN 'market' THEN replace(v_line, '{자료환불기간}', '')
           ELSE replace(replace(v_line, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]'
       OR v_line ~ '[0-9０-９]'
       OR v_line ~ '([일이삼사오육칠팔구십백]+|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열|스무|서른)[ \t\n]*(일째|일|년|개월|달|주일|주|시간)'
       OR v_line ~ '(하루|이틀|사흘|나흘|열흘|보름|한 해)' THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- (g) 링크 문서가 보여야 함: 원본 객체, enabled 정확히 true, label·content 비지 않은 글자, 사본 하나 이상
  SELECT s.value INTO v_footer FROM public.system_settings s WHERE s.key = 'site_footer_content';
  FOREACH v_link IN ARRAY ARRAY['refundPolicy', 'serviceTerms'] LOOP
    v_doc := v_footer -> 'policyDocuments' -> v_link;
    IF jsonb_typeof(v_doc) IS DISTINCT FROM 'object'
       OR (v_doc -> 'enabled') IS DISTINCT FROM 'true'::jsonb
       OR jsonb_typeof(v_doc -> 'label') IS DISTINCT FROM 'string' OR (v_doc ->> 'label') !~ '[^ \t\n\r]'
       OR jsonb_typeof(v_doc -> 'content') IS DISTINCT FROM 'string' OR (v_doc ->> 'content') !~ '[^ \t\n\r]'
       OR NOT EXISTS (SELECT 1 FROM public.policy_document_snapshots d WHERE d.doc_key = v_link) THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- 원문(5-1): 제목, 요약 줄, 항목마다 이름 + (본문들 | '링크:' + 키), LF 로 잇는다(끝 LF 없음, trim·정규화 없음)
  v_lines := ARRAY[CASE p_kind WHEN 'market' THEN replace(p_value ->> 'consentTitle', '{자료환불기간}', v_days)
                   ELSE replace(replace(p_value ->> 'consentTitle', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END];
  v_lines := v_lines || ARRAY(SELECT e.value #>> '{}' FROM jsonb_array_elements(v_summary_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n);
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    v_lines := v_lines || (v_item ->> 'label');
    IF v_item ->> 'view' = 'text' THEN
      v_lines := v_lines || ARRAY(SELECT t.value #>> '{}' FROM jsonb_array_elements(v_item -> 'texts') WITH ORDINALITY AS t(value, n) ORDER BY t.n);
    ELSE
      v_lines := v_lines || ('링크:' || (v_item ->> 'link'));
    END IF;
  END LOOP;
  v_text := array_to_string(v_lines, chr(10));
  v_details := jsonb_build_object(
    'consentFormat', 2,
    'consentTitle', v_lines[1],
    'consentSummary', v_summary_out,
    'consentItems', v_items_out,
    'noticeSha256', encode(sha256(convert_to(v_text, 'UTF8')), 'hex'),
    'refundDays', p_refund_days);
  RETURN jsonb_build_object('text', v_text, 'details', v_details);
END;
$fn_build_checkout_consent_v2$;

CREATE OR REPLACE FUNCTION public.record_purchase_notice_ack(p_user_id uuid, p_idempotency_key uuid, p_notice_sha256 text, p_cart_texts_sha256 text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_purchase_notice_ack$
DECLARE
  v_existing_sha text;
  v_value jsonb;
  v_days_numeric numeric;
  v_days integer;
  v_label text;
  v_notice text;
  v_text text;
  v_sha text;
  v_inserted_id uuid;
  v_details jsonb;
  -- [11번] 시작
  v_existing_format smallint;
  v_existing_cart text;
  v_format smallint;
  v_built jsonb;
  v_cart jsonb;
  v_refund_doc text;
  v_terms_doc text;
  -- [11번] 끝
BEGIN
  -- ① 입력 검사
  IF p_user_id IS NULL OR p_idempotency_key IS NULL OR p_notice_sha256 IS NULL OR p_notice_sha256 !~ '^[0-9a-f]{64}$'
     -- [11번] 시작
     OR (p_cart_texts_sha256 IS NOT NULL AND p_cart_texts_sha256 !~ '^[0-9a-f]{64}$') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_INPUT_INVALID', 'consentFormat', NULL);
    -- [11번] 끝
  END IF;

  -- ② 같은 키로 이미 기록했고 지문이 같으면 그대로 통과(402 뒤 다시 누르기, 503 뒤 재시도)
  -- [11번] 장바구니 문구 지문도 같아야 한다(NULL 끼리도 같음 — 옛 코드의 재시도가 replay 로 끝나게)
  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256'
    INTO v_existing_sha, v_existing_format, v_existing_cart
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF FOUND AND v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;

  -- ③ 지금 정책: 판(consentFormat), refundDays 는 숫자·정수·양수
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  -- [11번] 시작: 판 — 없거나 숫자 1 → 1, 숫자 2 → 2, 그 밖 → 닫힘(consentFormat null)
  v_format := CASE
    WHEN v_value IS NULL OR jsonb_typeof(v_value) <> 'object' THEN NULL
    WHEN NOT (v_value ? 'consentFormat') THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 1 THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 2 THEN 2
  END;
  IF v_format IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', NULL);
  END IF;
  -- [11번] 끝
  IF jsonb_typeof(v_value -> 'refundDays') IS DISTINCT FROM 'number' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days_numeric := (v_value ->> 'refundDays')::numeric;
  IF v_days_numeric <> trunc(v_days_numeric) OR v_days_numeric <= 0 OR v_days_numeric > 3650 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days := v_days_numeric::integer;
  -- [11번] 시작: 장바구니 문구(판과 관계없음)
  v_cart := public.build_market_cart_texts(v_value);
  IF v_format = 2 THEN
    -- 2판: 묶음(문구·링크 문서 검사 포함)과 두 문서 지문. 사본이 없으면 NULL 로 두지 않고 닫는다.
    v_built := public.build_checkout_consent_v2('market', v_value, v_days);
    SELECT d.content_sha256 INTO v_refund_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'refundPolicy' ORDER BY d.seq DESC LIMIT 1;
    SELECT d.content_sha256 INTO v_terms_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'serviceTerms' ORDER BY d.seq DESC LIMIT 1;
    IF v_built IS NULL OR v_refund_doc IS NULL OR v_terms_doc IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 2);
    END IF;
    v_text := v_built ->> 'text';
    v_details := v_built -> 'details';
    v_sha := v_details ->> 'noticeSha256';
  ELSE
  -- [11번] 끝
    -- 1판: 두 문구는 비어 있지 않은 글자(지금 규칙 그대로)
    IF jsonb_typeof(v_value -> 'checkboxLabel') IS DISTINCT FROM 'string'
       OR jsonb_typeof(v_value -> 'confirmNotice') IS DISTINCT FROM 'string' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_label := replace(v_value ->> 'checkboxLabel', '{자료환불기간}', v_days::text);
    v_notice := replace(v_value ->> 'confirmNotice', '{자료환불기간}', v_days::text);
    IF btrim(v_label) = '' OR btrim(v_notice) = '' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_text := v_label || chr(10) || v_notice;
    v_sha := encode(sha256(convert_to(v_text, 'UTF8')), 'hex');
    v_details := jsonb_build_object('checkboxLabel', v_label, 'confirmNotice', v_notice, 'noticeSha256', v_sha, 'refundDays', v_days,
                                    'consentFormat', 1);
  END IF;

  -- ④ 같은 키를 다른 화면(지문)으로 다시 쓰면 거절 — 화면은 새 키를 만든다
  IF v_existing_sha IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;

  -- ⑤ 화면에 보인 문구가 지금 문구와 다르면 거절
  IF v_sha <> p_notice_sha256 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 시작: 화면에 보인 장바구니 문구가 지금 문구와 다르거나 지금 문구가 규칙 위반이면 기록하지 않고 거절(인자 NULL = 옛 코드는 지금처럼 기록)
  IF p_cart_texts_sha256 IS NOT NULL AND (v_cart IS NULL OR (v_cart ->> 'cartTextsSha256') <> p_cart_texts_sha256) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 끝

  -- ⑥ 기록
  INSERT INTO public.market_purchase_notice_acks (user_id, idempotency_key, notice_sha256, notice_text, refund_days,
                                                  consent_format, refund_policy_sha256, terms_policy_sha256, consent_details)
  VALUES (p_user_id, p_idempotency_key, v_sha, v_text, v_days,
          v_format, CASE WHEN v_format = 2 THEN v_refund_doc END, CASE WHEN v_format = 2 THEN v_terms_doc END,
          CASE WHEN v_format = 2
               THEN jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END,
                                       'consent', v_details - 'noticeSha256' - 'plan')
               ELSE jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END) END)
  ON CONFLICT (user_id, idempotency_key) DO NOTHING
  RETURNING id INTO v_inserted_id;
  IF v_inserted_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'replay', false, 'consentFormat', v_format);
  END IF;

  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256'
    INTO v_existing_sha, v_existing_format, v_existing_cart
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;
  RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
END;
$fn_record_purchase_notice_ack$;

CREATE OR REPLACE FUNCTION public.market_partial_refund_calc(p_order_id uuid, p_base_time timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_partial_refund_calc$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_days integer;
  v_deadline timestamptz;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
BEGIN
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND OR v_order.status <> 'completed' OR v_order.purchase_type <> 'bundle' THEN
    RETURN jsonb_build_object('code', 'NOT_ELIGIBLE');
  END IF;
  v_days := public.market_purchase_refund_days();
  IF v_days IS NULL THEN
    RETURN jsonb_build_object('code', 'POLICY_UNAVAILABLE');
  END IF;
  v_deadline := public.market_refund_deadline(v_order.created_at, v_days);
  IF NOT (p_base_time < v_deadline) THEN
    RETURN jsonb_build_object('code', 'REFUND_PERIOD_EXPIRED', 'deadline', v_deadline);
  END IF;
  v_state := public.market_bundle_refund_state(p_order_id);
  IF jsonb_array_length(v_state -> 'composition') = 0 OR (v_state ->> 'list_sum')::integer <= 0 THEN
    RETURN jsonb_build_object('code', 'COMPOSITION_UNKNOWN');
  END IF;
  IF (v_state ->> 'download_count')::integer = 0 AND v_order.refund_committed_credits = 0 THEN
    RETURN jsonb_build_object('code', 'FULL_REFUND_AVAILABLE', 'deadline', v_deadline);
  END IF;
  SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_targets
    FROM jsonb_array_elements(v_state -> 'composition') e
   WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'provided')))
     AND NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
  IF cardinality(v_targets) = 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  v_amount := public.market_bundle_refund_amount(p_order_id, v_targets);
  IF v_amount <= 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  RETURN jsonb_build_object('code', 'OK', 'targets', to_jsonb(v_targets), 'amount', v_amount, 'deadline', v_deadline,
                            'provided', v_state -> 'provided', 'state', v_state);
END;
$fn_market_partial_refund_calc$;

CREATE OR REPLACE FUNCTION public.admin_exception_market_refund(p_admin_id uuid, p_order_id uuid, p_claim_type text, p_claim_channel text, p_subproduct_ids uuid[], p_expected_credits integer, p_expected_committed integer, p_reason text, p_support_ticket_id uuid, p_ticket_revision_id uuid, p_claim_received_at timestamp with time zone, p_confirmed_refund_credits integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_exception_market_refund$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_is_owner boolean;
  v_limits jsonb;
  v_per_request numeric;
  v_base timestamptz;
  v_ticket public.support_tickets%ROWTYPE;
  v_ticket_snapshot jsonb;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
  v_calc jsonb;
  v_days integer;
  v_plan jsonb;
  v_request_id uuid;
  v_settle jsonb;
  v_remaining uuid[];
BEGIN
  IF p_claim_type NOT IN ('defect', 'withdrawal') OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
  END IF;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  END IF;
  IF v_order.user_id = p_admin_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'SELF_TARGET');
  END IF;
  PERFORM 1 FROM public.profiles WHERE id = v_order.user_id FOR UPDATE;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id FOR UPDATE;
  PERFORM 1 FROM public.market_purchase_lines WHERE order_id = v_order.id FOR UPDATE;

  SELECT (p.is_admin IS TRUE AND p.admin_role = 'owner') INTO v_is_owner FROM public.profiles p WHERE p.id = p_admin_id;
  v_is_owner := COALESCE(v_is_owner, false);
  IF NOT v_is_owner THEN
    SELECT g.limits INTO v_limits FROM public.admin_permission_grants g
     WHERE g.user_id = p_admin_id AND g.permission = 'refunds.market' FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
    END IF;
  END IF;

  IF v_order.status <> 'completed' OR v_order.refund_committed_credits <> COALESCE(p_expected_committed, -1) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('committed', v_order.refund_committed_credits, 'status', v_order.status));
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_refund_requests WHERE order_id = v_order.id AND status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PENDING_REQUEST_EXISTS');
  END IF;
  IF v_order.purchase_type = 'subproduct' AND public.market_order_upgrade_blocker(v_order.id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'UPGRADE_BASE_ORDER');
  END IF;

  -- 접수 시각
  IF p_claim_type = 'withdrawal' THEN
    IF p_claim_channel = 'ticket' THEN
      SELECT * INTO v_ticket FROM public.support_tickets WHERE id = p_support_ticket_id;
      IF NOT FOUND OR v_ticket.user_id <> v_order.user_id THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      IF p_ticket_revision_id IS NOT NULL THEN
        SELECT written_at INTO v_base FROM public.support_ticket_revisions
         WHERE id = p_ticket_revision_id AND ticket_id = v_ticket.id;
        IF NOT FOUND THEN
          RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
        END IF;
      ELSE
        v_base := COALESCE(v_ticket.member_updated_at, v_ticket.created_at);
      END IF;
      IF v_base < v_order.created_at THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      SELECT jsonb_build_object(
               'ticket_id', v_ticket.id, 'created_at', v_ticket.created_at, 'member_updated_at', v_ticket.member_updated_at,
               'subject', v_ticket.subject, 'message', v_ticket.message, 'category_id', v_ticket.category_id,
               'revisions', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'subject', r.subject, 'message', r.message,
                                                                       'category_id', r.category_id, 'written_at', r.written_at)
                                                    ORDER BY r.written_at)
                                        FROM public.support_ticket_revisions r WHERE r.ticket_id = v_ticket.id), '[]'::jsonb))
        INTO v_ticket_snapshot;
    ELSIF p_claim_channel IN ('email', 'phone') THEN
      IF NOT v_is_owner THEN
        RETURN jsonb_build_object('ok', false, 'code', 'OWNER_ONLY');
      END IF;
      IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
        RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
      END IF;
      v_base := p_claim_received_at;
    ELSE
      RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
    END IF;
    -- TARGET_CHANGED 로 거부된 앞 부분 신청이 더 이르면 그 시각
    v_base := LEAST(v_base, COALESCE((SELECT min(COALESCE(r.claim_received_at, r.created_at)) FROM public.market_refund_requests r
                                       WHERE r.order_id = v_order.id AND r.status = 'rejected' AND r.reject_code = 'TARGET_CHANGED'), v_base));
  ELSE
    IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
    END IF;
    v_base := p_claim_received_at;
  END IF;

  -- 대상·금액
  IF v_order.purchase_type = 'subproduct' THEN
    IF p_claim_type = 'withdrawal' THEN
      v_days := public.market_purchase_refund_days();
      IF v_days IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
      END IF;
      IF EXISTS (SELECT 1 FROM public.market_download_events WHERE order_id = v_order.id) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'ALREADY_DOWNLOADED');
      END IF;
      IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
      END IF;
    END IF;
    v_targets := NULL;
    v_amount := v_order.charged_credits - v_order.refund_committed_credits;
  ELSE
    v_state := public.market_bundle_refund_state(v_order.id);
    IF jsonb_array_length(v_state -> 'composition') = 0 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'COMPOSITION_UNKNOWN');
    END IF;
    SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_remaining
      FROM jsonb_array_elements(v_state -> 'composition') e
     WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
    IF p_claim_type = 'withdrawal' THEN
      IF (v_state ->> 'download_count')::integer = 0 THEN
        v_days := public.market_purchase_refund_days();
        IF v_days IS NULL THEN
          RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
        END IF;
        IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
          RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
        END IF;
        v_targets := v_remaining;
      ELSE
        v_calc := public.market_partial_refund_calc(v_order.id, v_base);
        IF v_calc ->> 'code' <> 'OK' THEN
          RETURN jsonb_build_object('ok', false, 'code', v_calc ->> 'code', 'details', v_calc - 'state');
        END IF;
        v_targets := ARRAY(SELECT jsonb_array_elements_text(v_calc -> 'targets'))::uuid[];
      END IF;
    ELSE
      IF p_subproduct_ids IS NULL OR cardinality(p_subproduct_ids) = 0 OR NOT (p_subproduct_ids <@ v_remaining) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TARGET_INVALID');
      END IF;
      v_targets := p_subproduct_ids;
    END IF;
    v_amount := public.market_bundle_refund_amount(v_order.id, v_targets);
  END IF;

  IF v_amount IS NULL OR v_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTHING_TO_REFUND');
  END IF;
  IF p_expected_credits IS DISTINCT FROM v_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('amount', v_amount, 'targets', to_jsonb(v_targets), 'committed', v_order.refund_committed_credits));
  END IF;
  IF p_claim_type = 'defect' AND NOT v_is_owner THEN
    v_per_request := CASE WHEN jsonb_typeof(v_limits -> 'per_request') = 'number' THEN (v_limits ->> 'per_request')::numeric END;
    IF v_per_request IS NULL OR v_order.refund_committed_credits + v_amount > v_per_request THEN
      RETURN jsonb_build_object('ok', false, 'code', 'ADMIN_LIMIT_EXCEEDED');
    END IF;
  END IF;

  v_plan := public.market_refund_allocate(v_order.id, v_amount);
  IF v_plan ->> 'code' NOT IN ('OK', 'NEEDS_OWNER') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'TARGET_CHANGED');
  END IF;
  IF v_plan ->> 'code' = 'OK' AND (v_plan ->> 'unrecovered')::integer > 0
     AND p_confirmed_refund_credits IS DISTINCT FROM (v_plan ->> 'restorable')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MARKET_REFUND_SHORTFALL', 'details', v_plan);
  END IF;

  INSERT INTO public.market_refund_requests (
    workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status, reason,
    eligibility_snapshot, refund_kind, refund_subproduct_ids, requested_by, support_ticket_id, claim_received_at,
    claim_type, claim_channel)
  VALUES (v_order.workspace_subject, v_order.user_id, v_order.item_id, 'v2_order', v_order.id, v_amount,
          CASE WHEN v_plan ->> 'code' = 'NEEDS_OWNER' THEN 'pending' ELSE 'approved' END, btrim(p_reason),
          jsonb_build_object('kind', 'exception', 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                             'base_time', v_base, 'targets', to_jsonb(v_targets), 'state', v_state, 'calc', v_calc,
                             'ticket', v_ticket_snapshot, 'judged_at', now()),
          'exception', v_targets, p_admin_id, p_support_ticket_id, v_base, p_claim_type, p_claim_channel)
  RETURNING id INTO v_request_id;

  IF v_plan ->> 'code' = 'NEEDS_OWNER' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NEEDS_OWNER', 'request_id', v_request_id, 'details', v_plan);
  END IF;

  v_settle := public.market_refund_settle(v_request_id, p_admin_id, v_plan, btrim(p_reason));
  IF v_order.purchase_type = 'subproduct' THEN
    UPDATE public.market_entitlements SET status = 'refunded' WHERE source_order_id = v_order.id AND status = 'active';
  END IF;
  PERFORM public.market_rebuild_order_entitlements(v_order.user_id, v_order.item_id);
  PERFORM public.record_admin_audit(p_admin_id, 'market_refund_exception', 'market_refund_request', v_request_id::text,
    v_order.user_id, (v_settle ->> 'restored')::integer + (v_settle ->> 'reissued')::integer, btrim(p_reason),
    jsonb_build_object('order_id', v_order.id, 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                       'requested', v_amount, 'targets', to_jsonb(v_targets), 'unrecovered', (v_settle ->> 'unrecovered')::integer),
    NULL);
  RETURN jsonb_build_object('ok', true, 'request_id', v_request_id, 'amount', v_amount,
                            'new_balance', (v_settle ->> 'new_balance')::integer, 'shortfall', (v_settle ->> 'unrecovered')::integer);
END;
$fn_admin_exception_market_refund$;

CREATE OR REPLACE FUNCTION public.member_refund_deadlines(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_refund_deadlines$
DECLARE
  v_facts jsonb;
  v_expiry timestamptz;
  v_charge timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_material timestamptz;
BEGIN
  v_facts := public.member_withdrawal_facts(p_user_id, true);
  IF v_facts IS NULL OR (v_facts ->> 'exists') IS DISTINCT FROM 'true' THEN
    RETURN NULL;
  END IF;
  SELECT min((b.e ->> 'expires_at')::timestamptz) INTO v_expiry
    FROM jsonb_array_elements(v_facts -> 'balance' -> 'breakdown') AS b(e)
   WHERE (b.e ->> 'paid')::boolean AND (b.e ->> 'forfeited')::integer > 0;
  SELECT min((x.e ->> 'refundable_until')::timestamptz) INTO v_charge
    FROM public.credit_sources s,
         LATERAL (SELECT public.get_point_charge_refund_eligibility(p_user_id, s.id) AS e) x
   WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase' AND s.remaining_credits > 0
     AND (x.e -> 'allowed') = 'true'::jsonb;
  IF v_days IS NOT NULL THEN
    SELECT min(public.market_refund_deadline(o.created_at, v_days)) INTO v_material
      FROM public.market_purchase_orders o
     WHERE o.user_id = p_user_id AND o.status = 'completed'
       AND (o.purchase_type = 'bundle'
            OR (COALESCE(o.refund_committed_credits, 0) = 0
                AND NOT EXISTS (SELECT 1 FROM public.market_download_events d WHERE d.order_id = o.id)
                AND NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status IN ('pending', 'approved'))))
       AND public.market_refund_deadline(o.created_at, v_days) > now();
  END IF;
  RETURN jsonb_build_object(
    'paidBalance', COALESCE((v_facts -> 'balance' ->> 'forfeitPaid')::integer, 0),
    'earliestCreditExpiry', v_expiry,
    'chargeRefundUntil', v_charge,
    'materialRefundUntil', v_material);
END;
$fn_member_refund_deadlines$;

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
       'members.memo', 'members.suspend'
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

-- 3. 새 함수 7개(되돌린 함수들이 더는 부르지 않는다) --------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.admin_extend_market_download(uuid, uuid, timestamptz, date, text, uuid);
DROP FUNCTION IF EXISTS public.market_refund_requests_extend_download();
DROP FUNCTION IF EXISTS public.guard_market_purchase_orders_periods();
DROP FUNCTION IF EXISTS public.market_download_events_mark_first_download();
DROP FUNCTION IF EXISTS public.market_purchase_orders_fill_periods();
DROP FUNCTION IF EXISTS public.market_purchase_download_after_days();
DROP FUNCTION IF EXISTS public.market_purchase_download_hold_days();

-- 4. VERIFY ------------------------------------------------------------------------------------------------------
DO $down_verify_market_download_period$
DECLARE
  -- {서명, 28번 전 값}
  v_base text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '3fd97051955741db213297804131c1e3'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', '9d2cb23a7aa16e45970525248bcc4435'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'fcead81dd4a7ca09a1da004b69bbd545'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'af93b0e327efbf8ccaaef88994a84785'],
    ARRAY['public.member_refund_deadlines(uuid)', 'ffa91d2e37f149d09e943000d238622b'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '2aec7f5608ff1245649fce57f2087a17']
  ];
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_base, 1) LOOP
    IF to_regprocedure(v_base[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_base[i][1]))) <> v_base[i][2] THEN
      RAISE EXCEPTION 'DOWN VERIFY: % is not the pre-bundle-28 definition', v_base[i][1];
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
              AND p.proname IN ('market_purchase_download_hold_days', 'market_purchase_download_after_days', 'market_purchase_orders_fill_periods',
                                'market_download_events_mark_first_download', 'guard_market_purchase_orders_periods',
                                'market_refund_requests_extend_download', 'admin_extend_market_download')) THEN
    RAISE EXCEPTION 'DOWN VERIFY: bundle 28 functions remain';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger t WHERE NOT t.tgisinternal
              AND t.tgname IN ('trg_market_purchase_orders_fill_periods', 'guard_market_purchase_orders_periods',
                               'trg_market_download_events_first_download', 'trg_market_refund_requests_extend_download')) THEN
    RAISE EXCEPTION 'DOWN VERIFY: bundle 28 triggers remain';
  END IF;
  -- 열은 남는다
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public'
         AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                          'download_first_at', 'download_expires_at'))
           OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) <> 7 THEN
    RAISE EXCEPTION 'DOWN VERIFY: columns must stay';
  END IF;
  -- 옛 함수로도 자료·충전 동의 지문이 같다(결제가 닫히지 않는다)
  IF (SELECT public.build_checkout_consent_v2('market', s.value, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'market_purchase_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_down_before b WHERE b.k = 'market_notice_sha256') THEN
    RAISE EXCEPTION 'DOWN VERIFY: market consent fingerprint changed';
  END IF;
  IF (SELECT public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'point_charge_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_down_before b WHERE b.k = 'point_notice_sha256') THEN
    RAISE EXCEPTION 'DOWN VERIFY: point charge consent fingerprint changed';
  END IF;
END;
$down_verify_market_download_period$;

NOTIFY pgrst, 'reload schema';
$rh_src_down$);
SELECT pg_temp.ctx_set('src_prepare', $rh_src_prepare$DO $bundle28_prepare$
DECLARE
  c_mode constant text := NULL;
  -- 실행 직전에 읽은 정책 값 md5(md5(value::text)). 다르면 멈춘다.
  c_market_policy_md5 constant text := NULL;
  c_tag constant text := 'B28_PREPARE';
  -- 넣는 문구(초안 — 계획 8-3). 스크립트의 데이터다.
  c_cart_already_owned_notice constant text := '이미 구매한 자료입니다.';
  c_functions constant text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.build_market_cart_texts(jsonb)', '604251e0a0b5f85b58aaeccb0c593d05'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_market jsonb;
  v_market_new jsonb;
  v_point jsonb;
  v_sha_before text;
  v_point_sha_before text;
  v_cart_before text;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition (apply the bundle 28 migration first)', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy' FOR UPDATE;
  SELECT value INTO v_point FROM public.system_settings WHERE key = 'point_charge_policy';
  IF v_market IS NULL OR jsonb_typeof(v_market) <> 'object' OR jsonb_typeof(v_market -> 'version') IS DISTINCT FROM 'number' THEN
    RAISE EXCEPTION '%: market_purchase_policy missing', c_tag;
  END IF;
  IF md5(v_market::text) IS DISTINCT FROM c_market_policy_md5 THEN
    RAISE EXCEPTION '%: policy md5 differs (%) — read again and stop admin saves', c_tag, md5(v_market::text);
  END IF;
  IF v_market ? 'cartAlreadyOwnedNotice' THEN
    RAISE EXCEPTION '%: cartAlreadyOwnedNotice already present', c_tag;
  END IF;
  IF c_cart_already_owned_notice !~ '[^ \t\n\r]' OR c_cart_already_owned_notice ~ '[{}]' OR c_cart_already_owned_notice ~ '[0-9]' THEN
    RAISE EXCEPTION '%: cartAlreadyOwnedNotice must be a non-blank text without placeholders or numbers', c_tag;
  END IF;

  v_sha_before := public.build_checkout_consent_v2('market', v_market, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256';
  v_point_sha_before := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  v_cart_before := public.build_market_cart_texts(v_market) ->> 'cartTextsSha256';

  v_market_new := v_market || jsonb_build_object('cartAlreadyOwnedNotice', c_cart_already_owned_notice,
                                                 'version', (v_market ->> 'version')::integer + 1);
  UPDATE public.system_settings SET value = v_market_new, updated_at = now() WHERE key = 'market_purchase_policy';
  PERFORM public.record_admin_audit(v_actor, 'market_purchase_policy_update', 'system_settings', 'market_purchase_policy', NULL, NULL,
    '28번 준비: 장바구니 이미 보유 안내 문구 추가 — SQL 스크립트 supabase/scripts/20261228_bundle28_prepare.sql',
    jsonb_build_object('bundle', 'bundle28_prepare', 'before', v_market, 'after', v_market_new, 'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY: 더한 키와 version 말고는 그대로, 세 지문이 실행 전과 같다
  IF (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy') IS DISTINCT FROM v_market_new
     OR (v_market_new - ARRAY['cartAlreadyOwnedNotice', 'version']) IS DISTINCT FROM (v_market - 'version') THEN
    RAISE EXCEPTION 'VERIFY: only cartAlreadyOwnedNotice and version may change';
  END IF;
  IF (public.build_checkout_consent_v2('market', v_market_new, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256')
       IS DISTINCT FROM v_sha_before
     OR (public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256')
       IS DISTINCT FROM v_point_sha_before
     OR (public.build_market_cart_texts(v_market_new) ->> 'cartTextsSha256') IS DISTINCT FROM v_cart_before THEN
    RAISE EXCEPTION 'VERIFY: consent / cart text fingerprints changed';
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'market_purchase_policy_update' AND details ->> 'bundle' = 'bundle28_prepare'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_PREPARE OK: cartAlreadyOwnedNotice added, market consent fingerprint % (unchanged)', v_sha_before;
END;
$bundle28_prepare$;$rh_src_prepare$);
SELECT pg_temp.ctx_set('src_on', $rh_src_on$DO $bundle28_periods_on$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  c_market_policy_md5 constant text := NULL;    -- 실행 직전에 읽은 md5(value::text)
  c_terms_mode constant text := NULL;           -- '약관과 함께' 하나뿐이다(약관 검사를 건너뛰는 값은 없다)
  c_legal_basis constant text := NULL;          -- 환불 기간을 바꿔도 된다는 변호사 확인의 날짜와 요지
  c_deployed_commit constant text := NULL;      -- 운영에 나가 있는 배포의 커밋(Vercel 에서 확인, 28번 코드여야 한다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B28_PERIODS_ON';
  -- 세 숫자(데이터 — 대표 결정 2026-11-30, 4판: 보관 일수도 7 — 구매 뒤 7일 안에 처음 받아야 하고 환불 기간과 같은 날 끝난다).
  --   환불 기간은 '바꾸기 전 값'이 지금 설정과 같을 때만 바꾼다. c_refund_days_before 의 30 은 지금 환불 기간이다(보관 일수가 아니다).
  c_download_hold_days constant integer := 7;
  c_download_after_days constant integer := 7;
  c_refund_days_before constant integer := 30;
  c_refund_days_after constant integer := 7;
  -- 약관 상태를 가리는 글 조각(게시한 조항 글과 같아야 한다 — 조항 글이 바뀌면 여기도 고친다. 환불정책 조각의 숫자는 위 상수로 만든다)
  c_terms_clause constant text := '구매 자료를 받을 수 있는 기간은 다음과 같으며';
  c_refund_clause_format constant text := '받지 않은 자료는 구매일 다음 날부터 %s일째 되는 날 24시까지 환불을 신청할 수 있습니다.';
  -- 옛 환불 기간 표현(남아 있으면 멈춘다 — 대표가 관리자 화면에서 '구매할 때 안내된 환불 기간'처럼 숫자 없이 고친 뒤에 돌린다)
  c_old_pricing_phrase constant text := '30일째 되는 날까지';
  c_old_suspension_phrase constant text := '구매 뒤 30일 안';
  -- 통째로 바꾸는 글 3개와 새 문구 키 7개(계획 8-3 초안)
  c_texts constant jsonb := $texts${
    "downloadPeriodNotice": "구매한 자료는 구매일 다음 날부터 {자료보관기간}일째 되는 날 24시(한국 시간)까지 자료 보관함에서 처음 받을 수 있습니다. 주문한 자료 가운데 하나라도 받으면, 처음 받은 날의 다음 날부터 {자료다운로드기간}일째 되는 날 24시까지 그 주문의 자료를 다시 받을 수 있고 그 뒤에는 받을 수 없습니다. 전체 패키지는 자료 하나만 받아도 패키지에 든 모든 자료의 기간이 함께 시작됩니다. 한 번도 받지 않은 채 구매일 다음 날부터 {자료보관기간}일째 되는 날이 지나면 받을 수 없습니다. 받지 않은 자료의 환불은 환불 기간 안에만 신청할 수 있어, 두 기간이 모두 지나면 받을 수도 환불받을 수도 없습니다. 기간 안에 내려받아 보관해 주세요. 이미 내려받은 파일은 기간이 지난 뒤에도 이용 범위 안에서 계속 쓸 수 있습니다. 권리침해가 확인되거나 약관 위반으로 이용이 제한된 경우에는 기간 안에도 받을 수 없습니다.",
    "purchaseCompleteNotice": "구매 후 바로 다운로드할 수 있습니다. 구매일 다음 날부터 {자료보관기간}일째 되는 날까지 자료 보관함에서 처음 받을 수 있고, 하나라도 받으면 같은 주문의 받지 않은 자료를 포함해 처음 받은 날의 다음 날부터 {자료다운로드기간}일째 되는 날까지만 받을 수 있습니다.",
    "checkboxLabel": "구매한 자료는 구매일 다음 날부터 {자료보관기간}일째 되는 날까지 처음 받을 수 있고 하나라도 받으면 처음 받은 날의 다음 날부터 {자료다운로드기간}일째 되는 날까지만 다시 받을 수 있으며, 다운로드한 자료(받은 것으로 보는 자료 포함)는 단순 변심으로 환불할 수 없고, 받지 않은 자료는 구매일 다음 날부터 {자료환불기간}일째 되는 날까지 환불 신청할 수 있음을 확인했습니다.",
    "purchaseCompleteDialogNotice": "아직 받지 않은 자료는 아래 날짜까지 받을 수 있어요. 하나라도 받으면 그날부터 다시 받을 수 있는 기간이 시작되니, 받은 뒤에는 기간 안에 내려받아 보관해 주세요. 여러 자료를 함께 결제했다면 기간은 자료마다(전체 패키지는 패키지마다) 따로 세어요.",
    "libraryDownloadPeriodNotice": "자료마다 받을 수 있는 날짜가 표시됩니다(기간 제한이 없는 자료는 날짜가 없어요). 처음 받으면 그 주문의 다시 받는 기간이 시작되고, 표시된 날짜가 지나면 받을 수 없어요.",
    "downloadExpiredNotice": "다운로드 기간이 끝난 자료입니다. 도움이 필요하면 1:1 문의로 알려 주세요.",
    "firstDownloadConfirmNotice": "지금 받으면 이 주문의 다운로드 기간이 시작됩니다. 전체 패키지는 자료 하나만 받아도 패키지에 든 모든 자료의 기간이 함께 시작됩니다. 함께 결제한 다른 자료의 기간은 자료마다 따로이니, 자료 보관함에 표시된 날짜까지 받아 주세요. 받은 자료는 단순 변심으로 환불할 수 없습니다.",
    "libraryHoldDeadlineNotice": "{날짜}까지 받지 않으면 받을 수 없어요",
    "libraryRedownloadDeadlineNotice": "{날짜}까지 다시 받을 수 있어요",
    "firstDownloadDeadlineNotice": "지금 받으면 {날짜}까지 다시 받을 수 있어요"
  }$texts$;
  -- 지금 글에 덧붙이거나 한 군데만 바꾸는 글 3개: 지금 글이 초안을 쓸 때와 달라져 자리를 찾지 못하면 멈춘다(관리자가 고친 글을 덮지 않는다)
  c_confirm_prefix constant text := '구매한 자료는 구매일 다음 날부터 {자료보관기간}일째 되는 날까지 자료 보관함에서 처음 받을 수 있고, 주문한 자료 가운데 하나라도 받으면 처음 받은 날의 다음 날부터 {자료다운로드기간}일째 되는 날까지 다시 받을 수 있습니다. 그 뒤에는 받을 수 없습니다. 받지 않은 자료의 환불은 환불 기간 안에만 신청할 수 있어, 두 기간이 모두 지나면 받을 수도 환불받을 수도 없습니다.';
  c_detail_anchor constant text := '자료 보관함이나 고객센터로 환불 신청할 수 있습니다.';
  c_detail_insert constant text := '환불 기간이 지나면 받지 않은 자료도 단순 변심으로는 환불할 수 없고, 다운로드 기간까지 지나면 받을 수도 없습니다.';
  c_partial_old constant text := '환불 뒤에는 이미 받은 자료만 받을 수 있고,';
  c_partial_new constant text := '환불 뒤에는 이미 받은 자료만 받을 수 있고(다운로드 기간이 있는 자료는 그 기간 안에서),';
  -- 요약 줄(늘 보이는 첫 줄)과 세부 항목
  c_summary_download_period constant text := '자료는 구매일 다음 날부터 {자료보관기간}일째 되는 날까지 처음 받아야 해요. 하나라도 받으면 같은 주문의 받지 않은 자료까지 처음 받은 날 다음 날부터 {자료다운로드기간}일째 되는 날까지만 받을 수 있어요.';
  c_consent_item constant jsonb := '{"key": "downloadPeriod", "view": "text", "label": "자료 다운로드 기간", "textKeys": ["downloadPeriodNotice"]}';
  c_description constant text := '자료 구매 고지·환불 기간·다운로드 기간(src/lib/market-purchase-policy.ts). 문구와 보관 일수·받은 뒤 일수는 관리자 사이트 기본 정보 > 구매 고지에서만(일수는 권한 purchase.periods.manage). refundDays 변경과 다운로드 기간 켜기·끄기는 28번 스크립트로만.';
  -- 새 자리표시 둘을 쓸 수 있는 글(계획 8-1). 그 밖의 글에 있으면 멈춘다.
  c_placeholder_keys constant text[] := ARRAY['downloadPeriodNotice', 'purchaseCompleteNotice', 'checkboxLabel', 'confirmNotice', 'detailRefundNotice'];
  c_date_keys constant text[] := ARRAY['libraryHoldDeadlineNotice', 'libraryRedownloadDeadlineNotice', 'firstDownloadDeadlineNotice'];
  c_functions constant text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_market jsonb;
  v_market_new jsonb;
  v_footer jsonb;
  v_upcoming jsonb;
  v_refund_clause_new text;
  v_refund_clause_old text;
  v_confirm text;
  v_detail text;
  v_partial text;
  v_built jsonb;
  v_key text;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_terms_mode IS DISTINCT FROM '약관과 함께' THEN
    RAISE EXCEPTION '%: c_terms_mode must be ''약관과 함께'' (terms revision first)', c_tag;
  END IF;
  IF c_legal_basis IS NULL OR btrim(c_legal_basis) = '' THEN
    RAISE EXCEPTION '%: c_legal_basis is empty — write the lawyer confirmation (date and summary) before changing the refund period', c_tag;
  END IF;
  IF c_deployed_commit IS NULL OR c_deployed_commit !~ '^[0-9a-f]{7,40}$' THEN
    RAISE EXCEPTION '%: c_deployed_commit is empty — check the production deployment commit (bundle 28 code) on Vercel and write it here', c_tag;
  END IF;
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy' FOR UPDATE;
  IF v_market IS NULL OR jsonb_typeof(v_market) <> 'object' OR jsonb_typeof(v_market -> 'version') IS DISTINCT FROM 'number' THEN
    RAISE EXCEPTION '%: market_purchase_policy missing', c_tag;
  END IF;
  IF md5(v_market::text) IS DISTINCT FROM c_market_policy_md5 THEN
    RAISE EXCEPTION '%: policy md5 differs (%) — read again and stop admin saves', c_tag, md5(v_market::text);
  END IF;
  -- 옛 방식 구매가 없어야 한다(옛 다운로드 길 ?assetKind= 는 기간을 보지 않는다 — 계획 5절 #6)
  IF EXISTS (SELECT 1 FROM public.market_purchases) THEN
    RAISE EXCEPTION '%: legacy market_purchases rows exist', c_tag;
  END IF;
  IF (v_market ? 'downloadHoldDays') OR (v_market ? 'downloadAfterDays') THEN
    RAISE EXCEPTION '%: download period is already on', c_tag;
  END IF;
  IF public.market_purchase_refund_days() IS DISTINCT FROM c_refund_days_before THEN
    RAISE EXCEPTION '%: refundDays is % (expected %)', c_tag, public.market_purchase_refund_days(), c_refund_days_before;
  END IF;
  IF c_download_hold_days NOT BETWEEN 1 AND 3650 OR c_download_after_days NOT BETWEEN 1 AND 3650 OR c_refund_days_after NOT BETWEEN 1 AND 3650 THEN
    RAISE EXCEPTION '%: days must be integers 1..3650', c_tag;
  END IF;
  -- 보관 일수는 환불 기간보다 짧을 수 없다(받을 수는 없고 환불만 되는 날이 생긴다 — 계획 2-1). 같은 값은 된다(받기와 환불이 같은 날 끝난다).
  IF c_download_hold_days < c_refund_days_after THEN
    RAISE EXCEPTION '%: hold days % < refund days %', c_tag, c_download_hold_days, c_refund_days_after;
  END IF;

  -- 약관 상태: ① 이용약관 본문에 다운로드 기간 조항 ② 환불정책 3-2절 ①이 새 글(옛 기간 글이 없음) ③ 28번 조항이 아직 고지 중(upcoming)이 아님
  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content';
  v_refund_clause_new := format(c_refund_clause_format, c_refund_days_after);
  v_refund_clause_old := format(c_refund_clause_format, c_refund_days_before);
  IF strpos(COALESCE(v_footer -> 'policyDocuments' -> 'serviceTerms' ->> 'content', ''), c_terms_clause) = 0 THEN
    RAISE EXCEPTION '%: service terms do not contain the download period clause yet (terms revision not applied)', c_tag;
  END IF;
  IF strpos(COALESCE(v_footer -> 'policyDocuments' -> 'refundPolicy' ->> 'content', ''), v_refund_clause_new) = 0
     OR strpos(COALESCE(v_footer -> 'policyDocuments' -> 'refundPolicy' ->> 'content', ''), v_refund_clause_old) > 0 THEN
    RAISE EXCEPTION '%: refund policy 3-2 (1) is not the new text yet (terms revision not applied)', c_tag;
  END IF;
  -- 게시 행은 표가 아니라 system_settings 의 키 한 행이다. 행이 없거나, 있어도 28번 조항을 실은 채 upcoming 이 아니면 통과.
  SELECT value INTO v_upcoming FROM public.system_settings WHERE key = 'policy_upcoming_documents';
  IF v_upcoming IS NOT NULL AND (v_upcoming ->> 'status') = 'upcoming' AND strpos(v_upcoming::text, c_terms_clause) > 0 THEN
    RAISE EXCEPTION '%: the bundle 28 clauses are still in the notice period (upcoming) — apply the terms revision first', c_tag;
  END IF;
  -- 환불 기간을 글자로 적어 둔 다른 글(설정 값을 따라 바뀌지 않는다 — 계획 7-2). 답변 템플릿은 사람이 확인한다.
  IF strpos(COALESCE((SELECT value -> 'refund_items' FROM public.system_settings WHERE key = 'pricing_page_content')::text, ''), c_old_pricing_phrase) > 0 THEN
    RAISE EXCEPTION '%: pricing_page_content.refund_items still has the old refund period phrase', c_tag;
  END IF;
  IF strpos(COALESCE((SELECT value -> 'texts' ->> 'loginBlocked' FROM public.system_settings WHERE key = 'member_suspension_policy'), ''), c_old_suspension_phrase) > 0
     OR strpos(COALESCE((SELECT value -> 'texts' ->> 'noticeDeadlines' FROM public.system_settings WHERE key = 'member_suspension_policy'), ''), c_old_suspension_phrase) > 0 THEN
    RAISE EXCEPTION '%: member_suspension_policy texts still have the old refund period phrase', c_tag;
  END IF;

  -- 새 값 만들기 ---------------------------------------------------------------------------------------------------
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(c_texts) k WHERE jsonb_typeof(c_texts -> k) <> 'string')
     OR EXISTS (SELECT 1 FROM unnest(ARRAY['purchaseCompleteDialogNotice', 'libraryDownloadPeriodNotice', 'downloadExpiredNotice',
                                           'firstDownloadConfirmNotice'] || c_date_keys) k WHERE v_market ? k) THEN
    RAISE EXCEPTION '%: new text keys already present (or c_texts malformed)', c_tag;
  END IF;
  -- confirmNotice: 지금 글 앞에 붙인다(이미 붙어 있으면 멈춤)
  v_confirm := v_market ->> 'confirmNotice';
  IF v_confirm IS NULL OR strpos(v_confirm, '{자료보관기간}') > 0 THEN
    RAISE EXCEPTION '%: confirmNotice missing or already has the new placeholders', c_tag;
  END IF;
  v_confirm := c_confirm_prefix || ' ' || v_confirm;
  -- detailRefundNotice: 첫 문장 바로 뒤에 한 문장(자리를 꼭 한 번 찾아야 한다)
  v_detail := v_market ->> 'detailRefundNotice';
  IF v_detail IS NULL OR (length(v_detail) - length(replace(v_detail, c_detail_anchor, ''))) / length(c_detail_anchor) <> 1
     OR strpos(v_detail, c_detail_insert) > 0 THEN
    RAISE EXCEPTION '%: detailRefundNotice changed since the draft — adjust c_detail_anchor', c_tag;
  END IF;
  v_detail := replace(v_detail, c_detail_anchor, c_detail_anchor || ' ' || c_detail_insert);
  -- partialRefundConfirmNotice: 한 군데만(자리표시 없음 — 기한 없는 기존 구매자도 보는 글)
  v_partial := v_market ->> 'partialRefundConfirmNotice';
  IF v_partial IS NULL OR (length(v_partial) - length(replace(v_partial, c_partial_old, ''))) / length(c_partial_old) <> 1 THEN
    RAISE EXCEPTION '%: partialRefundConfirmNotice changed since the draft — adjust c_partial_old', c_tag;
  END IF;
  v_partial := replace(v_partial, c_partial_old, c_partial_new);
  IF jsonb_typeof(v_market -> 'consentSummary') IS DISTINCT FROM 'object' OR (v_market -> 'consentSummary') ? 'downloadPeriod'
     OR jsonb_typeof(v_market -> 'consentItems') IS DISTINCT FROM 'array'
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_market -> 'consentItems') e
                 WHERE e ->> 'key' = c_consent_item ->> 'key' OR (e -> 'textKeys') ? 'downloadPeriodNotice') THEN
    RAISE EXCEPTION '%: consentSummary / consentItems already have the download period entries (or are malformed)', c_tag;
  END IF;

  v_market_new := v_market || c_texts || jsonb_build_object(
    'downloadHoldDays', c_download_hold_days,
    'downloadAfterDays', c_download_after_days,
    'refundDays', c_refund_days_after,
    'confirmNotice', v_confirm,
    'detailRefundNotice', v_detail,
    'partialRefundConfirmNotice', v_partial,
    'consentSummary', (v_market -> 'consentSummary') || jsonb_build_object('downloadPeriod', c_summary_download_period),
    'consentItems', jsonb_build_array(c_consent_item) || (v_market -> 'consentItems'),
    'version', (v_market ->> 'version')::integer + 1);
  UPDATE public.system_settings SET value = v_market_new, description = c_description, updated_at = now() WHERE key = 'market_purchase_policy';
  PERFORM public.record_admin_audit(v_actor, 'market_download_period_update', 'system_settings', 'market_purchase_policy', NULL, NULL,
    '28번 시행: 자료 다운로드 기간 켜기·환불 기간 변경 — SQL 스크립트 supabase/scripts/20261228_bundle28_periods_on.sql',
    jsonb_build_object('bundle', 'bundle28_periods_on', 'before', v_market, 'after', v_market_new,
                       'download_hold_days', c_download_hold_days, 'download_after_days', c_download_after_days,
                       'refund_days_before', c_refund_days_before, 'refund_days_after', c_refund_days_after,
                       'legal_basis', c_legal_basis, 'deployed_commit', c_deployed_commit, 'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  IF (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy') IS DISTINCT FROM v_market_new THEN
    RAISE EXCEPTION 'VERIFY: saved value differs';
  END IF;
  IF public.market_purchase_download_hold_days() IS DISTINCT FROM c_download_hold_days
     OR public.market_purchase_download_after_days() IS DISTINCT FROM c_download_after_days
     OR public.market_purchase_refund_days() IS DISTINCT FROM c_refund_days_after
     OR public.market_purchase_download_hold_days() < public.market_purchase_refund_days() THEN
    RAISE EXCEPTION 'VERIFY: three numbers (hold days must not be shorter than refund days)';
  END IF;
  -- 바꾼 키 말고는 그대로
  IF (v_market_new - (ARRAY['downloadHoldDays', 'downloadAfterDays', 'refundDays', 'confirmNotice', 'detailRefundNotice', 'partialRefundConfirmNotice',
                            'consentSummary', 'consentItems', 'version'] || ARRAY(SELECT jsonb_object_keys(c_texts))))
     IS DISTINCT FROM (v_market - (ARRAY['refundDays', 'confirmNotice', 'detailRefundNotice', 'partialRefundConfirmNotice', 'consentSummary',
                                         'consentItems', 'version'] || ARRAY(SELECT jsonb_object_keys(c_texts)))) THEN
    RAISE EXCEPTION 'VERIFY: unrelated keys changed';
  END IF;
  -- 자리표시 규칙: 새 자리표시는 허용한 글과 요약 줄에만, 다운로드 기간 글·요약 줄·체크 문구에는 둘 다, {날짜} 는 날짜 문장 세 개에 꼭 한 번씩
  FOR v_key IN SELECT k FROM jsonb_object_keys(v_market_new) k WHERE jsonb_typeof(v_market_new -> k) = 'string' LOOP
    IF NOT (v_key = ANY (c_placeholder_keys))
       AND (strpos(v_market_new ->> v_key, '{자료보관기간}') > 0 OR strpos(v_market_new ->> v_key, '{자료다운로드기간}') > 0) THEN
      RAISE EXCEPTION 'VERIFY: new placeholder in a text that must not have it (%)', v_key;
    END IF;
    IF (v_key = ANY (c_date_keys)) <> (strpos(v_market_new ->> v_key, '{날짜}') > 0)
       OR (v_key = ANY (c_date_keys)
           AND (length(v_market_new ->> v_key) - length(replace(v_market_new ->> v_key, '{날짜}', ''))) / length('{날짜}') <> 1) THEN
      RAISE EXCEPTION 'VERIFY: {날짜} placeholder rule (%)', v_key;
    END IF;
    -- 기간을 숫자로 직접 적은 글이 없어야 한다(숫자를 바꿔도 따라 바뀌지 않는다)
    IF (v_key = ANY (c_placeholder_keys) OR v_key = ANY (ARRAY(SELECT jsonb_object_keys(c_texts))))
       AND (v_market_new ->> v_key) ~ '[0-9]\s*일' THEN
      RAISE EXCEPTION 'VERIFY: a period written as a literal number (%)', v_key;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM jsonb_each_text(v_market_new -> 'consentSummary') e WHERE e.value ~ '[0-9]\s*일') THEN
    RAISE EXCEPTION 'VERIFY: a period written as a literal number (consentSummary)';
  END IF;
  IF strpos(v_market_new ->> 'downloadPeriodNotice', '{자료보관기간}') = 0 OR strpos(v_market_new ->> 'downloadPeriodNotice', '{자료다운로드기간}') = 0
     OR strpos(v_market_new -> 'consentSummary' ->> 'downloadPeriod', '{자료보관기간}') = 0
     OR strpos(v_market_new -> 'consentSummary' ->> 'downloadPeriod', '{자료다운로드기간}') = 0
     OR strpos(v_market_new ->> 'checkboxLabel', '{자료보관기간}') = 0 OR strpos(v_market_new ->> 'checkboxLabel', '{자료다운로드기간}') = 0 THEN
    RAISE EXCEPTION 'VERIFY: downloadPeriodNotice / summary line / checkboxLabel must have both placeholders';
  END IF;
  -- 2판 묶음이 만들어져야 한다(NULL 이면 결제가 닫힌다)
  v_built := public.build_checkout_consent_v2('market', v_market_new, c_refund_days_after);
  IF v_built IS NULL OR (v_built -> 'details' -> 'downloadHoldDays') IS DISTINCT FROM to_jsonb(c_download_hold_days)
     OR (v_built -> 'details' -> 'downloadAfterDays') IS DISTINCT FROM to_jsonb(c_download_after_days)
     OR strpos(v_built ->> 'text', '{') > 0 THEN
    RAISE EXCEPTION 'VERIFY: consent v2 builder returned NULL (or the bundle misses the two day numbers)';
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'market_download_period_update' AND details ->> 'bundle' = 'bundle28_periods_on'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_PERIODS_ON OK: hold % / after % / refund %, new market consent fingerprint %',
    c_download_hold_days, c_download_after_days, c_refund_days_after, v_built -> 'details' ->> 'noticeSha256';
END;
$bundle28_periods_on$;$rh_src_on$);
SELECT pg_temp.ctx_set('src_off', $rh_src_off$DO $bundle28_periods_off$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                    -- 'apply'
  c_market_policy_md5 constant text := NULL;       -- 실행 직전에 읽은 md5(value::text)
  c_refund_days_after constant integer := NULL;    -- 끈 뒤의 환불 기간(그대로 두려면 지금 값, 코드까지 되돌리려면 시행 전 값). 대표가 정한다
  c_legal_basis constant text := NULL;             -- 환불 기간을 바꿀 때만: 바꿔도 된다는 확인의 날짜와 요지
  c_texts_confirmed constant boolean := NULL;      -- 아래 c_texts 가 바꿔 넣을 글이 맞는지 대표가 확인했으면 true
  c_old_code_compatible constant boolean := false; -- 코드·DB 까지 되돌릴 때 true(요약 합계 220자 이하까지 본다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B28_PERIODS_OFF';
  -- '기간 없음' 문구(데이터 — 시행 전 운영 글 그대로)
  c_texts constant jsonb := $texts${
    "downloadPeriodNotice": "구매한 자료는 기간·횟수 제한 없이 자료 보관함에서 다시 받을 수 있습니다. 다만 권리침해가 확인되거나 약관 위반으로 이용이 제한된 경우에는 받을 수 없고, 서비스를 종료할 때는 안내한 기간까지 받을 수 있습니다.",
    "purchaseCompleteNotice": "구매 후 바로 다운로드할 수 있으며, 구매한 파일은 자료 보관함에서도 확인할 수 있습니다.",
    "checkboxLabel": "다운로드한 자료(받은 것으로 보는 자료 포함)는 단순 변심으로 환불할 수 없고, 받지 않은 자료는 구매일 다음 날부터 {자료환불기간}일째 되는 날까지 환불 신청할 수 있음을 확인했습니다.",
    "confirmNotice": "받지 않은 자료의 환불은 자료 보관함이나 고객센터(1:1 문의·이메일·전화)로 신청할 수 있습니다. 자료 안의 파일을 하나라도 받으면 그 자료를 받은 것으로 보고, 문제(HWP)에 PDF 파일이 들어 있으면 HWP를 받을 때 문제(PDF)도 받은 것으로 봅니다. 전체 패키지는 받지 않은 자료만큼 정가 비율로 환불합니다. 하자가 있거나 소개 내용과 다른 자료는 다운로드 뒤에도 환불해 드립니다. 환불은 결제에 쓴 크레딧으로 돌아오며, 환불되면 그 자료는 더 받을 수 없습니다. HWP로 업그레이드한 PDF 주문은 업그레이드 주문을 먼저(또는 함께) 환불하면 환불할 수 있습니다.",
    "detailRefundNotice": "다운로드한 자료(받은 것으로 보는 자료 포함)는 단순 변심으로 환불할 수 없고, 받지 않은 자료는 구매일 다음 날부터 {자료환불기간}일째 되는 날까지 자료 보관함이나 고객센터로 환불 신청할 수 있습니다. 자료 안의 파일을 하나라도 받으면 그 자료를 받은 것으로 보고, 문제(HWP)에 PDF 파일이 들어 있으면 HWP를 받을 때 문제(PDF)도 받은 것으로 봅니다. 전체 패키지는 받지 않은 자료만큼, 구매 당시 구성 자료(문제 PDF 포함) 정가 합에 대한 비율로 환불하고 1크레딧 미만은 버립니다. 남는 자료가 없게 되면 남은 금액을 모두 돌려드립니다. 하자가 있거나 소개 내용과 다른 자료는 다운로드 뒤에도 환불해 드립니다. 환불은 결제에 쓴 크레딧으로 돌아오며, 환불되면 그 자료는 더 받을 수 없습니다."
  }$texts$;
  c_functions constant text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_market jsonb;
  v_market_new jsonb;
  v_refund_now integer;
  v_built jsonb;
  v_total integer;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_refund_days_after IS NULL OR c_refund_days_after NOT BETWEEN 1 AND 3650 THEN
    RAISE EXCEPTION '%: set c_refund_days_after (keep the current value, or the value before the launch when the code is rolled back too)', c_tag;
  END IF;
  IF c_texts_confirmed IS NOT TRUE THEN
    RAISE EXCEPTION '%: confirm c_texts against the launch audit record, then set c_texts_confirmed to true', c_tag;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(c_texts) k WHERE jsonb_typeof(c_texts -> k) <> 'string' OR (c_texts ->> k) !~ '[^ \t\n\r]')
     OR strpos(c_texts::text, '{자료보관기간}') > 0 OR strpos(c_texts::text, '{자료다운로드기간}') > 0 THEN
    RAISE EXCEPTION '%: c_texts must be non-blank texts without the new placeholders', c_tag;
  END IF;
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy' FOR UPDATE;
  IF v_market IS NULL OR jsonb_typeof(v_market) <> 'object' OR jsonb_typeof(v_market -> 'version') IS DISTINCT FROM 'number' THEN
    RAISE EXCEPTION '%: market_purchase_policy missing', c_tag;
  END IF;
  IF md5(v_market::text) IS DISTINCT FROM c_market_policy_md5 THEN
    RAISE EXCEPTION '%: policy md5 differs (%) — read again and stop admin saves', c_tag, md5(v_market::text);
  END IF;
  IF NOT ((v_market ? 'downloadHoldDays') OR (v_market ? 'downloadAfterDays')) THEN
    RAISE EXCEPTION '%: download period is not on', c_tag;
  END IF;
  v_refund_now := public.market_purchase_refund_days();
  IF v_refund_now IS NULL THEN
    RAISE EXCEPTION '%: refundDays is not readable', c_tag;
  END IF;
  -- 환불 기간을 바꿀 때는 근거를 적어야 한다(계획 2-4)
  IF c_refund_days_after <> v_refund_now AND (c_legal_basis IS NULL OR btrim(c_legal_basis) = '') THEN
    RAISE EXCEPTION '%: refundDays changes (% → %) — write c_legal_basis', c_tag, v_refund_now, c_refund_days_after;
  END IF;

  v_market_new := (v_market - ARRAY['downloadHoldDays', 'downloadAfterDays']) || c_texts || jsonb_build_object(
    'refundDays', c_refund_days_after,
    'consentSummary', CASE WHEN jsonb_typeof(v_market -> 'consentSummary') = 'object'
                           THEN (v_market -> 'consentSummary') - 'downloadPeriod' ELSE v_market -> 'consentSummary' END,
    'consentItems', CASE WHEN jsonb_typeof(v_market -> 'consentItems') = 'array'
                         THEN COALESCE((SELECT jsonb_agg(e.value ORDER BY e.n)
                                          FROM jsonb_array_elements(v_market -> 'consentItems') WITH ORDINALITY AS e(value, n)
                                         WHERE e.value ->> 'key' IS DISTINCT FROM 'downloadPeriod'), '[]'::jsonb)
                         ELSE v_market -> 'consentItems' END,
    'version', (v_market ->> 'version')::integer + 1);
  UPDATE public.system_settings SET value = v_market_new, updated_at = now() WHERE key = 'market_purchase_policy';
  PERFORM public.record_admin_audit(v_actor, 'market_download_period_update', 'system_settings', 'market_purchase_policy', NULL, NULL,
    '28번 끄기: 자료 다운로드 기간 끄기 — SQL 스크립트 supabase/scripts/20261228_bundle28_periods_off.sql',
    jsonb_build_object('bundle', 'bundle28_periods_off', 'before', v_market, 'after', v_market_new,
                       'refund_days_before', v_refund_now, 'refund_days_after', c_refund_days_after, 'legal_basis', c_legal_basis,
                       'old_code_compatible', c_old_code_compatible, 'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  IF (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy') IS DISTINCT FROM v_market_new THEN
    RAISE EXCEPTION 'VERIFY: saved value differs';
  END IF;
  IF (v_market_new ? 'downloadHoldDays') OR (v_market_new ? 'downloadAfterDays') OR (v_market_new -> 'consentSummary') ? 'downloadPeriod'
     OR public.market_purchase_download_hold_days() IS NOT NULL OR public.market_purchase_download_after_days() IS NOT NULL
     OR public.market_purchase_refund_days() IS DISTINCT FROM c_refund_days_after THEN
    RAISE EXCEPTION 'VERIFY: download period keys must be gone and refundDays set';
  END IF;
  -- 설정의 모든 글에 새 자리표시 0건(남아 있으면 그 글을 c_texts 에 더해 다시 돌린다)
  IF strpos(v_market_new::text, '{자료보관기간}') > 0 OR strpos(v_market_new::text, '{자료다운로드기간}') > 0 THEN
    RAISE EXCEPTION 'VERIFY: new placeholders remain in market_purchase_policy — add those texts to c_texts';
  END IF;
  IF (v_market_new - (ARRAY['refundDays', 'consentSummary', 'consentItems', 'version'] || ARRAY(SELECT jsonb_object_keys(c_texts))))
     IS DISTINCT FROM (v_market - (ARRAY['downloadHoldDays', 'downloadAfterDays', 'refundDays', 'consentSummary', 'consentItems', 'version']
                                   || ARRAY(SELECT jsonb_object_keys(c_texts)))) THEN
    RAISE EXCEPTION 'VERIFY: unrelated keys changed';
  END IF;
  v_built := public.build_checkout_consent_v2('market', v_market_new, c_refund_days_after);
  IF v_built IS NULL OR (v_built -> 'details') ? 'downloadHoldDays' THEN
    RAISE EXCEPTION 'VERIFY: consent v2 builder returned NULL (purchases would be closed)';
  END IF;
  IF c_old_code_compatible THEN
    SELECT COALESCE(sum(char_length(e.value)), 0) INTO v_total FROM jsonb_each_text(v_market_new -> 'consentSummary') e;
    IF v_total > 220 THEN
      RAISE EXCEPTION 'VERIFY: consent summary total % > 220 (the old function and old code could not build the bundle)', v_total;
    END IF;
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'market_download_period_update' AND details ->> 'bundle' = 'bundle28_periods_off'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_PERIODS_OFF OK: download period off, refund %, new market consent fingerprint %',
    c_refund_days_after, v_built -> 'details' ->> 'noticeSha256';
END;
$bundle28_periods_off$;$rh_src_off$);
SELECT pg_temp.ctx_set('src_popup_migration', $rh_src_popup$-- 28번 묶음(먼저 가는 작은 변경): 공지 팝업 본문 한도 1200자 → 2000자(계획 docs/plan-bundle28-download-period.md 10-5 ④·Q27 (나)).
-- 왜: 30일 전 고지 팝업에 28번 내용(다운로드 기간·환불 기간 변경)을 실으면 본문이 약 1461자가 되어 지금 한도에 들어가지 않는다.
--   새 한도는 그 전체 판에 여유를 둔 값이다. 코드 상수 NOTICE_POPUP_BODY_MAX(src/lib/site-notice-popup.ts)와 같은 숫자여야 한다.
-- 하는 일: save_site_notice_popup 재정의 — 본문 한도 숫자 한 곳만 바꾼다(서명·권한·그 밖의 본문은 운영 정의 그대로).
-- 28번 본 마이그레이션(20261228100000)과 따로, 먼저 간다(팝업을 켜기 전 — 계획 10-3 일정표). 순서는 평소대로 코드 배포 → DB 적용이어도 되고
--   반대여도 회원 화면은 깨지지 않는다(옛 코드 + 새 DB 는 코드가 1200자에서 먼저 막고, 새 코드 + 옛 DB 는 DB 가 저장을 거절할 뿐이다).
-- 함수 지문은 md5(pg_get_functiondef(oid)). 사전 값이 바탕 값이나 이 파일의 새 값이 아니면 멈춘다. 표 잠금은 없다(함수 교체뿐).
-- 되돌리기: supabase/rollback/20261224100000_site_notice_popup_body_limit_down.sql(저장된 본문이 1200자를 넘으면 멈춘다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $precheck_site_notice_popup_body_limit$
DECLARE
  v_sig constant text := 'public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)';
  v_md5 text;
BEGIN
  IF to_regprocedure(v_sig) IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: save_site_notice_popup missing';
  END IF;
  v_md5 := md5(pg_get_functiondef(to_regprocedure(v_sig)));
  IF v_md5 NOT IN ('c4087f5d50b51790fa494d928c279c57', '8a0c975b5c9c84517612486a62c86620') THEN
    RAISE EXCEPTION 'PRECHECK: save_site_notice_popup changed (%)', v_md5;
  END IF;
END;
$precheck_site_notice_popup_body_limit$;

CREATE OR REPLACE FUNCTION public.save_site_notice_popup(p_actor_id uuid, p_expected_revision integer, p_enabled boolean, p_title text, p_body text, p_link_url text, p_link_label text, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_site_notice_popup$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_title text;
  v_body text;
  v_link text;
  v_label text;
  v_old_rev integer;
  v_sha text;
  v_now timestamptz := now();
  v_saved_at timestamptz;
  v_visible_before boolean;
  v_visible_after boolean;
  v_audit uuid;
BEGIN
  IF p_actor_id IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;
  -- ① 행위자(대표) ② 설정 행
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;

  SELECT s.value INTO v_old FROM public.system_settings s WHERE s.key = 'site_notice_popup' FOR UPDATE;
  IF NOT FOUND OR v_old IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_NOT_FOUND';
  END IF;
  v_old_rev := (v_old ->> 'revision')::integer;
  IF p_expected_revision IS NULL OR v_old_rev IS DISTINCT FROM p_expected_revision THEN
    RAISE EXCEPTION 'NOTICE_POPUP_REVISION_CONFLICT';
  END IF;

  -- 다듬기: CRLF → LF, 앞뒤 공백
  v_title := regexp_replace(replace(coalesce(p_title, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_body := regexp_replace(replace(coalesce(p_body, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_link := nullif(regexp_replace(replace(coalesce(p_link_url, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');
  v_label := nullif(regexp_replace(replace(coalesce(p_link_label, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');

  IF p_enabled IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: enabled';
  END IF;
  IF char_length(v_title) NOT BETWEEN 1 AND 60 OR v_title ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: title';
  END IF;
  IF char_length(v_body) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: body';
  END IF;
  -- 링크는 사이트 안 주소만: '/' 로 시작, '//'·'/\' 로 시작하지 않음(밖 주소로 해석됨), 공백·제어문자 없음, 200자 이하
  -- (밖 주소·javascript: 는 '/' 로 시작하지 않아 걸림). 관리자 화면 검사 isAllowedNoticeLink 와 같은 규칙.
  IF v_link IS NOT NULL AND (left(v_link, 1) <> '/' OR left(v_link, 2) IN ('//', '/\')
                             OR v_link ~ '[[:space:][:cntrl:]]' OR char_length(v_link) > 200) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkUrl';
  END IF;
  IF v_link IS NULL THEN
    v_label := NULL;
  ELSIF v_label IS NULL OR char_length(v_label) > 20 OR v_label ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkLabel';
  END IF;
  IF p_starts_at IS NOT NULL AND p_ends_at IS NOT NULL AND p_ends_at <= p_starts_at THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;
  IF p_enabled AND (p_ends_at IS NULL OR p_ends_at <= v_now) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;

  -- 바뀐 것이 없으면 그대로 돌려준다(기록 없음).
  IF (v_old -> 'enabled') = to_jsonb(p_enabled)
     AND v_old ->> 'title' IS NOT DISTINCT FROM v_title
     AND v_old ->> 'body' IS NOT DISTINCT FROM v_body
     AND v_old ->> 'linkUrl' IS NOT DISTINCT FROM v_link
     AND v_old ->> 'linkLabel' IS NOT DISTINCT FROM v_label
     AND (v_old ->> 'startsAt')::timestamptz IS NOT DISTINCT FROM p_starts_at
     AND (v_old ->> 'endsAt')::timestamptz IS NOT DISTINCT FROM p_ends_at THEN
    RETURN jsonb_build_object('changed', false, 'value', v_old, 'auditId', NULL);
  END IF;

  v_sha := public.site_notice_popup_content_sha256(v_title, v_body, v_link, v_label);
  v_new := jsonb_build_object(
    'enabled', p_enabled,
    'title', v_title,
    'body', v_body,
    'linkUrl', v_link,
    'linkLabel', v_label,
    'startsAt', to_jsonb(p_starts_at),
    'endsAt', to_jsonb(p_ends_at),
    'contentSha256', v_sha,
    'revision', v_old_rev + 1);

  v_visible_before := (v_old -> 'enabled') = 'true'::jsonb
    AND ((v_old ->> 'startsAt') IS NULL OR (v_old ->> 'startsAt')::timestamptz <= v_now)
    AND (v_old ->> 'endsAt') IS NOT NULL AND v_now < (v_old ->> 'endsAt')::timestamptz;
  v_visible_after := p_enabled AND (p_starts_at IS NULL OR p_starts_at <= v_now) AND p_ends_at IS NOT NULL AND v_now < p_ends_at;

  UPDATE public.system_settings SET value = v_new, updated_at = v_now WHERE key = 'site_notice_popup';

  -- saved_at 은 clock_timestamp(): 한 거래 안의 여러 저장도 순서가 생긴다(4-3 끊김 판정).
  v_saved_at := clock_timestamp();
  v_audit := public.record_admin_audit(p_actor_id, 'site_notice_popup_save', 'system_settings', 'site_notice_popup', NULL, NULL, NULL,
    jsonb_build_object(
      'revision_before', v_old_rev,
      'revision_after', v_old_rev + 1,
      'before', v_old,
      'after', v_new,
      'content_sha256_before', v_old ->> 'contentSha256',
      'content_sha256_after', v_sha,
      'content_changed', (v_old ->> 'contentSha256') IS DISTINCT FROM v_sha,
      'visible_before', v_visible_before,
      'visible_after', v_visible_after,
      'exposure_starts_at', CASE WHEN p_enabled THEN to_jsonb(GREATEST(v_now, p_starts_at)) ELSE 'null'::jsonb END,
      'saved_at', to_jsonb(v_saved_at)),
    NULL);
  IF v_audit IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_AUDIT_FAILED';
  END IF;

  RETURN jsonb_build_object('changed', true, 'value', v_new, 'auditId', v_audit);
END;
$fn_save_site_notice_popup$;

DO $verify_site_notice_popup_body_limit$
DECLARE
  v_fn constant text := 'public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)';
BEGIN
  IF md5(pg_get_functiondef(to_regprocedure(v_fn))) <> '8a0c975b5c9c84517612486a62c86620' THEN
    RAISE EXCEPTION 'VERIFY: save_site_notice_popup md5 (%)', md5(pg_get_functiondef(to_regprocedure(v_fn)));
  END IF;
  -- 권한은 그대로: SECURITY DEFINER + search_path 고정, service_role 만
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
     OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
     OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
    RAISE EXCEPTION 'VERIFY: save_site_notice_popup must stay SECURITY DEFINER, service_role only';
  END IF;
END;
$verify_site_notice_popup_body_limit$;

NOTIFY pgrst, 'reload schema';
$rh_src_popup$);
SELECT pg_temp.ctx_set('src_popup_down', $rh_src_popup_down$-- 공지 팝업 본문 한도 되돌리기: supabase/migrations/20261224100000_site_notice_popup_body_limit.sql 의 반대(2000자 → 1200자).
-- 사전 검사: 함수가 이 묶음의 값일 때만, 그리고 저장된 본문이 1200자를 넘지 않을 때만 돈다
--   (넘는 본문이 저장돼 있으면 되돌린 뒤 대표가 팝업을 다시 저장할 수 없게 된다 — 먼저 관리자 화면에서 본문을 줄인다).
-- 코드 상수 NOTICE_POPUP_BODY_MAX 도 함께 되돌린다(코드가 더 큰 값이면 DB 가 저장을 거절할 뿐이라 순서는 어느 쪽이어도 된다).
-- 이 파일은 이력 행을 지우지 않는다.
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $down_precheck_site_notice_popup_body_limit$
DECLARE
  v_sig constant text := 'public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)';
BEGIN
  IF to_regprocedure(v_sig) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_sig))) <> '8a0c975b5c9c84517612486a62c86620' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: save_site_notice_popup is not the body limit definition';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key = 'site_notice_popup' AND char_length(s.value ->> 'body') > 1200) THEN
    RAISE EXCEPTION 'DOWN PRECHECK: saved popup body is longer than 1200 characters — shorten it first';
  END IF;
END;
$down_precheck_site_notice_popup_body_limit$;

CREATE OR REPLACE FUNCTION public.save_site_notice_popup(p_actor_id uuid, p_expected_revision integer, p_enabled boolean, p_title text, p_body text, p_link_url text, p_link_label text, p_starts_at timestamp with time zone, p_ends_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_save_site_notice_popup$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_title text;
  v_body text;
  v_link text;
  v_label text;
  v_old_rev integer;
  v_sha text;
  v_now timestamptz := now();
  v_saved_at timestamptz;
  v_visible_before boolean;
  v_visible_after boolean;
  v_audit uuid;
BEGIN
  IF p_actor_id IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;
  -- ① 행위자(대표) ② 설정 행
  PERFORM 1 FROM public.profiles p
   WHERE p.id = p_actor_id AND p.is_admin IS TRUE AND p.admin_role = 'owner'
     FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'NOTICE_POPUP_ACTOR_NOT_OWNER';
  END IF;

  SELECT s.value INTO v_old FROM public.system_settings s WHERE s.key = 'site_notice_popup' FOR UPDATE;
  IF NOT FOUND OR v_old IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_NOT_FOUND';
  END IF;
  v_old_rev := (v_old ->> 'revision')::integer;
  IF p_expected_revision IS NULL OR v_old_rev IS DISTINCT FROM p_expected_revision THEN
    RAISE EXCEPTION 'NOTICE_POPUP_REVISION_CONFLICT';
  END IF;

  -- 다듬기: CRLF → LF, 앞뒤 공백
  v_title := regexp_replace(replace(coalesce(p_title, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_body := regexp_replace(replace(coalesce(p_body, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g');
  v_link := nullif(regexp_replace(replace(coalesce(p_link_url, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');
  v_label := nullif(regexp_replace(replace(coalesce(p_link_label, ''), E'\r\n', E'\n'), '^\s+|\s+$', '', 'g'), '');

  IF p_enabled IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: enabled';
  END IF;
  IF char_length(v_title) NOT BETWEEN 1 AND 60 OR v_title ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: title';
  END IF;
  IF char_length(v_body) NOT BETWEEN 1 AND 1200 THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: body';
  END IF;
  -- 링크는 사이트 안 주소만: '/' 로 시작, '//'·'/\' 로 시작하지 않음(밖 주소로 해석됨), 공백·제어문자 없음, 200자 이하
  -- (밖 주소·javascript: 는 '/' 로 시작하지 않아 걸림). 관리자 화면 검사 isAllowedNoticeLink 와 같은 규칙.
  IF v_link IS NOT NULL AND (left(v_link, 1) <> '/' OR left(v_link, 2) IN ('//', '/\')
                             OR v_link ~ '[[:space:][:cntrl:]]' OR char_length(v_link) > 200) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkUrl';
  END IF;
  IF v_link IS NULL THEN
    v_label := NULL;
  ELSIF v_label IS NULL OR char_length(v_label) > 20 OR v_label ~ '[\r\n]' THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: linkLabel';
  END IF;
  IF p_starts_at IS NOT NULL AND p_ends_at IS NOT NULL AND p_ends_at <= p_starts_at THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;
  IF p_enabled AND (p_ends_at IS NULL OR p_ends_at <= v_now) THEN
    RAISE EXCEPTION 'NOTICE_POPUP_INPUT_INVALID: endsAt';
  END IF;

  -- 바뀐 것이 없으면 그대로 돌려준다(기록 없음).
  IF (v_old -> 'enabled') = to_jsonb(p_enabled)
     AND v_old ->> 'title' IS NOT DISTINCT FROM v_title
     AND v_old ->> 'body' IS NOT DISTINCT FROM v_body
     AND v_old ->> 'linkUrl' IS NOT DISTINCT FROM v_link
     AND v_old ->> 'linkLabel' IS NOT DISTINCT FROM v_label
     AND (v_old ->> 'startsAt')::timestamptz IS NOT DISTINCT FROM p_starts_at
     AND (v_old ->> 'endsAt')::timestamptz IS NOT DISTINCT FROM p_ends_at THEN
    RETURN jsonb_build_object('changed', false, 'value', v_old, 'auditId', NULL);
  END IF;

  v_sha := public.site_notice_popup_content_sha256(v_title, v_body, v_link, v_label);
  v_new := jsonb_build_object(
    'enabled', p_enabled,
    'title', v_title,
    'body', v_body,
    'linkUrl', v_link,
    'linkLabel', v_label,
    'startsAt', to_jsonb(p_starts_at),
    'endsAt', to_jsonb(p_ends_at),
    'contentSha256', v_sha,
    'revision', v_old_rev + 1);

  v_visible_before := (v_old -> 'enabled') = 'true'::jsonb
    AND ((v_old ->> 'startsAt') IS NULL OR (v_old ->> 'startsAt')::timestamptz <= v_now)
    AND (v_old ->> 'endsAt') IS NOT NULL AND v_now < (v_old ->> 'endsAt')::timestamptz;
  v_visible_after := p_enabled AND (p_starts_at IS NULL OR p_starts_at <= v_now) AND p_ends_at IS NOT NULL AND v_now < p_ends_at;

  UPDATE public.system_settings SET value = v_new, updated_at = v_now WHERE key = 'site_notice_popup';

  -- saved_at 은 clock_timestamp(): 한 거래 안의 여러 저장도 순서가 생긴다(4-3 끊김 판정).
  v_saved_at := clock_timestamp();
  v_audit := public.record_admin_audit(p_actor_id, 'site_notice_popup_save', 'system_settings', 'site_notice_popup', NULL, NULL, NULL,
    jsonb_build_object(
      'revision_before', v_old_rev,
      'revision_after', v_old_rev + 1,
      'before', v_old,
      'after', v_new,
      'content_sha256_before', v_old ->> 'contentSha256',
      'content_sha256_after', v_sha,
      'content_changed', (v_old ->> 'contentSha256') IS DISTINCT FROM v_sha,
      'visible_before', v_visible_before,
      'visible_after', v_visible_after,
      'exposure_starts_at', CASE WHEN p_enabled THEN to_jsonb(GREATEST(v_now, p_starts_at)) ELSE 'null'::jsonb END,
      'saved_at', to_jsonb(v_saved_at)),
    NULL);
  IF v_audit IS NULL THEN
    RAISE EXCEPTION 'NOTICE_POPUP_AUDIT_FAILED';
  END IF;

  RETURN jsonb_build_object('changed', true, 'value', v_new, 'auditId', v_audit);
END;
$fn_save_site_notice_popup$;

DO $down_verify_site_notice_popup_body_limit$
BEGIN
  IF md5(pg_get_functiondef('public.save_site_notice_popup(uuid,integer,boolean,text,text,text,text,timestamp with time zone,timestamp with time zone)'::regprocedure))
     <> 'c4087f5d50b51790fa494d928c279c57' THEN
    RAISE EXCEPTION 'DOWN VERIFY: save_site_notice_popup is not the 20261205100000 definition';
  END IF;
END;
$down_verify_site_notice_popup_body_limit$;

NOTIFY pgrst, 'reload schema';
$rh_src_popup_down$);
SELECT pg_temp.ctx_set('src_bulk', $rh_src_bulk$DO $bundle28_bulk_extend$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                  -- 'count'(세기만) | 'apply'
  c_window_start constant timestamptz := NULL;   -- 받을 수 없던 시간대의 시작
  c_window_end constant timestamptz := NULL;     -- 받을 수 없던 시간대의 끝
  c_extend_days constant integer := NULL;        -- 늦출 일수(막혀 있던 시간을 하루 단위로 올림)
  c_reason constant text := NULL;                -- 사유(장애·점검 내용)
  c_expected_count constant integer := NULL;     -- apply: count 로 본 대상 건수
  c_expected_ids_md5 constant text := NULL;      -- apply: count 로 본 id 지문
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B28_BULK_EXTEND';
  v_actor uuid;
  v_ids uuid[];
  v_updated integer;
BEGIN
  IF c_mode IS NULL OR c_mode NOT IN ('count', 'apply') THEN
    RAISE EXCEPTION '%: set c_mode to count or apply', c_tag;
  END IF;
  IF c_window_start IS NULL OR c_window_end IS NULL OR c_window_end <= c_window_start OR c_window_end > now() THEN
    RAISE EXCEPTION '%: set c_window_start / c_window_end (a past time range)', c_tag;
  END IF;
  IF c_extend_days IS NULL OR c_extend_days NOT BETWEEN 1 AND 3650 THEN
    RAISE EXCEPTION '%: set c_extend_days (1..3650)', c_tag;
  END IF;
  IF c_reason IS NULL OR char_length(btrim(c_reason)) < 5 THEN
    RAISE EXCEPTION '%: write c_reason', c_tag;
  END IF;
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL THEN
    RAISE EXCEPTION '%: bundle 28 migration is not applied', c_tag;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  -- 대상 행을 잠그고 센다(id 순서로 잠가 다른 거래와 엇갈리지 않게)
  SELECT coalesce(array_agg(t.id ORDER BY t.id), '{}') INTO v_ids
    FROM (SELECT o.id FROM public.market_purchase_orders o
           WHERE o.status = 'completed' AND o.download_expires_at IS NOT NULL
             AND o.created_at < c_window_end AND o.download_expires_at > c_window_start
           ORDER BY o.id FOR UPDATE) t;
  IF c_mode = 'count' THEN
    RAISE NOTICE 'B28_BULK_EXTEND COUNT: % orders, ids md5 %', cardinality(v_ids), md5(coalesce(array_to_string(v_ids, ','), ''));
    RETURN;
  END IF;
  IF c_expected_count IS NULL OR c_expected_ids_md5 IS NULL OR cardinality(v_ids) <> c_expected_count
     OR md5(coalesce(array_to_string(v_ids, ','), '')) <> c_expected_ids_md5 THEN
    RAISE EXCEPTION '%: targets differ from the counted values (% orders, ids md5 %) — count again', c_tag, cardinality(v_ids),
      md5(coalesce(array_to_string(v_ids, ','), ''));
  END IF;
  IF cardinality(v_ids) = 0 THEN
    RAISE EXCEPTION '%: no target orders', c_tag;
  END IF;

  -- 기한은 한국 시간 0시 경계라 일수만 더하면 경계가 지켜진다(한국은 서머타임이 없다)
  UPDATE public.market_purchase_orders o
     SET download_expires_at = (((o.download_expires_at AT TIME ZONE 'Asia/Seoul') + make_interval(days => c_extend_days)) AT TIME ZONE 'Asia/Seoul')
   WHERE o.id = ANY (v_ids);
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  IF v_updated <> cardinality(v_ids) THEN
    RAISE EXCEPTION 'VERIFY: updated % rows, expected %', v_updated, cardinality(v_ids);
  END IF;
  PERFORM public.record_admin_audit(v_actor, 'market_download_extend', 'market_purchase_order', NULL, NULL, v_updated, btrim(c_reason),
    jsonb_build_object('bundle', 'bundle28_bulk_extend', 'window_start', c_window_start, 'window_end', c_window_end,
                       'extend_days', c_extend_days, 'count', v_updated, 'order_ids', to_jsonb(v_ids), 'saved_at', to_jsonb(clock_timestamp())), NULL);
  RAISE NOTICE 'B28_BULK_EXTEND OK: % orders extended by % days', v_updated, c_extend_days;
END;
$bundle28_bulk_extend$;$rh_src_bulk$);
SELECT pg_temp.ctx_set('src_reminder', $rh_src_reminder$-- 28번 묶음(기한 하루 전 알림): 다운로드 기한이 끝나기 전에 사이트 알림을 한 번 보내는 틀(계획 docs/plan-bundle28-download-period.md 11절·3-1·12-1).
-- 대표 결정(2026-11-30): "하루전에 알람을 줘", "이미 파일을 다 받았다면 알림은 없어도 돼". 며칠 전인지·알림 글·실행 시각은 이 파일에 없다(데이터).
-- 만드는 것:
--   1. 열: market_purchase_orders.download_reminded_expires_at — 알림을 보낸(잡은) 기한. 지금 기한(download_expires_at)과 다르면 아직 알리지 않은 기한이다.
--      기한이 바뀌면(처음 받기·관리자 [기한 다시 열기]·환불 거부 뒤 연장) 두 값이 달라져 새 기한에 대해 다시 한 번 알린다. NULL 허용·기본값 없음.
--      28번의 가드 트리거(guard_market_purchase_orders_periods)는 이 열을 보지 않는다(VERIFY 가 확인).
--   2. 새 함수 5개:
--      market_download_reminder_days_before()            — 설정 system_settings 'market_download_reminder' 의 daysBefore(1~3650 정수, 없거나 틀리면 NULL = 보내지 않음). 내부용.
--      market_download_order_has_unreceived(uuid)        — 그 주문에 아직 받지 않은 자료가 남았는가. 환불 판정의 '받은 자료' 규칙을 그대로 쓴다(새 규칙 없음). 내부용.
--      market_download_reminder_candidates(text[], int)  — 알릴 주문 고르기(읽기만). service_role 만.
--      claim_market_download_reminders(uuid[], text, timestamptz)   — 고른 주문을 '이 기한은 알렸다'로 잡는다(한 문장 UPDATE — 두 실행이 겹쳐도 한쪽만 잡는다). service_role 만.
--      release_market_download_reminders(uuid[], timestamptz)       — 보내지 못했을 때 잡은 것을 푼다(다음 실행이 다시 고른다). service_role 만.
--   3. 재정의: member_notification_texts_problem(16번) — 종류 목록 끝에 marketDownloadHoldExpiring·marketDownloadAfterExpiring 을 더하고,
--      이 두 종류는 값에 없어도 되게 했다(src/lib/member-notifications.ts 와 같은 목록·순서 — 계약 시험이 대조).
-- 이 파일만 적용한 상태에서는 아무것도 보내지 않는다: 설정 행도, 알림 종류 글도, 예약 실행도 없다. 지금 저장된 알림 문구 값(종류 12개)은 그대로 통과한다(VERIFY).
-- 순서: 20261228100000(28번 본 마이그레이션) 적용 뒤에 이 파일 → 코드 배포 → 20261228110000(예약 실행) → 시행 스크립트(설정 행·알림 글을 함께 넣는다).
--   옛 코드(28번 전)는 알림 문구 값에 종류 키가 더 있으면 문구 전체를 읽지 못한다. 그래서 두 종류의 글은 이 파일이 아니라 시행 스크립트가 넣는다.
-- 함수 지문은 md5(pg_get_functiondef(oid)). 사전 값이 다르면 멈춘다(바탕 값이나 이 파일의 새 값만 받는다).
-- 잠금: 주문 표에 ACCESS EXCLUSIVE(열 추가 — 메타데이터만 바뀐다). 본 마이그레이션과 같은 한가한 시간에 잇달아 적용한다.
-- 다시 적용: down 없이 다시 실행해도 멈추지 않는다. 되돌리기: supabase/rollback/20261228101000_market_download_reminder_down.sql.
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
LOCK TABLE public.market_purchase_orders IN ACCESS EXCLUSIVE MODE;

-- 0. 사전 점검 ---------------------------------------------------------------------------------------------------
DO $precheck_market_download_reminder$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(16번 — 2026-11-30 운영), 이 파일의 새 값}
  v_changed text[] := ARRAY['public.member_notification_texts_problem(jsonb)', 'a4da56aadb20f668d99e5bf3121ad0e1', 'c310527f7d137dbb2117ac49f897d547'];
  -- 그대로여야 함(새 함수가 부른다)
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a']
  ];
  v_md5 text;
  v_value jsonb;
  i integer;
BEGIN
  IF to_regprocedure(v_changed[1]) IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: % missing (bundle 16 not applied)', v_changed[1];
  END IF;
  v_md5 := md5(pg_get_functiondef(to_regprocedure(v_changed[1])));
  IF v_md5 IS DISTINCT FROM v_changed[2] AND v_md5 IS DISTINCT FROM v_changed[3] THEN
    RAISE EXCEPTION 'PRECHECK: % changed (%)', v_changed[1], v_md5;
  END IF;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_same[i][1],
        CASE WHEN to_regprocedure(v_same[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) END;
    END IF;
  END LOOP;
  -- 28번 본 마이그레이션이 먼저다(주문의 기한 열을 읽는다)
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
         AND column_name IN ('download_hold_days', 'download_after_days', 'download_first_at', 'download_expires_at')) <> 4 THEN
    RAISE EXCEPTION 'PRECHECK: apply 20261228100000_market_download_period.sql first';
  END IF;
  -- 가드 트리거 함수도 있어야 한다(본 마이그레이션의 down 은 열을 남기고 함수만 지운다 — 그 상태에서 이 파일만 다시 적용하면 여기서 멈춘다)
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: public.guard_market_purchase_orders_periods() missing — apply 20261228100000_market_download_period.sql first';
  END IF;
  IF to_regclass('public.market_entitlements') IS NULL OR to_regclass('public.market_refund_requests') IS NULL
     OR to_regclass('public.market_download_events') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_entitlements / market_refund_requests / market_download_events missing';
  END IF;
  -- 지금 저장된 알림 문구 값이 지금 검사를 통과해야 한다(다시 정의한 뒤에도 그대로 통과하는지 VERIFY 가 본다)
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF v_value IS NULL OR public.member_notification_texts_problem(v_value) IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: member_notification_texts missing or invalid (%)', public.member_notification_texts_problem(v_value);
  END IF;
END;
$precheck_market_download_reminder$;

-- [28번 알림] 시작 ----------------------------------------------------------------------------------------------
-- 1. 열 ----------------------------------------------------------------------------------------------------------
ALTER TABLE public.market_purchase_orders
  ADD COLUMN IF NOT EXISTS download_reminded_expires_at timestamptz;
COMMENT ON COLUMN public.market_purchase_orders.download_reminded_expires_at IS '28번: 기한 전 알림을 보낸(잡은) 기한. download_expires_at 과 다르면 지금 기한은 아직 알리지 않았다.';

-- 2. 새 함수 ----------------------------------------------------------------------------------------------------
-- 2-1. 며칠 전에 알릴지(설정 읽기 — market_purchase_download_hold_days 와 같은 꼴). 설정 행이 없거나 값이 틀리면 NULL 이고, 그러면 아무것도 고르지 않는다.
CREATE OR REPLACE FUNCTION public.market_download_reminder_days_before()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_reminder_days_before$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'daysBefore') = 'number'
            AND (s.value ->> 'daysBefore')::numeric = trunc((s.value ->> 'daysBefore')::numeric)
            AND (s.value ->> 'daysBefore')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'daysBefore')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_download_reminder'
$fn_market_download_reminder_days_before$;

-- 2-2. 그 주문에 아직 받지 않은 자료가 남았는가. 환불 판정이 쓰는 '받은 자료' 규칙을 그대로 쓴다(받은 것으로 보는 자료 포함 — 계획 7-1).
--    개별 자료 주문: 그 주문의 다운로드 기록이 한 줄이라도 있으면 받은 것(src/lib/market-refunds.ts 의 전체 환불 판정과 같다).
--    전체 패키지 주문: 구매 때의 구성 − 받은 자료 − 환불된 자료(market_partial_refund_calc 의 대상 계산과 같은 식, market_bundle_refund_state).
--    구성 기록이 없어 판정할 수 없으면 남은 것으로 본다(알림을 놓치면 회원이 자료를 잃는다 — 애매하면 보내는 쪽).
CREATE OR REPLACE FUNCTION public.market_download_order_has_unreceived(p_order_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_order_has_unreceived$
DECLARE
  v_type text;
  v_state jsonb;
BEGIN
  SELECT o.purchase_type INTO v_type FROM public.market_purchase_orders o WHERE o.id = p_order_id;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF v_type <> 'bundle' THEN
    RETURN NOT EXISTS (SELECT 1 FROM public.market_download_events d WHERE d.order_id = p_order_id);
  END IF;
  v_state := public.market_bundle_refund_state(p_order_id);
  IF jsonb_array_length(v_state -> 'composition') = 0 THEN
    RETURN true;
  END IF;
  RETURN EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_state -> 'composition') e
     WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'provided')))
       AND NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded'))));
END;
$fn_market_download_order_has_unreceived$;

-- 2-3. 알릴 주문 고르기(읽기만). 한 줄 = 주문 하나. kind 는 알림 종류 키다(받기 전 marketDownloadHoldExpiring · 받은 뒤 marketDownloadAfterExpiring).
--    고르는 범위: 기한이 아직 남았고(이미 지난 기한에는 보내지 않는다) 마지막 날이 '오늘 + daysBefore 일'보다 늦지 않은 주문.
--      기한은 늘 마지막 날의 다음 날 00:00(한국 시간)이라, '기한 ≤ market_refund_deadline(지금, daysBefore)'가 그 뜻이다(다른 기한과 같은 식·같은 시간대).
--      예약 실행이 하루 빠져도 다음 실행이 마지막 날에 고른다. daysBefore 가 그 주문의 일수와 같거나 크면 주문이 생긴 뒤 첫 실행에서 고른다.
--    빼는 것: 완료가 아닌 주문(환불 끝남), 살아 있는 권리가 없는 주문, 환불 심사 중인 주문(받기가 막혀 있다 — 거부되면 기한이 늦춰져 새 기한으로 다시 고른다),
--      이미 이 기한으로 알린 주문, 받은 뒤인데 남은 자료가 없는 주문(대표: "이미 파일을 다 받았다면 알림은 없어도 돼").
--    기한 없는 주문(시행 전 구매·끄기 뒤 구매)은 download_expires_at 이 NULL 이라 들지 않는다. 탈퇴 회원은 알림 표의 기존 가드가 막는다.
CREATE OR REPLACE FUNCTION public.market_download_reminder_candidates(p_kinds text[], p_limit integer)
 RETURNS TABLE(order_id uuid, user_id uuid, kind text, expires_at timestamp with time zone)
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_reminder_candidates$
  SELECT c.id, c.user_id, c.kind, c.download_expires_at
    FROM (SELECT o.id, o.user_id, o.download_expires_at,
                 CASE WHEN o.download_first_at IS NULL THEN 'marketDownloadHoldExpiring' ELSE 'marketDownloadAfterExpiring' END AS kind
            FROM public.market_purchase_orders o
           WHERE o.status = 'completed'
             AND o.download_expires_at IS NOT NULL
             AND o.download_expires_at > now()
             AND o.download_expires_at <= public.market_refund_deadline(now(), public.market_download_reminder_days_before())
             AND o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at
             AND EXISTS (SELECT 1 FROM public.market_entitlements e WHERE e.source_order_id = o.id AND e.status = 'active')
             AND NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status = 'pending')) c
   WHERE c.kind = ANY (p_kinds)
     AND (c.kind = 'marketDownloadHoldExpiring' OR public.market_download_order_has_unreceived(c.id))
   ORDER BY c.download_expires_at, c.user_id, c.kind, c.id
   LIMIT LEAST(GREATEST(COALESCE(p_limit, 0), 0), 500)
$fn_market_download_reminder_candidates$;

-- 2-4. 잡기: 고를 때 본 기한·종류가 그대로일 때만 '이 기한은 알렸다'로 적고, 적은 주문 id 를 돌려준다. 돌려받은 주문에만 알림을 보낸다.
--    한 문장 UPDATE 라 두 실행이 겹쳐도 뒤쪽은 행 잠금을 기다렸다가 바뀐 행으로 조건을 다시 봐 0줄이 된다(같은 기한에 두 번 보내지 않는다).
--    고른 뒤 회원이 처음 받아 기한·종류가 바뀌었으면 0줄이다(새 기한은 그 기한의 차례에 다시 고른다).
CREATE OR REPLACE FUNCTION public.claim_market_download_reminders(p_order_ids uuid[], p_kind text, p_expires_at timestamp with time zone)
 RETURNS SETOF uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_download_reminders$
  UPDATE public.market_purchase_orders o
     SET download_reminded_expires_at = o.download_expires_at
   WHERE o.id = ANY (p_order_ids)
     AND o.status = 'completed'
     AND o.download_expires_at = p_expires_at
     AND o.download_expires_at > now()
     AND o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at
     AND (o.download_first_at IS NULL) = (p_kind = 'marketDownloadHoldExpiring')
  RETURNING o.id
$fn_claim_market_download_reminders$;

-- 2-5. 풀기: 알림을 넣지 못했을 때 잡은 것을 되돌린다(잡은 기한 그대로일 때만). 다음 실행이 다시 고른다. 푼 줄 수를 돌려준다.
CREATE OR REPLACE FUNCTION public.release_market_download_reminders(p_order_ids uuid[], p_expires_at timestamp with time zone)
 RETURNS integer
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_release_market_download_reminders$
  WITH released AS (
    UPDATE public.market_purchase_orders o
       SET download_reminded_expires_at = NULL
     WHERE o.id = ANY (p_order_ids)
       AND o.download_reminded_expires_at = p_expires_at
    RETURNING 1)
  SELECT count(*)::integer FROM released
$fn_release_market_download_reminders$;

REVOKE ALL ON FUNCTION public.market_download_reminder_days_before() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_order_has_unreceived(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_reminder_candidates(text[], integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.claim_market_download_reminders(uuid[], text, timestamptz) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.release_market_download_reminders(uuid[], timestamptz) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.market_download_reminder_candidates(text[], integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_market_download_reminders(uuid[], text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.release_market_download_reminders(uuid[], timestamptz) TO service_role;

-- 3. 재정의: 알림 문구 구조 검사(16번 정의 그대로, [28번] 표시한 곳만 바꿨다. 서명 그대로라 실행 권한은 그대로 — 아무에게도 없다).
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
-- [28번 알림] 끝 ------------------------------------------------------------------------------------------------

-- 4. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_market_download_reminder$
DECLARE
  v_md5 text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'],
    ARRAY['public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'],
    ARRAY['public.market_download_order_has_unreceived(uuid)', '2a753b7376d65d5f3562d10b49db7488'],
    ARRAY['public.market_download_reminder_candidates(text[],integer)', '1ebe704a708e6bca0037eb3dc92e9691'],
    ARRAY['public.claim_market_download_reminders(uuid[],text,timestamp with time zone)', 'b79db41185b6aeaeac10f540ef37f223'],
    ARRAY['public.release_market_download_reminders(uuid[],timestamp with time zone)', 'f6a96f65d114fd4dafb2d7cb092fcc14']
  ];
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a']
  ];
  v_fn text;
  v_value jsonb;
  v_extra jsonb := '{"enabled": true, "title": "t", "message": "m"}';
  i integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at'
                    AND data_type = 'timestamp with time zone' AND is_nullable = 'YES' AND column_default IS NULL) THEN
    RAISE EXCEPTION 'VERIFY: download_reminded_expires_at must be a nullable timestamptz without default';
  END IF;
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_md5[i][1],
        CASE WHEN to_regprocedure(v_md5[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) END;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 권한: 고르기·잡기·풀기는 SECURITY DEFINER + search_path 고정, service_role 만
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_candidates(text[],integer)',
                              'public.claim_market_download_reminders(uuid[],text,timestamp with time zone)',
                              'public.release_market_download_reminders(uuid[],timestamp with time zone)'] LOOP
    IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
       OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
       OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be SECURITY DEFINER, service_role only', v_fn;
    END IF;
  END LOOP;
  -- 내부용 셋: search_path 고정, API 역할 실행 권한 없음
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_days_before()', 'public.market_download_order_has_unreceived(uuid)',
                              'public.member_notification_texts_problem(jsonb)'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be internal with fixed search_path', v_fn;
    END IF;
  END LOOP;
  -- 28번 가드 트리거 함수는 알린 기한 열을 보지 않는다(잡기·풀기 UPDATE 를 막지 않는다)
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL
     OR strpos(pg_get_functiondef(to_regprocedure('public.guard_market_purchase_orders_periods()')), 'download_reminded_expires_at') > 0 THEN
    RAISE EXCEPTION 'VERIFY: the period guard must exist and must not look at download_reminded_expires_at';
  END IF;
  -- 알림 문구 검사: 지금 저장된 값은 그대로 통과, 새 두 종류는 있어도 없어도 통과, 모르는 종류는 거절, 있던 종류를 빼면 거절
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF public.member_notification_texts_problem(v_value) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(jsonb_set(v_value #- '{kinds,marketDownloadHoldExpiring}' #- '{kinds,marketDownloadAfterExpiring}',
          '{kinds,marketDownloadHoldExpiring}', v_extra), '{kinds,marketDownloadAfterExpiring}', v_extra)) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(v_value #- '{kinds,marketDownloadAfterExpiring}', '{kinds,marketDownloadHoldExpiring}', v_extra)) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(v_value, '{kinds,unknownKind}', v_extra)) IS DISTINCT FROM 'kinds'
     OR public.member_notification_texts_problem(v_value #- '{kinds,chargeCompleted}') IS DISTINCT FROM 'kinds'
     OR public.member_notification_texts_problem(jsonb_set(v_value, '{kinds,marketDownloadHoldExpiring}', '{"enabled": true, "title": "t"}'))
        IS DISTINCT FROM 'kinds.marketDownloadHoldExpiring' THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts_problem (stored value and optional kinds)';
  END IF;
END;
$verify_market_download_reminder$;

NOTIFY pgrst, 'reload schema';
$rh_src_reminder$);
SELECT pg_temp.ctx_set('src_reminder_down', $rh_src_reminder_down$-- 28번 묶음(기한 하루 전 알림) 되돌리기: supabase/migrations/20261228101000_market_download_reminder.sql 의 함수만 걷어 낸다(계획 docs/plan-bundle28-download-period.md 12-1·12-5).
-- 하는 일: 새 함수 5개를 지우고, 알림 문구 구조 검사 member_notification_texts_problem 을 16번 정의(2026-11-30 운영 값)로 되돌린다.
-- 남기는 것: 열 download_reminded_expires_at 과 이미 적힌 값(주문 표의 다른 28번 열과 같다 — 증빙이고 해가 없다).
-- 순서(바꾸면 안 된다): ① 끄기 스크립트(알림 설정 행과 알림 글 두 종류를 지운다) → ② 예약 실행 되돌리기(20261228110000 down)
--   → ③ 코드를 28번 전으로 되돌리고 운영에 나간 것을 확인 → ④ 이 파일. 28번 본 마이그레이션의 down 과는 어느 쪽이 먼저여도 된다(서로 부르지 않는다).
-- 사전 검사(하나라도 걸리면 멈춘다):
--   ⓪ member_notification_texts_problem 이 28번 값임(다르면 뒤 묶음이 다시 정의한 것)
--   ① 알림 문구 값에 다운로드 기한 알림 두 종류가 남아 있음(16번 검사는 모르는 종류를 거절한다 — 먼저 끄기 스크립트)
--   ② 설정 행 market_download_reminder 가 남아 있음(먼저 끄기 스크립트)
--   ③ 예약 실행 market-download-reminder-daily 가 남아 있음(먼저 20261228110000 down — 남아 있으면 없는 함수를 부르는 route 를 계속 부른다)
-- 16번 down(20261218100000)은 member_notification_texts_problem 을 지문 확인 없이 지운다. 28번 알림이 적용된 채 16번 down 을 돌릴 일이 생기면 이 파일이 먼저다.
-- 이 파일은 이력 행을 지우지 않는다(supabase_migrations.schema_migrations 의 '20261228101000' 행은 적용 절차에서 따로 다룬다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

DO $down_precheck_market_download_reminder$
DECLARE
  v_sig constant text := 'public.member_notification_texts_problem(jsonb)';
  v_value jsonb;
BEGIN
  IF to_regprocedure(v_sig) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_sig))) <> 'c310527f7d137dbb2117ac49f897d547' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: % is not the bundle 28 definition (%)', v_sig,
      CASE WHEN to_regprocedure(v_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_sig))) END;
  END IF;
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF v_value IS NULL THEN
    RAISE EXCEPTION 'DOWN PRECHECK: member_notification_texts missing';
  END IF;
  IF (v_value -> 'kinds') ? 'marketDownloadHoldExpiring' OR (v_value -> 'kinds') ? 'marketDownloadAfterExpiring' THEN
    RAISE EXCEPTION 'DOWN PRECHECK: download reminder kinds are still in member_notification_texts — run the bundle 28 off script first';
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key = 'market_download_reminder') THEN
    RAISE EXCEPTION 'DOWN PRECHECK: market_download_reminder setting row still exists — run the bundle 28 off script first';
  END IF;
  IF to_regclass('cron.job') IS NOT NULL THEN
    IF EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') THEN
      RAISE EXCEPTION 'DOWN PRECHECK: cron job market-download-reminder-daily still exists — run 20261228110000_market_download_reminder_cron_down.sql first';
    END IF;
  END IF;
END;
$down_precheck_market_download_reminder$;

-- 1. 새 함수 5개 ---------------------------------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.release_market_download_reminders(uuid[], timestamptz);
DROP FUNCTION IF EXISTS public.claim_market_download_reminders(uuid[], text, timestamptz);
DROP FUNCTION IF EXISTS public.market_download_reminder_candidates(text[], integer);
DROP FUNCTION IF EXISTS public.market_download_order_has_unreceived(uuid);
DROP FUNCTION IF EXISTS public.market_download_reminder_days_before();

-- 2. 알림 문구 구조 검사를 16번 정의로(서명 그대로 — 실행 권한은 그대로 남는다) ---------------------------------------------
CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서)
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected'];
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
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR ARRAY(SELECT k FROM jsonb_object_keys(p_value -> 'kinds') k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_kinds) k ORDER BY k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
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

-- 3. VERIFY ------------------------------------------------------------------------------------------------------
DO $down_verify_market_download_reminder$
DECLARE
  v_fn text;
BEGIN
  IF md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure)) <> 'a4da56aadb20f668d99e5bf3121ad0e1' THEN
    RAISE EXCEPTION 'DOWN VERIFY: member_notification_texts_problem md5 (%)', md5(pg_get_functiondef('public.member_notification_texts_problem(jsonb)'::regprocedure));
  END IF;
  IF has_function_privilege('service_role', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.member_notification_texts_problem(jsonb)', 'EXECUTE') THEN
    RAISE EXCEPTION 'DOWN VERIFY: member_notification_texts_problem must stay internal';
  END IF;
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_days_before()', 'public.market_download_order_has_unreceived(uuid)',
                              'public.market_download_reminder_candidates(text[],integer)',
                              'public.claim_market_download_reminders(uuid[],text,timestamp with time zone)',
                              'public.release_market_download_reminders(uuid[],timestamp with time zone)'] LOOP
    IF to_regprocedure(v_fn) IS NOT NULL THEN
      RAISE EXCEPTION 'DOWN VERIFY: % still exists', v_fn;
    END IF;
  END LOOP;
  IF public.member_notification_texts_problem((SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts')) IS NOT NULL THEN
    RAISE EXCEPTION 'DOWN VERIFY: stored member_notification_texts no longer passes the bundle 16 check';
  END IF;
  -- 열은 남는다
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at') THEN
    RAISE EXCEPTION 'DOWN VERIFY: download_reminded_expires_at must remain';
  END IF;
END;
$down_verify_market_download_reminder$;

NOTIFY pgrst, 'reload schema';
$rh_src_reminder_down$);
SELECT pg_temp.ctx_set('src_cron', $rh_src_cron$-- 28번 묶음(기한 하루 전 알림): 다운로드 기한 알림을 날마다 자동으로 보낸다(계획 docs/plan-bundle28-download-period.md 11절·12-4).
-- 호출 대상: POST /api/cron/market/download-reminders (body: {"limit": 한 번에 고르는 주문 수})
--   route 가 DB 함수 market_download_reminder_candidates 로 알릴 주문을 고르고, 주문을 잡은 뒤 회원 알림(sendMemberNotification)을 넣는다.
--   설정 행(market_download_reminder)이나 알림 글(member_notification_texts 의 두 종류)이 없으면 아무것도 보내지 않는다 — 시행 스크립트 전에 걸어 두어도 된다.
-- 실행 시각(데이터): 매일 03:07·09:07·15:07·21:07 UTC = 한국 시간 12:07·18:07·00:07·06:07(하루 네 번).
--   알림은 한국 시간 00:07 실행이 보낸다 — 날짜가 바뀐 직후에 돌아 그날 하루와 마지막 날 하루 동안 알림이 보인다(사이트 알림은 회원이 들어와야 보인다).
--   나머지 세 번은 그 실행이 실패했을 때 다시 해 보는 것이다(실패를 알리는 경보가 없다 — 구현 검증 1회차 의견). 같은 기한에는 한 번만 보내므로 더 돌아도 겹치지 않는다.
--   작업 이름의 daily 는 그대로 두었다(시행 스크립트·down·시험이 이 이름을 본다).
--   시각·한 번에 고르는 수를 바꾸려면 이 작업을 같은 이름으로 다시 건다(코드를 고치지 않는다).
-- 주소와 인증값은 결제 대사·문제마켓 정리 cron 과 같은 vault 항목(payment_reconcile_origin, payment_reconcile_cron_secret = 서버의 CRON_SECRET)을 쓴다.
-- 순서: 20261228101000(알림 틀) 적용 → route 가 들어 있는 28번 코드 배포 → 이 파일 → 시행 스크립트(이 작업이 걸려 있지 않으면 시행 스크립트가 멈춘다).
-- 되돌리기: supabase/rollback/20261228110000_market_download_reminder_cron_down.sql (배포를 28번 이전으로 되돌릴 때는 이것을 먼저 실행)
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

DO $market_download_reminder_cron$
DECLARE
  v_job_id bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_origin')
     OR NOT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'payment_reconcile_cron_secret') THEN
    RAISE EXCEPTION 'MARKET_DOWNLOAD_REMINDER_CRON: vault secrets are missing';
  END IF;
  -- route 가 부르는 DB 함수가 먼저 있어야 한다
  IF to_regprocedure('public.market_download_reminder_candidates(text[],integer)') IS NULL
     OR to_regprocedure('public.claim_market_download_reminders(uuid[],text,timestamp with time zone)') IS NULL
     OR to_regprocedure('public.release_market_download_reminders(uuid[],timestamp with time zone)') IS NULL THEN
    RAISE EXCEPTION 'MARKET_DOWNLOAD_REMINDER_CRON: apply 20261228101000_market_download_reminder.sql first';
  END IF;

  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'market-download-reminder-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;

  PERFORM cron.schedule(
    'market-download-reminder-daily',
    '7 3,9,15,21 * * *',
    $cron$
      SELECT net.http_post(
        url := (
          SELECT TRIM(decrypted_secret)
            FROM vault.decrypted_secrets
           WHERE name = 'payment_reconcile_origin'
        ) || '/api/cron/market/download-reminders',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'Authorization', 'Bearer ' || (
            SELECT TRIM(decrypted_secret)
              FROM vault.decrypted_secrets
             WHERE name = 'payment_reconcile_cron_secret'
          )
        ),
        body := jsonb_build_object('limit', 200),
        timeout_milliseconds := 55000
      );
    $cron$
  );
END;
$market_download_reminder_cron$;
$rh_src_cron$);
SELECT pg_temp.ctx_set('src_cron_down', $rh_src_cron_down$-- 20261228110000_market_download_reminder_cron 되돌리기: 다운로드 기한 알림의 자동 실행을 끈다.
-- 이미 보낸 알림과 주문에 적힌 '알린 기한'은 그대로 남는다. 끈 동안 기한이 가까워진 주문에는 알림이 가지 않는다
--   (다시 걸면 아직 기한이 남은 주문만 고른다 — 이미 지난 기한에는 보내지 않는다).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';

DO $$
DECLARE
  v_job_id bigint;
BEGIN
  SELECT jobid INTO v_job_id FROM cron.job WHERE jobname = 'market-download-reminder-daily';
  IF v_job_id IS NOT NULL THEN
    PERFORM cron.unschedule(v_job_id);
  END IF;
END;
$$;
$rh_src_cron_down$);
SELECT pg_temp.ctx_set('src_reminder_on', $rh_src_reminder_on$DO $bundle28_reminder_on$
DECLARE
  c_tag constant text := 'B28_REMINDER_ON';
  -- 기한의 마지막 날 며칠 전에 알릴지(데이터 — 대표 결정 "하루전"). 예약 실행은 마지막 날이 '오늘 + 이 값' 이하인(아직 기한이 남은) 주문을 고른다.
  c_reminder_days_before constant integer := 1;
  c_cron_job constant text := 'market-download-reminder-daily';
  -- 알림 글 초안(계획 8-3). {기한} 은 받을 수 있는 마지막 날('N월 N일(한국 시간)'), {건수} 는 그 날짜에 기한이 끝나는 구매 건수(한 알림에 묶는다).
  c_kinds constant jsonb := $kinds${
    "marketDownloadHoldExpiring": {
      "enabled": true,
      "title": "구매한 자료의 다운로드 기간이 곧 끝나요",
      "message": "아직 받지 않은 구매 자료 {건수}건을 {기한}까지 받지 않으면 그 뒤에는 받을 수 없어요. 기간이 지나면 단순 변심 환불도 받을 수 없으니 자료 보관함에서 확인해 주세요."
    },
    "marketDownloadAfterExpiring": {
      "enabled": true,
      "title": "남은 자료를 받을 수 있는 기간이 곧 끝나요",
      "message": "아직 받지 않은 자료가 남아 있는 구매가 {건수}건 있어요. {기한}까지만 받을 수 있으니 자료 보관함에서 나머지 자료를 받아 주세요."
    }
  }$kinds$;
  c_functions constant text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'],
    ARRAY['public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'],
    ARRAY['public.market_download_order_has_unreceived(uuid)', '2a753b7376d65d5f3562d10b49db7488'],
    ARRAY['public.market_download_reminder_candidates(text[],integer)', '1ebe704a708e6bca0037eb3dc92e9691'],
    ARRAY['public.claim_market_download_reminders(uuid[],text,timestamp with time zone)', 'b79db41185b6aeaeac10f540ef37f223'],
    ARRAY['public.release_market_download_reminders(uuid[],timestamp with time zone)', 'f6a96f65d114fd4dafb2d7cb092fcc14'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_texts jsonb;
  v_texts_new jsonb;
  v_revision integer;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition (apply 20261228101000_market_download_reminder.sql)', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  -- 위 블록이 두 일수를 켠 뒤에만 돈다
  IF public.market_purchase_download_hold_days() IS NULL OR public.market_purchase_download_after_days() IS NULL THEN
    RAISE EXCEPTION '%: download period is not on (this block runs after the periods block in the same transaction)', c_tag;
  END IF;
  IF c_reminder_days_before IS NULL OR c_reminder_days_before NOT BETWEEN 1 AND 3650 THEN
    RAISE EXCEPTION '%: c_reminder_days_before must be an integer 1..3650', c_tag;
  END IF;
  -- 예약 실행이 걸려 있어야 한다(걸려 있지 않으면 글과 값만 있고 아무도 보내지 않는다)
  IF to_regclass('cron.job') IS NULL THEN
    RAISE EXCEPTION '%: pg_cron is not available', c_tag;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM cron.job j WHERE j.jobname = c_cron_job AND j.active) THEN
    RAISE EXCEPTION '%: cron job % is not scheduled — apply 20261228110000_market_download_reminder_cron.sql first (after the bundle 28 code is deployed)', c_tag, c_cron_job;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;
  IF EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key = 'market_download_reminder') THEN
    RAISE EXCEPTION '%: market_download_reminder setting row already exists', c_tag;
  END IF;
  SELECT s.value INTO v_texts FROM public.system_settings s WHERE s.key = 'member_notification_texts' FOR UPDATE;
  IF v_texts IS NULL OR public.member_notification_texts_problem(v_texts) IS NOT NULL THEN
    RAISE EXCEPTION '%: member_notification_texts missing or invalid (%)', c_tag, public.member_notification_texts_problem(v_texts);
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(c_kinds) k WHERE (v_texts -> 'kinds') ? k) THEN
    RAISE EXCEPTION '%: download reminder kinds are already in member_notification_texts', c_tag;
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(c_kinds) k ORDER BY k) <> ARRAY['marketDownloadAfterExpiring', 'marketDownloadHoldExpiring'] THEN
    RAISE EXCEPTION '%: c_kinds must hold exactly the two download reminder kinds', c_tag;
  END IF;

  v_revision := (v_texts ->> 'revision')::integer;
  v_texts_new := jsonb_set(jsonb_set(v_texts, '{kinds}', (v_texts -> 'kinds') || c_kinds), '{revision}', to_jsonb(v_revision + 1));
  IF public.member_notification_texts_problem(v_texts_new) IS NOT NULL THEN
    RAISE EXCEPTION '%: new member_notification_texts is invalid at %', c_tag, public.member_notification_texts_problem(v_texts_new);
  END IF;
  INSERT INTO public.system_settings (key, value, description)
  VALUES ('market_download_reminder', jsonb_build_object('daysBefore', c_reminder_days_before),
          '28번: 다운로드 기한 알림 — 기한의 마지막 날 며칠 전에 알릴지(daysBefore). 켜기·끄기는 28번 스크립트로만. 알림 글과 종류별 켜기는 관리자 알림 화면(member_notification_texts).');
  UPDATE public.system_settings SET value = v_texts_new, updated_at = now() WHERE key = 'member_notification_texts';
  PERFORM public.record_admin_audit(v_actor, 'member_notification_texts_update', 'system_settings', 'member_notification_texts', NULL, NULL,
    '28번 시행: 다운로드 기한 알림 켜기 — SQL 스크립트 supabase/scripts/20261228_bundle28_periods_on.sql',
    jsonb_build_object('bundle', 'bundle28_reminder_on', 'revision_before', v_revision, 'revision_after', v_revision + 1,
                       'changes', (SELECT jsonb_agg(jsonb_build_object('path', 'kinds.' || k.key || '.' || f.key, 'before', NULL, 'after', f.value)
                                                    ORDER BY k.key, f.key)
                                     FROM jsonb_each(c_kinds) k, jsonb_each(k.value) f),
                       'reminder_days_before', c_reminder_days_before, 'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  IF public.market_download_reminder_days_before() IS DISTINCT FROM c_reminder_days_before THEN
    RAISE EXCEPTION 'VERIFY: reminder days before';
  END IF;
  IF (SELECT s.value FROM public.system_settings s WHERE s.key = 'member_notification_texts') IS DISTINCT FROM v_texts_new
     OR ((v_texts_new -> 'kinds') - ARRAY(SELECT jsonb_object_keys(c_kinds))) IS DISTINCT FROM (v_texts -> 'kinds')
     OR (v_texts_new - 'kinds' - 'revision') IS DISTINCT FROM (v_texts - 'kinds' - 'revision') THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts (only the two kinds and revision may change)';
  END IF;
  -- 고르기 함수가 지금 값으로 돈다(오류 없이 끝나야 한다)
  PERFORM count(*) FROM public.market_download_reminder_candidates(ARRAY(SELECT jsonb_object_keys(c_kinds)), 1);
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_on'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_REMINDER_ON OK: remind % day(s) before the last day, member_notification_texts revision % → %',
    c_reminder_days_before, v_revision, v_revision + 1;
END;
$bundle28_reminder_on$;$rh_src_reminder_on$);
SELECT pg_temp.ctx_set('src_reminder_off', $rh_src_reminder_off$DO $bundle28_reminder_off$
DECLARE
  c_tag constant text := 'B28_REMINDER_OFF';
  c_kind_keys constant text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  c_functions constant text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'],
    ARRAY['public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'],
    ARRAY['public.market_download_reminder_candidates(text[],integer)', '1ebe704a708e6bca0037eb3dc92e9691'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_setting jsonb;
  v_texts jsonb;
  v_texts_new jsonb;
  v_removed jsonb;
  v_revision integer;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;
  SELECT s.value INTO v_setting FROM public.system_settings s WHERE s.key = 'market_download_reminder' FOR UPDATE;
  SELECT s.value INTO v_texts FROM public.system_settings s WHERE s.key = 'member_notification_texts' FOR UPDATE;
  IF v_texts IS NULL THEN
    RAISE EXCEPTION '%: member_notification_texts missing', c_tag;
  END IF;
  SELECT COALESCE(jsonb_object_agg(k.key, k.value), '{}'::jsonb) INTO v_removed
    FROM jsonb_each(v_texts -> 'kinds') k WHERE k.key = ANY (c_kind_keys);
  IF v_setting IS NULL AND v_removed = '{}'::jsonb THEN
    RAISE NOTICE 'B28_REMINDER_OFF: download reminder was not on — nothing to remove';
    RETURN;
  END IF;

  DELETE FROM public.system_settings WHERE key = 'market_download_reminder';
  v_revision := (v_texts ->> 'revision')::integer;
  v_texts_new := v_texts;
  IF v_removed <> '{}'::jsonb THEN
    v_texts_new := jsonb_set(jsonb_set(v_texts, '{kinds}', (v_texts -> 'kinds') - c_kind_keys), '{revision}', to_jsonb(v_revision + 1));
    UPDATE public.system_settings SET value = v_texts_new, updated_at = now() WHERE key = 'member_notification_texts';
  END IF;
  PERFORM public.record_admin_audit(v_actor, 'member_notification_texts_update', 'system_settings', 'member_notification_texts', NULL, NULL,
    '28번 끄기: 다운로드 기한 알림 끄기 — SQL 스크립트 supabase/scripts/20261228_bundle28_periods_off.sql',
    jsonb_build_object('bundle', 'bundle28_reminder_off', 'revision_before', v_revision, 'revision_after', (v_texts_new ->> 'revision')::integer,
                       'changes', COALESCE((SELECT jsonb_agg(jsonb_build_object('path', 'kinds.' || k.key || '.' || f.key, 'before', f.value, 'after', NULL)
                                                             ORDER BY k.key, f.key)
                                              FROM jsonb_each(v_removed) k, jsonb_each(k.value) f), '[]'::jsonb),
                       'reminder_setting_before', v_setting, 'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  IF public.market_download_reminder_days_before() IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key = 'market_download_reminder') THEN
    RAISE EXCEPTION 'VERIFY: market_download_reminder must be gone';
  END IF;
  SELECT s.value INTO v_texts_new FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF (v_texts_new -> 'kinds') ?| c_kind_keys OR public.member_notification_texts_problem(v_texts_new) IS NOT NULL
     OR (v_texts_new -> 'kinds') IS DISTINCT FROM ((v_texts -> 'kinds') - c_kind_keys)
     OR (v_texts_new - 'kinds' - 'revision') IS DISTINCT FROM (v_texts - 'kinds' - 'revision') THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts (the two kinds must be gone, nothing else may change)';
  END IF;
  -- 끈 뒤에는 고를 것이 없다
  IF EXISTS (SELECT 1 FROM public.market_download_reminder_candidates(c_kind_keys, 1)) THEN
    RAISE EXCEPTION 'VERIFY: reminder candidates must be empty after off';
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_off'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_REMINDER_OFF OK: reminder setting removed, kinds removed %', (SELECT count(*) FROM jsonb_object_keys(v_removed));
END;
$bundle28_reminder_off$;$rh_src_reminder_off$);

-- ===== 적용 전 값(적용 뒤와 대조): 자료 동의 지문, 완료 주문의 환불 마감(지금 설정 값으로 센 것) =====
SELECT pg_temp.ctx_set('fp_before', pg_temp.fp(pg_temp.policy()));
SELECT pg_temp.ctx_set('deadlines_before', (SELECT coalesce(md5(string_agg(o.id::text || public.market_refund_deadline(o.created_at, public.market_purchase_refund_days())::text, ',' ORDER BY o.id)), '')
  FROM public.market_purchase_orders o WHERE o.status = 'completed'));

-- ===== 28번 마이그레이션(원본 그대로 — 시간 제한 두 줄만 리허설 값) =====
-- 28번 묶음: 구매 자료 다운로드 기간(보관 일수·받은 뒤 일수)과 환불 기간의 주문 고정(계획 docs/plan-bundle28-download-period.md 3절·7-2·7-3·9절·12-1 — 4판에서 3-5 의 거부 뒤 연장만 고쳤다. 기간 숫자는 이 파일에 없다).
-- 만드는 것:
--   1. 열: market_purchase_orders(refund_period_days·download_hold_days·download_after_days·download_first_at·download_expires_at),
--      market_purchase_notice_acks(download_hold_days·download_after_days). 모두 NULL 허용·기본값 없음(표를 다시 쓰지 않는다). 열은 down 이 지우지 않는다(증빙).
--   2. 기존 주문의 refund_period_days 채우기: 그 주문의 동의 기록이 있으면 기록의 refund_days, 없으면 적용 시점의 설정 값(숫자를 이 파일에 적지 않는다).
--      다운로드 열 네 개는 기존 주문에 채우지 않는다(이미 산 자료는 기한 없음 — 계획 4절).
--   3. 새 함수: 설정 읽기 market_purchase_download_hold_days·market_purchase_download_after_days(내부용),
--      트리거 함수 4개(모두 SECURITY DEFINER — 서비스 키의 쓰기에서 돌고, 그 역할은 market_refund_deadline 을 실행할 수 없다. 계획 3-8),
--      admin_extend_market_download(관리자 [기한 다시 열기], service_role 만).
--   4. 트리거 4개: 주문 BEFORE INSERT(값 채우기), 다운로드 기록 AFTER INSERT(처음 받을 때 찍기), 주문 BEFORE UPDATE(찍힌 값 가드),
--      환불 요청 AFTER UPDATE OF status(환불 없이 끝나면 막혀 있던 시간만큼 기한 연장 — 끝난 날부터 그 주문의 일수로 다시 센 기한보다 이르지 않게. 4판).
--   5. 재정의(서명·권한 그대로, 운영 정의에서 필요한 곳만 바꿈): build_checkout_consent_v2·record_purchase_notice_ack(새 자리표시 둘·요약 줄
--      downloadPeriod·합계 한도 340·두 일수 기록·옛 키 다시 쓰기 막기), market_partial_refund_calc·admin_exception_market_refund·member_refund_deadlines
--      (환불 기간을 주문에 고정된 값으로), replace_admin_permission_grants(권한 이름 purchase.periods.manage).
-- 설정 값은 바꾸지 않는다(두 일수 없음 = 기간 없음, 환불 기간 그대로). 이 파일만 적용한 상태에서는 회원 화면·결제·환불·다운로드가 지금과 같다:
--   새 동의 함수는 지금 저장된 값에 지금과 같은 원문·지문을 내고(VERIFY 가 적용 전·뒤 지문을 대조), 새 주문의 다운로드 열은 NULL, 환불 기간은 동의한 값이다.
-- 순서: 이 묶음은 DB 가 먼저다(새 코드가 주문의 새 열을 읽는다 — 계획 12-4). 이 파일 적용 → 준비 스크립트 → 코드 배포 → (약관 시행 뒤) 시행 스크립트.
-- 함수 지문은 md5(pg_get_functiondef(oid)) — 9~12번과 같은 측정. 사전 값이 다르면 멈춘다(바탕 값이나 이 파일의 새 값만 받는다).
-- 잠금: 주문·동의 기록 표에 ACCESS EXCLUSIVE(열 추가 — 거래 끝까지 읽기도 막음), 다운로드 기록·환불 요청 표에 SHARE ROW EXCLUSIVE(트리거).
--   결제·환불 승인·관리자 구매 고지 저장·권한 저장이 없는 한가한 시간에 짧게 적용하고, 잡지 못하면(lock_timeout 3초) 전체가 취소된다.
-- 다시 적용: down 없이 같은 파일을 다시 실행해도 멈추지 않는다(IF NOT EXISTS·CREATE OR REPLACE, 사전 검사가 이 파일의 새 값도 받는다).
-- 되돌리기: supabase/rollback/20261228100000_market_download_period_down.sql(끄기 스크립트 → 코드 되돌리기 → down 순서, 계획 12-5).
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
-- 잠그는 순서: 환불 요청 → 다운로드 기록 → 동의 기록 → 주문(앱이 잡는 순서와 같게 — 자식 표 다음에 주문)
LOCK TABLE public.market_refund_requests IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;
LOCK TABLE public.market_purchase_notice_acks IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.market_purchase_orders IN ACCESS EXCLUSIVE MODE;

-- 0. 사전 점검과 적용 전 값 적어 두기 ---------------------------------------------------------------------------
DROP TABLE IF EXISTS pg_temp._b28_before;
DROP TABLE IF EXISTS pg_temp._b28_deadlines;
CREATE TEMP TABLE _b28_before (k text PRIMARY KEY, v text) ON COMMIT DROP;
CREATE TEMP TABLE _b28_deadlines (order_id uuid PRIMARY KEY, deadline timestamptz) ON COMMIT DROP;

DO $precheck_market_download_period$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(2026-11-30 운영), 이 파일의 새 값}
  v_changed text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '3fd97051955741db213297804131c1e3', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', '9d2cb23a7aa16e45970525248bcc4435', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'fcead81dd4a7ca09a1da004b69bbd545', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'af93b0e327efbf8ccaaef88994a84785', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', 'ffa91d2e37f149d09e943000d238622b', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', '2aec7f5608ff1245649fce57f2087a17', 'aa41cfbf523fc1a4f93aac37641476a9']
  ];
  -- 그대로여야 함(계획 12-1 의 7. 새 트리거·함수가 부르거나, 28번이 고치지 않기로 한 결제·환불 함수)
  v_same text[][] := ARRAY[
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.evaluate_market_targets(uuid,jsonb)', '56f84c9673e7663b5f14c10d2bf890d9'],
    ARRAY['public.approve_market_refund(uuid,uuid,text,integer)', '5039e98d8060a72f40b93e5f4db00417'],
    ARRAY['public.market_rebuild_order_entitlements(uuid,uuid)', 'b31aa97574df6a44a3be23e83bd10ecd'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_purchase_refund_days()', '5d4030e7bedbace6189cefed80c3d27b'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a'],
    ARRAY['public.build_market_cart_texts(jsonb)', '604251e0a0b5f85b58aaeccb0c593d05'],
    ARRAY['public.record_point_charge_checkout_ack(uuid,uuid,uuid,integer,integer,text)', '4b23fdf6b9c7bcf76e39ee5b7b1a629f'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_md5 text;
  v_has_columns boolean;
  i integer;
BEGIN
  FOR i IN 1 .. array_length(v_changed, 1) LOOP
    IF to_regprocedure(v_changed[i][1]) IS NULL THEN
      RAISE EXCEPTION 'PRECHECK: % missing', v_changed[i][1];
    END IF;
    v_md5 := md5(pg_get_functiondef(to_regprocedure(v_changed[i][1])));
    IF v_md5 IS DISTINCT FROM v_changed[i][2] AND v_md5 IS DISTINCT FROM v_changed[i][3] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_changed[i][1], v_md5;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_same[i][1],
        CASE WHEN to_regprocedure(v_same[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) END;
    END IF;
  END LOOP;
  -- 기존 주문의 환불 기간을 채울 값(설정)이 읽혀야 한다
  IF public.market_purchase_refund_days() IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_purchase_policy.refundDays is not readable';
  END IF;
  IF to_regclass('public.market_checkout_batches') IS NULL OR to_regclass('public.support_tickets') IS NULL
     OR to_regclass('public.admin_permission_grants') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_checkout_batches / support_tickets / admin_permission_grants missing';
  END IF;

  -- 적용 전 값(VERIFY 가 적용 뒤와 대조한다): 자료·충전 동의 지문, 다운로드 열에 값이 있는 행 수, 완료 주문의 환불 마감
  INSERT INTO _b28_before (k, v)
  SELECT 'market_notice_sha256',
         public.build_checkout_consent_v2('market', s.value, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256'
    FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  INSERT INTO _b28_before (k, v)
  SELECT 'point_notice_sha256',
         public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
    FROM public.system_settings s WHERE s.key = 'point_charge_policy';
  v_has_columns := (SELECT count(*) FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
                       AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days', 'download_first_at',
                                           'download_expires_at')) = 5;
  IF v_has_columns THEN
    -- 다시 적용: 열이 이미 있다(28번 함수가 주문의 값으로 세고 있었다)
    EXECUTE $q$INSERT INTO _b28_before (k, v)
               SELECT 'download_rows', count(*)::text FROM public.market_purchase_orders
                WHERE download_hold_days IS NOT NULL OR download_after_days IS NOT NULL OR download_first_at IS NOT NULL
                   OR download_expires_at IS NOT NULL$q$;
    EXECUTE $q$INSERT INTO _b28_deadlines (order_id, deadline)
               SELECT o.id, public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, public.market_purchase_refund_days()))
                 FROM public.market_purchase_orders o WHERE o.status = 'completed'$q$;
  ELSE
    INSERT INTO _b28_before (k, v) VALUES ('download_rows', '0');
    INSERT INTO _b28_deadlines (order_id, deadline)
    SELECT o.id, public.market_refund_deadline(o.created_at, public.market_purchase_refund_days())
      FROM public.market_purchase_orders o WHERE o.status = 'completed';
  END IF;
END;
$precheck_market_download_period$;

-- [28번] 시작 ---------------------------------------------------------------------------------------------------
-- 1. 열과 제약(계획 3-1) ----------------------------------------------------------------------------------------
ALTER TABLE public.market_purchase_orders
  ADD COLUMN IF NOT EXISTS refund_period_days integer,
  ADD COLUMN IF NOT EXISTS download_hold_days integer,
  ADD COLUMN IF NOT EXISTS download_after_days integer,
  ADD COLUMN IF NOT EXISTS download_first_at timestamptz,
  ADD COLUMN IF NOT EXISTS download_expires_at timestamptz;
ALTER TABLE public.market_purchase_notice_acks
  ADD COLUMN IF NOT EXISTS download_hold_days integer,
  ADD COLUMN IF NOT EXISTS download_after_days integer;

DO $add_download_period_checks$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_orders'::regclass
                  AND conname = 'market_purchase_orders_refund_period_days_check') THEN
    ALTER TABLE public.market_purchase_orders
      ADD CONSTRAINT market_purchase_orders_refund_period_days_check
      CHECK (refund_period_days IS NULL OR refund_period_days BETWEEN 1 AND 3650);
  END IF;
  -- 보관 일수·받은 뒤 일수·기한은 셋 다 NULL(기한 없음)이거나 셋 다 값. download_first_at 은 묶지 않는다(끄기 뒤 푼 주문에도 기록으로 남는다).
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_orders'::regclass
                  AND conname = 'market_purchase_orders_download_period_check') THEN
    ALTER TABLE public.market_purchase_orders
      ADD CONSTRAINT market_purchase_orders_download_period_check
      CHECK (num_nonnulls(download_hold_days, download_after_days, download_expires_at) IN (0, 3)
             AND (download_hold_days IS NULL OR download_hold_days BETWEEN 1 AND 3650)
             AND (download_after_days IS NULL OR download_after_days BETWEEN 1 AND 3650));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.market_purchase_notice_acks'::regclass
                  AND conname = 'market_purchase_notice_acks_download_days_check') THEN
    ALTER TABLE public.market_purchase_notice_acks
      ADD CONSTRAINT market_purchase_notice_acks_download_days_check
      CHECK (num_nonnulls(download_hold_days, download_after_days) IN (0, 2)
             AND (download_hold_days IS NULL OR download_hold_days BETWEEN 1 AND 3650)
             AND (download_after_days IS NULL OR download_after_days BETWEEN 1 AND 3650));
  END IF;
END;
$add_download_period_checks$;

COMMENT ON COLUMN public.market_purchase_orders.refund_period_days IS '28번: 그 주문의 환불 기간(일). 구매 때 동의한 값으로 고정(기존 주문은 적용 시점의 값).';
COMMENT ON COLUMN public.market_purchase_orders.download_hold_days IS '28번: 그 주문의 보관 일수(처음 받기 전 기한). NULL 이면 기간 없는 주문.';
COMMENT ON COLUMN public.market_purchase_orders.download_after_days IS '28번: 그 주문의 받은 뒤 일수(처음 받은 뒤 기한). NULL 이면 기간 없는 주문.';
COMMENT ON COLUMN public.market_purchase_orders.download_first_at IS '28번: 이 주문의 자료를 처음 받은 시각(다운로드 기록 트리거가 한 번 찍는다).';
COMMENT ON COLUMN public.market_purchase_orders.download_expires_at IS '28번: 지금 유효한 다운로드 기한. NULL 이면 기한 없음. 처음 받을 때 다시 찍히고 그 뒤에는 늦추기만 한다.';
COMMENT ON COLUMN public.market_purchase_notice_acks.download_hold_days IS '28번: 동의한 글에 채운 보관 일수(기간이 없던 때의 동의는 NULL).';
COMMENT ON COLUMN public.market_purchase_notice_acks.download_after_days IS '28번: 동의한 글에 채운 받은 뒤 일수(기간이 없던 때의 동의는 NULL).';

-- 2. 기존 주문의 환불 기간 채우기(계획 4절·7-2). 가드 트리거를 만들기 전에 한다(다시 적용 때는 빈 행만 — 가드가 NULL → 값은 허용).
--    이 UPDATE 는 updated_at 트리거 때문에 그 주문들의 updated_at 을 적용 시각으로 바꾼다.
UPDATE public.market_purchase_orders o
   SET refund_period_days = COALESCE(
         (SELECT a.refund_days
            FROM public.market_checkout_batches b
            JOIN public.market_purchase_notice_acks a ON a.user_id = b.user_id AND a.idempotency_key = b.idempotency_key
           WHERE b.id = o.checkout_batch_id),
         public.market_purchase_refund_days())
 WHERE o.refund_period_days IS NULL;

-- 3. 새 함수 ----------------------------------------------------------------------------------------------------
-- 3-1. 설정 읽기(market_purchase_refund_days 와 같은 꼴 — 1~3650 정수가 아니거나 없으면 NULL). 내부용이라 실행 권한은 아무에게도 주지 않는다.
CREATE OR REPLACE FUNCTION public.market_purchase_download_hold_days()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_download_hold_days$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'downloadHoldDays') = 'number'
            AND (s.value ->> 'downloadHoldDays')::numeric = trunc((s.value ->> 'downloadHoldDays')::numeric)
            AND (s.value ->> 'downloadHoldDays')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'downloadHoldDays')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_purchase_policy'
$fn_market_purchase_download_hold_days$;

CREATE OR REPLACE FUNCTION public.market_purchase_download_after_days()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_download_after_days$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'downloadAfterDays') = 'number'
            AND (s.value ->> 'downloadAfterDays')::numeric = trunc((s.value ->> 'downloadAfterDays')::numeric)
            AND (s.value ->> 'downloadAfterDays')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'downloadAfterDays')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_purchase_policy'
$fn_market_purchase_download_after_days$;

-- 3-2. 주문이 생길 때 세 숫자와 보관 기한을 채운다(계획 3-2). 결제 함수 checkout_market_selection 은 고치지 않는다.
CREATE OR REPLACE FUNCTION public.market_purchase_orders_fill_periods()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_purchase_orders_fill_periods$
DECLARE
  v_found boolean := false;
  v_refund integer;
  v_hold integer;
  v_after integer;
BEGIN
  -- ① 그 결제의 동의 기록(주문 → 결제 묶음 → 동의 기록)이 있으면 기록의 값을 그대로 쓴다. 다운로드 두 일수가 NULL 이면 NULL(기한 없음)이다.
  --    지금 설정으로 메우지 않는다 — 주문에는 회원이 보고 동의한 숫자가 들어가야 한다(COALESCE(기록의 일수, 지금 설정) 으로 고치면 안 된다).
  IF NEW.checkout_batch_id IS NOT NULL THEN
    SELECT a.refund_days, a.download_hold_days, a.download_after_days INTO v_refund, v_hold, v_after
      FROM public.market_checkout_batches b
      JOIN public.market_purchase_notice_acks a ON a.user_id = b.user_id AND a.idempotency_key = b.idempotency_key
     WHERE b.id = NEW.checkout_batch_id;
    v_found := FOUND;
  END IF;
  -- ② 동의 기록이 없을 때만 그 순간의 설정 값을 쓴다(지금은 결제 route 가 동의 기록을 강제해 쓰일 일이 없다).
  --    주의: 옛 날짜(created_at)로 주문을 만드는 이전·백필 INSERT 가 이 갈래를 타면 기한이 '옛 구매일 + 보관 일수'로 계산돼
  --    만들자마자 다운로드 기간이 끝난 주문이 된다. 그런 INSERT 를 만들 때는 다운로드 세 열을 어떻게 둘지 그 작업에서 따로 정한다.
  IF NOT v_found THEN
    v_refund := public.market_purchase_refund_days();
    v_hold := public.market_purchase_download_hold_days();
    v_after := public.market_purchase_download_after_days();
  END IF;
  -- 두 다운로드 일수 가운데 하나라도 NULL 이면 둘 다 NULL 로 본다(설정이 깨져 하나만 읽혀도 '셋 다 NULL 이거나 셋 다 값' 제약에 걸리지 않게).
  IF v_hold IS NULL OR v_after IS NULL THEN
    v_hold := NULL;
    v_after := NULL;
  END IF;
  NEW.refund_period_days := v_refund;
  NEW.download_hold_days := v_hold;
  NEW.download_after_days := v_after;
  NEW.download_first_at := NULL;
  NEW.download_expires_at := CASE WHEN v_hold IS NOT NULL THEN public.market_refund_deadline(NEW.created_at, v_hold) END;
  RETURN NEW;
END;
$fn_market_purchase_orders_fill_periods$;

-- 3-3. 처음 받을 때 주문에 시각과 '받은 날 + 받은 뒤 일수' 기한을 찍는다(계획 3-3). 이미 받았거나 기간 없는 주문이면 0줄이라 아무 일도 없다.
--    같은 주문의 기록이 거의 동시에 들어오면 뒤쪽은 주문 행 잠금을 기다렸다가 바뀐 행으로 조건을 다시 봐 0줄이 된다.
CREATE OR REPLACE FUNCTION public.market_download_events_mark_first_download()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_events_mark_first_download$
BEGIN
  UPDATE public.market_purchase_orders o
     SET download_first_at = NEW.created_at,
         download_expires_at = public.market_refund_deadline(NEW.created_at, o.download_after_days)
   WHERE o.id = NEW.order_id
     AND o.download_first_at IS NULL
     AND o.download_after_days IS NOT NULL;
  RETURN NULL;
END;
$fn_market_download_events_mark_first_download$;

-- 3-4. 찍힌 값 가드(계획 3-4): '산 뒤에 줄이지 않는다'를 DB 에서도 지킨다. 새 열을 건드리지 않는 UPDATE(상태·환불 누계)는 그대로 통과한다.
CREATE OR REPLACE FUNCTION public.guard_market_purchase_orders_periods()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_guard_market_purchase_orders_periods$
BEGIN
  -- 환불 기간: NULL → 값(채우기)만
  IF NEW.refund_period_days IS DISTINCT FROM OLD.refund_period_days AND OLD.refund_period_days IS NOT NULL THEN
    RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: refund_period_days';
  END IF;
  -- 처음 받은 시각: NULL → 값 한 번
  IF NEW.download_first_at IS DISTINCT FROM OLD.download_first_at AND OLD.download_first_at IS NOT NULL THEN
    RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_first_at';
  END IF;
  -- 두 일수: 그대로 두거나, 기한과 함께 세 열을 NULL 로 푸는 것만(끄기 뒤 대표 승인 UPDATE). 다른 숫자·기간 없는 주문에 값 넣기는 거절
  IF NEW.download_hold_days IS DISTINCT FROM OLD.download_hold_days
     OR NEW.download_after_days IS DISTINCT FROM OLD.download_after_days THEN
    IF NEW.download_hold_days IS NOT NULL OR NEW.download_after_days IS NOT NULL OR NEW.download_expires_at IS NOT NULL THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download days';
    END IF;
    RETURN NEW;
  END IF;
  -- 기한: 처음 받는 같은 UPDATE 에서는 '받은 날 + 받은 뒤 일수' 이상이면 통과(앞당겨져도 규칙상 정상), 그 밖에는 늦추기만
  IF NEW.download_expires_at IS DISTINCT FROM OLD.download_expires_at THEN
    IF OLD.download_expires_at IS NULL OR NEW.download_expires_at IS NULL THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at';
    END IF;
    IF OLD.download_first_at IS NULL AND NEW.download_first_at IS NOT NULL THEN
      IF NEW.download_expires_at < public.market_refund_deadline(NEW.download_first_at, NEW.download_after_days) THEN
        RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at before first download deadline';
      END IF;
    ELSIF NEW.download_expires_at < OLD.download_expires_at THEN
      RAISE EXCEPTION 'MARKET_ORDER_PERIOD_LOCKED: download_expires_at cannot move earlier';
    END IF;
  END IF;
  RETURN NEW;
END;
$fn_guard_market_purchase_orders_periods$;

-- 3-5. 환불 신청이 환불 없이 끝나면(거부·취소·실패) 심사로 막혀 있던 시간만큼 기한을 늦춘다(계획 7-3).
--    새 기한 = 아래 둘 가운데 늦은 쪽. 한 문장 UPDATE 라 그 순간의 주문 행으로 계산한다
--    (처음 받기 찍기와 겹쳐도 옛 기한으로 계산한 값이 덮어쓰지 않는다). 기한 없는 주문·끝난 뒤의 신청·없는 주문은 0줄이라 조용히 끝난다.
--      ⓐ (지금 기한 + (끝난 시각 − 요청 created_at))이 든 한국 날짜의 24:00
--      ⓑ 끝난 날을 기준일로 다시 센 기한: 아직 받지 않은 주문은 그 주문의 보관 일수, 받은 주문은 받은 뒤 일수(4판 — 계획 7-3 '끝난 날부터 다시 세는 바닥').
--         보관 일수와 환불 기간이 같으면 환불 마감과 보관 기한이 같은 시각이라, 마지막 날에 신청해 기한 뒤에 거부된 주문은 ⓐ 만으로는
--         신청할 때 남아 있던 몇 분~몇 시간만 되돌려받는다. ⓑ 가 그 주문에 고정된 일수만큼을 보장한다(직원의 [기한 다시 열기] 한도와 같은 길이).
CREATE OR REPLACE FUNCTION public.market_refund_requests_extend_download()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_refund_requests_extend_download$
BEGIN
  UPDATE public.market_purchase_orders o
     SET download_expires_at = GREATEST(
           ((((o.download_expires_at + GREATEST(now() - NEW.created_at, interval '0')) AT TIME ZONE 'Asia/Seoul')::date + 1)::timestamp
             AT TIME ZONE 'Asia/Seoul'),
           public.market_refund_deadline(now(), CASE WHEN o.download_first_at IS NULL THEN o.download_hold_days ELSE o.download_after_days END))
   WHERE o.id = NEW.order_id
     AND o.status = 'completed'
     AND o.download_expires_at IS NOT NULL
     AND NEW.created_at < o.download_expires_at;
  RETURN NULL;
END;
$fn_market_refund_requests_extend_download$;

-- 3-6. 관리자 [기한 다시 열기](계획 6-3). download_expires_at 만 늦춘다(download_first_at 은 건드리지 않는다).
--    권한 확인은 예외 환불 함수와 같은 방식: 대표이거나 refunds.market 권한 행이 있는 관리자. 직원은 한 번에
--    '오늘 + 그 주문의 받은 뒤 일수'(받지 않은 주문이면 보관 일수)까지, 대표는 오늘부터 3650일까지. 본인 주문은 거절.
--    응답: {ok: true, order_id, expires_before, expires_after, started} | {ok: false, code[, details]}.
CREATE OR REPLACE FUNCTION public.admin_extend_market_download(p_admin_id uuid, p_order_id uuid, p_expected_expires_at timestamp with time zone, p_new_last_day date, p_reason text, p_support_ticket_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_extend_market_download$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_is_owner boolean;
  v_reason text := btrim(COALESCE(p_reason, ''));
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_started boolean;
  v_max_day date;
  v_new timestamptz;
BEGIN
  IF p_admin_id IS NULL OR p_order_id IS NULL OR p_expected_expires_at IS NULL OR p_new_last_day IS NULL
     OR char_length(v_reason) < 5 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
  END IF;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  END IF;
  IF v_order.user_id = p_admin_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'SELF_TARGET');
  END IF;

  SELECT (p.is_admin IS TRUE AND p.admin_role = 'owner') INTO v_is_owner FROM public.profiles p WHERE p.id = p_admin_id;
  v_is_owner := COALESCE(v_is_owner, false);
  IF NOT v_is_owner THEN
    PERFORM 1 FROM public.admin_permission_grants g
      WHERE g.user_id = p_admin_id AND g.permission = 'refunds.market' FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
    END IF;
  END IF;

  IF v_order.status <> 'completed' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_ELIGIBLE', 'details', jsonb_build_object('status', v_order.status));
  END IF;
  -- 기한 없는 주문(시행 전 구매)은 대상이 아니다
  IF v_order.download_expires_at IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NO_DOWNLOAD_PERIOD');
  END IF;
  -- 낙관적 잠금: 화면이 본 기한과 지금 기한이 같을 때만
  IF v_order.download_expires_at IS DISTINCT FROM p_expected_expires_at THEN
    RETURN jsonb_build_object('ok', false, 'code', 'EXPIRES_CHANGED', 'details',
      jsonb_build_object('expires_at', v_order.download_expires_at));
  END IF;
  IF p_support_ticket_id IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM public.support_tickets t WHERE t.id = p_support_ticket_id AND t.user_id = v_order.user_id) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
  END IF;

  -- 새 기한 = 고른 날의 24:00(한국 시간). 지금 기한과 지금 시각보다 뒤여야 한다(늦추기만).
  v_new := ((p_new_last_day + 1)::timestamp AT TIME ZONE 'Asia/Seoul');
  IF NOT (v_new > v_order.download_expires_at AND v_new > now()) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NEW_DAY_INVALID', 'details',
      jsonb_build_object('expires_at', v_order.download_expires_at));
  END IF;
  v_started := v_order.download_first_at IS NOT NULL;
  v_max_day := v_today + CASE WHEN v_is_owner THEN 3650
                              WHEN v_started THEN v_order.download_after_days
                              ELSE v_order.download_hold_days END;
  IF p_new_last_day > v_max_day THEN
    RETURN jsonb_build_object('ok', false, 'code', 'LIMIT_EXCEEDED', 'details', jsonb_build_object('max_last_day', v_max_day));
  END IF;

  UPDATE public.market_purchase_orders SET download_expires_at = v_new WHERE id = v_order.id;
  PERFORM public.record_admin_audit(p_admin_id, 'market_download_extend', 'market_purchase_order', v_order.id::text,
    v_order.user_id, NULL, v_reason,
    jsonb_build_object('order_id', v_order.id, 'expires_before', v_order.download_expires_at, 'expires_after', v_new,
                       'started', v_started, 'reason_length', char_length(v_reason), 'support_ticket_id', p_support_ticket_id),
    NULL);
  RETURN jsonb_build_object('ok', true, 'order_id', v_order.id, 'expires_before', v_order.download_expires_at,
                            'expires_after', v_new, 'started', v_started);
END;
$fn_admin_extend_market_download$;

-- 실행 권한: 설정 읽기·트리거 함수는 아무에게도 주지 않는다(트리거가 도는 데에는 쓰는 역할의 실행 권한이 필요하지 않다 — 계획 3-8).
REVOKE ALL ON FUNCTION public.market_purchase_download_hold_days() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_purchase_download_after_days() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_purchase_orders_fill_periods() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_events_mark_first_download() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.guard_market_purchase_orders_periods() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_refund_requests_extend_download() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_extend_market_download(uuid, uuid, timestamptz, date, text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.admin_extend_market_download(uuid, uuid, timestamptz, date, text, uuid) TO service_role;

-- 4. 트리거 4개(계획 12-1 의 4) -----------------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_market_purchase_orders_fill_periods ON public.market_purchase_orders;
CREATE TRIGGER trg_market_purchase_orders_fill_periods
  BEFORE INSERT ON public.market_purchase_orders
  FOR EACH ROW EXECUTE FUNCTION public.market_purchase_orders_fill_periods();

DROP TRIGGER IF EXISTS guard_market_purchase_orders_periods ON public.market_purchase_orders;
CREATE TRIGGER guard_market_purchase_orders_periods
  BEFORE UPDATE ON public.market_purchase_orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_market_purchase_orders_periods();

DROP TRIGGER IF EXISTS trg_market_download_events_first_download ON public.market_download_events;
CREATE TRIGGER trg_market_download_events_first_download
  AFTER INSERT ON public.market_download_events
  FOR EACH ROW WHEN (NEW.event_target_type = 'subproduct_file' AND NEW.order_id IS NOT NULL)
  EXECUTE FUNCTION public.market_download_events_mark_first_download();

DROP TRIGGER IF EXISTS trg_market_refund_requests_extend_download ON public.market_refund_requests;
CREATE TRIGGER trg_market_refund_requests_extend_download
  AFTER UPDATE OF status ON public.market_refund_requests
  FOR EACH ROW WHEN (OLD.status = 'pending' AND NEW.status IN ('rejected', 'canceled', 'failed') AND NEW.order_id IS NOT NULL)
  EXECUTE FUNCTION public.market_refund_requests_extend_download();

-- 5. 재정의(서명 그대로 — CREATE OR REPLACE 라 실행 권한은 그대로 남는다). 본문은 운영 정의(2026-11-30 pg_get_functiondef)에서 [28번] 표시한 곳만 바꿨다.
-- 5-1. 2판 묶음: 자료에 두 다운로드 일수가 있으면 요약 줄 downloadPeriod(맨 앞, 두 자리표시 필수)·자리표시 {자료보관기간}·{자료다운로드기간},
--      합계 한도 220 → 340, 묶음(details)에 downloadHoldDays·downloadAfterDays(두 일수가 있을 때만 키가 있다). 두 일수가 없으면 28번 전과 같은 결과다.
CREATE OR REPLACE FUNCTION public.build_checkout_consent_v2(p_kind text, p_value jsonb, p_refund_days integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_build_checkout_consent_v2$
DECLARE
  c_years constant text := '1';
  v_days text;
  -- [28번] 시작: 두 다운로드 일수. 채울 글자 v_hold·v_after 는 두 일수가 없으면 자리표시 그대로다(채우지 않음 → 아래 중괄호 검사에 걸려 닫힌다)
  v_hold_numeric numeric;
  v_after_numeric numeric;
  v_hold_days integer;
  v_after_days integer;
  v_hold text := '{자료보관기간}';
  v_after text := '{자료다운로드기간}';
  v_role_ph2 text[];
  -- [28번] 끝
  v_roles text[];
  v_required boolean[];
  v_role_ph text[];
  v_targets text[];
  v_required_targets text[];
  v_summary jsonb;
  v_items jsonb;
  v_item jsonb;
  v_target_json jsonb;
  v_key text;
  v_view text;
  v_link text;
  v_line text;
  v_body text;
  v_total integer := 0;
  v_one_line text[] := '{}';
  v_one_line_max integer[] := '{}';
  v_keys text[] := '{}';
  v_used_targets text[] := '{}';
  v_used_links text[] := '{}';
  v_summary_out jsonb := '[]'::jsonb;
  v_items_out jsonb := '[]'::jsonb;
  v_texts_out jsonb;
  v_lines text[];
  v_footer jsonb;
  v_doc jsonb;
  v_text text;
  v_details jsonb;
  i integer;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('market', 'point_charge') OR p_value IS NULL OR jsonb_typeof(p_value) <> 'object'
     OR p_refund_days IS NULL OR p_refund_days <= 0 THEN
    RETURN NULL;
  END IF;
  v_days := p_refund_days::text;
  IF p_kind = 'market' THEN
    -- [28번] 시작: 두 다운로드 일수(보관·받은 뒤). 둘 다 없음 → 기간 없음, 둘 다 숫자·정수·1~3650 → 값, 그 밖(하나만 있음·틀린 값) → 닫힘.
    --   글자로 바꿀 때는 정수로 바꾼 뒤에 한다(jsonb 7.0 → '7' — TS 와 같은 글자).
    IF (p_value ? 'downloadHoldDays') OR (p_value ? 'downloadAfterDays') THEN
      IF jsonb_typeof(p_value -> 'downloadHoldDays') IS DISTINCT FROM 'number'
         OR jsonb_typeof(p_value -> 'downloadAfterDays') IS DISTINCT FROM 'number' THEN
        RETURN NULL;
      END IF;
      v_hold_numeric := (p_value ->> 'downloadHoldDays')::numeric;
      v_after_numeric := (p_value ->> 'downloadAfterDays')::numeric;
      IF v_hold_numeric <> trunc(v_hold_numeric) OR v_hold_numeric < 1 OR v_hold_numeric > 3650
         OR v_after_numeric <> trunc(v_after_numeric) OR v_after_numeric < 1 OR v_after_numeric > 3650 THEN
        RETURN NULL;
      END IF;
      v_hold_days := v_hold_numeric::integer;
      v_after_days := v_after_numeric::integer;
      v_hold := v_hold_days::text;
      v_after := v_after_days::text;
    END IF;
    IF v_hold_days IS NOT NULL THEN
      -- 두 일수가 있으면 다운로드 기간 줄이 맨 앞·필수이고 두 자리표시가 모두 있어야 한다. 없으면 이 줄은 모르는 키라 거절된다.
      v_roles := ARRAY['downloadPeriod', 'refundPeriod', 'restriction', 'note'];
      v_required := ARRAY[true, true, true, false];
      v_role_ph := ARRAY['{자료보관기간}', '{자료환불기간}', '', ''];
      v_role_ph2 := ARRAY['{자료다운로드기간}', '', '', ''];
    ELSE
      v_roles := ARRAY['refundPeriod', 'restriction', 'note'];
      v_required := ARRAY[true, true, false];
      v_role_ph := ARRAY['{자료환불기간}', '', ''];
      v_role_ph2 := ARRAY['', '', ''];
    END IF;
    -- [28번] 끝
    v_targets := ARRAY['confirmNotice', 'usageScopeNotice', 'downloadPeriodNotice'];
    v_required_targets := ARRAY['confirmNotice'];
  ELSE
    v_roles := ARRAY['refundPeriod', 'restriction', 'validity', 'minor', 'note'];
    v_required := ARRAY[true, true, true, true, false];
    v_role_ph := ARRAY['{충전환불기간}', '', '{충전유효기간}', '', ''];
    v_role_ph2 := ARRAY['', '', '', '', '']; -- [28번]
    v_targets := ARRAY['checkoutItems.product', 'checkoutItems.validity', 'checkoutItems.refund', 'checkoutItems.restriction',
                       'checkoutItems.otherCases', 'minorNotice'];
    v_required_targets := v_targets;
  END IF;

  -- (a) 제목(한 줄 규칙은 아래 (S1) 에서 함께)
  IF jsonb_typeof(p_value -> 'consentTitle') IS DISTINCT FROM 'string' THEN
    RETURN NULL;
  END IF;
  IF strpos(p_value ->> 'consentTitle', '[필수]') > 0 THEN
    RETURN NULL;
  END IF;
  v_one_line := v_one_line || (p_value ->> 'consentTitle');
  v_one_line_max := v_one_line_max || 26;

  -- (b) 요약 줄: 객체, 모르는 키 없음, 역할 순서, 선택 역할은 키가 없을 때만 빠짐
  v_summary := p_value -> 'consentSummary';
  IF jsonb_typeof(v_summary) IS DISTINCT FROM 'object' THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM jsonb_object_keys(v_summary) k WHERE NOT (k = ANY (v_roles))) THEN
    RETURN NULL;
  END IF;
  FOR i IN 1 .. array_length(v_roles, 1) LOOP
    IF NOT (v_summary ? v_roles[i]) THEN
      IF v_required[i] THEN
        RETURN NULL;
      END IF;
      CONTINUE;
    END IF;
    IF jsonb_typeof(v_summary -> v_roles[i]) IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_line := v_summary ->> v_roles[i];
    IF v_role_ph[i] <> '' AND strpos(v_line, v_role_ph[i]) = 0 THEN
      RETURN NULL;
    END IF;
    -- [28번] 둘째 필수 자리표시(다운로드 기간 줄의 {자료다운로드기간})
    IF v_role_ph2[i] <> '' AND strpos(v_line, v_role_ph2[i]) = 0 THEN
      RETURN NULL;
    END IF;
    v_one_line := v_one_line || v_line;
    v_one_line_max := v_one_line_max || 120;
    v_total := v_total + char_length(v_line);
    v_summary_out := v_summary_out || to_jsonb(CASE p_kind
      WHEN 'market' THEN replace(replace(replace(v_line, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
      ELSE replace(replace(v_line, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
  END LOOP;
  IF p_kind = 'market' AND v_total > 340 THEN -- [28번] 220 → 340(다운로드 기간 줄)
    RETURN NULL;
  END IF;

  -- (d)(e) 항목: 1~6개, 정확한 키 모양, key 규칙·중복 없음, textKeys 1~6개·전체 중복 없음·가리킬 수 있는 본문만, link 는 각각 한 번까지
  v_items := p_value -> 'consentItems';
  IF jsonb_typeof(v_items) IS DISTINCT FROM 'array' OR jsonb_array_length(v_items) < 1 OR jsonb_array_length(v_items) > 6 THEN
    RETURN NULL;
  END IF;
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    IF jsonb_typeof(v_item) IS DISTINCT FROM 'object' OR jsonb_typeof(v_item -> 'view') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_view := v_item ->> 'view';
    IF v_view NOT IN ('text', 'link')
       OR (SELECT string_agg(k COLLATE "C", ',' ORDER BY k COLLATE "C") FROM jsonb_object_keys(v_item) k)
          IS DISTINCT FROM (CASE v_view WHEN 'text' THEN 'key,label,textKeys,view' ELSE 'key,label,link,view' END) THEN
      RETURN NULL;
    END IF;
    IF jsonb_typeof(v_item -> 'key') IS DISTINCT FROM 'string' OR jsonb_typeof(v_item -> 'label') IS DISTINCT FROM 'string' THEN
      RETURN NULL;
    END IF;
    v_key := v_item ->> 'key';
    IF v_key !~ '^[a-z][A-Za-z0-9]{0,29}$' OR v_key = ANY (v_keys) THEN
      RETURN NULL;
    END IF;
    v_keys := v_keys || v_key;
    v_one_line := v_one_line || (v_item ->> 'label');
    v_one_line_max := v_one_line_max || 30;
    IF v_view = 'text' THEN
      IF jsonb_typeof(v_item -> 'textKeys') IS DISTINCT FROM 'array'
         OR jsonb_array_length(v_item -> 'textKeys') < 1 OR jsonb_array_length(v_item -> 'textKeys') > 6 THEN
        RETURN NULL;
      END IF;
      v_texts_out := '[]'::jsonb;
      FOR v_target_json IN SELECT t.value FROM jsonb_array_elements(v_item -> 'textKeys') WITH ORDINALITY AS t(value, n) ORDER BY t.n LOOP
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' OR NOT ((v_target_json #>> '{}') = ANY (v_targets))
           OR (v_target_json #>> '{}') = ANY (v_used_targets) THEN
          RETURN NULL;
        END IF;
        v_used_targets := v_used_targets || (v_target_json #>> '{}');
        -- (e) 정해진 잎만 읽는다(일반 경로 풀이 금지)
        v_target_json := CASE v_target_json #>> '{}'
          WHEN 'confirmNotice' THEN p_value -> 'confirmNotice'
          WHEN 'usageScopeNotice' THEN p_value -> 'usageScopeNotice'
          WHEN 'downloadPeriodNotice' THEN p_value -> 'downloadPeriodNotice'
          WHEN 'checkoutItems.product' THEN p_value -> 'checkoutItems' -> 'product'
          WHEN 'checkoutItems.validity' THEN p_value -> 'checkoutItems' -> 'validity'
          WHEN 'checkoutItems.refund' THEN p_value -> 'checkoutItems' -> 'refund'
          WHEN 'checkoutItems.restriction' THEN p_value -> 'checkoutItems' -> 'restriction'
          WHEN 'checkoutItems.otherCases' THEN p_value -> 'checkoutItems' -> 'otherCases'
          WHEN 'minorNotice' THEN p_value -> 'minorNotice'
        END;
        -- (S) 본문: 글자, 비지 않음, 채운 뒤 중괄호 없음(LF 는 허용)
        IF jsonb_typeof(v_target_json) IS DISTINCT FROM 'string' THEN
          RETURN NULL;
        END IF;
        v_body := v_target_json #>> '{}';
        IF v_body !~ '[^ \t\n\r]' THEN
          RETURN NULL;
        END IF;
        IF (CASE p_kind WHEN 'market' THEN replace(replace(replace(v_body, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
            ELSE replace(replace(v_body, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]' THEN
          RETURN NULL;
        END IF;
        v_texts_out := v_texts_out || to_jsonb(CASE p_kind
          WHEN 'market' THEN replace(replace(replace(v_body, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
          ELSE replace(replace(v_body, '{충전환불기간}', v_days), '{충전유효기간}', c_years) END);
      END LOOP;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(replace(replace(v_item ->> 'label', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'text',
        'texts', v_texts_out));
    ELSE
      IF jsonb_typeof(v_item -> 'link') IS DISTINCT FROM 'string' THEN
        RETURN NULL;
      END IF;
      v_link := v_item ->> 'link';
      IF v_link NOT IN ('refundPolicy', 'serviceTerms') OR v_link = ANY (v_used_links) THEN
        RETURN NULL;
      END IF;
      v_used_links := v_used_links || v_link;
      v_items_out := v_items_out || jsonb_build_array(jsonb_build_object(
        'key', v_key,
        'label', CASE p_kind WHEN 'market' THEN replace(replace(replace(v_item ->> 'label', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                 ELSE replace(replace(v_item ->> 'label', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END,
        'view', 'link',
        'link', v_link));
    END IF;
  END LOOP;

  -- (f) 포함: 필수 본문과 두 링크
  IF NOT (v_required_targets <@ v_used_targets) OR NOT (ARRAY['refundPolicy', 'serviceTerms'] <@ v_used_links) THEN
    RETURN NULL;
  END IF;

  -- (S)(S1)(c) 한 줄 칸(제목·요약 줄·항목 이름): 1~최대 글자(채우기 전 코드포인트), 비지 않음, LF 없음, 채운 뒤 중괄호 없음, 숫자·기간 낱말 없음
  FOR i IN 1 .. array_length(v_one_line, 1) LOOP
    v_line := v_one_line[i];
    IF char_length(v_line) < 1 OR char_length(v_line) > v_one_line_max[i]
       OR v_line !~ '[^ \t\n\r]'
       OR strpos(v_line, chr(10)) > 0
       OR (CASE p_kind WHEN 'market' THEN replace(replace(replace(v_line, '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
           ELSE replace(replace(v_line, '{충전환불기간}', ''), '{충전유효기간}', '') END) ~ '[{}]'
       OR v_line ~ '[0-9０-９]'
       OR v_line ~ '([일이삼사오육칠팔구십백]+|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열|스무|서른)[ \t\n]*(일째|일|년|개월|달|주일|주|시간)'
       OR v_line ~ '(하루|이틀|사흘|나흘|열흘|보름|한 해)' THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- (g) 링크 문서가 보여야 함: 원본 객체, enabled 정확히 true, label·content 비지 않은 글자, 사본 하나 이상
  SELECT s.value INTO v_footer FROM public.system_settings s WHERE s.key = 'site_footer_content';
  FOREACH v_link IN ARRAY ARRAY['refundPolicy', 'serviceTerms'] LOOP
    v_doc := v_footer -> 'policyDocuments' -> v_link;
    IF jsonb_typeof(v_doc) IS DISTINCT FROM 'object'
       OR (v_doc -> 'enabled') IS DISTINCT FROM 'true'::jsonb
       OR jsonb_typeof(v_doc -> 'label') IS DISTINCT FROM 'string' OR (v_doc ->> 'label') !~ '[^ \t\n\r]'
       OR jsonb_typeof(v_doc -> 'content') IS DISTINCT FROM 'string' OR (v_doc ->> 'content') !~ '[^ \t\n\r]'
       OR NOT EXISTS (SELECT 1 FROM public.policy_document_snapshots d WHERE d.doc_key = v_link) THEN
      RETURN NULL;
    END IF;
  END LOOP;

  -- 원문(5-1): 제목, 요약 줄, 항목마다 이름 + (본문들 | '링크:' + 키), LF 로 잇는다(끝 LF 없음, trim·정규화 없음)
  v_lines := ARRAY[CASE p_kind WHEN 'market' THEN replace(replace(replace(p_value ->> 'consentTitle', '{자료환불기간}', v_days), '{자료보관기간}', v_hold), '{자료다운로드기간}', v_after)
                   ELSE replace(replace(p_value ->> 'consentTitle', '{충전환불기간}', v_days), '{충전유효기간}', c_years) END];
  v_lines := v_lines || ARRAY(SELECT e.value #>> '{}' FROM jsonb_array_elements(v_summary_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n);
  FOR v_item IN SELECT e.value FROM jsonb_array_elements(v_items_out) WITH ORDINALITY AS e(value, n) ORDER BY e.n LOOP
    v_lines := v_lines || (v_item ->> 'label');
    IF v_item ->> 'view' = 'text' THEN
      v_lines := v_lines || ARRAY(SELECT t.value #>> '{}' FROM jsonb_array_elements(v_item -> 'texts') WITH ORDINALITY AS t(value, n) ORDER BY t.n);
    ELSE
      v_lines := v_lines || ('링크:' || (v_item ->> 'link'));
    END IF;
  END LOOP;
  v_text := array_to_string(v_lines, chr(10));
  v_details := jsonb_build_object(
    'consentFormat', 2,
    'consentTitle', v_lines[1],
    'consentSummary', v_summary_out,
    'consentItems', v_items_out,
    'noticeSha256', encode(sha256(convert_to(v_text, 'UTF8')), 'hex'),
    'refundDays', p_refund_days);
  -- [28번] 두 일수가 있을 때만 묶음에 싣는다(없으면 키도 없다 — 지금 저장된 값의 묶음은 28번 전과 글자 하나 다르지 않다)
  IF v_hold_days IS NOT NULL THEN
    v_details := v_details || jsonb_build_object('downloadHoldDays', v_hold_days, 'downloadAfterDays', v_after_days);
  END IF;
  RETURN jsonb_build_object('text', v_text, 'details', v_details);
END;
$fn_build_checkout_consent_v2$;

-- 5-2. 자료 동의 기록: 두 일수 검사(하나만 있거나 틀리면 NOTICE_POLICY_UNAVAILABLE)·기록, 1판 갈래의 두 자리표시,
--      같은 키·같은 지문 다시 통과 갈래(②)는 그 키의 결제 묶음이 있으면 설정을 읽지 않고 통과, 없으면 기록의 세 숫자가 지금 설정과 같을 때만 통과.
CREATE OR REPLACE FUNCTION public.record_purchase_notice_ack(p_user_id uuid, p_idempotency_key uuid, p_notice_sha256 text, p_cart_texts_sha256 text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_record_purchase_notice_ack$
DECLARE
  v_existing_sha text;
  v_value jsonb;
  v_days_numeric numeric;
  v_days integer;
  v_label text;
  v_notice text;
  v_text text;
  v_sha text;
  v_inserted_id uuid;
  v_details jsonb;
  -- [11번] 시작
  v_existing_format smallint;
  v_existing_cart text;
  v_format smallint;
  v_built jsonb;
  v_cart jsonb;
  v_refund_doc text;
  v_terms_doc text;
  -- [11번] 끝
  -- [28번] 시작
  v_same_key boolean := false;
  v_existing_refund integer;
  v_existing_hold integer;
  v_existing_after integer;
  v_hold_numeric numeric;
  v_after_numeric numeric;
  v_hold integer;
  v_after integer;
  -- [28번] 끝
BEGIN
  -- ① 입력 검사
  IF p_user_id IS NULL OR p_idempotency_key IS NULL OR p_notice_sha256 IS NULL OR p_notice_sha256 !~ '^[0-9a-f]{64}$'
     -- [11번] 시작
     OR (p_cart_texts_sha256 IS NOT NULL AND p_cart_texts_sha256 !~ '^[0-9a-f]{64}$') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_INPUT_INVALID', 'consentFormat', NULL);
    -- [11번] 끝
  END IF;

  -- ② 같은 키로 이미 기록했고 지문이 같으면 그대로 통과(402 뒤 다시 누르기, 503 뒤 재시도)
  -- [11번] 장바구니 문구 지문도 같아야 한다(NULL 끼리도 같음 — 옛 코드의 재시도가 replay 로 끝나게)
  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256',
         a.refund_days, a.download_hold_days, a.download_after_days
    INTO v_existing_sha, v_existing_format, v_existing_cart, v_existing_refund, v_existing_hold, v_existing_after
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF FOUND AND v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    -- [28번] 시작: 이미 끝난 결제의 재시도(그 키의 결제 묶음이 있음)는 지금처럼 설정을 읽지 않고 통과한다(설정이 깨진 날에도 영수증 재조회가 된다).
    --   묶음이 아직 없으면 아래 ③ 에서 지금 설정을 읽은 뒤 ②-2 에서 기록의 세 숫자(환불·보관·받은 뒤)가 지금 설정과 같을 때만 통과시킨다
    --   (시행 전에 만들어 둔 키로 시행 뒤에 옛 조건의 주문을 만드는 길을 막는다 — 계획 9-2·15절 8).
    IF EXISTS (SELECT 1 FROM public.market_checkout_batches b
                WHERE b.user_id = p_user_id AND b.idempotency_key = p_idempotency_key) THEN
      RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
    END IF;
    v_same_key := true;
    -- [28번] 끝
  END IF;

  -- ③ 지금 정책: 판(consentFormat), refundDays 는 숫자·정수·양수
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
  -- [11번] 시작: 판 — 없거나 숫자 1 → 1, 숫자 2 → 2, 그 밖 → 닫힘(consentFormat null)
  v_format := CASE
    WHEN v_value IS NULL OR jsonb_typeof(v_value) <> 'object' THEN NULL
    WHEN NOT (v_value ? 'consentFormat') THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 1 THEN 1
    WHEN jsonb_typeof(v_value -> 'consentFormat') = 'number' AND (v_value ->> 'consentFormat')::numeric = 2 THEN 2
  END;
  IF v_format IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', NULL);
  END IF;
  -- [11번] 끝
  IF jsonb_typeof(v_value -> 'refundDays') IS DISTINCT FROM 'number' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days_numeric := (v_value ->> 'refundDays')::numeric;
  IF v_days_numeric <> trunc(v_days_numeric) OR v_days_numeric <= 0 OR v_days_numeric > 3650 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
  END IF;
  v_days := v_days_numeric::integer;
  -- [28번] 시작: 두 다운로드 일수. 둘 다 없음 → NULL(기간 없음), 둘 다 숫자·정수·1~3650 → 값, 그 밖(하나만 있음·틀린 값) → 구매를 닫는다
  IF (v_value ? 'downloadHoldDays') OR (v_value ? 'downloadAfterDays') THEN
    IF jsonb_typeof(v_value -> 'downloadHoldDays') IS DISTINCT FROM 'number'
       OR jsonb_typeof(v_value -> 'downloadAfterDays') IS DISTINCT FROM 'number' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
    END IF;
    v_hold_numeric := (v_value ->> 'downloadHoldDays')::numeric;
    v_after_numeric := (v_value ->> 'downloadAfterDays')::numeric;
    IF v_hold_numeric <> trunc(v_hold_numeric) OR v_hold_numeric < 1 OR v_hold_numeric > 3650
       OR v_after_numeric <> trunc(v_after_numeric) OR v_after_numeric < 1 OR v_after_numeric > 3650 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', v_format);
    END IF;
    v_hold := v_hold_numeric::integer;
    v_after := v_after_numeric::integer;
  END IF;
  -- ②-2 같은 키·같은 지문인데 결제 묶음이 아직 없는 재시도: 기록의 세 숫자가 지금 설정과 같을 때만 통과(NULL 끼리는 같다).
  --   다르면 아래로 흘려보내 ④ 가 지금 글을 실은 NOTICE_KEY_CONFLICT 를 돌려준다(화면이 새 키로 다시 동의받는다).
  IF v_same_key AND v_existing_refund IS NOT DISTINCT FROM v_days AND v_existing_hold IS NOT DISTINCT FROM v_hold
     AND v_existing_after IS NOT DISTINCT FROM v_after THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;
  -- [28번] 끝
  -- [11번] 시작: 장바구니 문구(판과 관계없음)
  v_cart := public.build_market_cart_texts(v_value);
  IF v_format = 2 THEN
    -- 2판: 묶음(문구·링크 문서 검사 포함)과 두 문서 지문. 사본이 없으면 NULL 로 두지 않고 닫는다.
    v_built := public.build_checkout_consent_v2('market', v_value, v_days);
    SELECT d.content_sha256 INTO v_refund_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'refundPolicy' ORDER BY d.seq DESC LIMIT 1;
    SELECT d.content_sha256 INTO v_terms_doc FROM public.policy_document_snapshots d
     WHERE d.doc_key = 'serviceTerms' ORDER BY d.seq DESC LIMIT 1;
    IF v_built IS NULL OR v_refund_doc IS NULL OR v_terms_doc IS NULL THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 2);
    END IF;
    v_text := v_built ->> 'text';
    v_details := v_built -> 'details';
    v_sha := v_details ->> 'noticeSha256';
  ELSE
  -- [11번] 끝
    -- 1판: 두 문구는 비어 있지 않은 글자(지금 규칙 그대로)
    IF jsonb_typeof(v_value -> 'checkboxLabel') IS DISTINCT FROM 'string'
       OR jsonb_typeof(v_value -> 'confirmNotice') IS DISTINCT FROM 'string' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_label := replace(v_value ->> 'checkboxLabel', '{자료환불기간}', v_days::text);
    v_notice := replace(v_value ->> 'confirmNotice', '{자료환불기간}', v_days::text);
    -- [28번] 시작: 두 일수가 있으면 체크 문구에 두 자리표시가 모두 있어야 하고(1판에서도 본 글 = 기록된 글), 두 글에 채운다
    IF v_hold IS NOT NULL THEN
      IF strpos(v_value ->> 'checkboxLabel', '{자료보관기간}') = 0 OR strpos(v_value ->> 'checkboxLabel', '{자료다운로드기간}') = 0 THEN
        RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
      END IF;
      v_label := replace(replace(v_label, '{자료보관기간}', v_hold::text), '{자료다운로드기간}', v_after::text);
      v_notice := replace(replace(v_notice, '{자료보관기간}', v_hold::text), '{자료다운로드기간}', v_after::text);
    END IF;
    -- [28번] 끝
    IF btrim(v_label) = '' OR btrim(v_notice) = '' THEN
      RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_POLICY_UNAVAILABLE', 'consentFormat', 1);
    END IF;
    v_text := v_label || chr(10) || v_notice;
    v_sha := encode(sha256(convert_to(v_text, 'UTF8')), 'hex');
    v_details := jsonb_build_object('checkboxLabel', v_label, 'confirmNotice', v_notice, 'noticeSha256', v_sha, 'refundDays', v_days,
                                    'consentFormat', 1);
    -- [28번] 두 일수가 있을 때만 싣는다(2판 묶음과 같은 규칙)
    IF v_hold IS NOT NULL THEN
      v_details := v_details || jsonb_build_object('downloadHoldDays', v_hold, 'downloadAfterDays', v_after);
    END IF;
  END IF;

  -- ④ 같은 키를 다른 화면(지문)으로 다시 쓰면 거절 — 화면은 새 키를 만든다
  IF v_existing_sha IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;

  -- ⑤ 화면에 보인 문구가 지금 문구와 다르면 거절
  IF v_sha <> p_notice_sha256 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 시작: 화면에 보인 장바구니 문구가 지금 문구와 다르거나 지금 문구가 규칙 위반이면 기록하지 않고 거절(인자 NULL = 옛 코드는 지금처럼 기록)
  IF p_cart_texts_sha256 IS NOT NULL AND (v_cart IS NULL OR (v_cart ->> 'cartTextsSha256') <> p_cart_texts_sha256) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_CHANGED', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
  END IF;
  -- [11번] 끝

  -- ⑥ 기록
  INSERT INTO public.market_purchase_notice_acks (user_id, idempotency_key, notice_sha256, notice_text, refund_days,
                                                  consent_format, refund_policy_sha256, terms_policy_sha256, consent_details,
                                                  download_hold_days, download_after_days) -- [28번] 두 일수
  VALUES (p_user_id, p_idempotency_key, v_sha, v_text, v_days,
          v_format, CASE WHEN v_format = 2 THEN v_refund_doc END, CASE WHEN v_format = 2 THEN v_terms_doc END,
          CASE WHEN v_format = 2
               THEN jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END,
                                       'consent', v_details - 'noticeSha256' - 'plan')
               ELSE jsonb_build_object('cartTexts', CASE WHEN p_cart_texts_sha256 IS NULL THEN NULL ELSE v_cart END) END,
          v_hold, v_after)
  ON CONFLICT (user_id, idempotency_key) DO NOTHING
  RETURNING id INTO v_inserted_id;
  IF v_inserted_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'replay', false, 'consentFormat', v_format);
  END IF;

  SELECT a.notice_sha256, a.consent_format, a.consent_details -> 'cartTexts' ->> 'cartTextsSha256'
    INTO v_existing_sha, v_existing_format, v_existing_cart
    FROM public.market_purchase_notice_acks a
   WHERE a.user_id = p_user_id AND a.idempotency_key = p_idempotency_key;
  IF v_existing_sha = p_notice_sha256 AND v_existing_cart IS NOT DISTINCT FROM p_cart_texts_sha256 THEN
    RETURN jsonb_build_object('ok', true, 'replay', true, 'consentFormat', v_existing_format);
  END IF;
  RETURN jsonb_build_object('ok', false, 'code', 'NOTICE_KEY_CONFLICT', 'details', v_details, 'cartTexts', v_cart, 'consentFormat', v_format);
END;
$fn_record_purchase_notice_ack$;

-- 5-3. 부분 환불 판정: 환불 기간을 그 주문에 고정된 값으로(계획 7-2).
CREATE OR REPLACE FUNCTION public.market_partial_refund_calc(p_order_id uuid, p_base_time timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_partial_refund_calc$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_days integer;
  v_deadline timestamptz;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
BEGIN
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND OR v_order.status <> 'completed' OR v_order.purchase_type <> 'bundle' THEN
    RETURN jsonb_build_object('code', 'NOT_ELIGIBLE');
  END IF;
  -- [28번] 환불 기간은 그 주문에 고정된 값(구매 때 동의한 값). 값이 빈 주문만 지금 설정으로 센다.
  v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
  IF v_days IS NULL THEN
    RETURN jsonb_build_object('code', 'POLICY_UNAVAILABLE');
  END IF;
  v_deadline := public.market_refund_deadline(v_order.created_at, v_days);
  IF NOT (p_base_time < v_deadline) THEN
    RETURN jsonb_build_object('code', 'REFUND_PERIOD_EXPIRED', 'deadline', v_deadline);
  END IF;
  v_state := public.market_bundle_refund_state(p_order_id);
  IF jsonb_array_length(v_state -> 'composition') = 0 OR (v_state ->> 'list_sum')::integer <= 0 THEN
    RETURN jsonb_build_object('code', 'COMPOSITION_UNKNOWN');
  END IF;
  IF (v_state ->> 'download_count')::integer = 0 AND v_order.refund_committed_credits = 0 THEN
    RETURN jsonb_build_object('code', 'FULL_REFUND_AVAILABLE', 'deadline', v_deadline);
  END IF;
  SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_targets
    FROM jsonb_array_elements(v_state -> 'composition') e
   WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'provided')))
     AND NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
  IF cardinality(v_targets) = 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  v_amount := public.market_bundle_refund_amount(p_order_id, v_targets);
  IF v_amount <= 0 THEN
    RETURN jsonb_build_object('code', 'NOTHING_TO_REFUND', 'deadline', v_deadline, 'provided', v_state -> 'provided');
  END IF;
  RETURN jsonb_build_object('code', 'OK', 'targets', to_jsonb(v_targets), 'amount', v_amount, 'deadline', v_deadline,
                            'provided', v_state -> 'provided', 'state', v_state);
END;
$fn_market_partial_refund_calc$;

-- 5-4. 예외 환불(고객센터 접수 단순 변심의 기간 판정 두 곳): 같은 값.
CREATE OR REPLACE FUNCTION public.admin_exception_market_refund(p_admin_id uuid, p_order_id uuid, p_claim_type text, p_claim_channel text, p_subproduct_ids uuid[], p_expected_credits integer, p_expected_committed integer, p_reason text, p_support_ticket_id uuid, p_ticket_revision_id uuid, p_claim_received_at timestamp with time zone, p_confirmed_refund_credits integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_admin_exception_market_refund$
DECLARE
  v_order public.market_purchase_orders%ROWTYPE;
  v_is_owner boolean;
  v_limits jsonb;
  v_per_request numeric;
  v_base timestamptz;
  v_ticket public.support_tickets%ROWTYPE;
  v_ticket_snapshot jsonb;
  v_state jsonb;
  v_targets uuid[];
  v_amount integer;
  v_calc jsonb;
  v_days integer;
  v_plan jsonb;
  v_request_id uuid;
  v_settle jsonb;
  v_remaining uuid[];
BEGIN
  IF p_claim_type NOT IN ('defect', 'withdrawal') OR NULLIF(btrim(p_reason), '') IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
  END IF;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  END IF;
  IF v_order.user_id = p_admin_id THEN
    RETURN jsonb_build_object('ok', false, 'code', 'SELF_TARGET');
  END IF;
  PERFORM 1 FROM public.profiles WHERE id = v_order.user_id FOR UPDATE;
  SELECT * INTO v_order FROM public.market_purchase_orders WHERE id = p_order_id FOR UPDATE;
  PERFORM 1 FROM public.market_purchase_lines WHERE order_id = v_order.id FOR UPDATE;

  SELECT (p.is_admin IS TRUE AND p.admin_role = 'owner') INTO v_is_owner FROM public.profiles p WHERE p.id = p_admin_id;
  v_is_owner := COALESCE(v_is_owner, false);
  IF NOT v_is_owner THEN
    SELECT g.limits INTO v_limits FROM public.admin_permission_grants g
     WHERE g.user_id = p_admin_id AND g.permission = 'refunds.market' FOR UPDATE;
    IF NOT FOUND THEN
      RETURN jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
    END IF;
  END IF;

  IF v_order.status <> 'completed' OR v_order.refund_committed_credits <> COALESCE(p_expected_committed, -1) THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('committed', v_order.refund_committed_credits, 'status', v_order.status));
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_refund_requests WHERE order_id = v_order.id AND status = 'pending') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'PENDING_REQUEST_EXISTS');
  END IF;
  IF v_order.purchase_type = 'subproduct' AND public.market_order_upgrade_blocker(v_order.id) IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'code', 'UPGRADE_BASE_ORDER');
  END IF;

  -- 접수 시각
  IF p_claim_type = 'withdrawal' THEN
    IF p_claim_channel = 'ticket' THEN
      SELECT * INTO v_ticket FROM public.support_tickets WHERE id = p_support_ticket_id;
      IF NOT FOUND OR v_ticket.user_id <> v_order.user_id THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      IF p_ticket_revision_id IS NOT NULL THEN
        SELECT written_at INTO v_base FROM public.support_ticket_revisions
         WHERE id = p_ticket_revision_id AND ticket_id = v_ticket.id;
        IF NOT FOUND THEN
          RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
        END IF;
      ELSE
        v_base := COALESCE(v_ticket.member_updated_at, v_ticket.created_at);
      END IF;
      IF v_base < v_order.created_at THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TICKET_INVALID');
      END IF;
      SELECT jsonb_build_object(
               'ticket_id', v_ticket.id, 'created_at', v_ticket.created_at, 'member_updated_at', v_ticket.member_updated_at,
               'subject', v_ticket.subject, 'message', v_ticket.message, 'category_id', v_ticket.category_id,
               'revisions', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', r.id, 'subject', r.subject, 'message', r.message,
                                                                       'category_id', r.category_id, 'written_at', r.written_at)
                                                    ORDER BY r.written_at)
                                        FROM public.support_ticket_revisions r WHERE r.ticket_id = v_ticket.id), '[]'::jsonb))
        INTO v_ticket_snapshot;
    ELSIF p_claim_channel IN ('email', 'phone') THEN
      IF NOT v_is_owner THEN
        RETURN jsonb_build_object('ok', false, 'code', 'OWNER_ONLY');
      END IF;
      IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
        RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
      END IF;
      v_base := p_claim_received_at;
    ELSE
      RETURN jsonb_build_object('ok', false, 'code', 'INPUT_INVALID');
    END IF;
    -- TARGET_CHANGED 로 거부된 앞 부분 신청이 더 이르면 그 시각
    v_base := LEAST(v_base, COALESCE((SELECT min(COALESCE(r.claim_received_at, r.created_at)) FROM public.market_refund_requests r
                                       WHERE r.order_id = v_order.id AND r.status = 'rejected' AND r.reject_code = 'TARGET_CHANGED'), v_base));
  ELSE
    IF p_claim_received_at IS NULL OR p_claim_received_at < v_order.created_at OR p_claim_received_at > now() THEN
      RETURN jsonb_build_object('ok', false, 'code', 'CLAIM_TIME_INVALID');
    END IF;
    v_base := p_claim_received_at;
  END IF;

  -- 대상·금액
  IF v_order.purchase_type = 'subproduct' THEN
    IF p_claim_type = 'withdrawal' THEN
      -- [28번] 환불 기간은 그 주문에 고정된 값(값이 빈 주문만 지금 설정)
      v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
      IF v_days IS NULL THEN
        RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
      END IF;
      IF EXISTS (SELECT 1 FROM public.market_download_events WHERE order_id = v_order.id) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'ALREADY_DOWNLOADED');
      END IF;
      IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
      END IF;
    END IF;
    v_targets := NULL;
    v_amount := v_order.charged_credits - v_order.refund_committed_credits;
  ELSE
    v_state := public.market_bundle_refund_state(v_order.id);
    IF jsonb_array_length(v_state -> 'composition') = 0 THEN
      RETURN jsonb_build_object('ok', false, 'code', 'COMPOSITION_UNKNOWN');
    END IF;
    SELECT COALESCE(array_agg((e ->> 'subproduct_id')::uuid), '{}') INTO v_remaining
      FROM jsonb_array_elements(v_state -> 'composition') e
     WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded')));
    IF p_claim_type = 'withdrawal' THEN
      IF (v_state ->> 'download_count')::integer = 0 THEN
        -- [28번] 환불 기간은 그 주문에 고정된 값(값이 빈 주문만 지금 설정)
        v_days := COALESCE(v_order.refund_period_days, public.market_purchase_refund_days());
        IF v_days IS NULL THEN
          RETURN jsonb_build_object('ok', false, 'code', 'POLICY_UNAVAILABLE');
        END IF;
        IF NOT (v_base < public.market_refund_deadline(v_order.created_at, v_days)) THEN
          RETURN jsonb_build_object('ok', false, 'code', 'REFUND_PERIOD_EXPIRED');
        END IF;
        v_targets := v_remaining;
      ELSE
        v_calc := public.market_partial_refund_calc(v_order.id, v_base);
        IF v_calc ->> 'code' <> 'OK' THEN
          RETURN jsonb_build_object('ok', false, 'code', v_calc ->> 'code', 'details', v_calc - 'state');
        END IF;
        v_targets := ARRAY(SELECT jsonb_array_elements_text(v_calc -> 'targets'))::uuid[];
      END IF;
    ELSE
      IF p_subproduct_ids IS NULL OR cardinality(p_subproduct_ids) = 0 OR NOT (p_subproduct_ids <@ v_remaining) THEN
        RETURN jsonb_build_object('ok', false, 'code', 'TARGET_INVALID');
      END IF;
      v_targets := p_subproduct_ids;
    END IF;
    v_amount := public.market_bundle_refund_amount(v_order.id, v_targets);
  END IF;

  IF v_amount IS NULL OR v_amount <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NOTHING_TO_REFUND');
  END IF;
  IF p_expected_credits IS DISTINCT FROM v_amount THEN
    RETURN jsonb_build_object('ok', false, 'code', 'AMOUNT_CHANGED', 'details',
      jsonb_build_object('amount', v_amount, 'targets', to_jsonb(v_targets), 'committed', v_order.refund_committed_credits));
  END IF;
  IF p_claim_type = 'defect' AND NOT v_is_owner THEN
    v_per_request := CASE WHEN jsonb_typeof(v_limits -> 'per_request') = 'number' THEN (v_limits ->> 'per_request')::numeric END;
    IF v_per_request IS NULL OR v_order.refund_committed_credits + v_amount > v_per_request THEN
      RETURN jsonb_build_object('ok', false, 'code', 'ADMIN_LIMIT_EXCEEDED');
    END IF;
  END IF;

  v_plan := public.market_refund_allocate(v_order.id, v_amount);
  IF v_plan ->> 'code' NOT IN ('OK', 'NEEDS_OWNER') THEN
    RETURN jsonb_build_object('ok', false, 'code', 'TARGET_CHANGED');
  END IF;
  IF v_plan ->> 'code' = 'OK' AND (v_plan ->> 'unrecovered')::integer > 0
     AND p_confirmed_refund_credits IS DISTINCT FROM (v_plan ->> 'restorable')::integer THEN
    RETURN jsonb_build_object('ok', false, 'code', 'MARKET_REFUND_SHORTFALL', 'details', v_plan);
  END IF;

  INSERT INTO public.market_refund_requests (
    workspace_subject, user_id, item_id, target_kind, order_id, requested_refund_credits, status, reason,
    eligibility_snapshot, refund_kind, refund_subproduct_ids, requested_by, support_ticket_id, claim_received_at,
    claim_type, claim_channel)
  VALUES (v_order.workspace_subject, v_order.user_id, v_order.item_id, 'v2_order', v_order.id, v_amount,
          CASE WHEN v_plan ->> 'code' = 'NEEDS_OWNER' THEN 'pending' ELSE 'approved' END, btrim(p_reason),
          jsonb_build_object('kind', 'exception', 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                             'base_time', v_base, 'targets', to_jsonb(v_targets), 'state', v_state, 'calc', v_calc,
                             'ticket', v_ticket_snapshot, 'judged_at', now()),
          'exception', v_targets, p_admin_id, p_support_ticket_id, v_base, p_claim_type, p_claim_channel)
  RETURNING id INTO v_request_id;

  IF v_plan ->> 'code' = 'NEEDS_OWNER' THEN
    RETURN jsonb_build_object('ok', false, 'code', 'NEEDS_OWNER', 'request_id', v_request_id, 'details', v_plan);
  END IF;

  v_settle := public.market_refund_settle(v_request_id, p_admin_id, v_plan, btrim(p_reason));
  IF v_order.purchase_type = 'subproduct' THEN
    UPDATE public.market_entitlements SET status = 'refunded' WHERE source_order_id = v_order.id AND status = 'active';
  END IF;
  PERFORM public.market_rebuild_order_entitlements(v_order.user_id, v_order.item_id);
  PERFORM public.record_admin_audit(p_admin_id, 'market_refund_exception', 'market_refund_request', v_request_id::text,
    v_order.user_id, (v_settle ->> 'restored')::integer + (v_settle ->> 'reissued')::integer, btrim(p_reason),
    jsonb_build_object('order_id', v_order.id, 'claim_type', p_claim_type, 'claim_channel', p_claim_channel,
                       'requested', v_amount, 'targets', to_jsonb(v_targets), 'unrecovered', (v_settle ->> 'unrecovered')::integer),
    NULL);
  RETURN jsonb_build_object('ok', true, 'request_id', v_request_id, 'amount', v_amount,
                            'new_balance', (v_settle ->> 'new_balance')::integer, 'shortfall', (v_settle ->> 'unrecovered')::integer);
END;
$fn_admin_exception_market_refund$;

-- 5-5. 정지 안내의 자료 환불 마감: 주문마다 그 주문의 값.
CREATE OR REPLACE FUNCTION public.member_refund_deadlines(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_refund_deadlines$
DECLARE
  v_facts jsonb;
  v_expiry timestamptz;
  v_charge timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_material timestamptz;
BEGIN
  v_facts := public.member_withdrawal_facts(p_user_id, true);
  IF v_facts IS NULL OR (v_facts ->> 'exists') IS DISTINCT FROM 'true' THEN
    RETURN NULL;
  END IF;
  SELECT min((b.e ->> 'expires_at')::timestamptz) INTO v_expiry
    FROM jsonb_array_elements(v_facts -> 'balance' -> 'breakdown') AS b(e)
   WHERE (b.e ->> 'paid')::boolean AND (b.e ->> 'forfeited')::integer > 0;
  SELECT min((x.e ->> 'refundable_until')::timestamptz) INTO v_charge
    FROM public.credit_sources s,
         LATERAL (SELECT public.get_point_charge_refund_eligibility(p_user_id, s.id) AS e) x
   WHERE s.user_id = p_user_id AND s.source_category = 'plan_purchase' AND s.remaining_credits > 0
     AND (x.e -> 'allowed') = 'true'::jsonb;
  -- [28번] 주문마다 그 주문에 고정된 환불 기간으로 센다. 값이 빈 주문만 지금 설정(v_days)이고, 둘 다 없으면 마감이 NULL 이라 빠진다.
  SELECT min(public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, v_days))) INTO v_material
    FROM public.market_purchase_orders o
   WHERE o.user_id = p_user_id AND o.status = 'completed'
     AND (o.purchase_type = 'bundle'
          OR (COALESCE(o.refund_committed_credits, 0) = 0
              AND NOT EXISTS (SELECT 1 FROM public.market_download_events d WHERE d.order_id = o.id)
              AND NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status IN ('pending', 'approved'))))
     AND public.market_refund_deadline(o.created_at, COALESCE(o.refund_period_days, v_days)) > now();
  RETURN jsonb_build_object(
    'paidBalance', COALESCE((v_facts -> 'balance' ->> 'forfeitPaid')::integer, 0),
    'earliestCreditExpiry', v_expiry,
    'chargeRefundUntil', v_charge,
    'materialRefundUntil', v_material);
END;
$fn_member_refund_deadlines$;

-- 5-6. 권한 교체 함수: 20261214100000 정의 그대로, 권한 이름 목록에 purchase.periods.manage 만 더했다(계획 2-3).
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
-- [28번] 끝 -----------------------------------------------------------------------------------------------------

-- 7. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_market_download_period$
DECLARE
  -- 다시 정의한 함수 6개와 새 함수 7개의 지문(이 파일의 정의)
  v_md5 text[][] := ARRAY[
    ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)', '39a609ab44586188b0e186c5550b8e0d'],
    ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)', 'b6d100f31176c311894f67e9723bb5ae'],
    ARRAY['public.market_partial_refund_calc(uuid,timestamp with time zone)', 'bc786a5ce571133ca4f1cdb637886c33'],
    ARRAY['public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)', 'd11cc959b49136400d3df01f1393a276'],
    ARRAY['public.member_refund_deadlines(uuid)', '078ef8d2158d289dfa1ec333044c64f0'],
    ARRAY['public.replace_admin_permission_grants(uuid,uuid,jsonb)', 'aa41cfbf523fc1a4f93aac37641476a9'],
    ARRAY['public.market_purchase_download_hold_days()', '1f0983b54b16c9260a01ca64cb03acc1'],
    ARRAY['public.market_purchase_download_after_days()', 'add18887ee57d9aa610032aecd2974b4'],
    ARRAY['public.market_purchase_orders_fill_periods()', 'f25939bf34ae077fae2d08b17d71675c'],
    ARRAY['public.market_download_events_mark_first_download()', '8c0591f9890503a9e6b423d5357d5b2f'],
    ARRAY['public.guard_market_purchase_orders_periods()', 'ec41455f2e10ae7c75487d9c20599626'],
    ARRAY['public.market_refund_requests_extend_download()', '6691b3af797aca9c2fc61fd80fba9a9f'],
    ARRAY['public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)', 'cd4bd6ce1a944a630fed6ee10cf6db37']
  ];
  -- 그대로여야 할 함수(사전 점검과 같은 목록)
  v_same text[][] := ARRAY[
    ARRAY['public.checkout_market_selection(uuid,text,uuid,jsonb,uuid)', '0cda5ff7689d998cc6cf2fd213b0004d'],
    ARRAY['public.evaluate_market_targets(uuid,jsonb)', '56f84c9673e7663b5f14c10d2bf890d9'],
    ARRAY['public.approve_market_refund(uuid,uuid,text,integer)', '5039e98d8060a72f40b93e5f4db00417'],
    ARRAY['public.market_rebuild_order_entitlements(uuid,uuid)', 'b31aa97574df6a44a3be23e83bd10ecd'],
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_purchase_refund_days()', '5d4030e7bedbace6189cefed80c3d27b'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a'],
    ARRAY['public.build_market_cart_texts(jsonb)', '604251e0a0b5f85b58aaeccb0c593d05'],
    ARRAY['public.record_point_charge_checkout_ack(uuid,uuid,uuid,integer,integer,text)', '4b23fdf6b9c7bcf76e39ee5b7b1a629f'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  -- 트리거: {표, 이름, 함수, tgtype(행 1 + BEFORE 2 + INSERT 4 + UPDATE 16)}
  v_triggers text[][] := ARRAY[
    ARRAY['public.market_purchase_orders', 'trg_market_purchase_orders_fill_periods', 'public.market_purchase_orders_fill_periods()', '7'],
    ARRAY['public.market_purchase_orders', 'guard_market_purchase_orders_periods', 'public.guard_market_purchase_orders_periods()', '19'],
    ARRAY['public.market_download_events', 'trg_market_download_events_first_download', 'public.market_download_events_mark_first_download()', '5'],
    ARRAY['public.market_refund_requests', 'trg_market_refund_requests_extend_download', 'public.market_refund_requests_extend_download()', '17']
  ];
  v_fn text;
  v_def text;
  i integer;
BEGIN
  -- 열 7개와 제약 3개
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public'
         AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                          'download_first_at', 'download_expires_at'))
           OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) <> 7 THEN
    RAISE EXCEPTION 'VERIFY: columns';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
              WHERE table_schema = 'public'
                AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days',
                                                                                 'download_first_at', 'download_expires_at'))
                  OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))
                AND (is_nullable <> 'YES' OR column_default IS NOT NULL)) THEN
    RAISE EXCEPTION 'VERIFY: new columns must be nullable without default';
  END IF;
  IF (SELECT count(*) FROM pg_constraint c
       WHERE c.contype = 'c' AND c.convalidated
         AND ((c.conrelid = 'public.market_purchase_orders'::regclass
               AND c.conname IN ('market_purchase_orders_refund_period_days_check', 'market_purchase_orders_download_period_check'))
           OR (c.conrelid = 'public.market_purchase_notice_acks'::regclass
               AND c.conname = 'market_purchase_notice_acks_download_days_check'))) <> 3 THEN
    RAISE EXCEPTION 'VERIFY: check constraints';
  END IF;

  -- 트리거 4개: 켜져 있고, 표·때(행 단위 BEFORE/AFTER, INSERT/UPDATE)·함수가 이 파일과 같다
  FOR i IN 1 .. array_length(v_triggers, 1) LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_trigger t
                    WHERE t.tgrelid = v_triggers[i][1]::regclass AND t.tgname = v_triggers[i][2] AND NOT t.tgisinternal
                      AND t.tgenabled = 'O' AND t.tgfoid = to_regprocedure(v_triggers[i][3]) AND t.tgtype = v_triggers[i][4]::smallint) THEN
      RAISE EXCEPTION 'VERIFY: trigger %', v_triggers[i][2];
    END IF;
  END LOOP;
  -- 조건(WHEN)과 대상 열: 다운로드 기록은 유료 파일 기록만, 환불 요청은 status 가 바뀔 때 pending 에서 환불 없이 끝난 경우만
  SELECT pg_get_triggerdef(t.oid) INTO v_def FROM pg_trigger t
   WHERE t.tgrelid = 'public.market_download_events'::regclass AND t.tgname = 'trg_market_download_events_first_download';
  IF v_def NOT LIKE '%WHEN (%event_target_type = ''subproduct_file''%order_id IS NOT NULL%' THEN
    RAISE EXCEPTION 'VERIFY: first download trigger condition (%)', v_def;
  END IF;
  SELECT pg_get_triggerdef(t.oid) INTO v_def FROM pg_trigger t
   WHERE t.tgrelid = 'public.market_refund_requests'::regclass AND t.tgname = 'trg_market_refund_requests_extend_download';
  IF v_def NOT LIKE '%AFTER UPDATE OF status ON%WHEN (%status = ''pending''%''rejected''%''canceled''%''failed''%order_id IS NOT NULL%' THEN
    RAISE EXCEPTION 'VERIFY: refund request trigger condition (%)', v_def;
  END IF;

  -- 권한·DEFINER(함수 이름별): 트리거 함수 4개는 SECURITY DEFINER + search_path 고정, 실행 권한은 아무에게도 없다
  FOREACH v_fn IN ARRAY ARRAY['public.market_purchase_orders_fill_periods()', 'public.market_download_events_mark_first_download()',
                              'public.guard_market_purchase_orders_periods()', 'public.market_refund_requests_extend_download()'] LOOP
    IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
       OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig)) THEN
      RAISE EXCEPTION 'VERIFY: % must be SECURITY DEFINER with fixed search_path', v_fn;
    END IF;
    IF has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must not be executable by PUBLIC or API roles', v_fn;
    END IF;
  END LOOP;
  -- 기한 다시 열기: SECURITY DEFINER + search_path 고정, service_role 만
  v_fn := 'public.admin_extend_market_download(uuid,uuid,timestamp with time zone,date,text,uuid)';
  IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
     OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
     OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
     OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                 AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
    RAISE EXCEPTION 'VERIFY: admin_extend_market_download must be SECURITY DEFINER, service_role only';
  END IF;
  -- 설정 읽기 두 함수: 내부용(search_path 고정, API 역할 실행 권한 없음)
  FOREACH v_fn IN ARRAY ARRAY['public.market_purchase_download_hold_days()', 'public.market_purchase_download_after_days()'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be internal with fixed search_path', v_fn;
    END IF;
  END LOOP;
  -- 다시 정의한 함수의 실행 권한은 그대로: 동의·예외 환불·정지 마감·권한 교체는 service_role 만, 묶음·부분 환불 판정은 내부용
  FOREACH v_fn IN ARRAY ARRAY['public.record_purchase_notice_ack(uuid,uuid,text,text)',
                              'public.admin_exception_market_refund(uuid,uuid,text,text,uuid[],integer,integer,text,uuid,uuid,timestamp with time zone,integer)',
                              'public.member_refund_deadlines(uuid)', 'public.replace_admin_permission_grants(uuid,uuid,jsonb)'] LOOP
    IF NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
       OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE THEN
      RAISE EXCEPTION 'VERIFY: % EXECUTE must be service_role only (SECURITY DEFINER)', v_fn;
    END IF;
  END LOOP;
  FOREACH v_fn IN ARRAY ARRAY['public.build_checkout_consent_v2(text,jsonb,integer)',
                              'public.market_partial_refund_calc(uuid,timestamp with time zone)'] LOOP
    IF has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE') THEN
      RAISE EXCEPTION 'VERIFY: % must stay internal', v_fn;
    END IF;
  END LOOP;

  -- 함수 지문: 새 값 13개, 그대로 10개
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_md5[i][1],
        CASE WHEN to_regprocedure(v_md5[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) END;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % changed', v_same[i][1];
    END IF;
  END LOOP;

  -- 자료·충전 두 정책의 동의 지문이 적용 전과 같다(새 함수는 지금 저장된 값에 지금과 같은 원문을 낸다)
  IF (SELECT public.build_checkout_consent_v2('market', s.value, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'market_purchase_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'market_notice_sha256') THEN
    RAISE EXCEPTION 'VERIFY: market consent fingerprint changed';
  END IF;
  IF (SELECT public.build_checkout_consent_v2('point_charge', s.value, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256'
        FROM public.system_settings s WHERE s.key = 'point_charge_policy')
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'point_notice_sha256') THEN
    RAISE EXCEPTION 'VERIFY: point charge consent fingerprint changed';
  END IF;

  -- 이번 적용이 기존 행의 다운로드 열을 채우지 않았다(값이 있는 행 수가 적용 전과 같다 — '모든 행이 NULL'로 보면 시행 뒤 다시 적용에서 멈춘다)
  IF (SELECT count(*)::text FROM public.market_purchase_orders
       WHERE download_hold_days IS NOT NULL OR download_after_days IS NOT NULL OR download_first_at IS NOT NULL
          OR download_expires_at IS NOT NULL)
     IS DISTINCT FROM (SELECT b.v FROM _b28_before b WHERE b.k = 'download_rows') THEN
    RAISE EXCEPTION 'VERIFY: download columns were filled on existing orders';
  END IF;
  -- 환불 기간이 빈 주문 0건
  IF EXISTS (SELECT 1 FROM public.market_purchase_orders WHERE refund_period_days IS NULL) THEN
    RAISE EXCEPTION 'VERIFY: orders without refund_period_days';
  END IF;
  -- 모든 완료 주문의 환불 마감이 적용 전(그때 판정이 쓰던 값)과 적용 뒤(주문의 값) 같다
  IF EXISTS (SELECT 1 FROM public.market_purchase_orders o
              LEFT JOIN _b28_deadlines d ON d.order_id = o.id
              WHERE o.status = 'completed'
                AND public.market_refund_deadline(o.created_at, o.refund_period_days) IS DISTINCT FROM d.deadline) THEN
    RAISE EXCEPTION 'VERIFY: refund deadline changed for a completed order';
  END IF;
  -- 설정 값은 건드리지 않았다(환불 기간이 읽힌다)
  IF public.market_purchase_refund_days() IS NULL THEN
    RAISE EXCEPTION 'VERIFY: refundDays not readable';
  END IF;
END;
$verify_market_download_period$;

NOTIFY pgrst, 'reload schema';

-- ===== 알림 틀 마이그레이션(20261228101000 — 원본 그대로, 시간 제한 두 줄만 리허설 값) =====
-- 28번 묶음(기한 하루 전 알림): 다운로드 기한이 끝나기 전에 사이트 알림을 한 번 보내는 틀(계획 docs/plan-bundle28-download-period.md 11절·3-1·12-1).
-- 대표 결정(2026-11-30): "하루전에 알람을 줘", "이미 파일을 다 받았다면 알림은 없어도 돼". 며칠 전인지·알림 글·실행 시각은 이 파일에 없다(데이터).
-- 만드는 것:
--   1. 열: market_purchase_orders.download_reminded_expires_at — 알림을 보낸(잡은) 기한. 지금 기한(download_expires_at)과 다르면 아직 알리지 않은 기한이다.
--      기한이 바뀌면(처음 받기·관리자 [기한 다시 열기]·환불 거부 뒤 연장) 두 값이 달라져 새 기한에 대해 다시 한 번 알린다. NULL 허용·기본값 없음.
--      28번의 가드 트리거(guard_market_purchase_orders_periods)는 이 열을 보지 않는다(VERIFY 가 확인).
--   2. 새 함수 5개:
--      market_download_reminder_days_before()            — 설정 system_settings 'market_download_reminder' 의 daysBefore(1~3650 정수, 없거나 틀리면 NULL = 보내지 않음). 내부용.
--      market_download_order_has_unreceived(uuid)        — 그 주문에 아직 받지 않은 자료가 남았는가. 환불 판정의 '받은 자료' 규칙을 그대로 쓴다(새 규칙 없음). 내부용.
--      market_download_reminder_candidates(text[], int)  — 알릴 주문 고르기(읽기만). service_role 만.
--      claim_market_download_reminders(uuid[], text, timestamptz)   — 고른 주문을 '이 기한은 알렸다'로 잡는다(한 문장 UPDATE — 두 실행이 겹쳐도 한쪽만 잡는다). service_role 만.
--      release_market_download_reminders(uuid[], timestamptz)       — 보내지 못했을 때 잡은 것을 푼다(다음 실행이 다시 고른다). service_role 만.
--   3. 재정의: member_notification_texts_problem(16번) — 종류 목록 끝에 marketDownloadHoldExpiring·marketDownloadAfterExpiring 을 더하고,
--      이 두 종류는 값에 없어도 되게 했다(src/lib/member-notifications.ts 와 같은 목록·순서 — 계약 시험이 대조).
-- 이 파일만 적용한 상태에서는 아무것도 보내지 않는다: 설정 행도, 알림 종류 글도, 예약 실행도 없다. 지금 저장된 알림 문구 값(종류 12개)은 그대로 통과한다(VERIFY).
-- 순서: 20261228100000(28번 본 마이그레이션) 적용 뒤에 이 파일 → 코드 배포 → 20261228110000(예약 실행) → 시행 스크립트(설정 행·알림 글을 함께 넣는다).
--   옛 코드(28번 전)는 알림 문구 값에 종류 키가 더 있으면 문구 전체를 읽지 못한다. 그래서 두 종류의 글은 이 파일이 아니라 시행 스크립트가 넣는다.
-- 함수 지문은 md5(pg_get_functiondef(oid)). 사전 값이 다르면 멈춘다(바탕 값이나 이 파일의 새 값만 받는다).
-- 잠금: 주문 표에 ACCESS EXCLUSIVE(열 추가 — 메타데이터만 바뀐다). 본 마이그레이션과 같은 한가한 시간에 잇달아 적용한다.
-- 다시 적용: down 없이 다시 실행해도 멈추지 않는다. 되돌리기: supabase/rollback/20261228101000_market_download_reminder_down.sql.
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '8s';
LOCK TABLE public.market_purchase_orders IN ACCESS EXCLUSIVE MODE;

-- 0. 사전 점검 ---------------------------------------------------------------------------------------------------
DO $precheck_market_download_reminder$
DECLARE
  -- 바꾸는 함수: {서명, 바탕 값(16번 — 2026-11-30 운영), 이 파일의 새 값}
  v_changed text[] := ARRAY['public.member_notification_texts_problem(jsonb)', 'a4da56aadb20f668d99e5bf3121ad0e1', 'c310527f7d137dbb2117ac49f897d547'];
  -- 그대로여야 함(새 함수가 부른다)
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a']
  ];
  v_md5 text;
  v_value jsonb;
  i integer;
BEGIN
  IF to_regprocedure(v_changed[1]) IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: % missing (bundle 16 not applied)', v_changed[1];
  END IF;
  v_md5 := md5(pg_get_functiondef(to_regprocedure(v_changed[1])));
  IF v_md5 IS DISTINCT FROM v_changed[2] AND v_md5 IS DISTINCT FROM v_changed[3] THEN
    RAISE EXCEPTION 'PRECHECK: % changed (%)', v_changed[1], v_md5;
  END IF;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'PRECHECK: % changed (%)', v_same[i][1],
        CASE WHEN to_regprocedure(v_same[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) END;
    END IF;
  END LOOP;
  -- 28번 본 마이그레이션이 먼저다(주문의 기한 열을 읽는다)
  IF (SELECT count(*) FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
         AND column_name IN ('download_hold_days', 'download_after_days', 'download_first_at', 'download_expires_at')) <> 4 THEN
    RAISE EXCEPTION 'PRECHECK: apply 20261228100000_market_download_period.sql first';
  END IF;
  -- 가드 트리거 함수도 있어야 한다(본 마이그레이션의 down 은 열을 남기고 함수만 지운다 — 그 상태에서 이 파일만 다시 적용하면 여기서 멈춘다)
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: public.guard_market_purchase_orders_periods() missing — apply 20261228100000_market_download_period.sql first';
  END IF;
  IF to_regclass('public.market_entitlements') IS NULL OR to_regclass('public.market_refund_requests') IS NULL
     OR to_regclass('public.market_download_events') IS NULL THEN
    RAISE EXCEPTION 'PRECHECK: market_entitlements / market_refund_requests / market_download_events missing';
  END IF;
  -- 지금 저장된 알림 문구 값이 지금 검사를 통과해야 한다(다시 정의한 뒤에도 그대로 통과하는지 VERIFY 가 본다)
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF v_value IS NULL OR public.member_notification_texts_problem(v_value) IS NOT NULL THEN
    RAISE EXCEPTION 'PRECHECK: member_notification_texts missing or invalid (%)', public.member_notification_texts_problem(v_value);
  END IF;
END;
$precheck_market_download_reminder$;

-- [28번 알림] 시작 ----------------------------------------------------------------------------------------------
-- 1. 열 ----------------------------------------------------------------------------------------------------------
ALTER TABLE public.market_purchase_orders
  ADD COLUMN IF NOT EXISTS download_reminded_expires_at timestamptz;
COMMENT ON COLUMN public.market_purchase_orders.download_reminded_expires_at IS '28번: 기한 전 알림을 보낸(잡은) 기한. download_expires_at 과 다르면 지금 기한은 아직 알리지 않았다.';

-- 2. 새 함수 ----------------------------------------------------------------------------------------------------
-- 2-1. 며칠 전에 알릴지(설정 읽기 — market_purchase_download_hold_days 와 같은 꼴). 설정 행이 없거나 값이 틀리면 NULL 이고, 그러면 아무것도 고르지 않는다.
CREATE OR REPLACE FUNCTION public.market_download_reminder_days_before()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_reminder_days_before$
  SELECT CASE
           WHEN jsonb_typeof(s.value -> 'daysBefore') = 'number'
            AND (s.value ->> 'daysBefore')::numeric = trunc((s.value ->> 'daysBefore')::numeric)
            AND (s.value ->> 'daysBefore')::numeric BETWEEN 1 AND 3650
           THEN (s.value ->> 'daysBefore')::numeric::integer
         END
    FROM public.system_settings s
   WHERE s.key = 'market_download_reminder'
$fn_market_download_reminder_days_before$;

-- 2-2. 그 주문에 아직 받지 않은 자료가 남았는가. 환불 판정이 쓰는 '받은 자료' 규칙을 그대로 쓴다(받은 것으로 보는 자료 포함 — 계획 7-1).
--    개별 자료 주문: 그 주문의 다운로드 기록이 한 줄이라도 있으면 받은 것(src/lib/market-refunds.ts 의 전체 환불 판정과 같다).
--    전체 패키지 주문: 구매 때의 구성 − 받은 자료 − 환불된 자료(market_partial_refund_calc 의 대상 계산과 같은 식, market_bundle_refund_state).
--    구성 기록이 없어 판정할 수 없으면 남은 것으로 본다(알림을 놓치면 회원이 자료를 잃는다 — 애매하면 보내는 쪽).
CREATE OR REPLACE FUNCTION public.market_download_order_has_unreceived(p_order_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_order_has_unreceived$
DECLARE
  v_type text;
  v_state jsonb;
BEGIN
  SELECT o.purchase_type INTO v_type FROM public.market_purchase_orders o WHERE o.id = p_order_id;
  IF NOT FOUND THEN
    RETURN false;
  END IF;
  IF v_type <> 'bundle' THEN
    RETURN NOT EXISTS (SELECT 1 FROM public.market_download_events d WHERE d.order_id = p_order_id);
  END IF;
  v_state := public.market_bundle_refund_state(p_order_id);
  IF jsonb_array_length(v_state -> 'composition') = 0 THEN
    RETURN true;
  END IF;
  RETURN EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_state -> 'composition') e
     WHERE NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'provided')))
       AND NOT ((e ->> 'subproduct_id') IN (SELECT jsonb_array_elements_text(v_state -> 'refunded'))));
END;
$fn_market_download_order_has_unreceived$;

-- 2-3. 알릴 주문 고르기(읽기만). 한 줄 = 주문 하나. kind 는 알림 종류 키다(받기 전 marketDownloadHoldExpiring · 받은 뒤 marketDownloadAfterExpiring).
--    고르는 범위: 기한이 아직 남았고(이미 지난 기한에는 보내지 않는다) 마지막 날이 '오늘 + daysBefore 일'보다 늦지 않은 주문.
--      기한은 늘 마지막 날의 다음 날 00:00(한국 시간)이라, '기한 ≤ market_refund_deadline(지금, daysBefore)'가 그 뜻이다(다른 기한과 같은 식·같은 시간대).
--      예약 실행이 하루 빠져도 다음 실행이 마지막 날에 고른다. daysBefore 가 그 주문의 일수와 같거나 크면 주문이 생긴 뒤 첫 실행에서 고른다.
--    빼는 것: 완료가 아닌 주문(환불 끝남), 살아 있는 권리가 없는 주문, 환불 심사 중인 주문(받기가 막혀 있다 — 거부되면 기한이 늦춰져 새 기한으로 다시 고른다),
--      이미 이 기한으로 알린 주문, 받은 뒤인데 남은 자료가 없는 주문(대표: "이미 파일을 다 받았다면 알림은 없어도 돼").
--    기한 없는 주문(시행 전 구매·끄기 뒤 구매)은 download_expires_at 이 NULL 이라 들지 않는다. 탈퇴 회원은 알림 표의 기존 가드가 막는다.
CREATE OR REPLACE FUNCTION public.market_download_reminder_candidates(p_kinds text[], p_limit integer)
 RETURNS TABLE(order_id uuid, user_id uuid, kind text, expires_at timestamp with time zone)
 LANGUAGE sql
 STABLE
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_market_download_reminder_candidates$
  SELECT c.id, c.user_id, c.kind, c.download_expires_at
    FROM (SELECT o.id, o.user_id, o.download_expires_at,
                 CASE WHEN o.download_first_at IS NULL THEN 'marketDownloadHoldExpiring' ELSE 'marketDownloadAfterExpiring' END AS kind
            FROM public.market_purchase_orders o
           WHERE o.status = 'completed'
             AND o.download_expires_at IS NOT NULL
             AND o.download_expires_at > now()
             AND o.download_expires_at <= public.market_refund_deadline(now(), public.market_download_reminder_days_before())
             AND o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at
             AND EXISTS (SELECT 1 FROM public.market_entitlements e WHERE e.source_order_id = o.id AND e.status = 'active')
             AND NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status = 'pending')) c
   WHERE c.kind = ANY (p_kinds)
     AND (c.kind = 'marketDownloadHoldExpiring' OR public.market_download_order_has_unreceived(c.id))
   ORDER BY c.download_expires_at, c.user_id, c.kind, c.id
   LIMIT LEAST(GREATEST(COALESCE(p_limit, 0), 0), 500)
$fn_market_download_reminder_candidates$;

-- 2-4. 잡기: 고를 때 본 기한·종류가 그대로일 때만 '이 기한은 알렸다'로 적고, 적은 주문 id 를 돌려준다. 돌려받은 주문에만 알림을 보낸다.
--    한 문장 UPDATE 라 두 실행이 겹쳐도 뒤쪽은 행 잠금을 기다렸다가 바뀐 행으로 조건을 다시 봐 0줄이 된다(같은 기한에 두 번 보내지 않는다).
--    고른 뒤 회원이 처음 받아 기한·종류가 바뀌었으면 0줄이다(새 기한은 그 기한의 차례에 다시 고른다).
CREATE OR REPLACE FUNCTION public.claim_market_download_reminders(p_order_ids uuid[], p_kind text, p_expires_at timestamp with time zone)
 RETURNS SETOF uuid
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_claim_market_download_reminders$
  UPDATE public.market_purchase_orders o
     SET download_reminded_expires_at = o.download_expires_at
   WHERE o.id = ANY (p_order_ids)
     AND o.status = 'completed'
     AND o.download_expires_at = p_expires_at
     AND o.download_expires_at > now()
     AND o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at
     AND (o.download_first_at IS NULL) = (p_kind = 'marketDownloadHoldExpiring')
  RETURNING o.id
$fn_claim_market_download_reminders$;

-- 2-5. 풀기: 알림을 넣지 못했을 때 잡은 것을 되돌린다(잡은 기한 그대로일 때만). 다음 실행이 다시 고른다. 푼 줄 수를 돌려준다.
CREATE OR REPLACE FUNCTION public.release_market_download_reminders(p_order_ids uuid[], p_expires_at timestamp with time zone)
 RETURNS integer
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $fn_release_market_download_reminders$
  WITH released AS (
    UPDATE public.market_purchase_orders o
       SET download_reminded_expires_at = NULL
     WHERE o.id = ANY (p_order_ids)
       AND o.download_reminded_expires_at = p_expires_at
    RETURNING 1)
  SELECT count(*)::integer FROM released
$fn_release_market_download_reminders$;

REVOKE ALL ON FUNCTION public.market_download_reminder_days_before() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_order_has_unreceived(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.market_download_reminder_candidates(text[], integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.claim_market_download_reminders(uuid[], text, timestamptz) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.release_market_download_reminders(uuid[], timestamptz) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.market_download_reminder_candidates(text[], integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_market_download_reminders(uuid[], text, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.release_market_download_reminders(uuid[], timestamptz) TO service_role;

-- 3. 재정의: 알림 문구 구조 검사(16번 정의 그대로, [28번] 표시한 곳만 바꿨다. 서명 그대로라 실행 권한은 그대로 — 아무에게도 없다).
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
-- [28번 알림] 끝 ------------------------------------------------------------------------------------------------

-- 4. VERIFY ------------------------------------------------------------------------------------------------------
DO $verify_market_download_reminder$
DECLARE
  v_md5 text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'],
    ARRAY['public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'],
    ARRAY['public.market_download_order_has_unreceived(uuid)', '2a753b7376d65d5f3562d10b49db7488'],
    ARRAY['public.market_download_reminder_candidates(text[],integer)', '1ebe704a708e6bca0037eb3dc92e9691'],
    ARRAY['public.claim_market_download_reminders(uuid[],text,timestamp with time zone)', 'b79db41185b6aeaeac10f540ef37f223'],
    ARRAY['public.release_market_download_reminders(uuid[],timestamp with time zone)', 'f6a96f65d114fd4dafb2d7cb092fcc14']
  ];
  v_same text[][] := ARRAY[
    ARRAY['public.market_refund_deadline(timestamp with time zone,integer)', 'c84efdd69d9bdb2e8562945e47cf885d'],
    ARRAY['public.market_bundle_refund_state(uuid)', 'c072455156280b1aa9631a9c78161a7a']
  ];
  v_fn text;
  v_value jsonb;
  v_extra jsonb := '{"enabled": true, "title": "t", "message": "m"}';
  i integer;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at'
                    AND data_type = 'timestamp with time zone' AND is_nullable = 'YES' AND column_default IS NULL) THEN
    RAISE EXCEPTION 'VERIFY: download_reminded_expires_at must be a nullable timestamptz without default';
  END IF;
  FOR i IN 1 .. array_length(v_md5, 1) LOOP
    IF to_regprocedure(v_md5[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) <> v_md5[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % md5 (%)', v_md5[i][1],
        CASE WHEN to_regprocedure(v_md5[i][1]) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(v_md5[i][1]))) END;
    END IF;
  END LOOP;
  FOR i IN 1 .. array_length(v_same, 1) LOOP
    IF to_regprocedure(v_same[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(v_same[i][1]))) <> v_same[i][2] THEN
      RAISE EXCEPTION 'VERIFY: % changed', v_same[i][1];
    END IF;
  END LOOP;
  -- 권한: 고르기·잡기·풀기는 SECURITY DEFINER + search_path 고정, service_role 만
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_candidates(text[],integer)',
                              'public.claim_market_download_reminders(uuid[],text,timestamp with time zone)',
                              'public.release_market_download_reminders(uuid[],timestamp with time zone)'] LOOP
    IF (SELECT p.prosecdef FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)) IS NOT TRUE
       OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR NOT has_function_privilege('service_role', v_fn, 'EXECUTE')
       OR has_function_privilege('anon', v_fn, 'EXECUTE') OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be SECURITY DEFINER, service_role only', v_fn;
    END IF;
  END LOOP;
  -- 내부용 셋: search_path 고정, API 역할 실행 권한 없음
  FOREACH v_fn IN ARRAY ARRAY['public.market_download_reminder_days_before()', 'public.market_download_order_has_unreceived(uuid)',
                              'public.member_notification_texts_problem(jsonb)'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn) AND 'search_path=public, pg_temp' = ANY (p.proconfig))
       OR has_function_privilege('service_role', v_fn, 'EXECUTE') OR has_function_privilege('anon', v_fn, 'EXECUTE')
       OR has_function_privilege('authenticated', v_fn, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(v_fn)
                   AND (p.proacl IS NULL OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))) THEN
      RAISE EXCEPTION 'VERIFY: % must be internal with fixed search_path', v_fn;
    END IF;
  END LOOP;
  -- 28번 가드 트리거 함수는 알린 기한 열을 보지 않는다(잡기·풀기 UPDATE 를 막지 않는다)
  IF to_regprocedure('public.guard_market_purchase_orders_periods()') IS NULL
     OR strpos(pg_get_functiondef(to_regprocedure('public.guard_market_purchase_orders_periods()')), 'download_reminded_expires_at') > 0 THEN
    RAISE EXCEPTION 'VERIFY: the period guard must exist and must not look at download_reminded_expires_at';
  END IF;
  -- 알림 문구 검사: 지금 저장된 값은 그대로 통과, 새 두 종류는 있어도 없어도 통과, 모르는 종류는 거절, 있던 종류를 빼면 거절
  SELECT s.value INTO v_value FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF public.member_notification_texts_problem(v_value) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(jsonb_set(v_value #- '{kinds,marketDownloadHoldExpiring}' #- '{kinds,marketDownloadAfterExpiring}',
          '{kinds,marketDownloadHoldExpiring}', v_extra), '{kinds,marketDownloadAfterExpiring}', v_extra)) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(v_value #- '{kinds,marketDownloadAfterExpiring}', '{kinds,marketDownloadHoldExpiring}', v_extra)) IS NOT NULL
     OR public.member_notification_texts_problem(jsonb_set(v_value, '{kinds,unknownKind}', v_extra)) IS DISTINCT FROM 'kinds'
     OR public.member_notification_texts_problem(v_value #- '{kinds,chargeCompleted}') IS DISTINCT FROM 'kinds'
     OR public.member_notification_texts_problem(jsonb_set(v_value, '{kinds,marketDownloadHoldExpiring}', '{"enabled": true, "title": "t"}'))
        IS DISTINCT FROM 'kinds.marketDownloadHoldExpiring' THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts_problem (stored value and optional kinds)';
  END IF;
END;
$verify_market_download_reminder$;

NOTIFY pgrst, 'reload schema';


-- ===== 계정(@test.com 시험 계정 3개)·대표 id·상품·파일(읽기만) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  v_owner uuid;
  v_file record;
BEGIN
  SELECT coalesce(array_agg(p.id ORDER BY u.created_at), '{}') INTO v_pool
    FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE;
  IF cardinality(v_pool) < 3 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 3) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  PERFORM pg_temp.ctx_set('U', v_pool[1]::text);
  PERFORM pg_temp.ctx_set('A', v_pool[2]::text);
  PERFORM pg_temp.ctx_set('B', v_pool[3]::text);
  SELECT p.id INTO v_owner FROM public.profiles p WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND p.withdrawn_at IS NULL ORDER BY p.id LIMIT 1;
  IF v_owner IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 대표 계정 없음';
  END IF;
  PERFORM pg_temp.ctx_set('owner', v_owner::text);
  SELECT f.id, f.item_id, f.workspace_subject INTO v_file FROM public.market_subproduct_files f ORDER BY f.created_at, f.id LIMIT 1;
  IF v_file.id IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 서브상품 파일 행 없음(가짜 다운로드 기록의 FK)';
  END IF;
  PERFORM pg_temp.ctx_set('file', v_file.id::text);
  PERFORM pg_temp.ctx_set('item', v_file.item_id::text);
  PERFORM pg_temp.ctx_set('subject', v_file.workspace_subject);
  IF public.market_purchase_download_hold_days() IS NOT NULL OR public.market_purchase_download_after_days() IS NOT NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 시행 전(두 일수 없음) 상태에서 돌린다';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 3개·대표 id·상품 파일 확인, 두 일수 없음(시행 전)');
END
$rh_setup$;

-- ===== 알림 리허설용: 가짜 권리(살아 있는 권리)에 쓸 파일 3개 — 시험 계정이 그 파일의 파일 단위 권리를 이미 가졌으면 멈춘다 =====
CREATE FUNCTION pg_temp.active_ent(p_order uuid, p_n integer) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO public.market_entitlements (workspace_subject, user_id, item_id, scope, file_id, source_order_id, status)
  SELECT o.workspace_subject, o.user_id, o.item_id, 'file', pg_temp.uid('file' || p_n), o.id, 'active' FROM public.market_purchase_orders o WHERE o.id = p_order
  RETURNING id INTO v_id;
  RETURN v_id;
END $f$;
CREATE FUNCTION pg_temp.texts() RETURNS jsonb LANGUAGE sql AS $f$ SELECT value FROM public.system_settings WHERE key = 'member_notification_texts' $f$;
CREATE FUNCTION pg_temp.remind_on(p_days integer) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO public.system_settings (key, value, description) VALUES ('market_download_reminder', jsonb_build_object('daysBefore', p_days), 'rh28')
$f$;
DO $rh_setup_reminder$
DECLARE
  v_files uuid[];
BEGIN
  SELECT coalesce(array_agg(x.id), '{}') INTO v_files
    FROM (SELECT f.id FROM public.market_subproduct_files f WHERE f.workspace_subject = pg_temp.ctx('subject') ORDER BY f.created_at, f.id LIMIT 3) x;
  IF cardinality(v_files) < 3 THEN
    RAISE EXCEPTION 'RH FAIL [setup] 서브상품 파일 행이 모자람(%개, 필요 3)', cardinality(v_files);
  END IF;
  IF EXISTS (SELECT 1 FROM public.market_entitlements e WHERE e.scope = 'file' AND e.status = 'active' AND e.file_id = ANY (v_files)
              AND e.user_id IN (pg_temp.uid('U'), pg_temp.uid('A'), pg_temp.uid('B'))) THEN
    RAISE EXCEPTION 'RH FAIL [setup] 시험 계정이 그 파일의 파일 단위 권리를 이미 가지고 있음(가짜 권리와 유일 색인이 부딪친다)';
  END IF;
  PERFORM pg_temp.ctx_set('file1', v_files[1]::text);
  PERFORM pg_temp.ctx_set('file2', v_files[2]::text);
  PERFORM pg_temp.ctx_set('file3', v_files[3]::text);
  IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder')
     OR (pg_temp.texts() -> 'kinds') ?| ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'] THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 알림을 켜기 전(설정 행·알림 글 두 종류 없음) 상태에서 돌린다';
  END IF;
  PERFORM pg_temp.ctx_set('texts_before', md5(pg_temp.texts()::text));
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '알림: 파일 3개 확인, 알림 설정 행·알림 글 두 종류 없음(켜기 전)');
END
$rh_setup_reminder$;

DO $rh_e0$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
  v_n integer;
BEGIN
  BEGIN

    v_log := v_log || pg_temp.ensure(EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'market_purchase_orders'
        AND column_name = 'download_reminded_expires_at' AND is_nullable = 'YES' AND column_default IS NULL), 'E0', '새 열 download_reminded_expires_at(NULL 허용·기본값 없음)');
    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM (VALUES
        ('public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'),
        ('public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'),
        ('public.market_download_order_has_unreceived(uuid)', '2a753b7376d65d5f3562d10b49db7488'),
        ('public.market_download_reminder_candidates(text[],integer)', '1ebe704a708e6bca0037eb3dc92e9691'),
        ('public.claim_market_download_reminders(uuid[],text,timestamp with time zone)', 'b79db41185b6aeaeac10f540ef37f223'),
        ('public.release_market_download_reminders(uuid[],timestamp with time zone)', 'f6a96f65d114fd4dafb2d7cb092fcc14')) x(sig, md5) WHERE pg_temp.md5_of(x.sig) <> x.md5), 'E0', '새 함수 5개·다시 정의한 알림 문구 검사 함수의 지문');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE download_reminded_expires_at IS NOT NULL) = 0, 'E0', '기존 주문의 알린 기한은 모두 비어 있음');
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(pg_temp.texts()) IS NULL AND md5(pg_temp.texts()::text) = pg_temp.ctx('texts_before'), 'E0',
      '지금 저장된 알림 문구 값은 그대로이고 새 검사를 통과');
    v_p := '{"enabled": true, "title": "제목", "message": "내용 {기한} {건수}"}'::jsonb;
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(jsonb_set(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p), '{kinds,marketDownloadAfterExpiring}', v_p)) IS NULL
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadAfterExpiring}', v_p)) IS NULL, 'E0', '새 두 종류는 둘 다 있어도 하나만 있어도 통과');
    v_log := v_log || pg_temp.ensure(public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,rh28Unknown}', v_p)) = 'kinds'
      AND public.member_notification_texts_problem(pg_temp.texts() #- '{kinds,chargeCompleted}') = 'kinds'
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p - 'message')) = 'kinds.marketDownloadHoldExpiring'
      AND public.member_notification_texts_problem(jsonb_set(pg_temp.texts(), '{kinds,marketDownloadHoldExpiring}', v_p || '{"title": ""}')) = 'kinds.marketDownloadHoldExpiring.title', 'E0',
      '모르는 종류·있던 종류 빼기·새 종류의 빠진 칸·빈 제목은 거절');
    SET LOCAL ROLE service_role;
    v_r := pg_temp.try_json($q$SELECT to_jsonb(count(*)) FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 10)$q$);
    v_j := to_jsonb(ARRAY[pg_temp.try_sql('SELECT public.market_download_reminder_days_before()'),
                          pg_temp.try_sql($q$SELECT public.market_download_order_has_unreceived('00000000-0000-4000-8000-000000000000')$q$),
                          pg_temp.try_sql($q$SELECT public.member_notification_texts_problem('{}'::jsonb)$q$)]);
    RESET ROLE;
    v_log := v_log || pg_temp.expect(v_r, 'OK 0', 'E0', '[service_role] 알림 설정 행이 없으면 고르기 함수는 0줄(오류 없음)');
    v_log := v_log || pg_temp.ensure((v_j ->> 0) LIKE 'ERR permission denied%' AND (v_j ->> 1) LIKE 'ERR permission denied%' AND (v_j ->> 2) LIKE 'ERR permission denied%', 'E0',
      '[service_role] 내부용 함수 셋은 직접 부를 수 없다: ' || v_j::text);
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'E0', m FROM unnest(v_log) m;
END
$rh_e0$;

DO $rh_e1$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
  v_n integer;
BEGIN
  BEGIN

    PERFORM pg_temp.remind_on(1);
    -- 가짜 주문: 마지막 날이 내일(v_o1)·모레(v_o2)·어제(v_o3, 이미 지남)·오늘(v_o4), 권리 없는 주문(v_o5)
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '6 days', 7, 7, 7);
    v_o2 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '5 days', 7, 7, 7);
    v_o3 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '8 days', 7, 7, 7);
    v_o4 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '7 days', 7, 7, 7);
    v_o5 := pg_temp.fake_order(v_b, 'subproduct', now() - interval '6 days', 7, 7, 7);
    PERFORM pg_temp.active_ent(v_o1, 1); PERFORM pg_temp.active_ent(v_o2, 1); PERFORM pg_temp.active_ent(v_o3, 1); PERFORM pg_temp.active_ent(v_o4, 2);
    PERFORM pg_temp.fake_entitlement(v_o5);
    v_ids := format('ARRAY[%L, %L, %L, %L, %L]::uuid[]', v_o1, v_o2, v_o3, v_o4, v_o5);
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = pg_temp.day_end(v_today + 1) AND (pg_temp.ord(v_o4)).download_expires_at = pg_temp.day_end(v_today)
      AND (pg_temp.ord(v_o3)).download_expires_at = pg_temp.day_end(v_today - 1) AND (pg_temp.ord(v_o2)).download_expires_at = pg_temp.day_end(v_today + 2), 'E1',
      '가짜 주문의 마지막 날: 내일·오늘·어제·모레');
    SET LOCAL ROLE service_role;
    v_r := pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids));
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids)),
      pg_temp.try_json(format($q$SELECT to_jsonb((SELECT count(*) FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 1)))$q$)),
      pg_temp.try_json(format($q$SELECT to_jsonb((SELECT count(*) FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 0)))$q$))]);
    RESET ROLE;
    v_log := v_log || pg_temp.expect(v_r, format('OK "%s:marketDownloadHoldExpiring,%s:marketDownloadHoldExpiring"', v_o4, v_o1), 'E1',
      '[service_role] 고르기: 마지막 날이 오늘(하루 빠진 실행의 뒤늦은 알림)·내일인 주문만, 기한이 이른 것부터. 모레·이미 지난 기한·권리 없는 주문은 빠짐');
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK ""' AND (v_j ->> 1) = 'OK 1' AND (v_j ->> 2) = 'OK 0', 'E1',
      '[service_role] 종류를 받은 뒤로만 주면 0줄, 한 번에 고르는 수 1 이면 1줄, 0 이면 0줄: ' || v_j::text);

    -- 환불 심사 중인 주문은 빠지고, 거부되면 기한이 늦춰져 창 밖으로 나간다(새 기한의 차례에 다시 고른다)
    v_q1 := pg_temp.fake_request(v_o1, now() - interval '1 hour');
    v_r := pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids));
    v_log := v_log || pg_temp.expect(v_r, format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '환불 심사 중인 주문은 고르지 않는다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.reject_sql(v_q1)), 'OK', 'E1', '환불 거부(TS 가 하는 UPDATE 꼴)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).download_expires_at = pg_temp.deadline(now(), 7) AND (pg_temp.ord(v_o1)).download_reminded_expires_at IS NULL, 'E1',
      '거부 뒤 기한이 늦춰짐(거부된 날부터 7일) — 알린 기한은 그대로 비어 있어 새 기한의 차례에 고른다');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '늦춰진 주문은 아직 창 밖');

    -- 잡기: 고를 때 본 기한·종류가 그대로인 주문만, 한 번만. 28번 가드 트리거는 이 UPDATE 를 막지 않는다
    v_t := (pg_temp.ord(v_o4)).download_expires_at;
    SET LOCAL ROLE service_role;
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadAfterExpiring', %L)))$q$, v_o4, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o4, v_t + interval '1 day')),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(%s, 'marketDownloadHoldExpiring', %L)))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(%s, 'marketDownloadHoldExpiring', %L)))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o3,
        pg_temp.day_end(v_today - 1)))]);
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK []' AND (v_j ->> 1) = 'OK []' AND (v_j ->> 2) = format('OK ["%s"]', v_o4) AND (v_j ->> 3) = 'OK []' AND (v_j ->> 4) = 'OK []', 'E1',
      '[service_role] 잡기: 종류가 다르면 0, 기한이 다르면 0, 맞으면 그 주문만(기한이 다른 주문은 함께 넘겨도 안 잡힘), 두 번째는 0, 이미 지난 기한은 0');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o4)).download_reminded_expires_at = v_t AND (pg_temp.ord(v_o4)).download_expires_at = v_t
      AND (pg_temp.ord(v_o2)).download_reminded_expires_at IS NULL, 'E1', '잡은 주문에만 알린 기한이 적히고 기한은 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids)), 'OK ""', 'E1',
      '잡은 주문은 다시 고르지 않는다(같은 기한에 두 번 보내지 않는다)');
    -- 풀기: 잡은 기한 그대로일 때만
    SET LOCAL ROLE service_role;
    v_j := to_jsonb(ARRAY[
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(ARRAY[%L]::uuid[], %L))$q$, v_o4, v_t + interval '1 day')),
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(%s, %L))$q$, v_ids, v_t)),
      pg_temp.try_json(format($q$SELECT to_jsonb(public.release_market_download_reminders(%s, %L))$q$, v_ids, v_t))]);
    RESET ROLE;
    v_log := v_log || pg_temp.ensure((v_j ->> 0) = 'OK 0' AND (v_j ->> 1) = 'OK 1' AND (v_j ->> 2) = 'OK 0', 'E1', '[service_role] 풀기: 기한이 다르면 0, 맞으면 1, 두 번째는 0');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (%s)))$q$, v_ids)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o4), 'E1', '푼 주문은 다시 고른다(보내지 못한 알림의 다음 차례)');

    -- 기한이 바뀌면 새 기한에 다시 한 번: 받기 전 알림을 보낸 패키지 주문(받은 뒤 일수 1 — 시험용 값)을 처음 받으면 기한이 내일로 다시 찍힌다
    v_o2 := pg_temp.fake_order(v_b, 'bundle', now() - interval '7 days', 7, 7, 1);
    v_e1 := pg_temp.active_ent(v_o2, 2);
    v_t := (pg_temp.ord(v_o2)).download_expires_at;
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o2, v_t)),
      format('OK ["%s"]', v_o2), 'E1', '받기 전 알림을 잡음(마지막 날 오늘)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o2, v_e1, now())), 'OK', 'E1', '그 뒤 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o2)).download_expires_at = pg_temp.deadline(now(), 1) AND (pg_temp.ord(v_o2)).download_reminded_expires_at = v_t, 'E1',
      '기한이 받은 날 기준으로 다시 찍히고 알린 기한은 옛 기한 그대로');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (ARRAY[%L]::uuid[])))$q$, v_o2)),
      format('OK "%s:marketDownloadAfterExpiring"', v_o2), 'E1', '새 기한으로 다시 고른다(받은 뒤 알림 — 구성 기록이 없는 패키지는 판정할 수 없어 보내는 쪽)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb(ARRAY(SELECT public.claim_market_download_reminders(ARRAY[%L]::uuid[], 'marketDownloadHoldExpiring', %L)))$q$, v_o2,
      (pg_temp.ord(v_o2)).download_expires_at)), 'OK []', 'E1', '고른 뒤 처음 받아 종류가 바뀐 주문은 옛 종류로 잡히지 않는다');
    -- 받은 뒤: 개별 자료 주문은 받은 기록이 있으면 받은 자료다(환불 판정과 같은 규칙) — 남은 것이 없어 보내지 않는다
    v_o3 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '7 days', 7, 7, 1);
    v_e2 := pg_temp.active_ent(v_o3, 2);
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.download_sql(v_o3, v_e2, now())), 'OK', 'E1', '개별 자료 주문을 처음 받음');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o3)).download_expires_at = pg_temp.deadline(now(), 1), 'E1', '그 주문의 마지막 날은 내일(창 안)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (ARRAY[%L]::uuid[])))$q$, v_o3)), 'OK ""', 'E1',
      '다 받은 주문에는 받은 뒤 알림을 보내지 않는다');
    -- 기한 없는 주문(시행 전 구매)
    v_o5 := pg_temp.fake_order(v_a, 'subproduct', now() - interval '6 days', 30, NULL, NULL);
    PERFORM pg_temp.active_ent(v_o5, 3);
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (ARRAY[%L]::uuid[])))$q$, v_o5)), 'OK ""', 'E1',
      '기한 없는 주문은 고르지 않는다');
    -- 며칠 전 값을 지우면(끄기) 아무것도 고르지 않는다. 값이 틀려도 같다
    UPDATE public.system_settings SET value = '{"daysBefore": 0}' WHERE key = 'market_download_reminder';
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() IS NULL
      AND (SELECT count(*) FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50)) = 0, 'E1', '며칠 전 값이 틀리면(0) 아무것도 고르지 않는다');
    DELETE FROM public.system_settings WHERE key = 'market_download_reminder';
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50)) = 0, 'E1', '설정 행이 없으면 아무것도 고르지 않는다');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'E1', m FROM unnest(v_log) m;
END
$rh_e1$;

DO $rh_e2$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
  v_n integer;
BEGIN
  BEGIN

    v_p := pg_temp.texts();
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: download period is not on', 'E2', '기간이 켜져 있지 않으면 알림 블록은 멈춤');
    PERFORM pg_temp.set_policy(pg_temp.policy_on('7', '7'));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: cron job market-download-reminder-daily is not scheduled', 'E2',
      '예약 실행이 걸려 있지 않으면 멈춤(알림 없이 시행되지 않는다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron')), 'OK', 'E2', '예약 실행 마이그레이션(20261228110000)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily' AND j.active
      AND j.command LIKE '%/api/cron/market/download-reminders%' AND j.command LIKE '%payment_reconcile_cron_secret%') = 1, 'E2',
      '작업 1건: ' || (SELECT j.schedule FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily'));
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron')), 'OK', 'E2', '다시 걸어도 1건');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 1, 'E2', '작업은 여전히 1건');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'OK', 'E2', '시행 스크립트의 알림 블록');
    v_p1 := pg_temp.texts();
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() = 1 AND (v_p1 -> 'kinds') ?& ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring']
      AND public.member_notification_texts_problem(v_p1) IS NULL AND (v_p1 ->> 'revision')::integer = (v_p ->> 'revision')::integer + 1
      AND ((v_p1 -> 'kinds') - ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring']) = (v_p -> 'kinds') AND (v_p1 - 'kinds' - 'revision') = (v_p - 'kinds' - 'revision'), 'E2',
      '며칠 전 값 1, 알림 글 두 종류가 들어가고 다른 글은 그대로, revision +1');
    v_log := v_log || pg_temp.ensure(strpos(v_p1 #>> '{kinds,marketDownloadHoldExpiring,message}', '{기한}') > 0 AND strpos(v_p1 #>> '{kinds,marketDownloadAfterExpiring,message}', '{기한}') > 0
      AND (v_p1 #> '{kinds,marketDownloadHoldExpiring,enabled}') = 'true' AND (v_p1 #> '{kinds,marketDownloadAfterExpiring,enabled}') = 'true', 'E2', '두 글 모두 켜져 있고 {기한} 자리가 있다');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_on'
      AND jsonb_array_length(details -> 'changes') = 6) = 1, 'E2', '작업 기록 1건(바뀐 칸 6개)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'ERR B28_REMINDER_ON: market_download_reminder setting row already exists', 'E2', '두 번째 켜기는 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK: download reminder kinds are still in member_notification_texts', 'E2',
      '알림 글이 남아 있으면 알림 틀 down 은 멈춤');
    -- 켠 상태에서 고르기: 마지막 날이 내일인 가짜 주문
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '6 days', 7, 7, 7);
    PERFORM pg_temp.active_ent(v_o1, 1);
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (ARRAY[%L]::uuid[])))$q$, v_o1)),
      format('OK "%s:marketDownloadHoldExpiring"', v_o1), 'E2', '스크립트가 넣은 값으로 고르기가 돈다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_off')), 'OK', 'E2', '끄기 스크립트의 알림 블록');
    v_p2 := pg_temp.texts();
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() IS NULL AND NOT (v_p2 -> 'kinds') ?| ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring']
      AND public.member_notification_texts_problem(v_p2) IS NULL AND (v_p2 - 'revision') = (v_p - 'revision')
      AND (v_p2 ->> 'revision')::integer = (v_p ->> 'revision')::integer + 2, 'E2', '끈 뒤: 설정 행·알림 글 두 종류가 없고 나머지는 켜기 전과 같다(revision 만 +2)');
    v_log := v_log || pg_temp.expect(pg_temp.try_json(format($q$SELECT to_jsonb((SELECT coalesce(string_agg(c.order_id::text || ':' || c.kind, ',' ORDER BY c.expires_at, c.order_id), '')
        FROM public.market_download_reminder_candidates(ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 50) c WHERE c.order_id = ANY (ARRAY[%L]::uuid[])))$q$, v_o1)), 'OK ""', 'E2',
      '끈 뒤에는 기한이 찍힌 주문이 있어도 고르지 않는다(보내지 않는다)');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_off'
      AND details #>> '{changes,0,before}' IS NOT NULL) = 1, 'E2', '작업 기록 1건(지운 글이 남는다)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_off')), 'OK', 'E2', '켜져 있지 않을 때의 끄기는 아무것도 하지 않고 지나감');
    v_log := v_log || pg_temp.ensure(pg_temp.texts() = v_p2, 'E2', '두 번째 끄기는 아무것도 바꾸지 않음');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK: cron job market-download-reminder-daily still exists', 'E2',
      '예약 실행이 남아 있으면 알림 틀 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_cron_down')), 'OK', 'E2', '예약 실행 되돌리기');
    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 0, 'E2', '작업 0건');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'OK', 'E2', '알림 틀 down');
    v_log := v_log || pg_temp.ensure(pg_temp.md5_of('public.member_notification_texts_problem(jsonb)') = 'a4da56aadb20f668d99e5bf3121ad0e1'
      AND pg_temp.md5_of('public.market_download_reminder_candidates(text[],integer)') = 'missing'
      AND public.member_notification_texts_problem(pg_temp.texts()) IS NULL
      AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'market_purchase_orders' AND column_name = 'download_reminded_expires_at'), 'E2',
      '알림 문구 검사가 16번 값으로 돌아가고 새 함수는 지워지며 열은 남는다');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_down')), 'ERR DOWN PRECHECK', 'E2', '두 번째 down 은 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder')), 'OK', 'E2', 'down 뒤 다시 적용(VERIFY 통과)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder')), 'OK', 'E2', '적용된 채 다시 적용해도 멈추지 않음');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'E2', m FROM unnest(v_log) m;
END
$rh_e2$;

DO $rh_leftover$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
  v_n integer;
BEGIN
  BEGIN

    v_log := v_log || pg_temp.ensure((SELECT count(*) FROM public.market_purchase_orders WHERE idempotency_key LIKE 'rh28-%') = 0
      AND (SELECT count(*) FROM public.market_purchase_notice_acks WHERE notice_text = 'rh28') = 0
      AND (SELECT count(*) FROM public.market_refund_requests WHERE reason = 'rh28') = 0, 'Z', '경우 밖에 남은 가짜 행 0(ROLLBACK 전)');
    v_log := v_log || pg_temp.ensure(pg_temp.fp(pg_temp.policy()) IS NOT DISTINCT FROM pg_temp.ctx('fp_before') AND NOT (pg_temp.policy() ? 'downloadHoldDays'), 'Z',
      '설정 값은 경우 밖에서 바뀌지 않음(ROLLBACK 전)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'Z', m FROM unnest(v_log) m;
END
$rh_leftover$;

DO $rh_leftover_reminder$
DECLARE
  v_log text[] := '{}';
  v_r text;
  v_j jsonb;
  v_p jsonb;
  v_p1 jsonb;
  v_p2 jsonb;
  v_fp0 text; v_fp1 text; v_fp2 text;
  v_t timestamptz;
  v_before timestamptz;
  v_expect timestamptz;
  v_days integer := public.market_purchase_refund_days();
  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_u uuid := pg_temp.uid('U');
  v_a uuid := pg_temp.uid('A');
  v_b uuid := pg_temp.uid('B');
  v_owner uuid := pg_temp.uid('owner');
  v_o public.market_purchase_orders;
  v_o1 uuid; v_o2 uuid; v_o3 uuid; v_o4 uuid; v_o5 uuid;
  v_e1 uuid; v_e2 uuid; v_e3 uuid;
  v_q1 uuid; v_q2 uuid; v_q3 uuid; v_q4 uuid;
  v_key uuid;
  v_ids text;
  v_n integer;
BEGIN
  BEGIN

    v_log := v_log || pg_temp.ensure(NOT EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder')
      AND md5(pg_temp.texts()::text) = pg_temp.ctx('texts_before')
      AND (SELECT count(*) FROM cron.job j WHERE j.jobname = 'market-download-reminder-daily') = 0
      AND (SELECT count(*) FROM public.market_purchase_orders WHERE download_reminded_expires_at IS NOT NULL) = 0, 'Z',
      '알림 설정 행·알림 문구·예약 실행·알린 기한은 경우 밖에서 바뀌지 않음(ROLLBACK 전)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'Z', m FROM unnest(v_log) m;
END
$rh_leftover_reminder$;

SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
