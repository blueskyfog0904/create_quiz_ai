import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'

const userRefundRoute = readFileSync(new URL('../src/app/api/market/refunds/route.ts', import.meta.url), 'utf8')
const adminRefundRoute = readFileSync(new URL('../src/app/api/admin/market/refunds/route.ts', import.meta.url), 'utf8')
const adminRefundItemRoute = readFileSync(new URL('../src/app/api/admin/market/refunds/[id]/route.ts', import.meta.url), 'utf8')
const marketRefunds = readFileSync(new URL('../src/lib/market-refunds.ts', import.meta.url), 'utf8')
const libraryClient = readFileSync(new URL('../src/app/legacy/_library/market/market-library-client.tsx', import.meta.url), 'utf8')
const marketItemsServer = readFileSync(new URL('../src/lib/market-items-server.ts', import.meta.url), 'utf8')
const adminRefundsPage = readFileSync(new URL('../src/app/(admin)/admin/refunds/page.tsx', import.meta.url), 'utf8')

test('user market refund API validates target and delegates request creation', () => {
  assert.match(userRefundRoute, /targetKind: z\.enum\(\['legacy_purchase', 'v2_order'\]\)/)
  assert.match(userRefundRoute, /requestMarketRefund/)
  assert.match(userRefundRoute, /UNAUTHORIZED/)
  assert.match(userRefundRoute, /ALREADY_DOWNLOADED|DOWNLOAD_EXISTS/)
})

test('admin market refund API lists and processes approvals and rejections', () => {
  assert.match(adminRefundRoute, /listMarketRefundRequestsForAdmin/)
  assert.match(adminRefundItemRoute, /approveMarketRefund/)
  assert.match(adminRefundItemRoute, /rejectMarketRefund/)
  // 8번: 대표 정산(owner_settle)이 더해졌다.
  assert.match(adminRefundItemRoute, /action: z\.enum\(\['approve', 'reject', 'owner_settle'\]\)/)
})

test('market refund service performs eligibility checks, stale approval recheck, and credit refund', () => {
  assert.match(marketRefunds, /export async function getMarketRefundEligibility/)
  // 7번 묶음: 환불 기간은 DB 값(refundPolicy.refundDays), 판정 기준 시각은 judgeAt(관리자 승인은 신청 시각), 거절 문구도 DB 값
  // 8번: 마감 = 구매일(KST) 다음 날부터 N일째 24:00 — DB market_refund_deadline 과 같은 공용 규칙(market-refund-rules)
  // 28번 7-2: 환불 기간은 그 주문에 고정된 값(refund_period_days)으로 세고, 값이 없을 때만 지금 설정 값을 쓴다. '기간 지남' 글의 숫자도 같은 값.
  assert.match(marketRefunds, /const refundDays = refundPolicy \? target\.refundPeriodDays \?\? refundPolicy\.refundDays : null/)
  assert.match(marketRefunds, /marketRefundDeadline\(target\.purchasedAt, refundDays\)/)
  assert.match(marketRefunds, /isWithinMarketRefundPeriod\(target\.purchasedAt, refundDays, options\.judgeAt \?\? new Date\(\)\)/)
  assert.match(marketRefunds, /fillMarketRefundDays\(refundPolicy\.refundExpiredReason, refundDays\)/)
  // 주문 행을 판정 입력으로 옮기는 두 곳(신청·승인·거부가 타는 길, 보관함이 미리 읽은 값을 넘기는 길) 모두 그 값을 싣는다.
  assert.equal((marketRefunds.match(/refundPeriodDays: (data|order)\.refund_period_days \?\? null,/g) ?? []).length, 2)
  assert.doesNotMatch(marketRefunds, /7일|addDays\([^)]*, 7\)/)
  assert.match(marketRefunds, /rpc\('approve_market_refund'/)
  assert.doesNotMatch(marketRefunds, /CreditService\.refundCredits/)
  assert.match(marketRefunds, /승인 전 환불 조건/)
  // 주문·라인·이용권 refunded 전환은 approve_market_refund RPC 안에서 한다(마이그레이션 계약 테스트가 본다).
})

test('market library exposes refund targets and a refund request dialog', () => {
  assert.match(marketItemsServer, /refundTargets/)
  assert.match(libraryClient, /환불 신청/)
  assert.doesNotMatch(libraryClient, /구매 후 7일 이내이거나 다운로드 이력이 없으면 환불 신청할 수 있습니다/)
  assert.doesNotMatch(libraryClient, /다운로드 URL이 발급된 경우 환불이 불가합니다/)
  assert.match(libraryClient, /event\.stopPropagation\(\)/)
  assert.match(libraryClient, /\/api\/market\/refunds/)
})

test('market library shows one inline refund button only when target is available', () => {
  assert.match(libraryClient, /const refundTarget = row\.refundTargets\.find\(\(target\) => target\.status === 'available'\)/)
  assert.doesNotMatch(libraryClient, /row\.refundTargets\.map\(\(target\)/)
  assert.doesNotMatch(libraryClient, /row\.refundTargets\.find\(\(target\) => target\.status === 'pending'\)/)
  assert.match(libraryClient, /flex items-center gap-2/)
  assert.match(libraryClient, /\{refundTarget && \(/)
  assert.match(libraryClient, /disabled=\{refundSubmitting === refundTarget\.targetId\}/)
  assert.doesNotMatch(libraryClient, /환불 심사중/)
})

test('admin refunds page includes separate market refund management panel', () => {
  assert.match(adminRefundsPage, /MarketRefundsClient/)
  assert.match(adminRefundsPage, /문제마켓 환불/)
})
