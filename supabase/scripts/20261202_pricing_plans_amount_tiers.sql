-- 충전 요금제를 금액 단계 6개로 바꾼다(대표 결정 2026-12-02).
-- 대표의 말 그대로: "요금제를 이렇게 세팅해줘 1만원 추가 0%, 그리고 1만원이외에는 각각 정수로 % 더 주면 돼. 3만원, 5만원, 10만원, 15만원, 20만원,
--   예를 들어 3만원 3%, 5만원 5% 이렇게. 요금제 이름은 없애줘.(starter, basic , pro)"
-- 작업 책임자의 해석(대표 말이 아니다): 10만원 10%·15만원 15%·20만원 20%. 기준은 결제 금액 1원 = 1크레딧이고 받는 크레딧 = 금액 + 금액 × %.
--   상품명 열은 비울 수 없고(NOT NULL) 결제 내역·결제창 상품명·관리자 화면이 쓰므로, 이름을 'N원 충전'으로 둔다(Starter·Basic·Pro 를 쓰지 않는다).
--   충전 화면은 상품명을 그리지 않는다(src/app/pricing/pricing-client.tsx — 같은 날 코드 변경). 설명·배지·강조는 넣지 않는다.
-- 마이그레이션이 아니다(적용 이력에 넣지 않는다). 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다. c_mode = 'apply'(NULL 이면 멈춤).
-- 하는 일(한 거래):
--   1. 지금 판매 중인 요금제가 아래 c_old(이름·금액·크레딧)와 정확히 같을 때만 돈다(관리자가 고친 요금제를 덮지 않는다).
--   2. 옛 요금제는 지우지 않고 판매를 끈다(is_active = false). 결제 시도·결제 내역·주문·크레딧 출처가 가리키고 있어 지우면 안 된다.
--   3. 새 요금제 6개를 넣는다(c_new — 금액·% 는 이 파일의 데이터다. 코드에는 숫자가 없다).
--   4. 관리자 화면에서 했을 때와 같은 작업 기록: pricing_plan_status_change(옛 요금제마다)·pricing_plan_create(새 요금제마다), bundle 'pricing_plans_amount_tiers'.
-- VERIFY: 판매 중인 요금제가 새 6개뿐, 금액은 1,000원 이상·1회 충전 한도(제약 pricing_plans_price_charge_limit) 이하,
--   보너스 % 가 정수이고 화면 계산식(내림한 (크레딧 − 금액) ÷ 금액 × 100)으로도 같은 값, 옛 요금제는 값이 그대로이고 판매만 꺼짐.
-- 화면: /pricing 은 요청마다 다시 읽으므로 바로 바뀐다. 열어 둔 충전 화면에서 옛 요금제로 결제를 시작하면 주문 단계에서 거절된다(판매 꺼짐).
-- 되돌리기: 새 6개의 is_active 를 false 로, 옛 3개(Starter·Basic·Pro)를 true 로(관리자 > 요금제의 판매 상태 스위치로도 할 수 있다).
--   새 요금제로 결제가 생긴 뒤에는 그 요금제를 지우지 않는다(끄기만 한다).
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $pricing_plans_amount_tiers$
DECLARE
  c_mode constant text := NULL;                 -- 'apply'
  c_tag constant text := 'PRICING_TIERS';
  c_bundle constant text := 'pricing_plans_amount_tiers';
  -- 지금 판매 중이어야 하는 요금제(이름·금액·크레딧). 다르면 멈춘다.
  c_old constant jsonb := '[
    {"name": "Starter", "price": 9900, "credits": 10000},
    {"name": "Basic", "price": 29900, "credits": 33000},
    {"name": "Pro", "price": 49900, "credits": 65000}
  ]';
  -- 새 요금제(금액·보너스 % — 데이터). 이름은 금액으로 만든다.
  c_new constant jsonb := '[
    {"price": 10000, "bonus_percent": 0},
    {"price": 30000, "bonus_percent": 3},
    {"price": 50000, "bonus_percent": 5},
    {"price": 100000, "bonus_percent": 10},
    {"price": 150000, "bonus_percent": 15},
    {"price": 200000, "bonus_percent": 20}
  ]';
  c_name_format constant text := '%s원 충전';
  c_min_price constant integer := 1000;           -- 관리자 저장 검사와 같은 하한(src/lib/payment-constants.ts MIN_POINT_CHARGE_AMOUNT)
  v_actor uuid;
  v_limit integer;
  v_row record;
  v_plan public.pricing_plans%ROWTYPE;
  v_price integer;
  v_pct integer;
  v_credits integer;
  v_order integer := 0;
  v_count integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF to_regprocedure('public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)') IS NULL THEN
    RAISE EXCEPTION '%: record_admin_audit not found', c_tag;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;

  LOCK TABLE public.pricing_plans IN SHARE ROW EXCLUSIVE MODE;

  -- 1회 충전 한도는 표의 제약에서 읽는다(숫자를 이 파일에 따로 적지 않는다)
  SELECT (regexp_match(pg_get_constraintdef(c.oid), 'price <= (\d+)'))[1]::integer INTO v_limit
    FROM pg_constraint c WHERE c.conrelid = 'public.pricing_plans'::regclass AND c.conname = 'pricing_plans_price_charge_limit';
  IF v_limit IS NULL THEN
    RAISE EXCEPTION '%: charge limit constraint not found', c_tag;
  END IF;

  -- 사전 검사: 판매 중인 요금제 = c_old
  IF (SELECT jsonb_agg(jsonb_build_object('name', p.name, 'price', p.price, 'credits', p.credits) ORDER BY p.price)
        FROM public.pricing_plans p WHERE p.is_active)
     IS DISTINCT FROM (SELECT jsonb_agg(jsonb_build_object('name', o ->> 'name', 'price', (o ->> 'price')::integer, 'credits', (o ->> 'credits')::integer)
                                        ORDER BY (o ->> 'price')::integer) FROM jsonb_array_elements(c_old) o) THEN
    RAISE EXCEPTION '%: active plans differ from the expected Starter/Basic/Pro — nothing changed', c_tag;
  END IF;
  -- 새 금액이 이미 있는 요금제(꺼진 것 포함)와 겹치면 멈춘다
  IF EXISTS (SELECT 1 FROM public.pricing_plans p JOIN jsonb_array_elements(c_new) n ON (n ->> 'price')::integer = p.price) THEN
    RAISE EXCEPTION '%: a plan with one of the new prices already exists', c_tag;
  END IF;
  -- 새 요금제 값 검사: 금액 범위, % 는 0 이상 정수, 보너스 크레딧이 정수로 떨어짐
  FOR v_row IN SELECT n FROM jsonb_array_elements(c_new) n LOOP
    IF jsonb_typeof(v_row.n -> 'price') <> 'number' OR jsonb_typeof(v_row.n -> 'bonus_percent') <> 'number'
       OR (v_row.n ->> 'price')::numeric <> trunc((v_row.n ->> 'price')::numeric)
       OR (v_row.n ->> 'bonus_percent')::numeric <> trunc((v_row.n ->> 'bonus_percent')::numeric) THEN
      RAISE EXCEPTION '%: price and bonus_percent must be integers (%)', c_tag, v_row.n;
    END IF;
    v_price := (v_row.n ->> 'price')::integer;
    v_pct := (v_row.n ->> 'bonus_percent')::integer;
    IF v_price < c_min_price OR v_price > v_limit OR v_pct < 0 OR (v_price::bigint * v_pct) % 100 <> 0 THEN
      RAISE EXCEPTION '%: invalid plan (price %, bonus %, limit %)', c_tag, v_price, v_pct, v_limit;
    END IF;
  END LOOP;

  -- 옛 요금제: 판매 끄기(지우지 않는다)
  FOR v_plan IN SELECT * FROM public.pricing_plans p WHERE p.is_active ORDER BY p.sort_order, p.price LOOP
    UPDATE public.pricing_plans SET is_active = false WHERE id = v_plan.id;
    PERFORM public.record_admin_audit(v_actor, 'pricing_plan_status_change', 'pricing_plan', v_plan.id::text, NULL, NULL,
      '충전 요금제를 금액 단계 6개로 바꿈(대표 결정 2026-12-02) — SQL 스크립트 supabase/scripts/20261202_pricing_plans_amount_tiers.sql',
      jsonb_build_object('bundle', c_bundle, 'name', v_plan.name, 'is_active', false), NULL);
  END LOOP;

  -- 새 요금제 6개(옛 요금제 뒤 순서로)
  SELECT COALESCE(max(sort_order), 0) INTO v_order FROM public.pricing_plans;
  FOR v_row IN SELECT n FROM jsonb_array_elements(c_new) n ORDER BY (n ->> 'price')::integer LOOP
    v_price := (v_row.n ->> 'price')::integer;
    v_pct := (v_row.n ->> 'bonus_percent')::integer;
    v_credits := v_price + (v_price::bigint * v_pct / 100)::integer;
    v_order := v_order + 1;
    INSERT INTO public.pricing_plans (name, price, credits, description, is_active, sort_order, badge_text, is_highlighted, discount_text)
    VALUES (format(c_name_format, to_char(v_price, 'FM999,999,999')), v_price, v_credits, NULL, true, v_order, NULL, false, NULL)
    RETURNING * INTO v_plan;
    PERFORM public.record_admin_audit(v_actor, 'pricing_plan_create', 'pricing_plan', v_plan.id::text, NULL, NULL,
      '충전 요금제를 금액 단계 6개로 바꿈(대표 결정 2026-12-02) — SQL 스크립트 supabase/scripts/20261202_pricing_plans_amount_tiers.sql',
      jsonb_build_object('bundle', c_bundle, 'before', NULL, 'bonus_percent', v_pct,
        'after', jsonb_build_object('id', v_plan.id, 'name', v_plan.name, 'price', v_plan.price, 'credits', v_plan.credits, 'is_active', v_plan.is_active,
                                    'badge_text', v_plan.badge_text, 'discount_text', v_plan.discount_text)), NULL);
  END LOOP;

  -- VERIFY
  IF (SELECT jsonb_agg(jsonb_build_object('price', p.price, 'bonus_percent', floor((p.credits - p.price)::numeric / p.price * 100)::integer) ORDER BY p.price)
        FROM public.pricing_plans p WHERE p.is_active)
     IS DISTINCT FROM (SELECT jsonb_agg(jsonb_build_object('price', (n ->> 'price')::integer, 'bonus_percent', (n ->> 'bonus_percent')::integer)
                                        ORDER BY (n ->> 'price')::integer) FROM jsonb_array_elements(c_new) n) THEN
    RAISE EXCEPTION 'VERIFY: active plans are not the six new tiers';
  END IF;
  IF EXISTS (SELECT 1 FROM public.pricing_plans p WHERE p.is_active
              AND (p.credits < p.price OR (p.credits - p.price)::bigint * 100 % p.price <> 0 OR p.price NOT BETWEEN c_min_price AND v_limit
                   OR p.name ~* 'starter|basic|pro' OR p.description IS NOT NULL OR p.badge_text IS NOT NULL OR p.is_highlighted)) THEN
    RAISE EXCEPTION 'VERIFY: a new plan has an unexpected value';
  END IF;
  SELECT count(*) INTO v_count FROM public.pricing_plans p JOIN jsonb_array_elements(c_old) o
      ON o ->> 'name' = p.name AND (o ->> 'price')::integer = p.price AND (o ->> 'credits')::integer = p.credits AND p.is_active IS FALSE;
  IF v_count <> jsonb_array_length(c_old) THEN
    RAISE EXCEPTION 'VERIFY: old plans must be kept unchanged and turned off (%)', v_count;
  END IF;
  RAISE NOTICE '% OK: % old plans turned off, % new plans on (limit %)', c_tag, jsonb_array_length(c_old), jsonb_array_length(c_new), v_limit;
END
$pricing_plans_amount_tiers$;

COMMIT;

SELECT name, price, credits, credits - price AS bonus_credits, floor((credits - price)::numeric / price * 100)::integer AS bonus_percent, is_active, sort_order
  FROM public.pricing_plans ORDER BY is_active DESC, price;
