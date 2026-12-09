import crypto from 'node:crypto'
import { NextResponse } from 'next/server'
import { z } from 'zod'
import { PAYMENT_ORDER_TTL_MINUTES } from '@/lib/payment-constants'
import { classifyExistingPayAppOrder } from '@/lib/payapp-order-status'
import { assertPayAppReady, PayAppError, requestPayAppPayment } from '@/lib/payapp-server'
import type { PaymentOrderStatus } from '@/lib/payment-orders-server'
import { createClient } from '@/lib/supabase/server'
import { checkMemberConsentForApi, consentBlockResponse } from '@/lib/consent-guard-server'
import { buildMarketPassOrderId, MARKET_PASS_NOTICE_CHANGED_CODE } from '@/lib/market-pass'
import { marketPassDb, readMarketPassPolicy } from '@/lib/market-pass-server'
import {
  buildMarketPassCheckoutNotice,
  isMarketPassCheckoutErrorCode,
  MARKET_PASS_CHECKOUT_ERROR_STATUS,
  marketPassResultPath,
  parseMarketPassCheckoutNotice,
  readMarketPassOrderRow,
  readMarketPassTermsSha256,
  type MarketPassCheckoutNotice,
  type MarketPassCheckoutResponseCode,
  type MarketPassOrderRow,
} from '@/lib/market-pass-checkout-server'

export const dynamic = 'force-dynamic'

// 32번 묶음(연간 회원권) 계획 6-1: 회원권 결제 주문. 순서는 충전 주문 route(src/app/api/payments/payapp/orders/route.ts)와 같다 —
// 로그인 → 약관 동의·정지 → 본문 → 휴대폰 → 결제 준비 → 고지 동의 기록 → 주문(prepare) → 요청 선점(begin) → 페이앱 요청 → 저장(store).
// 금액·부가세·상품명은 prepare 가 만든 주문 행 값으로만 보낸다(상품 행을 다시 읽지 않는다 — 계약 시험 ⑪).
// 응답에는 회원 문구를 싣지 않는다. 실패는 코드(checkout.errors.* 와 같은 집합)만 — 화면이 DB 문구로 바꾼다.

const PHONE_PATTERN = /^01[016789][0-9]{7,8}$/
const PAYAPP_RETURN_PATH = '/api/market/passes/payapp/return'
const FAIL_CODE_PATTERN = /^[A-Z][A-Z0-9_]{0,79}$/
// requestPayAppPayment 가 페이앱 호출(callPayApp) 전에 던지는 오류 — 요청이 페이앱에 가지 않았다고 확실하다(payapp-server.ts).
const PAYAPP_NOT_SENT_CODES = new Set(['PAYAPP_DISABLED', 'PAYAPP_CONFIGURATION_INVALID', 'PAYAPP_INPUT_INVALID'])

const createOrderSchema = z.object({
  productId: z.string().uuid(),
  checkoutAttemptId: z.string().uuid(),
  paymentMethodCode: z.string().regex(/^[a-z][a-z0-9_]{0,39}$/),
  phone: z.string().trim().max(20),
  noticeSha256: z.string().regex(/^[0-9a-f]{64}$/),
  expectedAmount: z.number().int(),
}).strict()

function errorResponse(code: MarketPassCheckoutResponseCode, extra?: Record<string, unknown>) {
  return NextResponse.json({ ok: false, code, ...extra }, { status: MARKET_PASS_CHECKOUT_ERROR_STATUS[code] })
}

// 목록 밖의 실패(입력 모양·RPC 오류 등) — 코드 없이 상태만. 화면은 common.genericError 를 보인다.
function failureResponse(status: number) {
  return NextResponse.json({ ok: false }, { status })
}

// DB 가 {ok:false, code} 로 돌려준 코드. 목록 밖이면 일반 실패.
function dbCodeResponse(code: unknown, extra?: Record<string, unknown>) {
  return isMarketPassCheckoutErrorCode(code) ? errorResponse(code, extra) : failureResponse(500)
}

// 다시 동의받을 새 고지(정본 글·지문·지금 가격). 화면은 체크를 풀고 새 시도로 다시 받는다.
function noticePayload(notice: MarketPassCheckoutNotice) {
  return { notice: { text: notice.text, sha256: notice.sha256, price: notice.price } }
}

function readyResponse(order: MarketPassOrderRow, payUrl: string) {
  return NextResponse.json({ ok: true, status: 'ready', orderId: order.order_id, amount: order.expected_amount, payUrl })
}

// 같은 결제 시도의 기존 주문: 결제창 재사용 / 결과 화면 / 다시 시도(새 시도). payrequest 는 다시 보내지 않는다.
function existingOrderResponse(order: MarketPassOrderRow) {
  switch (classifyExistingPayAppOrder(order.status as PaymentOrderStatus, order.expires_at, Date.now())) {
    case 'reuse_payurl':
      return order.pay_url ? readyResponse(order, order.pay_url) : errorResponse('PAYAPP_REQUEST_FAILED')
    case 'show_result':
      return NextResponse.json({ ok: true, status: 'result', orderId: order.order_id, resultUrl: marketPassResultPath(order.order_id) })
    default:
      return errorResponse('PAYAPP_REQUEST_FAILED')
  }
}

export async function POST(request: Request) {
  const supabase = await createClient()
  const {
    data: { user },
  } = await supabase.auth.getUser()

  if (!user) {
    return failureResponse(401)
  }

  // 필수 약관 동의·이용 정지 확인(돈 API 의 실제 강제 — 인증 직후, 첫 쓰기·외부 호출 전)
  const consentBlock = await checkMemberConsentForApi(supabase, user)
  if (consentBlock) {
    return consentBlockResponse(consentBlock, 'plain')
  }

  const parsed = createOrderSchema.safeParse(await request.json().catch(() => null))
  if (!parsed.success) {
    return failureResponse(400)
  }

  const phone = parsed.data.phone.replaceAll('-', '')
  if (!PHONE_PATTERN.test(phone)) {
    return errorResponse('PHONE_INVALID')
  }

  let payappConfig: ReturnType<typeof assertPayAppReady>
  try {
    payappConfig = assertPayAppReady()
  } catch {
    return errorResponse('PAYMENTS_NOT_READY')
  }

  let preparedOrder: MarketPassOrderRow | null = null
  let requestClaimed = false

  try {
    const db = marketPassDb()
    // 결제 금액 상한(페이앱 요청 함수의 maxPrice). prepare 가 같은 값으로 가격을 다시 검사한다.
    const policy = await readMarketPassPolicy()
    if (!policy) {
      return errorResponse('PAYMENTS_NOT_READY')
    }

    // 결제창 수단 값(openpaytype). 허용 목록·켜짐은 prepare 가 다시 본다.
    const { data: methodData, error: methodError } = await db
      .from('payment_methods')
      .select('code, provider_open_pay_type, is_enabled')
      .eq('code', parsed.data.paymentMethodCode)
      .eq('provider', 'payapp')
      .maybeSingle()
    const method = methodData as { code: string; provider_open_pay_type: string | null; is_enabled: boolean } | null
    if (methodError || !method?.is_enabled || !method.provider_open_pay_type) {
      return errorResponse('PASS_PAYMENT_METHOD_UNAVAILABLE')
    }

    const termsSha256 = await readMarketPassTermsSha256(db)
    if (!termsSha256) {
      return errorResponse('PAYMENTS_NOT_READY')
    }

    // 결제 전 고지 동의 기록(같은 시도면 기존 행 — 멱등). 지문이 지금 정본과 다르면 새 고지로 409.
    const { data: ackData, error: ackError } = await db.rpc('record_market_pass_checkout_ack', {
      p_user_id: user.id,
      p_product_id: parsed.data.productId,
      p_checkout_attempt_id: parsed.data.checkoutAttemptId,
      p_notice_sha256: parsed.data.noticeSha256,
      p_terms_sha256: termsSha256,
    })
    if (ackError) {
      console.error('[MarketPassOrder] Failed to record checkout ack', { errorCode: ackError.code })
      return failureResponse(500)
    }
    const ack = ackData as { ok?: boolean; ack_id?: string; code?: string; notice?: unknown } | null
    if (ack?.ok !== true || typeof ack.ack_id !== 'string') {
      if (ack?.code === MARKET_PASS_NOTICE_CHANGED_CODE) {
        const fresh = parseMarketPassCheckoutNotice(ack.notice)
        return errorResponse(MARKET_PASS_NOTICE_CHANGED_CODE, fresh ? noticePayload(fresh) : undefined)
      }
      return dbCodeResponse(ack?.code)
    }

    const vatAmount = Math.round(parsed.data.expectedAmount / 11)
    const requestFingerprint = crypto
      .createHash('sha256')
      .update(JSON.stringify({
        userId: user.id,
        productId: parsed.data.productId,
        provider: 'payapp',
        paymentMethod: method.code,
        phone,
        amount: parsed.data.expectedAmount,
        vatAmount,
        merchantId: payappConfig.userId,
      }))
      .digest('hex')
    const orderId = buildMarketPassOrderId()
    const { data: preparedData, error: prepareError } = await db.rpc('prepare_market_pass_order', {
      p_user_id: user.id,
      p_product_id: parsed.data.productId,
      p_checkout_attempt_id: parsed.data.checkoutAttemptId,
      p_ack_id: ack.ack_id,
      p_payment_method_code: method.code,
      p_expected_amount: parsed.data.expectedAmount,
      p_request_fingerprint: requestFingerprint,
      p_merchant_id: payappConfig.userId,
      p_order_id: orderId,
      p_ttl_minutes: PAYMENT_ORDER_TTL_MINUTES,
    })
    if (prepareError) {
      console.error('[MarketPassOrder] Failed to prepare order', { errorCode: prepareError.code })
      return failureResponse(500)
    }
    const prepared = preparedData as { ok?: boolean; order_uuid?: string; code?: string } | null
    if (prepared?.ok !== true || typeof prepared.order_uuid !== 'string') {
      // 가격·동의 조건이 바뀌었으면 지금 고지를 함께 돌려줘 다시 동의받는다(계획 6-5).
      if (prepared?.code === 'PASS_PRICE_CHANGED' || prepared?.code === 'PASS_ACK_MISMATCH') {
        const fresh = await buildMarketPassCheckoutNotice(db, parsed.data.productId)
        return errorResponse(prepared.code, fresh.ok ? noticePayload(fresh.notice) : undefined)
      }
      return dbCodeResponse(prepared?.code)
    }

    // 결제 요청 금액·부가세·상품명의 출처는 이 주문 행뿐이다.
    preparedOrder = await readMarketPassOrderRow(db, prepared.order_uuid, user.id)
    if (!preparedOrder) {
      console.error('[MarketPassOrder] Prepared order not readable', { orderUuid: prepared.order_uuid })
      return failureResponse(500)
    }

    // 같은 시도의 기존 주문(결제창이 이미 열렸거나 끝난 주문)이면 상태대로 답한다. preparing 이면 선점을 시도한다(선점은 한 요청만).
    if (preparedOrder.status !== 'preparing') {
      return existingOrderResponse(preparedOrder)
    }

    const { data: claimData, error: claimError } = await db.rpc('begin_market_pass_payapp_request', {
      p_order_uuid: preparedOrder.id,
    })
    if (claimError) {
      console.error('[MarketPassOrder] Failed to claim payment request', { orderId: preparedOrder.order_id, errorCode: claimError.code })
      return failureResponse(500)
    }
    const claim = claimData as { claimed?: boolean; status?: string; code?: string } | null
    if (claim?.claimed !== true) {
      // 다른 요청이 이미 선점했거나(결제창 재사용·확인 불가) 그사이 판매가 닫혔다. 이 요청은 payrequest 를 보내지 않는다.
      if (claim?.code === 'MEMBER_WITHDRAWN' || claim?.code === 'PASS_SALES_CLOSED') {
        return errorResponse(claim.code)
      }
      const current = await readMarketPassOrderRow(db, preparedOrder.id, user.id)
      return current ? existingOrderResponse(current) : errorResponse('PAYAPP_REQUEST_FAILED')
    }
    requestClaimed = true

    const payment = await requestPayAppPayment({
      orderId: preparedOrder.order_id,
      goodName: preparedOrder.product_name_snapshot,
      price: preparedOrder.expected_amount,
      vatAmount: preparedOrder.vat_amount,
      recvPhone: phone,
      openPayType: method.provider_open_pay_type,
      maxPrice: policy.value.maxPriceWon,
      returnPath: PAYAPP_RETURN_PATH,
    })

    const { data: storeData, error: storeError } = await db.rpc('store_market_pass_payapp_request', {
      p_order_uuid: preparedOrder.id,
      p_mul_no: payment.mulNo,
      p_pay_url: payment.payUrl,
    })
    const stored = storeData as { ok?: boolean } | null

    // 결제창 주소를 저장하지 못하면 돌려주지 않는다. 주문은 ready_unknown 으로 남아 대사가 정리한다.
    if (storeError || stored?.ok !== true) {
      console.error('[MarketPassOrder] Payment request requires reconciliation', { orderId: preparedOrder.order_id, errorCode: storeError?.code })
      return errorResponse('PAYAPP_REQUEST_FAILED')
    }

    return readyResponse(preparedOrder, payment.payUrl)
  } catch (error) {
    // state=0 거절과 페이앱 호출 전 오류만 요청이 만들어지지 않았다고 확정할 수 있다 — 그때만 실패로 닫는다(가드는 DB 가 한 번 더 본다).
    if (requestClaimed && preparedOrder && error instanceof PayAppError &&
      (error.code === 'PAYAPP_REQUEST_REJECTED' || PAYAPP_NOT_SENT_CODES.has(error.code))) {
      const providerCode = error.providerErrorCode ? `PAYAPP_${error.providerErrorCode}` : ''
      const { error: failError } = await marketPassDb().rpc('fail_market_pass_payapp_request', {
        p_order_uuid: preparedOrder.id,
        p_code: FAIL_CODE_PATTERN.test(providerCode) ? providerCode : error.code,
      })
      if (failError) {
        console.error('[MarketPassOrder] Failed to close rejected request', { orderId: preparedOrder.order_id, errorCode: failError.code })
      }
      return NextResponse.json({ ok: false, code: 'PAYAPP_REQUEST_FAILED' }, { status: 502 })
    }

    // 선점 뒤의 다른 실패는 페이앱 요청이 생겼는지 알 수 없다. 주문은 대사가 정리한다.
    if (requestClaimed) {
      return errorResponse('PAYAPP_REQUEST_FAILED')
    }

    console.error('[MarketPassOrder] Unexpected preparation failure', error instanceof Error ? error.message : error)
    return failureResponse(500)
  }
}
