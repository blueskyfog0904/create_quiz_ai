-- 28번 묶음 시행 스크립트: 자료 다운로드 기간(보관 일수·받은 뒤 일수)을 켜고 환불 기간을 바꾼다.
-- 근거: 계획 docs/plan-bundle28-download-period.md 2-4·7-2·8-3·9절·12-1 의 8·12-4 의 8단계. 마이그레이션이 아니다(적용 이력에 넣지 않는다).
-- 이 스크립트가 끝난 시각 뒤에 동의한 구매부터 기한이 생기고 환불 기간이 새 값이 된다. 이미 산 주문은 바뀌지 않는다(주문에 고정된 값).
-- 반드시 지킬 순서(계획 9-3): 28번 마이그레이션 적용 → 준비 스크립트 → 28번 코드 배포 → 약관 개정 시행(apply) → 이 스크립트.
--   옛 코드인 채 돌리면 결제가 닫히고, 옛 코드는 환불 기간을 지금 값으로 세어 이미 산 주문의 환불 기간까지 줄인다. 그래서 운영에 나가 있는
--   배포의 커밋을 사람이 Vercel 에서 확인해 c_deployed_commit 에 적어야 돈다. 다른 작업 브랜치·미리보기 배포도 28번을 받아 온 뒤에 돌린다.
--   로컬 개발 서버(localhost:4000 — 운영 DB 를 쓴다)도 같다: 28번 전 코드로 떠 있으면 내리거나 28번 코드로 다시 띄운 뒤에 돌린다(스크립트는 이것을 확인하지 못한다).
--   이 스크립트가 넣는 알림 글 두 종류 때문에 28번 전 코드는 알림 문구 전체를 읽지 못해, 그 코드로 처리한 충전·환불·문의 답변의 회원 알림이 가지 않는다.
-- 실행 방식: 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다(대표 승인 뒤). 먼저 맨 끝 COMMIT 을 ROLLBACK 으로 바꾼 판으로 돌려
--   NOTICE 에 나오는 새 지문이 TS 고정 벡터의 지문과 같은지 본 뒤 실제 실행한다(계획 9-3 '시행 직전 대조').
--   [실행 직전 채움] 상수 다섯 개가 비어 있으면 멈춘다. 실행 전부터 끝까지 관리자 구매 고지 저장·기간 숫자 저장 금지.
--   읽기: SELECT md5(value::text) FROM public.system_settings WHERE key = 'market_purchase_policy';
-- 사전 검사(하나라도 걸리면 멈춘다): 함수 6개가 28번 값, 정책 값 md5, 옛 구매(market_purchases) 0건, 두 일수가 아직 없음,
--   refundDays 가 '바꾸기 전 값'과 같음, 약관 상태(이용약관에 다운로드 기간 조항·환불정책 3-2절 ①이 새 글·28번 조항이 아직 고지 중이 아님),
--   변호사 확인 근거, 배포 커밋, 요금제 환불 안내·정지 안내 문구에 옛 환불 기간 표현이 남아 있지 않음, 고쳐 쓸 글의 자리(관리자가 글을 바꿨으면 멈춤).
-- 넣는 값: 세 숫자(아래 상수 — 스크립트의 데이터다. 코드에는 숫자가 없다), 새 글 6개·새 문구 키 7개·요약 줄 downloadPeriod·세부 항목 '자료 다운로드 기간',
--   version +1, 설정 설명 글. 문구는 초안이고 시행 뒤 대표가 관리자 '구매 고지' 카드에서 고친다.
-- VERIFY: 보관 일수 ≥ 환불 기간, 2판 묶음이 만들어짐, 자리표시 규칙(허용하지 않는 글에 새 자리표시 0건·{날짜} 는 날짜 문장 세 개에 한 번씩),
--   기간을 숫자로 직접 적은 글 0건, 새 지문 출력.
-- 작업 기록: market_download_period_update(before·after 전체 — 끄기 스크립트가 바꾸기 전 값을 여기서 읽는다, bundle 'bundle28_periods_on').
-- 화면 캐시: SQL 은 캐시를 비우지 못한다 — 실행 60초 뒤 상품 상세를 다시 열어 옛 글이 사라졌는지 확인한다. 열어 둔 장바구니는 409 로 새 글을 받는다.
-- 되돌리기: supabase/scripts/20261228_bundle28_periods_off.sql(끄기). 이미 주문에 찍힌 값은 되돌리지 않는다.
-- 기한 하루 전 알림(계획 11절): 두 번째 DO 블록이 같은 거래에서 알림 설정 행과 알림 글 두 종류를 넣는다. 예약 실행(20261228110000)이 걸려 있지 않으면
--   거기서 멈추고 기간 켜기도 함께 되돌려진다. 그래서 이 스크립트 앞 순서에 '알림 틀 20261228101000 적용 → 코드 배포 → 예약 실행 20261228110000'이 더 있다.
--   두 번째 블록은 알림 함수 6개와 record_admin_audit 의 md5 가 28번 값일 때만 돈다(끄기 스크립트도 같다). 뒤 묶음이 이 함수들을 다시 정의하면
--   두 스크립트의 c_functions 목록을 함께 고친다 — 고치지 않으면 끄기 스크립트 전체(기간 끄기 포함)가 멈춘다.
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle28_periods_on$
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
$bundle28_periods_on$;

-- 기한 하루 전 알림(계획 11절 — 대표 결정 2026-11-30 "하루전에 알람을 줘"): 위의 기간 켜기와 같은 거래에서 함께 켠다.
--   여기서 멈추면 위에서 켠 기간도 함께 되돌려진다(알림 없이 기간만 켜지지 않는다).
-- 사전 검사: 알림 틀(20261228101000)의 함수 6개가 그 파일의 값, 예약 실행(20261228110000)이 걸려 있고 켜져 있음, 알림 설정 행·알림 글 두 종류가 아직 없음.
-- 넣는 값: 설정 행 market_download_reminder(며칠 전에 알릴지), 알림 문구 member_notification_texts 의 두 종류(글은 초안 — 시행 뒤 대표가 관리자 '알림' 화면에서
--   고치고 끌 수 있다), revision +1. 옛 코드(28번 전)는 종류 키가 더 있으면 알림 문구 전체를 읽지 못한다 — 위 블록의 c_deployed_commit 확인이 이 블록에도 걸린다.
-- 작업 기록: member_notification_texts_update(bundle 'bundle28_reminder_on').
DO $bundle28_reminder_on$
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
$bundle28_reminder_on$;

COMMIT;

-- 확인 조회(읽기만): 세 숫자·편집 번호·정책 값 md5·새 지문과 이 스크립트의 마지막 기록
SELECT s.value -> 'downloadHoldDays' AS download_hold_days, s.value -> 'downloadAfterDays' AS download_after_days,
       s.value -> 'refundDays' AS refund_days, s.value -> 'version' AS version, md5(s.value::text) AS value_md5,
       (SELECT a.created_at FROM public.admin_audit_log a WHERE a.target_id = s.key AND a.details ->> 'bundle' = 'bundle28_periods_on'
         ORDER BY (a.details ->> 'saved_at')::timestamptz DESC LIMIT 1) AS last_script_audit
  FROM public.system_settings s WHERE s.key = 'market_purchase_policy';
