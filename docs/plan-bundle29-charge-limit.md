# 29번 묶음 계획: 1회 충전 한도 100,000원 → 300,000원

작성일: 2026-12-01 · 요청: 대표("일단 30만원까지 결제 가능하게 변경해줘.")

## 0. 배경과 결정
- 지금 1회 충전(결제) 한도는 100,000원이다. 페이앱이 건 한도가 아니라 예전 토스페이먼츠 가맹점 심사 조건('충전형 포인트는 1회 10만원 이하')을 맞추려고 사이트가 건 한도다(`docs/tosspayments-point-charge-compliance-plan.md`). 결제사는 그 뒤 페이앱으로 바뀌었다.
- 대표 결정(말 그대로): "일단 30만원까지 결제 가능하게 변경해줘." 페이앱 가맹점 계약에 금액 조건이 붙어 있는지는 확인하지 않았다(대표가 '그 이상 가능한 걸로 알고 있다'고 함). 이 계획은 그 확인을 하지 않는다.
- 범위: 한도 숫자를 300,000 으로 올리는 것뿐이다. 30만원짜리 요금제를 만드는 일은 범위 밖이다(대표가 관리자 화면에서 만든다). 환불 기간·이용기간·양도 불가 등 다른 조건은 바꾸지 않는다.

## 1. 지금 한도가 걸린 곳(2026-12-01 운영 DB·코드 조회)
**DB 제약(CHECK) 6개** — 모두 상한 100000
- `payment_orders.expected_amount`(`payment_orders_expected_amount_check`)
- `payment_provider_transactions.paid_amount`·`partial_cancel_amount`(두 제약)
- `refund_requests.refund_amount`(`refund_requests_refund_amount_check`)
- `pricing_plans.price`(`pricing_plans_price_charge_limit` — 지금 NOT VALID 상태)
- `payment_history.amount`(`payment_history_amount_charge_limit`)
- 하한은 `payment_history.amount` 만 0, 나머지는 1 이다. NULL 을 받는 칸은 `payment_provider_transactions` 두 칸과 `refund_requests.refund_amount` 다. 금액 열은 모두 integer 라 300,000 에 자릿수 문제가 없다.

**DB 함수 2개** — 본문에 `NOT BETWEEN 1 AND 100000` 이 한 번씩(오버로드 없음, 둘 다 SECURITY DEFINER·소유자 postgres·실행 권한 postgres·service_role·`search_path=public, pg_temp`)
- `prepare_payment_order(...)` — 지금 md5 `93e0bd5e41969f66f296f4353f3feeb9`
- `complete_manual_point_charge_refund(...)` — 지금 md5 `97967251a6478441c18e748ba322a00c`
- 그 밖의 결제·환불 함수(`apply_payapp_feedback`·`payapp_fulfill_order_internal`·`process_payapp_cancellation` 등)에는 금액 상한이 없다. 뷰·RLS 정책·열 기본값·도메인·cron 작업에도 없다.

**DB 글 4곳**
- `site_footer_content.policyDocuments.serviceTerms` 2곳: 제6조① "1회 충전 금액은 100,000원 이하입니다.", 맨 끝 '크레딧(충전형 포인트) 이용조건'의 "1회 충전금액은 100,000원 이하이며"
- 같은 설정의 `refundPolicy` 1곳: "1회 충전금액은 100,000원 이하로 제한됩니다."
- `point_charge_policy` 의 결제 동의 항목 product 글(`checkoutItems.product`): "1회 최대 100,000원까지 충전할 수 있습니다" — 충전 동의 지문의 재료다
- 문서 전체에서 '100,000' 이 나오는 횟수: serviceTerms 2, refundPolicy 1, privacyPolicy 0, `checkoutItems.product` 1. serviceTerms 의 두 문장은 띄어쓰기가 서로 다르다('충전 금액' / '충전금액').
- 요금제 화면 글(`pricing_page_content`)은 숫자가 아니라 `{충전한도}` 자리표시 2곳이라 DB 글을 고칠 필요가 없다(코드 상수를 따라간다). 가입 동의 항목·답변 템플릿·게시판·요금제 설명 등 다른 표에는 이 금액이 없다.
- 지금 상태: `point_charge_policy` 는 version 3·consentFormat 2, 가입 동의 항목 terms 는 2판, 게시 중인 개정(`policy_upcoming_documents`)은 행이 없다. 약관 문서 2개는 28번 약관 즉시 개정(2026-12-01 적용)의 결과 값이다.

**코드**
- 상수 `src/lib/payment-constants.ts` `MAX_POINT_CHARGE_AMOUNT = 100_000`(요금제 화면·페이앱 주문 route·관리자 요금제 저장이 쓴다. 요금제 화면의 `{충전한도}` 자리표시도 이 값)
- 숫자를 직접 적은 곳: `src/lib/payapp-server.ts:226`, `src/lib/kakaopay-server.ts:246`, `src/app/api/admin/refunds/route.ts:32`(환불 금액 상한), 관리자 요금제 창과 저장의 안내 글 3곳('100,000원' — `src/app/(admin)/admin/pricing/actions.ts:67`, `components/pricing-plan-dialog.tsx` 86·148행), `src/lib/footer-content.ts` 의 기본 문서 글 2곳(116·234행)
- `src/app/(admin)/admin/footer/consent-actions.ts:81` 의 100000 은 정렬 순서 범위라 한도와 무관하다(건드리지 않는다).
- 테스트 48개 파일이 100000·100,000 을 언급한다(한도와 무관한 것도 섞여 있다. 대부분은 마이그레이션 번호 `…100000` 에 걸린 것이다)

지금 가장 큰 요금제는 49,900원, 가장 큰 주문 금액도 49,900원이다(결제사 거래 기록의 결제 금액은 최대 29,900원, 결제내역은 최대 36,900원, 환불 요청은 최대 9,900원). 100,000원을 넘는 행은 없다. 행 수는 주문 19·결제사 거래 7·환불 요청 5·요금제 4·결제내역 46 이다.

## 2. 바꾸는 방법
1. **마이그레이션 한 개**(`supabase/migrations/20261229100000_charge_limit_300000.sql`)와 되돌리기
   - 제약 6개를 상한 300000 으로 바꾼다. 하한과 NULL 허용, `pricing_plans` 제약의 NOT VALID 상태는 지금 그대로 둔다. 잠금을 짧게 쥐도록 `lock_timeout` 을 두고, 표를 다시 훑는 시간이 길지 않게 한다(행 수가 적다).
   - 잠금: 제약 교체(DROP + ADD CONSTRAINT, NOT VALID 포함)는 표마다 ACCESS EXCLUSIVE 잠금을 잡는다. 표 5개를 차례로 잠그는 사이에 결제 반영이나 환불이 반쯤 진행 중이면 교착이 날 수 있고, 교착 판정(1초)이 `lock_timeout`(3초)보다 먼저 와서 결제 쪽 거래가 취소될 수도 있다. 그래서 28번 마이그레이션처럼 **맨 앞에 `LOCK TABLE` 을 앱이 잡는 순서대로 명시**한다 — 환불 요청 → 주문 → 결제사 거래 → 결제내역(`complete_manual_point_charge_refund` 가 `refund_requests` → `payment_orders` → `payment_provider_transactions` 순으로 행을 잡고, 결제 반영은 주문 → 결제사 거래 → 결제내역 순이다). `pricing_plans` 는 이 두 함수가 잡지 않는다. 구현자는 결제 반영 함수 정의에서 순서를 한 번 더 확인하고 머리말에 적는다. 결제·환불 처리·관리자 요금제 저장이 없는 한가한 시간에 적용한다.
   - 함수 2개는 운영의 지금 정의(`pg_get_functiondef`)에서 100000 만 300000 으로 바꾼다. 서명·권한·소유자·SECURITY 설정은 그대로. 사전 검사는 지금 정의의 md5, VERIFY 는 새 md5.
     - 검증에서 로컬 Postgres 17.11(운영과 같은 판)에 운영 정의를 넣어 운영 md5 를 재현한 뒤 `BETWEEN 1 AND 100000` 한 곳만 바꿔 얻은 새 md5: `prepare_payment_order` `da88120a29d627b4777bf038beb97eb9`, `complete_manual_point_charge_refund` `cb3000ac1d369700ba46b23dd97e56a3`. 구현 뒤 VERIFY 값이 이 값과 같은지 대조한다(운영 리허설에서 한 번 더 확인).
   - 다시 적용해도 안전하게, 사전 검사는 '옛 값 또는 이 파일의 새 값'을 받는다.
   - 되돌리기는 300000 을 넘지 않더라도 100000 을 넘는 행이 하나라도 있으면 멈춘다(그때는 되돌릴 수 없다).
     - 검사 대상은 제약이 걸린 칸 6개 전부다: `payment_orders.expected_amount`, `payment_provider_transactions.paid_amount`·`partial_cancel_amount`, `refund_requests.refund_amount`, `payment_history.amount`, `pricing_plans.price`. `pricing_plans` 제약은 NOT VALID 로 다시 걸면 기존 행을 검사하지 않으므로 **`pricing_plans.price` 를 직접 조회해서** 검사한다.
     - 되돌리기 순서는 **문구 되돌리기 → 코드 되돌리기(상수 100_000 배포) → DB down** 이다. 새 코드가 배포된 채 DB 만 되돌리면 100,000원 넘는 요금제 저장이나 주문이 DB 에서 거절된다(결제 전 단계라 돈 피해는 없지만 오류가 난다). down 머리말에 이 순서를 적는다.
2. **코드**: 상수를 300_000 으로. 숫자를 직접 적은 곳은 상수를 쓰게 고친다(안내 글의 '100,000원'도 상수에서 만든다 — 다음에 숫자를 바꿀 때 한 곳만 고치면 되게). 카카오페이 쪽은 쓰지 않는 결제사지만 같은 상수를 쓰게 맞춘다.
   - 이 변경으로 깨지는 시험(느슨하게 만들지 않고 새 형태에 맞춰 고친다): `tests/point-charge-policy-contract.test.mjs:29`(`MAX_POINT_CHARGE_AMOUNT = 100_000`, 27행 시험 이름의 금액도 함께), `tests/payment-order-contract.test.mjs:66·72`(관리자 저장 안내 글의 '100,000원' — 안내 글을 상수에서 만들면 단언도 그 형태로), `tests/point-charge-compliance-ui-contract.test.mjs:73`(`footer-content.ts` 기본 글의 100,000원).
   - 그대로 두는 것: `tests/payment-order-contract.test.mjs` 33~37행처럼 옛 마이그레이션 본문을 읽는 단언(적용이 끝난 파일의 이력), 여러 시험의 load 대체값 `{ MAX_POINT_CHARGE_AMOUNT: 100000 }`(한도 검사가 아니다).
3. **문구 스크립트**(`supabase/scripts/20261229_bundle29_charge_limit_texts.sql`, 마이그레이션이 아님): DB 글 4곳의 100,000 을 300,000 으로. 각각 정확히 1번 있어야 하고 아니면 멈춘다(관리자가 고친 글을 덮지 않는다). 관리자 화면에서 저장했을 때와 같은 방식(사본·작업 기록·version)을 따른다.
   - '정확히 1번'은 숫자가 아니라 **문장 조각 단위**로 센다(1절의 네 문장 조각이 각각 1번). serviceTerms 에는 '100,000' 이 2번 있어서 숫자만 세면 스크립트가 멈춘다. 여기에 '문서 전체의 100,000 개수 = serviceTerms 2 · refundPolicy 1 · product 글 1'을 함께 검사하고, 바꾼 뒤에는 '100,000' 이 0번인지 VERIFY 한다.
   - 사전 검사에 28번 약관 스크립트처럼 '게시 중인 개정이 없음(`policy_upcoming_documents` 가 없거나 upcoming 이 아님)'을 넣는다. 고지 기간이면 잠금 트리거(`lock_policy_documents_during_notice`)가 약관 문서 저장을 거절한다. 그래서 **이 스크립트는 10번 약관 개정을 게시하기 전에 돌린다.**
   - 약관 문서(`site_footer_content`): 사본은 트리거(`record_policy_document_snapshots`)가 본문이 바뀐 문서마다 1행씩 자동으로 남긴다(serviceTerms·refundPolicy → 2행 늘어남을 VERIFY). 작업 기록은 관리자 저장과 같은 action `site_footer_save` 로 남기고, 28번처럼 되돌리기에 필요한 값(바꾸기 전 본문·전후 md5)을 싣는다.
   - 충전 정책(`point_charge_policy`): DB 저장 함수가 없으므로 관리자 저장(`src/lib/point-charge-policy-server.ts` 의 `savePointChargePolicyTexts`)이 하는 일을 그대로 따른다 — **version 을 +1(3 → 4)** 하고, 작업 기록은 action `point_charge_policy_update`, details 에 `changed_keys`·`changed_texts`·`consent_format`(2)·`version_before`/`version_after`·`refund_days`·`notice_sha256_before`/`notice_sha256_after` 를 싣는다. version 을 올려야 스크립트 전에 열어 둔 관리자 폼이 옛 글로 덮어쓰지 못한다(관리자 저장은 version 이 같을 때만 쓴다).
   - 약관 문서 저장(관리자 '사이트 기본 정보')에는 그런 보호가 없다. 판이나 고친 시각을 비교하지 않고 값을 통째로 써서, 스크립트 전에 열어 둔 창에서 저장하면 '100,000원' 글이 소리 없이 되살아난다. 28번 스크립트 머리말처럼 **'실행 전부터 확인이 끝날 때까지 관리자 화면에서 약관 문서를 저장하지 않고, 열어 둔 창은 실행 뒤 새로고침한다'** 를 스크립트 머리말에 적고 작업 책임자가 지킨다.
   - 되돌리기 블록도 28번 방식으로 스크립트에 주석으로 둔다: 작업 기록의 before 값을 쓰고, 지금 값이 이 스크립트의 결과와 같을 때만 되돌린다(다르면 멈추고 손으로 맞춘다). 충전 정책은 version 을 내리지 않고 +1 로 옛 글을 저장한다.
   - 약관·환불정책 본문이 바뀌지만 **가입 동의 항목(terms)의 판은 올리지 않는다** — 회원에게 다시 동의를 받지 않는다. 근거: 한도를 올리는 것은 회원에게 불리한 변경이 아니고, 동의 항목 글에는 이 금액이 없다. 이 판단은 작업 책임자의 것이고 법 판단이 아니다(대표에게 보고한다).
     - 구조 확인(검증): 재동의 판정(`consent_missing_required`)은 동의 항목의 version 만 본다. 문서 본문만 바꾸면 재동의가 생기지 않는다.
   - 충전 동의 글이 바뀌므로 충전 동의 지문이 바뀐다. 자료 동의 지문은 그대로여야 한다. TS 가 같은 값에서 같은 지문을 내는지 대조한다.
     - 구조 확인(검증): `build_checkout_consent_v2` 는 링크 문서(이용약관·환불정책)를 '링크:이름'으로만 지문에 넣어 본문이 바뀌어도 지문이 그대로다. 충전 지문은 product 글이 바뀌어서만 달라진다.
     - 예상 동작: 스크립트가 도는 순간 결제 화면을 열어 둔 회원은 동의 기록(`record_point_charge_checkout_ack`)에서 지문 불일치(NOTICE_CHANGED, 409)를 한 번 받고 새 글로 다시 동의한다. 결제 전 단계라 피해는 없다.

## 3. 적용 순서
**DB 먼저 → 코드 → 문구.**
1. 마이그레이션 리허설(운영, `BEGIN … ROLLBACK`) → 적용. 이 상태(새 DB + 옛 코드)는 안전하다: 옛 코드는 100,000 에서 먼저 막는다.
   - 결제 통보 경로에도 문제가 없다: 통보 처리는 금액을 주문의 예정 금액과 대조할 뿐 따로 상한이 없어서, DB 를 먼저 올려도 '돈은 나갔는데 크레딧이 안 들어오는' 길이 생기지 않는다(검증에서 확인).
   - 한가한 시간에 적용한다(2절 1의 잠금).
2. 코드 push(대표 결정) → 배포 확인. 이때부터 요금제 화면의 한도 안내가 300,000원으로 보이고 관리자가 300,000원까지 요금제를 만들 수 있다.
3. 문구 스크립트(**배포를 확인하는 즉시**). 2와 3 사이 몇 분 동안은 결제 동의 글과 약관이 100,000원으로 남는데, 그 사이에 100,000원을 넘는 요금제가 없으면 틀린 안내가 아니다 — **문구 스크립트가 끝나기 전에는 100,000원을 넘는 요금제를 만들지 않는다.**
   - 이 몇 분 동안 회원 화면끼리 글이 어긋난다: 요금제 화면(`src/app/pricing/page.tsx` 가 `{충전한도}` 를 코드 상수로 채우는 환불 안내·충전 한도 카드 2곳)은 '1회 최대 300,000원', 약관·환불정책·결제 동의 글은 '100,000원'이다. 100,000원을 넘는 요금제가 없으므로 돈 문제는 없다. 그래서 2의 배포 확인과 3의 실행 사이에 다른 일을 끼우지 않는다(실행용 사본·리허설은 2 전에 준비해 둔다).
   - 문구를 코드보다 먼저 돌리는 순서(DB → 문구 → 코드)도 검토했다. 그때는 반대로 약관이 300,000원, 요금제 화면이 100,000원으로 어긋나는 시간이 생긴다(약관 쪽은 '이하' 문장이라 틀린 말은 아니다). 어느 쪽이든 짧은 어긋남이 있어 순서는 바꾸지 않는다.
   - 3을 하기 전부터 확인이 끝날 때까지 관리자 화면에서 약관 문서를 저장하지 않고, 열어 둔 창은 실행 뒤 새로고침한다(2절 3).
- 반대 순서(코드 먼저)는 안 된다: 새 코드가 100,000원 넘는 주문을 만들려 하면 DB 제약에 걸려 결제가 오류로 끝난다.
- 되돌릴 때는 거꾸로다: 문구 되돌리기 → 코드 되돌리기 → DB down(2절 1).

## 4. 검증 기준
1. 로컬 Postgres(운영 값·정의를 SELECT 로 읽어 넣은 임시 DB)에서: 마이그레이션 적용·다시 적용·되돌리기·다시 적용이 모두 기대대로다. 제약 6개가 300000 이고 그 밖의 정의는 그대로다. 함수 2개는 숫자 한 곳만 다르다(diff). 새 md5 가 2절 1에 적은 값과 같다. 100,000 넘는 행이 6칸 가운데 어디에 있어도(특히 `pricing_plans.price`) 되돌리기가 멈추고 제약은 300000 그대로 남는다.
2. 경계: 주문·결제·환불 금액 300,000 은 통과, 300,001 은 거절. 1 미만 거절은 그대로. `prepare_payment_order` 를 300,000원 요금제로 불러 통과, 300,001원 요금제는 거절.
3. 환불: 300,000원 결제 건의 전액 환불 기록(`complete_manual_point_charge_refund`, `refund_requests`)과 페이앱 부분 취소 금액 칸이 막히지 않는다. 관리자 환불 route 의 금액 검사도 같은 상한이다.
4. 문구 스크립트: 4곳이 바뀌고 그 밖은 그대로, 사본·작업 기록·version, 충전 지문은 TS = SQL, 자료 지문은 그대로, terms 판 그대로. 두 번 돌리면 멈춘다. 문장 조각이 0번·2번이거나 게시 중인 개정이 있으면 아무것도 바꾸지 않고 멈춘다. 되돌리기 블록은 지금 값이 스크립트 결과와 같을 때만 돈다.
5. 이 함수·설정을 지문으로 묶어 둔 다른 스크립트(10번 약관 스크립트의 문서 md5, 11번·28번 스크립트의 함수 목록 등)가 있으면 찾아서 적는다 — 고칠지 뒤따르는 일로 둘지 정한다. 계획 검증에서 찾은 목록(구현자는 이 목록이 맞는지 다시 찾아 확인하고, 고치지 않는 것은 머리말·보고에 적는다):
   - ① `supabase/rollback/20261126100000_member_withdrawal_down_b.sql`(10번 down_b): `prepare_payment_order` 가 `93e0bd5e…` 일 때만 돈다. 29번 적용 뒤에는 `DOWN_B_BLOCKED` 로 멈춘다(안전한 멈춤). 10번을 되돌려야 하면 29번 down 이 먼저다. 이 파일은 고치지 않고 29번 마이그레이션·down 머리말에 이 순서를 적는다.
   - ② `supabase/rollback/20261125100000_point_charge_policy_down_a.sql`(9번 down_a): `complete_manual_point_charge_refund` 를 함수 md5 사전 검사 없이 9번 이전 정의(상한 100000)로 덮는다(전부터 있던 성질이고, 거꾸로 순서로만 쓴다). 29번 뒤에 이 파일이 돌면 계좌 환불 기록의 상한이 100,000 으로 돌아가 100,000원 넘는 건의 환불 기록이 막힌다(돈이 새지는 않는다). 고치지 않고 적어 둔다.
   - ③ `supabase/scripts/20261201_bundle28_terms_immediate.sql` 의 주석 되돌리기 블록: 문서 md5 가 28번 결과(after_md5)일 때만 돈다. 29번 문구 뒤에는 'merge by hand' 로 멈춘다(안전한 멈춤). 고치지 않는다.
   - ④ `supabase/scripts/20261126_bundle10_policy_text.sql`(10번 약관 스크립트, 아직 게시 전): `c_terms_md5`·`c_refund_md5` 는 28번 적용으로 이미 맞지 않고, 29번 문구 뒤의 본문으로 다시 맞춰야 한다. 10번의 [옛, 새] 문장 쌍에는 100,000 문장이 없다. 이 맞추기는 10번을 게시할 때의 뒤따르는 일로 두고 29번에서는 고치지 않는다. 29번 문구 스크립트는 10번 게시 전에 돌린다(2절 3).
   - ⑤ 고정 이력이라 깨지지 않는 것: 9·10·11번 마이그레이션과 10·11번 리허설(`supabase/scripts/20261126_bundle10_rehearsal.sql`, `supabase/scripts/bundle11_rehearsal/`)의 사전·VERIFY 목록, `tests/bundle11-consent-db-contract.test.mjs` 의 md5 목록(적용이 끝난 파일을 읽는다). 28번 스크립트(prepare·periods_on·periods_off·bulk_extend·push_gate)의 함수 목록에는 이 두 함수가 없다. 11번 down(`20261216100000_checkout_consent_v2_down.sql`)도 이 두 함수를 다루지 않는다.
6. 타입 검사·린트·전체 테스트(수정 전부터 실패하던 것만 남는다 — 기준선 2603건 중 실패 43건, 고치기 전의 실패 이름 목록과 대조한다). 테스트의 숫자는 한도를 뜻하는 곳만 고친다(2절 2의 목록).
7. 운영 DB 에는 SELECT 만 한다(리허설·적용은 작업 책임자가 한다).

## 5. 확인하지 못하는 것
- 페이앱이 실제로 100,000원 넘는 결제를 받아 주는지, 결제수단별 한도(휴대폰 결제 등). 실제 결제를 해 봐야 안다. 사이트 쪽에는 결제수단별 금액 상한이 없다(`payment_methods` 에 그런 열이 없음).
- 페이앱 가맹점 계약의 충전형 상품 조건.

## 6. 계획 검증 기록
### 1회차(2026-12-01)
| 역할 | 결과 | 막는 지적 |
| --- | --- | --- |
| 결제·환불 정합성 | PASS | 없음 |
| 마이그레이션·DB | PASS | 없음 |

두 역할이 확인한 것(요약)
- 운영 DB(SELECT 만): 100000 을 담은 CHECK 제약은 계획의 6개뿐이고, 함수는 2개뿐이며 본문에 한 번씩이다. 뷰·정책·기본값·도메인·cron 에는 없다. 금액 열은 모두 integer 다. DB 글은 계획의 4곳과 같다. 100,000 넘는 행은 없다.
- 결제 통보·환불 경로: DB 를 먼저 올려도 돈이 나갔는데 크레딧이 안 들어오는 길이 없다. 코드에서 한도를 전제한 곳은 계획 목록과 같다.
- 약관 판을 올리지 않아도 구조상 재동의가 생기지 않고, 자료 지문은 그대로이며 충전 지문만 바뀐다.
- 로컬 Postgres 17.11 임시 클러스터(운영과 같은 판): 운영 md5 재현 → 적용 → 다시 적용 → down(옛 md5 정확히 복원) → 다시 적용 통과, 경계값(300,000 통과·300,001 거절·하한 유지), 100,000 넘는 행이 있을 때 down 이 멈춤, 제약 교체가 ACCESS EXCLUSIVE 잠금임을 확인. 끝난 뒤 서버를 내리고 폴더를 지웠다.

막지 않는 지적을 반영해 고친 내용(설계는 그대로)
- 1절: 제약의 하한·NULL 허용, 함수의 지금 md5·권한, 문서별 '100,000' 횟수와 두 문장의 띄어쓰기 차이, `{충전한도}` 자리표시, 지금 상태(version 3·consentFormat 2·terms 2판·게시 행 없음), 안내 글의 파일·줄, 한도와 무관한 100000(정렬 순서), 금액 최댓값(가장 큰 주문 49,900원 — 앞 판의 '가장 큰 결제 36,900원'은 결제내역 값이라 바로잡음)과 행 수를 보탰다.
- 2절 1: 맨 앞 `LOCK TABLE` 순서와 한가한 시간 적용, 새 함수 md5(VERIFY 대조용), 되돌리기 검사 대상 6칸(`pricing_plans.price` 는 직접 조회), 되돌리기 순서(문구 → 코드 → DB)를 보탰다.
- 2절 2: 깨지는 시험과 그대로 두는 시험 목록을 보탰다.
- 2절 3: '정확히 1번'을 문장 조각 단위 + 문서 전체 개수로, 게시 중인 개정 없음 사전 검사와 '10번 게시 전에 실행', 사본(트리거)·작업 기록 형식·version +1(3 → 4), 열어 둔 관리자 창 저장 금지 안내, 되돌리기 블록, 결제 화면을 열어 둔 회원의 예상 동작(NOTICE_CHANGED)을 보탰다.
- 3절: 2와 3 사이 화면끼리 글이 어긋나는 것을 적고 '배포를 확인하는 즉시'로 못박았다. 결제 통보 경로 확인, 관리자 창 안내, 되돌리기 순서를 보탰다.
- 4절: 1번에 새 md5·되돌리기 멈춤 확인, 4번에 멈춤 조건, 5번에 md5 로 묶인 파일 목록과 각각의 처리(고치지 않고 적어 둠 / 10번 게시 때의 뒤따르는 일), 6번에 기준선을 보탰다.
- 5절: 사이트 쪽에 결제수단별 상한이 없다는 확인을 보탰다.

반영하지 않은 것
- 적용 순서를 DB → 문구 → 코드로 바꾸자는 제안(결제·환불 정합성 역할): 바꾸지 않았다. 마이그레이션·DB 역할이 확인했듯 그 순서에도 반대쪽 어긋남(약관 300,000원·요금제 화면 100,000원)이 생기고, 두 역할 모두 지금 순서를 PASS 로 봤다. 대신 3절에 어긋남과 '배포를 확인하는 즉시'를 적었다.
- 옛 되돌리기 파일의 md5 고정에 대한 두 역할의 설명이 조금 달랐다(결제·환불 정합성 역할은 9번·11번 계열 down 도 두 함수의 지금 md5 를 사전 검사한다고 적음). 저장소 파일을 읽어 확인한 대로 적었다: 지금 md5 를 사전 검사하는 것은 10번 down_b(`prepare_payment_order`)뿐이고, 9번 down_a 는 함수 md5 사전 검사 없이 `complete_manual_point_charge_refund` 를 덮으며, 11번 down 은 두 함수를 다루지 않는다.
- 검증 중 임시 폴더(`/tmp/b29v`)를 두 검증자가 겹쳐 쓴 일: 계획과 무관해 계획서 본문에는 넣지 않았다.

## 7. 구현 기록(2026-12-01)
### 만든 것·고친 것
- 마이그레이션 `supabase/migrations/20261229100000_charge_limit_300000.sql`, 되돌리기 `supabase/rollback/20261229100000_charge_limit_300000_down.sql`
  - 맨 앞 `LOCK TABLE`(ACCESS EXCLUSIVE): 환불 요청 → 주문 → 결제사 거래 → 결제내역 → 요금제. 결제 반영 함수 정의에서 다시 확인했다 — `apply_payapp_feedback` 본 경로는 `payment_orders` → `payment_provider_transactions` 를 잠그고 `payapp_fulfill_order_internal` 이 결제내역에 쓴다(취소 표식 경로는 결제사 거래 한 행만), `process_payapp_cancellation`·`complete_manual_point_charge_refund` 는 환불 요청 → (원천) → 주문 → 결제사 거래 순이다. 머리말에 적었다.
  - 함수 2개는 운영 정의(SELECT 로 읽은 `pg_get_functiondef`)를 파일에 그대로 싣고 `NOT BETWEEN 1 AND 100000` 한 곳만 300000 으로 바꿨다(28번처럼 정의 전문을 싣는 방식. 본문에 표시 주석을 넣으면 지문이 달라져 넣지 않았다). 새 지문은 계획의 값과 같다: `da88120a…`·`cb3000ac…`. down 은 운영 정의 그대로(`93e0bd5e…`·`97967251…`).
  - 사전 검사: 함수 지문·제약 정의가 '옛 값 또는 새 값', 오버로드 없음, 금액 열 6칸이 integer. VERIFY: 새 지문, 소유자·SECURITY DEFINER·search_path·실행 권한이 적용 전과 같음, 제약 6개 정의와 검증 상태(요금제만 NOT VALID), 다섯 표의 다른 제약 묶음 지문 그대로, 상한 100000 인 CHECK 가 남지 않음.
  - down: 6칸 가운데 하나라도 100,000 을 넘으면 칸 이름과 행 수를 적고 멈춘다(`pricing_plans.price` 는 직접 조회). 이미 되돌린 값도 받아 다시 돌려도 멈추지 않는다. 머리말에 순서(문구 → 코드 → down)와 10번 down_b·9번 down_a 의 관계를 적었다.
- 코드: `MAX_POINT_CHARGE_AMOUNT = 300_000`. 숫자를 직접 적던 곳은 상수를 쓴다 — `payapp-server.ts`·`kakaopay-server.ts`(금액 검사), 관리자 환불 route(`refundAmount` 상한), 관리자 요금제 저장·창의 안내 글 3곳(`POINT_CHARGE_MAX_AMOUNT_TEXT`), `footer-content.ts` 기본 문서 글 2곳(`${POINT_CHARGE_MAX_AMOUNT_TEXT}`). `consent-actions.ts:81`(정렬 순서)은 그대로.
- 문구 스크립트 `supabase/scripts/20261229_bundle29_charge_limit_texts.sql`: 28번 스크립트 A 와 같은 꼴(한 거래, 이름표 DO 블록 하나, COMMIT 은 밖, `lock_timeout 3s`·`statement_timeout 30s`, 머리말 주석의 되돌리기 블록, 맨 끝 확인 조회). 실행 직전 채움 상수 셋: `c_mode`('apply'), `c_deployed_commit`(운영에 나간 코드 커밋, 7~40자리 16진수 — 기록용), `c_owner_instruction`(대표 지시 원문). 사전 검사에 '29번 마이그레이션 적용됨'(두 함수 새 지문 + 제약 6개 300000)을 넣었다 — DB 가 먼저라는 순서를 스크립트가 지킨다.
- 리허설 생성기 `supabase/scripts/bundle29_rehearsal/generate.mjs`(28번 생성기는 고치지 않고 도우미를 새로 둠)와 생성 파일 `a_limit.sql`(A0 적용 직후 상태·A1 경계·AD down 멈춤과 되돌리기 → 다시 적용, 47줄)·`b_texts.sql`(B0 시작 상태·B1 멈춤 조건·B2 실행과 판정·되돌리기 블록, 30줄). 둘 다 BEGIN … ROLLBACK, 한 호출 10초, `@test.com` 계정과 거래 안의 가짜 행(표지 'rh29')만 쓴다. 서비스 키가 부르는 함수는 `SET LOCAL ROLE service_role` 로 부른다.
- 계약 시험 `tests/bundle29-charge-limit.test.mjs`(코드 4건)·`tests/bundle29-charge-limit-db-contract.test.mjs`(SQL·생성기·고정 벡터 11건), 고정 벡터 `tests/fixtures/bundle29-point-charge-policy-before.json`(운영 `point_charge_policy` 의 value::text 그대로, md5 `0ae600a2…`).

### 정한 것
- 문구 스크립트는 문서 전체 md5 를 고정하지 않았다. 계획대로 문장 조각 네 개가 각각 정확히 1번 + 문서 전체의 '100,000' 개수(이용약관 2·환불정책 1·충전 정책 값 전체 1)로 본다. 충전 정책은 계획의 'product 글 1'보다 넓게 값 전체에서 센다(다른 칸에 100,000 이 생기면 멈추도록).
- 충전 정책 작업 기록의 `changed_texts` 는 관리자 저장과 같은 규칙으로 계산한다: 2판 동의 항목의 `textKeys` 에 `checkoutItems.*` 가 있으면(지금 그렇다) 지문 칸이라 `{}` 이고, 전후 지문이 기록된다. 되돌리기에 쓸 product 전후 글·배포 커밋은 `bundle` 키와 함께 따로 싣는다.
- 되돌리기 블록에 '100,000원을 넘는 요금제가 있으면 멈춤'을 더했다(약관만 100,000원으로 돌아가고 그보다 비싼 요금제가 팔리는 상태를 막는다).
- 고정 벡터 방식(28번과 같음): 리허설 B 가 시작할 때 운영 충전 지문이 고정 값(`86cfa144…`)과 다르면 멈춘다(운영 글이 바뀐 것 — 고정 벡터를 다시 만든 뒤 돌린다). 실행 뒤 지문은 `48b6ea75…` 여야 한다.

### 계획과 다르게 한 것
- 깨지는 시험이 계획 2절 2의 목록보다 많았다. 한도를 뜻하는 단언: `tests/point-charge-operations-contract.test.mjs:36`(기본 문서 글), `tests/payapp-admin-contract.test.mjs:17`(환불 route 상한), `tests/payapp-server.test.mjs` 의 거절 경우 `{ price: 100_001 }` → `{ price: 300_001, vatAmount: 27273 }`. 상수를 불러오게 된 파일 때문에 시험 로더가 모듈을 못 찾은 것: `tests/footer-content.test.mjs`(정적 import 를 경로 별칭 훅 등록 뒤의 동적 import 로), `tests/helpers/market-images-harness.mjs`(순수 모듈 목록에 `payment-constants`·`point-charge-policy` 두 줄 — 실제 파일을 쓴다), `tests/payapp-server.test.mjs`·`tests/payapp-webhook.test.mjs`(실제 상수 파일을 넘김). 느슨하게 만든 단언은 없다.
- 계획 2절 2의 '그대로 두는 것'(옛 마이그레이션 본문 단언, load 대체값 `{ MAX_POINT_CHARGE_AMOUNT: 100000 }`)은 그대로 뒀다.

### 확인한 것
- 운영 DB(SELECT 만, 2026-12-01): 두 함수 지문·권한(`postgres`·`service_role`)·`search_path`, 제약 6개 정의와 검증 상태, 문서별 '100,000' 횟수 2/1/0/1, `point_charge_policy` version 3·consentFormat 2, 게시 행 없음, 가입 동의 항목 terms 2판, 금액 최댓값(주문 49,900·결제사 거래 29,900·환불 요청 9,900·요금제 49,900·결제내역 36,900, 부분 취소 금액은 모두 NULL), `@test.com` 계정 5개, 같은 날 마지막 충전 동의 기록의 지문 `86cfa144…`. 회원 개인정보는 읽지 않았다(약관 묶음은 `policyDocuments`·`extraNotices` 만 읽었다).
- 로컬 Postgres 17.11 임시 클러스터(운영 카탈로그를 SELECT 로 읽어 만든 표 22개·함수 39개, 운영 함수 지문 재현): 계획 4절 1~4.
  - 적용 → 다시 적용 → down(옛 지문 정확히 복원) → 다시 down → 다시 적용 모두 통과. DB 에서 꺼낸 함수 정의의 차이는 숫자 한 줄뿐.
  - 리허설 A(29번 적용 전 DB·적용 뒤 DB 두 번): 47줄 통과 — 300,000 통과·300,001 거절·1 미만 거절(주문·결제사 거래 결제/부분 취소·환불 요청·결제내역·요금제), `prepare_payment_order` 300,000 통과·300,001/0 거절, `complete_manual_point_charge_refund` 300,000원 결제 전액 환불 기록(서비스 키 역할), 6칸 각각 100,001 이 있을 때 down 이 그 칸 이름으로 멈추고 제약은 300000 그대로.
  - 리허설 B(같은 두 DB): 30줄 통과 — 상수 비어 있음·조각 2번·다른 100,000·조각 0번·29번 없음·게시 중 개정에서 멈춤, 실행 뒤 문서 md5 `f411ba9f…`/`cedfbe69…`, 충전 지문 TS = SQL(`48b6ea75…`), 자료 지문 그대로, 동의 항목 판 그대로, 사본 +2, 작업 기록 2건, 옛 지문 NOTICE_CHANGED·새 지문으로 300,000원 요금제 동의 기록, 두 번째 실행 멈춤, 되돌리기 블록(요금제 > 100,000 이면 멈춤 → 되돌린 문서 md5 = 실행 전 `620692fc…`/`0c624684…`, 충전 지문 원래대로·version +1 → 다시 돌리면 멈춤).
  - 확인 뒤 임시 서버를 내리고 폴더를 지웠다.
- 계획 4절 5 목록을 저장소에서 다시 찾았다: 두 함수의 지금 지문을 담은 파일은 9·10·11번 마이그레이션, 10번 down_b, 10·11번 리허설, `tests/bundle11-consent-db-contract.test.mjs`, 11번 계획서뿐이다(목록과 같음). 그 밖에 아주 옛 되돌리기 셋도 지금 지문 사전 검사 없이 두 함수를 상한 100000 정의로 덮는다(쓰지 않는 파일 — 거꾸로 순서로만 쓴다, 마이그레이션 머리말에 적음): `supabase/rollback/20261019090000_payapp_migration_a_down.sql`·`supabase/rollback/20261021090000_payapp_migration_b2_down.sql`(690·723행, `prepare_payment_order`), `supabase/rollback/20261110100000_payment_integrity_fixes_down.sql`(693·717행, `complete_manual_point_charge_refund`). 뒤의 두 파일은 구현 검증 1회차에서 찾아 더했다. 고친 파일은 없다.
- 타입 검사 출력 없음, 고친 파일 린트 통과, 전체 테스트 2618건 중 실패 43건 — 고치기 전 실패 이름 목록과 같다(새 시험 15건 통과).

### 확인하지 못한 것
- 운영에서의 리허설·적용(작업 책임자가 한다). 로컬 DB 는 운영 카탈로그에서 결제·약관 관련 표와 함수만 옮긴 것이라, 운영에만 있는 다른 트리거·정책과의 상호작용은 운영 리허설이 본다.
- 운영 잠금 시간(행 수가 적어 짧을 것으로 보지만 재지 않았다)과 리허설 한 호출이 10초 안에 끝나는지(로컬은 0.1초 안).
- 페이앱이 실제로 100,000원 넘는 결제를 받는지·결제수단별 한도(5절), 화면 확인(관리자 요금제 창 안내 글·요금제 화면 '1회 최대 300,000원') — 브라우저를 쓰지 않았다.
- localhost:4000 은 이 코드로 바로 바뀌지만 운영 DB 는 아직 100000 이다. DB 를 적용하기 전에 로컬 관리자 화면에서 100,000원 넘는 요금제를 저장하면 DB 가 거절한다(돈 피해 없음).

### 구현 검증 1회차(2026-12-01)
| 역할 | 결과 | 막는 지적 |
| --- | --- | --- |
| 지급(결제·크레딧) | PASS | 없음 |
| 환불 | PASS | 없음 |
| 마이그레이션·DB | PASS | 없음 |

세 역할이 확인한 것(요약)
- 운영 DB(SELECT 만): 100000 을 담은 CHECK 는 계획의 6개뿐, 함수는 2개뿐. 운영 정의와 파일을 diff 하니 마이그레이션은 숫자 한 줄만 다르고 down 은 운영 정의와 같다. 운영 문서 md5·조각 개수·충전 정책 값·고정 벡터가 구현 기록과 같다.
- 결제 흐름(300,000 통과·300,001 거절)과 환불 경로(수동 환불·회원 신청·결제사 취소 통보·부분 취소)를 운영 정의로 따라갔다. 금액 상한은 바꾼 제약·함수·코드 상수에만 있고 서로 같다.
- 로컬 Postgres 17.11 임시 클러스터 셋(각자): 운영 지문 재현, 적용 → 다시 적용 → down → 다시 down → 다시 적용, 경계, 6칸 down 멈춤, 리허설 A(47줄)·B(30줄)를 29번 적용 전·뒤 DB 에서, 문구 스크립트 실제 COMMIT 과 되돌리기 블록.
- 타입 검사·린트·29번 시험 15건·전체 시험(2618건 중 실패 43 — 기준선과 이름까지 같음).

막지 않는 지적을 반영해 고친 내용(설계는 그대로)
- 마이그레이션 머리말의 잠금 설명을 바로잡았다. 앞 판의 'pricing_plans 는 이 함수들이 잠그지 않는다'는 틀렸다. 운영 외래 키 넷(`checkout_attempts`·`payment_orders`·`credit_sources`·`payment_history` 의 `plan_id` → `pricing_plans`)이 KEY SHARE 행 잠금을 건다. 운영 정의에서 확인한 잡는 때: 주문 만들기(`prepare_payment_order`)는 `checkout_attempts` 에 먼저 쓰며 요금제를 잡고 그 뒤 `payment_orders` 에 쓴다(주문 앞). 결제 반영(`payapp_fulfill_order_internal`)은 주문을 잠근 뒤 `credit_sources`·`payment_history` 에 쓰며 잡는다(주문 뒤). 한 줄로 세울 순서가 없다. 그래서 돈이 이미 들어온 결제 반영 쪽과 엇갈리지 않게 요금제를 맨 뒤에 그대로 둔다(잠금 순서는 바꾸지 않음). 주문 만들기와는 아주 짧은 교착이 날 수 있고, 둘 중 하나가 취소될 뿐이라는 것을 적었다. 이 거래가 취소되면 다시 돌리고, 주문 만들기가 취소되면 페이앱 요청 전이라 돈 피해가 없다. down 의 잠금 주석은 이 설명을 가리킨다.
- 마이그레이션 머리말과 이 절의 '확인한 것'에 옛 되돌리기 두 파일을 더했다: `20261021090000_payapp_migration_b2_down.sql`(`prepare_payment_order`), `20261110100000_payment_integrity_fixes_down.sql`(`complete_manual_point_charge_refund`).
- down 머리말에 두 가지를 적었다. 첫째, 코드를 되돌리기(②) 전에 사전 검사 ①을 SELECT 로 먼저 본다. 결제·환불 다섯 칸에 100,000 을 넘는 값이 있으면 down 이 멈추므로 코드도 되돌리지 않는다. 옛 코드는 관리자 계좌 환불 route 의 `refundAmount` 상한이 100,000 이라, 그 결제 건의 수동 환불 완료를 화면에서 넣을 수 없다. 둘째, 요금제 검사는 `is_active` 와 상관없다. 비활성화로는 통과하지 않으니 가격을 100,000원 이하로 고친다. 결제 시도가 걸린 요금제는 외래 키(ON DELETE RESTRICT)로 지울 수 없다.
- 문구 스크립트의 되돌리기 블록도 같은 뜻으로 고쳤다. 멈춤 메시지는 'take them down or reprice first' → 'reprice them to 100000 or less first (deactivating is not enough)'이고 머리말도 같다. 리허설 B2 의 판정은 앞부분('ERR REVERT: plans over 100000 exist')만 비교하므로 그대로다. 생성기 주석 한 곳('내린 뒤' → '가격을 고친 뒤')도 고쳤다. 리허설 파일 두 개는 다시 만들었다(`--check` 종료 0, BEGIN … ROLLBACK 그대로).
- 아래 runbook 에 세 가지를 더했다. 적용 바로 앞의 '한가한지' 조회, 3~7 사이 100,000원 넘는 요금제 금지에 localhost:4000 관리자 화면도 들어간다는 것, 커밋에서 뺄 파일.

반영하지 않은 것
- 리허설 A 에 300,000원 회원 환불 신청(`request_point_charge_refund`)·부분 회수(회수 크레딧 지정) 경우 더하기(환불 역할): 하지 않았다. 운영 정의에서 이 함수들에는 금액 상한이 없다. 걸리는 것은 바꾼 `refund_requests` 제약뿐이고, 그 경계(300,000 통과·300,001 거절)는 A1 이 이미 본다. 이 경우를 실제로 돌리려면 그 함수들이 쓰는 표·함수를 로컬에 더 옮겨야 해서 값이 크다.
- 관리자 환불 화면의 상한을 시험으로 고정하기(환불 역할): 하지 않았다. 화면은 상수가 아니라 남은 환불 가능 금액을 쓰므로 고정할 숫자가 없다. route·함수·제약의 300000 은 29번 시험이 이미 본다.
- 시험 6개 파일의 load 대체값 `{ MAX_POINT_CHARGE_AMOUNT: 100000 }`: 계획 2절 2대로 그대로 둔다. 동의 지문에 상수가 들지 않아 결과가 같다. 실제 상수 파일을 넘기는 쪽으로 맞출지는 나중에 정한다.
- 로컬로 옮긴 DB 에서 요금제 CHECK 두 개의 지문이 운영과 달랐던 것: 고칠 것이 없다. VERIFY 는 같은 DB 안의 전후를 비교한다.
- 6과 7 사이 화면끼리 글이 어긋나는 몇 분: 계획 3절과 runbook 에 이미 적혀 있어 더 고치지 않았다.
- 계획 검증 단계가 남긴 임시 Postgres 두 개(`/tmp/b29mig_verifier_x7`·`/tmp/b29pay.BzmySq`, 둘 다 포트 55471로 떠 있음): 보완 담당의 것이 아니라 건드리지 않았다. 작업 책임자가 내리고 지운다. 운영 카탈로그 사본이 들어 있다. `/tmp/b29v_pg`·`/tmp/b29payv` 는 이미 없다.

보완 뒤 확인한 것
- 운영 DB(SELECT 만): `pricing_plans` 를 가리키는 외래 키 넷, `payapp_fulfill_order_internal` 이 주문 다음에 `credit_sources`·`payment_history` 에 `plan_id` 를 쓰는 것, 아래 '한가한지' 조회가 운영에서 도는 것(2026-12-01 지금 모두 0).
- 로컬 Postgres 17.11 임시 클러스터(운영 다섯 표의 열·CHECK 제약 전부를 SELECT 로 옮기고, 두 함수는 down 본문 = 운영 정의로 넣음, 권한 postgres·service_role): 운영 지문 `93e0bd5e…`/`97967251…` 재현 → 적용 → 다시 적용 → down → 다시 down → 다시 적용이 모두 기대대로였다(지문 `da88120a…`/`cb3000ac…` ↔ 원래 값, 300000 제약 6 ↔ 100000 제약 6). 비활성 150,000원 요금제가 있으면 down 이 'pricing_plans.price 1' 로 멈추고, 가격을 90,000원으로 고치면 통과했다. 되돌리기 블록은 비활성 150,000원 요금제가 있을 때 새 메시지로 멈췄다(거래 안, ROLLBACK). 끝난 뒤 서버를 내리고 폴더를 지웠다. 리허설 A·B 전체는 다시 돌리지 않았다. 바뀐 SQL 이 주석과 메시지 글뿐이라, 멈춤 메시지는 위에서 직접 확인했다.
- 타입 검사 출력 없음, 생성기 eslint 종료 0, 29번 시험 15건 통과, `generate.mjs --check` 종료 0. 전체 시험은 2618건 중 실패 43건이고, 보완 전에 뜬 실패 이름 목록과 diff 하니 같다.

### 운영 실행 순서(runbook, 2026-12-01 최신)
작업 책임자가 한다. 운영 DB 를 쓰는 단계는 3·7(되돌릴 때 9)뿐이고, 2·5 는 BEGIN … ROLLBACK 이다.
1. 준비
   - 커밋에는 29번 파일만 넣는다. `.claude/settings.local.json`·`supabase/.temp/*` 의 변경은 29번과 관계가 없으니 뺀다.
   - `node supabase/scripts/bundle29_rehearsal/generate.mjs --check` 가 종료 0 인지 본다(리허설 파일이 원본과 같은지).
   - 문구 스크립트의 실행용 사본을 만든다(상수 셋: `c_mode`='apply', `c_deployed_commit`=push 할 커밋, `c_owner_instruction`=대표 지시 원문).
2. 리허설 A(`supabase/scripts/bundle29_rehearsal/a_limit.sql`, 운영에서 BEGIN … ROLLBACK, 결제가 한가한 시간): 47줄 모두 통과, RH FAIL 0.
3. 마이그레이션 적용(`supabase/migrations/20261229100000_charge_limit_300000.sql`, 28번과 같은 적용 절차 — 이력 행 포함)
   - 바로 앞에 한가한지 본다. 아래 조회가 모두 0 이어야 적용한다(0 이 아니면 기다렸다가 다시 본다).
     ```sql
     SELECT (SELECT count(*) FROM public.payment_orders
              WHERE status IN ('preparing', 'ready_unknown', 'ready', 'confirming', 'fulfillment_pending', 'cancel_pending')
                AND (expires_at IS NULL OR expires_at > now())) AS orders_open,
            (SELECT count(*) FROM public.payment_orders WHERE updated_at > now() - interval '10 minutes') AS orders_touched_10m,
            (SELECT count(*) FROM public.payment_provider_transactions WHERE updated_at > now() - interval '10 minutes') AS provider_tx_touched_10m,
            (SELECT count(*) FROM public.refund_requests WHERE status = 'processing' OR updated_at > now() - interval '10 minutes') AS refunds_busy,
            (SELECT count(*) FROM public.pricing_plans WHERE price > 100000) AS plans_over_100000;
     ```
   - lock_timeout 이나 교착(주문 만들기와의 짧은 교착 — 마이그레이션 머리말)으로 취소되면 거래 전체가 취소된 것이다. 위 조회를 다시 보고 다시 돌린다.
   - 이때부터 7이 끝날 때까지 100,000원을 넘는 요금제를 만들지 않는다. 운영 관리자 화면만이 아니라 **localhost:4000 관리자 화면도 운영 DB 를 쓰므로 똑같이 금지**다. 옛 코드인 운영 사이트는 결제 단계에서 거절하니 돈 피해는 없다. 다만 리허설 B0·되돌리기가 멈추고 회원 화면 글이 어긋난다.
4. 적용 확인(SELECT): 두 함수 지문 `da88120a…`/`cb3000ac…`, 제약 6개 상한 300000(요금제만 NOT VALID).
5. 리허설 B(`supabase/scripts/bundle29_rehearsal/b_texts.sql`, BEGIN … ROLLBACK, 결제가 한가한 시간 — B1 이 거래 안에서 down 을 돌려 결제 표 다섯 개를 잠근다): 30줄 모두 통과, RH FAIL 0. 시작 때 충전 지문이 고정 벡터 `86cfa144…` 와 다르면 멈춘다. 그때는 고정 벡터를 다시 만든 뒤 돌린다.
6. 코드 push(대표 결정) → 배포 확인(`MAX_POINT_CHARGE_AMOUNT = 300_000` 이 든 커밋).
7. **배포를 확인하는 즉시** 문구 스크립트 실행용 사본을 실행한다. 6과 7 사이에 다른 일을 끼우지 않는다.
   - 실행 전부터 확인이 끝날 때까지 관리자 '사이트 기본 정보'(약관 문서)를 저장하지 않고, 열어 둔 창은 실행 뒤 새로고침한다. 10번 약관 개정 게시 전에 돌린다.
   - 맨 끝 확인 표의 기대값: 문서 md5 `f411ba9f…`/`cedfbe69…`, old_amount_left 0, point_version 4, product '1회 최대 300,000원', 충전 지문 `48b6ea75…`, terms_version 2, audit_rows 2.
8. 7이 끝나면 100,000원을 넘는 요금제를 만들 수 있다(대표가 관리자 화면에서). 페이앱이 실제로 받는지는 첫 결제에서 확인한다(5절).
9. 되돌릴 때(거꾸로 순서)
   - ⓪ 먼저 down 사전 검사 ①을 SELECT 로 본다.
     ```sql
     SELECT (SELECT count(*) FROM public.payment_orders WHERE expected_amount > 100000) AS orders,
            (SELECT count(*) FROM public.payment_provider_transactions WHERE paid_amount > 100000) AS paid,
            (SELECT count(*) FROM public.payment_provider_transactions WHERE partial_cancel_amount > 100000) AS partial_cancel,
            (SELECT count(*) FROM public.refund_requests WHERE refund_amount > 100000) AS refunds,
            (SELECT count(*) FROM public.payment_history WHERE amount > 100000) AS history,
            (SELECT count(*) FROM public.pricing_plans WHERE price > 100000) AS plans;
     ```
     요금제가 아닌 다섯 칸 가운데 하나라도 0 이 아니면 **되돌리지 않는다**(문구·코드도 그대로). down 이 멈추고, 옛 코드는 그 결제 건의 수동 환불 완료를 받지 못한다. `plans` 만 0 이 아니면 그 요금제의 가격을 100,000원 이하로 먼저 고친다. 비활성화로는 통과하지 않고, 결제 시도가 걸린 요금제는 지울 수 없다.
   - ① 문구 되돌리기(문구 스크립트 머리말의 되돌리기 블록) → ② 코드 되돌리기(상수 100_000 배포 확인) → ③ down(`supabase/rollback/20261229100000_charge_limit_300000_down.sql`, 3의 '한가한지' 조회를 먼저 본다).
   - 10번 down_b·9번 down_a 나 더 옛 되돌리기 파일을 돌려야 하면 29번 down 이 먼저다(마이그레이션 머리말).

### 운영 실행 기록(2026-12-01 저녁, 작업 책임자)
- 18:47 사전 조회: 함수 지문 `93e0bd5e…`/`97967251…`, 제약 6개 상한 100000, 2시간 안 결제 주문 0건·환불 대기 0건·진행 중 세션 0.
- 리허설 A(운영, ROLLBACK): 47줄, `RH FAIL` 0건, 4초. 실행 뒤 운영 그대로.
- **마이그레이션 `20261229100000` 적용**(3초, 이력 표에 버전·이름·본문 기록): 제약 6개 상한 300000(요금제만 NOT VALID 그대로), 함수 지문 `da88120a29d627b4777bf038beb97eb9`/`cb3000ac1d369700ba46b23dd97e56a3`.
- 리허설 B(운영, ROLLBACK): 30줄, `RH FAIL` 0건. 새 문서 md5 `f411ba9fe7c87768cdb71ae4a974bc7f`/`cedfbe691c0a05f2ddb08ea6e9d58389`, 새 충전 동의 지문 `48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce`(TS 고정 벡터와 같음). 실행 뒤 운영 그대로(문서·충전 정책 version 3·제약 300000).
- 남은 것: 코드 push(대표 결정) → 배포 확인 → 문구 스크립트. 그때까지 100,000원 넘는 요금제를 만들지 않는다(localhost:4000 관리자 화면 포함 — 로컬은 이미 새 코드다).
- **코드 push**(대표 "push해줘"): `7ec9ed7`. 배포 성공, 운영 요금제 화면에 '1회 최대 300,000원'.
- **문구 스크립트 실행**(배포 확인 직후, 100,000원 넘는 요금제 0건·게시 중 개정 없음 확인 뒤): 이용약관 md5 `f411ba9fe7c87768cdb71ae4a974bc7f`, 환불정책 `cedfbe691c0a05f2ddb08ea6e9d58389`(리허설 B2 값과 같음), 남은 '100,000' 0곳, 충전 정책 version 4, 충전 동의 지문 `48b6ea7534e9ed4452f249adbf75246b8f14e919a6bbeecbd6ea6cca46ca14ce`, 가입 동의 항목 terms 2판 그대로(재동의 없음), 작업 기록 2건, 사본 11 → 13. 채운 값: `c_deployed_commit` = `7ec9ed77297f7b719893dfaca97333afb5810ad5`, `c_owner_instruction` = '일단 30만원까지 결제 가능하게 변경해줘.'
- 운영 화면: 이용약관·환불정책·요금제 화면에 300,000원이 보이고 100,000원은 남지 않음.
- 확인하지 못한 것: 페이앱이 실제로 100,000원 넘는 결제를 받는지(실제 결제 필요), 관리자 요금제 화면(로그인 필요).
- 뒤따르는 일: 10번 약관 스크립트의 문서 md5 사전 점검 값을 이번 값으로 다시 맞춘다(12-09 게시 전).
