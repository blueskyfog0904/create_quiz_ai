'use client'

import { useEffect, useRef, useState } from 'react'
import { Loader2 } from 'lucide-react'
import { StudioContainer, StudioPageHeader } from '@/components/design-system'
import { Button } from '@/components/ui/button'
import { redirectToConsentIfRequired } from '@/lib/consent-client'
import {
  fillMarketPassText,
  pickMarketPassErrorText,
  type MarketPassContent,
  type MarketPassContentTextPath,
} from '@/lib/market-pass-content'

// 32번 묶음 계획 10-3·6-1: 회원권 결제 화면. 흐름은 충전 결제 화면(src/app/checkout/checkout-client.tsx)과 같다 —
// 같은 결제 시도 id 를 다시 쓰고(서버가 기존 주문을 돌려줌), 고지·가격이 바뀌면(409) 새 고지로 다시 동의받는다.
// 글은 모두 DB(market_pass_content) — 키가 없으면 그 글만 빠지고 오류는 common.genericError(그것도 없으면 글 없이 실패 표시).

export interface PassCheckoutNotice {
  text: string
  sha256: string
  price: number
}

interface PassCheckoutProduct {
  productId: string
  subjectLabel: string
  displayName: string
  durationDays: number
}

interface PassPaymentMethod {
  code: string
  label: string
  description: string | null
}

interface OrderResponse {
  ok?: boolean
  status?: string
  code?: string
  orderId?: string
  amount?: number
  payUrl?: string
  resultUrl?: string
  notice?: unknown
}

const PHONE_PATTERN = /^01[016789][0-9]{7,8}$/
const RESULT_PATH = '/passes/result?'

// 같은 시도로 다시 보내도 같은 실패만 받는 응답 — 다음 클릭은 새 결제 시도로 시작한다.
const NEW_ATTEMPT_CODES = [
  'PASS_ATTEMPT_PAYLOAD_CONFLICT',
  'PAYAPP_REQUEST_FAILED',
  'PASS_SALES_CLOSED',
  'PASS_NOTICE_CHANGED',
  'PASS_PRICE_CHANGED',
  'PASS_ACK_MISMATCH',
]

function attemptStorageKey(userId: string, productId: string) {
  return `market-pass-checkout-attempt:${userId}:${productId}`
}

// 결제수단·휴대폰·금액·고지 지문이 같으면 같은 시도를 이어 쓴다(서버 요청 지문과 같은 값들).
function getCheckoutAttemptId(userId: string, productId: string, method: string, phone: string, amount: number, noticeSha256: string) {
  const key = attemptStorageKey(userId, productId)
  try {
    const stored = JSON.parse(window.sessionStorage.getItem(key) ?? 'null') as
      { id?: string; method?: string; phone?: string; amount?: number; noticeSha256?: string } | null
    if (stored?.id && stored.method === method && stored.phone === phone && stored.amount === amount && stored.noticeSha256 === noticeSha256) {
      return stored.id
    }
  } catch {
    // 읽지 못하면 새 시도로 시작한다.
  }
  const id = crypto.randomUUID()
  try {
    window.sessionStorage.setItem(key, JSON.stringify({ id, method, phone, amount, noticeSha256 }))
  } catch {
    // 저장하지 못해도 이번 요청은 진행한다.
  }
  return id
}

function clearCheckoutAttempt(userId: string, productId: string) {
  try {
    window.sessionStorage.removeItem(attemptStorageKey(userId, productId))
  } catch {
    // 무시한다.
  }
}

function parseNotice(value: unknown): PassCheckoutNotice | null {
  if (typeof value !== 'object' || value === null) return null
  const { text, sha256, price } = value as Record<string, unknown>
  return typeof text === 'string' && typeof sha256 === 'string' && /^[0-9a-f]{64}$/.test(sha256) && typeof price === 'number' && Number.isInteger(price)
    ? { text, sha256, price }
    : null
}

export function PassCheckoutClient({
  userId,
  product,
  initialNotice,
  noticeErrorCode,
  paymentMethods,
  profilePhone,
  content,
}: {
  userId: string
  product: PassCheckoutProduct
  initialNotice: PassCheckoutNotice | null
  noticeErrorCode: string | null
  paymentMethods: PassPaymentMethod[]
  profilePhone: string | null
  content: MarketPassContent | null
}) {
  const [notice, setNotice] = useState(initialNotice)
  const [agreed, setAgreed] = useState(false)
  const [phone, setPhone] = useState((profilePhone ?? '').replace(/[^0-9]/g, ''))
  const [selectedCode, setSelectedCode] = useState<string | null>(paymentMethods.length === 1 ? paymentMethods[0].code : null)
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState<string | null>(null)
  const [failed, setFailed] = useState(false)
  const inFlightRef = useRef(false)

  // 결제창에서 뒤로가기로 돌아와 페이지가 그대로 복원되면 잠긴 버튼을 푼다.
  useEffect(() => {
    const handlePageShow = (event: PageTransitionEvent) => {
      if (!event.persisted) return
      inFlightRef.current = false
      setBusy(false)
    }
    window.addEventListener('pageshow', handlePageShow)
    return () => window.removeEventListener('pageshow', handlePageShow)
  }, [])

  const text = (path: MarketPassContentTextPath) => content?.texts[path] ?? null
  const errorText = (code: string | null | undefined) => pickMarketPassErrorText(content, 'checkout.errors', code)
  const priceTemplate = text('passesPage.cardPriceLabel')
  const priceLabel = notice && priceTemplate
    ? fillMarketPassText(priceTemplate, { '{과목}': product.subjectLabel, '{가격}': notice.price, '{기간}': product.durationDays })
    : null
  const selectedMethod = paymentMethods.find((method) => method.code === selectedCode) ?? null
  const phoneValid = PHONE_PATTERN.test(phone)
  const unavailableText = !notice
    ? errorText(noticeErrorCode ?? 'PASS_CONTENT_MISSING')
    : paymentMethods.length === 0
      ? errorText('PAYMENTS_NOT_READY')
      : null
  const canPay = Boolean(notice && agreed && selectedMethod && phoneValid) && !busy

  const fail = (nextMessage: string | null) => {
    setBusy(false)
    setFailed(true)
    setMessage(nextMessage)
  }

  const pay = async () => {
    if (!notice || !agreed || !selectedMethod || !phoneValid || inFlightRef.current) return
    inFlightRef.current = true
    setBusy(true)
    setFailed(false)
    setMessage(null)

    try {
      const checkoutAttemptId = getCheckoutAttemptId(userId, product.productId, selectedMethod.code, phone, notice.price, notice.sha256)
      const response = await fetch('/api/market/passes/orders', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          productId: product.productId,
          checkoutAttemptId,
          paymentMethodCode: selectedMethod.code,
          phone,
          noticeSha256: notice.sha256,
          expectedAmount: notice.price,
        }),
      })
      const body = await response.json().catch(() => ({})) as OrderResponse

      // 필수 약관 동의가 필요하면 동의 화면으로 보낸다(동의 뒤 이 화면으로 돌아온다).
      if (redirectToConsentIfRequired(response.status, body)) {
        return
      }

      if (!response.ok || body.ok !== true) {
        if (body.code && NEW_ATTEMPT_CODES.includes(body.code)) {
          clearCheckoutAttempt(userId, product.productId)
        }
        // 고지·가격이 바뀌었으면 새 고지로 바꾸고 체크를 풀어 다시 동의받는다.
        const nextNotice = parseNotice(body.notice)
        if (nextNotice) {
          setNotice(nextNotice)
          setAgreed(false)
        }
        fail(response.status === 401 ? text('checkout.loginRequired') ?? errorText(null) : errorText(body.code))
        return
      }

      // 결제됐을 수 있는 이전 주문이면 다시 결제하지 않고 결과 화면으로 보낸다. 다음 결제는 새 시도로.
      if (body.status === 'result' && body.resultUrl?.startsWith(RESULT_PATH)) {
        clearCheckoutAttempt(userId, product.productId)
        window.location.assign(body.resultUrl)
        return
      }

      // 결제창 금액은 화면이 보인 금액(동의한 고지의 가격)과 같아야 한다.
      if (body.status === 'ready' && body.payUrl && body.amount === notice.price) {
        window.location.assign(body.payUrl)
        return
      }

      clearCheckoutAttempt(userId, product.productId)
      fail(errorText(null))
    } catch {
      fail(errorText(null))
    } finally {
      inFlightRef.current = false
    }
  }

  return (
    <>
      <StudioPageHeader title={product.displayName} description={product.subjectLabel} />
      <StudioContainer className="py-8 sm:py-10">
        <div className="grid min-w-0 gap-6 lg:grid-cols-[minmax(0,1fr)_20rem]">
          <section className="min-w-0 rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-5 sm:p-6">
            {notice ? (
              <p className="whitespace-pre-line break-keep text-sm leading-7 text-[var(--studio-text)]">{notice.text}</p>
            ) : null}

            {notice && text('checkout.agreeLabel') ? (
              <label className="mt-5 flex min-h-11 cursor-pointer items-start gap-3 border-t border-[var(--studio-border)] pt-4 text-sm font-semibold text-[var(--studio-ink)]">
                <input
                  type="checkbox"
                  checked={agreed}
                  disabled={busy}
                  onChange={(event) => setAgreed(event.target.checked)}
                  className="mt-1 size-4 shrink-0 accent-[var(--studio-primary)]"
                />
                <span className="break-keep">{text('checkout.agreeLabel')}</span>
              </label>
            ) : null}

            {paymentMethods.length > 0 ? (
              <fieldset className="mt-5 border-t border-[var(--studio-border)] pt-4">
                <div className="grid gap-2 sm:grid-cols-2">
                  {paymentMethods.map((method) => (
                    <label
                      key={method.code}
                      className="flex min-h-11 cursor-pointer items-start gap-3 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] px-3 py-2.5 text-sm has-[:checked]:border-[var(--studio-primary)]"
                    >
                      <input
                        type="radio"
                        name="pass-payment-method"
                        value={method.code}
                        checked={selectedCode === method.code}
                        disabled={busy}
                        onChange={() => setSelectedCode(method.code)}
                        className="mt-1 size-4 shrink-0 accent-[var(--studio-primary)]"
                      />
                      <span className="min-w-0">
                        <span className="block font-semibold text-[var(--studio-ink)]">{method.label}</span>
                        {method.description ? <span className="block break-keep text-xs text-[var(--studio-muted)]">{method.description}</span> : null}
                      </span>
                    </label>
                  ))}
                </div>
              </fieldset>
            ) : null}

            <div className="mt-5 border-t border-[var(--studio-border)] pt-4">
              <label htmlFor="pass-checkout-phone" className="block text-sm font-semibold text-[var(--studio-ink)]">
                {text('checkout.phoneLabel')}
              </label>
              <input
                id="pass-checkout-phone"
                type="tel"
                inputMode="numeric"
                autoComplete="tel"
                maxLength={11}
                value={phone}
                disabled={busy}
                onChange={(event) => setPhone(event.target.value.replace(/[^0-9]/g, '').slice(0, 11))}
                aria-invalid={phone !== '' && !phoneValid}
                className="mt-2 h-11 w-full max-w-xs rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] bg-[var(--studio-background)] px-3 text-base tabular-nums text-[var(--studio-ink)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
              />
            </div>
          </section>

          <aside className="min-w-0 self-start rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-5 sm:p-6">
            {priceLabel ? <p className="break-keep text-xl font-black tracking-[-0.02em] text-[var(--studio-ink)]">{priceLabel}</p> : null}
            <Button
              type="button"
              variant="brand"
              className="mt-4 w-full"
              disabled={!canPay || Boolean(unavailableText)}
              aria-busy={busy}
              onClick={() => void pay()}
            >
              {busy ? <Loader2 aria-hidden="true" className="size-4 animate-spin motion-reduce:animate-none" /> : null}
              {text('checkout.payButton')}
            </Button>
            {unavailableText || (failed && message) ? (
              <p role="alert" className="mt-3 break-keep text-sm leading-6 text-[var(--studio-text)]">
                {unavailableText ?? message}
              </p>
            ) : null}
          </aside>
        </div>
      </StudioContainer>
    </>
  )
}
