import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { load } from './helpers/market-images-harness.mjs'

// 32번 회원권 '회원 공개'(openToMembers) 꺼짐 동안 회원 화면 숨김: 관리자 계정(canBuy)·회원권 기록 있는 회원만 본다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const { isMarketPassVisible } = load('src/lib/market-pass.ts')

const status = ({ canBuy = false, grants = [] } = {}) => ({
  ok: true,
  now: '2027-01-01T00:00:00Z',
  canBuy,
  policy: { dailyDownloadLimit: 30, refundDays: 7, openToMembers: canBuy },
  subjects: [{ workspaceSubject: 'korean', grants }],
})

test('회원 공개 꺼짐 + 일반 회원(기록 없음)은 숨김, 관리자 계정·공개 켜짐(canBuy)·기록 있는 회원은 보임, 못 읽으면 숨김', () => {
  assert.equal(isMarketPassVisible(null), false)
  assert.equal(isMarketPassVisible(status()), false)
  assert.equal(isMarketPassVisible(status({ canBuy: true })), true)
  assert.equal(isMarketPassVisible(status({ grants: [{ grantId: 'g1' }] })), true)
})

test('마이페이지 메뉴·/mypage/passes·/passes 가 같은 판정을 쓴다', () => {
  const nav = read('src/app/(solvook)/mypage/_components/mypage-side-nav.tsx')
  assert.match(nav, /showPasses = false/)
  assert.match(nav, /item\.href !== PASSES_MENU_HREF/)
  assert.match(read('src/app/(solvook)/mypage/layout.tsx'), /showPasses=\{isMarketPassVisible\(passStatus\)\}/)
  const mine = read('src/app/(solvook)/mypage/passes/page.tsx')
  assert.match(mine, /if \(status && !isMarketPassVisible\(status\)\) \{\s*redirect\('\/mypage'\)/)
  const sales = read('src/app/(solvook)/passes/page.tsx')
  assert.match(sales, /status \? !isMarketPassVisible\(status\) : catalog \? !catalog\.policy\.openToMembers : false\) \{\s*notFound\(\)/)
})

test('M2 정책 기본값은 회원 공개 꺼짐', () => {
  const m2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
  assert.match(m2, /"openToMembers": false/)
})
