'use client'

import { useMemo, useState, type FormEvent } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { AlertCircle, CheckCircle2, Coins, Loader2, RotateCcw } from 'lucide-react'
import { toast } from 'sonner'
import { StudioEmptyState } from '@/components/design-system'
import { StudioListPagination } from '@/components/design-system/studio-list-pagination'
import { useListQuery } from '@/hooks/use-list-query'
import { getListPagination } from '@/lib/list-pagination'
import { Button } from '@/components/ui/button'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Dialog } from '@/components/ui/dialog'
import {
  StudioAlertDialog,
  StudioDialogDescription,
  StudioDialogFooter,
  StudioDialogHeader,
  StudioDialogPanel,
  StudioDialogTitle,
} from '@/components/design-system/studio-dialog'
import { getCreditSourceCategoryLabel, isRevokedCouponSource, type CreditSourceCategory } from '@/lib/credit-source-display'
import { pickCouponLedgerTexts, type CouponContent } from '@/lib/coupon-content'
import { formatCouponCodeInput } from '@/lib/coupon-code'
import { COUPON_REDEEM_GENERAL_ERROR } from '@/lib/coupon-redeem'
import { redirectToConsentIfRequired } from '@/lib/consent-client'
import { formatKstDate, formatKstDateTime } from '@/lib/kst-date-format'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'
import {
  getCreditTransactionBadgeTone,
  getCreditTransactionDescription,
  getCreditTransactionTypeLabel,
} from '@/lib/credit-transaction-display'
import {
  buildQuickRangeFilter,
  filterCreditSourcesByHistoryFilter,
  filterCreditTransactionsByHistoryFilter,
  type CreditSourceHistoryFilter,
  type CreditTransactionHistoryFilter,
} from '@/lib/mypage-history-filters'

export interface CreditSourceItem {
  id: string
  initial_credits: number
  remaining_credits: number
  status: 'active' | 'pending_refund' | 'refunded'
  purchased_at: string
  expires_at: string | null
  source_category: CreditSourceCategory
  // 30번 코드 2차: 재지급 연결을 따라간 맨 위 원천 분류('coupon' 이면 쿠폰 계통). 계통 조회를 안 했거나 실패하면 null.
  originCategory?: string | null
  canRefund: boolean
  // 이 원천의 환불 판정을 읽지 못함(잔액·내역은 그대로, 환불 칸만 안내)
  refundCheckFailed: boolean
  refundBlockedReason: string | null
  refundableUntil: string | null
  plan: {
    name: string
    price: number
  } | null
}

export interface CreditTransactionItem {
  id: string
  type: string
  amount: number
  balance_after: number
  description: string
  created_at: string
  // 30번: 쿠폰 받기·회수 거래는 이름표 글자가 아니라 이 값으로 배지 색을 정한다(대표가 문구를 고쳐도 색이 그대로).
  resource_type?: string | null
  source?: {
    source_category: CreditSourceCategory
  } | null
}

interface CreditsViewProps {
  balance: number
  spendableBalance: number
  expiredBalance: number
  nextExpirationAt: string | null
  databaseNow: string
  sources: CreditSourceItem[]
  transactions: CreditTransactionItem[]
  // DB 문구(채운 문장). 비면 일반 문구로 대체한다.
  creditsGuide: string | null
  refundRequestConfirm: string[]
  // 30번 쿠폰 회원 문구(DB). 없으면 쿠폰 이름표는 기존 공통 단어로 보인다.
  couponContent: CouponContent | null
  // 30번: 회원 입력 스위치(coupon_policy.redeemEnabled)가 켜져 있고 문구를 읽었을 때만 참 — 거짓이면 쿠폰 등록 카드를 그리지 않는다(page 서버에서 판정).
  couponRedeemEnabled: boolean
}

const REFUND_CHECK_FAILED_TEXT = '확인하지 못했습니다'

const controlClassName =
  'min-h-11 rounded-[var(--studio-radius-control)] border border-[var(--studio-control-border)] bg-[var(--studio-surface)] px-3 text-sm text-[var(--studio-ink)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]'

const refundButtonClassName =
  'inline-flex min-h-9 items-center rounded-[var(--studio-radius-control)] border border-red-500 bg-[var(--studio-surface)] px-3 text-sm font-semibold text-red-600 transition-colors hover:bg-red-500 hover:text-white disabled:opacity-50 disabled:hover:bg-[var(--studio-surface)] disabled:hover:text-red-600 outline-none focus-visible:ring-2 focus-visible:ring-red-300'

const cardClassName =
  'rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-5 sm:p-7'

const badgeBaseClassName =
  'inline-flex items-center whitespace-nowrap rounded-full px-2.5 py-0.5 text-xs font-semibold'

const QUICK_RANGES = [
  { label: '1개월', days: 30 },
  { label: '3개월', days: 90 },
  { label: '6개월', days: 180 },
]

function formatDate(value?: string | null) {
  if (!value) return '-'
  return formatKstDate(value)
}

function formatDateTime(value: string) {
  return formatKstDateTime(value)
}

interface HistoryFilterValues {
  fromDate: string
  toDate: string
  category: string
}

interface HistoryFilterBarProps {
  categoryLabel: string
  categoryOptions: { value: string; label: string }[]
  values: HistoryFilterValues
  onChange: (next: HistoryFilterValues) => void
  resultCount: number
}

function HistoryFilterBar({
  categoryLabel,
  categoryOptions,
  values,
  onChange,
  resultCount,
}: HistoryFilterBarProps) {
  const [activeQuickDays, setActiveQuickDays] = useState<number | null>(null)

  const hasActiveFilter =
    values.fromDate !== '' || values.toDate !== '' || values.category !== 'all'

  return (
    <div className="mb-5 space-y-3">
      <div className="flex flex-wrap items-center gap-2">
        {QUICK_RANGES.map((range) => {
          const active = activeQuickDays === range.days
          return (
            <button
              key={range.days}
              type="button"
              aria-pressed={active}
              onClick={() => {
                setActiveQuickDays(range.days)
                onChange({ ...values, ...buildQuickRangeFilter(range.days) })
              }}
              className={`inline-flex min-h-10 items-center rounded-lg border bg-[var(--studio-surface)] px-3.5 text-sm outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] ${
                active
                  ? 'border-[var(--studio-ink)] font-bold text-[var(--studio-ink)]'
                  : 'border-[var(--studio-control-border)] font-medium text-[var(--studio-muted)] hover:border-[var(--studio-ink)] hover:text-[var(--studio-ink)]'
              }`}
            >
              {range.label}
            </button>
          )
        })}
        <input
          type="date"
          value={values.fromDate}
          aria-label="기간 시작"
          onChange={(event) => {
            setActiveQuickDays(null)
            onChange({ ...values, fromDate: event.target.value })
          }}
          className={controlClassName}
        />
        <span aria-hidden="true" className="text-sm text-[var(--studio-muted)]">
          ~
        </span>
        <input
          type="date"
          value={values.toDate}
          aria-label="기간 종료"
          onChange={(event) => {
            setActiveQuickDays(null)
            onChange({ ...values, toDate: event.target.value })
          }}
          className={controlClassName}
        />
        <select
          value={values.category}
          aria-label={categoryLabel}
          onChange={(event) => onChange({ ...values, category: event.target.value })}
          className={`${controlClassName} studio-select`}
        >
          {categoryOptions.map((option) => (
            <option key={option.value} value={option.value}>
              {option.label}
            </option>
          ))}
        </select>
        {hasActiveFilter && (
          <button
            type="button"
            onClick={() => {
              setActiveQuickDays(null)
              onChange({ fromDate: '', toDate: '', category: 'all' })
            }}
            className="inline-flex min-h-10 items-center gap-1.5 rounded-md px-2 text-sm font-medium text-[var(--studio-muted)] outline-none hover:text-[var(--studio-ink)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
          >
            <RotateCcw aria-hidden="true" className="h-4 w-4" />
            초기화
          </button>
        )}
      </div>
      <p className="text-sm text-[var(--studio-muted)]">총 {resultCount}건</p>
    </div>
  )
}

// 30번 쿠폰 등록 카드(7-3). 글자는 모두 DB 문구(coupon_content.member), 결과 안내는 route 가 DB 문구로 만든 것.
// 요청 키는 번호를 바꿀 때마다 새로(같은 번호를 다시 누르면 같은 키 — 응답을 못 받고 다시 눌러도 두 번 받지 않음), 성공하면 비운다.
function CouponRedeemCard({ content, onRedeemed }: { content: CouponContent; onRedeemed: () => void }) {
  const [code, setCode] = useState('')
  const [requestKey, setRequestKey] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const [result, setResult] = useState<{ ok: boolean; message: string } | null>(null)

  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault()
    if (submitting || code.trim() === '') return
    const key = requestKey ?? crypto.randomUUID()
    setRequestKey(key)
    setSubmitting(true)
    try {
      const response = await fetch('/api/credits/coupons/redeem', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ code, requestKey: key }),
      })
      const body = await response.json().catch(() => null)
      // 동의 미완료는 다른 회원 화면과 같은 공용 처리(동의 화면 이동). 정지·관리자 ID 등은 route 가 준 안내를 보인다.
      if (redirectToConsentIfRequired(response.status, body)) return
      if (response.ok && body?.ok === true) {
        // 문구를 못 읽었으면(route message null) 숫자로 — 기존 공통 단어
        const credits = typeof body.credits === 'number' ? body.credits : null
        setResult({ ok: true, message: body.message ?? (credits !== null ? `크레딧 ${credits.toLocaleString()}개 지급` : '') })
        setCode('')
        setRequestKey(null)
        onRedeemed()
        return
      }
      setResult({ ok: false, message: body?.message ?? body?.error ?? COUPON_REDEEM_GENERAL_ERROR })
    } catch {
      setResult({ ok: false, message: COUPON_REDEEM_GENERAL_ERROR })
    } finally {
      setSubmitting(false)
    }
  }

  return (
    <section aria-labelledby="coupon-redeem-title" className={`mt-4 ${cardClassName}`}>
      <h2 id="coupon-redeem-title" className="text-base font-bold text-[var(--studio-ink)]">{content.member.cardTitle}</h2>
      <p className="mt-1 break-keep text-sm text-[var(--studio-muted)]">{content.member.cardDescription}</p>
      <form onSubmit={(event) => void submit(event)} className="mt-4 flex flex-col gap-2 sm:flex-row sm:items-end">
        <div className="min-w-0 flex-1">
          <label htmlFor="coupon-code" className="mb-1.5 block text-sm font-medium text-[var(--studio-ink)]">
            {content.member.inputLabel}
          </label>
          <input
            id="coupon-code"
            type="text"
            inputMode="text"
            autoCapitalize="characters"
            autoComplete="off"
            spellCheck={false}
            maxLength={40}
            value={code}
            placeholder={content.member.inputPlaceholder}
            aria-describedby={result ? 'coupon-redeem-result' : undefined}
            onChange={(event) => {
              setCode(formatCouponCodeInput(event.target.value))
              setRequestKey(crypto.randomUUID())
              setResult(null)
            }}
            className={`${controlClassName} w-full tracking-wider`}
          />
        </div>
        <Button type="submit" variant="brand" className="min-h-11 px-5" disabled={submitting || code.trim() === ''} aria-busy={submitting}>
          {submitting && <Loader2 aria-hidden="true" className="h-4 w-4 animate-spin" />}
          {content.member.submitLabel}
        </Button>
      </form>
      <div id="coupon-redeem-result" role="status" aria-live="polite">
        {result && result.message !== '' && (
          <p className={`mt-3 flex items-start gap-1.5 break-keep text-sm font-medium ${result.ok ? 'text-[var(--studio-primary)]' : 'text-[var(--studio-danger)]'}`}>
            {result.ok
              ? <CheckCircle2 aria-hidden="true" className="mt-0.5 h-4 w-4 shrink-0" />
              : <AlertCircle aria-hidden="true" className="mt-0.5 h-4 w-4 shrink-0" />}
            <span>{result.message}</span>
          </p>
        )}
      </div>
    </section>
  )
}

export function CreditsView({
  balance,
  spendableBalance,
  expiredBalance,
  nextExpirationAt,
  databaseNow,
  sources,
  transactions,
  creditsGuide,
  refundRequestConfirm,
  couponContent,
  couponRedeemEnabled,
}: CreditsViewProps) {
  const router = useRouter()
  const couponTexts = pickCouponLedgerTexts(couponContent)
  const [refundSourceId, setRefundSourceId] = useState<string | null>(null)
  // 환불 요청이 접수됐을 때 띄우는 알림 창의 글(서버가 준 글). 확인을 누르면 비운다.
  const [refundDoneMessage, setRefundDoneMessage] = useState<string | null>(null)
  const [refundReason, setRefundReason] = useState('')
  const [isSubmitting, setIsSubmitting] = useState(false)
  const sourceQuery = useListQuery('source_')
  const transactionQuery = useListQuery('transaction_')
  const sourceFilters = useMemo(() => ({
    fromDate: sourceQuery.params.get('source_from') ?? '',
    toDate: sourceQuery.params.get('source_to') ?? '',
    sourceCategory: sourceQuery.params.get('source_category') ?? 'all',
  }), [sourceQuery.params])
  const transactionFilters = useMemo(() => ({
    fromDate: transactionQuery.params.get('transaction_from') ?? '',
    toDate: transactionQuery.params.get('transaction_to') ?? '',
    transactionType: transactionQuery.params.get('transaction_type') ?? 'all',
  }), [transactionQuery.params])
  const setSourceFilters = (next: CreditSourceHistoryFilter) => sourceQuery.update({ source_from: next.fromDate, source_to: next.toDate, source_category: next.sourceCategory, source_page: 1 })
  const setTransactionFilters = (next: CreditTransactionHistoryFilter) => transactionQuery.update({ transaction_from: next.fromDate, transaction_to: next.toDate, transaction_type: next.transactionType, transaction_page: 1 })

  const filteredSources = useMemo(
    () => filterCreditSourcesByHistoryFilter(sources, sourceFilters),
    [sourceFilters, sources]
  )

  const filteredTransactions = useMemo(
    () => filterCreditTransactionsByHistoryFilter(transactions, transactionFilters),
    [transactionFilters, transactions]
  )

  const refundSource = refundSourceId
    ? sources.find((source) => source.id === refundSourceId) ?? null
    : null
  const sourcePagination = getListPagination(filteredSources.length, sourceQuery.page, sourceQuery.pageSize)
  const transactionPagination = getListPagination(filteredTransactions.length, transactionQuery.page, transactionQuery.pageSize)
  const pagedSources = filteredSources.slice(sourcePagination.offset, sourcePagination.offset + sourcePagination.pageSize)
  const pagedTransactions = filteredTransactions.slice(transactionPagination.offset, transactionPagination.offset + transactionPagination.pageSize)

  const isExpired = (source: CreditSourceItem) =>
    source.expires_at !== null &&
    new Date(source.expires_at).getTime() <= new Date(databaseNow).getTime()

  const handleRefundRequest = async () => {
    if (!refundSource) return

    setIsSubmitting(true)
    try {
      const response = await fetch('/api/refunds/request', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          sourceId: refundSource.id,
          reason: refundReason || '사유 없음',
        }),
      })

      const data = await response.json()

      if (!response.ok) {
        throw new Error(data.error || '환불 요청 중 오류가 발생했습니다.')
      }

      setRefundDoneMessage(data.message)
      setRefundSourceId(null)
      setRefundReason('')
      router.refresh()
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '환불 요청 중 오류가 발생했습니다.')
    } finally {
      setIsSubmitting(false)
    }
  }

  const getStatusBadge = (source: CreditSourceItem) => {
    if (isExpired(source)) {
      return (
        <span className={`${badgeBaseClassName} bg-[var(--studio-background)] text-[var(--studio-muted)]`}>
          사용기한 만료
        </span>
      )
    }

    // 회수된 쿠폰 크레딧은 '환불 완료'가 아니라 회수(현금 환불로 오해하지 않게). 문구가 없으면 공통 단어 '회수'.
    if (isRevokedCouponSource({ status: source.status, sourceCategory: source.source_category, originCategory: source.originCategory })) {
      return (
        <span className={`${badgeBaseClassName} bg-[var(--studio-background)] text-[var(--studio-muted)]`}>
          {couponContent?.member.revokedBadge ?? '회수'}
        </span>
      )
    }

    switch (source.status) {
      case 'active':
        return (
          <span className={`${badgeBaseClassName} bg-[var(--studio-primary-soft)] text-[var(--studio-primary)]`}>
            사용 가능
          </span>
        )
      case 'pending_refund':
        return (
          <span className={`${badgeBaseClassName} bg-[var(--studio-highlight)] text-[var(--studio-ink)]`}>
            환불 대기
          </span>
        )
      case 'refunded':
        return (
          <span className={`${badgeBaseClassName} bg-[var(--studio-background)] text-[var(--studio-muted)]`}>
            환불 완료
          </span>
        )
      default:
        return (
          <span className={`${badgeBaseClassName} bg-[var(--studio-background)] text-[var(--studio-muted)]`}>
            {source.status}
          </span>
        )
    }
  }

  const getTypeBadge = (transaction: CreditTransactionItem) => {
    const label = getCreditTransactionTypeLabel(transaction, couponTexts)
    const tone = getCreditTransactionBadgeTone(transaction, label)
    const className =
      tone === 'grant'
        ? `${badgeBaseClassName} bg-[var(--studio-primary-soft)] text-[var(--studio-primary)]`
        : tone === 'recovery'
          ? `${badgeBaseClassName} bg-[var(--studio-highlight)] text-[var(--studio-ink)]`
          : `${badgeBaseClassName} bg-[var(--studio-background)] text-[var(--studio-muted)]`

    return <span className={className}>{label}</span>
  }

  const sourceCategoryOptions = [
    { value: 'all', label: '구분 전체' },
    { value: 'plan_purchase', label: '충전 상품 구매' },
    { value: 'admin_grant', label: '관리자 지급' },
    { value: 'system_refund', label: '환불' },
    { value: 'bonus', label: '보너스' },
    { value: 'legacy_unknown', label: '기타 지급' },
    // 30번: 쿠폰 원천 거르기(이름은 DB 문구 — 못 읽으면 옵션을 두지 않는다)
    ...(couponContent ? [{ value: 'coupon', label: couponContent.member.filterLabel }] : []),
  ]

  const transactionTypeOptions = [
    { value: 'all', label: '유형 전체' },
    { value: 'purchase', label: '충전/지급' },
    { value: 'consume', label: '사용' },
    { value: 'refund', label: '환불/회수' },
    { value: 'admin_grant', label: '지급' },
    { value: 'withdrawal_forfeit', label: '탈퇴로 소멸' },
  ]

  return (
    <div>
      <h1 className="text-2xl font-bold text-[var(--studio-ink)] sm:text-3xl">크레딧 관리</h1>

      {/* 잔액 카드 */}
      <section aria-label="크레딧 잔액" className={`mt-6 ${cardClassName}`}>
        <div className="flex flex-col gap-5 sm:flex-row sm:items-center sm:justify-between">
          <div>
            <p className="flex items-center gap-2 text-sm font-semibold text-[var(--studio-muted)]">
              <Coins aria-hidden="true" className="h-4 w-4 text-[var(--studio-primary)]" />
              현재 보유 크레딧
            </p>
            <p className="mt-2 text-4xl font-bold text-[var(--studio-ink)] sm:text-5xl">
              {balance.toLocaleString()}
              <span className="ml-1 text-lg font-semibold text-[var(--studio-muted)]">크레딧</span>
            </p>
            {nextExpirationAt && (
              <p className="mt-2 text-xs text-[var(--studio-muted)]">
                다음 사용기한 {formatDateTime(nextExpirationAt)}까지
              </p>
            )}
            {expiredBalance > 0 && (
              <p className="mt-1 text-xs text-[var(--studio-muted)]">
                만료 크레딧 {expiredBalance.toLocaleString()}C
              </p>
            )}
            <span className="sr-only">
              사용 가능 잔액 {spendableBalance.toLocaleString()} 크레딧
            </span>
          </div>
          <Button asChild variant="brand" className="min-h-11 px-5">
            <Link href="/pricing">크레딧 충전</Link>
          </Button>
        </div>
      </section>

      {/* 충전·사용 경로(컴플라이언스): 카드 대신 작은 안내 한 줄과 링크 */}
      <p className="mt-3 flex flex-wrap items-center gap-x-3 gap-y-1 break-keep px-1 text-[13px] text-[var(--studio-muted)]">
        <span>충전한 크레딧은 문제마켓 자료 구매에 사용됩니다.</span>
        <Link href="/mypage/payments" className="inline-flex min-h-11 items-center underline underline-offset-4 hover:text-[var(--studio-ink)]">결제 내역</Link>
        <Link href="/terms/refund" className="inline-flex min-h-11 items-center underline underline-offset-4 hover:text-[var(--studio-ink)]">취소/환불정책</Link>
      </p>

      {/* 30번 쿠폰 등록: 회원 입력 스위치가 꺼져 있거나 문구를 못 읽으면 그리지 않는다 */}
      {couponRedeemEnabled && couponContent && (
        <CouponRedeemCard content={couponContent} onRedeemed={() => router.refresh()} />
      )}

      {/* 구매/거래 내역 탭 */}
      <Tabs value={sourceQuery.params.get('tab') === 'transactions' ? 'transactions' : 'sources'} onValueChange={(tab) => sourceQuery.update({ tab })} className="mt-8 gap-0">
        <div className="overflow-x-auto border-b border-[var(--studio-border)]">
          <TabsList variant="line" aria-label="크레딧 내역 메뉴" className="h-14 min-w-max gap-5 px-1">
            <TabsTrigger value="sources" className="min-h-11 px-2 font-bold">
              구매 내역
            </TabsTrigger>
            <TabsTrigger value="transactions" className="min-h-11 px-2 font-bold">
              거래 내역
            </TabsTrigger>
          </TabsList>
        </div>

        {/* 구매건 목록 */}
        <TabsContent value="sources" className="pt-6">
          <p className="mb-5 break-keep text-sm text-[var(--studio-muted)]">
            {creditsGuide || '구매건마다 남은 크레딧과 환불 가능 여부를 볼 수 있습니다.'}
          </p>
          {sources.length === 0 ? (
            <StudioEmptyState
              title="아직 구매 내역이 없습니다"
              description="크레딧을 충전하면 구매건별 잔여 크레딧과 환불 가능 여부를 확인할 수 있습니다."
              action={
                <Link
                  href="/pricing"
                  className="inline-flex min-h-11 items-center rounded-[var(--studio-radius-control)] bg-[var(--studio-primary)] px-5 text-sm font-semibold text-white transition-colors hover:bg-[var(--studio-primary-hover)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
                >
                  충전 상품 보기
                </Link>
              }
            />
          ) : (
            <>
              <HistoryFilterBar
                categoryLabel="구분"
                categoryOptions={sourceCategoryOptions}
                values={{
                  fromDate: sourceFilters.fromDate,
                  toDate: sourceFilters.toDate,
                  category: sourceFilters.sourceCategory,
                }}
                onChange={(next) =>
                  setSourceFilters({
                    fromDate: next.fromDate,
                    toDate: next.toDate,
                    sourceCategory: next.category,
                  })
                }
                resultCount={filteredSources.length}
              />

              {filteredSources.length === 0 ? (
                <div className="rounded-[var(--studio-radius-card)] bg-[var(--studio-background)] p-10 text-center text-sm text-[var(--studio-muted)]">
                  선택한 조건에 해당하는 구매 내역이 없습니다.
                </div>
              ) : (
                <div className="overflow-x-auto rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)]">
                  <table className="w-full min-w-[760px] text-left text-sm">
                    <thead>
                      <tr className="border-b border-[var(--studio-border)] text-xs text-[var(--studio-muted)]">
                        <th scope="col" className="px-4 py-3 font-medium">구매일</th>
                        <th scope="col" className="px-4 py-3 font-medium">사용기한</th>
                        <th scope="col" className="px-4 py-3 font-medium">환불 신청 마감</th>
                        <th scope="col" className="px-4 py-3 font-medium">구분</th>
                        <th scope="col" className="px-4 py-3 text-right font-medium">구매 크레딧</th>
                        <th scope="col" className="px-4 py-3 text-right font-medium">잔여 크레딧</th>
                        <th scope="col" className="px-4 py-3 font-medium">상태</th>
                        <th scope="col" className="px-4 py-3 text-right font-medium">환불</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-[var(--studio-border)]">
                      {pagedSources.map((source) => (
                        <tr key={source.id} className="text-[var(--studio-ink)]">
                          <td className="px-4 py-3">{formatDate(source.purchased_at)}</td>
                          <td className="px-4 py-3">
                            {source.expires_at ? `${formatDateTime(source.expires_at)}까지` : '별도 기한 없음'}
                          </td>
                          <td className="px-4 py-3">
                            {source.refundCheckFailed
                              ? REFUND_CHECK_FAILED_TEXT
                              : source.refundableUntil ? formatMarketRefundLastDay(source.refundableUntil) : '-'}
                          </td>
                          <td className="break-keep px-4 py-3">
                            {getCreditSourceCategoryLabel({
                              status: source.status,
                              plan: source.plan,
                              sourceCategory: source.source_category,
                            }, couponTexts)}
                          </td>
                          <td className="px-4 py-3 text-right">
                            {source.initial_credits.toLocaleString()}
                          </td>
                          <td
                            className={`px-4 py-3 text-right ${
                              source.remaining_credits === 0
                                ? 'text-[var(--studio-muted)]'
                                : 'font-semibold'
                            }`}
                          >
                            {source.remaining_credits.toLocaleString()}
                          </td>
                          <td className="px-4 py-3">{getStatusBadge(source)}</td>
                          <td className="px-4 py-3 text-right">
                            {source.status === 'active' && (
                              <button
                                type="button"
                                disabled={!source.canRefund}
                                title={(source.refundCheckFailed ? REFUND_CHECK_FAILED_TEXT : source.refundBlockedReason) || undefined}
                                onClick={() => setRefundSourceId(source.id)}
                                className={`${refundButtonClassName} break-keep`}
                              >
                                {source.canRefund
                                  ? '환불 신청'
                                  : source.refundCheckFailed ? `환불 가능 여부를 ${REFUND_CHECK_FAILED_TEXT}` : source.refundBlockedReason}
                              </button>
                            )}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </>
          )}
        <StudioListPagination {...sourcePagination} onPageChange={sourceQuery.setPage} onPageSizeChange={sourceQuery.setPageSize} />
        </TabsContent>

        {/* 거래 내역 */}
        <TabsContent value="transactions" className="pt-6">
          <p className="mb-5 break-keep text-sm text-[var(--studio-muted)]">
            크레딧 충전 및 사용 내역입니다.
          </p>
          {transactions.length === 0 ? (
            <StudioEmptyState
              title="아직 거래 내역이 없습니다"
              description="크레딧을 충전하거나 사용하면 이곳에서 내역을 확인할 수 있습니다."
            />
          ) : (
            <>
              <HistoryFilterBar
                categoryLabel="유형"
                categoryOptions={transactionTypeOptions}
                values={{
                  fromDate: transactionFilters.fromDate,
                  toDate: transactionFilters.toDate,
                  category: transactionFilters.transactionType,
                }}
                onChange={(next) =>
                  setTransactionFilters({
                    fromDate: next.fromDate,
                    toDate: next.toDate,
                    transactionType: next.category,
                  })
                }
                resultCount={filteredTransactions.length}
              />

              {filteredTransactions.length === 0 ? (
                <div className="rounded-[var(--studio-radius-card)] bg-[var(--studio-background)] p-10 text-center text-sm text-[var(--studio-muted)]">
                  선택한 조건에 해당하는 거래 내역이 없습니다.
                </div>
              ) : (
                <div className="overflow-x-auto rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)]">
                  <table className="w-full min-w-[640px] text-left text-sm">
                    <thead>
                      <tr className="border-b border-[var(--studio-border)] text-xs text-[var(--studio-muted)]">
                        <th scope="col" className="px-4 py-3 font-medium">일시</th>
                        <th scope="col" className="px-4 py-3 font-medium">유형</th>
                        <th scope="col" className="px-4 py-3 font-medium">내용</th>
                        <th scope="col" className="px-4 py-3 text-right font-medium">변동</th>
                        <th scope="col" className="px-4 py-3 text-right font-medium">잔액</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-[var(--studio-border)]">
                      {pagedTransactions.map((tx) => (
                        <tr key={tx.id} className="text-[var(--studio-ink)]">
                          <td className="whitespace-nowrap px-4 py-3 text-[var(--studio-muted)]">
                            {formatDateTime(tx.created_at)}
                          </td>
                          <td className="px-4 py-3">{getTypeBadge(tx)}</td>
                          <td className="break-keep px-4 py-3">
                            {getCreditTransactionDescription(tx, couponTexts)}
                          </td>
                          <td
                            className={`px-4 py-3 text-right font-semibold ${
                              tx.amount > 0
                                ? 'text-[var(--studio-primary)]'
                                : 'text-[var(--studio-ink)]'
                            }`}
                          >
                            {tx.amount > 0 ? '+' : ''}
                            {tx.amount.toLocaleString()}
                          </td>
                          <td className="px-4 py-3 text-right text-[var(--studio-muted)]">
                            {tx.balance_after.toLocaleString()}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </>
          )}
        <StudioListPagination {...transactionPagination} onPageChange={transactionQuery.setPage} onPageSizeChange={transactionQuery.setPageSize} />
        </TabsContent>
      </Tabs>

      {/* 환불 신청 다이얼로그 */}
      <Dialog
        open={refundSource !== null}
        onOpenChange={(open) => {
          if (!open) setRefundSourceId(null)
        }}
      >
        <StudioDialogPanel showCloseButton={false} className="sm:max-w-md">
          <StudioDialogHeader>
            <StudioDialogTitle>환불 신청</StudioDialogTitle>
            <StudioDialogDescription>
              {refundSource && (
                <>
                  <strong>
                    {getCreditSourceCategoryLabel({
                      status: refundSource.status,
                      plan: refundSource.plan,
                      sourceCategory: refundSource.source_category,
                    }, couponTexts)}
                  </strong>{' '}
                  ({refundSource.initial_credits.toLocaleString()} 크레딧)에 대한 환불을 신청합니다.
                </>
              )}
            </StudioDialogDescription>
          </StudioDialogHeader>

          <div className="break-keep text-sm text-[var(--studio-text)]">
            <p className="font-semibold text-[var(--studio-ink)]">환불 안내</p>
            <ul className="mt-1.5 space-y-1">
              {refundRequestConfirm.length > 0 ? (
                refundRequestConfirm.map((line, index) => <li key={index}>· {line}</li>)
              ) : (
                <>
                  <li>· 환불 신청 후 담당자 확인 절차가 필요합니다.</li>
                  <li>· 확인하는 동안 해당 크레딧은 쓸 수 없습니다.</li>
                  <li>· 자세한 기준은 취소·환불정책을 따릅니다.</li>
                </>
              )}
            </ul>
          </div>

          <div>
            <label
              htmlFor="refund-reason"
              className="mb-2 block text-sm font-medium text-[var(--studio-ink)]"
            >
              환불 사유 (선택)
            </label>
            <textarea
              id="refund-reason"
              rows={3}
              maxLength={500}
              placeholder="환불 사유를 입력해주세요"
              value={refundReason}
              onChange={(event) => setRefundReason(event.target.value)}
              className={`${controlClassName} w-full resize-y py-2`}
            />
          </div>

          <StudioDialogFooter>
            <Button
              type="button"
              variant="brandOutline"
              onClick={() => setRefundSourceId(null)}
              disabled={isSubmitting}
            >
              취소
            </Button>
            <Button type="button" variant="brand" onClick={handleRefundRequest} disabled={isSubmitting}>
              {isSubmitting ? '신청 중…' : '환불 신청'}
            </Button>
          </StudioDialogFooter>
        </StudioDialogPanel>
      </Dialog>

      {/* 환불 요청 접수 알림: 확인을 눌러야 닫힌다(화면 구석 알림 대신) */}
      <StudioAlertDialog
        open={refundDoneMessage !== null}
        onOpenChange={(open) => !open && setRefundDoneMessage(null)}
        title={refundDoneMessage ?? ''}
        onConfirm={() => setRefundDoneMessage(null)}
      />
    </div>
  )
}
