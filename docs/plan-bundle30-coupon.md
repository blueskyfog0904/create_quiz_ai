# 30번 묶음 계획: 쿠폰(번호를 넣으면 크레딧 지급) — 공용 번호·1회용 번호 묶음·가져감(배포) 기록 (6판 — 대표 답 반영: Q1~Q19 확정, Q5 담당 배정·Q7 상한 설정 권한)

작성일: 2026-12-02 · 6판: 2026-12-03(대표 답 반영 — 바뀐 곳은 '검증 기록 — 6판 변경' 절) · 앞 묶음: 8번(자료 환불)·9번(충전 환불 정책)·13번(작업 기록·관리자 도구)·16번(회원 알림)·23번(판매 보고서)·21번(대시보드)·29번(충전 한도)
한 줄 요약: 관리자가 **쿠폰**을 만들면 회원이 **크레딧 화면에서 번호를 넣어 크레딧을 받는다.** 쿠폰은 두 종류다 — (A) **공용 번호**(한 번호, 총 N명, 회원 1명당 1번) (B) **1회용 번호 묶음**(번호 여러 개, 번호마다 1번). 1회용 번호는 관리자가 **'가져가기'** 를 눌러야 쓸 수 있게 되고, 가져간 관리자(로그인 계정 — 자동, 고칠 수 없음)·시각·받는 사람/용도 메모가 남는다. 추가로 **담당(배정)** 을 관리자 계정 선택 또는 이름 직접 입력으로 정할 수 있고 나중에 바꿀 수 있다(기록·표시용 — 이전 값은 이력으로 남는다). 쿠폰 크레딧은 **새 원천 분류 `coupon`** 으로 원장에 들어가 현금 환불·매출에 섞이지 않고, **반드시 유효기간(기본 30일)** 을 가져 충전 크레딧보다 먼저 쓰인다.
이 문서는 계획서다. **코드·운영 DB 는 아무것도 바꾸지 않았다.** 운영 DB(프로젝트 summersun, xsvmbrgixgfqijneikjl)는 `supabase db query --remote --read-only` 로 읽기만 했다. 근거와 지문(md5)은 11절.

---

## 0. 한눈에 보기

**무엇이 생기나**
1. 관리자 메뉴 **'쿠폰'** (결제 묶음 안): 쿠폰 목록·만들기, 쿠폰 상세(번호·배포 기록·사용 기록·중지·회수), 쿠폰 설정(상한 값·회원 화면 문구).
2. 회원 **크레딧 화면**(`/mypage/credits`) 잔액 카드 아래 **'쿠폰 등록'** 칸. 넣으면 바로 크레딧이 들어오고 결과가 그 자리에 보인다.
3. 쿠폰 크레딧은 원장에 `source_category='coupon'` 원천으로 들어간다. 만료일은 **반드시 있다**(받은 때 + 쿠폰의 유효일수, 기본 30일, 설정 상한 안).
4. 1회용 번호는 만들어진 뒤 **'미배포'** 상태다. 관리자가 '가져가기'(개수·메모)를 누르면 DB 가 **아직 아무도 안 가져간 번호만** 골라 그 관리자에게 묶어 준다(두 관리자가 같은 번호를 받을 수 없다). **미배포 번호를 회원이 넣으면 거절한다**(유출 신호로 기록).
5. 유출·실수에 대비해 **쿠폰 중지(일시 중지/종료)**, **지급분 회수**(아직 안 쓴 쿠폰 크레딧과 그 쿠폰에서 자료 환불로 다시 지급된 크레딧까지), **회원별 실패 횟수 제한**, **1장당 크레딧 상한·쿠폰 1개 총 지급량 상한·직원 하루 내보내기 상한**(공용 쿠폰 만들기 + 1회용 번호 가져가기의 크레딧 합, 모두 DB 설정값, 직원 하루 상한 기본값 = 기존 직원 하루 지급 한도 50,000), **직원은 '회원당 1번' 을 끈 쿠폰을 만들 수 없음**, **모든 관리자 작업 기록**을 둔다.
6. 사용 기록 화면에서 1회용 번호는 **번호 끝 4자리·담당(배정)·가져간 계정(로그인 ID)·배포 메모**가 회원·시각과 한 줄로 이어져 보인다(누가 가져간 번호를 누가 언제 썼는지).
7. 상한 설정(`coupon_policy`)은 대표, 또는 대표가 새 권한 **`coupons.limits.manage`** 를 준 관리자가 바꾼다(기존 `credits.limits.manage` 와 같은 방식). 직원이 바꾸면 작업 기록(전/후)과 함께 **대표에게 관리자 알림**이 간다(4-4·5-9·R18).

**바꾸지 않는 것(근거 6절)**: 충전 환불(자격·자동·수동)·자료 환불 배정·대표 정산·탈퇴 계산·현금 매출 보고(충전 일별·건별 CSV·대시보드 순 충전 매출)·결제 내역. 쿠폰은 구조적으로 이 경로에 섞이지 않는다. **예외 하나 — 사람이 금액을 적는 현금 경로**: 탈퇴한 결제 회원의 자료 주문을 대표가 현금으로 정산하는 양식(`WithdrawnCashRefundForm`)은 금액을 손으로 넣고 DB 가 금액을 검사하지 않는다. 그래서 이 양식에 **그 주문 크레딧 중 아직 환불되지 않은 몫을 유상(충전)·쿠폰 계통·그 밖의 무상·확인 불가로** 나눠 보이고 "쿠폰·무상 몫은 현금 정산 대상이 아니에요" 확인을 받는다(DB 는 M3 읽기 함수 하나, 6-6). **탈퇴와의 접점 하나**: 탈퇴 요청이 대기 중인 회원이 쿠폰을 받으면 운영 `anonymize_member` 가 '요청 뒤 새로 생긴 무상 원천'으로 탈퇴 처리를 거절한다(`MEMBER_WITHDRAW_NEW_CHARGE`). 그래서 **탈퇴 요청 대기 중인 회원은 쿠폰을 받을 수 없다**(5-6 4 — 탈퇴 계산 함수는 고치지 않는다).
**바꾸는 기존 DB 객체**: `credit_sources_source_category_check`(값 추가), `system_settings` RESTRICTIVE 정책 2개 추가(새 키 전용), `replace_admin_permission_grants`(권한 이름 4개 추가), `report_credit_flow`(쿠폰 회수 줄·쿠폰 계통 재지급 구분·쿠폰 잔액 추가), `report_market_daily`(쿠폰 몫 키 추가), 그리고 새 표 `coupon_redemptions` 에서 `profiles`·`credit_sources` 로 가는 FK 2개(ON DELETE SET NULL). 모두 **추가만** 하는 변경이라 옛 코드가 깨지지 않는다. 기존 표에 강한 잠금을 거는 일(CHECK 교체·정책·FK)은 **새벽에 짧게 도는 두 파일 M1·M4 로만** 모은다(8-1 잠금 표).

**순서**: 코드 1차(새 DB 객체를 부르지 않는 표시 이름표만 — 8-5 1 의 파일 목록, 대표 확인 뒤 push) → DB 4개 파일(리허설 → 대표 승인 → 한 새벽에 **파일마다 하나씩** M1 → M2 → M3 → M4 적용, 파일마다 이력 행 기록·VERIFY — `supabase db push`·`migration repair` 금지, 8-5 2) → localhost 에서 코드 2차(새 함수를 부르는 route·화면·계통 조회)로 빈 화면 확인 → 대표 승인 아래 시험 쿠폰으로 화면·동작 확인 → 대표 확인 → push → 대표가 설정에서 **회원 입력 켜기**(`coupon_policy.redeemEnabled`, 처음 값 false). 자세한 순서는 8-5·9절(두 절은 같은 순서).

---

## 1. 목표·범위·대표 결정

### 1-1. 대표 결정(정해진 것)
| # | 결정 | 계획에서 지키는 방법 |
|---|---|---|
| D1 | 쿠폰 = 회원이 번호를 넣으면 크레딧을 받는다. 발급은 관리자 화면에서. | 회원 route `POST /api/credits/coupons/redeem` → DB `redeem_coupon`. 관리자 화면 `/admin/coupons`. |
| D2 | 무제한 사용 불가 — 쿠폰마다 개수 제한. | 공용: `max_redemptions`(N명). 1회용: 번호 개수 = 최대 사용 수. 쿠폰 행 잠금 + 카운터 + UNIQUE 로 이중 방어(5-6). |
| D3 | 두 종류 모두: (A) 공용 번호 — 총 N명·회원 1명당 1번 (B) 1회용 번호 묶음 — 번호마다 1번. | `coupons.kind IN ('shared','single_use')`. 공용은 번호 1행, 1회용은 번호 여러 행. |
| D4 | 1회용 번호는 누가 언제 썼는지 기록. | `coupon_redemptions`(회원·시각·번호 id·**번호 끝 4자리·배포 id 스냅샷**·지급 원천) + 번호 행의 `redeemed_at`·`redemption_id`. 사용 기록 탭이 배포 기록과 이어 "가져간 관리자·메모" 까지 한 줄로 보인다(7-2). |
| D5 | 1회용 번호 '가져감(배포)' 기록, 같은 번호 중복 배포 금지(분석·제안 요청). | 3-7·3-8·5-3·5-4 — 원자적 배정(`FOR UPDATE SKIP LOCKED` + 상태 조건), 로그인 계정 자동 기록 + 메모 + 담당 배정(관리자 계정 또는 이름, 바꿀 수 있음 — Q5), 배포 취소 = 폐기, 재배포 = 새 번호 가져가기, 미배포 번호 입력 거절. |
| D6 | 계정을 여러 개 만들어 공용 번호를 반복 사용하는 것은 막지 않는다. | 회원 단위로만 1번(UNIQUE). 전화 인증·기기 식별은 하지 않는다(10절 한계). |
| D7 | 쿠폰 크레딧은 현금 환불 대상이 아니다. | 분류 `coupon` + `payment_order_id NULL` → 충전 환불 자격 함수가 이미 거절(`REFUND_PAID_SOURCE_REQUIRED`). 사람이 금액을 적는 유일한 현금 경로(탈퇴한 결제 회원 자료 주문의 현금 정산)는 양식이 그 주문의 **아직 환불 안 된 몫**을 계통별(유상·쿠폰·무상·확인 불가)로 나눠 보이고 확인을 받는다(6-6, Q16). 환불정책 3-1⑥ 에 이미 "쿠폰 등 현금 결제 없이 제공된 혜택은 환불 대상에서 제외" 문장이 있다(11절). |
| D8 | 매출·정산에 섞이지 않게 별도 관리(판매 보고서·정산·대시보드 매출·충전 환불 계산 등). | 6절 — 현금 매출은 구조상 무관(근거). 크레딧 보고는 **지급·만료·회수·잔액 줄**을 `coupon` 으로 분리(자료 사용·자료 환불 줄은 지금처럼 원천 구분 없이 크레딧 수만 — Q13), 원화 가치 보고는 쿠폰을 0원으로 분리. 대시보드 자료 판매 C 에 쿠폰 몫 키 추가. |
| D9 | 부작용 방지(동시 입력 한도 초과·중복 수령·무작위 대입·유출 중지/회수·관리자 실수/남용). | 5-11 동시성 표, 3-9 번호 형식, 5-6 실패 제한, 5-7·5-8 중지·회수, 4-4 상한 설정값, 7-5 작업 기록. |

### 1-2. 대표 확인 — **2026-12-03 확정**(Q5·Q7 은 대표 답으로 바꿈, 나머지 Q1~Q4·Q6·Q8~Q19 는 아래 기본값 그대로 확정)
| # | 질문 | 확정(2026-12-03) | 근거·영향 |
|---|---|---|---|
| Q1 | 받은 쿠폰 크레딧의 유효기간 | **쿠폰마다 설정, 기본 30일**. 설정 상한 `maxValidityDays` 기본 **90일**(설정 함수가 300일 넘게는 못 올림). | 3-2. 유효기간이 충전분(1년)보다 짧아야 쿠폰이 먼저 쓰여 회원의 충전 환불 자격이 지켜진다. |
| Q2 | 발급 권한 | **확정(기본값)** — 새 권한 3개: `coupons.view`(보기)·`coupons.distribute`(1회용 번호 가져가기)·`coupons.manage`(만들기·번호 생성·중지·회수·남의 배포 취소·문구). 대표는 전부 가능, 직원은 대표가 준 것만. 상한 설정값(`coupon_policy`)은 Q7 확정에 따라 **대표 또는 `coupons.limits.manage` 를 받은 관리자**가 바꾼다(권한 이름 모두 4개). 누가 무엇을 할 수 있는지는 4-5 의 한 표. | 4-5. 질문 원문의 예 `coupons.manage` 하나로 하면 '가져가기만 하는 CS 직원'을 나눌 수 없어 셋으로 나눴다. |
| Q3 | 회원 입력 위치 | **회원 크레딧 화면** 잔액 카드 아래. | 7-3. |
| Q4 | 1회용 번호 묶음에서 **한 회원이 같은 쿠폰의 번호를 여러 개** 쓸 수 있나 | **못 쓴다**(쿠폰마다 회원 1번, 쿠폰을 만들 때 바꿀 수 있는 칸 `one_per_member`, 기본 켬). **끄는 것은 대표만** — 직원이 끄고 만들면 DB 가 거절(`COUPON_ONE_PER_MEMBER_OWNER_ONLY`). | 4-2·5-1. 배포 받은 사람이 번호를 모아 한 계정에 몰아 쓰는 것을 막는다. 직원이 가져가는 양은 쿠폰 종류와 무관하게 직원 하루 상한에 들어가므로(Q12) 대표가 만든 `one_per_member=false` 쿠폰에서 직원이 가져가는 것은 막지 않는다. 공용 번호는 항상 1번(D3). |
| Q5 | '가져간 관리자 이름' | **확정(대표 답으로 바꿈)** — ① 실행자는 그대로 **로그인 ID 자동 기록**(손으로 고칠 수 없음) + **받는 사람·용도 메모**(필수, 200자, 개인정보 금지 안내). ② 추가로 **담당(배정)**: 관리자가 담당을 **관리자 계정 선택**(활성 관리자 목록 — 로그인 ID 스냅샷) **또는 이름 직접 입력**(1~40자, "이름·별칭만 — 전화번호·계좌 같은 개인정보는 적지 마세요" 안내) 중 하나로 정한다. 비워 둘 수 있다(미지정). 가져가기 때 지정할 수 있고, 나중에 바꿀 수 있다 — 바꿀 수 있는 사람: **실행자 본인(`coupons.distribute` 유지 중)·`coupons.manage`·대표**, 사유는 선택(0~500자), 매번 작업 기록 `coupon_distribution_assign`, 이전 값은 배정 이력 표에 보존. ③ 배정은 **기록·표시용**이다 — 번호 원문 다시 보기·배포 취소 권한과 직원 하루 상한 셈은 지금 규칙(실행자 기준)을 그대로 따른다(근거 3-7 4-1). 화면 열은 **"담당(배정)"** + **"가져간 계정(로그인 ID)"** 두 개. | 3-7 4-1·4-2 ④·④-2·5-3·5-3-1. 관리자 계정에는 이름 칸이 없으므로(운영 `profiles` 에 이메일·표시 태그만) 계정 선택은 로그인 ID 로 보인다. 표시는 기존 `extractAdminLoginId`(`src/lib/admin-accounts-shared.ts:24`)를 쓰는데, 관리자 도메인(`@admin.summersun.local`)이 아닌 계정은 **이메일 전체**를 돌려준다 → 일반 이메일로 로그인하는 대표 계정은 '가져간 계정' 열·담당 선택 목록에 이메일 전체가 보이고 `coupons.view`·`coupons.distribute` 직원도 그것을 본다(기본값 그대로 — 가리려면 대표 계정을 '대표'로만 보이게 바꾸는 작은 변경이 더 필요). 이름 직접 입력은 사칭·오타가 가능하므로 책임 추적은 '가져간 계정'(자동 기록)이 맡는다(R19). |
| Q6 | 쿠폰 회수 때 회원에게 알릴지 | **알린다** — 기존 알림 종류 `creditRevoked` 를 그대로 쓴다(새 알림 종류는 만들지 않음). 쿠폰을 받을 때는 화면에 결과가 바로 보이므로 알림을 보내지 않는다. | 7-1. 회수는 회원 잔액이 줄어드는 일이라 알리는 쪽이 민원이 적다. |
| Q7 | 기본 상한 값(전부 DB 설정, 화면에서 바꿈) | **확정(대표 답으로 바꿈)** — 기본값은 아래 제안값 그대로, 바꾸는 사람은 **대표 또는 대표가 새 권한 `coupons.limits.manage` 를 준 관리자**(기존 `credits.limits.manage`·`set_admin_credit_grant_limits` 와 같은 방식 — 운영 정의 9726af99…, 2026-12-03 조회). 바꿀 때마다 판 번호 대조·사유 필수·작업 기록 `coupon_policy_update`(전/후), **직원이 바꾸면 같은 거래에서 대표에게 관리자 알림**(`admin_events`, 대표만 봄·슬랙 — 5-9). `coupon_policy` 안의 회원 입력 스위치 `redeemEnabled` 도 같은 권한으로 바뀐다(유출 때 직원도 바로 끌 수 있게 — 켤 때도 대표 알림). 회원 화면 문구(`coupon_content`)는 지금처럼 `coupons.manage`. 기본 상한: 1장당 최대 **10,000 크레딧**(관리자 1회 지급 한도와 같음) · 쿠폰 1개 총 지급량 최대 **1,000,000 크레딧** · 한 번에 만드는 1회용 번호 최대 **500개** · 한 번에 가져가는 번호 최대 **100개** · 직원 하루 내보내기 총량 **50,000 크레딧**(공용 쿠폰 만들기 총량 + 1회용 번호 가져가기 총량의 합 — 4-4, 기존 직원 하루 지급 한도 `admin_credit_grant_limits.per_day` 와 같은 값, 대표는 제한 없음) · 회원 실패 **15분에 5번** 넘으면 15분 동안 입력 막음. | 4-4·4-5·5-9. 크레딧 1개 ≈ 1원(운영 요금제 9,900원=10,000크레딧). **위험**: 이 권한과 `coupons.distribute`/`coupons.manage` 를 함께 받은 직원은 **자기 하루 상한(`staffDailyTotalCredits`)·1장·쿠폰 총량 상한을 스스로 올릴 수 있다**(기존 `credits.limits.manage` 와 같은 성질 — `docs/admin-deferred-checklist.md:70`). 대응: 권한은 대표만 줄 수 있고 자기 자신에게는 못 준다(운영 `replace_admin_permission_grants` — 대표 확인·`ADMIN_PERMISSION_SELF_NOT_ALLOWED`), 바꿀 때마다 작업 기록 전/후, 직원 변경은 대표 알림(즉시 알아채고 되돌릴 수 있음), 상한 값 자체의 DB 범위 검사(4-4)는 그대로. 남는 것은 R18. |
| Q8 | 대시보드 '자료 판매(순 사용 C)' 카드 | 값은 그대로 두고 **"그중 쿠폰 크레딧 N C"** 를 덧붙여 보인다. | 6-4. 카드 정의를 '유상분만'으로 바꾸면 예전 기간과 숫자가 달라진다. |
| Q9 | 크레딧 흐름 보고의 **미사용 쿠폰 잔액**(아직 안 쓴 쿠폰 크레딧 — 회사가 앞으로 내줄 자료 몫) | 보고 잔액 칸에 '그중 쿠폰' 을 따로 보인다. | 6-3. |
| Q10 | 공용 번호를 사람이 정한 글자(예: WELCOME2026)로 만들지 | **만들지 않는다** — 공용 번호도 DB 가 무작위로 만든다. | 3-9. 사람이 정한 글자는 짐작하기 쉬워 무작위 대입 방어가 약해진다. |
| Q11 | 쿠폰 이름이 회원에게 보이는가 | **보인다**(성공 문구 "○○ 쿠폰으로 …"). 그래서 이름 칸 옆에 "회원에게 보이는 이름" 이라고 적는다. | 내부용 이름이 따로 필요하면 '관리 메모' 칸을 더한다. |
| Q12 | 직원 한 명이 **한 회원 계정에 하루 몰아줄 수 있는 최대량** | 직원 경로는 두 개다 — 기존 관리자 지급(1회 10,000·하루 50,000)과 쿠폰. 쿠폰에서 직원을 거쳐 **실제로 회원에게 나갈 수 있는 크레딧**은 두 길뿐이다: ① 직원이 만든 **공용 쿠폰**(번호가 처음부터 쓸 수 있음) ② 직원이 **가져간 1회용 번호**(누가 만든 쿠폰이든 — 대표가 만든 `one_per_member=false` 쿠폰 포함). 1회용 번호는 가져가기 전에는 아무도 쓸 수 없으므로 1회용 쿠폰 만들기·번호 추가는 '내보내기'가 아니다. 그래서 직원 하루 상한 `staffDailyTotalCredits` 는 **① 공용 쿠폰 만들기 총량(1장 × N명) + ② 가져간 번호의 크레딧(1장 × 개수)** 의 합으로 센다(4-4, 5-1·5-3 — 같은 행위자 잠금 아래). 한 계정이 직원 한 명에게서 쿠폰으로 받을 수 있는 몫은 이 합(≤ 50,000)을 넘지 못하고, **두 경로를 합치면 하루 최대 100,000**(기존은 50,000). 기본값은 **한도를 따로 둔다**. | 두 한도를 하나로 묶으려면 결제 핵심 함수 `grant_admin_credits` 가 쿠폰도 세도록 고쳐야 한다(이번 범위 밖). 쿠폰 쪽만 '지급+쿠폰 합 ≤ 50,000' 으로 세면 순서에 따라 결과가 달라져(쿠폰 먼저 → 지급 50,000 여전히 가능) 묶은 효과가 없다. 더 줄이려면 `staffDailyTotalCredits` 를 낮추면 된다(대표 또는 `coupons.limits.manage` 설정 — Q7). **이 상한 밖에 남는 것**: 대표가 만든 공용 쿠폰의 번호(공개용이라 `coupons.view` 직원도 본다 — 쿠폰마다 회원당 1번뿐), 대표가 가져가서 직원에게 건넨 번호(대표의 행위). 작업 기록·사용 기록으로 한 계정 몰아주기는 보인다(R4). 배포 취소(폐기)는 이미 번호가 보였으므로 하루 합에서 빼지 않는다. |
| Q13 | 크레딧 흐름 보고의 **자료 사용·자료 환불(복구·재지급·미지급) 줄과 결제 회원 탈퇴 소멸(`withdrawal_forfeit`) 줄**에도 쿠폰 몫을 나눌지 | **나누지 않는다**(지금처럼 크레딧 수만). 쿠폰 계통 몫은 원화 가치 보고(`report_credit_usage_value`, 쿠폰 0원)와 대시보드 `couponC` 로 본다. | 6-3. 줄마다 뿌리 계통을 따라가 나누면 보고 함수가 무거워지고 화면 줄이 두 배가 된다. 필요하면 다음 묶음에서. |
| Q14 | 직원별로 낮춘 지급 한도를 쿠폰에도 적용할지 | **따로 둔다** — 운영 `grant_admin_credits`(dc251535, 70~80행)는 직원 계정별 값(`admin_permission_grants.limits` 의 `per_day`·`per_grant`)이 기본값보다 앞서지만, 쿠폰 `staffDailyTotalCredits` 는 모든 직원에게 같은 값 하나다. 그래서 대표가 특정 직원의 지급 한도를 낮춰도 그 직원의 쿠폰 하루 상한은 기본 50,000 그대로다. | 특정 직원을 더 묶으려면 그 직원의 `coupons.distribute`·`coupons.manage` 권한을 빼거나 `staffDailyTotalCredits` 전체를 낮춘다. 계정별 값을 쿠폰에도 쓰려면 `coupons.*` 권한에 `limits` 칸을 두는 작업이 더 필요하다(원하시면 말씀). |
| Q15 | 가져가기만 하는 CS 직원에게도 **회원 열람 권한(`members.view`)** 이 꼭 필요한가 | **필요하다**(기본) — 쿠폰 화면의 사용 기록에 회원 이메일이 보이므로 `coupons.view` 의 requires 가 `members.view` 이고, distribute·manage·limits.manage 는 `['members.view','coupons.view']` 를 함께 요구한다(4-5, 기존 `credits.grant` 처럼 평평하게 나열). | 원하시면 대안: requires 를 `coupons.view` 만으로 하고 사용 기록 이메일은 `members.view` 가 있을 때만 보인다(없으면 가림). |
| Q16 | 탈퇴한 결제 회원의 자료 주문을 **현금으로 정산할 때**(관리자 주문 화면 예외 환불 → `WithdrawnCashRefundForm`) 쿠폰으로 산 몫을 어떻게 막을지 | **화면이 막는다(기존 DB 함수는 바꾸지 않고 M3 읽기 함수 하나 추가)**: 양식에 그 주문 크레딧 중 **아직 환불되지 않은 몫**을 '유상(충전) X C / 쿠폰 계통 Y C / 그 밖의 무상 Z C / 확인 불가 U C' 로 나눠 보이고(이미 환불된 몫도 계통별로 빼서 — 자료 환불은 나중에 쓴 충전분부터 되돌리므로 부분 환불 뒤 남은 몫은 쿠폰일 때가 많다), 같은 주문에 앞서 남긴 현금 정산 기록(원)도 함께 보인다. 남은 몫의 Y+Z+U 가 1 이상이면 "쿠폰·무상 크레딧으로 산 몫은 현금 정산 대상이 아니에요 — 정산 금액에서 뺐습니다" 확인 칸을 체크해야 기록 버튼이 켜진다. 원화 상한(유상분의 현금 가치)은 **계산해 보이지 않고 대표 판단**에 맡긴다. | 6-6. 원화 상한을 보이려면 현금 가치 함수 `point_charge_cash_value`(운영 ACL `{postgres}` 만)를 서비스 키로 부를 수 있게 하는 DB 작업이 더 필요하다. 상한을 넘으면 막거나 한 번 더 확인하게 하려면 말씀(이번엔 확인 칸 하나). |
| Q17 | 대표의 '번호 다시 보기' 범위 | **대표도 자기가 가져간 번호만** 다시 본다(직원과 같음). 다른 관리자가 가져간 번호는 대표에게도 원문이 보이지 않는다. 그 번호가 필요 없어졌으면 대표가 배포 취소(폐기)하고 새로 가져간다. | 3-7 8·5-5. 남이 가져간 번호를 대표가 보고 다시 건네면 기록 없이 같은 번호가 두 사람에게 간다(D5 와 어긋남). 대표가 직원 번호를 다시 볼 일이 있으면 말씀(그때는 화면에 "이미 X 에게 배포된 번호 — 다시 건네지 마세요" 경고와 작업 기록). |
| Q18 | **탈퇴 요청이 대기 중인** 회원의 쿠폰 받기 | **받지 못한다**(`COUPON_MEMBER_NOT_ELIGIBLE`, 실패로 세지 않음). | 5-6 4. 받게 두면 운영 `anonymize_member`(1346d870, 170~179행)가 '요청 뒤 새로 생긴 무상 원천'이라며 탈퇴 처리를 `MEMBER_WITHDRAW_NEW_CHARGE` 로 거절해, 쿠폰을 다 쓰거나 만료·회수될 때까지 탈퇴가 막힌다. 런북(`docs/admin-operations-runbook.md:1061`)의 "탈퇴 요청을 처리하기 전에는 그 회원에게 크레딧을 지급하지 않습니다" 와 같은 규칙을 회원이 직접 하는 쿠폰 받기에도 적용한다. |
| Q19 | 대표가 중지한 쿠폰을 직원이 다시 켤 수 있나 | **못 켠다** — 마지막으로 중지한 사람이 대표이면 재개도 대표만(`COUPON_RESUME_OWNER_ONLY`). 위험 영역 카드에 "마지막 중지: 로그인 ID · 시각 · 사유" 를 보인다. | 5-7. 유출 대응으로 대표가 멈춘 쿠폰을 `coupons.manage` 직원이 사정을 모르고 다시 켜는 사고를 막는다. |

- (참고 — 2026-12-03 확정으로 아래 항목도 모두 이번 범위에 넣는다) **최소 범위를 원하셨다면 뺄 수 있었던 것**(빼도 대표 결정 D1~D9 는 지켜짐): 권한 3개 → `coupons.manage` 하나로(Q2), `one_per_member` 칸(항상 켬으로 고정, Q4), 번호 다시 보기 `reveal_taken_coupon_codes`(3-7 8 — 빼면 대화상자를 닫은 뒤 번호를 다시 볼 수 없어 폐기·재배포만 가능), 대시보드 `couponC`(Q8·6-4), 자료 환불 대표 정산 화면 안내(7-2). 직원 하루 총량(Q7)은 Q12 때문에 **빼지 않기를 권한다.** 권한을 하나로 줄이면 Q15 도 함께 사라진다.

### 1-3. 이번 범위에 넣지 않는 것
- 결제 금액 할인 쿠폰(충전 결제 할인)·자료 가격 할인 쿠폰. 이번 쿠폰은 **크레딧 지급**만 한다.
- 회원 간 양도, 쿠폰 판매, 외부 제휴 번호 연동.
- 전화번호 인증·기기 식별로 다중 계정 막기(D6 으로 허용).
- 쿠폰 크레딧으로 산 자료의 이용 취소(회수 때 이미 쓴 몫은 되돌리지 않는다 — 10절).
- 쿠폰 홍보 공지: 관리자 알림 화면 안내(`src/app/(admin)/admin/notifications/notifications-admin.tsx:472`)가 "새 자료 출시·이벤트·할인·쿠폰·가격 안내는 광고성 정보라 이 화면으로 보내지 않습니다"라고 적고 있어, 공지 알림으로 쿠폰을 홍보하지 않는다.
- 실패 기록 표의 오래된 행 정리(작은 표라 이번엔 두고, 13번의 보관 기간 정리 작업 때 함께 넣는다 — 10절).
- 쿠폰을 만든 뒤 **이름·사용 종료일·공용 최대 인원(N)·1장 크레딧을 고치는 기능**. 오타·행사 연장은 새 쿠폰을 만들고 옛 쿠폰은 종료한다(이미 받은 회원 기록과 총량 셈을 단순하게 지키려는 것 — 필요하면 다음 묶음).
- **번호 전체로 쿠폰을 찾는 CS 조회**. 번호 표는 서비스 키도 읽지 못하고 원문 조회 함수를 늘리면 유출면이 커진다. CS 는 회원에게 쿠폰 이름·받은 경로를 물어 쿠폰을 고른 뒤, 쿠폰 상세 번호 목록을 **끝 4자리로 찾는다**(`list_coupon_codes` 의 `p_hint` 거르기 — 5-10). 회원이 받은 오류 문구(사용됨·사용 기간 아님 등)도 함께 본다.
- **미배포 번호 입력 시도의 관리자 알림 연동**(`admin_events`·슬랙). 이번에는 쿠폰 상세 화면 경고로만 보이므로 관리자가 그 화면을 열어야 안다(10절 R2 '남는 것').
- 사용 기록·배포 기록·회수 기록의 **CSV 내려받기**(화면 표로만 본다. 외부 배포 대장이 필요하면 다음 묶음 — 가져가기 결과 대화상자의 번호 CSV 는 이번에 넣는다). 판매 보고서 크레딧 CSV 의 '그중 쿠폰' 잔액 줄은 넣는다(6-2).

---

## 2. 지금 구조(조사 결과 요약 — 자세한 근거 11절)

1. **원장**: 원천 `credit_sources`(분류 CHECK 5개: plan_purchase·admin_grant·system_refund·bonus·legacy_unknown / 상태 CHECK 3개: active·pending_refund·refunded — 'expired' 상태 없음, 만료는 `expires_at` 으로만), 거래 `credit_transactions`(type CHECK 6개, `UNIQUE(user_id, operation_key)`), 차감 `credit_consumption`, 잔액 캐시 `profiles.credits`(모든 함수가 `active·pending_refund 이고 미만료` 원천의 remaining 합으로 다시 계산). 세 표 모두 RLS 켬·SELECT 정책만·anon/authenticated 쓰기 권한 없음.
2. **차감 순서**: `consume_credits` 와 자료 구매가 `ORDER BY expires_at ASC NULLS LAST, purchased_at, id`. 충전 원천은 `approved_at + 1년`, 관리자 지급·system_refund 는 만료 NULL(가장 나중).
3. **충전 환불 자격**(`get_point_charge_refund_eligibility`): 원천 1건 단위, `plan_purchase` + `payment_order_id` 필수, **한 번도 안 쓴 원천만**(`remaining = initial`), 환불 기간 `point_charge_policy.refundDays` = 7일(운영 값).
4. **자료 환불**(`market_refund_allocate`·`market_refund_settle`): 주문의 원천별 차감을 나중 것부터 되돌린다. 원천이 `active` 가 아니면 `NEEDS_OWNER`(대표 정산). 원천의 남은 기간이 `LEAST(구매 때 남은 기간, 30일)` 이상이면 같은 원천에 **복구**, 아니면 새 `system_refund` 원천으로 **재지급**(연결 `market_refund_reissued_sources`).
5. **관리자 지급·회수**: `grant_admin_credits`(분류 목록 admin_grant·bonus·system_refund 하드 목록, 만료 NULL, payment_history 0원 행, 같은 거래 작업 기록)·`revoke_admin_credits`(원천 1건, remaining 만 줄이고 status 는 active 유지, coupon 분류와 재지급 원천 거부).
6. **탈퇴**: `member_withdrawal_facts` 는 유료 뿌리 없는 원천을 무료 소멸(`forfeitFree`)로 본다(결제 회원 판정은 plan_purchase 원천이 있는지 — 쿠폰만 받은 회원은 비결제). 탈퇴 경로는 둘이다. ① `anonymize_member` 비결제 경로는 차감·거래·원천 행을 **DELETE**(285~289행)하고 `profiles` 는 **UPDATE(익명화)** 로 남긴다(347행). ② 완전 삭제(`src/lib/member-withdrawal-server.ts` `fullDeleteMember`, 결제·결제 시도·요청·남길 문의가 모두 없는 회원)는 `profiles` 를 **DELETE** 하고 원천은 `credit_sources_user_id_fkey` CASCADE 로 함께 지워진다. 운영에서 `credit_sources` 를 참조하는 FK 6개는 CASCADE(차감·재지급 연결·충전 환불 요청)·SET NULL(거래·결제내역)이고, RESTRICT 는 비결제 회원에게 없는 `payment_orders.source_id` 하나뿐이다 → 새 표가 원천·회원을 참조하면 **SET NULL 이거나 FK 없음**이어야 탈퇴가 깨지지 않는다(4-2 ⑧ FK 정책 표).
7. **보고**: 현금 보고(`report_charge_daily`·`report_payment_lines`·대시보드 순 충전 매출)는 `payment_orders`·`refund_requests` 만 본다. 크레딧 흐름 `report_credit_flow` 는 분류별로 묶고, 사용분 금액 `report_credit_usage_value` 는 뿌리 분류로 단가를 매긴다(plan_purchase 만 원화 > 0). 대시보드 자료 판매는 `market_purchase_orders.charged_credits` 합이라 원천 구분이 없다.
8. **관리자 권한**: 이름 목록이 `replace_admin_permission_grants` 본문에 하드 목록(20개)과 코드 `ADMIN_PERMISSIONS` 두 곳. 작업 기록 `record_admin_audit`(추가 전용 표 `admin_audit_log`). `system_settings` 는 **로그인한 회원 누구나 모든 키를 읽는다** → 비밀값(번호)을 설정에 두면 안 된다.
9. **요청 횟수 제한 공용 구현 없음**. 선례는 "advisory lock → 설정 상한 → 시간 창 안 건수 세기"(16번 공지 하루 한도). RAISE 로 거부하면 실패 기록도 같이 사라지므로, 결과를 jsonb `{ok:false, code}` 로 돌려주는 방식(장바구니 RPC 선례)이 맞다.
10. **환불정책 문서**(`site_footer_content`, 3-1⑥): "무상 지급 크레딧, 이벤트 포인트, **쿠폰** 등 현금 결제 없이 제공된 혜택은 환불 대상에서 제외됩니다." — 약관 개정 없이 D7 과 맞는다.

---

## 3. 핵심 설계 판단과 근거

### 3-1. 쿠폰 크레딧 = 새 원천 분류 `coupon`
- `admin_grant`·`bonus` 재사용은 판매 보고서·회수·화면에서 쿠폰을 가를 수 없어 D8 에 어긋난다.
- 새 분류를 두면 `report_credit_flow` 지급·만료 줄과 `report_credit_usage_value` 가 **SQL 변경 없이** 쿠폰을 따로 묶는다(분류별 GROUP BY / plan_purchase 외 0원).
- 분류를 참조하는 운영 함수 14개는 모두 `plan_purchase`·`system_refund`·관리자 분류만 특별 취급하므로 `coupon` 은 '무상 원천'으로 자연스럽게 처리된다(6-1 표 — 하나씩 확인).
- 거래 type 은 **`purchase` 그대로**(관리자 지급과 같은 방식) → `credit_transactions_type_check` 는 바꾸지 않는다. 쿠폰 지급 행은 `resource_type='coupon_redemption'`, 회수 행은 `resource_type='coupon_revoke'`.

### 3-2. 만료일은 반드시 있고(NOT NULL), 상한이 있다
- **문제**: 만료 NULL 이면 차감 순서(`expires_at ASC NULLS LAST`) 때문에 쿠폰이 가장 나중에 쓰인다 → 회원이 쿠폰 잔액을 들고 있어도 충전분이 먼저 깎여 충전 환불 자격(`remaining = initial`)을 잃는다(`REFUND_CREDITS_ALREADY_USED`). 회원 불리·민원 요인.
- **결정**: 쿠폰 원천의 `expires_at = 받은 시각 + 쿠폰의 validity_days` 를 **항상** 넣는다. DB 가 세 겹으로 지킨다.
  1. `coupons.validity_days` CHECK **BETWEEN 1 AND 300**(아래 3의 상한과 같은 값 — DB 첫 겹 방어).
  2. 쿠폰 만들기 함수가 `validity_days ≤ coupon_policy.maxValidityDays` 확인(기본 90).
  3. 설정 함수가 `maxValidityDays ≤ 300` 만 받는다. 이유: 충전 원천은 결제 승인 뒤 1년(`approved_at + 1 year`) 만료다. 환불 마감은 운영 `get_point_charge_refund_eligibility`(60fc28af, 137~148행)가 `point_charge_refund_deadline(GREATEST(approved_at, 원천 created_at), N)` = **기준일(KST) 다음 날부터 N일째 되는 날 24시**(`market_refund_deadline` — 기준일 + N + 1 일 0시)로 정하고, 일수 N = `COALESCE(GREATEST(point_charge_refund_days(), 그 주문의 동의 일수), 7)` 이다. 그래서 아직 환불받을 수 있는 충전분은 만료까지 최소 **365 − (N + 1) − 지급 지연일** 이 남는다. 지금 값(N = 7)·지급 지연 없음이면 357일, 쿠폰 만료 상한 300일과의 여유는 **57일**(= 365 − 8 − 300). **조건**: 지급이 결제 승인보다 57일 넘게 늦은 주문, 또는 예전에 더 긴 환불 일수에 동의한 주문은 이 여유가 줄어 예외가 생길 수 있다. 그때 결과는 '쿠폰보다 충전분이 먼저 쓰여 회원이 충전 환불 자격을 일찍 잃는' 쪽이고, 현금이 새는 길은 아니다.
  3-1. 이 안전성은 충전 환불 일수에 기댄다. 그래서 `coupon_policy_value()` 가 매번 **`maxValidityDays + COALESCE(point_charge_refund_days(), 7) + 1 < 365`** 도 함께 확인한다(환불 자격 함수와 같은 도우미 `point_charge_refund_days()` 7ab4d40c… 를 쓰고, 못 읽으면 자격 함수처럼 7로 본다. `+1` 은 '다음 날부터 N일째 24시' 마감 때문). 깨지면 **새로 내보내는 함수**(만들기·번호 추가·가져가기 — `COUPON_POLICY_INVALID`, 받기 — 결과 `COUPON_DISABLED`)가 멈춘다. **유출 대응 도구는 멈추지 않는다**: 중지·재개·종료(`set_coupon_status`)는 설정을 읽지 않고, 회수(`revoke_coupon_credits`)는 불변식 검사 없이 `revokeBatchSize` 하나만 읽는 도우미 `coupon_revoke_batch_size()` 를 쓴다(4-4). (안전 쪽 — 대표가 환불 기간을 크게 늘리면 쿠폰 설정을 먼저 낮춰야 한다는 뜻. 쿠폰 설정 화면에 이 관계를 안내 문구로 적는다). 주문별 동의 일수가 지금 설정보다 클 수 있다는 점은 위 '조건'에 적었다. 충전 정책 함수는 고치지 않는다.
  4. 지급 함수 `redeem_coupon` 이 원천을 넣을 때 `expires_at IS NOT NULL` 을 직접 넣고, 리허설·계약 시험이 확인한다.
- **효과(회원 유리, 회사 현금 손해 없음)**: 충전 5,000 + 쿠폰 5,000 인 회원이 자료 5,000 을 사면 쿠폰이 먼저 쓰여 충전분이 미사용으로 남고, 7일 안이면 충전분 전액을 환불받을 수 있다. 회원은 쿠폰으로 자료를 받았고 현금은 내지 않았으므로 정당하다(대표가 알고 계셔야 할 점 — 10절 R3).
- **알려진 성질(새 문제 아님)**: 만료 배치가 없어 쿠폰이 만료돼도 헤더의 `profiles.credits` 캐시는 다음 원장 변경 전까지 옛 값일 수 있다. 크레딧 화면·결제는 `get_credit_balance_snapshot`(만료 제외)을 쓰므로 실제 사용에는 영향이 없다. 충전분 1년 만료와 같은 성질. **다만 빈도가 늘어난다**: 30일 쿠폰은 만료 뒤 남은 몫이 흔하므로, 만료 뒤 첫 원장 변경 전까지 헤더·마이페이지·크레딧 화면의 잔액 점검(`hasMismatch` — profile·ledger·마지막 거래 잔액 세 값 비교, `src/lib/credit-balance.ts:204-214`)이 불일치를 console 에 자주 남긴다. 또 거래 행 없이 잔액만 다시 계산하는 변경(회수량 0 인 쿠폰 회수, 미지급만 있는 자료 환불 정산 등) 뒤의 `reportCreditBalanceAfterMutation` 은 `admin_events` `credit_balance_mismatch` 경보(슬랙, 회원·KST 하루 1건)를 낼 수 있다. 새 문제는 아니지만 운영자 안내(런북 — 쿠폰 절)에 "쿠폰 만료 뒤의 잔액 불일치 경보는 만료 몫만큼이면 정상(다음 원장 변경 때 맞춰짐)" 을 적는다(10절 R7).

### 3-3. 원장 행 모양
| 일 | credit_sources | credit_transactions |
|---|---|---|
| 쿠폰 받기 | INSERT: user_id, plan_id NULL, initial=remaining=쿠폰 크레딧, status 'active', **source_category 'coupon'**, payment_order_id NULL, expires_at = now()+validity_days | type 'purchase', amount +N, balance_after, description(DB 문구 `coupon_content.ledger.grantDescription`), source_id, **resource_type 'coupon_redemption'**, resource_id = 수령 행 id, **operation_key 'coupon_redeem:<수령 id>'** |
| 회수 | 원천마다 remaining → 0(미만료분), **status → 'refunded'**(만료 여부와 무관, 3-5) | 원천마다 회수량 > 0 일 때 1행: type 'refund', amount −회수량, **balance_after = 그 회원의 최종 잔액**(그 회원의 원천을 모두 바꾸고 잔액을 다시 계산해 `profiles.credits` 를 고친 **뒤**에 INSERT — 같은 회원의 회수 행이 여러 개여도 모두 같은 최종 값, 운영 `market_refund_settle` 재지급 행 관례), source_id=그 원천, **resource_type 'coupon_revoke'**, resource_id = 수령 행 id, operation_key 'coupon_revoke:<회수 작업 id>:<원천 id>' |

- `payment_history` 는 **쓰지 않는다**. 0원이라 매출엔 안 섞이지만 `grant_admin_credits` 의 재요청 판정(`payment_method='admin_grant'`)과 혼동될 여지가 있고, 회원 결제 내역·탈퇴 결제 회원 판정과도 무관해야 하기 때문이다.
- **회수 행의 balance_after 를 최종 잔액으로 같게 넣는 이유**: 쿠폰 원천 S 와 재지급 자손 D 양쪽에 남은 몫이 있으면(자료 환불 복구로 S 가 다시 채워졌거나 일부는 복구·일부는 재지급된 경우) 한 회원에게 같은 거래 안에서 회수 행이 2개 이상 생긴다. 이 행들은 `created_at` 이 모두 같은 `now()` 이고 `id` 는 무작위 uuid 다(운영 기본값 확인). 행마다 중간 잔액을 넣으면 ① 회원 거래 표의 잔액 열(`credits-view.tsx:605`)이 틀리게 보이고 ② 운영 `get_credit_balance_snapshot`(1c30e49a)의 `latest_transaction_balance`(`ORDER BY created_at DESC, id DESC LIMIT 1`)가 무작위로 중간값을 집어 `profile_vs_latest_transaction`·`ledger_vs_latest_transaction` 불일치가 나며 ③ 회수 뒤 점검이 `credit_balance_mismatch` 경보를 낸다. 지급(5-6 15)도 '재계산 → profiles 갱신 → 거래 행' 순서다.
- 회수 행에 `resource_type` 을 넣는 이유: `report_credit_flow` 의 대조 경고 `revoke_count_mismatch` 는 "작업 기록 `credit_revoke` 건수 = 원장 `type='refund' AND resource_type IS NULL AND amount<0` 건수"를 본다. 쿠폰 회수를 NULL 로 쓰면 이 경고가 뜬다. 쿠폰 회수는 작업 기록 종류도 `coupon_revoke` 로 따로 두고, 보고에 '쿠폰 회수' 줄을 새로 둔다(6-3).

### 3-4. 쿠폰 크레딧과 자료 환불(재지급) — A안 유지, 보고·회수에서 구분
- 기본 30일 쿠폰으로 산 자료를 환불하면 **언제나 '재지급'** 이 된다. 조건 `만료 − 지금 ≥ LEAST(만료 − 구매 시각, 30일)` 에서 구매 때 남은 기간 P ≤ 30일이면 `지금 ≤ 구매 시각` 이어야 해서 성립하지 않는다. 결과: 새 원천이 `system_refund` 로 생기고(쿠폰 분류가 사라짐), 만료가 "환불 시각 + P" 로 다시 늘어나며, 연결은 `market_refund_reissued_sources` 에만 남는다.
- **선택지**: (A) 그대로 두고 보고·회수에서 연결을 따라 '쿠폰 계통'으로 구분 / (B) `market_refund_settle`·대표 정산이 뿌리가 쿠폰이면 재지급 원천도 `coupon` 분류로 만들게 고침.
- **결정: (A)**. (B)는 결제 핵심 경로 함수 2~3개(자료 환불 승인·대표 정산·예외 환불이 모두 부름)를 고치고, `REFUND_REISSUED_SOURCE` 판정·`revoke_admin_credits` 예외·`guard_market_refund_reissued_sources_mutation` 이 모두 'system_refund 재지급' 전제라 파급이 크다. (A)로도 돈은 섞이지 않는다 — `report_credit_usage_value` 는 이미 뿌리(쿠폰)까지 올라가 `coupon` 0원으로 잡고, 충전 환불 자격은 `REFUND_REISSUED_SOURCE` 로 막는다.
- (A)에서 할 일:
  1. 새 도우미 `credit_source_origin_category(uuid)` — 재지급 연결을 위로 따라가 맨 처음 원천의 분류를 돌려준다(5-0).
  2. `report_credit_flow` 지급·만료 줄에서 '뿌리가 쿠폰인 system_refund' 를 `coupon_reissue` 로 따로 묶는다(6-3).
  3. 쿠폰 회수 함수가 `credit_source_reissued_descendants(쿠폰 원천)` 으로 자손(재지급분)까지 회수한다(3-5).
  4. 만료 연장: 쿠폰 크레딧 수명이 자료 환불로 늘어날 수 있다. 자료 환불 기간(7일)·대상(받지 않은 자료)·심사가 실제 상한이라 받아들인다(10절 R6).

### 3-5. 회수 = 남은 몫 0 + 원천 비활성(`refunded`) + 재지급 자손까지
- **문제**: 지금의 회수(`revoke_admin_credits`)는 remaining 만 줄이고 status 를 `active` 로 둔다. 쿠폰을 그렇게 회수하면, 회원이 그 쿠폰으로 산 자료를 환불할 때 `market_refund_allocate` 가 원천이 active 라 **자동 복구·재지급** 해서 회수한 크레딧이 되살아난다.
- **결정**: 쿠폰 전용 회수 함수 `revoke_coupon_credits` 가 대상 수령 건마다
  1. 쿠폰 원천 S 와 자손 D = `credit_source_reissued_descendants(S)` 를 모두 잠그고,
  2. 미만료 원천의 remaining 을 0 으로(회수량 = 그 remaining), 만료된 원천의 remaining 은 **그대로 둔다**(이미 만료 소멸로 보고되는 몫 — 0 으로 바꾸면 '만료 소멸' 줄이 줄어든다),
  3. **S 와 D 전부 status 를 `refunded`** 로 바꾼다(남은 몫이 0 이어도, 만료됐어도).
- **왜 `refunded` 인가**: 새 상태 `revoked` 를 CHECK 에 더하면 잔액 계산식(`status IN ('active','pending_refund')`)·차감·`refund_credits`·대표 정산 등 여러 함수에 파급된다. `refunded` 는 이미 모든 경로가 '쓸 수 없고 자동 복구하지 않는 원천'으로 다룬다.
  - `consume_credits`·잔액 계산: active 만 → 제외.
  - `market_refund_allocate` 1차 루프: `status <> 'active'` → **`NEEDS_OWNER`**(자동 복구·재지급 안 함). 대표 정산(`settle_market_refund_by_owner`)은 `status='active'` 가 아닌 원천에 '복구'를 막는다(ITEMS_INVALID) — 남는 선택은 재지급·미회수뿐이고, 화면이 "회수된 쿠폰 크레딧" 이라고 알려 미회수를 권한다(7-2, 10절 R5).
  - `refund_credits`: active·pending_refund 가 아니면 건너뜀.
  - `member_withdrawal_facts`: 상태를 보지 않고 remaining>0 만 본다 → 미만료분은 0 이라 빠지고, 만료분은 지금처럼 '만료'로 잡힌다.
  - `report_credit_flow` 잔액 블록: active·pending_refund 만 → 제외. 만료 줄은 remaining(만료분 그대로)으로 계산 → 맞음.
- '이 원천이 회수됐다'는 뜻은 `coupon_redemptions.revoked_at` 과 `coupon_revocation_items` 에 남긴다. 표시 코드는 `coupon` 분류 + refunded 를 **"쿠폰 / 회수"** 로 보인다(충전 환불의 "/ 환불" 과 구분).
- **회수할 수 없는 것**: 이미 쓴 몫(자료를 샀음), 만료된 몫, 탈퇴로 소멸한 몫. 회수 결과에 "지급 N · 회수 M · 회수 못 함(사용·소멸 U·만료 E)" 를 남긴다.
- 기존 `revoke_admin_credits` 는 **고치지 않는다**(쿠폰 분류·재지급 원천을 계속 거부 — 쿠폰 원천을 엉뚱한 경로로 회수하지 못하게 하는 장치로 쓴다). 회원 상세 화면의 회수 버튼은 쿠폰 원천에 대해 "쿠폰 화면에서 회수" 링크로 바뀐다(7-2).

### 3-6. 쿠폰 받기의 실패는 RAISE 가 아니라 결과 값
- 무작위 대입 방어를 위해 실패를 기록해야 하는데, RAISE 하면 같은 거래의 실패 기록도 사라진다.
- 그래서 `redeem_coupon` 은 업무상 실패(번호 없음·사용됨·소진·중지·한도 초과 등)를 `{ok:false, code}` 로 **돌려주고 커밋**한다(실패 기록 1행). 내부 오류(제약 위반·잠금 시간 초과 등)만 RAISE.
- 관리자 함수들은 지금 관례대로 RAISE(예외 이름 → route 가 한글 안내로 바꿈).

### 3-7. '가져감(배포)' 기록 설계(D5 분석·제안)
**요구**: 관리자가 1회용 번호를 꺼내 갈 때 누가 가져갔는지 남기고, 같은 번호가 두 관리자에게 가지 않게 한다.

**제안(이 계획의 설계)**
1. **번호는 처음에 '미배포'(`available`)** 로 만들어진다. 목록 화면은 번호를 가림 표시(`••••-••••-AB3K`, 끝 4자리만)로 보인다. 원문은 아무 화면에도 보이지 않는다.
2. 관리자가 쿠폰 상세에서 **[번호 가져가기]** → 개수(1~`maxTakePerAction`)와 **받는 사람·용도 메모(필수)** 를 적고, 원하면 **담당(배정)** 을 고른다(지정 안 함 / 관리자 계정 선택 / 이름 직접 입력 — 아래 4-1).
3. DB 함수 `take_coupon_codes` 가 한 거래에서:
   - (직원이면) 행위자 하루 잠금 → 쿠폰 행 잠금 → 상태 확인(진행 중만) → (직원이면) **하루 내보내기 총량 검사**(1장 × 개수를 더해 `staffDailyTotalCredits` 이하 — 4-4, Q12) →
   - `SELECT id FROM coupon_codes WHERE coupon_id=? AND status='available' ORDER BY id LIMIT n FOR UPDATE SKIP LOCKED` 로 **아직 아무도 안 가져간 번호만** 고른다(다른 관리자가 동시에 잡은 행은 건너뜀 → 겹칠 수 없다).
   - 고른 수가 n 보다 적으면 **아무것도 바꾸지 않고** 거절(`COUPON_CODES_NOT_ENOUGH`, 남은 수 안내) — 일부만 주면 메모와 개수가 어긋난다.
   - `UPDATE … SET status='distributed', distributed_by=행위자, distributed_by_login=로그인 ID 스냅샷, distributed_at=now(), distribution_id=… WHERE id = ANY(고른 id) AND status='available'` — 바뀐 행 수가 n 이 아니면 RAISE(이중 안전).
   - 배포 기록(`coupon_distributions` 1행: 행위자·로그인 ID·메모·개수·시각·작업 기록 id·**담당 배정 값**) + `record_admin_audit('coupon_codes_take')` (amount = 1장 크레딧 × 개수 — 하루 총량 셈에 쓰임. 번호 원문은 넣지 않고 개수·쿠폰 이름·배포 id 만).
   - **번호 원문을 이 응답에서만** 돌려준다 → 화면은 대화상자에 번호 목록·[모두 복사]·[CSV 받기](브라우저에서 만듦, 서버에 저장하지 않음)를 보인다.
4. **누가 가져갔는지는 로그인 계정으로 자동 기록**(Q5). 이 값(`actor_id`·`actor_login`)은 어떤 함수도 고치지 않는다(사칭·오타 방지 — 책임 추적의 기준). 화면은 "담당(배정) · 가져간 계정(로그인 ID) · 시각 · 메모" 를 번호별로 보인다.
4-1. **담당(배정) — 2026-12-03 대표 답(Q5)**: 실행자 자동 기록과 **따로** 둔 '이 번호 묶음을 맡은 사람' 표시 칸이다.
   - 값은 셋 중 하나: 미지정 / **관리자 계정**(활성 관리자 — `is_admin IS TRUE AND withdrawn_at IS NULL`, owner·staff 모두, 쿠폰 권한은 묻지 않음. 로그인 ID 를 `profiles.email` 스냅샷으로 함께 저장 — 나중에 계정이 지워지거나 바뀌어도 그때 값이 남음) / **이름 직접 입력**(앞뒤 공백 제거 뒤 1~40자, 줄바꿈·제어 문자 금지, 입력 칸 안내 "이름·별칭만 적어 주세요 — 전화번호·계좌 같은 개인정보는 적지 마세요"). 계정과 이름을 동시에 넣을 수 없다(DB CHECK).
   - **가져가기 때** 지정(5-3 인자 `p_assignee_admin_id`·`p_assignee_name`, 둘 다 비면 미지정)하거나, **나중에 바꾼다**(5-3-1 `set_coupon_distribution_assignee`). 바꿀 수 있는 사람: 그 배포의 실행자 본인(지금도 `coupons.distribute` 가 있을 때)·`coupons.manage`·대표. 사유는 선택(0~500자). 매번 작업 기록 `coupon_distribution_assign`(전/후), 이전 값은 배정 이력 표 `coupon_distribution_assignments`(4-2 ④-2, 추가 전용)에 전·후 둘 다 남는다. 동시에 두 사람이 바꾸면 판 번호(`assignment_revision`) 대조로 뒤 사람이 거절된다.
   - 단위는 **배포(가져가기 1번) 단위**다 — 한 번에 가져간 번호 묶음 전체의 담당이 같다(번호 하나씩 따로 담당을 두려면 1개씩 가져가면 된다).
   - **배정은 권한을 주지 않는다(설계 판단과 근거)**: 번호 원문 다시 보기(`reveal_taken_coupon_codes`)는 지금처럼 **실행자 본인만**, 배포 취소는 실행자·`coupons.manage`·대표만, 직원 하루 내보내기 상한은 **실행자**에게 센다. 배정된 관리자 계정에 다시 보기를 주지 않는 이유:
     ① 원문을 볼 수 있는 사람이 배정 값에 따라 바뀌면, 실행자가 배정을 다른 관리자로 바꾸는 것만으로 그 사람에게 원문 열람을 넘길 수 있다 — 실행자도 이미 원문을 봤으므로 **같은 번호를 두 관리자가 알게 되는 길**이 생기고, 이는 '같은 번호 중복 배포 금지'(D5)와 '대표도 남의 번호 원문은 못 봄'(Q17)과 어긋난다. ② 배정 값은 이름(계정 없음)일 수도 있어 권한 규칙을 한 가지로 세울 수 없다. ③ 배정 관리자가 번호 원문이 필요하면 **자기 계정으로 직접 가져가는 것**이 정상 경로다 — 그러면 실행자 기록·하루 상한이 그 사람에게 정확히 남는다. ④ 배포 취소(폐기)를 배정 관리자에게 열어 주는 것은 안전 쪽이지만, 배정을 바꾸는 것만으로 취소 권한이 옮겨 다니는 것은 같은 이유로 두지 않는다 — 필요하면 `coupons.manage` 가 취소한다.
     그래서 배정은 '누구에게 맡겼다'를 사람에게 보이는 **기록·표시**이고, 책임 추적·권한·상한은 고칠 수 없는 실행자 기록으로 한다.
5. **이미 배포된 번호는 다른 관리자가 다시 가져갈 수 없다**: 고르는 조건이 `status='available'` 이고, 배포 취소된 번호는 `available` 로 돌아가지 않는다(아래 6).
6. **배포 취소 = 그 번호 폐기(`void`)**: 가져갔지만 아직 안 쓴 번호를 취소하면 `void` 가 되어 **다시 쓸 수도, 다시 배포할 수도 없다.** 이유: 번호 글자가 이미 누군가에게 보였으므로 풀에 되돌리면 두 사람이 같은 번호를 갖게 될 수 있다(중복 배포 금지 요구와 충돌). 취소할 수 있는 사람: 가져간 본인(`coupons.distribute`), 남의 번호는 `coupons.manage` 또는 대표(4-5 표). 사유 필수, 작업 기록.
7. **재배포** = 새 번호를 가져가기. 남은 미배포 번호가 없으면 `coupons.manage` 가 번호를 더 만든다(총량 상한 안 — 폐기 번호는 총량에서 빠진다, 5-2).
8. **다시 보기**: **가져간 본인만**(대표 포함 — 대표도 자기가 가져간 번호만, Q17. 담당으로 배정된 관리자도 아님 — 4-1) 자기가 가져간(아직 안 쓴) 번호 원문을 다시 볼 수 있다(`reveal_taken_coupon_codes`, 매번 작업 기록 `coupon_codes_reveal`). 다른 관리자가 가져간 번호는 누구도 원문을 볼 수 없다 — 보고 다시 건네면 기록 없이 같은 번호가 두 사람에게 가기 때문이다. 필요 없어진 남의 번호는 manage·대표가 배포 취소(폐기)한다.
   - 가져가기를 **같은 멱등 키로 다시 보내면**(응답을 못 받은 재시도) 번호 원문을 돌려주지 않고 `{already:true, distribution_id, count}` 만 준다. 화면은 곧바로 '내 번호 다시 보기'(그 `distribution_id`)를 불러 번호를 보이므로, 원문이 다시 나갈 때는 언제나 `coupon_codes_reveal` 작업 기록이 남는다(5-3 2).
9. **미배포 번호가 입력되면 → 거절**(`COUPON_CODE_INVALID`, 회원에게는 "사용할 수 없는 번호" — 없는 번호와 같은 문구), 실패 횟수에 포함, 실패 기록에 `coupon_id`·`reason='not_distributed'` 를 남기고 쿠폰 상세에 **"미배포 번호 입력 시도 N건"** 을 경고로 보인다.
   - 근거: 미배포 번호는 정상 경로로는 회원이 알 수 없다(원문이 어디에도 보이지 않음). 입력됐다면 DB·화면 유출이나 대입이다. 받아 주면 "누가 가져갔는지" 기록이 없는 사용이 생겨 D5 가 무너진다.
   - 폐기(`void`) 번호도 같은 문구로 거절한다.

**다른 방법과 비교(택하지 않음)**
| 방법 | 문제 |
|---|---|
| 번호를 만들 때 바로 전부 보여 주고, 관리자가 손으로 '누구에게 줬다' 적기 | 같은 번호를 두 사람이 적을 수 있다. 원문이 생성 화면에 다 보여 유출면이 크다. |
| 배포 취소하면 미배포로 되돌리기 | 이미 글자가 보인 번호가 다른 관리자에게 다시 가서 두 사람이 같은 번호를 가진다. |
| 미배포 번호도 받아 주기(경고만) | 가져감 기록 없는 사용이 생긴다. 유출 번호가 그대로 쓰인다. |
| 이름 칸을 손으로 받아 **실행자 기록으로** 쓰기 | 남이 남의 이름으로 적을 수 있다. 로그인 계정이 더 확실하다. (2026-12-03 대표 답으로 이름 입력은 **담당(배정) 표시 칸**으로만 넣었다 — 실행자 기록은 로그인 계정 그대로, 4-1) |
| 배정된 관리자에게도 번호 다시 보기·배포 취소 권한 주기 | 배정을 바꾸는 것만으로 원문 열람이 다른 관리자에게 넘어가 같은 번호를 두 사람이 알게 된다(D5·Q17). 4-1 근거 |

### 3-8. 1회용 번호 상태 흐름
```
available(미배포) ──가져가기──▶ distributed(배포됨) ──회원 입력──▶ redeemed(사용됨)
      │                              │
      └──(쿠폰 종료 시 그대로, 입력 거절)   └──배포 취소──▶ void(폐기)
공용 번호: status='shared' (배포 개념 없음, 사용 수는 쿠폰 행 카운터)
```
- 상태 전이는 **조건부 UPDATE**(`WHERE status = 이전 상태`)로만 하고, 번호 표의 BEFORE UPDATE 트리거가 허용된 전이(available→distributed, distributed→redeemed, distributed→void)만 받는다. 번호 글자·쿠폰 id 는 바꿀 수 없다.

### 3-9. 번호 형식과 무작위 대입 방어
- 글자: 헷갈리는 글자(0·O·1·I·L·U)를 뺀 **30자** `23456789ABCDEFGHJKMNPQRSTVWXYZ`. 12자 → 30¹² ≈ 5.3×10¹⁷ (약 59비트). 표시는 `XXXX-XXXX-XXXX`.
- 만들기: DB 안 `pgcrypto.gen_random_bytes`(운영에 pgcrypto 1.3 있음)로 바이트를 뽑아 **거부 표집**(240 이상 버림, 240 = 30×8)으로 치우침 없이 고른다. 공용·1회용 번호 모두 같은 표 `coupon_codes` 에 `UNIQUE(code)` — 충돌하면 다시 뽑는다(최대 횟수 넘으면 `COUPON_CODE_GENERATION_FAILED`).
- 입력 정규화(DB·코드 같은 규칙): 공백·하이픈 제거 → 대문자 → 길이 12, 글자 30자 안인지 확인. 형식이 틀려도 실패 1회로 센다(대입 방어).
- 로그인 필수(route 가 세션 확인), 회원별 실패 제한(`failLimit` 번 / `failWindowMinutes` 분, 기본 5번/15분, 넘으면 창이 지날 때까지 `COUPON_RATE_LIMITED` — 이때는 번호를 아예 보지 않는다).
- 셈: 30¹² 공간에서 1회용 번호 500개 묶음 하나를 맞힐 확률은 시도 1번에 약 10⁻¹⁵. 회원 1명이 하루 최대 480번(5번/15분) → 다중 계정을 써도 실질 0. 공용 번호도 같은 길이.

---

## 4. DB 설계

### 4-1. 기존 표 DDL 1: 분류 CHECK 교체 + 설정 쓰기 막기 정책(마이그레이션 M1, 새벽에 짧게)
```sql
-- 사전 확인: 현재 정의가 정확히 5개 값인지(pg_get_constraintdef 대조), 'coupon' 행 0건, 정책 이름 2개 없음
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
SET LOCAL transaction_timeout = '10s';   -- 운영 PG 17.11 — 29번 관례
-- 잠금 순서 고정(8-1 '잠금 순서와 교착 분석'): 원천 → 설정. 결제 취소 process_payapp_cancellation 이 원천 → 설정 순서라 그쪽이 희생자가 되지 않게.
LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;
ALTER TABLE public.credit_sources DROP CONSTRAINT credit_sources_source_category_check;
ALTER TABLE public.credit_sources ADD CONSTRAINT credit_sources_source_category_check
  CHECK (source_category = ANY (ARRAY['plan_purchase','admin_grant','system_refund','bonus','legacy_unknown','coupon']));
-- [기존 표 DDL] system_settings 쓰기 막기 RESTRICTIVE 정책 2개(키 행은 M2 가 넣는다 — 정책을 먼저 두어 키가 생기는 순간부터 막힌다)
CREATE POLICY system_settings_coupon_policy_no_client_write ON public.system_settings AS RESTRICTIVE FOR UPDATE … USING (key <> 'coupon_policy');
CREATE POLICY system_settings_coupon_content_no_client_write ON public.system_settings AS RESTRICTIVE FOR UPDATE … USING (key <> 'coupon_content');
-- (정확한 대상 역할·WITH CHECK 는 기존 12개 정책 정의를 그대로 본뜬다 — 구현 때 pg_policies 로 확인)
```
- DROP 은 `credit_sources` 에, CREATE POLICY 는 `system_settings` 에 **ACCESS EXCLUSIVE** 를 걸고 거래 끝까지 쥔다. 잠긴 동안 원장 읽기·쓰기(잔액 조회·구매·결제 반영)와 **로그인 회원 누구나 하는 설정 읽기·결제 함수의 `point_charge_policy` 읽기**가 모두 기다린다. 그래서 **이 파일은 두 LOCK 과 이 세 문장만** 하고, 23번 관례대로 **새벽(결제가 한가한 시간)에 짧게** 돈다. 함수 만들기 같은 긴 일과 섞지 않는다.
- 잠금 시간의 근거는 행 수(운영 `credit_sources` **46건** — admin_grant 14, plan_purchase 15, system_refund 17)와 시간 제한이다. 이미 ACCESS EXCLUSIVE 를 쥔 거래라 `NOT VALID` → `VALIDATE` 로 나눠도 이득이 없어 한 문장으로 바로 ADD 한다(46행 검사는 밀리초).
- `lock_timeout 2s` — 차감·결제가 잡고 있으면 기다리지 않고 실패한다(다시 돌리면 된다). `transaction_timeout 10s` 로 사고가 나도 10초 안에 풀린다.
- 값·정책 추가만이라 옛 코드·옛 함수 모두 영향 없음.

### 4-2. 새 표(마이그레이션 M2)
모든 새 표(**9개**: coupons, coupon_codes, coupon_code_batches, coupon_distributions, coupon_distribution_assignments, coupon_redemptions, coupon_revocations, coupon_revocation_items, coupon_redeem_attempts): `ENABLE ROW LEVEL SECURITY`, 정책 없음, `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role`. 관리자 목록 화면이 서비스 키로 읽어야 하는 표만 `GRANT SELECT … TO service_role`(쓰기는 함수만). **번호 표 `coupon_codes` 는 서비스 키도 못 읽는다**(함수로만). `coupon_redeem_attempts` 의 bigserial **시퀀스도** `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role`(운영 기본 권한 `pg_default_acl` 이 public 시퀀스에 anon·authenticated `rwU` 를 주므로).
**M2 안에서 기존 표에 FK 를 걸지 않는다**: `profiles`·`credit_sources` 를 참조하는 FK 를 만들면 참조되는 표에 SHARE ROW EXCLUSIVE 잠금이 걸려 M2 거래 내내 크레딧 쓰기(차감·결제 반영·자료 환불)가 멈춘다. 그래서 그 FK 2개는 새벽 파일 M4 에서 `ALTER TABLE … ADD CONSTRAINT` 로 붙인다(8-1). 새 표끼리의 FK 는 M2 에서 만든다.

**① `coupons` — 쿠폰 1개** (service_role SELECT 허용)
| 열 | 형 | 제약·뜻 |
|---|---|---|
| id | uuid PK default gen_random_uuid() | |
| kind | text NOT NULL | CHECK IN ('shared','single_use') |
| name | text NOT NULL | 1~60자, 회원에게 보임(Q11) |
| credits_per_redemption | integer NOT NULL | CHECK > 0 (상한은 함수가 설정값으로) |
| max_redemptions | integer NOT NULL | 공용: N명. 1회용: 폐기 아닌 번호 수(번호 생성·폐기 때 함수가 맞춤). CHECK ≥ 0 |
| validity_days | integer NOT NULL | CHECK BETWEEN 1 AND 300 (3-2) |
| one_per_member | boolean NOT NULL default true | CHECK (kind='single_use' OR one_per_member) — 공용은 항상 true. false 는 대표만 만들 수 있다(함수, Q4·Q12) |
| redeem_starts_at | timestamptz NOT NULL default now() | |
| redeem_ends_at | timestamptz NULL | CHECK (NULL 또는 > starts_at) |
| status | text NOT NULL default 'active' | CHECK IN ('active','paused','ended') — ended 는 되돌릴 수 없음(함수) |
| redeemed_count | integer NOT NULL default 0 | CHECK `redeemed_count >= 0` 와 `redeemed_count <= max_redemptions`(폐기는 배포됐지만 안 쓴 번호만 대상이라 max 가 사용 수 아래로 내려가지 않는다) |
| redeemed_credits | bigint NOT NULL default 0 | |
| revoked_credits | bigint NOT NULL default 0 | |
| created_by | uuid NOT NULL | 행위자(FK 없음 — 작업 기록과 같은 방식) |
| created_by_login | text NOT NULL | 로그인 ID 스냅샷 |
| create_operation_key | text NOT NULL UNIQUE | 만들기 멱등 키 |
| status_changed_at / status_changed_by / status_reason | | 마지막 중지·재개·종료 |
| created_at / updated_at | timestamptz | |
- CHECK `credits_per_redemption::bigint * max_redemptions <= 2000000000`(정수 넘침 방지 — 실제 상한은 설정값).

**② `coupon_codes` — 번호** (service_role 도 REVOKE ALL)
| 열 | 형 | 제약·뜻 |
|---|---|---|
| id | uuid PK | |
| coupon_id | uuid NOT NULL FK → coupons ON DELETE RESTRICT | |
| code | text NOT NULL **UNIQUE** | 정규화된 12자. CHECK `code ~ '^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$'` |
| code_hint | text NOT NULL | 끝 4자리(가림 표시용) |
| status | text NOT NULL | CHECK IN ('shared','available','distributed','redeemed','void') |
| batch_id | uuid NULL FK → coupon_code_batches | 1회용만 |
| distribution_id | uuid NULL FK → coupon_distributions | |
| distributed_by / distributed_by_login / distributed_at | | 배포 시 채움(`distributed_by` 는 FK 없음 — 작업 기록 방식) |
| redeemed_at / redemption_id | | 사용 시 채움(1회용). `redemption_id` FK → coupon_redemptions 는 두 표가 서로를 참조하므로 coupon_redemptions 를 만든 뒤 `ALTER TABLE … ADD CONSTRAINT` 로 붙인다 |
| voided_at / voided_by / void_reason | | 폐기 시(`voided_by` FK 없음) |
| created_at | | |
- CHECK 묶음: `status='shared'` ⇔ 배포·사용·폐기 열 모두 NULL; `status IN ('distributed','redeemed','void')` ⇒ 배포 열 NOT NULL(폐기는 배포된 것만 — 3-7 6); `status='redeemed'` ⇒ redeemed_at·redemption_id NOT NULL; `status='void'` ⇒ voided_* NOT NULL.
- 인덱스: UNIQUE(code), (coupon_id, status), 부분 UNIQUE(coupon_id) WHERE status='shared'(공용 쿠폰은 번호 1개).
- 트리거 `guard_coupon_code_mutation` BEFORE UPDATE OR DELETE: code·coupon_id·batch_id 변경 금지, 허용 전이만, DELETE 금지(`COUPON_CODE_APPEND_ONLY`).

**③ `coupon_code_batches` — 1회용 번호 생성 묶음** (service_role SELECT)
id, coupon_id FK, count CHECK > 0, created_by, created_by_login, operation_key UNIQUE, created_at. (몇 번에 걸쳐 몇 개를 만들었는지)

**④ `coupon_distributions` — 가져감 기록(담당 배정 열만 바꿀 수 있음)** (service_role SELECT)
| 열 | 형 | 제약·뜻 |
|---|---|---|
| id | uuid PK | |
| coupon_id | uuid NOT NULL FK → coupons | |
| actor_id / actor_login | uuid NOT NULL(FK 없음) / text NOT NULL | **실행자 — 고칠 수 없음**(트리거) |
| count | integer NOT NULL | CHECK > 0 |
| note | text NOT NULL | 1~200자 |
| operation_key | text NOT NULL UNIQUE | 가져가기 멱등 키 |
| audit_id | uuid | 가져가기 작업 기록 id |
| created_at | timestamptz NOT NULL | |
| assignee_admin_id | uuid NULL(FK 없음 — 작업 기록 방식) | 담당 관리자 계정(3-7 4-1) |
| assignee_admin_login | text NULL | 담당 계정 로그인 ID 스냅샷(`profiles.email`) |
| assignee_name | text NULL | 담당 이름 직접 입력. CHECK `assignee_name IS NULL OR (char_length(assignee_name) BETWEEN 1 AND 40 AND assignee_name = btrim(assignee_name) AND assignee_name !~ '[[:cntrl:]]')` |
| assignment_revision | integer NOT NULL default 0 | 배정 판 번호(바꿀 때마다 +1, 동시 변경 방지). CHECK ≥ 0 |
| assignment_changed_at / assignment_changed_by | timestamptz NULL / uuid NULL(FK 없음) | 마지막 배정 변경(가져가기 때 지정은 NULL — 그 값은 `created_at`·`actor_id`) |
- CHECK: `(assignee_admin_id IS NULL) = (assignee_admin_login IS NULL)`; `NOT (assignee_admin_id IS NOT NULL AND assignee_name IS NOT NULL)`(계정과 이름 중 하나만); `(assignment_revision = 0) = (assignment_changed_at IS NULL)`, `(assignment_changed_at IS NULL) = (assignment_changed_by IS NULL)`.
- 트리거 `guard_coupon_distribution_mutation` BEFORE UPDATE OR DELETE: DELETE 금지. UPDATE 는 **배정 열**(`assignee_*`·`assignment_*`)만 바뀌고 나머지 열(실행자·개수·메모·멱등 키·작업 기록 id·시각)이 모두 같으며 `NEW.assignment_revision = OLD.assignment_revision + 1` 일 때만 통과(`COUPON_DISTRIBUTION_APPEND_ONLY`). 쓰는 길은 5-3-1 함수 하나뿐(표에 클라이언트 쓰기 권한 없음).
- 인덱스: (coupon_id, created_at), (assignee_admin_id) WHERE NOT NULL(담당 거르기).
(배포 취소는 이 표를 고치지 않고 번호 행의 `void` + 작업 기록으로 남는다.)

**④-2 `coupon_distribution_assignments` — 담당 배정 변경 이력(추가 전용)** (service_role SELECT)
id uuid PK, distribution_id uuid NOT NULL FK → coupon_distributions, revision integer NOT NULL(바뀐 뒤 판 번호 — UNIQUE(distribution_id, revision)), before_admin_id·before_admin_login·before_name, after_admin_id·after_admin_login·after_name(④ 와 같은 '하나만' CHECK 를 before·after 각각), actor_id uuid NOT NULL(FK 없음)·actor_login text NOT NULL, reason text NULL(≤ 500자), audit_id uuid NOT NULL, created_at. 트리거로 UPDATE/DELETE 금지. **바꿀 때마다 1행**(가져가기 때 처음 지정한 값은 ④ 의 열과 `coupon_codes_take` 작업 기록에 있고, 첫 변경 행의 before 로도 남는다 — 이전 값이 사라지지 않음).

**⑤ `coupon_redemptions` — 사용(수령) 기록** (service_role SELECT)
| 열 | 형 | 제약·뜻 |
|---|---|---|
| id | uuid PK | |
| coupon_id | uuid NOT NULL FK → coupons RESTRICT | |
| coupon_code_id | uuid NOT NULL FK → coupon_codes RESTRICT | |
| code_hint | text NOT NULL | 지급 때 번호 끝 4자리 스냅샷(공용·1회용 모두) — 사용 기록 화면이 번호 표를 못 읽어도 어느 번호인지 보이게 |
| distribution_id | uuid NULL FK → coupon_distributions | 지급 때 번호 행의 배포 id 스냅샷(1회용만, 공용 NULL) — 사용 기록이 배포 기록(가져간 로그인 ID·메모)과 이어진다(D4·D5) |
| user_id | uuid NULL **FK → profiles ON DELETE SET NULL**(M4 에서 붙임) | 완전 삭제 경로(profiles DELETE) 대비. 익명화 경로는 profiles 를 UPDATE 하므로 그대로 남는다 |
| credit_source_id | uuid NULL **FK → credit_sources ON DELETE SET NULL**(M4 에서 붙임) | 비결제 익명화의 원천 DELETE·완전 삭제의 CASCADE 대비(RESTRICT 면 탈퇴 실패) |
| credits | integer NOT NULL CHECK > 0 | |
| expires_at | timestamptz NOT NULL | 지급 원천 만료(3-2) |
| enforce_once | boolean NOT NULL | 쿠폰의 one_per_member 복사(부분 UNIQUE 용) |
| request_key | uuid NOT NULL | 회원 요청 멱등 키 |
| redeemed_at | timestamptz NOT NULL default now() | |
| revoked_at / revocation_id / revoked_credits | | 회수 시 |
- 인덱스: **부분 UNIQUE(coupon_id, user_id) WHERE enforce_once AND user_id IS NOT NULL**(같은 회원 중복 수령 최종 방어), UNIQUE(user_id, request_key) WHERE user_id IS NOT NULL, UNIQUE(credit_source_id) WHERE NOT NULL, 일반 인덱스 (coupon_code_id)·(coupon_id, redeemed_at).
  - 1회용 번호 1개 = 수령 1건은 번호 행의 상태 전이(`distributed → redeemed`, 조건부 UPDATE + 트리거)와 `coupon_codes.redemption_id` 로 지킨다. 공용 번호는 한 번호에 수령이 여러 건이라 `coupon_code_id` 에 UNIQUE 를 걸 수 없다.
- 트리거: DELETE 금지, UPDATE 는 회수 열(revoked_*)과 FK SET NULL(`user_id`·`credit_source_id` 가 값 → NULL 로만 바뀌는 경우)만 허용. FK 의 SET NULL 동작도 이 BEFORE UPDATE 트리거를 거치므로 그 경우를 반드시 통과시킨다(리허설 d (8)(9)).
- **탈퇴 후**: 행은 남는다(쿠폰 사용 수 정합 — 사용 수가 줄면 한도가 다시 열린다). 회원 식별은 user_id 하나뿐이고 이메일 스냅샷을 따로 저장하지 않는다(개인정보 최소화).
  - 익명화(`anonymize_member`): profiles 는 UPDATE 로 남으므로 **user_id 는 익명화된 프로필을 계속 가리킨다**. 비결제 경로면 원천이 DELETE 되어 `credit_source_id` 만 NULL.
  - 완전 삭제(`fullDeleteMember`): profiles DELETE → `user_id` NULL, 원천 CASCADE → `credit_source_id` NULL.

**⑥ `coupon_revocations`·`coupon_revocation_items` — 회수 작업** (service_role SELECT, 추가 전용)
- revocations: id, coupon_id FK, scope CHECK IN ('coupon','redemption'), redemption_id NULL FK → coupon_redemptions, actor_id(FK 없음), actor_login, reason(1~500), operation_key UNIQUE, total_redemptions, revoked_credits, **unrecoverable_credits**(사용·소멸 — 회수 못 한 몫, 5-8 ⑥), expired_credits, audit_id, created_at.
- items: revocation_id FK → coupon_revocations, redemption_id FK → coupon_redemptions, **source_id uuid NOT NULL — FK 없음(원천 id 스냅샷)**, source_role CHECK IN ('coupon','reissued'), was_expired, revoked_credits, remaining_after, PRIMARY KEY(revocation_id, source_id).
  - source_id 에 FK 를 두지 않는 이유: 탈퇴(비결제 익명화의 원천 DELETE·완전 삭제의 CASCADE) 때 RESTRICT/NO ACTION 이면 탈퇴가 실패하고, CASCADE 면 추가 전용 트리거가 DELETE 를 막아 실패하고, PK 열이라 SET NULL 도 쓸 수 없다. 회수 당시 어느 원천에서 얼마를 회수했는지의 기록이라 원천이 지워진 뒤에도 값만 남으면 된다.

**⑦ `coupon_redeem_attempts` — 회원 입력 기록(실패·제한, 추가 전용)** (service_role SELECT)
id bigserial, user_id uuid NOT NULL(FK 없음 — 탈퇴 회원 행의 정리·보관은 13번 보관 정책 작업으로 넘긴다, 1-3), created_at, result_code text NOT NULL, reason text NOT NULL CHECK IN ('format','not_found','not_distributed','void','used','paused','ended','not_started','expired_period','exhausted','already_other_code','rate_limited'), coupon_id uuid NULL(FK 없음), counted boolean NOT NULL. 인덱스 (user_id, created_at), (coupon_id, created_at) WHERE coupon_id IS NOT NULL. **입력한 글자는 저장하지 않는다**(남의 번호일 수 있음). 기록하지 않는 결과: `COUPON_DISABLED`·`COUPON_MEMBER_NOT_ELIGIBLE`·`COUPON_REQUEST_CONFLICT`·**자기가 이미 받은 그 번호를 다시 넣은** `COUPON_ALREADY_REDEEMED`(공용 번호·1회용 번호 모두 — 5-6 9).
- **reason 별 `counted`(실패 횟수 제한에 세는지) — CHECK 로 고정**(`counted = reason IN ('format','not_found','not_distributed','void','used','already_other_code')`):
| reason | counted | 이유 |
|---|---|---|
| format·not_found | 참 | 무작위 대입의 거의 전부 |
| not_distributed·void | 참 | 정상 경로로는 알 수 없는 번호(3-7 9) |
| used | 참 | **남이** 쓴 1회용 번호(자기 번호 재입력은 기록 안 함) — 유출 번호 돌려 보기 |
| already_other_code | 참 | 이미 받은 회원이 같은 쿠폰의 다른 번호로 유효 여부를 확인하는 통로(5-6 9) |
| paused·ended·not_started·expired_period·exhausted | **거짓** | 번호 자체는 유효해 대입으로 얻는 정보가 없다. 세면 중지·소진된 공용 쿠폰을 몇 번 넣어 본 정상 회원이 15분 동안 막힌다 |
| rate_limited | 거짓 | 이미 막힌 상태의 기록 |

**⑧ FK 정책 표(새 표의 uuid 참조 열 전부 — 계약 시험이 이 표와 대조)**
| 열 | 참조 | 규칙 | 이유 |
|---|---|---|---|
| coupon_redemptions.credit_source_id | credit_sources | FK ON DELETE SET NULL (M4, 먼저) | 비결제 익명화·완전 삭제의 원천 삭제 |
| coupon_redemptions.user_id | profiles | FK ON DELETE SET NULL (M4, 나중 — 잠금 순서 8-1) | 완전 삭제 때 행을 남기고 회원만 끊는다 |
| coupon_revocation_items.source_id | (credit_sources) | **FK 없음** — 스냅샷 | 위 ⑥ |
| coupon_redeem_attempts.user_id / coupon_id | (profiles / coupons) | FK 없음 | 기록 표 — 탈퇴·쿠폰과 무관하게 남김 |
| coupons.created_by·status_changed_by, coupon_code_batches.created_by, coupon_codes.distributed_by·voided_by, coupon_distributions.actor_id·**assignee_admin_id·assignment_changed_by**, **coupon_distribution_assignments.before_admin_id·after_admin_id·actor_id**, coupon_revocations.actor_id | (profiles — 관리자) | FK 없음 | 작업 기록(`admin_audit_log`)과 같은 방식 — 관리자 계정 삭제와 무관(배정 계정이 지워져도 로그인 ID 스냅샷이 남는다) |
| 그 밖의 coupon_* → coupon_* | 새 표끼리 | FK RESTRICT(기본) | 새 표는 지우지 않는다(추가 전용·DELETE 금지) |
- **`profiles`·`credit_sources` 를 참조하는 새 FK 는 위 두 개(SET NULL)뿐**이어야 한다(계약 시험 ⑧, 9절 단계 1).
- 만드는 순서(M2): coupons → coupon_code_batches → coupon_distributions → coupon_distribution_assignments → coupon_codes(redemption_id FK 없이) → coupon_redemptions → `ALTER TABLE coupon_codes ADD CONSTRAINT … FOREIGN KEY (redemption_id) REFERENCES coupon_redemptions` → coupon_revocations → `ALTER TABLE coupon_redemptions ADD CONSTRAINT … (revocation_id) REFERENCES coupon_revocations` → coupon_revocation_items → coupon_redeem_attempts. 되돌리기는 서로 참조하는 FK 2개를 먼저 DROP CONSTRAINT 한 뒤 역순으로 DROP TABLE(8-3).

### 4-3. 권한·RLS 요약
| 표 | RLS | anon/authenticated | service_role | 쓰기 |
|---|---|---|---|---|
| coupons, coupon_code_batches, coupon_distributions, coupon_distribution_assignments, coupon_redemptions, coupon_revocations(+items), coupon_redeem_attempts | 켬, 정책 없음 | 없음 | SELECT 만 | SECURITY DEFINER 함수만 |
| coupon_codes | 켬, 정책 없음 | 없음 | **없음** | 함수만(읽기도 함수만) |
- 회원은 자기 쿠폰 원천을 지금처럼 `credit_sources`(본인 SELECT 정책)로 본다. 쿠폰 표는 회원이 직접 읽지 않는다.

### 4-4. 설정값(`system_settings`, 마이그레이션이 INSERT)
- 두 키 모두 키별 RESTRICTIVE 정책 `system_settings_<key>_no_client_write`(UPDATE, `key <> '<key>'`) — 기존 12개와 같은 방식. 정책은 **M1(새벽 파일)** 에서 키 행보다 먼저 만든다(4-1). 키 행 INSERT(M2)는 `system_settings` 에 ROW EXCLUSIVE 만 걸어 읽기를 막지 않는다. **비밀값은 넣지 않는다**(모든 회원이 읽음).

**`coupon_policy`** (대표 또는 `coupons.limits.manage` 를 받은 관리자가 바꿈 — `set_coupon_policy`, Q7 확정. 직원이 바꾸면 대표 알림 — 5-9)
```json
{
  "version": 1,
  "redeemEnabled": false,
  "maxCreditsPerRedemption": 10000,
  "maxTotalCreditsPerCoupon": 1000000,
  "staffDailyTotalCredits": 50000,
  "maxCodesPerBatch": 500,
  "maxTakePerAction": 100,
  "defaultValidityDays": 30,
  "maxValidityDays": 90,
  "failLimit": 5,
  "failWindowMinutes": 15,
  "revokeBatchSize": 500
}
```
- 검사(설정 함수·각 사용 함수 공통 `coupon_policy_value()`): 모두 양의 정수, `defaultValidityDays ≤ maxValidityDays ≤ 300`, **`maxValidityDays + COALESCE(point_charge_refund_days(), 7) + 1 < 365`**(3-2 3-1), `maxCreditsPerRedemption ≤ maxTotalCreditsPerCoupon ≤ 100000000`, `maxCodesPerBatch ≤ 5000`, `failWindowMinutes ≤ 1440`, `revokeBatchSize ≤ 2000`(5-8 — 서비스 키 RPC 8초 제한). 값이 틀리거나 없으면 **내보내는 함수**(만들기·번호 추가·가져가기는 `COUPON_POLICY_INVALID` RAISE, 받기는 결과 `COUPON_DISABLED` — 세지 않음)가 멈춘다(안전 쪽).
- **유출 대응 도구는 이 검사에 묶지 않는다**: 대표가 충전 환불 일수를 늘려 불변식이 깨져도 중지·회수는 돌아야 한다. `set_coupon_status` 는 설정을 읽지 않는다. `revoke_coupon_credits` 는 `coupon_revoke_batch_size()`(STABLE, postgres 전용 내부 도우미 — `coupon_policy.revokeBatchSize` 만 읽어 1~2000 정수인지 확인, 아니면 `COUPON_POLICY_INVALID`)를 쓴다. `set_coupon_policy` 는 새 값 전체를 검사하므로 `revokeBatchSize` 가 따로 깨질 길은 없다. 읽기 함수(5-10)·배포 취소·다시 보기도 설정을 읽지 않는다. 계약 시험 ⑮ 가 `set_coupon_status`·`revoke_coupon_credits`·5-10 읽기 함수 원문에 `coupon_policy_value(` 가 없는지 확인한다.
- **`redeemEnabled` 처음 값 false**: 적용 직후 회원이 쓰지 못한다. 대표가 확인 후 켠다. 유출·사고 때 전체 즉시 중지 스위치로도 쓴다. 이 키도 `coupon_policy` 안이라 `coupons.limits.manage` 직원이 바꿀 수 있다(끄기는 유출 대응에 도움 — 켜기·끄기 모두 대표 알림이 간다, 5-9). 출시 전 켜기는 대표가 하는 것으로 운영 안내에 적는다.
- **바꾸는 사람(Q7 확정)**: 대표, 또는 대표가 `coupons.limits.manage`(requires `['members.view','coupons.view']`)를 준 직원. 판정은 `coupon_actor_allowed(p_actor,'coupons.limits.manage')`(대표는 참, 직원은 권한과 requires 가 모두 있고 탈퇴하지 않은 관리자). 선례 `set_admin_credit_grant_limits`(운영 9726af99…, 2026-12-03 조회 — 대표, 또는 `credits.limits.manage`·`credits.view` 를 모두 가진 staff, `FOR UPDATE` 뒤 UPDATE, 작업 기록 `credit_grant_limits_update` before/after)와 같은 꼴이고, 쿠폰 쪽은 ① 탈퇴 관리자 거부(`withdrawn_at IS NULL` — 선례에는 없음) ② 판 번호 대조 ③ 사유 필수 ④ **직원 변경 시 대표 알림**을 더한다.
- **직원 하루 내보내기 총량**(Q12): 그 직원의 KST 오늘 작업 기록 중 **(가) `coupon_create` 이고 `details->>'kind'='shared'`** 인 행의 amount(= 1장 × N명) **+ (나) `coupon_codes_take`** 행의 amount(= 1장 × 가져간 개수) 합 + 이번 ≤ `staffDailyTotalCredits`(기본 50,000 = 기존 직원 하루 지급 한도). 대표는 적용 안 함. 1회용 쿠폰 만들기·번호 추가(`coupon_create` kind single_use·`coupon_codes_generate`)는 **세지 않는다** — 그 번호는 가져가기 전에는 아무도 쓸 수 없고, 가져갈 때 (나)로 센다(같은 직원이 만들고 가져가도 한 번만 센다). 셈은 `create_coupon`(공용)·`take_coupon_codes` 가 같은 행위자 잠금(5-0 advisory 분류 `30002`) 아래에서 한다(C12). 배포 취소(폐기)한 번호도 빼지 않는다(이미 글자가 보였다). 기존 관리자 지급 한도(`credit_grant`)와는 따로 센다 — 합치면 한 계정 하루 최대 100,000(Q12). '오늘'은 기존 `grant_admin_credits`(85~99행)와 같이 **KST 0시 경계**로 나누므로 23:59 와 00:01 에 연달아 상한만큼 내보낼 수 있다(기존 지급 한도와 같은 성질 — R4).
- 직원은 `one_per_member=false` 쿠폰을 만들 수 없다(5-1 — 대표만의 기능으로 단순하게 둔다). 직원이 가져가는 번호는 쿠폰 종류와 무관하게 (나)로 세므로, 대표가 만든 `one_per_member=false` 쿠폰에서 직원이 가져가더라도 한 계정에 넘길 수 있는 양은 하루 총량을 넘지 못한다.

**`coupon_content`** (회원 화면 문구 초안 — `coupons.manage` 가 관리자 화면에서 고침, 판 번호로 동시 저장 방지)
7-4 의 초안 전부. 구조: `{ "revision": 1, "member": {...}, "errors": {...}, "ledger": {...}, "admin": {...} }`(`admin` 은 6-6 탈퇴 회원 현금 정산 양식 안내 문구). 저장 함수가 키 목록·글자 수·자리표시(`{쿠폰이름}`·`{크레딧}`·`{만료일}`·`{분}`)를 검사한다.

### 4-5. 관리자 권한 이름(마이그레이션 M2 안에서 `replace_admin_permission_grants` 재정의)
| 권한 | 이름(화면) | requires | 할 수 있는 일 |
|---|---|---|---|
| `coupons.view` | 쿠폰 보기 | `['members.view']` | 쿠폰 목록·상세·사용 기록(회원 이메일 — 열람 기록) |
| `coupons.distribute` | 쿠폰 번호 가져가기 | `['members.view','coupons.view']` | 1회용 번호 가져가기(직원 하루 상한 안, 담당 배정 지정 가능), 자기가 가져간 번호 다시 보기·배포 취소·담당 배정 변경 |
| `coupons.manage` | 쿠폰 발급·관리 | `['members.view','coupons.view']` | 만들기(회원당 1번 쿠폰만, 공용은 직원 하루 상한 안), 번호 생성, 중지·재개·종료, 회수, 남의 배포 취소, **남의 배포 담당 배정 변경**, 회원 문구 편집 |
| `coupons.limits.manage` | 쿠폰 상한 설정 변경(직원) | `['members.view','coupons.view']` | 쿠폰 상한·회원 입력 스위치(`coupon_policy`) 변경 — 바꾸면 작업 기록 전/후 + 대표 알림(Q7 확정, 2026-12-03). 기존 `credits.limits.manage`('크레딧 지급 기본 한도 변경(직원)', requires `['credits.view']`)와 같은 자리 |
- **requires 는 평평하게 나열한다**: 코드 `requiredPermissions`(`src/lib/admin-permissions.ts:77-79`)는 한 단계만 보고 전이되지 않는다(기존 `credits.grant` 도 `['members.view','credits.view']` 로 나열). distribute → view → members.view 처럼 겹쳐 두면, distribute+view 만 받은 직원이 route·DB 는 통과하고 `/admin/coupons` 페이지(coupons.view → members.view 확인)는 못 여는 어긋남이 생긴다. DB `coupon_actor_allowed` 도 같은 평평한 목록을 확인한다(5-0). CS 직원에게 members.view 가 필수가 되는 점은 Q15.

**누가 무엇을 할 수 있는지(DB 판정 = route 가드, 한 표)** — route 가드의 배열은 기존 관례대로 "이 중 하나라도"(`meetsAdminRequirement`), DB 는 `coupon_actor_allowed` 를 같은 조합으로 부른다.
| 일 | route 가드 | DB 판정 |
|---|---|---|
| 가져가기 | `coupons.distribute` | distribute 또는 대표(manage 만 있는 직원은 못 가져감 — 역할 분리). 직원은 하루 내보내기 총량 안에서만(4-4, `COUPON_STAFF_DAILY_LIMIT`) |
| 가져가기 때 담당 배정 지정 | (가져가기 route 와 같음) `coupons.distribute` | 가져가기와 같은 판정. 담당 계정은 활성 관리자여야 함(`COUPON_ASSIGNEE_INVALID`) — 담당 계정의 쿠폰 권한은 묻지 않음(표시용) |
| 담당 배정 변경 | `['coupons.distribute','coupons.manage']`(이 중 하나라도) | 그 배포의 `actor_id = 행위자` 이고 distribute 가 있음, 또는 manage, 또는 대표. 아니면 `COUPON_ASSIGNMENT_FORBIDDEN`. **배정된 관리자라는 것만으로는 바꿀 수 없음**(3-7 4-1) |
| 쿠폰 목록·상세·설정 **페이지** | `coupons.view`(세 페이지 모두) | — (설정 페이지의 상한 카드는 `coupons.limits.manage`(대표 포함)만 저장, 문구 카드는 manage 만 저장 — 화면은 읽기 전용으로 보이고 저장은 route·DB 가 다시 판정) |
| 내가 가져간 번호 배포 취소 | `['coupons.distribute','coupons.manage']` | 번호의 `distributed_by = 행위자` 이고 distribute 또는 manage |
| 남이 가져간 번호 배포 취소 | (같은 route) | manage 또는 대표. 아니면 `COUPON_CODE_NOT_YOURS` |
| 번호 다시 보기 | `coupons.distribute` | **자기가 가져간** 미사용 번호만 — 직원(manage 가 있어도)·대표·**담당으로 배정된 관리자** 모두 남의 번호 원문은 못 봄(유출면 최소화·중복 배포 방지, Q17·3-7 4-1) |
| 만들기·번호 추가·중지·회수·문구 | `coupons.manage` | manage 또는 대표. `one_per_member=false` 는 대표만 |
| 상한 설정(`coupon_policy`) | `coupons.limits.manage`(대표는 항상 통과 — 기존 `credits.limits.manage` route `src/app/api/admin/users/credits/limits/route.ts:17` 과 같은 가드) | 대표, 또는 `coupon_actor_allowed(p_actor,'coupons.limits.manage')`. 직원이면 대표 알림(5-9) |
- 함수 본문은 운영 정의(지문 `aa41cfbf523fc1a4f93aac37641476a9`, 2026-12-03 재조회 일치) **그대로 + 이름 4개만 추가**(`coupons.view`·`coupons.distribute`·`coupons.manage`·`coupons.limits.manage`). 운영 정의는 이름 목록을 `ARRAY[…]` 하드 목록으로 들고 있고(`credits.limits.manage` 도 그 안에 있음 — 2026-12-03 조회), 권한을 주는 행위자는 대표만(`admin_role = 'owner'` FOR SHARE), 자기 자신에게는 못 준다(`ADMIN_PERMISSION_SELF_NOT_ALLOWED`) — 그래서 직원이 `coupons.limits.manage` 를 스스로 얻을 길은 없다. 사전 검사로 지문 확인. 코드 `src/lib/admin-permissions.ts` 에 네 줄(`coupons.limits.manage` 는 `credits.limits.manage` 처럼 `limits: {}`). 계약 시험 `tests/admin-permission-grants-contract.test.mjs` 는 `:90` 의 최신 정의 파일 이름(`latest.name` — `20261228100000_market_download_period.sql` → 30번 M2 파일 이름), `:94` 의 더한 이름 목록(`permissionList(body)` 뒤 배열), `:95-98` 의 문자열 치환 대조(이름 4개가 더해진 줄)를 모두 새 정의에 맞춘다.
- 옛 코드는 새 이름을 모르지만 보내지도 않으므로 DB 먼저 적용해도 안전(권한 부여 화면은 코드 목록만 그림).
- `limits` 는 두지 않는다(하루 총량은 `coupon_policy.staffDailyTotalCredits` 하나로 — 단순화. 직원별 지급 한도와 다른 점은 Q14).

---

## 5. 함수 설계(마이그레이션 M2·M3)

### 5-0. 공통
- 모든 새 함수: `SECURITY DEFINER`(도우미 중 보고용은 INVOKER), `SET search_path = public, pg_temp`, `REVOKE ALL ON FUNCTION … FROM PUBLIC, anon, authenticated, service_role` → `GRANT EXECUTE … TO service_role`(도우미는 필요한 것만).
- **행위자 확인 `coupon_actor_allowed(p_actor uuid, p_permission text) RETURNS boolean`**: `profiles` 에서 `is_admin IS TRUE AND withdrawn_at IS NULL` 이고 owner 이거나, staff 이면서 `admin_permission_grants` 에 그 권한과 requires(위 표의 평평한 목록)가 모두 있을 때 true. 잠그지 않는다(선례 `member_suspension_actor_allowed`). 행위자 로그인 ID 스냅샷은 `profiles.email`(관리자 계정은 `<id>@admin.summersun.local`, 그대로 저장 — 화면에서 `extractAdminLoginId`).
- **도우미**
  - `coupon_normalize_code(text) RETURNS text` IMMUTABLE — 공백·하이픈 제거, 대문자, 형식 틀리면 NULL. 코드 `src/lib/coupon-code.ts` 와 같은 규칙(계약 시험이 같은 예시 표로 둘 다 확인).
  - `coupon_generate_code() RETURNS text` VOLATILE — 3-9 거부 표집. EXECUTE 는 postgres 만(내부용).
  - `coupon_policy_value() RETURNS jsonb` STABLE — 설정 읽기 + 검사, 틀리면 RAISE `COUPON_POLICY_INVALID`. 만들기·번호 추가·가져가기·받기만 부른다(4-4).
  - `coupon_revoke_batch_size() RETURNS integer` STABLE — `revokeBatchSize` 만 읽어 1~2000 확인(불변식 검사 없음). 회수만 부른다(4-4 — 유출 대응 도구가 설정 불변식에 묶이지 않게). EXECUTE 는 postgres 만(내부용).
  - `coupon_content_value() RETURNS jsonb` STABLE — 원장 설명 문구용.
  - (**M3 에 둔다** — 쓰는 곳이 M3 보고 함수와 화면뿐) `credit_source_origin_category(p_source_id uuid) RETURNS text` STABLE INVOKER — `market_refund_reissued_sources` 를 `source_id → original_source_id` 로 위로 최대 20단계 따라가 맨 위 원천의 `source_category`. 연결이 없으면 자기 분류. **끊긴 연결 규칙**: `original_source_id` 에는 FK 가 없어(운영 제약은 PK(source_id)·source_id FK·request_id FK 셋뿐 — 2026-12-02 조회) 위쪽 원천 행이 이미 지워졌을 수 있다(비결제 탈퇴 DELETE — 지금은 연결 행도 CASCADE 로 함께 지워져 실제로는 생기기 어렵다). 그때는 **마지막으로 찾은(존재하는) 원천의 분류**를 돌려준다. 시작 원천 자체가 없으면 NULL. 20단계를 넘으면 그때까지 찾은 맨 위 원천의 분류. EXECUTE: postgres·service_role(보고 함수가 INVOKER 로 service_role 에서 돈다).
  - (M3) `list_coupon_lineage_sources(p_user_id uuid) RETURNS TABLE(source_id uuid, coupon_id uuid)` STABLE INVOKER — 그 회원의 원천 중 `credit_source_origin_category(id)='coupon'` 인 것의 id 와, 재지급 연결을 위로 따라간 맨 위 쿠폰 원천으로 `coupon_redemptions.credit_source_id` 를 찾은 `coupon_id`(못 찾으면 NULL — 관리자 회원 상세의 '쿠폰 화면에서 회수' 링크 대상, 회원 화면은 source_id 만 씀). EXECUTE: service_role 만. **회원 크레딧 화면·관리자 회원 상세가 서버에서 서비스 키로** 부른다 — `market_refund_reissued_sources` 는 정책이 없고 권한이 postgres·service_role(r)뿐(운영 relacl `{postgres=arwdDxtm,service_role=r}`, 정책 0개)이라 회원 세션 조회로는 계통을 알 수 없다(6-2). 회원 id 는 서버가 세션에서 꺼내 넣는다(요청 값으로 받지 않음).
  - 잔액 재계산은 새 공용 함수를 만들지 않고, 기존 지급·회수 함수와 **같은 식을 본문에 그대로** 쓴다: `SUM(remaining_credits) WHERE user_id=? AND status IN ('active','pending_refund') AND (expires_at IS NULL OR expires_at > now())` → `profiles.credits`.
- **예외 이름**(관리자 함수, RAISE): `COUPON_ACTOR_FORBIDDEN`, `COUPON_INPUT_INVALID`, `COUPON_POLICY_INVALID`, `COUPON_CREDITS_OVER_LIMIT`(limit=…), `COUPON_TOTAL_OVER_LIMIT`(limit=…), `COUPON_STAFF_DAILY_LIMIT`(remaining=…), `COUPON_VALIDITY_OVER_LIMIT`(limit=…), `COUPON_BATCH_OVER_LIMIT`, `COUPON_TAKE_OVER_LIMIT`, `COUPON_NOT_FOUND`, `COUPON_KIND_MISMATCH`, `COUPON_NOT_ACTIVE`, `COUPON_ENDED`, `COUPON_CODES_NOT_ENOUGH`(available=…), `COUPON_CODE_NOT_CANCELLABLE`, `COUPON_CODE_NOT_YOURS`, `COUPON_IDEMPOTENCY_CONFLICT`, `COUPON_CODE_GENERATION_FAILED`, `COUPON_REVOKE_NOT_FOUND`, `COUPON_CONTENT_REVISION_CONFLICT`, `COUPON_CONTENT_INVALID`, `COUPON_SELF_TARGET`, `COUPON_ONE_PER_MEMBER_OWNER_ONLY`, `COUPON_RESUME_OWNER_ONLY`(Q19), **6판 추가** — `COUPON_ASSIGNEE_INVALID`(담당 값 형식·계정이 활성 관리자 아님·계정과 이름 동시), `COUPON_DISTRIBUTION_NOT_FOUND`, `COUPON_ASSIGNMENT_FORBIDDEN`, `COUPON_ASSIGNMENT_REVISION_CONFLICT`(5-3-1), `COUPON_POLICY_VERSION_CONFLICT`(5-9 — 판 번호 대조, 5판까지 이름이 빠져 있던 것).
- **회원 결과 코드**(`redeem_coupon` 반환, RAISE 아님): `COUPON_DISABLED`, `COUPON_RATE_LIMITED`(retryAfterMinutes), `COUPON_CODE_FORMAT`, `COUPON_CODE_INVALID`, `COUPON_CODE_USED`, `COUPON_UNAVAILABLE`, `COUPON_EXHAUSTED`, `COUPON_ALREADY_REDEEMED`, `COUPON_MEMBER_NOT_ELIGIBLE`, `COUPON_REQUEST_CONFLICT`.
- **advisory 잠금은 두 인자 형태로 이름 공간을 나눈다**: 받기 `pg_advisory_xact_lock(30001, hashtext(p_user_id::text))`, 직원 하루 총량 `pg_advisory_xact_lock(30002, hashtext(p_actor::text))`. 한 인자 `hashtext('coupon_redeem:'||…)` 형태는 서로 다른 용도의 키가 같은 값이 될 수 있어(확률은 매우 낮음) 받기와 관리자 함수가 서로 다른 순서로 잠금을 잡아 교착할 여지가 있었다. 같은 분류 안의 해시 충돌은 두 회원(또는 두 직원)을 한 줄로 세울 뿐 해가 없다. 분류 번호 30001·30002 는 이 묶음 함수 안의 규칙 상수다(데이터 아님).
- **잠금 순서(모든 쿠폰 함수 공통)**: **설정 행 FOR SHARE**(상한을 쓰는 관리자 함수 — 만들기·번호 추가·가져가기) → **advisory**(받기는 30001, 직원의 공용 만들기·가져가기는 30002) → **쿠폰 행** → **번호 행** → **회원 profiles** → 원천(쿠폰 원천 → 자손, id 순). 어느 함수도 쿠폰 행을 잡은 뒤 advisory 나 설정 행을 기다리지 않는다. **배포 행**(`coupon_distributions`)은 담당 배정 변경(5-3-1)만 `FOR UPDATE` 로 잡고, 그 함수는 **다른 행을 잠그지 않는다**(쿠폰 행·번호 행·profiles 를 잡지 않음 — 담당 계정 확인은 잠그지 않는 읽기). 가져가기는 배포 행을 INSERT 만 하고 다른 함수는 배포 행을 잠그지 않으므로 순서 고리가 생기지 않는다. 설정 함수 `set_coupon_policy` 는 설정 행 FOR UPDATE 하나와 `admin_events` INSERT(잠금 대기 없는 새 행)만 한다. 기존 함수는 쿠폰 표를 잠그지 않는다. 쿠폰 계통 원천을 잠글 수 있는 기존 함수는 두 부류다 — (가) 자료 구매·자료 환불 승인·대표 정산·예외 환불·부분 환불·탈퇴처럼 **profiles 를 먼저** 잠그는 함수, (나) profiles 를 잠그지 않거나 **원천을 profiles 보다 먼저** 잠그는 함수 — `request_point_charge_refund`(원천 → 주문)·`claim/reject_point_charge_refund`(충전 환불 요청 → 원천 → 주문)·`resolve_payment_order_review`(주문)·`point_charge_hold_reissued`(원천), 그리고 충전 환불·결제 취소 계열 `finalize_point_charge_refund`·`process_payapp_cancellation`·`complete_manual_point_charge_refund`·`quarantine_external_provider_cancellation`·`quarantine_kakaopay_partial_cancellation`·`quarantine_payapp_partial_cancellation`(충전 환불 요청·결제 주문 → 원천 FOR UPDATE → profiles FOR UPDATE — 2026-12-02 원문 위치 조회). (나)는 쿠폰 계통 원천을 잡은 채 profiles 나 쿠폰 표를 **기다리지 않는다**: `request_point_charge_refund` 는 쿠폰 원천을 FOR UPDATE 한 뒤 자격 검사 `REFUND_PAID_SOURCE_REQUIRED`/`REFUND_REISSUED_SOURCE` 에서 RAISE 하고 끝난다. 나머지는 **결제 주문·충전 환불 요청에 묶인 원천(충전 뿌리와 그 자손)** 만 잡는데, 쿠폰 계통 원천에는 결제 주문도 충전 환불 요청도 붙을 수 없다(6-1 — 쿠폰 원천은 `payment_order_id NULL`, 충전 환불 요청은 자격 함수가 거절). 그래서 이들이 원천 → profiles 순서로 잠가도 쿠폰 함수가 잡는 원천과 겹치지 않는다. 그래서 쿠폰 함수가 "profiles → 원천" 순서로 기다려도 원을 이루는 길이 없다(5-11).
- 시간 제한: 새벽 파일 M1·M4 는 `lock_timeout 2s`·`statement_timeout 5s`·`transaction_timeout 10s`, 새 객체 파일 M2·M3 은 `lock_timeout 3s`·`statement_timeout 60s`(기존 관례, 8-1). 함수 안에서는 따로 두지 않는다.

### 5-1. `create_coupon(p_actor uuid, p_kind text, p_name text, p_credits integer, p_max_redemptions integer, p_code_count integer, p_validity_days integer, p_one_per_member boolean, p_redeem_starts_at timestamptz, p_redeem_ends_at timestamptz, p_reason text, p_operation_key text, p_request_meta jsonb) RETURNS jsonb`
1. 입력 검사: kind; 이름 1~60자; credits ≥ 1; 공용이면 `p_max_redemptions ≥ 1`·`p_code_count` NULL·`p_one_per_member` true; 1회용이면 `p_code_count` 1~maxCodesPerBatch·`p_max_redemptions` NULL(= code_count); validity 1~300(NULL 이면 defaultValidityDays); 기간 순서; reason 1~500; operation_key 1~120.
2. `coupon_actor_allowed(p_actor,'coupons.manage')` 아니면 `COUPON_ACTOR_FORBIDDEN`. 행위자가 대표가 아니고 `p_one_per_member = false` 이면 `COUPON_ONE_PER_MEMBER_OWNER_ONLY`(Q4·Q12 — 직원 쿠폰으로 한 계정에 몰아주기 차단).
3. **멱등**: `coupons.create_operation_key = p_operation_key` 행이 있으면 내용(종류·이름·크레딧·최대·유효일수·행위자) 대조 → 같으면 `{ok:true, already:true, coupon_id}`, 다르면 `COUPON_IDEMPOTENCY_CONFLICT`. (동시 재요청은 UNIQUE 위반 → 함수가 잡아 같은 대조로 처리)
4. 설정(`system_settings` 'coupon_policy' 행 **FOR SHARE** — 대표가 동시에 상한을 바꾸는 것과 직렬화): credits ≤ maxCreditsPerRedemption, credits × 최대 ≤ maxTotalCreditsPerCoupon, validity ≤ maxValidityDays.
5. 직원이 **공용** 쿠폰을 만들면 하루 내보내기 총량: `pg_advisory_xact_lock(30002, hashtext(p_actor::text))` → **멱등 키를 한 번 더 조회**(3번과 같은 판정 — 같은 키로 동시에 온 두 번째 요청이 첫 요청의 작업 기록까지 하루 합에 넣어 `COUPON_STAFF_DAILY_LIMIT` 를 받지 않고 `already:true` 를 받게, 5-2·5-3·5-8 과 같은 방식. 대표·1회용 쿠폰처럼 advisory 를 잡지 않는 경우는 4번 설정 행 FOR SHARE 뒤에 한 번 더 조회) 후 4-4 의 (가)+(나) 합 + 이번 총량(1장 × N명) ≤ staffDailyTotalCredits(관리자 하루 지급 한도와 같은 셈법 — 기록의 `amount` 칸에 총량을 넣는다). 1회용 쿠폰 만들기는 세지 않는다(4-4 — 가져갈 때 센다). 작업 기록 details 에 `kind` 를 넣어 (가)를 가를 수 있게 한다.
6. INSERT coupons(status 'active', max_redemptions). 공용이면 번호 1개(`status='shared'`), 1회용이면 묶음 1행 + 번호 n개(`available`) — 생성 루프는 5-2 와 같은 내부 절차.
7. `record_admin_audit(p_actor, 'coupon_create', 'coupon', v_coupon_id::text, NULL, 총량, p_reason, jsonb{name, kind, credits, max_redemptions, validity_days, code_count, operation_key, request}, NULL)` — 운영 서명은 **인자 9개**(`uuid,text,text,text,uuid,integer,text,jsonb,text`, a42b474d…, 마지막 `p_request_id` 는 기본값이 없음)이므로 `grant_admin_credits` 처럼 마지막에 NULL 을 넘기고, `p_target_id` 는 text 라 `::text` 로 넘긴다. 돌려받는 audit id(uuid)는 5-3 처럼 필요한 곳에서 쓴다. **모든 쿠폰 함수의 작업 기록 호출이 같은 9개 인자 꼴**이다(5-2~5-9, 계약 시험 ⑩). **번호 원문 없음**.
8. 반환 `{ok, coupon_id}`. 공용 번호는 이 응답에 넣지 않는다 — 상세 화면이 `get_coupon_detail` 로 보여 준다(공용 번호는 공개용이므로 `coupons.view` 에게 보임).

### 5-2. `generate_coupon_codes(p_actor, p_coupon_id, p_count integer, p_reason, p_operation_key, p_request_meta) RETURNS jsonb` — 1회용 번호 추가
1. 권한 `coupons.manage`. 2. 멱등(`coupon_code_batches.operation_key`). 3. 설정 행 **FOR SHARE**(C11) → **쿠폰 행 FOR UPDATE** → **멱등 키를 한 번 더 조회**(같은 키의 동시 요청이 줄을 선 뒤 UNIQUE 위반 500 이 되지 않고 `already:true` 를 받게 — 5-3·5-8 과 같은 방식) → 1회용·`ended` 아님 확인. 4. `p_count ≤ maxCodesPerBatch`; (폐기 아닌 번호 수 + p_count) × credits ≤ maxTotalCreditsPerCoupon. **직원 하루 총량은 세지 않는다**(4-4 — 번호는 가져갈 때 센다). 그래서 이 함수는 advisory 를 잡지 않는다(쿠폰 행 → advisory 순서가 생기지 않음). 5. 번호 INSERT(충돌 시 다시 뽑기) → `max_redemptions` = 폐기 아닌 번호 수로 맞춤. 6. 작업 기록 `coupon_codes_generate`(amount = 1장 × 개수, 개수·묶음 id). 번호 원문은 돌려주지 않는다(가져가기로만).

### 5-3. `take_coupon_codes(p_actor, p_coupon_id, p_count integer, p_note text, p_assignee_admin_id uuid, p_assignee_name text, p_operation_key, p_request_meta) RETURNS jsonb` — 가져가기(배포)
1. 권한 `coupons.distribute`(manage 만 있는 직원은 못 가져감 — 역할 분리. 대표는 가능). note 1~200자, count 1~maxTakePerAction.
1-1. **담당 배정(선택, 3-7 4-1)**: `p_assignee_name` 은 앞뒤 공백을 걷은 뒤 빈 문자열이면 NULL. 둘 다 NULL 이면 미지정. 둘 다 있으면 `COUPON_ASSIGNEE_INVALID`. 이름은 1~40자·제어 문자 없음. 계정이면 `profiles` 에서 **잠그지 않고** `is_admin IS TRUE AND withdrawn_at IS NULL` 확인(아니면 `COUPON_ASSIGNEE_INVALID`) 후 `email` 을 로그인 ID 스냅샷으로 쓴다. 담당 계정의 쿠폰 권한은 보지 않는다(표시용). 인자 기본값은 두지 않는다(route 가 늘 둘 다 넘김 — 옛 서명 오버로드가 생기지 않게).
2. **멱등**: `coupon_distributions.operation_key` 가 있으면 → 행위자·쿠폰·개수·**담당 값(계정 id·이름)** 같으면 **번호 원문 없이** `{ok:true, already:true, distribution_id, count}` 를 돌려줌, 다르면 CONFLICT. (응답을 못 받은 네트워크 재시도 대비 — 화면은 이 응답을 받으면 곧바로 `reveal_taken_coupon_codes(…, distribution_id)` 를 불러 번호를 보인다. 원문이 다시 나가는 길을 '다시 보기' 하나로 모아 언제나 `coupon_codes_reveal` 작업 기록이 남게 한다 — 3-7 8)
3. 설정 행 **FOR SHARE**(C11 — `maxTakePerAction`·`staffDailyTotalCredits`) → (직원이면) `pg_advisory_xact_lock(30002, hashtext(p_actor::text))`(5-1 공용 만들기와 같은 행위자 잠금 — C12) → **쿠폰 행 FOR UPDATE** → **멱등 키를 한 번 더 조회**(2번과 같은 판정 — 같은 키로 동시에 온 두 번째 요청은 여기서 `already:true`, 하루 총량에 다시 세지 않음) → 1회용·`active` 확인(중지·종료면 `COUPON_NOT_ACTIVE`). **사용 기간이 이미 끝났으면**(`redeem_ends_at IS NOT NULL AND redeem_ends_at <= now()`) 상태가 active 여도 `COUPON_NOT_ACTIVE` — 회원이 넣어도 `COUPON_UNAVAILABLE` 이 될 번호를 내보내 직원 하루 총량만 쓰는 일을 막는다. 시작 전(`redeem_starts_at > now()`)은 미리 나눠 주는 경우라 허용하고, 가져가기 대화상자에 "사용 시작: ○월 ○일" 을 보인다.
3-1. **직원이면 하루 내보내기 총량**: 4-4 의 (가)+(나) 합 + `credits_per_redemption × p_count` ≤ `staffDailyTotalCredits`, 넘으면 `COUPON_STAFF_DAILY_LIMIT`(remaining=…). 쿠폰을 누가 만들었는지·`one_per_member` 값과 무관하게 센다(Q12). 대표는 세지 않는다.
4. 3-7 의 `FOR UPDATE SKIP LOCKED` 고르기 → 모자라면 `COUPON_CODES_NOT_ENOUGH`(바꾼 것 없음).
5. 작업 기록 `coupon_codes_take`(9개 인자 꼴 — 5-1 7, **amount = credits_per_redemption × n**(하루 총량 셈의 (나)), details{name, distribution_id, count, credits_per_redemption, note, **assignee: {admin_id, admin_login, name} 또는 null**, operation_key, request} — 메모는 그대로 넣는다. 입력 칸에 "계좌·전화 같은 개인정보는 적지 마세요" 안내, 13번 관례) → 받은 audit id 로 배포 행 INSERT(담당 열 포함, `assignment_revision` 0) → 번호 행 조건부 UPDATE(바뀐 수 = n 확인, 아니면 RAISE 로 전부 롤백). 하루 상한 셈 (나)는 **실행자**(`p_actor`)의 작업 기록으로 센다 — 담당이 누구든 바뀌지 않는다.
6. 반환 `{ok, distribution_id, codes:[{id, code(표시형 XXXX-XXXX-XXXX)}], count, assignee}`.

### 5-3-1. `set_coupon_distribution_assignee(p_actor uuid, p_distribution_id uuid, p_expected_revision integer, p_assignee_admin_id uuid, p_assignee_name text, p_reason text, p_request_meta jsonb) RETURNS jsonb` — 담당 배정 변경(6판, Q5)
1. 입력: `p_expected_revision ≥ 0`; 담당 값은 5-3 1-1 과 같은 규칙(둘 다 NULL = 미지정으로 바꾸기); `p_reason` 은 앞뒤 공백을 걷어 빈 문자열이면 NULL, 있으면 1~500자(사유 선택). 틀리면 `COUPON_INPUT_INVALID`/`COUPON_ASSIGNEE_INVALID`.
2. **배포 행 FOR UPDATE**(이 함수가 잡는 유일한 행 — 5-0). 없으면 `COUPON_DISTRIBUTION_NOT_FOUND`.
3. 권한: `(배포.actor_id = p_actor AND coupon_actor_allowed(p_actor,'coupons.distribute')) OR coupon_actor_allowed(p_actor,'coupons.manage')`(대표는 참). 아니면 `COUPON_ASSIGNMENT_FORBIDDEN`. 담당으로 배정된 관리자라는 것만으로는 바꿀 수 없다(3-7 4-1).
4. **같은 값이면 멱등**: 지금 담당(계정 id·이름)이 요청 값과 같으면 판 번호와 무관하게 `{ok:true, already:true, revision}`(이력·작업 기록 없음 — 응답을 못 받은 재시도). 다르면 `assignment_revision <> p_expected_revision` 일 때 `COUPON_ASSIGNMENT_REVISION_CONFLICT`(revision=지금 값 — 화면이 새로 읽어 다시 고르게).
5. 담당 계정이면 활성 관리자 확인·로그인 ID 스냅샷(5-3 1-1, 잠그지 않음).
6. `record_admin_audit(p_actor, 'coupon_distribution_assign', 'coupon', 배포.coupon_id::text, NULL, NULL, p_reason, jsonb{name(쿠폰 이름), distribution_id, revision(새 값), before{admin_id, admin_login, name}, after{…}, request}, NULL)`(9개 인자 꼴 — 5-1 7. 번호 원문·끝 4자리 없음) → 이력 INSERT(`coupon_distribution_assignments`: revision = 새 값, before·after, actor, reason, audit_id) → 배포 행 UPDATE(담당 열, `assignment_revision + 1`, `assignment_changed_at = now()`, `assignment_changed_by = p_actor` — 트리거가 배정 열만 바뀌었는지 확인).
7. 쿠폰 상태(중지·종료)·번호 상태(사용·폐기)와 무관하게 바꿀 수 있다(기록·표시용). 반환 `{ok, distribution_id, revision, assignee}`.
- 권한·셈에 주는 영향 없음: `reveal_taken_coupon_codes`·`cancel_coupon_code_distribution` 은 `distributed_by`/`actor_id`(실행자)만 보고, 하루 상한은 실행자의 `coupon_codes_take` 작업 기록으로 센다(계약 시험이 두 함수 원문에 `assignee` 문자열이 없음을 확인 — 9절 ㉓).

### 5-4. `cancel_coupon_code_distribution(p_actor, p_code_ids uuid[], p_reason, p_request_meta) RETURNS jsonb` — 배포 취소(폐기)
1. 권한: `coupon_actor_allowed(p_actor,'coupons.distribute') OR coupon_actor_allowed(p_actor,'coupons.manage')`(대표는 둘 다 참) — 아니면 `COUPON_ACTOR_FORBIDDEN`. route 가드도 `['coupons.distribute','coupons.manage']`(4-5 표). 2. 대상 번호들의 쿠폰이 하나인지 확인 → **쿠폰 행 FOR UPDATE** → 번호 행 **id 순 FOR UPDATE**.
3. 번호마다: `status='distributed'` 가 아니면 `COUPON_CODE_NOT_CANCELLABLE`(사용됨·이미 폐기·미배포 — 이미 폐기는 같은 사유 재요청이면 건너뜀으로 멱등); `distributed_by <> p_actor` 이고 행위자가 `coupons.manage` 도 대표도 아니면 `COUPON_CODE_NOT_YOURS`(남의 번호는 manage·대표만).
4. `status='void'`, voided_* 채움 → 쿠폰 `max_redemptions` −폐기 수 → 작업 기록 `coupon_codes_distribution_cancel`(개수·끝 4자리 목록·사유).
- 회원 입력과 동시: 둘 다 쿠폰 행 → 번호 행을 잠그므로 먼저 잡은 쪽이 이긴다. 사용이 먼저면 취소가 `NOT_CANCELLABLE`, 취소가 먼저면 입력이 `COUPON_CODE_INVALID`.

### 5-5. `reveal_taken_coupon_codes(p_actor, p_coupon_id, p_distribution_id uuid NULL, p_request_meta) RETURNS jsonb`
- 권한 `coupons.distribute`(대표는 항상). **직원·대표 모두** 행위자가 `distributed_by` 인 `distributed`(아직 안 쓴) 번호만 — `coupons.manage` 가 있어도, 대표여도 남의 번호 원문은 못 본다(4-5 표, Q17). `p_distribution_id` 를 주면 그 배포 안에서만(그 배포의 `actor_id` 가 행위자가 아니면 빈 목록). 작업 기록 `coupon_codes_reveal`(개수·배포 id). 사용됨·폐기 번호는 보이지 않는다. **담당(배정) 값은 보지 않는다** — 배정된 관리자 계정도 남이 가져간 번호 원문은 못 본다(3-7 4-1).

### 5-6. `redeem_coupon(p_user_id uuid, p_code text, p_request_key uuid, p_request_meta jsonb) RETURNS jsonb` — 회원 입력(지급)
route 가 세션·동의·정지 가드를 지난 뒤 서비스 키로 부른다. 순서:
1. 입력: `p_request_key` NOT NULL(아니면 RAISE — 코드 오류).
2. `pg_advisory_xact_lock(30001, hashtext(p_user_id::text))` — 같은 회원의 입력을 한 줄로 세운다(연타·여러 탭). 이름 공간을 직원 잠금(30002)과 나눈다(5-0).
3. **같은 요청 재전송**: `coupon_redemptions(user_id, request_key)` 가 있으면 → 정규화한 번호가 그 수령의 번호와 같으면 `{ok:true, already:true, …저장된 결과, revoked: revoked_at IS NOT NULL, newBalance: 지금 잔액(스냅샷 식)}`, 다르면 `COUPON_REQUEST_CONFLICT`(실패로 세지 않음). 그 사이 **회수됐으면**(`revoked:true`) route 는 성공 문구 대신 `errors.COUPON_ALREADY_REDEEMED`("이미 받은 쿠폰이에요") 를 보이고 잔액은 지금 값으로 보인다 — 회수 전 숫자를 성공처럼 보이지 않게(새 문구 키는 만들지 않음).
   - **성공한 수령만** request_key 로 저장한다. 실패한 요청을 같은 키로 다시 보내면 실패 횟수가 한 번 더 쌓인다 — **의도**(대입 방어 쪽으로 안전. 화면은 실패 뒤에도 같은 키를 쓰지만, 정상 회원은 번호를 고쳐 다시 넣으므로 문제 되지 않음).
4. 회원 자격: profiles 에서 `is_admin IS TRUE` 또는 `withdrawn_at IS NOT NULL` 이면 `COUPON_MEMBER_NOT_ELIGIBLE`; `member_active_suspension(p_user_id)` 이 있으면 같은 코드(route 가드와 이중); **`member_withdrawal_requests` 에 그 회원의 `status='pending'` 행이 있으면 같은 코드**(Q18 — 운영 `anonymize_member` 170~179행이 요청 뒤 생긴 무상 원천을 `MEMBER_WITHDRAW_NEW_CHARGE` 로 거절해 탈퇴가 막히므로. 운영에 회원당 대기 요청 1개 부분 UNIQUE `member_withdrawal_requests_one_pending` 있음). 세지 않음.
   - 이 검사는 잠그지 않고 읽는다. 받기와 탈퇴 요청 생성이 같은 순간이면 요청 뒤에 쿠폰이 들어갈 수 있다 — 그때 결과는 탈퇴 처리가 `MEMBER_WITHDRAW_NEW_CHARGE` 로 멈추는 것(돈은 새지 않음)이고, 기존 런북 절차(요청 취소 → 다시 요청)로 푼다. 런북 쿠폰 절에 적는다.
5. 설정: `redeemEnabled=false` → `COUPON_DISABLED`(세지 않음). 설정 검사(`coupon_policy_value()`)가 `COUPON_POLICY_INVALID` 를 내면 함수 안에서 잡아 같은 `COUPON_DISABLED` 결과로 돌려준다(세지 않음 — 4-4).
6. **실패 제한**: 최근 `failWindowMinutes` 분의 `coupon_redeem_attempts WHERE user_id=? AND counted` 수 ≥ failLimit → `COUPON_RATE_LIMITED`(가장 오래된 실패 + 창 − 지금 = 남은 분) — 이때는 번호를 조회하지 않는다. 이 결과 자체는 기록하되(reason 'rate_limited') counted=false.
7. 정규화 실패 → 실패 기록(counted, reason 'format') → `COUPON_CODE_FORMAT`.
8. 번호 조회(잠그지 않고 coupon_id 만 얻음) → 없으면 실패 기록('not_found') → `COUPON_CODE_INVALID`.
9. **쿠폰 행 FOR UPDATE** → **번호 행 FOR UPDATE**(같은 번호의 동시 입력은 여기서 줄 섬) → 다시 읽은 값으로 **아래 순서대로** 판정(괄호는 실패 기록 reason, counted 는 4-2 ⑦ 표):
   - (a) **번호 상태**: `available` → ('not_distributed', coupon_id) → `COUPON_CODE_INVALID`; `void` → ('void') → `COUPON_CODE_INVALID`; `redeemed` → 그 번호의 수령 행(`redemption_id`)의 `user_id` 가 **p_user_id 와 같으면** `COUPON_ALREADY_REDEEMED`(**세지도 기록하지도 않음** — 자기 번호 재입력), 다르면 ('used') → `COUPON_CODE_USED`. `one_per_member=false` 쿠폰의 자기 번호도 같다.
   - (b) **같은 공용 번호 재입력**: 공용이고 이 회원의 그 쿠폰 수령 행이 이미 있으면 → `COUPON_ALREADY_REDEEMED`(**세지도 기록하지도 않음**). 쿠폰 상태·소진 판정보다 **앞**에 둔다 — 이미 받은 회원이 소진·중지된 공용 쿠폰을 다시 넣으면 `EXHAUSTED`·`UNAVAILABLE` 이 아니라 '이미 받음'이 맞는 답이고, 번호가 유효하다는 것은 그 회원이 이미 안다.
   - (c) 쿠폰 `paused`/`ended`, 시작 전, 끝난 뒤 → ('paused'/'ended'/'not_started'/'expired_period', counted=false) → `COUPON_UNAVAILABLE`.
   - (d) 공용: `redeemed_count ≥ max_redemptions` → ('exhausted', counted=false) → `COUPON_EXHAUSTED`.
   - (e) 1회용·`enforce_once` 이고 이 회원이 **같은 쿠폰의 다른 번호**로 이미 받음 → ('already_other_code', counted=true) → `COUPON_ALREADY_REDEEMED`. 이미 받은 회원이 같은 쿠폰의 다른 번호를 넣어 '유효한 배포 번호인지'를 무제한 확인하는 약한 판별 통로를 막는다.
   - 순서 근거: (a) 를 맨 앞에 두어 미배포·폐기 번호가 '이미 받음'으로 답하지 않게 하고(더 많은 것을 알려 주지 않게), (b) 를 상태·소진보다 앞에 두어 정상 회원의 재입력이 실패로 세지거나 엉뚱한 문구를 받지 않게 한다.
   - 위 실패((a)의 자기 번호·(b) 제외)는 모두 실패 기록 INSERT 후 `{ok:false, code}` 반환(커밋됨).
10. **회원 profiles FOR UPDATE**.
11. 수령 행 id 를 먼저 정함(gen_random_uuid) → **원천 INSERT**(3-3, `expires_at = now() + validity_days`) — 탈퇴 회원이면 트리거 `guard_withdrawn_member_credit_source` 가 `MEMBER_WITHDRAWN` RAISE(4번에서 이미 걸러 정상 경로로는 오지 않음).
12. 수령 행 INSERT — `code_hint`(번호 끝 4자리)·`distribution_id`(번호 행 값, 공용 NULL) 스냅샷 포함(4-2 ⑤). 부분 UNIQUE 가 같은 회원 중복의 마지막 방어 — 위반이면 RAISE 되어 전체 롤백, 실패 기록도 남지 않지만 지급도 없다.
13. 1회용이면 번호 행 `status='redeemed'`, redeemed_at, redemption_id(조건 `status='distributed'`, 1행 확인).
14. 쿠폰 행 `redeemed_count+1`, `redeemed_credits+credits`.
15. 잔액 재계산 → `profiles.credits` 갱신 → 거래 행 INSERT(3-3, operation_key `coupon_redeem:<수령 id>`).
16. 반환 `{ok:true, redemption_id, couponName, credits, expiresAt, newBalance}`.
- 작업 기록(`admin_audit_log`)은 남기지 않는다 — 행위자가 회원이다. 사용 기록은 `coupon_redemptions`(+원장)이 맡는다.

### 5-7. `set_coupon_status(p_actor, p_coupon_id, p_action text, p_reason, p_request_meta) RETURNS jsonb` — 중지·재개·종료
- action: `pause`(active→paused), `resume`(paused→active), `end`(active/paused→ended, 되돌릴 수 없음). 권한 `coupons.manage`. **쿠폰 행 FOR UPDATE** → 같은 상태로의 요청이면 `already:true`(멱등) → **`resume` 이고 행위자가 대표가 아니며 쿠폰의 `status_changed_by`(마지막 중지자)가 지금 대표 계정(`profiles.admin_role='owner'`)이면 `COUPON_RESUME_OWNER_ONLY`**(Q19 — 대표가 유출 대응으로 멈춘 쿠폰을 직원이 다시 켜지 않게) → UPDATE(`status_changed_*` 채움) → 작업 기록 `coupon_status_change`(before/after). 위험 영역 카드에 "마지막 중지·종료: 로그인 ID · 시각 · 사유" 를 보인다(7-2).
- 받기와 동시: 받기도 쿠폰 행을 잠그므로 중지 커밋 뒤의 받기는 모두 `COUPON_UNAVAILABLE`. 중지 전에 쿠폰 행을 잡은 받기 1건은 끝까지 간다(정상).
- 유출 대응 순서(화면 안내): ① 전체 스위치 끄기(필요 시 `redeemEnabled=false`, 대표 또는 `coupons.limits.manage`) 또는 그 쿠폰 **일시 중지** → ② 사용 기록 확인 → ③ **회수**(5-8) → ④ 종료.

### 5-8. `revoke_coupon_credits(p_actor, p_coupon_id, p_redemption_id uuid NULL, p_reason, p_operation_key, p_request_meta) RETURNS jsonb` — 지급분 회수
- 범위: `p_redemption_id` NULL = 그 쿠폰의 **모든** 미회수 수령, 있으면 그 1건 — 이때 그 수령의 `coupon_id = p_coupon_id` 를 확인하고 아니면 `COUPON_REVOKE_NOT_FOUND`(다른 쿠폰의 수령을 이 쿠폰 행 잠금 아래에서 회수해 쿠폰별 `revoked_credits` 집계가 어긋나지 않게. `preview_coupon_revoke` 도 같은 조건).
- 권한 `coupons.manage`. 범위가 '쿠폰 전체'이면 쿠폰이 `active` 일 수 없다(`COUPON_NOT_ACTIVE` — 먼저 중지. 회수 도중 새 수령이 생기지 않게).
1. 멱등: `coupon_revocations.operation_key` 있으면 같은 내용이면 저장된 결과 반환, 다르면 CONFLICT.
2. **쿠폰 행 FOR UPDATE**(받기·다른 회수와 직렬화) → **멱등 키를 한 번 더 조회**(같은 키의 동시 요청이 줄을 선 뒤 UNIQUE 위반 500 이 되지 않고 저장된 결과를 받게).
3. 대상 수령 행(미회수)의 **id·user_id 목록만** `user_id NULLS LAST, id` 순으로 읽는다(잠그지 않음). 없으면 `COUPON_REVOKE_NOT_FOUND`.
4. 회원별로(user_id 순): **profiles FOR UPDATE** → 잠근 뒤 **3번 목록의 수령 id 로** 대상 수령 행을 다시 읽는다(`WHERE id = ANY(그 회원 몫의 수령 id)` — **user_id 로 다시 읽지 않는다**: 목록을 읽은 뒤 완전 삭제(profiles DELETE → user_id SET NULL)가 커밋되면 user_id 조건으로는 그 수령이 이번 회차에서 빠진다. `revoked_at IS NULL` 재확인, `credit_source_id` 최신값 — 그 사이 비결제 탈퇴가 커밋되면 원천이 지워져 NULL 이 된다).
   - **profiles FOR UPDATE 가 행을 찾지 못하면**(그 사이 완전 삭제) RAISE 하지 않고, 수령 id 로 다시 읽은 행(user_id 는 이제 NULL)을 아래 '원천 없음' 분기로 회수 표시만 한다.
   → 수령마다 S(= credit_source_id) 와 D(= `credit_source_reissued_descendants(S)`) 를 **id 순 FOR UPDATE** →
   - **원천이 없으면**(credit_source_id NULL, 또는 다시 읽었을 때 S·D 행이 없음) 그 원천의 회수량 0 — **RAISE 하지 않는다**. 수령 행만 회수 표시.
   - **회원 한 명 안의 순서(3-3 — 바꾸지 말 것)**: ⓐ 그 회원 몫 수령마다 원천 UPDATE 를 **모두** 끝낸다 → ⓑ 스냅샷 식(5-0 잔액 재계산 식 = `get_credit_balance_snapshot` 의 ledger 식)으로 잔액을 다시 계산해 `profiles.credits` 를 고친다 → ⓒ 그 뒤에 회수 거래 행을 INSERT 한다. 그 회원의 모든 회수 거래 행 `balance_after` 는 ⓑ의 **같은 최종 잔액**(운영 `market_refund_settle` 50~73행이 재지급 행 여러 개에 같은 `v_new_balance` 를 넣는 관례).
   - ⓐ 원천마다: 미만료이고 status ∈ (active, pending_refund) 이면 회수량 = remaining, remaining=0; 만료됐으면 회수량 0·remaining 그대로; **status='refunded'**(항상). 원천별 회수량은 변수(배열)에 모아 둔다.
   - ⓐ 뒤 items 행(source_id 는 스냅샷 값 — 4-2 ⑥), 수령 행 `revoked_at·revocation_id·revoked_credits`.
   - ⓑ 회원 잔액 재계산 → profiles.credits.
   - ⓒ 회수량 > 0 인 원천마다 거래 행(3-3, resource_type 'coupon_revoke', balance_after = ⓑ 값, description 은 `coupon_content.ledger.revokeDescription`). 회수량이 모두 0 이면 거래 행 없음(잔액만 다시 계산 — 3-2 '빈도' 참고).
   - `user_id` 가 NULL(완전 삭제된 회원 — 원천도 CASCADE 로 이미 없음)인 수령은 profiles 를 잠그지 않고 수령 행만 회수 표시(회수량 0).
5. 쿠폰 행 `revoked_credits += 합`.
6. `expired_credits` = 만료된 원천의 remaining 합, **`unrecoverable_credits`(사용·소멸)** = 수령 크레딧 − 회수량 − 만료 몫. 자료 환불 재지급으로 생긴 몫은 자손 회수량에 들어가므로, 이 값은 '자료 구매에 쓴 몫 + 결제 회원 탈퇴로 소멸(`withdrawal_forfeit`)한 몫 + 비결제 탈퇴로 지워진 몫' 이다. '사용'이라고만 부르면 소멸분을 사용으로 세게 되므로 화면 이름도 **"사용·소멸(회수 못 함)"** 로 한다(돈에는 영향 없음 — 보고 숫자 이름). 리허설 d 에서 숫자 확인.
7. 작업 기록 `coupon_revoke`(9개 인자 꼴 — 5-1 7, target_type 'coupon', target_user_id = 1건 회수면 그 회원, amount = 회수 합, details{name, scope, redemptions, revoked, unrecoverable, expired, revocation_id, operation_key}) — 쿠폰 전체면 작업 기록 1행.
8. 반환 `{ok, revocation_id, revoked, unrecoverable, expired, affected: [{userId, revoked}]}` — **회원별 회수량**을 싣고 회수량 0 인 회원(전부 쓰거나 만료·탈퇴)은 뺀다 → route 가 `affected` 의 회원마다 `creditRevoked` 알림을 `{'{수량}': 그 회원의 revoked, '{사유}': 관리자가 적은 사유}` 로 보낸다(Q6, 기존 회수 route 와 같은 자리표시 — `src/lib/member-notifications.ts:86-88` 은 `{사유}` 필수. 커밋 뒤, 실패해도 회수는 유지). route 는 또 **커밋 뒤 `affected` 의 회원마다 `reportCreditBalanceAfterMutation(userId, 'Coupon revoke')`** 를 부른다(기존 관리자 회수 `src/lib/credits.ts:535` 'Admin revoke' 와 같은 잔액 점검 — 실패해도 회수는 유지, 불일치면 기존 `credit_balance_mismatch` 경보). **사유는 회원에게 그대로 보이므로** 회수 대화상자에 "적은 사유는 회원 알림에 그대로 보여요 — 내부 판단(예: 유출 의심)은 쓰지 마세요" 안내를 둔다(7-2).
- 크기·시간: 공용 쿠폰 최대 사용 수가 크면 한 거래가 길어지고, 회원마다 profiles FOR UPDATE 를 **커밋할 때까지** 쥐므로 그동안 그 회원들의 자료 구매·프로필 갱신, 그리고 **충전 결제 반영**이 기다린다 — 운영 `payapp_fulfill_order_internal`(657bbb07)은 주문을 확인한 뒤 `profiles … FOR UPDATE` 를 먼저 잡는다(2026-12-02 원문 확인). 기다리는 시간은 한 회차(기본 500건 ≤ 4초 목표) 안이고, 그 사이 결제 반영이 시간 제한으로 실패해도 주문은 반영 대기로 남고, 5분마다 도는 결제 대조 작업(pg_cron `payment-reconciliation-http-5m` → `/api/internal/payments/reconcile` → `src/lib/payment-reconciliation-server.ts:574` `retry_payapp_fulfillment`)이 `fulfillment_pending`·`confirming` 주문을 다시 반영한다(R11 — 회원 입장에서는 충전이 몇 분 늦을 수 있음). 회수 batch 는 결제가 한가한 때 누르라고 확인 대화상자에 적는다.
- 회수 batch 크기는 `coupon_revoke_batch_size()` 로 읽는다(4-4 — 설정 불변식이 깨져도 회수는 돈다). 서비스 키 RPC 는 운영에서 **statement_timeout 8초·lock_timeout 8초**로 돈다(PostgREST 접속 역할 `authenticator` 의 `rolconfig` 에 `statement_timeout=8s,lock_timeout=8s`, `service_role` 은 따로 값 없음 — 2026-12-02 재조회). 그래서 회수가 어떤 회원의 profiles 행 잠금(그 회원의 진행 중인 구매·결제 반영)을 기다릴 때도 한 번에 8초가 상한이고, 넘으면 그 회차 전체가 롤백된다(다시 누르면 됨). 그래서 한 번에 처리하는 수령 수를 **설정값 `coupon_policy.revokeBatchSize`(기본 500, 검사 1~2000)** 로 두고, 남으면 `{partial:true, remaining}` 을 돌려 화면이 같은 버튼을 다시 누르게 한다(멱등 키는 회차마다 새로). 리허설 d1 에서 수령 50건(대표가 만든 `one_per_member=false` 1회용 쿠폰 + 시험 계정 1개 — 회원 잠금 1번에 수령 여러 건)과 시험 계정 여러 개의 회수 시간을 재어 1건당 시간을 구하고, **500건 예상 시간이 4초(8초의 절반) 이하**가 아니면 기본값을 낮춘다(정합성은 롤백으로 지켜지므로 운영 영향 문제다).

### 5-9. 설정·문구 함수
- `set_coupon_policy(p_actor, p_expected_version integer, p_value jsonb, p_reason, p_request_meta)` — **대표 또는 `coupons.limits.manage` 를 받은 직원**(Q7 확정, 2026-12-03). 순서:
  1. 행위자: `coupon_actor_allowed(p_actor,'coupons.limits.manage')`(대표는 `is_admin AND admin_role='owner' AND withdrawn_at IS NULL` 로 참, 직원은 권한 + requires `members.view`·`coupons.view` 가 모두 있어야 참). 아니면 `COUPON_ACTOR_FORBIDDEN`. 대표 여부(`v_is_owner`)를 함께 읽어 둔다.
  2. 사유 1~500자(필수). 설정 행 FOR UPDATE → version 대조(`COUPON_POLICY_VERSION_CONFLICT` — 동시 저장 방지) → 4-4 검사(직원·대표 같은 검사, 범위를 벗어나면 `COUPON_POLICY_INVALID`) → UPDATE(version+1).
  3. 작업 기록 `coupon_policy_update`(9개 인자 꼴, target_type 'system_setting', target_id 'coupon_policy', details{before, after, changed_keys, actor_role, request}). 선례 `set_admin_credit_grant_limits`(운영 9726af99…).
  4. **직원이 바꿨으면(`NOT v_is_owner`) 같은 거래에서 대표 알림**: `INSERT INTO public.admin_events(kind, severity, title, body, link, ref_table, ref_id, required_permission, dedupe_key)` = ('coupon_policy_changed', 'warning', '쿠폰 상한 설정 변경(직원)', '<로그인 ID>: <바뀐 키 전→후 목록(최대 300자)> / 사유: <앞 200자>', '/admin/coupons/settings', 'system_settings', NULL, **'owner'**, `'coupon_policy:' || 작업 기록 id`). `required_permission='owner'` 는 대표만 보고(기존 `alertAdminAuditFailure`·탈퇴 요청 알림과 같은 값), `delivery` 기본값 'full' 이라 15초마다 도는 `dispatch_admin_events` 가 슬랙으로도 보낸다. 알림 INSERT 가 실패하면 설정 변경도 함께 롤백된다(같은 거래 — 알림 없는 직원 변경을 남기지 않는다). 문구 제목·본문 틀은 관리자 화면용 고정 규칙 문자열이라 DB 문구 설정에 두지 않는다(기존 `admin_event_on_sales_switch_changed` 와 같은 방식).
  5. 반환 `{ok, version, before, after}`. 대표가 바꿨을 때는 알림을 만들지 않는다(대표가 스스로 한 일).
  - 직원이 자기 하루 상한을 올리는 위험과 대응은 Q7·R18.
- 회원 문구 `coupon_content` 의 편집 권한은 바꾸지 않는다(계획 그대로 `coupons.manage` — Q7 확정).
- `save_coupon_content(p_actor, p_expected_revision integer, p_value jsonb, p_request_meta)` — `coupons.manage`. 행 FOR UPDATE → revision 대조(`COUPON_CONTENT_REVISION_CONFLICT`) → 키·글자 수·자리표시 검사 → UPDATE → 작업 기록 `coupon_content_update`. 선례 `save_member_notification_texts`.

### 5-10. 관리자 읽기 함수(번호 표를 서비스 키가 못 읽으므로)
- `get_coupon_detail(p_actor, p_coupon_id)` — `coupons.view`. 쿠폰 행 + 번호 상태별 개수 + 공용 번호 원문(공용만) + 미배포 입력 시도 수 + 최근 실패 수.
- `list_coupon_distributions(p_actor, p_coupon_id, p_limit, p_offset)` — `coupons.view`. '배포 기록' 탭용: 배포 행(**담당(배정) 계정 로그인 ID 또는 이름·판 번호**·가져간 로그인 ID·시각·개수·메모) + **배포마다 `coupon_codes` 를 묶은 사용·폐기·남은(distributed) 수**. 번호 표는 서비스 키가 못 읽으므로(4-3) 이 집계는 이 함수로만 얻는다. 번호 원문·끝 4자리는 넣지 않는다.
- `preview_coupon_revoke(p_actor, p_coupon_id, p_redemption_id uuid NULL)` — `coupons.manage`, STABLE(잠그지 않음). 회수 확인 대화상자(7-2)의 미리보기: 대상 미회수 수령 수, **남은 쿠폰 크레딧 X**(쿠폰 원천 + `credit_source_reissued_descendants` 자손 중 미만료·active/pending_refund 의 remaining 합 — 그중 자료 환불 재지급분을 따로), **회수 못 하는 Y**(사용·소멸 = 수령 크레딧 − X − 만료 몫), 만료 몫, 이번 회차에 처리될 수(`coupon_revoke_batch_size()` 와 비교 — 넘으면 '여러 번 눌러야 함'). 자손 함수 `credit_source_reissued_descendants` 는 운영 ACL `{postgres}` 뿐이라 서버가 직접 부를 수 없어 이 DEFINER 함수 안에서 부른다. 값은 미리보기일 뿐이고 실제 회수량은 5-8 이 잠근 뒤 다시 계산한다(그 사이 구매가 있으면 달라질 수 있음 — 대화상자에 '예상' 이라고 적는다). 작업 기록은 남기지 않는다(읽기).
- `list_coupon_codes(p_actor, p_coupon_id, p_status text NULL, p_hint text NULL, p_limit, p_offset)` — `coupons.view`. `p_hint` 는 끝 4자리 거르기(CS 가 회원이 말한 번호 끝자리로 찾음 — 1-3, 정규화 후 4자 아니면 무시). 번호 원문 대신 `code_hint`, 상태, 담당(배정 — 배포 행의 지금 값)·가져간 로그인 ID·시각·배포 메모, 사용 시각, 폐기 사유. (회원 이메일은 이 목록에 넣지 않는다 — 사용 기록 목록에서만, 열람 기록 후)
- 사용 기록·배포 기록·회수 기록은 service_role SELECT 가 있는 표라 서버가 직접 읽는다(회원 이메일은 `profiles` 조인, 그 전에 `recordMemberAccess('coupons.redemptions')`).
  - **사용 기록 = `coupon_redemptions` ⟕ `coupon_distributions`(distribution_id) ⟕ `profiles`(user_id)**: 한 줄에 회원 이메일·받은 시각·크레딧·만료·회수 여부 + **번호 끝 4자리(`code_hint`)·담당(배정 — `assignee_admin_login` 또는 `assignee_name`, 배포 행의 지금 값)·가져간 계정(로그인 ID, `actor_login`)·배포 메모·가져간 시각**.
  - **담당 배정 이력** = `coupon_distribution_assignments`(service_role SELECT, 배포 id 로 거름) — 배포 기록 탭의 행을 펼치면 바뀐 시각·바꾼 계정·전→후·사유가 보인다.
  - **담당 선택 목록**(가져가기·담당 바꾸기 대화상자): 쿠폰 상세 page 서버가 서비스 키로 `profiles` 에서 `is_admin = true AND withdrawn_at IS NULL` 인 행의 id·email 만 읽어 로그인 ID(`extractAdminLoginId`)로 넘긴다(새 DB 함수·route 없음, 회원 정보 아님 — 관리자 계정만). `coupons.distribute`·`coupons.manage` 가 있을 때만 넘긴다. 번호 표(`coupon_codes`)를 읽지 않으므로 서비스 키 REVOKE 와 충돌하지 않는다. "X 가 가져간 번호 ••AB3K 를 회원 Y 가 언제 썼다" 가 한 화면에서 보인다(D4·D5).

### 5-11. 동시성 시나리오(왜 안전한가)
| # | 상황 | 막는 장치 | 결과 |
|---|---|---|---|
| C1 | 공용 쿠폰 남은 1자리에 회원 A·B 동시 입력 | 둘 다 **쿠폰 행 FOR UPDATE** → 줄 섬. 두 번째는 다시 읽은 `redeemed_count = max` | 하나만 지급, 다른 하나 `COUPON_EXHAUSTED`. 한도 초과 불가 |
| C2 | 같은 회원이 같은 공용 번호를 두 탭·연타 | 회원 advisory lock(줄 섬) → 두 번째는 수령 행 발견 → `ALREADY_REDEEMED`(요청 키가 같으면 `already:true`). 최종 방어 부분 UNIQUE(coupon_id,user_id) | 1번만 지급 |
| C3 | 같은 1회용 번호를 회원 A·B 동시 입력 | 쿠폰 행 → **번호 행 FOR UPDATE** 후 `status='distributed'` 조건 UPDATE | 하나만 지급, 다른 쪽 `COUPON_CODE_USED` |
| C4 | 관리자 X·Y 가 같은 쿠폰에서 동시에 가져가기 | 둘 다 쿠폰 행 FOR UPDATE → 줄 섬. 그 안에서도 `SKIP LOCKED` + `status='available'` 조건 UPDATE(바뀐 수 확인) | 서로 다른 번호, 같은 번호가 두 사람에게 갈 수 없음 |
| C5 | 배포 취소와 회원 입력이 같은 번호에 동시 | 둘 다 쿠폰 행 → 번호 행 순서 | 먼저 잡은 쪽만 성공(5-4) |
| C6 | 중지와 입력 동시 | 쿠폰 행 잠금 | 중지 커밋 뒤 입력은 모두 거절 |
| C7 | 회수와 새 입력 동시 | 쿠폰 전체 회수는 중지·종료 상태에서만 → 회수 중 새 수령이 생기지 않음. 1건 회수는 대상 수령 id 를 지정하므로 다른 회원의 새 수령과 무관. 둘 다 쿠폰 행 잠금으로 줄 섬 | 회수 누락·중복 없음 |
| C8 | 회수와 회원의 자료 구매 동시 | 둘 다 **profiles FOR UPDATE** 먼저 | 구매가 먼저면 쓴 몫은 '사용'으로 남고 나머지만 회수. 회수가 먼저면 쿠폰 원천이 refunded 라 구매에 쓰이지 않음 |
| C9 | 회수와 그 쿠폰으로 산 자료의 환불 승인 동시 | 자료 환불 승인·대표 정산·예외 환불 모두 profiles FOR UPDATE 먼저(운영 원문 확인) | 환불이 먼저면 복구분·재지급 자손까지 회수됨. 회수가 먼저면 원천이 refunded → `NEEDS_OWNER`(자동 복구 없음) |
| C10 | 회원 입력과 탈퇴 처리 동시 | 둘 다 profiles 잠금 / 트리거 `MEMBER_WITHDRAWN`. 탈퇴 요청 대기 중이면 받기 자체를 거절(5-6 4, Q18) | 탈퇴 회원에게 지급 불가. 요청 생성과 받기가 같은 순간이면 탈퇴 처리가 `MEMBER_WITHDRAW_NEW_CHARGE` 로 멈춤(돈은 새지 않음 — 런북: 요청 취소 → 다시 요청) |
| C11 | 대표(또는 `coupons.limits.manage` 직원)가 상한을 바꾸는 중 직원이 쿠폰 만들기·번호 추가·가져가기 | `create_coupon`·`generate_coupon_codes`·`take_coupon_codes` 모두 **맨 먼저** 설정 행 FOR SHARE, 설정 함수가 FOR UPDATE(순서: 설정 → advisory → 쿠폰 행, 5-0) | 줄 섬 — 바뀐 값 뒤의 요청은 새 값으로 검사 |
| C11-1 | 두 관리자가 같은 판 번호로 상한을 동시에 저장 | 설정 행 FOR UPDATE + version 대조 | 뒤 사람 `COUPON_POLICY_VERSION_CONFLICT`(덮어쓰기 없음). 직원 변경마다 대표 알림 1건(dedupe 키 = 작업 기록 id) |
| C17 | 두 관리자가 같은 배포의 담당을 동시에 바꿈 | 배포 행 FOR UPDATE + `assignment_revision` 대조(5-3-1) | 먼저 커밋한 쪽만 반영, 뒤 사람은 `COUPON_ASSIGNMENT_REVISION_CONFLICT`(같은 값이면 `already:true`). 이력 판 번호 UNIQUE(distribution_id, revision)가 마지막 방어 |
| C18 | 담당 변경과 그 배포 번호의 회원 입력·배포 취소·다시 보기 동시 | 담당 변경은 배포 행만 잠그고, 입력·취소는 쿠폰 행 → 번호 행, 다시 보기는 잠그지 않음 — 서로 같은 행을 잡지 않음 | 서로 기다리지 않음. 사용 기록 화면은 읽는 순간의 담당 값을 보인다(표시용) |
| C12 | 직원이 두 창에서 동시에 공용 쿠폰 만들기·번호 가져가기(하루 총량 넘기기) | `create_coupon`(공용)·`take_coupon_codes` 모두 같은 행위자 advisory lock(분류 30002) 뒤 오늘 합계((가)+(나), 4-4) 셈. 1회용 만들기·번호 추가는 세지 않아 잠그지 않음 | 총량 초과 불가 — 남이 만든 쿠폰에서 가져가도 마찬가지 |
| C13 | 무작위 대입을 여러 탭으로 병렬 | 회원 advisory lock(분류 30001)으로 줄 세운 뒤 실패 수를 셈 | 창 안에서 `failLimit` 번을 넘지 못함 |
| C14 | 받기 응답을 못 받고 다시 누름 | 같은 request_key → 저장된 결과 반환(그 사이 회수됐으면 `revoked:true`, 5-6 3) | 두 번 지급 없음 |
| C15 | 같은 멱등 키로 만들기·가져가기·번호 추가·회수가 동시에 두 번 | 만들기는 advisory(직원 공용)·설정 행 FOR SHARE 뒤, 나머지는 쿠폰 행 FOR UPDATE 뒤 멱등 키 재조회(5-1 5·5-2·5-3·5-8). 만들기의 이중 생성은 `create_operation_key` UNIQUE 가 마지막 방어 | 두 번째는 `already:true`(이중 배포·이중 회수 없음, 하루 총량 이중 셈 없음, 500 없음). 가져가기의 두 번째 응답에는 번호 원문이 없다 — 화면이 '다시 보기'로 보인다(작업 기록 남음, 5-3 2) |
| C16 | 회수 목록을 읽은 뒤 그 회원의 비결제 탈퇴·완전 삭제가 먼저 커밋 | profiles 잠근 뒤 **수령 id 로** 수령 행·원천 다시 읽기, profiles 가 없거나 원천이 없으면 회수량 0(5-8 ④) | 회수가 RAISE 로 멈추지 않고 수령도 빠지지 않음 |
| 교착 | 쿠폰 함수 ↔ 쿠폰 함수 | 모두 '설정 → advisory → 쿠폰 행 → 번호 행 → profiles → 원천' 한 방향(5-0). 담당 변경은 배포 행 하나만, 설정 변경은 설정 행 하나만 잡는다. advisory 는 분류(30001·30002)로 이름 공간이 나뉘어 받기와 관리자 함수의 키가 겹치지 않음 | 엇갈린 순서 없음 |
| 교착 | 쿠폰 함수 ↔ 기존 함수 | 쿠폰 함수는 '쿠폰 → 번호 → profiles → 원천'. 쿠폰 계통 원천을 잠그는 기존 함수는 profiles 를 먼저 잠그거나(구매·자료 환불·탈퇴), profiles 를 잠그지 않고 원천을 잡은 채 다른 것을 기다리지 않는다(충전 환불 요청 등 — 5-0). 쿠폰 표는 기존 함수가 잠그지 않음. 회수의 여러 회원은 user_id 순, 원천은 id 순 | 엇갈린 순서 없음 |

---

## 6. 환불·매출과의 분리

### 6-1. `source_category` 를 참조하는 운영 함수 14개 — `coupon` 이 가는 길
| 함수(지문 앞 8자리) | `coupon` 원천일 때 | 쿠폰 계통 재지급(system_refund, 뿌리 쿠폰)일 때 | 변경 |
|---|---|---|---|
| complete_manual_point_charge_refund (cb3000ac) | 대상 아님(뿌리 충전 원천 + 그 재지급 자손만) | 쿠폰 뿌리 자손은 충전 뿌리의 자손이 될 수 없음 | 없음 |
| credit_source_paid_root (8e2c5a70) | plan·system_refund 가 아니면 즉시 빈 결과 = 무상 | 위로 올라가 쿠폰에서 멈춤 → 빈 결과 = 무상 | 없음 |
| finalize_kakaopay_payment (b5497ec7) | 무관(plan_purchase 고정 INSERT, 카카오페이 미사용) | 무관 | 없음 |
| get_manual_refund_recovery_preview (800850da) | 무관(충전 가족만) | 무관 | 없음 |
| get_point_charge_refund_eligibility (60fc28af) | `REFUND_PAID_SOURCE_REQUIRED`(분류·결제 주문 둘 다로 막힘) | `REFUND_REISSUED_SOURCE` | 없음(화면 문구만 6-2) |
| grant_admin_credits (dc251535) | 분류 목록에 없음 → 관리자 지급으로 coupon 원천을 만들 수 없음(의도) | 무관 | 없음 |
| market_refund_allocate (5987e703) | active: 1차 통과 → 2차 복구(남은 기간 충분) 또는 재지급. **refunded(회수됨): NEEDS_OWNER** | 1차 뿌리 판정 무상 → 같은 규칙. 회수됨: NEEDS_OWNER | 없음 |
| market_refund_settle (7682e648) | 재지급 원천을 system_refund 로 INSERT + 연결 | 같음 | 없음(A안, 3-4) |
| member_refund_deadlines (078ef8d2) | plan_purchase 만 봄 | 무관 | 없음 |
| member_withdrawal_facts (5515bae5) | 무상 소멸(forfeitFree) / 만료분 expired | 같음 | 없음 |
| payapp_fulfill_order_internal (657bbb07) | 무관(plan_purchase INSERT) | 무관 | 없음 |
| report_credit_flow (3a630c89) | 지급·만료 줄이 분류별 → `coupon` 줄 자동 | system_refund 줄에 섞임 | **바꿈**(6-3) |
| report_credit_usage_value (7c756ce1) | 뿌리 분류 `coupon`, 단가 0원 | 뿌리까지 올라가 `coupon` 0원 | 없음(이름표만) |
| revoke_admin_credits (8c1f5e5e) | `ADMIN_REVOKE_SOURCE_NOT_ADMIN_GRANT`(거부) | `ADMIN_REVOKE_SOURCE_MARKET_REFUND`(거부) | 없음(쿠폰은 전용 회수 함수) |
- 분류를 보지 않지만 확인한 함수: `consume_credits`(만료 순 — 쿠폰 먼저), `checkout_market_selection`(원천별 차감을 주문에 저장 → 쿠폰 몫을 정확히 셀 수 있음), `settle_market_refund_by_owner`(비활성 원천 복구 금지), `approve_market_refund` 옛 경로(active·미만료만 복구), `refund_credits`(비활성 건너뜀), `anonymize_member`(비결제 경로 DELETE → 새 표의 원천 참조는 SET NULL 이거나 FK 없음, 4-2 ⑧), `guard_withdrawn_member_credit_source`(탈퇴 회원 지급 차단 — remaining 이 늘어날 때만 막으므로 회수 UPDATE 는 통과), `get_credit_balance_snapshot`(회원 잔액 — 만료 제외, 3-2), `admin_exception_market_refund`·`approve_market_partial_refund`(profiles 먼저 잠금 — C9 근거), `guard_market_refund_reissued_sources_mutation`(재지급 연결 추가 전용 — 원천이나 요청이 이미 없으면 DELETE 허용, 탈퇴 CASCADE 통과).
- 위 표와 이 목록의 함수는 **모두** 8-2 사전 확인 '그대로여야 하는 것' 배열에 전체 md5 로 들어간다(계약 시험 ⑪ 이 6-1 목록과 배열을 대조).

### 6-2. 코드에 박힌 분류 이름표(전부 함께 고침 — 하나라도 빠지면 기본값 '충전'으로 보이는 곳이 있다)
| 파일 | 지금 | 바꿈 |
|---|---|---|
| `src/lib/credit-source-display.ts:6-11,21-35,48-56` | 타입 5개, 기본 '기타 지급', plan 일 때만 "/ 환불" | 타입에 `'coupon'`; 이름은 회원 문구(`coupon_content.member.sourceLabel`)를 인자로 받고 못 받으면 기존 기본값; coupon + refunded → `revokedSourceLabel`("쿠폰 / 회수") |
| `src/lib/credit-transaction-display.ts:14-45,69-71` | purchase 기본 '충전'·"크레딧 N개 충전", 음수 refund 회수 목록 3개 | coupon 분기 추가(문구 인자, 없으면 기존 단어 '지급') — **'충전' 으로 떨어지지 않게**; 회수 목록에 coupon 추가 |
| `src/lib/admin-credit-transaction-kind.ts:4,9-11,18` | 관리자 분류 3개, 기본 '충전·지급' | coupon → '쿠폰 지급', resource_type `coupon_revoke` → '쿠폰 회수'. 함수 입력에 `resource_type` 을 더하고, **`resource_type='coupon_revoke'` 판정을 분류 판정보다 먼저** 둔다 — `ADMIN_GRANT_SOURCE_CATEGORIES`(4행)에 'system_refund' 가 있어서, 쿠폰 계통 재지급 원천 D 의 회수 행(type refund·음수·분류 system_refund)이 분류 판정을 먼저 타면 '관리자 회수'로 보인다. `ADMIN_GRANT_SOURCE_CATEGORIES` 에 coupon 은 **넣지 않음**(넣으면 회원 상세에 기존 회수 버튼이 뜸) |
| `src/lib/admin-credit-transactions-server.ts:31,60-66,171-194` + 통계 카드 `src/app/(admin)/admin/credits/credits-client.tsx:68,71` | 거래 목록은 분류로 충전/지급 구분. 월간 통계 `summarizeCreditTransactions`(60-66)는 **분류를 보지 않고** `type='purchase'` 를 모두 `added`(카드 '충전·지급', 설명 '결제 충전, 관리자 지급, 환불 지급')에, 음수 `type='refund'` 를 모두 `recovered`(카드 설명 '결제 환불·관리자 회수로 빠진 크레딧')에 더함 | 거래 목록: coupon = 지급 쪽. 월간 통계 값은 그대로(나누지 않음) — 쿠폰 지급은 `added`, 쿠폰 회수는 `recovered` 에 들어가므로 카드 설명만 '결제 충전, 관리자 지급, 쿠폰, 환불 지급'·'결제 환불·관리자 회수·쿠폰 회수로 빠진 크레딧' 으로 고친다(관리자 내부 이름표 — 코드 관례, 아래) |
| `src/lib/admin-member-detail-server.ts:51,74-80` | 분류 표시 | coupon 이름표 |
| `src/app/(admin)/admin/users/[id]/page.tsx:204,219` | 회수 버튼 = 관리자 분류(system_refund 포함 — 재지급 원천에도 버튼이 뜨고 누르면 `ADMIN_REVOKE_SOURCE_MARKET_REFUND` 오류, **기존 성질**) | coupon 원천, 그리고 **쿠폰 계통 재지급 원천**(회원 상세 서버 `admin-member-detail-server.ts` 가 서비스 키로 `list_coupon_lineage_sources(회원)` 를 불러 판정, 5-0)엔 버튼 대신 "쿠폰 화면에서 회수" 링크(`/admin/coupons/<coupon_id>`, coupon_id 가 NULL 이면 `/admin/coupons`). 쿠폰 계통이 아닌 기존 재지급 원천의 버튼·오류는 이번에 바꾸지 않는다(범위 밖 — 기존 성질). **계통 조회 실패 처리**: 이 RPC 는 `readCredits` 안에서 **따로 try/catch** 로 감싸고(예외를 `readSection` 까지 올리지 않음 — `readSection`(`:30-43`)은 예외를 잡아 크레딧 구역 전체를 `{failed:true}` 로 만든다), 실패하면 `couponLineage: null` 로 링크 판정만 빼고 원천 목록·잔액·기존 회수 버튼은 그대로 그린다(쿠폰 분류 원천은 `ADMIN_GRANT_SOURCE_CATEGORIES` 에 없어 원래 버튼이 없다). **코드 2차**(아래) |
| `src/lib/sales-report.ts:218-246` | 줄·분류 이름표 | `coupon: '쿠폰'`, `coupon_reissue: '쿠폰 계통 자료 환불 재지급'`, 줄 `coupon_revoke: '쿠폰 회수'`, 잔액 '그중 쿠폰' |
| `src/lib/sales-report.ts:465-476` `buildCreditRows` | CSV 에 잔액 두 줄(사용 가능·환불 진행 중)만 | `flow.balance.coupon` 이 있으면 **'잔액(내려받은 시각, 그중 쿠폰 — 미사용 쿠폰 크레딧)'** 줄을 더한다(없으면 줄 없음 — 옛 응답 호환) |
| `src/lib/sales-report-server.ts:160` `totals.grantCredits` | `line='grant'` 줄 전부 합 | 쿠폰 지급도 들어간다(분류만 다름) — 값은 그대로 두고 화면 설명에 "관리자 지급·쿠폰 포함, 분류별은 아래 표" 를 적는다 |
| `src/app/(solvook)/mypage/credits/_components/credits-view.tsx:349-363` | 회원 원천 필터 목록 | '쿠폰' 옵션(이름은 DB 문구) |
| `src/app/(solvook)/mypage/credits/_components/credits-view.tsx:337-347` `getTypeBadge` | 이름표 **글자**가 '충전'·'지급'·'환불'·'회수' 와 같은지로 배지 색을 정함 | 쿠폰 거래 이름표는 DB 문구('쿠폰')라 글자 비교로는 회색 기본 배지가 된다 → 쿠폰 지급·회수(`resource_type` `coupon_redemption`·`coupon_revoke`)는 **거래 종류로 색을 정한다**(지급 = '충전·지급' 색, 회수 = '환불·회수' 색). 대표가 문구를 고쳐도 색이 바뀌지 않게. 기존 거래의 글자 비교는 그대로 |
| `src/app/(solvook)/mypage/credits/_components/credits-view.tsx:322-326` | 상태 배지 `refunded` → '환불 완료' | 원천 계통이 쿠폰(분류 coupon, 또는 쿠폰 계통 재지급 system_refund — 화면 데이터에 `originCategory` 를 실어 보냄, 데이터 경로는 아래 `page.tsx` 줄)이고 `refunded` 이면 **'회수됨'** 배지(문구 `coupon_content.member.revokedBadge`, 못 읽으면 공통 단어 '회수'). 이름표 '쿠폰 / 회수' 와 배지 '환불 완료' 가 어긋나 현금 환불로 오해되는 것을 막는다 |
| `src/app/(solvook)/mypage/credits/page.tsx:57-75` | 원천·거래를 **회원 세션**으로 읽음(`credit_sources` 본인 SELECT 정책) | 세션 조회는 그대로 두고, 서버에서 **서비스 키**로 `list_coupon_lineage_sources(세션의 회원 id)` 를 한 번 불러(5-0 — 재지급 연결 표는 회원 권한·정책이 없어 세션으로 못 읽음) 그 id 들의 `originCategory='coupon'` 을 화면 데이터에 싣는다. 실패하면 `originCategory` 없이 그린다(그 경우 쿠폰 계통 재지급 원천은 기존처럼 '환불 완료' 배지 — 표시만 영향). 서비스 키 조회는 본인 id 한정이라 남의 원천을 볼 길이 없다. **코드 2차**(1차에서는 `originCategory` 없이 분류 `coupon` 만으로 '회수됨' 배지) |
| `src/app/legacy/mypage/credits/credits-client.tsx:197,230-244` | 옛 화면(꺼짐), 배지 197행 같은 분기 | 같은 분기만 맞춤(타입 오류 방지 수준) |
| `src/lib/point-charge-refunds-server.ts:127,169` | `REFUND_PAID_SOURCE_REQUIRED` → "결제로 충전한 크레딧만 환불…" | 원천이 coupon 이면 `coupon_content.member.refundBlocked`("쿠폰으로 받은 크레딧은 환불 대상이 아니에요"). **쿠폰 계통 재지급 원천**(system_refund)은 자격 함수가 `REFUND_REISSUED_SOURCE` 로 막으므로 기존 '자료 환불로 다시 받은 크레딧' 안내가 그대로 나온다 — **의도**(그 원천은 자료 환불로 다시 받은 것이 사실이고, 돈에는 영향 없음) |
| `src/lib/market-refunds.ts:1200-1234`, `src/lib/mypage-history-filters.ts:103-107` | 분류 표시·필터 | coupon 추가. 회원 거래 유형 필터 '충전/지급'(type `purchase`)에는 쿠폰 지급도 **의도대로 들어간다**(거래 type 이 purchase — 3-1. 쿠폰만 보려면 원천 필터 '쿠폰') |
| `src/lib/market-refunds.ts:1044,1076,1089,1149` 주문 환불 문맥 + `src/app/(admin)/admin/orders/market-exception-refund-dialog.tsx:193-194,323-401` `WithdrawnCashRefundForm` | 탈퇴 회원 주문이면 현금 정산 양식 — '낸 크레딧·환불된 누계'만 보이고 정산 금액(원)은 자유 입력 | 6-6 — 문맥에 원천 계통별 크레딧(`market_order_credit_origin_split` — 계통별 쓴 몫·환불된 몫·남은 몫)을 싣고 양식에 **남은 몫**을 나눠 보이며, 남은 몫에 쿠폰·무상·확인 불가가 있으면 확인 칸 필수. **코드 2차** |
| `src/lib/credits.ts:24,35,351` | 타입 | 분류 유니온에 `'coupon'`(손으로 쓴 타입 — 코드 1차) |
| `src/types/supabase.ts` | 생성 타입 | 새 표·함수 타입 재생성 — DB 가 있어야 만들 수 있으므로 **코드 2차**(단계 7 뒤) |
- **코드 1차·2차 나누기(배포 순서 8-5 1·3, 9절 단계 3a·3b)**: 위 표에서 **코드 2차**로 표시한 줄 — `mypage/credits/page.tsx` 의 `list_coupon_lineage_sources` 호출, `admin-member-detail-server.ts`·`users/[id]/page.tsx` 의 계통 조회와 '쿠폰 화면에서 회수' 링크, `market-refunds.ts` 문맥의 `market_order_credit_origin_split` 호출과 `WithdrawnCashRefundForm` 계통 표시(6-6), `src/types/supabase.ts` 재생성 — 은 새 DB 객체(M2·M3)를 부르거나 그것이 있어야 만들 수 있으므로 **DB 적용(단계 7) 뒤**에만 운영에 나간다. 나머지 줄은 새 DB 객체를 부르지 않는 **코드 1차**다: 분류 유니온·이름표(`credit-source-display`·`credit-transaction-display`·`admin-credit-transaction-kind`(resource_type 판정 포함)·`admin-member-detail-server.ts:51,74-80` 이름표만), 월간 통계 카드 설명, 판매 보고서 이름표·CSV 잔액 줄(키가 없으면 줄 없음)·`totals.grantCredits` 설명, 회원 화면 필터 옵션·`getTypeBadge` 거래 종류 색·분류 `coupon` + refunded '회수됨' 배지, 옛 화면 분기, 충전 환불 안내 분기, `market-refunds.ts:1200-1234`·`mypage-history-filters` 분류 표시, 그리고 `src/lib/coupon-code.ts`·`src/lib/coupon-content.ts`. 1차 코드가 `coupon_content` 를 읽을 때 키가 아직 없으면(DB 적용 전) **기존 공통 단어**로 보인다 — 오류가 아니라 정상 경로(계약 시험). 계약 시험(단계 3a)이 **1차 파일 목록에 새 DB 객체 이름 문자열**(M2·M3 의 함수·표 이름 — `list_coupon_lineage_sources`·`market_order_credit_origin_split`·`credit_source_origin_category`·`redeem_coupon`·`coupon_redemptions` 등, 생성기가 마이그레이션 파일에서 뽑은 목록)이 **없음**을 확인한다.
- 관리자 화면의 분류 이름표(판매 보고서·관리자 거래 목록)는 **지금 5개 분류가 모두 코드에 있는 관례**를 따라 코드에 둔다(내부 운영 용어). **회원에게 보이는 쿠폰 글자는 모두 `coupon_content`** 에서 온다(대표가 고침). 회원 화면이 문구를 못 읽으면 입력 칸은 숨기고, 내역 이름표는 기존 공통 단어('기타 지급'·'지급'·'회수')로 보인다 — 새 글자를 코드에 박지 않는다.
- 참고(손대지 않음): `src/lib/credits.ts:344 purchaseCredits` 는 호출하는 곳이 없어 죽은 코드로 보인다.

### 6-3. 크레딧 흐름 보고 `report_credit_flow` 변경(M3, 추가만)
1. 지급 줄·만료 줄: GROUP BY 를 `CASE WHEN s.source_category='system_refund' AND credit_source_origin_category(s.id)='coupon' THEN 'coupon_reissue' ELSE s.source_category END` 로. → 쿠폰 계통 재지급이 '자료 환불 재지급'과 섞이지 않는다.
2. 새 줄 `coupon_revoke`: `type='refund' AND resource_type='coupon_revoke' AND amount<0` 의 건수·합 — **0건이면 줄을 넣지 않는다**(옛 코드가 처음 보는 줄을 원문으로 보이는 일을 실제 회수가 생길 때까지 미룸).
3. 잔액 블록에 키 `coupon` 추가: active 이고 미만료이며 `origin_category='coupon'` 인 원천 remaining 합(= 미사용 쿠폰 크레딧, Q9). 옛 코드는 모르는 키를 무시.
4. `revoke_count_mismatch` 는 그대로(쿠폰 회수는 resource_type 이 NULL 이 아니라 세지 않음).
5. **나누지 않는 줄(Q13)**: `market_usage_*`(자료 사용)·`market_refund_restored/reissued/unrecovered`(자료 환불)·`withdrawal_forfeit`(결제 회원 탈퇴 소멸 — 운영 원문 117~122행, 원장 `type='withdrawal_forfeit'` 음수 행 합) 줄은 지금처럼 원천 계통을 따지지 않는다 — 쿠폰 계통 크레딧도 섞여 있다. 크레딧 수 보고라 돈은 섞이지 않고, 원화 가치는 `report_credit_usage_value`(쿠폰 0원)·대시보드 `couponC` 로 나눠 본다. 보고 화면 도움말에 "자료 사용·환불·탈퇴 소멸 줄에는 쿠폰 크레딧도 들어 있어요(원화 기준은 쿠폰 0원)" 를 적는다. **반영 주체: 대표 할 일**(`docs/launch-owner-todo.md` 에 항목 추가) — 대표가 판매 보고서 문구 편집 화면(`sales_report_content`)에서 위 초안 문장을 더한다. 마이그레이션은 기존 문구 키를 고치지 않는다(대표가 이미 고친 문구를 덮어쓰지 않게, 하드코딩 금지).
- `report_credit_usage_value` 는 바꾸지 않는다(이미 뿌리 `coupon`, 0원). 이름표만.

### 6-4. 대시보드 `report_market_daily` 변경(M3, 키 추가만)
- 구매 `purchases[과목][종류]` 에 `couponC` 키 추가: 주문의 `credit_consumptions` 원소 중 `credit_source_origin_category(source_id)='coupon'` 인 amount 합. 원소의 원천 id 는 **`NULLIF(COALESCE(e->>'source_id', e->>'sourceId'), '')::uuid`** 로 두 키를 모두 받는다(운영 `market_refund_allocate` 5987e703 과 같은 식 — 2026-12-02 원문 확인). 계약 시험이 이 식을 확인하고, 리허설 e 에 `sourceId` 키로 된 원소가 있는 주문을 하나 넣어 couponC 에 잡히는지 본다. 6-6 의 `market_order_credit_origin_split` 도 같은 식을 쓴다. 환불 `refunds[과목]` 에 `couponC`: 승인된 요청의 `allocated_items` 중 원천 계통이 쿠폰인 항목의 **`restored + reissued` 합**(`unrecovered` 는 뺀다).
  - 이유: 같은 함수의 환불 `c` 는 `approved_refund_credits` 이고, `market_refund_settle`(7682e648) 95행이 이를 `v_restored + v_reissued` 로 정한다(미지급 `unrecovered` 는 빠짐). `taken`(= restored + reissued + unrecovered)으로 세면 **회수된 쿠폰으로 산 자료를 '돌려주지 않음'으로 정산한 바로 그 경우**에 환불 couponC 가 실제로 돌려준 쿠폰 몫보다, 심하면 환불 c 보다 커져 대시보드의 "그중 쿠폰 크레딧"(구매 couponC − 환불 couponC)이 작게·음수로 나온다.
  - `allocated_items` 가 없는 옛 방식 요청(배정 도입 전)은 쿠폰 원천이 있을 수 없으므로 couponC 0.
  - 불변식(리허설 e): 과목마다 환불 couponC ≤ 환불 c, 구매 couponC ≤ 구매 c.
- **권한**: `couponC` 는 크레딧 값이므로 `src/lib/admin-dashboard-fields.ts` 의 `pickCell`(103~106행)이 `c` 와 똑같이 **`can.money` 일 때만** 싣는다(돈 권한 없는 직원에게 `n` 만). 계약 시험(`bundle21-dashboard-contract` 갱신)에 넣는다. 옛 코드의 `pickCell` 은 `n`·`c` 만 골라 모르는 키를 버리므로 DB 를 먼저 적용해도 새 키가 새지 않는다(확인함).
- 기존 `n`·`c` 는 그대로 → 옛 대시보드 코드 그대로 동작. 새 코드: '자료 판매(순 사용 C)' 카드 아래 "그중 쿠폰 크레딧 N C"(Q8), 도움말 문구(DB `content.helpMarket`)에 "쿠폰으로 산 자료 포함" 한 줄 — **반영 주체: 대표 할 일**(6-3 5 와 같이 `docs/launch-owner-todo.md` 에 추가, 대표가 대시보드 문구 편집에서 더함. 마이그레이션은 문구를 바꾸지 않는다).
- `report_market_item_ranking`(건수 순위)은 그대로, 도움말에만 적는다(아래 6-5).

### 6-5. 바꾸지 않아도 되는 곳(근거)
- **현금 매출**: `report_charge_daily`(461efe8a)·`report_payment_lines`(eea284e0)·대시보드 '순 충전 매출'(`src/lib/admin-dashboard-server.ts:51,171`)·매출 CSV(`src/app/api/admin/reports/export/route.ts`)는 `payment_orders`·`refund_requests` 만 집계한다. 쿠폰은 결제 주문을 만들지 않고 `payment_history` 도 쓰지 않으므로 들어갈 길이 없다.
- **대시보드 판매 순위의 C 열**: `report_market_item_ranking`(0329e9c0…)도 `sum(o.charged_credits)` 로 C 열을 만든다(운영 원문 20행대) → `src/lib/admin-dashboard-fields.ts:11` 의 '순위 C 열'에도 **쿠폰 크레딧이 섞인다**. 순위는 자료별 인기·사용 크레딧을 보는 표이고 원화 매출이 아니라서 나누지 않는다 — 빠진 집계 위치가 아니라 일부러 두는 곳이다(도움말 한 줄은 6-4 와 같은 대표 할 일).
- **회원 결제 내역** `get_my_payment_history`: `amount>0 AND plan_id IS NOT NULL` 만 — 쿠폰 무관.
- **정산**: 판매자 정산 기능이 없다(작가 지급 표·함수 없음). '매출·정산' 화면은 위 보고 4종.
- **충전 환불 계산**: 6-1 표대로 쿠폰 원천은 자격·회수·현금 계산 어디에도 들어가지 않는다. 차감 순서로 충전분 미사용 상태가 길게 유지되는 것(3-2)만 영향이며 회원에게 유리한 방향이다. 탈퇴 현금 가치는 `member_withdrawal_facts` 가 **유상 원천에만** `point_charge_cash_value`(0210c97c…)를 부르므로 쿠폰이 빠지고, 충전 환불 마무리 `finalize_point_charge_refund`(1503dbe6…)는 그 결제의 원천 1건만 refunded 로 바꾼다 — 둘 다 8-2 '그대로여야 하는 것' 배열에 넣었다.
- **자료 환불(크레딧 경로)**: 승인·부분·예외·대표 정산이 모두 크레딧만 되돌린다. **단 탈퇴한 결제 회원의 현금 정산 양식은 예외라 6-6 에서 고친다.**
- **대시보드 '최근 자료 구매'**(`src/lib/admin-dashboard-server.ts:280` `readRecentMarket`): `charged_credits` 만 보여 쿠폰으로 산 주문인지 알 수 없다. 매출 숫자가 아닌 최근 목록이라 **일부러 두는 곳**이다(순위 C 열과 같은 판단).
- **탈퇴 뒤 보고 숫자와 쿠폰 화면 합계의 차이**(원래 있던 성질): 비결제 회원이 탈퇴하면 `anonymize_member` 가 그 회원의 원천·거래·주문을 지우므로 지난 기간의 `report_credit_flow` 'grant/coupon' 줄과 대시보드 `couponC` 는 줄어든다. 쿠폰 화면 합계(`coupons.redeemed_credits`·`coupon_redemptions`)는 그대로라 두 숫자가 다를 수 있다. 돈 문제는 아니다. 쿠폰 화면 요약 카드 도움말에 "회원 탈퇴 뒤에는 판매 보고서 숫자와 다를 수 있어요" 를 적는다(관리자 내부 안내 — 코드 관례), 판매 보고서 도움말 한 줄은 6-3 5 와 같은 대표 할 일.

### 6-6. 탈퇴한 결제 회원 자료 주문의 현금 정산 — 쿠폰 몫 구분(3회차 지적, 4회차 '남은 몫' 보완 — 코드 2차 + M3 읽기 함수 하나)
- **경로**: 관리자 주문 화면 예외 환불 대화상자에서 회원이 탈퇴했으면(`context.memberWithdrawn`) `WithdrawnCashRefundForm` 이 열린다(`market-exception-refund-dialog.tsx:193-194`). 대표가 '정산 금액(원)'을 손으로 넣고 '원래 결제수단 취소/계좌 송금'으로 현금을 낸 뒤 `POST /api/admin/users/<id>/withdrawal`(`add_event`, kind `market_cash_refund`) → DB `add_withdrawn_member_event`(af7f372c…, 대표 확인·주문 소유만 검사, **금액 검사 없음**)로 기록한다. 화면에는 '낸 크레딧 N · 환불된 누계'(`:370`)만 보인다.
- **누가 해당되나**: 결제 회원뿐(비결제 회원은 `anonymize_member` 가 주문·원천을 지워 이 양식이 열릴 주문이 없다). 결제 회원도 쿠폰을 받을 수 있고, 쿠폰이 충전분보다 **먼저** 차감되므로(3-2) 쿠폰을 받은 뒤 산 자료는 대개 쿠폰 크레딧으로 결제돼 있다. 그대로 두면 대표가 쿠폰으로 산 몫까지 현금으로 낼 수 있다 → D7 위반 가능.
- **'아직 환불 안 된 몫'을 계통별로 봐야 하는 이유(4회차 지적)**: 차감은 만료가 이른 쿠폰부터 하고(3-2), 운영 `market_refund_allocate`(5987e703)는 두 루프 모두 `ORDER BY g.first_ord DESC` — **나중에 쓴 원천(충전분)부터** 되돌린다. 예: 쿠폰 5,000 + 충전 5,000 으로 산 묶음 주문에서 탈퇴 전에 받지 않은 자료 5,000 을 부분 환불하면 충전분이 먼저 복구된다. 그 뒤 탈퇴하고 하자 환불을 요청하면 **남은 5,000 은 전부 쿠폰 몫**이다. 주문 전체 차감만 나눠 보이면 '유상 5,000 / 쿠폰 5,000 / 환불된 누계 5,000' 이 되어 대표가 유상 5,000 을 근거로 현금을 낼 수 있다(D7 위반). 자료 환불은 언제나 원천 id 가 붙은 `allocated_items` 로 정산되므로(`market_refund_settle`·`settle_market_refund_by_owner` 가 모든 항목에 `source_id` 를 넣음, 배정이 못 맞춘 몫만 `source_id NULL`·reason 'unmatched' — `market_refund_allocate` 159행) 환불된 몫도 계통별로 셀 수 있다(6-4 환불 couponC 와 같은 자료).
- **고침(기존 DB 함수는 바꾸지 않고 M3 읽기 함수 하나 추가)**:
  1. M3 새 함수 `market_order_credit_origin_split(p_order_id uuid) RETURNS jsonb` — STABLE, **SECURITY DEFINER**(`SET search_path = public, pg_temp`, EXECUTE service_role 만 — 현금 정산 기록 표 `withdrawn_member_record_events` 가 운영 ACL `{postgres}` 만이라 INVOKER 로는 못 읽는다, 2026-12-02 조회). 계통 4가지(`paid` = plan_purchase 계통, `coupon` = coupon 계통, `otherFree` = admin_grant·bonus·legacy_unknown·계통을 못 찾은 원천, `unknown` = 원천 행이 없거나 원천 id 가 없는 몫)마다 `{consumed, refunded, remaining}` 을 돌려준다.
     - consumed: 그 주문 `credit_consumptions` 원소를 원천 id(두 키 — 6-4 식)별로 묶어 `credit_source_origin_category` 로 나눈 합.
     - refunded: 그 주문의 `status='approved'` `market_refund_requests.allocated_items` 의 `taken` 을 `source_id` → 계통으로 묶은 합(`market_refund_allocate` 의 `prior` 와 같은 조건 — `taken` 은 복구·재지급·미지급을 모두 포함하고, 주문의 `refund_committed_credits` 도 같은 기준으로 늘어난다). `source_id` NULL 항목과, `allocated_items` 가 없는 옛 요청 몫(= 주문 `refund_committed_credits` − 원천 id 가 있는 `taken` 합, 0 미만이면 0)은 `unknown.refunded`.
     - remaining: 계통마다 `GREATEST(consumed − refunded, 0)`. 그리고 `unknown.remaining` 에는 계통에 못 나눈 차이(`charged_credits − refund_committed_credits − 나머지 remaining 합`, 0 미만이면 0)를 더해, **remaining 합 = 주문 charged − committed** 가 늘 맞게 한다.
     - 함께 돌려주는 값: `committedCredits`(주문 값 그대로), `priorCashRefunds: {count, amountWon}` — 같은 주문에 앞서 남긴 현금 정산 기록(`withdrawn_member_record_events WHERE kind='market_cash_refund' AND ref_id = 주문 id` 의 `details->>'amount_won'` 합).
  2. `src/lib/market-refunds.ts` 주문 환불 문맥(1076·1149행 부근)이 `memberWithdrawn` 일 때만 서비스 키로 이 함수를 불러 `creditOrigin` 을 싣는다(**코드 2차** — M3 적용 뒤에만 운영 배포, 6-2 '코드 1차·2차 나누기'). 실패하면 `creditOrigin` 없이 보내고, 양식은 "크레딧 출처를 확인하지 못했어요 — 쿠폰으로 산 몫이 있을 수 있어요" 경고를 보이고 확인 칸을 필수로 한다(안전 쪽).
  3. `WithdrawnCashRefundForm` 이 **'아직 환불 안 된 몫: 유상(충전) X C / 쿠폰 계통 Y C / 그 밖의 무상 Z C / 확인 불가 U C'**(remaining 기준)를 맨 위에 보이고, 그 아래 작게 '쓴 몫'·'이미 환불된 몫'의 계통별 값과 **같은 주문에 앞서 남긴 현금 정산 기록 N건 · 합계 W원**을 보인다. remaining 의 Y+Z+U 가 1 이상이면 확인 칸 "쿠폰·무상 크레딧으로 산 몫은 현금 정산 대상이 아니에요 — 정산 금액에서 뺐습니다" 를 체크해야 기록 버튼이 켜진다(consumed 가 아니라 **remaining** 으로 판정 — 위 예에서 유상 remaining 0·쿠폰 5,000 이면 칸 필수이고, 유상 remaining 이 0 이면 "남은 몫에 유상(충전) 크레딧이 없어요" 경고도 보인다). 앞선 현금 정산 기록이 있으면 "이 주문에 이미 현금 정산 기록이 있어요" 경고. 원화 상한은 계산하지 않는다(Q16 — 현금 가치 함수 `point_charge_cash_value` 는 운영 ACL `{postgres}` 만). 기록 details 에 `credit_origin`(계통별 consumed·refunded·remaining) 스냅샷을 함께 넣는다(나중에 확인할 수 있게 — `add_withdrawn_member_event` 는 details 를 그대로 저장).
  4. 안내 문구는 DB 문구 키 `coupon_content.admin.withdrawnCashRefundNotice`·`withdrawnCashRefundConfirm`·`withdrawnCashRefundOriginUnknown`(초안은 위 따옴표 글, 7-4)로 둔다. 못 읽으면 코드의 일반 경고('크레딧 출처를 확인하세요')를 보이고 확인 칸은 그대로 필수.
- **검증**: 단계 3b `tests/bundle30-coupon-display.test.mjs` 에 양식 표시 경우(remaining 에 쿠폰 몫 있음 → 확인 칸 필수, **consumed 에는 유상이 있어도 remaining 유상 0·쿠폰 N → 칸 필수·'남은 몫에 유상 없음' 경고**, remaining 이 유상뿐 → 칸 없음, 확인 불가 U ≥ 1 → 칸 필수, 앞선 현금 정산 기록 있음 → 경고, 출처 실패 → 경고·칸 필수), 단계 5 계약 시험(문맥이 탈퇴 회원일 때만 서비스 키 RPC 를 부르는지), 리허설 e 에 `market_order_credit_origin_split` 결과 — ① 쿠폰·충전 섞인 주문의 consumed 합 = 주문 charged ② **쿠폰 5,000 + 충전 5,000 주문 → 받지 않은 자료 부분 환불 승인(충전분 먼저 복구) → 분할 결과 remaining 유상 0·쿠폰 5,000, refunded 유상 5,000** ③ remaining 합 = charged − committed ④ 서비스 역할로 불러 권한 오류 없이 `priorCashRefunds` 가 나옴(DEFINER 로 `withdrawn_member_record_events` 를 읽는지 — 시험 계정은 탈퇴 회원이 아니라 그 표에 행을 넣을 수 없으면(보호 트리거) 값 0 확인과 계약 시험의 조회 조건 확인으로 대신), 단계 9 체크리스트(시험 계정은 탈퇴시키지 않으므로 화면은 계약 시험·코드 검토로 보고, 체크리스트에는 '탈퇴 회원 주문이 있으면 양식에 계통 몫이 보이는지 — 없으면 해당 없음 기록').

---

## 7. API route·화면·문구

### 7-1. API route(모두 서버, 서비스 키 RPC)
| route | 가드 | 하는 일 |
|---|---|---|
| `POST /api/credits/coupons/redeem` | 로그인 필수 + `checkMemberConsentForApi`(관리자 ID·필수 동의·이용 정지 거부) | zod `{code: string(1~40), requestKey: uuid}` → `redeem_coupon` → 결과 코드를 `coupon_content.errors` 문구로(`{분}` 치환) → `{ok, message, credits, expiresAt, newBalance}`. 429 대신 200 + `ok:false`(화면 처리 단순) |
| `POST /api/admin/coupons` | `coupons.manage` | 만들기(대화상자가 열릴 때 `crypto.randomUUID()` 멱등 키, 성공 뒤 새 키 — 관리자 지급 대화상자와 같은 방식) |
| `POST /api/admin/coupons/[id]/codes` | `coupons.manage` | 1회용 번호 추가 |
| `POST /api/admin/coupons/[id]/take` | `coupons.distribute` | 가져가기 → 번호 원문 응답(`Cache-Control: no-store`). zod 에 담당 `{assignee: null \| {type:'admin', adminId: uuid} \| {type:'name', name: string(1~40)}}`(둘 중 하나만 — DB 가 다시 검사). 같은 멱등 키 재요청이면 `already:true`·`distributionId` 만 — 화면이 reveal route 로 이어 부름(5-3 2) |
| `POST /api/admin/coupons/[id]/distributions/[distributionId]/assignee` | `['coupons.distribute','coupons.manage']`(이 중 하나라도) | 담당 배정 변경(5-3-1) — `{expectedRevision, assignee, reason?}`. 실행자 본인인지는 DB 가 판정(4-5 표). 6판 추가 |
| `POST /api/admin/coupons/[id]/codes/cancel` | `['coupons.distribute','coupons.manage']`(이 중 하나라도 — 기존 배열 관례) | 배포 취소(폐기). 남의 번호인지는 DB 가 판정(4-5 표) |
| `POST /api/admin/coupons/[id]/codes/reveal` | `coupons.distribute` | 내가 가져간 번호 다시 보기(`no-store`, 선택 `distributionId`). 대표도 자기가 가져간 번호만(Q17) |
| `POST /api/admin/coupons/[id]/status` | `coupons.manage` | 일시 중지·재개·종료 |
| `POST /api/admin/coupons/[id]/revoke` | `coupons.manage` | 회수(쿠폰 전체/1건) → 커밋 뒤 반환 `affected` 의 회원마다 `creditRevoked` 알림(`{수량}` = 그 회원 회수량, `{사유}` = 적은 사유 — 5-8 ⑧), 그리고 회원마다 `reportCreditBalanceAfterMutation(userId, 'Coupon revoke')`(잔액 점검) |
| `GET /api/admin/coupons/[id]/revoke/preview` | `coupons.manage` | 회수 확인 대화상자를 열 때 `preview_coupon_revoke`(5-10, 쿼리 `redemptionId` 선택) → 예상 회수·회수 못 함·만료·회차 수(`no-store`, 쓰기 없음) |
| `PUT /api/admin/coupons/policy` | `coupons.limits.manage`(대표는 항상 통과 — `requireAdminApiPermission`, DB 함수가 다시 확인) | 상한·스위치(`{expectedVersion, value, reason}`). 직원 변경의 대표 알림은 DB 가 같은 거래에서 남긴다(5-9) |
| `PUT /api/admin/coupons/content` | `coupons.manage` | 회원 문구 |
- 모든 관리자 route: zod, `details.request = adminRequestMeta(request)`, DB 예외 이름 → 한글 안내 표(관리자 지급 route `:23-63` 방식), 알 수 없는 예외는 500 + 일반 안내. 새 route·page 는 `tests/admin-guard-coverage-contract.test.mjs` 의 PAGE·ROUTE 표에 넣는다(cancel·assignee route 는 배열 가드 그대로, policy route 는 `coupons.limits.manage` — 계약 시험이 4-5 표와 대조).
- 회원 route 가 `checkMemberConsentForApi` 로 거부할 때(필수 동의 미완료 `CONSENT_REQUIRED`·이용 정지·관리자 ID)는 기존 응답 모양을 그대로 돌려주고, 카드는 다른 회원 화면과 같은 기존 처리(동의 화면 이동·정지 안내 — `consent-client` 공용 처리)를 다시 쓴다. 쿠폰 카드가 따로 문구를 만들지 않는다.
- 회원 route 는 **RPC 결과를 먼저 확정하고 문구는 나중에** 붙인다. 문구를 못 읽어도 성공이면 `ok:true` + 크레딧·만료일 숫자를 돌려주고 화면이 숫자로 보인다(지급이 끝났는데 실패처럼 보이면 회원이 다시 시도하게 된다). 실패인데 문구를 못 읽으면 일반 오류 안내.

### 7-2. 관리자 화면(관리자 kit 사용 — `AdminPageHeader`·`AdminDataTable`·`AdminFilterBar`·`AdminConfirmDialog`(사유)·`AdminStatusBadge`·`AdminNotice`·`AdminMetricCard`)
- **메뉴**: `src/lib/admin-sidebar.ts` 결제 묶음 `ADMIN_PAYMENT_MENU_HREFS` 에 `/admin/coupons`, 기본 순서·기본 이름 '쿠폰'·아이콘 `coins`(기존 enum), 권한 `coupons.view`. 메뉴 이름·순서는 기존처럼 메뉴 관리 화면에서 바꿀 수 있다.
- **`/admin/coupons`(목록)**: 쿠폰 이름·종류·1장 크레딧·사용/최대·상태 배지·기간·만든 사람. 필터: 상태·종류. [쿠폰 만들기](manage) 대화상자 — 종류 선택(공용: 최대 인원 / 1회용: 번호 개수·회원당 1번 칸), 1장 크레딧, 유효일수(기본값·상한 표시), 사용 기간, 사유. 입력 중 "총 지급량 = 1장 × 최대" 와 상한을 함께 보이고 넘으면 버튼을 막는다(최종 판정은 DB).
- **`/admin/coupons/[id]`(상세)**:
  - 요약 카드: 지급 수/최대, 지급 크레딧, 회수 크레딧, 미배포·배포·사용·폐기 번호 수, **경고**: 미배포 번호 입력 시도 N건(3-7 9), 최근 24시간 실패 N건.
  - 공용: 번호 원문 표시 + [복사].
  - 1회용: 번호 목록(가림 표시·상태·**담당(배정)**·**가져간 계정(로그인 ID — 대표는 이메일, Q5)**·시각·메모·사용 시각, 끝 4자리 검색 칸 — CS 용, 1-3) — [번호 가져가기](distribute: 개수·메모·**담당** — 선택 칸 `지정 안 함 / 관리자 계정 / 이름 직접 입력`, 관리자 계정은 활성 관리자 로그인 ID 목록에서 고르고, 이름은 1~40자 입력 칸 아래 "이름·별칭만 적어 주세요 — 전화번호·계좌 같은 개인정보는 적지 마세요" 안내와 "담당은 표시용이에요 — 번호를 다시 볼 수 있는 사람은 가져간 계정뿐이에요" 안내, 사용 시작 전이면 "사용 시작: ○월 ○일" 표시, 사용 기간이 끝난 쿠폰은 버튼 막음 → 결과 대화상자: 번호 목록·[모두 복사]·[CSV 받기], "이 창을 닫으면 '내 번호 다시 보기'로만 다시 볼 수 있어요" 안내), [내 번호 다시 보기], 행 선택 후 [배포 취소](사유, "취소한 번호는 폐기되어 다시 쓸 수 없어요"), [번호 더 만들기](manage).
  - 탭 '사용 기록': 회원 이메일(열람 기록 `coupons.redemptions` 먼저, 실패하면 가림)·시각·크레딧·만료·회수 여부 + **1회용이면 번호 끝 4자리·담당(배정)·가져간 계정(로그인 ID)·배포 메모·가져간 시각**(5-10 조인 — 공용은 번호 끝 4자리만). 필터 '가져간 계정'·'담당'. 회원 링크 → 회원 상세. 탈퇴 회원은 '탈퇴 회원'으로 보인다(익명화 — 이메일 없음, 완전 삭제 — user_id 없음).
  - 탭 '배포 기록'(**담당(배정)·가져간 계정(로그인 ID)**·시각·개수·메모·그 배포의 사용/폐기/남은 수 — `list_coupon_distributions`, 5-10)·'회수 기록'(회수 합·사용·소멸·만료).
    - 배포 행의 **[담당 바꾸기]**: 그 배포의 실행자 본인(distribute)·manage·대표에게만 보인다(최종 판정은 DB). 대화상자 = 담당 선택(가져가기와 같은 칸)·사유(선택, 500자)·지금 판 번호를 함께 보내고, `REVISION_CONFLICT` 면 "다른 관리자가 먼저 바꿨어요 — 새로 고친 값을 확인해 주세요" 와 함께 목록을 다시 읽는다. 행을 펼치면 **배정 이력**(바꾼 시각·바꾼 계정·전→후·사유)이 보인다(5-10).
  - 위험 영역(분리된 카드): "마지막 중지·종료: 로그인 ID · 시각 · 사유"(Q19), [일시 중지]/[재개](대표가 중지한 쿠폰이면 직원에게 재개 버튼 대신 "대표가 중지한 쿠폰 — 재개는 대표만" 안내), [종료](되돌릴 수 없음), [지급분 회수](쿠폰 전체 — 중지 상태에서만, 확인 대화상자에 "회수 예상: 남은 쿠폰 크레딧 X · 이미 쓰거나 소멸한 Y 는 회수 못 함 · 자료 환불 재지급분 포함" 미리보기(`preview_coupon_revoke`, 5-10), "회수하는 몇 초 동안 대상 회원의 자료 구매·충전 반영이 잠깐 기다려요 — 결제가 한가한 때 누르세요" 안내(5-8 크기·시간), 사유 필수, 사유 칸 아래 **"적은 사유는 회원 알림에 그대로 보여요 — 내부 판단(예: 유출 의심)은 쓰지 마세요"** 안내 — 5-8 ⑧). 사용 기록 행의 [이 회원만 회수](같은 안내). 회수가 `partial:true` 로 끝나면 "남은 N건 — 다시 누르세요" 를 보인다.
  - 페이지 가드: `/admin/coupons`·`/admin/coupons/[id]`·`/admin/coupons/settings` 모두 `coupons.view`(4-5 표). 버튼은 권한별로 숨기거나 막고, 최종 판정은 route·DB.
- **`/admin/coupons/settings`**(페이지 가드 `coupons.view`): 상한·스위치 카드(**대표 또는 `coupons.limits.manage` 만 수정**(`hasAdminPermission(access,'coupons.limits.manage')` — 기존 `src/app/(admin)/admin/credits/page.tsx:46` 의 `CreditGrantLimitsCard canEdit` 와 같은 방식), 그 밖의 직원은 읽기. 저장에는 사유 필수, 직원 화면의 저장 버튼 위에 "저장하면 대표에게 알림이 가요" 안내, 카드 아래 '마지막 변경: 로그인 ID · 시각'. 카드 안내에 '최대 유효일수 + 충전 환불 일수 + 1 < 365' 관계와 "충전 환불 일수를 늘리기 전에 이 값을 먼저 낮추세요. 깨지면 새 쿠폰 만들기·가져가기·받기가 멈추고, 중지·회수는 그대로 돼요" 를 적는다, 4-4), 회원 문구 편집 카드(manage 만 저장, 그 밖은 읽기 — 판 번호·미리보기·자리표시 안내). `AdminSaveBar`.
- **자료 환불 대표 정산 화면**: `owner_sources` 의 원천이 회수된 쿠폰(분류 coupon/쿠폰 계통 + status refunded)이면 "회수된 쿠폰 크레딧 — '돌려주지 않음'을 권합니다. 재지급을 고르면 되돌릴 방법이 없어요" 표시(코드만, DB 변경 없음 — 10절 R5).
  - **회수 → 자료 환불 런북**(10절 R5): ① 대표 정산에서 '돌려주지 않음(미지급)' 선택 → ② `market_refund_settle` 이 `MARKET_REFUND_SHORTFALL` 경보(details 에 `user_id`)를 남긴다 → ③ 기존 결제 경보 해소(`PATCH /api/admin/payments/alerts`, 환불 화면의 경보 목록)로 그 경보를 **해소**한다(사유: "회수된 쿠폰 크레딧 — 보상 없음"). 해소하지 않으면 `member_withdrawal_facts` 의 `v_in_alerts` 가 그 회원 경보를 세어 **그 회원이 탈퇴할 수 없다**. 화면 안내 문구에 ③을 적는다.
  - ③ 의 해소 대상에는 **`CREDIT_REFUND_SOURCE_SKIPPED`** 경보도 함께 넣는다: 쿠폰을 회수한 뒤(또는 쿠폰이 만료된 뒤) 생성·커뮤니티 저장(`src/app/api/questions/*`, `generate/listboard-jobs/*`)의 실패 되돌리기가 `refund_credits`(bdfb5848)를 부르면, refunded·만료 원천을 건너뛰고 이 경보(details 에 `user_id`)를 남긴다(`20261110110000_credit_ledger_integrity.sql:227`). 같은 이유로 해소 전에는 그 회원이 탈퇴할 수 없다. 운영 보고서상 생성 기능이 꺼져 있어 가능성은 낮지만, 런북·쿠폰 회수 결과 안내에 "회수 뒤 이 회원에게 `MARKET_REFUND_SHORTFALL`·`CREDIT_REFUND_SOURCE_SKIPPED` 경보가 생기면 사유 '회수된 쿠폰 크레딧'으로 해소" 를 적는다.
- 디자인: DESIGN.md — `--studio-*` 토큰만, shadcn primitive·관리자 kit, 44px 터치 영역, 320px 가로 넘침 없음(표는 모바일 카드), 로딩·빈·오류 상태, 파괴적 버튼 분리·결과와 되돌릴 수 있는지 설명, 새 의존성 없음.

### 7-3. 회원 화면(`/mypage/credits`)
- 잔액 카드(`credits-view.tsx:372-404`) 아래 작은 카드 **'쿠폰 등록'**: 제목·설명(DB), 입력 칸(`inputMode="text"`, `autoCapitalize="characters"`, 붙여넣기 허용, 입력하면서 `XXXX-XXXX-XXXX` 모양으로 보정 — 정규화는 서버가 최종), [등록] 버튼(`min-h-11`, 처리 중 비활성), 결과 줄(성공: 초록이 아니라 아이콘+글로도 구분 — 색만으로 전달 금지; 실패: 문구). 성공 뒤 `router.refresh()` 로 잔액·내역 갱신, 입력 칸 비움, 요청 키 새로.
- 요청 키: 칸에 처음 입력할 때 `crypto.randomUUID()`, 성공하거나 번호를 바꾸면 새로.
- `coupon_policy.redeemEnabled=false` 이거나 문구를 못 읽으면 카드 자체를 숨긴다(page 서버에서 판정).
- 원천 표: 분류 이름 '쿠폰'(DB), 만료일 표시(이미 있음), 환불 칸 "쿠폰으로 받은 크레딧은 환불 대상이 아니에요"(DB). 거래 표: '쿠폰'·"쿠폰으로 크레딧 N개 받음"(DB 틀), 회수 행 '회수'. 회수된 쿠폰 원천의 상태 배지는 '환불 완료'가 아니라 **'회수됨'**(6-2).
- 동의 미완료·이용 정지·관리자 ID 로 route 가 거부하면 기존 회원 화면 공용 처리(동의 화면 이동·정지 안내)를 그대로 쓴다(7-1).
- 기존 cardClassName·controlClassName(`:84-92`) 재사용, 새 공통 컴포넌트 만들지 않음.

### 7-4. 회원 문구 초안(`coupon_content`, 대표가 클라이언트와 정해 관리자 화면에서 고침)
| 키 | 초안 |
|---|---|
| member.cardTitle | 쿠폰 등록 |
| member.cardDescription | 받은 쿠폰 번호를 넣으면 크레딧이 바로 들어와요. 쿠폰 크레딧은 유효기간이 있고, 다른 크레딧보다 먼저 쓰이며, 현금으로 환불되지 않아요. |
| member.inputLabel | 쿠폰 번호 |
| member.inputPlaceholder | 예: ABCD-EFGH-JKMN |
| member.submitLabel | 등록 |
| member.success | {쿠폰이름} 쿠폰으로 크레딧 {크레딧}개를 받았어요. {만료일}까지 쓸 수 있어요. |
| member.sourceLabel / filterLabel | 쿠폰 |
| member.revokedSourceLabel | 쿠폰 / 회수 |
| member.revokedBadge | 회수됨 |
| member.refundBlocked | 쿠폰으로 받은 크레딧은 환불 대상이 아니에요. |
| ledger.grantDescription | 쿠폰으로 크레딧 {크레딧}개 받음 |
| ledger.revokeDescription | 쿠폰 크레딧 {크레딧}개 회수 |
| admin.withdrawnCashRefundNotice | 이 주문의 크레딧 중 쿠폰·무상으로 받은 몫은 현금 정산 대상이 아니에요. 유상(충전) 몫만 정산 금액에 넣어 주세요. |
| admin.withdrawnCashRefundConfirm | 쿠폰·무상 크레딧으로 산 몫은 현금 정산 대상이 아니에요 — 정산 금액에서 뺐습니다 |
| admin.withdrawnCashRefundOriginUnknown | 크레딧 출처를 확인하지 못했어요. 쿠폰으로 산 몫이 있을 수 있어요. |
| errors.COUPON_DISABLED | 지금은 쿠폰을 등록할 수 없어요. 잠시 뒤 다시 시도해 주세요. |
| errors.COUPON_RATE_LIMITED | 잘못된 번호를 여러 번 넣어 잠시 등록이 막혔어요. {분}분 뒤에 다시 시도해 주세요. |
| errors.COUPON_CODE_FORMAT | 쿠폰 번호 형식이 맞지 않아요. 받은 번호 12자리를 다시 확인해 주세요. |
| errors.COUPON_CODE_INVALID | 사용할 수 없는 쿠폰 번호예요. 번호를 다시 확인해 주세요. |
| errors.COUPON_CODE_USED | 이미 사용된 쿠폰 번호예요. |
| errors.COUPON_UNAVAILABLE | 지금은 사용할 수 없는 쿠폰이에요(사용 기간이 아니거나 중지된 쿠폰). |
| errors.COUPON_EXHAUSTED | 준비된 수량이 모두 사용된 쿠폰이에요. |
| errors.COUPON_ALREADY_REDEEMED | 이미 받은 쿠폰이에요. |
| errors.COUPON_MEMBER_NOT_ELIGIBLE | 이 계정으로는 쿠폰을 등록할 수 없어요. 고객센터로 문의해 주세요. |
| errors.COUPON_REQUEST_CONFLICT | 요청을 처리하지 못했어요. 화면을 새로 고친 뒤 다시 시도해 주세요. |
- 자리표시(`{쿠폰이름}`·`{크레딧}`·`{만료일}`·`{분}`)는 코드가 치환하고, 저장 함수가 키마다 허용된 자리표시만 받는다.
- 문구 초안의 "다른 크레딧보다 먼저 쓰이며"는 3-2 의 차감 순서 설명이다(유효기간이 충전분보다 짧으므로 사실). 대표가 빼도 동작엔 영향 없다.

### 7-5. 작업 기록 종류(`src/lib/admin-audit-log.ts` + `tests/admin-audit-log-contract.test.mjs` `DB_FUNCTION_ACTIONS`)
10개: `coupon_create`(쿠폰 만들기), `coupon_codes_generate`(쿠폰 번호 만들기), `coupon_codes_take`(쿠폰 번호 가져가기 — details 에 처음 담당 값), `coupon_codes_distribution_cancel`(쿠폰 번호 배포 취소), `coupon_codes_reveal`(쿠폰 번호 다시 보기), **`coupon_distribution_assign`(쿠폰 배포 담당 변경 — 6판, before/after)**, `coupon_status_change`(쿠폰 중지·재개·종료), `coupon_revoke`(쿠폰 지급분 회수), `coupon_policy_update`(쿠폰 상한 설정 — 대표·`coupons.limits.manage`, before/after·changed_keys·actor_role), `coupon_content_update`(쿠폰 회원 문구).
- 관리자 알림 종류(작업 기록 아님): `coupon_policy_changed`(직원이 상한 설정을 바꿈 — 대표만, 5-9). 알림 화면은 `kind` 를 그대로 받아 그리므로(`AdminAlertEvent.kind: string`) 코드 목록 추가는 없다 — 계약 시험이 M2 의 INSERT 문자열(`required_permission` 'owner')을 확인한다.
- details 에 `name`(쿠폰 이름)을 넣어 작업 기록 화면 대상 칸에 보이게 한다. **번호 원문은 절대 넣지 않는다**(끝 4자리·개수만). 보관 기간 분류: 지급·회수와 같은 **결제 연결(5년) 쪽** 후보로 13번 보관 정책에 적는다.
- 회원 열람 기록 화면 키: `coupons.redemptions`(`src/lib/admin-member-access-log.ts`).

---

## 8. 마이그레이션·되돌리기·리허설·배포 순서

### 8-1. 파일
| 파일 | 내용 | 시간 제한 |
|---|---|---|
| M1 `supabase/migrations/20261230100000_coupon_existing_ddl_1.sql` | **[기존 표 DDL 1]** 4-1 CHECK 교체 + `system_settings` RESTRICTIVE 정책 2개 | `lock_timeout 2s`·`statement_timeout 5s`·`transaction_timeout 10s`, **새벽** |
| M2 `supabase/migrations/20261230101000_coupon_core.sql` | 새 표 9개(새 표끼리 FK만 — 배정 이력 표 포함)·인덱스·RLS·REVOKE/GRANT(시퀀스 포함)·트리거, 설정 2키 INSERT, 도우미·쿠폰 함수 전부(담당 배정 변경 `set_coupon_distribution_assignee` 포함), `replace_admin_permission_grants` 재정의(이름 4개 추가) | `lock_timeout 3s`·`statement_timeout 60s` |
| M3 `supabase/migrations/20261230102000_coupon_reports.sql` | `credit_source_origin_category`·`list_coupon_lineage_sources`·`market_order_credit_origin_split`(6-6), `report_credit_flow`·`report_market_daily` 재정의 | `lock_timeout 3s`·`statement_timeout 60s` |
| M4 `supabase/migrations/20261230103000_coupon_existing_ddl_2.sql` | **[기존 표 DDL 2]** 맨 앞 `LOCK TABLE public.credit_sources IN SHARE ROW EXCLUSIVE MODE; LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;`(이 순서 — 아래 교착 분석) 뒤 `coupon_redemptions` → `credit_sources`(credit_source_id)·`profiles`(user_id) FK 2개 `ON DELETE SET NULL` 을 같은 순서의 `ALTER TABLE … ADD CONSTRAINT` 로(빈 표라 검사 즉시) | `lock_timeout 2s`·`statement_timeout 5s`·`transaction_timeout 10s`, **새벽** |
| 되돌리기 `supabase/rollback/20261230100000_coupon_existing_ddl_1_down.sql` 외 3개 | 각 파일 역순 | 아래 8-3 |
| 리허설 `supabase/scripts/bundle30_rehearsal/{generate.mjs, a_apply.sql, b_redeem.sql, c_distribution.sql, d1_revoke_refund.sql, d2_withdrawal.sql, e_reports.sql, f_down.sql}` | 29번 방식(생성기 + `--check` 계약 시험) | 8-4 |

**파일마다 기존 표에 거는 잠금(거래가 끝날 때까지 쥔다)**
| 파일 | 기존 표 | 잠금 단계 | 그동안 막히는 경로 | 예상 시간 |
|---|---|---|---|---|
| M1 | `credit_sources` | ACCESS EXCLUSIVE(DROP/ADD CONSTRAINT) | 원천 읽기·쓰기 전부 — 잔액 조회·크레딧 화면·자료 구매·결제 반영·환불 | 밀리초(46행 검사) |
| M1 | `system_settings` | ACCESS EXCLUSIVE(CREATE POLICY ×2) | 설정 읽기 전부 — 로그인 회원 화면 문구·결제 함수의 `point_charge_policy` 읽기 | 밀리초 |
| M2 | `system_settings` | ROW EXCLUSIVE(키 2개 INSERT) | 없음(읽기·다른 키 UPDATE 와 충돌 안 함) | — |
| M2 | (함수 재정의 `replace_admin_permission_grants`) | 표 잠금 없음 | 그 함수를 동시에 부르는 권한 저장만 잠깐 | — |
| M3 | 없음(함수 재정의만) | — | 보고 함수 호출이 잠깐 | — |
| M4 | `credit_sources` → `profiles`(이 순서) | SHARE ROW EXCLUSIVE(FK 추가) | 두 표의 INSERT·UPDATE·DELETE — 차감·결제 반영·자료 환불·로그인 시 프로필 갱신(읽기·`FOR UPDATE` 는 됨) | 밀리초(빈 표 검사) |
| M4 down | `profiles` → `credit_sources`(이 순서) | **ACCESS EXCLUSIVE**(FK DROP 은 참조되는 표도 ACCESS EXCLUSIVE 로 잠근다 — PG 의 FK 트리거 제거) | **두 표의 읽기·쓰기 전부** — 로그인 회원의 거의 모든 화면·결제 반영·차감 | 밀리초 |
| M1 down | `credit_sources` → `system_settings`(M1 과 같은 순서) | ACCESS EXCLUSIVE | M1 과 같음 | 밀리초 |
| M3·M2 down | 없음(함수·새 표·설정 키 DELETE — `system_settings` ROW EXCLUSIVE) | — | — | — |

**잠금 순서와 교착 분석**(29번 `20261229100000_charge_limit_300000.sql` 머리 주석 관례 — 앱이 행을 잡는 순서대로 표를 잠가 결제 쪽이 교착 희생자가 되지 않게). 운영 `deadlock_timeout` = 1s(PG 17.11, 2026-12-02 조회)라 `lock_timeout 2s` 보다 교착 판정이 먼저 온다. PG 는 **먼저 기다리기 시작한 쪽**이 교착 검사에서 자기를 취소하므로, 결제 함수가 "먼저 기다리는 쪽"이 되는 순서를 피해야 한다. 근거는 운영 함수 원문에서 각 표를 처음 쓰는(INSERT·UPDATE·DELETE) 위치(글자 위치)를 비교한 조회다.
| 파일 | 고정 순서 | 근거 | 희생될 수 있는 쪽(모두 다시 하면 됨) |
|---|---|---|---|
| M1·M1 down | `credit_sources` AE → `system_settings` AE | 결제 취소 `process_payapp_cancellation`(e0f752c7)은 원천(314자) → 설정 도우미 `member_withdrawal_policy()`(16555자), 충전 환불 자격(원천 243 → `point_charge_refund_days()` 5088)·거절(원천 456 → 설정 2374)도 원천 먼저. 결제 반영 `payapp_fulfill_order_internal`(657bbb07)은 설정을 읽지 않는다 | 두 경우로 나뉜다. ⓐ **M1 이 먼저** `system_settings` AE 를 기다리기 시작했으면(상대가 설정을 읽는 중에 원천을 기다림) M1 자신이 교착 검사에서 취소된다 — 다시 돌리면 된다. ⓑ **상대가 먼저** 기다리기 시작했을 때만 상대가 희생되는데, 그런 상대는 설정을 먼저 읽고 원천에 닿는 함수뿐이다: `anonymize_member`(설정 493 → 원천 4032)·`member_withdrawal_facts`(253 → 3929)·`member_refund_deadlines`(287 → 815)·`grant_admin_credits`(설정 2538 → 원천 4587 — `operation_key` 멱등이라 다시 눌러도 이중 지급 없음). 탈퇴·환불 기한 계산·관리자 지급뿐이고 결제 반영은 어느 경우에도 희생되지 않는다 |
| M4 | `credit_sources` SRE → `profiles` SRE | SRE 는 `FOR UPDATE`(ROW SHARE)와 충돌하지 않는다. 두 표를 모두 쓰는 운영 DB 함수는 **전부 원천을 먼저 쓰고 profiles 를 나중에 쓴다**(조회: `payapp_fulfill_order_internal` 원천 INSERT 3625 → profiles UPDATE 4327, `grant_admin_credits` 5733 → 6252, `consume_credits` 1738 → 2578, `refund_credits` 2460 → 3242, `revoke_admin_credits` 5460 → 5816, `market_refund_settle` 986 → 2832, `anonymize_member` 10832 → 19003, `complete_manual_point_charge_refund`·`finalize_kakaopay_payment`·`finalize_point_charge_refund` 도 같음 — profiles 를 먼저 쓰는 함수 0개). 반대 순서(profiles 먼저)면 결제 반영이 'profiles FOR UPDATE → 원천 INSERT → profiles UPDATE 대기(먼저 기다림)' 로 희생자가 된다(검증 지적) | profiles 를 먼저 지우고 원천이 CASCADE 로 지워지는 **완전 삭제**(`fullDeleteMember` 의 `profiles` DELETE) — 관리자 탈퇴 처리라 다시 하면 된다 |
| M4 down | `profiles` AE → `credit_sources` AE | AE 는 `FOR UPDATE` 와도 충돌한다. 결제 반영·자료 구매·자료 환불 승인은 **profiles FOR UPDATE 를 먼저** 잡으므로 profiles 를 먼저 잠그면 그쪽은 아무것도 쥐지 않은 채 기다리기만 한다. 반대(원천 먼저)면 결제 반영이 'profiles FOR UPDATE 쥠 → 원천 대기(먼저 기다림)' 로 희생자가 된다 | profiles 를 잠그지 않고 원천을 먼저 읽은 뒤 profiles 를 읽는 읽기 함수(예: 충전 환불 자격 조회) — 읽기라 다시 하면 된다 |
| M2·M3 | 기존 표 강한 잠금 없음 | — | — |
- 리허설 사본의 잠금 순서도 같은 규칙을 따른다(8-4 표 '잠금 목록' 칸).
- 계약 시험: M1·M1 down 맨 앞의 LOCK 두 줄이 `credit_sources` → `system_settings` 순서, M4 는 `credit_sources` → `profiles` 순서(FK 추가 문장도 같은 순서), M4 down 은 `profiles` → `credit_sources` 순서인지 문자열 위치로 확인(9절 단계 1 ⑰).
- M1 을 두 파일(원천·설정)로 나누면 한 거래가 표 하나만 잡아 교착 자체가 없어지지만, 파일·리허설이 늘어나는 데 비해 위 순서 고정으로 결제 쪽 희생을 막을 수 있어 나누지 않는다.
- 그래서 강한 잠금은 **M1·M4 두 파일에만** 모으고(23번 '[기존 표 DDL]' 구역 방식, 10초 상한), 오래 걸리는 M2(함수 20여 개)는 기존 표를 강하게 잠그지 않게 만들었다(기존 표 FK 를 M4 로 뺀 이유 — 4-2 머리말). 네 파일은 **한 새벽에 파일마다 하나씩, 파일마다 한 거래로** 적용한다(8-5 2 — M1·M4 바로 앞에 '한가한지' 조회).
- **파일 안 순서(M1·M4·M1 down·M4 down 공통)**: 시간 제한 `SET LOCAL` → **사전 확인 DO 블록**(지문·제약·행 수 — 잠금 없이, 30여 개 md5 계산은 짧다) → `LOCK TABLE …`(위 순서) → **잠근 뒤 바뀌면 안 되는 것만 다시 확인**(M1: `credit_sources_source_category_check` 정의·coupon 행 0건, M4: `coupon_redemptions` 고아 참조 0건 — 사전 확인과 LOCK 사이에 바뀌었을 수 있는 값만) → DDL → **짧은 VERIFY**(그 파일이 바꾼 제약·정책·FK 만) → 커밋. 함수 지문 전체 VERIFY 는 커밋 뒤 따로 읽기 조회로 한다(강한 잠금을 쥔 시간을 최소로). M2·M3 은 강한 잠금이 없어 사전 확인 → DDL → 전체 VERIFY 를 한 거래에서 한다.
- 적용 순서 M1 → M2 → M3 → M4. M1 이 정책을 먼저 만들어 M2 가 키를 넣는 순간부터 회원·관리자 클라이언트의 직접 UPDATE 가 막힌다. M2~M4 사이에는 FK 가 없지만 `redeemEnabled=false` 이고 수령 행이 없으므로 영향 없다(M4 사전 확인이 `coupon_redemptions` 0행 또는 고아 참조 0건을 확인).

### 8-2. 사전 확인(각 파일 맨 앞 DO 블록 — 28·29번 `v_fn`·`v_con` 배열 방식)
- **바꾸는 객체(바탕 값 → 새 값)**: `credit_sources_source_category_check`(5개 값 정의 문자열), `replace_admin_permission_grants(uuid,uuid,jsonb)` `aa41cfbf523fc1a4f93aac37641476a9`, `report_credit_flow(timestamptz,timestamptz)` `3a630c89da13d32af5bab179d550369c`, `report_market_daily(timestamptz,timestamptz,text)` `2fcea147de00247be1a9043335a2cd51`. 새 값 md5 는 구현 때 계산해 VERIFY 블록에 박는다.
- **그대로여야 하는 것(전제 — 바뀌었으면 멈춤)**: `point_charge_cash_value(uuid,integer)` 0210c97c6f230c2b57e7ce000f8edf67(탈퇴 현금 가치에서 쿠폰이 빠지는 근거 — `member_withdrawal_facts` 가 유상 원천에만 부름, 6-5), `finalize_point_charge_refund(uuid,text,timestamptz,text)` 1503dbe6cde53241b7ab2e2ed17be814(원천 1건만 refunded — 6-5, 그리고 8-1 M4 교착 근거 '원천 → profiles' 순서 함수), `add_withdrawn_member_event(uuid,uuid,text,uuid,jsonb)` af7f372c04cc9669473aecc6551f64f8(6-6 현금 정산 기록 — 금액 검사 없음 전제), `consume_credits` 2c2398857d424d5522462517e26479c0, `market_refund_allocate` 5987e703f9e4be0410f44a97e0cff826, `market_refund_settle` 7682e64882413f0d31a943e3c515a492, `settle_market_refund_by_owner` 2ac88461650e13da79673e362ba0e677, `approve_market_refund` 5039e98d8060a72f40b93e5f4db00417, `credit_source_reissued_descendants` 164afc1ffe5c0d643efefa39fd3d9bcf, `credit_source_paid_root` 8e2c5a70f1892764039711586ae74a4d, `get_point_charge_refund_eligibility` 60fc28afe44e7be776c189265e87b6ec, `revoke_admin_credits` 8c1f5e5e316c18b48556c18ca9bad86f, `grant_admin_credits` dc251535d674a072f1b36ab3d78a864d, `record_admin_audit` a42b474d9d95753ffba5041acb0c1c77, `guard_withdrawn_member_credit_source` 9c10c43fe111bc071f1132909b516ea4, `member_withdrawal_facts` 5515bae5fb739403517db0a5c44bf0a7, `anonymize_member` 1346d870d3623abae580a011b0484339, `report_credit_usage_value` 7c756ce16be85b5e869be58798636e6b, `member_active_suspension(uuid)` 6bde586e0c73985d825ac5aa1b7b27e6, 그리고 6-1 표·목록이 기대는 나머지 — `checkout_market_selection(uuid,text,uuid,jsonb,uuid)` 0cda5ff7689d998cc6cf2fd213b0004d(차감 순서·원천별 차감 저장 — 3-2·6-4), `refund_credits(uuid,integer,text,uuid,text,jsonb,integer)` bdfb58486f758ba173fae2691b0f4385(비활성 원천 건너뜀 — 3-5), `get_credit_balance_snapshot(uuid)` 1c30e49ad8edb7b767af6356bda2ef8d(회원 잔액 — 3-2), `complete_manual_point_charge_refund` cb3000ac1d369700ba46b23dd97e56a3, `finalize_kakaopay_payment` b5497ec79687ae3a17bf935bd256d378, `get_manual_refund_recovery_preview` 800850daa6d214a8a158dc0d388009ed, `member_refund_deadlines` 078ef8d2158d289dfa1ec333044c64f0, `payapp_fulfill_order_internal` 657bbb07ae4b250a2697f21e2aa805e9, `guard_market_refund_reissued_sources_mutation` 81e1a184e3d0f10bbf3b9b265f63ce17, `admin_exception_market_refund` d11cc959b49136400d3df01f1393a276·`approve_market_partial_refund` 222c7849cfe61fbc81328c75be6a1f27(profiles 먼저 — C9), `request_point_charge_refund` c73ccb6ce327baa49ff8d327150ee32f(쿠폰 원천을 잠근 뒤 RAISE — 5-0 잠금 순서 근거), 5-0 교착 근거의 나머지 — `claim_point_charge_refund` d2ff0d91837f27466e471437ab2cdb26·`reject_point_charge_refund` 054283a578d4f96e61a4a30a1462e892·`resolve_payment_order_review` cbe116d85e140991d5993b5563296b37·`point_charge_hold_reissued` 8862296d46f9d774e1fad5baa4bdc52c, 8-1 잠금 순서 근거 `process_payapp_cancellation` e0f752c7759626790a2afb86eab6aee6, 3-2 불변식이 부르는 `point_charge_refund_days()` 7ab4d40c1634ade20de86517fa13cd40 (2026-12-02 운영 재조회 — 모두 일치), **4회차 추가(2026-12-02 재조회)** — 5-0 잠금 순서 (나) 근거 `quarantine_external_provider_cancellation(uuid,text,timestamptz,text)` 1836e0a7859ff7e49bd3af0693655a30·`quarantine_kakaopay_partial_cancellation(uuid,text,integer)` 2907ff25ef4f84f3507713363528f09f·`quarantine_payapp_partial_cancellation(uuid)` 1b5587b64788d8b7ac8be0c5d5fcd2be(`process_payapp_cancellation`·`complete_manual_point_charge_refund`·`finalize_point_charge_refund` 는 위에 이미 있음), 3-2 의 57일 여유 계산이 기대는 `point_charge_refund_deadline(timestamptz,integer)` a9756c29bf0bf6c5e819896715dcfcd0·`market_refund_deadline(timestamptz,integer)` c84efdd69d9bdb2e8562945e47cf885d, R11 회복 근거 `retry_payapp_fulfillment(uuid)` 93cde859327328f598e71059dcc04e6d, 리허설 역할 바꾸기 근거 `keep_admin_owner()` e068422354e723d0b0b6eecca4ae32c3(트리거 `profiles_keep_admin_owner` — 리허설 생성기 `--check` 도 같은 값을 확인), 6-6·Q18 근거 `market_refund_allocate`·`anonymize_member` 는 위에 이미 있음, `credit_transactions_type_check`·`credit_sources_status_check` 정의 문자열, `credit_sources` 참조 FK 6개의 ON DELETE 규칙(2-6). **6판 추가(2026-12-03 운영 재조회)** — `set_coupon_policy` 가 직원 변경 알림을 넣는 `admin_events` 의 모양: 열 `kind`·`severity`·`title`·`body`·`link`·`ref_table`·`ref_id`·`required_permission`(NOT NULL)·`delivery`(기본 'full')·`dedupe_key`, CHECK `admin_events_severity_check`(info·warning·critical)·`admin_events_delivery_check`(full·screen), UNIQUE `admin_events_dedupe_key_key`, 트리거 `prevent_admin_event_mutation`(UPDATE·DELETE·TRUNCATE 막음 — INSERT 는 통과). 담당 계정 확인이 읽는 `profiles` 열 `is_admin`·`admin_role`·`withdrawn_at`·`email` 존재. `replace_admin_permission_grants` 의 이름 목록에 `credits.limits.manage` 가 있고 대표만 부여·자기 부여 금지(aa41cfbf 원문 — 위 지문으로 함께 고정).
- **없어야 하는 것**: 새 표(`to_regclass` NULL), 새 함수는 **이름별 `SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON … WHERE n.nspname='public' AND p.proname = '<이름>'` = 0**(`to_regprocedure` 는 정확한 서명만 봐서 같은 이름의 다른 서명(오버로드)을 놓친다 — 2026-12-02 조회로 coupon 계열 함수·표·설정 키·권한 행 모두 0건), 설정 키 `coupon_policy`·`coupon_content`, 정책 이름 2개, `credit_sources` 의 coupon 행 0건, `admin_permission_grants` 의 `coupons.%` 권한 행 0건(`coupons.limits.manage` 포함 — 2026-12-03 조회 0건), `admin_events` 의 `kind='coupon_policy_changed'` 행 0건.
- **확장**: `pgcrypto` 있음(`gen_random_bytes`) — 함수는 `extensions.gen_random_bytes` 스키마 이름을 실제 위치로 확인해 고정.
- 적용 뒤 VERIFY: 새 함수 지문·SECURITY DEFINER·search_path·ACL(service_role 만), **재정의한 기존 함수 3개의 성질이 바탕과 같은지**(29번 VERIFY 관례 — `report_credit_flow`·`report_market_daily` 는 INVOKER(`prosecdef=false`), `replace_admin_permission_grants` 는 DEFINER, 셋 다 `proconfig` 의 search_path 와 ACL `{postgres, service_role}` 가 바탕 값 그대로), 새 표·시퀀스 RLS 켬·ACL, 설정 값 그대로, CHECK 정의, 정책 2개, FK 정책 표(4-2 ⑧) 대로의 FK(`profiles`·`credit_sources` 참조는 SET NULL 2개뿐), 권한 이름 24개(바탕 20 + `coupons.*` 4), `coupon_distributions` 의 배정 CHECK 4개·트리거 `guard_coupon_distribution_mutation`, `coupon_distribution_assignments` UNIQUE(distribution_id, revision)·추가 전용 트리거.
- 계약 시험 ⑪: 사전 확인 '그대로여야 하는 것' 배열이 **6-1 표 14개 + 그 아래 목록의 함수를 모두** 담는지 대조한다(빠지면 실패).

### 8-3. 되돌리기
- **순서(23·28번 관례)**: ① `redeemEnabled=false` → ② **코드를 30번 전으로 되돌려 배포하고 운영에 나간 것을 확인** → ③ M4 down → M3 down → M2 down → M1 down. 새 코드가 운영에 있는 채 함수·표를 지우면 관리자·회원 화면이 오류를 낸다.
- M4 down: 맨 앞 `LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE; LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;`(이 순서 — 8-1 교착 분석) 뒤 FK 2개 DROP. **두 표의 읽기까지 막으므로 새벽에만**, 같은 시간 제한(`lock_timeout 2s`·`transaction_timeout 10s`). 데이터 면에서는 언제든 안전(FK 만 없어짐).
- **모든 down 의 사전 확인(29번 down 관례)**: 되돌릴 함수·제약의 **지금 정의가 이 묶음이 만든 새 md5(VERIFY 에 박은 값)인지** 먼저 확인하고, 다르면(그 사이 다른 묶음이 고쳤으면) 멈춘다 — 남의 변경을 바탕 정의로 덮어쓰지 않게. 대상: M3 down 의 `report_credit_flow`·`report_market_daily`, M2 down 의 `replace_admin_permission_grants`, M1 down 의 `credit_sources_source_category_check`(6개 값 정의 문자열)·정책 2개, M4 down 의 FK 2개 정의. 파일 안 순서는 8-1 '파일 안 순서'와 같다(사전 확인 → LOCK → 짧은 재확인 → DDL → 짧은 VERIFY). down 도 적용과 같은 방식(파일마다 한 거래, 8-5 2)으로 돌린다. 이력 행은 **지우지 않는다**(13번 down `20261214100000_member_suspension_down.sql:11` 관례 — 다시 적용할 때 같은 거래에서 그 버전 행을 지운 뒤 마이그레이션과 이력 INSERT 를 넣는다). down 파일 머리 주석에 이 점을 적는다.
- M3 down: 두 보고 함수를 바탕 정의로(새 md5 대조 후), 도우미·읽기 함수 DROP. 언제든 안전(보고만).
- M2 down: **쿠폰 지급이 하나라도 있으면 멈춘다**(`coupon_redemptions` 행 존재 → `COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS`) — 원장에 쿠폰 원천이 남은 채 함수만 지우면 회수 수단이 사라진다. 없으면 함수·트리거·설정 키 DROP, 서로 참조하는 FK 2개(coupon_codes.redemption_id·coupon_redemptions.revocation_id) DROP CONSTRAINT 뒤 표를 만든 역순으로 DROP(`coupon_distribution_assignments` 는 `coupon_distributions` 보다 먼저), `replace_admin_permission_grants` 를 aa41cfbf 정의로(지금 정의가 M2 의 새 md5 일 때만).
  - `admin_permission_grants` 의 `coupons.*` 행(`coupons.limits.manage` 포함)은 **지우지 않는다**(28번 down 관례 — 옛 코드는 모르는 권한 값을 무시한다). `admin_events` 의 `coupon_policy_changed` 행도 지우지 않는다(추가 전용 표). 그래서 down 에 행위자가 필요 없고 작업 기록도 남기지 않는다. 다시 적용하면 그 권한이 그대로 살아난다는 점을 실행 기록에 적는다.
- M1 down: `credit_sources` 에 coupon 행이 있으면 멈춤(CHECK 를 되돌릴 수 없음). 없으면 M1 과 같은 순서로 LOCK(원천 → 설정) 뒤 5개 값으로 + 정책 2개 DROP(새벽, 같은 시간 제한).
- **시험 쿠폰을 한 번이라도 받으면(9절 단계 9) M2 down(`COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS`)과 M1 down(coupon 원천 존재)이 영구히 막힌다** — 원장은 추가 전용이라 지울 수 없다. 그 뒤의 되돌리기는 위 '쿠폰을 이미 쓴 뒤' 순서(스위치 끄기·중지·회수·코드 수정)뿐이다. 단계 9 승인 항목에 이 사실을 적는다.
- **쿠폰을 이미 쓴 뒤 문제가 생기면** 되돌리기 대신: `redeemEnabled=false`(즉시) → 해당 쿠폰 중지·회수 → 코드 수정. 이 순서를 런북에 적는다.

### 8-4. 리허설(운영 DB, `BEGIN … ROLLBACK`, 시험 계정 @test.com 만, 표지 'rh30')
**잠금과 시간(29번 관례)**: 모든 리허설 파일은 맨 앞에서 쿠폰 원천을 넣기 위해 M1 의 CHECK 교체를 사본으로 적용하므로 **ROLLBACK 까지 `credit_sources` 에 ACCESS EXCLUSIVE 를 쥔다** — 그동안 실회원의 잔액 조회·구매·결제 반영이 기다린다. 그래서:
- 파일마다 `SET LOCAL transaction_timeout = '10s'`·`statement_timeout = '8s'`·`lock_timeout = '2s'`, **결제가 한가한 시간(KST 01:00~03:00, pg_cron 시각을 비켜 — 8-5 2)에 한 파일씩**, 파일마다 바로 앞에 8-5 2 의 한가한지 조회를 보고 돌린다. 한 파일이 10초 안에 끝나도록 경우를 나눈다(d 를 d1·d2 로 나눈 이유).
- 사본은 **light 사본**: M1 의 정책 2개 구역과 그 VERIFY 는 뺀다(정책은 동작 시험에 필요 없고 `system_settings` 까지 잠그면 로그인 회원 화면 읽기가 막힌다 — 23번 방식). 정책은 a_apply 에서만 따로 적용·VERIFY 한다.
- M4(FK)는 a_apply 와 탈퇴를 보는 d2 에만 싣는다(`profiles` SHARE ROW EXCLUSIVE — 그동안 프로필 쓰기가 기다린다). 두 파일은 M1 사본으로 원천을 먼저 잡은 뒤 profiles 를 잡으므로 M4 와 같은 '원천 → profiles' 순서다.
- **f_down 은 순서가 반대여야 한다**: M4 down 은 profiles 를 원천보다 먼저 잡아야 하는데(8-1), 같은 거래 안에서 M1 사본이 원천을 먼저 잡으면 그 순서가 깨진다. 그래서 f_down 은 **파일 맨 앞에서** `LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE; LOCK TABLE public.credit_sources IN ACCESS EXCLUSIVE MODE;` 를 잡고 시작한다. 이 동안 로그인 회원의 거의 모든 화면이 기다리므로 **f_down 은 새벽에 단독으로 한 번**, 10초 상한 안에서 돈다. f_down 도 light 사본(정책 구역 없음)이고, M1 down 의 정책 DROP 구역은 이미 `system_settings` 를 쥔 a_apply 맨 끝에서 따로 확인한다.
- **기대 잠금 목록(통과 기준)** — **대조 범위는 '기존 표(이 묶음이 만들지 않은 표)에 걸린 ShareUpdateExclusive 이상의 잠금'만**이다. 리허설 안의 업무 동작이 거는 RowExclusive(M2 사본의 `system_settings` INSERT, 받기·회수의 `profiles` UPDATE, d1 의 결제 주문·자료 구매 표 쓰기 등)·RowShare(`FOR UPDATE`)·AccessShare(읽기)는 실회원 읽기·쓰기를 막지 않으므로 대조에서 뺀다. 그 범위에서: a_apply = `credit_sources` AE·SRE(M4 사본 — 같은 표에 AE 가 이미 있어 실효는 AE) → `system_settings` AE → `profiles` SRE / b·c·d1·e = `credit_sources` AE 만 / d2 = `credit_sources` AE → `profiles` SRE / f_down = `profiles` AE → `credit_sources` AE. 결과 표는 `pg_locks` 를 `mode IN ('ShareUpdateExclusiveLock','ShareLock','ShareRowExclusiveLock','ExclusiveLock','AccessExclusiveLock')` 와 '새 표 제외'로 걸러 (표, 단계) 집합을 위 목록과 대조한다. (`pg_locks` 에는 순서가 남지 않으므로 순서는 생성기 `--check` 가 사본 문자열 위치로 확인한다.)
- 사본이 원본과 다른 곳은 시간 제한 줄과 빠진 구역뿐(생성기 `--check` 가 고정).
- 각 파일의 결과 표 맨 끝에 **이 파일이 쥔 기존 표 잠금 목록**(`pg_locks` 에서 자기 거래의 relation 잠금을 읽어 표 이름·단계)과 **걸린 시간**을 남긴다. 통과 기준: 걸러 낸 잠금 목록이 위 '기대 잠금 목록'과 같고(더 많은 기존 표를 강하게 잡지 않음 — 8-1 표·교착 분석과 같은 규칙), 걸린 시간 ≤ 10초.
- **행위자 계정(리허설 c·d1 — 실제 대표·직원 계정은 행위자로 쓰지 않는다)**: 운영 관리자는 owner 4·staff 1 뿐이고 시험 계정 `@test.com` 은 5개(모두 비관리자 — 2026-12-02 건수 조회)라, 거래 안에서 시험 계정의 역할을 바꿔 쓴다. 생성기 명세: 시험 계정 T1 을 `UPDATE profiles SET is_admin=true, admin_role='owner'`(대표 역할 — `profiles_keep_admin_owner` 트리거는 대표를 **빼는** 변경만 막으므로 통과), T2·T3 를 `is_admin=true, admin_role='staff'` 로 바꾸고, 경우마다 `admin_permission_grants` 행을 postgres 로 직접 지우고 넣어 권한 조합을 바꾼다(X = T2 distribute+view+members.view, Y = T3 같은 조합, 'manage 만 있는 직원' = T3 의 행을 manage+view+members.view 로 바꿈, Z = T2 를 distribute 조합으로, S = T2 를 manage+distribute 조합으로 — 표의 순서대로 바꾸며 진행). 회원 역할 P·Q 는 T4·T5(비관리자 그대로). 모두 ROLLBACK 으로 사라진다. b·d1·d2 의 회원 A~D 는 같은 T1~T5 를 경우마다 다시 쓴다(앞 경우의 수령은 다른 쿠폰이라 섞이지 않음 — 필요하면 경우 사이에 SAVEPOINT 로 되돌림). 이 역할 UPDATE 는 시험 계정 행만 건드린다(생성기 `--check` 가 `UPDATE public.profiles` 의 대상이 `@test.com` 조건인지 확인).

| 파일 | 경우 | 통과 기준 |
|---|---|---|
| a_apply | M1(정책 포함)→M2→M3→M4 사본 적용 + VERIFY, 맨 끝에 M1 down 의 정책 DROP 구역만 실행해 정책 2개가 사라지는지 | 사전 확인·VERIFY 통과, 잠금 목록 = 위 기대 목록, 걸린 시간 기록 |
| b_redeem | (1) 공용 쿠폰 N=2, 시험 계정 A·B·C 입력 → C `COUPON_EXHAUSTED`(실패 기록 counted=false) (2) A 재입력(새 request_key) → `ALREADY_REDEEMED`, **실패 기록 없음**(소진된 뒤라도 EXHAUSTED 가 아님 — 5-6 9 (b)), 같은 request_key → `already:true` (2-1) 쿠폰을 중지한 뒤 B 가 아닌 새 시험 계정 D 가 6번 넣기 → 6번 모두 `COUPON_UNAVAILABLE`, `RATE_LIMITED` 아님(counted=false), 그 뒤 쿠폰 재개 (2-2) A 의 수령을 회수한 뒤 A 가 같은 request_key 로 재전송 → `already:true`·`revoked:true` (3) 형식·없는 번호 5번 → 6번째 `COUPON_RATE_LIMITED`(정상 번호여도) (4) `redeemEnabled=false` → `COUPON_DISABLED` (5) 관리자 계정·탈퇴 표시 계정 → `MEMBER_NOT_ELIGIBLE`, **탈퇴 요청 대기(`member_withdrawal_requests` status pending) 시험 계정 → `MEMBER_NOT_ELIGIBLE`·실패 기록 없음**(거래 안에서 대기 요청 행을 넣을 수 없으면(보호 트리거) 계약 시험의 조건 문자열 확인으로 대신) (6) 원천 분류 coupon·만료 NOT NULL·`profiles.credits` = 스냅샷 잔액·거래 행 모양 | 모두 기대 코드, 실패 기록 건수 일치 |
| c_distribution | 1회용 5개 생성 → 관리자 X 가 3개 가져가기 → Y 가 3개 요청 시 `NOT_ENOUGH`(available=2) → Y 2개 → 미배포 0 → X 의 1개 배포 취소(void) → 그 번호 입력 `CODE_INVALID` → 미배포 번호(새로 1개 생성) 입력 `CODE_INVALID`·실패 기록 reason not_distributed → 회원 P 가 배포 번호 입력 성공 → **다른 회원 Q** 가 같은 번호 입력 → `CODE_USED`·실패 기록 'used'(counted) → **같은 회원 P** 가 같은 번호를 새 request_key 로 다시 → `ALREADY_REDEEMED`·**실패 기록 없음** → P 가 Y 의 다른 번호 입력 → `ALREADY_REDEEMED`·실패 기록 'already_other_code'(counted) → 권한 없는 직원 가져가기 `ACTOR_FORBIDDEN` → manage 만 있는 직원이 X 의 번호 배포 취소 성공, distribute 만 있는 직원 Z 가 X 의 번호 취소 `CODE_NOT_YOURS` → 같은 멱등 키로 가져가기 두 번 → 두 번째 `already:true`·**번호 원문 없음**(`codes` 키 없음)·`distribution_id` 같음 → 그 배포로 다시 보기 → 번호 나옴·작업 기록 `coupon_codes_reveal` 1행 → **대표(T1)가 X 가 가져간 번호를 다시 보기 → 빈 목록**(Q17) → 사용 기간이 끝난(`redeem_ends_at` 을 지난 시각으로 둔) active 1회용 쿠폰에서 가져가기 → `COUPON_NOT_ACTIVE`·하루 합 그대로 → 대표가 쿠폰 중지 → manage 직원이 재개 → `COUPON_RESUME_OWNER_ONLY` → 대표 재개 성공 → **직원이 `one_per_member=false` 로 만들기 → `ONE_PER_MEMBER_OWNER_ONLY`**, 대표는 성공 → **직원 하루 내보내기 총량**(시험 설정 `staffDailyTotalCredits`=50,000 그대로): 직원 S 가 공용 쿠폰(1장 10,000 × 3명 = 30,000) 만들기 성공 → **대표가 만든 `one_per_member=false` 1회용 쿠폰**(1장 10,000, 번호 5개)에서 S 가 2개 가져가기 성공(합 50,000) → S 가 1개 더 가져가기 → `COUPON_STAFF_DAILY_LIMIT`(remaining=0), 번호 상태 그대로 → S 가 1회용 쿠폰 만들기·번호 추가는 하루 총량과 무관하게 성공(세지 않음) → 같은 멱등 키로 가져가기 재요청 → `already:true`, 하루 합 그대로 → 대표는 같은 쿠폰에서 가져가기 성공(세지 않음) → 사용 기록 조회(서비스 역할로 `coupon_redemptions ⟕ coupon_distributions`) → **담당 배정(6판)**: X 가 담당 = Y 계정(T3)으로 가져가기 → 배포 행 `assignee_admin_id`=T3·`assignee_admin_login` 스냅샷·revision 0, 작업 기록 details.assignee / 담당 = 이름 '시험담당'으로 가져가기 → `assignee_name` / 계정과 이름을 함께 → `COUPON_ASSIGNEE_INVALID` / 비관리자 계정(T4)·41자 이름 → `COUPON_ASSIGNEE_INVALID` / **Y(배정된 관리자)가 그 배포로 다시 보기 → 빈 목록**, Y 가 그 번호 배포 취소 → `COUPON_CODE_NOT_YOURS`(Y 에게 manage 없을 때) / X 가 담당을 이름으로 변경(revision 0 → 1) → 이력 1행(before = T3 계정·after = 이름)·작업 기록 `coupon_distribution_assign` 1행 / 같은 값으로 다시 → `already:true`·이력·작업 기록 그대로 / 옛 판 번호(0)로 다른 값 → `COUPON_ASSIGNMENT_REVISION_CONFLICT` / distribute 만 있는 Z 가 X 의 배포 담당 변경 → `COUPON_ASSIGNMENT_FORBIDDEN`, manage 직원은 성공 / postgres 로 배포 행의 `actor_login`·`note` UPDATE 시도 → 트리거 `COUPON_DISTRIBUTION_APPEND_ONLY` / X 의 하루 합은 담당과 무관하게 X 에게 셈 → **상한 설정 권한(6판)**: 권한 없는 직원 `set_coupon_policy` → `COUPON_ACTOR_FORBIDDEN` / T2 에 `coupons.limits.manage`+view+members.view 를 주고 `staffDailyTotalCredits` 를 60,000 으로 → 성공·작업 기록 before/after·`admin_events` 에 `kind='coupon_policy_changed'`·`required_permission='owner'` 1행 / 옛 version 으로 저장 → `COUPON_POLICY_VERSION_CONFLICT` / 대표(T1) 변경 → 성공·`admin_events` 행 없음 / T2 가 바꾼 뒤 S 의 하루 합 검사가 새 값(60,000)으로 됨 | 같은 번호가 두 배포에 없음(쿼리), 작업 기록 행 수, **사용 기록 결과에 그 번호의 끝 4자리·담당·가져간 관리자(X 로그인 ID)·메모가 함께 나옴**, 배정 이력 행 수 = 실제 변경 수, `admin_events` 쿠폰 행 = 직원 변경 수(ROLLBACK 으로 사라짐 — 거래 안에서만 확인). 걸린 시간이 10초를 넘으면 6판 경우(담당·상한 권한)를 `c2_assignment_policy.sql` 로 나눈다(같은 잠금 목록) |
| d1_revoke_refund | (1) 충전 원천(가짜 결제 주문, 365일)+쿠폰 1000(30일) → 자료 1000 구매(`checkout_market_selection`) → 쿠폰 원천 0·충전 원천 미사용 → `get_point_charge_refund_eligibility` allowed (2) 그 주문 자료 환불 승인 → 쿠폰분 **재지급**(system_refund + 연결) (3) 쿠폰 전체 회수(중지 후) → 재지급 자손까지 0·refunded, 원장 resource_type coupon_revoke (4) 회수 뒤 다른 쿠폰 구매 주문의 자료 환불 → `NEEDS_OWNER`(되살아나지 않음) (5) 대표 정산에서 복구 지정 → ITEMS_INVALID, 미지급 지정 → 성공·`MARKET_REFUND_SHORTFALL` 경보(user_id) 생김 (6) 회수 중지 전 시도 → `COUPON_NOT_ACTIVE` (6-1) 다른 쿠폰의 수령 id 를 `p_redemption_id` 로 넣은 1건 회수 → `COUPON_REVOKE_NOT_FOUND` (6-2) **S·D 둘 다 남은 몫이 있는 회수**: 쿠폰 2,000 으로 자료 두 개(각 1,000)를 산 주문 2개 중 하나는 자료 환불로 재지급(D 생김), 다른 하나는 남은 기간이 충분해지도록 거래 안에서 S 의 `expires_at` 을 늘린 뒤 환불 승인해 S 에 복구 → S·D 모두 remaining > 0 → 그 수령 1건 회수 → 회수 거래 행 2개의 `balance_after` 가 같고 = 회수 뒤 `profiles.credits`, 그 회원의 `get_credit_balance_snapshot` 에서 **`latest_transaction_balance` = `ledger_balance` = `profile_balance`**(거래 안에서 S 복구를 만들 수 없으면 대안: 두 주문을 모두 재지급해 D 를 두 개 만든다 — 목적은 '한 회원·한 회수에서 회수 거래 행 2개 이상') (7) 같은 멱등 키로 회수 두 번 → 두 번째 저장된 결과 (8) **회수 시간 재기**(5-8 크기): 대표가 만든 `one_per_member=false` 1회용 쿠폰 번호 50개를 시험 계정 1개가 받은 뒤 쿠폰 전체 회수, 그리고 시험 계정 여러 개(있는 만큼)가 받은 공용 쿠폰 전체 회수 — 각각 `clock_timestamp()` 차이로 걸린 시간, 반환 `affected` 가 회원별 회수량을 담고 0 인 회원이 빠지는지 | 모두 기대대로, `profiles.credits` 정합, 회수 결과의 `unrecoverable_credits` = 구매에 쓴 몫, (8) 1건당 시간 × 500 ≤ 4초(아니면 `revokeBatchSize` 기본값을 낮춰 계획서에 기록) |
| d2_withdrawal | (8) **결제 이력 없는 시험 계정**(plan_purchase 원천·결제 주문 없음 — `member_withdrawal_facts` 가 비결제로 판정하는지 먼저 확인) 이 쿠폰 받기 → 쿠폰으로 자료 구매 → 자료 환불(재지급 연결 생성) → 쿠폰 회수(회수 items 생김) → `anonymize_member` **성공**: 원천·재지급 연결(CASCADE·보호 트리거 통과) 삭제, 수령 행 `credit_source_id` NULL·`user_id` 그대로(익명화된 프로필), 회수 items 행 그대로(source_id 스냅샷) (9) 같은 조건의 다른 시험 계정에서 완전 삭제 경로(`fullDeleteMember` 와 같은 순서: 거래 행 삭제 → `profiles` DELETE) → **성공**: 수령 행 `user_id`·`credit_source_id` NULL, 수령 표 보호 트리거가 FK SET NULL 을 허용 (10) 회수 전에 탈퇴한 경우: 또 다른 비결제 시험 계정이 받기 → 비결제 익명화 → 그 수령 1건 회수 → 원천 없음 → 회수량 0, RAISE 없음, 수령 행만 회수 표시 | 탈퇴 두 경로 모두 성공, FK·트리거 위반 없음 |
| e_reports | `report_credit_flow` 에 coupon·coupon_reissue·coupon_revoke 줄·잔액 coupon, `revoke_count_mismatch` 경고 없음; **`report_credit_flow` 회귀 — 쿠폰 데이터를 만들기 전에 같은 기간(예: 최근 90일)으로 바탕 정의(거래 안 사본 적용 전)와 새 정의의 결과를 비교해 기존 줄(grant·expire·market_*·withdrawal_forfeit 등)의 건수·합과 잔액 active·pendingRefund 가 같음**(운영 system_refund 17건은 재지급 연결 0건이라 같아야 함); `report_credit_usage_value` coupon 0원; `report_market_daily` 구매 couponC = 쿠폰 사용분, **회수된 쿠폰 주문을 미지급으로 정산한 경우 환불 couponC 에 미지급분이 빠지고 환불 couponC ≤ 환불 c**, 기존 n·c 불변(적용 전후 같은 기간 비교); **`credit_consumptions` 원소 키가 `sourceId` 인 주문**도 구매 couponC 에 잡힘; `market_order_credit_origin_split`(6-6) — 충전·쿠폰이 섞인 주문의 계통별 consumed 합 = 주문 차감 합, 쿠폰 계통 재지급 원천을 쓴 주문은 coupon 쪽, **쿠폰 5,000 + 충전 5,000 주문의 부분 환불(충전분 먼저 복구) 뒤 remaining 유상 0·쿠폰 5,000**, remaining 합 = charged − committed, 서비스 역할로 불러 권한 오류 없음(6-6 검증 ①~④); `credit_source_origin_category` 에 위쪽 원천이 없는 연결(거래 안에서 연결 행만 남기고 위 원천을 지운 경우를 만들 수 없으면 계약 시험으로 대신)은 마지막으로 찾은 원천 분류; `preview_coupon_revoke` 값 = 바로 뒤 회수 결과 | 일치 |
| f_down | 맨 앞 `profiles` AE → `credit_sources` AE 잠금 후, 거래 안에서 M1(light)·M2·M3·M4 사본 적용 → M4→M3→M2→M1(CHECK 구역) down(쿠폰 행 없을 때 성공, `coupons.*` 권한 행은 남음), 쿠폰 행 있을 때 down 이 멈추는지 | 기대대로, 잠금 목록 = 위 기대 목록(`profiles` AE·`credit_sources` AE 둘뿐), 걸린 시간 ≤ 10초 |
- 역할: 서비스 키가 부르는 함수는 `SET LOCAL ROLE service_role` 로 부른다(29번 관례). postgres 로만 돌린 결과는 통과로 치지 않는다. 특히 **service_role 이 `coupon_codes` 를 직접 SELECT 하면 권한 오류**인지 확인.
- **리허설로 확인할 수 없는 것**: 두 세션 동시 실행(C1·C3·C4·C12·C13). 한 거래 안에서는 재현할 수 없다 → 5-11 잠금 순서를 계약 시험(함수 원문에서 설정 FOR SHARE → advisory → `FOR UPDATE` 순서·`SKIP LOCKED`·조건부 UPDATE·멱등 키 재조회 확인)과 코드 검토로 확인하고, 운영 적용 뒤 대표 승인을 받아 시험 쿠폰으로 동시 요청 확인(8-5 4 의 동시 요청 스크립트, 9절 단계 9).

### 8-5. 배포 순서(운영 DB 를 localhost 와 공유)
1. **코드 1차(표시만 — 4번 시험 쓰기 전에 운영 배포하는 것이 기본, 9절 단계 3a)**: **새 DB 객체를 부르지 않는 줄만** 담는다 — 6-2 '코드 1차·2차 나누기' 의 1차 목록(분류 유니온·이름표·`admin-credit-transaction-kind`(resource_type 판정 포함)·월간 통계 설명·판매 보고서 이름표·CSV 잔액 줄(키가 없으면 줄 없음)·회원 화면 필터·배지(분류만으로)·`coupon_content` 를 못 읽을 때의 기본값 처리·`coupon-code.ts`·`coupon-content.ts`). 새 분류·키가 아직 없으니 아무 영향 없음. **1차에 넣지 않는 것(코드 2차, 단계 3b)**: `list_coupon_lineage_sources` 호출(회원 크레딧 page·관리자 회원 상세), `market_order_credit_origin_split` 호출과 탈퇴 회원 현금 정산 양식 계통 표시(6-6), `src/types/supabase.ts` 재생성 — 이것들이 DB 보다 먼저 운영에 나가면 없는 함수를 불러, 특히 관리자 회원 상세는 크레딧 구역 전체가 실패로 보여 CS(원천 목록·관리자 지급 회수)가 DB 적용까지 막힌다. 계약 시험이 1차 파일 목록에 새 DB 객체 이름이 없음을 확인한다(단계 3a). 이유: 4번에서 시험 쿠폰 데이터가 생기는 순간 **운영에 배포된 옛 코드**가 그 데이터를 읽는다 — 판매 보고서 크레딧 흐름에 `coupon`·`coupon_reissue`·`coupon_revoke` 가 원문 코드값 그대로 보이고(`src/lib/sales-report.ts:467-468` 기본값이 원문이라 오류는 아님), 관리자 거래 목록은 쿠폰 지급·쿠폰 계통 회수에 분류 판정(`src/lib/admin-credit-transaction-kind.ts` `getAdminCreditTransactionKind` — 모르는 분류는 기본 '충전·지급')으로 엉뚱한 이름표를 붙인다. 월간 통계(`summarizeCreditTransactions`)는 원래 분류를 보지 않고 `type='purchase'` 를 모두 `added` 에 더하므로 값은 1차 배포와 무관하게 같고, 카드 설명에 '쿠폰'이 없는 것만 다르다(6-2). 화면 변경이라 대표가 localhost 에서 보고 push 를 정한다(로컬 확인 뒤 push 관례). **대표가 1차를 건너뛰기로 하면** 4번 실행 기록에 위 옛 화면 표시를 적고 2차 배포 전까지 그 보고 숫자를 쓰지 않는다.
2. **DB M1 → M2 → M3 → M4** (리허설 통과 → 대표 승인 → 적용 → VERIFY).
   - **금지**: `supabase db push`, `supabase migration repair`, `--include-all`. 근거: 운영 이력 표와 로컬 폴더가 크게 어긋나 있다(2026-12-02 읽기 조회 — 운영 이력 170개, 로컬 파일 버전 164개, **로컬에만 있는 버전 71개**(`0000`·`0001`·`20250101000000` … `20260901090000`), **운영에만 있는 버전 77개**). db push 는 'Remote migration versions not found' 로 멈추거나, repair·`--include-all` 로 밀면 옛 초기 스키마 파일을 운영에 다시 실행해 실결제 회원 데이터·결제 함수를 덮어쓸 수 있다. 저장소 결정도 개별 적용이다(`docs/cart-phase0-db-baseline.md:495`·`:501`, `docs/payapp-activation-plan.md:58`, `docs/cart-handoff.md:211`).
   - **방법(28·29번과 같은 개별 적용 — `docs/plan-bundle28-download-period.md:1697`, `docs/plan-bundle29-charge-limit.md:202`)**: 파일마다 실행용 사본 = `BEGIN;` + 파일 본문 + 같은 거래 안 이력 행 `INSERT INTO supabase_migrations.schema_migrations(version, name, statements) VALUES ('<버전>', '<이름>', ARRAY[<파일 원문>])`(운영 최근 5개 행과 같은 꼴 — statements 1원소, 2026-12-02 조회. 같은 버전이 이미 있으면 INSERT 가 실패해 전체 롤백) + `COMMIT;`. 실행은 SQL 편집기에 붙여 넣거나 `supabase db query --remote --yes -o json --file <실행용 사본>`. **파일마다 한 거래**이고 M1 → M2 → M3 → M4 를 하나씩 돌린다. 각 파일이 커밋된 뒤 읽기 조회로 그 파일 VERIFY(지문·제약·이력 행 1개)를 보고, 통과해야 다음 파일로 간다.
   - **한가한지 조회(M1·M4 바로 앞, 29번 runbook 관례)**: 아래가 모두 0 이어야 그 파일을 돌린다(0 이 아니면 기다렸다 다시 본다).
     ```sql
     SELECT (SELECT count(*) FROM public.payment_orders
              WHERE status IN ('preparing','ready_unknown','ready','confirming','fulfillment_pending','cancel_pending')
                AND (expires_at IS NULL OR expires_at > now())) AS orders_open,
            (SELECT count(*) FROM public.payment_orders WHERE updated_at > now() - interval '10 minutes') AS orders_touched_10m,
            (SELECT count(*) FROM public.payment_provider_transactions WHERE updated_at > now() - interval '10 minutes') AS provider_tx_touched_10m,
            (SELECT count(*) FROM public.refund_requests WHERE status = 'processing' OR updated_at > now() - interval '10 minutes') AS charge_refunds_busy,
            (SELECT count(*) FROM public.market_purchase_orders WHERE created_at > now() - interval '10 minutes') AS market_orders_10m,
            (SELECT count(*) FROM public.market_refund_requests WHERE updated_at > now() - interval '10 minutes') AS market_refunds_10m;
     ```
     (앞 네 줄은 29번에서 운영에서 돈 조회 그대로. 더한 두 줄의 열 `market_purchase_orders.created_at`·`market_refund_requests.updated_at` 은 2026-12-02 `information_schema` 로 있음을 확인.)
   - **시각(pg_cron 회피 — 2026-12-02 `cron.job` 조회)**: `admin-events-cron-history-cleanup` 18:17 UTC(= KST 03:17), `market-cleanup-daily` 19:00 UTC(= KST 04:00), `market-download-reminder-daily` 03·09·15·21시 7분 UTC(= KST 12:07·18:07·00:07·06:07), `payment-reconciliation-*-5m` 5분마다(매 5분 정각), `admin-events-remind` 매시 3·13·23·33·43·53분, `admin-events-dispatch` 15초마다(`system_settings` 를 읽음). 그래서 적용·리허설 창은 **KST 01:00~03:00** 로 하고, M1·M4·리허설 파일은 **5분 정각과 :x3 분을 1분 이상 비켜** 시작한다(10초 상한이라 충분). dispatch 는 15초마다 짧게 읽으므로 M1 이 `system_settings` AE 를 기다리면 `lock_timeout 2s` 로 취소될 수 있다 — 그때 그대로 다시 돌린다.
   - **취소되면**: `lock_timeout`·교착·`transaction_timeout` 으로 취소되면 그 파일 거래 전체(이력 행 포함)가 롤백된 것이다. 한가한지 조회를 다시 보고 **그 파일만** 다시 돌린다(앞 파일은 이미 커밋·VERIFY 됨, 각 파일 사전 확인이 '앞 파일 적용됨·이 파일 미적용' 상태를 확인하므로 순서가 꼬이지 않는다).
   - 모두 추가형이라 옛 코드가 깨지지 않는다: 새 표·함수는 옛 코드가 부르지 않음, CHECK 는 값 추가, 정책은 새 키 전용, 권한 목록은 상위 집합, 보고는 키·줄 추가(쿠폰 회수 줄은 실제 회수 전엔 안 나옴), FK 는 새 표에서만 나감. `redeemEnabled=false` 로 들어가 회원이 쓸 수 없다.
3. **localhost 빈 상태 확인(업무 데이터 쓰기 없음)**: 코드 2차(단계 3b 계통 조회·6-6 양식·타입 재생성 + 단계 4~6 route·화면·문구)를 localhost 에서 띄운다. **새 코드가 새 함수를 부르므로 반드시 DB 뒤** — 2차 코드는 단계 10 push 전까지 운영에 나가지 않는다(만들기는 DB 전에 해도 되지만 localhost 에서 돌려 보는 것은 단계 7 뒤). Claude in Chrome 으로 먼저 확인(9절 단계 8 목록) → 대표 확인. 이 단계에서는 **회원 상세·쿠폰 사용 기록 탭처럼 열람 기록(`recordMemberAccess`, 예: `src/app/(admin)/admin/users/[id]/page.tsx:105`)을 남기는 화면을 열지 않는다** — 그 확인은 4번으로 옮긴다.
4. **시험 쿠폰 확인(대표 승인 — localhost 도 운영 DB 라 쓰기가 생긴다)**: 승인받을 쓰기 목록 = ① 시험 공용 쿠폰 1개(N=2, 1장 100) ② 시험 1회용 쿠폰 1개(번호 4개, 1장 100) ③ 대표 계정으로 1회용 번호 가져가기 4개(C4 동시 확인 2개 포함 — 그중 1개는 C3 에, 1개는 배포 취소에 쓴다)·1개 배포 취소·**내 번호 다시 보기**(작업 기록 `coupon_codes_reveal` 행)·**담당 배정**(가져가기 때 관리자 계정 1번·이름 1번 지정, 그중 하나를 담당 바꾸기 1번 — 작업 기록 `coupon_distribution_assign`·배정 이력 1행) ④ `redeemEnabled` 를 잠깐 true ⑤ @test.com 시험 계정 2~3개로 받기(성공·이미 받음·잘못된 번호)와 **동시 요청 확인**(아래 스크립트) ⑥ 시험 쿠폰 중지 → 전체 회수 → 종료 ⑦ `redeemEnabled` 를 다시 false ⑧ **화면 확인에 따르는 기록 쓰기**: 쿠폰 사용 기록 탭·시험 계정의 회원 상세 열람 기록(`coupons.redemptions`·회원 상세 — 쿠폰 원천의 '쿠폰 화면에서 회수' 링크와 기존 회수 버튼 확인용). 이 동안 데이터가 있는 화면(상세·번호 목록·가져가기 결과 대화상자·사용/배포/회수 탭·회원 카드 성공/오류 문구)을 브라우저로 확인한다.
   - **대표 승인 때 함께 알릴 것**: ⑤에서 시험 쿠폰을 한 번이라도 받으면 M2 down·M1 down 이 **영구히 막혀** DB 를 30번 전으로 되돌릴 수 없다(8-3). 그 뒤 문제 대응은 스위치 끄기·중지·회수·코드 수정뿐이다.
   - **동시 요청 확인 방법**(브라우저 두 창을 손으로 누르면 실제로 겹친다는 보장이 없어 판정이 어렵다): 승인된 쓰기 범위 안에서 짧은 스크립트(저장소 밖 작업 폴더, 시험 계정 세션 쿠키 2개 / 대표 세션 1개)로 `Promise.all` 로 같은 순간에 보낸다. (C1) 공용 쿠폰에 계정 A 가 먼저 받아 1자리만 남긴 뒤 계정 B·C 가 동시에 → 기대: 성공 1·`COUPON_EXHAUSTED` 1. (C3) 대표가 가져간 1회용 번호 1개를 B·C 가 동시에 → 성공 1·`COUPON_CODE_USED` 1(이미 받은 쿠폰이면 ALREADY 계열이 되므로 C3 은 ①과 다른 쿠폰 ②로, B·C 가 ②를 처음 받는 경우로 맞춘다). (C4) 대표 세션으로 가져가기 1개씩 두 요청 동시(멱등 키 다름) → 둘 다 성공·서로 다른 번호, 또는 남은 수가 1이면 성공 1·`NOT_ENOUGH` 1. 통과 기준은 결과 불변식(한도 초과·이중 지급·같은 번호 두 배포 없음, DB 조회로 확인)이고, 두 요청의 서버 처리 시각이 겹쳤는지는 route 로그 시각으로 기록만 한다(겹치지 않아도 불변식은 같아야 한다).
   - ④ 가 안전한 근거: 이때 운영(배포된 코드)에는 아직 쿠폰 route·카드가 없어 실회원은 번호를 넣을 길이 없고, 있는 번호는 시험 쿠폰 것뿐이다. 그래도 확인이 끝나면 ⑦ 로 바로 끈다.
   - 시험분은 `coupon`·`coupon_revoke` 줄로 크레딧 흐름 보고에 남는다(지울 수 없음 — 원장 추가 전용). 실행 기록에 시험 쿠폰 id 를 적는다.
5. 대표 확인 → **대표가 push 결정**(코드 2차 운영 배포 — DB M1~M4 가 이미 운영에 있으므로 새 함수 호출이 깨지지 않는다).
6. 대표가 직원에게 `coupons.*` 권한 부여(필요 시). `coupons.limits.manage` 는 상한을 스스로 올릴 수 있는 권한이므로 꼭 필요한 직원에게만 준다(Q7·R18 — 바꾸면 대표 알림).
7. 대표가 `redeemEnabled` 켬.

---

## 9. 단계별 작업과 검증 기준

| 단계 | 작업 | 검증 기준(모두 통과해야 다음 단계) |
|---|---|---|
| 0 | 대표 확인 Q1~Q19 — **완료(2026-12-03)**: Q5(담당 배정 추가)·Q7(상한 설정을 `coupons.limits.manage` 에게도) 은 대표 답으로 바꾸고 나머지는 기본값 확정. 5회차 남은 minor 21건은 구현 때 반영 | 계획서 1-2 에 답 기록(6판) — 끝남 |
| 1 | M1·M2·M3·M4 + 되돌리기 4개 작성 | `tests/bundle30-coupon-db-contract.test.mjs` 통과: ① 새 함수 전부 SECURITY DEFINER(도우미 예외 목록)·`SET search_path = public, pg_temp`·REVOKE ALL(PUBLIC·anon·authenticated·service_role) 뒤 service_role GRANT ② 새 표 전부 RLS ENABLE·REVOKE ALL, `coupon_codes` 는 service_role GRANT 없음 ③ CHECK 6개 값 ④ 원천 INSERT 에 `'coupon'`·`expires_at` 식 포함 ⑤ `redeem_coupon` 원문에서 advisory lock → 쿠폰 FOR UPDATE → 번호 FOR UPDATE → profiles FOR UPDATE 순서 ⑥ `take_coupon_codes` 에 `SKIP LOCKED`·`status = 'available'` ⑦ 회수가 `credit_source_reissued_descendants`·`status = 'refunded'`·`resource_type` `'coupon_revoke'` 사용, profiles 잠근 뒤 수령 행 재조회, **`revoke_coupon_credits` 원문에서 잔액 재계산(`SUM(remaining_credits)`)과 `UPDATE public.profiles SET credits` 가 회수 거래 `INSERT INTO public.credit_transactions` 보다 앞**(문자열 위치)이고 회수 거래 INSERT 의 balance_after 자리가 회원별 최종 잔액 변수 하나, 1건 회수의 `coupon_id = p_coupon_id` 확인 ⑧ **FK 정책 표(4-2 ⑧) 대조**: `profiles`·`credit_sources` 를 참조하는 새 FK 는 `coupon_redemptions` 의 두 개(`ON DELETE SET NULL`, M4 파일에만)뿐, `coupon_revocation_items.source_id` 는 FK 없음, 행위자 열 FK 없음, M2 파일에 `REFERENCES public.profiles`·`REFERENCES public.credit_sources` 문자열 없음 ⑨ `replace_admin_permission_grants` 본문 = 바탕 본문 + 이름 4개(`coupons.limits.manage` 포함, 문자열 치환 대조) ⑩ 작업 기록 details 에 `code` 원문 변수가 들어가지 않음, 모든 `record_admin_audit(` 호출이 인자 9개(마지막 request id 또는 NULL)·`p_target_id` 자리에 `::text` ⑪ 사전 확인 지문 배열 ⊇ 6-1 표 14개 + 그 아래 목록 함수 + 5-0 잠금 순서 (나) 목록 함수(8-2), '없어야 하는 것'이 새 함수 이름별 `pg_proc` 건수 0 으로 확인(`to_regprocedure` 만 쓰지 않음) ⑫ M1·M4 에 `transaction_timeout`·`lock_timeout 2s`, M1 에 정책 2개·M2 에 `CREATE POLICY`·`ALTER TABLE public.system_settings` 없음 ⑬ `create_coupon` 에 대표 아닌 행위자의 `one_per_member=false` 거절. **직원 하루 총량**: `create_coupon`(공용)·`take_coupon_codes` 에 `pg_advisory_xact_lock(30002,` 와 하루 합 조회(`coupon_create` + `kind`='shared', `coupon_codes_take`)가 있고 `take_coupon_codes` 의 작업 기록 amount 가 `credits_per_redemption` 곱인지, `generate_coupon_codes` 에는 advisory 가 없는지. `redeem_coupon` 은 `pg_advisory_xact_lock(30001,`, 한 인자 `hashtext('coupon_` 형태는 어디에도 없음. `create_coupon`·`generate_coupon_codes`·`take_coupon_codes` 의 원문에서 설정 행 `FOR SHARE` 가 advisory·쿠폰 행 `FOR UPDATE` 보다 앞 ⑭ `take_coupon_codes`·`generate_coupon_codes`·`revoke_coupon_credits` 가 쿠폰 행 FOR UPDATE 뒤 멱등 키 재조회, `create_coupon` 이 advisory 30002(직원 공용) 또는 설정 행 FOR SHARE 뒤 멱등 키 재조회 ⑮ `coupons.validity_days` CHECK 1~300, `coupon_policy_value` 가 `point_charge_refund_days()` 와 `+ 1` 을 쓴 합 검사, `set_coupon_status`·`revoke_coupon_credits`·`cancel_coupon_code_distribution`·`reveal_taken_coupon_codes`·5-10 읽기 함수 원문에 `coupon_policy_value(` 가 없고 회수는 `coupon_revoke_batch_size(` 를 씀, `redeem_coupon` 이 `COUPON_POLICY_INVALID` 를 잡아 `COUPON_DISABLED` 로 돌려줌 ⑯ 시퀀스 REVOKE ⑰ **잠금 순서 문자열**(8-1): M1·M1 down 은 `LOCK TABLE public.credit_sources` 가 `LOCK TABLE public.system_settings` 보다 앞, M4 는 `credit_sources` LOCK·FK 문장이 `profiles` 보다 앞, M4 down 은 `profiles` LOCK 이 `credit_sources` LOCK 보다 앞, 리허설 생성기 `--check` 가 a_apply·d2·f_down 머리의 같은 순서를 확인 ⑱ `redeem_coupon` 판정 순서(5-6 9): 번호 상태 판정 → 같은 공용 번호 재입력 → 쿠폰 상태 → 소진 → 다른 번호 순서, `coupon_redeem_attempts.counted` CHECK 가 4-2 ⑦ 표와 같음, 자격 검사에 `member_withdrawal_requests` 의 `status = 'pending'` 조건(Q18). `take_coupon_codes` 가 `redeem_ends_at` 지남을 거절하고 멱등 재요청 반환에 `codes` 가 없음, `reveal_taken_coupon_codes` 가 대표에게도 `distributed_by = p_actor` 조건, `set_coupon_status` 의 `COUPON_RESUME_OWNER_ONLY` ⑲ 회수가 수령 id 목록(`= ANY(`)으로 다시 읽고 반환에 회원별 회수량을 싣는지 ⑳ `report_market_daily`·`market_order_credit_origin_split` 의 원천 id 식이 `COALESCE(e->>'source_id', e->>'sourceId')`, `credit_source_origin_category` 의 끊긴 연결 규칙(위 원천 행이 없으면 마지막으로 찾은 원천의 분류) ㉑ M1·M4·down 파일의 순서: 시간 제한 → 사전 확인 DO → `LOCK TABLE` → 재확인 → DDL → 짧은 VERIFY(문자열 위치), down 파일이 바꾸기 전에 새 md5 를 확인 ㉒ 마이그레이션 4개 파일에 거래 줄 `BEGIN;`·`COMMIT;`(plpgsql 본문의 `BEGIN` 은 제외)과 `schema_migrations` 에 쓰는 문장(`INSERT INTO supabase_migrations`)이 없음 — 실행용 사본에서만 붙인다(8-5 2). 머리 주석에 29번 파일 39행처럼 "이 파일은 이력 표를 쓰지 않는다(적용 절차가 기록한다)" 를 둔다. 리허설 생성기가 사본에 `schema_migrations` 를 싣지 않음(28번 관례) ㉓ **담당 배정(6판)**: `coupon_distributions` 의 배정 CHECK(계정·스냅샷 짝, 계정·이름 중 하나, 이름 1~40자·공백·제어 문자, 판 번호·변경 열 짝)와 트리거가 배정 열 밖의 변경·판 번호 +1 아닌 변경·DELETE 를 막음, `coupon_distribution_assignments` 추가 전용·UNIQUE(distribution_id, revision); `take_coupon_codes` 가 담당 인자 2개를 받고 멱등 대조에 담당 값을 넣음; `set_coupon_distribution_assignee` 가 배포 행 `FOR UPDATE` 하나만 잡고(쿠폰 행·번호 행·profiles `FOR UPDATE` 없음), 권한 조건이 `actor_id = p_actor` + distribute 또는 manage, 같은 값 `already`, 판 번호 대조, 이력 INSERT 와 작업 기록 `coupon_distribution_assign`(9개 인자 꼴); **`reveal_taken_coupon_codes`·`cancel_coupon_code_distribution` 원문과 하루 합 조회에 `assignee` 문자열이 없음**(배정이 권한·셈에 끼지 않음) ㉔ **상한 설정 권한(6판)**: `set_coupon_policy` 가 `coupon_actor_allowed(p_actor, 'coupons.limits.manage')` 로 판정(owner 전용 조건만 있지 않음), version 대조 `COUPON_POLICY_VERSION_CONFLICT`, 작업 기록 before/after, **대표가 아닐 때만** `INSERT INTO public.admin_events` 에 `required_permission` `'owner'`·dedupe 키 `'coupon_policy:'`, `save_coupon_content` 는 그대로 `coupons.manage`; `coupon_actor_allowed` 의 requires 목록에 `coupons.limits.manage` → `members.view`·`coupons.view` |
| 2 | 리허설 생성기·SQL 7개(c 를 나누면 8개 — 8-4) | `node supabase/scripts/bundle30_rehearsal/generate.mjs --check` 통과(계약 시험에 포함), 운영 리허설 7개(새벽, 한 파일씩) 결과 표가 8-4 기준 전부 통과 — 파일마다 걸러 낸 잠금 목록(기존 표의 ShareUpdateExclusive 이상) = 8-4 기대 잠금 목록, 걸린 시간 ≤ 10초, 파일마다 바로 앞 한가한지 조회 0(8-5 2)(결과를 계획서 '구현 기록'에 붙임) |
| 3a | **코드 1차(DB 전 운영 배포 가능)**: 공용 코드 `src/lib/coupon-code.ts`(정규화·표시형·가림), `src/lib/coupon-content.ts`(문구 키 목록·자리표시 치환·검증, 키가 없으면 기본값), 6-2 의 **코드 1차 줄만**(6-2 '코드 1차·2차 나누기') | `tests/bundle30-coupon-code.test.mjs`(DB 정규화와 같은 예시 표: 소문자·하이픈·공백·O/0/I/1 포함 입력, 12자 아님), `tests/bundle30-coupon-display.test.mjs`(coupon 원천·거래가 어디서도 '충전'으로 안 보임, refunded → '쿠폰 / 회수' 이름표·'회수됨' 배지(쿠폰 계통 재지급 포함 — '환불 완료' 아님), 판매 보고서 이름표·CSV '그중 쿠폰' 줄(잔액 키 없으면 줄 없음), 관리자 거래 종류), `tests/bundle30-coupon-content.test.mjs`(M2 INSERT 값의 키 = 코드 키 목록 — `admin.*` 3개 포함, 자리표시 허용 목록), 기존 `bundle23-sales-report.test.mjs` 갱신. 쿠폰 거래 배지 색이 이름표 글자가 아니라 거래 종류로 정해짐(6-2 `getTypeBadge`). `coupon_content` 키가 없을 때 이름표가 기존 공통 단어로 나옴(오류 없음). **1차 파일 목록에 새 DB 객체 이름 문자열이 없음**(이름 목록은 M2·M3 파일에서 뽑음 — `list_coupon_lineage_sources`·`market_order_credit_origin_split`·`credit_source_origin_category`·`redeem_coupon`·`coupon_redemptions` 등) |
| 3b | **코드 2차(단계 7 DB 적용 뒤, 단계 10 push 때 운영 배포)**: 6-2 의 **코드 2차 줄** — 회원 크레딧 page 의 `list_coupon_lineage_sources` → `originCategory`, 관리자 회원 상세의 계통 조회·'쿠폰 화면에서 회수' 링크, 주문 환불 문맥의 `market_order_credit_origin_split` 과 `WithdrawnCashRefundForm`(6-6), `src/types/supabase.ts` 재생성 | `tests/bundle30-coupon-display.test.mjs` 2차 경우: 쿠폰 계통 재지급 원천 '회수됨' 배지, 계통 RPC 실패 시 회원 화면은 `originCategory` 없이 그림. **관리자 회원 상세: 계통 RPC 가 예외를 내도 `readCredits` 가 그것을 잡아 `couponLineage: null` 을 돌려주고 크레딧 구역은 `failed` 가 아님**(원천 목록·잔액·기존 회수 버튼 그대로, 링크만 빠짐 — 6-2). **6-6 탈퇴 회원 현금 정산 양식**: remaining 기준 계통 몫 표시, 쿠폰·무상·확인 불가 남은 몫이 있으면 확인 칸을 체크해야 버튼이 켜짐(consumed 에 유상이 있어도 remaining 유상 0 이면 칸 필수·경고), 남은 몫이 유상뿐이면 칸 없음, 앞선 현금 정산 기록 경고, `creditOrigin` 없으면 경고·칸 필수, 기록 details 에 `credit_origin`. `npx tsc --noEmit`(재생성 타입) |
| 4 | 회원 route + 크레딧 화면 카드(**코드 2차** — 단계 4~6 은 만들기는 언제든, localhost 에서 돌려 보기는 단계 7 뒤, 운영 배포는 단계 10) | `tests/bundle30-coupon-routes-contract.test.mjs`: 회원 route 가 `checkMemberConsentForApi`·zod·requestKey·RPC 결과 우선; 카드가 `redeemEnabled` 거짓이면 렌더 안 함. `npx tsc --noEmit`, `npm run lint` |
| 5 | 관리자 route 11개(회수 미리보기 GET·담당 배정 변경 포함)·화면 3개·메뉴·권한(4개)·작업 기록 종류·열람 기록 키·탈퇴 회원 현금 정산 양식(6-6) | 계약 시험 갱신 통과: `admin-guard-coverage-contract`(PAGE·ROUTE 표 — cancel·assignee route 는 `['coupons.distribute','coupons.manage']` 배열, policy route 는 `coupons.limits.manage`, 4-5 '누가 무엇을' 표와 대조), `admin-sidebar-permission-contract`, `admin-permission-grants-contract`(:90 최신 파일 이름·:94 더한 이름 4개·:95-98 치환 대조), `admin-permissions.test`(**권한 조합 단위 시험** — `hasAdminPermission`/`requiredPermissions` 로 distribute+view+members.view 만 있는 직원이 `coupons.view` 페이지 가드를 통과, members.view 없는 조합은 실패, 권한 없는 직원은 쿠폰 메뉴·페이지·route 모두 실패, **`coupons.limits.manage`+view+members.view 직원은 상한 카드 저장 가능(`canEdit`)·그 권한이 없는 manage 직원은 읽기 전용, 대표는 항상 저장 가능**. 운영에 직원 계정이 1개뿐이고 `coupons.*` 조합을 만들려면 운영 권한 표 쓰기가 필요해 단계 8 화면 확인 대신 이 시험으로 본다), `admin-audit-log-contract`(DB_FUNCTION_ACTIONS 10개 — `coupon_distribution_assign` 포함), 열람 기록 키 시험, **담당 배정 화면 시험**(가져가기 대화상자 담당 칸 세 가지·이름 40자 제한·개인정보 안내 문구, 담당 선택 목록이 활성 관리자만·`coupons.distribute`/`manage` 없을 때 page 가 목록을 넘기지 않음, 사용 기록·번호 목록·배포 기록 표에 '담당(배정)'·'가져간 계정(로그인 ID)' 두 열, [담당 바꾸기] 가 실행자·manage·대표에게만 보임). route 예외 이름 → 한글 표에 5-0 예외 전부(계약 시험이 M2 의 RAISE 이름 목록과 대조). 주문 환불 문맥(`market-refunds.ts`)이 **탈퇴 회원일 때만** 서비스 키로 `market_order_credit_origin_split` 을 부르는지, 배포 기록 탭이 `list_coupon_distributions`·회수 대화상자가 `preview_coupon_revoke` 를 쓰는지(번호 표 직접 조회 없음) |
| 6 | 대시보드 couponC 표시·보고 이름표 | `bundle21-dashboard-contract` 갱신(couponC 없을 때 옛 표시 그대로, **`pickCell` 이 `couponC` 를 `c` 와 같이 `can.money` 일 때만 싣고 돈 권한 없는 직원 응답에 없음** — 6-4), 보고 화면 이름표 |
| 7 | DB 운영 적용(8-5 2 — `supabase db push`·`migration repair`·`--include-all` 금지, 파일마다 개별 적용) | 대표 승인 → KST 01:00~03:00(pg_cron 시각 회피)에 M1 → M2 → M3 → M4 를 **파일마다 한 거래**로 하나씩 적용(실행용 사본 = BEGIN + 본문 + 이력 행 INSERT + COMMIT). M1·M4 바로 앞 '한가한지' 조회 모두 0. 파일마다 커밋 뒤 읽기 조회로 VERIFY(지문·제약·**이력 행 정확히 1개**) 통과해야 다음 파일. 취소되면 그 파일만 다시. 끝나면 `redeemEnabled=false` 확인, 적용 중 결제 오류·잠금 대기 경보 없음, 이력 표에 30번 버전 4개만 늘었는지(다른 버전 변화 없음) 확인 |
| 8 | localhost 빈 상태 확인(8-5 3, 업무 데이터 쓰기 없음 — 열람 기록을 남기는 회원 상세·사용 기록 탭은 열지 않음) | Claude in Chrome 으로 localhost:4000 확인 후 대표 확인. 체크리스트: `/admin/coupons` 빈 목록·만들기 대화상자(열기만, 저장 안 함)·상한 표시(대표 계정으로), `/admin/coupons/settings` 읽기·문구 미리보기, 기존 직원 계정(지금 `coupons.*` 없음 — 2026-12-02 조회)으로 쿠폰 메뉴가 숨겨지고 `/admin/coupons` 가 403(그 직원 계정으로 로그인할 수 있을 때만 — 못 하면 생략), **권한 조합(distribute+view+members.view 만 있는 직원 등)·'`coupons.limits.manage` 없는 직원은 상한 읽기 전용'·'직원 저장 시 대표 알림 안내' 표시는 운영 권한 표 쓰기가 필요해 화면으로 보지 않고 단계 5 권한 조합 단위 시험으로 대신한다**, 가져가기 대화상자의 담당 칸(열기만, 저장 안 함 — 활성 관리자 목록·이름 안내), `/mypage/credits` 에서 `redeemEnabled=false` 라 카드가 **숨겨짐**, 판매 보고서·대시보드에 쿠폰 줄·키 없음(0건), 320px·데스크톱, 로딩·오류 상태 |
| 9 | 시험 쿠폰 확인(8-5 4, 대표가 쓰기 목록 ①~⑧ 승인 — 이 단계 뒤에는 M2·M1 down 이 영구히 막힌다는 점 포함). 전제: 코드 1차(**단계 3a** 의 표시 이름표만 — 3b·4~6 의 2차 코드는 아직 운영에 없음)가 운영에 배포됨(8-5 1) — 대표가 건너뛰기로 했으면 옛 화면 표시를 실행 기록에 적음 | 체크리스트: 회원 상세에서 쿠폰 원천은 '쿠폰 화면에서 회수' 링크·그 밖의 관리자 지급 원천은 기존 회수 버튼 그대로, 회수 대화상자의 '사유가 회원에게 보임' 안내, 회수 알림의 `{수량}` 이 회원별 값, 회수 뒤 시험 계정의 `get_credit_balance_snapshot` 세 값(profile·ledger·마지막 거래 잔액)이 같고 `credit_balance_mismatch` 경보가 생기지 않음(읽기 조회), 대표 계정의 '가져간 계정(로그인 ID)' 열 표시(Q5), '담당(배정)' 열(계정·이름·미지정)과 [담당 바꾸기] → 배정 이력 펼침·판 번호 충돌 안내, 쿠폰 상세 요약 카드 숫자, 공용 번호 표시·복사, 1회용 번호 목록 가림 표시·담당(배정)·가져간 계정(로그인 ID)·메모, 가져가기 결과 대화상자(번호·모두 복사·CSV·닫기 안내), 내 번호 다시 보기, 배포 취소 대화상자, 사용 기록 탭(번호 끝 4자리·담당·가져간 계정·메모가 회원과 한 줄), 배포·회수 탭, 회원 카드 성공·이미 받음·잘못된 번호 문구, 원천 표 '쿠폰'·'회수됨' 배지, 동시 요청 C1·C3·C4 결과(8-5 4 스크립트의 기대 결과·DB 불변식), 판매 보고서에 시험분 `coupon`·`coupon_revoke` 줄·CSV '그중 쿠폰', 회수 대화상자 미리보기 숫자 = 실제 회수 결과(그 사이 구매 없을 때), 배포 기록 탭의 배포별 사용·폐기·남은 수, 회원 거래 표의 쿠폰 배지 색('충전·지급'·'환불·회수' 색), 관리자 주문 화면 — 탈퇴한 결제 회원 주문이 있으면 현금 정산 양식에 계통 몫·확인 칸이 보이는지(열기만, 기록하지 않음. 없으면 '해당 없음' 기록 — 6-6), 끝나면 `redeemEnabled=false` |
| 10 | push(8-5 5) | 대표 확인 → 대표가 push 결정 → 운영 배포 확인(운영 화면 읽기만) |
| 11 | 켜기(8-5 7) | 대표가 `redeemEnabled=true` |

- 전체 공통: `node --test tests/` 전체 통과, `npx tsc --noEmit`, `npm run lint`, `npm run build`. 독립 검증 에이전트 PASS(결제 DB 계획 관례 — 지급/환불/마이그레이션 역할) 뒤 구현, 구현 뒤 다시 검증 루프.

---

## 10. 위험과 대응, 남는 한계

| # | 위험 | 대응 | 남는 것 |
|---|---|---|---|
| R1 | 다중 계정으로 공용 번호 반복 사용 | **허용(대표 결정 D6)**. 쿠폰 1개 총량(N명) 상한이 최대 손실을 묶는다 | 공용 번호의 N자리를 한 사람이 여러 계정으로 차지할 수 있다. 전화 인증 없음(이메일만 다르면 가입 가능) |
| R2 | 번호 유출(공용 번호 SNS 확산, 1회용 번호 목록 유출) | 쿠폰 일시 중지 → 회수, 전체 스위치, 미배포 입력 경고, 번호 원문 노출 최소화(가져간 계정만 — 대표도, 담당으로 배정된 관리자도 남의 번호는 못 봄, Q17·3-7 4-1), 대표가 중지한 쿠폰은 대표만 재개(Q19) | 이미 쓴 크레딧으로 산 자료는 되돌리지 않는다. 미배포 번호 입력 경고는 **쿠폰 상세 화면에서만** 보인다(관리자 알림·슬랙 연동은 이번 범위 밖 — 1-3) → 관리자가 그 화면을 열어야 안다(수동 확인) |
| R3 | 쿠폰이 먼저 쓰여 충전분 환불 자격이 오래 유지 | 의도된 설계(3-2) — 회원 유리, 현금 손해 없음(받은 현금만 돌려줌) | 회원이 "쿠폰으로 자료 사고 충전분은 환불" 을 할 수 있다(정당) |
| R4 | 관리자 실수·남용(과다 발급) | 1장·쿠폰 총량·직원 하루 내보내기 총량 상한(DB, 직원 하루 기본 50,000 = 기존 지급 한도 — 공용 쿠폰 만들기 + **가져가기**를 함께 셈, 남이 만든 쿠폰에서 가져가도 셈), 직원은 회원당 1번 쿠폰만 만듦, 상한은 대표 또는 대표가 `coupons.limits.manage` 를 준 관리자만 바꿈(직원 변경은 대표 알림 — R18), 모든 작업 기록, 권한 분리(가져가기/관리/상한 설정), 사용 기록에 가져간 계정·담당이 이어져 보임 | 상한 안의 남용(직원이 본인 회원 계정으로 쿠폰 사용, 쿠폰+관리자 지급으로 한 계정에 하루 최대 100,000 — Q12, 대표가 만든 공용 쿠폰 번호를 직원이 건네는 것 — 쿠폰마다 회원당 1번, 직원별로 낮춘 지급 한도가 쿠폰엔 안 걸림 — Q14, 하루 상한은 KST 0시 경계라 23:59·00:01 에 연달아 상한만큼 내보낼 수 있음 — 기존 지급 한도와 같은 성질, 4-4)은 기록으로만 잡힌다 — 대표가 작업 기록·사용 기록을 본다 |
| R5 | 회수 뒤 그 쿠폰으로 산 자료 환불 → 대표 정산에서 '재지급' 선택 시 회수분이 되살아남 | 회수 시 원천 refunded → 자동 처리 막힘(NEEDS_OWNER), 대표 정산은 복구 불가, 화면이 '돌려주지 않음' 권함. '돌려주지 않음' 을 고르면 `MARKET_REFUND_SHORTFALL` 경보가 생기므로 **경보 해소**까지가 런북(7-2) — 해소 전에는 그 회원이 탈퇴할 수 없다 | 대표가 의도적으로 재지급을 고르면 막지 않는다(대표 판단 존중 — DB 로 막으려면 결제 핵심 함수 `settle_market_refund_by_owner` 를 고쳐야 해 이번엔 하지 않음). **그렇게 생긴 재지급 원천은 되돌릴 수단이 없다**: 이미 회수 표시된 수령이라 쿠폰 회수로 다시 못 잡고, `revoke_admin_credits` 도 재지급 원천을 `ADMIN_REVOKE_SOURCE_MARKET_REFUND` 로 거부한다. 그래서 화면 안내에 "재지급을 고르면 되돌릴 방법이 없어요" 를 적는다 |
| R6 | 자료 환불로 쿠폰 크레딧 만료가 연장(재지급) | 자료 환불 기간 7일·받지 않은 자료만·심사가 상한 | 반복 구매·환불로 몇 번 연장 가능 |
| R7 | 쿠폰 만료 뒤 헤더 잔액 캐시가 잠시 높게 보임 | 결제·크레딧 화면은 스냅샷(만료 제외) 사용. 쿠폰 회수는 거래 행 balance_after 를 최종 잔액으로 넣어(3-3) 회수 자체로는 불일치를 만들지 않음 | 기존 충전분과 같은 성질이지만 **빈도가 늘어난다**(30일 쿠폰 만료 몫이 흔함): 헤더·마이페이지의 `hasMismatch` console 기록, 거래 행 없이 잔액만 다시 계산하는 변경(회수량 0 회수·미지급만 있는 자료 환불 정산) 뒤의 `credit_balance_mismatch` 경보(회원·하루 1건). 런북 쿠폰 절에 "만료 몫만큼의 불일치는 정상" 안내(3-2) |
| R8 | 실패 기록 표가 계속 쌓임 | 행 작음, 인덱스 | 정리 작업은 13번 보관 정책 때 |
| R9 | 탈퇴 뒤 사용 기록의 회원 표시 | 익명화(`anonymize_member`)는 profiles 를 UPDATE 하므로 `user_id` 가 익명화된 프로필을 계속 가리킨다(비결제면 `credit_source_id` 만 NULL). 완전 삭제는 profiles DELETE 라 `user_id`·`credit_source_id` 모두 NULL. 두 경우 모두 사용 수·크레딧은 남아 한도 정합 유지, 탈퇴 처리는 FK·트리거에 막히지 않음(4-2 ⑧, 리허설 d2) | 화면에는 '탈퇴 회원'으로만 보인다 — 익명화 프로필에는 이메일 등 식별 정보가 없고, 이메일 스냅샷도 따로 저장하지 않는다(개인정보 최소화 — 의도) |
| R10 | 번호 원문이 DB 에 평문 저장 | service_role 도 못 읽게 REVOKE, 함수로만, 화면 가림 | DB 소유자(postgres)·백업은 읽을 수 있다. 해시 저장은 '가져가기 때 원문 반환'과 맞지 않아 택하지 않음 |
| R11 | 회수 대상이 매우 많음 | 한 번에 `revokeBatchSize`(기본 500, 서비스 키 RPC `statement_timeout`·`lock_timeout` 각 8초 제한 안 — 리허설 d1 로 시간 확인) 수령, 나머지는 다시 누르기. 대화상자가 '결제가 한가한 때 누르세요' 안내 | 큰 회수는 여러 번. 한 번 도는 동안(수 초) 대상 회원들의 자료 구매와 **충전 결제 반영**(`payapp_fulfill_order_internal` 이 profiles FOR UPDATE 를 먼저 잡음)이 기다린다. 결제 반영이 시간 제한으로 실패해도 5분마다 도는 결제 대조 작업이 `retry_payapp_fulfillment` 로 다시 반영한다(5-8 — 충전이 몇 분 늦을 수 있음) |
| R12 | 옛 코드가 DB 뒤 잠시 도는 동안 | 모두 추가형, `redeemEnabled=false` | 없음(확인: 6-3 줄은 0건이면 안 나옴) |
| R13 | 탈퇴 회원 판정이 `forfeitFree` 에 쿠폰 포함 | 의도 — 무상 크레딧은 탈퇴로 소멸(환불정책 3-1⑥) | 없음 |
| R14 | 적용·리허설 중 기존 표 잠금으로 실회원 화면·결제가 잠깐 멈춤 | 강한 잠금은 M1·M4(새벽, 10초 상한)와 리허설(새벽, 한 파일씩, 10초 상한)에만, M2 는 기존 표 FK 를 만들지 않음(8-1 잠금 표) | 새벽에도 결제가 들어오면 그 요청이 최대 수 초 기다리거나 `lock_timeout` 으로 적용이 실패한다(다시 돌림) |
| R15 | 대표가 충전 환불 기간(`refundDays`)을 크게 늘려 쿠폰이 충전분보다 나중에 쓰일 수 있게 됨 | `coupon_policy_value()` 가 `maxValidityDays + COALESCE(point_charge_refund_days(), 7) + 1 < 365` 를 매번 확인해 깨지면 **내보내는 함수**(만들기·번호 추가·가져가기·받기)가 멈춤. 중지·회수는 이 검사에 묶이지 않아 계속 된다(3-2 3-1·4-4) | 충전 정책 화면은 이 관계를 모른다 — 환불 기간을 늘린 뒤 쿠폰이 멈추면 쿠폰 설정의 최대 유효일수를 먼저 낮춰야 한다(쿠폰 설정 화면 안내) |
| R16 | 탈퇴한 결제 회원의 자료 주문을 대표가 현금 정산할 때 쿠폰으로 산 몫까지 현금으로 냄(금액 자유 입력, DB 금액 검사 없음) | 양식에 **아직 환불 안 된 몫**을 유상·쿠폰 계통·그 밖의 무상·확인 불가로 나눠 보이고(이미 환불된 몫도 `allocated_items` 의 원천 id 로 계통별로 뺌 — 자료 환불이 충전분부터 되돌리므로 남은 몫이 쿠폰일 때가 많다), 남은 몫에 쿠폰·무상·확인 불가가 있으면 확인 칸 필수, 같은 주문의 앞선 현금 정산 기록(원)도 보임, 기록 details 에 계통 몫 스냅샷(6-6) | 원화 상한은 계산하지 않아 금액 판단은 대표에게 남는다(Q16). 배정 도입 전 옛 요청·배정이 못 맞춘 몫은 '확인 불가'로만 보인다 |
| R17 | 탈퇴 요청 대기 중인 회원이 쿠폰을 받아 탈퇴 처리가 막힘(`MEMBER_WITHDRAW_NEW_CHARGE`) | 대기 요청이 있으면 받기 거절(5-6 4, Q18) | 요청 생성과 받기가 같은 순간이면 드물게 생길 수 있다 — 돈은 새지 않고, 기존 런북대로 요청 취소 → 다시 요청 |
| R18 | `coupons.limits.manage` 를 받은 직원이 **자기 하루 상한(`staffDailyTotalCredits`)·1장·쿠폰 총량 상한을 올리고** 그만큼 내보냄, 또는 출시 전 회원 입력 스위치를 켬(Q7 확정, 6판) | ① 권한은 대표만 줄 수 있고 자기 자신에게는 못 준다(운영 `replace_admin_permission_grants` — 2026-12-03 원문 확인) ② 판 번호 대조·사유 필수 ③ 작업 기록 `coupon_policy_update`(before/after·changed_keys·actor_role) ④ **직원 변경은 같은 거래에서 대표 알림**(`admin_events`, 대표만 봄·슬랙 — 알림을 못 남기면 변경도 롤백, 5-9) ⑤ 상한 값의 DB 범위 검사(4-4 — `maxTotalCreditsPerCoupon ≤ 100,000,000` 등)는 직원·대표 같음 ⑥ 바꾼 뒤의 내보내기도 모두 작업 기록·사용 기록에 남음 ⑦ 운영 안내: 이 권한은 꼭 필요한 직원에게만, 출시 전 스위치 켜기는 대표가(8-5 6·4-4) | 상한을 올린 직원이 대표가 알림을 보기 전에 올린 만큼 내보내는 것은 **막지 못한다**(사후 발견 → 대표가 상한을 되돌리고 그 직원의 권한을 빼고 쿠폰을 중지·회수). 기존 `credits.limits.manage` 와 같은 성질이다(`docs/admin-deferred-checklist.md:70` — 그쪽은 대표 알림도 없음). 더 막으려면 '직원은 상한을 내리기만 가능' 같은 규칙을 더하는 방법이 있다(이번 범위 밖 — 대표 답이 '권한 있는 관리자도 설정'이므로 올리기도 허용) |
| R19 | 담당(배정) 이름 칸에 개인정보·사칭 이름을 적음, 또는 배정 값이 실제와 다름 | 이름 1~40자·제어 문자 금지(DB CHECK), 입력 칸 개인정보 금지 안내, 배정은 **표시용** — 책임 추적·권한·하루 상한은 고칠 수 없는 '가져간 계정'(자동 기록)이 맡음(3-7 4-1), 바꿀 때마다 작업 기록·배정 이력(전/후) | 이름은 사람이 적은 글이라 맞는지 DB 가 알 수 없다(계정 선택을 권함). 작업 기록·배정 이력에 적힌 이름은 지울 수 없다(추가 전용 — 13번 보관 정책에서 다룸) |

---

## 11. 근거(2026-12-02 조사, 운영 DB 읽기 조회만 — 회원 개인정보는 읽지 않음, 구조·설정 값·건수만)
- 원장 제약: `credit_sources_source_category_check` = 5개 값(최초 `supabase/migrations/20260415023000_add_credit_source_category.sql:55-58`), `credit_sources_status_check` = active·pending_refund·refunded, `credit_transactions_type_check` = 6개(`20261126100000_member_withdrawal.sql:260-261`), `UNIQUE(user_id, operation_key) WHERE operation_key IS NOT NULL`. 세 원장 표 RLS 켬·SELECT 정책만·anon/authenticated relacl `rxtm`.
- 차감: `consume_credits` 지문 2c239885…, `ORDER BY expires_at ASC NULLS LAST, purchased_at ASC, id ASC`. 충전 원천 만료 `approved_at + interval '1 year'`(payapp 지급). 운영 원천 **46건**: admin_grant 14(만료 NULL), plan_purchase active 10·refunded 5(365일 만료 7건), system_refund 17(만료 NULL, 재지급 연결 0건), bonus·legacy_unknown 0.
- FK(2026-12-02 재조회): `credit_sources` 를 참조하는 FK 6개 — credit_consumption·market_refund_reissued_sources·refund_requests CASCADE, credit_transactions·payment_history SET NULL, payment_orders RESTRICT. `credit_sources_user_id_fkey` → profiles CASCADE. 기본 권한 `pg_default_acl`: public 시퀀스에 anon·authenticated·service_role `rwU`. 결제 경보 해소 route `src/app/api/admin/payments/alerts/route.ts:28`(PATCH). `member_withdrawal_facts` 150~157행 `v_in_alerts` 가 `details->>'user_id'` 로 회원 경보를 셈, `market_refund_settle` 102~112행 `MARKET_REFUND_SHORTFALL`(details.user_id).
- 충전 환불: `get_point_charge_refund_eligibility` 60fc28af… — 재지급 system_refund 거부(29~32행), 분류·결제 주문 확인(35~38행), `remaining <> initial` 거부. `point_charge_policy.refundDays` = 7.
- 자료 환불: `market_refund_allocate` 5987e703… 1차 루프 `status <> 'active'` → NEEDS_OWNER(91행), 2차 복구 조건 `expires_at - now >= LEAST(expires_at - order.created_at, 30일)`(138~139행), 재지급 만료 `now + GREATEST(purchase_left, 1일)`(151행). `settle_market_refund_by_owner` 2ac88461… 복구는 `status='active'` 원천만(ITEMS_INVALID). 승인 경로 3개 모두 `profiles FOR UPDATE` 먼저.
- `credit_source_reissued_descendants` 164afc1f… (재귀 20단계), `guard_market_refund_reissued_sources_mutation`(연결 표 추가 전용).
- 탈퇴: `member_withdrawal_facts` 5515bae5… 원천 루프는 status 를 보지 않고 `remaining_credits > 0` 만(167~172행), `v_is_paid := root IS NOT NULL OR category='plan_purchase'`. `anonymize_member` 1346d870… 비결제 경로 `DELETE FROM credit_consumption/credit_transactions/credit_sources`(285~289행), profiles 는 `UPDATE`(347행). 완전 삭제 `src/lib/member-withdrawal-server.ts:386-401`(`profiles` DELETE → CASCADE).
- 보고: `report_credit_flow` 3a630c89… 지급 줄 분류별(27~31행), 대조 경고 `revoke_count_mismatch`(84~90·153~155행), 잔액 active·pending_refund(131~137행). `report_market_daily` 2fcea147… `charged_credits` 합(원천 구분 없음). `report_credit_usage_value` 7c756ce1… 뿌리 분류·plan 외 0원.
- 관리자: `replace_admin_permission_grants` aa41cfbf… 이름 20개(`20261228100000_market_download_period.sql:1313-1318`), `record_admin_audit` a42b474d…, `admin_audit_log` 추가 전용 트리거. 운영 관리자 owner 4·staff 1. `system_settings` SELECT 정책 = 모든 로그인 회원.
- 설정·확장: `admin_credit_grant_limits` = {per_day 50000, per_grant 10000}, pgcrypto 1.3·pg_cron 1.6.4 설치, 요금제 예 Starter 9,900원 = 10,000 크레딧.
- 환불정책 문서(`site_footer_content`) 3-1⑥: "무상 지급 크레딧, 이벤트 포인트, 쿠폰 등 현금 결제 없이 제공된 혜택은 환불 대상에서 제외됩니다."
- 코드: 위 6-2 표의 파일:줄, `src/lib/consent-guard-server.ts:26-57`, `src/app/api/admin/users/credits/route.ts:11-18,23-63,77`, `src/app/(solvook)/mypage/credits/page.tsx:43-46,57-75,78-114`, `src/lib/admin-sidebar.ts:25-40,84,137-179,183-225,245-287`, `src/lib/admin-audit-log.ts:4-120`, `src/components/admin/kit/`.
- 3회차 확인(2026-12-02 읽기 조회·코드): 운영 마이그레이션 이력 170개 ↔ 로컬 파일 버전 164개(로컬에만 71·운영에만 77), 최근 이력 행 5개는 statements 1원소, 이력 표 열 version·statements·name·created_by·idempotency_key·rollback. `cron.job` 7개(일정은 8-5 2). `record_admin_audit(uuid,text,text,text,uuid,integer,text,jsonb,text)` 인자 9개. `point_charge_cash_value` 0210c97c…·`credit_source_paid_root`·`credit_source_reissued_descendants` ACL `{postgres}` 만, `add_withdrawn_member_event` af7f372c…(DEFINER, service_role). `market_refund_reissued_sources` 제약 = PK(source_id)·source_id FK CASCADE·request_id FK CASCADE(`original_source_id` FK 없음). `market_refund_allocate` 원천 id 식 `NULLIF(COALESCE(e->>'source_id', e->>'sourceId'), '')::uuid`. `payapp_fulfill_order_internal` 이 `profiles … FOR UPDATE` 를 먼저 잡음. `profiles` 트리거 `profiles_keep_admin_owner`(대표를 빼는 변경만 검사)·`member_suspension_withdrawal_cleanup`, 시험 계정 `@test.com` 5개(관리자 0). 코드: `market-exception-refund-dialog.tsx:193-194,323-401`, `admin-credit-transactions-server.ts:60-66`, `admin/credits/credits-client.tsx:68,71`, `credits-view.tsx:337-347`, `payment-reconciliation-server.ts:574`, `notifications-admin.tsx:472`, 13번 down `20261214100000_member_suspension_down.sql:11`(이력 행은 down 이 지우지 않음).
- 4회차 확인(2026-12-02 읽기 조회·코드): `credit_transactions` 기본값 `id = gen_random_uuid()`·`created_at = now()`, `get_credit_balance_snapshot`(1c30e49a) `latest_transaction_balance` = `ORDER BY created_at DESC, id DESC LIMIT 1`, `market_refund_settle`(7682e648) 재지급 행 여러 개에 같은 `v_new_balance`, `src/lib/credit-balance.ts:64-92·204-214`·`src/lib/credits.ts:104-111·535`. `market_refund_allocate`(5987e703) 두 루프 `ORDER BY g.first_ord DESC`·`prior` = approved 요청 `allocated_items` 의 `taken`, 배정 못 한 몫 `source_id NULL`(159행). `withdrawn_member_record_events` ACL `{postgres}` 만, `market_cash_refund` 기록은 `ref_id`(uuid, 주문)·`details.amount_won`(`market-exception-refund-dialog.tsx:351-353`). `src/lib/admin-member-detail-server.ts:30-43`(readSection 이 예외를 잡아 구역 전체 `failed`). `anonymize_member`(1346d870) 170~179행 `MEMBER_WITHDRAW_NEW_CHARGE`, `member_withdrawal_requests_status_check`(pending·completed·canceled)·부분 UNIQUE `member_withdrawal_requests_one_pending`, 런북 `docs/admin-operations-runbook.md:1061`. `authenticator` rolconfig `statement_timeout=8s,lock_timeout=8s`. 원천 → profiles 순서 함수 6개(5-0 (나))와 추가 지문 7개(8-2). 관리자 owner 4·staff 1(권한 credits.grant·credits.view·members.view·orders.view·refunds.market). `pickCell`(`admin-dashboard-fields.ts:103-106`), `extractAdminLoginId`(`admin-accounts-shared.ts:24-26`), `tests/admin-permission-grants-contract.test.mjs:90·94·95-98`, `report_credit_flow` `withdrawal_forfeit` 줄(117~122행).
- **6판 확인(2026-12-03 읽기 조회·코드)**: `set_admin_credit_grant_limits(uuid,integer,integer)` 지문 `9726af99710998bd710b2eecb90008fd`(DEFINER, `search_path=public, pg_temp`, ACL `{postgres, service_role}`) — 행위자 = owner, 또는 staff 이면서 `admin_permission_grants` 에 `credits.limits.manage`·`credits.view` 가 모두 있을 때(탈퇴 여부는 보지 않음), 설정 행 `FOR UPDATE` → UPDATE → `record_admin_audit(…'credit_grant_limits_update','system_setting','admin_credit_grant_limits',…, {before, after}, NULL)`, 대표 알림 없음. `replace_admin_permission_grants` aa41cfbf…(재조회 일치) — 이름 하드 목록 20개에 `credits.limits.manage` 포함, 부여 행위자는 owner 만(`FOR SHARE`), 자기 부여 `ADMIN_PERMISSION_SELF_NOT_ALLOWED`. `record_admin_audit` a42b474d…(일치). `admin_credit_grant_limits` = {per_day 50000, per_grant 10000}, `credits.limits.manage` 부여 행 0건, `coupons.%` 권한 행 0건, `coupon%` 표·`admin_events` 쿠폰 행 0건. `admin_events` 열·CHECK(severity·delivery)·UNIQUE(dedupe_key)·트리거 `prevent_admin_event_mutation`, `delivery` 기본값 'full'. 대표 전용 알림 선례 `required_permission: 'owner'`(`src/lib/admin-audit-log-server.ts:65`·`src/lib/member-withdrawal-server.ts:243`), DB 트리거 알림 선례 `admin_event_on_sales_switch_changed`(제목·본문 틀을 함수 안에 둠). 코드: `src/lib/admin-permissions.ts:32-36`(`credits.limits.manage` requires `['credits.view']`, `limits: {}`), `src/app/api/admin/users/credits/limits/route.ts:17`(`requireAdminApiPermission('credits.limits.manage')`), `src/app/(admin)/admin/credits/page.tsx:46`(`canEdit`), `src/lib/admin-accounts-server.ts:41-88`(관리자 목록 — profiles `is_admin`), `docs/admin-deferred-checklist.md:70`(권한 받은 직원은 자기 한도도 올릴 수 있음).
- 조사 원본(작업 폴더, 저장소 밖): `scratchpad/coupon/inv-ledger.md`·`inv-refund.md`·`inv-admin.md`, 함수 원문 사본 `scratchpad/coupon/db/*.sql`·`defs/*.sql`.

---

## 검증 기록

| 회차 | 날짜 | 검증 역할 | 판정 | 막는 지적 | 보완 |
|---|---|---|---|---|---|
| 1 | 2026-12-02 | 지급(원장·동시성) | FAIL | 2 | 2판에서 전부 반영(아래 G1·G2, minor 10건 중 9건 반영·1건 확인 사항) |
| 1 | 2026-12-02 | 환불(충전·자료 환불·회수) | FAIL | 2 | 2판에서 전부 반영(R1·R2, minor 7건 반영·1건 확인 사항) |
| 1 | 2026-12-02 | 마이그레이션(사전 확인·되돌리기·배포 순서) | FAIL | 3 | 2판에서 전부 반영(M1~M3, minor 9건 반영) |
| 1 | 2026-12-02 | 기능(요구사항·화면) | FAIL | 3 | 2판에서 전부 반영(F1~F3, minor 7건 반영·1건 확인 사항) |
| 2 | 2026-12-02 | 지급(원장·동시성) | FAIL | 1 | 3판에서 반영(G3, minor 9건 모두 반영) |
| 2 | 2026-12-02 | 환불(충전·자료 환불·회수) | PASS | 0 | minor 6건 반영, 확인 사항 1건 기록 |
| 2 | 2026-12-02 | 마이그레이션(사전 확인·되돌리기·배포 순서) | FAIL | 1 | 3판에서 반영(M4, minor 7건 반영·1건 확인 사항) |
| 2 | 2026-12-02 | 기능(요구사항·화면) | PASS | 0 | minor 9건 반영, 확인 사항 1건 기록 |
| 3 | 2026-12-02 | 지급(원장·동시성) | PASS | 0 | 4판에서 minor 6건 반영, 확인 사항 1건 기록 |
| 3 | 2026-12-02 | 환불(충전·자료 환불·회수) | FAIL | 1 | 4판에서 반영(R3 — 탈퇴 회원 현금 정산 6-6), minor 6건 반영·확인 사항 1건 기록 |
| 3 | 2026-12-02 | 마이그레이션(사전 확인·되돌리기·배포 순서) | FAIL | 1 | 4판에서 반영(M5 — db push 금지·개별 적용), minor 7건 반영·확인 사항 1건 기록 |
| 3 | 2026-12-02 | 기능(요구사항·화면) | PASS | 0 | 4판에서 minor 7건 반영, 확인 사항 1건 기록 |
| 4 | 2026-12-02 | 지급(원장·동시성) | FAIL | 1 | 5판에서 반영(G4 — 회수 거래 행 balance_after·순서), minor 6건 반영·확인 사항 1건 기록 |
| 4 | 2026-12-02 | 환불(충전·자료 환불·회수) | FAIL | 1 | 5판에서 반영(R4 — 탈퇴 회원 현금 정산을 '남은 몫' 계통별로), minor 2건 반영·확인 사항 2건 기록 |
| 4 | 2026-12-02 | 마이그레이션(사전 확인·되돌리기·배포 순서) | FAIL | 1 | 5판에서 반영(M6 — 코드 1차·2차 파일 나누기, 단계 3a·3b), minor 6건 반영·확인 사항 1건 기록 |
| 4 | 2026-12-02 | 기능(요구사항·화면) | PASS | 0 | 5판에서 minor 8건 반영, 확인 사항 1건 기록 |
| 5 | 2026-12-02 | 지급(원장·동시성) | PASS | 0 | minor 5건 — 아래 '5회차 남은 minor'(구현 때 반영) |
| 5 | 2026-12-02 | 환불(충전·자료 환불·회수) | PASS | 0 | minor 4건 — 아래 |
| 5 | 2026-12-02 | 마이그레이션(사전 확인·되돌리기·배포 순서) | PASS | 0 | minor 5건 — 아래, 확인 사항 1건(운영 대조 일치) |
| 5 | 2026-12-02 | 기능(요구사항·화면) | PASS | 0 | minor 7건 — 아래, 확인 사항 1건(요구 1~9 모두 반영) |
| 6판 | 2026-12-03 | (대표 답 반영 — 독립 검증 전) | — | — | Q5 담당 배정·Q7 상한 설정 권한(`coupons.limits.manage`) 추가, Q1~Q19 확정. 아래 '6판 변경' |

**계획 확정(5회차 4관점 모두 PASS, 막는 지적 0). 2026-12-03 대표 답으로 Q1~Q19 확정 — 6판에서 새로 넣은 설계(담당 배정·상한 설정 권한)는 검증 루프 관례대로 독립 검증을 다시 돌린다.**

### 6판 변경(2026-12-03 대표 답 — "Q5 의 가져간 사람은 또는 관리자가 ID 또는 이름을 배정할 수도 있게, Q7 기본 상한은 제안대로 하고 권한 있는 관리자가 설정할 수 있게, 나머지는 제안대로")
| 대표 답 | 바뀐 곳 | 내용 |
|---|---|---|
| Q5 담당 배정 | 0절 4·6·요약, 1-1 D5, 1-2 Q5, 3-7 2·3·4·4-1·8·비교 표, 4-2 ④(배정 열·CHECK·트리거)·④-2(배정 이력 표 — 새 표 9개)·⑧ FK 표·만드는 순서, 4-3, 4-5 두 표, 5-0(예외 이름·잠금 순서), 5-3(인자 2개·멱등·작업 기록), **5-3-1 새 함수 `set_coupon_distribution_assignee`**, 5-5, 5-10, 5-11 C17·C18, 7-1(take zod·새 route), 7-2(열 "담당(배정)"+"가져간 계정(로그인 ID)", 담당 칸·[담당 바꾸기]·이력), 7-5(작업 기록 10개), 8-1·8-2·8-3·8-4 c·8-5 4 ③, 9절 ㉓·단계 5·8·9, 10절 R2·R19 | 실행자 자동 기록은 그대로, 담당은 관리자 계정 또는 이름(1~40자) — 가져가기 때 지정·나중에 변경(실행자·manage·대표, 사유 선택, 매번 작업 기록, 이력 표에 전/후). **배정은 권한을 주지 않는다**(다시 보기·배포 취소·하루 상한은 실행자 기준 — 근거 3-7 4-1) |
| Q7 상한 설정 권한 | 0절 7·변경 객체(권한 4개), 1-2 Q2·Q7·Q12·Q15, 4-4, 4-5(권한 표·누가 무엇을 표·이름 4개), 5-0 예외, 5-9 `set_coupon_policy`(행위자 규칙·대표 알림), 5-11 C11·C11-1, 7-1 policy route 가드, 7-2 설정 카드, 7-5, 8-2(admin_events 전제·권한 행 0건·이름 24개), 8-3, 8-4 c, 8-5 6, 9절 ⑨·㉔·단계 5·8, 10절 R4·R18, 11절 | 기본 상한 값은 5판 제안값 그대로. 바꾸는 사람 = 대표 또는 `coupons.limits.manage`(requires `members.view`·`coupons.view`). 선례 `set_admin_credit_grant_limits`(9726af99…)와 같은 꼴 + 탈퇴 관리자 거부·판 번호·사유·**직원 변경 시 대표 알림**(같은 거래). 회원 문구 편집은 계획 그대로 `coupons.manage` |
| 나머지 Q | 1-2 머리·각 행 '확정' | 5판 기본값 그대로 확정 |
| 5회차 minor 21건 | 아래 절 | 구현 때 반영(대표 2026-12-03 확인). 그중 '9절 단계 0 의 Q1~Q16 → Q1~Q19' 는 6판에서 이미 고침 |
- 계획서와 다르게 한 곳 없음(구현 전 — '구현 기록' 절은 구현 때 만든다).

### 5회차 남은 minor(계획서 본문은 고치지 않음 — 구현 때 반영하고 구현 검증에서 다시 거른다. 대표 2026-12-03: 구현 때 반영 확정)
- 지급
  - 5-6 10번: 자격 검사와 profiles FOR UPDATE 사이에 완전 삭제가 커밋되면 FK 위반 RAISE(500) → "행을 못 찾으면 `COUPON_MEMBER_NOT_ELIGIBLE` 결과(세지 않음)" 분기 추가.
  - 5-1: 같은 멱등 키 동시 생성은 `create_operation_key` UNIQUE 가 막는다 → `coupons` INSERT 만 unique_violation 예외 블록으로 감싸고, 번호·묶음·작업 기록은 그 뒤에 둔다.
  - 5-8: 여러 회차 전체 회수 중(`partial:true`)에는 재개 버튼을 막거나 "회수가 끝나지 않았어요" 경고를 보인다.
  - 5-8: 회수 회차가 쿠폰 행을 잡은 동안 받기는 lock_timeout 으로 500 이 될 수 있다 → 회원 route 는 일반 오류 안내, 전체 회수 전 일시 중지 안내를 7-1 에 한 줄.
  - 5-6 15번: 원장 설명 문구를 못 읽으면 설명 NULL 로 진행(RAISE 하지 않음)으로 정한다.
- 환불
  - 7-2: 자료 환불 대표 정산 화면 `src/app/(admin)/admin/refunds/market-refunds-client.tsx:466`·`src/lib/market-refunds.ts:1200-1234` 를 6-2 표에 추가(coupon 분류 판정은 1차, 계통 판정은 2차).
  - 7-4: 문구 초안 '다른 크레딧보다 먼저 쓰이며' → '유효기간이 짧은 크레딧부터 쓰여요'.
  - 6-2: 관리자 크레딧 월간 카드 '충전·지급'에 "원화 매출은 판매 보고서·대시보드 순 충전 매출" 설명 추가.
  - 6-6: 연결 없는 system_refund 는 `otherFree` 로 보낸다고 매핑 표에 명시.
- 마이그레이션
  - M2 down 사전 확인에 "M4 의 FK 2개가 이미 없음" 검사 추가(계약 시험 ㉑ 에도).
  - 리허설 light 사본에서 M1 의 `LOCK TABLE system_settings` 줄도 뺀다(생성기 `--check` 규칙).
  - 리허설 d2: 결제·결제 시도가 0인 @test.com 2개 계정을 SAVEPOINT 로 되돌려 가며 재사용, (9) 대상 조건 명시.
  - 8-2 '그대로여야 하는 것' 배열에 `apply_payapp_feedback`(md5 1859412411fc132dacfae4ca7a89eba4) 추가.
  - 4-1 SQL 예시 순서를 8-1 '파일 안 순서'에 맞춘다.
- 기능
  - 9절 단계 0 의 'Q1~Q16' → 'Q1~Q19'. (6판에서 반영함)
  - 6-2 `getTypeBadge` 가 쓰는 `resource_type` 을 `/mypage/credits` 거래 select 에 추가.
  - 7-2 직원 화면에서 '회원당 1번' 칸은 막고 이유를 한 줄로.
  - 메뉴 아이콘이 '크레딧 관리'와 같은 `coins` → 다른 아이콘으로.
  - 7-1·7-2 목록·사용 기록·번호 목록 탭의 쪽 크기·정렬 기본값 정하기.
  - 탈퇴 요청 대기 회원 문구를 "탈퇴 요청 처리 중에는 쿠폰을 등록할 수 없어요"로 따로.
  - 사용·배포 대장 CSV 는 범위 밖 유지(필요하면 다음 묶음).

### 1회차 지적별 처리(작성자가 운영 DB 읽기 조회·코드로 사실 확인 후 처리 — 반박한 지적 없음)
**막는 지적(blocking)** — 지급·환불·마이그레이션 세 관점이 같은 문제(회수 items FK)를 따로 지적해 10건이 실제로는 8가지다.
| # | 관점 | 지적 | 사실 확인 | 처리 |
|---|---|---|---|---|
| G1 = R1 = M3 | 지급·환불·마이그레이션 | `coupon_revocation_items.source_id` 등 새 표 참조 열의 FK 규칙 미정 → 비결제·완전 삭제 탈퇴 실패 가능, R9 '익명화가 profiles 를 지움' 오류 | 맞음. 운영 FK 6개(CASCADE 3·SET NULL 2·RESTRICT 1 — payment_orders), `anonymize_member` 285~289행 DELETE·347행 profiles UPDATE, `fullDeleteMember` profiles DELETE | **반영**: 4-2 ⑥ items.source_id **FK 없음(스냅샷)** + 이유, 4-2 ⑧ **FK 정책 표**(새 uuid 참조 열 전부), 수령 표 트리거가 FK SET NULL 허용, 2-6·4-2 ⑤·R9 사실대로 고침, 계약 시험 ⑧ 확장, 리허설 d2 (8) 비결제 익명화·(9) 완전 삭제·(10) 회수 전 탈퇴 추가 |
| G2 | 지급 | 직원 쿠폰(one_per_member=false + 하루 200,000)이 직원 지급 하루 한도 50,000 우회 | 맞음. `grant_admin_credits` 85~99행(`credit_grant` 합), `admin_credit_grant_limits` = {per_day 50000, per_grant 10000} | **반영**: 직원은 `one_per_member=false` 못 만듦(`COUPON_ONE_PER_MEMBER_OWNER_ONLY`, 5-1), `staffDailyTotalCredits` 기본 50,000, Q12(두 경로 합 하루 최대 100,000 — 한도를 하나로 묶으려면 `grant_admin_credits` 를 고쳐야 해 기본은 따로)·Q4·4-4·R4, 리허설 c 에 거절 경우 2개 |
| R2 | 환불 | 대시보드 환불 couponC 를 `taken` 으로 세면 미지급분이 들어가 기존 c 와 어긋남 | 맞음. `report_market_daily` 32행 `approved_refund_credits`, `market_refund_settle` 95행 = restored + reissued | **반영**: 6-4 환불 couponC = 쿠폰 계통 항목의 `restored + reissued`, 옛 방식 요청 0, 불변식 couponC ≤ c, 리허설 e 에 미지급 정산 경우 |
| M1 | 마이그레이션 | M2·리허설의 기존 표 잠금(system_settings 정책 ACCESS EXCLUSIVE, profiles·credit_sources FK SHARE ROW EXCLUSIVE, 리허설 내내 credit_sources ACCESS EXCLUSIVE)이 계획에 없음 | 맞음. 23번 마이그레이션 14행 '[기존 표 DDL]·새벽·light 사본', 29번 generate.mjs 7~10행 시간 제한 관례 | **반영**: 파일을 M1(CHECK+정책, 새벽)·M2(새 객체, 기존 표 FK 없음)·M3(보고)·M4(FK 2개, 새벽)로 재구성, 8-1 **잠금 표**(표·단계·막히는 경로·시간), 4-1 시간 제한 `transaction_timeout 10s` 등, 8-4 리허설에 시간 제한·새벽 한 파일씩·light 사본·파일마다 잠금 목록과 걸린 시간 기준, d 를 d1·d2 로 나눔, R14 |
| M2 | 마이그레이션 | 8-2 사전 확인 배열이 6-1 '변경 없음' 근거 함수를 다 덮지 못함, `member_active_suspension` 지문 앞 8자리만 | 맞음. 10개 함수 전체 md5 재조회 일치(checkout_market_selection 0cda5ff7…, refund_credits bdfb5848…, get_credit_balance_snapshot 1c30e49a…, member_active_suspension 6bde586e0c73985d825ac5aa1b7b27e6 등) | **반영**: 8-2 배열에 10개 + 지급 관점이 든 admin_exception_market_refund d11cc959…·approve_market_partial_refund 222c7849…, 5-0 근거인 request_point_charge_refund c73ccb6c… 추가, 계약 시험 ⑪ 이 6-1 목록 ⊆ 배열 대조 |
| F1 | 기능 | 사용 기록에서 '어느 번호를 누가 가져갔고 누가 썼는지'가 이어지지 않음(번호 표는 서비스 키도 못 읽음) | 맞음(1판 4-2 ⑤ 에 번호 힌트·배포 id 없음) | **반영**: 수령 행에 `code_hint`·`distribution_id` 스냅샷(4-2 ⑤, 5-6 12), 사용 기록 = 수령 ⟕ 배포 ⟕ profiles(5-10), 사용 기록 탭 열 추가(7-2), 리허설 c 통과 기준·계약 시험 |
| F2 | 기능 | 9절 단계 7(화면 확인)이 DB 적용(단계 8)보다 앞서 8-5 와 충돌, 데이터 있는 화면 확인 방법 없음 | 맞음 | **반영**: 8-5·9절을 같은 순서로 — DB 적용 → localhost 빈 상태(읽기만, 체크리스트) → 대표 승인 쓰기 목록 ①~⑦ 로 시험 쿠폰 확인(체크리스트, `redeemEnabled` 잠깐 켬 근거: 운영 코드엔 아직 쿠폰 입력 길이 없음) → 대표 확인·push → 켜기. 0절 순서도 맞춤 |
| F3 | 기능 | 배포 취소 권한 가드가 절마다 다름(manage 는 남의 배포 취소 가능인데 route 가드는 distribute 만) | 맞음. `hasAdminPermission` 은 단일 권한+requires, 배열은 `meetsAdminRequirement` any-of(admin-permissions.ts 111~127행) | **반영**: 4-5 '누가 무엇을' 한 표(route 가드 = DB 판정), cancel route `['coupons.distribute','coupons.manage']`, 5-4 DB 판정 `distribute OR manage` + 남의 번호는 manage·대표, reveal 은 manage 여도 남의 원문 못 봄(5-5), 계약 시험 |

**minor**
| 관점 | 지적 | 처리 |
|---|---|---|
| 지급 | R9·4-2 ⑤ 익명화 설명 오류 | 반영(G1 과 함께) |
| 지급 | 5-0 잠금 순서 근거 '모두 profiles → 원천' 과장 | 반영 — 운영 원문 확인(request_point_charge_refund 원천→주문, claim/reject 는 충전 환불 요청→원천→주문, resolve_payment_order_review 주문, point_charge_hold_reissued 원천)하고 5-0·5-11 교착 줄을 "profiles 먼저이거나, 쿠폰 계통 원천을 잡은 채 다른 것을 기다리지 않음" 으로 고침 |
| 지급 | 멱등 키 조회가 쿠폰 행 잠금보다 먼저 → 동시 같은 키 500 | 반영 — 5-2·5-3·5-8 에 잠금 뒤 재조회, C15, 계약 시험 ⑭, 리허설 c·d1 |
| 지급 | 회수 목록을 잠그지 않고 읽은 뒤 탈퇴 커밋 | 반영 — 5-8 ④ profiles 잠근 뒤 재조회, 원천 없으면 0(RAISE 금지), user_id NULL 처리, C16, 리허설 d2 (10) |
| 지급 | used_credits 가 탈퇴 소멸분을 '사용'으로 셈 | 반영 — `unrecoverable_credits`("사용·소멸")로 이름 변경(4-2 ⑥, 5-8 ⑥, 3-5, 7-2) |
| 지급 | validity_days CHECK 1~365 가 불변식(≤300)보다 느슨 | 반영 — CHECK 1~300(3-2, 4-2 ①, 5-1) |
| 지급 | generate 의 직원 하루 총량에도 advisory lock 명시 | 반영 — 5-2, C12, 계약 시험 ⑬ |
| 지급·환불 | 8-2 에 checkout_market_selection·get_credit_balance_snapshot·admin_exception_market_refund·approve_market_partial_refund·refund_credits 지문 추가 | 반영(M2 와 함께, 전체 md5 운영 재조회) |
| 지급 | R5 재지급분은 되돌릴 수단 없음을 명시 | 반영 — R5 '남는 것'·대표 정산 화면 안내 문구 |
| 지급 | 실패 요청을 같은 키로 다시 보내면 두 번 셈 | 반영 — 의도라고 5-6 3 에 적음 |
| 환불 | 회수된 쿠폰 원천 배지가 '환불 완료' | 반영 — 6-2 credits-view.tsx:322-326·legacy :197 '회수됨' 배지(문구 DB `member.revokedBadge`), 7-3·7-4, 시험 |
| 환불 | 판매 보고서 CSV 에 '그중 쿠폰' 잔액 줄 없음, grantCredits 에 쿠폰 포함 | 반영 — 6-2 `buildCreditRows`·`sales-report-server.ts:160` 줄 추가 |
| 환불 | report_credit_flow 자료 사용·환불 줄에 쿠폰 섞임 vs D8 문장 | 반영 — 나누지 않기로 정하고 Q13·6-3 5·D8 문장 고침 |
| 환불 | 3-2 숫자(57·50일) 불일치, refundDays 와 교차 확인 없음 | 반영 — 365−7−300 = 58 로 고침, `coupon_policy_value()` 가 `maxValidityDays + refundDays < 365` 검사(3-2 3-1, 4-4), R15 |
| 환불 | 미지급 정산 시 SHORTFALL 경보가 탈퇴를 막음 | 반영 — 7-2 런북 ③ 경보 해소(`PATCH /api/admin/payments/alerts` 확인), R5, 리허설 d1 (5) |
| 환불 | 월간 통계 recovered 에 쿠폰 회수 포함 | 반영 — 6-2 설명 문구 고침(값은 그대로) |
| 마이그레이션 | 8-5 시험(5)이 켜기(6)보다 앞 — redeemEnabled=false 면 시험 불가 | 반영(F2 와 함께) — 시험 동안만 잠깐 켜고 끄는 절차와 근거 |
| 마이그레이션 | 9절 단계 순서 어긋남 | 반영(F2) |
| 마이그레이션 | 8-3 '코드 먼저 되돌리고 down' 순서 없음, down 의 권한 행 삭제 행위자 미정 | 반영 — 8-3 순서 ①②③. 권한 행은 **지우지 않음**(28번 down 4행 관례 확인 — 옛 코드는 모르는 권한 무시)이라 행위자 문제가 없어짐 |
| 마이그레이션 | 원천 56건 → 46건 | 반영 — 운영 재조회 46건(4-1, 11절) |
| 마이그레이션 | 시퀀스 기본 권한 | 반영 — `pg_default_acl` S: anon·authenticated `rwU` 확인, 4-2 머리말 REVOKE, 계약 시험 ⑯ |
| 마이그레이션 | 계약 시험 :91·:96-98 도 고쳐야 함 | 반영 — 4-5, 9절 단계 5 |
| 마이그레이션 | 새 표 8개, 상호 FK 생성·DROP 순서 | 반영 — 4-2 머리말·⑧ 만드는 순서, 8-3 |
| 마이그레이션 | 리허설 d 가 market 표도 잠금, 걸린 시간 기준 | 반영 — 8-4 파일마다 잠금 목록·걸린 시간 ≤ 10초 |
| 마이그레이션 | M1 NOT VALID 이득 없음 | 반영 — 한 문장 ADD, 근거를 46행·시간 제한으로(4-1) |
| 기능 | 사용·배포 기록 CSV 범위 | 반영 — 1-3 '이번 범위 아님' |
| 기능 | 동의·정지 거부 시 카드 처리 | 반영 — 7-1·7-3 기존 공용 처리 재사용 |
| 기능 | ALREADY_REDEEMED 를 세지 않아 1회용 번호 판별 통로 | 반영 — 다른 번호면 'already_other_code' 로 셈, 판정은 번호 상태 뒤(5-6 9, 4-2 ⑦), 리허설 c |
| 기능 | 실패 기록 reason 목록에 RATE_LIMITED 등 없음 | 반영 — 4-2 ⑦ reason NOT NULL + 값 목록, 기록하지 않는 결과 명시 |
| 기능 | 최소 범위로 뺄 수 있는 항목 묶음 | 반영 — 1-2 표 아래 한 줄 |
| 기능 | Q5 화면 문구 '가져간 사람(로그인 ID)' | 반영 — Q5·7-2·9절 체크리스트(운영 profiles 에 이름 칸 없음 확인) |
| 기능 | 검증 기록 표에 기능 역할 줄 없음 | 반영 — 위 표에 기능 줄 추가 |
| 세 관점 | '확인한 사항(문제 없음)' 목록 | 처리 불필요 — 계획 근거와 일치함을 기록으로 남김 |

### 2회차 지적별 처리(작성자가 운영 DB 읽기 조회·코드로 사실 확인 후 처리 — 반박한 지적 없음)
**막는 지적(blocking)**
| # | 관점 | 지적 | 사실 확인 | 처리 |
|---|---|---|---|---|
| G3 | 지급 | 직원 '가져가기'가 직원 하루 상한 밖이라 한 계정에 몰아줄 수 있는 양이 Q12·R4 의 하루 100,000 을 넘을 수 있음(대표의 `one_per_member=false` 쿠폰이면 쿠폰 총량 1,000,000 까지) | 맞음. 2판 5-3 은 권한·상태만 보고 하루 총량을 세지 않았고, 4-4 셈은 `coupon_create`·`coupon_codes_generate` 만 셌다. 운영 `grant_admin_credits`(dc251535) 85~99행은 `credit_grant` 합만 센다(쿠폰과 무관) | **반영(지적의 (a))**: 직원 하루 상한을 '**내보내기**' 기준으로 다시 정함 — (가) 공용 쿠폰 만들기 총량 + (나) 가져간 번호의 1장 × 개수(누가 만든 쿠폰이든). 1회용 만들기·번호 추가는 번호가 가져가기 전엔 쓸 수 없으므로 세지 않음(같은 직원이 만들고 가져가도 한 번만 셈). `take_coupon_codes` 가 같은 행위자 advisory(30002) 아래에서 셈(5-3 3-1), 작업 기록 `coupon_codes_take` amount = 크레딧 총량. Q12(상한 밖에 남는 것 명시: 대표 공용 쿠폰 번호·대표가 건넨 번호)·Q4·Q7·0절·3-7·4-4·4-5·5-1·5-2·C12·R4 고침. (b)(직원은 `one_per_member=false` 쿠폰에서 못 가져감)는 (a)만으로 상한이 지켜져 넣지 않음(Q4 에 이유). 리허설 c 에 '직원이 대표의 `one_per_member=false` 쿠폰에서 가져가기 → 상한 안 성공·넘으면 `STAFF_DAILY_LIMIT`' 추가, 계약 시험 ⑬ 을 `take_coupon_codes` 까지 넓힘 |
| M4 | 마이그레이션 | M4(FK 2개)·M4 down·리허설 사본의 기존 표 잠금 순서·교착 분석이 없고, 적힌 순서(profiles 먼저)면 결제 반영이 교착 희생자가 될 수 있음 | 맞음. 운영 조회: `payapp_fulfill_order_internal`(657bbb07) profiles FOR UPDATE → 원천 INSERT(3625자) → profiles UPDATE(4327자), `deadlock_timeout` 1s, PG 17.11. 함수 원문 전체에서 두 표를 모두 쓰는 DB 함수 10개가 전부 원천을 먼저 씀(profiles 먼저 0개), 완전 삭제(`member-withdrawal-server.ts:396-398` profiles DELETE → CASCADE)만 반대. M1 순서 근거: `process_payapp_cancellation`(e0f752c7) 원천 314 → 설정 도우미 16555. **추가 발견**: 설정 → 원천 순서 함수에 `grant_admin_credits`(설정 2538 → 원천 4587)도 있음(멱등이라 다시 하면 됨) | **반영**: 8-1 에 down 줄(M4 down = AE 2개, 막히는 경로 = 두 표 읽기 전부)과 '**잠금 순서와 교착 분석**' 표(파일별 고정 순서·근거·희생 가능자). M1·M1 down 은 맨 앞 `LOCK` 원천 → 설정(4-1 SQL), M4 는 원천 → profiles SRE(FK 문장도 같은 순서, 4-2 ⑧ 표 순서도), M4 down 은 profiles → 원천 AE(8-3). 리허설 기대 잠금 목록을 파일별로 적고, f_down 은 맨 앞에서 profiles AE → 원천 AE 를 먼저 잡고 새벽 단독 실행(8-4). M1 을 두 파일로 나누는 안은 비교 후 택하지 않음(8-1). 계약 시험 ⑰(LOCK 순서 문자열) |

**minor**
| 관점 | 지적 | 처리 |
|---|---|---|
| 지급·기능 | 같은 1회용 번호 재입력이 번호 상태 판정(`redeemed → used`)에 먼저 걸려 실패로 세짐 — 4-2 ⑦ 과 모순 | 반영 — 5-6 9 (a): `redeemed` 번호의 수령 user_id 가 본인이면 `ALREADY_REDEEMED`·기록 없음. 리허설 c 를 '다른 회원 → CODE_USED(counted)'·'같은 회원 → ALREADY_REDEEMED(기록 없음)' 로 나눔, 계약 시험 ⑱ |
| 지급 | reason 별 counted 표 없음, 소진된 공용 쿠폰 재입력이 EXHAUSTED 로 셈 | 반영 — 4-2 ⑦ counted 표(+CHECK): 상태·기간·소진은 세지 않음. 5-6 9 판정 순서 (a)~(e) — 같은 공용 번호 재입력을 상태·소진보다 앞(b). 리허설 b (2)(2-1) |
| 지급 | advisory 한 인자 hashtext 충돌 시 redeem·generate 잠금 순서 엇갈림 | 반영 — 두 인자 형태(분류 30001 받기·30002 직원)로 이름 공간 분리(5-0), generate 는 이제 advisory 를 잡지 않음(G3), 모든 함수 '설정 → advisory → 쿠폰 행' 한 방향, 5-11 교착 줄 추가, 계약 시험 ⑬ |
| 지급 | C11 이 create 만 적음 | 반영 — create·generate·take 모두 설정 행 FOR SHARE 를 맨 먼저(5-2 3, 5-3 3, C11) |
| 지급 | 계정별 지급 한도(`limits.per_day`)가 쿠폰엔 안 걸림 | 반영 — 운영 dc251535 70~80행 확인, Q14 대표 확인 질문·4-5·R4 |
| 지급 | 쿠폰 전체 회수 2,000건이 statement_timeout·profiles 잠금 시간에 맞는지 | 반영 — 운영 조회로 서비스 키 RPC 실효 statement_timeout 8초 확인(`authenticator` rolconfig). 설정값 `revokeBatchSize`(기본 500, ≤2000)로 바꾸고 리허설 d1 (8)에서 시간 측정·기준(500건 ≤ 4초), R11 |
| 지급 | 5-8 ④ 재조회는 수령 id 로, profiles NOT FOUND 분기 | 반영 — 5-8 ④·C16, 계약 시험 ⑲ |
| 지급 | 같은 요청 키 재전송이 회수 뒤에도 성공 결과 | 반영 — 5-6 3 `revoked`·현재 잔액, route 는 '이미 받은 쿠폰' 문구, C14, 리허설 b (2-2) |
| 지급·환불 | 3-2 여유 58일 계산 — 마감은 '다음 날부터 N일째 24시', 기준 시각 GREATEST, 동의 일수 | 반영 — 운영 60fc28af 137~148행·`market_refund_deadline`(기준일 + N + 1) 확인. 3-2 를 '최소 365 − (N+1) − 지연' 조건식(지금 57일)으로, 불변식을 `point_charge_refund_days()` + 1 로(3-2 3-1·4-4·R15), 계약 시험 ⑮ |
| 환불·기능 | 회원 '회수됨' 배지의 `originCategory` 데이터 경로 없음(재지급 연결 표는 회원 권한 없음) | 반영 — 운영 relacl `{postgres=arwdDxtm,service_role=r}`·정책 0개 확인. M3 새 함수 `list_coupon_lineage_sources`(service_role 만)를 서버가 서비스 키로 본인 id 로 부름(5-0), 6-2 표에 `mypage/credits/page.tsx:57-75` 줄 추가 |
| 환불 | `admin-credit-transaction-kind.ts` 의 system_refund 분류 때문에 쿠폰 계통 회수 행이 '관리자 회수', 회원 상세의 재지급 원천 회수 버튼 | 반영 — `coupon_revoke` 판정을 분류보다 먼저(6-2), 회원 상세는 쿠폰 계통 원천에 링크(같은 함수), 쿠폰 계통 아닌 재지급 원천 버튼은 기존 성질로 범위 밖이라 적음 |
| 환불 | 판매 순위 C 열에 쿠폰 포함 | 반영 — 운영 `report_market_item_ranking`(0329e9c0) 확인, 6-5 에 일부러 두는 곳으로 기록 |
| 환불·마이그레이션 | 단계 9 동안 옛 코드가 coupon 원문 표시·월간 통계 충전 쪽으로 셈 | 반영 — 8-5 1 코드 1차를 단계 9 전 배포가 기본, 건너뛰면 실행 기록(0절·9절 단계 9 전제) |
| 환불 | 쿠폰 계통 재지급 원천의 충전 환불 안내가 재지급 문구 | 반영 — 의도라고 6-2 에 적음 |
| 마이그레이션 | 8-2 배열에 5-0·8-1 근거 함수 누락 | 반영 — claim d2ff0d91…·reject 054283a5…·resolve cbe116d8…·hold_reissued 8862296d…·process_payapp_cancellation e0f752c7…·`point_charge_refund_days` 7ab4d40c… 추가(운영 재조회 일치) |
| 마이그레이션 | 단계 8 '쓰기 없음'인데 회원 상세 열람 기록·다시 보기 작업 기록이 생김 | 반영 — `users/[id]/page.tsx:105` 확인. 단계 8 에서는 열람 기록 화면을 열지 않고, 회원 상세 확인은 단계 9 로 옮김. 승인 목록에 ⑧(열람 기록)·③(다시 보기 작업 기록) 추가 |
| 마이그레이션 | 시험 수령 뒤 M2·M1 down 영구 막힘 | 반영 — 8-3·8-5 4·9절 단계 9 승인 항목에 명시 |
| 마이그레이션·기능 | `credit_source_origin_category` 위치(M2·M3) 불일치, 서비스 키 호출 | 반영 — M3 로 통일(5-0), 화면은 서비스 키로 새 함수 호출(6-2) |
| 마이그레이션 | 재정의 기존 함수의 prosecdef·search_path·ACL VERIFY 없음 | 반영 — 8-2 VERIFY 에 3개 함수 성질 대조 추가 |
| 마이그레이션 | `supabase db push` 는 한꺼번에 적용 | 반영 — 8-5 2 '네 파일 모두 한 새벽에 이어서 적용'으로 확정, 0절 순서 (**3회차 M5 에서 바뀜**: db push 는 금지, 파일마다 개별 적용) |
| 기능 | 회수 알림 `{수량}` 을 회원별로 채울 수 없음, 사유가 회원에게 그대로 보임 | 반영 — `member-notifications.ts:86-88`(`{사유}` 필수) 확인. 5-8 ⑧ 반환 `affected:[{userId, revoked}]`(0 인 회원 제외), 7-1 route, 7-2 대화상자 안내, 리허설 d1 (8), 단계 9 체크 |
| 기능 | requires 가 전이되지 않음(`admin-permissions.ts:77-79`) | 반영 — 4-5 requires 를 평평하게(`['members.view','coupons.view']`), `coupon_actor_allowed` 같은 목록, CS 직원 members.view 필수 여부 Q15, 단계 8 체크 |
| 기능 | 설정 페이지 가드 미정 | 반영 — 세 페이지 모두 `coupons.view`(4-5 표·7-2) |
| 기능 | 단계 9 동시성 확인의 측정 방법 | 반영 — 8-5 4 에 `Promise.all` 스크립트·경우별 기대 결과·불변식 기준, 시험 쿠폰 번호 수를 4개로 맞춤 |
| 기능 | 4-2 ⑦ '10절' 참조 어긋남 | 반영 — '13번 보관 정책 작업'으로 |
| 기능 | 6-3 5·6-4 문구 반영 주체 | 반영 — 대표 할 일(`docs/launch-owner-todo.md`)로 정함, 마이그레이션은 기존 문구를 바꾸지 않음 |
| 기능 | 5-11 번호 순서 | 반영 — C11~C16 순서로 정리 |
| 환불·마이그레이션·기능 | '확인 사항(문제 없음)' 목록 | 처리 불필요 — 계획 근거와 일치함을 기록으로 남김 |

### 3회차 지적별 처리(작성자가 운영 DB 읽기 조회·코드로 사실 확인 후 처리 — 반박한 지적 없음, 사실 일부만 바로잡은 것 2건 표시)
**막는 지적(blocking)**
| # | 관점 | 지적 | 사실 확인 | 처리 |
|---|---|---|---|---|
| R3 | 환불 | 탈퇴한 결제 회원 자료 주문의 '현금 정산' 경로(`WithdrawnCashRefundForm`)가 분석에 없어, 쿠폰 크레딧으로 산 자료에 현금이 나갈 수 있음 | 맞음. `market-exception-refund-dialog.tsx:193-194`(memberWithdrawn → 양식), `:323-401`(정산 금액 자유 입력·'낸 크레딧·환불된 누계'만 표시), 운영 `add_withdrawn_member_event`(af7f372c, DEFINER, 금액 검사 없음), `market-refunds.ts` 문맥에 원천 구분 없음. 쿠폰이 먼저 차감되는 설계(3-2)라 결제 회원이 쿠폰을 받은 뒤 산 자료는 대개 쿠폰 몫. 현금 가치 함수 `point_charge_cash_value` 는 ACL `{postgres}` 만이라 서버가 원화 상한을 바로 계산할 수 없음 | **반영**: 새 절 **6-6**(경로·해당 회원·고침·검증). M3 읽기 함수 `market_order_credit_origin_split`(service_role 만, 두 키 식), 양식에 '유상 / 쿠폰 계통 / 그 밖의 무상' 몫 표시 + 쿠폰·무상 몫이 있으면 확인 칸 필수 + 출처 실패 시 경고·칸 필수 + 기록 details 에 계통 스냅샷, 문구 `coupon_content.admin.*` 3키(7-4·4-4). 원화 상한은 대표 판단으로 두고 **Q16** 으로 올림. 0절·D7·6-2 표·6-5·R16·8-1 M3·8-2 배열(`add_withdrawn_member_event`)·9절 단계 3·5·9·리허설 e |
| M5 | 마이그레이션 | 운영 적용 방법을 `supabase db push` 로 정했는데 저장소에서 금지된 방법이고 운영 이력과 로컬 파일이 크게 어긋남. 8-1('따로 돌림')과 8-5('따로 안 돌림') 문장 충돌, 한가한지 조회·이력 행 기록 빠짐 | 맞음. 운영 이력 170 ↔ 로컬 164, 로컬에만 71개(`0000`·`0001`·`20250101000000`…`20260901090000`). **바로잡음**: 운영에만 있는 버전은 지적의 10개가 아니라 내 계산으로 77개(로컬 파일 이름 앞 숫자로 비교) — 결론(db push 위험)은 같음. 금지 근거 `docs/cart-phase0-db-baseline.md:495·501`, `docs/payapp-activation-plan.md:58`, `docs/cart-handoff.md:211`. 28번 `:1697`(이력 표에 버전·이름·본문 기록)·29번 `:196-215`(한가한지 조회·이력 행 포함 개별 적용) 확인. 이력 표 열·최근 행 모양(statements 1원소) 확인 | **반영**: 8-5 2 를 다시 씀 — db push·migration repair·`--include-all` 금지와 근거, 파일마다 한 거래 실행용 사본(BEGIN + 본문 + 이력 행 INSERT + COMMIT), 파일마다 커밋 뒤 VERIFY 통과해야 다음 파일, M1·M4 앞 한가한지 조회(29번 4줄 + 자료 구매·자료 환불 2줄 — 열 존재 확인), pg_cron 시각 회피 창(KST 01:00~03:00, 5분 정각·:x3 비킴), 취소되면 그 파일만 다시. 8-1 문장을 '강한 잠금은 M1·M4 에만, 네 파일은 한 새벽에 파일마다 하나씩'으로 맞춤. 0절 순서·9절 단계 7·8-4 시간대. 계약 시험 ㉒(파일에 거래 줄·이력 INSERT 없음, 29번 39행 주석 관례) |

**minor**
| 관점 | 지적 | 처리 |
|---|---|---|
| 지급·마이그레이션·기능 | `record_admin_audit` 호출 인자 8개 표기(운영 9개, 마지막 기본값 없음), `p_target_id` text | 반영 — 운영 서명 확인. 5-1 7 을 9개 인자·`::text` 로, 5-3·5-8 도 '9개 인자 꼴', 계약 시험 ⑩ |
| 지급 | `create_coupon` 만 잠근 뒤 멱등 키 재조회가 없어 같은 키 동시 요청이 `COUPON_STAFF_DAILY_LIMIT` 를 받을 수 있음 | 반영 — 5-1 5 에 advisory(직원 공용) 또는 설정 행 FOR SHARE 뒤 재조회, C15 에 만들기 추가, 계약 시험 ⑭ |
| 지급 | 설정 불변식이 깨지면 회수·중지도 멈춤 | 반영 — 내보내는 함수만 `coupon_policy_value()` 로 멈추고, `set_coupon_status` 는 설정을 읽지 않으며 회수는 새 도우미 `coupon_revoke_batch_size()`(불변식 검사 없음)를 씀. 받기는 `COUPON_DISABLED` 결과로. 3-2 3-1·4-4·5-0·5-6 5·5-8·R15·설정 화면 안내·계약 시험 ⑮ |
| 지급 | 회수가 profiles 를 쥐는 동안 결제 반영(웹훅)도 기다림 | 반영 — 운영 `payapp_fulfill_order_internal` 이 profiles FOR UPDATE 를 먼저 잡음 확인. 5-8 크기·시간·R11 에 적음. **바로잡음**: 회복 근거는 '웹훅 재시도'가 아니라 확인된 경로인 5분 결제 대조 작업(`payment-reconciliation-http-5m` → `payment-reconciliation-server.ts:574` `retry_payapp_fulfillment`)으로 적음. 회수 대화상자에 '결제가 한가한 때' 안내 |
| 지급 | `credit_source_origin_category` 끊긴 연결 규칙 | 반영 — 운영 제약(original_source_id FK 없음) 확인. 5-0 에 '마지막으로 찾은 원천의 분류', 시작 원천이 없으면 NULL, 계약 시험 ⑳·리허설 e |
| 지급 | 하루 상한의 KST 자정 경계 | 반영 — 4-4·R4 에 기존 지급 한도와 같은 성질로 적음 |
| 환불 | `CREDIT_REFUND_SOURCE_SKIPPED` 경보도 해소 대상 | 반영 — `20261110110000_credit_ledger_integrity.sql:227` 확인. 7-2 런북 ③ 에 추가 |
| 환불·마이그레이션 | 8-2 배열에 `point_charge_cash_value`·`finalize_point_charge_refund` 누락 | 반영 — 운영 md5 0210c97c…·1503dbe6… 재조회 일치, 배열 맨 앞에 추가(`add_withdrawn_member_event` af7f372c… 도 함께), 6-5 근거 |
| 환불 | 대시보드 couponC 가 `source_id`·`sourceId` 두 키를 받아야 함 | 반영 — 운영 `market_refund_allocate` 식 확인. 6-4·6-6 같은 식, 계약 시험 ⑳·리허설 e |
| 환불 | 8-5 1 '월간 통계는 분류 판정으로 coupon 을 충전 쪽으로 센다'는 사실과 다름 | 반영 — `summarizeCreditTransactions`(60-66)는 분류를 안 봄 확인. 8-5 1 문장을 바로잡고(엉뚱한 이름표는 거래 목록의 `getAdminCreditTransactionKind`), 6-2 에 통계 카드 설명 파일(`credits-client.tsx:68,71`)과 `added` 설명에 '쿠폰' 추가 |
| 환불 | 비결제 탈퇴 뒤 보고 숫자와 쿠폰 화면 합계 차이 | 반영 — 6-5 에 원래 있던 성질로 적고 쿠폰 화면 도움말 한 줄 |
| 환불 | 대시보드 '최근 자료 구매'에 쿠폰 구분 없음 | 반영 — `admin-dashboard-server.ts:280` 확인, 6-5 '일부러 두는 곳' |
| 마이그레이션 | 리허설 잠금 목록 기준을 그대로 지킬 수 없음(RowExclusive 등) | 반영 — 8-4 대조 범위를 '기존 표의 ShareUpdateExclusive 이상'으로 정하고 a_apply 에 M4 사본 SRE 를 적음, 걸러 내는 `pg_locks` 조건 |
| 마이그레이션 | 리허설 c 행위자 계정 만드는 방법 | 반영 — 운영 owner 4·staff 1, `@test.com` 5개(관리자 0)·`profiles_keep_admin_owner` 정의 확인. 8-4 에 거래 안 역할 UPDATE·권한 행 직접 교체 명세, 실제 대표·직원 계정은 행위자로 안 씀, 생성기 `--check` 가 대상 조건 확인 |
| 마이그레이션 | 8-1 M4 교착 근거 함수 `finalize_point_charge_refund` 가 8-2 배열에 없음 | 반영 — 위 배열 추가와 같은 처리 |
| 마이그레이션 | pg_cron 일정이 새벽 적용·리허설과 겹침 | 반영 — `cron.job` 7개 조회. **바로잡음**: `market-download-reminder-daily` 는 '21:00 UTC' 가 아니라 03·09·15·21시 7분 UTC(KST 00:07 포함). 8-5 2·8-4 에 창(KST 01:00~03:00)과 비킬 분 |
| 마이그레이션 | 사전 확인과 LOCK 순서 | 반영 — 8-1 '파일 안 순서'(사전 확인 → LOCK → 재확인 → DDL → 짧은 VERIFY, 전체 지문 VERIFY 는 커밋 뒤 읽기 조회), 계약 시험 ㉑ |
| 마이그레이션 | down 파일도 새 md5 확인 뒤 바꾸기 | 반영 — 8-3 '모든 down 의 사전 확인', 이력 행은 down 이 지우지 않는 13번 관례(`20261214100000_member_suspension_down.sql:11`) 확인해 적음 |
| 기능 | 회수 미리보기 데이터 경로 없음 | 반영 — `credit_source_reissued_descendants` ACL `{postgres}` 확인. 5-10 `preview_coupon_revoke`(manage, DEFINER, 읽기), 7-1 GET route, 7-2·단계 5·9, 리허설 e |
| 기능 | 배포 기록 탭의 배포별 집계 함수 없음 | 반영 — 5-10 `list_coupon_distributions`, 7-2·단계 5·9 |
| 기능 | `getTypeBadge` 가 이름표 글자로 색을 정함 | 반영 — `credits-view.tsx:337-347` 확인. 6-2 에 거래 종류로 색을 정하는 줄, 단계 3·9 |
| 기능 | 회원 '충전/지급' 필터에 쿠폰 지급 포함 | 반영 — 의도라고 6-2 `mypage-history-filters` 줄에 적음 |
| 기능 | 1-3 공지 안내 인용이 실제와 다름 | 반영 — `notifications-admin.tsx:472` 원문으로 고침 |
| 기능 | 1-2 질문 순서 | 반영 — Q12 → Q13 → Q14 → Q15 → Q16 순서로 정리 |
| 네 관점 | '확인 사항(문제 없음)' 목록 | 처리 불필요 — 계획 근거와 일치함을 기록으로 남김(지급 (1)~(9), 환불: source_category 참조 함수 14개 전수 일치 등, 마이그레이션: 배열 35개 md5 일치·CHECK·정책·FK·기본 권한 등, 기능: 요구사항 1~9 대응 등) |

### 4회차 지적별 처리(작성자가 운영 DB 읽기 조회·코드로 사실 확인 후 처리 — 반박한 지적 없음)
**막는 지적(blocking)**
| # | 관점 | 지적 | 사실 확인 | 처리 |
|---|---|---|---|---|
| G4 | 지급 | 회수 거래 행의 balance_after 값과 순서가 정해지지 않아, S·D 둘 다 남은 몫이 있는 회수에서 원장 잔액 대조가 어긋날 수 있음 | 맞음. 운영 `credit_transactions` 기본값 `id = gen_random_uuid()`·`created_at = now()`, `get_credit_balance_snapshot`(1c30e49a) 이 `ORDER BY created_at DESC, id DESC LIMIT 1` 로 마지막 거래 잔액을 읽음, `credit-balance.ts:204-214` 세 값 비교·`:64-92` 경보, `credits.ts:535` 기존 회수 뒤 점검, `credits-view.tsx:605` 행별 잔액 표시. 선례 `market_refund_settle`(7682e648) 이 잔액을 먼저 계산한 뒤 재지급 행들에 같은 `v_new_balance` | **반영**: 3-3 회수 행에 balance_after = 그 회원 최종 잔액(같은 값)과 이유 단락, 5-8 ④ 를 회원별 ⓐ 원천 UPDATE 전부 → ⓑ 스냅샷 식 재계산·`profiles.credits` → ⓒ 회수 거래 INSERT 순서로 다시 씀, 회수 route 가 커밋 뒤 `affected` 회원마다 `reportCreditBalanceAfterMutation(…, 'Coupon revoke')`(5-8 ⑧·7-1). 리허설 d1 (6-2) 'S·D 둘 다 남은 몫 → 회수 행 2개 같은 balance_after, snapshot 세 값 같음', 계약 시험 ⑦ 에 재계산·profiles UPDATE 가 회수 거래 INSERT 보다 앞인지 문자열 위치 확인, 단계 9 체크리스트·R7 |
| R4 | 환불 | 탈퇴 회원 현금 정산 양식(6-6)이 '아직 환불 안 된 몫'을 계통별로 보이지 않아 쿠폰으로 산 몫에 현금이 나갈 수 있음 | 맞음. `market_refund_allocate`(5987e703) 두 루프 `ORDER BY g.first_ord DESC`(나중에 쓴 충전분부터 되돌림), `prior` 는 approved 요청 `allocated_items` 의 원천별 `taken`, 배정 못 한 몫만 `source_id NULL`. 앞선 현금 정산 기록은 `withdrawn_member_record_events`(ACL `{postgres}` 만, `ref_id` = 주문, `details.amount_won`)에 있고 주문 값을 바꾸지 않음 | **반영**: 6-6 에 이유 단락과 `market_order_credit_origin_split` 새 정의 — 계통별 {consumed, refunded, remaining}(refunded = approved `allocated_items.taken` 을 계통으로, `source_id` NULL·옛 요청 몫은 unknown, remaining 합 = charged − committed), `priorCashRefunds`(앞선 현금 정산 건수·원). 표 ACL 때문에 이 함수는 **SECURITY DEFINER**(service_role 만)로 바꿈. 양식은 remaining 기준 '유상/쿠폰/무상/확인 불가' 표시, Y+Z+U ≥ 1 이면 확인 칸 필수, 유상 remaining 0 경고, 앞선 기록 경고. 0절·Q16·R16·6-2 표·리허설 e(쿠폰+충전 주문 부분 환불 → remaining 유상 0·쿠폰 5,000)·단계 3b 시험 |
| M6 | 마이그레이션 | 코드 1차(DB 전 운영 배포)의 범위가 '6-2 전부'와 겹쳐 아직 없는 M3 함수를 부르는 코드가 DB 보다 먼저 나갈 수 있음 — 관리자 회원 상세 크레딧 구역 전체가 실패로 보임 | 맞음. `admin-member-detail-server.ts:30-43` readSection 이 예외를 잡아 `{failed:true}`, `:46-70` readCredits. 6-2 표에 RPC 호출 줄(`list_coupon_lineage_sources`·`market_order_credit_origin_split`)과 타입 재생성 줄이 섞여 있었음. 운영 pg_proc 에 세 함수 없음 | **반영**: 6-2 표의 해당 줄에 **코드 2차** 표시와 '코드 1차·2차 나누기' 단락(1차·2차 파일 목록), `src/lib/credits.ts`(1차)와 `src/types/supabase.ts`(2차) 줄 분리. 9절 단계 3 을 **3a(1차, DB 전 배포 가능)·3b(2차, 단계 7 뒤)** 로 나누고 단계 4~6 도 2차로 명시, 단계 9 전제를 3a 로. 8-5 1·3·5 와 0절 순서 문장 고침. 회원 상세는 계통 RPC 를 `readCredits` 안에서 따로 try/catch → 실패하면 링크만 빠지고 크레딧 구역은 그대로(6-2, 단계 3b 시험). 계약 시험 3a 에 '1차 파일 목록에 새 DB 객체 이름 없음'. `list_coupon_lineage_sources` 가 링크용 `coupon_id` 도 돌려주게 함(5-0) |

**minor**
| 관점 | 지적 | 처리 |
|---|---|---|
| 지급 | 5-0 잠금 순서 (나) 목록에 원천을 profiles 보다 먼저 잠그는 충전 환불·결제 취소 함수 6개 누락, quarantine_* 3개 8-2 배열 누락 | 반영 — 원문 위치 조회로 6개 모두 '요청·주문 → 원천 → profiles' 확인, 충전 계통 원천만 잡아 쿠폰 계통과 겹치지 않는다는 근거를 5-0 에 적음. quarantine_* 3개 md5(1836e0a7…·2907ff25…·1b5587b6…)를 8-2 배열에, 계약 시험 ⑪ 에 (나) 목록 포함 |
| 지급·환불 | 탈퇴 요청 대기 중인 회원도 쿠폰을 받아 탈퇴 처리가 `MEMBER_WITHDRAW_NEW_CHARGE` 로 막힘 | 반영 — `anonymize_member` 170~179행·런북 `:1061`·`member_withdrawal_requests` 상태 CHECK·부분 UNIQUE 확인. 5-6 4 에 pending 요청이면 `COUPON_MEMBER_NOT_ELIGIBLE`(세지 않음), 동시 경계는 런북으로. 0절 문장 바로잡음('탈퇴와의 접점 하나'), Q18·C10·R17·리허설 b (5)·계약 시험 ⑱ |
| 지급 | 1건 회수의 `coupon_id = p_coupon_id` 확인 | 반영 — 5-8 범위에 확인·`COUPON_REVOKE_NOT_FOUND`, `preview_coupon_revoke` 도 같음, 리허설 d1 (6-1)·계약 시험 ⑦ |
| 지급 | 같은 멱등 키 가져가기 재요청이 번호 원문을 작업 기록 없이 다시 줌 | 반영 — 재요청은 원문 없이 `{already, distribution_id, count}` 만, 화면이 '다시 보기'(작업 기록 남음)로 이어 부름. 3-7 8·5-3 2·5-5(`p_distribution_id`)·C15·7-1·리허설 c·계약 시험 ⑱ |
| 지급·마이그레이션 | 만료 뒤 잔액 불일치 기록·경보 빈도 증가 | 반영 — 3-2 '알려진 성질'·R7 에 빈도·경보 조건과 런북 안내 |
| 지급 | 대표가 중지한 쿠폰을 직원이 재개 | 반영 — 대표가 마지막 중지자면 재개는 대표만(`COUPON_RESUME_OWNER_ONLY`), 위험 영역 카드에 마지막 중지자. Q19·5-0 예외 이름·5-7·7-2·리허설 c·계약 시험 ⑱ |
| 환불 | `withdrawal_forfeit` 줄도 '나누지 않는 줄' | 반영 — 운영 원문 117~122행 확인, Q13·6-3 5·도움말 초안 |
| 마이그레이션 | 리허설 e 에 `report_credit_flow` 적용 전후 비교 | 반영 — e_reports 에 같은 기간 기존 줄·잔액 active·pendingRefund 비교 |
| 마이그레이션 | 8-2 배열에 기한 함수 2개·`retry_payapp_fulfillment`·`keep_admin_owner` | 반영 — md5 a9756c29…·c84efdd6…·93cde859…·e0684223… 재조회해 배열에 추가(keep_admin_owner 는 생성기 `--check` 도) |
| 마이그레이션 | '없어야 하는 것'을 `to_regprocedure` 로 보면 오버로드를 놓침 | 반영 — 이름별 `pg_proc` 건수 0, 계약 시험 ⑪ |
| 마이그레이션 | `couponC` 를 `pickCell` 이 `can.money` 일 때만 | 반영 — `admin-dashboard-fields.ts:103-106` 확인, 6-4·단계 6 |
| 마이그레이션 | 서비스 키 RPC `lock_timeout=8s` | 반영 — `authenticator` rolconfig 재조회, 5-8·R11 |
| 마이그레이션 | 8-1 교착 표 희생 칸을 두 경우로 | 반영 — M1 이 먼저 기다리면 M1 자신, 상대가 먼저면 탈퇴·기한 계산·관리자 지급, 결제 반영은 어느 경우도 아님 |
| 기능 | 단계 8 권한 조합 화면 확인이 운영 쓰기 없이는 불가 | 반영 — 운영 직원 1개·권한 목록 확인. 단계 8 에서 빼고 단계 5 권한 조합 단위 시험(`hasAdminPermission`·`requiredPermissions`)으로 대신 |
| 기능 | 사용 기간이 끝난 1회용 쿠폰에서도 가져가기 가능 | 반영 — 5-3 3 에서 `redeem_ends_at` 지나면 `COUPON_NOT_ACTIVE`, 시작 전은 허용·표시, 7-2·리허설 c·계약 시험 ⑱ |
| 기능 | 대표 다시 보기가 남의 번호까지 보여 중복 배포 위험 | 반영 — 대표도 자기 번호만(Q17), 3-7 8·4-5 표·5-5·7-1·리허설 c |
| 기능 | 번호 전체로 CS 조회 불가 | 반영 — 1-3 '이번 범위 아님'에 CS 방법, `list_coupon_codes` 에 끝 4자리 `p_hint` 거르기(5-10)·7-2 검색 칸 |
| 기능 | 만든 뒤 이름·종료일·N 수정 기능 없음 | 반영 — 1-3 에 의도로 적음 |
| 기능 | 미배포 입력 경고가 상세 화면에서만 보임 | 반영 — 1-3·R2 '남는 것'에 수동 확인 한계 |
| 기능 | 권한 계약 시험 줄 번호가 한 줄씩 어긋남 | 반영 — `:90`·`:94`·`:95-98` 로 4-5·단계 5 고침 |
| 기능 | `extractAdminLoginId` 가 대표 계정은 이메일 전체를 보임 | 반영 — `admin-accounts-shared.ts:24-26` 확인, Q5 에 열 이름 '로그인 ID — 대표는 이메일' 기본값과 대안, 7-2·단계 9 |
| 네 관점 | '확인 사항(문제 없음)' 목록 | 처리 불필요 — 지급: 기존 함수 profiles 선잠금·배정·정산·자손·보호 트리거·멱등 키 등 일치, 환불: 분류 참조 함수 14개 재조회 일치·충전 환불·현금 보고 무관, 마이그레이션: CHECK·정책·지문·ACL·FK 잠금 분석 일치, 기능: 요구 1~9 대응·코드 참조 줄 일치를 기록으로 남김 |

---

## 구현 기록

### U1 — 단계 3a 코드 1차(2026-12-03, DB·운영 변경 없음 — 작업 트리에만 씀, 커밋 안 함)

**바꾼 파일**
- 새 파일: `src/lib/coupon-code.ts`(정규화·표시형·입력 보정·끝 4자리·가림), `src/lib/coupon-content.ts`(문구 키 목록·결과 코드 목록·검사·해석·자리표시 치환), `tests/helpers/coupon-code-examples.mjs`(정규화 예시 표 — DB 계약 시험도 같이 씀), `tests/bundle30-coupon-code.test.mjs`, `tests/bundle30-coupon-content.test.mjs`, `tests/bundle30-coupon-display.test.mjs`.
- 6-2 코드 1차 줄: `src/lib/credit-source-display.ts`(분류 `coupon`, 이름표 인자, `isRevokedCouponSource`), `src/lib/credit-transaction-display.ts`(쿠폰 지급 이름표·설명 인자, 쿠폰 회수 '회수', 배지 색 `getCreditTransactionBadgeTone`), `src/lib/admin-credit-transaction-kind.ts`(`resource_type='coupon_revoke'` 판정을 분류 판정보다 먼저 → '쿠폰 회수', 분류 coupon → '쿠폰 지급', 관리자 쿠폰 이름표 `ADMIN_COUPON_SOURCE_LABELS`, `ADMIN_GRANT_SOURCE_CATEGORIES` 는 그대로), `src/lib/admin-member-detail-server.ts`(거래 조회에 `resource_type`), `src/app/(admin)/admin/users/[id]/page.tsx`(원천 이름표에 관리자 쿠폰 이름표만 — 계통 링크는 2차), `src/app/(admin)/admin/credits/credits-client.tsx`(월간 카드 설명 2개), `src/lib/sales-report.ts`(이름표 `coupon`·`coupon_reissue`·`coupon_revoke`, 잔액 `coupon` 키가 있을 때만 CSV·화면 '그중 쿠폰' 줄), `src/lib/sales-report-server.ts`(주석), `src/app/(solvook)/mypage/credits/page.tsx`(`coupon_content` 읽기·거래 select 에 `resource_type`·쿠폰 원천 환불 안내), `src/app/(solvook)/mypage/credits/_components/credits-view.tsx`(이름표·설명에 DB 문구, 회수된 쿠폰 '회수됨' 배지, 거래 종류로 배지 색, '쿠폰' 거르기 옵션), `src/app/legacy/mypage/credits/credits-client.tsx`(같은 배지 분기), `src/app/(admin)/admin/refunds/market-refunds-client.tsx`(회수된 쿠폰 원천 안내 — 7-2·5회차 minor, 1차는 분류 coupon 만).
- 기존 시험 갱신: `tests/bundle23-sales-report.test.mjs`(크레딧 흐름 이름표·잔액 줄).

**정한 것·계획서와 다르게 한 곳(이유)**
1. **번호 정규화 세부 규칙**(3-9 '공백·하이픈 제거 → 대문자'를 구체화): ① 지우는 글자 = 스페이스·탭·CR·LF·NBSP(U+00A0)·전각 공백(U+3000)·하이픈 모양 `-`·U+2010~2014·U+2212·U+FF0D ② **ASCII a~z 만** 대문자로(그 밖의 글자는 그대로 → ③에서 형식 오류. JS `toUpperCase` 는 'ß'→'SS' 처럼 글자 수를 바꾸므로 쓰지 않음) ③ `^[23456789ABCDEFGHJKMNPQRSTVWXYZ]{12}$`. U2 의 DB 정규화 도우미는 같은 규칙으로 쓰고 `tests/helpers/coupon-code-examples.mjs` 표로 계약 시험을 둔다.
2. **문구 검사 규칙**(4-4 '키 목록·글자 수·자리표시'를 구체화 — U2 저장 함수도 같게): 맨 위 키 = `revision`·`member`·`ledger`·`admin`·`errors` 정확히, 묶음마다 키 목록과 정확히 같음(빠짐·여분 모두 거절), 값은 앞뒤 공백 뺀 1~300자, 줄바꿈·제어 문자(U+0000~001F·007F) 금지, `{…}` 자리표시는 키별 허용표만(`member.success` = `{쿠폰이름}`·`{크레딧}`·`{만료일}`, `ledger.grantDescription`·`ledger.revokeDescription` = `{크레딧}`, `errors.COUPON_RATE_LIMITED` = `{분}`, 나머지 없음). `revision` 은 1 이상 정수. 하나라도 틀리면 해석 null(부분만 쓰지 않음).
3. **새 회원 결과 코드 `COUPON_MEMBER_WITHDRAWAL_PENDING`**(5회차 minor '탈퇴 요청 대기 회원 문구를 따로'): 문구를 따로 두려면 DB 가 다른 코드를 돌려줘야 한다. 5-6 4 의 세 조건 중 **`member_withdrawal_requests` pending 분기만** 이 코드(세지 않음)로 돌려주고, 관리자·탈퇴·정지는 그대로 `COUPON_MEMBER_NOT_ELIGIBLE`. → U2(M2 `redeem_coupon`·INSERT 값·5-0 회원 결과 코드 목록)에 반영할 것.
4. **7-4 문구 초안 바꿈·더함**(아래 표 — 시험이 7-4 표에 이 표를 덮어 써서 초안 전체를 만든다. U2 의 M2 INSERT 값은 이 합친 초안으로 쓴다):

| 키 | 초안 |
|---|---|
| member.cardDescription | 받은 쿠폰 번호를 넣으면 크레딧이 바로 들어와요. 쿠폰 크레딧은 유효기간이 있고, 유효기간이 짧은 크레딧부터 쓰여요. 현금으로 환불되지 않아요. |
| errors.COUPON_MEMBER_WITHDRAWAL_PENDING | 탈퇴 요청 처리 중에는 쿠폰을 등록할 수 없어요. |

5. **키 목록 대조(단계 3a '`M2` INSERT 값의 키 = 코드 키 목록')를 M2 전에 통과시키는 방법**: `tests/bundle30-coupon-content.test.mjs` 가 ① 지금은 계획서 7-4 표 + 위 4번 표를 합친 초안의 키 = 코드 키 목록(`admin.*` 3개 포함)이고 그 초안이 코드 검사를 통과하는지 본다 ② M2 파일(`supabase/migrations/20261230101000_coupon_core.sql`)이 생기면 **자동으로** 그 파일의 `'coupon_content', '{…}'::jsonb` 값을 뽑아 키 = 코드 키 목록, 코드 검사 통과, 값 = ①의 초안까지 대조한다(M2 가 있는데 값을 못 뽑으면 실패). U2 는 INSERT 를 이 꼴(키 문자열 뒤 쉼표, 작은따옴표 JSON, `::jsonb`)로 쓰거나 시험의 추출식을 함께 고친다.
6. **'1차 파일에 새 DB 객체 이름 없음' 검사**(`tests/bundle30-coupon-display.test.mjs`): 이름 목록 = 계획서 기준 목록(새 표 9개·새 함수·트리거 함수·설정 정책 이름) ∪ M2·M3 파일이 있으면 그 파일의 `CREATE TABLE`/`CREATE FUNCTION`/`CREATE POLICY` 이름 중 앞선 마이그레이션에 없던 것. 단어 경계로 찾는다(`coupon_redemption` 거래 종류 값은 표 `coupon_redemptions` 와 다름). 코드 2차에서 새 객체를 부르게 될 1차 파일(회원 크레딧 `page.tsx`·`admin-member-detail-server.ts`·관리자 회원 상세 `page.tsx`)은 시험의 `SECOND_STAGE_ALLOWED` 표에 '2차에서 허용할 이름'을 적게 해 두었다(지금은 모두 빈 목록). **U3(코드 2차)는 이 표에 부르는 이름만 더한다.**
7. **충전 환불 안내(6-2 `point-charge-refunds-server.ts:127,169`)**: 169행 쪽(크레딧 화면 환불 칸 안내)은 회원 크레딧 `page.tsx` 에서 원천이 coupon 이고 문구가 있으면 `coupon_content.member.refundBlocked` 로 바꿔 넣는다(`point-charge-refunds-server.ts` 는 그대로 — 그 함수는 원천 분류를 모름). 127행(환불 요청 route 오류 문구 '결제로 충전한 크레딧만 환불할 수 있습니다.')은 그대로 둔다 — 쿠폰 원천의 환불 버튼은 비활성이라 정상 경로로는 나오지 않고, 나와도 사실과 맞다(route 에서 문구를 읽으려면 원천 조회가 더 필요).
8. **`totals.grantCredits` 화면 설명**(6-2): 이 값은 내려받기 작업 기록 details 에만 들어가고 보이는 화면이 없어 `sales-report-server.ts` 에 주석으로만 적었다.
9. **바꿀 것 없음 확인**: `src/lib/credits.ts`(타입이 `CreditSourceCategory` 를 따라감), `src/lib/mypage-history-filters.ts`(분류 값 비교라 '쿠폰' 옵션이 그대로 동작), `src/lib/admin-credit-transactions-server.ts`(이미 `resource_type` 을 실어 보냄 — 거래 목록은 종류 함수가 쿠폰을 가린다), `src/lib/market-refunds.ts:1200-1234`(분류를 그대로 실어 보내므로 1차 판정은 화면에서. 계통 판정은 2차).
10. **문구를 못 읽을 때(DB 적용 전 포함)**: 쿠폰 원천 이름표 '기타 지급'(refunded 면 '기타 지급 / 회수'), 거래 이름표 '지급'·설명 '크레딧 N개 지급', 회수 행 이름표 '회수'·설명은 저장된 설명, 회수 배지 '회수', '쿠폰' 거르기 옵션은 숨김, 환불 칸 안내는 기존 문구. 모두 기존 공통 단어.
11. 쿠폰 계통 재지급 원천의 '회수됨' 배지: 판정 함수 `isRevokedCouponSource` 는 `originCategory` 인자를 이미 받는다(시험 포함). 화면 데이터에 `originCategory` 를 싣는 것은 계통 조회가 붙는 2차.

**5회차 남은 minor 중 이번(1차)에 반영한 것**: 7-4 '유효기간이 짧은 크레딧부터 쓰여요'(위 4번 표), 6-2 월간 카드 '충전·지급' 설명에 원화 매출 위치, 6-2 `getTypeBadge` 용 `resource_type` 을 `/mypage/credits` 거래 select 에 추가, 탈퇴 요청 대기 회원 문구 분리(코드 키·초안 — DB 쪽은 U2, 위 3번), 7-2 자료 환불 대표 정산 화면 안내(분류 coupon 판정 — 계통 판정은 2차). 나머지(지급·마이그레이션·화면 2차 항목)는 U2 이후.

**검증(U1, 2026-12-03 — `next build` 는 공통 규칙대로 하지 않음, 운영 DB·localhost 쓰기 없음)**
- `node --test tests/bundle30-coupon-code.test.mjs tests/bundle30-coupon-content.test.mjs tests/bundle30-coupon-display.test.mjs tests/bundle23-sales-report.test.mjs` → 28 통과·0 실패(번호 3·문구 5·표시 8·판매 보고서 12).
- `node --test tests/*.mjs` 전체 → 2636개 중 통과 2583·실패 43. 실패 43개 이름이 구현 전 기존 실패 목록과 **정확히 같음**(새 실패 0).
- `npx tsc --noEmit` → `src`·`tests` 오류 0(남은 5줄은 `.next/types/validator.ts` 의 옛 생성 파일이 지금 없는 결제 route·화면을 가리키는 것 — 이번 변경과 무관).
- `npx eslint`(바꾼·새 파일 19개) → 오류·경고 0.

### U2 — 단계 1 DB 파일(마이그레이션 4개·되돌리기 4개·DB 계약 시험)(2026-12-03, 운영 적용 없음 — 작업 트리에만 씀, 커밋 안 함)

**바꾼 파일**
- 새 파일: `supabase/migrations/20261230100000_coupon_existing_ddl_1.sql`(M1)·`20261230101000_coupon_core.sql`(M2)·`20261230102000_coupon_reports.sql`(M3)·`20261230103000_coupon_existing_ddl_2.sql`(M4), `supabase/rollback/` 의 같은 이름 `_down.sql` 4개, `tests/bundle30-coupon-db-contract.test.mjs`(9절 단계 1 ①~㉔ + 정규화·설정·예외 이름·보고 시험).
- 기존 파일: `src/lib/admin-permissions.ts`(`coupons.*` 4개), `tests/admin-permission-grants-contract.test.mjs`(최신 정의 파일 이름·더한 이름 4개·치환 대조 — 4-5), `tests/admin-permissions.test.mjs`(권한 목록 24개·coupons 모양·'의존의 의존도 평평하게' 규칙), `tests/bundle12-member-suspension-contract.test.mjs`(12번 정의 목록 대조에서 coupons.* 도 빼기 — 28번 때와 같은 꼴).

**대표 답(2026-12-03) 반영** — 1-2 Q5·Q7 은 6판에서 이미 확정 문장으로 적혀 있어 본문은 그대로 두고 DB 에 반영했다.
- Q5: `coupon_distributions` 담당 열·CHECK 4개·트리거(배정 열만 판 번호 +1 로 바뀜), 이력 표 `coupon_distribution_assignments`(추가 전용·UNIQUE(distribution_id, revision)), `take_coupon_codes` 담당 인자 2개(멱등 대조는 **처음** 담당 값 — 나중에 바뀌었으면 이력 revision 1 의 before 로 대조), `set_coupon_distribution_assignee`(배포 행 하나만 잠금). 배정 관리자에게 다시 보기·배포 취소를 주지 않는다는 판단과 근거는 3-7 4-1 그대로이고, 계약 시험 ㉓ 이 두 함수·하루 합 조회에 `assignee` 가 없음을 확인한다.
- Q7: `set_coupon_policy` = `coupon_actor_allowed(p_actor, 'coupons.limits.manage')`(대표는 참), 판 번호·사유 필수·작업 기록 before/after/changed_keys/actor_role, **직원이면 같은 거래에서 `admin_events`**(`required_permission 'owner'`, dedupe `coupon_policy:<작업 기록 id>`, 예외를 잡지 않아 알림 실패면 변경도 롤백). 기본 상한은 4-4 값 그대로(계약 시험이 계획서 JSON 과 대조). 문구 편집은 `coupons.manage` 그대로.

**정한 것·계획서와 다르게 한 곳(이유)**
1. **내부 도우미를 더 둠**(모두 INVOKER·실행 권한은 소유자 postgres 만 — 쿠폰 함수(DEFINER)만 부른다): `coupon_policy_valid`(설정 함수와 사용 함수가 같은 검사를 쓰게), `coupon_content_valid`(문구 저장 검사 — U1 규칙과 같음: 키 목록 정확히·앞뒤 공백 뺀 1~300자·제어 문자 금지·키별 자리표시), `coupon_ledger_description`(원장 설명 — 문구 없으면 NULL), `coupon_actor_is_owner`, `coupon_record_attempt`(counted 는 reason 으로), `coupon_insert_codes`(만들기·번호 추가 공통 생성 루프), `coupon_create_existing`·`coupon_take_existing`·`coupon_revoke_existing`(멱등 대조 — 잠금 앞·뒤 두 번 부름), 트리거 함수 `guard_coupon_redemption_mutation`·`guard_coupon_append_only`.
2. **회수 기록 행·항목·수령 표시는 회원 루프 뒤에 한 번에 넣는다**(5-8 ⓐ 의 '항목 행·수령 행 표시'를 루프 안에서 하지 않음): `coupon_revocations` 는 추가 전용(UPDATE 금지)인데 항목·수령 행이 FK 로 그 행을 참조하므로 합계를 알기 전에 넣을 수 없다. 원천 UPDATE → 잔액 재계산·profiles → 거래 행(같은 최종 잔액) 순서(3-3)는 그대로이고 계약 시험 ⑦ 이 확인한다.
3. **회원 결과 코드 `COUPON_MEMBER_WITHDRAWAL_PENDING`**(U1 3번): 탈퇴 요청 대기만 이 코드, 관리자·탈퇴·정지·잠근 뒤 회원 없음은 `COUPON_MEMBER_NOT_ELIGIBLE`. 둘 다 기록·셈 없음.
4. **보고 `coupon_revoke` 줄의 credits 는 양수**(회수량): 같은 함수의 `admin_revoke`·`charge_refund_recovered` 줄이 양수라 맞췄다. U1 표시 시험의 예시(−700)는 표시만 보는 값이라 그대로 두었다 — 코드 2차(U3)가 화면에서 부호를 다룰 때 이 점을 본다.
5. **`COUPON_SELF_TARGET` 은 쓰지 않았다**(5-0 목록에만 있고 쓰는 곳이 설계에 없음 — 관리자 계정은 받기에서 `NOT_ELIGIBLE`, 대상 회원을 고르는 관리자 쿠폰 함수가 없음). 대신 더한 예외 이름: 보호 트리거 `COUPON_CODE_APPEND_ONLY`·`COUPON_DISTRIBUTION_APPEND_ONLY`·`COUPON_REDEMPTION_APPEND_ONLY`·`COUPON_APPEND_ONLY`, 받기 이중 안전 `COUPON_CODE_STATE_CHANGED`, M1 down `COUPON_DOWN_BLOCKED_HAS_COUPON_SOURCES`, 계통 나눔 `MARKET_ORDER_NOT_FOUND`(route 한글 표는 U3 이후가 계약 시험 목록과 대조).
6. **설정 검사 세부**: 키 12개 정확히(모르는 키 거절), `maxTakePerAction ≤ 5000`(계획에 상한이 없어 번호 생성 상한과 같게). `set_coupon_policy`·`save_coupon_content` 의 판 번호(version·revision)는 함수가 +1 해서 넣는다(화면이 보낸 값의 판 번호는 무시). 바뀐 키가 없으면 `already:true`(작업 기록·알림 없음).
7. **입력 세부**: 공용은 `one_per_member` 항상 true, NULL 이면 true. 시작 NULL → now(). 1회용 첫 묶음의 멱등 키는 `'create:' || 만들기 키`(번호 추가는 `create:` 로 시작하는 키를 받지 않음). 배포 메모·담당 이름은 제어 문자 금지. 배포 취소는 한 번에 1~5000개·같은 쿠폰만, 같은 사유로 이미 폐기된 번호는 건너뜀(모두 건너뛰면 `already:true`·작업 기록 없음). 다시 보기는 0개여도 매번 작업 기록.
8. **읽기 함수 반환**(화면용 — U3 이후가 씀): `get_coupon_detail` 에 `statusChangedByLogin`·`statusChangedByOwner`(Q19 위험 영역 카드), 목록 함수 쪽 크기 1~200(기본 50 — 5회차 minor '쪽 크기'의 DB 쪽), `preview_coupon_revoke` 는 `redemptions·credits·recoverable·recoverableReissued·expired·unrecoverable·batchSize·rounds`.
9. **FK 검사는 구조로**: M4 VERIFY·M4 down·M2 사전 확인은 `pg_get_constraintdef` 글 대신 이름·참조 표(relname)·열·`confdeltype` 로 대조한다(정의 글은 search_path 에 따라 `public.` 이 붙기도 함).
10. **`src/lib/admin-permissions.ts` 를 9절 단계 5 보다 먼저 고쳤다**: M2 가 권한 교체 함수를 다시 정의하면 기존 계약 시험(`admin-permission-grants-contract`)이 '최신 정의의 이름 목록 = 코드 목록'을 보므로 코드에도 4줄이 있어야 시험이 깨지지 않는다. 그래서 이 파일은 **코드 2차** 쪽이다 — M2 적용 전에 운영에 나가면 권한 부여 화면에 쿠폰 권한이 보이고 저장하면 `ADMIN_PERMISSION_UNKNOWN` 이 난다(돈·데이터 영향 없음). 1차 push 묶음에 넣지 않는다.
11. **5회차 남은 minor 중 이번(U2)에 반영한 것**: 5-6 10번(잠근 뒤 회원 없음 → `NOT_ELIGIBLE` 결과), 5-1(coupons INSERT 만 unique_violation 블록), 5-6 15번(원장 설명 NULL 로 진행), M2 down 의 'M4 FK 이미 없음' 검사(계약 시험 ㉑), `apply_payapp_feedback` 지문(1859412411fc132dacfae4ca7a89eba4 — M2 사전 확인), 4-1 순서(M1 파일이 8-1 '파일 안 순서'), 6-6 연결 없는 system_refund → `otherFree`. **남은 것**: 리허설 쪽(light 사본에서 M1 의 `LOCK TABLE system_settings` 줄 빼기, d2 SAVEPOINT 재사용)은 단계 2, 화면·route 쪽(5-8 회수 중 재개 막기·lock_timeout 안내, 7-2 직원 '회원당 1번' 칸, 메뉴 아이콘)은 U3 이후.

**사전 확인 지문(2026-12-03 운영 읽기 조회 `md5(pg_get_functiondef(oid))`)**: 계획 8-2 의 함수 49개를 다시 재 계획서 값과 모두 일치(바꾸는 3개 aa41cfbf·3a630c89·2fcea147 포함), `apply_payapp_feedback` 1859412411fc132dacfae4ca7a89eba4. 사전 확인이 보는 구조 값(원천 참조 FK 6개 규칙 `credit_consumption:c,credit_transactions:n,market_refund_reissued_sources:c,payment_history:n,payment_orders:r,refund_requests:c`, 기존 정책 12개 꼴, `admin_events` 열 10개·`delivery` 기본값 `'full'::text`·변경 막기 트리거, 두 표 기본 키, `extensions.gen_random_bytes`, `withdrawn_member_record_events` ACL `{postgres=arwdDxtm/postgres}`)도 읽기 조회로 맞춰 봤다(DO 블록은 `--read-only` 가 받지 않아 같은 식을 SELECT 로).
- 새 정의 지문은 파일 글로 다시 잰 값(계약 시험)과 로컬 PG 17.11 의 `pg_get_functiondef` 값이 같음을 확인했다(아래 검증).

**검증(U2, 2026-12-03 — 운영 DB 는 읽기 조회만, 쓰기·DDL·리허설 없음, `next build` 안 함)**
- 로컬 PG 17.11(작업 폴더의 임시 클러스터, 운영 정의를 옮긴 뼈대 — 기준 함수 지문 6개가 운영 값과 같음)에서 M1→M2→M3→M4 적용(사전 확인 블록만 빼고 — 운영 함수 49개가 없어서) → 각 파일 VERIFY 통과. 사전 확인 블록은 단계별 로컬 DB 에서 따로 끝까지 실행(운영에만 있는 지문·표 권한 대조 부분은 위 읽기 조회로 대신).
- 로컬 동작 시나리오: 공용 쿠폰(받기·같은 요청 재전송·소진·이미 받음 기록 없음·실패 제한·관리자·탈퇴 요청 대기), 1회용(가져가기·담당 계정/이름·잘못된 담당·NOT_ENOUGH·남의 번호 다시 보기 빈 목록(대표·배정된 관리자)·배포 취소 권한·폐기/미배포 번호 입력·사용됨·같은 쿠폰 다른 번호), 담당 변경(판 번호·같은 값·권한·이력 before), 보호 트리거, 대표 중지 → 직원 재개 거절, 직원 하루 총량(공용 30,000 + 가져가기 20,000 → 1개 더 `remaining=0`), 상한 설정(직원 변경 대표 알림 1건·대표 변경 알림 없음·판 번호 충돌·범위 밖 거절), 회수(미리보기 = 실제, 멱등, 회원별 affected, 쿠폰 원천 S + 재지급 자손 D 두 거래 행의 balance_after 같음, `get_credit_balance_snapshot` 세 값 같음), 완전 삭제·원천 DELETE 뒤 수령 행 SET NULL·회수 항목 유지, 보고(`coupon`·`coupon_reissue`·`coupon_revoke` 줄·잔액 coupon·대시보드 couponC·계통 나눔·계통 목록), service_role 이 `coupon_codes` 를 못 읽음 — 모두 기대대로.
- 되돌리기: 빈 상태에서 M4→M3→M2→M1 down 통과 뒤 바뀐 함수 지문이 바탕 값(aa41cfbf·3a630c89·2fcea147)·정책 12개로 돌아옴, 수령이 있으면 M2 down 이 `COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS` 로·그 뒤 M1 down 이 'M2 down 먼저' 로 멈춤.
- `node --test tests/bundle30-coupon-db-contract.test.mjs` → 29 통과. `node --test tests/*.mjs` 전체 → 2665개 중 통과 2612·실패 43(나머지는 건너뜀 표시), 실패 이름이 기존 실패 목록과 정확히 같음(새 실패 0). `npx tsc --noEmit` → `.next/types` 옛 생성 파일 5줄만(U1 과 같음). `npx eslint`(바꾼 TS·시험 파일 5개) → 오류·경고 0.

### U3 — 단계 2 리허설 생성기(8-4: 생성기·생성 SQL 7개·`--check` 계약 시험)(2026-12-03, 운영 실행 없음 — 작업 트리에만 씀, 커밋 안 함)
(U1·U2 기록이 'U3(코드 2차)' 라고 부른 일은 이 다음 단위로 밀린다 — 이름만 바뀜.)

**바꾼 파일**
- 새 파일: `supabase/scripts/bundle30_rehearsal/generate.mjs`(생성기), 같은 폴더의 생성 SQL 7개 `a_apply.sql`·`b_redeem.sql`·`c_distribution.sql`·`d1_revoke_refund.sql`·`d2_withdrawal.sql`·`e_reports.sql`·`f_down.sql`(손으로 고치지 않는다 — 원본 마이그레이션·되돌리기가 바뀌면 `node supabase/scripts/bundle30_rehearsal/generate.mjs` 로 다시 만든다), `tests/bundle30-coupon-rehearsal-contract.test.mjs`(계약 시험 8개 — `--check`, 사본을 되돌리면 원본과 같음, light 구역, 거래 머리·ROLLBACK·잠금 순서, profiles 쓰기의 @test.com 조건, setup 조건, 8-4 결과 코드와 그 이름이 30번 파일에 있는지, 표지).
- 마이그레이션·되돌리기·코드 파일은 바꾸지 않았다.

**정한 것·계획서와 다르게 한 곳(이유)**
1. **M2 light 사본에서도 한 구역을 뺀다**: M2 사전 확인의 'M1 정책 2개 있음'(`PRECHECK: M1 (20261230100000) not applied`) 구역. light 사본(8-4)은 M1 정책을 만들지 않으므로 이 구역이 있으면 b~f 의 M2 사본이 멈춘다. 정책을 만드는 a_apply 는 M2 전체 사본(이 구역 포함)을 쓴다. 그래서 '사본이 원본과 다른 곳'은 ① 시간 제한 줄 ② M1 light 3구역(설정 잠금 줄·정책 2개·정책 VERIFY — 5회차 minor 의 `LOCK TABLE system_settings` 줄 제거 포함) ③ M2 light 1구역 ④ M1 down light 4구역(정책 사전 확인·설정 잠금 줄·정책 DROP·정책 VERIFY)이다. 계약 시험이 사본의 표지 줄을 원래 구역으로, 리허설 시간 제한을 원래 줄로 되돌리면 원본과 글자 하나까지 같음을 확인한다.
2. **시간 제한**: 파일 머리에서 `lock 2s·statement 8s·transaction 10s` 를 한 번 걸고, 사본의 시간 제한 줄은 `lock 2s·statement 8s` 두 줄로 바꾼다(거래 중간에 transaction_timeout 을 다시 걸지 않는다).
3. **기대 잠금 대조 방식**: 대조 범위는 '파일이 시작할 때 있던 public 표'에 걸린 ShareUpdateExclusive 이상, 비교는 **표별 가장 강한 단계**로 한다(같은 표에 AE 와 SRE 가 함께 걸리는 a·d2·f — 계획 8-4 의 '실효는 AE'). 경우 안에서 잡았다 경우와 함께 풀린 잠금도 놓치지 않게 경우 끝마다 `pg_locks` 를 모은다. 전체 목록(`raw`)도 결과에 남긴다. 순서는 생성기·계약 시험이 파일의 LOCK 문 순서로 확인한다(a: 원천 AE → 설정 AE → 원천 SRE → profiles SRE, d2: 원천 AE → 원천 SRE → profiles SRE, f: 맨 앞 profiles AE → 원천 AE).
4. **자료 구매는 `checkout_market_selection` 대신 같은 차감 함수 `consume_credits` + 주문 행**(d1·d2·e): 실제 결제 함수는 상품·가격·구매 동의 상태에 묶여 거래 안에서 고정할 수 없다(28번 리허설도 같은 이유로 직접 부르지 않음). 쿠폰 원천이 먼저 쓰이는지(만료 빠른 원천부터)는 `consume_credits` 가 정하므로 8-4 (1)의 목적은 그대로 본다. 회원 U 는 '이틀 안에 끝나는 쓸 수 있는 원천이 없는 시험 계정'으로 고르고 쿠폰 유효기간을 1일로 둔다. e 의 보고 시험은 몫을 고정하려고 원천을 정해 차감한 주문(`buy_from`, 원장·`credit_consumption` 행 포함)을 쓴다.
5. **재지급 만들기**: 한 거래 안에서는 `now()` 가 같아 '구매 때보다 남은 기간이 짧음'(`market_refund_allocate` 의 재지급 조건)이 생기지 않으므로, 쿠폰 유효기간 1일 + 그 주문의 `created_at` 을 하루 앞으로 옮긴다. d1 (6-2)의 S 복구는 S 의 `expires_at` 을 60일로 늘린 뒤 둘째 주문을 환불해 만든다(대안 경로는 쓰지 않음).
6. **d1 (6-2) 의 마지막 거래 잔액**: 같은 거래 안의 거래 행은 `created_at` 이 모두 같아 `get_credit_balance_snapshot` 이 '마지막 행'을 가릴 수 없다. 그 경우가 앞서 만든(회수 아닌) 거래 행만 1초 앞으로 옮긴 뒤 세 값(latest = ledger = profile)을 본다.
7. **e 의 부분 환불(6-6 ④)**: 부분 환불 함수의 실제 호출은 서브상품 구성이 필요해 거래 안에서 만들지 않고, '충전분 먼저 복구한 승인된 부분 환불' 꼴(요청 행 `approved`·`partial`·배정 항목, 주문 환불 합, 원천 복구)을 직접 넣어 계통 나눔만 본다.
8. **d2 계정(5회차 minor)**: 운영 @test.com 5개 중 결제·결제 시도가 없는 계정은 1개뿐이다(2026-12-03 건수 조회). 그래서 (8)(9)(10) 세 경우가 그 한 계정 N 을 경우마다 되돌려(PL/pgSQL 예외 블록 = SAVEPOINT) 다시 쓴다. **(9) 대상 조건**: 결제 주문 0·결제 시도 0·`member_withdrawal_facts` 의 `hadPayment=false`·`fullDeleteAllowed=true`·대기 탈퇴 요청 없음·T1(대표 역할)이 아님 — setup 이 고르고 경우마다 다시 확인한다. 탈퇴는 대표 경로(이메일 요청 행 + `anonymize_member(…, 'owner', …)`)로 한다(회원 스스로 탈퇴 스위치 `selfAnonymizeEnabled` 가 운영에서 꺼져 있어 바꾸지 않으려고). (9) 는 `fullDeleteMember` 와 같은 순서(관리자 이벤트 정리 → exam_papers·questions·support_tickets·credit_transactions·ai_question_generation_runs → profiles)를 서비스 키 역할로 한다.
9. **b (5) 탈퇴 요청 대기**: 결과 코드는 `COUPON_MEMBER_WITHDRAWAL_PENDING`(U1 3번·U2 3번). 요청 행은 거래 안에서 넣을 수 있다(그 표의 보호 트리거는 UPDATE·DELETE 만 막는다 — 운영 트리거 조회). 넣지 못하면 로그만 남기고 계약 시험으로 대신한다.
10. **d1 (8) 회수 시간**: '1건당 시간 × 500 ≤ 4초'는 결정 자료라 넘어도 리허설을 멈추지 않고 결과에 '기준 넘음 → revokeBatchSize 를 낮춰 기록'으로 남긴다. 공용 쪽 'affected 에서 0 인 회원 빠짐'은 T3 의 쿠폰 원천을 다 쓴 것(남은 몫 0)으로 만들어 본다.
11. **c 는 한 파일**: 로컬 실행 59ms 라 6판 경우(담당·상한 권한)를 `c2_assignment_policy.sql` 로 나누지 않았다. 운영에서 10초를 넘으면 그때 나눈다(계획 8-4 그대로).
12. **행위자**: 실제 대표·직원 계정은 읽지도 행위자로 쓰지도 않는다. T1=대표 역할, X·Y·Z·S·W 는 T2·T3·T5 를 경우마다 직원으로 바꿔 쓰고 권한 행은 postgres 로 지우고 넣는다. profiles 를 바꾸는 문장(`set_admin`·`mark_withdrawn`·`ledger`·`delete_test_profile` 도우미)은 모두 `auth.users.email LIKE '%@test.com'` 조건 안에 있고, 생성기와 계약 시험이 이를 확인한다.

**5회차 남은 minor 중 이번(U3)에 반영한 것**: light 사본에서 M1 의 `LOCK TABLE system_settings` 줄 제거(위 1), d2 의 시험 계정 SAVEPOINT 재사용·(9) 대상 조건 명시(위 8). 남은 것: 화면·route 쪽(5-8 회수 중 재개 막기·lock_timeout 안내, 7-2 직원 '회원당 1번' 칸, 메뉴 아이콘, 쪽 크기·정렬 기본값)은 코드 2차 이후.

**실행 절차(대표 승인 뒤 새벽 — 운영 BEGIN … ROLLBACK, 반복 가능)**
1. 바로 앞에 `node supabase/scripts/bundle30_rehearsal/generate.mjs --check`(생성 파일이 원본과 맞는지) → 통과해야 돈다.
2. KST 01:00~03:00, pg_cron 시각을 비켜, 파일마다 바로 앞에 8-5 2 의 '한가한지 조회'를 보고(모두 0) 한 파일씩:
   `supabase db query --remote --yes -o json --file supabase/scripts/bundle30_rehearsal/<파일>`
   순서: `a_apply.sql` → `b_redeem.sql` → `c_distribution.sql` → `d1_revoke_refund.sql` → `d2_withdrawal.sql` → `e_reports.sql` → `f_down.sql`(f 는 profiles·원천을 맨 앞에서 AE 로 잡으므로 단독으로 한 번).
3. 결과는 마지막 SELECT(`_rh_log`)다. 하나라도 어긋나면 그 자리에서 `RH FAIL [경우] …` 오류로 거래 전체가 되돌려지고 결과 표 대신 오류가 나온다(아무것도 남지 않음). 고친 뒤 같은 파일을 다시 돌린다.
4. 다 돈 뒤 운영에 흔적이 없는지 읽기 조회: `SELECT to_regclass('public.coupons'), (SELECT count(*) FROM system_settings WHERE key IN ('coupon_policy','coupon_content')), (SELECT count(*) FROM pricing_plans WHERE name = 'rh30 리허설 요금제'), (SELECT count(*) FROM payment_orders WHERE order_id LIKE 'rh30-%')` → NULL·0·0·0.

**기대 결과 표(통과 기준 — 각 파일 결과의 `locks`·`time` 행과 경우 행)**

| 파일 | 경우(결과 행의 test) | 통과 기준 |
|---|---|---|
| a_apply | A1: 정책 2개·설정 판 1·회원 입력 꺼짐·직원 하루 총량 50,000·M4 FK 2개(SET NULL), service_role 이 번호 표 SELECT·입력 기록 INSERT·내부 도우미 실행 → 권한 오류, 쿠폰·수령·배포 표 읽기 OK / AZ: M1 down 정책 DROP 구역 → 쿠폰 정책 2개만 사라지고 기존 12개 그대로 | 사본 사전 확인·VERIFY 통과, `locks` = `credit_sources:AccessExclusiveLock, profiles:ShareRowExclusiveLock, system_settings:AccessExclusiveLock`, `time` ≤ 10000ms |
| b_redeem | B1: 8-4 b (1)(2)(2-1)(2-2)(6) — 소진 EXHAUSTED(기록 counted=false), 이미 받음(기록 없음), 같은 요청 키 already, 중지 중 6번 UNAVAILABLE·RATE_LIMITED 아님, 회수 뒤 재전송 already·revoked:true, 원천 coupon·만료 = 받은 시각 + 30일, 잔액 세 값 같음, 거래 행 모양·설명 문구 / B2: (3) 형식 3·없는 번호 2 → 6번째 RATE_LIMITED / B3: (4) 스위치 꺼짐·설정 검사 실패 → DISABLED / B4: (5) 관리자·탈퇴 표시 → NOT_ELIGIBLE, 탈퇴 요청 대기 → WITHDRAWAL_PENDING, 기록·지급 없음 | 모든 경우 행이 나오고 `RH FAIL` 없음, `locks` = `credit_sources:AccessExclusiveLock`, `time` ≤ 10000ms |
| c_distribution | C1: 8-4 c 의 1회용 흐름(NOT_ENOUGH available=2·폐기/미배포 CODE_INVALID·CODE_USED·같은 번호 재입력 기록 없음·already_other_code·ACTOR_FORBIDDEN·CODE_NOT_YOURS·manage 취소·멱등 already(번호 원문 없음)·다시 보기 1행 작업 기록·대표 다시 보기 빈 목록·NOT_ACTIVE 하루 합 그대로·RESUME_OWNER_ONLY·ONE_PER_MEMBER_OWNER_ONLY) / C2: 직원 하루 총량 50,000(공용 30,000 + 가져가기 20,000 → 1개 더 remaining=0, 1회용 만들기·번호 추가 세지 않음, 대표 세지 않음) / C3: 담당 배정(6판 — 계정·이름·잘못된 담당·배정된 Y 다시 보기 빈 목록·취소 NOT_YOURS·판 번호·이력·already·REVISION_CONFLICT·FORBIDDEN·manage 성공·APPEND_ONLY·하루 합은 실행자, 사용 기록에 끝 4자리·담당·X 로그인 ID·메모) / C4: 상한 설정 권한(6판 — FORBIDDEN, limits.manage 직원 60,000·작업 기록 전/후·대표 알림 1행, VERSION_CONFLICT, 대표 변경 알림 없음, 새 값 60,000 으로 셈) | 같음(`locks` = `credit_sources:AccessExclusiveLock`). 10초 넘으면 C3·C4 를 `c2_assignment_policy.sql` 로 나눈다 |
| d1_revoke_refund | D1: (1) 쿠폰 원천 0·충전 원천 그대로·결제 취소 자격 allowed (2) 재지급(system_refund + 연결, 계통 coupon) (6) NOT_ACTIVE (6-1) REVOKE_NOT_FOUND (3) 회수 1,000·회수 못 함 1,000·affected·두 원천 0·refunded·원장 coupon_revoke·항목 2 (7) 같은 키 already (4) NEEDS_OWNER (5) ITEMS_INVALID → 미지급 성공·SHORTFALL 경보 / D2: (6-2) S·D 각 1,000 → 수령 1건 회수 2,000, 회수 거래 행 2개 같은 잔액 = profiles.credits, 스냅샷 세 값 같음 / D3: (8) 1회용 50건 회수 시간(기준 안/넘음 기록)·affected U 5,000, 공용 4건 affected 3명 | 같음(`locks` = `credit_sources:AccessExclusiveLock`), (8) 은 기록만 |
| d2_withdrawal | W1: (8) 받기 → 구매 → 환불(재지급 연결) → 회수(항목 2) → 대표 익명화 성공, 원천·연결 삭제, 수령 행 원천 NULL·user_id 그대로, 항목 그대로 / W2: (9) 완전 삭제 순서 그대로 성공, 수령 행 user_id·원천 NULL / W3: (10) 받기 → 익명화 → 1건 회수 → 회수 0·RAISE 없음·수령 행만 회수 표시 | 같음(`locks` = `credit_sources:AccessExclusiveLock, profiles:ShareRowExclusiveLock`) |
| e_reports | E0: 사본 전 바탕 정의(3a630c89·2fcea147) 결과 저장 / E1: 같은 기간 새 정의 = 바탕(줄·경고·잔액 같음, coupon 0, 대시보드 n·c 같고 couponC 0) / E2: 지급 coupon 2건 3,500·coupon_reissue 1,000·잔액 coupon 1,500, 끊긴 연결 → system_refund, 계통 나눔(재지급 원천 주문 coupon·sourceId 키), 미리보기 = 회수(1,500·재지급 500), NEEDS_OWNER → 미지급 정산, coupon_revoke 1,500·revoke_count_mismatch 없음, 사용 가치 coupon 0원, 대시보드 구매 4건·3,000·couponC 3,000, 환불 2건 c 1,000·couponC 1,000 ≤ c / E3: 섞인 주문 consumed 합 = 차감 합, 부분 환불 뒤 remaining 유상 0·쿠폰 5,000·합 = charged − committed | 같음(`locks` = `credit_sources:AccessExclusiveLock`) |
| f_down | F1: 쿠폰 지급 1건 → M4·M3 down OK → M2 down `COUPON_DOWN_BLOCKED_HAS_REDEMPTIONS`(표·수령 그대로) → M1 down 'M2 down 먼저' / F2: M4→M3→M2→M1(light) down 모두 OK, 쿠폰 표·함수·설정 키 없음, 분류 CHECK·보고 함수 2개·권한 교체 함수가 바탕 값, coupons.* 권한 행은 남음 | 같음(`locks` = `credit_sources:AccessExclusiveLock, profiles:AccessExclusiveLock`), 단독 실행 |

모든 파일의 마지막 경우 Z: 경우 밖에 쿠폰·수령·쿠폰 원천·coupons.* 권한 행·가짜 요금제·주문·환불 요청·대표 알림이 없고, 시험 계정 역할·탈퇴 표시가 그대로이며, 회원 입력 스위치가 꺼져 있다.

**검증(U3, 2026-12-03 — 운영 DB 는 읽기 조회만, 리허설 실행 없음, `next build` 안 함)**
- 운영 읽기 조회로 맞춘 사실: 시험 계정 5개 중 비결제 1개, 관련 표의 트리거(탈퇴 요청 표는 UPDATE·DELETE 만 막음, 주문 표 보호 트리거는 기간 열만, 재지급 연결 표는 지우기 조건부), 필수 열(결제 주문·결제사 거래·자료 환불 요청·탈퇴 요청·요금제·차감 기록), 기본값(거래 행·원천 `created_at` = now(), 탈퇴 요청 `created_at` = clock_timestamp()), `service_role` 은 BYPASSRLS·postgres 는 service_role 구성원, service_role 의 6개 표 DELETE·운영 함수 8개 실행 권한, 서버 17.11.
- 로컬 PG 17.11(U2 의 임시 클러스터, 운영과 무관): 뼈대 + 리허설 setup·흔적 검사가 읽는 표 + 운영 함수 원문(읽기 조회로 받아 둔 `market_refund_allocate`·`market_refund_settle`·`approve_market_refund`·`settle_market_refund_by_owner`·`consume_credits`·`credit_source_paid_root`·`refund_credits`·`get_point_charge_refund_eligibility`·`report_credit_usage_value`·재지급 연결 보호 트리거)에 생성 파일 7개를 그대로 실행(적용 사본의 사전 확인 블록만 뺌 — 운영 함수 49개 지문 대조라 로컬에 없음). **7개 모두 RH FAIL 없이 끝까지**, 잠금 = 기대 목록, 걸린 시간 43~83ms. 흉내(stub)로 돌린 곳: `prepare_payment_order`(주문 행만), `anonymize_member`·`member_withdrawal_facts`·`scrub_member_admin_events`(비결제 경로의 쿠폰에 닿는 삭제만), `market_order_upgrade_blocker`·`market_rebuild_order_entitlements`·`record_payment_alert`·`point_charge_refund_deadline` — 이 부분의 운영 동작은 첫 운영 리허설이 처음 본다.
- `node --test tests/bundle30-coupon-rehearsal-contract.test.mjs` → 8 통과. 생성 파일 한 줄을 바꾸면 `--check` 가 `stale` 로 실패하고 계약 시험 1개가 실패함을 확인한 뒤 다시 생성.

**확인 못 함(첫 운영 리허설이 본다)**: 운영 `anonymize_member`·`prepare_payment_order` 의 실제 동작(흉내로만 돌림), 운영 데이터 위에서 걸린 시간(로컬 수십 ms), 두 세션 동시 실행(8-4 '리허설로 확인할 수 없는 것' 그대로 — 계약 시험과 운영 적용 뒤 시험 쿠폰으로).

### U4 — 단계 3b 코드 2차 표시 + 단계 4 회원 route·쿠폰 등록 카드(2026-12-03, 운영 DB·localhost 쓰기 없음 — 작업 트리에만 씀, 커밋 안 함)

**대표 답(2026-12-03) 반영 여부**: 1-2 Q5·Q7 은 6판에서 확정 문장으로 이미 적혀 있고(U2 기록 머리 그대로), 이번 단위(표시·회원 route)는 담당 배정·상한 설정 권한에 닿는 곳이 없다(둘 다 단계 5 관리자 화면·route). 본문은 고치지 않았다.

**바꾼 파일**
- 새 파일: `src/lib/coupon-redeem.ts`(설정 키 `coupon_policy`·회원 입력 스위치 판정 `isCouponRedeemEnabled`·받기 결과 해석·안내 문구 고르기·일반 오류 안내 — 의존 없음), `src/lib/coupon-credit-origin.ts`(6-6 계통 나눔 해석·판정·기록 스냅샷 — 의존 없음, 양식이 씀), `src/lib/coupon-server.ts`(서비스 키: 계통 목록 `readCouponLineageSources`, 관리자 화면용 문구 `readCouponContentForAdmin`), `src/app/api/credits/coupons/redeem/route.ts`(회원 받기), `tests/bundle30-coupon-routes-contract.test.mjs`.
- 6-2 코드 2차 줄: `src/app/(solvook)/mypage/credits/page.tsx`(계통 → `originCategory`, 스위치 읽기), `.../_components/credits-view.tsx`(계통으로 '회수됨' 배지, 쿠폰 등록 카드 `CouponRedeemCard`), `src/lib/admin-member-detail-server.ts`(`couponLineage`), `src/app/(admin)/admin/users/[id]/page.tsx`('쿠폰 화면에서 회수' 링크), `src/lib/market-refunds.ts`(주문 환불 문맥 `creditOrigin`·대표 정산 원천 `originCategory`), `src/app/api/admin/market/orders/[id]/exception-refund/route.ts`(`couponAdminTexts`), `src/app/(admin)/admin/orders/market-exception-refund-dialog.tsx`(`WithdrawnCashRefundForm` 6-6), `src/app/(admin)/admin/refunds/market-refunds-client.tsx`(계통으로 회수된 쿠폰 안내).
- 기존 시험 갱신: `tests/bundle30-coupon-display.test.mjs`(2차 경우 6개·배지 인자·허용 표), `tests/admin-member-detail-contract.test.mjs`·`tests/admin-support-u2-3-contract.test.mjs`(새 모듈 가짜 한 줄), `tests/admin-kit-screen-parity.test.mjs`(현금 정산 기록 fetch 본문 — details 에 `credit_origin` 두 칸이 늘어 대조 글자를 고침), `tests/bundle12-member-suspension-contract.test.mjs`(전수 표 `blockWithConsent` 에 새 회원 route).

**정한 것·계획서와 다르게 한 곳(이유)**
1. **새 RPC 타입 = 타입 없는 경계**: `src/types/supabase.ts` 는 DB 가 운영에 없어 다시 만들지 않았다(6-2 표 마지막 줄 '단계 7 뒤'). 새 함수 3개(`redeem_coupon`·`list_coupon_lineage_sources`·`market_order_credit_origin_split`)는 기존 관례(`createAdminClient() as unknown as SupabaseClient` — `member-suspension-server.ts` 등)로 부르고, 결과는 손으로 쓴 해석 함수(`parseCouponRedeemResult`·`parseMarketOrderCreditOrigin`·`readCouponLineageSources` 안 검사)가 모양을 확인한다. 모양이 틀리면 받기는 500 일반 안내, 계통은 '출처 모름'·계통 없음(안전 쪽). 단계 7 뒤 타입을 다시 만들면 경계를 걷어낼 수 있다.
2. **계통 RPC 를 부르는 곳**: 회원 크레딧 page·관리자 회원 상세는 서버 도우미(`coupon-server.ts`)로 부른다 — 회원 상세 lib 은 '조회 전용: `.rpc(` 없음' 계약(`admin-member-detail-contract`)을 지키려고. 그래서 `SECOND_STAGE_ALLOWED` 에 DB 이름을 더할 일이 없었고, 대신 표가 아닌 글자 `coupons`(링크 주소 `/admin/coupons`·권한 이름·회원 route 주소 `/api/credits/coupons/redeem`)만 회원 상세 page·`credits-view.tsx` 에 허용했다. `market-refunds.ts` 는 그 파일을 가짜로 불러오는 기존 시험 3개(`market-refund-approve-rpc`·`bundle28-download-period`·`market-download-diagnosis`)를 건드리지 않으려고 새 모듈을 불러오지 않고 그 자리에서 부른다(타입만 `import type`). 계통 나눔 값은 문맥에 DB 값 그대로(`creditOrigin: unknown`) 싣고 양식이 `parseMarketOrderCreditOrigin` 으로 해석한다.
3. **계통 조회를 부르는 조건**: 회원 크레딧 page·대표 정산 문맥은 '환불 재지급(system_refund)이고 refunded 인 원천'이 있을 때만 부른다(그 원천의 배지·안내만 계통이 필요 — 쿠폰 분류 원천은 분류만으로 판정). 관리자 회원 상세는 늘 부른다(쿠폰 계통 재지급 원천은 active 여도 기존 회수 버튼 대신 링크여야 하므로). 실패는 모두 따로 잡는다(회원 상세 = `couponLineage: null`·크레딧 구역 정상, 회원 page = 계통 없이 기존 배지, 대표 정산 = 분류만).
4. **'쿠폰 화면에서 회수' 링크는 `coupons.manage` 가 있을 때만**(쿠폰 회수 권한). 회수 열 자체는 지금처럼 `credits.revoke` 일 때만 있다(기존 화면 대조 시험의 `...(canRevoke ? [{` 그대로). 쿠폰 계통 원천에는 `credits.revoke` 만 있는 직원에게 아무것도 보이지 않는다 — 쿠폰 계통 재지급 원천에 기존 버튼이 떠서 누르면 `ADMIN_REVOKE_SOURCE_MARKET_REFUND` 가 나던 일이 이 원천에서는 없어진다(계통을 읽은 경우). 쿠폰 id 를 못 찾으면 `/admin/coupons`(목록).
5. **6-6 현금 정산 양식**: ① 확인 칸 필수 조건 = 남은 몫의 쿠폰+그 밖의 무상+확인 불가 ≥ 1 **또는** 출처를 못 읽음 **또는** 쿠폰 문구(`coupon_content.admin`)를 못 읽음(계획 6-6 4 '못 읽으면 코드의 일반 경고 + 확인 칸 필수'). ② 문구를 못 읽을 때의 경고·확인 칸 이름은 코드의 관리자 내부 안내 두 줄(`CREDIT_ORIGIN_FALLBACK_*`). ③ '남은 몫에 유상(충전) 크레딧이 없어요'·'이 주문에 이미 현금 정산 기록이 있어요 — N건 · 합계 W원'·계통 이름표(유상(충전)·쿠폰 계통·그 밖의 무상·확인 불가)는 관리자 내부 안내라 코드에 둔다(6-2 마지막 문단 관례). ④ **기록 details 의 `credit_origin` 은 JSON 글자**: 기록 route(`/api/admin/users/[id]/withdrawal` `add_event`)의 details 는 값이 글자·숫자·참거짓·null 만 받는다(zod, `bundle10` 계약이 이 모양을 고정). 그래서 계통별 {consumed, refunded, remaining} 을 `JSON.stringify` 한 글자(1,000자 안)로 넣고, 확인 칸 체크 여부 `credit_origin_confirmed` 를 함께 넣는다. 출처를 모르면 `credit_origin: null`. route 의 검사는 넓히지 않았다. ⑤ 문구는 GET route 가 탈퇴 회원 주문일 때만 서비스 키로 읽어 `couponAdminTexts` 로 싣는다. ⑥ 5회차 minor '연결 없는 system_refund → otherFree' 는 DB(M3, U2) 가 정하고, 화면은 '그 밖의 무상'으로 보인다(모듈 머리 주석·시험).
6. **회원 route**: ① 회원 id 는 세션(`auth.getUser`), 동의 가드는 그 세션 클라이언트·사용자를 넘겨 부른다. ② `p_request_meta` 는 `null` — DB 받기 함수가 형식만 보고 저장하지 않으므로 회원 IP·기기를 넘기지 않는다. ③ DB 결과를 먼저 확정하고 문구는 그 뒤 회원 세션으로 읽는다(7-1). 문구를 못 읽으면 성공은 `ok:true`·`message:null`·숫자(카드는 기존 공통 단어 '크레딧 N개 지급'), 실패는 일반 안내. ④ 일반 오류 안내 `COUPON_REDEEM_GENERAL_ERROR`('쿠폰을 등록하지 못했습니다. 잠시 후 다시 시도해 주세요.')는 다른 회원 route 의 일반 오류 문장과 같은 공통 문장으로 코드에 두었다 — 로그인 없음·입력 형식(400)·DB 내부 오류·잠금 시간 초과(500, 5회차 minor '회수 회차가 쿠폰 행을 잡은 동안 받기는 lock_timeout')·모르는 결과 코드·문구 못 읽음에 쓴다. 대표가 이 문장도 고치고 싶으면 `coupon_content.errors` 에 키를 더하는 일이 필요하다(키 목록·DB 검사·마이그레이션 값 함께 — 이번에는 하지 않음). ⑤ 같은 요청 재전송인데 그 사이 회수됐으면 `ok:false`·`COUPON_ALREADY_REDEEMED` 문구·지금 잔액(5-6 3). ⑥ 탈퇴 요청 대기 회원은 DB 결과 `COUPON_MEMBER_WITHDRAWAL_PENDING` → 따로 둔 문구(U1 3번·U2 3번 — 5회차 minor). ⑦ 동의 막힘은 기존 응답 모양(`consentBlockResponse(…, 'plain')`)이고 카드는 공용 처리(`redirectToConsentIfRequired`), 정지·관리자 ID 는 route 가 준 안내를 보인다.
7. **카드**: page 서버가 `coupon_policy.redeemEnabled === true` 이고 문구를 읽었을 때만 `couponRedeemEnabled` 를 참으로 넘기고, 화면은 `couponRedeemEnabled && couponContent` 일 때만 그린다(설정 키가 없는 DB 적용 전·읽기 실패는 끔). 위치는 잔액 카드 아래 '충전·사용 경로' 안내 줄 바로 다음(그 줄은 잔액 카드에 붙은 안내라 사이에 넣지 않음). 새 공통 부품은 만들지 않고 `credits-view.tsx` 안의 작은 함수로 두어 기존 `cardClassName`·`controlClassName` 을 쓴다. 요청 키는 번호를 바꿀 때마다 새로(입력할 때마다), 같은 번호로 다시 누르면 같은 키, 성공하면 비운다.
8. **5회차 남은 minor 중 이번(U4)에 해당한 것**: `getTypeBadge` 용 `resource_type` 거래 select(U1 에서 반영 — 이번에 그대로인지 확인), 탈퇴 요청 대기 문구(route 가 그 코드의 DB 문구를 고름 — 시험이 결과 코드 전부를 대조), 회원 route 일반 오류 안내(위 6 ④), 6-6 `otherFree` 매핑(위 5 ⑥), `market-refunds-client` 표시(계통으로 쿠폰 계통 재지급 원천도 '회수된 쿠폰 크레딧' 안내). 남은 것: 5-8 회수 중 재개 막기·'전체 회수 전 일시 중지' 안내·7-2 직원 '회원당 1번' 칸·메뉴 아이콘·쪽 크기·정렬 기본값은 단계 5(관리자 화면·route).

**주의 — 코드 1차·2차가 같은 파일에 섞임(push 할 때)**: 6-2 의 1차 파일 중 `mypage/credits/page.tsx`·`credits-view.tsx`·`admin-member-detail-server.ts`·`users/[id]/page.tsx`·`market-refunds-client.tsx` 에 이번 2차 코드가 더해졌다. 계획대로 2차는 DB 적용(단계 7) 뒤에만 운영에 나가야 하므로, **1차만 먼저 push 하려면 이 작업 트리를 그대로 올리면 안 된다**(U1 상태로 나눠 올리거나, 1차·2차를 함께 DB 뒤에 올린다 — 대표 결정). 참고로 이 작업 트리를 DB 전에 올렸을 때의 동작(읽기 확인·시험 기준): 회원 카드는 설정 키가 없어 숨김, 회원 계통 조회는 그런 원천이 없어 부르지 않거나 실패해도 기존 배지, 관리자 회원 상세는 계통 조회 실패를 잡아 그대로 그리지만 **열 때마다 서버 로그에 오류 한 줄**, 탈퇴 회원 현금 정산 양식은 출처·문구를 못 읽어 **확인 칸이 필수로 바뀜**(안전 쪽이지만 지금 동작과 다름), 받기 route 를 직접 부르면 500 일반 안내. 돈·데이터 영향은 없다.

**검증(U4, 2026-12-03 — 운영 DB·localhost 쓰기 없음, `next build` 안 함, 화면은 브라우저로 보지 않음 — DB 적용 전이라 카드·계통·양식 값이 나올 수 없어 단계 8·9 체크리스트에서 본다)**
- `node --test tests/bundle30-coupon-display.test.mjs tests/bundle30-coupon-routes-contract.test.mjs` → 14 + 7 통과. 2차 경우: 계통 도우미 호출 모양·회원 page 조건·실패 시 계통 없음, 관리자 회원 상세에서 계통 조회가 예외를 내도 `credits.failed=false`·`couponLineage=null`·원천·잔액 그대로(가짜 DB 로 실제 실행), 링크 조건·주소, 대표 정산 계통 조건, 6-6 판정(남은 몫 쿠폰 → 칸 필수 / consumed 유상이어도 남은 유상 0·쿠폰 5,000 → 칸 필수·'유상 없음' 경고 / 남은 몫 유상뿐 → 칸 없음 / 확인 불가 ≥ 1·그 밖의 무상 → 칸 필수 / 앞선 현금 정산 → 경고 / 출처 실패·모양 틀림 → 경고·칸 필수), 스냅샷 1,000자 안, 양식 원문(버튼 막음·details), 주문 환불 문맥이 탈퇴 회원일 때만 계통 나눔을 부르고 실패하면 null(가짜 DB 로 실제 실행). route: 가드·입력 검사·RPC·문구 순서, 로그인·동의·입력 형식에서 RPC 없음, 성공 문구 치환·세션 회원 id, 문구 못 읽음(실패·키 없음·형식 틀림) → 성공은 숫자·실패는 일반 안내, 결과 코드 11개 문구, 모르는 코드, 회수된 재전송, 내부 오류·모양 틀림 → 500(문구 안 읽음), 스위치 판정(마이그레이션 처음 값 꺼짐), 카드 렌더 조건·요청 키·공용 동의 처리·접근성.
- `node --test tests/*.mjs` 전체 → 2686개 중 통과 2633·실패 43·건너뜀 10. 실패 43개 이름이 기존 실패 목록과 **정확히 같음**(새 실패 0, 사라진 실패 0).
- `npx tsc --noEmit` → `src`·`tests` 오류 0(남은 5줄은 `.next/types/validator.ts` 옛 생성 파일 — U1·U2 와 같음).
- `npx eslint`(바꾼·새 파일 18개) → 오류·경고 0.

### U5 — 단계 5 관리자 route·화면·메뉴·권한 + 단계 6 대시보드 couponC(2026-12-03, 운영 DB·localhost 쓰기 없음 — 작업 트리에만 씀, 커밋 안 함)

**대표 답(2026-12-03) 반영 여부**: 1-2 Q5·Q7 은 6판에서 확정 문장으로 이미 적혀 있어 본문은 그대로 두고 화면·route 에 반영했다.
- Q5(담당 배정): 가져가기 대화상자에 담당 칸(지정 안 함 / 관리자 계정 — 활성 관리자 로그인 ID 목록 / 이름 직접 입력 1~40자, "이름·별칭만 — 전화번호·계좌 같은 개인정보는 적지 마세요"·"담당은 표시용 — 번호를 다시 볼 수 있는 사람은 가져간 계정뿐" 안내), 배포 기록 탭의 [담당 바꾸기](실행자 본인 distribute·manage·대표에게만 보임, 사유 선택, 판 번호 충돌이면 안내 뒤 다시 읽음)·배정 이력 펼침, 번호 목록·사용 기록·배포 기록 세 표에 **"담당(배정)" + "가져간 계정(로그인 ID)"** 두 열. **배정된 관리자에게 다시 보기·배포 취소를 주지 않는다는 판단은 3-7 4-1 근거 그대로 유지**(배정을 바꾸는 것만으로 원문 열람이 다른 관리자에게 넘어가면 같은 번호를 두 사람이 알게 되어 D5·Q17 과 어긋남, 이름 배정은 계정이 없어 권한 규칙을 세울 수 없음, 배정 관리자가 원문이 필요하면 자기 계정으로 직접 가져가는 것이 정상 경로) — 화면도 이 규칙대로 다시 보기 버튼은 distribute 에게만, [담당 바꾸기]는 `canChangeCouponAssignee`(실행자 본인+distribute 또는 manage)로만 그린다.
- Q7(상한 설정 권한): `PUT /api/admin/coupons/policy` 가드 `coupons.limits.manage`(대표는 늘 통과 — 기존 `credits.limits.manage` route 와 같은 꼴), 설정 화면 상한 카드 `canEdit = hasAdminPermission(access, 'coupons.limits.manage')`, 직원 화면의 저장 버튼 위 "저장하면 대표에게 알림이 가요", 카드 아래 '마지막 변경: 로그인 ID · 시각'(작업 기록의 마지막 `coupon_policy_update`). 직원이 자기 하루 상한을 올리는 위험과 대응은 1-2 Q7·10절 R18 그대로(권한은 대표만·자기 부여 금지, 매번 작업 기록 전/후, 직원 변경은 같은 거래 대표 알림). 문구 카드는 계획 그대로 `coupons.manage`.

**바꾼 파일**
- 새 파일(lib): `src/lib/coupon-admin.ts`(이름표·탭·상한 키 목록·설정 해석·검사(DB `coupon_policy_valid` 범위와 같음)·담당 규칙·DB 예외 이름 → 한글 안내 표), `src/lib/coupon-admin-server.ts`(서비스 키: 관리자 쿠폰 함수 부르기·route 실패 응답·담당 입력 zod·목록·상한 상태·상세·번호 목록·배포 기록+배정 이력·사용 기록·회수 기록·회수 진행·담당 선택 목록).
- 새 route 11개(7-1 표 그대로): `src/app/api/admin/coupons/route.ts`(만들기, manage)·`[id]/codes`(번호 더 만들기, manage)·`[id]/take`(가져가기, distribute, no-store)·`[id]/distributions/[distributionId]/assignee`(담당 바꾸기, `['coupons.distribute','coupons.manage']`)·`[id]/codes/cancel`(배포 취소, 같은 배열)·`[id]/codes/reveal`(다시 보기, distribute, no-store)·`[id]/status`(중지·재개·종료, manage)·`[id]/revoke`(회수, manage)·`[id]/revoke/preview`(회수 미리보기 GET, manage, no-store)·`policy`(PUT, coupons.limits.manage)·`content`(PUT, manage).
- 새 화면 3개(페이지 가드 모두 `coupons.view`): `src/app/(admin)/admin/coupons/page.tsx`·`coupons-client.tsx`·`create-coupon-dialog.tsx`, `coupons/[id]/page.tsx`·`coupon-detail-client.tsx`·`coupon-take-dialog.tsx`(가져가기 + 번호 결과 창 — 모두 복사·CSV·'닫으면 다시 보기로만')·`coupon-assignee-fields.tsx`·`coupon-assignee-dialog.tsx`·`coupon-generate-dialog.tsx`·`coupon-revoke-dialog.tsx`, `coupons/settings/page.tsx`·`coupon-settings-client.tsx`.
- 기존 파일: `src/lib/admin-sidebar.ts`(결제 묶음·기본 순서·메뉴 권한 `coupons.view`·기본 이름 '쿠폰'·아이콘 `ticket` — 새 enum 값), `src/lib/admin-audit-log.ts`(종류 10개), `src/lib/admin-member-access-log.ts`(`coupons.redemptions`), `src/lib/admin-status-tone.ts`(쿠폰 상태·번호 상태 색 표), `src/lib/admin-dashboard-fields.ts`(`couponC`·`couponNetCredits`), `src/app/(admin)/admin/dashboard-client.tsx`('그중 쿠폰 크레딧' 줄), `docs/launch-owner-todo.md`(6-3 5·6-4 의 대표 할 일 두 줄 + 문구 확정·켜기).
- 시험: 새 `tests/bundle30-coupon-admin-contract.test.mjs`(13개), 갱신 `admin-guard-coverage-contract`(PAGE 3·ROUTE 11)·`admin-sidebar-permission-contract`(쿠폰 메뉴 조합)·`admin-permissions.test`(권한 조합 단위 시험)·`admin-audit-log-contract`(DB_FUNCTION_ACTIONS 10개)·`bundle21-dashboard-contract`(couponC)·`bundle13-cs-tools-contract`(화면 키·profiles 판정표 2줄)·`admin-disabled-features`(운영 화면 접두·메뉴 순서)·`admin-kit-status-tone`(색 표 2개). `admin-permission-grants-contract` 는 U2 에서 이미 맞춰 그대로 통과.

**정한 것·계획서와 다르게 한 곳(이유)**
1. **탭 자료는 page 서버가 주소(`?tab=`)로 읽는다** — 사용·번호·배포·회수 기록용 GET route 를 따로 만들지 않았다(열린 탭 하나만 읽음, 사용 기록 탭을 열 때만 열람 기록). 공용 쿠폰은 번호 목록·배포 기록 탭이 없다(번호 1개 — 상세 위에 원문·[복사]).
2. **쪽 크기·정렬 기본값(5회차 minor)**: 모든 목록 쪽 크기 20(50 선택 — 기존 `LIST_PAGE_SIZES`). 쿠폰 목록 = 만든 시각 최신 먼저, 사용 기록 = 받은 시각 최신 먼저, 번호 목록 = 만든 순(DB `list_coupon_codes` 정렬), 배포 기록 = 최신 먼저(DB `list_coupon_distributions`), 회수 기록 = 최근 50건(쪽 나눔 없음 — 드묾).
3. **사용 기록 필터 '가져간 계정'·'담당'** 은 그 쿠폰 배포 기록의 값 목록에서 고른다(자유 검색 아님). 거른 배포 id 로 사용 기록을 다시 읽는다.
4. **partial 회수 중 재개 막기(5회차 minor)는 화면만 막는다**: 마지막 '쿠폰 전체' 회수(`coupon_revocations` scope coupon)의 `remaining_redemptions > 0` 이고 아직 회수되지 않은 지급이 남아 있으면 [재개]를 막고 "회수가 끝나지 않았어요 — 남은 N건" 안내(읽지 못하면 막지 않고 '확인 불가' 안내). DB `set_coupon_status` 는 바꾸지 않았다(재개 막기를 DB 규칙으로 하려면 M2 를 고쳐야 함 — 계획 minor 의 '막거나 경고' 중 화면 쪽).
5. **'회원당 1번' 칸(5회차 minor)**: 1회용 쿠폰 만들기에서 직원에게는 칸을 막고 "이 칸을 끄는 것은 대표 관리자만…" 한 줄(DB `COUPON_ONE_PER_MEMBER_OWNER_ONLY` 그대로).
6. **메뉴 아이콘(5회차 minor)**: lucide `Ticket` 을 사이드바 아이콘 목록에 `ticket` 으로 더했다(크레딧 관리 `coins` 와 구분).
7. **멱등 키 모양**: 만들기 `coupon_create:<uuid>`, 번호 더 만들기 `coupon_codes:<uuid>`(DB 가 `create:` 로 시작하는 키를 거절하므로), 가져가기 `coupon_take:<uuid>`, 회수 `coupon_revoke:<uuid>`(회차마다 새 키). 대화상자를 열 때 만든 키를 닫힐 때까지 재사용(관리자 지급 대화상자와 같음).
8. **회수 route**: 같은 키 재요청(`already`)이면 알림·잔액 점검을 다시 하지 않는다(기존 관리자 회수 route 와 같은 규칙). 알림 실패 수를 응답에 실어 화면이 알린다.
9. **배포 취소 route 는 주소의 쿠폰 id 를 DB 에 넘기지 않는다**(DB 함수 인자가 번호 id 목록뿐 — 번호들이 한 쿠폰인지·누구 번호인지는 DB 가 본다). 주소 id 는 형식만 확인.
10. **문구 저장**: 화면이 보낸 판 번호(`expectedRevision`)로 값의 revision 을 맞춰 코드 검사(`validateCouponContent`)를 거친 뒤 DB 함수가 +1 한다. 문구 칸 라벨은 키 이름(`member.success` 등)과 묶음 제목(관리자 내부 안내)으로 둔다. 자리표시가 있는 문구는 미리보기(예시 값)를 보인다.
11. **설정 카드 '마지막 변경'** 은 작업 기록 표(service_role SELECT)의 마지막 `coupon_policy_update` 의 행위자 이메일 스냅샷·시각으로 보인다(로그인 ID 로 줄임).
12. **상태 색**: 쿠폰(진행 중 초록·일시 중지 노랑·종료 회색), 번호(공용·배포됨 파랑·미배포 회색·사용됨 초록·폐기 빨강)를 `admin-status-tone.ts` 에 더했다(색 규칙은 이 파일 한 곳 관례).
13. **대시보드 '그중 쿠폰 크레딧'** 은 값이 0 이 아닐 때만 보인다 — 쿠폰이 없거나 키가 없으면(M3 적용 전) 옛 표시 그대로(단계 8 체크리스트 '대시보드에 쿠폰 키 없음(0건)'과 맞춤). `pickCell` 은 `couponC` 를 `c` 와 같이 `can.money` 일 때만, 키가 있을 때만 싣는다.
14. **profiles 판정표(13번 계약)**: 담당 선택 목록(`id, email` — 관리자 계정만, 'admin')과 사용 기록 회원(`id, email, withdrawn_at` — 쿠폰 상세 page 가 `coupons.redemptions` 로 기록, 'recorded')을 더했다. 탈퇴·완전 삭제 회원은 '탈퇴 회원'으로 보이고 이메일을 넘기지 않는다.
15. **새 함수 타입**: `src/types/supabase.ts` 는 DB 가 운영에 없어 다시 만들지 않았다(U4 1 과 같음) — 타입 없는 클라이언트 경계로 부르고 결과 모양은 `coupon-admin-server.ts` 가 검사한다.

**5회차 남은 minor 중 이번(U5)에 반영한 것**: 직원 화면 회원당 1번 칸(위 5), 메뉴 아이콘(위 6), 쪽 크기·정렬 기본값(위 2), partial 회수 중 재개 막기(위 4), '전체 회수 전 일시 중지' 안내(위험 영역·회수 대화상자), 관리자 크레딧 월간 카드 설명(U1 에서 반영됨 — `credits-client.tsx:68` 에 원화 매출 위치 문구가 있는 것을 확인). 5회차 minor 21건 중 남은 것 없음(사용·배포 대장 CSV 는 범위 밖 유지).

**검증(U5, 2026-12-03 — 운영 DB·localhost 쓰기 없음, `next build` 안 함, 화면은 브라우저로 보지 않음 — DB 적용 전이라 쿠폰 표·함수가 없어 단계 8·9 체크리스트에서 본다)**
- `node --test tests/bundle30-coupon-admin-contract.test.mjs` → 13 통과(예외 표 = M2 RAISE 이름·계획 5-0 이름, 숫자 안내, 설정 해석·검사, 담당 규칙, 가져가기·담당 바꾸기·회수·상한 route 를 가짜 DB 로 실제 실행 — 인자·가드·거절·already, 번호 표 직접 조회 없음, 담당 화면·세 표의 두 열·[담당 바꾸기] 조건·이력, 사용 기록 열람 기록 순서·가림, 5회차 minor 화면 조건, 메뉴 아이콘·설정 안내).
- 갱신한 계약 시험 9개 → 모두 통과.
- `node --test tests/*.mjs` 전체 → 2701개 중 통과 2648·실패 43·건너뜀 10. 실패 43개 이름이 기존 실패 목록과 **정확히 같음**(새 실패 0, 사라진 실패 0).
- `npx tsc --noEmit` → `src`·`tests` 오류 0(남은 줄은 `.next/types` 옛 생성 파일 — U1~U4 와 같음).
- `npx eslint`(바꾼·새 파일 전부 — lib 7·화면·route 폴더·시험 10) → 오류·경고 0.

**확인 못 함(단계 7 DB 적용 뒤 localhost 단계 8·9 에서 본다)**: PostgREST 의 실제 응답 모양(새 표·함수가 운영에 없음 — 가짜 DB 로만 실행), 화면 그리기(320px·데스크톱·로딩/빈/오류), 열람 기록·작업 기록이 실제로 남는지, 대표 알림(`coupon_policy_changed`)이 알림 화면에 보이는지.

### 운영 실행 기록 — 단계 2 리허설·단계 7 DB 적용(2026-12-03 KST 13:07~13:13)

**대표 결정(2026-12-03)**: 배포 순서는 제안대로(리허설 → DB → localhost 확인 → 코드 전체 한 번에 push → 시험 쿠폰 확인 → 회원 입력 켜기 — 1차만 따로 push 하지 않음). 리허설·DB 적용은 "지금 바로 진행해줘" — 계획의 새벽(KST 01~03) 대신 낮에 했다. 그래서 파일마다 바로 앞 한가한지 조회(8-5 2, 6줄 모두 0)와 5분 정각·:x3 분 회피를 지켰다. 관리자 화면의 대표 계정 이메일 전체 표시는 그대로 둔다(대표 답).

**단계 2 리허설(운영 BEGIN … ROLLBACK)** — 바로 앞 `generate.mjs --check` 통과·계약 시험 37 통과.
| 파일 | 결과 행 | 잠금(표별 가장 강한 단계) = 기대 | 걸린 시간 |
|---|---|---|---|
| a_apply | 13 | credit_sources AE·profiles SRE·system_settings AE | 747ms |
| b_redeem | 37 | credit_sources AE | 381ms |
| c_distribution | 81 | credit_sources AE | 365ms |
| d1_revoke_refund | 43 | credit_sources AE | 647ms |
| d2_withdrawal | 31 | credit_sources AE·profiles SRE | 823ms(2회째) |
| e_reports | 28 | credit_sources AE | 363ms |
| f_down | 17 | credit_sources AE·profiles AE | 250ms |
- d2 첫 실행은 W1 `anonymize_member` 가 `MEMBER_WITHDRAW_IN_PROGRESS` 로 거절(RH FAIL, 전체 롤백). 원인: 비결제 시험 계정 N 에 2026-04-17 부터 'running' 으로 멈춘 `generate_listboard_generation_jobs` 1건(쿠폰과 무관한 기존 시험 데이터 — 로컬 확인 때는 `member_withdrawal_facts` 를 흉내로 돌려 못 봄). 생성기 setup 에서 **거래 안에서만** N(@test.com 조건)의 queued·running 작업을 'cancelled' 로 두고 `inProgressTotal = 0` 을 확인하게 고쳐 다시 생성 → 통과. 흔적 조회에서 그 작업은 그대로 'running'(롤백 확인).
- d1 (8) 회수 시간: 1회용 50건 55ms(1건당 1.10ms × 500 = 550ms, 기준 4초 안 — `revokeBatchSize` 500 그대로), 공용 4건 7ms·affected 3명(회수 0 인 회원 빠짐).
- 다 돈 뒤 흔적 조회: `coupons` 표 없음·설정 키 0·가짜 요금제 0·rh30 주문 0.

**단계 7 DB 적용(파일마다 한 거래 = BEGIN + 원문 + 이력 행 INSERT + COMMIT)**
- M1 첫 시도는 실행용 사본을 만든 셸 따옴표 오류로 이력 INSERT 줄이 문법 오류 → 거래 전체 미실행(CHECK·정책·이력 그대로 확인) → 사본을 다시 만들어 적용.
- M1(13:11:44) → CHECK 6개 값(`coupon` 추가)·정책 16개(쿠폰 2개 추가)·이력 1. M2(13:11:58) → 쿠폰 표 9개 모두 RLS·`coupon` 이름 함수 34개·설정 키 2개·`redeemEnabled=false`·`replace_admin_permission_grants` 새 지문 1d0618b7(파일 VERIFY 값). M3(13:12:16) → `report_credit_flow` cca4f67e·`report_market_daily` 2745a022(파일 값). M4(13:12:31) → `coupon_redemptions` FK 2개(원천·회원, SET NULL).
- 끝난 뒤: 이력 표 170 → 174(30번 4개만), 쿠폰 0개, 회원 입력 꺼짐, 30분 안 결제 경보·관리자 이벤트·결제 주문 변경 0.
- `src/types/supabase.ts` 재생성은 하지 않았다: 운영 스키마로 만든 결과가 지금 파일과 2,361줄 달랐고 대부분 CLI 출력 형식 차이·쿠폰과 무관한 표였다. 지금 코드는 재생성 없이 `tsc` 오류 0.
