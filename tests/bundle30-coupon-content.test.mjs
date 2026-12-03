import assert from 'node:assert/strict'
import test from 'node:test'
import { existsSync, readFileSync } from 'node:fs'
import { load } from './helpers/market-images-harness.mjs'

// 30번 묶음(쿠폰, 계획 docs/plan-bundle30-coupon.md 4-4·7-4·9절 단계 3a): 회원 문구(coupon_content) 키 목록·검사·자리표시.
// 키 목록 대조: 지금은 계획서 7-4 표 + '구현 기록 U1' 4번 표(바꿈·더함)를 합친 초안과, M2 파일이 생기면 자동으로 M2 INSERT 값과도 대조한다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const content = load('src/lib/coupon-content.ts')
const PLAN = read('docs/plan-bundle30-coupon.md')
const M2_PATH = 'supabase/migrations/20261230101000_coupon_core.sql'

// 마크다운 표 '| 키 | 초안 |' 줄 → { '묶음.키': 초안 }. 'member.sourceLabel / filterLabel' 처럼 한 줄에 여러 키면 같은 초안.
function readDraftTable(section) {
  const drafts = {}
  for (const line of section.split('\n')) {
    const cells = line.split('|').map((cell) => cell.trim())
    if (cells.length < 4 || !/^[a-z]+\.[A-Za-z_]+/.test(cells[1])) continue
    let group = null
    for (const part of cells[1].split(' / ')) {
      const [maybeGroup, maybeKey] = part.includes('.') ? part.split('.') : [group, part]
      group = maybeGroup
      drafts[`${group}.${maybeKey}`] = cells[2]
    }
  }
  return drafts
}

function sectionBetween(text, start, end) {
  const from = text.indexOf(start)
  assert.ok(from >= 0, `계획서에 '${start}' 절이 있어야 함`)
  const to = text.indexOf(end, from + start.length)
  return text.slice(from, to < 0 ? undefined : to)
}

const baseDrafts = readDraftTable(sectionBetween(PLAN, '### 7-4.', '\n### '))
const u1Drafts = readDraftTable(sectionBetween(PLAN, '4. **7-4 문구 초안 바꿈·더함**', '\n5. '))
const mergedDrafts = { ...baseDrafts, ...u1Drafts }

function toContentValue(drafts, revision = 1) {
  const value = { revision }
  for (const [path, text] of Object.entries(drafts)) {
    const [group, key] = path.split('.')
    value[group] ??= {}
    value[group][key] = text
  }
  return value
}

function codeKeyPaths() {
  return Object.entries(content.COUPON_CONTENT_KEYS).flatMap(([group, keys]) => keys.map((key) => `${group}.${key}`)).sort()
}

test('키 목록: 묶음 4개, admin 3개·errors = 회원 결과 코드 전부(탈퇴 요청 대기 따로)', () => {
  assert.deepEqual(content.COUPON_CONTENT_GROUPS, ['member', 'ledger', 'admin', 'errors'])
  assert.deepEqual([...content.COUPON_CONTENT_KEYS.admin],
    ['withdrawnCashRefundNotice', 'withdrawnCashRefundConfirm', 'withdrawnCashRefundOriginUnknown'])
  assert.deepEqual([...content.COUPON_CONTENT_KEYS.errors], [...content.COUPON_REDEEM_RESULT_CODES])
  assert.ok(content.COUPON_REDEEM_RESULT_CODES.includes('COUPON_MEMBER_WITHDRAWAL_PENDING'))
  // 계획서 5-0 '회원 결과 코드' 목록 ⊆ 코드 목록(+ 구현 기록 3번의 새 코드)
  const planCodes = sectionBetween(PLAN, '- **회원 결과 코드**', '\n- ').match(/COUPON_[A-Z_]+/g)
  for (const code of planCodes) assert.ok(content.COUPON_REDEEM_RESULT_CODES.includes(code), code)
  assert.equal(content.COUPON_REDEEM_RESULT_CODES.length, new Set(planCodes).size + 1)
  for (const path of Object.keys(content.COUPON_CONTENT_ALLOWED_PLACEHOLDERS)) {
    assert.ok(codeKeyPaths().includes(path), `자리표시 허용표의 키가 키 목록에 있음: ${path}`)
  }
})

test('계획서 초안(7-4 + 구현 기록 바꿈) 키 = 코드 키 목록, 초안은 검사 통과', () => {
  assert.ok(Object.keys(baseDrafts).length >= 20, '7-4 표를 읽음')
  assert.deepEqual(Object.keys(u1Drafts).sort(), ['errors.COUPON_MEMBER_WITHDRAWAL_PENDING', 'member.cardDescription'])
  assert.deepEqual(Object.keys(mergedDrafts).sort(), codeKeyPaths())
  const value = toContentValue(mergedDrafts)
  assert.deepEqual(content.validateCouponContent(value), [])
  const parsed = content.parseCouponContent(value)
  assert.equal(parsed.member.sourceLabel, '쿠폰')
  assert.match(parsed.member.cardDescription, /유효기간이 짧은 크레딧부터 쓰여요/, '5회차 minor 7-4 문구')
  assert.doesNotMatch(parsed.member.cardDescription, /다른 크레딧보다 먼저/)
})

test('M2 가 있으면 INSERT 값 = 코드 키 목록·초안(없으면 아직 U2 전)', () => {
  if (!existsSync(new URL(`../${M2_PATH}`, import.meta.url))) {
    // U2(마이그레이션) 전: 대조는 위 초안 시험이 맡는다. M2 가 생기면 아래가 자동으로 돈다.
    return
  }
  const migration = read(M2_PATH)
  const match = migration.match(/'coupon_content'\s*,\s*'(\{[\s\S]*?\})'\s*::jsonb/)
  assert.ok(match, 'M2 에서 coupon_content INSERT 값을 뽑을 수 있어야 함')
  const value = JSON.parse(match[1].replaceAll("''", "'"))
  const keys = Object.entries(value).filter(([group]) => group !== 'revision')
    .flatMap(([group, texts]) => Object.keys(texts).map((key) => `${group}.${key}`)).sort()
  assert.deepEqual(keys, codeKeyPaths())
  assert.deepEqual(content.validateCouponContent(value), [])
  assert.deepEqual(value, toContentValue(mergedDrafts, value.revision), 'M2 초안 = 계획서 초안(7-4 + 구현 기록)')
})

test('검사: 빠진 키·여분 키·빈 값·300자·줄바꿈·revision·허용 안 된 자리표시는 null', () => {
  const good = toContentValue(mergedDrafts)
  const clone = () => JSON.parse(JSON.stringify(good))
  assert.ok(content.parseCouponContent(good))

  const missing = clone(); delete missing.member.revokedBadge
  assert.equal(content.parseCouponContent(missing), null)
  assert.ok(content.validateCouponContent(missing).some((problem) => problem.startsWith('member.revokedBadge')))
  const extra = clone(); extra.errors.COUPON_UNKNOWN = '모름'
  assert.equal(content.parseCouponContent(extra), null)
  const extraGroup = clone(); extraGroup.other = {}
  assert.equal(content.parseCouponContent(extraGroup), null)
  const empty = clone(); empty.ledger.grantDescription = '   '
  assert.equal(content.parseCouponContent(empty), null)
  const long = clone(); long.member.cardTitle = '가'.repeat(301)
  assert.equal(content.parseCouponContent(long), null)
  const max = clone(); max.member.cardTitle = ` ${'가'.repeat(300)} `
  assert.ok(content.parseCouponContent(max), '앞뒤 공백 뺀 300자는 통과')
  const newline = clone(); newline.member.cardTitle = '쿠폰\n등록'
  assert.equal(content.parseCouponContent(newline), null)
  for (const revision of [0, 1.5, '1', null]) {
    const bad = clone(); bad.revision = revision
    assert.equal(content.parseCouponContent(bad), null, `revision ${revision}`)
  }
  const wrongToken = clone(); wrongToken.member.cardTitle = '{크레딧} 쿠폰'
  assert.equal(content.parseCouponContent(wrongToken), null, 'cardTitle 은 자리표시 없음')
  const unknownToken = clone(); unknownToken.member.success = '{쿠폰이름} {회원}'
  assert.equal(content.parseCouponContent(unknownToken), null)
  const minutes = clone(); minutes.errors.COUPON_RATE_LIMITED = '{분}분 뒤에 다시({분})'
  assert.ok(content.parseCouponContent(minutes))
  assert.equal(content.parseCouponContent(null), null)
  assert.equal(content.parseCouponContent([]), null)
  assert.equal(content.parseCouponContent('문구'), null)
})

test('해석은 앞뒤 공백을 다듬고, 치환은 모든 자리표시를 채운다', () => {
  const value = toContentValue(mergedDrafts)
  value.member.sourceLabel = '  쿠폰  '
  const parsed = content.parseCouponContent(value)
  assert.equal(parsed.member.sourceLabel, '쿠폰')
  assert.equal(
    content.fillCouponText(parsed.member.success, { '{쿠폰이름}': '가입 환영', '{크레딧}': '1,000', '{만료일}': '2027-01-02' }),
    '가입 환영 쿠폰으로 크레딧 1,000개를 받았어요. 2027-01-02까지 쓸 수 있어요.',
  )
  assert.equal(content.fillCouponText('{분}·{분}', { '{분}': '15' }), '15·15')
  assert.equal(content.pickCouponLedgerTexts(null), null)
  assert.deepEqual(content.pickCouponLedgerTexts(parsed), {
    sourceLabel: '쿠폰', revokedSourceLabel: '쿠폰 / 회수',
    grantDescription: '쿠폰으로 크레딧 {크레딧}개 받음', revokeDescription: '쿠폰 크레딧 {크레딧}개 회수',
  })
})
