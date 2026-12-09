-- 32번 묶음 시행 스크립트(단계 5): 연간 회원권 회원 문구 초안(market_pass_content)과 회원 알림 종류 3개(member_notification_texts)를 넣는다.
-- 근거: 계획 docs/plan-bundle32-annual-pass.md 4-5(문구 키·초안)·12-5(결제 고지 초안)·9-1(알림 종류)·7-2(거절 알림 초안)·13-1·13-5 단계 5.
--   마이그레이션이 아니다(적용 이력에 넣지 않는다).
-- 반드시 지킬 순서(계획 13-5): 단계 3(M1~M4 적용·VERIFY) → 단계 4(코드 2차 운영 배포 확인) → 이 스크립트.
--   옛 코드(32번 전)인 채 돌리면, 옛 parseMemberNotificationTexts 가 모르는 종류 키를 보고 알림 문구 전체를 읽지 못해
--   충전 완료·충전/자료 환불·문의 답변 등 모든 회원 알림이 조용히 멈춘다(계획 9-1, src/lib/member-notifications.ts:33-36).
--   그래서 운영에 나가 있는 배포의 커밋을 사람이 Vercel 에서 확인해 c_deployed_commit 에 적어야 돈다. 미리보기 배포·다른 작업 브랜치도 32번 코드를 받아 온 뒤에 돌린다.
--   로컬 개발 서버(localhost:4000 — 운영 DB 를 쓴다)도 같다: 32번 전 코드로 떠 있으면 내리거나 32번 코드로 다시 띄운 뒤에 돌린다(스크립트는 이것을 확인하지 못한다).
-- 실행 방식: 운영 SQL 편집기(postgres)에서 파일 전체를 한 번에 실행한다(대표 승인 뒤). 먼저 맨 끝 COMMIT 을 ROLLBACK 으로 바꾼 판으로 돌려 NOTICE 를 본 뒤 실제 실행한다.
--   [실행 직전 채움] c_mode·c_deployed_commit 이 비어 있으면 멈춘다(두 번째 블록 c_kinds 의 알림 제목·내용이 비어 있어도 멈춘다 — 지금은 초안이 모두 들어 있다).
--   실행 전부터 끝까지 관리자 '회원권 > 회원 문구' 저장·'알림' 문구 저장 금지(저장하면 판 번호가 달라져 둘 중 하나가 충돌로 거절된다).
-- 되풀이 안전: 이미 값이 있는 문구 경로·이미 있는 알림 종류는 건드리지 않고(대표가 고친 글을 덮지 않는다) 없는 것만 더한다. 더할 것이 없으면 NOTICE 만 내고 끝난다.
--   그래서 알림 글을 나중에 채워 다시 돌려도 된다(문구는 그때 이미 있으니 그대로 지나간다).
-- 문구는 초안이다: 계획서에 초안 글이 있는 키는 그 글을 그대로 옮겼고(결제 고지 첫 줄만 {가격} 뒤 '원' — 아래 c_drafts 설명), 나머지 키는 화면이 빈칸 없이
--   보이게 쓴 초안이다(MARKET_PASS_CONTENT_KEYS 의 모든 키 — 숫자는 자리표시로만, 과목 이름은 {과목}). 대표가 클라이언트와 정해 관리자 '회원권 > 회원 문구'(market_pass_content)·'알림'(member_notification_texts)에서 고친다.
-- 사전 검사(하나라도 걸리면 멈춘다): 함수 5개가 M2 값, 서명할 대표 계정, 두 설정 값이 지금 검사를 통과, 초안 모양(비지 않은 글·글 배열), 문구 경로의 위 묶음이 객체.
-- VERIFY(문구): 저장값 = 만든 값, version +1, 있던 글은 한 글자도 바뀌지 않음, 더한 경로 말고는 새 글 없음, market_pass_content_valid 통과, 개인정보 모양 0건,
--   passesPage·checkout·itemDetail 에 상품 행의 과목 이름(subject_label) 글자 없음(계획 4-5 — 과목은 {과목} 으로), 상품마다 결제 전 고지가 만들어지고 남은 자리표시 없음, 작업 기록 1행.
-- VERIFY(알림): 저장값 = 만든 값, 회원권 3종류가 모두 있음, 다른 종류·다른 키는 그대로, member_notification_texts_problem 통과, 작업 기록 1행.
-- 작업 기록: market_pass_content_update(bundle 'bundle32_content_draft' — before·after 전체), member_notification_texts_update(bundle 'bundle32_notifications_on').
-- 화면 캐시: 알림 문구는 60초 캐시(MEMBER_NOTIFICATION_TEXTS_CACHE_SECONDS) — 실행 60초 뒤 관리자 '알림' 화면에 회원권 3종류가 보이는지 확인한다.
-- 되돌리기: 이 스크립트 뒤에 코드를 32번 전으로 되돌리려면 먼저 supabase/scripts/20270101_bundle32_notifications_off.sql(끄기, 계획 13-3 ①')을 돌린다.
--   문구(market_pass_content)는 옛 코드가 읽지 않으므로 남겨 둬도 된다(M2 down 이 설정 키와 함께 지운다).
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '30s';

DO $bundle32_content_draft$
DECLARE
  -- [실행 직전 채움] ---------------------------------------------------------------------------------------------
  c_mode constant text := NULL;                 -- 'apply'
  c_deployed_commit constant text := NULL;      -- 운영에 나가 있는 배포의 커밋(Vercel 에서 확인, 32번 코드 2차여야 한다)
  -- -------------------------------------------------------------------------------------------------------------
  c_tag constant text := 'B32_CONTENT_DRAFT';
  -- 문구 초안(데이터 — 계획 3-7·4-5·6-3·8-5·10-2·10-4·12-5 에 초안 글이 있는 키는 그 글 그대로, 나머지는 초안). 키는 '묶음.키'
  --   (src/lib/market-pass-content.ts MARKET_PASS_CONTENT_KEYS 의 경로 — 모든 키), 값은 글 또는 글 배열(목록 키 passesPage.cautions·
  --   checkout.checkoutItems — checkoutItems 는 DB 가 줄바꿈으로 이어 결제 전 고지를 만든다). 저장값은 관리자 저장 경로
  --   (buildMarketPassContentValue)와 같은 중첩 모양으로 만든다. 자리표시는 키마다 화면·DB 가 채우는 것만 쓴다.
  --   passesPage.refundNotice 는 계획서 초안 끝의 판 표시(' — 8판')만 뺐다.
  --   checkoutItems 첫 줄은 계획 12-5 초안의 {가격} 뒤에 '원'을 붙였다: DB build_market_pass_checkout_notice 가 {가격}을
  --   to_char(price, 'FM999,999,999')(예 300,000)로만 채우고 화면도 숫자만 넣는다 — 모든 글의 {가격} 뒤에는 '원'을 쓴다.
  c_drafts constant jsonb := $drafts${
    "passesPage.title": "연간 회원권",
    "passesPage.intro": "과목별 회원권 하나로 기간 동안 그 과목 자료를 받을 수 있어요",
    "passesPage.scopeDescription": "지금 자료 + 기간 중 새 자료, 일부 제외 자료 있음",
    "passesPage.cardPriceLabel": "{가격}원",
    "passesPage.cardDurationLabel": "이용 기간 {기간}일 · 자동 갱신 없음",
    "passesPage.cardDailyLimitLabel": "하루 {과목} 자료 {하루상한}개 — 같은 자료의 여러 파일은 1개",
    "passesPage.cardRefundSummary": "구입일 다음 날부터 {환불기간}일 안에, 받은 자료가 없을 때만 전액 환불",
    "passesPage.refundNotice": "구입일 다음 날부터 {환불기간}일 안에, 한 번도 받지 않았으면 마이페이지 > 회원권에서 [환불 요청]을 누를 수 있어요 · 한 번이라도 받으면 환불할 수 없어요 · 요청하면 그 기간 자료는 바로 받을 수 없어요(운영팀이 처리하기 전에는 요청을 취소할 수 있어요)",
    "passesPage.cardItemCountLabel": "지금 받을 수 있는 자료 수",
    "passesPage.buyButton": "구매하기",
    "passesPage.extendButton": "기간 연장하기",
    "passesPage.extendNotice": "지금 기간이 끝나는 {만료일}부터 {기간}일이 이어져요",
    "passesPage.myStatusActive": "{과목} 회원권 {만료일}까지 이용 중",
    "passesPage.myStatusNext": "{과목} 회원권 다음 기간 {다음시작일}부터",
    "passesPage.myStatusNextWaiting": "앞 기간을 확인하는 동안 다음 기간은 예정된 시작일({다음시작일})에 시작해요. 앞 기간이 환불·취소로 끝나면 다음 기간이 그때로 앞당겨져요",
    "passesPage.comingSoon": "준비 중",
    "passesPage.noProducts": "지금 판매 중인 회원권이 없어요",
    "passesPage.cautions": [
      "회원권으로 하루에 받을 수 있는 자료는 과목마다 {하루상한}개예요. 같은 자료의 여러 파일은 하나로 세고, 한국 시간으로 날짜가 바뀌면 새로 세요",
      "회원권으로 받은 자료는 '구매한 자료'에 남지 않고, 기간이 끝나면 다시 받을 수 없어요",
      "회원권은 자동으로 갱신되지 않아요. 기간 중에 같은 과목 회원권을 다시 구매하면 지금 기간이 끝난 다음부터 이어져요",
      "계정 공유는 금지되며 이용이 제한될 수 있어요"
    ],
    "checkout.checkoutItems": [
      "{과목} 연간 회원권 · {가격}원 · {기간}일 · 자동 갱신 없음",
      "기간 동안 {과목} 공개 자료(새 자료 포함, 일부 제외 자료 빼고)를 하루 {하루상한}개(같은 자료의 여러 파일은 1개로 셈)까지 받을 수 있어요",
      "회원권으로 받은 자료는 '구매한 자료'에 남지 않고, 기간이 끝나면 다시 받을 수 없어요",
      "환불은 마이페이지 > 회원권에서 [환불 요청]을 눌러 주세요. 결제(구입)일 다음 날부터 {환불기간}일 안에 눌렀고 이 기간에 받은 자료가 없을 때만 전액 환불돼요. 한 번이라도 받으면 환불할 수 없어요. 요청하면 이 기간 자료는 바로 받을 수 없어요(운영팀이 처리하기 전에는 요청을 취소할 수 있어요)",
      "계정 공유는 금지되며 이용이 제한될 수 있어요"
    ],
    "checkout.agreeLabel": "위 내용을 확인했고 결제에 동의합니다",
    "checkout.phoneLabel": "결제 안내를 받을 휴대폰 번호",
    "checkout.payButton": "결제하기",
    "checkout.noticeChanged": "결제 안내 내용이 바뀌었어요. 바뀐 내용을 확인하고 다시 동의해 주세요",
    "checkout.loginRequired": "로그인한 뒤 구매할 수 있어요",
    "checkout.errors.PASS_PRICE_CHANGED": "가격이 바뀌었어요. 바뀐 내용을 확인하고 다시 동의해 주세요",
    "checkout.errors.PASS_SALES_CLOSED": "지금은 이 회원권을 판매하지 않아요",
    "checkout.errors.PASS_ATTEMPT_PAYLOAD_CONFLICT": "결제 정보가 바뀌어 요청을 처리하지 못했어요. 다시 시도해 주세요",
    "checkout.errors.PASS_NOT_OPEN": "회원권 판매를 준비 중이에요",
    "checkout.errors.PHONE_INVALID": "휴대폰 번호 형식을 확인해 주세요",
    "checkout.errors.PAYMENTS_NOT_READY": "지금은 결제를 할 수 없어요. 잠시 뒤 다시 시도해 주세요",
    "checkout.errors.MEMBER_SUSPENDED": "이용이 제한된 계정은 결제할 수 없어요. 고객센터로 문의해 주세요",
    "checkout.errors.MEMBER_WITHDRAWN": "탈퇴했거나 탈퇴 요청을 처리 중인 계정은 결제할 수 없어요",
    "checkout.errors.PAYMENT_SALES_OFF": "지금은 결제를 잠시 멈췄어요. 잠시 뒤 다시 시도해 주세요",
    "checkout.errors.PASS_CONTENT_MISSING": "결제 안내를 불러오지 못해 지금은 결제할 수 없어요. 잠시 뒤 다시 시도해 주세요",
    "checkout.errors.PAYAPP_REQUEST_FAILED": "결제창을 열지 못했어요. 잠시 뒤 다시 시도해 주세요",
    "checkout.errors.PASS_PRODUCT_NOT_FOUND": "회원권 상품을 찾지 못했어요. 회원권 화면에서 다시 골라 주세요",
    "checkout.errors.PASS_PRICE_ABOVE_MAX": "지금은 이 회원권을 결제할 수 없어요. 고객센터로 문의해 주세요",
    "checkout.errors.PASS_ACK_MISMATCH": "결제 조건이 바뀌었어요. 바뀐 내용을 확인하고 다시 동의해 주세요",
    "checkout.errors.PASS_PAYMENT_METHOD_UNAVAILABLE": "지금은 선택한 결제수단을 쓸 수 없어요",
    "checkout.errors.PAYMENT_MERCHANT_MISMATCH": "결제 설정을 확인하는 중이라 지금은 결제할 수 없어요. 잠시 뒤 다시 시도해 주세요",
    "result.completed": "{과목} 회원권 {만료일}까지",
    "result.pending": "결제를 확인하고 있어요. 확인이 늦어지면 마이페이지 > 회원권에서 다시 확인해 주세요",
    "result.failed": "결제가 완료되지 않았어요. 회원권 화면에서 다시 시도해 주세요",
    "result.expired": "결제할 수 있는 시간이 지났어요. 회원권 화면에서 다시 시도해 주세요",
    "result.refunded": "이 결제는 취소(환불)됐어요. 자세한 내용은 마이페이지 > 결제 내역에서 확인해 주세요",
    "result.goToItems": "자료 보러 가기",
    "itemDetail.passDownloadLabel": "회원권으로 받기",
    "itemDetail.passBanner": "{과목} 회원권으로 받는 자료예요 · 오늘 {오늘수}/{하루상한} · {만료일}까지",
    "itemDetail.todayCountLabel": "오늘 {과목} 회원권으로 받은 자료 {오늘수}/{하루상한}개",
    "itemDetail.excludedItem": "회원권 제외 자료예요",
    "itemDetail.promoLink": "{과목} 연간 회원권 알아보기",
    "itemDetail.onHoldNotice": "회원권 환불 요청을 처리하는 중이라 지금은 회원권으로 받을 수 없어요",
    "itemDetail.ownedFileNotice": "구매한 자료로 받아요(받으면 이 주문은 환불할 수 없어요)",
    "passBlock.PASS_DAILY_LIMIT": "오늘 {과목} 회원권으로 받을 수 있는 자료 {하루상한}개를 모두 받았어요 · 한국 시간으로 날짜가 바뀌면 다시 받을 수 있어요 · 내 회원권 보기",
    "passBlock.PASS_ITEM_EXCLUDED": "회원권 제외 자료라 회원권으로 받을 수 없어요",
    "passBlock.PASS_ON_HOLD": "환불 요청을 처리 중이거나 확인 중인 회원권이라 지금은 회원권으로 받을 수 없어요. 마이페이지 > 회원권에서 상태를 확인해 주세요",
    "passBlock.PASS_ITEM_NOT_AVAILABLE": "받으려던 자료는 지금 공개되어 있지 않아 받을 수 없어요",
    "mypage.cardTitle": "내 회원권",
    "mypage.cardEmpty": "이용 중인 회원권이 없어요",
    "mypage.periodListTitle": "{과목} 회원권 기간",
    "mypage.refundGuide": "구입일 다음 날부터 {환불기간}일 안에 한 번도 받지 않은 기간만 [환불 요청]을 누를 수 있어요. 요청은 운영팀이 확인한 뒤 카드 결제를 취소해요. 운영팀이 처리하기 전에는 [요청 취소]로 되돌릴 수 있어요",
    "mypage.periodRefundInfo": "환불 요청 가능 기한 {환불기한} · 이 기간 받은 자료 {받은수}개",
    "mypage.refundButton": "환불 요청",
    "mypage.refundConfirm": "{과목} 회원권 {시작일}~{만료일} 기간을 환불 요청할까요? 요청하면 이 기간 자료를 바로 받을 수 없어요. 운영팀이 처리하기 전에는 [요청 취소]로 되돌릴 수 있어요. 운영팀이 확인한 뒤 결제가 취소돼요",
    "mypage.refundConfirmButton": "환불 요청하기",
    "mypage.refundRequested": "{요청시각}에 환불을 요청했어요 · 처리 중",
    "mypage.refundWithdrawButton": "요청 취소",
    "mypage.refundWithdrawConfirm": "환불 요청을 취소할까요? 취소하면 이 기간 자료를 바로 다시 받을 수 있어요. 자료를 받으면 이 기간은 환불할 수 없어요. 다시 요청은 {환불기한}까지, 받은 자료가 없을 때만 할 수 있어요",
    "mypage.refundWithdrawConfirmButton": "요청 취소하기",
    "mypage.refundWithdrawDone": "환불 요청을 취소했어요 · 이 기간 자료를 다시 받을 수 있어요",
    "mypage.refundRequestRejected": "{과목} 회원권 환불 요청이 거절됐어요 · 사유: {사유} · 궁금한 점은 고객센터 1:1 문의를 남겨 주세요",
    "mypage.paymentsLineLabel": "연간 회원권 · {과목}",
    "mypage.refundRequestErrors.PASS_REFUND_GRANT_NOT_FOUND": "회원권 기간을 찾지 못했어요. 화면을 새로 고친 뒤 다시 확인해 주세요",
    "mypage.refundRequestErrors.PASS_REFUND_NOT_COMPLETED": "결제가 완료된 상태가 아니라 환불 요청할 수 없어요",
    "mypage.refundRequestErrors.PASS_REFUND_PROVIDER_UNVERIFIED": "결제 확인이 끝나지 않아 지금은 환불 요청할 수 없어요. 고객센터 1:1 문의를 남겨 주세요",
    "mypage.refundRequestErrors.PASS_REFUND_PROVIDER_CANCELLED": "이 결제는 이미 취소가 진행 중이에요. 처리가 끝나면 화면에 반영돼요",
    "mypage.refundRequestErrors.PASS_REFUND_ALREADY_OPEN": "이 기간은 이미 환불 요청이 접수되어 처리 중이에요",
    "mypage.refundRequestErrors.PASS_REFUND_NOT_ACTIVE": "지금 상태에서는 이 기간을 환불 요청할 수 없어요",
    "mypage.refundRequestErrors.PASS_REFUND_DOWNLOADED": "이 기간에 받은 자료가 있어 환불할 수 없어요",
    "mypage.refundRequestErrors.PASS_REFUND_PERIOD_ENDED": "환불 요청 기한이 지났어요",
    "mypage.refundRequestErrors.PASS_REFUND_KEY_CONFLICT": "요청을 처리하지 못했어요. 화면을 새로 고친 뒤 다시 시도해 주세요",
    "mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_NOT_FOUND": "환불 요청을 찾지 못했어요. 화면을 새로 고친 뒤 다시 확인해 주세요",
    "mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_NOT_PENDING": "운영팀이 이미 처리를 시작해 취소할 수 없어요",
    "mypage.refundWithdrawErrors.PASS_REFUND_WITHDRAW_CANCEL_PENDING": "결제 취소가 이미 진행 중이라 요청을 취소할 수 없어요",
    "common.genericError": "문제가 생겨 처리하지 못했어요. 잠시 뒤 다시 시도해 주세요",
    "common.statusLabels.active": "이용 중",
    "common.statusLabels.next": "다음 기간",
    "common.statusLabels.refund_pending": "환불 요청 처리 중",
    "common.statusLabels.held": "확인 중",
    "common.statusLabels.refunded": "환불됨",
    "common.statusLabels.revoked": "이용 제한됨",
    "common.statusLabels.expired": "만료",
    "cart.passCoveredNotice": "회원권으로 받을 수 있는 자료예요",
    "email.fromName": "회원권 안내",
    "email.subject": "{과목} 회원권 기간이 {남은일수}일 뒤 끝나요",
    "email.bodyText": "{과목} 연간 회원권 기간이 {만료일}에 끝나요({남은일수}일 남음).\n기간이 끝나면 회원권으로 자료를 받을 수 없어요.\n기간과 받은 자료 수는 마이페이지의 회원권 화면에서 확인할 수 있어요."
  }$drafts$;
  -- 과목 이름을 글자로 쓰면 안 되는 묶음(계획 4-5 — 한 키를 모든 과목이 같이 쓴다)
  c_subject_groups constant text[] := ARRAY['passesPage', 'checkout', 'itemDetail'];
  -- M2(20270102101000_market_pass_core.sql) 적용 뒤 값. 뒤 묶음이 이 함수들을 다시 정의하면 여기와 끄기 스크립트를 함께 고친다.
  c_functions constant text[][] := ARRAY[
    ARRAY['public.market_pass_content_valid(jsonb)', 'f704fa5bd9b3650e51fb88fe788a0590'],
    ARRAY['public.build_market_pass_checkout_notice(uuid)', 'f5dfe9bc73ec7373a52ec1cb996d9722'],
    ARRAY['public.member_facing_text_pii_hits(text)', 'e3e505c20aeb37b9ce94af3dab073d90'],
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_before jsonb;
  v_after jsonb;
  v_saved jsonb;
  v_path text[];
  v_key text;
  v_added text[] := ARRAY[]::text[];
  v_kept text[] := ARRAY[]::text[];
  v_product uuid;
  v_notice jsonb;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  IF c_mode IS DISTINCT FROM 'apply' THEN
    RAISE EXCEPTION '%: set c_mode to apply', c_tag;
  END IF;
  IF c_deployed_commit IS NULL OR c_deployed_commit !~ '^[0-9a-f]{7,40}$' THEN
    RAISE EXCEPTION '%: c_deployed_commit is empty — check the production deployment commit (bundle 32 code, stage 4) on Vercel and write it here', c_tag;
  END IF;
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition (apply M2 20270102101000_market_pass_core.sql first)', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;
  -- 초안 모양: 경로는 '묶음.키' 또는 '묶음.묶음.키', 값은 비지 않은 글 또는 비지 않은 글들의 배열
  IF EXISTS (SELECT 1 FROM jsonb_each(c_drafts) d
              WHERE d.key !~ '^[A-Za-z]+(\.[A-Za-z]+)?\.[A-Za-z_]+$'
                 OR NOT ((jsonb_typeof(d.value) = 'string' AND btrim(d.value #>> '{}') <> '')
                         OR (jsonb_typeof(d.value) = 'array' AND jsonb_array_length(d.value) > 0
                             AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(d.value) e
                                              WHERE jsonb_typeof(e) <> 'string' OR btrim(e #>> '{}') = '')))) THEN
    RAISE EXCEPTION '%: c_drafts malformed', c_tag;
  END IF;

  SELECT s.value INTO v_before FROM public.system_settings s WHERE s.key = 'market_pass_content' FOR UPDATE;
  IF v_before IS NULL OR public.market_pass_content_valid(v_before) IS NOT NULL THEN
    RAISE EXCEPTION '%: market_pass_content missing or invalid (%)', c_tag, public.market_pass_content_valid(v_before);
  END IF;

  -- 새 값 만들기: 값이 없는 경로에만 초안을 넣는다(있는 글은 그대로 — 대표가 고친 글을 덮지 않는다) ----------------------
  v_after := v_before;
  FOR v_key IN SELECT d.key FROM jsonb_each(c_drafts) d ORDER BY d.key LOOP
    v_path := string_to_array(v_key, '.');
    FOR i IN 1 .. array_length(v_path, 1) - 1 LOOP
      IF (v_after #> v_path[1:i]) IS NULL THEN
        v_after := jsonb_set(v_after, v_path[1:i], '{}'::jsonb);
      ELSIF jsonb_typeof(v_after #> v_path[1:i]) <> 'object' THEN
        RAISE EXCEPTION '%: % is not an object in market_pass_content', c_tag, array_to_string(v_path[1:i], '.');
      END IF;
    END LOOP;
    IF (v_after #> v_path) IS NULL THEN
      v_after := jsonb_set(v_after, v_path, c_drafts -> v_key);
      v_added := v_added || v_key;
    ELSE
      v_kept := v_kept || v_key;
    END IF;
  END LOOP;
  IF cardinality(v_added) = 0 THEN
    RAISE NOTICE 'B32_CONTENT_DRAFT: every draft path already has a text — nothing to add (version %)', v_before ->> 'version';
    RETURN;
  END IF;
  v_after := jsonb_set(v_after, '{version}', to_jsonb((v_before ->> 'version')::integer + 1));
  IF public.market_pass_content_valid(v_after) IS NOT NULL THEN
    RAISE EXCEPTION '%: new market_pass_content is invalid at %', c_tag, public.market_pass_content_valid(v_after);
  END IF;
  -- 관리자 저장(save_market_pass_content)과 같은 개인정보 모양 검사
  IF EXISTS (SELECT 1 FROM jsonb_path_query(v_after, 'strict $.** ? (@.type() == "string")') v
              WHERE cardinality(public.member_facing_text_pii_hits(v #>> '{}')) > 0) THEN
    RAISE EXCEPTION '%: a text looks like personal data (phone, email, resident number)', c_tag;
  END IF;

  UPDATE public.system_settings SET value = v_after, updated_at = now() WHERE key = 'market_pass_content';
  PERFORM public.record_admin_audit(v_actor, 'market_pass_content_update', 'system_setting', 'market_pass_content', NULL, NULL,
    '32번 시행: 회원권 회원 문구 초안 — SQL 스크립트 supabase/scripts/20270101_bundle32_content_draft.sql',
    jsonb_build_object('bundle', 'bundle32_content_draft',
                       'changed_keys', (SELECT to_jsonb(array_agg(DISTINCT split_part(k, '.', 1) ORDER BY split_part(k, '.', 1))) FROM unnest(v_added) k),
                       'added_paths', to_jsonb(v_added), 'kept_paths', to_jsonb(v_kept),
                       'version', (v_after ->> 'version')::integer, 'actor_role', 'owner',
                       'before', v_before, 'after', v_after, 'deployed_commit', c_deployed_commit,
                       'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  SELECT s.value INTO v_saved FROM public.system_settings s WHERE s.key = 'market_pass_content';
  IF v_saved IS DISTINCT FROM v_after OR (v_saved ->> 'version')::integer IS DISTINCT FROM (v_before ->> 'version')::integer + 1 THEN
    RAISE EXCEPTION 'VERIFY: saved market_pass_content differs (or version is not +1)';
  END IF;
  IF public.market_pass_content_valid(v_saved) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: market_pass_content_valid %', public.market_pass_content_valid(v_saved);
  END IF;
  -- 있던 글(배열 포함)은 한 글자도 바뀌지 않았다
  IF EXISTS (WITH RECURSIVE t(path, val) AS (
               SELECT ARRAY[e.key], e.value FROM jsonb_each(v_before) e WHERE e.key <> 'version'
               UNION ALL
               SELECT t.path || e.key, e.value
                 FROM t, jsonb_each(CASE WHEN jsonb_typeof(t.val) = 'object' THEN t.val ELSE '{}'::jsonb END) e)
             SELECT 1 FROM t WHERE jsonb_typeof(t.val) <> 'object' AND (v_saved #> t.path) IS DISTINCT FROM t.val) THEN
    RAISE EXCEPTION 'VERIFY: an existing text changed';
  END IF;
  -- 새 글은 더한 경로뿐이고 초안 그대로다
  IF EXISTS (WITH RECURSIVE t(path, val) AS (
               SELECT ARRAY[e.key], e.value FROM jsonb_each(v_saved) e WHERE e.key <> 'version'
               UNION ALL
               SELECT t.path || e.key, e.value
                 FROM t, jsonb_each(CASE WHEN jsonb_typeof(t.val) = 'object' THEN t.val ELSE '{}'::jsonb END) e)
             SELECT 1 FROM t
              WHERE jsonb_typeof(t.val) <> 'object' AND (v_before #> t.path) IS DISTINCT FROM t.val
                AND NOT (array_to_string(t.path, '.') = ANY (v_added) AND t.val = c_drafts -> array_to_string(t.path, '.')))
     OR EXISTS (SELECT 1 FROM unnest(v_added) k WHERE (v_saved #> string_to_array(k, '.')) IS DISTINCT FROM c_drafts -> k) THEN
    RAISE EXCEPTION 'VERIFY: new texts must be exactly the added draft paths';
  END IF;
  -- 과목 이름은 {과목} 으로만(계획 4-5)
  IF EXISTS (SELECT 1 FROM public.market_pass_products p, unnest(c_subject_groups) g,
                    jsonb_path_query(COALESCE(v_saved -> g, '{}'::jsonb), 'strict $.** ? (@.type() == "string")') v
              WHERE strpos(v #>> '{}', p.subject_label) > 0) THEN
    RAISE EXCEPTION 'VERIFY: a subject name is written as text in passesPage / checkout / itemDetail (use {과목})';
  END IF;
  -- 상품마다 결제 전 고지가 만들어지고, 채우지 못한 자리표시가 남지 않는다(남으면 회원이 {…} 글자에 동의하게 된다)
  FOR v_product IN SELECT p.id FROM public.market_pass_products p ORDER BY p.sort_order, p.id LOOP
    v_notice := public.build_market_pass_checkout_notice(v_product);
    IF (v_notice ->> 'ok') IS DISTINCT FROM 'true' OR (v_notice ->> 'text') ~ '\{[^{}]*\}' THEN
      RAISE EXCEPTION 'VERIFY: checkout notice for product % (%)', v_product, COALESCE(v_notice ->> 'code', 'placeholder left');
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'market_pass_content_update' AND details ->> 'bundle' = 'bundle32_content_draft'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B32_CONTENT_DRAFT OK: market_pass_content version % → %, added % path(s), kept % path(s) already set: %',
    v_before ->> 'version', v_saved ->> 'version', cardinality(v_added), cardinality(v_kept), array_to_string(v_kept, ', ');
END;
$bundle32_content_draft$;

-- 회원 알림 종류 3개(계획 9-1): 위 블록과 같은 거래에서 넣는다. 위 블록의 c_mode·c_deployed_commit 확인이 이 블록에도 걸린다(위에서 멈추면 여기까지 오지 않는다).
-- 사전 검사: 함수 2개가 M2 값, 알림 문구 값이 지금 검사를 통과, 넣을 종류의 제목·내용이 모두 채워져 있음, 자리표시가 종류마다 허용된 것뿐.
-- 넣는 값: 아직 없는 종류만 kinds 에 더하고 revision +1(이미 있는 종류는 대표가 고친 글·켜기 값 그대로 둔다).
--   글은 초안 — 시행 뒤 대표가 관리자 '알림' 화면(/admin/notifications)에서 고치고, 끌 수 있는 종류는 끌 수 있다.
--   marketPassRefundRejected 는 끌 수 없고 내용에 {사유} 가 꼭 있어야 한다(DB v_locked — 계획 9-1).
-- 계획서 초안: marketPassRefundRejected 내용만 있다(7-2 "{과목} 회원권 환불 요청이 거절됐어요. 사유: {사유}" — 그대로). 나머지 제목·내용은
--   기존 회원 알림(16·28번) 말투로 쓴 초안이다(숫자는 자리표시로만, 다시 구매 권유 없음 — 계획 9-5). 비어 있으면 멈추는 검사는 그대로 둔다.
-- 작업 기록: member_notification_texts_update(bundle 'bundle32_notifications_on').
DO $bundle32_notifications_on$
DECLARE
  c_tag constant text := 'B32_NOTIFICATIONS_ON';
  -- 알림 글(데이터). 종류 순서는 DB member_notification_texts_problem 의 v_kinds 끝 3개와 같다.
  -- 글은 초안(시행 뒤 대표가 관리자 '알림' 화면에서 고친다). 자리표시는 아래 c_placeholders 의 것만 쓸 수 있다.
  c_kinds constant jsonb := $kinds${
    "marketPassExpiring": {
      "enabled": true,
      "title": "{과목} 회원권 기간이 곧 끝나요",
      "message": "{과목} 연간 회원권 기간이 {기한}에 끝나요({남은일수}일 남음). 기간이 끝나면 회원권으로 자료를 받을 수 없으니 마이페이지 > 회원권에서 기간을 확인해 주세요."
    },
    "marketPassRefundCompleted": {
      "enabled": true,
      "title": "{과목} 회원권 환불이 완료됐어요",
      "message": "{과목} 연간 회원권 {금액}원 환불이 완료됐어요. 환불 반영 시점은 결제수단에 따라 다를 수 있어요."
    },
    "marketPassRefundRejected": {
      "enabled": true,
      "title": "{과목} 회원권 환불 요청이 거절됐어요",
      "message": "{과목} 회원권 환불 요청이 거절됐어요. 사유: {사유}"
    }
  }$kinds$;
  c_kind_keys constant text[] := ARRAY['marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- 종류마다 쓸 수 있는 자리표시(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KINDS 의 placeholders — 계약 시험이 대조한다).
  --   DB 검사는 자리표시를 보지 않으므로 여기서 막는다(관리자 화면 저장 전 검사와 같은 규칙).
  c_placeholders constant jsonb := $placeholders${
    "marketPassExpiring": ["{과목}", "{기한}", "{남은일수}"],
    "marketPassRefundCompleted": ["{과목}", "{금액}"],
    "marketPassRefundRejected": ["{과목}", "{사유}"]
  }$placeholders$;
  c_functions constant text[][] := ARRAY[
    ARRAY['public.member_notification_texts_problem(jsonb)', '10b1a8055ca3a4124242386e50a851c4'],
    ARRAY['public.record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)', 'a42b474d9d95753ffba5041acb0c1c77']
  ];
  v_actor uuid;
  v_texts jsonb;
  v_texts_new jsonb;
  v_saved jsonb;
  v_add jsonb;
  v_missing text;
  v_bad text;
  v_revision integer;
  v_started constant timestamptz := clock_timestamp();
  i integer;
BEGIN
  FOR i IN 1 .. array_length(c_functions, 1) LOOP
    IF to_regprocedure(c_functions[i][1]) IS NULL OR md5(pg_get_functiondef(to_regprocedure(c_functions[i][1]))) <> c_functions[i][2] THEN
      RAISE EXCEPTION '%: % is not the expected definition (apply M2 20270102101000_market_pass_core.sql first)', c_tag, c_functions[i][1];
    END IF;
  END LOOP;
  IF ARRAY(SELECT k FROM jsonb_object_keys(c_kinds) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(c_kind_keys) k ORDER BY k)
     OR ARRAY(SELECT k FROM jsonb_object_keys(c_placeholders) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(c_kind_keys) k ORDER BY k) THEN
    RAISE EXCEPTION '%: c_kinds / c_placeholders must hold exactly the three market pass kinds', c_tag;
  END IF;
  SELECT p.id INTO v_actor FROM public.profiles p JOIN auth.users u ON u.id = p.id
   WHERE p.is_admin IS TRUE AND p.admin_role = 'owner' AND u.last_sign_in_at IS NOT NULL
   ORDER BY u.last_sign_in_at DESC LIMIT 1;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION '%: signed-in owner account not found', c_tag;
  END IF;
  SELECT s.value INTO v_texts FROM public.system_settings s WHERE s.key = 'member_notification_texts' FOR UPDATE;
  IF v_texts IS NULL OR public.member_notification_texts_problem(v_texts) IS NOT NULL THEN
    RAISE EXCEPTION '%: member_notification_texts missing or invalid (%)', c_tag, public.member_notification_texts_problem(v_texts);
  END IF;

  -- 아직 없는 종류만 더한다(있는 종류는 대표가 고친 글·켜기 값 그대로)
  SELECT COALESCE(jsonb_object_agg(k.key, k.value), '{}'::jsonb) INTO v_add
    FROM jsonb_each(c_kinds) k WHERE NOT (v_texts -> 'kinds') ? k.key;
  IF v_add = '{}'::jsonb THEN
    RAISE NOTICE 'B32_NOTIFICATIONS_ON: the three market pass kinds are already in member_notification_texts — nothing to add (revision %)', v_texts ->> 'revision';
    RETURN;
  END IF;
  SELECT string_agg(k.key || '.' || f.fld, ', ' ORDER BY k.key, f.fld) INTO v_missing
    FROM jsonb_each(v_add) k, unnest(ARRAY['title', 'message']) AS f(fld)
   WHERE jsonb_typeof(k.value -> f.fld) IS DISTINCT FROM 'string' OR btrim(k.value ->> f.fld) = '';
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION '%: fill c_kinds before running (no draft in the plan — the owner writes them): %', c_tag, v_missing;
  END IF;
  SELECT string_agg(DISTINCT k.key || ' ' || m.token[1], ', ') INTO v_bad
    FROM jsonb_each(v_add) k, unnest(ARRAY['title', 'message']) AS f(fld),
         regexp_matches(k.value ->> f.fld, '\{[^{}]*\}', 'g') AS m(token)
   WHERE NOT (c_placeholders -> k.key) ? m.token[1];
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION '%: placeholder not allowed for the kind: %', c_tag, v_bad;
  END IF;

  v_revision := (v_texts ->> 'revision')::integer;
  v_texts_new := jsonb_set(jsonb_set(v_texts, '{kinds}', (v_texts -> 'kinds') || v_add), '{revision}', to_jsonb(v_revision + 1));
  IF public.member_notification_texts_problem(v_texts_new) IS NOT NULL THEN
    RAISE EXCEPTION '%: new member_notification_texts is invalid at %', c_tag, public.member_notification_texts_problem(v_texts_new);
  END IF;
  UPDATE public.system_settings SET value = v_texts_new, updated_at = now() WHERE key = 'member_notification_texts';
  PERFORM public.record_admin_audit(v_actor, 'member_notification_texts_update', 'system_settings', 'member_notification_texts', NULL, NULL,
    '32번 시행: 회원권 알림 종류 3개 넣기 — SQL 스크립트 supabase/scripts/20270101_bundle32_content_draft.sql',
    jsonb_build_object('bundle', 'bundle32_notifications_on', 'revision_before', v_revision, 'revision_after', v_revision + 1,
                       'changes', (SELECT jsonb_agg(jsonb_build_object('path', 'kinds.' || k.key || '.' || f.key, 'before', NULL, 'after', f.value)
                                                    ORDER BY k.key, f.key)
                                     FROM jsonb_each(v_add) k, jsonb_each(k.value) f),
                       'saved_at', to_jsonb(clock_timestamp())), NULL);

  -- VERIFY ---------------------------------------------------------------------------------------------------------
  SELECT s.value INTO v_saved FROM public.system_settings s WHERE s.key = 'member_notification_texts';
  IF v_saved IS DISTINCT FROM v_texts_new
     OR NOT ((v_saved -> 'kinds') ?& c_kind_keys)
     OR ((v_saved -> 'kinds') - ARRAY(SELECT jsonb_object_keys(v_add))) IS DISTINCT FROM (v_texts -> 'kinds')
     OR (v_saved - 'kinds' - 'revision') IS DISTINCT FROM (v_texts - 'kinds' - 'revision')
     OR (v_saved ->> 'revision')::integer IS DISTINCT FROM v_revision + 1 THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts (only the missing market pass kinds and revision may change)';
  END IF;
  IF public.member_notification_texts_problem(v_saved) IS NOT NULL THEN
    RAISE EXCEPTION 'VERIFY: member_notification_texts_problem %', public.member_notification_texts_problem(v_saved);
  END IF;
  IF (SELECT count(*) FROM public.admin_audit_log WHERE action = 'member_notification_texts_update' AND details ->> 'bundle' = 'bundle32_notifications_on'
       AND (details ->> 'saved_at')::timestamptz >= v_started) <> 1 THEN
    RAISE EXCEPTION 'VERIFY: audit row';
  END IF;
  RAISE NOTICE 'B32_NOTIFICATIONS_ON OK: added kinds % — member_notification_texts revision % → %',
    (SELECT string_agg(k, ', ' ORDER BY k) FROM jsonb_object_keys(v_add) k), v_revision, v_revision + 1;
END;
$bundle32_notifications_on$;

COMMIT;

-- 확인 조회(읽기만): 문구 판 번호·값 md5, 알림 편집 번호와 회원권 3종류의 켜기 값
SELECT (SELECT s.value -> 'version' FROM public.system_settings s WHERE s.key = 'market_pass_content') AS pass_content_version,
       (SELECT md5(s.value::text) FROM public.system_settings s WHERE s.key = 'market_pass_content') AS pass_content_md5,
       (SELECT s.value -> 'revision' FROM public.system_settings s WHERE s.key = 'member_notification_texts') AS notification_revision,
       (SELECT jsonb_object_agg(k.key, k.value -> 'enabled') FROM public.system_settings s, jsonb_each(s.value -> 'kinds') k
         WHERE s.key = 'member_notification_texts' AND k.key IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) AS pass_kinds_enabled;
