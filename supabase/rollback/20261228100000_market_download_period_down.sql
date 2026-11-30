-- 28번 묶음 되돌리기: supabase/migrations/20261228100000_market_download_period.sql 의 함수·트리거만 걷어 낸다(계획 docs/plan-bundle28-download-period.md 12-1 의 10·12-5).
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
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';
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
