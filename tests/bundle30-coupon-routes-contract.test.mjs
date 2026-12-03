import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { load, NextResponse } from './helpers/market-images-harness.mjs'

// 30번 묶음(쿠폰, 계획 docs/plan-bundle30-coupon.md 7-1·7-3·9절 단계 4): 회원 쿠폰 받기 route 와 크레딧 화면 쿠폰 등록 카드.
// route: 로그인 → 동의·정지 가드(checkMemberConsentForApi) → zod(code 1~40자·requestKey uuid) → DB 받기(회원 id 는 세션) → 결과 먼저, 문구는 나중.
// 카드: 회원 입력 스위치(coupon_policy.redeemEnabled)가 거짓이거나 문구를 못 읽으면 그리지 않는다.
const require = createRequire(import.meta.url)
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const ROUTE = 'src/app/api/credits/coupons/redeem/route.ts'
const MEMBER = '11111111-1111-4111-8111-111111111111'
const KEY = '22222222-2222-4222-8222-222222222222'

const couponContent = load('src/lib/coupon-content.ts')
const redeem = load('src/lib/coupon-redeem.ts', { '@/lib/coupon-content': couponContent })

// 문구 초안(계획 7-4 + 구현 기록 U1 4번)과 같은 모양의 시험 문구
function contentValue() {
  const texts = (group) => Object.fromEntries(couponContent.COUPON_CONTENT_KEYS[group].map((key) => [key, `${group}.${key}`]))
  return {
    revision: 1,
    member: { ...texts('member'), success: '{쿠폰이름} 쿠폰으로 크레딧 {크레딧}개를 받았어요. {만료일}까지 쓸 수 있어요.' },
    ledger: { grantDescription: '쿠폰으로 크레딧 {크레딧}개 받음', revokeDescription: '쿠폰 크레딧 {크레딧}개 회수' },
    admin: texts('admin'),
    errors: { ...texts('errors'), COUPON_RATE_LIMITED: '{분}분 뒤에 다시 시도해 주세요.', COUPON_ALREADY_REDEEMED: '이미 받은 쿠폰이에요.' },
  }
}

function loadRoute({ user = { id: MEMBER, email: 'm@example.com' }, consentBlock = null, rpc, content = contentValue(), contentError = null } = {}) {
  const calls = []
  const session = {
    auth: { getUser: async () => ({ data: { user } }) },
    from: (table) => {
      const chain = {
        select: () => chain,
        eq: (column, value) => {
          calls.push(['setting', table, column, value])
          return chain
        },
        maybeSingle: () => {
          calls.push(['content-read'])
          return Promise.resolve(contentError ? { data: null, error: contentError } : { data: content === null ? null : { value: content }, error: null })
        },
      }
      return chain
    },
  }
  const route = load(ROUTE, {
    'next/server': { NextResponse },
    zod: require('zod'),
    '@/lib/supabase/server': { createClient: async () => session },
    '@/lib/supabase/bypass': {
      createAdminClient: () => ({
        rpc: async (name, args) => {
          calls.push(['rpc', name, args])
          return rpc ? rpc(name, args) : { data: null, error: null }
        },
      }),
    },
    '@/lib/consent-guard-server': {
      checkMemberConsentForApi: async (client, sessionUser) => {
        calls.push(['consent', sessionUser?.id])
        return consentBlock
      },
      consentBlockResponse: (block, style) => NextResponse.json({ error: block.message, code: block.code, style }, { status: block.status }),
    },
    '@/lib/coupon-content': couponContent,
    '@/lib/coupon-redeem': redeem,
    '@/lib/kst-date-format': load('src/lib/kst-date-format.ts'),
  })
  const post = async (body) => {
    const response = await route.POST(new Request('http://localhost/api/credits/coupons/redeem', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: typeof body === 'string' ? body : JSON.stringify(body),
    }))
    return { status: response.status, body: await response.json() }
  }
  return { post, calls }
}

const rpcNames = (calls) => calls.filter(([kind]) => kind === 'rpc')

test('route 원문: 동의 가드 → zod → DB 받기(세션 회원 id) → 문구 순서, 서비스 키 RPC 하나', () => {
  const source = read(ROUTE)
  assert.match(source, /code: z\.string\(\)\.min\(1\)\.max\(40\),\s*requestKey: z\.string\(\)\.uuid\(\),\s*\}\)\.strict\(\)/)
  const consentAt = source.indexOf('checkMemberConsentForApi(')
  const parseAt = source.indexOf('RedeemBodySchema.safeParse(')
  const rpcAt = source.indexOf(".rpc('redeem_coupon'")
  const contentAt = source.indexOf(".eq('key', COUPON_CONTENT_SETTING_KEY)")
  assert.ok(consentAt > 0 && consentAt < parseAt && parseAt < rpcAt && rpcAt < contentAt, '가드 → 입력 검사 → RPC → 문구')
  assert.match(source, /p_user_id: user\.id,\s*p_code: parsed\.data\.code,\s*p_request_key: parsed\.data\.requestKey,/)
  assert.equal((source.match(/\.rpc\(/g) ?? []).length, 1)
  // 429 대신 200 + ok:false — 업무상 실패 응답에 상태 코드를 따로 두지 않는다
  assert.doesNotMatch(source, /status: 429/)
})

test('route: 로그인·동의(정지·관리자 ID)·입력 형식에서 막히면 DB 를 부르지 않는다', async () => {
  const anonymous = loadRoute({ user: null })
  const unauth = await anonymous.post({ code: 'ABCD-EFGH-JKMN', requestKey: KEY })
  assert.equal(unauth.status, 401)
  assert.deepEqual(rpcNames(anonymous.calls), [])

  const blocked = loadRoute({ consentBlock: { status: 403, code: 'CONSENT_REQUIRED', message: '필수 약관에 동의해 주세요.' } })
  const consent = await blocked.post({ code: 'ABCD-EFGH-JKMN', requestKey: KEY })
  assert.equal(consent.status, 403)
  assert.deepEqual(consent.body, { error: '필수 약관에 동의해 주세요.', code: 'CONSENT_REQUIRED', style: 'plain' }, '기존 회원 route 응답 모양 그대로 — 카드는 공용 처리로 동의 화면 이동')
  assert.deepEqual(rpcNames(blocked.calls), [])

  for (const body of [{ code: '', requestKey: KEY }, { code: 'A'.repeat(41), requestKey: KEY }, { code: 'ABCD', requestKey: 'not-uuid' }, { code: 'ABCD' }, { code: 'ABCD', requestKey: KEY, userId: MEMBER }, 'not json']) {
    const route = loadRoute()
    const result = await route.post(body)
    assert.equal(result.status, 400, JSON.stringify(body))
    assert.equal(result.body.ok, false)
    assert.equal(result.body.message, redeem.COUPON_REDEEM_GENERAL_ERROR)
    assert.deepEqual(rpcNames(route.calls), [])
  }
})

test('route: 성공은 DB 문구로(쿠폰 이름·크레딧·만료일 치환), 회원 id 는 세션 값', async () => {
  const success = { ok: true, redemption_id: 'r1', couponName: '가을 행사', credits: 3000, expiresAt: '2027-01-02T03:04:00Z', newBalance: 8000 }
  const route = loadRoute({ rpc: () => ({ data: success, error: null }) })
  const result = await route.post({ code: 'abcd efgh jkmn', requestKey: KEY })
  assert.equal(result.status, 200)
  assert.deepEqual(result.body, {
    ok: true, code: null,
    message: '가을 행사 쿠폰으로 크레딧 3,000개를 받았어요. 2027.01.02 12:04까지 쓸 수 있어요.',
    credits: 3000, expiresAt: '2027-01-02T03:04:00Z', newBalance: 8000,
  })
  assert.deepEqual(rpcNames(route.calls), [['rpc', 'redeem_coupon', { p_user_id: MEMBER, p_code: 'abcd efgh jkmn', p_request_key: KEY, p_request_meta: null }]])
  // 문구는 RPC 뒤에 읽는다
  const order = route.calls.map(([kind]) => kind)
  assert.ok(order.indexOf('rpc') < order.indexOf('content-read'))
})

test('route: 결과가 먼저 — 문구를 못 읽어도 성공이면 ok + 숫자, 실패면 일반 안내', async () => {
  const success = { ok: true, couponName: 'X', credits: 500, expiresAt: '2027-01-01T00:00:00Z', newBalance: 500 }
  // 문구 조회 실패·키 없음(DB 적용 전)·형식이 틀림
  for (const options of [{ contentError: { code: '500' } }, { content: null }, { content: { revision: 1 } }]) {
    const ok = await loadRoute({ ...options, rpc: () => ({ data: success, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
    assert.equal(ok.status, 200)
    assert.equal(ok.body.ok, true)
    assert.equal(ok.body.message, null, '화면이 숫자로 보인다')
    assert.equal(ok.body.credits, 500)
    const failed = await loadRoute({ ...options, rpc: () => ({ data: { ok: false, code: 'COUPON_CODE_USED' }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
    assert.equal(failed.status, 200)
    assert.deepEqual([failed.body.ok, failed.body.code, failed.body.message], [false, 'COUPON_CODE_USED', redeem.COUPON_REDEEM_GENERAL_ERROR])
  }
})

test('route: 업무상 실패는 200 + ok:false + DB 문구({분} 치환), 회수된 재전송은 "이미 받은 쿠폰", 내부 오류는 500 일반 안내', async () => {
  const limited = await loadRoute({ rpc: () => ({ data: { ok: false, code: 'COUPON_RATE_LIMITED', retryAfterMinutes: 7 }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
  assert.equal(limited.status, 200)
  assert.deepEqual([limited.body.ok, limited.body.code, limited.body.message], [false, 'COUPON_RATE_LIMITED', '7분 뒤에 다시 시도해 주세요.'])

  for (const code of couponContent.COUPON_REDEEM_RESULT_CODES.filter((value) => value !== 'COUPON_RATE_LIMITED')) {
    const result = await loadRoute({ rpc: () => ({ data: { ok: false, code }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
    assert.deepEqual([result.status, result.body.code, result.body.message], [200, code, contentValue().errors[code]], code)
  }
  // 탈퇴 요청 대기는 따로 둔 문구 키(5회차 minor)
  assert.ok(couponContent.COUPON_REDEEM_RESULT_CODES.includes('COUPON_MEMBER_WITHDRAWAL_PENDING'))

  // 모르는 코드는 일반 안내(원문 코드를 회원에게 보이지 않음)
  const unknown = await loadRoute({ rpc: () => ({ data: { ok: false, code: 'SOMETHING_NEW' }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
  assert.deepEqual([unknown.body.code, unknown.body.message], [null, redeem.COUPON_REDEEM_GENERAL_ERROR])

  // 같은 요청 재전송인데 그 사이 회수됨 → 성공처럼 보이지 않고 '이미 받은 쿠폰', 잔액은 지금 값
  const revoked = await loadRoute({ rpc: () => ({ data: { ok: true, already: true, revoked: true, couponName: 'X', credits: 500, expiresAt: '2027-01-01T00:00:00Z', newBalance: 120 }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
  assert.deepEqual(revoked.body, { ok: false, code: 'COUPON_ALREADY_REDEEMED', message: '이미 받은 쿠폰이에요.', credits: null, expiresAt: null, newBalance: 120 })
  // 회수 안 된 재전송은 성공 그대로
  const already = await loadRoute({ rpc: () => ({ data: { ok: true, already: true, revoked: false, couponName: 'X', credits: 500, expiresAt: '2027-01-01T00:00:00Z', newBalance: 500 }, error: null }) }).post({ code: 'ABCD', requestKey: KEY })
  assert.equal(already.body.ok, true)

  // 잠금 시간 초과(회수 회차가 쿠폰 행을 잡은 동안 — 5회차 minor) 같은 내부 오류·모양이 다른 결과 → 500 일반 안내, 문구는 읽지 않음
  for (const rpc of [() => ({ data: null, error: { code: '55P03', message: 'lock timeout' } }), () => ({ data: 'weird', error: null })]) {
    const route = loadRoute({ rpc })
    const failed = await route.post({ code: 'ABCD', requestKey: KEY })
    assert.equal(failed.status, 500)
    assert.deepEqual([failed.body.ok, failed.body.message], [false, redeem.COUPON_REDEEM_GENERAL_ERROR])
    assert.ok(!route.calls.some(([kind]) => kind === 'content-read'))
  }
})

test('설정 스위치: redeemEnabled 가 정확히 true 일 때만 켬(키 없음·값 이상·DB 적용 전은 끔)', () => {
  assert.equal(redeem.COUPON_POLICY_SETTING_KEY, 'coupon_policy')
  assert.equal(redeem.isCouponRedeemEnabled({ version: 1, redeemEnabled: true }), true)
  for (const value of [null, undefined, {}, { redeemEnabled: false }, { redeemEnabled: 'true' }, { redeemEnabled: 1 }, [true], 'x']) {
    assert.equal(redeem.isCouponRedeemEnabled(value), false, JSON.stringify(value))
  }
  // 마이그레이션의 처음 값은 꺼짐(계획 4-4)
  const m2 = read('supabase/migrations/20261230101000_coupon_core.sql')
  const policy = JSON.parse(m2.match(/'coupon_policy',\n\s*'(\{[^']+\})'::jsonb/)[1])
  assert.equal(redeem.isCouponRedeemEnabled(policy), false)
  assert.equal(redeem.isCouponRedeemEnabled({ ...policy, redeemEnabled: true }), true)
})

test('카드: 스위치가 거짓이거나 문구를 못 읽으면 렌더 안 함 — page 서버가 판정해 넘긴다', () => {
  const page = read('src/app/(solvook)/mypage/credits/page.tsx')
  assert.match(page, /\.eq\('key', COUPON_POLICY_SETTING_KEY\)\.maybeSingle\(\)/)
  assert.match(page, /return isCouponRedeemEnabled\(data\?\.value \?\? null\)/)
  // 읽지 못하면 꺼짐
  assert.equal((page.match(/console\.error\('\[mypage credits\] 쿠폰 설정 조회 실패'[^\n]*\n\s*return false/g) ?? []).length, 2)
  assert.match(page, /couponRedeemEnabled=\{couponRedeemEnabled && couponContent !== null\}/)

  const view = read('src/app/(solvook)/mypage/credits/_components/credits-view.tsx')
  assert.match(view, /\{couponRedeemEnabled && couponContent && \(\s*<CouponRedeemCard content=\{couponContent\} onRedeemed=\{\(\) => router\.refresh\(\)\} \/>\s*\)\}/)
  assert.equal((view.match(/<CouponRedeemCard\b/g) ?? []).length, 1, '카드를 그리는 곳은 한 곳')
  const card = view.slice(view.indexOf('function CouponRedeemCard'), view.indexOf('export function CreditsView'))
  // 글자는 DB 문구
  for (const key of ['cardTitle', 'cardDescription', 'inputLabel', 'inputPlaceholder', 'submitLabel']) {
    assert.match(card, new RegExp(`content\\.member\\.${key}`), key)
  }
  // 요청 키: 번호를 바꾸면 새로, 같은 번호 재시도는 같은 키, 성공하면 비움
  assert.match(card, /setCode\(formatCouponCodeInput\(event\.target\.value\)\)\s*setRequestKey\(crypto\.randomUUID\(\)\)/)
  assert.match(card, /const key = requestKey \?\? crypto\.randomUUID\(\)/)
  assert.match(card, /body: JSON\.stringify\(\{ code, requestKey: key \}\)/)
  assert.match(card, /setCode\(''\)\s*setRequestKey\(null\)\s*onRedeemed\(\)/)
  // 동의 미완료는 공용 처리, 결과 줄은 아이콘 + 글(색만으로 전달하지 않음), 터치 영역·처리 중 비활성
  assert.match(card, /if \(redirectToConsentIfRequired\(response\.status, body\)\) return/)
  assert.match(card, /<CheckCircle2 aria-hidden="true"/)
  assert.match(card, /<AlertCircle aria-hidden="true"/)
  assert.match(card, /role="status" aria-live="polite"/)
  assert.match(card, /disabled=\{submitting \|\| code\.trim\(\) === ''\}/)
  assert.match(card, /min-h-11/)
  assert.match(card, /inputMode="text"\s*autoCapitalize="characters"/)
  // 새 공통 부품을 만들지 않고 화면의 카드·입력 칸 모양을 다시 쓴다(7-3)
  assert.match(card, /className=\{`mt-4 \$\{cardClassName\}`\}/)
  assert.match(card, /className=\{`\$\{controlClassName\} w-full tracking-wider`\}/)
})
