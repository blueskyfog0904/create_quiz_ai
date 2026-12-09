import { notFound, redirect } from 'next/navigation'
import { listMarketItemReviewsForItem, type MarketReviewSort } from '@/lib/market-reviews-server'
import { getRequestAuthUserId } from '@/lib/request-auth'
import {
  getMarketBundlePublicSummary,
  getPublishedMarketItemById,
  listCompletedMarketPurchasesForItem,
  listMarketItemFiles,
  listMarketPassDownloadFilesForItem,
  listMarketSubproductDownloadFilesForUser,
  listMarketSubproductPublicSummaries,
  type MarketSubproductDownloadFile,
} from '@/lib/market-items-server'
import { countActiveMarketItemSamplePages } from '@/lib/market-sample-pages-server'
import { getCachedCategoryTree } from '@/lib/market-category-tree-cache'
import { isWorkspaceSubject } from '@/lib/workspace-subject'
import { getMarketPurchasePolicyView } from '@/lib/market-purchase-policy-server'
import { buildMarketPurchaseInfo } from '@/lib/market-purchase-info'
import { getSiteFooterContent } from '@/lib/footer-content-server'
import { getMarketItemDisplay } from '@/lib/market-item-options-server'
import { MarketMaterialDetail } from '@/app/preview/solvook-concept/_components/detail/market-material-detail'
import { getMarketPassCatalog, getMarketPassStatus, readMarketPassContent } from '@/lib/market-pass-server'
import { buildMarketPassItemDetailView } from '@/lib/market-pass-item-detail'

interface MarketItemDetailPageProps {
  params: Promise<{
    itemId: string
  }>
  searchParams: Promise<{
    subject?: string | string[]
    reviewSort?: string | string[]
    // 32번 8-1: 다운로드 route 의 회원권 막힘 303 이동 값(허용 목록 밖 값은 무시)
    passBlock?: string | string[]
  }>
}

// 32번 10-4: 회원권 값은 부가 정보다 — 읽지 못하면(DB 함수 오류 등) null 로 두고 지금 상세를 그대로 그린다.
function readPassValue<T>(label: string, promise: Promise<T>): Promise<T | null> {
  return promise.catch((error) => {
    console.error(`[item-detail] 회원권 ${label} 읽기 실패`, error instanceof Error ? error.message : error)
    return null
  })
}

function firstValue(value: string | string[] | undefined) {
  return Array.isArray(value) ? value[0] : value
}

// 주소의 과목이 없거나 상품 과목과 다르면 상품의 실제 과목 주소로 보낸다. 공개 상품이 아니면 404.
async function redirectToItemSubject(itemId: string): Promise<never> {
  const item = await getPublishedMarketItemById(itemId)
  if (!item) {
    notFound()
  }
  redirect(`/items/${itemId}?subject=${item.workspace_subject}`)
}

export default async function MarketItemDetailPage({
  params,
  searchParams,
}: MarketItemDetailPageProps) {
  // 미들웨어가 getUser() 검증 후 전달한 유저 id 를 재사용해 auth 서버 왕복을 줄인다.
  const [{ itemId }, resolvedSearchParams, userId] = await Promise.all([
    params,
    searchParams,
    getRequestAuthUserId(),
  ])
  const subjectParam = firstValue(resolvedSearchParams.subject)
  if (!isWorkspaceSubject(subjectParam)) {
    return redirectToItemSubject(itemId)
  }
  const subject = subjectParam
  const reviewSortParam = firstValue(resolvedSearchParams.reviewSort)
  const reviewSort: MarketReviewSort = reviewSortParam === 'helpful' ? 'helpful' : 'latest'

  // 19번: 상세 안내 문구·자료 정보 항목(DB 상품 표시 설정, 60초 캐시). 상품 상세에서만 읽는다(장바구니·결제 경로는 읽지 않음).
  // 읽지 못하면 null — 설정에 기대는 글(샘플 줄·샘플 버튼·자료 정보·요약·HWP+PDF 기본 안내)만 숨기고 담기·가격·전체구매 선택은 그대로.
  const displayPromise = getMarketItemDisplay().then((display) => display.detail).catch((error) => {
    console.error('[item-detail] 상품 표시 설정 읽기 실패', error instanceof Error ? error.message : error)
    return null
  })

  // 32번 10-4: 로그인 회원은 본인 회원권 상태, 비로그인은 판매 안내용 공개 목록(아래 조회와 함께 돈다)
  const passValuesPromise = Promise.all([
    userId ? readPassValue('상태', getMarketPassStatus(userId)) : Promise.resolve(null),
    userId ? Promise.resolve(null) : readPassValue('상품 목록', getMarketPassCatalog()),
    readMarketPassContent(),
  ])

  // item 조회가 workspace_subject = subject 로 필터되므로,
  // 나머지 조회를 subject 기준으로 함께 병렬 실행해도 결과가 동일하다.
  const [
    item,
    files,
    samplePageCount,
    subproducts,
    bundleOption,
    downloadFiles,
    purchases,
    reviews,
    categoryTree,
    purchasePolicy,
    footerContent,
  ] = await Promise.all([
    getPublishedMarketItemById(itemId, subject),
    listMarketItemFiles(itemId, false, subject),
    countActiveMarketItemSamplePages(itemId, subject),
    listMarketSubproductPublicSummaries(itemId, userId ?? undefined, subject),
    getMarketBundlePublicSummary(itemId, userId ?? undefined, subject),
    userId
      ? listMarketSubproductDownloadFilesForUser(userId, itemId, subject)
      : Promise.resolve([]),
    userId
      ? listCompletedMarketPurchasesForItem(userId, itemId, subject)
      : Promise.resolve([]),
    listMarketItemReviewsForItem(itemId, subject, { viewerId: userId, sort: reviewSort }),
    getCachedCategoryTree(),
    // 구매 고지 문구·환불 기간(읽지 못하면 null — 상세 고지 줄은 숨기고 구매 확인창의 구매 버튼은 막힘)
    getMarketPurchasePolicyView(),
    getSiteFooterContent(),
  ])

  if (!item) {
    return redirectToItemSubject(itemId)
  }
  const display = await displayPromise
  const [passStatus, passCatalog, passContent] = await passValuesPromise
  let passView = buildMarketPassItemDetailView({
    item,
    status: passStatus,
    catalog: passCatalog,
    content: passContent,
    passBlock: firstValue(resolvedSearchParams.passBlock),
  })
  // 회원권 유효 + 대상 상품이면 [회원권으로 받기] 파일 목록을 읽는다. 읽지 못하면 지금 구매 화면으로 둔다.
  let passFiles: MarketSubproductDownloadFile[] = []
  if (passView.covered) {
    const files = await readPassValue('파일 목록', listMarketPassDownloadFilesForItem(itemId, subject))
    if (files) {
      passFiles = files
    } else {
      passView = { ...passView, covered: false, notices: passView.notices.filter((notice) => notice.kind === 'passBlock') }
    }
  }
  if (!display && bundleOption && !bundleOption.label.trim()) {
    console.error('[item-detail] 전체구매 표시명과 기본 제목이 모두 없어 상품 제목을 씀', itemId)
  }

  return (
    <MarketMaterialDetail
      bundleOption={bundleOption}
      downloadFiles={downloadFiles}
      files={files}
      isLoggedIn={Boolean(userId)}
      item={item}
      purchases={purchases}
      reviews={reviews}
      reviewSort={reviewSort}
      samplePageCount={samplePageCount}
      subproducts={subproducts}
      categoryTree={categoryTree[subject]}
      purchasePolicy={purchasePolicy}
      purchaseInfo={buildMarketPurchaseInfo(footerContent)}
      display={display}
      passView={passView}
      passFiles={passFiles}
    />
  )
}
