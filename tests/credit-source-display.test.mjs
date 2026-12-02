import assert from 'node:assert/strict'
import test from 'node:test'

import { getCreditSourceCategoryLabel } from '../src/lib/credit-source-display.ts'

test('uses the pricing plan name for regular plan purchases', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: { name: 'Basic', price: 29900 },
    sourceCategory: 'plan_purchase',
  }), 'Basic')
})

test('shows refunded plan purchases as plan name plus refund marker', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'refunded',
    plan: { name: 'Basic', price: 29900 },
    sourceCategory: 'plan_purchase',
  }), 'Basic / 환불')
})

test('maps non-plan admin grant rows to 관리자 지급', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: null,
    sourceCategory: 'admin_grant',
  }), '관리자 지급')
})

test('maps non-plan system refund rows to 환불', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: null,
    sourceCategory: 'system_refund',
  }), '환불')
})

test('maps bonus and legacy rows to their explicit fallback labels', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: null,
    sourceCategory: 'bonus',
  }), '보너스')

  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: null,
    sourceCategory: 'legacy_unknown',
  }), '기타 지급')
})

test('labels plan purchases whose plan cannot be read (sales turned off) as 충전 상품 구매, not 기타 지급', () => {
  assert.equal(getCreditSourceCategoryLabel({
    status: 'active',
    plan: null,
    sourceCategory: 'plan_purchase',
  }), '충전 상품 구매')

  assert.equal(getCreditSourceCategoryLabel({
    status: 'refunded',
    plan: null,
    sourceCategory: 'plan_purchase',
  }), '충전 상품 구매 / 환불')

  // 요금제 없는 다른 출처에는 환불 표시를 붙이지 않는다(지금 동작 그대로)
  assert.equal(getCreditSourceCategoryLabel({
    status: 'refunded',
    plan: null,
    sourceCategory: 'admin_grant',
  }), '관리자 지급')
})
