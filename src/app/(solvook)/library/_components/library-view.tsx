'use client'

import { useEffect, useMemo, useRef, useState, useTransition } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { ChevronDown, FileImage, Loader2, RotateCcw, X } from 'lucide-react'
import { StudioEmptyState } from '@/components/design-system'
import { StudioListPagination } from '@/components/design-system/studio-list-pagination'
import { useListQuery } from '@/hooks/use-list-query'
import { formatMarketRefundLastDay } from '@/lib/market-refund-rules'
import { toast } from 'sonner'
import { Dialog } from '@/components/ui/dialog'
import {
  StudioAlertDialog,
  StudioDialogDescription,
  StudioDialogHeader,
  StudioDialogPanel,
  StudioDialogTitle,
} from '@/components/design-system/studio-dialog'
import { FileTypeDocIcon } from '@/components/market/file-type-doc-icon'
import type { MarketLibraryRow } from '@/lib/market-items-server'
import { getMarketDownloadButtonLabels } from '@/lib/market-download-label'
import type { WorkspaceSubject } from '@/lib/workspace-subject'
import type { MarketItemFacetKey } from '@/lib/market-item-options'
import type { MarketPurchaseExtraTexts } from '@/lib/market-purchase-policy'
// 같은 문제 PDF 숨기기(dedupeQuestionPdfFiles)는 받은 뒤 알림의 판정도 쓰므로 순수 모듈에 있다(화면과 알림이 같은 목록을 본다).
import { buildMarketDownloadPeriodLines, dedupeQuestionPdfFiles, isMarketDownloadFileBlocked } from '@/lib/market-download-period-view'
import { MarketDownloadExpiredBadge, MarketDownloadPeriodLines } from '@/components/market/market-download-period-lines'
import { useMarketFirstDownloadConfirm } from '@/components/market/market-first-download-confirm-dialog'

interface LibraryViewProps {
  rows: MarketLibraryRow[]
  subject: WorkspaceSubject
  // 받지 않은 자료 환불 확인창 문구(DB market_purchase_policy.partialRefundConfirmNotice). null 이면 부분 환불 신청을 막는다.
  partialRefundNotice: string | null
  // 28번(계획 6-1·8-2 ⑥⑦⑭): 다운로드 기간. 주문별 날짜·'다운로드 기간 종료'는 주문에 찍힌 기한만 보고 그리고(설정과 무관),
  // 목록 위 안내 문장과 '기간 제한 없음' 이름표는 설정에 두 일수가 있을 때만(downloadPeriodOn) 보인다. 문구는 DB 값이고 없으면 그 문장만 숨긴다.
  downloadPeriodOn: boolean
  downloadPeriodTexts: MarketPurchaseExtraTexts | null
  // 기한이 끝난 뒤 받기를 눌러 이 화면으로 온 경우의 안내 띠 문구(그 경우가 아니거나 문구가 없으면 null)
  downloadExpiredNotice: string | null
  // 17번: 필터 이름·빈 화면 안내(DB 상품 표시 설정). null 이면 이름·안내만 숨기고 필터 동작은 그대로다.
  facetLabels: Record<MarketItemFacetKey, string> | null
  emptyFilterHint: string | null
}

type SortOption = 'latest' | 'name'
type RefundTarget = MarketLibraryRow['refundTargets'][number]

const SUBJECT_TABS: { value: WorkspaceSubject; label: string }[] = [
  { value: 'english', label: '영어' },
  { value: 'korean', label: '국어' },
]

// DB에 이미 있는 항목만으로 구성한 패싯 정의.
// 이후 교재/단원 등 새 항목이 DB에 채워지면 여기 한 줄 추가로 같은 드롭다운·칩·초기화가 붙는다.
// 필터 이름은 DB(17번 market_item_display.facetLabels)에서 받는다. key 와 거르는 동작은 코드다.
interface LibraryFacet {
  key: MarketItemFacetKey
  getValues: (row: MarketLibraryRow) => string[]
}

const LIBRARY_FACETS: LibraryFacet[] = [
  {
    key: 'category',
    // 카테고리 경로(depth1 > … > 연결 칸). 경로가 없는 상품(미지정·비활성 칸)은 값 없음.
    // 검색 패싯과 같은 depth1~2 단위로 묶는다.
    getValues: (row) => (row.categoryPath.length > 0 ? [row.categoryPath.slice(0, 2).map((node) => node.title).join(' > ')] : []),
  },
  {
    key: 'type',
    getValues: (row) => {
      const values = [...row.v2OwnedLabels]
      if (row.pdfOwned) values.push('PDF')
      if (row.hwpOwned) values.push('HWP')
      if (row.zipOwned) values.push('ZIP')
      return values
    },
  },
  {
    key: 'year',
    getValues: (row) => (row.examYear ? [String(row.examYear)] : []),
  },
  {
    key: 'grade',
    getValues: (row) => (row.gradeLevel ? [row.gradeLevel] : []),
  },
]

type FacetSelections = Record<string, string[]>

function readFacetSelectionsFromParams(params: URLSearchParams): FacetSelections {
  const selections: FacetSelections = {}
  for (const facet of LIBRARY_FACETS) {
    // 값에 어떤 문자가 와도 안전하도록 콤마 join 대신 파라미터 반복(?type=a&type=b)을 쓴다.
    const values = params.getAll(facet.key).map((value) => value.trim()).filter(Boolean)
    if (values.length) {
      selections[facet.key] = values
    }
  }
  return selections
}

function formatDate(value?: string | null) {
  if (!value) return '-'
  const date = new Date(value)
  const year = date.getFullYear()
  const month = String(date.getMonth() + 1).padStart(2, '0')
  const day = String(date.getDate()).padStart(2, '0')

  return `${year}.${month}.${day}`
}

const controlClassName =
  'min-h-11 rounded-[var(--studio-radius-control)] border border-[var(--studio-control-border)] bg-[var(--studio-surface)] px-3 text-sm text-[var(--studio-ink)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]'

const downloadButtonClassName =
  'inline-flex min-h-11 items-center gap-1.5 rounded-[var(--studio-radius-control)] border border-[var(--studio-control-border)] bg-[var(--studio-surface)] px-3 text-sm font-medium text-[var(--studio-ink)] transition-colors hover:border-[var(--studio-primary-border)] hover:text-[var(--studio-primary)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]'

const refundButtonClassName =
  'inline-flex min-h-11 items-center rounded-[var(--studio-radius-control)] border border-red-500 bg-[var(--studio-surface)] px-3 text-sm font-semibold text-red-600 transition-colors hover:bg-red-500 hover:text-white disabled:opacity-50 disabled:hover:bg-[var(--studio-surface)] disabled:hover:text-red-600 outline-none focus-visible:ring-2 focus-visible:ring-red-300'


// 행 맨 왼쪽 표지. 상품 목록 행과 같은 규칙: 썸네일이 있으면 이미지, 없으면 점선 박스(제목이 같은 정보라 alt는 비운다).
// 목록 행과 달리 외부 URL 로드 실패도 점선 박스로 대체한다.
function LibraryCover({ src }: { src?: string | null }) {
  const [failed, setFailed] = useState(false)

  if (!src || failed) {
    return (
      <div className="flex h-16 w-12 shrink-0 items-center justify-center rounded-[var(--studio-radius-control)] border border-dashed border-[var(--studio-border)] bg-[var(--studio-background)] text-[var(--studio-muted)]">
        <FileImage aria-hidden="true" className="h-5 w-5" />
      </div>
    )
  }

  return (
    // eslint-disable-next-line @next/next/no-img-element -- 어드민이 등록한 외부 썸네일 URL을 그대로 사용
    <img
      src={src}
      alt=""
      loading="lazy"
      onError={() => setFailed(true)}
      className="h-16 w-12 shrink-0 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] object-contain"
    />
  )
}

export function LibraryView({
  rows,
  subject,
  partialRefundNotice,
  downloadPeriodOn,
  downloadPeriodTexts,
  downloadExpiredNotice,
  facetLabels,
  emptyFilterHint,
}: LibraryViewProps) {
  const router = useRouter()
  // 28번(8-2 ⑭): 처음 받기 확인 창(상품 상세와 같은 부품)
  const firstDownload = useMarketFirstDownloadConfirm(downloadPeriodTexts)
  const listQuery = useListQuery()
  const searchParams = listQuery.params
  const search = searchParams.get('q') ?? ''
  const setSearch = (q: string) => listQuery.update({ q, page: 1 }, true)
  const facetSelections = useMemo(() => readFacetSelectionsFromParams(new URLSearchParams(searchParams.toString())), [searchParams])
  const [openFacetKey, setOpenFacetKey] = useState<string | null>(null)
  const facetBarRef = useRef<HTMLDivElement | null>(null)
  const sort: SortOption = searchParams.get('sort') === 'name' ? 'name' : 'latest'
  const setSort = (value: SortOption) => listQuery.update({ sort: value, page: 1 })
  const { page, pageSize: PAGE_SIZE, setPage } = listQuery
  const [refundSubmitting, setRefundSubmitting] = useState<string | null>(null)
  const [refundDialogItemId, setRefundDialogItemId] = useState<string | null>(null)
  const [refundConfirmTarget, setRefundConfirmTarget] = useState<RefundTarget | null>(null)
  const [partialConfirmTarget, setPartialConfirmTarget] = useState<RefundTarget | null>(null)
  // 환불 신청이 접수됐을 때 띄우는 알림 창의 글(첫 줄이 제목, 나머지는 함께 신청한 주문). 확인을 누르면 비운다.
  const [refundDoneMessages, setRefundDoneMessages] = useState<string[]>([])
  // 차액 구매(HWP) 주문을 신청할 때 기준 PDF 주문도 함께 신청할지(기본: 함께)
  const [includeUpgradeBase, setIncludeUpgradeBase] = useState(true)
  const [subjectMenuOpen, setSubjectMenuOpen] = useState(false)
  const [isSubjectSwitching, startSubjectSwitch] = useTransition()
  const subjectMenuRef = useRef<HTMLDivElement | null>(null)

  useEffect(() => {
    if (!subjectMenuOpen) return

    function handlePointerDown(event: PointerEvent) {
      if (subjectMenuRef.current && !subjectMenuRef.current.contains(event.target as Node)) {
        setSubjectMenuOpen(false)
      }
    }
    function handleKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') setSubjectMenuOpen(false)
    }

    document.addEventListener('pointerdown', handlePointerDown)
    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.removeEventListener('pointerdown', handlePointerDown)
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [subjectMenuOpen])

  // 패싯 드롭다운 외부 클릭/Escape 닫기
  useEffect(() => {
    if (!openFacetKey) return

    function handlePointerDown(event: PointerEvent) {
      if (facetBarRef.current && !facetBarRef.current.contains(event.target as Node)) {
        setOpenFacetKey(null)
      }
    }
    function handleKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') setOpenFacetKey(null)
    }

    document.addEventListener('pointerdown', handlePointerDown)
    document.addEventListener('keydown', handleKeyDown)
    return () => {
      document.removeEventListener('pointerdown', handlePointerDown)
      document.removeEventListener('keydown', handleKeyDown)
    }
  }, [openFacetKey])

  // 패싯별 옵션과 개수 (내 소유 자료 전체 기준)
  const facetOptions = useMemo(() => {
    const optionMap = new Map<string, Map<string, number>>()
    for (const facet of LIBRARY_FACETS) {
      optionMap.set(facet.key, new Map())
    }
    for (const row of rows) {
      for (const facet of LIBRARY_FACETS) {
        const counts = optionMap.get(facet.key)!
        for (const value of new Set(facet.getValues(row))) {
          counts.set(value, (counts.get(value) ?? 0) + 1)
        }
      }
    }
    return optionMap
  }, [rows])

  const applyFacetSelections = (next: FacetSelections) => {
    const params = new URLSearchParams(window.location.search)
    params.delete('page')
    // 과목을 항상 명시해 파라미터 없는 URL의 자동 과목 결정(최근 구매 과목)과 충돌하지 않게 한다.
    params.set('subject', subject)
    for (const facet of LIBRARY_FACETS) {
      params.delete(facet.key)
      for (const value of next[facet.key] ?? []) {
        params.append(facet.key, value)
      }
    }
    window.history.pushState(null, '', `/library?${params.toString()}`)
  }

  const toggleFacetValue = (facetKey: string, value: string) => {
    const current = facetSelections[facetKey] ?? []
    const next = current.includes(value)
      ? current.filter((entry) => entry !== value)
      : [...current, value]
    applyFacetSelections({ ...facetSelections, [facetKey]: next })
  }

  const resetFilters = () => {
    setSearch('')
    setOpenFacetKey(null)
    applyFacetSelections({})
  }

  const activeChips = LIBRARY_FACETS.flatMap((facet) =>
    (facetSelections[facet.key] ?? []).map((value) => ({ facetKey: facet.key, value }))
  )

  const filteredRows = useMemo(() => {
    // 한글 NFC/NFD(맥 파일명 복붙) 불일치로 검색이 안 되는 문제를 막기 위해 양쪽 모두 NFC로 정규화해 비교한다.
    const keyword = search.trim().toLowerCase().normalize('NFC')
    const nextRows = rows.filter((row) => {
      for (const facet of LIBRARY_FACETS) {
        const selected = facetSelections[facet.key]
        if (selected?.length) {
          const values = facet.getValues(row)
          if (!selected.some((value) => values.includes(value))) return false
        }
      }
      if (keyword && !(`${row.title} ${row.categoryPath.map((node) => node.title).join(' ')} ${row.summary || ''}`.toLowerCase().normalize('NFC').includes(keyword))) {
        return false
      }
      return true
    })

    nextRows.sort((a, b) => {
      if (sort === 'name') {
        return a.title.localeCompare(b.title, 'ko')
      }
      return b.purchasedAt.localeCompare(a.purchasedAt)
    })

    return nextRows
  }, [rows, search, facetSelections, sort])

  const totalPages = Math.ceil(filteredRows.length / PAGE_SIZE)
  const safePage = Math.min(Math.max(page, 1), Math.max(totalPages, 1))
  const pagedRows = filteredRows.slice((safePage - 1) * PAGE_SIZE, safePage * PAGE_SIZE)

  // 다이얼로그 내용은 rows에서 파생 — refresh로 행이 갱신/소멸하면 자동 반영된다.
  const refundDialogRow = refundDialogItemId
    ? rows.find((row) => row.itemId === refundDialogItemId) ?? null
    : null

  useEffect(() => {
    // 행이 소멸해 암시적으로 닫힌 경우 stale id를 정리해 재등장 시 재열림을 막는다
    if (refundDialogItemId && !refundDialogRow) {
      setRefundDialogItemId(null)
    }
  }, [refundDialogItemId, refundDialogRow])

  const handleSubjectChange = (nextSubject: WorkspaceSubject) => {
    setSubjectMenuOpen(false)
    if (nextSubject === subject) return
    startSubjectSwitch(() => {
      router.push(`/library?subject=${nextSubject}`)
    })
  }

  const subjectLabel = SUBJECT_TABS.find((tab) => tab.value === subject)?.label ?? '영어'

  // companion: 차액 구매 기준 PDF 주문을 업그레이드 주문과 함께 신청(화면 판정은 아직 blocked — 서버가 다시 판정)
  // 접수되면 알림 창에 띄울 글을 돌려준다(실패하면 null). 창은 함께 신청하는 주문까지 끝난 뒤 한 번만 띄운다.
  const handleRefundRequest = async (target: RefundTarget, partial = false, companion = false): Promise<string | null> => {
    if (!partial && !companion && target.status !== 'available') {
      toast.error(target.reason ?? '현재 환불 신청할 수 없습니다.')
      return null
    }
    if (partial && !target.partialRefund) {
      toast.error('받지 않은 자료 환불을 신청할 수 없습니다.')
      return null
    }

    setRefundSubmitting(target.targetId)
    try {
      const response = await fetch('/api/market/refunds', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(partial && target.partialRefund
          ? {
            targetKind: target.targetKind,
            targetId: target.targetId,
            kind: 'partial',
            expectedCredits: target.partialRefund.amount,
            ...(target.partialRefund.priorRequestId ? { priorRequestId: target.partialRefund.priorRequestId } : {}),
          }
          : {
            targetKind: target.targetKind,
            targetId: target.targetId,
          }),
      })
      const result = await response.json().catch(() => null)

      if (!response.ok || !result?.success) {
        // 금액·대상이 바뀌었으면 최신 값으로 다시 보여 준다.
        if (result?.error?.code === 'AMOUNT_CHANGED') router.refresh()
        throw new Error(result?.error?.message ?? '환불 신청 처리에 실패했습니다.')
      }

      router.refresh()
      return companion ? `${target.label} 환불 신청도 접수되었습니다.` : '환불 신청이 접수되었습니다.'
    } catch (error) {
      toast.error(error instanceof Error ? error.message : '환불 신청 처리에 실패했습니다.')
      return null
    } finally {
      setRefundSubmitting(null)
    }
  }

  // 다운로드 API는 파일로 리다이렉트하기 전에 다운로드 이벤트를 기록하므로,
  // 클릭 후 잠시 뒤 서버 데이터를 다시 읽으면 환불 가능 여부가 즉시 반영된다.
  // (네트워크가 느린 경우를 대비해 한 번 더 갱신)
  const scheduleDownloadRefresh = () => {
    window.setTimeout(() => router.refresh(), 1500)
    window.setTimeout(() => router.refresh(), 4000)
  }

  return (
    // 바깥 폭·여백은 공통 틀(library/layout.tsx → 마이페이지 틀)이 준다.
    <div>
      <div className="flex flex-wrap items-center gap-2">
        <h1 className="text-2xl font-bold text-[var(--studio-ink)] sm:text-3xl">자료 보관함</h1>
        <div ref={subjectMenuRef} className="relative">
          <button
            type="button"
            aria-haspopup="true"
            aria-expanded={subjectMenuOpen}
            onClick={() => setSubjectMenuOpen((open) => !open)}
            className="inline-flex min-h-11 items-center gap-1 rounded-md px-1.5 text-2xl font-bold text-[var(--studio-primary)] outline-none hover:bg-[var(--studio-primary-soft)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] sm:text-3xl"
          >
            {subjectLabel}
            {isSubjectSwitching ? (
              <Loader2 aria-hidden="true" className="h-5 w-5 animate-spin" />
            ) : (
              <ChevronDown
                aria-hidden="true"
                className={`h-5 w-5 transition-transform ${subjectMenuOpen ? 'rotate-180' : ''}`}
              />
            )}
          </button>
          {subjectMenuOpen && (
            <div
              role="radiogroup"
              aria-label="과목 선택"
              className="absolute left-0 top-full z-20 mt-1 w-36 rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] py-2 shadow-[var(--studio-shadow-card)]"
            >
              {SUBJECT_TABS.map((tab) => {
                const selected = tab.value === subject
                return (
                  <button
                    key={tab.value}
                    type="button"
                    role="radio"
                    aria-checked={selected}
                    onClick={() => handleSubjectChange(tab.value)}
                    className="flex min-h-11 w-full items-center gap-2.5 px-4 text-left text-base font-medium text-[var(--studio-ink)] outline-none hover:bg-[var(--studio-background)] focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-[var(--studio-focus-ring)]"
                  >
                    <span
                      aria-hidden="true"
                      className={`grid size-4 shrink-0 place-items-center rounded-full border ${
                        selected ? 'border-[var(--studio-primary)]' : 'border-[var(--studio-control-border)]'
                      }`}
                    >
                      {selected && <span className="size-2 rounded-full bg-[var(--studio-primary)]" />}
                    </span>
                    {tab.label}
                  </button>
                )
              })}
            </div>
          )}
        </div>
      </div>

      {/* 28번(8-2 ⑦): 기한이 끝난 뒤 받기를 눌러 온 경우의 안내 띠(DB 문구) */}
      {downloadExpiredNotice ? (
        <p role="status" className="mt-4 break-keep rounded-[var(--studio-radius-control)] bg-[var(--studio-highlight-soft)] px-4 py-3 text-sm font-medium text-[var(--studio-ink)]">
          {downloadExpiredNotice}
        </p>
      ) : null}
      {/* 28번(8-2 ⑥): 목록 위 안내 한 줄(DB 문구) — 다운로드 기간이 시행 중일 때만 */}
      {downloadPeriodOn && downloadPeriodTexts?.libraryDownloadPeriodNotice ? (
        <p className="mt-3 break-keep text-sm leading-6 text-[var(--studio-muted)]">{downloadPeriodTexts.libraryDownloadPeriodNotice}</p>
      ) : null}

      <div
        aria-busy={isSubjectSwitching}
        className={isSubjectSwitching ? 'pointer-events-none opacity-50 transition-opacity' : 'transition-opacity'}
      >
      <div className="mt-6 flex flex-wrap items-center gap-2">
        <input
          type="search"
          value={search}
          onChange={(event) => {
            setSearch(event.target.value)
            setPage(1)
          }}
          placeholder="자료명·유형 검색"
          className={`${controlClassName} w-full sm:w-64`}
          aria-label="보관함 검색"
        />
        <select
          value={sort}
          onChange={(event) => {
            setSort(event.target.value as SortOption)
            setPage(1)
          }}
          className={`${controlClassName} studio-select sm:ml-auto`}
          aria-label="정렬"
        >
          <option value="latest">최근 구매 순</option>
          <option value="name">이름 순</option>
        </select>
      </div>

      {/* 17번: 필터 이름(DB)을 못 읽으면 필터 막대를 숨긴다(코드에 기본 이름을 두지 않음). */}
      {facetLabels ? (
        <div ref={facetBarRef} className="mt-3 flex flex-wrap items-center gap-2">
          {LIBRARY_FACETS.map((facet) => {
            const counts = facetOptions.get(facet.key) ?? new Map<string, number>()
            const options = Array.from(counts.entries()).sort((a, b) => a[0].localeCompare(b[0], 'ko'))
            const selectedCount = facetSelections[facet.key]?.length ?? 0
            // 선택지가 아예 없을 때만 비활성 (1개뿐이어도 열어서 확인·선택 가능)
            const disabled = options.length === 0 && selectedCount === 0
            const open = openFacetKey === facet.key
            return (
              <div key={facet.key} className="relative">
                <button
                  type="button"
                  disabled={disabled}
                  aria-haspopup="true"
                  aria-expanded={open}
                  onClick={() => setOpenFacetKey(open ? null : facet.key)}
                  className={`inline-flex min-h-10 items-center gap-1 rounded-lg border bg-[var(--studio-surface)] px-3.5 text-sm outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] ${
                    selectedCount > 0
                      ? 'border-[var(--studio-ink)] font-bold text-[var(--studio-ink)]'
                      : disabled
                        ? 'cursor-not-allowed border-[var(--studio-border)] font-medium text-[var(--studio-muted)] opacity-50'
                        : 'border-[var(--studio-control-border)] font-medium text-[var(--studio-muted)] hover:border-[var(--studio-ink)] hover:text-[var(--studio-ink)]'
                  }`}
                >
                  {facetLabels[facet.key]}
                  {selectedCount > 0 && <span>{selectedCount}</span>}
                  <ChevronDown
                    aria-hidden="true"
                    className={`h-4 w-4 transition-transform ${open ? 'rotate-180' : ''}`}
                  />
                </button>
                {open && (
                  <div className="absolute left-0 top-full z-20 mt-1 max-h-72 w-56 overflow-y-auto rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] py-2 shadow-[var(--studio-shadow-card)]">
                    {options.map(([value, count]) => {
                      const checked = facetSelections[facet.key]?.includes(value) ?? false
                      return (
                        <label
                          key={value}
                          className="flex min-h-10 cursor-pointer items-center gap-2.5 px-4 text-sm text-[var(--studio-ink)] hover:bg-[var(--studio-background)]"
                        >
                          <input
                            type="checkbox"
                            checked={checked}
                            onChange={() => toggleFacetValue(facet.key, value)}
                            className="size-4 accent-[var(--studio-primary)]"
                          />
                          <span className="min-w-0 flex-1 truncate">{value}</span>
                          <span className="text-xs text-[var(--studio-muted)]">{count}</span>
                        </label>
                      )
                    })}
                  </div>
                )}
              </div>
            )
          })}
        </div>
      ) : null}

      {(activeChips.length > 0 || search.trim() !== '') && (
        <div className="mt-3 flex flex-wrap items-center gap-x-5 gap-y-1 rounded-lg bg-black/5 px-4 py-2">
          {activeChips.map((chip) => (
            <button
              key={`${chip.facetKey}:${chip.value}`}
              type="button"
              onClick={() => toggleFacetValue(chip.facetKey, chip.value)}
              aria-label={`${chip.value} 필터 제거`}
              className="inline-flex min-h-9 items-center gap-1.5 rounded-md text-sm font-medium text-[var(--studio-text)] outline-none hover:text-[var(--studio-ink)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
            >
              {chip.value}
              <X aria-hidden="true" className="h-4 w-4" />
            </button>
          ))}
          <button
            type="button"
            onClick={resetFilters}
            className="ml-auto inline-flex min-h-9 items-center gap-1.5 rounded-md text-sm font-medium text-[var(--studio-text)] outline-none hover:text-[var(--studio-ink)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
          >
            <RotateCcw aria-hidden="true" className="h-4 w-4" />
            초기화
          </button>
        </div>
      )}

      {pagedRows.length === 0 ? (
        rows.length === 0 ? (
          // 솔북식 빈 보관함: 넉넉한 여백 가운데에 안내 문구만 표시
          <div className="flex min-h-[320px] items-center justify-center">
            <p className="break-keep text-[15px] text-[var(--studio-muted)]">
              아직 자료 보관함에 담긴 자료가 없어요.
            </p>
          </div>
        ) : (
          <div className="mt-6">
            <StudioEmptyState
              title="조건에 맞는 자료가 없습니다"
              description={emptyFilterHint ?? ''}
            />
          </div>
        )
      ) : (
        <ul className="mt-6 divide-y divide-[var(--studio-border)] rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)]">
          {pagedRows.map((row) => {
            const hasPendingRefund = row.refundTargets.some((target) => target.status === 'pending')
            const availableRefundTargets = row.refundTargets.filter((target) => (
              target.status === 'available' || (target.partialRefund !== null && partialRefundNotice !== null)
            ))
            const detailHref = row.detailAvailable
              ? `/items/${row.itemId}?subject=${subject}`
              : null
            const visibleV2Files = dedupeQuestionPdfFiles(row.v2DownloadFiles)
            const downloadLabels = getMarketDownloadButtonLabels(visibleV2Files)
            const legacyDownloads = [
              row.pdfAvailable && row.pdfDownloadUrl ? { key: 'pdf', label: 'PDF', url: row.pdfDownloadUrl } : null,
              row.hwpAvailable && row.hwpDownloadUrl ? { key: 'hwp', label: 'HWP', url: row.hwpDownloadUrl } : null,
              row.zipAvailable && row.zipDownloadUrl ? { key: 'zip', label: 'ZIP', url: row.zipDownloadUrl } : null,
            ].filter((entry): entry is { key: string; label: string; url: string } => entry !== null)
            // 다른 주문의 권한으로 받을 수 있는 파일은 환불 심사 중에도 열어 둔다(서버가 파일마다 판정해 준다).
            const hasBlockedDownload = visibleV2Files.some((file) => file.pendingRefundBlocked) || legacyDownloads.length > 0
            // 28번(6-1): 받기 전·받은 뒤 날짜 줄. 파일마다 기한이 다르면(주문이 여러 개) 이른 기한부터 버튼 이름을 붙여 줄을 나눈다.
            const periodLines = buildMarketDownloadPeriodLines(
              visibleV2Files.map((file) => ({ ...file, label: downloadLabels.get(file.id) ?? '' })),
              downloadPeriodTexts,
              { showUnlimited: downloadPeriodOn }
            )
            // 받기 전 줄이 있으면 단순 변심 환불을 낼 수 있는 마지막 날을 함께 보인다(지금 낼 수 있는 구매 건의 가장 이른 날 — 환불 창의 표시와 같은 값).
            const holdRefundableUntil = periodLines.some((line) => line.kind === 'hold')
              ? row.refundTargets
                .flatMap((target) => (target.status === 'available' && target.refundableUntil ? [target.refundableUntil] : []))
                .sort((a, b) => new Date(a).getTime() - new Date(b).getTime())[0] ?? null
              : null

            return (
              <li key={row.itemId} className="flex flex-wrap items-center gap-x-3 gap-y-2 px-4 py-4 sm:flex-nowrap sm:gap-4 sm:px-5">
                <LibraryCover src={row.thumbnailUrl} />
                <div className="min-w-0 flex-1">
                  {detailHref ? (
                    <Link
                      href={detailHref}
                      title={row.title}
                      className="line-clamp-2 sm:line-clamp-1 break-keep text-base font-semibold text-[var(--studio-ink)] hover:text-[var(--studio-primary)] outline-none focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)]"
                    >
                      {row.title}
                    </Link>
                  ) : (
                    <span title={row.title} className="line-clamp-2 sm:line-clamp-1 break-keep text-base font-semibold text-[var(--studio-ink)]">{row.title}</span>
                  )}
                </div>
                <div className="flex w-full flex-wrap items-center justify-start gap-2 sm:w-auto sm:max-w-[55%] sm:shrink-0 sm:justify-end">
                  {hasPendingRefund && (
                    <span className="inline-flex items-center rounded-full bg-[var(--studio-highlight)] px-2.5 py-0.5 text-xs font-semibold text-[var(--studio-ink)]">
                      {hasBlockedDownload ? '환불 심사 중 (다운로드 제한)' : '환불 심사 중'}
                    </span>
                  )}
                  {visibleV2Files.some((file) => file.downloadExpired) && <MarketDownloadExpiredBadge />}
                  {availableRefundTargets.length > 0 && (
                    <button
                      type="button"
                      onClick={() => setRefundDialogItemId(row.itemId)}
                      className={refundButtonClassName}
                    >
                      환불 신청
                    </button>
                  )}
                  {visibleV2Files.map((file) =>
                    isMarketDownloadFileBlocked(file) ? (
                      <span key={file.id} className={`${downloadButtonClassName} cursor-not-allowed opacity-50`}>
                        <FileTypeDocIcon code={file.fileTypeCode} />
                        {downloadLabels.get(file.id) ?? ''}
                      </span>
                    ) : (
                      <a
                        key={file.id}
                        href={file.downloadUrl}
                        // 처음 받는 주문이면(기간이 있는 주문) 확인 창을 먼저 띄운다. 그 밖에는 지금처럼 바로 받는다.
                        onClick={(event) => {
                          if (firstDownload.confirmIfFirst(event, file, { href: file.downloadUrl, label: downloadLabels.get(file.id) ?? '' })) return
                          scheduleDownloadRefresh()
                        }}
                        aria-label={`${downloadLabels.get(file.id) ?? ''} 다운로드`}
                        className={downloadButtonClassName}
                      >
                        <FileTypeDocIcon code={file.fileTypeCode} />
                        {downloadLabels.get(file.id) ?? ''}
                      </a>
                    )
                  )}
                  {legacyDownloads.map((entry) =>
                    hasPendingRefund ? (
                      <span key={entry.key} className={`${downloadButtonClassName} cursor-not-allowed opacity-50`}>
                        <FileTypeDocIcon code={entry.key} />
                        {entry.label}
                      </span>
                    ) : (
                      <a
                        key={entry.key}
                        href={entry.url}
                        onClick={scheduleDownloadRefresh}
                        aria-label={`${entry.label} 다운로드`}
                        className={downloadButtonClassName}
                      >
                        <FileTypeDocIcon code={entry.key} />
                        {entry.label}
                      </a>
                    )
                  )}
                  {periodLines.length > 0 ? (
                    <div className="w-full sm:text-right">
                      <MarketDownloadPeriodLines lines={periodLines} />
                      {holdRefundableUntil ? (
                        <p className="mt-0.5 text-xs leading-5 text-[var(--studio-muted)]">환불 신청 {formatMarketRefundLastDay(holdRefundableUntil)}</p>
                      ) : null}
                    </div>
                  ) : null}
                </div>
              </li>
            )
          })}
        </ul>
      )}

      <StudioListPagination page={safePage} pageSize={PAGE_SIZE} totalCount={filteredRows.length} onPageChange={setPage} onPageSizeChange={listQuery.setPageSize} />
      </div>

      {(() => {
        // 지금 신청하는 주문이 차액 구매(HWP) 주문이면, 그 주문 때문에 막힌 기준 PDF 주문(함께 신청)
        const upgradeBaseTargets = refundConfirmTarget?.targetKind === 'v2_order'
          ? (refundDialogRow?.refundTargets ?? []).filter((target) => (
            target.upgradeOrderIds.includes(refundConfirmTarget.targetId)
          ))
          : []
        return (
          <Dialog
            open={refundDialogRow !== null}
            onOpenChange={(open) => {
              if (!open) setRefundDialogItemId(null)
            }}
          >
            <StudioDialogPanel className="sm:max-w-md">
              <StudioDialogHeader>
                <StudioDialogTitle>환불 신청</StudioDialogTitle>
                <StudioDialogDescription>
                  {refundDialogRow?.title}
                </StudioDialogDescription>
              </StudioDialogHeader>
              <p className="text-sm text-[var(--studio-muted)]">
                환불할 구매 건을 선택하세요.
              </p>
              <ul className="space-y-3">
                {(refundDialogRow?.refundTargets ?? []).map((target) => (
                  <li
                    key={target.targetId}
                    className="rounded-lg border border-[var(--studio-border)] p-4"
                  >
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <div className="min-w-0">
                        <p className="break-keep text-sm font-semibold text-[var(--studio-ink)]">
                          {target.label}
                        </p>
                        <p className="mt-0.5 text-xs text-[var(--studio-muted)]">
                          구매일 {formatDate(target.purchasedAt)} · 환불 예정{' '}
                          {(target.status !== 'available' && target.partialRefund
                            ? target.partialRefund.amount
                            : target.requestedRefundCredits).toLocaleString()} 크레딧
                        </p>
                        {target.status !== 'available' && target.partialRefund ? (
                          <p className="mt-0.5 break-keep text-xs text-[var(--studio-muted)]">
                            받지 않은 자료: {target.partialRefund.targetTitles.join(' · ')}
                          </p>
                        ) : null}
                        {target.status === 'available' && target.refundableUntil ? (
                          <p className="mt-0.5 text-xs text-[var(--studio-muted)]">
                            환불 신청 {formatMarketRefundLastDay(target.refundableUntil)}
                          </p>
                        ) : target.status !== 'available' && target.partialRefund?.priorRequestId ? (
                          <p className="mt-0.5 break-keep text-xs text-[var(--studio-muted)]">
                            앞서 낸 신청 시각으로 기간을 판단합니다.
                          </p>
                        ) : target.status !== 'available' && target.partialRefund?.deadline ? (
                          <p className="mt-0.5 text-xs text-[var(--studio-muted)]">
                            받지 않은 자료 환불 신청 {formatMarketRefundLastDay(target.partialRefund.deadline)}
                          </p>
                        ) : null}
                      </div>
                      {target.status === 'available' ? (
                        <button
                          type="button"
                          disabled={refundSubmitting === target.targetId}
                          onClick={() => {
                            setIncludeUpgradeBase(true)
                            setRefundConfirmTarget(target)
                          }}
                          className={refundButtonClassName}
                        >
                          {refundSubmitting === target.targetId ? '신청 중…' : '이 건 환불 신청'}
                        </button>
                      ) : target.partialRefund && partialRefundNotice ? (
                        <button
                          type="button"
                          disabled={refundSubmitting === target.targetId}
                          onClick={() => setPartialConfirmTarget(target)}
                          className={refundButtonClassName}
                        >
                          {refundSubmitting === target.targetId ? '신청 중…' : '받지 않은 자료 환불'}
                        </button>
                      ) : target.status === 'pending' ? (
                        <span className="inline-flex items-center rounded-full bg-[var(--studio-background)] px-2.5 py-1 text-xs font-semibold text-[var(--studio-muted)]">
                          심사 중
                        </span>
                      ) : (
                        <span className="max-w-[12rem] break-keep text-right text-xs text-[var(--studio-muted)]">
                          {target.reason ?? '환불할 수 없는 구매 건입니다.'}
                        </span>
                      )}
                    </div>
                  </li>
                ))}
              </ul>

              <StudioAlertDialog
                open={refundConfirmTarget !== null}
                onOpenChange={(open) => !open && setRefundConfirmTarget(null)}
                title="환불을 신청할까요?"
                description={upgradeBaseTargets.length > 0 ? (
                  <span className="block space-y-2 text-left">
                    <span className="block">{refundConfirmTarget?.label}</span>
                    <label className="flex items-start gap-2 text-sm">
                      <input
                        type="checkbox"
                        className="mt-1"
                        checked={includeUpgradeBase}
                        onChange={(event) => setIncludeUpgradeBase(event.target.checked)}
                      />
                      <span className="break-keep">
                        이 차액 구매(HWP)의 기준이 된 PDF 주문({upgradeBaseTargets.map((target) => target.label).join(' · ')})도 함께 환불 신청합니다.
                      </span>
                    </label>
                  </span>
                ) : refundConfirmTarget?.label}
                cancelLabel="취소"
                confirmLabel="환불 신청"
                pending={refundSubmitting !== null}
                onConfirm={async () => {
                  if (!refundConfirmTarget) return
                  const succeeded = await handleRefundRequest(refundConfirmTarget)
                  const doneMessages = succeeded ? [succeeded] : []
                  // 업그레이드 주문이 대기 중이 된 바로 뒤 기준 PDF 주문을 신청한다(같은 때 신청 — 서버가 다시 판정).
                  if (succeeded && includeUpgradeBase) {
                    for (const baseTarget of upgradeBaseTargets) {
                      const baseDone = await handleRefundRequest(baseTarget, false, true)
                      if (baseDone) doneMessages.push(baseDone)
                    }
                  }
                  setRefundConfirmTarget(null)
                  if (succeeded) {
                    setRefundDialogItemId(null)
                    setRefundDoneMessages(doneMessages)
                  }
                }}
              />

              <StudioAlertDialog
                open={partialConfirmTarget !== null}
                onOpenChange={(open) => !open && setPartialConfirmTarget(null)}
                title="받지 않은 자료를 환불할까요?"
                description={partialConfirmTarget?.partialRefund ? (
                  <span className="block space-y-2 text-left">
                    <span className="block font-semibold text-[var(--studio-ink)]">
                      {partialConfirmTarget.partialRefund.targetTitles.join(' · ')} · {partialConfirmTarget.partialRefund.amount.toLocaleString()} 크레딧
                    </span>
                    <span className="block break-keep">{partialRefundNotice}</span>
                  </span>
                ) : undefined}
                cancelLabel="취소"
                confirmLabel="받지 않은 자료 환불 신청"
                pending={refundSubmitting !== null}
                onConfirm={async () => {
                  if (!partialConfirmTarget) return
                  const succeeded = await handleRefundRequest(partialConfirmTarget, true)
                  setPartialConfirmTarget(null)
                  if (succeeded) {
                    setRefundDialogItemId(null)
                    setRefundDoneMessages([succeeded])
                  }
                }}
              />
            </StudioDialogPanel>
          </Dialog>
        )
      })()}

      {/* 환불 신청 접수 알림: 확인을 눌러야 닫힌다(화면 구석 알림 대신) */}
      <StudioAlertDialog
        open={refundDoneMessages.length > 0}
        onOpenChange={(open) => !open && setRefundDoneMessages([])}
        title={refundDoneMessages[0] ?? ''}
        description={refundDoneMessages.length > 1 ? (
          <span className="block space-y-1">
            {refundDoneMessages.slice(1).map((message) => (
              <span key={message} className="block break-keep">{message}</span>
            ))}
          </span>
        ) : undefined}
        onConfirm={() => setRefundDoneMessages([])}
      />

      {firstDownload.dialog}
    </div>
  )
}
