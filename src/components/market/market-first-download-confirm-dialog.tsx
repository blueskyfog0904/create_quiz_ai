'use client'

import { useState, type MouseEvent } from 'react'
import { useRouter } from 'next/navigation'
import { Button } from '@/components/ui/button'
import { Dialog } from '@/components/ui/dialog'
import {
  StudioDialogDescription,
  StudioDialogFooter,
  StudioDialogHeader,
  StudioDialogPanel,
  StudioDialogTitle,
} from '@/components/design-system/studio-dialog'
import { formatMarketDownloadLastDay, marketFirstDownloadDeadline, needsFirstDownloadConfirm } from '@/lib/market-download-period'
import { MARKET_DOWNLOAD_PERIOD_LABELS } from '@/lib/market-download-period-view'
import { fillMarketDownloadDate, type MarketPurchaseExtraTexts } from '@/lib/market-purchase-policy'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'

// 28번(계획 8-2 ⑭, Q21 추천안): 처음 받기 확인 창. 자료 보관함과 상품 상세가 같이 쓴다.
// 받기가 붙을 주문이 기간이 있는 주문이고 아직 처음 받기 전일 때만 한 번 묻는다(needsFirstDownloadConfirm).
// 받기 한 번으로 그 주문의 다운로드 기간이 시작되고 단순 변심 환불 대상에서 빠지기 때문이다. 글은 DB 값이다.
// [받기]는 지금과 같은 주소로 이동한다(처음 받은 시각을 찍는 일은 DB 가 한다).

export type MarketFirstDownloadConfirmTexts = Pick<MarketPurchaseExtraTexts, 'firstDownloadConfirmNotice' | 'firstDownloadDeadlineNotice'>

export interface MarketFirstDownloadTarget {
  href: string
  // 받기 버튼 이름(어느 파일의 확인인지 창에 보인다)
  label: string
  // 받는 순간 찍힐 기한(그 주문에 고정된 받은 뒤 일수로 계산 — 창을 연 때의 시각 기준)
  deadline: string
}

interface MarketFirstDownloadConfirmDialogProps {
  target: MarketFirstDownloadTarget | null
  texts: MarketFirstDownloadConfirmTexts | null
  onClose: () => void
  // [받기]를 눌렀을 때(이동은 링크가 한다)
  onDownload: () => void
}

export function MarketFirstDownloadConfirmDialog({ target, texts, onClose, onDownload }: MarketFirstDownloadConfirmDialogProps) {
  return (
    <Dialog open={target !== null} onOpenChange={(open) => !open && onClose()}>
      <StudioDialogPanel showCloseButton={false} className="sm:max-w-md">
        <StudioDialogHeader>
          <StudioDialogTitle>다운로드 전 확인</StudioDialogTitle>
          <StudioDialogDescription>{target?.label}</StudioDialogDescription>
        </StudioDialogHeader>

        {target ? (
          <div className="min-w-0 space-y-3 text-sm leading-6">
            {/* 안내 글이 비면 날짜 줄만 보인다(계획 8-1 실패 범위 표). */}
            {texts?.firstDownloadConfirmNotice ? (
              <p className="break-keep text-[var(--studio-text)]">{texts.firstDownloadConfirmNotice}</p>
            ) : null}
            <p className="break-keep rounded-[var(--studio-radius-control)] bg-[var(--studio-primary-soft)] px-3 py-2 font-semibold text-[var(--studio-ink)]">
              {texts?.firstDownloadDeadlineNotice
                ? fillMarketDownloadDate(texts.firstDownloadDeadlineNotice, formatMarketDownloadLastDay(target.deadline))
                : `${MARKET_DOWNLOAD_PERIOD_LABELS.rowName} ${formatMarketRefundLastDay(target.deadline)}`}
            </p>
          </div>
        ) : null}

        <StudioDialogFooter>
          <Button type="button" variant="brandOutline" onClick={onClose}>
            취소
          </Button>
          <Button asChild variant="brand">
            <a
              href={target?.href}
              onClick={(event) => {
                // 창을 닫으면(onClose → target 비움) 이 링크의 href 가 사라지고, React 가 브라우저의 링크 이동보다 먼저 다시 그려
                // 이동이 취소된다(2026-12-05 운영: 처음 받는 자료의 [받기]가 아무 반응 없음 — 다운로드 요청이 서버에 오지 않음).
                // 그래서 주소를 먼저 잡아 두고 기본 이동을 막은 뒤 직접 이동한다.
                const href = target?.href
                event.preventDefault()
                onDownload()
                onClose()
                if (href) window.location.assign(href)
              }}
            >
              받기
            </a>
          </Button>
        </StudioDialogFooter>
      </StudioDialogPanel>
    </Dialog>
  )
}

// 받기 링크의 onClick 에서 confirmIfFirst 를 부르고, 화면 어딘가에 dialog 를 그린다.
export function useMarketFirstDownloadConfirm(texts: MarketFirstDownloadConfirmTexts | null) {
  const router = useRouter()
  const [target, setTarget] = useState<MarketFirstDownloadTarget | null>(null)

  // 처음 받기 확인이 필요한 파일이면 이동을 멈추고 확인 창을 연다(true). 아니면 아무것도 하지 않는다(false) — 지금처럼 바로 받는다.
  const confirmIfFirst = (
    event: MouseEvent,
    file: Parameters<typeof needsFirstDownloadConfirm>[0],
    link: { href: string; label: string }
  ) => {
    if (!needsFirstDownloadConfirm(file)) return false
    event.preventDefault()
    setTarget({ ...link, deadline: marketFirstDownloadDeadline(file.downloadAfterDays as number).toISOString() })
    return true
  }

  const dialog = (
    <MarketFirstDownloadConfirmDialog
      target={target}
      texts={texts}
      onClose={() => setTarget(null)}
      // 받기 요청이 다운로드 기록을 남긴 뒤 화면을 다시 읽어 '받은 뒤' 상태로 바꾼다(같은 주문을 다시 묻지 않는다).
      // 네트워크가 느린 경우를 대비해 한 번 더 읽는다(자료 보관함의 받기 뒤 새로고침과 같은 간격).
      onDownload={() => {
        window.setTimeout(() => router.refresh(), 1500)
        window.setTimeout(() => router.refresh(), 4000)
      }}
    />
  )

  return { confirmIfFirst, dialog }
}
