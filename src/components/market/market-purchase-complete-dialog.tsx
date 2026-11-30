'use client'

import { useRef } from 'react'
import Link from 'next/link'
import { Button } from '@/components/ui/button'
import { Dialog } from '@/components/ui/dialog'
import {
  StudioDialogDescription,
  StudioDialogFooter,
  StudioDialogHeader,
  StudioDialogPanel,
  StudioDialogTitle,
} from '@/components/design-system/studio-dialog'
import { formatMarketDownloadLastDay } from '@/lib/market-download-period'
import { MARKET_DOWNLOAD_PERIOD_LABELS, pickMarketPurchaseCompleteDeadlines } from '@/lib/market-download-period-view'
import { fillMarketDownloadDate, type MarketPurchaseExtraTexts } from '@/lib/market-purchase-policy'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'

export interface MarketPurchaseCompleteOrder {
  orderId: string
  itemTitle: string
  optionTitle: string | null
  categoryName: string | null
  chargedCredits: number
  workspaceSubject: string
  // 28번(8-2 ⑤): 서버가 주문 행에서 읽어 붙인 날짜(받을 수 있는 마지막 기한·환불 신청 마감). 읽지 못했으면 키가 없고, 기한 없는 주문은 downloadExpiresAt 이 null.
  downloadExpiresAt?: string | null
  refundDeadline?: string | null
}

export interface MarketPurchaseCompleteResult {
  orders: MarketPurchaseCompleteOrder[]
  totalCredits: number
  // 헤더 credit-balance-updated와 같은 표시용 잔액. 응답에 없으면 null이고 줄을 생략한다.
  balance: number | null
  alreadyCompleted: boolean
}

interface MarketPurchaseCompleteDialogProps {
  result: MarketPurchaseCompleteResult | null
  libraryHref: string
  // 28번: 다운로드 기간 안내 문구(DB — purchaseCompleteDialogNotice 와 받기 전 날짜 문장). 읽지 못했으면 null(날짜만 줄 이름과 함께 보인다).
  periodTexts?: Pick<MarketPurchaseExtraTexts, 'purchaseCompleteDialogNotice' | 'libraryHoldDeadlineNotice'> | null
  onClose: () => void
}

function formatCredits(value: number) {
  return value.toLocaleString('ko-KR')
}

// 구매한 자료가 한 과목뿐이면 그 과목 보관함으로, 섞였거나 없으면 보관함 기본(최근 구매 과목)으로 보낸다.
export function resolveMarketLibraryHref(subjects: string[]) {
  const unique = new Set(subjects)
  if (unique.size !== 1) {
    return '/library'
  }
  const [subject] = unique
  return subject === 'korean' || subject === 'english' ? `/library?subject=${subject}` : '/library'
}

// 장바구니·상품 상세 공통 구매 완료 표시부. 요청·상태는 각 소비처가 소유한다.
export function MarketPurchaseCompleteDialog({ result, libraryHref, periodTexts = null, onClose }: MarketPurchaseCompleteDialogProps) {
  const closeButtonRef = useRef<HTMLButtonElement>(null)
  // 28번: 방금 산 주문에 다운로드 기한이 있을 때만 기간 안내를 보인다(기한 없는 주문뿐이면 지금 모습 그대로).
  const deadlines = result ? pickMarketPurchaseCompleteDeadlines(result.orders) : null

  return (
    <Dialog open={result !== null} onOpenChange={(open) => !open && onClose()}>
      <StudioDialogPanel
        showCloseButton={false}
        className="sm:max-w-md"
        // 확정 버튼을 누른 Enter가 곧바로 보관함 링크를 열지 않도록 닫기 버튼에 먼저 포커스한다.
        onOpenAutoFocus={(event) => {
          event.preventDefault()
          closeButtonRef.current?.focus()
        }}
      >
        <StudioDialogHeader>
          <StudioDialogTitle>구매 완료</StudioDialogTitle>
          <StudioDialogDescription>
            {result?.alreadyCompleted
              ? '이미 처리된 구매입니다. 같은 요청이 중복으로 차감되지는 않았습니다.'
              : `${result?.orders.length ?? 0}건 구매가 완료되었습니다.`}
          </StudioDialogDescription>
        </StudioDialogHeader>

        {result ? (
          <div className="min-w-0 space-y-4">
            <ul className="max-h-60 divide-y divide-[var(--studio-border)] overflow-y-auto rounded-[var(--studio-radius-control)] border border-[var(--studio-border)]">
              {result.orders.map((order) => {
                const detail = [order.optionTitle, order.categoryName].filter(Boolean).join(' · ')
                return (
                  <li key={order.orderId} className="flex min-h-11 items-start justify-between gap-3 px-3 py-2 text-sm">
                    <div className="min-w-0">
                      <p className="break-keep font-semibold text-[var(--studio-ink)]">{order.itemTitle}</p>
                      {detail ? <p className="break-keep text-xs text-[var(--studio-muted)]">{detail}</p> : null}
                    </div>
                    <p className="shrink-0 font-bold text-[var(--studio-ink)]">{formatCredits(order.chargedCredits)}</p>
                  </li>
                )
              })}
            </ul>

            <dl className="space-y-2 text-sm">
              <div className="flex items-center justify-between gap-4">
                <dt className="text-[var(--studio-muted)]">사용 크레딧</dt>
                <dd className="font-bold text-[var(--studio-ink)]">{formatCredits(result.totalCredits)} 크레딧</dd>
              </div>
              {result.balance !== null ? (
                <div className="flex items-center justify-between gap-4 border-t border-dashed border-[var(--studio-border)] pt-2">
                  <dt className="font-semibold text-[var(--studio-ink)]">남은 크레딧</dt>
                  <dd className="font-bold text-[var(--studio-ink)]">{formatCredits(result.balance)} 크레딧</dd>
                </div>
              ) : null}
            </dl>

            {/* 28번(8-2 ⑤): '자료 보관함에서 받기' 버튼 바로 위 강조 상자 — 안내 문장(DB)과 주문의 두 날짜. 문장이 비면 날짜만 보인다. */}
            {deadlines ? (
              <div className="space-y-1.5 rounded-[var(--studio-radius-control)] bg-[var(--studio-primary-soft)] px-3 py-3 text-sm leading-6">
                {periodTexts?.purchaseCompleteDialogNotice ? (
                  <p className="break-keep text-[var(--studio-text)]">{periodTexts.purchaseCompleteDialogNotice}</p>
                ) : null}
                <p className="break-keep font-semibold text-[var(--studio-ink)]">
                  {periodTexts?.libraryHoldDeadlineNotice
                    ? fillMarketDownloadDate(periodTexts.libraryHoldDeadlineNotice, formatMarketDownloadLastDay(deadlines.downloadExpiresAt))
                    : `${MARKET_DOWNLOAD_PERIOD_LABELS.rowName} ${formatMarketRefundLastDay(deadlines.downloadExpiresAt)}`}
                </p>
                {deadlines.refundDeadline ? (
                  <p className="font-semibold text-[var(--studio-ink)]">환불 신청 {formatMarketRefundLastDay(deadlines.refundDeadline)}</p>
                ) : null}
              </div>
            ) : null}
          </div>
        ) : null}

        {/* 모바일에서도 시각 순서를 DOM·Tab 순서(닫기 → 보관함)와 맞춘다(공통 틀이 flex-col). */}
        <StudioDialogFooter>
          <Button ref={closeButtonRef} type="button" variant="brandOutline" onClick={onClose}>
            계속 둘러보기
          </Button>
          <Button asChild variant="brand">
            <Link href={libraryHref}>자료 보관함에서 받기</Link>
          </Button>
        </StudioDialogFooter>
      </StudioDialogPanel>
    </Dialog>
  )
}
