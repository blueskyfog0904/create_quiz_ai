-- 28번 묶음 끄기 스크립트: 자료 다운로드 기간(보관 일수·받은 뒤 일수)을 끈다. 새 구매는 다시 기한 없음이 된다.
-- 근거: 계획 docs/plan-bundle28-download-period.md 12-1 의 8·12-5. 마이그레이션이 아니다(적용 이력에 넣지 않는다).
-- 이미 주문에 찍힌 값은 건드리지 않는다 — 기한이 찍힌 주문은 끈 뒤에도 서버가 그 기한대로 막는다(풀려면 대표 승인 뒤 별도 UPDATE: 세 열을 함께 NULL 로).
-- 되돌릴 때의 순서(계획 12-5): ① 이 스크립트(값 먼저) → ② 코드 되돌리기(Vercel 에서 이전 배포로 되돌리는 것 포함) → ③ DB down.
--   코드까지 되돌릴 계획이면 환불 기간을 시행 전 값으로 되돌려야 한다(옛 코드는 환불 기간을 지금 값으로 세어, 시행 전 주문의 기간까지 줄인다).
--   그때는 c_old_code_compatible 을 true 로 두어 옛 함수·옛 코드로도 묶음이 만들어지는지(요약 합계 220자 이하)까지 본다.
-- 실행 방식: 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다(대표 승인 뒤). [실행 직전 채움] 상수가 비어 있으면 멈춘다.
--   실행 전부터 끝까지 관리자 구매 고지 저장·기간 숫자 저장 금지.
--   읽기: SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy';
-- 바꿔 넣는 글(c_texts): 새 자리표시가 들어 있던 글을 '기간 없음' 문구로 통째로 바꾼다. 시행 뒤 관리자가 글을 고쳤을 수 있어 자리표시만 걷어 내면
--   문장이 깨지기 때문이다. 아래 값은 시행 전(2026-11-30) 운영 글이다. 시행 스크립트가 작업 기록에 남긴 바꾸기 전 값과 맞는지 대표가 확인한 뒤
--   c_texts_confirmed 를 true 로 둔다(다르면 c_texts 를 고친다).
--   읽기: SELECT details -> 'before' FROM public.admin_audit_log
--          WHERE action = 'market_download_period_update' AND details ->> 'bundle' = 'bundle28_periods_on' ORDER BY created_at DESC LIMIT 1;
-- 하는 일: 두 일수 키·요약 줄 downloadPeriod·세부 항목 downloadPeriod 지우기, c_texts 의 글 바꾸기, refundDays = c_refund_days_after, version +1.
--   시행 때 넣은 문구 키 7개와 partialRefundConfirmNotice 는 그대로 둔다(기한이 찍힌 주문에 계속 보이는 글이고 자리표시가 없다).
-- VERIFY: 설정의 모든 글에 새 자리표시 0건, 2판 묶음이 만들어짐, 새 지문 출력, (c_old_code_compatible) 요약 합계 220자 이하.
-- 작업 기록: market_download_period_update(before·after 전체, bundle 'bundle28_periods_off').
-- 기한 하루 전 알림(계획 11절): 두 번째 DO 블록이 같은 거래에서 알림 설정 행과 알림 글 두 종류를 지운다(끈 뒤에는 보내지 않는다).
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle28_periods_off$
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
$bundle28_periods_off$;

-- 기한 하루 전 알림 끄기(계획 11절·12-5): 위의 기간 끄기와 같은 거래에서 함께 끈다. 끈 뒤에는 예약 실행이 돌아도 아무것도 보내지 않는다.
--   알림 설정 행 market_download_reminder 를 지우고, 알림 문구의 두 종류를 지운다(revision +1). 지운 글은 작업 기록에 남긴다(다시 켤 때 참고).
--   두 종류를 지워야 코드를 28번 전으로 되돌릴 수 있다 — 옛 코드는 종류 키가 더 있으면 알림 문구 전체를 읽지 못해 모든 회원 알림이 멈춘다.
--   이미 기한이 찍힌 주문은 끈 뒤에도 서버가 그 기한대로 막는데, 그 주문들에는 기한 전 알림이 가지 않는다(기한을 풀지 정할 때 함께 본다).
--   알림이 켜져 있지 않았으면 아무것도 하지 않고 지나간다. 예약 실행(cron)은 이 스크립트가 지우지 않는다(20261228110000 down).
-- 작업 기록: member_notification_texts_update(bundle 'bundle28_reminder_off').
DO $bundle28_reminder_off$
DECLARE
  c_tag constant text := 'B28_REMINDER_OFF';
  c_kind_keys constant text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];
  c_functions constant text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', 'c310527f7d137dbb2117ac49f897d547'],
    ARRAY['public.market_download_reminder_days_before()', '56db9cb3867f046720755a939e66eeec'],
    ARRAY['public.market_download_reminder_candidates(text[],integer,uuid[])', 'ca28de66988897d4a327d5bb71cc72a4'],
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
  IF EXISTS (SELECT 1 FROM public.market_download_reminder_candidates(c_kind_keys, 1, '{}')) THEN
    RAISE EXCEPTION 'VERIFY: reminder candidates must be empty after off';
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle28_reminder_off'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B28_REMINDER_OFF OK: reminder setting removed, kinds removed %', (SELECT count(*) FROM jsonb_object_keys(v_removed));
END;
$bundle28_reminder_off$;

COMMIT;

-- 확인 조회(읽기만): 두 일수 키가 없는지·환불 기간·편집 번호·정책 값 md5 와, 기한이 찍힌 채 남은 주문 수
SELECT s.value ? 'downloadHoldDays' AS has_hold_days, s.value ? 'downloadAfterDays' AS has_after_days, s.value -> 'refundDays' AS refund_days,
       s.value -> 'version' AS version, md5(s.value::text) AS value_md5,
       (SELECT count(*) FROM public.market_purchase_orders o WHERE o.download_expires_at IS NOT NULL) AS orders_with_deadline
  FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
