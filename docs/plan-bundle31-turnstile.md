# 31번 묶음 — 이메일 로그인·가입·비밀번호 재설정에 Cloudflare Turnstile(캡챠) 적용 상세 계획서

작성 2026-12-03 · 3판(검증 2회차 두 관점 모두 PASS — 작은 지적 반영) · DB 스키마 변경 없음 · 결제·크레딧 흐름 변경 없음

## 0. 한눈에 보기

- **목적**: 프로그램(봇)이 이메일 가입·로그인·비밀번호 재설정을 자동으로 대량 반복하지 못하게 한다.
  - 막는 것: 공용 쿠폰을 노린 대량 가입, 남의 이메일로 가입·재설정 메일을 쏟아붓기(Resend 발송량·도메인 평판 하락), 비밀번호 대입 로그인, 미인증 가짜 계정 누적.
  - 못 막는 것: 사람이 손으로 계정 여러 개 만들기(대표 결정상 허용), 본인 확인(캡챠는 본인 확인이 아님).
- **방식**: Supabase Auth 의 내장 캡챠(Turnstile 지원) — 토큰 검증은 Supabase 서버가 비밀키로 한다. 우리 코드는 **화면에 위젯을 띄워 토큰을 받아 Supabase 호출에 `captchaToken` 으로 넘기기만** 한다. 비밀키는 코드·Vercel·저장소 어디에도 두지 않는다(Supabase 대시보드에만).
- **비용**: Turnstile 무료(요청 수 제한 사실상 없음). 새 서버·DB 표 없음.
- **켜는 순서(가장 중요)**: ① 코드 배포(토큰을 보내도 Supabase 캡챠가 꺼져 있으면 무시되고, 위젯이 실패해도 토큰 없이 제출할 수 있어(3-2 fail-open) 무해) → ② 운영에서 위젯이 모든 대상 화면에 뜨는지 확인 → ③ 대표가 Supabase 에서 캡챠 켬 → ④ 바로 로그인·가입·재설정 확인 → 문제 있으면 ③ 을 끄면 즉시 원래대로(반영까지 수십 초~1분).
  - 순서를 거꾸로 하면(Supabase 먼저 켬) **대표·직원·회원 모두 이메일 로그인이 막힌다**.
  - 위젯이 실패할 때 버튼을 막지 않으므로(fail-open) '대시보드에서 끄기'만으로 완전히 되돌아간다 — 다시 배포할 필요 없음.

## 1. 범위

### 1-1. 대상(캡챠 토큰을 붙일 곳 — 2026-12-03 코드 조사)

Supabase 캡챠를 켜면 GoTrue 가 `/token`(grant `password`·`web3` 만), `/signup`, `/recover`, `/resend`, `/magiclink`, `/otp`, `/sso`, 패스키 로그인 옵션에서 토큰을 요구한다(검증 1회차 — GoTrue 원문 `internal/api/api.go`·`middleware.go` 확인). 클라이언트 함수로는 `signInWithPassword`, `signUp`, `resetPasswordForEmail`, `signInWithOtp`, `resend`, `signInAnonymously`, `signInWithSSO`, `signInWithWeb3`, 패스키 로그인. `refresh_token`·`pkce`(카카오 콜백 `exchangeCodeForSession`)·`id_token`·`/verify`·`/user`·`/reauthenticate`·OAuth `/authorize` 는 대상이 아니다. 실패하면 400 `error_code: "captcha_failed"`(auth-js 가 `AuthApiError.code` 로 옮김), 검증 과정 자체가 실패하면 500 'captcha verification process failed'. 캡챠가 꺼져 있으면 토큰을 보내도 그냥 통과. **서비스 키(service_role) 요청은 GoTrue 가 캡챠를 건너뛴다** — 그래서 캡챠 대상 호출을 서비스 키 클라이언트로 하면 조용히 우회된다(계약 시험 ⑩).
`src` 에서 이 호출을 모두 찾았다(검증 1회차가 같은 결과 확인 — `signInWithOtp`·`resend`·익명·SSO·web3 0건, 미들웨어 `src/middleware.ts` → `src/lib/supabase/middleware.ts:467,473` 은 `getUser`·`getSession` 만).

| # | 위치 | 호출 | 실행 위치 | 화면 |
|---|---|---|---|---|
| A1 | `src/app/auth/actions.ts:35` `login` | `signInWithPassword` | 서버 액션 | `src/app/(auth)/login/page.tsx:162` `<form action={handleEmailLogin}>` |
| A2 | `src/app/auth/actions.ts:103` `signup` | `signUp` | 서버 액션 | `src/app/(auth)/signup/signup-client.tsx:766` `<form action={handleSignup}>` |
| A3 | `src/app/auth/password-reset-actions.ts:91` `requestPasswordReset` | `resetPasswordForEmail` | 서버 액션 | `src/app/(auth)/forgot-password/forgot-password-form.tsx:55` |
| A4 | `src/app/(admin-auth)/admin/login/_components/admin-login-view.tsx:31` | `signInWithPassword` | 브라우저 | `/admin/login` |
| A5 | `src/app/(solvook)/mypage/profile/_components/profile-view.tsx:133` | `signInWithPassword`(비밀번호 변경 전 현재 비밀번호 확인) | 브라우저 | `/mypage/profile` 비밀번호 변경 |
| A6 | `src/lib/admin-accounts-server.ts:392` | `signInWithPassword`(관리자 비밀번호 변경 전 현재 비밀번호 확인, 쿠키 없는 별도 클라이언트) | 서버(`src/app/api/admin/my-password/route.ts`) | `/admin/my-password` |
| A7 | `src/app/legacy/mypage/profile/profile-client.tsx:113` | `signInWithPassword` | 브라우저 | `/legacy/mypage/*` — `src/lib/site-features.ts:102` 가 `site_legacy_mypage` 기능으로 막고 `/mypage/*` 로 보낸다 |

- **토큰이 필요 없는 것(그대로)**: `updateUser`(로그인된 세션의 비밀번호 바꾸기 — `profile-view.tsx:175`, `password-reset-actions.ts:136`), `verifyOtp`(재설정 메일 링크 — `auth/confirm/route.ts:81`), 토큰 새로 고침(refresh token), `signInWithOAuth`(카카오·구글 등 간편 로그인 — 캡챠 대상 아님), 서비스 키의 관리자 API(`auth.admin.*`).
- `signInWithOtp`·`auth.resend`·익명 로그인은 코드에 없음(grep 0건). 가입 메일 다시 보내기는 `signUp` 재호출로 한다(`isSignupResendIntervalError`).
- **A7(legacy)**: 지금은 기능 스위치로 닫혀 있다. 그런데 닫힌 목록은 DB `system_settings.site_disabled_features` 행이라(`supabase/migrations/20261113160000_site_disabled_features.sql:15-19`) SQL 만으로 다시 열 수 있고, 계약 시험으로는 '닫혀 있음'을 지킬 수 없다(검증 1회차 minor 7). 그래서 **A7 에도 A5 와 같은 방식(같은 부품, 확인 단계에 위젯·토큰)으로 붙인다**(수 줄).
- **저장소의 `src` 밖 호출(캡챠를 켜면 영향)**: `tests/question-bank-rpc-integration.test.mjs:35`(`RUN_SUPABASE_INTEGRATION=1` 일 때만 실행 — 운영 DB 로 돌리면 켠 뒤 실패), `scripts/studio-browser-verify.mjs:961-966`(헤드리스 `/login`)·`scripts/admin-visual-snapshot.mjs:92-99`(`/admin/login`) — 헤드리스 브라우저는 Managed 판정에 막힐 가능성이 크다. 고치지 않고 3-7 에 기록한다.
- **A5·A6 이 핵심 함정**: 현재 비밀번호 확인에 로그인 호출을 쓰므로, 캡챠를 켜면 토큰 없이 실패한다. A6 은 지금 실패를 모두 '현재 비밀번호가 맞지 않습니다'로 바꿔 보여 주므로(`admin-accounts-server.ts:393-394`) **원인이 캡챠인데 비밀번호 틀림으로 보이는** 혼란이 생긴다. 둘 다 위젯을 붙이고 캡챠 실패를 따로 안내한다(3-5).

### 1-2. 이번 범위에 넣지 않는 것
- 휴대폰 본인 인증, 이메일 도메인 차단 목록, 가입 IP 제한 같은 추가 방어(필요하면 따로).
- 쿠폰 받기 화면의 캡챠(쿠폰은 로그인한 회원만, 실패 횟수 제한이 이미 있음).
- 고객지원 문의 등 다른 폼.

## 2. 지금 구조(조사 결과)

- 운영 도메인(Vercel 프로젝트 `create-quiz-ai`): `www.summersuninst.com`(주), `summersuninst.com`(→ www 307), `create-quiz-ai.vercel.app`.
- **localhost:4000 도 운영 Supabase 를 쓴다** — Supabase 캡챠를 켜는 순간 localhost 로그인도 같은 검증을 받는다. 그래서 localhost 에서도 **실제 사이트 키**를 써야 하고, Turnstile 위젯 허용 호스트에 `localhost` 를 넣는다(Supabase 문서 'Enable CAPTCHA Protection' — Turnstile 로컬 시험은 허용 목록에 localhost 추가). Cloudflare 의 시험용 키(항상 통과)는 실제 비밀키로 검증하는 Supabase 를 통과하지 못하므로 캡챠를 켠 뒤에는 쓸 수 없다.
- 보안 헤더(CSP) 없음 — `next.config.ts`·`src/middleware.ts`(인증 처리는 `src/lib/supabase/middleware.ts`)에 `Content-Security-Policy` 0건, `vercel.json` 없음. Turnstile 스크립트(`challenges.cloudflare.com`)를 따로 허용할 필요 없음. 나중에 CSP 를 넣는다면 `script-src`·`frame-src` 에 `https://challenges.cloudflare.com` 를 넣어야 한다(10절).
- 의존성: 캡챠 패키지 없음. `@supabase/supabase-js ^2.83.0`(`options.captchaToken` 지원), `@supabase/ssr ^0.7.0`, Next 16, React 19.2.
- 폼 방식: A1~A3 은 `<form action={...}>` 로 `FormData` 를 서버 액션에 넘긴다. Turnstile 위젯은 폼 안에 숨은 입력 `cf-turnstile-response` 를 넣으므로 FormData 로 토큰이 그대로 간다.

## 3. 설계

### 3-1. 위젯 부품 하나(`src/components/auth/turnstile-field.tsx`, 새 파일)
- 라이브러리: Supabase 문서가 쓰는 `@marsidev/react-turnstile` **1.6.3**(2026-10-21 공개 — 최신 1.6.4 는 2026-12-01 공개로 2주 미만이라 쓰지 않음). `package.json` 에 `^` 없이 `"1.6.3"`, lock 파일 일치. peer react `^19.0`, dist 가 `'use client'` 라 App Router 클라이언트 컴포넌트에서 쓸 수 있음. 숨은 입력은 `responseField` 기본 true·이름 `cf-turnstile-response` 로 위젯 컨테이너 안에 생김(검증 1회차 확인).
- 사이트 키: 환경 변수 `NEXT_PUBLIC_TURNSTILE_SITE_KEY`(공개 값 — Supabase URL·anon 키와 같은 성격, 데이터 하드코딩 아님). **반드시 `process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY` 리터럴로 읽는다**(동적으로 읽으면 브라우저 번들에 값이 들어가지 않아 운영에서 위젯이 안 뜸 — 계약 시험). **값이 없으면 위젯을 그리지 않고 토큰도 보내지 않는다**(캡챠 꺼진 지금과 똑같이 동작). `NEXT_PUBLIC_*` 는 빌드 때 박히므로 값을 넣거나 바꾸면 다시 배포해야 한다.
- 모드: Cloudflare 위젯 **Managed**. 옵션은 최상위 props 가 아니라 `options={{ appearance: 'interaction-only', size, language: 'ko' }}` 안에 넣는다. `appearance: 'interaction-only'` = 대부분 보이지 않고 의심될 때만 상자가 나타남.
- 크기: `flexible` 은 최소 폭 300px 이라 320px 화면의 카드 안(로그인·가입·재설정 약 240px, 관리자 로그인 약 232px — `px-4` + 카드 안쪽 여백)에서 넘친다(검증 1회차 minor 2). 처음에는 모든 화면 `compact`(150×140)였으나, **대표 확인(2026-12-03, 운영 관리자 로그인 화면): '입력 칸과 같은 폭의 한 줄로'** → 칸 폭을 처음 그릴 때 한 번 재서 **300px 이상이면 `flexible`(칸에 꽉 찬 한 줄), 그보다 좁으면(휴대폰 320px 카드 안 약 215~240px) `compact`**.
- 부품이 하는 일: 토큰 받기(`onSuccess`) → `ready`, 만료(`onExpire`, 약 300초) → 토큰 비우고 자동 재발급, 위젯 오류(`onError`)·**스크립트 로드 실패(`scriptOptions.onError` — 컴포넌트 `onError` 로는 오지 않음)**·`onUnsupported`·**감시 타이머 15초(토큰도 오류도 없으면)** → `failed`, 부모가 부를 수 있는 `reset()`(ref, `failed` 에서 [다시 시도]도 같은 것). 상태(`pending`/`ready`/`failed`)와 토큰을 부모에 알린다.
- **상태 전환 규칙(2회차 minor 1)** — `src/lib/turnstile.ts` 의 순수 함수(reducer)로 두고 `node --test` 실행 시험으로 고정한다:
  - 감시 타이머는 `onBeforeInteractive`(상호작용 상자가 뜸)가 오면 멈춘다 — 사람이 상자를 푸는 중에 `failed` 가 되지 않게. **구현은 `onWidgetLoad` 에서는 멈추지 않는다**(구현 검증 minor 3 — 위젯이 뜬 뒤 아무 응답이 없어도 15초 뒤 fail-open 이 되어 잠김 쪽으로 더 안전. 대신 아주 느린 회선에서 보이지 않는 확인이 15초를 넘으면 실패 안내가 잠깐 보일 수 있고, 토큰이 늦게 오면 `ready` 로 회복).
  - 스크립트 로드 실패(`script-error`)는 새로 고침 전에 회복되지 않으므로(라이브러리가 다시 불러오지 않음) 그 뒤 reset·만료에도 `failed` 를 유지하고 '다시 시도' 대신 새로 고침 안내를 보인다(구현 검증 minor 2).
  - 화면이 위젯을 늘 그리지 않는 곳(가입의 동의 단계, 비밀번호 변경의 확인 단계)은 `useTurnstileGate(active)` 로 열려 있을 때만 감시하고, 열릴 때 새 회차로 시작한다(구현 검증 minor 1).
  - `onSuccess` 는 어느 상태에서든 `ready`(`failed` 뒤 자동 재시도 `retry: auto` 로 토큰이 늦게 와도 회복).
  - `reset()`·`onExpire` 는 `pending` 으로 돌리고 타이머를 다시 시작한다.
- 화면에 나오는 안내(불러오지 못함·만료·확인 실패)는 기존 인증 화면 문구와 같은 방식(코드 안 한국어 문구 — 인증 화면 문구는 지금도 코드에 있다)으로 둔다. 문구 목록은 `src/lib/turnstile.ts` 한 곳에 모은다(7절).

### 3-2. 제출 규칙(모든 대상 화면 공통)
- 위젯 상태는 셋: `pending`(확인 중) · `ready`(토큰 있음) · `failed`(`onError`·`onUnsupported`·불러오기 시간 초과 15초).
- **`pending` 일 때만 제출 버튼을 끈다**(보통 0.5~2초, 버튼 옆 '보안 확인 중'). **`failed` 이면 버튼을 다시 켜고 토큰 없이 제출하게 둔다(fail-open)**. 보안상 문제 없음 — 캡챠가 켜져 있으면 Supabase 가 `captcha_failed` 로 거절해 3-5 문구가 나오고, 꺼져 있으면 그대로 통과한다. 이렇게 해야 Cloudflare 장애·차단 환경에서 캡챠를 꺼 둔 동안 로그인이 막히지 않고, '대시보드에서 끄기'가 완전한 되돌리기가 된다(검증 1회차 blocking 2). 사이트 키가 없으면(캡챠 미사용) 위젯·규칙 모두 없음.
- `failed` 안내: 7절 '불러오기 실패' 문구 + [다시 시도](reset). 간편 로그인 버튼은 그대로.
- `failed` 상태에서 제출했는데 `captcha_failed` 를 받으면(캡챠가 켜져 있고 위젯이 막힌 환경) '잠시 뒤 다시'가 아니라 7절 '차단 환경' 문구(새로 고침·다른 브라우저·광고 차단 해제)를 보인다(2회차 minor 2).
- **토큰은 한 번만 쓸 수 있다**: 제출(또는 A5·A7 확인 단추) 결과가 성공이든 실패든 직후 `reset()` 해 새 토큰을 받는다 — **각 처리 함수의 `finally`(또는 모든 갈래)에 둔다**. 성공했는데 화면에 남는 경로가 있기 때문이다(검증 1회차 minor 4 전수): A1 로그인 성공 뒤 `getSession` 실패(`login/page.tsx:77-89`, 지금 `finally` 없음), A4 로그인 성공했지만 관리자가 아니라 로그아웃하고 남음(`admin-login-view.tsx:49-54`), A6 변경 성공 뒤 폼이 남음(`my-password-client.tsx:37-45`), A5 현재 비밀번호 틀린 뒤 다시 누름(`profile-view.tsx:119-150`). A2 는 동의 항목 변경 응답이면 폼이 다시 그려져 위젯도 새로 뜸.
- **보내는 값은 state 토큰 하나로**: 각 handler 가 제출 때 `formData.set('cf-turnstile-response', token ?? '')` 로 덮어쓴다(위젯이 넣는 숨은 입력에 reset 직후 이미 쓴 토큰이 남아 보내지는 일을 막고, 버튼 판정 기준과 보내는 값을 같게 — 검증 1회차 minor 9). 이 규칙은 FormData 를 쓰는 A1~A3 에만 해당하고, A4~A7 은 state 토큰을 호출 인자로 직접 넘긴다(위젯이 폼 밖이어도 됨 — A5·A7 은 폼 밖, 2회차 minor 7).
- 제출 버튼의 글자(이름)는 `pending` 중에도 바꾸지 않는다('보안 확인 중' 표시는 버튼 옆) — `scripts/studio-browser-verify.mjs:961-966` 이 버튼 이름 '로그인'으로 찾는다.

### 3-3. 서버 액션 A1~A3
- `formData.get('cf-turnstile-response')` 를 읽어 문자열이면 `options.captchaToken` 으로 넘긴다(A2 는 기존 `options.data` 옆에). 빈 값이면 넘기지 않는다(캡챠 꺼진 동안 지금과 같게).
- 토큰 길이 상한(2048자) 밖이면 넘기지 않고 Supabase 가 거절하게 둔다(직접 판정하지 않음 — 판정은 Supabase).
- 판정 순서: 가입은 `describeSignupError` 가 메시지 문자열만 받으므로 `actions.ts:120-126` 에서 **캡챠 판정을 먼저** 하고, 로그인은 지금 영어 원문 `error.message` 를 돌려주는 곳(`actions.ts:57`) **앞에** 캡챠 갈래를 둔다.
- 재설정 호출은 기존 시험 순서(`tests/password-reset-contract.test.mjs:75` — `resetPasswordForEmail(email, {\s+redirectTo:`)를 지키도록 `captchaToken` 을 `redirectTo` 뒤에 둔다.
- 캡챠 실패 오류(아래 3-5) 를 각 액션의 기존 한국어 변환 함수에 한 갈래로 넣는다: 로그인(`actions.ts` login 의 오류 처리), 가입(`describeSignupError`), 재설정(`src/lib/password-reset.ts` 의 `resolveResetRequestOutcome`). 가입·로그인은 GoTrue 가 캡챠를 미들웨어에서 계정 판정보다 먼저 검사하므로 캡챠 실패가 계정 존재와 무관하다 — 그래서 '보안 확인에 실패했습니다' 를 따로 보여도 된다.
- **재설정(A3)은 예외 — 계정 종류가 드러나는 구멍을 막아야 한다(검증 1회차 blocking 1)**: 지금 `requestPasswordReset`(`password-reset-actions.ts:64-97`)은 카카오 가입·관리자 계정이면 `sendMail=false` 로 Supabase 를 거치지 않는 가짜 클라이언트(`createResetRequestClient(false)`)를 써 항상 성공을 돌려준다. 캡챠를 켜면 '토큰 없이 요청'했을 때 일반 계정·없는 주소는 캡챠 실패, 카카오·관리자 계정은 성공이 되어 계정 종류가 드러난다.
  - **해결(채택)**: `sendMail=false` 경로에서도 **같은 토큰으로 진짜 Supabase `resetPasswordForEmail` 을 한 번 부르되, 존재할 수 없는 주소**(관리자 내부 도메인 `admin.summersun.local`(`src/lib/admin-accounts-shared.ts:4`) + 무작위 UUID — 가입 단계에서 이 도메인은 막혀 있어 실제 계정이 될 수 없음, `actions.ts:88`)로 보낸다. **호출은 하나로 유지**: `const target = sendMail ? email : buildUnreachableResetEmail()` 로 같은 `resetPasswordForEmail(target, …)` 하나를 지난다(`tests/password-reset-contract.test.mjs:76` 이 호출 1회를 지킴). 주소를 만드는 함수는 `src/lib/password-reset.ts` 에 둔다(시험 harness 가 이 모듈을 실제로 불러옴 — 액션 파일에 새 `@/…` import 를 늘리면 목 추가 필요, `:425-441`). 가짜 fetch 클라이언트를 없앤 뒤에도 549 시험의 쿠키 모양 비교는 그대로 통과해야 한다(2회차 minor 4). GoTrue 는 없는 사용자면 메일 없이 성공을 돌려주므로 메일은 나가지 않고, 캡챠 판정만 일반 경로와 똑같이 받는다. 그 결과로 같은 `resolveResetRequestOutcome` 을 탄다. 가짜 fetch 와 지연(200~600ms)은 더 이상 필요 없어 그 경로를 이 방식으로 바꾼다(지연이 실제 왕복이 되어 시간 차이도 줄어든다).
  - **GoTrue 원문 확인(검증 2회차)**: `/recover` 는 `validateEmail`(빈 값·255자·`checkmail.ValidateFormat` 형식만) → 사용자 조회(읽기만) → 없으면 `200 {}` 로 끝난다. DNS·MX 검사(`email_address_invalid`)와 사용자별 60초 제한·프로젝트 메일 발송 한도는 메일을 보내는 `sendEmail` 안에만 있어 이 경로에서 일어나지 않는다. 그래서 메일이 안 나가고 `auth.users`·`auth.flow_state`·감사 기록 어디에도 행이 생기지 않는다. 미들웨어 순서는 `limitHandler` → `verifyCaptcha` → 핸들러라 캡챠·IP 속도 제한도 일반 경로와 같다. 남는 차이는 응답 시간(이메일 가입 계정만 메일 발송으로 느림)뿐이고 이는 GoTrue 자체 특성이라 이번 변경이 만든 구멍이 아니다 — 오히려 카카오·관리자 계정이 '없는 주소'와 같은 시간대로 묶인다.
  - 확인(1단계 구현 때, 캡챠 꺼진 상태 — 위 원문 확인으로 대신할 수 있으나 해가 없으므로 1회 한다): localhost 에서 1회 호출로 **그 결과가 `resolveResetRequestOutcome` 을 거쳐 '없는 주소의 일반 경로'와 똑같은 성공 안내가 되는지**, 메일이 나가지 않는지, `auth.users` 에 행이 생기지 않는지 확인(대표 승인 범위). GoTrue 가 확장 이메일 검사(MX 확인)로 `email_address_invalid` 를 돌려주면 카카오·관리자 계정만 '일시 오류'가 되어 캡챠가 꺼져 있어도 계정 종류가 새로 드러나므로, 이 확인을 통과하지 못하면 **구현을 멈추고 다시 정한다**. 대체 1순위: MX 가 있는 우리 도메인(`summersuninst.com`)의 무작위 UUID 주소(그 주소로 가입된 계정이 없음을 같은 확인으로 봄 — 메일은 GoTrue 가 없는 사용자에게 보내지 않음). 2순위 `example.invalid`(2회차 minor 3).
  - **대안(채택 안 함)**: 건너뛰는 계정만 서버에서 Turnstile siteverify 로 직접 검증 — 비밀키를 Vercel 에 두어야 해 '비밀키는 Supabase 에만' 원칙과 어긋남.
  - 계약 시험 ⑪: **토큰 없음·캡챠 실패일 때 네 경우(일반·없는 주소·카카오·관리자)의 응답이 같음**(`password-reset-contract` 의 `runResetRequest` 처럼 실제 액션을 가짜 fetch 로 실행). 기존 시험 `tests/password-reset-contract.test.mjs:549-575`('건너뛸 때는 Supabase 로 아무것도 보내지 않는다')는 '요청은 나가되 주소가 존재할 수 없는 주소로 바뀐다'로 고친다(그 주소로만 가고 원래 주소는 Supabase 에 가지 않음).
  - 재설정에서 캡챠 실패를 따로 '보안 확인 실패' 로 보여도 되는가: 위 해결 뒤에는 모든 계정이 같은 캡챠 판정을 받으므로 계정 종류와 무관 → 따로 보여도 된다.

### 3-4. 브라우저 호출 A4·A5
- A4 관리자 로그인: 위젯을 폼에 넣고 `signInWithPassword({ email, password, options: { captchaToken } })`. 지금은 모든 오류를 '아이디 또는 비밀번호가 올바르지 않습니다'로 바꾸므로(`admin-login-view.tsx:35-37`) 3-5 판정으로 **캡챠 실패만 '보안 확인 실패'로 따로** 보인다(계정 판정보다 캡챠가 먼저라 계정 존재와 무관).
- A5 회원 비밀번호 변경: 캡챠 대상 호출은 `<form>` 이 아니라 **첫 단계의 '기존 비밀번호 확인' 단추**(`type="button"`, `handleVerifyCurrentPassword`, `profile-view.tsx:338-344` → `signInWithPassword` :133)다. 그래서 위젯은 `isChangingPassword && !isCurrentPasswordVerified` 블록 안(기존 비밀번호 입력란 아래)에만 두고(내정보 화면을 열 때마다 불러오지 않게), 토큰은 state 로 그 호출의 `options.captchaToken` 에 넣는다. 토큰 전(`pending`)에는 그 단추를 끈다(`failed` 면 켬). 누른 뒤 결과와 상관없이 reset. 확인 뒤의 변경 폼(:356 `handlePasswordChange` → `updateUser`)은 캡챠 대상이 아니라 그대로. 캡챠 실패는 지금 문구 '기존 비밀번호가 올바르지 않습니다'(:142)와 다른 문구(검증 1회차 blocking 3).
- A7 legacy 비밀번호 변경(`legacy/mypage/profile/profile-client.tsx:113`): A5 와 같은 방식.

### 3-5. 캡챠 실패 판정(공통 `src/lib/turnstile.ts`)
- Supabase Auth 오류의 `code`(supabase-js `AuthApiError.code`)가 `captcha_failed` 이거나, 메시지에 `captcha` 가 들어가면 캡챠 실패로 본다(구현 때 운영에서 실제 오류 모양을 4단계 켜기 직후 한 번 확인하고 시험 예시에 고정 — 지금은 문서·라이브러리 원문으로 확인).
- 서버 액션 응답·브라우저 화면 모두 이 함수 하나로 판정한다.

### 3-6. A6 관리자 비밀번호 변경(서버)
- `/admin/my-password` 화면 폼에 위젯 → 요청 본문에 `captchaToken` 추가(zod 에 선택 문자열, 상한 2048) → `route.ts` → `changeAdminOwnPassword`(이름은 구현 때 확인) 인자 → `verifier.auth.signInWithPassword({ email, password: currentPassword, options: { captchaToken } })`.
- 오류 갈래 분리: 캡챠 실패면 400 '보안 확인에 실패했습니다…'(비밀번호 틀림과 다른 문구), 그 밖은 지금대로 '현재 비밀번호가 맞지 않습니다'.
- 서비스 키 관리자 API(`updateUserById`)는 캡챠 대상이 아니다.
- **대안 검토(채택 안 함)**: GoTrue 는 서비스 키 요청이면 캡챠를 건너뛴다(검증 1회차가 원문 확인). 그래도 현재 비밀번호 확인에 서비스 키 클라이언트를 쓰면 이 경로가 '캡챠 없는 비밀번호 대입 통로'가 되므로 쓰지 않는다. 지금처럼 anon 키 `verifier` 에 토큰을 넘긴다.

### 3-6-1. 서버에서 부르는 경로의 방문자 IP
- A1~A3·A6 은 서버(Vercel)에서 Supabase 를 부르므로 GoTrue 가 Turnstile 에 넘기는 `remoteip` 가 회원 IP 가 아니라 서버 IP 가 된다. Cloudflare 문서상 `remoteip` 는 선택 값이고 불일치로 거절하는 규정은 없다(Next 서버 액션에서 흔한 방식). 5단계 확인에서 A1·A2·A3·A6 을 모두 실제로 통과하는지 본다.

### 3-7. 자동화·시험 계정 영향
- 캡챠를 켠 뒤 Claude in Chrome·Playwright 같은 자동 브라우저 로그인은 Managed 모드에서 통과할 수도, 상자가 나올 수도 있다. 대표·직원의 수동 로그인과 화면 확인 절차(대표가 로그인해 주면 그 세션으로 확인)는 그대로다. 저장소의 자동 시험(`node --test`)은 기본으로 Supabase 를 부르지 않으므로 영향 없음(예외: 아래 통합 시험).

### 3-8. 고쳐야 하는 기존 시험(1단계 '실패 목록이 기존과 같음'을 지키려고 범위에 넣음 — 검증 1회차 minor 6)
- 반드시 깨짐: `tests/admin-permission-grants-contract.test.mjs:408`(`signIns` 가 `[{ email, password }]` — `options` 추가), `tests/admin-kit-screen-parity.test.mjs:186`(my-password fetch 본문 원문), `:200`(버튼 `disabled` 원문 — `pending` 조건 추가).
- 순서 유지로 지킴: `tests/password-reset-contract.test.mjs:75`(`redirectTo` 다음에 `captchaToken`), `tests/mypage-profile-password-change.test.mjs:14`(`signInWithPassword({ email, password: currentPassword` 순서 유지), `tests/signup-consent-contract.test.mjs:220-230`(호출 순서 — 지금 설계로 통과).
- 3-3 재설정 해결 때문에 고침: `tests/password-reset-contract.test.mjs:549-575`.
- 켠 뒤 영향 받는 저장소 스크립트(고치지 않고 기록): `scripts/studio-browser-verify.mjs:961-966`(헤드리스 `/login` — Managed 판정에 막힐 수 있음), `scripts/admin-visual-snapshot.mjs:92-99`(`headless: false` 로 사람이 직접 로그인 — 사람이 위젯을 통과하면 됨), `tests/question-bank-rpc-integration.test.mjs:35`(통합 시험 — 운영 DB 로 돌리면 실패). 이들을 다시 쓸 때는 로그인된 저장 세션을 쓰거나 캡챠를 잠깐 끈다.

## 4. 대표 준비(병렬 — 코드와 무관하게 먼저 해 둘 것)

| 순서 | 할 일 | 어디서 | 메모 |
|---|---|---|---|
| P1 | Cloudflare 계정 만들기(무료) | dash.cloudflare.com | 도메인을 Cloudflare 로 옮길 필요 없음(DNS 그대로) |
| P2 | Turnstile → **Add widget**: 이름 `summersun-auth`, 호스트 `www.summersuninst.com`·`summersuninst.com`·`create-quiz-ai.vercel.app`·`localhost`, 모드 **Managed**, Pre-clearance **No** | Cloudflare 대시보드 → Turnstile | **`localhost` 가 받아들여졌는지 확인**(안 되면 알려 주기 — 캡챠를 켠 뒤 localhost:4000 로그인이 막히므로 다른 방법을 정함). Vercel 미리보기 주소(`*-blueskyfogs-projects.vercel.app`)는 매번 바뀌어 넣지 않는다 |
| P3 | **Site Key**(공개)·**Secret Key**(비밀) 받기 | 위젯 설정 화면 | Secret Key 는 채팅·파일·Vercel 어디에도 넣지 않는다 — P6 에서 Supabase 에만 |
| P4 | Vercel 환경 변수 `NEXT_PUBLIC_TURNSTILE_SITE_KEY` = Site Key (**Production 만**) | Vercel → create-quiz-ai → Settings → Environment Variables | Preview 에는 넣지 않는다(미리보기 주소는 허용 호스트가 아니라 위젯이 실패함). 미리보기도 운영 Supabase 를 쓰므로 **캡챠를 켠 뒤에는 미리보기의 이메일 로그인·가입·재설정이 막힌다(카카오는 됨) — 알고 받아들임**(2회차 minor). 빌드 때 박히는 값이라 **코드 배포보다 먼저** 넣는다. 나중에 넣었으면 다시 배포 |
| P5 | 로컬 `.env.local` 에 같은 줄 추가 후 dev 서버 재시작 | 대표 컴퓨터 | Claude 는 `.env*` 를 읽지 않으므로 대표가 직접. 재시작은 알려 주시면 Claude 가 |
| P6 | **아직 켜지 않는다** — 5단계 '켜기'에서: Supabase → Authentication → (Settings 또는 Attack Protection) → Bot and Abuse Protection → Enable CAPTCHA protection → 제공자 **Turnstile** → Secret Key 붙여 넣기 → Save | Supabase 대시보드(운영 프로젝트) | 끄는 것도 같은 곳 — 문제 생기면 즉시 끔 |
| P7 | (참고) Supabase Auth 속도 제한 값 확인: 이메일 발송·가입·로그인 시도 시간당 상한 | Supabase → Authentication → Rate Limits | 캡챠와 함께 두 겹 방어. 지금 값을 알려 주시면 계획서에 적는다. **A1~A3 은 서버 액션이라 모든 회원 요청이 Vercel 서버 IP 기준 'Sign-ups and sign-ins'(기본 5분 30회, `/recover` 포함) 버킷을 함께 쓴다** — 원래 있던 구조이고 이번에 카카오·관리자 재설정 1건당 1회가 더해질 뿐이지만, 출시 전 그 값이 충분한지 함께 본다 |
| P8 | (출시 인계) Cloudflare 계정 소유자를 누구로 할지 — 클라이언트에게 넘길 서비스면 넘길 항목에 추가 | — | Claude 가 `docs/launch-owner-todo.md` 에 한 줄 추가 |

## 5. 단계별 작업과 검증 기준

| 단계 | 작업 | 통과 기준 |
|---|---|---|
| 0 | 대표 준비 P1~P5(P6 은 하지 않음) | Site Key 를 Vercel·`.env.local` 에 넣음 |
| 1 | 코드: `turnstile-field.tsx`·`src/lib/turnstile.ts`, A1~A7 적용, 패키지 추가(`@marsidev/react-turnstile` 1.6.3 정확히), 3-8 기존 시험 갱신, `docs/launch-owner-todo.md` 에 P8 한 줄. 재설정 '존재할 수 없는 주소' 호출이 GoTrue 형식 검사를 통과하고 메일이 나가지 않는지 localhost 에서 1회 확인(캡챠 꺼진 상태, 대표 승인) | `npx tsc --noEmit`(src 오류 0), 바꾼 파일 `eslint` 0, 새 계약 시험 통과, 전체 `node --test tests/*.mjs` 실패가 기존 목록과 같음 |
| 2 | 계약 시험 `tests/bundle31-turnstile-contract.test.mjs` | ① 1-1 표의 A1~A7 호출 원문마다 `captchaToken` 이 들어감 ② **`src/` 안의** 모든 `signInWithPassword(`·`signUp(`·`resetPasswordForEmail(`·`signInWithOtp(`·`.resend(`·`signInAnonymously(`·`signInWithSSO(`·`signInWithWeb3(` 호출이 A1~A7 목록 안에만 있음(새 호출이 생기면 실패 — 빠뜨림 방지). `src` 밖 예외 3개(3-7)는 목록으로 고정 ③ (삭제 — A7 에도 토큰을 붙이므로 ① 이 덮음) ④ 서버 액션이 `cf-turnstile-response` 를 읽고 빈 값이면 넘기지 않음, 화면 handler 가 `formData.set('cf-turnstile-response', …)` 로 state 토큰을 넣음 ⑤ 캡챠 실패 판정 함수 예시(`captcha_failed` 코드·`captcha protection: request disallowed …`·`captcha verification process failed` 메시지) ⑥ A4·A5·A6 의 캡챠 실패와 비밀번호 틀림이 다른 문구 ⑦ 위젯 부품: 사이트 키 없으면 렌더 안 함, 제출 뒤 reset 호출, `pending` 일 때만 버튼 꺼짐, **`failed` 면 버튼 켜짐(fail-open)** ⑧ 가입·재설정의 '계정 존재 숨김' 응답 모양이 그대로(기존 시험 유지) ⑨ 패키지 버전이 정확히 고정 ⑩ A1~A7 의 캡챠 대상 호출마다 받는 쪽 변수(`supabase`·`verifier` 등)가 만들어진 곳을 찾아 `createClient(`·`createResetRequestClient(`·`createSupabaseClient(…ANON_KEY…)` 면 통과, `createAdminClient(` 면 실패(파일 단위 검사는 안 됨 — `password-reset-actions.ts:65`·`admin-accounts-server.ts` 는 다른 목적으로 서비스 키를 정당하게 씀, 2회차 minor 5) ⑪ 재설정: 건너뛰는 계정(카카오·관리자)도 같은 토큰으로 진짜 Supabase 재설정 호출(존재할 수 없는 주소)을 하고, 토큰 없음·캡챠 실패일 때 네 경우 응답이 같음(실행 시험 — 가짜 fetch 는 토큰이 없으면 응답 헤더 `x-supabase-api-version` 없이 `400 {"error_code":"captcha_failed","msg":"captcha protection: request disallowed (no captcha_token found)"}` 를 돌려줌. auth-js 는 그 헤더가 없으면 `error_code` 를 `AuthApiError.code` 로 옮긴다 — 2회차 minor 6) ⑫ A5·A7 위젯이 '기존 비밀번호 확인' 단계(`isChangingPassword && !isCurrentPasswordVerified`)에 있고 토큰이 확인 호출에 들어감 ⑬ 사이트 키를 `process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY` 리터럴로 읽음, `scriptOptions` 의 `onError` 연결·감시 타이머, `size: 'compact'`, 옵션이 `options={{…}}` 안 ⑭ 각 화면 처리 함수의 `finally` 에 reset. 시험 방식: ① 은 호출 위치부터 닫는 `})` 까지 잘라 `captchaToken` 확인, ④·⑪ 은 기존 `runResetRequest`·`load` 목 방식으로 실제 액션을 실행해 Supabase 요청 본문 `gotrue_meta_security.captcha_token` 이 실리는지(빈 값이면 빠지는지) 확인 |
| 3 | localhost 확인(Supabase 캡챠 꺼진 상태 — 쓰기는 대표 승인 범위만) | Claude in Chrome 으로: `/login`·`/signup`·`/forgot-password`·`/admin/login`·`/mypage/profile`(비밀번호 변경 → 확인 단계)·`/admin/my-password` 에 위젯이 뜨고(보이지 않는 모드면 숨은 입력에 토큰이 채워짐) `pending` 동안만 버튼 꺼짐, 콘솔 오류 없음. **캡챠가 꺼진 동안이라 Cloudflare 시험용 사이트 키로 모양을 강제로 확인**(대표가 `.env.local` 의 키를 바꾸고, 키를 바꿀 때마다 dev 서버 재시작 — 3번): `3x00000000000000000000FF`(상호작용 상자 강제) → 320px 에서 넘침 없음, `2x00000000000000000000AB`(항상 실패) → `failed` 안내·버튼 켜짐(fail-open). 스크립트 차단 → 15초 뒤 `failed`. **320px 와 스크립트 차단은 Playwright MCP 로**(데스크톱 Chrome 창은 320px 까지 줄지 않고, Claude in Chrome 은 요청을 막지 못함): `browser_resize`, `browser_run_code_unsafe` 로 `page.route('**/challenges.cloudflare.com/**', r => r.abort())`. 끝나면 실제 키로 되돌리고, **숨은 입력 값이 시험용 가짜 토큰 `XXXX.DUMMY.TOKEN.XXXX` 가 아닌지** 확인(2회차 minor 8). A7 은 기능 스위치로 닫혀 브라우저로 볼 수 없어 시험 ①·⑫ 로만 지킨다. 로그인 1회는 대표가 직접(Claude 는 비밀번호 입력 불가). 가입·재설정 실제 제출은 하지 않는다(메일 발송) — 단 1단계의 '존재할 수 없는 주소' 재설정 1회는 메일이 안 나가므로 예외 |
| 4 | P4 가 먼저 들어가 있는지 확인 → push(대표 결정) → 운영 배포 | Vercel READY, **이 배포의 빌드 때 환경 변수가 있었음**(운영 화면에 위젯이 뜨는 것으로 확인), 운영 6개 화면에 위젯이 뜸(읽기만 — `www` 와 `vercel.app` 두 주소), 운영 오류 0 |
| 5 | **켜기(대표)**: 결제·접속 한가한 시간에 P6 실행. **켜기 전에 다른 브라우저(또는 시크릿 창)에 관리자 세션을 하나 열어 둔다**(토큰 새로 고침은 캡챠 대상이 아니라 로그인이 막혀도 그 세션은 유지) | 켠 뒤 1분 기다렸다가(설정 반영) 대표가 순서대로: ① 회원 로그인(시험 회원 — 이메일 가입 계정) ② 관리자 로그인 ③ 비밀번호 재설정 요청 — **반드시 이메일 가입 시험 계정**으로, 메일이 실제로 오는지 확인(카카오·관리자 계정은 메일이 안 가는 경로라 시험이 안 됨) ④ 가입(새 시험 이메일 1개) ⑤ 회원 비밀번호 변경 화면: **맞는** 현재 비밀번호로 '기존 비밀번호 확인'까지만 하고 [취소](변경 없음) ⑥ 관리자 비밀번호 변경: 틀린 현재 비밀번호로 '맞지 않습니다'가 나오는지, 그 직후 Supabase Auth 로그에서 그 요청이 `invalid_credentials` 이고 `captcha_failed` 가 아닌지 Claude 가 확인 (카카오톡 인앱 브라우저 확인은 대표 결정으로 뺌, 2026-12-03). 하나라도 '보안 확인 실패'가 나오거나 막히면 **즉시 P6 를 끔**(1분 뒤 다시 확인 — 되돌리기 끝). 비밀키 대신 사이트 키를 붙여 넣는 실수는 ①에서 바로 드러나므로 같은 규칙으로 끈다 |
| 6 | 켠 뒤 하루 관찰 | Supabase Auth 로그에서 `captcha` 실패 건수·가입 수, 회원 문의. 정상 회원이 막힌 신고가 있으면 끄고 원인 확인 |

- 되돌리기: Supabase 캡챠 끄기(즉시). 코드는 토큰을 보내기만 하므로 꺼진 상태에서도 해가 없어 되돌릴 필요 없음.

## 6. 하드코딩·규칙 점검
- 사이트 키는 환경 변수(공개 설정값), 비밀키는 Supabase 에만. 위젯 호스트 목록은 Cloudflare 대시보드 설정(코드 아님).
- 안내 문구는 기존 인증 화면 관례(코드 안 문구)를 따른다 — 회원 화면 문구라서 대표가 클라이언트와 정할 대상이면 알려 주시면 DB 문구로 옮기는 별도 작업으로 한다(Q1).

## 7. 문구 초안(`src/lib/turnstile.ts`)
- 확인 중: '보안 확인 중…'
- 불러오기 실패(`failed`): '보안 확인을 불러오지 못했습니다. 그대로 계속할 수 있지만, 막히면 새로 고침하거나 다른 브라우저로 시도해 주세요.'
- 차단 환경(`failed` 에서 제출했는데 확인 실패): '보안 확인을 불러올 수 없는 환경입니다. 광고 차단을 끄거나 다른 브라우저로 다시 시도해 주세요.'
- 만료: '보안 확인 시간이 지났습니다. 다시 확인해 주세요.'(자동 재시도와 함께)
- 확인 실패(Supabase 거절): '보안 확인에 실패했습니다. 잠시 뒤 다시 시도해 주세요.'

## 8. 대표 확인 질문
- Q1. 위 문구를 코드에 두어도 되는가(기존 로그인·가입 오류 문구와 같은 방식)? 기본값: 예.
- Q2. 위젯 모드 Managed + 보이지 않는 표시(의심될 때만 상자)로 하는가? 기본값: 예.
- Q3. 켜는 시간: 결제가 한가한 시간에 대표가 직접(5단계). 기본값: 대표 편한 시간, 켠 뒤 10분 안에 5단계 확인.

## 9. 위험과 대응

| 위험 | 대응 |
|---|---|
| 코드 배포 전에 Supabase 캡챠를 켬 → 모든 이메일 로그인 막힘(관리자 포함) | 4절 P6 을 '아직 켜지 않음'으로 명시, 5단계 순서. 막히면 Supabase 대시보드에서 끔(대시보드 로그인은 우리 사이트 로그인과 무관) |
| 운영에 사이트 키 환경 변수가 빠짐 → 위젯 없이 토큰 없음 → 켜면 막힘 | 4단계에서 운영 6개 화면 위젯 확인을 통과해야 5단계 |
| 광고 차단·사내망·일부 앱 내 브라우저에서 위젯 실패 | 불러오기 실패 안내 + 간편 로그인 유지(인앱 브라우저 확인은 대표 결정으로 생략 — 문의가 오면 그때 확인) |
| 토큰 재사용으로 두 번째 시도가 '보안 확인 실패' | 제출 뒤 항상 reset(계약 시험 ⑦) |
| 비밀번호 확인 경로(A5·A6) 를 빠뜨림 → 비밀번호 변경 불가 | 1-1 표·계약 시험 ②(호출 목록 고정) |
| legacy 스위치(DB 행)를 다시 열면 A7 이 캡챠 없이 실패 | A7 에도 토큰을 붙인다(1-1) — 스위치와 무관하게 동작 |
| 스크립트 로드 실패를 컴포넌트 `onError` 가 못 받아 버튼이 영원히 꺼짐 | `scriptOptions.onError` + 감시 타이머 15초 → `failed`(fail-open), 3단계에서 스크립트 차단으로 확인 |
| 나중에 CSP 를 추가하면 위젯 스크립트가 막힘 | 2절에 필요한 허용 주소 기록 |
| 자동 브라우저 확인이 캡챠에 막힘 | 대표 로그인 세션으로 확인(지금 관례와 같음) |
| (알고 받아들이는 위험) 운영 위젯 허용 목록의 `localhost` — Cloudflare 는 운영 키에 localhost 를 넣지 말라고 권고하고, GoTrue 는 siteverify 응답의 `hostname` 을 검사하지 않으므로, 공개 사이트 키를 아무 localhost 페이지에 넣어 받은 토큰도 운영에서 통과한다(그래도 토큰마다 Managed 판정은 거친다) | localhost 도 운영 DB 를 쓰는 지금 구조에서는 불가피한 절충. 출시 뒤 로컬 개발이 줄면 허용 목록에서 localhost 를 빼는 것을 검토(그때 로컬 로그인은 캡챠를 끈 동안만) |
| 위젯 실패 시 fail-open 으로 토큰 없이 제출 | 캡챠가 켜져 있으면 Supabase 가 거절하므로 우회가 아님. 꺼져 있을 때만 통과 |

## 10. 근거
- Supabase 문서 'Enable CAPTCHA Protection'(2026-12-03 조회): 로그인·가입·비밀번호 재설정에 캡챠, Turnstile 지원, 비밀키는 대시보드 Auth > Bot and Abuse Protection 에 입력, 프런트는 `options: { captchaToken }`, 로컬 시험은 Turnstile 허용 목록에 localhost 추가.
- 코드 조사(2026-12-03): 1-1 표의 파일·줄, CSP 없음, 패키지 없음, legacy 닫힘(`site-features.ts:98-108`).
- Vercel 프로젝트 도메인 목록(2026-12-03).

## 검증 기록

### 1회차(2026-12-03, Opus 5.5 두 명 — 인증·보안 / 구현·누락) — 둘 다 FAIL → 2판에서 모두 반영
- 막는 문제
  - B1(두 검증 공통) 재설정에서 카카오·관리자 계정이 Supabase 를 거치지 않아 캡챠를 켜면 계정 종류가 드러남 → 3-3 '존재할 수 없는 주소로 진짜 호출', 시험 ⑪, 기존 시험 549-575 갱신.
  - B2 토큰 전 버튼 끔 규칙 때문에 위젯 실패 시 캡챠를 꺼도 로그인이 막힘(관리자 잠김) → 3-2 fail-open(`failed` 면 버튼 켬), 0절 되돌리기 문장 고침.
  - B3 A5 위젯 위치가 틀림(확인 단추는 폼 밖) → 3-4 고침, 시험 ⑫.
- 작은 문제(반영): 스크립트 로드 실패는 `scriptOptions.onError`·감시 타이머(3-1), `flexible` 은 320px 에서 넘침 → `compact`, 옵션은 `options` 안, 라이브러리 1.6.3 고정, 성공 뒤 화면에 남는 경로 전수와 `finally` reset(3-2), A4 캡챠 실패 갈래(3-4), 대상 목록 확대·시험 ② 범위 `src/`·예외 3개(1-1, 3-7), 서비스 키 우회 사실 정정과 시험 ⑩(1-1, 3-6), 서버 경로의 `remoteip`(3-6-1), state 토큰으로 `formData.set`(3-2), localhost 허용 위험(9절), `src/proxy.ts` → `src/middleware.ts`(2절), 켜기 전 관리자 세션 하나 열어 두기·반영 1분·사이트 키 오입력(5단계), 5단계 A5·A6·A3 확인 방법, A7 은 DB 스위치라 시험으로 못 지킴 → A7 에도 토큰(1-1), 기존 시험 갱신 목록(3-8), 시험 방식 구체화(5절 ①④⑪⑬⑭), P4 Production 만·빌드 때 박힘·P2 localhost 확인·P8 인계, 판정 순서(3-3), 3단계 시험용 키로 모양 강제 확인.

### 2회차(2026-12-03, 같은 두 검증자) — 둘 다 PASS(막는 문제 0) → 3판에서 작은 지적 반영
- 인증·보안: 1회차 blocking 3건 해결 확인. 재설정 '존재할 수 없는 주소' 방식을 GoTrue 원문(`recover.go`·`mail.go`·`middleware.go`)으로 확인 — 형식 검사 통과, MX 검사·사용자별 제한은 메일 발송 경로에만 있어 해당 없음, 행·메일 남지 않음, 캡챠·IP 제한은 일반 경로와 같음(3-3에 기록). minor 4건: 감시 타이머와 상호작용 상자(3-1 상태 전환 규칙), 미리보기는 캡챠 켠 뒤 이메일 로그인 불가(P4), 실패 문구 통일(3-2·7절), 서버 IP 공유 속도 제한(P7) — 모두 반영.
- 구현·누락: 1회차 반영 모두 확인, 3-8 줄 번호 일치, compact + interaction-only 는 150px 폭 유지로 232~240px 안에 들어감, 시험 ②의 정규식 오탐 0. minor 9건: 상태 전환 reducer·실행 시험(3-1), `failed` 중 `captcha_failed` 안내(3-2·7절), 대체 주소 1순위와 멈춤 조건(3-3), A3 호출 하나 유지·함수 위치(3-3), 시험 ⑩ 변수 추적 방식, 시험 ⑪ 가짜 응답 모양, `formData.set` 규칙은 A1~A3 만(3-2), 3단계는 Playwright 로 320px·스크립트 차단·가짜 토큰 확인, `admin-visual-snapshot` 은 headless false·버튼 이름 유지·A7 은 시험으로만 — 모두 반영.

## 구현 기록

### 1단계 — 코드(2026-12-03, 커밋 안 함, Supabase 캡챠 꺼진 상태 그대로)
- 대표 준비 P1~P5 완료(Cloudflare 가입, 위젯 `summersun-auth`, Vercel `NEXT_PUBLIC_TURNSTILE_SITE_KEY` Production, `.env.local`). 개발 서버는 `.env.local` 변경을 스스로 다시 읽음(`Reload env`) — 재시작 안 함. Cloudflare 가 `localhost` 호스트를 받아들인 것은 localhost 에서 진짜 토큰이 발급되는 것으로 확인.
- 새 파일: `src/lib/turnstile.ts`(토큰 읽기·캡챠 실패 판정·위젯 상태 reducer·문구), `src/components/auth/turnstile-field.tsx`(`useTurnstileGate(active)` + `TurnstileField`), `tests/bundle31-turnstile-contract.test.mjs`(11개).
- 바꾼 곳: A1·A2 `src/app/auth/actions.ts`, A3 `src/app/auth/password-reset-actions.ts`·`src/lib/password-reset.ts`(`buildUnreachableResetEmail`, 가짜 fetch·지연 제거, 캡챠 결과 갈래), 화면 `login/page.tsx`·`signup-client.tsx`·`forgot-password-form.tsx`, A4 `admin-login-view.tsx`, A5 `profile-view.tsx`, A6 `admin-accounts-server.ts`(`AdminAccountError` 에 선택 `code`)·`api/admin/my-password/route.ts`·`my-password-client.tsx`, A7 `legacy/mypage/profile/profile-client.tsx`, `docs/launch-owner-todo.md`(P8), 패키지 `@marsidev/react-turnstile` 1.6.3 정확히.
- 기존 시험 갱신(3-8): `password-reset-contract`(호출 대상 `target`, 건너뛰는 계정도 존재할 수 없는 주소로 요청 1건, 네 경우 토큰·캡챠 실패 응답 같음 실행 시험 추가), `admin-kit-screen-parity`(my-password 본문·버튼 조건). `admin-permission-grants-contract:408` 은 토큰이 없을 때 옛 모양 그대로라 고치지 않음.
- 시험 harness(`tests/helpers/market-images-harness.mjs`)에 `@/lib/turnstile`(순수 모듈)과 `server-only` 빈 모듈 추가 — `npm install` 이 lock 에 없던 `server-only` 를 node_modules 에서 지워 `bundle16` 시험 1개가 실패했기 때문(앱은 Next 내장 처리라 영향 없음).
- 구현 독립 검증(Opus 5.5) PASS(막는 문제 0) — minor 반영: 가입 화면 `useTurnstileGate(isEmailSignupMode && !isSuccess)`, 스크립트 로드 실패 뒤 reset 에도 failed 유지(`scriptFailed`)·새로 고침 안내, 사이트 키 `trim()`, 시험 ⑩ 호출마다 가장 가까운 선언 확인·② `src` 밖 예외 3개 고정, 3-1 문장을 구현(`onWidgetLoad` 에서 감시를 멈추지 않음)에 맞춤. 남은 minor: 훅·위젯 연결은 브라우저 확인으로(3단계), 빠른 두 번 클릭(기존 구조 — 3단계에서 확인).
- 확인: `node --test tests/*.mjs` 2713개 중 실패 43 = 기존 목록과 같음, `tsc` src 오류 0, 바꾼 파일 eslint 0. localhost(캡챠 꺼짐, 실제 키): `/login`·`/signup`(일반가입 단계, 동의 화면 18초 머문 뒤 열기 포함)·`/forgot-password`·`/admin/my-password` 에서 보이지 않게 진짜 토큰 발급·버튼 켜짐·콘솔 오류 0. `/admin/login`(로그아웃 상태 필요)·`/mypage/profile` 확인 단계(회원 계정 필요)·시험용 키 3종·320px·스크립트 차단은 3단계에 남음.

### 4·5단계 — 운영 배포·캡챠 켜기(2026-12-03)
- 4단계: `07e66cb` 운영 READY → 운영 `/login`·`/signup`(일반가입 단계, 제출 안 함)·`/forgot-password`·`/admin/login` 에서 진짜 토큰 발급·버튼 켜짐·콘솔 오류 0·운영 서버 오류 0.
- 대표 확인: 위젯을 입력 칸과 같은 폭의 한 줄로 → `6d00ef2`(칸 폭 300px 이상 flexible, 그보다 좁으면 compact). 대표가 localhost 에서 시험용 키로 한 줄 모양 확인.
- 5단계: 대표가 Supabase 캡챠(Turnstile) 켬(15:27 KST 이전). Supabase 인증 기록: 가입 성공(15:27:20) 뒤 1초 만에 같은 요청이 한 번 더 → `captcha_failed (timeout-or-duplicate)` — 빠른 두 번 클릭으로 같은 토큰 두 번(구현 검증 minor 7). 로그인 3건 성공(캡챠 통과), 비밀번호 틀림 1건은 `invalid_credentials`(캡챠 실패 아님). 두 번 제출 막기 `eab359b`(로그인·가입·재설정 form action 에 ref 가드). 대표가 나머지 확인(재설정·회원 비밀번호 확인·관리자 비밀번호 변경)도 했다고 알림. 카카오톡 인앱 확인은 대표 결정으로 생략.
- P7 Rate Limits(2026-12-03 대표 화면): 메일 30통/시간(프로젝트 전체), 가입·로그인 30회/5분(IP별), 토큰 갱신 150회/5분, 링크 확인 30회/5분, 같은 사람 메일 간격 60초. 인증 기록상 서버 액션(로그인·가입·재설정)은 Vercel 서버 IP(`3.38.x`·`13.125.x`)로 세어짐(관리자 로그인만 회원 IP). 대표 승인으로 **가입·로그인 30 → 100회/5분**(Claude 가 대시보드에서 바꾸고 저장 뒤 다시 열어 확인, 다른 값 그대로). 메일 한도는 그대로 — Resend 가 무료 요금제(하루 100통·한 달 3,000통)라 Supabase 쪽을 올려도 Resend 에서 막힘. 출시 전 가입이 하루 100명을 넘을 것 같으면 Resend 유료 전환 필요.
