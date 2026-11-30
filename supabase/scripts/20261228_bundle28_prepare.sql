-- 28번 묶음 준비 스크립트: 장바구니 '이미 보유' 안내 문구 cartAlreadyOwnedNotice 한 키를 넣는다(숫자 없는 글).
-- 근거: 계획 docs/plan-bundle28-download-period.md 8-2 ⑨·12-1 의 8·12-4 의 4단계. 마이그레이션이 아니다(적용 이력에 넣지 않는다).
-- 언제: 28번 마이그레이션(20261228100000) 적용 뒤, 코드 push 전. 옛 코드는 이 키를 모르므로 보이는 변화가 없다
--   (SQL 동의 함수도 모르는 최상위 키는 보지 않는다 — 지문이 그대로인지 아래 VERIFY 가 본다).
-- 실행 방식: 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다(대표 승인 뒤). c_mode = 'apply'(NULL 이면 멈춤),
--   c_market_policy_md5 = 실행 직전에 읽은 md5(value::text). 실행 전부터 끝까지 관리자 구매 고지 저장 금지.
--   읽기: SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy';
-- 사전 검사: 두 동의 함수가 28번 값·장바구니 문구 함수와 작업 기록 함수가 그대로, 정책 값 md5, 키가 아직 없음(있으면 멈춤 — 다시 돌리지 않는다).
-- 하는 일: cartAlreadyOwnedNotice 추가, version +1. 다른 키는 건드리지 않는다. 문구는 초안이고 대표가 관리자 '구매 고지' 카드에서 고친다.
-- VERIFY: 자료·충전 동의 지문과 장바구니 문구 지문이 실행 전과 같음, 더한 키와 version 말고는 그대로.
-- 작업 기록: market_purchase_policy_update(before·after 전체, bundle 'bundle28_prepare').
-- 화면 캐시: SQL 은 캐시를 비우지 못한다 — 실행 뒤 최대 60초 동안 옛 값이 보일 수 있다. 열어 둔 관리자 폼은 새로고침한다(version 이 올랐다).
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle28_prepare$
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
$bundle28_prepare$;

COMMIT;

-- 확인 조회(읽기만): 키·편집 번호·정책 값 md5 와 이 스크립트의 마지막 기록
SELECT s.value ->> 'cartAlreadyOwnedNotice' AS cart_already_owned_notice, s.value -> 'version' AS version, md5(s.value::text) AS value_md5,
       (SELECT a.created_at FROM public.admin_audit_log a WHERE a.target_id = s.key AND a.details ->> 'bundle' = 'bundle28_prepare'
         ORDER BY (a.details ->> 'saved_at')::timestamptz DESC LIMIT 1) AS last_script_audit
  FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
