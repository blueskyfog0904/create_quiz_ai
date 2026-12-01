# Repository Guidelines

## Instruction Loading Requirement

- 모든 코딩/분석/수정 작업을 시작할 때는 먼저 이 `AGENTS.md`의 적용 범위와 지침을 파악한 뒤 진행한다.
- 하위 디렉터리에 추가 `AGENTS.md`가 있으면, 해당 파일이 더 구체적인 지침으로 우선한다.
- 작업 중 새로 확인한 사용자 지시가 이 파일과 충돌하면, 시스템/개발자/사용자 지시의 우선순위를 따른다.
- 작업 보고 시에는 변경이 이 지침을 어떻게 만족했는지 검증 결과와 함께 간단히 명시한다.

## Codex Coding Discipline

`CLAUDE.md`에 정의된 작업 규율을 Codex 작업에도 동일하게 적용한다. 이 섹션은 프로젝트별 지침과 병합해서 따른다.

### 1. Think Before Coding

- 가정하지 않는다. 혼란을 숨기지 않는다. 트레이드오프를 드러낸다.
- 구현 전에 명확한 가정과 불확실성을 확인한다.
- 여러 해석이 가능하면 조용히 하나를 고르지 말고, 필요한 경우 해석 차이를 드러낸다.
- 더 단순한 접근이 있으면 먼저 제시한다.
- 요구사항이 불명확하고 합리적 추정이 위험하면, 무엇이 불명확한지 짚고 질문한다.

### 2. Simplicity First

- 요청된 문제를 해결하는 최소 코드만 작성한다.
- 요청되지 않은 기능, 추상화, 유연성, 설정 가능성을 추가하지 않는다.
- 단일 사용처를 위한 새 abstraction을 만들지 않는다.
- 불가능하거나 현재 범위를 벗어난 시나리오를 위한 과도한 error handling을 추가하지 않는다.
- 구현이 불필요하게 커졌다면 더 작은 해결책으로 줄인다.

### 3. Surgical Changes

- 반드시 필요한 파일과 라인만 수정한다.
- 인접 코드, 주석, 포맷을 임의로 개선하지 않는다.
- 깨지지 않은 코드를 리팩터링하지 않는다.
- 기존 스타일을 따른다. 개인 선호로 스타일을 바꾸지 않는다.
- 관련 없는 dead code를 발견하면 보고만 하고, 요청 없이는 삭제하지 않는다.
- 이번 변경으로 새로 unused가 된 import/변수/함수는 정리한다.
- 변경된 모든 라인은 사용자의 요청과 직접 연결되어야 한다.

### 4. Goal-Driven Execution

- 작업을 검증 가능한 목표로 바꾼 뒤 진행한다.
- 버그 수정은 가능한 한 재현 테스트를 먼저 작성하고 실패를 확인한 뒤 통과시키는 흐름으로 진행한다.
- 리팩터링/정리는 변경 전후 동작을 검증할 수 있는 테스트 또는 명시적 검증 조건을 둔다.
- 다단계 작업은 간단한 계획을 세우고 각 단계마다 검증 방법을 둔다.
- 검증 조건이 약하거나 모호하면 구현을 멈추고 조건을 명확히 한다.

### 5. Verification Discipline

- 완료를 주장하기 전에 실제 검증 명령을 실행하고 출력/종료 코드를 확인한다.
- 테스트, 린트, 빌드 중 일부만 실행했다면 “부분 검증”이라고 명확히 말한다.
- 실패가 기존 unrelated 문제라면, 이번 변경 대상 검증 결과와 기존 실패를 분리해서 보고한다.
- “될 것 같다”, “아마” 같은 추정으로 완료를 보고하지 않는다.

## Project Structure & Module Organization

- This project is an AI English quiz platform: passage registration/OCR, question generation, exam assembly, and export.
- `src/app` is organized by route groups:
  - `src/app/(dashboard)`: user flows (`generate`, `bank`, `library/exam-papers`, `mypage`)
  - `src/app/(admin)`: admin settings (problem types, prompts, users, credits, refunds, source configs)
  - `src/app/api`: Route Handlers for AI, credits/payments, admin CRUD, and support
- `src/components/ui` contains shared shadcn UI primitives; `src/components/features` contains domain features.
- `src/lib/ai` wraps Gemini/OpenAI providers; export logic is in `src/lib/export-utils.ts` and `src/lib/hwpx-generator.ts`.
- DB migrations live in `supabase/migrations`; Supabase generated types are in `src/types/supabase.ts`.
- HWPX templates are in `public/templates` (`exam_template_single.hwpx`, `exam_template_double.hwpx`).

## Core Architecture Flow

- Question generation: `passages` -&gt; `problem_types` + selected model (`ai_models`/`providers`) -&gt; save to `questions`.
- Exam assembly: select from bank -&gt; create `exam_papers` + ordered `exam_paper_items`.
- Export: from exam-paper detail page, generate PDF/Word/HWPX with 1-column/2-column options.
- Credit/payment domain uses `pricing_plans`, `credit_sources`, `credit_consumption`, `credit_transactions`, `payment_history`, `refund_requests`.

## Build, Test, and Development Commands

- `npm run dev`: start local server on port `4000`.
- `npm run build`: production build.
- `npm run start`: run built app on port `4000`.
- `npm run lint`: run ESLint (Next.js + TypeScript rules).
- `npx supabase db push`: apply migrations.
- `npx supabase gen types typescript --project-id xsvmbrgixgfqijneikjl > src/types/supabase.ts`: sync DB types after schema updates.

## Coding Style & Naming Conventions

- TypeScript-first; default to Server Components. Use `'use client'` only when needed.
- Follow existing style: 2-space indent, single quotes, no semicolons.
- Naming: component files `PascalCase.tsx`, utility files `camelCase.ts`, DB schema `snake_case`.
- Reuse `src/components/ui` primitives before introducing new base UI elements.

## Testing, Security, and PR Guidelines

- No dedicated test runner is configured; minimum checks are `npm run lint` + manual validation of affected routes/APIs.
- All new DB tables must keep RLS enabled and policy-safe defaults (exception handling must be explicit).
- Do not auto-commit after tasks. The user reviews results and handles git commits manually.
- If the user explicitly asks for commit guidance, suggest an appropriate commit message instead of creating the commit automatically.
- PRs should include: scope, changed routes/APIs, migration notes, env var changes, and screenshots for UI changes.

## Workflow Preferences

### 작업 Loop 규칙 (필수)

모든 작업은 아래 두 loop로 진행하며, 두 loop 모두 **멀티에이전트 오케스트레이션**으로 수행한다. 오케스트레이터는 작업을 분배·취합하고, 작성(또는 구현)과 검증은 서로 다른 에이전트가 맡는다. 작성자가 자기 결과물을 스스로 승인하지 않는다.

1. **계획서 작성 loop: 요청사항 분석 → 계획서 작성 → 검증**
   - 요청사항 분석: 요구사항·제약·기존 코드/DB 근거·불명확한 점을 정리한다. 합리적으로 추정할 수 없는 부분은 사용자에게 질문한다.
   - 계획서 작성: 단계별 작업과 **각 단계의 검증 기준**을 포함한다. 검증 기준이 없는 계획은 미완료다.
   - 검증: 작성자와 분리된 독립 검증 에이전트가 OK/FAIL을 판정한다. FAIL이면 원인을 분석해 계획서를 보완하고 **새 검증**을 다시 받는다.
   - **검증이 OK일 때만 loop를 종료**한다. 각 회차의 판정과 보완 내용은 계획서 또는 별도 검증 기록에 남긴다.
2. **구현 loop: 작성된 계획서 확인 → 구현 → 검증**
   - 계획서 확인: 구현 전 해당 phase/단위의 계획 내용과 검증 기준을 다시 확인한다.
   - 구현: 가능한 한 작은 단위로 나눠 구현한다.
   - 검증: 독립 검증 에이전트가 계획서의 검증 기준으로 OK/FAIL을 판정한다. FAIL이면 문제 분석 → 재구현 → 재검증한다.
   - 각 단위/phase는 **검증 OK일 때만 다음으로 진행**하며, 검증 실패 상태로 종료하지 않는다.

### 역할별 모델 (필수, 사용자 지정 2026-11-30)

- **오케스트레이터(메인)와 작업 계획서 작성: Fable.**
- **구현 에이전트와 검증 에이전트: Opus 5.5.** 계획서 검증과 구현 검증, 검증 뒤 보완 구현 모두 포함한다.
- 에이전트를 띄울 때 모델을 지정하지 않으면 메인 모델(Fable)을 그대로 물려받는다. 구현·검증 에이전트에는 **반드시 모델을 Opus 5.5로 명시**한다.
- 이유: 구현과 검증까지 Fable로 돌리는 것은 낭비다.

### 기타 작업 선호

- 사용자에게 하는 모든 답변(진행 보고·요약·질문·에이전트 결과 전달 포함)은 **한글**로 작성한다. 코드·명령어·경로·커밋 해시는 원문 그대로 둔다.
- 앞으로 이 저장소에서 작성하는 계획 문서는 기본적으로 **한글**로 작성한다. 사용자가 다른 언어를 명시하면 그 지시를 따른다.
- 신규 UI 작업 전 `DESIGN.md`와 `/preview/design-system`을 확인한다.
- 기존 primitive, pattern, template을 우선 사용한다.
- Studio core 값을 raw hex로 작성하거나 임의의 container 너비와 radius를 추가하는 것을 금지한다.
- 새 공통 abstraction은 실제 consumer 2개 이상이 있거나 승인된 template 역할인 경우에만 만든다.
