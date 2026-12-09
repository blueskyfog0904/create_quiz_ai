// 관리자 작업 기록(계획 U3-5)의 종류 목록. 기록하는 코드와 조회 화면이 같이 쓰는 한 곳이다.
// DB(admin_audit_log.action)는 CHECK로 묶지 않으므로, 종류를 더할 때는 여기에 한 줄을 더한다.
// DB 함수 안에서 적는 종류(admin_permissions_replace, admin_account_revoke)도 이 목록에 있어야 한다(계약 테스트가 맞춰 본다).
export const ADMIN_AUDIT_ACTIONS = {
  credit_grant: '크레딧 수동 지급',
  credit_grant_limits_update: '크레딧 지급 기본 한도 변경',
  credit_revoke: '크레딧 수동 회수',
  market_refund_approve: '마켓 환불 승인',
  market_refund_reject: '마켓 환불 거부',
  market_refund_exception: '마켓 예외 환불(하자·고객센터 접수)',
  market_refund_owner_settle: '마켓 환불 대표 정산',
  support_ticket_reply: '문의 답변',
  market_item_status_change: '상품 상태 변경',
  market_item_price_change: '상품 가격 변경',
  market_item_delete: '상품 삭제(이력 있으면 숨김)',
  pricing_plan_create: '요금제 추가',
  pricing_plan_update: '요금제 수정',
  pricing_plan_delete: '요금제 삭제',
  pricing_plan_status_change: '요금제 판매 상태 변경',
  pricing_page_content_update: '충전 화면 문구 수정',
  point_charge_policy_update: '충전 결제 고지 문구 수정',
  point_charge_source_hold: '충전 크레딧 수동 사용 보류(SQL 템플릿)',
  point_charge_source_release: '충전 크레딧 수동 보류 해제(SQL 템플릿)',
  site_footer_save: '약관·바닥글 저장',
  site_brand_update: '사이트 이름·소개 문구 수정',
  market_purchase_policy_update: '자료 구매 고지 문구 수정',
  market_file_type_update: '파일 유형 수정',
  site_logo_update: '사이트 로고 변경',
  site_logo_reset: '사이트 로고 기본값으로 되돌리기',
  site_tab_icon_update: '브라우저 탭 아이콘 변경',
  site_tab_icon_reset: '브라우저 탭 아이콘을 사이트 로고로 되돌리기',
  storefront_header_links_update: '회원 헤더 상단 메뉴 수정',
  signup_consent_item_save: '가입 동의 항목 저장',
  signup_consent_item_revise: '가입 동의 다시 받기(약관 개정)',
  signup_consent_texts_update: '가입 동의 안내 문구 수정',
  market_review_delete: '후기 삭제',
  payment_sales_stop: '충전 판매 중지',
  admin_account_create: '관리자 계정 생성',
  admin_account_delete: '관리자 계정 삭제',
  admin_account_password_reset: '관리자 비밀번호 재설정(대표)',
  admin_own_password_change: '내 비밀번호 변경',
  admin_permissions_replace: '관리자 권한 부여·회수',
  admin_account_revoke: '관리자 권한 해제',
  admin_account_grant_owner: '대표로 지정',
  // 10번 묶음(회원 탈퇴·익명화): 모두 DB 함수가 같은 트랜잭션에서 남긴다.
  member_withdraw: '회원 탈퇴 처리(익명화, 대표)',
  member_withdraw_request: '회원 탈퇴 요청 기록(이메일·전화)',
  member_withdraw_request_reply: '탈퇴 요청 고지 발송·회신 기록',
  member_text_redact: '문의·환불 기록 가림',
  member_text_reviewed: '문의·환불 기록 가림 확인(가릴 것 없음)',
  withdrawn_held_order_close: '탈퇴 회원 보류 주문 닫기',
  withdrawn_member_event: '탈퇴 회원 보관함 추가 기록',
  withdrawn_record_view: '탈퇴 회원 보관 기록 열람',
  // 대표의 탈퇴 요청 취소는 route 가 남긴다(DB 함수가 행위자를 받지 않음).
  member_withdraw_request_cancel: '회원 탈퇴 요청 취소(대표)',
  // 10번 약관 문구 스크립트가 탈퇴 안내 문구(정책 texts)를 바꿀 때 남긴다.
  member_withdrawal_policy_update: '회원 탈퇴 안내 문구 변경',
  // 15번 묶음(공지 팝업·30일 전 고지): 팝업 저장은 DB 함수(save_site_notice_popup)가, 게시·시행·그만두기는 10번 약관 스크립트가 남긴다.
  site_notice_popup_save: '공지 팝업 저장',
  policy_upcoming_publish: '변경 예정 약관 게시',
  policy_upcoming_apply: '변경 예정 약관 시행',
  policy_upcoming_withdraw: '변경 예정 약관 고지 그만둠',
  // 11번 묶음(결제 화면 단순화): 접는 동의 문구 넣기(스크립트 A)·동의 방식 바꾸기(스크립트 B·되돌림)는 SQL 스크립트가 남긴다.
  // 관리자 화면 저장은 지금처럼 market_purchase_policy_update·point_charge_policy_update 로 남긴다.
  checkout_consent_keys_seed: '결제 동의 새 방식 문구 넣기(SQL 스크립트)',
  checkout_consent_format_change: '결제 동의 방식 바꾸기(SQL 스크립트)',
  // 12번 묶음(회원 이용 정지·관리자 메모): 모두 DB 함수가 같은 거래에서 남긴다(자유 글 없이 범위·분류·기간·글자 수만).
  member_suspend: '회원 이용 정지',
  member_suspension_lift: '회원 이용 정지 해제',
  member_suspension_notice_record: '정지 알림 발송 기록',
  member_note_add: '회원 관리자 메모 추가',
  member_note_delete: '회원 관리자 메모 삭제',
  member_note_redact: '회원 관리자 메모 가림(대표)',
  member_suspension_policy_update: '이용 정지 안내 문구 수정',
  // 13번 묶음(CS 도구): 답변 수정은 DB 함수(save_support_ticket_answer)가 같은 거래에서 남긴다(사유 원문 없이 글자 수만).
  // 나머지는 route·서버 액션이 남기고, 모두 details.request(IP·기기)를 넣는다. 열람은 작업 기록이 아니라 admin_member_access_log 에 남긴다.
  support_ticket_reply_edit: '문의 답변 수정',
  support_category_create: '문의 카테고리 추가',
  support_category_update: '문의 카테고리 수정',
  support_category_hide: '문의 카테고리 숨김',
  support_category_restore: '문의 카테고리 다시 사용',
  support_reply_template_save: '답변 템플릿 저장',
  support_reply_template_hide: '답변 템플릿 숨김',
  support_page_content_update: '고객지원 안내 문구 수정',
  // 14번 묶음(공지 게시판 + FAQ): 모두 DB 함수가 같은 거래에서 남긴다(제목·본문 원문 없이 지문·글자 수·바뀐 칸만 — 원문은 판 이력 표).
  site_board_post_save: '공지·FAQ 글 저장',
  site_board_post_delete: '공지·FAQ 글 삭제',
  site_board_post_reorder: '공지 고정·FAQ 순서 변경',
  site_board_post_redact: '공지·FAQ 글 가림',
  site_board_content_update: '공지·FAQ 안내 문구 수정',
  // 16번 묶음(회원 알림 문구 + 공지 알림): 모두 DB 함수가 같은 거래에서 남긴다. 보내기·회수 기록에는 제목·내용 원문과 회원 id 가 없다
  // (원문은 가릴 수 있는 기록 표). 문구 수정 기록은 회사 공개 문구라 바뀐 경로의 before·after 원문을 남긴다(계획 4절 예외).
  // 회원에 관한 결제·환불 처리가 아니므로 paymentLinkedActions 에 넣지 않는다(13번 14절 규칙).
  member_notification_texts_update: '회원 알림 문구 수정',
  member_broadcast_send: '공지 알림 보내기',
  member_broadcast_retract: '공지 알림 회수',
  // 17번 묶음(상품 정보 입력 보완): 모두 DB 함수가 같은 거래에서 남긴다. 결제 연결 아님(paymentLinkedActions 에 넣지 않음).
  // 이용 근거 기록에는 메모·증빙 위치 전문이 있다(회사 내부 업무 기록 — 입력 칸 옆에 개인정보를 넣지 말라는 안내).
  market_item_option_save: '상품 목록 항목(학년·자료유형·이용 근거) 저장',
  market_item_option_reorder: '상품 목록 항목 순서 변경',
  market_item_usage_basis_save: '상품 원저작물 이용 근거 저장',
  market_item_display_update: '상품 표시 설정 수정',
  // 18번 묶음(상품 업로드 개선): 복제·같은 구성으로 다음 상품은 DB 함수가 같은 거래에서 남긴다(결제 연결 아님).
  market_item_duplicate: '상품 복제·같은 구성으로 새 상품',
  // 19번 묶음(상품 표시 설정): 순서는 DB 함수가, 표시명 일괄 변경은 SQL 스크립트(실행·되돌림)가 남긴다(결제 연결 아님).
  market_subproduct_reorder: '서브상품 순서 변경',
  market_bundle_label_bulk_update: '전체구매 표시명 일괄 변경(SQL 스크립트)',
  // 23번 묶음(매출·정산 CSV): 내려받기는 route 가 파일을 주기 전에(지문 sha256·기간·정의 판·줄 수·합계 몇 개), 문구 수정은 서버 액션이 남긴다.
  // 결제 처리가 아니라 조회라 paymentLinkedActions 에 넣지 않는다(13번 보관 정책 2년 쪽, 계획 8절).
  sales_report_export: '매출·정산 CSV 내려받기',
  sales_report_content_update: '매출 CSV 안내 문구 수정',
  // 22번 묶음(홈 진열): 홈 진열·배너 저장은 route 가 저장 성공 뒤 남긴다(제목·문구 원문 없이 종류·켜기·제목 글자 수·상품 id·기간·링크 차이와 details.request).
  // 첫 값 넣기는 SQL 스크립트가 남긴다. 결제 연결 아님(13번 보관 정책 2년 쪽).
  market_home_sections_save: '홈 진열 저장',
  market_home_sections_seed: '홈 진열 첫 값 넣기(SQL 스크립트)',
  main_ad_carousel_save: '홈 배너 저장',
  // 28번 묶음(구매 자료 다운로드 기간): 숫자 저장은 서버 액션이(바꾸기 전·뒤 두 일수, 편집 번호·동의 지문 전·뒤),
  // 기한 다시 열기는 DB 함수(admin_extend_market_download)가 같은 거래에서 남긴다(주문, 기한 전·뒤, 받은 주문인지, 사유 글자 수, 문의 id).
  market_download_period_update: '자료 다운로드 기간 변경',
  market_download_extend: '자료 다운로드 기한 다시 열기',
  // 30번 묶음(쿠폰, 계획 7-5): 모두 DB 함수가 같은 거래에서 남긴다(details 에 쿠폰 이름 — 번호 원문은 넣지 않고 끝 4자리·개수만).
  // 크레딧 지급·회수와 같은 결제 연결(5년) 쪽 후보로 13번 보관 정책에 적는다(paymentLinkedActions 정책 값은 그 작업 때).
  coupon_create: '쿠폰 만들기',
  coupon_codes_generate: '쿠폰 번호 만들기',
  coupon_codes_take: '쿠폰 번호 가져가기',
  coupon_codes_distribution_cancel: '쿠폰 번호 배포 취소',
  coupon_codes_reveal: '쿠폰 번호 다시 보기',
  coupon_distribution_assign: '쿠폰 배포 담당 변경',
  coupon_status_change: '쿠폰 중지·재개·종료',
  coupon_revoke: '쿠폰 지급분 회수',
  coupon_policy_update: '쿠폰 상한 설정 변경',
  coupon_content_update: '쿠폰 회원 문구 수정',
  // 32번 묶음(연간 회원권, 계획 11-7): 아래는 모두 DB 함수가 같은 거래에서 남긴다. 회원의 [환불 요청]·[요청 취소]는 관리자 행위가 아니라 남기지 않는다.
  // 결제 연결(5년) 쪽: admin_revoke·hold_release·order_review·withdrawn_order_close·refund_*·cancel_request_confirm
  // (paymentLinkedActions 정책 값은 13번 보관 정책 작업 때 — 쿠폰과 같음).
  market_pass_product_update: '회원권 상품 변경',
  market_pass_policy_update: '회원권 설정 변경',
  market_pass_content_update: '회원권 회원 문구 수정',
  market_pass_admin_revoke: '회원권 회수(대표)',
  market_pass_hold_release: '회원권 격리 해제(대표)',
  market_pass_order_review: '회원권 주문 수동 확인',
  market_pass_withdrawn_order_close: '탈퇴 회원 회원권 보류 주문 닫기(대표)',
  market_pass_refund_owner: '회원권 환불 처리(대표)',
  market_pass_refund_owner_denied: '회원권 환불 처리 거절됨(다시 판정)',
  market_pass_refund_reject: '회원권 환불 요청 거절(대표)',
  market_pass_cancel_request_confirm: '회원권 취소 요청 확인(대표)',
  market_pass_refund_retry: '회원권 환불 재처리(대표)',
  market_pass_refund_manual_complete: '회원권 환불 수동 완료(대표)',
  market_pass_item_exclusion_change: '상품 회원권 제외 변경',
} as const

export type AdminAuditAction = keyof typeof ADMIN_AUDIT_ACTIONS

// 조회 화면의 출처: 이 기록(admin_audit_log)과 결제 쪽 조치 기록(payment_admin_actions)을 합쳐 본다.
export const ADMIN_AUDIT_SOURCE_LABELS = {
  admin: '관리자 작업',
  payment: '결제 조치',
} as const

export type AdminAuditSource = keyof typeof ADMIN_AUDIT_SOURCE_LABELS
