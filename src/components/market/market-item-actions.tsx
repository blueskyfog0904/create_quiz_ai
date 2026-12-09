'use client'

import { useEffect, useEffectEvent, useId, useMemo, useRef, useState } from 'react'
import type { ReactNode } from 'react'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { Check, Eye, FileArchive, FileCheck2, FileStack, FileText, ShoppingCart } from 'lucide-react'
import { FileTypeDocIcon } from '@/components/market/file-type-doc-icon'
import { toast } from 'sonner'
import { memberSuspensionToastOptions, readMemberSuspensionNotice } from '@/lib/member-suspension-client'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Checkbox } from '@/components/ui/checkbox'
import { Dialog } from '@/components/ui/dialog'
import {
  StudioDialogDescription,
  StudioDialogFooter,
  StudioDialogHeader,
  StudioDialogPanel,
  StudioDialogTitle,
} from '@/components/design-system/studio-dialog'
import { dispatchMarketCartUpdated } from '@/components/market/market-cart-indicator'
import { useLoginRedirect } from '@/hooks/use-login-redirect'
import { saveMarketCartIntent, takeMarketCartIntent } from '@/lib/market-cart-intent'
import { getBundleSavings, isPdfInclusiveHwp } from '@/lib/market-bundle-savings'
import { getMarketDownloadButtonLabels } from '@/lib/market-download-label'
import type { MarketBundlePublicSummary, MarketSubproductDownloadFile, MarketSubproductPublicSummary } from '@/lib/market-items-server'
import type { WorkspaceSubject } from '@/lib/workspace-subject'
import MarketSamplePreviewDialog from './market-sample-preview-dialog'
import type { MarketPurchasePolicyView } from '@/lib/market-purchase-policy'
import { findConflictingSelection, type MarketSelectionLine } from '@/lib/market-selection-conflict'
import { resolveBundleTitle, type MarketItemDetailDisplay } from '@/lib/market-item-options'
import { MarketSampleRow } from './market-sample-row'
import { buildMarketDownloadPeriodLines, isMarketDownloadFileBlocked } from '@/lib/market-download-period-view'
import { MarketDownloadExpiredBadge, MarketDownloadPeriodLines } from './market-download-period-lines'
import { useMarketFirstDownloadConfirm } from './market-first-download-confirm-dialog'

interface MarketItemActionsProps {
  itemId: string
  hasSamplePages: boolean
  hasLegacySample: boolean
  isLoggedIn: boolean
  ownsPdf: boolean
  ownsHwp: boolean
  ownsZip: boolean
  pdfPrice: number
  hwpPrice: number
  zipPrice: number
  samplePageCount: number
  workspaceSubject: WorkspaceSubject
  subproducts?: MarketSubproductPublicSummary[]
  bundleOption?: MarketBundlePublicSummary | null
  downloadFiles?: MarketSubproductDownloadFile[]
  // 구매 고지(DB 문구). 상세 아래 안내 줄(purchaseCompleteNotice)과 28번의 다운로드 기간 문구(보유 자료의 날짜 줄·처음 받기 확인 창)를 쓴다.
  // 읽지 못했으면 null — 안내 줄을 숨기고 날짜는 줄 이름과 함께만 보인다.
  // 11번: 자료 구매는 장바구니로만 한다(상세 바로 구매·확인창 없음).
  purchasePolicy: MarketPurchasePolicyView | null
  // 19번: 상세 안내 문구(샘플 줄·HWP+PDF 기본 안내·전체구매 기본 제목, DB). 읽지 못했으면 null —
  // 샘플 줄 전체와 HWP+PDF 기본 안내를 숨기고, 담기·가격·전체구매 선택은 그대로 둔다.
  display: MarketItemDetailDisplay | null
  // 전체구매 표시명과 설정이 함께 없을 때 제목 자리에 쓰는 상품 제목(체크박스 이름이 비지 않게)
  itemTitle: string
  // 32번 10-4: 회원권이 유효하고 이 상품이 대상일 때만 준다(서버가 DB 상태로 정함). 있으면 체크박스·가격·전체구매·장바구니 대신
  // 파일별 [회원권으로 받기]. 없으면(null) 지금 화면 그대로.
  pass?: MarketItemPassDownloads | null
}

export interface MarketItemPassDownloads {
  // 버튼 글(DB itemDetail.passDownloadLabel). 없으면 파일 이름표만.
  downloadLabel: string | null
  // 개별 구매로 받는 파일 옆 한 줄(DB itemDetail.ownedFileNotice)
  ownedFileNotice: string | null
  // 회원권 대상 파일(listMarketPassDownloadFilesForItem)
  files: MarketSubproductDownloadFile[]
}

type OptionState = 'instant' | 'owned' | 'included' | 'available' | 'unavailable'
type MarketOptionIconKind = 'sample' | 'bundle' | 'pdf' | 'hwp' | 'zip' | 'default'

interface PurchaseNotice {
  label: string
  text: string
}

// 선택 가능한 구매 옵션. key = `${targetKind}:${targetId}` (409 응답의 targetKind·targetId와 대조한다)
interface PurchaseOption {
  key: string
  targetKind: 'subproduct' | 'bundle'
  targetId: string
  title: string
  priceCredits: number
  categorySlug: string | null
  // 'PDF 파일이 하나라도 있음'(장바구니 뷰의 evaluate_market_targets 값과 같은 뜻). 공용 충돌 판정이 categorySlug 와 함께 본다.
  includesPdf: boolean
  partiallyOwned: boolean
  unavailableReason: string | null
}

interface CartAddHandlers {
  onUnauthorized: () => void
  // 담기 요청이 전부 실패했을 때의 안내(선택 담기는 toast, 로그인 복귀 담기는 안내 Dialog)
  onFailure: (message: string) => void
  // 로그인 복귀 담기에서 담을 수 없어 제외한 대상 수. 성공 문구 끝에 알린다.
  excludedCount?: number
}

const MARKET_ACTION_BUTTON_CLASS = 'h-11 w-full justify-center gap-2 rounded-xl px-5 font-semibold focus-visible:ring-indigo-300 sm:w-44'
const MARKET_OUTLINE_BUTTON_CLASS = `${MARKET_ACTION_BUTTON_CLASS} border border-indigo-500 bg-white text-indigo-600 hover:bg-indigo-50 active:border-indigo-800 active:text-indigo-800`
const MARKET_DISABLED_BUTTON_CLASS = `${MARKET_ACTION_BUTTON_CLASS} bg-slate-200 text-slate-400 hover:bg-slate-200`
const MARKET_OPTION_ICON_CLASS = 'flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-indigo-50 text-indigo-600'
const MARKET_BADGE_FREE_CLASS = 'rounded-full border border-[#E0E7FF] bg-[#F8FAFF] px-3 py-1 text-xs font-medium text-[#4F46E5] hover:bg-[#F8FAFF]'
const MARKET_BADGE_AVAILABLE_CLASS = 'rounded-full border border-[#E4E7EB] bg-[#F4F6F9] px-3 py-1 text-xs font-medium text-[#475569] hover:bg-[#F4F6F9]'
const MARKET_BADGE_OWNED_CLASS = 'rounded-full border border-[#D1FAE5] bg-[#ECFDF5] px-3 py-1 text-xs font-medium text-[#065F46] hover:bg-[#ECFDF5]'
const MARKET_BADGE_INCLUDED_CLASS = 'rounded-full border border-emerald-200 bg-emerald-50 px-3 py-1 text-xs font-medium text-emerald-700 hover:bg-emerald-50'
// 자료 보관함 다운로드 버튼과 동일한 디자인 (흰 배경·회색 테두리·파일타입 색상 아이콘)
const MARKET_DOWNLOAD_BUTTON_CLASS = 'h-9 min-w-36 w-full justify-center gap-1.5 rounded-md border border-[var(--studio-control-border,#7f8499)] bg-white px-3 text-sm font-medium text-[var(--studio-ink,#1c1f2e)] hover:bg-white hover:border-[var(--studio-primary-border,#c9befa)] hover:text-[var(--studio-primary,#6950e5)] active:bg-slate-50 focus-visible:ring-[var(--studio-focus-ring,#8b76ec)] sm:w-auto'
// 구매 영역 A안(딥 잉크) — Studio 토큰과 color-mix만 쓴다(docs/purchase-section-redesign-plan.md 5절).
const INK_BLOCK_SUBTLE_TEXT_CLASS = 'text-[color-mix(in_srgb,var(--studio-surface)_72%,transparent)]'
// 잉크 블록 제목 옆 패키지 체크박스: 미체크·체크 모두 흰 바탕+흰 테두리(눈에 띄게), 체크 시 잉크 체크, 흰 포커스 링(14절)
const INK_BLOCK_CHECKBOX_CLASS = 'border-[var(--studio-surface)] bg-[var(--studio-surface)] text-[var(--studio-ink)] data-[state=checked]:border-[var(--studio-surface)] data-[state=checked]:bg-[var(--studio-surface)] data-[state=checked]:text-[var(--studio-ink)] focus-visible:border-[var(--studio-surface)] focus-visible:ring-2 focus-visible:ring-[var(--studio-surface)] focus-visible:ring-offset-2 focus-visible:ring-offset-[var(--studio-ink)]'
const INK_BLOCK_DIVIDER_CLASS = 'border-[color-mix(in_srgb,var(--studio-surface)_14%,transparent)] divide-[color-mix(in_srgb,var(--studio-surface)_14%,transparent)]'
const UNPRICED_REASON = '가격이 정해지지 않아 선택할 수 없습니다.'
const NO_FILES_REASON = '파일 준비 중이라 선택할 수 없습니다.'
const BUNDLE_SELECTED_REASON = '전체 패키지에 포함되어 함께 선택할 수 없습니다. 개별 구매는 전체 패키지 선택을 해제하세요.'
const SUBPRODUCT_SELECTED_REASON = '개별 자료를 선택한 상태에서는 전체 패키지를 함께 선택할 수 없습니다.'
const PDF_HWP_CONFLICT_REASON = '문제(HWP)에 PDF가 포함되어 있어 함께 선택할 수 없습니다.'

function buildDownloadUrl(itemId: string, assetKind: 'pdf' | 'hwp' | 'zip') {
  return `/api/market/items/${itemId}/download?assetKind=${assetKind}`
}

function buildV2DownloadUrl(itemId: string, fileId: string) {
  return `/api/market/items/${itemId}/download?fileId=${fileId}`
}

function formatCredits(value: number) {
  return value.toLocaleString('ko-KR')
}

function getSubproductIconKind(subproduct: MarketSubproductPublicSummary): MarketOptionIconKind {
  const tokens = subproduct.fileTypes
    .flatMap((fileType) => [fileType.code, fileType.label, fileType.extension])
    .join(' ')
    .toLowerCase()

  if (tokens.includes('zip')) return 'zip'
  if (tokens.includes('hwp')) return 'hwp'
  if (tokens.includes('pdf')) return 'pdf'
  return 'default'
}

function hasHwpAndPdf(subproduct: MarketSubproductPublicSummary) {
  const codes = new Set(subproduct.fileTypes.map((fileType) => fileType.code.toLowerCase()))
  return codes.has('hwp') && codes.has('pdf')
}

// 서브상품 안내 문구가 있으면 그것을, 없고 HWP+PDF 구성이면 설정의 기본 안내(19번, DB)를 쓴다. 설정을 읽지 못했으면 기본 안내는 숨긴다.
function resolveSubproductPurchaseNotice(subproduct: MarketSubproductPublicSummary, display: MarketItemDetailDisplay | null): PurchaseNotice | null {
  const customText = subproduct.purchaseNoticeText?.trim()

  if (customText) {
    return {
      label: subproduct.purchaseNoticeLabel?.trim() || display?.hwpPdfNoticeLabel || '',
      text: customText,
    }
  }

  if (hasHwpAndPdf(subproduct) && display) {
    return { label: display.hwpPdfNoticeLabel, text: display.hwpPdfNoticeText }
  }

  return null
}

function MarketOptionIcon({ kind }: { kind: MarketOptionIconKind }) {
  if (kind === 'sample') {
    return (
      <div className={MARKET_OPTION_ICON_CLASS}>
        <span className="relative flex h-6 w-6 items-center justify-center">
          <FileText className="h-6 w-6" />
          <Eye className="absolute -bottom-1 -right-1 h-4 w-4 rounded-full bg-white p-[2px] text-indigo-600" />
        </span>
      </div>
    )
  }

  const icon = kind === 'bundle'
    ? <FileStack className="h-6 w-6" />
    : kind === 'zip'
      ? <FileArchive className="h-6 w-6" />
      : kind === 'hwp'
        ? <FileCheck2 className="h-6 w-6" />
        : <FileText className="h-6 w-6" />

  return <div className={MARKET_OPTION_ICON_CLASS}>{icon}</div>
}

// 문제(PDF)가 함께 있으면 문제(HWP)에 포함된 PDF 형식은 숨긴다(다운로드 dedupe 규칙과 동일).
function getVisibleFileTypeLabels(subproduct: MarketSubproductPublicSummary, siblings: MarketSubproductPublicSummary[]) {
  let fileTypes = subproduct.fileTypes
  if (subproduct.categorySlug === 'question_hwp') {
    const hasQuestionPdfPdf = siblings.some((sibling) => (
      sibling.categorySlug === 'question_pdf'
      && sibling.fileTypes.some((fileType) => fileType.code.toLowerCase() === 'pdf')
    ))
    if (hasQuestionPdfPdf) {
      fileTypes = fileTypes.filter((fileType) => fileType.code.toLowerCase() !== 'pdf')
    }
  }
  return fileTypes.map((fileType) => fileType.label)
}

function OptionStateBadge({ state }: { state: OptionState }) {
  if (state === 'instant') {
    return <Badge variant="secondary" className={MARKET_BADGE_FREE_CLASS}>무료</Badge>
  }

  if (state === 'owned') {
    return <Badge variant="secondary" className={MARKET_BADGE_OWNED_CLASS}>구매 완료</Badge>
  }

  if (state === 'included') {
    return <Badge variant="secondary" className={MARKET_BADGE_INCLUDED_CLASS}>패키지 포함</Badge>
  }

  if (state === 'unavailable') {
    return <Badge variant="outline" className="text-slate-400">미제공</Badge>
  }

  return <Badge variant="secondary" className={MARKET_BADGE_AVAILABLE_CLASS}>미구매</Badge>
}

function FileOptionRow({
  title,
  description,
  priceLabel,
  priceCaption = '이용가',
  state,
  icon,
  actionLabel,
  actionIcon,
  href,
  disabled,
  buttonClassName,
  badgeSlot,
  meta,
  notice,
  actionSlot,
  selectSlot,
  showDefaultAction = true,
  className,
  onAction,
  onIntent,
}: {
  title: string
  description: string
  priceLabel?: string
  priceCaption?: string
  state: OptionState
  icon: ReactNode
  actionLabel: string
  actionIcon?: ReactNode
  href?: string
  disabled?: boolean
  buttonClassName?: string
  badgeSlot?: ReactNode
  meta?: ReactNode
  notice?: PurchaseNotice | null
  actionSlot?: ReactNode
  // 카드 맨 위 첫 줄(좌상단)에 두는 선택 컨트롤
  selectSlot?: ReactNode
  // 비보유(선택형) 행은 false로 두어 actionSlot이 비어도 기본 Button을 만들지 않는다
  showDefaultAction?: boolean
  className?: string
  onAction?: () => void
  onIntent?: () => void
}) {
  const resolvedButtonClassName = buttonClassName ?? (state === 'unavailable' ? MARKET_DISABLED_BUTTON_CLASS : MARKET_OUTLINE_BUTTON_CLASS)
  const rowClassName = [
    'rounded-2xl border bg-white p-4 shadow-sm',
    className,
  ].filter(Boolean).join(' ')
  const footerClassName = [
    'mt-4 flex flex-col gap-3 sm:flex-row sm:items-end',
    priceLabel ? 'sm:justify-between' : 'sm:justify-end',
  ].join(' ')

  return (
    <div className={rowClassName}>
      {selectSlot ? <div className="mb-2">{selectSlot}</div> : null}
      <div className="flex items-start justify-between gap-3">
        <div className="flex min-w-0 gap-3">
          {icon}
          <div className="min-w-0">
            <p className="font-semibold text-slate-950">{title}</p>
            <p className="mt-1 text-xs leading-5 text-slate-500">{description}</p>
            {meta ? <div className="mt-2">{meta}</div> : null}
            {notice ? (
              <div className="mt-3 rounded-xl border border-indigo-100 bg-indigo-50/70 px-3 py-2 text-xs leading-5 text-slate-600">
                <span className="mr-2 inline-flex rounded-full bg-white px-2 py-0.5 font-semibold text-indigo-700">{notice.label}</span>
                <span>{notice.text}</span>
              </div>
            ) : null}
          </div>
        </div>
        {badgeSlot ?? <OptionStateBadge state={state} />}
      </div>
      <div className={footerClassName}>
        {priceLabel ? (
          <div>
            <p className="text-xs text-slate-500">{priceCaption}</p>
            <p className="mt-1 text-lg font-bold text-slate-950">{priceLabel}</p>
          </div>
        ) : null}
        {actionSlot ?? (!showDefaultAction ? null : href ? (
          <Button asChild className={resolvedButtonClassName} disabled={disabled}>
            <a href={href} aria-label={`${title} ${actionLabel}`}>
              {actionIcon}
              {actionLabel}
            </a>
          </Button>
        ) : (
          <Button
            className={resolvedButtonClassName}
            disabled={disabled}
            onClick={onAction}
            onFocus={onIntent}
            onMouseEnter={onIntent}
            onTouchStart={onIntent}
            aria-label={`${title} ${actionLabel}`}
          >
            {actionIcon}
            {actionLabel}
          </Button>
        ))}
      </div>
    </div>
  )
}

export default function MarketItemActions({
  itemId,
  hasSamplePages,
  hasLegacySample,
  isLoggedIn,
  ownsPdf,
  ownsHwp,
  ownsZip,
  pdfPrice,
  hwpPrice,
  zipPrice,
  samplePageCount,
  workspaceSubject,
  subproducts = [],
  bundleOption = null,
  downloadFiles = [],
  purchasePolicy,
  display,
  itemTitle,
  pass = null,
}: MarketItemActionsProps) {
  const { redirectToLogin } = useLoginRedirect()
  const searchParams = useSearchParams()
  // 28번(8-2 ⑭): 처음 받기 확인 창(자료 보관함과 같은 부품). 문구는 DB 값이다.
  const firstDownload = useMarketFirstDownloadConfirm(purchasePolicy?.downloadPeriodTexts ?? null)
  // 방금 완료된 로그인의 증거. LoginCompleteDialog가 닫히면서 이 쿼리를 지운다.
  const isLoginCompletePending = searchParams.get('login') === 'success'
  const cartIntentConsumed = useRef(false)
  const selectionIdPrefix = useId()
  // 선택 순서를 유지한다(장바구니 담기 순서). 새로고침으로 사라지거나 선택 불가가 된 옵션은 purchaseOptions 대조로 걸러진다.
  const [selectedKeys, setSelectedKeys] = useState<string[]>([])
  const [isAddingToCart, setIsAddingToCart] = useState(false)
  // 담기 결과 Dialog. 'notice'는 로그인 복귀 담기의 실패·제외 안내다(로그인 완료 모달 뒤라 toast는 묻힌다).
  const [cartResult, setCartResult] = useState<{ kind: 'added' | 'notice'; message: string } | null>(null)
  // 비로그인 0건에서 [로그인 후 담기]를 누른 경우의 인라인 안내
  const [emptyNotice, setEmptyNotice] = useState(false)
  const [isSamplePreviewOpen, setIsSamplePreviewOpen] = useState(false)
  const [samplePreviewPrefetchKey, setSamplePreviewPrefetchKey] = useState(0)
  const viewTracked = useRef(false)

  const viewSessionKey = useMemo(() => `market-item:${itemId}`, [itemId])

  useEffect(() => {
    if (viewTracked.current) {
      return
    }

    viewTracked.current = true

    fetch(`/api/market/items/${itemId}/view`, {
      method: 'POST',
      headers: {
        'x-market-session-key': viewSessionKey,
      },
    }).catch(() => undefined)
  }, [itemId, viewSessionKey])

  // 문제(HWP) 서브상품(PDF 포함)을 단건 소유한 경우, 이미 포함된 문제(PDF) 카드는 숨긴다.
  // ownedScope 는 번들 소유 시 'item' 이므로 번들 소유자는 숨김 대상이 아니다.
  const hasOwnedPdfInclusiveHwp = subproducts.some((sibling) => (
    isPdfInclusiveHwp(sibling) && sibling.ownedScope === 'subproduct'
  ))
  // R6: 개별 자료를 이미 보유한 채 전체 패키지를 사면 정가 구매다(장바구니 결제 칸이 확인을 받는다).
  const isPartiallyOwnedBundle = subproducts.some((subproduct) => subproduct.ownedScope === 'subproduct')

  // 19번(2026-11-20 대표 결정): 전체구매 제목은 관리자 표시명, 비면 설정의 기본 제목. 둘 다 없으면 상품 제목(이름 없는 체크박스 방지).
  const bundleTitle = resolveBundleTitle(bundleOption?.label, display) ?? itemTitle

  // 표시·expectedCredits 비교용 가격. 차감액은 RPC가 다시 계산하고, 다르면 409로 알린다.
  const purchaseOptions: PurchaseOption[] = []
  if (bundleOption && !bundleOption.owned) {
    purchaseOptions.push({
      key: `bundle:${bundleOption.id}`,
      targetKind: 'bundle',
      targetId: bundleOption.id,
      title: bundleTitle,
      priceCredits: bundleOption.priceCredits,
      categorySlug: null,
      includesPdf: false,
      partiallyOwned: isPartiallyOwnedBundle,
      unavailableReason: bundleOption.priceCredits <= 0
        ? UNPRICED_REASON
        : subproducts.every((subproduct) => subproduct.fileCount === 0) ? NO_FILES_REASON : null,
    })
  }
  if (!bundleOption?.owned) {
    for (const subproduct of subproducts) {
      if (subproduct.owned || (subproduct.categorySlug === 'question_pdf' && hasOwnedPdfInclusiveHwp)) {
        continue
      }
      const priceCredits = subproduct.upgradePriceCredits ?? subproduct.priceCredits
      purchaseOptions.push({
        key: `subproduct:${subproduct.id}`,
        targetKind: 'subproduct',
        targetId: subproduct.id,
        title: subproduct.title,
        priceCredits,
        categorySlug: subproduct.categorySlug,
        includesPdf: subproduct.fileTypes.some((fileType) => fileType.code.toLowerCase() === 'pdf'),
        partiallyOwned: false,
        unavailableReason: priceCredits <= 0
          ? UNPRICED_REASON
          : subproduct.fileCount === 0 ? NO_FILES_REASON : null,
      })
    }
  }
  const optionByKey = new Map(purchaseOptions.map((option) => [option.key, option]))

  // 옵션 목록이 바뀌면(새로고침 등) 선택할 수 없게 된 key를 버린다. 나중에 다시 선택 가능해져도 자동 재선택되지 않는다.
  const selectableKeys = purchaseOptions.filter((option) => option.unavailableReason === null).map((option) => option.key)
  const selectableKeySignature = selectableKeys.join('|')
  const [prunedKeySignature, setPrunedKeySignature] = useState(selectableKeySignature)
  if (prunedKeySignature !== selectableKeySignature) {
    setPrunedKeySignature(selectableKeySignature)
    setSelectedKeys((current) => current.filter((key) => selectableKeys.includes(key)))
  }
  const selectedOptions = selectedKeys.flatMap((key) => {
    const option = optionByKey.get(key)
    return option && option.unavailableReason === null ? [option] : []
  })
  const selectedKeySet = new Set(selectedOptions.map((option) => option.key))
  const selectedTotal = selectedOptions.reduce((total, option) => total + option.priceCredits, 0)
  const hasSelectableOption = purchaseOptions.some((option) => option.unavailableReason === null)
  const isBusy = isAddingToCart

  // 함께 살 수 없는 선택: DB 결제 6단계와 같은 공용 판정(장바구니와 같은 함수). 자동 교체 없이 상대 옵션을 막고, 선택을 해제하면 바로 풀린다.
  const toSelectionLine = (option: PurchaseOption): MarketSelectionLine => ({
    id: option.key,
    itemId,
    targetKind: option.targetKind,
    categorySlug: option.categorySlug,
    includesPdf: option.includesPdf,
  })

  const getBlockedReason = (option: PurchaseOption) => {
    if (option.unavailableReason) return option.unavailableReason
    if (selectedKeySet.has(option.key)) return null
    const conflicting = selectedOptions.find((selected) => (
      findConflictingSelection([toSelectionLine(selected), toSelectionLine(option)]).lineIds.size > 0
    ))
    if (!conflicting) return null
    if (option.targetKind === 'subproduct' && conflicting.targetKind === 'bundle') return BUNDLE_SELECTED_REASON
    if (option.targetKind === 'bundle' && conflicting.targetKind === 'subproduct') return SUBPRODUCT_SELECTED_REASON
    return PDF_HWP_CONFLICT_REASON
  }

  const toggleOption = (key: string, checked: boolean) => {
    setEmptyNotice(false)
    setSelectedKeys((current) => (checked
      ? (current.includes(key) ? current : [...current, key])
      : current.filter((selectedKey) => selectedKey !== key)))
  }

  const clearSelection = () => setSelectedKeys([])

  // 선택 담기와 로그인 복귀 담기가 공유한다. 담기는 원자성이 필요 없고 target별 결과(CART_LIMIT 등)를 안내해야 하므로
  // 기존 POST를 순서대로 호출한다. 1건 이상 담기면 true.
  const addTargetsToCart = async (
    options: PurchaseOption[],
    { onUnauthorized, onFailure, excludedCount = 0 }: CartAddHandlers
  ) => {
    let createdCount = 0
    let existingCount = 0
    // 이미 있던 줄 가운데 선택으로 바꾸지 못한 줄(담기 route 가 같은 요청 안에서 선택으로 바꾼다, 0-9)
    let reselectFailedCount = 0
    let limitCount = 0
    let failedCount = 0
    let latestCount: number | null = null
    setIsAddingToCart(true)
    try {
      for (const option of options) {
        let response: Response
        try {
          response = await fetch('/api/market/cart/items', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(option.targetKind === 'bundle'
              ? { targetKind: 'bundle', bundleOptionId: option.targetId }
              : { targetKind: 'subproduct', subproductId: option.targetId }),
          })
        } catch {
          failedCount += 1
          continue
        }
        const payload = await response.json().catch(() => ({}))

        if (response.status === 401) {
          onUnauthorized()
          return false
        }
        // 12번: 이용 제한 회원은 담기가 막힌다(나머지 대상도 같으므로 멈춘다). 문구 + 안내 화면 링크.
        const suspension = readMemberSuspensionNotice(response.status, payload)
        if (suspension) {
          toast.error(suspension.message, memberSuspensionToastOptions(suspension))
          return false
        }

        if (response.ok && payload.success) {
          latestCount = payload.data.count
          if (payload.data.created) {
            createdCount += 1
          } else if (payload.data.reselected === false) {
            reselectFailedCount += 1
          } else {
            existingCount += 1
          }
        } else if (payload.error?.code === 'CART_LIMIT') {
          limitCount += 1
        } else {
          failedCount += 1
        }
      }
    } finally {
      setIsAddingToCart(false)
    }

    if (latestCount !== null) {
      dispatchMarketCartUpdated(latestCount)
    }

    const limitMessage = `장바구니가 가득 차(최대 50개) ${limitCount}건을 담지 못했습니다. 장바구니에서 빼고 다시 담아 주세요.`
    if (createdCount + existingCount + reselectFailedCount === 0) {
      // 모두 가득 차 못 담은 경우도 결과 창으로 알린다(장바구니 보기로 정리하게, 7절).
      if (limitCount > 0) {
        setCartResult({ kind: 'notice', message: limitMessage })
        return false
      }
      onFailure('장바구니에 담지 못했습니다. 잠시 후 다시 시도해주세요.')
      return false
    }

    setCartResult({
      kind: 'added',
      message: [
        createdCount > 0 ? `${createdCount}건을 담았습니다.` : null,
        existingCount > 0 ? `${existingCount}건은 이미 장바구니에 있어 결제할 자료로 선택해 두었습니다.` : null,
        reselectFailedCount > 0 ? `${reselectFailedCount}건은 이미 장바구니에 있지만 선택하지 못했습니다. 장바구니에서 선택해 주세요.` : null,
        limitCount > 0 ? limitMessage : null,
        failedCount > 0 ? `${failedCount}건은 오류로 담지 못했습니다.` : null,
        excludedCount > 0 ? `나머지 ${excludedCount}건은 이미 보유했거나 판매 중지·준비 중이라 제외했습니다.` : null,
      ].filter(Boolean).join(' '),
    })
    return true
  }

  // 비로그인은 선택을 저장한 뒤 로그인으로 보낸다. 로그인 후 이 상세로 돌아오면 담기가 자동으로 이어진다(12절 D16·D17).
  const saveIntentBeforeLogin = () => {
    saveMarketCartIntent({
      action: 'cart',
      itemId,
      workspaceSubject,
      targets: selectedOptions.map((option) => ({ targetKind: option.targetKind, targetId: option.targetId })),
    })
  }

  const addSelectedToCart = async () => {
    if (!isLoggedIn) {
      // 0건은 로그인으로 보내지 않는다(13절 D21). 복귀 후 이어갈 대상이 없고 의도도 저장하지 않는다.
      if (selectedOptions.length === 0) {
        setEmptyNotice(true)
        return
      }
      saveIntentBeforeLogin()
      redirectToLogin()
      return
    }
    if (selectedOptions.length === 0) {
      return
    }

    if (await addTargetsToCart(selectedOptions, {
      onUnauthorized: () => redirectToLogin(),
      onFailure: (message) => toast.error(message),
    })) {
      clearSelection()
    }
  }

  // 로그인 상태 마운트에서 1회만 읽고 즉시 지운다. 1회 보장은 ref 가드와 storage 즉시 삭제로만 한다
  // (cleanup 취소 플래그를 두면 StrictMode 이중 실행에서 첫 POST는 나가고 결과 Dialog가 막힌다).
  const consumeCartIntent = useEffectEvent(() => {
    const intent = takeMarketCartIntent({ itemId, workspaceSubject })
    if (!intent || !isLoginCompletePending) {
      return
    }

    // 보유 옵션은 purchaseOptions에서 빠지므로 '보유·판매 중지'(option 없음)와 '준비 중'(unavailableReason)만 구분한다.
    // '가격 미정'도 unavailableReason이라 '준비 중'으로 묶인다(DTO로 판별 가능한 범위의 한계).
    let missingCount = 0
    let preparingCount = 0
    const options: PurchaseOption[] = []
    for (const target of intent.targets) {
      const option = optionByKey.get(`${target.targetKind}:${target.targetId}`)
      if (!option) {
        missingCount += 1
      } else if (option.unavailableReason !== null) {
        preparingCount += 1
      } else {
        options.push(option)
      }
    }

    // 배포 전에 저장된 'purchase' 의도도 takeMarketCartIntent 가 담기로 바꿔 준다(결제하지 않음, 11번 7절).
    // 로그인 완료 모달이 떠 있어 toast는 묻히므로, 실패·제외도 그 모달이 닫힌 뒤 Dialog로 알린다(13절 D22).
    const showNotice = (message: string) => setCartResult({ kind: 'notice', message })
    if (options.length === 0) {
      const reasons = [
        missingCount > 0 ? `이미 보유했거나 판매가 중지된 자료 ${missingCount}건` : null,
        preparingCount > 0 ? `준비 중이라 담을 수 없는 자료 ${preparingCount}건` : null,
      ].filter(Boolean)
      showNotice(`선택했던 자료를 담지 못했습니다. ${reasons.join(', ')}이 있습니다.`)
      return
    }
    // 복귀 담기 중 401은 다시 로그인으로 보내지 않는다(무한 이동 방지).
    void addTargetsToCart(options, {
      onUnauthorized: () => showNotice('로그인 상태를 확인하지 못해 담지 못했습니다. 다시 로그인한 뒤 시도해 주세요.'),
      onFailure: showNotice,
      excludedCount: missingCount + preparingCount,
    })
  })

  useEffect(() => {
    if (!isLoggedIn || cartIntentConsumed.current) {
      return
    }
    cartIntentConsumed.current = true
    consumeCartIntent()
  }, [isLoggedIn])

  const openSamplePreview = () => {
    setIsSamplePreviewOpen(true)
  }

  const prefetchSamplePreview = () => {
    if (!hasSamplePages) {
      return
    }

    setSamplePreviewPrefetchKey((value) => value + 1)
  }

  const getOptionReasonId = (key: string) => `${selectionIdPrefix}-${key}`

  // 개별 자료 행의 체크박스(44px hit area). 막힌 사유 문장은 행이 getOptionReasonId로 그린다.
  // checkboxClassName: 잉크 블록(전체 패키지)처럼 배경이 다른 곳에서 테두리·체크·포커스 색을 바꾼다.
  const renderOptionSelectControl = (key: string, checkboxClassName = 'border-[var(--studio-control-border)]', ariaLabel?: string) => {
    const option = optionByKey.get(key)
    if (!option) {
      return null
    }
    const reason = getBlockedReason(option)

    return (
      <span className="grid size-11 shrink-0 place-items-center">
        <Checkbox
          checked={selectedKeySet.has(option.key)}
          disabled={reason !== null || isBusy}
          onCheckedChange={(checked) => toggleOption(option.key, checked === true)}
          aria-label={ariaLabel ?? `${option.title} 선택`}
          aria-describedby={reason ? getOptionReasonId(option.key) : undefined}
          // 기본 --input 테두리는 흰 배경 대비 약 1.2:1이라 컨트롤 테두리 토큰(약 3.7:1)으로 보강한다(WCAG 1.4.11).
          className={checkboxClassName}
        />
      </span>
    )
  }

  // 비로그인은 선택 건수와 무관하게 버튼을 눌러 로그인으로 이동한다(로그인 후 이 상세로 복귀).
  const summaryHintId = !isLoggedIn
    ? `${selectionIdPrefix}-login`
    : selectedOptions.length === 0 ? `${selectionIdPrefix}-empty` : undefined

  const renderV2PurchaseOptions = () => {
    const filesBySubproduct = new Map<string, MarketSubproductDownloadFile[]>()
    for (const file of downloadFiles) {
      const current = filesBySubproduct.get(file.subproductId) ?? []
      current.push(file)
      filesBySubproduct.set(file.subproductId, current)
    }

    // 문제(PDF)의 PDF와 문제(HWP)에 포함된 PDF는 동일 내용이므로, 전자가 보이면 후자를 숨긴다.
    // 카테고리 매핑 실패(비활성 서브상품 등) 시에는 숨기지 않는 방향으로만 퇴화한다(fail-safe).
    const categorySlugBySubproductId = new Map(subproducts.map((subproduct) => [subproduct.id, subproduct.categorySlug]))
    // 단, 전자가 모두 받을 수 없고(환불 심사 중·다운로드 기간 종료) 후자 중 받을 수 있는 것이 있으면 반대로 전자를 숨긴다(자료 보관함과 같은 규칙).
    const dedupeQuestionPdfFiles = (files: MarketSubproductDownloadFile[]) => {
      const isPdfOf = (file: MarketSubproductDownloadFile, slug: string) => (
        categorySlugBySubproductId.get(file.subproductId) === slug
        && file.fileTypeCode.toLowerCase() === 'pdf'
      )
      const questionPdfPdfs = files.filter((file) => isPdfOf(file, 'question_pdf'))
      if (questionPdfPdfs.length === 0) return files
      const hiddenSlug = questionPdfPdfs.every((file) => isMarketDownloadFileBlocked(file)) &&
        files.some((file) => isPdfOf(file, 'question_hwp') && !isMarketDownloadFileBlocked(file))
        ? 'question_pdf'
        : 'question_hwp'
      return files.filter((file) => !isPdfOf(file, hiddenSlug))
    }

    // emptyTextClassName: 잉크 블록 안에서는 대비가 충분한 글자색을 넘긴다. onInk: 잉크 블록 안의 날짜 줄 글자색.
    const renderDownloadButtons = (files: MarketSubproductDownloadFile[], emptyTextClassName = 'text-[var(--studio-muted)]', onInk = false) => {
      if (files.length === 0) {
        return <p className={`text-xs font-medium ${emptyTextClassName}`}>다운로드 가능한 파일을 준비 중입니다.</p>
      }

      const downloadLabels = getMarketDownloadButtonLabels(files)
      // 28번(8-2 ⑧): 받기 전·받은 뒤 날짜 줄(자료 보관함과 같은 규칙). 날짜는 주문에 찍힌 기한만 보고 그린다.
      const periodLines = buildMarketDownloadPeriodLines(
        files.map((file) => ({ ...file, label: downloadLabels.get(file.id) ?? '' })),
        purchasePolicy?.downloadPeriodTexts ?? null,
        { showUnlimited: Boolean(purchasePolicy?.downloadPeriod) }
      )
      return (
        <>
        <div className="flex w-full flex-wrap items-center justify-end gap-2 sm:w-auto">
          {files.some((file) => file.pendingRefundBlocked) && (
            <span className="inline-flex items-center rounded-full bg-[var(--studio-highlight)] px-2.5 py-0.5 text-xs font-semibold text-[var(--studio-ink)]">
              환불 심사 중 (다운로드 제한)
            </span>
          )}
          {files.some((file) => file.downloadExpired) && <MarketDownloadExpiredBadge />}
          {files.map((file) => {
            const downloadLabel = downloadLabels.get(file.id) ?? ''

            // 환불 심사 중이거나 다운로드 기간이 끝나 받을 수 없는 파일은 누를 수 없게 보여 준다(서버도 막는다).
            if (isMarketDownloadFileBlocked(file)) {
              return (
                <span key={file.id} className={`${MARKET_DOWNLOAD_BUTTON_CLASS} inline-flex cursor-not-allowed items-center opacity-50`}>
                  <FileTypeDocIcon code={file.fileTypeCode} />
                  {downloadLabel}
                </span>
              )
            }

            const href = buildV2DownloadUrl(itemId, file.id)
            return (
              <Button key={file.id} asChild className={MARKET_DOWNLOAD_BUTTON_CLASS}>
                {/* 처음 받는 주문이면(기간이 있는 주문) 확인 창을 먼저 띄운다. 그 밖에는 지금처럼 바로 받는다. */}
                <a
                  href={href}
                  aria-label={`${downloadLabel} 다운로드`}
                  onClick={(event) => { firstDownload.confirmIfFirst(event, file, { href, label: downloadLabel }) }}
                >
                  <FileTypeDocIcon code={file.fileTypeCode} />
                  {downloadLabel}
                </a>
              </Button>
            )
          })}
        </div>
        <MarketDownloadPeriodLines lines={periodLines} onInk={onInk} className="mt-1.5 text-right" />
        </>
      )
    }

    // 32번 10-4: 회원권 유효 + 대상 상품. 개별 권한으로 지금 받을 수 있는 파일은 지금처럼(개별 주문 기록·28번 처음 받기 확인 창),
    // 개별 권한이 막힌 파일(환불 심사 중·기한 종료)과 사지 않은 파일은 [회원권으로 받기](같은 다운로드 주소 — 확인 창 없음, route 가 회원권으로 판정).
    const renderPassDownloads = (activePass: MarketItemPassDownloads) => {
      const ownedReady = downloadFiles.filter((file) => !isMarketDownloadFileBlocked(file))
      const ownedReadyIds = new Set(ownedReady.map((file) => file.id))
      const visibleFiles = dedupeQuestionPdfFiles([
        ...activePass.files.map((file) => ownedReady.find((owned) => owned.id === file.id) ?? file),
        ...ownedReady.filter((file) => !activePass.files.some((passFile) => passFile.id === file.id)),
      ])
      const groups: { subproductId: string; title: string; owned: MarketSubproductDownloadFile[]; viaPass: MarketSubproductDownloadFile[] }[] = []
      for (const file of visibleFiles) {
        let group = groups.find((entry) => entry.subproductId === file.subproductId)
        if (!group) {
          group = { subproductId: file.subproductId, title: file.subproductTitle, owned: [], viaPass: [] }
          groups.push(group)
        }
        if (ownedReadyIds.has(file.id)) {
          group.owned.push(file)
        } else {
          group.viaPass.push(file)
        }
      }
      if (groups.length === 0) {
        return renderDownloadButtons([])
      }

      return (
        <ul className="divide-y divide-[var(--studio-border)] overflow-hidden rounded-[var(--studio-radius-card)] border border-[var(--studio-border)]">
          {groups.map((group) => {
            const passLabels = getMarketDownloadButtonLabels(group.viaPass)
            return (
              <li key={group.subproductId} className="flex min-h-16 flex-wrap items-center gap-x-3 gap-y-2 px-3 py-2">
                <span className="min-w-0 grow basis-56 break-keep text-sm font-bold text-[var(--studio-ink)]">{group.title}</span>
                <div className="w-full space-y-2 sm:w-auto">
                  {group.owned.length > 0 ? (
                    <div>
                      {renderDownloadButtons(group.owned)}
                      {activePass.ownedFileNotice ? (
                        <p className="mt-1 break-keep text-right text-xs leading-5 text-[var(--studio-muted)]">{activePass.ownedFileNotice}</p>
                      ) : null}
                    </div>
                  ) : null}
                  {group.viaPass.length > 0 ? (
                    <div className="flex w-full flex-wrap items-center justify-end gap-2 sm:w-auto">
                      {group.viaPass.map((file) => {
                        const fileLabel = passLabels.get(file.id) ?? ''
                        const buttonLabel = activePass.downloadLabel ? `${activePass.downloadLabel} · ${fileLabel}` : fileLabel
                        return (
                          <Button key={file.id} asChild className={MARKET_DOWNLOAD_BUTTON_CLASS}>
                            <a href={buildV2DownloadUrl(itemId, file.id)} aria-label={buttonLabel}>
                              <FileTypeDocIcon code={file.fileTypeCode} />
                              {buttonLabel}
                            </a>
                          </Button>
                        )
                      })}
                    </div>
                  ) : null}
                </div>
              </li>
            )
          })}
        </ul>
      )
    }

    if (pass) {
      return renderPassDownloads(pass)
    }

    const bundleKey = bundleOption ? `bundle:${bundleOption.id}` : null
    const bundleSelectOption = bundleKey ? optionByKey.get(bundleKey) : undefined
    const bundleReason = bundleSelectOption ? getBlockedReason(bundleSelectOption) : null
    const isBundleSelected = bundleKey ? selectedKeySet.has(bundleKey) : false
    // 원가 취소선·절약·추천은 같은 내용의 개별 최저가보다 쌀 때만 보인다(D1-a, U1 규칙).
    const bundleSavings = bundleOption ? getBundleSavings(bundleOption, subproducts) : null
    const bundleSubtitle = bundleOption?.description
      || (subproducts.length > 0 ? `${subproducts.map((subproduct) => subproduct.title).join(' · ')} ${subproducts.length}개 자료를 한 번에` : null)
    const bundleTitleId = `${selectionIdPrefix}-bundle-title`
    const subproductListTitleId = `${selectionIdPrefix}-subproducts-title`

    return (
      <div className="space-y-5">
        {bundleOption ? (
          <section
            aria-labelledby={bundleTitleId}
            className={`rounded-[var(--studio-radius-card)] bg-[var(--studio-ink)] p-5 text-[var(--studio-surface)] sm:p-6 ${isBundleSelected ? 'ring-2 ring-[var(--studio-highlight)]' : ''}`}
          >
            <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
              <div className="min-w-0">
                {/* 19번: 대표 결정(11월 20일)으로 표시명 사용(D8 고정 제목을 바꿈) — 관리자 표시명, 비면 설정의 기본 제목.
                    선택 칸은 제목 왼쪽 체크박스이고, 제목 줄 전체(label)를 눌러도 선택된다(14절). label은 h3 안 phrasing만 감싼다.
                    체크박스 이름은 보이는 제목과 맞춰 '{제목} 선택'(WCAG 2.5.3), section 이름은 제목 span만 가리킨다. */}
                <h3 className="break-keep text-xl font-extrabold">
                  {bundleKey && bundleSelectOption ? (
                    <label className="-ml-3 inline-flex cursor-pointer flex-wrap items-center gap-x-1 gap-y-1 has-[:disabled]:cursor-not-allowed">
                      {renderOptionSelectControl(bundleKey, INK_BLOCK_CHECKBOX_CLASS, `${bundleTitle} 선택`)}
                      {bundleSavings ? (
                        <span className="mr-1 rounded-[var(--studio-radius-control)] bg-[var(--studio-highlight)] px-2 py-0.5 text-xs font-bold text-[var(--studio-ink)]">추천</span>
                      ) : null}
                      <span id={bundleTitleId} className="break-words [overflow-wrap:anywhere]">{bundleTitle}</span>
                    </label>
                  ) : (
                    <span className="inline-flex flex-wrap items-center gap-2">
                      {bundleOption.owned ? (
                        <span className="rounded-[var(--studio-radius-control)] border border-[color-mix(in_srgb,var(--studio-surface)_40%,transparent)] px-2 py-0.5 text-xs font-bold">보유 중</span>
                      ) : bundleSavings ? (
                        <span className="rounded-[var(--studio-radius-control)] bg-[var(--studio-highlight)] px-2 py-0.5 text-xs font-bold text-[var(--studio-ink)]">추천</span>
                      ) : null}
                      <span id={bundleTitleId} className="break-words [overflow-wrap:anywhere]">{bundleTitle}</span>
                    </span>
                  )}
                </h3>
                {bundleSubtitle ? (
                  <p className={`mt-1 break-keep text-sm leading-6 ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>{bundleSubtitle}</p>
                ) : null}
                {bundleKey && bundleSelectOption ? (
                  <>
                    {bundleReason ? (
                      <p id={getOptionReasonId(bundleKey)} className={`mt-2 break-keep text-xs leading-5 ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>{bundleReason}</p>
                    ) : null}
                  </>
                ) : null}
              </div>
              <div className="shrink-0 sm:text-right">
                {bundleOption.owned ? (
                  <p className="text-base font-bold">구매 완료</p>
                ) : (
                  <>
                    {bundleSavings ? (
                      <p className={`text-sm ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>
                        <span className="sr-only">개별 구매 시 </span>
                        <s>{formatCredits(bundleSavings.comparePriceCredits)}</s>
                      </p>
                    ) : null}
                    <p className="[font-family:var(--studio-font-price)] text-2xl font-extrabold">
                      {formatCredits(bundleOption.priceCredits)} <span className="text-base font-bold">크레딧</span>
                    </p>
                    {bundleSavings ? (
                      <p className="text-sm font-bold text-[var(--studio-highlight)]">{formatCredits(bundleSavings.savingsCredits)} 크레딧 절약</p>
                    ) : null}
                  </>
                )}
              </div>
            </div>

            {subproducts.length > 0 ? (
              <ul className={`mt-4 divide-y border-y ${INK_BLOCK_DIVIDER_CLASS}`}>
                {subproducts.map((subproduct) => (
                  <li key={subproduct.id} className="flex min-h-11 items-center gap-3 py-2 text-sm font-semibold">
                    <Check aria-hidden="true" className="h-4 w-4 shrink-0" />
                    <span className="min-w-0 break-keep">
                      {subproduct.title}
                      <span className={`ml-2 font-normal ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>{getVisibleFileTypeLabels(subproduct, subproducts).join(' · ')}</span>
                    </span>
                  </li>
                ))}
              </ul>
            ) : (
              <p className={`mt-4 text-sm ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>포함 상품 정보가 아직 표시되지 않습니다.</p>
            )}

            {!bundleOption.owned && isPartiallyOwnedBundle ? (
              <p className={`mt-3 break-keep text-xs leading-5 ${INK_BLOCK_SUBTLE_TEXT_CLASS}`}>이미 구매한 개별 자료가 있어도 기보유분 차감 없이 정가로 구매됩니다.</p>
            ) : null}

            {bundleOption.owned ? (
              <div className="mt-4">{renderDownloadButtons(dedupeQuestionPdfFiles(downloadFiles), INK_BLOCK_SUBTLE_TEXT_CLASS, true)}</div>
            ) : null}
          </section>
        ) : null}

        {/* 전체 패키지 소유 시 개별 구매 섹션은 패키지 영역과 완전히 중복되므로 숨긴다 */}
        {subproducts.length > 0 && !bundleOption?.owned ? (
          <section className="space-y-3">
            {bundleOption ? (
              <div className="flex items-center gap-3 text-xs font-semibold text-[var(--studio-muted)]">
                <span className="h-px flex-1 bg-[var(--studio-border)]" />
                <span>또는 필요한 자료만</span>
                <span className="h-px flex-1 bg-[var(--studio-border)]" />
              </div>
            ) : null}
            <h3 id={subproductListTitleId} className="text-base font-bold text-[var(--studio-ink)]">개별 자료</h3>
            <div role="group" aria-labelledby={subproductListTitleId}>
              <ul className="divide-y divide-[var(--studio-border)] overflow-hidden rounded-[var(--studio-radius-card)] border border-[var(--studio-border)]">
                {subproducts.map((subproduct) => {
                  if (subproduct.categorySlug === 'question_pdf' && hasOwnedPdfInclusiveHwp) {
                    // 예외: 문제(HWP) 쪽 PDF가 모두 받을 수 없고(환불 심사 중·다운로드 기간 종료) 이 문제(PDF)의 파일은 받을 수 있으면 숨기지 않는다.
                    const hwpSidePdfs = downloadFiles.filter((file) => (
                      categorySlugBySubproductId.get(file.subproductId) === 'question_hwp'
                      && file.fileTypeCode.toLowerCase() === 'pdf'
                    ))
                    const keepVisible = hwpSidePdfs.length > 0
                      && hwpSidePdfs.every((file) => isMarketDownloadFileBlocked(file))
                      && (filesBySubproduct.get(subproduct.id) ?? []).some((file) => !isMarketDownloadFileBlocked(file))
                    if (!keepVisible) {
                      return null
                    }
                  }

                  const key = `subproduct:${subproduct.id}`
                  const ownedFiles = filesBySubproduct.get(subproduct.id) ?? []
                  const iconKind = getSubproductIconKind(subproduct)
                  const isDownloadable = subproduct.owned || Boolean(bundleOption?.owned)
                  const isUpgradePricing = !isDownloadable && subproduct.upgradePriceCredits != null
                  const effectivePriceCredits = isUpgradePricing
                    ? subproduct.upgradePriceCredits!
                    : subproduct.priceCredits
                  const notice = resolveSubproductPurchaseNotice(subproduct, display)
                  const subtitle = [...getVisibleFileTypeLabels(subproduct, subproducts), notice?.label]
                    .filter((label): label is string => Boolean(label))
                    .join(' · ')
                  const selectOption = optionByKey.get(key)
                  const reason = !isDownloadable && selectOption ? getBlockedReason(selectOption) : null
                  const isSelected = selectedKeySet.has(key)
                  const icon = iconKind === 'pdf' || iconKind === 'hwp' || iconKind === 'zip'
                    ? <FileTypeDocIcon code={iconKind} className="h-8 w-7" />
                    : <FileText aria-hidden="true" className="h-8 w-7 shrink-0 text-[var(--studio-muted)]" />
                  // 좁은 화면에서는 체크박스·아이콘·이름 묶음이 한 줄을 차지하고 가격(또는 다운로드)이 아래 줄로 내려간다.
                  const body = (
                    <span className="flex min-w-0 grow basis-56 items-center gap-3">
                      {isDownloadable ? (
                        <span className="flex size-11 shrink-0 flex-col items-center justify-center text-[11px] font-bold text-[var(--studio-ink)]">
                          <Check aria-hidden="true" className="h-4 w-4" />
                          보유
                        </span>
                      ) : renderOptionSelectControl(key)}
                      {icon}
                      <span className="min-w-0 flex-1">
                        <span className={`block break-keep text-sm font-bold ${reason ? 'text-[var(--studio-muted)]' : 'text-[var(--studio-ink)]'}`}>{subproduct.title}</span>
                        <span className="block break-keep text-xs text-[var(--studio-muted)]">
                          {subtitle || '파일'}
                        </span>
                        {notice ? (
                          <span className="mt-0.5 block break-keep text-xs leading-5 text-[var(--studio-muted)]">{notice.text}</span>
                        ) : null}
                        {subproduct.description ? (
                          <span className="mt-0.5 block whitespace-pre-line break-keep text-xs leading-5 text-[var(--studio-muted)]">{subproduct.description}</span>
                        ) : null}
                        {/* 어떤 파일이 몇 개 들어 있는지 구매 전에 보여 준다(파일 이름만, 확장자 제외). */}
                        {subproduct.files.length > 0 ? (
                          <span className="mt-1 block text-xs leading-5 text-[var(--studio-text)]">
                            <span className="block font-medium">포함 파일 {subproduct.files.length}개</span>
                            {subproduct.files.map((file) => (
                              <span key={file.id} className="block break-all">· {file.name}</span>
                            ))}
                          </span>
                        ) : null}
                        {reason ? (
                          <span id={getOptionReasonId(key)} className="mt-0.5 block break-keep text-xs leading-5 text-[var(--studio-muted)]">{reason}</span>
                        ) : null}
                      </span>
                    </span>
                  )

                  return (
                    <li
                      key={subproduct.id}
                      className={isSelected ? 'bg-[color-mix(in_srgb,var(--studio-ink)_4%,transparent)]' : undefined}
                    >
                      {isDownloadable ? (
                        <div className="flex min-h-16 flex-wrap items-center gap-x-3 gap-y-2 px-3 py-2">
                          {body}
                          <div className="w-full sm:w-auto">{renderDownloadButtons(ownedFiles)}</div>
                        </div>
                      ) : (
                        <label className={`flex min-h-16 flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 ${reason ? 'cursor-not-allowed' : 'cursor-pointer'}`}>
                          {body}
                          <span className="ml-auto shrink-0 text-right">
                            <span className="block [font-family:var(--studio-font-price)] text-sm font-bold text-[var(--studio-ink)]">{formatCredits(effectivePriceCredits)} 크레딧</span>
                            {isUpgradePricing ? (
                              <span className="block text-xs text-[var(--studio-muted)]">차액 · 정가 {formatCredits(subproduct.priceCredits)} 크레딧</span>
                            ) : null}
                          </span>
                        </label>
                      )}
                    </li>
                  )
                })}
              </ul>
            </div>
          </section>
        ) : null}

        {hasSelectableOption ? (
          <section aria-label="선택한 옵션 합계" className="border-t border-[var(--studio-border)] pt-4">
            <p className="text-base font-semibold text-[var(--studio-text)]">
              선택 <strong className="text-lg font-extrabold text-[var(--studio-ink)]">{selectedOptions.length}</strong>개
              {' · '}
              <strong className="[font-family:var(--studio-font-price)] text-lg font-extrabold text-[var(--studio-ink)]">{formatCredits(selectedTotal)}</strong> 크레딧
            </p>
            {/* 11번: 자료 구매는 장바구니로만 한다. 담기 버튼 하나(전체 폭). */}
            <Button
              variant="brand"
              className="mt-3 h-auto min-h-11 w-full whitespace-normal"
              disabled={(isLoggedIn && selectedOptions.length === 0) || isBusy}
              aria-describedby={summaryHintId}
              onClick={() => void addSelectedToCart()}
            >
              <ShoppingCart aria-hidden="true" className="h-4 w-4" />
              {!isLoggedIn ? '로그인 후 담기' : isAddingToCart ? '담는 중' : '장바구니 담기'}
            </Button>
            {!isLoggedIn ? (
              <p id={`${selectionIdPrefix}-login`} aria-live="polite" className={emptyNotice ? 'mt-2 text-xs font-semibold text-[var(--studio-ink)]' : 'mt-2 text-xs text-[var(--studio-muted)]'}>
                {emptyNotice ? '담을 자료를 먼저 선택하세요.' : '자료를 선택한 뒤 담기를 누르면 로그인 후 이 페이지로 돌아옵니다.'}
              </p>
            ) : selectedOptions.length === 0 ? (
              <p id={`${selectionIdPrefix}-empty`} className="mt-2 text-xs text-[var(--studio-muted)]">담을 옵션을 선택하세요.</p>
            ) : null}
          </section>
        ) : null}
      </div>
    )
  }

  const hasV2PurchaseOptions = subproducts.length > 0 || bundleOption !== null

  return (
    <div className="space-y-5">
      {/* 무료 샘플: 한 줄 행(D4). 미리 불러오기와 미리보기 Dialog는 그대로 쓴다.
          19번: 글은 DB 상세 안내 문구(MarketSampleRow). 설정을 읽지 못했으면 줄 전체(제목·설명·[샘플 보기])를 숨긴다. */}
      {display ? (
        <MarketSampleRow
          titleId={`${selectionIdPrefix}-sample-title`}
          display={display}
          samplePageCount={hasSamplePages ? samplePageCount : 0}
          hasLegacySample={hasLegacySample}
          onOpen={openSamplePreview}
          onPrefetch={prefetchSamplePreview}
        />
      ) : null}

      {hasV2PurchaseOptions ? renderV2PurchaseOptions() : (
        <>

      {/* legacy 구매는 종료(410)되어 구매 버튼을 숨기고, 기존 구매자의 다운로드만 유지한다 */}
      {ownsPdf ? (
        <FileOptionRow
          title="PDF"
          description="구매 완료된 PDF 파일입니다."
          priceLabel={`${formatCredits(pdfPrice)} 크레딧`}
          state="owned"
          icon={<MarketOptionIcon kind="default" />}
          actionLabel="PDF 다운로드"
          actionIcon={<FileTypeDocIcon code="pdf" />}
          href={buildDownloadUrl(itemId, 'pdf')}
          buttonClassName={MARKET_DOWNLOAD_BUTTON_CLASS}
        />
      ) : null}

      {ownsHwp ? (
        <FileOptionRow
          title="HWP & PDF"
          description="구매 완료된 HWP & PDF 묶음입니다."
          priceLabel={`${formatCredits(hwpPrice)} 크레딧`}
          state="owned"
          icon={<MarketOptionIcon kind="default" />}
          actionLabel="HWP 다운로드"
          actionIcon={<FileTypeDocIcon code="hwp" />}
          href={buildDownloadUrl(itemId, 'hwp')}
          buttonClassName={MARKET_DOWNLOAD_BUTTON_CLASS}
        />
      ) : null}
      {ownsZip ? (
        <FileOptionRow
          title="ZIP"
          description="구매 완료된 ZIP 파일입니다."
          priceLabel={`${formatCredits(zipPrice)} 크레딧`}
          state="owned"
          icon={<MarketOptionIcon kind="default" />}
          actionLabel="ZIP 다운로드"
          actionIcon={<FileTypeDocIcon code="zip" />}
          href={buildDownloadUrl(itemId, 'zip')}
          buttonClassName={MARKET_DOWNLOAD_BUTTON_CLASS}
        />
      ) : null}
        </>
      )}

      {/* 28번(8-2 ②): 다운로드 기간이 시행 중이면 기간 문장이 든 이 안내를 본문 색으로 보인다(시행 전에는 지금의 흐린 글씨 그대로).
          채울 숫자가 없어 서버가 비워 내려 준 글(빈 글자)이면 줄을 숨긴다. */}
      {purchasePolicy?.purchaseCompleteNotice ? (
        <p className={`break-keep text-xs leading-5 ${purchasePolicy.downloadPeriod ? 'text-[var(--studio-text)]' : 'text-[var(--studio-muted)]'}`}>
          {purchasePolicy.purchaseCompleteNotice}
        </p>
      ) : null}

      {firstDownload.dialog}

      {/* 로그인 완료 Dialog가 닫힌(login 쿼리가 지워진) 뒤에 연다. 두 모달이 겹치지 않게 한다. */}
      <Dialog
        open={cartResult !== null && !isLoginCompletePending}
        onOpenChange={(open) => !open && setCartResult(null)}
      >
        <StudioDialogPanel showCloseButton={false}>
          <StudioDialogHeader>
            <StudioDialogTitle>{cartResult?.kind === 'notice' ? '장바구니 담기 안내' : '장바구니 담기'}</StudioDialogTitle>
            <StudioDialogDescription>{cartResult?.message}</StudioDialogDescription>
          </StudioDialogHeader>
          <StudioDialogFooter>
            <Button variant="brandOutline" onClick={() => setCartResult(null)}>
              {cartResult?.kind === 'notice' ? '확인' : '계속 둘러보기'}
            </Button>
            <Button asChild variant="brand">
              <Link href="/cart">장바구니 보기</Link>
            </Button>
          </StudioDialogFooter>
        </StudioDialogPanel>
      </Dialog>

      <MarketSamplePreviewDialog
        itemId={itemId}
        workspaceSubject={workspaceSubject}
        open={isSamplePreviewOpen}
        prefetchKey={samplePreviewPrefetchKey}
        onOpenChange={setIsSamplePreviewOpen}
      />
    </div>
  )
}
