// 31번 묶음: 이메일 로그인·가입·비밀번호 재설정·비밀번호 확인에 Cloudflare Turnstile(Supabase Auth 내장 캡챠).
// 계획 docs/plan-bundle31-turnstile.md 5절 2단계 계약 시험 ①~⑭(③은 삭제 — A7 에도 토큰을 붙임, ⑧·⑪ 은 password-reset-contract).
import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { createRequire } from 'node:module'
import ts from 'typescript'
import { load } from './helpers/market-images-harness.mjs'

// harness 의 load 는 console.error 만 넘긴다 — 로그인·가입 액션은 console.log·warn 도 쓰므로 조용한 console 을 넘겨 불러온다.
const nodeRequire = createRequire(import.meta.url)
const quietConsole = { log: () => {}, warn: () => {}, info: () => {}, error: () => {} }
function loadQuiet(path, mocks) {
  const source = readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
  const { outputText } = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
  })
  const loaded = { exports: {} }
  new Function('require', 'module', 'exports', 'console', outputText)(
    (name) => mocks[name] ?? (name === '@/lib/turnstile' ? load('src/lib/turnstile.ts') : nodeRequire(name)), loaded, loaded.exports, quietConsole
  )
  return loaded.exports
}

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const turnstile = load('src/lib/turnstile.ts')

// 1-1 표의 대상(A1~A7)
const TARGETS = {
  A1: { path: 'src/app/auth/actions.ts', call: 'signInWithPassword' },
  A2: { path: 'src/app/auth/actions.ts', call: 'signUp' },
  A3: { path: 'src/app/auth/password-reset-actions.ts', call: 'resetPasswordForEmail' },
  A4: { path: 'src/app/(admin-auth)/admin/login/_components/admin-login-view.tsx', call: 'signInWithPassword' },
  A5: { path: 'src/app/(solvook)/mypage/profile/_components/profile-view.tsx', call: 'signInWithPassword' },
  A6: { path: 'src/lib/admin-accounts-server.ts', call: 'signInWithPassword' },
  A7: { path: 'src/app/legacy/mypage/profile/profile-client.tsx', call: 'signInWithPassword' },
}

// 호출 위치부터 짝이 맞는 닫는 괄호까지 잘라 낸다.
function callSnippet(source, callName) {
  const start = source.indexOf(`.${callName}(`)
  assert.ok(start >= 0, callName)
  let depth = 0
  for (let index = source.indexOf('(', start); index < source.length; index += 1) {
    if (source[index] === '(') depth += 1
    if (source[index] === ')') {
      depth -= 1
      if (depth === 0) return source.slice(start, index + 1)
    }
  }
  throw new Error(`unterminated ${callName}`)
}

function walk(dir) {
  const files = []
  for (const name of readdirSync(new URL(`../${dir}`, import.meta.url))) {
    const path = `${dir}/${name}`
    if (statSync(new URL(`../${path}`, import.meta.url)).isDirectory()) files.push(...walk(path))
    else if (/\.(ts|tsx)$/.test(name)) files.push(path)
  }
  return files
}

test('① A1~A7 캡챠 대상 호출마다 captchaToken 을 넘긴다(없으면 넘기지 않는 조건부)', () => {
  for (const [id, { path, call }] of Object.entries(TARGETS)) {
    const snippet = callSnippet(read(path), call)
    assert.match(snippet, /captchaToken/, `${id} ${path}`)
    assert.match(snippet, /\.\.\.\(captchaToken \? \{/, `${id}: 토큰이 없을 때는 싣지 않는다`)
  }
})

test('② src 안의 캡챠 대상 호출은 A1~A7 목록 안에만 있다(새 호출이 생기면 실패)', () => {
  const pattern = /\.(signInWithPassword|signUp|resetPasswordForEmail|signInWithOtp|resend|signInAnonymously|signInWithSSO|signInWithWeb3)\(/g
  const found = []
  for (const path of walk('src')) {
    for (const match of read(path).matchAll(pattern)) found.push(`${path}#${match[1]}`)
  }
  const expected = Object.values(TARGETS).map(({ path, call }) => `${path}#${call}`)
  assert.deepEqual([...new Set(found)].sort(), [...new Set(expected)].sort())
  assert.equal(found.length, expected.length, '파일마다 호출 1개')
  // src 밖에서 캡챠를 켠 뒤 영향 받는 곳(계획 3-7 — 고치지 않고 기록). 새로 생기거나 사라지면 계획서와 함께 고친다.
  assert.match(read('tests/question-bank-rpc-integration.test.mjs'), /client\.auth\.signInWithPassword\(\{ email, password \}\)/)
  assert.match(read('scripts/studio-browser-verify.mjs'), /\/login/)
  assert.match(read('scripts/admin-visual-snapshot.mjs'), /\/admin\/login/)
  const plan = read('docs/plan-bundle31-turnstile.md')
  for (const ref of ['scripts/studio-browser-verify.mjs:961-966', 'scripts/admin-visual-snapshot.mjs:92-99', 'tests/question-bank-rpc-integration.test.mjs:35']) {
    assert.ok(plan.includes(ref), ref)
  }
})

test('④ 서버 액션(A1~A3)은 숨은 입력 이름으로 토큰을 읽고, 화면 handler 는 state 토큰으로 덮어쓴다', () => {
  assert.equal(turnstile.TURNSTILE_RESPONSE_FIELD, 'cf-turnstile-response')
  for (const path of ['src/app/auth/actions.ts', 'src/app/auth/password-reset-actions.ts']) {
    assert.match(read(path), /readCaptchaToken\(formData\.get\(TURNSTILE_RESPONSE_FIELD\)\)/, path)
  }
  for (const path of [
    'src/app/(auth)/login/page.tsx',
    'src/app/(auth)/signup/signup-client.tsx',
    'src/app/(auth)/forgot-password/forgot-password-form.tsx',
  ]) {
    assert.match(read(path), /formData\.set\(TURNSTILE_RESPONSE_FIELD, turnstile\.token \?\? ''\)/, path)
  }
  // 빈 값·문자열 아님·너무 긴 값은 넘기지 않는다
  assert.equal(turnstile.readCaptchaToken(null), undefined)
  assert.equal(turnstile.readCaptchaToken('   '), undefined)
  assert.equal(turnstile.readCaptchaToken('x'.repeat(turnstile.TURNSTILE_TOKEN_MAX_LENGTH + 1)), undefined)
  assert.equal(turnstile.readCaptchaToken(' tok '), 'tok')
})

// 로그인·가입 서버 액션을 가짜 Supabase 로 실제 실행한다.
function loadAuthActions(authResult, existingProvider = 'unknown') {
  const calls = []
  const supabase = {
    auth: {
      signInWithPassword: async (args) => { calls.push(['signInWithPassword', args]); return authResult },
      signUp: async (args) => { calls.push(['signUp', args]); return authResult },
    },
  }
  const actions = loadQuiet('src/app/auth/actions.ts', {
    'next/cache': { revalidatePath: () => {} },
    '@/lib/supabase/server': { createClient: async () => supabase },
    '@/lib/admin-accounts-shared': load('src/lib/admin-accounts-shared.ts'),
    '@/lib/signup-consent': {
      describeSignupError: (message) => `가입 오류: ${message}`,
      getConsentErrorMessage: () => 'consent',
      isSignupResendIntervalError: () => false,
      parseConsentSubmission: () => ({ items: [] }),
    },
    '@/lib/signup-consent-server': {
      recordUserConsents: async (...args) => { calls.push(['recordUserConsents', ...args]); return { ok: true } },
      validateConsentSubmission: async () => null,
    },
    '@/lib/member-suspension': { ACCOUNT_BLOCKED_LOGIN_ERROR: 'account_blocked', AUTH_USER_BANNED_CODE: 'user_banned', MEMBER_SUSPENSION_FALLBACK_TEXTS: { loginBlocked: 'x' } },
    '@/lib/member-suspension-policy-server': { getMemberSuspensionPolicyCached: async () => null },
    '@/lib/signup-existing-account-server': {
      findExistingAccountProvider: async (email) => { calls.push(['findExistingAccountProvider', email]); return existingProvider },
    },
  })
  return { actions, calls }
}

const signupForm = () => {
  const form = loginForm('tok-3')
  form.set('phone', '010-0000-0000')
  form.set('consents', '{}')
  return form
}

test('이미 가입된 이메일: identities 가 빈 응답이면 가입 방법을 찾아 안내하고, 새 가입·미인증 재발송은 성공 그대로', async () => {
  const existing = { data: { session: null, user: { id: 'fake', identities: [] } }, error: null }

  const kakao = loadAuthActions(existing, 'kakao')
  const kakaoResult = await kakao.actions.signup(signupForm())
  assert.equal(kakaoResult.success, false)
  assert.equal(kakaoResult.code, 'EMAIL_ALREADY_REGISTERED')
  assert.equal(kakaoResult.existingProvider, 'kakao')
  assert.match(kakaoResult.error, /카카오로 가입된 이메일/)
  assert.deepEqual(kakao.calls[1], ['findExistingAccountProvider', 'member@example.com'])
  assert.equal(kakao.calls.some(([name]) => name === 'recordUserConsents'), false, '기존 계정에는 동의를 기록하지 않는다')

  for (const provider of ['email', 'unknown']) {
    const other = loadAuthActions(existing, provider)
    const result = await other.actions.signup(signupForm())
    assert.equal(result.code, 'EMAIL_ALREADY_REGISTERED', provider)
    assert.match(result.error, /^이미 가입된 이메일입니다/, provider)
  }

  // 새 계정·미인증 기존 계정(이메일 identity 있음)은 찾지 않고 성공
  const fresh = loadAuthActions({ data: { session: null, user: { id: 'u2', identities: [{ provider: 'email' }] } }, error: null })
  const freshResult = await fresh.actions.signup(signupForm())
  assert.equal(freshResult.success, true)
  assert.equal(fresh.calls.some(([name]) => name === 'findExistingAccountProvider'), false)
  assert.equal(fresh.calls.some(([name]) => name === 'recordUserConsents'), true)

  // 캡챠 실패면 계정을 찾지 않는다(캡챠 없이 가입 여부를 알아보는 길이 아님)
  const captcha = loadAuthActions({ data: { session: null, user: null }, error: { code: 'captcha_failed', message: 'captcha protection: request disallowed (no captcha_token found)' } }, 'kakao')
  const captchaResult = await captcha.actions.signup(signupForm())
  assert.equal(captchaResult.captchaFailed, true)
  assert.equal(captcha.calls.some(([name]) => name === 'findExistingAccountProvider'), false)
})

const loginForm = (token) => {
  const formData = new FormData()
  formData.set('email', 'member@example.com')
  formData.set('password', 'pw')
  if (token !== undefined) formData.set('cf-turnstile-response', token)
  return formData
}

test('④ 로그인·가입 액션 실행: 토큰이 있으면 options.captchaToken, 없으면 options 없이(지금과 같은 모양)', async () => {
  const ok = { data: { session: {}, user: { id: 'u1', identities: [] } }, error: null }
  const withToken = loadAuthActions(ok)
  await withToken.actions.login(loginForm('tok-1'))
  assert.deepEqual(withToken.calls, [['signInWithPassword', { email: 'member@example.com', password: 'pw', options: { captchaToken: 'tok-1' } }]])

  const withoutToken = loadAuthActions(ok)
  await withoutToken.actions.login(loginForm(''))
  assert.deepEqual(withoutToken.calls, [['signInWithPassword', { email: 'member@example.com', password: 'pw' }]])

  const signup = loadAuthActions(ok)
  const form = loginForm('tok-2')
  form.set('phone', '010-0000-0000')
  form.set('consents', '{}')
  await signup.actions.signup(form)
  assert.deepEqual(signup.calls[0][1].options, { data: { phone: '010-0000-0000', provider: 'email' }, captchaToken: 'tok-2' })
})

test('⑤·⑥ 캡챠 실패 판정과 문구: 로그인·가입은 captchaFailed 로 따로, 비밀번호 틀림과 다른 문구', async () => {
  assert.equal(turnstile.isCaptchaError({ code: 'captcha_failed', message: 'captcha protection: request disallowed (no captcha_token found)' }), true)
  assert.equal(turnstile.isCaptchaError({ code: 'unexpected_failure', message: 'captcha verification process failed' }), true)
  assert.equal(turnstile.isCaptchaError({ code: 'invalid_credentials', message: 'Invalid login credentials' }), false)
  assert.equal(turnstile.isCaptchaError(null), false)

  const captcha = { data: { session: null, user: null }, error: { code: 'captcha_failed', message: 'captcha protection: request disallowed (no captcha_token found)' } }
  const login = loadAuthActions(captcha)
  assert.deepEqual(await login.actions.login(loginForm('')), { success: false, captchaFailed: true, error: turnstile.TURNSTILE_MESSAGES.verifyFailed })
  const signup = loadAuthActions(captcha)
  const form = loginForm('')
  form.set('phone', '010-0000-0000')
  form.set('consents', '{}')
  assert.deepEqual(await signup.actions.signup(form), { success: false, captchaFailed: true, error: turnstile.TURNSTILE_MESSAGES.verifyFailed })

  // 브라우저·서버 비밀번호 확인 경로(A4~A7)는 isCaptchaError 로 갈래를 나눈다
  for (const path of [TARGETS.A4.path, TARGETS.A5.path, TARGETS.A7.path]) {
    assert.match(read(path), /isCaptchaError\(\w+\) \? turnstile\.failureMessage\(statusAtSubmit\)/, path)
  }
  const server = read(TARGETS.A6.path)
  assert.match(server, /if \(isCaptchaError\(verifyError\)\) \{\s+throw new AdminAccountError\(400, TURNSTILE_MESSAGES\.verifyFailed, 'CAPTCHA_FAILED'\)/)
  assert.match(server, /throw new AdminAccountError\(400, '현재 비밀번호가 맞지 않습니다\.'\)/)
  assert.match(read('src/app/(admin)/admin/my-password/my-password-client.tsx'), /result\?\.code === 'CAPTCHA_FAILED'/)
  // 위젯이 failed(차단 환경)면 기다려도 해결되지 않는다는 다른 안내
  assert.equal(turnstile.captchaFailureMessage('failed'), turnstile.TURNSTILE_MESSAGES.blockedEnvironment)
  assert.equal(turnstile.captchaFailureMessage('ready'), turnstile.TURNSTILE_MESSAGES.verifyFailed)
})

test('⑦ 위젯 상태 전환(실행): pending 에서만 막고 failed 는 fail-open, 늦은 토큰·reset·만료·감시 타이머', () => {
  const { turnstileReducer: step, TURNSTILE_INITIAL_STATE: initial, isTurnstileSubmitBlocked: blocked } = turnstile
  assert.equal(initial.status, 'pending')
  assert.equal(blocked(true, 'pending'), true)
  assert.equal(blocked(true, 'ready'), false)
  assert.equal(blocked(true, 'failed'), false, 'fail-open — 판정은 Supabase')
  assert.equal(blocked(false, 'pending'), false, '사이트 키가 없으면(캡챠 미사용) 막지 않는다')

  const ready = step(initial, { type: 'success', token: 't1' })
  assert.deepEqual([ready.status, ready.token, ready.watchdogActive], ['ready', 't1', false])

  for (const type of ['error', 'unsupported', 'script-error']) {
    const failed = step(initial, { type })
    assert.deepEqual([failed.status, failed.token], ['failed', null], type)
    // 자동 재시도로 토큰이 늦게 와도 회복
    assert.equal(step(failed, { type: 'success', token: 't2' }).status, 'ready', type)
  }

  // 감시 시간 초과: 지금 회차·확인 중일 때만 failed
  assert.equal(step(initial, { type: 'watchdog-timeout', attempt: 0 }).status, 'failed')
  assert.equal(step(initial, { type: 'watchdog-timeout', attempt: 1 }).status, 'pending', '지난 회차의 타이머는 무시')
  // 상호작용 상자가 뜨면 감시만 멈춘다(사람이 푸는 중에 failed 가 되지 않게)
  const interactive = step(initial, { type: 'before-interactive' })
  assert.deepEqual([interactive.status, interactive.watchdogActive], ['pending', false])
  assert.equal(step(interactive, { type: 'watchdog-timeout', attempt: 0 }).status, 'pending')

  // reset·만료: 새 회차 pending, 토큰 버림, 감시 다시 시작
  for (const type of ['reset', 'expire']) {
    const next = step(ready, { type })
    assert.deepEqual([next.status, next.token, next.watchdogActive, next.attempt], ['pending', null, true, ready.attempt + 1], type)
  }
  assert.equal(turnstile.TURNSTILE_WATCHDOG_MS, 15_000)

  // 스크립트 로드 실패는 새로 고침 전에 회복되지 않는다 — reset·만료에도 failed 그대로(매번 15초씩 버튼이 꺼지지 않게)
  const scriptFailed = step(initial, { type: 'script-error' })
  assert.equal(scriptFailed.scriptFailed, true)
  for (const type of ['reset', 'expire']) {
    const next = step(scriptFailed, { type })
    assert.deepEqual([next.status, next.watchdogActive, blocked(true, next.status)], ['failed', false, false], type)
  }
  // 위젯 오류(error)는 다시 시도로 회복할 수 있다
  assert.equal(step(step(initial, { type: 'error' }), { type: 'reset' }).status, 'pending')
})

test('⑨ 라이브러리는 2주 넘은 1.6.3 정확히 고정(package.json·lock 일치)', () => {
  const pkg = JSON.parse(read('package.json'))
  assert.equal(pkg.dependencies['@marsidev/react-turnstile'], '1.6.3')
  const lock = JSON.parse(read('package-lock.json'))
  assert.equal(lock.packages['node_modules/@marsidev/react-turnstile'].version, '1.6.3')
})

test('⑩ 캡챠 대상 호출은 서비스 키 클라이언트로 하지 않는다(GoTrue 가 서비스 키면 캡챠를 건너뛴다)', () => {
  const allowed = /^(await )?(createClient|createResetRequestClient|createSupabaseClient)\(/
  for (const [id, { path, call }] of Object.entries(TARGETS)) {
    const source = read(path)
    const callMatch = new RegExp(`(\\w+)\\.auth\\.${call}\\(`).exec(source)
    const receiver = callMatch?.[1]
    assert.ok(receiver, `${id}: 받는 쪽 변수`)
    // 호출 위치보다 앞에 있는 가장 가까운 선언(같은 파일에 같은 이름이 여러 번 있어도 그 호출의 것을 본다)
    const declAt = source.lastIndexOf(`const ${receiver} =`, callMatch.index)
    assert.ok(declAt >= 0, `${id}: ${receiver} 선언`)
    const created = source.slice(declAt + `const ${receiver} = `.length).split('\n')[0]
    assert.ok(created, `${id}: ${receiver} 를 만든 곳`)
    assert.match(created, allowed, `${id}: ${created}`)
    assert.doesNotMatch(created, /createAdminClient/, id)
  }
  // A6 의 확인용 클라이언트는 anon 키
  assert.match(read(TARGETS.A6.path), /const verifier = createSupabaseClient\(process\.env\.NEXT_PUBLIC_SUPABASE_URL!, process\.env\.NEXT_PUBLIC_SUPABASE_ANON_KEY!/)
})

test('⑫ A5·A7: 위젯은 기존 비밀번호 확인 단계에서만, 토큰은 그 확인 호출에', () => {
  const a5 = read(TARGETS.A5.path)
  assert.match(a5, /const isVerifyStepOpen = isChangingPassword && !isCurrentPasswordVerified\s+const turnstile = useTurnstileGate\(isVerifyStepOpen\)/)
  assert.match(read(TARGETS.A7.path), /useTurnstileGate\(isChangingPassword && !isCurrentPasswordVerified\)/)
  // 가입: 동의 화면에 머무는 동안이 아니라 일반가입 입력 단계가 열려 있을 때만
  assert.match(read('src/app/(auth)/signup/signup-client.tsx'), /const turnstile = useTurnstileGate\(isEmailSignupMode && !isSuccess\)/)
  for (const source of [a5, read(TARGETS.A7.path)]) {
    // 확인 단계(!isCurrentPasswordVerified) 블록 안, 확인 단추보다 앞에 위젯
    const stepStart = source.indexOf('{!isCurrentPasswordVerified ? (')
    const widget = source.indexOf('<TurnstileField gate={turnstile} />')
    const button = source.indexOf('onClick={handleVerifyCurrentPassword}')
    assert.ok(stepStart > 0 && stepStart < widget && widget < button)
    assert.match(source, /disabled=\{isSubmitting \|\| turnstile\.submitBlocked\}/)
    // 토큰은 handleVerifyCurrentPassword 의 로그인 호출에 들어간다
    const handler = source.slice(source.indexOf('const handleVerifyCurrentPassword'), source.indexOf('const handlePasswordChange'))
    assert.match(handler, /signInWithPassword\(\{\s+email,\s+password: currentPassword,\s+\.\.\.\(captchaToken \? \{ options: \{ captchaToken \} \} : \{\}\),/)
  }
})

test('⑬ 위젯 부품: 사이트 키 리터럴, 스크립트 로드 실패 연결, compact, 옵션은 options 안, 키 없으면 그리지 않음', () => {
  const field = read('src/components/auth/turnstile-field.tsx')
  assert.match(field, /const TURNSTILE_SITE_KEY = \(process\.env\.NEXT_PUBLIC_TURNSTILE_SITE_KEY \?\? ''\)\.trim\(\)/)
  assert.match(field, /\{!gate\.scriptFailed && \(/, '스크립트 로드 실패면 다시 시도 대신 새로 고침 안내')
  assert.match(field, /scriptOptions=\{\{ onError: \(\) => dispatch\(\{ type: 'script-error' \}\) \}\}/)
  assert.match(field, /options=\{\{ appearance: 'interaction-only', size, language: 'ko' \}\}/)
  // 칸 폭이 300px 이상이면 칸에 꽉 찬 한 줄(flexible), 좁은 휴대폰 카드에서만 작은 상자(compact)
  assert.match(field, /const TURNSTILE_FLEXIBLE_MIN_WIDTH = 300/)
  assert.match(field, /current \?\? \(width >= TURNSTILE_FLEXIBLE_MIN_WIDTH \? 'flexible' : 'compact'\)/)
  assert.match(field, /onBeforeInteractive=\{\(\) => dispatch\(\{ type: 'before-interactive' \}\)\}/)
  assert.match(field, /if \(!gate\.enabled\) return null/)
  assert.match(field, /setTimeout\(\(\) => dispatch\(\{ type: 'watchdog-timeout', attempt \}\), TURNSTILE_WATCHDOG_MS\)/)
  assert.match(field, /key=\{gate\.attempt\}/, 'reset·만료 때 위젯을 새로 그려 새 토큰을 받는다')
  // 비밀키는 코드 어디에도 없다
  for (const path of walk('src')) assert.doesNotMatch(read(path), /TURNSTILE_SECRET|0x4AAAAAAA[\w-]{20,}/, path)
})

test('⑭ 각 화면 처리 함수의 finally 에서 reset, 버튼은 pending 에서만 막는다(글자는 그대로)', () => {
  const screens = [
    'src/app/(auth)/login/page.tsx',
    'src/app/(auth)/signup/signup-client.tsx',
    'src/app/(auth)/forgot-password/forgot-password-form.tsx',
    TARGETS.A4.path,
    TARGETS.A5.path,
    TARGETS.A7.path,
    'src/app/(admin)/admin/my-password/my-password-client.tsx',
  ]
  for (const path of screens) {
    const source = read(path)
    assert.match(source, /finally \{[^}]*turnstile\.reset\(\)/, path)
    assert.match(source, /turnstile\.submitBlocked/, path)
    assert.match(source, /<TurnstileField gate=\{turnstile\}/, path)
  }
  // form action 화면(A1~A3)은 처리 중 두 번째 제출을 무시한다(같은 토큰 두 번 — 운영 기록 2026-12-03 15:27)
  for (const path of screens.slice(0, 3)) {
    const source = read(path)
    assert.match(source, /if \(submittingRef\.current\) return\s+submittingRef\.current = true/, path)
    assert.match(source, /finally \{\s+submittingRef\.current = false/, path)
  }
  // 헤드리스 확인 스크립트가 버튼 이름 '로그인'으로 찾는다 — 확인 중에도 글자를 바꾸지 않는다
  assert.match(read('src/app/(auth)/login/page.tsx'), /\{isLoading \? '로그인 중\.\.\.' : '로그인'\}/)
})
