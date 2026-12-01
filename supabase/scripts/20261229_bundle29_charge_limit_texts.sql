-- 29번 묶음 문구 스크립트: 약관·환불정책·결제 동의 글의 1회 충전 한도 '100,000원'을 '300,000원'으로(계획 docs/plan-bundle29-charge-limit.md 2절 3·3절 3).
-- 대표 지시(말 그대로): "일단 30만원까지 결제 가능하게 변경해줘."
-- 마이그레이션이 아니다(적용 이력에 넣지 않는다). 실행 직전 채움 상수를 채운 실행용 사본의 전체를 한 번에 실행한다 — 운영 SQL 편집기(postgres)에 붙여 넣거나,
--   작업 폴더에서 supabase db query --remote --yes -o json --file <실행용 사본>. 어느 쪽이든 결과는 맨 끝 확인 조회 표로 본다.
--   리허설(이 파일을 거래 안에서 돌리고 ROLLBACK): supabase/scripts/bundle29_rehearsal/b_texts.sql(생성기로 만든다).
-- 언제(계획 3절): 29번 마이그레이션 적용 → 코드(MAX_POINT_CHARGE_AMOUNT 300_000) push → 배포 확인 → **배포를 확인하는 즉시** 이 파일.
--   그 사이 몇 분 동안 요금제 화면은 '1회 최대 300,000원', 약관·환불정책·결제 동의 글은 '100,000원'이다. 이 파일이 끝나기 전에는 100,000원을 넘는
--   요금제를 만들지 않는다. 실행용 사본과 리허설은 push 전에 준비해 둔다.
--   10번 약관 개정(supabase/scripts/20261126_bundle10_policy_text.sql)을 게시하기 전에 돌린다(게시 뒤 고지 기간에는 잠금 트리거가 약관 문서 저장을 막는다 —
--   아래 사전 검사가 그 상태면 멈춘다). 10번 스크립트의 문서 md5 상수는 이 파일의 결과 본문으로 다시 맞춰야 한다(10번을 게시할 때의 뒤따르는 일 — 계획 4절 5 ④).
-- 실행 전부터 확인이 끝날 때까지 관리자 화면에서 사이트 기본 정보(약관 문서)를 저장하지 않는다. 그 저장은 판이나 고친 시각을 비교하지 않고 값을 통째로 써서,
--   이 파일 전에 열어 둔 창에서 저장하면 '100,000원' 글이 소리 없이 되살아난다. 열어 둔 창은 이 파일을 실행한 뒤 새로고침한다.
--   충전 정책(결제 동의 글)은 version 을 +1 하므로 열어 둔 관리자 폼이 옛 글로 덮어쓰지 못한다(관리자 저장은 version 이 같을 때만 쓴다).
--
-- [실행 직전 채움] 상수 세 개가 비어 있으면 멈춘다:
--   c_mode = 'apply', c_deployed_commit = 운영에 나간 것을 확인한 코드 커밋(7~40자리 16진수 — 기록용, MAX_POINT_CHARGE_AMOUNT 300_000 이 든 커밋),
--   c_owner_instruction = 대표 지시 원문.
-- 사전 검사(하나라도 다르면 아무것도 바꾸지 않고 멈춘다):
--   상수, 게시 중인 개정 없음(policy_upcoming_documents 가 없거나 upcoming 이 아님), 29번 마이그레이션이 적용돼 있음(두 함수 지문·제약 6개의 상한 300000),
--   로그인한 대표 계정(기록자 — 28번과 같은 방식, 사람 ID 를 파일에 적지 않음), 충전 정책의 version 정수·consentFormat 2·환불 기간 읽힘,
--   바꿀 문장 조각 네 개가 각각 정확히 1번(이용약관 제6조①·크레딧 이용조건, 환불정책, 결제 동의 product 글 — 이용약관의 두 문장은 띄어쓰기가 다르다),
--   문서 전체의 '100,000' 개수: 이용약관 2·환불정책 1·충전 정책 값 전체 1(product 글 1). 관리자가 고친 글은 덮지 않는다(조각이 0번·2번이면 멈춘다).
-- 바꾸는 것: 위 네 조각의 금액만. 개인정보처리방침·요금제 화면 글(코드 상수 {충전한도} 자리표시)·가입 동의 항목은 고치지 않는다.
--   가입 동의 항목(terms)의 판은 올리지 않는다 — 회원에게 다시 동의를 받지 않는다(한도를 올리는 것은 회원에게 불리한 변경이 아니고 동의 항목 글에는 이 금액이 없다.
--   이 판단은 작업 책임자의 것이고 법 판단이 아니다 — 대표에게 보고한다). 재동의 판정(consent_missing_required)은 동의 항목의 판만 본다.
--   충전 동의 지문은 product 글이 바뀌어 달라진다(TS 고정 벡터와 같은 값 — 리허설 B 가 대조). 자료 동의 지문은 그대로다(VERIFY).
--   이 파일이 도는 순간 결제 화면을 열어 둔 회원은 동의 기록에서 NOTICE_CHANGED(409)를 한 번 받고 새 글로 다시 동의한다(결제 전 단계라 피해 없음).
-- 작업 기록(관리자 저장과 같은 action):
--   site_footer_save(bundle 'bundle29_charge_limit_texts' — 되돌리기에 필요한 값: 두 문서의 바꾸기 전 본문·전후 md5, 금액, 배포 커밋, 대표 지시 원문)
--   point_charge_policy_update(관리자 저장과 같은 details 키 changed_keys·changed_texts·consent_format·version_before/version_after·refund_days·
--     notice_sha256_before/notice_sha256_after + bundle·product 전후 글).
-- VERIFY: 저장한 본문 = 새 본문, 조각을 거꾸로 바꾸면 옛 본문과 같음(고친 곳 밖은 그대로), '100,000' 0번, 사본이 바뀐 문서마다 1개(+2),
--   충전 정책은 product 와 version 만 바뀜(version +1), 충전 지문은 새 값·자료 지문은 그대로, 가입 동의 항목 판 그대로, 작업 기록 종류마다 1건.
--
-- 되돌리기(계획 2절 3·3절 — 거꾸로 순서의 첫 단계: 이 블록 → 코드 되돌리기 → 29번 down). 100,000원을 넘는 요금제가 있으면 멈춘다(is_active 와 상관없이
--   본다 — 비활성화로는 통과하지 않는다. 가격을 100,000원 이하로 먼저 고친다. 결제 시도가 걸린 요금제는 외래 키로 지울 수 없다).
--   지금 값이 이 파일의 결과와 같을 때만 되돌린다(다르면 멈추고 손으로 맞춘다 — 그 뒤 관리자 화면에서 고친 글을 몰래 지우지 않게).
--   충전 정책은 version 을 내리지 않고 +1 로 옛 글을 저장한다. 사본은 추가 전용이라 되돌린 본문도 새 사본으로 남는다(정상).
--   BEGIN;
--   SET LOCAL lock_timeout = '3s';
--   SET LOCAL statement_timeout = '30s';
--   DO $revert29$
--   DECLARE
--     a jsonb; b jsonb; f jsonb; p jsonb; v_actor uuid; n integer;
--   BEGIN
--     SELECT details INTO a FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
--      ORDER BY created_at DESC LIMIT 1;
--     SELECT details INTO b FROM public.admin_audit_log WHERE action = 'point_charge_policy_update' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
--      ORDER BY created_at DESC LIMIT 1;
--     IF a IS NULL OR b IS NULL THEN RAISE EXCEPTION 'REVERT: bundle29_charge_limit_texts audit rows missing'; END IF;
--     IF EXISTS (SELECT 1 FROM public.pricing_plans WHERE price > 100000) THEN
--       RAISE EXCEPTION 'REVERT: plans over 100000 exist — reprice them to 100000 or less first (deactivating is not enough)';
--     END IF;
--     SELECT p2.id INTO v_actor FROM public.profiles p2 JOIN auth.users u ON u.id = p2.id
--      WHERE p2.is_admin IS TRUE AND p2.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL ORDER BY u.last_sign_in_at DESC LIMIT 1;
--     SELECT value INTO f FROM public.system_settings WHERE key = 'site_footer_content' FOR UPDATE;
--     IF md5(f #>> '{policyDocuments,serviceTerms,content}') <> a #>> '{after_md5,serviceTerms}'
--        OR md5(f #>> '{policyDocuments,refundPolicy,content}') <> a #>> '{after_md5,refundPolicy}' THEN
--       RAISE EXCEPTION 'REVERT: documents changed after bundle29_charge_limit_texts — merge by hand';
--     END IF;
--     SELECT value INTO p FROM public.system_settings WHERE key = 'point_charge_policy' FOR UPDATE;
--     IF (p #>> '{checkoutItems,product}') IS DISTINCT FROM (b ->> 'product_after') THEN
--       RAISE EXCEPTION 'REVERT: point_charge_policy.checkoutItems.product changed after bundle29_charge_limit_texts — merge by hand';
--     END IF;
--     UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value,
--         '{policyDocuments,serviceTerms,content}', a #> '{before,serviceTerms}'), '{policyDocuments,refundPolicy,content}', a #> '{before,refundPolicy}'), updated_at = now()
--      WHERE key = 'site_footer_content';
--     UPDATE public.system_settings SET value = jsonb_set(value, '{checkoutItems,product}', b -> 'product_before')
--                                               || jsonb_build_object('version', (value ->> 'version')::integer + 1), updated_at = now()
--      WHERE key = 'point_charge_policy' AND value ->> 'version' = p ->> 'version';
--     GET DIAGNOSTICS n = ROW_COUNT;
--     IF n <> 1 THEN RAISE EXCEPTION 'REVERT: point_charge_policy update rows %', n; END IF;
--     PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL, '29번 충전 한도 문구 되돌리기',
--       jsonb_build_object('bundle', 'bundle29_charge_limit_texts_revert', 'restored_md5', a -> 'before_md5'), NULL);
--     PERFORM public.record_admin_audit(v_actor, 'point_charge_policy_update', 'system_settings', 'point_charge_policy', NULL, NULL, '29번 충전 한도 문구 되돌리기',
--       jsonb_build_object('bundle', 'bundle29_charge_limit_texts_revert', 'changed_keys', jsonb_build_array('checkoutItems'),
--         'version_before', (p ->> 'version')::integer, 'version_after', (p ->> 'version')::integer + 1), NULL);
--   END;
--   $revert29$;
--   COMMIT;
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle29_charge_limit_texts$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  c_deployed_commit constant text := NULL;      -- 운영에 나간 것을 확인한 코드 커밋(MAX_POINT_CHARGE_AMOUNT 300_000)
  c_owner_instruction constant text := NULL;    -- 대표 지시 원문(작업 기록에 그대로 남는다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B29_TEXTS';
  c_bundle constant text := 'bundle29_charge_limit_texts';
  -- 금액(글에 적힌 꼴)
  c_amount_before constant text := '100,000';
  c_amount_after constant text := '300,000';
  -- 바꿀 문장 조각(%s = 금액). 이용약관의 두 문장은 띄어쓰기가 다르다('충전 금액' / '충전금액').
  c_terms_a_format constant text := '1회 충전 금액은 %s원 이하입니다.';          -- 이용약관 제6조①
  c_terms_b_format constant text := '1회 충전금액은 %s원 이하이며';              -- 이용약관 끝 '크레딧(충전형 포인트) 이용조건'
  c_refund_format constant text := '1회 충전금액은 %s원 이하로 제한됩니다.';    -- 취소/환불정책
  c_product_format constant text := '1회 최대 %s원까지 충전할 수 있습니다';      -- 결제 동의 product 글(point_charge_policy.checkoutItems.product)
  -- 문서 전체에 옛 금액이 나오는 횟수(2026-12-01 운영 DB 에서 센 값)
  c_count_terms constant integer := 2;
  c_count_refund constant integer := 1;
  c_count_point constant integer := 1;
  -- 29번 마이그레이션의 새 함수 지문(그 파일의 VERIFY 값과 같다 — 계약 시험이 대조)
  c_prepare_md5 constant text := 'da88120a29d627b4777bf038beb97eb9';
  c_manual_refund_md5 constant text := 'cb3000ac1d369700ba46b23dd97e56a3';

  v_actor uuid;
  v_upcoming jsonb;
  v_footer jsonb;
  v_footer_before jsonb;
  v_terms text;
  v_refund text;
  v_terms_new text;
  v_refund_new text;
  v_point jsonb;
  v_point_new jsonb;
  v_product text;
  v_product_new text;
  v_version integer;
  v_market jsonb;
  v_fp_market text;
  v_fp_point text;
  v_fp_point_new text;
  v_in_fingerprint boolean;
  v_consent_items text;
  v_snap_before integer;
  v_audit_before jsonb;
  v_audit_after jsonb;
  v_count integer;
BEGIN
  -- 1. 상수 ─────────────────────────────────────────────────────────────────────────────────────────────────────
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_deployed_commit IS NULL OR c_deployed_commit !~ '^[0-9a-f]{7,40}$' THEN
    RAISE EXCEPTION '%: c_deployed_commit must be the deployed code commit (7~40 hex)', c_tag;
  END IF;
  IF c_owner_instruction IS NULL OR btrim(c_owner_instruction) = '' THEN
    RAISE EXCEPTION '%: c_owner_instruction is empty — write the owner instruction as said', c_tag;
  END IF;

  -- 2. 사전 검사 ─────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_upcoming FROM public.system_settings WHERE key = 'policy_upcoming_documents';
  IF v_upcoming IS NOT NULL AND (v_upcoming ->> 'status') = 'upcoming' THEN
    RAISE EXCEPTION '%: a policy revision is in its notice period (policy_upcoming_documents upcoming) — documents are locked', c_tag;
  END IF;
  IF to_regprocedure('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)') IS NULL
     OR md5(pg_get_functiondef('public.prepare_payment_order(uuid,uuid,text,uuid,text,text,integer,integer,text,text,text,text,text,timestamp with time zone,integer,integer,text,text)'::regprocedure)) <> c_prepare_md5
     OR md5(pg_get_functiondef('public.complete_manual_point_charge_refund(uuid,uuid,text,text,integer,integer)'::regprocedure)) <> c_manual_refund_md5
     OR (SELECT count(*) FROM pg_constraint c
          WHERE c.contype = 'c' AND pg_get_constraintdef(c.oid) ~ '<= 300000\)'
            AND c.conname IN ('refund_requests_refund_amount_check', 'payment_orders_expected_amount_check', 'payment_provider_transactions_paid_amount_check',
                              'payment_provider_transactions_partial_cancel_amount_check', 'payment_history_amount_charge_limit', 'pricing_plans_price_charge_limit')) <> 6 THEN
    RAISE EXCEPTION '%: bundle 29 migration (20261229100000) not applied', c_tag;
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
  SELECT value INTO v_point FROM public.system_settings WHERE key = 'point_charge_policy' FOR UPDATE;
  v_product := v_point #>> '{checkoutItems,product}';
  IF v_terms IS NULL OR v_refund IS NULL OR v_product IS NULL THEN
    RAISE EXCEPTION '%: serviceTerms / refundPolicy / point_charge_policy.checkoutItems.product missing', c_tag;
  END IF;
  IF jsonb_typeof(v_point -> 'version') IS DISTINCT FROM 'number' OR (v_point ->> 'version') !~ '^[0-9]+$'
     OR jsonb_typeof(v_point -> 'consentFormat') IS DISTINCT FROM 'number' OR (v_point ->> 'consentFormat')::numeric <> 2
     OR public.point_charge_refund_days() IS NULL THEN
    RAISE EXCEPTION '%: point_charge_policy version / consentFormat 2 / refundDays not as expected', c_tag;
  END IF;
  v_version := (v_point ->> 'version')::integer;

  -- 3. 조각이 각각 정확히 1번, 문서 전체의 옛 금액 개수 ─────────────────────────────────────────────────────────────────
  IF (length(v_terms) - length(replace(v_terms, format(c_terms_a_format, c_amount_before), ''))) / length(format(c_terms_a_format, c_amount_before)) <> 1
     OR (length(v_terms) - length(replace(v_terms, format(c_terms_b_format, c_amount_before), ''))) / length(format(c_terms_b_format, c_amount_before)) <> 1
     OR (length(v_terms) - length(replace(v_terms, c_amount_before, ''))) / length(c_amount_before) <> c_count_terms THEN
    RAISE EXCEPTION '%: serviceTerms sentences not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  IF (length(v_refund) - length(replace(v_refund, format(c_refund_format, c_amount_before), ''))) / length(format(c_refund_format, c_amount_before)) <> 1
     OR (length(v_refund) - length(replace(v_refund, c_amount_before, ''))) / length(c_amount_before) <> c_count_refund THEN
    RAISE EXCEPTION '%: refundPolicy sentence not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  IF (length(v_product) - length(replace(v_product, format(c_product_format, c_amount_before), ''))) / length(format(c_product_format, c_amount_before)) <> 1
     OR (length(v_point::text) - length(replace(v_point::text, c_amount_before, ''))) / length(c_amount_before) <> c_count_point THEN
    RAISE EXCEPTION '%: point_charge_policy product sentence not found exactly once (or other % amounts exist)', c_tag, c_amount_before;
  END IF;
  v_terms_new := replace(replace(v_terms, format(c_terms_a_format, c_amount_before), format(c_terms_a_format, c_amount_after)),
                         format(c_terms_b_format, c_amount_before), format(c_terms_b_format, c_amount_after));
  v_refund_new := replace(v_refund, format(c_refund_format, c_amount_before), format(c_refund_format, c_amount_after));
  v_product_new := replace(v_product, format(c_product_format, c_amount_before), format(c_product_format, c_amount_after));
  v_point_new := jsonb_set(v_point, '{checkoutItems,product}', to_jsonb(v_product_new)) || jsonb_build_object('version', v_version + 1);

  -- 실행 전 값(VERIFY 와 대조): 결제 동의 지문 두 가지, 가입 동의 항목, 사본 수, 작업 기록 건수
  SELECT value INTO v_market FROM public.system_settings WHERE key = 'market_purchase_policy';
  v_fp_market := public.build_checkout_consent_v2('market', v_market, public.market_purchase_refund_days()) -> 'details' ->> 'noticeSha256';
  v_fp_point := public.build_checkout_consent_v2('point_charge', v_point, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  IF v_fp_point IS NULL THEN
    RAISE EXCEPTION '%: point charge consent bundle is closed before the change', c_tag;
  END IF;
  SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) INTO v_consent_items FROM public.signup_consent_items i;
  SELECT count(*) INTO v_snap_before FROM public.policy_document_snapshots;
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_before
    FROM unnest(ARRAY['site_footer_save', 'point_charge_policy_update']) a;
  -- 관리자 저장과 같은 규칙: 지문에 드는 칸(2판은 consentItems 의 textKeys)이면 changed_texts 에서 뺀다(전후 지문이 기록된다)
  v_in_fingerprint := EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(v_point -> 'consentItems') = 'array' THEN v_point -> 'consentItems' ELSE '[]'::jsonb END) it,
                                         jsonb_array_elements_text(CASE WHEN jsonb_typeof(it -> 'textKeys') = 'array' THEN it -> 'textKeys' ELSE '[]'::jsonb END) k
                               WHERE k = 'checkoutItems' OR k LIKE 'checkoutItems.%');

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
  -- 충전 정책(관리자 저장 savePointChargePolicyTexts 와 같게: version +1, version·환불 기간이 읽은 때와 같을 때만)
  UPDATE public.system_settings SET value = v_point_new, updated_at = now()
   WHERE key = 'point_charge_policy' AND value ->> 'version' = v_version::text AND value ->> 'refundDays' = v_point ->> 'refundDays';
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION '%: point_charge_policy update rows %', c_tag, v_count;
  END IF;
  v_fp_point_new := public.build_checkout_consent_v2('point_charge', v_point_new, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256';
  -- 작업 기록
  PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL,
    '29번 1회 충전 한도 문구(100,000원 → 300,000원) — 이용약관·취소/환불정책 — SQL 스크립트 supabase/scripts/20261229_bundle29_charge_limit_texts.sql',
    jsonb_build_object('bundle', c_bundle,
      'before', jsonb_build_object('serviceTerms', v_terms, 'refundPolicy', v_refund),
      'before_md5', jsonb_build_object('serviceTerms', md5(v_terms), 'refundPolicy', md5(v_refund)),
      'after_md5', jsonb_build_object('serviceTerms', md5(v_terms_new), 'refundPolicy', md5(v_refund_new)),
      'amount_before', c_amount_before, 'amount_after', c_amount_after,
      'deployed_commit', c_deployed_commit, 'owner_instruction', c_owner_instruction,
      'saved_at', to_jsonb(clock_timestamp())),
    NULL);
  PERFORM public.record_admin_audit(v_actor, 'point_charge_policy_update', 'system_settings', 'point_charge_policy', NULL, NULL,
    '29번 1회 충전 한도 문구(100,000원 → 300,000원) — 결제 동의 product 글 — SQL 스크립트 supabase/scripts/20261229_bundle29_charge_limit_texts.sql',
    jsonb_build_object(
      'changed_keys', jsonb_build_array('checkoutItems'),
      'changed_texts', CASE WHEN v_in_fingerprint THEN '{}'::jsonb
                            ELSE jsonb_build_object('checkoutItems', jsonb_build_object('before', v_point -> 'checkoutItems', 'after', v_point_new -> 'checkoutItems')) END,
      'consent_format', (v_point ->> 'consentFormat')::integer,
      'version_before', v_version, 'version_after', v_version + 1,
      'refund_days', public.point_charge_refund_days(),
      'notice_sha256_before', v_fp_point, 'notice_sha256_after', v_fp_point_new,
      'bundle', c_bundle, 'product_before', v_product, 'product_after', v_product_new,
      'deployed_commit', c_deployed_commit, 'saved_at', to_jsonb(clock_timestamp())),
    NULL);

  -- 5. VERIFY ───────────────────────────────────────────────────────────────────────────────────────────────────
  SELECT value INTO v_footer FROM public.system_settings WHERE key = 'site_footer_content';
  IF (v_footer #>> '{policyDocuments,serviceTerms,content}') IS DISTINCT FROM v_terms_new
     OR (v_footer #>> '{policyDocuments,refundPolicy,content}') IS DISTINCT FROM v_refund_new THEN
    RAISE EXCEPTION 'VERIFY: saved documents differ';
  END IF;
  -- 고친 곳 밖은 그대로: 약관 묶음의 다른 키·개인정보처리방침, 조각을 거꾸로 바꾸면 옛 본문
  IF (v_footer #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}')
     IS DISTINCT FROM (v_footer_before #- '{policyDocuments,serviceTerms,content}' #- '{policyDocuments,refundPolicy,content}')
     OR replace(replace(v_terms_new, format(c_terms_a_format, c_amount_after), format(c_terms_a_format, c_amount_before)),
                format(c_terms_b_format, c_amount_after), format(c_terms_b_format, c_amount_before)) IS DISTINCT FROM v_terms
     OR replace(v_refund_new, format(c_refund_format, c_amount_after), format(c_refund_format, c_amount_before)) IS DISTINCT FROM v_refund THEN
    RAISE EXCEPTION 'VERIFY: text outside the amount sentences changed';
  END IF;
  IF strpos(v_terms_new, c_amount_before) > 0 OR strpos(v_refund_new, c_amount_before) > 0
     OR (length(v_terms_new) - length(replace(v_terms_new, c_amount_after, ''))) / length(c_amount_after)
        <> (length(v_terms) - length(replace(v_terms, c_amount_after, ''))) / length(c_amount_after) + c_count_terms
     OR (length(v_refund_new) - length(replace(v_refund_new, c_amount_after, ''))) / length(c_amount_after)
        <> (length(v_refund) - length(replace(v_refund, c_amount_after, ''))) / length(c_amount_after) + c_count_refund THEN
    RAISE EXCEPTION 'VERIFY: old amount left in documents';
  END IF;
  -- 사본: 바뀐 문서마다 1개(모두 +2), 마지막 사본 = 새 본문
  IF (SELECT count(*) FROM public.policy_document_snapshots) - v_snap_before <> 2
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'serviceTerms' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_terms_new, 'UTF8')), 'hex')
     OR (SELECT content_sha256 FROM public.policy_document_snapshots WHERE doc_key = 'refundPolicy' ORDER BY seq DESC LIMIT 1)
        IS DISTINCT FROM encode(sha256(convert_to(v_refund_new, 'UTF8')), 'hex') THEN
    RAISE EXCEPTION 'VERIFY: policy document snapshots';
  END IF;
  -- 충전 정책: product 와 version 만 바뀜, 옛 금액 0번
  v_point_new := (SELECT value FROM public.system_settings WHERE key = 'point_charge_policy');
  IF (v_point_new - 'version' - 'checkoutItems') IS DISTINCT FROM (v_point - 'version' - 'checkoutItems')
     OR ((v_point_new -> 'checkoutItems') - 'product') IS DISTINCT FROM ((v_point -> 'checkoutItems') - 'product')
     OR (v_point_new #>> '{checkoutItems,product}') IS DISTINCT FROM v_product_new
     OR (v_point_new ->> 'version')::integer <> v_version + 1
     OR strpos(v_point_new::text, c_amount_before) > 0
     OR replace(v_product_new, format(c_product_format, c_amount_after), format(c_product_format, c_amount_before)) IS DISTINCT FROM v_product THEN
    RAISE EXCEPTION 'VERIFY: point_charge_policy';
  END IF;
  -- 지문: 충전은 새 값(묶음이 열려 있음)·자료는 그대로
  IF v_fp_point_new IS NULL OR v_fp_point_new = v_fp_point
     OR (public.build_checkout_consent_v2('point_charge', v_point_new, public.point_charge_refund_days()) -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_point_new
     OR (public.build_checkout_consent_v2('market', (SELECT value FROM public.system_settings WHERE key = 'market_purchase_policy'), public.market_purchase_refund_days())
           -> 'details' ->> 'noticeSha256') IS DISTINCT FROM v_fp_market THEN
    RAISE EXCEPTION 'VERIFY: checkout consent fingerprints (point % → %)', v_fp_point, v_fp_point_new;
  END IF;
  -- 가입 동의 항목: 판·본문 그대로(재동의 없음)
  IF (SELECT string_agg(i.key || ' v' || i.version || ' ' || md5(i.content), ',' ORDER BY i.key) FROM public.signup_consent_items i) IS DISTINCT FROM v_consent_items THEN
    RAISE EXCEPTION 'VERIFY: signup consent items changed';
  END IF;
  -- 작업 기록: 종류마다 1건씩
  SELECT jsonb_object_agg(a, (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = a)) INTO v_audit_after
    FROM unnest(ARRAY['site_footer_save', 'point_charge_policy_update']) a;
  IF EXISTS (SELECT 1 FROM jsonb_each_text(v_audit_after) e WHERE e.value::integer <> (v_audit_before ->> e.key)::integer + 1)
     OR (SELECT count(*) FROM public.admin_audit_log WHERE action IN ('site_footer_save', 'point_charge_policy_update') AND details ->> 'bundle' = c_bundle
          AND (details ->> 'saved_at')::timestamptz >= now()) <> 2 THEN
    RAISE EXCEPTION 'VERIFY: audit rows (before %, after %)', v_audit_before, v_audit_after;
  END IF;

  RAISE NOTICE 'B29_TEXTS OK: serviceTerms md5 %, refundPolicy md5 %, point_charge_policy v%, point fingerprint % → %',
    md5(v_terms_new), md5(v_refund_new), v_version + 1, v_fp_point, v_fp_point_new;
END;
$bundle29_charge_limit_texts$;

COMMIT;

-- 확인 조회(읽기만): SQL 편집기는 NOTICE 를 잘 보여 주지 않으므로 결과를 표로 본다.
--   기대값: 문서 md5 두 개·충전 지문 = 리허설 B 의 값, old_amount_left 0, point_version 4(실행 전 3 일 때), terms_version 그대로(2), audit_rows 2.
SELECT md5(f.value #>> '{policyDocuments,serviceTerms,content}') AS service_terms_md5,
       md5(f.value #>> '{policyDocuments,refundPolicy,content}') AS refund_policy_md5,
       (CASE WHEN strpos(f.value #>> '{policyDocuments,serviceTerms,content}', '100,000') > 0 THEN 1 ELSE 0 END
        + CASE WHEN strpos(f.value #>> '{policyDocuments,refundPolicy,content}', '100,000') > 0 THEN 1 ELSE 0 END
        + (SELECT count(*) FROM public.system_settings s WHERE s.key = 'point_charge_policy' AND strpos(s.value::text, '100,000') > 0)) AS old_amount_left,
       (SELECT (value ->> 'version')::integer FROM public.system_settings WHERE key = 'point_charge_policy') AS point_version,
       (SELECT value #>> '{checkoutItems,product}' FROM public.system_settings WHERE key = 'point_charge_policy') AS point_product,
       (SELECT details ->> 'notice_sha256_after' FROM public.admin_audit_log WHERE action = 'point_charge_policy_update' AND details ->> 'bundle' = 'bundle29_charge_limit_texts'
         ORDER BY created_at DESC LIMIT 1) AS point_fingerprint,
       (SELECT version FROM public.signup_consent_items WHERE key = 'terms') AS terms_version,
       (SELECT count(*) FROM public.admin_audit_log WHERE action IN ('site_footer_save', 'point_charge_policy_update') AND details ->> 'bundle' = 'bundle29_charge_limit_texts') AS audit_rows
  FROM public.system_settings f WHERE f.key = 'site_footer_content';
