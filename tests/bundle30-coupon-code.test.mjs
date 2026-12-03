import assert from 'node:assert/strict'
import test from 'node:test'
import { load } from './helpers/market-images-harness.mjs'
import { COUPON_CODE_NORMALIZE_EXAMPLES } from './helpers/coupon-code-examples.mjs'

// 30번 묶음(쿠폰, 계획 docs/plan-bundle30-coupon.md 3-9·9절 단계 3a): 번호 정규화·표시·가림.
const code = load('src/lib/coupon-code.ts')

test('글자 30자: 헷갈리는 글자(0·O·1·I·L·U) 없음, 12자', () => {
  assert.equal(code.COUPON_CODE_ALPHABET.length, 30)
  assert.equal(new Set(code.COUPON_CODE_ALPHABET).size, 30)
  for (const letter of '0O1ILU') assert.ok(!code.COUPON_CODE_ALPHABET.includes(letter), letter)
  assert.equal(code.COUPON_CODE_LENGTH, 12)
})

test('정규화: 예시 표(DB coupon_normalize_code 와 같은 표)', () => {
  for (const [input, expected, label] of COUPON_CODE_NORMALIZE_EXAMPLES) {
    assert.equal(code.normalizeCouponCode(input), expected, label)
  }
})

test('표시 형식·입력 보정·끝 4자리·가림', () => {
  assert.equal(code.formatCouponCode('abcdefghjkmn'), 'ABCD-EFGH-JKMN')
  assert.equal(code.formatCouponCode('틀린값'), '틀린값', '형식이 틀리면 그대로')
  // 입력 보정은 자르거나 버리지 않는다(최종 판정은 서버)
  assert.equal(code.formatCouponCodeInput('abcd'), 'ABCD')
  assert.equal(code.formatCouponCodeInput('abcde'), 'ABCD-E')
  assert.equal(code.formatCouponCodeInput('ab cd-efgh jk'), 'ABCD-EFGH-JK')
  assert.equal(code.formatCouponCodeInput('ABCDEFGHJKMNPQ'), 'ABCD-EFGH-JKMN-PQ')
  assert.equal(code.formatCouponCodeInput(''), '')
  assert.equal(code.couponCodeHint('abcd-efgh-jkmn'), 'JKMN')
  assert.equal(code.couponCodeHint('ABCD'), null)
  assert.equal(code.maskCouponCode('ABCDEFGHJKMN'), '••••-••••-JKMN')
  assert.ok(!code.maskCouponCode('ABCDEFGHJKMN').includes('ABCD'), '앞 8자리는 보이지 않음')
  assert.equal(code.maskCouponCode('틀린값'), '••••-••••-••••')
})
