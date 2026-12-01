-- 28번 묶음 리허설: F — 약관 즉시 개정(스크립트 A) → 시행 스크립트(기간 켜기·알림 블록)를 한 거래에서 실행하고 판정(F1)
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle28_rehearsal/generate.mjs 가 원본에서 만든다.
-- 실행: supabase db query --remote --yes -o json --file supabase/scripts/bundle28_rehearsal/<이 파일> (COMMIT 없음, 마지막 SELECT 가 결과)
-- 언제: 시행 당일, 스크립트 A 를 실행하기 전에(약관 즉시 개정 전·알림을 켜기 전 상태). 표 잠금은 없지만 ROLLBACK 까지 동의 제출이 잠깐 기다릴 수 있다 — 한 호출 10초 제한. 이력 표는 쓰지 않는다.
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

SELECT pg_temp.ctx_set('src_terms', $rh_src_terms$DO $bundle28_terms_immediate$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  c_effective_date constant date := NULL;       -- 시행일 = 실행하는 한국 날짜(예: DATE '2026-12-01'). 한국 날짜와 다르면 멈춘다
  c_owner_instruction constant text := NULL;    -- 대표 지시 원문(작업 기록에 그대로 남는다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B28_TERMS_NOW';
  c_bundle constant text := 'bundle28_terms_immediate';
  -- 사전 md5(2026-12-01 운영 DB 에서 읽은 값)
  c_terms_md5 constant text := '75271f987f170878440049cc90c84284';
  c_refund_md5 constant text := '158f11638e9a58121a9248dc48fbaeef';
  c_item_terms_md5 constant text := '1cd29468957ec6eb081b99c68d3973fc';
  c_item_terms_version constant integer := 1;
  -- 숫자(데이터): 환불 일수 옛·새 값, 변경 안내에 적는 보관·받은 뒤 일수(시행 스크립트가 넣는 값과 같다 — 리허설 F 가 대조한다)
  c_refund_days_before constant integer := 30;
  c_refund_days_after constant integer := 7;
  c_hold_days constant integer := 7;
  c_after_days constant integer := 7;
  -- 기록에 사실대로 남기는 글(확인이 있는 것처럼 적지 않는다)
  c_advance_notice constant text := '사전 고지 없음(시행일 7일 전 화면 알림·30일 전 고지 모두 하지 않음)';
  c_lawyer_review constant text := '변호사 확인 없음';
  -- 시행 스크립트가 약관 상태를 가리는 글 조각·옛 표현(그 파일의 상수와 글자 그대로 같다 — 계약 시험이 대조한다)
  c_terms_clause constant text := '구매 자료를 받을 수 있는 기간은 다음과 같으며';
  c_refund_clause_format constant text := '받지 않은 자료는 구매일 다음 날부터 %s일째 되는 날 24시까지 환불을 신청할 수 있습니다.';
  c_old_pricing_phrase constant text := '30일째 되는 날까지';
  c_old_suspension_phrase constant text := '구매 뒤 30일 안';

  -- ── 이용약관(계획 10-2 초안 — 문서 본문에는 ** 를 넣지 않는다) ─────────────────────────────────────────────────────
  c_terms_anchor constant text := E'③ 회사는 운영·기술상 필요한 경우 서비스의 일부를 바꾸거나 점검할 수 있으며, 회원에게 불리한 중요한 변경은 미리 알립니다.\n\n## 제6조(크레딧)';
  c_terms_article constant text := concat_ws(E'\n',
    $q$④ 구매 자료를 받을 수 있는 기간은 다음과 같으며, 일수는 상품 화면과 결제 화면에 표시합니다. 구매할 때 표시된 일수가 그 구매에 적용됩니다.$q$,
    $q$1. 구매한 자료는 구매일 다음 날부터 세어 표시된 보관 기간의 마지막 날 24시(한국 시간)까지 자료 보관함에서 처음 받을 수 있습니다. 그때까지 한 번도 받지 않은 자료는 그 뒤에는 받을 수 없습니다.$q$,
    $q$2. 한 주문의 자료 가운데 하나라도 받으면, 처음 받은 날의 다음 날부터 세어 표시된 다운로드 기간의 마지막 날 24시까지 그 주문의 자료를 다시 받을 수 있습니다. 전체 패키지는 한 주문으로 보며, 자료 하나를 받으면 패키지에 든 모든 자료에 같은 기간이 적용됩니다. 장바구니에서 여러 자료를 함께 결제한 경우에는 자료마다(전체 패키지는 패키지마다) 따로 한 주문으로 봅니다.$q$,
    $q$3. 위 기간이 지나면 받을 수 없습니다. 이미 내려받은 파일은 제7조의 범위 안에서 계속 이용할 수 있습니다.$q$,
    $q$4. 구매할 때 다운로드 기간이 표시되지 않았던 자료에는 기간을 두지 않습니다.$q$,
    $q$5. 회사가 일수를 바꾸는 경우 바뀐 일수는 그 뒤의 구매부터 적용합니다.$q$);
  -- 부칙: 옛 문장(약관 전체의 시행일)은 그대로 두고 다음 줄에 이번 조항의 시행일만. 새 문장에 '2026년 11월 23일'을 다시 쓰지 않는다(10번 VERIFY 의 옛 표현).
  c_terms_old_effective constant text := '이 약관은 2026년 11월 23일부터 시행합니다.';
  c_terms_effective_format constant text := '제5조 ④와 취소/환불정책 3-2절 ①·③의 개정 내용은 %s부터 시행합니다.';
  -- ── 취소/환불정책 3-2절(①은 첫 문장 뒤에 이어 붙인다 — 날짜는 시행일, 숫자는 위 상수) ──────────────────────────────────
  c_refund_rest_format constant text := ' 이 조항 시행(%1$s) 전에 구매한 자료는 종전 기간(구매일 다음 날부터 %2$s일째 되는 날 24시)까지 신청할 수 있고, 시행 뒤의 구매라도 결제 화면에 이보다 긴 환불 기간이 표시되었던 구매는 그 표시된 기간까지 신청할 수 있습니다. 환불 기간이 지나면 받지 않은 자료도 단순 변심으로는 환불할 수 없습니다.';
  c_refund3_old constant text := '환불 뒤에는 이미 받은 자료만 받을 수 있습니다.';
  c_refund3_new constant text := '환불 뒤에는 이미 받은 자료만 받을 수 있습니다(다운로드 기간이 있는 자료는 그 기간 안에서).';
  -- ── 가입 동의 항목 terms: 줄 하나(한 줄 안에 ** — 동의 화면에 늘 보인다)와 변경 안내(계획 16-2 의 4) ───────────────────
  c_item_anchor constant text := '- 구매한 자료는 본인 수업용 인쇄·배포에만 쓸 수 있고, 파일 공유·재판매·온라인 게시는 할 수 없습니다.';
  c_item_line_format constant text := '- **구매할 때 다운로드 기간이 표시된 자료는 받을 수 있는 기간이 정해져 있습니다.** 표시된 보관 기간 안에 처음 받아야 하고(받지 않으면 그 뒤에는 받을 수 없습니다), 한 주문의 자료를 하나라도 받으면 표시된 다운로드 기간 동안만 그 주문의 자료를 다시 받을 수 있습니다. 받지 않은 자료의 환불은 구매할 때 표시된 환불 기간까지 신청할 수 있습니다(이 조항 시행 뒤에는 구매일 다음 날부터 %1$s일째 되는 날까지이고, 구매할 때 더 긴 기간이 표시되었으면 그 기간까지). 이 조항 시행 전에 구매한 자료는 기한 없이 받을 수 있고 환불 신청 기간도 종전 그대로입니다(이용약관 제5조, 취소/환불정책 3-2절).';
  c_note_format constant text := '이용약관 제5조에 구매 자료의 다운로드 기간 조항(④)을 더했습니다. 구매할 때 다운로드 기간이 표시된 자료는 표시된 보관 기간의 마지막 날까지 처음 받아야 하고(그때까지 받지 않으면 그 뒤에는 받을 수 없습니다), 한 주문의 자료를 하나라도 받으면 처음 받은 날의 다음 날부터 표시된 다운로드 기간의 마지막 날까지만 그 주문의 자료를 다시 받을 수 있습니다(%1$s 기준 보관 %2$s일, 받은 뒤 %3$s일). 이미 내려받은 파일은 기간이 지난 뒤에도 계속 쓸 수 있습니다. 취소/환불정책 3-2절에서 받지 않은 자료의 환불 신청 기간을 구매일 다음 날부터 %4$s일째 되는 날까지에서 %5$s일째 되는 날까지로 줄였습니다. 이 조항 시행(%1$s) 전에 구매한 자료는 기한 없이 받을 수 있고 환불 신청 기간도 종전(%4$s일) 그대로이며, 시행 뒤의 구매라도 결제 화면에 더 긴 환불 기간이 표시되었던 구매는 그 기간까지 신청할 수 있습니다.';
  -- ── 옛 환불 기간 표현 [옛 조각, 새 조각](계획 16-2 의 5 — 숫자를 다시 박지 않는다) ─────────────────────────────────────
  c_pricing_old constant text := '자료를 받지 않았을 때 구매일 다음 날부터 30일째 되는 날까지';
  c_pricing_new constant text := '받지 않은 자료에 한해 구매할 때 안내된 환불 기간까지';
  c_suspension_old constant text := '구매 뒤 30일 안';
  c_suspension_new constant text := '구매할 때 안내된 환불 기간 안';
  c_suspension_line_anchor constant text := '기한이 걱정되시면';
  c_suspension_line constant text := '다운로드 기간이 있는 자료는 이용이 제한된 동안에도(다운로드가 제한된 경우 포함) 그 기간이 그대로 지나갑니다.';
  c_decline_old constant text := '자료 보관함에서 받을 수 있습니다.';
  c_decline_new constant text := '자료 보관함에서 받을 수 있습니다(다운로드 기간이 있는 자료는 그 기간 안에서).';
  c_template_old constant text := '구매 후 30일이 지났습니다';
  c_template_new constant text := '구매할 때 안내된 환불 기간이 지났습니다';
  -- 글자 수·형식 한도(TS 와 같은 값: src/lib/pricing-page-content.ts · src/lib/signup-consent.ts · save_member_suspension_policy)
  c_pricing_line_max constant integer := 400;
  c_pricing_items_max constant integer := 12;
  c_decline_max constant integer := 500;
  c_suspension_text_max constant integer := 1000;

  v_today date := (now() AT TIME ZONE 'Asia/Seoul')::date;
  v_date text;
  v_actor uuid;
  v_footer jsonb;
  v_footer_before jsonb;
  v_terms text;
  v_refund text;
  v_terms_new text;
  v_refund_new text;
  v_refund1_old text;
  v_refund1_new text;
  v_item public.signup_consent_items%ROWTYPE;
  v_item_privacy public.signup_consent_items%ROWTYPE;
  v_item_age14 public.signup_consent_items%ROWTYPE;
  v_item_marketing public.signup_consent_items%ROWTYPE;
  v_item_content text;
  v_item_line text;
  v_note text;
  v_save jsonb;
  v_upcoming jsonb;
  v_market jsonb;
  v_point jsonb;
  v_fp_market text;
  v_fp_point text;
  v_pricing jsonb;
  v_pricing_items jsonb;
  v_pricing_items_new jsonb;
  v_pricing_index integer;
  v_susp jsonb;
  v_susp_new jsonb;
  v_susp_saved jsonb;
  v_login_new text;
  v_deadlines_new text;
  v_consent_texts jsonb;
  v_decline_new text;
  v_tpl public.support_reply_templates%ROWTYPE;
  v_tpl_body_new text;
  v_tpl_count integer;
  v_snap_before integer;
  v_audit_before jsonb;
  v_audit_after jsonb;
  v_ok_before integer;
  v_eligible integer;
  v_gated integer;
  v_count integer;
  v_text text;
BEGIN
  -- 1. 상수·날짜 ────────────────────────────────────────────────────────────────────────────────────────────────
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_effective_date IS NULL OR c_effective_date <> v_today THEN
    RAISE EXCEPTION '%: c_effective_date (%) must be the KST date of the run (%)', c_tag, c_effective_date, v_today;
  END IF;
  IF c_owner_instruction IS NULL OR btrim(c_owner_instruction) = '' THEN
    RAISE EXCEPTION '%: c_owner_instruction is empty — write the owner instruction as said', c_tag;
  END IF;
  v_date := to_char(c_effective_date, 'YYYY"년" FMMM"월" FMDD"일"');

  -- 2. 사전 검사 ─────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_upcoming FROM public.system_settings WHERE key = 'policy_upcoming_documents';
  IF v_upcoming IS NOT NULL AND (v_upcoming ->> 'status') = 'upcoming' THEN
    RAISE EXCEPTION '%: a policy revision is in its notice period (policy_upcoming_documents upcoming) — documents are locked', c_tag;
  END IF;
  IF to_regprocedure('public.market_purchase_download_hold_days()') IS NULL OR to_regprocedure('public.market_purchase_download_after_days()') IS NULL
     OR (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
          AND ((table_name = 'market_purchase_orders' AND column_name IN ('refund_period_days', 'download_hold_days', 'download_after_days', 'download_expires_at'))
            OR (table_name = 'market_purchase_notice_acks' AND column_name IN ('download_hold_days', 'download_after_days')))) <> 6 THEN
    RAISE EXCEPTION '%: bundle 28 migration (20261228100000) not applied', c_tag;
  END IF;
  IF EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.status = 'pending') THEN
    RAISE EXCEPTION '%: pending withdrawal request exists (the notice text reads the terms version)', c_tag;
  END IF;
  IF public.market_purchase_refund_days() IS DISTINCT FROM c_refund_days_before THEN
    RAISE EXCEPTION '%: refundDays is % (the change note says the previous period is %)', c_tag, public.market_purchase_refund_days(), c_refund_days_before;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content' FOR UPDATE;
  v_footer_before := v_footer;
  v_terms := v_footer #>> '{policyDocuments,serviceTerms,content}';
  v_refund := v_footer #>> '{policyDocuments,refundPolicy,content}';
  IF md5(v_terms) IS DISTINCT FROM c_terms_md5 OR md5(v_refund) IS DISTINCT FROM c_refund_md5 THEN
    RAISE EXCEPTION '%: policy documents changed since the draft (terms %, refund %)', c_tag, md5(v_terms), md5(v_refund);
  END IF;
  SELECT * INTO v_item FROM public.signup_consent_items WHERE key = 'terms';
  SELECT * INTO v_item_privacy FROM public.signup_consent_items WHERE key = 'privacy';
  SELECT * INTO v_item_age14 FROM public.signup_consent_items WHERE key = 'age14';
  SELECT * INTO v_item_marketing FROM public.signup_consent_items WHERE key = 'marketing';
  IF v_item.id IS NULL OR v_item.version <> c_item_terms_version OR md5(v_item.content) <> c_item_terms_md5
     OR NOT (v_item.required AND v_item.is_active AND v_item.policy_slug = 'service') THEN
    RAISE EXCEPTION '%: terms consent item changed since the draft (v% %)', c_tag, v_item.version, md5(v_item.content);
  END IF;

  -- 3. 새 글 만들기(바꿀 글·끼워 넣을 자리가 각각 정확히 1번) ─────────────────────────────────────────────────────────
  IF (length(v_terms) - length(replace(v_terms, c_terms_anchor, ''))) / length(c_terms_anchor) <> 1
     OR (length(v_terms) - length(replace(v_terms, E'## 부칙\n' || c_terms_old_effective, ''))) / length(E'## 부칙\n' || c_terms_old_effective) <> 1
     OR (length(v_terms) - length(replace(v_terms, c_terms_old_effective, ''))) / length(c_terms_old_effective) <> 1
     OR strpos(v_terms, c_terms_clause) > 0 THEN
    RAISE EXCEPTION '%: serviceTerms article 5 ③ / 부칙 not found exactly once (or the clause is already there)', c_tag;
  END IF;
  v_terms_new := replace(replace(v_terms,
    c_terms_anchor, replace(c_terms_anchor, E'\n\n## 제6조(크레딧)', E'\n' || c_terms_article || E'\n\n## 제6조(크레딧)')),
    E'## 부칙\n' || c_terms_old_effective, E'## 부칙\n' || c_terms_old_effective || E'\n' || format(c_terms_effective_format, v_date));

  v_refund1_old := '① ' || format(c_refund_clause_format, c_refund_days_before);
  v_refund1_new := '① ' || format(c_refund_clause_format, c_refund_days_after) || format(c_refund_rest_format, v_date, c_refund_days_before);
  IF (length(v_refund) - length(replace(v_refund, v_refund1_old, ''))) / length(v_refund1_old) <> 1
     OR (length(v_refund) - length(replace(v_refund, c_refund3_old, ''))) / length(c_refund3_old) <> 1 THEN
    RAISE EXCEPTION '%: refundPolicy 3-2 ① / ③ not found exactly once', c_tag;
  END IF;
  v_refund_new := replace(replace(v_refund, v_refund1_old, v_refund1_new), c_refund3_old, c_refund3_new);

  v_item_line := format(c_item_line_format, c_refund_days_after);
  IF (length(v_item.content) - length(replace(v_item.content, c_item_anchor, ''))) / length(c_item_anchor) <> 1 THEN
    RAISE EXCEPTION '%: terms consent item anchor line not found exactly once', c_tag;
  END IF;
  v_item_content := replace(v_item.content, c_item_anchor, c_item_anchor || E'\n' || v_item_line);
  v_note := format(c_note_format, v_date, c_hold_days, c_after_days, c_refund_days_before, c_refund_days_after);

  -- 옛 환불 기간 표현: 요금제 refund_items(옛 조각이 든 줄이 정확히 1개, 그 안에 1번)
  SELECT value INTO v_pricing FROM public.system_settings WHERE key = 'pricing_page_content' FOR UPDATE;
  v_pricing_items := v_pricing -> 'refund_items';
  IF jsonb_typeof(v_pricing_items) IS DISTINCT FROM 'array'
     OR (SELECT count(*) FROM jsonb_array_elements_text(v_pricing_items) e WHERE strpos(e, c_pricing_old) > 0) <> 1 THEN
    RAISE EXCEPTION '%: pricing_page_content.refund_items old phrase not found in exactly one line', c_tag;
  END IF;
  SELECT (o - 1)::integer INTO v_pricing_index FROM jsonb_array_elements_text(v_pricing_items) WITH ORDINALITY AS e(t, o) WHERE strpos(t, c_pricing_old) > 0;
  v_text := v_pricing_items ->> v_pricing_index;
  IF (length(v_text) - length(replace(v_text, c_pricing_old, ''))) / length(c_pricing_old) <> 1 THEN
    RAISE EXCEPTION '%: pricing_page_content.refund_items old phrase appears more than once in the line', c_tag;
  END IF;
  v_pricing_items_new := jsonb_set(v_pricing_items, ARRAY[v_pricing_index::text], to_jsonb(replace(v_text, c_pricing_old, c_pricing_new)));

  -- 정지 안내 두 곳(각각 정확히 1번)과 noticeDeadlines 에 한 줄
  SELECT value INTO v_susp FROM public.system_settings WHERE key = 'member_suspension_policy';
  v_login_new := v_susp #>> '{texts,loginBlocked}';
  v_deadlines_new := v_susp #>> '{texts,noticeDeadlines}';
  IF v_login_new IS NULL OR v_deadlines_new IS NULL OR jsonb_typeof(v_susp -> 'revision') IS DISTINCT FROM 'number'
     OR (length(v_login_new) - length(replace(v_login_new, c_suspension_old, ''))) / length(c_suspension_old) <> 1
     OR (length(v_deadlines_new) - length(replace(v_deadlines_new, c_suspension_old, ''))) / length(c_suspension_old) <> 1
     OR (length(v_deadlines_new) - length(replace(v_deadlines_new, c_suspension_line_anchor, ''))) / length(c_suspension_line_anchor) <> 1
     OR strpos(v_deadlines_new, c_suspension_line) > 0 THEN
    RAISE EXCEPTION '%: member_suspension_policy texts changed since the draft', c_tag;
  END IF;
  v_login_new := replace(v_login_new, c_suspension_old, c_suspension_new);
  v_deadlines_new := replace(replace(v_deadlines_new, c_suspension_old, c_suspension_new),
    c_suspension_line_anchor, c_suspension_line || ' ' || c_suspension_line_anchor);
  v_susp_new := jsonb_set(jsonb_set(v_susp, '{texts,loginBlocked}', to_jsonb(v_login_new)), '{texts,noticeDeadlines}', to_jsonb(v_deadlines_new));

  -- 가입 동의 거절 확인(정확히 1번)
  SELECT value INTO v_consent_texts FROM public.system_settings WHERE key = 'signup_consent_texts' FOR UPDATE;
  v_text := v_consent_texts ->> 'declineConfirm';
  IF v_text IS NULL OR (length(v_text) - length(replace(v_text, c_decline_old, ''))) / length(c_decline_old) <> 1 THEN
    RAISE EXCEPTION '%: signup_consent_texts.declineConfirm changed since the draft', c_tag;
  END IF;
  v_decline_new := replace(v_text, c_decline_old, c_decline_new);

  -- 답변 템플릿: 행을 id 로 박지 않고, 숨기지 않은 템플릿 가운데 옛 조각이 든 행이 정확히 1건·그 안에 1번일 때만
  SELECT count(*) INTO v_tpl_count FROM public.support_reply_templates t WHERE t.deleted_at IS NULL AND strpos(t.body, c_template_old) > 0;
  IF v_tpl_count <> 1 THEN
    RAISE EXCEPTION '%: support reply templates with the old phrase: % (expected 1)', c_tag, v_tpl_count;
  END IF;
  SELECT * INTO v_tpl FROM public.support_reply_templates t WHERE t.deleted_at IS NULL AND strpos(t.body, c_template_old) > 0 FOR UPDATE;
  IF (length(v_tpl.body) - length(replace(v_tpl.body, c_template_old, ''))) / length(c_template_old) <> 1 THEN
    RAISE EXCEPTION '%: support reply template old phrase appears more than once', c_tag;
  END IF;
  v_tpl_body_new := replace(v_tpl.body, c_template_old, c_template_new);

  -- 실행 전 값(VERIFY 와 대조): 결제 동의 지문 두 가지, 재동의 없이 통과하던 회원 수, 사본 수, 작업 기록 건수
  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy';
  SELECT value INTO v_point FROM public.system_settings WHERE key = 'point_charge_policy';
  v_fp_market := public.build_checkout_consent_v2('market', v_market, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256';
  v_fp_point := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  SELECT count(*) INTO v_ok_before
    FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE NOT public.is_internal_admin_account(u.email) AND p.withdrawn_at IS NULL
     AND ((p.provider = 'kakao' AND p.signup_completed IS TRUE) OR (p.provider IS DISTINCT FROM 'kakao' AND u.email_confirmed_at IS NOT NULL))
     AND NOT EXISTS (SELECT 1 FROM public.consent_missing_required(p.id, '[]'::jsonb));
  SELECT count(*) INTO v_snap_before FROM public.policy_document_snapshots;
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_before
    FROM unnest(ARRAY['site_footer_save', 'signup_consent_item_save', 'member_suspension_policy_update', 'pricing_page_content_update',
                      'signup_consent_texts_update', 'support_reply_template_save']) a;

  -- 4. 저장 ─────────────────────────────────────────────────────────────────────────────────────────────────────
  -- 약관 본문(site_footer_content 는 한 번만 UPDATE — 사본 트리거가 바뀐 문서마다 1행)
  UPDATE public.system_settings
     SET value = jsonb_set(jsonb_set(value, '{policyDocuments,serviceTerms,content}', to_jsonb(v_terms_new)),
                           '{policyDocuments,refundPolicy,content}', to_jsonb(v_refund_new)),
         updated_at = now()
   WHERE key = 'site_footer_content';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION '%: site_footer_content update rows %', c_tag, v_count;
  END IF;
  -- 가입 동의 항목 terms 새 판(본문이 바뀌는 필수 항목 저장 = 판 +1, 변경 안내 기록, 작업 기록은 함수가 남김)
  v_save := public.save_signup_consent_item(v_actor, v_item.id, v_item.version, v_item.label, v_item_content, v_item.required, v_item.policy_slug,
    v_item.sort_order, v_item.is_active, v_note, v_item.updated_at, false);
  IF (v_save ->> 'after_version')::integer IS DISTINCT FROM v_item.version + 1 OR (v_save ->> 'reconsent')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION '%: terms consent item save %', c_tag, v_save;
  END IF;
  -- 요금제 환불 안내(저장 함수 없음 — 관리자 화면도 값을 바로 쓴다)
  UPDATE public.system_settings SET value = jsonb_set(value, '{refund_items}', v_pricing_items_new), updated_at = now() WHERE key = 'pricing_page_content';
  PERFORM public.record_admin_audit(v_actor, 'pricing_page_content_update', 'pricing_page_content', NULL, NULL, NULL,
    '28번 약관 즉시 개정: 환불 안내의 옛 자료 환불 기간 표현 — SQL 스크립트 supabase/scripts/20261201_bundle28_terms_immediate.sql',
    jsonb_build_object('bundle', c_bundle, 'path', 'refund_items.' || v_pricing_index), NULL);
  -- 정지 안내(저장 함수 — revision +1, 열어 둔 관리자 폼이 옛 글로 덮어쓰지 못한다)
  v_save := public.save_member_suspension_policy(v_actor, (v_susp ->> 'revision')::integer, v_susp_new);
  IF (v_save -> 'changed') IS DISTINCT FROM 'true'::jsonb THEN
    RAISE EXCEPTION '%: member_suspension_policy save %', c_tag, v_save;
  END IF;
  v_susp_saved := v_save -> 'value';
  -- 가입 동의 거절 확인
  UPDATE public.system_settings SET value = jsonb_set(value, '{declineConfirm}', to_jsonb(v_decline_new)), updated_at = now() WHERE key = 'signup_consent_texts';
  PERFORM public.record_admin_audit(v_actor, 'signup_consent_texts_update', 'system_setting', 'signup_consent_texts', NULL, NULL,
    '28번 약관 즉시 개정: 동의하지 않음 확인 창 — SQL 스크립트 supabase/scripts/20261201_bundle28_terms_immediate.sql',
    jsonb_build_object('bundle', c_bundle, 'path', 'declineConfirm'), NULL);
  -- 답변 템플릿(관리자 화면 저장과 같게 revision +1·고친 사람·고친 시각)
  UPDATE public.support_reply_templates SET body = v_tpl_body_new, revision = revision + 1, updated_by = v_actor, updated_at = now()
   WHERE id = v_tpl.id AND revision = v_tpl.revision AND deleted_at IS NULL;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION '%: support reply template update rows %', c_tag, v_count;
  END IF;
  PERFORM public.record_admin_audit(v_actor, 'support_reply_template_save', 'support_reply_template', v_tpl.id::text, NULL, NULL, NULL,
    jsonb_build_object('created', false, 'revision', v_tpl.revision + 1, 'titleLength', char_length(v_tpl.title), 'bodyLength', char_length(v_tpl_body_new),
                       'categoryId', v_tpl.category_id, 'isActive', v_tpl.is_active, 'sortOrder', v_tpl.sort_order, 'bundle', c_bundle), NULL);
  -- 작업 기록(되돌리기에 필요한 값을 모두 싣는다 — 저장 함수가 남기는 기록에는 묶음 표시가 없다)
  PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL,
    '28번 약관 즉시 개정 — 이용약관 제5조 ④·부칙, 취소/환불정책 3-2절 ①·③, 가입 동의 terms 새 판, 옛 환불 기간 표현 — SQL 스크립트 supabase/scripts/20261201_bundle28_terms_immediate.sql',
    jsonb_build_object('bundle', c_bundle,
      'before', jsonb_build_object('serviceTerms', v_terms, 'refundPolicy', v_refund),
      'before_md5', jsonb_build_object('serviceTerms', md5(v_terms), 'refundPolicy', md5(v_refund)),
      'after_md5', jsonb_build_object('serviceTerms', md5(v_terms_new), 'refundPolicy', md5(v_refund_new)),
      'consent_item', jsonb_build_object('key', v_item.key, 'before_version', v_item.version, 'after_version', v_item.version + 1,
        'before_content', v_item.content, 'after_md5', md5(v_item_content), 'note', v_note),
      'texts', jsonb_build_object(
        'pricing_refund_items', jsonb_build_object('before', v_pricing_items, 'after', v_pricing_items_new),
        'suspension_loginBlocked', jsonb_build_object('before', v_susp #> '{texts,loginBlocked}', 'after', v_susp_saved #> '{texts,loginBlocked}'),
        'suspension_noticeDeadlines', jsonb_build_object('before', v_susp #> '{texts,noticeDeadlines}', 'after', v_susp_saved #> '{texts,noticeDeadlines}'),
        'declineConfirm', jsonb_build_object('before', v_consent_texts -> 'declineConfirm', 'after', to_jsonb(v_decline_new)),
        'support_reply_template', jsonb_build_object('id', v_tpl.id, 'before', v_tpl.body, 'after', v_tpl_body_new)),
      'refund_days_before', c_refund_days_before, 'refund_days_after', c_refund_days_after,
      'download_hold_days', c_hold_days, 'download_after_days', c_after_days,
      'effective_date', v_date, 'effective_date_iso', to_char(c_effective_date, 'YYYY-MM-DD'),
      'owner_instruction', c_owner_instruction, 'advance_notice', c_advance_notice, 'lawyer_review', c_lawyer_review,
      'saved_at', to_jsonb(clock_timestamp())),
    NULL);

  -- 5. VERIFY ───────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content';
  IF (v_footer #>> '{policyDocuments,serviceTerms,content}') IS DISTINCT FROM v_terms_new
     OR (v_footer #>> '{policyDocuments,refundPolicy,content}') IS DISTINCT FROM v_refund_new THEN
    RAISE EXCEPTION 'VERIFY: saved documents differ';
  END IF;
  -- 고친 곳 밖은 그대로(약관 묶음의 다른 키·문서 메타·개인정보처리방침)
  IF (v_footer #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}')
     IS DISTINCT FROM (v_footer_before #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}') THEN
    RAISE EXCEPTION 'VERIFY: unrelated footer content changed';
  END IF;
  -- 사본: 바뀐 문서마다 1개(모두 +2), 마지막 사본 = 새 본문
  IF (SELECT count(*) FROM public.policy_document_snapshots) - v_snap_before <> 2
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'serviceTerms' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_terms_new, 'UTF8')), 'hex')
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'refundPolicy' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_refund_new, 'UTF8')), 'hex') THEN
    RAISE EXCEPTION 'VERIFY: policy document snapshots';
  END IF;
  -- 시행 스크립트의 약관 사전 검사 셋(같은 식)
  IF strpos(v_terms_new, c_terms_clause) = 0
     OR strpos(v_refund_new, format(c_refund_clause_format, c_refund_days_after)) = 0
     OR strpos(v_refund_new, format(c_refund_clause_format, c_refund_days_before)) > 0
     OR ((SELECT value FROM public.system_settings WHERE key = 'policy_upcoming_documents') ->> 'status') = 'upcoming' THEN
    RAISE EXCEPTION 'VERIFY: periods_on terms prechecks would fail';
  END IF;
  -- 새 조항 글의 꼴: ④는 ③ 다음 줄, 첫 문장에 시행 스크립트의 조각, 문서에 ** 없음, '2026년 11월 23일'은 옛 부칙 문장에만, 시행일 문장 1번
  IF position(E'\n④ ' || c_terms_clause IN v_terms_new) = 0
     OR strpos(v_terms_new, '**') > 0 OR strpos(v_refund_new, '**') > 0
     OR (length(v_terms_new) - length(replace(v_terms_new, '2026년 11월 23일', ''))) / length('2026년 11월 23일') <> 1
     OR (length(v_terms_new) - length(replace(v_terms_new, c_terms_old_effective, ''))) / length(c_terms_old_effective) <> 1
     OR (length(v_terms_new) - length(replace(v_terms_new, format(c_terms_effective_format, v_date), ''))) / length(format(c_terms_effective_format, v_date)) <> 1
     OR v_date !~ '^20[0-9]{2}년 [1-9][0-9]?월 [1-9][0-9]?일$' THEN
    RAISE EXCEPTION 'VERIFY: new clause shape (article 5 ④, no **, effective date sentence)';
  END IF;
  -- 동의 항목: terms 2판, 판 원문 = 항목(본문·변경 안내), 새 줄은 한 줄이고 ** 강조가 있다, 다른 항목 그대로
  SELECT * INTO v_item FROM public.signup_consent_items WHERE key = 'terms';
  IF v_item.version <> c_item_terms_version + 1 OR v_item.content IS DISTINCT FROM v_item_content
     OR NOT EXISTS (SELECT 1 FROM public.signup_consent_item_versions v
                     WHERE v.item_id = v_item.id AND v.version = v_item.version AND v.content = v_item.content AND v.note = v_note
                       AND v.label = v_item.label AND v.required AND v.policy_slug = 'service')
     OR (length(v_item.content) - length(replace(v_item.content, E'\n' || v_item_line || E'\n', ''))) / length(E'\n' || v_item_line || E'\n') <> 1
     OR strpos(v_item_line, E'\n') > 0 OR v_item_line NOT LIKE '- **%**%' THEN
    RAISE EXCEPTION 'VERIFY: terms consent item (v%)', v_item.version;
  END IF;
  IF (SELECT row(i.version, i.content, i.updated_at) FROM public.signup_consent_items i WHERE i.key = 'privacy')
       IS DISTINCT FROM row(v_item_privacy.version, v_item_privacy.content, v_item_privacy.updated_at)
     OR (SELECT row(i.version, i.content, i.updated_at) FROM public.signup_consent_items i WHERE i.key = 'age14')
       IS DISTINCT FROM row(v_item_age14.version, v_item_age14.content, v_item_age14.updated_at)
     OR (SELECT row(i.version, i.content, i.updated_at) FROM public.signup_consent_items i WHERE i.key = 'marketing')
       IS DISTINCT FROM row(v_item_marketing.version, v_item_marketing.content, v_item_marketing.updated_at) THEN
    RAISE EXCEPTION 'VERIFY: privacy/age14/marketing consent items changed';
  END IF;
  -- 재동의(10번 5-9 와 같은 식): 동의 대상 회원 전원이 새 판 때문에 다시 동의 대상
  v_eligible := public.consent_eligible_member_count();
  SELECT count(*) INTO v_gated
    FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE NOT public.is_internal_admin_account(u.email) AND p.withdrawn_at IS NULL
     AND ((p.provider = 'kakao' AND p.signup_completed IS TRUE) OR (p.provider IS DISTINCT FROM 'kakao' AND u.email_confirmed_at IS NOT NULL))
     AND EXISTS (SELECT 1 FROM public.consent_missing_required(p.id, '[]'::jsonb));
  IF v_gated <> v_eligible THEN
    RAISE EXCEPTION 'VERIFY: % of % eligible members still pass the consent gate after the new terms version', v_eligible - v_gated, v_eligible;
  END IF;
  -- 결제 동의 지문 그대로(약관 본문·요금제 글은 지문의 재료가 아니다)
  IF (public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'), public.market_purchase_refund_days())
        -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_market
     OR (public.build_checkout_consent_v2('point_charge', (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy'), public.point_charge_refund_days())
        -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_point THEN
    RAISE EXCEPTION 'VERIFY: checkout consent fingerprints changed';
  END IF;
  -- 요금제: 고친 줄만 바뀌고, 글자열 배열·1~12줄·줄마다 1~400자(넘으면 /pricing 의 문구 영역 전체가 그려지지 않는다)
  IF (SELECT value FROM public.system_settings WHERE key = 'pricing_page_content') IS DISTINCT FROM jsonb_set(v_pricing, '{refund_items}', v_pricing_items_new)
     OR jsonb_array_length(v_pricing_items_new) NOT BETWEEN 1 AND c_pricing_items_max
     OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_pricing_items_new) e
                 WHERE jsonb_typeof(e) <> 'string' OR char_length(btrim(e #>> '{}')) NOT BETWEEN 1 AND c_pricing_line_max)
     OR strpos(v_pricing_items_new::text, c_old_pricing_phrase) > 0 THEN
    RAISE EXCEPTION 'VERIFY: pricing_page_content.refund_items';
  END IF;
  -- 정지 안내: 저장 함수가 정리해 저장한 값 기준 — 두 키만 바뀌고 revision +1, 다른 키·분류·일수는 그대로, 키마다 1~1000자, 옛 표현 없음
  v_susp_new := (SELECT value FROM public.system_settings WHERE key = 'member_suspension_policy');
  IF v_susp_new IS DISTINCT FROM v_susp_saved
     OR (v_susp_new ->> 'revision')::integer <> (v_susp ->> 'revision')::integer + 1
     OR (v_susp_new #>> '{texts,loginBlocked}') IS DISTINCT FROM btrim(v_login_new)
     OR (v_susp_new #>> '{texts,noticeDeadlines}') IS DISTINCT FROM btrim(v_deadlines_new)
     OR ((v_susp_new -> 'texts') - 'loginBlocked' - 'noticeDeadlines') IS DISTINCT FROM ((v_susp -> 'texts') - 'loginBlocked' - 'noticeDeadlines')
     OR (v_susp_new - 'texts' - 'revision') IS DISTINCT FROM (v_susp - 'texts' - 'revision')
     OR EXISTS (SELECT 1 FROM jsonb_each_text(v_susp_new -> 'texts') t WHERE char_length(t.value) NOT BETWEEN 1 AND c_suspension_text_max)
     OR strpos(v_susp_new #>> '{texts,loginBlocked}', c_old_suspension_phrase) > 0
     OR strpos(v_susp_new #>> '{texts,noticeDeadlines}', c_old_suspension_phrase) > 0 THEN
    RAISE EXCEPTION 'VERIFY: member_suspension_policy';
  END IF;
  -- 거절 확인: 한 키만, 500자 이하
  IF (SELECT value FROM public.system_settings WHERE key = 'signup_consent_texts') IS DISTINCT FROM jsonb_set(v_consent_texts, '{declineConfirm}', to_jsonb(v_decline_new))
     OR char_length(v_decline_new) > c_decline_max THEN
    RAISE EXCEPTION 'VERIFY: signup_consent_texts.declineConfirm';
  END IF;
  -- 답변 템플릿: 본문과 revision 만(고친 사람·시각 포함)
  IF (SELECT row(t.title, t.body, t.category_id, t.sort_order, t.is_active, t.deleted_at, t.revision) FROM public.support_reply_templates t WHERE t.id = v_tpl.id)
       IS DISTINCT FROM row(v_tpl.title, v_tpl_body_new, v_tpl.category_id, v_tpl.sort_order, v_tpl.is_active, v_tpl.deleted_at, v_tpl.revision + 1)
     OR EXISTS (SELECT 1 FROM public.support_reply_templates t WHERE t.deleted_at IS NULL AND strpos(t.body, c_template_old) > 0) THEN
    RAISE EXCEPTION 'VERIFY: support reply template';
  END IF;
  -- 작업 기록: 종류마다 1건씩
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_after
    FROM unnest(ARRAY['site_footer_save', 'signup_consent_item_save', 'member_suspension_policy_update', 'pricing_page_content_update',
                      'signup_consent_texts_update', 'support_reply_template_save']) a;
  IF EXISTS (SELECT 1 FROM jsonb_each_text(v_audit_after) e WHERE e.value::integer <> (v_audit_before ->> e.key)::integer + 1)
     OR (SELECT count(*) FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = c_bundle
          AND details ->> 'lawyer_review' = c_lawyer_review AND details ->> 'advance_notice' = c_advance_notice
          AND (details ->> 'saved_at')::timestamptz >= now()) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit rows (before %, after %)', v_audit_before, v_audit_after;
  END IF;

  RAISE NOTICE 'B28_TERMS_NOW OK: effective %, serviceTerms md5 %, refundPolicy md5 %, terms consent v%, eligible members %, newly re-consent %',
    v_date, md5(v_terms_new), md5(v_refund_new), v_item.version, v_eligible, v_ok_before;
END;
$bundle28_terms_immediate$;$rh_src_terms$);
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
    ARRAY['public.market_download_reminder_candidates(text[],integer,uuid[])', 'ca28de66988897d4a327d5bb71cc72a4'],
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
  PERFORM count(*) FROM public.market_download_reminder_candidates(ARRAY(SELECT jsonb_object_keys(c_kinds)), 1, '{}');
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_on'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_REMINDER_ON OK: remind % day(s) before the last day, member_notification_texts revision % → %',
    c_reminder_days_before, v_revision, v_revision + 1;
END;
$bundle28_reminder_on$;$rh_src_reminder_on$);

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

-- ===== F: 시행 전 상태 확인과 경우 밖 값(경우가 끝난 뒤 대조) =====
DO $rh_setup_terms$
BEGIN
  IF EXISTS (SELECT 1 FROM public.system_settings WHERE key = 'market_download_reminder') THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 알림을 켜기 전(설정 행 없음) 상태에서 돌린다';
  END IF;
  IF (SELECT version FROM public.signup_consent_items WHERE key = 'terms') IS DISTINCT FROM 1 THEN
    RAISE EXCEPTION 'RH FAIL [setup] 이 리허설은 약관 즉시 개정 전(terms 1판) 상태에서 돌린다';
  END IF;
  PERFORM pg_temp.ctx_set('terms_state', concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'pricing_page_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_suspension_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'signup_consent_texts'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_notification_texts'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'market_download_reminder'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.signup_consent_item_versions),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT md5(string_agg(t.id::text || t.revision || md5(t.body), ',' ORDER BY t.id)) FROM public.support_reply_templates t),
      (SELECT md5(string_agg(o.id::text || coalesce(o.refund_period_days, 0) || coalesce(o.download_hold_days, 0) || coalesce(o.download_after_days, 0)
              || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id)) FROM public.market_purchase_orders o),
      (SELECT count(*) FROM public.market_purchase_notice_acks),
      (SELECT count(*) FROM public.admin_audit_log)));
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '약관 즉시 개정 전(terms 1판)·알림 설정 행 없음 확인');
END
$rh_setup_terms$;

DO $rh_f1$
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

    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_market_policy_md5 constant text := NULL;', format('c_market_policy_md5 constant text := %L;', pg_temp.policy_md5()), 'c_terms_mode constant text := NULL;', 'c_terms_mode constant text := ''약관과 함께'';', 'c_legal_basis constant text := NULL;', 'c_legal_basis constant text := ''rh28 리허설 근거'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';'), 'ERR B28_PERIODS_ON: service terms do not contain the download period clause yet', 'F1',
      'A 없이는 시행 스크립트가 멈춤(이용약관에 조항 없음)');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';',
      'c_effective_date constant date := NULL;', 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date - 1;',
      'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh28'';'), 'ERR B28_TERMS_NOW: c_effective_date', 'F1',
      'A: 시행일이 실행하는 한국 날짜와 다르면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';',
      'c_effective_date constant date := NULL;', 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;'),
      'ERR B28_TERMS_NOW: c_owner_instruction is empty', 'F1', 'A: 대표 지시 원문이 없으면 멈춤');
    v_o1 := pg_temp.fake_order(v_u, 'subproduct', now() - interval '1 day', v_days, NULL, NULL);   -- 시행 전 주문(환불 기간 = 지금 설정)
    v_fp0 := pg_temp.fp(pg_temp.policy());
    v_ids := (SELECT md5(string_agg(o.id::text || o.refund_period_days || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id))
                FROM public.market_purchase_orders o WHERE o.idempotency_key IS NULL OR o.idempotency_key NOT LIKE 'rh28-%');
    v_n := public.consent_eligible_member_count();
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_effective_date constant date := NULL;', 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh28 리허설 — 대표 지시 원문 자리'';'), 'OK', 'F1', '스크립트 A 실행(VERIFY 통과)');
    v_r := (SELECT md5(value #>> '{policyDocuments,serviceTerms,content}') || ' / ' || md5(value #>> '{policyDocuments,refundPolicy,content}')
              FROM public.system_settings WHERE key = 'site_footer_content');
    v_log := v_log || ('A 뒤 새 문서 md5(이용약관 / 환불정책 — 같은 날 실제 실행의 확인 조회와 대조): ' || v_r);
    v_log := v_log || pg_temp.ensure((SELECT version FROM public.signup_consent_items WHERE key = 'terms') = 2
      AND (SELECT count(*) FROM public.profiles p JOIN auth.users u ON u.id = p.id
            WHERE NOT public.is_internal_admin_account(u.email) AND p.withdrawn_at IS NULL
              AND ((p.provider = 'kakao' AND p.signup_completed IS TRUE) OR (p.provider IS DISTINCT FROM 'kakao' AND u.email_confirmed_at IS NOT NULL))
              AND EXISTS (SELECT 1 FROM public.consent_missing_required(p.id, '[]'::jsonb))) = v_n, 'F1',
      'terms 2판, 재동의 대상 수 = 동의 대상 회원 수(' || v_n || '명)');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_terms'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_effective_date constant date := NULL;', 'c_effective_date constant date := (now() AT TIME ZONE ''Asia/Seoul'')::date;', 'c_owner_instruction constant text := NULL;', 'c_owner_instruction constant text := ''rh28 리허설 — 대표 지시 원문 자리'';'), 'ERR B28_TERMS_NOW: policy documents changed', 'F1', 'A 를 두 번 돌리면 멈춤');
    v_log := v_log || pg_temp.expect(pg_temp.run_script(pg_temp.ctx('src_on'), 'c_mode constant text := NULL;', 'c_mode constant text := ''apply'';', 'c_market_policy_md5 constant text := NULL;', format('c_market_policy_md5 constant text := %L;', pg_temp.policy_md5()), 'c_terms_mode constant text := NULL;', 'c_terms_mode constant text := ''약관과 함께'';', 'c_legal_basis constant text := NULL;', 'c_legal_basis constant text := ''rh28 리허설 근거'';', 'c_deployed_commit constant text := NULL;', 'c_deployed_commit constant text := ''0123abc'';'), 'OK', 'F1', '시행 스크립트(기간 켜기 블록)');
    v_log := v_log || pg_temp.expect(pg_temp.try_sql(pg_temp.ctx('src_reminder_on')), 'OK', 'F1', '시행 스크립트(알림 블록)');
    v_p1 := pg_temp.policy();
    v_fp1 := pg_temp.fp(v_p1);
    v_log := v_log || pg_temp.ensure(v_p1 -> 'downloadHoldDays' = '7' AND v_p1 -> 'downloadAfterDays' = '7' AND v_p1 -> 'refundDays' = '7'
      AND v_fp1 = '48fdcb09ae00c7f16b46361ffe332154bd19a4c31a1e8a5172d550122979a9f1', 'F1', '세 숫자 7·7·7, 새 지문 = TS 고정 벡터의 지문: ' || coalesce(v_fp1, 'NULL'));
    v_p2 := (SELECT details FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate' ORDER BY created_at DESC LIMIT 1);
    v_log := v_log || pg_temp.ensure((v_p2 -> 'download_hold_days') = (v_p1 -> 'downloadHoldDays') AND (v_p2 -> 'download_after_days') = (v_p1 -> 'downloadAfterDays')
      AND (v_p2 -> 'refund_days_after') = (v_p1 -> 'refundDays') AND (v_p2 ->> 'refund_days_before')::integer = v_days
      AND v_p2 ->> 'lawyer_review' = '변호사 확인 없음' AND strpos(v_p2 ->> 'advance_notice', '사전 고지 없음') = 1, 'F1',
      '변경 안내에 적은 일수(작업 기록) = 시행 스크립트가 넣은 세 숫자, 옛 환불 일수 = 시행 전 설정, 기록에 사전 고지 없음·변호사 확인 없음');
    v_log := v_log || pg_temp.ensure(public.market_download_reminder_days_before() = 1
      AND ((SELECT value FROM public.system_settings WHERE key = 'member_notification_texts') -> 'kinds') ?& ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'], 'F1',
      '알림 설정 행(하루 전)과 알림 글 두 종류');
    -- 열어 둔 장바구니(옛 지문)는 다시 동의, 새 동의로 만든 주문은 7·7·7 과 기한이 찍힌다
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, gen_random_uuid(), v_fp0, NULL), 'NOTICE_CHANGED', 'F1', '시행 전 지문으로 결제하면 NOTICE_CHANGED');
    v_key := gen_random_uuid();
    v_log := v_log || pg_temp.code(public.record_purchase_notice_ack(v_a, v_key, v_fp1, NULL), 'OK', 'F1', '새 지문으로 동의 기록');
    INSERT INTO public.market_checkout_batches (id, user_id, mode, idempotency_key, request_payload, total_credits, result_payload)
    VALUES (gen_random_uuid(), v_a, 'cart', v_key, '{}'::jsonb, 10, '{}'::jsonb) RETURNING id INTO v_o5;
    INSERT INTO public.market_purchase_orders (workspace_subject, user_id, item_id, purchase_type, idempotency_key, checkout_batch_id)
    VALUES (pg_temp.ctx('subject'), v_a, pg_temp.uid('item'), 'subproduct', 'rh28-' || v_key::text, v_o5) RETURNING id INTO v_o2;
    v_o := pg_temp.ord(v_o2);
    v_log := v_log || pg_temp.ensure(v_o.refund_period_days = 7 AND v_o.download_hold_days = 7 AND v_o.download_after_days = 7
      AND v_o.download_expires_at = pg_temp.deadline(v_o.created_at, 7)
      AND v_o.download_expires_at = public.market_refund_deadline(v_o.created_at, v_o.refund_period_days), 'F1',
      '시행 뒤 동의 → 새 주문에 7·7·7 과 기한(구매일 + 보관 일수 = 환불 마감과 같은 시각)');
    v_log := v_log || pg_temp.ensure((pg_temp.ord(v_o1)).refund_period_days = v_days AND (pg_temp.ord(v_o1)).download_expires_at IS NULL
      AND (SELECT md5(string_agg(o.id::text || o.refund_period_days || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id))
             FROM public.market_purchase_orders o WHERE o.idempotency_key IS NULL OR o.idempotency_key NOT LIKE 'rh28-%') IS NOT DISTINCT FROM v_ids, 'F1',
      '이미 있는 주문은 그대로(환불 기간·기한 없음 — 주문에 고정된 값)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'F1', m FROM unnest(v_log) m;
END
$rh_f1$;

DO $rh_leftover_terms$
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

    v_log := v_log || pg_temp.ensure((concat_ws('|',
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'site_footer_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'pricing_page_content'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_suspension_policy'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'signup_consent_texts'),
      (SELECT md5(value::text) FROM public.system_settings WHERE key = 'member_notification_texts'),
      (SELECT count(*) FROM public.system_settings WHERE key = 'market_download_reminder'),
      (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i),
      (SELECT count(*) FROM public.signup_consent_item_versions),
      (SELECT count(*) FROM public.policy_document_snapshots),
      (SELECT md5(string_agg(t.id::text || t.revision || md5(t.body), ',' ORDER BY t.id)) FROM public.support_reply_templates t),
      (SELECT md5(string_agg(o.id::text || coalesce(o.refund_period_days, 0) || coalesce(o.download_hold_days, 0) || coalesce(o.download_after_days, 0)
              || coalesce(o.download_expires_at::text, '-'), ',' ORDER BY o.id)) FROM public.market_purchase_orders o),
      (SELECT count(*) FROM public.market_purchase_notice_acks),
      (SELECT count(*) FROM public.admin_audit_log))) IS NOT DISTINCT FROM pg_temp.ctx('terms_state')
      AND (SELECT count(*) FROM public.market_purchase_orders WHERE idempotency_key LIKE 'rh28-%') = 0, 'Z',
      '문서·설정·동의 항목·판 원문·사본 수·템플릿·주문·동의 기록·작업 기록은 경우 밖에서 바뀌지 않음(ROLLBACK 전, 사본 일련번호는 세지 않음)');
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT 'Z', m FROM unnest(v_log) m;
END
$rh_leftover_terms$;

SELECT n, test, msg, payload FROM _rh_log ORDER BY n;
ROLLBACK;
