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
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';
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
