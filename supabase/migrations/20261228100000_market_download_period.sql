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
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';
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
