import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { NextResponse, createFakeAdmin, load } from './helpers/market-images-harness.mjs'
import { memberNotificationRules as rules, memberNotificationsServer, seedMemberNotificationTexts } from './helpers/member-notifications-harness.mjs'

// 32번 묶음(연간 회원권) 9절: 만료 전 알림(사이트 알림 + 메일)과 거래 안내 메일 보내기의 계약·단위 시험.
// DB 동작(고르기·중복 방지·메일 3회 실패 관리자 알림)은 M2 claim_market_pass_reminders·mark_market_pass_reminder 와 리허설이 본다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const M5 = read('supabase/migrations/20270102110000_market_pass_reminder_cron.sql')
const ROUTE_PATH = 'src/app/api/cron/market/pass-reminders/route.ts'
const ROUTE = read(ROUTE_PATH)
const DOWNLOAD_ROUTE = read('src/app/api/cron/market/download-reminders/route.ts')
const SERVER = read('src/lib/market-pass-reminders-server.ts')
const EMAIL = read('src/lib/transactional-email-server.ts')
const ENV_EXAMPLE = read('env.local.example')

const passRules = load('src/lib/market-pass.ts')
const contentRules = load('src/lib/market-pass-content.ts', { '@/lib/market-pass': passRules })
const USER_ID = '00000000-0000-4000-8000-0000000000aa'

// ─── 메일 보내기(transactional-email-server) ────────────────────────────────────────────────────────────────
const EMAIL_ENV = { RESEND_API_KEY: 're_test_key', TRANSACTIONAL_EMAIL_FROM: 'notice@example.com', NEXT_PUBLIC_SITE_URL: 'https://site.example.com/some/path' }

async function withEmailEnv(env, fetchImpl, run) {
  const saved = Object.fromEntries(Object.keys(EMAIL_ENV).map((key) => [key, process.env[key]]))
  const savedFetch = globalThis.fetch
  for (const key of Object.keys(EMAIL_ENV)) {
    if (env[key] === undefined) delete process.env[key]
    else process.env[key] = env[key]
  }
  globalThis.fetch = fetchImpl
  try {
    return await run()
  } finally {
    for (const [key, value] of Object.entries(saved)) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
    globalThis.fetch = savedFetch
  }
}

function loadEmail(errors = []) {
  return load('src/lib/transactional-email-server.ts', {}, errors)
}

test('메일 본문: 글 전체를 HTML 이스케이프하고 줄바꿈만 <br>, 링크는 코드가 붙인 사이트 주소 하나', () => {
  const email = loadEmail()
  const body = email.buildTransactionalEmailBody({
    bodyText: '국어 회원권이 <b>곧</b> 끝나요 & "확인"\n<a href="https://evil.example">여기</a>',
    linkUrl: 'https://site.example.com/mypage/passes',
  })
  assert.equal(body.html, '<div>국어 회원권이 &lt;b&gt;곧&lt;/b&gt; 끝나요 &amp; &quot;확인&quot;<br>&lt;a href=&quot;https://evil.example&quot;&gt;여기&lt;/a&gt;</div>'
    + '<p><a href="https://site.example.com/mypage/passes">https://site.example.com/mypage/passes</a></p>')
  assert.equal([...body.html.matchAll(/<a /g)].length, 1)
  assert.equal(body.text, '국어 회원권이 <b>곧</b> 끝나요 & "확인"\n<a href="https://evil.example">여기</a>\n\nhttps://site.example.com/mypage/passes')
  // 원문 HTML 키 없음: 본문 틀은 텍스트 하나(email.bodyText)
  assert.deepEqual([...contentRules.MARKET_PASS_CONTENT_KEYS.email], ['fromName', 'subject', 'bodyText'])
})

test('메일 설정이 없으면(키·발신 주소·사이트 주소 중 하나라도) 보내지 않고 기록만 남긴다 — fetch 0회', async () => {
  for (const missing of Object.keys(EMAIL_ENV)) {
    let fetched = 0
    const errors = []
    const email = loadEmail(errors)
    const result = await withEmailEnv({ ...EMAIL_ENV, [missing]: undefined }, async () => { fetched += 1; return new Response('{}') }, () => {
      assert.equal(email.isTransactionalEmailConfigured(), false, missing)
      return email.sendTransactionalEmail({ to: 'member@example.com', fromName: '솔북', subject: '안내', bodyText: '본문', linkPath: '/mypage/passes' })
    })
    assert.deepEqual(result, { sent: false, reason: 'not_configured', status: null }, missing)
    assert.equal(fetched, 0, missing)
    assert.equal(errors.length, 1, missing)
    assert.doesNotMatch(JSON.stringify(errors), /member@example\.com|re_test_key/)
  }
})

test('Resend 응답: 2xx 보냄, 4xx 거절(rejected), 5xx·네트워크 실패(failed) — 받는 주소·키는 로그에 없음', async () => {
  const requests = []
  const cases = [
    [async (url, init) => { requests.push({ url, init }); return new Response('{"id":"e1"}', { status: 200 }) }, { sent: true }],
    [async () => new Response('{"name":"validation_error"}', { status: 422 }), { sent: false, reason: 'rejected', status: 422 }],
    [async () => new Response('oops', { status: 503 }), { sent: false, reason: 'failed', status: 503 }],
    [async () => { throw new TypeError('network') }, { sent: false, reason: 'failed', status: null }],
  ]
  for (const [fetchImpl, expected] of cases) {
    const errors = []
    const email = loadEmail(errors)
    const result = await withEmailEnv(EMAIL_ENV, fetchImpl, () => email.sendTransactionalEmail({
      to: 'member@example.com', fromName: '솔북 "안내"\r\nBcc: x', subject: '만료\n안내', bodyText: '본문', linkPath: '/mypage/passes',
    }))
    assert.deepEqual(result, expected)
    assert.doesNotMatch(JSON.stringify(errors), /member@example\.com|re_test_key/)
  }
  assert.equal(requests.length, 1)
  assert.equal(requests[0].url, 'https://api.resend.com/emails')
  assert.equal(requests[0].init.headers.Authorization, 'Bearer re_test_key')
  const sentBody = JSON.parse(requests[0].init.body)
  assert.deepEqual(sentBody.to, ['member@example.com'])
  // 머리글 한 줄 값: 줄바꿈·주소 구분 글자 제거, 링크는 사이트 origin(경로 붙은 환경변수도 origin 만)
  assert.equal(sentBody.from, '솔북 안내 Bcc: x <notice@example.com>')
  assert.equal(sentBody.subject, '만료 안내')
  assert.match(sentBody.html, /<a href="https:\/\/site\.example\.com\/mypage\/passes">/)
})

test('메일 링크는 사이트 안 경로만: 다른 도메인·// 시작이면 보내지 않음', async () => {
  for (const linkPath of ['https://evil.example/x', '//evil.example/x', 'mypage/passes']) {
    let fetched = 0
    const email = loadEmail()
    const result = await withEmailEnv(EMAIL_ENV, async () => { fetched += 1; return new Response('{}') }, () => email.sendTransactionalEmail({
      to: 'member@example.com', fromName: 'a', subject: 'b', bodyText: 'c', linkPath,
    }))
    assert.equal(result.sent, false, linkPath)
    assert.equal(fetched, 0, linkPath)
  }
  // 라이브러리 없이 fetch, 키는 환경변수(코드·DB 에 없음)
  assert.match(EMAIL, /process\.env\.RESEND_API_KEY/)
  assert.match(EMAIL, /process\.env\.TRANSACTIONAL_EMAIL_FROM/)
  assert.doesNotMatch(EMAIL, /from 'resend'|require\('resend'\)/)
})

test('env.local.example: 두 변수 이름만(값 없음)', () => {
  assert.match(ENV_EXAMPLE, /^RESEND_API_KEY=$/m)
  assert.match(ENV_EXAMPLE, /^TRANSACTIONAL_EMAIL_FROM=$/m)
})

// ─── 만료 알림 실행(market-pass-reminders-server) ─────────────────────────────────────────────────────────
const EXPIRING_TEXT = { enabled: true, title: '{과목} 회원권이 곧 끝나요', message: '{기한}에 끝나요({남은일수}일 전)' }
const textsWith = (item) => {
  const texts = seedMemberNotificationTexts()
  return item ? { ...texts, kinds: { ...texts.kinds, marketPassExpiring: item } } : texts
}
const CONTENT = contentRules.parseMarketPassContent({
  version: 4,
  email: { fromName: '솔북', subject: '{과목} 회원권 만료 {남은일수}일 전', bodyText: '{과목} 회원권이 {만료일}에 끝나요.' },
})
const claimRow = (overrides = {}) => ({
  id: 'r1', userId: USER_ID, workspaceSubject: 'korean', expiresAt: '2027-02-01T01:00:00Z', daysBefore: 30, sendSite: true, sendEmail: true, ...overrides,
})

function loadReminders({ texts = textsWith(EXPIRING_TEXT), content = CONTENT, claims = [], profile = { email: 'member@example.com', withdrawn_at: null, is_admin: false }, email = {} } = {}) {
  const notifications = memberNotificationsServer({ texts })
  const queue = [...claims]
  const mails = []
  const { client, calls } = createFakeAdmin(({ table }) => {
    if (table === 'market_pass_products') return { data: [{ workspace_subject: 'korean', subject_label: '국어' }], error: null }
    if (table === 'profiles') return { data: profile, error: null }
    return { data: null, error: null }
  }, {
    rpc: (name) => {
      if (name === 'claim_market_pass_reminders') return { data: queue.shift() ?? { ok: true, emailEnabled: false, rows: [] }, error: null }
      if (name === 'mark_market_pass_reminder') return { data: { ok: true }, error: null }
      return { data: null, error: { code: 'unknown' } }
    },
  })
  const server = load('src/lib/market-pass-reminders-server.ts', {
    '@/lib/admin-accounts-shared': load('src/lib/admin-accounts-shared.ts'),
    '@/lib/kst-date-format': load('src/lib/kst-date-format.ts'),
    '@/lib/market-pass-content': contentRules,
    '@/lib/market-pass-server': { marketPassDb: () => client, readMarketPassContent: async () => content },
    '@/lib/member-notifications': rules,
    '@/lib/member-notifications-server': notifications,
    '@/lib/transactional-email-server': {
      isTransactionalEmailConfigured: () => email.configured ?? true,
      sendTransactionalEmail: async (input) => { mails.push(input); return email.result ?? { sent: true } },
    },
  })
  const rpcs = () => calls.filter((call) => call.type === 'rpc')
  return { server, notifications, mails, rpcs }
}
const run = (server, limit = 200) => server.sendMarketPassReminders({ limit, deadlineAt: Date.now() + 10_000 })

test('알림 문구가 없거나 만료 알림 종류가 꺼졌으면 잡지 않는다(claim 0회 — 메일도 보내지 않음)', async () => {
  const missing = loadReminders({ texts: null })
  assert.equal((await run(missing.server)).status, 'texts_unavailable')
  assert.equal(missing.rpcs().length, 0)
  // 값에 없음(시행 전) · 꺼짐
  for (const texts of [textsWith(null), textsWith({ ...EXPIRING_TEXT, enabled: false })]) {
    const off = loadReminders({ texts, claims: [{ ok: true, emailEnabled: true, rows: [claimRow()] }] })
    assert.equal((await run(off.server)).status, 'idle')
    assert.equal(off.rpcs().length, 0)
    assert.equal(off.mails.length, 0)
  }
})

test('사이트 알림: marketPassExpiring 에 {과목}(상품 행)·{기한}(만료 시각)·{남은일수}(며칠 전)를 넣어 보내고 site 로 적는다', async () => {
  const { server, notifications, mails, rpcs } = loadReminders({ claims: [{ ok: true, emailEnabled: false, rows: [claimRow()] }] })
  const result = await run(server)
  assert.equal(result.status, 'done')
  assert.equal(result.siteSent, 1)
  assert.equal(result.emailSent, 0)
  assert.equal(mails.length, 0)
  assert.deepEqual(notifications.sent, [{ kind: 'marketPassExpiring', userId: USER_ID, values: { '{과목}': '국어', '{기한}': '2027.02.01 10:00', '{남은일수}': 30 } }])
  assert.deepEqual(rpcs().map((call) => [call.name, call.args]), [
    ['claim_market_pass_reminders', { p_limit: 200 }],
    ['mark_market_pass_reminder', { p_id: 'r1', p_channel: 'site', p_ok: true, p_error: null }],
  ])
})

test('메일: 정책 emailEnabled·줄의 sendEmail·알림 enabled 셋 다 참이어야 보낸다', () => {
  const { server } = loadReminders()
  for (const policyEmailEnabled of [true, false]) {
    for (const rowSendEmail of [true, false]) {
      for (const notificationEnabled of [true, false]) {
        assert.equal(server.shouldSendMarketPassReminderEmail({ policyEmailEnabled, rowSendEmail, notificationEnabled }),
          policyEmailEnabled && rowSendEmail && notificationEnabled)
      }
    }
  }
})

test('메일: 켜져 있으면 DB 문구로 채워 /mypage/passes 링크로 보내고 email 로 적는다', async () => {
  const { server, mails, rpcs } = loadReminders({ claims: [{ ok: true, emailEnabled: true, rows: [claimRow()] }] })
  const result = await run(server)
  assert.equal(result.emailSent, 1)
  assert.deepEqual(mails, [{ to: 'member@example.com', fromName: '솔북', subject: '국어 회원권 만료 30일 전', bodyText: '국어 회원권이 2027.02.01 10:00에 끝나요.', linkPath: '/mypage/passes' }])
  assert.deepEqual(rpcs().slice(1).map((call) => call.args), [
    { p_id: 'r1', p_channel: 'site', p_ok: true, p_error: null },
    { p_id: 'r1', p_channel: 'email', p_ok: true, p_error: null },
  ])
})

test('메일: 정책 emailEnabled 가 꺼졌거나 줄이 메일 차례가 아니면 보내지 않는다', async () => {
  for (const claim of [{ ok: true, emailEnabled: false, rows: [claimRow()] }, { ok: true, emailEnabled: true, rows: [claimRow({ sendEmail: false })] }]) {
    const { server, mails } = loadReminders({ claims: [claim] })
    const result = await run(server)
    assert.equal(result.siteSent, 1)
    assert.equal(mails.length, 0)
  }
})

test('메일: 키(설정)·메일 문구가 없으면 보내지 않고 건너뜀으로만 센다(실패로 적지 않음)', async () => {
  for (const options of [{ email: { configured: false } }, { content: contentRules.parseMarketPassContent({ version: 1 }) }]) {
    const { server, mails, rpcs } = loadReminders({ ...options, claims: [{ ok: true, emailEnabled: true, rows: [claimRow(), claimRow({ id: 'r2', sendSite: false })] }] })
    const result = await run(server)
    assert.equal(result.emailSkipped, 2)
    assert.equal(result.emailFailed, 0)
    assert.equal(mails.length, 0)
    assert.equal(rpcs().filter((call) => call.args?.p_channel === 'email').length, 0)
  }
})

test('메일 실패(4xx·5xx)는 횟수를 올리게 email 실패로 적고, 받는 주소가 없으면(탈퇴·관리자·주소 없음) 보내지 않고 실패로 적는다', async () => {
  for (const [mailResult, code] of [[{ sent: false, reason: 'rejected', status: 422 }, 'RESEND_REJECTED_422'], [{ sent: false, reason: 'failed', status: 503 }, 'RESEND_FAILED_503']]) {
    const { server, rpcs } = loadReminders({ email: { result: mailResult }, claims: [{ ok: true, emailEnabled: true, rows: [claimRow({ sendSite: false })] }] })
    const result = await run(server)
    assert.equal(result.emailFailed, 1)
    assert.deepEqual(rpcs().at(-1).args, { p_id: 'r1', p_channel: 'email', p_ok: false, p_error: code })
  }
  for (const profile of [
    { email: 'member@example.com', withdrawn_at: '2027-01-01T00:00:00Z', is_admin: false },
    { email: 'staff@admin.summersun.local', withdrawn_at: null, is_admin: false },
    { email: null, withdrawn_at: null, is_admin: false },
  ]) {
    const { server, mails, rpcs } = loadReminders({ profile, claims: [{ ok: true, emailEnabled: true, rows: [claimRow({ sendSite: false })] }] })
    await run(server)
    assert.equal(mails.length, 0)
    assert.deepEqual(rpcs().at(-1).args, { p_id: 'r1', p_channel: 'email', p_ok: false, p_error: 'RECIPIENT_UNAVAILABLE' })
  }
})

test('사이트 알림을 넣지 못하면 적지 않고(30분 뒤 다시 잡힘) 그 줄의 메일도 그때로 미룬다', async () => {
  const notifications = memberNotificationsServer({ texts: textsWith(EXPIRING_TEXT), insert: async () => ({ error: { code: 'x' } }) })
  const { client, calls } = createFakeAdmin(({ table }) => (table === 'market_pass_products'
    ? { data: [{ workspace_subject: 'korean', subject_label: '국어' }], error: null }
    : { data: null, error: null }), {
    rpc: (name) => (name === 'claim_market_pass_reminders' ? { data: { ok: true, emailEnabled: true, rows: [claimRow()] }, error: null } : { data: { ok: true }, error: null }),
  })
  const mails = []
  const server = load('src/lib/market-pass-reminders-server.ts', {
    '@/lib/admin-accounts-shared': load('src/lib/admin-accounts-shared.ts'),
    '@/lib/kst-date-format': load('src/lib/kst-date-format.ts'),
    '@/lib/market-pass-content': contentRules,
    '@/lib/market-pass-server': { marketPassDb: () => client, readMarketPassContent: async () => CONTENT },
    '@/lib/member-notifications': rules,
    '@/lib/member-notifications-server': notifications,
    '@/lib/transactional-email-server': { isTransactionalEmailConfigured: () => true, sendTransactionalEmail: async (input) => { mails.push(input); return { sent: true } } },
  })
  const result = await run(server)
  assert.equal(result.siteFailed, 1)
  assert.equal(mails.length, 0)
  assert.equal(calls.filter((call) => call.type === 'rpc' && call.name === 'mark_market_pass_reminder').length, 0)
})

test('한 번에 limit 개가 차면 다시 잡고, 덜 차면 끝낸다', async () => {
  const { server, rpcs } = loadReminders({ claims: [
    { ok: true, emailEnabled: false, rows: [claimRow({ id: 'a' }), claimRow({ id: 'b' })] },
    { ok: true, emailEnabled: false, rows: [claimRow({ id: 'c' })] },
  ] })
  const result = await run(server, 2)
  assert.equal(result.rounds, 2)
  assert.equal(result.siteSent, 3)
  assert.equal(rpcs().filter((call) => call.name === 'claim_market_pass_reminders').length, 2)
})

test('회원 id·이메일은 결과·로그에 싣지 않는다', () => {
  assert.doesNotMatch(SERVER, /console\.error\([^)]*(userId|row\.userId|to\b|email:)/)
})

// ─── 예약 실행 route(M5 와 짝) ─────────────────────────────────────────────────────────────────────────
test('route: M5 가 부르는 경로·본문({"limit":200})·인증(Bearer CRON_SECRET)이 맞고, 비밀값 확인은 28번 알림 route 와 같다', async () => {
  assert.match(M5, /\|\| '\/api\/cron\/market\/pass-reminders'/)
  assert.match(M5, /body := jsonb_build_object\('limit', 200\)/)
  assert.match(M5, /'Authorization', 'Bearer ' \|\| \(/)
  const authOf = (source) => source.match(/function isAuthorized\(request: Request\) \{[\s\S]*?\n\}/)[0]
  assert.equal(authOf(ROUTE), authOf(DOWNLOAD_ROUTE))
  assert.match(ROUTE, /limit: z\.number\(\)\.int\(\)\.min\(1\)\.max\(500\),\n[\s\S]*?\}\)\.strict\(\)/)

  const runs = []
  const route = load(ROUTE_PATH, {
    'next/server': { NextResponse },
    '@/lib/market-pass-reminders-server': { sendMarketPassReminders: async (input) => { runs.push(input); return { status: 'done' } } },
  })
  const saved = process.env.CRON_SECRET
  process.env.CRON_SECRET = 'cron-secret'
  try {
    const call = (headers, body) => route.POST(new Request('http://localhost/api/cron/market/pass-reminders', { method: 'POST', headers, body: JSON.stringify(body) }))
    assert.equal((await call({}, { limit: 200 })).status, 403)
    assert.equal((await call({ Authorization: 'Bearer wrong' }, { limit: 200 })).status, 403)
    assert.equal((await call({ Authorization: 'Bearer cron-secret' }, { limit: 200, extra: 1 })).status, 400)
    assert.equal((await call({ Authorization: 'Bearer cron-secret' }, { limit: 0 })).status, 400)
    const ok = await call({ Authorization: 'Bearer cron-secret' }, { limit: 200 })
    assert.equal(ok.status, 200)
    assert.equal(runs.length, 1)
    assert.equal(runs[0].limit, 200)
  } finally {
    if (saved === undefined) delete process.env.CRON_SECRET
    else process.env.CRON_SECRET = saved
  }
})
