-- 28번 묶음 약관 즉시 개정(스크립트 A): 이용약관 제5조 ④·부칙 다음 줄, 취소/환불정책 3-2절 ①·③을 고치고, 가입 동의 항목 terms 새 판과
--   옛 환불 기간 표현(요금제 환불 안내·정지 안내·동의 거절 확인·답변 템플릿 1건)을 한 거래로 고친다.
-- 근거: 계획 docs/plan-bundle28-download-period.md 16절(즉시 시행 — 16-2 가 이 파일), 초안 10-2·10-5·7-2·8-2 ⑪⑬·8-3.
--   따른 방식: 10번 약관 스크립트 supabase/scripts/20261126_bundle10_policy_text.sql 의 시행(apply) 갈래(본문 저장 → 사본 → 동의 항목 새 판 → 작업 기록 → VERIFY).
-- 마이그레이션이 아니다(적용 이력에 넣지 않는다). 실행 직전 채움 상수를 채운 실행용 사본의 전체를 한 번에 실행한다 — 운영 SQL 편집기(postgres)에 붙여 넣거나,
--   작업 폴더에서 supabase db query --remote --yes -o json --file <실행용 사본>(리허설 F 와 같은 길). 어느 쪽이든 결과는 맨 끝 확인 조회 표로 본다.
--
-- 결정(2026-12-01, 대표 지시 — 말 그대로): "1. 바로 고치고 시행해줘. 변호사 확인 없음, 대표지시로 시행."
--   그래서 사전 고지를 하지 않는다 — 이용약관 제3조②가 적은 '시행일 7일 전 화면 알림'도 '30일 전 고지'도 하지 않는다. 다시 동의 받기는 한다(아래 terms 새 판).
--   법 판단은 하지 않았고 변호사 확인도 받지 않았다. 작업 기록에도 이 사실('사전 고지 없음'·'변호사 확인 없음')을 그대로 남긴다.
--   게시 행(policy_upcoming_documents)은 만들지 않고, 없음(또는 upcoming 이 아님)만 확인한다 — /terms/upcoming 대조 화면은 나오지 않는다.
-- 이 파일 다음 순서(같은 날): 시행 스크립트 supabase/scripts/20261228_bundle28_periods_on.sql 을 ROLLBACK 판으로 돌려 새 지문 확인 → 실제 실행.
--   리허설(이 파일 + 시행 스크립트를 한 거래로 돌리고 ROLLBACK): supabase/scripts/bundle28_rehearsal/f_terms_immediate.sql(생성기로 만든다).
--   이 파일을 실행한 뒤 시행 스크립트가 멈추면 이 파일을 되돌리지 않고 원인을 고쳐 같은 날 다시 돌린다(계획 16-1). 한국 날짜가 바뀌면 대표에게 다시 묻는다.
-- 실행 전부터 시행 스크립트 확인(계획 16-1 의 5단계)이 끝날 때까지 관리자 화면에서 사이트 기본 정보(약관 문서)·요금제 문구·가입 동의 문구·
--   회원 정지 정책·답변 템플릿을 저장하지 않는다. 이 저장들은 판이나 고친 시각을 비교하지 않고 값을 통째로 써서, 이 파일 전에 열어 둔 창에서 저장하면
--   '30일째' 글이 소리 없이 되살아난다. 열어 둔 창은 이 파일을 실행한 뒤 새로고침한다.
--
-- [실행 직전 채움] 상수 세 개가 비어 있으면 멈춘다:
--   c_mode = 'apply', c_effective_date = 실행하는 한국 날짜(예: DATE '2026-12-01' — 한국 날짜와 다르면 멈춘다), c_owner_instruction = 대표 지시 원문.
--   한국 날짜 읽기: SELECT (now() AT TIME ZONE 'Asia/Seoul')::date;
-- 사전 검사(하나라도 다르면 아무것도 바꾸지 않고 멈춘다):
--   상수·날짜, 게시 중인 개정 없음, 28번 마이그레이션이 적용돼 있음(두 일수 함수·주문/동의 기록의 일수 열), 처리 대기 탈퇴 요청 0건(10번 apply 와 같은 검사 —
--   탈퇴 고지 원문이 약관 판을 그때그때 읽는다), 환불 기간 설정(refundDays)이 변경 안내에 '종전'으로 적는 값(c_refund_days_before)과 같음,
--   문서 2개 본문 md5·동의 항목 terms 의 판·본문 md5 가 아래 값(2026-12-01 운영 DB 에서 읽은 값), 바꿀 글·끼워 넣을 자리가 각각 정확히 1번,
--   로그인한 대표 계정(기록자 — 10번과 같은 방식, 사람 ID 를 파일에 적지 않음).
-- 바꾸는 것: ① 이용약관 제5조 ③ 다음 줄에 ④ 신설(숫자 없이 '표시된 보관 기간·다운로드 기간'), 부칙의 옛 문장은 그대로 두고 다음 줄에 이번 조항의 시행일 문장
--   ② 환불정책 3-2절 ①의 첫 문장을 새 글로(환불 7일째·시행 전 구매는 종전 30일·더 긴 기간이 표시된 구매는 그 기간), ③에 '(다운로드 기간이 있는 자료는 그 기간 안에서)'
--   ③ 가입 동의 항목 terms 새 판(줄 하나 추가 + 변경 안내 — save_signup_consent_item, 판이 오르면 회원은 다음 접속 때 /consent 로 간다)
--   ④ 옛 환불 기간 표현: 요금제 refund_items 셋째 줄, 정지 안내 loginBlocked·noticeDeadlines(save_member_suspension_policy — revision +1)와
--      noticeDeadlines 에 다운로드 기간 한 줄, 가입 동의 거절 확인 declineConfirm, 답변 템플릿 '환불 거절'의 예시 한 곳(옛 조각이 든 행이 정확히 1건일 때만).
--   개인정보처리방침과 환불정책 3-2절 ⑦은 고치지 않는다(⑦은 열린 항목 — 계획 16-4). 문서 본문에는 ** 를 넣지 않는다(약관 화면은 ** 를 글자 그대로 찍는다).
--   글은 모두 초안이다. 회원 화면 문구(요금제·정지 안내·거절 확인·템플릿)는 시행 뒤 대표가 관리자 화면에서 고친다.
-- 작업 기록: site_footer_save(bundle 'bundle28_terms_immediate' — 되돌리기에 필요한 값을 모두 싣는다: 문서 2개의 바꾸기 전 본문·전후 md5, 고친 글마다 전후 값,
--   동의 항목 전후 판, 환불 일수 옛·새 값, 시행일, 대표 지시 원문, '사전 고지 없음', '변호사 확인 없음'), signup_consent_item_save(저장 함수),
--   member_suspension_policy_update(저장 함수), pricing_page_content_update, signup_consent_texts_update, support_reply_template_save.
-- VERIFY: 저장한 본문 = 새 본문, 사본이 바뀐 문서마다 1개, 고친 곳 밖은 그대로(약관 묶음의 다른 키·다른 동의 항목·설정 값의 다른 키),
--   terms 2판과 판 원문(본문·변경 안내), 동의 대상 회원 전원이 다시 동의 대상(10번 5-9), 자료·충전 결제 동의 지문 그대로,
--   시행 스크립트의 약관 사전 검사 셋·옛 표현 검사 둘을 같은 식으로 다시 계산해 통과, 새 문서 2개에 ** 없음·새 동의 줄은 한 줄 안에 **,
--   '2026년 11월 23일'은 옛 부칙 문장에만(10번 VERIFY 의 옛 표현), 글자 수·형식 한도(요금제 줄 400자·1~12줄, 거절 확인 500자, 정지 문구 1~1000자), 작업 기록 건수.
--
-- 되돌리기(계획 16-2 의 8): 되돌릴 수 있는 때는 '새 조건의 구매가 하나도 없을 때'뿐이다. 7·7·7 이 켜진 채, 또는 새 조건으로 산 주문·동의 기록이 있는 채
--   약관을 옛 글로 돌리면 회원은 '30일째'를 보는데 주문에는 7일이 찍혀 있고, 기한이 찍힌 주문은 근거 조항(제5조 ④)을 잃는다.
--   그래서 아래 블록은 먼저 두 가지를 검사하고 하나라도 걸리면 아무것도 바꾸지 않고 멈춘다(10번 되돌리기 블록이 탈퇴 스위치가 꺼져 있을 때만 도는 것과 같은 가드).
--     ① 구매 고지 설정에 두 일수 키가 없고 refundDays 가 이 파일의 작업 기록에 남긴 옛 환불 일수(30)와 같다 — 곧 끄기 스크립트
--        (supabase/scripts/20261228_bundle28_periods_off.sql, c_refund_days_after = 30)를 먼저 돌린 뒤에만 돈다.
--     ② 새 조건이 찍힌 주문·동의 기록이 0건 — 다운로드 일수·기한이 찍혔거나 환불 일수가 옛 값보다 작은 주문, 다운로드 일수가 찍혔거나 환불 일수가 옛 값보다 작은
--        결제 동의 기록(동의만 하고 아직 주문이 되지 않은 것까지).
--   ②에 1건이라도 있으면 제5조 ④·3-2절 ①·③은 스크립트로 되돌리지 않는다(새 개정으로만 다룬다 — 계획 12-5 끝 항목과 같다). 끄기 스크립트는 값만 끄고
--   이미 찍힌 주문은 그대로 두므로, 시행 뒤 구매가 한 건이라도 생기면 이 블록은 다시 돌지 않는다.
--   순서: 끄기 스크립트(환불 30) → 위 두 조건 확인 → 이 블록. 10번 개정을 게시한 뒤(고지 기간)에는 잠금 트리거가 약관 문서·terms 를 막아 이 블록도 돌지 않는다.
--   가드를 지난 뒤: 문서 2개와 고친 글은 지금 값이 이 파일의 결과와 같은 것만 되돌린다(다르면 멈추고 손으로 맞춘다 — 그 뒤 관리자 화면에서 고친 글을 몰래 지우지 않게).
--   동의 항목은 판을 내릴 수 없어 옛 본문을 새 판(3판)으로 저장한다(회원이 한 번 더 다시 동의한다). 판이 오르는 저장에는 변경 안내가 있어야 하므로
--   (없으면 CONSENT_NOTE_REQUIRED) 아래 c_revert_note_format 을 쓴다(날짜와 옛 환불 일수는 작업 기록에서 읽는다).
--   BEGIN;
--   SET LOCAL lock_timeout = '3s';
--   SET LOCAL statement_timeout = '30s';
--   DO $revert28$
--   DECLARE
--     c_revert_note_format constant text := '%1$s에 더했던 이용약관 제5조 ④(구매 자료의 다운로드 기간)와 취소/환불정책 3-2절의 환불 신청 기간 변경을 되돌렸습니다. 구매한 자료는 종전처럼 기한 없이 받을 수 있고, 받지 않은 자료의 환불 신청 기간은 구매일 다음 날부터 %2$s일째 되는 날까지입니다.';
--     a jsonb; m jsonb; f jsonb; s jsonb; c jsonb; v_before integer; v_actor uuid; v_save jsonb; n integer;
--     v_item public.signup_consent_items%ROWTYPE;
--     v_tpl public.support_reply_templates%ROWTYPE;
--   BEGIN
--     SELECT details INTO a FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate'
--      ORDER BY created_at DESC LIMIT 1;
--     v_before := (a ->> 'refund_days_before')::integer;
--     IF a IS NULL OR v_before IS NULL THEN RAISE EXCEPTION 'REVERT: bundle28_terms_immediate audit row (refund_days_before) missing'; END IF;
--     -- 가드 ① 끄기 스크립트(환불 = 옛 값)를 먼저
--     SELECT value INTO m FROM public.system_settings WHERE key = 'market_purchase_policy' FOR UPDATE;
--     IF (m ? 'downloadHoldDays') OR (m ? 'downloadAfterDays') OR (m ->> 'refundDays')::integer IS DISTINCT FROM v_before THEN
--       RAISE EXCEPTION 'REVERT: download period is on or refundDays is not % — run periods_off (refund %) first', v_before, v_before;
--     END IF;
--     -- 가드 ② 새 조건이 찍힌 주문·동의 기록 0건
--     IF EXISTS (SELECT 1 FROM public.market_purchase_orders o WHERE o.download_hold_days IS NOT NULL OR o.download_after_days IS NOT NULL
--                  OR o.download_expires_at IS NOT NULL OR o.refund_period_days < v_before)
--        OR EXISTS (SELECT 1 FROM public.market_purchase_notice_acks k WHERE k.download_hold_days IS NOT NULL OR k.download_after_days IS NOT NULL
--                  OR k.refund_days < v_before) THEN
--       RAISE EXCEPTION 'REVERT: orders or consent records made under the new clauses exist — the clauses stay (revise by a new amendment)';
--     END IF;
--     SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
--      WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL ORDER BY u.last_sign_in_at DESC LIMIT 1;
--     -- 문서 2개: 지금 본문이 이 파일의 결과와 같을 때만
--     SELECT value INTO f FROM public.system_settings WHERE key = 'site_footer_content' FOR UPDATE;
--     IF md5(f #>> '{policyDocuments,serviceTerms,content}') <> a #>> '{after_md5,serviceTerms}'
--        OR md5(f #>> '{policyDocuments,refundPolicy,content}') <> a #>> '{after_md5,refundPolicy}' THEN
--       RAISE EXCEPTION 'REVERT: documents changed after bundle28_terms_immediate — merge by hand';
--     END IF;
--     UPDATE public.system_settings SET value = jsonb_set(jsonb_set(value,
--         '{policyDocuments,serviceTerms,content}', a #> '{before,serviceTerms}'), '{policyDocuments,refundPolicy,content}', a #> '{before,refundPolicy}'), updated_at = now()
--      WHERE key = 'site_footer_content';
--     -- 요금제 환불 안내
--     SELECT value INTO s FROM public.system_settings WHERE key = 'pricing_page_content' FOR UPDATE;
--     IF (s -> 'refund_items') IS DISTINCT FROM (a #> '{texts,pricing_refund_items,after}') THEN RAISE EXCEPTION 'REVERT: pricing_page_content.refund_items changed — merge by hand'; END IF;
--     UPDATE public.system_settings SET value = jsonb_set(value, '{refund_items}', a #> '{texts,pricing_refund_items,before}'), updated_at = now() WHERE key = 'pricing_page_content';
--     PERFORM public.record_admin_audit(v_actor, 'pricing_page_content_update', 'pricing_page_content', NULL, NULL, NULL, '28번 약관 즉시 개정 되돌리기',
--       jsonb_build_object('bundle', 'bundle28_terms_immediate_revert'), NULL);
--     -- 정지 안내(저장 함수 — revision +1)
--     SELECT value INTO s FROM public.system_settings WHERE key = 'member_suspension_policy';
--     IF (s #> '{texts,loginBlocked}') IS DISTINCT FROM (a #> '{texts,suspension_loginBlocked,after}')
--        OR (s #> '{texts,noticeDeadlines}') IS DISTINCT FROM (a #> '{texts,suspension_noticeDeadlines,after}') THEN
--       RAISE EXCEPTION 'REVERT: member_suspension_policy texts changed — merge by hand';
--     END IF;
--     v_save := public.save_member_suspension_policy(v_actor, (s ->> 'revision')::integer,
--       jsonb_set(jsonb_set(s, '{texts,loginBlocked}', a #> '{texts,suspension_loginBlocked,before}'), '{texts,noticeDeadlines}', a #> '{texts,suspension_noticeDeadlines,before}'));
--     -- 가입 동의 거절 확인
--     SELECT value INTO s FROM public.system_settings WHERE key = 'signup_consent_texts' FOR UPDATE;
--     IF (s -> 'declineConfirm') IS DISTINCT FROM (a #> '{texts,declineConfirm,after}') THEN RAISE EXCEPTION 'REVERT: signup_consent_texts.declineConfirm changed — merge by hand'; END IF;
--     UPDATE public.system_settings SET value = jsonb_set(value, '{declineConfirm}', a #> '{texts,declineConfirm,before}'), updated_at = now() WHERE key = 'signup_consent_texts';
--     PERFORM public.record_admin_audit(v_actor, 'signup_consent_texts_update', 'system_setting', 'signup_consent_texts', NULL, NULL, '28번 약관 즉시 개정 되돌리기',
--       jsonb_build_object('bundle', 'bundle28_terms_immediate_revert'), NULL);
--     -- 답변 템플릿 1건
--     SELECT * INTO v_tpl FROM public.support_reply_templates WHERE id = (a #>> '{texts,support_reply_template,id}')::uuid FOR UPDATE;
--     IF v_tpl.id IS NULL OR v_tpl.deleted_at IS NOT NULL OR v_tpl.body IS DISTINCT FROM (a #>> '{texts,support_reply_template,after}') THEN
--       RAISE EXCEPTION 'REVERT: support reply template changed — merge by hand';
--     END IF;
--     UPDATE public.support_reply_templates SET body = a #>> '{texts,support_reply_template,before}', revision = revision + 1, updated_by = v_actor, updated_at = now()
--      WHERE id = v_tpl.id;
--     PERFORM public.record_admin_audit(v_actor, 'support_reply_template_save', 'support_reply_template', v_tpl.id::text, NULL, NULL, NULL,
--       jsonb_build_object('created', false, 'revision', v_tpl.revision + 1, 'bundle', 'bundle28_terms_immediate_revert'), NULL);
--     -- 동의 항목: 옛 본문을 새 판으로(변경 안내 필수)
--     SELECT * INTO v_item FROM public.signup_consent_items WHERE key = 'terms';
--     IF v_item.version IS DISTINCT FROM (a #>> '{consent_item,after_version}')::integer OR md5(v_item.content) IS DISTINCT FROM (a #>> '{consent_item,after_md5}') THEN
--       RAISE EXCEPTION 'REVERT: terms consent item changed — merge by hand';
--     END IF;
--     v_save := public.save_signup_consent_item(v_actor, v_item.id, v_item.version, v_item.label, a #>> '{consent_item,before_content}', v_item.required,
--       v_item.policy_slug, v_item.sort_order, v_item.is_active, format(c_revert_note_format, a ->> 'effective_date', v_before), v_item.updated_at, false);
--     IF (v_save ->> 'after_version')::integer IS DISTINCT FROM v_item.version + 1 THEN RAISE EXCEPTION 'REVERT: terms consent item save %', v_save; END IF;
--     PERFORM public.record_admin_audit(v_actor, 'site_footer_save', 'site_footer', 'site_footer_content', NULL, NULL, '28번 약관 즉시 개정 되돌리기',
--       jsonb_build_object('bundle', 'bundle28_terms_immediate_revert', 'restored_md5', a -> 'before_md5'), NULL);
--   END;
--   $revert28$;
--   COMMIT;
--   (사본은 추가 전용이라 되돌린 본문도 새 사본으로 남는다 — 정상.)
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle28_terms_immediate$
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
$bundle28_terms_immediate$;

COMMIT;

-- 확인 조회(읽기만): SQL 편집기는 NOTICE 를 잘 보여 주지 않으므로 결과를 표로 본다.
--   기대값: terms_version 2, eligible_members = gated_members(지금 15 무렵), 문서 md5 두 개 = 리허설 F 의 값, refund_days 30(아직 시행 전),
--   audit_rows 1, lawyer_review '변호사 확인 없음', advance_notice '사전 고지 없음(…)'.
SELECT md5(f.value #>> '{policyDocuments,serviceTerms,content}') AS service_terms_md5,
       md5(f.value #>> '{policyDocuments,refundPolicy,content}') AS refund_policy_md5,
       (SELECT version FROM public.signup_consent_items WHERE key = 'terms') AS terms_version,
       public.consent_eligible_member_count() AS eligible_members,
       (SELECT count(*) FROM public.profiles p JOIN auth.users u ON u.id = p.id
         WHERE NOT public.is_internal_admin_account(u.email) AND p.withdrawn_at IS NULL
           AND ((p.provider = 'kakao' AND p.signup_completed IS TRUE) OR (p.provider IS DISTINCT FROM 'kakao' AND u.email_confirmed_at IS NOT NULL))
           AND EXISTS (SELECT 1 FROM public.consent_missing_required(p.id, '[]'::jsonb))) AS gated_members,
       public.market_purchase_refund_days() AS refund_days,
       (SELECT count(*) FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate') AS audit_rows,
       (SELECT details ->> 'effective_date' FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate'
         ORDER BY created_at DESC LIMIT 1) AS effective_date,
       (SELECT details ->> 'lawyer_review' FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate'
         ORDER BY created_at DESC LIMIT 1) AS lawyer_review,
       (SELECT details ->> 'advance_notice' FROM public.admin_audit_log WHERE action = 'site_footer_save' AND details ->> 'bundle' = 'bundle28_terms_immediate'
         ORDER BY created_at DESC LIMIT 1) AS advance_notice
  FROM public.system_settings f WHERE f.key = 'site_footer_content';
