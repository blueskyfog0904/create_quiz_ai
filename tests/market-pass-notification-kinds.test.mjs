import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { memberNotificationRules as rules, seedMemberNotificationTexts } from './helpers/member-notifications-harness.mjs'

// 32번 계획(docs/plan-bundle32-annual-pass.md) 9-1 '사이트 알림'의 계약 시험: 회원권 알림 세 종류의 코드 규칙 = M2 재정의(member_notification_texts_problem).
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const M2_DOWN = read('supabase/rollback/20270102101000_market_pass_core_down.sql')
const BUNDLE28 = read('supabase/migrations/20261228101000_market_download_reminder.sql')
const PASS_KINDS = ['marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected']

const fnText = (source, name) => {
  const match = source.match(new RegExp(`CREATE OR REPLACE FUNCTION public\\.${name}\\([\\s\\S]*?\\$fn_${name}\\$;`))
  assert.ok(match, name)
  return match[0]
}
const sqlArray = (body, name) => [...body.match(new RegExp(`${name} text\\[\\] := ARRAY\\[([\\s\\S]*?)\\];`))[1].matchAll(/'([^']+)'/g)].map((m) => m[1])

test('M2 검사 함수의 종류·값에 없어도 되는 종류·끌 수 없는 종류 목록 = 코드(목록·순서)', () => {
  const body = fnText(M2, 'member_notification_texts_problem')
  assert.deepEqual(sqlArray(body, 'v_kinds'), [...rules.MEMBER_NOTIFICATION_KIND_KEYS])
  assert.deepEqual(sqlArray(body, 'v_optional'), [...rules.MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS])
  assert.deepEqual(sqlArray(body, 'v_locked'), rules.MEMBER_NOTIFICATION_KIND_KEYS.filter((kind) => !rules.MEMBER_NOTIFICATION_KINDS[kind].canDisable))
  assert.deepEqual(sqlArray(body, 'v_title_only'), rules.MEMBER_NOTIFICATION_KIND_KEYS.filter((kind) => rules.MEMBER_NOTIFICATION_KINDS[kind].titleOnly))
  // 회원권 세 종류는 끝에 같은 순서로, 값에 없어도 되는 종류다
  assert.deepEqual(rules.MEMBER_NOTIFICATION_KIND_KEYS.slice(-3), PASS_KINDS)
  assert.deepEqual(rules.MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS.slice(-3), PASS_KINDS)
})

test('M2 재정의는 28번 정의에서 회원권 세 종류를 더한 곳만 다르고, down 은 28번 정의로 되돌린다', () => {
  const next = fnText(M2, 'member_notification_texts_problem')
  const base = fnText(BUNDLE28, 'member_notification_texts_problem')
  const reverted = next
    .replace(",\n    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];\n  -- [28번] 값에 없어도", '];\n  -- [28번] 값에 없어도')
    .replace(",\n    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];\n  -- 끌 수 없고", '];\n  -- 끌 수 없고')
    .replace(", 'chargeRefundRejected', 'marketPassRefundRejected'];", ", 'chargeRefundRejected'];")
  assert.equal(reverted, base)
  assert.equal(fnText(M2_DOWN, 'member_notification_texts_problem'), base)
})

test('회원권 알림 사양: 링크 /mypage/passes, 자리표시·필수·끌 수 있는지(9-1)', () => {
  const spec = (kind) => rules.MEMBER_NOTIFICATION_KINDS[kind]
  const shape = (kind) => [spec(kind).type, spec(kind).link, [...spec(kind).placeholders], [...spec(kind).required], spec(kind).canDisable, Boolean(spec(kind).titleOnly)]
  assert.deepEqual(shape('marketPassExpiring'), ['info', '/mypage/passes', ['{과목}', '{기한}', '{남은일수}'], [], true, false])
  assert.deepEqual(shape('marketPassRefundCompleted'), ['success', '/mypage/passes', ['{과목}', '{금액}'], [], true, false])
  assert.deepEqual(shape('marketPassRefundRejected'), ['info', '/mypage/passes', ['{과목}', '{사유}'], ['{사유}'], false, false])
  for (const token of ['{과목}', '{남은일수}']) assert.ok(rules.MEMBER_NOTIFICATION_PLACEHOLDERS.includes(token), token)
})

test('값에 없으면 보내지 않고, 있으면 다른 종류와 같은 검사를 받는다', () => {
  const seed = seedMemberNotificationTexts()
  for (const kind of PASS_KINDS) {
    assert.equal(rules.isMemberNotificationEnabled(kind, seed), false, kind)
    assert.equal(rules.renderMemberNotification(kind, seed, { values: { '{과목}': '국어' } }), null, kind)
  }
  const texts = {
    ...seed,
    kinds: {
      ...seed.kinds,
      marketPassExpiring: { enabled: true, title: '{과목} 회원권 만료 안내', message: '{기한}에 끝나요({남은일수}일 남음)' },
      marketPassRefundCompleted: { enabled: true, title: '{과목} 회원권 환불 완료', message: '{금액}원을 돌려드렸어요' },
      marketPassRefundRejected: { enabled: true, title: '{과목} 회원권 환불 요청 거절', message: '사유: {사유}' },
    },
  }
  assert.equal(rules.memberNotificationTextsProblem(texts), null)
  assert.equal(rules.validateMemberNotificationTextsInput(texts), null)
  assert.deepEqual(rules.renderMemberNotification('marketPassExpiring', texts, { values: { '{과목}': '국어', '{기한}': '12월 8일(한국 시간)', '{남은일수}': 7 } }),
    { type: 'info', title: '국어 회원권 만료 안내', message: '12월 8일(한국 시간)에 끝나요(7일 남음)', link: '/mypage/passes' })
  assert.deepEqual(rules.renderMemberNotification('marketPassRefundCompleted', texts, { values: { '{과목}': '영어', '{금액}': 300000 } }),
    { type: 'success', title: '영어 회원권 환불 완료', message: '300,000원을 돌려드렸어요', link: '/mypage/passes' })
  // 거절: {사유} 필수·끌 수 없음
  const rejected = (item) => ({ ...texts, kinds: { ...texts.kinds, marketPassRefundRejected: { ...texts.kinds.marketPassRefundRejected, ...item } } })
  assert.equal(rules.memberNotificationTextsProblem(rejected({ message: '거절했어요' })), 'kinds.marketPassRefundRejected.message')
  assert.equal(rules.memberNotificationTextsProblem(rejected({ enabled: false })), 'kinds.marketPassRefundRejected.enabled')
  assert.equal(rules.isMemberNotificationEnabled('marketPassRefundRejected', texts), true)
  // 허용 밖 자리표시는 저장 전 검사가 막는다
  assert.equal(rules.validateMemberNotificationTextsInput({ ...texts, kinds: { ...texts.kinds, marketPassRefundCompleted: { enabled: true, title: '완료', message: '{남은일수}' } } }),
    'kinds.marketPassRefundCompleted.message')
})
