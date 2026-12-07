import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import '../src/components/features/passages/node-test-register.mjs'

// 29번 계획(docs/plan-bundle29-charge-limit.md) 2절 2: 1회 충전 한도 상수 300_000, 숫자를 직접 적은 곳은 상수를 쓴다(다음에 한 곳만 고치면 되게).
// SQL 쪽 계약은 tests/bundle29-charge-limit-db-contract.test.mjs.
const constants = await import('../src/lib/payment-constants.ts')
const policy = await import('../src/lib/point-charge-policy.ts')
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')

const FILES = {
  constants: 'src/lib/payment-constants.ts',
  payapp: 'src/lib/payapp-server.ts',
  kakaopay: 'src/lib/kakaopay-server.ts',
  refundsRoute: 'src/app/api/admin/refunds/route.ts',
  pricingActions: 'src/app/(admin)/admin/pricing/actions.ts',
  pricingDialog: 'src/app/(admin)/admin/pricing/components/pricing-plan-dialog.tsx',
  footer: 'src/lib/footer-content.ts',
  orderRoute: 'src/app/api/payments/payapp/orders/route.ts',
  pricingPage: 'src/app/pricing/page.tsx',
}

test('한도 상수는 300,000원이고 화면 표시 글도 그 값에서 만든다', () => {
  assert.equal(constants.MAX_POINT_CHARGE_AMOUNT, 300_000)
  assert.equal(constants.MIN_POINT_CHARGE_AMOUNT, 1_000)
  assert.equal(policy.POINT_CHARGE_MAX_AMOUNT_TEXT, '300,000원')
  // 요금제 화면의 {충전한도} 자리표시는 이 표시 글로 채운다(DB 글을 고칠 필요가 없다)
  assert.match(read(FILES.pricingPage), /'\{충전한도\}': POINT_CHARGE_MAX_AMOUNT_TEXT/)
  assert.match(read(FILES.pricingPage), /\.lte\('price', MAX_POINT_CHARGE_AMOUNT\)/)
})

test('숫자를 직접 적던 곳은 상수를 쓴다: 페이앱·카카오페이 금액 검사, 관리자 환불 route, 요금제 저장·창, 기본 약관 글', () => {
  for (const path of Object.values(FILES)) {
    assert.doesNotMatch(read(path), /100_000|100000|100,000/, path)
  }
  assert.match(read(FILES.payapp), /import \{ MAX_POINT_CHARGE_AMOUNT \} from '@\/lib\/payment-constants'/)
  // 32번 계획 6-2: 상한은 선택 인자 maxPrice 이고, 넘기지 않으면(충전) 이 상수다.
  assert.match(read(FILES.payapp), /const maxPrice = input\.maxPrice \?\? MAX_POINT_CHARGE_AMOUNT\n/)
  assert.match(read(FILES.payapp), /input\.price > maxPrice \|\|/)
  assert.match(read(FILES.kakaopay), /input\.totalAmount > MAX_POINT_CHARGE_AMOUNT \|\|/)
  assert.match(read(FILES.refundsRoute), /refundAmount: z\.number\(\)\.int\(\)\.min\(1\)\.max\(MAX_POINT_CHARGE_AMOUNT\)\.optional\(\)/)
  assert.match(read(FILES.orderRoute), /plan\.price > MAX_POINT_CHARGE_AMOUNT/)
  assert.match(read(FILES.pricingActions), /throw new Error\(`가격은 1,000원 이상 \$\{POINT_CHARGE_MAX_AMOUNT_TEXT\} 이하여야 합니다\.`\)/)
  assert.match(read(FILES.pricingDialog), /throw new Error\(`가격은 1,000원 이상 \$\{POINT_CHARGE_MAX_AMOUNT_TEXT\} 이하여야 합니다\.`\)/)
  assert.match(read(FILES.pricingDialog), /1회 충전 한도: 1,000원 ~ \{POINT_CHARGE_MAX_AMOUNT_TEXT\} \(결제 최소 금액 1,000원\)/)
  assert.equal(read(FILES.footer).split('1회 충전금액은 ${POINT_CHARGE_MAX_AMOUNT_TEXT} 이하로 제한됩니다.').length, 3)
})

test('기본 약관 글(DB 값이 없을 때의 대체)에 300,000원이 들어간다', async () => {
  const footer = await import('../src/lib/footer-content.ts')
  const defaults = footer.getDefaultFooterContent().policyDocuments
  assert.match(defaults.serviceTerms.content, /1회 충전금액은 300,000원 이하로 제한됩니다\./)
  assert.match(defaults.refundPolicy.content, /1회 충전금액은 300,000원 이하로 제한됩니다\./)
  assert.doesNotMatch(JSON.stringify(defaults), /100,000/)
})

test('한도와 무관한 100000(정렬 순서 범위)은 그대로 둔다', () => {
  assert.match(read('src/app/(admin)/admin/footer/consent-actions.ts'), /sortOrder < -100000 \|\| sortOrder > 100000/)
})
