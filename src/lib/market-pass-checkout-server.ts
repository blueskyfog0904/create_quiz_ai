import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { MARKET_PASS_CHECKOUT_ERROR_CODES, MARKET_PASS_NOTICE_CHANGED_CODE, type MarketPassCheckoutErrorCode } from '@/lib/market-pass'
import type { FooterPolicyDocumentKey } from '@/lib/footer-content'
import { assertPayAppReady } from '@/lib/payapp-server'

// 32번 묶음(연간 회원권) 코드 2차 P1: 결제 주문 route·결제 화면·결과 route 가 같이 쓰는 서버 도우미(계획 6-1·6-3·10-3).
// 쓰기는 DB 함수로만 한다. 여기 있는 읽기(주문 행·약관 지문)는 DB 함수가 없는 읽기라 서비스 키로 표를 직접 SELECT 한다(설계 D4).
// 회원에게 보이는 글은 두지 않는다 — route 는 오류 코드만 돌려주고 화면이 DB 문구(market_pass_content)로 바꾼다.

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

// ── 결제 전 고지 정본(build_market_pass_checkout_notice — M2 7-1) ──────────────────────────────────────────────
export interface MarketPassCheckoutNotice {
  text: string
  sha256: string
  productId: string
  workspaceSubject: string
  price: number
  durationDays: number
  refundDays: number
  dailyLimit: number
}

const isInt = (value: unknown): value is number => typeof value === 'number' && Number.isInteger(value)

// DB 고지(jsonb) → 고지. ok:true 모양이 아니면 null.
export function parseMarketPassCheckoutNotice(value: unknown): MarketPassCheckoutNotice | null {
  if (!isPlainObject(value) || value.ok !== true) return null
  const { text, sha256, productId, workspaceSubject, price, durationDays, refundDays, dailyLimit } = value
  if (typeof text !== 'string' || text === '' || typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(sha256)) return null
  if (typeof productId !== 'string' || typeof workspaceSubject !== 'string') return null
  if (!isInt(price) || !isInt(durationDays) || !isInt(refundDays) || !isInt(dailyLimit)) return null
  return { text, sha256, productId, workspaceSubject, price, durationDays, refundDays, dailyLimit }
}

export type MarketPassNoticeResult = { ok: true; notice: MarketPassCheckoutNotice } | { ok: false; code: string }

// 정본 고지를 DB 가 만든다(상품·설정 값을 채운 글 + 지문). RPC 오류·모양 오류는 예외.
export async function buildMarketPassCheckoutNotice(db: SupabaseClient, productId: string): Promise<MarketPassNoticeResult> {
  const { data, error } = await db.rpc('build_market_pass_checkout_notice', { p_product_id: productId })
  if (error) throw new Error(`회원권 결제 고지 조회 실패: ${error.code ?? error.message}`)
  if (isPlainObject(data) && data.ok === false && typeof data.code === 'string') return { ok: false, code: data.code }
  const notice = parseMarketPassCheckoutNotice(data)
  if (!notice) throw new Error('회원권 결제 고지 응답 모양이 다름')
  return { ok: true, notice }
}

// ── 약관 지문(동의 기록 terms_sha256) ────────────────────────────────────────────────────────────────────────
// 기존 충전 동의와 같은 방식: 약관 본문 사본 표(policy_document_snapshots)의 그 문서 최신 사본 지문(저장 본문 sha256).
// 회원권 동의 표의 열 이름이 terms_sha256(이용약관)이라 이용약관 문서를 본다.
const MARKET_PASS_TERMS_DOCUMENT_KEY: FooterPolicyDocumentKey = 'serviceTerms'

// 사본이 없거나 읽지 못하면 null — 동의를 기록할 수 없으므로 부르는 쪽이 결제를 막는다.
export async function readMarketPassTermsSha256(db: SupabaseClient): Promise<string | null> {
  const { data, error } = await db
    .from('policy_document_snapshots')
    .select('content_sha256')
    .eq('doc_key', MARKET_PASS_TERMS_DOCUMENT_KEY)
    .order('seq', { ascending: false })
    .limit(1)
    .maybeSingle()
  if (error) {
    console.error('[market-pass] 약관 지문 조회 실패', error.code ?? error.message)
    return null
  }
  const sha = (data as { content_sha256?: unknown } | null)?.content_sha256
  return typeof sha === 'string' && /^[0-9a-f]{64}$/.test(sha) ? sha : null
}

// ── 주문 행(prepare 가 만든 행을 다시 읽는다 — 결제 요청 금액·상품명의 출처, 계획 6-1 ⑨) ─────────────────────────────
export interface MarketPassOrderRow {
  id: string
  order_id: string
  status: string
  expected_amount: number
  vat_amount: number
  product_name_snapshot: string
  pay_url: string | null
  expires_at: string
}

// 본인 주문만(user_id 조건). 없으면 null, 읽기 오류는 예외.
export async function readMarketPassOrderRow(db: SupabaseClient, orderUuid: string, userId: string): Promise<MarketPassOrderRow | null> {
  const { data, error } = await db
    .from('market_pass_orders')
    .select('id, order_id, status, expected_amount, vat_amount, product_name_snapshot, pay_url, expires_at')
    .eq('id', orderUuid)
    .eq('user_id', userId)
    .maybeSingle()
  if (error) throw new Error(`회원권 주문 조회 실패: ${error.code ?? error.message}`)
  if (!isPlainObject(data)) return null
  const row = data as unknown as MarketPassOrderRow
  if (typeof row.id !== 'string' || typeof row.order_id !== 'string' || typeof row.status !== 'string'
    || !isInt(row.expected_amount) || !isInt(row.vat_amount) || typeof row.product_name_snapshot !== 'string') {
    throw new Error('회원권 주문 행 모양이 다름')
  }
  return row
}

// ── 오류 코드 → HTTP 상태(코드 집합 = checkout.errors.* + checkout.noticeChanged, 계획 4-5) ───────────────────────────
export type MarketPassCheckoutResponseCode = MarketPassCheckoutErrorCode | typeof MARKET_PASS_NOTICE_CHANGED_CODE

export const MARKET_PASS_CHECKOUT_ERROR_STATUS: Record<MarketPassCheckoutResponseCode, number> = {
  PASS_PRICE_CHANGED: 409,
  PASS_SALES_CLOSED: 409,
  PASS_ATTEMPT_PAYLOAD_CONFLICT: 409,
  PASS_NOT_OPEN: 403,
  PHONE_INVALID: 400,
  PAYMENTS_NOT_READY: 503,
  MEMBER_SUSPENDED: 403,
  MEMBER_WITHDRAWN: 403,
  PAYMENT_SALES_OFF: 503,
  PASS_CONTENT_MISSING: 503,
  PAYAPP_REQUEST_FAILED: 409,
  PASS_PRODUCT_NOT_FOUND: 404,
  PASS_PRICE_ABOVE_MAX: 409,
  PASS_ACK_MISMATCH: 409,
  PASS_PAYMENT_METHOD_UNAVAILABLE: 400,
  PAYMENT_MERCHANT_MISMATCH: 503,
  PASS_NOTICE_CHANGED: 409,
}

export function isMarketPassCheckoutErrorCode(code: unknown): code is MarketPassCheckoutErrorCode {
  return typeof code === 'string' && (MARKET_PASS_CHECKOUT_ERROR_CODES as readonly string[]).includes(code)
}

// ── 결제 화면 결제수단(계획 10-3) ─────────────────────────────────────────────────────────────────────────
// 충전 결제 화면(src/app/checkout/page.tsx)과 같은 규칙: 판매 스위치·가맹점·페이앱 설정을 모두 통과해야 보이고, 목록·순서·이름은 DB(payment_methods).
// 회원권은 설정 allowedPaymentMethods 안의 수단만. 실패하면 빈 목록(결제 버튼이 막힌다 — 주문 route 가 같은 조건을 다시 본다).
export interface MarketPassPaymentMethod {
  code: string
  label: string
  description: string | null
}

export async function listMarketPassPaymentMethods(db: SupabaseClient, allowedCodes: readonly string[]): Promise<MarketPassPaymentMethod[]> {
  if (allowedCodes.length === 0) return []
  let merchantId: string
  try {
    merchantId = assertPayAppReady().userId
  } catch {
    return []
  }
  const { data: runtimeRows, error: runtimeError } = await db
    .from('payment_runtime_config')
    .select('master_accepts_new_orders, payapp_accepts_new_orders, payapp_merchant_id')
    .eq('id', true)
    .limit(2)
  const runtime = (runtimeRows as Array<{ master_accepts_new_orders: boolean; payapp_accepts_new_orders: boolean; payapp_merchant_id: string | null }> | null)
  if (runtimeError || runtime?.length !== 1 || !runtime[0].master_accepts_new_orders || !runtime[0].payapp_accepts_new_orders
    || runtime[0].payapp_merchant_id !== merchantId) {
    return []
  }
  const { data: methodRows, error: methodError } = await db
    .from('payment_methods')
    .select('code, label, description, provider_open_pay_type')
    .eq('provider', 'payapp')
    .eq('is_enabled', true)
    .in('code', [...allowedCodes])
    .order('sort_order')
  if (methodError) {
    console.error('[market-pass] 결제수단 조회 실패', methodError.code ?? methodError.message)
    return []
  }
  return ((methodRows ?? []) as Array<{ code: string; label: string; description: string | null; provider_open_pay_type: string | null }>)
    .filter((method) => Boolean(method.provider_open_pay_type))
    .map((method) => ({ code: method.code, label: method.label, description: method.description }))
}

// 결과 화면 주소(복귀 route·주문 route 가 같은 꼴을 쓴다)
export function marketPassResultPath(orderId: string): string {
  return `/passes/result?orderId=${encodeURIComponent(orderId)}`
}
