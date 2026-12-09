import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/bypass'
import {
  buildRefundTargetSnapshotFromOrder,
  buildRefundTargetSnapshotFromPurchase,
  getMarketRefundEligibility,
  getMarketRefundPolicyCached,
  previewMarketPartialRefund,
  type MarketRefundRequestStatus,
} from '@/lib/market-refunds'
import { buildPendingMarketRefundScopes, isPendingRefundBlockingFile } from '@/lib/market-refund-rules'
import { describeMarketSubproductFileDownload } from '@/lib/market-purchase'
import { readDownloadPeriodPreviewOrders, type DownloadPeriodPreviewOrder } from '@/lib/checkout-consent-preview'
import { DEFAULT_WORKSPACE_SUBJECT, type WorkspaceSubject } from '@/lib/workspace-subject'
import {
  MARKET_IMAGES_BUCKET,
  MARKET_THUMBNAIL_EMBED,
  toMarketThumbnailUrl,
  type MarketThumbnailSource,
} from '@/lib/market-images'
import { buildCategoryTree, findCategoryPath, type MarketCategoryPathNode } from '@/lib/market-category-tree'
import type { Tables, TablesInsert, TablesUpdate } from '@/types/supabase'

type WithWorkspaceSubject = { workspace_subject: WorkspaceSubject }
type WithOptionalWorkspaceSubject = { workspace_subject?: WorkspaceSubject }

// 32번(연간 회원권) M1 열 market_items.pass_excluded('회원권 제외', 기본 false). 타입 파일(src/types/supabase.ts)을 다시 만들기 전이라
// 여기서 선택 열로 더한다 — 상품 조회는 '*' 로 읽어 DB 적용 뒤에만 값이 실리고, 그 전에는 없음(= 제외 아님)이다.
type MarketItemPassFields = { pass_excluded?: boolean }
export type MarketItem = Tables<'market_items'> & WithWorkspaceSubject & MarketItemPassFields
export type MarketItemFile = Tables<'market_item_files'> & WithWorkspaceSubject
export type MarketPurchase = Tables<'market_purchases'> & WithWorkspaceSubject
export type MarketDownloadEvent = Tables<'market_download_events'> & WithWorkspaceSubject
export type MarketItemViewEvent = Tables<'market_item_view_events'> & WithWorkspaceSubject
export type MarketSubproductCategory = Tables<'market_subproduct_categories'> & WithWorkspaceSubject
export type MarketFileType = Tables<'market_file_types'> & WithWorkspaceSubject
export type MarketItemSubproduct = Tables<'market_item_subproducts'> & WithWorkspaceSubject
export type MarketSubproductFile = Tables<'market_subproduct_files'> & WithWorkspaceSubject
export type MarketItemBundleOption = Tables<'market_item_bundle_options'> & WithWorkspaceSubject
export type MarketPurchaseOrder = Tables<'market_purchase_orders'> & WithWorkspaceSubject
export type MarketEntitlement = Tables<'market_entitlements'> & WithWorkspaceSubject
// 28번(계획 5절): 출처 주문의 다운로드 기한·처음 받은 시각·받은 뒤 일수를 함께 실은 권한(주문 열을 그대로 옮긴 값. 기한이 없으면 null).
export type MarketEntitlementWithDownloadPeriod = MarketEntitlement & {
  download_expires_at: string | null
  download_first_at: string | null
  download_after_days: number | null
}
export type MarketRefundRequest = Tables<'market_refund_requests'> & WithWorkspaceSubject

type MarketItemInsert = TablesInsert<'market_items'> & WithOptionalWorkspaceSubject & MarketItemPassFields

// 관리자 상품 화면용: 상품 이미지와 카테고리 항목 기본 이미지(표시 우선순위 D6의 1·2단계)
export interface MarketItemImageRef {
  id: string
  publicUrl: string
}
// 공개 상세용: 표시 우선순위(D6)로 고른 이미지 URL을 붙인다.
export type MarketPublishedItem = MarketItem & { thumbnailUrl: string | null }
type MarketItemPublicRow = Tables<'market_items'> & MarketThumbnailSource

export type MarketItemForAdmin = MarketItem & {
  thumbnailImage: MarketItemImageRef | null
  categoryDefaultImage: MarketItemImageRef | null
  // 관리자 목록에서만 채운다(판매 구성 요약). 단건 조회에는 없다.
  listSummary?: MarketItemAdminListSummary
}

export interface MarketItemAdminListSummary {
  subproductCount: number
  fileCount: number
  // 파일이 하나도 없는 판매 중 서브상품 수(공개 전 점검의 '모든 서브상품에 파일'과 같은 기준)
  emptySubproductCount: number
  minPriceCredits: number | null
  bundlePriceCredits: number | null
  samplePageCount: number
}
type MarketItemFileInsert = TablesInsert<'market_item_files'> & WithOptionalWorkspaceSubject
type MarketPurchaseInsert = TablesInsert<'market_purchases'> & WithOptionalWorkspaceSubject
type MarketDownloadEventInsert = TablesInsert<'market_download_events'> & WithOptionalWorkspaceSubject
type MarketItemViewEventInsert = TablesInsert<'market_item_view_events'> & WithOptionalWorkspaceSubject
type MarketSubproductCategoryInsert = TablesInsert<'market_subproduct_categories'> & WithOptionalWorkspaceSubject
type MarketSubproductCategoryUpdate = TablesUpdate<'market_subproduct_categories'> & WithOptionalWorkspaceSubject
type MarketFileTypeInsert = TablesInsert<'market_file_types'> & WithOptionalWorkspaceSubject
type MarketFileTypeUpdate = TablesUpdate<'market_file_types'> & WithOptionalWorkspaceSubject
type MarketItemSubproductInsert = TablesInsert<'market_item_subproducts'> & WithOptionalWorkspaceSubject
type MarketItemSubproductUpdate = TablesUpdate<'market_item_subproducts'> & WithOptionalWorkspaceSubject
type MarketSubproductFileInsert = TablesInsert<'market_subproduct_files'> & WithOptionalWorkspaceSubject
type MarketItemBundleOptionInsert = TablesInsert<'market_item_bundle_options'> & WithOptionalWorkspaceSubject
type MarketItemBundleOptionUpdate = TablesUpdate<'market_item_bundle_options'> & WithOptionalWorkspaceSubject

export interface MarketLibraryRefundTarget {
  targetKind: 'legacy_purchase' | 'v2_order'
  targetId: string
  label: string
  requestedRefundCredits: number
  purchasedAt: string
  // 환불 기간 설정을 읽지 못했으면 null
  refundableUntil: string | null
  downloadCount: number
  status: 'available' | 'blocked' | 'unavailable' | 'pending' | 'approved' | 'rejected' | 'canceled' | 'failed'
  reason: string | null
  // 8번: 패키지의 받지 않은 자료 환불(부분) 미리보기 — DB 판정과 같은 값. 신청할 수 없으면 null.
  partialRefund: {
    amount: number
    targetTitles: string[]
    deadline: string | null
    // 앞 신청이 '판정 근거 바뀜'으로 거부됐으면 그 id(재신청이 처음 신청 시각을 이어받음)
    priorRequestId: string | null
  } | null
  // 차액 구매(HWP)의 기준 PDF 주문이라 막혔으면 그 차액 구매 주문 id — 그 주문을 신청할 때 함께 신청한다.
  upgradeOrderIds: string[]
}

export interface MarketLibraryRow {
  itemId: string
  // 상세 페이지가 열리는 상품(공개·활성·미삭제)인지. 아니면 화면에서 상세 링크를 걸지 않는다.
  detailAvailable: boolean
  // 상품이 연결된 카테고리 칸 id(미지정·상품 없음이면 null)
  categoryId: string | null
  // depth1 → 연결 칸까지의 경로. 칸이 비활성이거나 공개 트리에 없으면 빈 배열.
  categoryPath: MarketCategoryPathNode[]
  title: string
  summary: string | null
  examYear: number | null
  gradeLevel: string | null
  purchasedAt: string
  lastDownloadedAt: string | null
  pdfOwned: boolean
  hwpOwned: boolean
  zipOwned: boolean
  pdfPurchasedAt: string | null
  hwpPurchasedAt: string | null
  zipPurchasedAt: string | null
  pdfDownloadUrl: string | null
  hwpDownloadUrl: string | null
  zipDownloadUrl: string | null
  pdfAvailable: boolean
  hwpAvailable: boolean
  zipAvailable: boolean
  pdfFileName: string | null
  hwpFileName: string | null
  zipFileName: string | null
  v2BundleOwned: boolean
  v2OwnedLabels: string[]
  v2DownloadFiles: MarketSubproductDownloadFile[]
  refundTargets: MarketLibraryRefundTarget[]
  // 어드민이 등록한 외부 썸네일 URL. 없으면 화면에서 목록 행과 같은 점선 박스를 보인다.
  thumbnailUrl: string | null
}

export interface MarketSubproductPublicFileType {
  id: string
  code: string
  label: string
  extension: string
}

export interface MarketSubproductPublicSummary {
  id: string
  itemId: string
  categoryId: string
  categoryName: string
  categorySlug: string
  title: string
  description: string | null
  purchaseNoticeLabel: string | null
  purchaseNoticeText: string | null
  priceCredits: number
  sortOrder: number
  fileCount: number
  fileTypes: MarketSubproductPublicFileType[]
  // 구매 전에도 보이는 포함 파일 이름(확장자 제외). 저장 경로·크기 등 다른 파일 정보는 내보내지 않는다.
  files: { id: string; name: string }[]
  owned: boolean
  // 소유 근거: 번들(scope=item) 소유는 'item', 서브상품 단건 소유는 'subproduct'. 둘 다면 'item' 우선.
  ownedScope: 'item' | 'subproduct' | null
  // PDF 서브상품 소유자가 HWP 서브상품을 차액으로 구매할 수 있을 때의 차액 표시가. 조건 미충족 시 null.
  upgradePriceCredits: number | null
  purchasedAt: string | null
}

export interface MarketBundlePublicSummary {
  id: string
  itemId: string
  label: string
  description: string | null
  priceCredits: number
  owned: boolean
  purchasedAt: string | null
}

export interface MarketSubproductDownloadFile {
  id: string
  itemId: string
  subproductId: string
  // 서브상품 카테고리 슬러그 (question_pdf/question_hwp 등). 비활성 서브상품 등 매핑 실패 시 null —
  // 소비처의 중복 제거는 null이면 '숨기지 않음'으로 퇴화한다(fail-safe).
  categorySlug: string | null
  subproductTitle: string
  fileTypeCode: string
  fileTypeLabel: string
  originalFileName: string
  downloadUrl: string
  // 이 파일을 받을 수 있는 권한의 주문이 모두 환불 심사 중이라 지금은 받을 수 없다(자료 보관함·상품 상세에서 채운다).
  pendingRefundBlocked?: boolean
  // 28번(계획 5절 #3·#4): 다운로드 기간. 판정은 다운로드 route 와 같은 함수(market-purchase.ts)로 한다(자료 보관함·상품 상세에서 채운다).
  // 받기가 붙을 주문의 기한(기한 없는 주문이면 null). 받을 수 있는 권한이 없으면 덮는 권한 중 가장 늦은 기한.
  downloadExpiresAt?: string | null
  // 받기가 붙을 주문이 이미 처음 받은 주문인지. false 이고 downloadAfterDays 가 숫자면 처음 받기 확인 창 대상이다.
  downloadStarted?: boolean
  // 덮는 권한이 모두 기한이 지나 받을 수 없다(환불 심사 중인 주문이 이 파일을 막고 있으면 pendingRefundBlocked 가 먼저다).
  downloadExpired?: boolean
  // 받기가 붙을 주문에 고정된 받은 뒤 일수(기간 없는 주문이면 null) — '지금 받으면 N월 N일까지' 계산용
  downloadAfterDays?: number | null
}

// 28번 12-3: 개발 전용 미리보기 파일이 있으면 그 주문의 기한을 화면용 값에만 덮는다(상품 상세·자료 보관함 목록 함수 두 곳에서만 부른다).
function applyDownloadPeriodPreview<T extends { source_order_id: string | null; download_expires_at: string | null; download_first_at: string | null; download_after_days: number | null }>(
  entitlements: T[],
  previewOrders: Map<string, DownloadPeriodPreviewOrder> | null
): T[] {
  if (!previewOrders) return entitlements
  return entitlements.map((entitlement) => {
    const preview = entitlement.source_order_id ? previewOrders.get(entitlement.source_order_id) : undefined
    return preview
      ? { ...entitlement, download_expires_at: preview.downloadExpiresAt, download_first_at: preview.downloadFirstAt, download_after_days: preview.downloadAfterDays }
      : entitlement
  })
}

function normalizeWorkspaceSubject(value?: string | null): WorkspaceSubject {
  return value === 'korean' ? 'korean' : DEFAULT_WORKSPACE_SUBJECT
}

function getMarketAssetKindLabel(assetKind: string) {
  if (assetKind === 'pdf') return '문제(PDF)'
  if (assetKind === 'hwp') return '문제(HWP)'
  if (assetKind === 'zip') return 'ZIP'
  return assetKind
}

function withWorkspaceSubject<T extends object>(row: T | null): (T & WithWorkspaceSubject) | null {
  if (!row) {
    return null
  }

  return {
    ...row,
    workspace_subject: normalizeWorkspaceSubject((row as { workspace_subject?: string | null }).workspace_subject),
  }
}

function withWorkspaceSubjects<T extends object>(rows: T[] | null | undefined): Array<T & WithWorkspaceSubject> {
  return (rows ?? []).map((row) => ({
    ...row,
    workspace_subject: normalizeWorkspaceSubject((row as { workspace_subject?: string | null }).workspace_subject),
  }))
}

function applyWorkspaceSubjectFilter<T>(query: T, workspaceSubject?: WorkspaceSubject): T {
  if (!workspaceSubject) {
    return query
  }

  return (query as { eq: (column: string, value: WorkspaceSubject) => T }).eq('workspace_subject', workspaceSubject)
}

function assertMatchingWorkspaceSubject(
  label: string,
  expectedSubject: WorkspaceSubject,
  actualSubject: WorkspaceSubject
) {
  if (expectedSubject !== actualSubject) {
    throw new Error(`${label}의 작업 공간이 일치하지 않습니다.`)
  }
}

function getAdminSupabase() {
  return createAdminClient()
}

// 임베드 한 번으로 이미지 경로를 함께 읽는다(N+1 없음).
const MARKET_ITEM_ADMIN_SELECT = '*, thumbnail_image:market_images(id, storage_path), category_item:market_category_items(default_image:effective_default_image(id, storage_path))'

// 관리자 목록 전용: 판매 구성 요약에 필요한 값만 함께 읽는다.
const MARKET_ITEM_ADMIN_LIST_SELECT = `${MARKET_ITEM_ADMIN_SELECT}, subproducts:market_item_subproducts(is_active, deleted_at, price_credits, files:market_subproduct_files(is_active, deleted_at)), bundle_options:market_item_bundle_options(is_active, price_credits), sample_pages:market_item_sample_pages(is_active, deleted_at)`

type MarketImagePathRow = { id: string; storage_path: string } | null
type MarketItemAdminRow = Tables<'market_items'> & {
  thumbnail_image: MarketImagePathRow
  category_item: { default_image: MarketImagePathRow } | null
}
type MarketItemAdminListRow = MarketItemAdminRow & {
  subproducts: { is_active: boolean; deleted_at: string | null; price_credits: number; files: { is_active: boolean; deleted_at: string | null }[] }[] | null
  bundle_options: { is_active: boolean; price_credits: number }[] | { is_active: boolean; price_credits: number } | null
  sample_pages: { is_active: boolean; deleted_at: string | null }[] | null
}

function buildMarketItemAdminListSummary(row: MarketItemAdminListRow): MarketItemAdminListSummary {
  const subproducts = (row.subproducts ?? []).filter((subproduct) => subproduct.is_active && !subproduct.deleted_at)
  const fileCounts = subproducts.map((subproduct) => (subproduct.files ?? []).filter((file) => file.is_active && !file.deleted_at).length)
  const bundle = (Array.isArray(row.bundle_options) ? row.bundle_options : row.bundle_options ? [row.bundle_options] : [])
    .find((option) => option.is_active)
  return {
    subproductCount: subproducts.length,
    fileCount: fileCounts.reduce((sum, count) => sum + count, 0),
    emptySubproductCount: fileCounts.filter((count) => count === 0).length,
    minPriceCredits: subproducts.length > 0 ? Math.min(...subproducts.map((subproduct) => subproduct.price_credits)) : null,
    bundlePriceCredits: bundle ? bundle.price_credits : null,
    samplePageCount: (row.sample_pages ?? []).filter((page) => page.is_active && !page.deleted_at).length,
  }
}

function toMarketItemForAdmin(supabase: ReturnType<typeof getAdminSupabase>, row: MarketItemAdminRow): MarketItemForAdmin {
  const { thumbnail_image: thumbnailImage, category_item: categoryItem, ...item } = row
  const toRef = (image: MarketImagePathRow) => (image
    ? { id: image.id, publicUrl: supabase.storage.from(MARKET_IMAGES_BUCKET).getPublicUrl(image.storage_path).data.publicUrl }
    : null)
  return {
    ...item,
    workspace_subject: normalizeWorkspaceSubject(item.workspace_subject),
    thumbnailImage: toRef(thumbnailImage),
    categoryDefaultImage: toRef(categoryItem?.default_image ?? null),
  }
}

// 17번 DB 잠금 트리거(MARKET_IDENTIFIER_LOCKED)가 거절하면 앱 잠금과 같은 문구로 알린다.
const MARKET_IDENTIFIER_LOCKED_ERROR = 'MARKET_IDENTIFIER_LOCKED'
const SUBPRODUCT_CATEGORY_SLUG_LOCKED_MESSAGE = '서브상품 카테고리의 slug는 만든 뒤에 바꿀 수 없습니다. 이름만 바꿔 주세요.'
const FILE_TYPE_CODE_LOCKED_MESSAGE = '파일 유형의 코드는 만든 뒤에 바꿀 수 없습니다. 표시명만 바꿔 주세요.'

function normalizeText(value?: string | null) {
  return value?.normalize('NFC').trim() ?? ''
}

function normalizeNullableText(value?: string | null) {
  const normalized = normalizeText(value)
  return normalized.length > 0 ? normalized : null
}

function resolveMarketSubproductDisplayTitle(categoryName?: string | null, fallbackTitle?: string | null) {
  return normalizeText(categoryName) || normalizeText(fallbackTitle) || '서브상품'
}

function ensureNonNegativeInteger(value: number | null | undefined, label: string) {
  if (value === null || value === undefined || !Number.isInteger(value) || value < 0) {
    throw new Error(`${label}은(는) 0 이상의 정수여야 합니다.`)
  }
}

function validateMarketItemInput(input: {
  title?: string | null
  pdf_price?: number | null
  hwp_price?: number | null
  zip_price?: number | null
}) {
  const title = normalizeText(input.title)
  if (!title) {
    throw new Error('상품 제목을 입력해주세요.')
  }

  if (title.length > 120) {
    throw new Error('상품 제목은 120자 이하로 입력해주세요.')
  }

  ensureNonNegativeInteger(input.pdf_price ?? 0, 'PDF 가격')
  ensureNonNegativeInteger(input.hwp_price ?? 0, 'HWP 가격')
  ensureNonNegativeInteger(input.zip_price ?? 0, 'ZIP 가격')

  return {
    title,
    pdfPrice: input.pdf_price ?? 0,
    hwpPrice: input.hwp_price ?? 0,
    zipPrice: input.zip_price ?? 0,
  }
}

// categoryIds가 있으면 그 칸들(보통 한 칸과 하위 칸 전체)에 연결된 상품만 돌려준다.
export async function listMarketItemsForAdmin(
  { workspaceSubject, categoryIds }: { workspaceSubject?: WorkspaceSubject; categoryIds?: string[] } = {}
): Promise<MarketItemForAdmin[]> {
  if (categoryIds && categoryIds.length === 0) {
    return []
  }

  const supabase = getAdminSupabase()
  let query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_items')
      .select(MARKET_ITEM_ADMIN_LIST_SELECT)
      .is('deleted_at', null)
      .order('created_at', { ascending: false }),
    workspaceSubject
  )

  if (categoryIds) {
    query = query.in('category_item_id', categoryIds)
  }

  const { data, error } = await query.returns<MarketItemAdminListRow[]>()

  if (error) {
    throw new Error(error.message)
  }

  return (data ?? []).map(({ subproducts, bundle_options: bundleOptions, sample_pages: samplePages, ...row }) => ({
    ...toMarketItemForAdmin(supabase, row),
    listSummary: buildMarketItemAdminListSummary({ ...row, subproducts, bundle_options: bundleOptions, sample_pages: samplePages }),
  }))
}

export async function getMarketItemByIdForAdmin(id: string, workspaceSubject?: WorkspaceSubject): Promise<MarketItemForAdmin | null> {
  const supabase = getAdminSupabase()
  const { data, error } = await applyWorkspaceSubjectFilter(
    supabase
      .from('market_items')
      .select(MARKET_ITEM_ADMIN_SELECT)
      .eq('id', id),
    workspaceSubject
  ).returns<MarketItemAdminRow[]>().maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return data ? toMarketItemForAdmin(supabase, data) : null
}

export async function listMarketSubproductCategoriesForAdmin(
  workspaceSubject: WorkspaceSubject = DEFAULT_WORKSPACE_SUBJECT
): Promise<MarketSubproductCategory[]> {
  const supabase = getAdminSupabase()
  const { data, error } = await supabase
    .from('market_subproduct_categories')
    .select('*')
    .eq('workspace_subject', workspaceSubject)
    .is('deleted_at', null)
    .order('sort_order', { ascending: true })
    .order('name', { ascending: true })

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function createMarketSubproductCategory(input: {
  workspaceSubject: WorkspaceSubject
  name: string
  slug: string
  description?: string | null
  sortOrder?: number
  isActive?: boolean
}): Promise<MarketSubproductCategory> {
  const supabase = getAdminSupabase()
  const name = normalizeText(input.name)
  const slug = normalizeText(input.slug)

  if (!name || !slug) {
    throw new Error('서브상품 카테고리 이름과 슬러그를 입력해주세요.')
  }

  const payload: MarketSubproductCategoryInsert = {
    workspace_subject: input.workspaceSubject,
    name,
    slug,
    description: normalizeNullableText(input.description),
    sort_order: input.sortOrder ?? 0,
    is_active: input.isActive ?? true,
  }

  const { data, error } = await supabase
    .from('market_subproduct_categories')
    .insert(payload as TablesInsert<'market_subproduct_categories'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

async function getMarketSubproductCategoryById(
  id: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketSubproductCategory | null> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_subproduct_categories')
      .select('*')
      .eq('id', id)
      .is('deleted_at', null),
    workspaceSubject
  )

  const { data, error } = await query.maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function updateMarketSubproductCategory(
  id: string,
  input: {
    workspaceSubject?: WorkspaceSubject
    name?: string | null
    slug?: string | null
    description?: string | null
    sortOrder?: number
    isActive?: boolean
  }
): Promise<MarketSubproductCategory> {
  const supabase = getAdminSupabase()
  const existing = await getMarketSubproductCategoryById(id, input.workspaceSubject)
  if (!existing) {
    throw new Error('수정할 서브상품 카테고리를 찾을 수 없습니다.')
  }

  // slug는 화면 로직(question_hwp·question_pdf 등)이 기대는 식별값이라 만든 뒤에는 바꿀 수 없다.
  if (input.slug !== undefined && normalizeText(input.slug) !== existing.slug) {
    throw new Error('서브상품 카테고리의 slug는 만든 뒤에 바꿀 수 없습니다. 이름만 바꿔 주세요.')
  }

  const payload: MarketSubproductCategoryUpdate = {}
  if (input.name !== undefined) payload.name = normalizeText(input.name)
  if (input.description !== undefined) payload.description = normalizeNullableText(input.description)
  if (input.sortOrder !== undefined) payload.sort_order = input.sortOrder
  if (input.isActive !== undefined) payload.is_active = input.isActive

  const { data, error } = await supabase
    .from('market_subproduct_categories')
    .update(payload as TablesUpdate<'market_subproduct_categories'>)
    .eq('id', id)
    .eq('workspace_subject', existing.workspace_subject)
    .select('*')
    .single()

  if (error) {
    // 17번: DB 잠금 트리거(slug·과목 변경 거절)도 앱 잠금과 같은 문구로 알린다.
    if (error.message.includes(MARKET_IDENTIFIER_LOCKED_ERROR)) throw new Error(SUBPRODUCT_CATEGORY_SLUG_LOCKED_MESSAGE)
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function deleteMarketSubproductCategory(
  id: string,
  workspaceSubject?: WorkspaceSubject
): Promise<void> {
  const supabase = getAdminSupabase()
  const existing = await getMarketSubproductCategoryById(id, workspaceSubject)
  if (!existing) {
    throw new Error('삭제할 서브상품 카테고리를 찾을 수 없습니다.')
  }

  const { data: referencedRows, error: referencedError } = await supabase
    .from('market_item_subproducts')
    .select('id')
    .eq('category_id', id)
    .eq('workspace_subject', existing.workspace_subject)
    .is('deleted_at', null)
    .limit(1)

  if (referencedError) {
    throw new Error(referencedError.message)
  }

  if ((referencedRows ?? []).length > 0) {
    throw new Error('사용 중인 서브상품 카테고리는 삭제할 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_subproduct_categories')
    .update({ is_active: false, deleted_at: new Date().toISOString() })
    .eq('id', id)
    .eq('workspace_subject', existing.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export async function listMarketFileTypesForAdmin(
  workspaceSubject: WorkspaceSubject = DEFAULT_WORKSPACE_SUBJECT
): Promise<MarketFileType[]> {
  const supabase = getAdminSupabase()
  const { data, error } = await supabase
    .from('market_file_types')
    .select('*')
    .eq('workspace_subject', workspaceSubject)
    .is('deleted_at', null)
    .order('sort_order', { ascending: true })
    .order('label', { ascending: true })

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function createMarketFileType(input: {
  workspaceSubject: WorkspaceSubject
  code: string
  label: string
  extension: string
  mimeAllowlist?: string[]
  sortOrder?: number
  isActive?: boolean
}): Promise<MarketFileType> {
  const supabase = getAdminSupabase()
  const code = normalizeText(input.code).toLowerCase()
  const label = normalizeText(input.label)
  const extension = normalizeText(input.extension).toLowerCase()

  if (!code || !label || !extension) {
    throw new Error('파일 유형 코드, 라벨, 확장자를 입력해주세요.')
  }

  const payload: MarketFileTypeInsert = {
    workspace_subject: input.workspaceSubject,
    code,
    label,
    extension,
    mime_allowlist: input.mimeAllowlist ?? [],
    sort_order: input.sortOrder ?? 0,
    is_active: input.isActive ?? true,
  }

  const { data, error } = await supabase
    .from('market_file_types')
    .insert(payload as TablesInsert<'market_file_types'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function getMarketFileTypeById(id: string, workspaceSubject?: WorkspaceSubject): Promise<MarketFileType | null> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_file_types')
      .select('*')
      .eq('id', id)
      .is('deleted_at', null),
    workspaceSubject
  )

  const { data, error } = await query.maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function updateMarketFileType(
  id: string,
  input: {
    workspaceSubject?: WorkspaceSubject
    code?: string | null
    label?: string | null
    extension?: string | null
    mimeAllowlist?: string[]
    sortOrder?: number
    isActive?: boolean
  }
): Promise<MarketFileType> {
  const supabase = getAdminSupabase()
  const existing = await getMarketFileTypeById(id, input.workspaceSubject)
  if (!existing) {
    throw new Error('수정할 파일 유형을 찾을 수 없습니다.')
  }

  const nextCode = input.code === undefined ? existing.code : normalizeText(input.code).toLowerCase()
  // code는 화면 로직(pdf·hwp·zip)이 기대는 식별값이라 사용 여부와 상관없이 만든 뒤에는 바꿀 수 없다.
  if (nextCode !== existing.code) {
    throw new Error('파일 유형의 코드는 만든 뒤에 바꿀 수 없습니다. 표시명만 바꿔 주세요.')
  }
  const nextExtension = input.extension === undefined ? existing.extension : normalizeText(input.extension).toLowerCase()
  const nextMimeAllowlist = input.mimeAllowlist === undefined ? existing.mime_allowlist : input.mimeAllowlist
  const identityChanged = nextCode !== existing.code ||
    nextExtension !== existing.extension ||
    JSON.stringify(nextMimeAllowlist) !== JSON.stringify(existing.mime_allowlist)

  if (identityChanged) {
    const { data: referencedRows, error: referencedError } = await supabase
      .from('market_subproduct_files')
      .select('id')
      .eq('file_type_id', id)
      .eq('workspace_subject', existing.workspace_subject)
      .is('deleted_at', null)
      .limit(1)

    if (referencedError) {
      throw new Error(referencedError.message)
    }

    if ((referencedRows ?? []).length > 0) {
      throw new Error('사용 중인 파일 유형의 code, extension, mime_allowlist는 변경할 수 없습니다.')
    }
  }

  const payload: MarketFileTypeUpdate = {}
  if (input.label !== undefined) payload.label = normalizeText(input.label)
  if (input.extension !== undefined) payload.extension = nextExtension
  if (input.mimeAllowlist !== undefined) payload.mime_allowlist = nextMimeAllowlist
  if (input.sortOrder !== undefined) payload.sort_order = input.sortOrder
  if (input.isActive !== undefined) payload.is_active = input.isActive

  const { data, error } = await supabase
    .from('market_file_types')
    .update(payload as TablesUpdate<'market_file_types'>)
    .eq('id', id)
    .eq('workspace_subject', existing.workspace_subject)
    .select('*')
    .single()

  if (error) {
    // 17번: DB 잠금 트리거(code·과목 변경 거절)도 앱 잠금과 같은 문구로 알린다.
    if (error.message.includes(MARKET_IDENTIFIER_LOCKED_ERROR)) throw new Error(FILE_TYPE_CODE_LOCKED_MESSAGE)
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function deleteMarketFileType(id: string, workspaceSubject?: WorkspaceSubject): Promise<void> {
  const supabase = getAdminSupabase()
  const existing = await getMarketFileTypeById(id, workspaceSubject)
  if (!existing) {
    throw new Error('삭제할 파일 유형을 찾을 수 없습니다.')
  }

  const { data: referencedRows, error: referencedError } = await supabase
    .from('market_subproduct_files')
    .select('id')
    .eq('file_type_id', id)
    .eq('workspace_subject', existing.workspace_subject)
    .is('deleted_at', null)
    .limit(1)

  if (referencedError) {
    throw new Error(referencedError.message)
  }

  if ((referencedRows ?? []).length > 0) {
    throw new Error('사용 중인 파일 유형은 삭제할 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_file_types')
    .update({ is_active: false, deleted_at: new Date().toISOString() })
    .eq('id', id)
    .eq('workspace_subject', existing.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export async function listMarketItemSubproductsForAdmin(
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketItemSubproduct[]> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  const { data, error } = await supabase
    .from('market_item_subproducts')
    .select('*')
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .is('deleted_at', null)
    .order('sort_order', { ascending: true })
    .order('created_at', { ascending: true })

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function getMarketItemSubproductById(
  itemId: string,
  subproductId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketItemSubproduct | null> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  const { data, error } = await supabase
    .from('market_item_subproducts')
    .select('*')
    .eq('id', subproductId)
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .is('deleted_at', null)
    .maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

// 8번: 한 상품에 같은 분류의 활성 서브상품은 하나(uq_market_item_subproducts_active_category — 패키지 구성·환불 판정 기준)
export class MarketSubproductCategoryConflictError extends Error {
  constructor() {
    super('같은 분류의 자료가 이미 있습니다. 기존 자료를 숨긴 뒤 추가해 주세요.')
    this.name = 'MarketSubproductCategoryConflictError'
  }
}

function throwIfSubproductCategoryConflict(error: { code?: string; message?: string; details?: string | null }) {
  if (error.code === '23505' && `${error.message ?? ''} ${error.details ?? ''}`.includes('uq_market_item_subproducts_active_category')) {
    throw new MarketSubproductCategoryConflictError()
  }
}

// 19번 Q6: 새 서브상품 순서 = 지우지 않은 서브상품의 max(sort_order) + 10(없으면 10). 순서 저장(10·20·30…) 뒤에 더해도 맨 뒤에 온다.
export function nextMarketItemSubproductSortOrder(sortOrders: number[]): number {
  return sortOrders.length > 0 ? Math.max(...sortOrders) + 10 : 10
}

async function getNextMarketItemSubproductSortOrder(itemId: string, workspaceSubject: WorkspaceSubject): Promise<number> {
  const { data, error } = await getAdminSupabase()
    .from('market_item_subproducts')
    .select('sort_order')
    .eq('item_id', itemId)
    .eq('workspace_subject', workspaceSubject)
    .is('deleted_at', null)
    .order('sort_order', { ascending: false })
    .limit(1)

  if (error) {
    throw new Error(error.message)
  }

  return nextMarketItemSubproductSortOrder((data ?? []).map((row) => row.sort_order))
}

export async function createMarketItemSubproduct(input: {
  itemId: string
  workspaceSubject?: WorkspaceSubject
  categoryId: string
  description?: string | null
  purchaseNoticeLabel?: string | null
  purchaseNoticeText?: string | null
  priceCredits?: number
  sortOrder?: number
  isActive?: boolean
}): Promise<MarketItemSubproduct> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(input.itemId, input.workspaceSubject)
  if (!item) {
    throw new Error('서브상품을 연결할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const category = await getMarketSubproductCategoryById(input.categoryId, item.workspace_subject)
  if (!category) {
    throw new Error('서브상품 카테고리를 찾을 수 없습니다.')
  }
  assertMatchingWorkspaceSubject('서브상품 카테고리', item.workspace_subject, category.workspace_subject)

  ensureNonNegativeInteger(input.priceCredits ?? 0, '서브상품 가격')
  // 19번 Q6: 순서를 주지 않으면 그 상품의 맨 뒤(지우지 않은 서브상품 max(sort_order) + 10, 없으면 10)
  const sortOrder = input.sortOrder ?? await getNextMarketItemSubproductSortOrder(item.id, item.workspace_subject)

  const payload: MarketItemSubproductInsert = {
    item_id: item.id,
    workspace_subject: item.workspace_subject,
    category_id: category.id,
    title: category.name,
    description: normalizeNullableText(input.description),
    purchase_notice_label: normalizeNullableText(input.purchaseNoticeLabel),
    purchase_notice_text: normalizeNullableText(input.purchaseNoticeText),
    price_credits: input.priceCredits ?? 0,
    sort_order: sortOrder,
    is_active: input.isActive ?? true,
  }

  const { data, error } = await supabase
    .from('market_item_subproducts')
    .insert(payload as TablesInsert<'market_item_subproducts'>)
    .select('*')
    .single()

  if (error) {
    throwIfSubproductCategoryConflict(error)
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function updateMarketItemSubproduct(
  itemId: string,
  subproductId: string,
  input: {
    workspaceSubject?: WorkspaceSubject
    categoryId?: string
    description?: string | null
    purchaseNoticeLabel?: string | null
    purchaseNoticeText?: string | null
    priceCredits?: number
    sortOrder?: number
    isActive?: boolean
  }
): Promise<MarketItemSubproduct> {
  const supabase = getAdminSupabase()
  const existing = await getMarketItemSubproductById(itemId, subproductId, input.workspaceSubject)
  if (!existing) {
    throw new Error('수정할 서브상품을 찾을 수 없습니다.')
  }

  const payload: MarketItemSubproductUpdate = {}
  if (input.categoryId !== undefined) {
    const category = await getMarketSubproductCategoryById(input.categoryId, existing.workspace_subject)
    if (!category) {
      throw new Error('서브상품 카테고리를 찾을 수 없습니다.')
    }
    assertMatchingWorkspaceSubject('서브상품 카테고리', existing.workspace_subject, category.workspace_subject)
    payload.category_id = category.id
    payload.title = category.name
  }
  if (input.description !== undefined) payload.description = normalizeNullableText(input.description)
  if (input.purchaseNoticeLabel !== undefined) payload.purchase_notice_label = normalizeNullableText(input.purchaseNoticeLabel)
  if (input.purchaseNoticeText !== undefined) payload.purchase_notice_text = normalizeNullableText(input.purchaseNoticeText)
  if (input.priceCredits !== undefined) {
    ensureNonNegativeInteger(input.priceCredits, '서브상품 가격')
    payload.price_credits = input.priceCredits
  }
  if (input.sortOrder !== undefined) payload.sort_order = input.sortOrder
  if (input.isActive !== undefined) payload.is_active = input.isActive

  const { data, error } = await supabase
    .from('market_item_subproducts')
    .update(payload as TablesUpdate<'market_item_subproducts'>)
    .eq('id', subproductId)
    .eq('item_id', itemId)
    .eq('workspace_subject', existing.workspace_subject)
    .select('*')
    .single()

  if (error) {
    throwIfSubproductCategoryConflict(error)
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function deleteMarketItemSubproduct(
  itemId: string,
  subproductId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<void> {
  const supabase = getAdminSupabase()
  const existing = await getMarketItemSubproductById(itemId, subproductId, workspaceSubject)
  if (!existing) {
    throw new Error('삭제할 서브상품을 찾을 수 없습니다.')
  }

  const now = new Date().toISOString()
  const { error: fileError } = await supabase
    .from('market_subproduct_files')
    .update({ is_active: false, deleted_at: now } as TablesUpdate<'market_subproduct_files'>)
    .eq('item_id', itemId)
    .eq('subproduct_id', subproductId)
    .eq('workspace_subject', existing.workspace_subject)
    .eq('is_active', true)
    .is('deleted_at', null)

  if (fileError) {
    throw new Error(fileError.message)
  }

  const { error } = await supabase
    .from('market_item_subproducts')
    .update({ is_active: false, deleted_at: now } as TablesUpdate<'market_item_subproducts'>)
    .eq('id', subproductId)
    .eq('item_id', itemId)
    .eq('workspace_subject', existing.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export async function listMarketSubproductFilesForAdmin(
  itemId: string,
  subproductId?: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketSubproductFile[]> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  let query = supabase
    .from('market_subproduct_files')
    .select('*')
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .is('deleted_at', null)
    .order('sort_order', { ascending: true })
    .order('created_at', { ascending: true })

  if (subproductId) {
    query = query.eq('subproduct_id', subproductId)
  }

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

// 서브상품에 파일을 추가한다. 같은 파일 유형이 이미 있어도 교체하지 않는다(예: PDF 여러 개).
// 파일을 바꾸려면 기존 파일을 제거한 뒤 다시 올린다.
export async function addMarketSubproductFile(
  itemId: string,
  subproductId: string,
  fileTypeId: string,
  input: Pick<TablesInsert<'market_subproduct_files'>,
    'storage_bucket' | 'storage_path' | 'original_file_name' | 'content_type' | 'file_size_bytes' | 'checksum' | 'sort_order' | 'created_by'>
): Promise<MarketSubproductFile> {
  const supabase = getAdminSupabase()
  const subproduct = await getMarketItemSubproductById(itemId, subproductId)
  if (!subproduct) {
    throw new Error('파일을 연결할 서브상품을 찾을 수 없습니다.')
  }

  const fileType = await getMarketFileTypeById(fileTypeId, subproduct.workspace_subject)
  if (!fileType) {
    throw new Error('파일 유형을 찾을 수 없습니다.')
  }
  assertMatchingWorkspaceSubject('파일 유형', subproduct.workspace_subject, fileType.workspace_subject)

  const payload: MarketSubproductFileInsert = {
    item_id: itemId,
    subproduct_id: subproductId,
    workspace_subject: subproduct.workspace_subject,
    file_type_id: fileTypeId,
    storage_bucket: input.storage_bucket,
    storage_path: input.storage_path,
    original_file_name: input.original_file_name,
    content_type: normalizeNullableText(input.content_type),
    file_size_bytes: input.file_size_bytes ?? null,
    checksum: normalizeNullableText(input.checksum),
    version: 1,
    sort_order: input.sort_order ?? 0,
    is_active: true,
    created_by: input.created_by ?? null,
  }

  const { data, error } = await supabase
    .from('market_subproduct_files')
    .insert(payload as TablesInsert<'market_subproduct_files'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function deleteMarketSubproductFile(
  itemId: string,
  subproductId: string,
  fileId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<void> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  const { data: file, error: fileError } = await supabase
    .from('market_subproduct_files')
    .select('*')
    .eq('id', fileId)
    .eq('item_id', itemId)
    .eq('subproduct_id', subproductId)
    .eq('workspace_subject', item.workspace_subject)
    .is('deleted_at', null)
    .maybeSingle()

  if (fileError) {
    throw new Error(fileError.message)
  }

  if (!file) {
    throw new Error('삭제할 서브상품 파일을 찾을 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_subproduct_files')
    .update({ is_active: false, deleted_at: new Date().toISOString() } as TablesUpdate<'market_subproduct_files'>)
    .eq('id', fileId)
    .eq('workspace_subject', item.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export async function getMarketItemBundleOptionForAdmin(
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketItemBundleOption | null> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  const { data, error } = await supabase
    .from('market_item_bundle_options')
    .select('*')
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .eq('is_active', true)
    .maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function upsertMarketItemBundleOption(
  itemId: string,
  input: {
    workspaceSubject?: WorkspaceSubject
    label?: string | null
    description?: string | null
    priceCredits?: number
    isActive?: boolean
  }
): Promise<MarketItemBundleOption> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, input.workspaceSubject)
  if (!item) {
    throw new Error('전체구매 옵션을 연결할 문제마켓 상품을 찾을 수 없습니다.')
  }

  ensureNonNegativeInteger(input.priceCredits ?? 0, '전체구매 가격')
  const existing = await getMarketItemBundleOptionForAdmin(itemId, item.workspace_subject)
  const payload: MarketItemBundleOptionInsert | MarketItemBundleOptionUpdate = {
    item_id: item.id,
    workspace_subject: item.workspace_subject,
    // 19번: 옛 대체 글자를 두지 않는다. 빈 값은 ''(상세는 설정의 기본 제목을 보임). INSERT 때도 늘 label 을 넘긴다(DB 칸 기본값에 기대지 않음).
    label: normalizeText(input.label),
    description: normalizeNullableText(input.description),
    price_credits: input.priceCredits ?? 0,
    is_active: input.isActive ?? true,
  }

  if (existing) {
    const { data, error } = await supabase
      .from('market_item_bundle_options')
      .update(payload as TablesUpdate<'market_item_bundle_options'>)
      .eq('id', existing.id)
      .eq('workspace_subject', item.workspace_subject)
      .select('*')
      .single()

    if (error) {
      throw new Error(error.message)
    }

    return withWorkspaceSubject(data)!
  }

  const { data, error } = await supabase
    .from('market_item_bundle_options')
    .insert(payload as TablesInsert<'market_item_bundle_options'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function disableMarketItemBundleOption(
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<void> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item) {
    throw new Error('문제마켓 상품을 찾을 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_item_bundle_options')
    .update({ is_active: false } as TablesUpdate<'market_item_bundle_options'>)
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .eq('is_active', true)

  if (error) {
    throw new Error(error.message)
  }
}

export async function getMarketItemById(id: string, workspaceSubject?: WorkspaceSubject): Promise<MarketItem | null> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_items')
      .select('*')
      .eq('id', id),
    workspaceSubject
  )

  const { data, error } = await query.maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function getPublishedMarketItemById(id: string, workspaceSubject?: WorkspaceSubject): Promise<MarketPublishedItem | null> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_items')
      .select(`*, ${MARKET_THUMBNAIL_EMBED}`)
      .eq('id', id)
      .eq('status', 'published')
      .eq('is_active', true)
      .is('deleted_at', null),
    workspaceSubject
  )

  const { data, error } = await query.returns<MarketItemPublicRow[]>().maybeSingle()

  if (error) {
    throw new Error(error.message)
  }
  if (!data) {
    return null
  }

  const { thumbnail_image: thumbnailImage, category_item: categoryItem, ...item } = data
  return {
    ...item,
    workspace_subject: normalizeWorkspaceSubject(item.workspace_subject),
    thumbnailUrl: toMarketThumbnailUrl(supabase, { thumbnail_image: thumbnailImage, category_item: categoryItem }),
  }
}

export async function listMarketItemFiles(
  itemId: string,
  includeInactive = false,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketItemFile[]> {
  const supabase = getAdminSupabase()

  let query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_item_files')
      .select('*')
      .eq('item_id', itemId)
      .order('asset_kind')
      .order('version', { ascending: false })
      .order('created_at', { ascending: false }),
    workspaceSubject
  )

  if (!includeInactive) {
    query = query.eq('is_active', true).is('deleted_at', null)
  }

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function getActiveMarketItemFile(
  itemId: string,
  assetKind: 'sample' | 'pdf' | 'hwp' | 'zip',
  workspaceSubject?: WorkspaceSubject
): Promise<MarketItemFile | null> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_item_files')
      .select('*')
      .eq('item_id', itemId)
      .eq('asset_kind', assetKind)
      .eq('is_active', true)
      .is('deleted_at', null)
      .order('version', { ascending: false }),
    workspaceSubject
  )

  const { data, error } = await query.maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function listMarketSubproductPublicSummaries(
  itemId: string,
  userId?: string | null,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketSubproductPublicSummary[]> {
  const supabase = getAdminSupabase()
  const subproductQuery = applyWorkspaceSubjectFilter(
    supabase
      .from('market_item_subproducts')
      .select('id, item_id, category_id, title, description, purchase_notice_label, purchase_notice_text, price_credits, sort_order')
      .eq('item_id', itemId)
      .eq('is_active', true)
      .is('deleted_at', null)
      .order('sort_order', { ascending: true })
      .order('created_at', { ascending: true }),
    workspaceSubject
  )

  // 서브상품·분류·파일·소유권·파일 유형을 한 번에 읽는다(DB 왕복 1회).
  // 분류·파일 유형은 과목의 작은 목록 전체를, 파일은 상품 단위로 읽고 아래에서 서브상품 id로 맞춘다.
  const [
    { data: subproducts, error: subproductError },
    { data: categories, error: categoryError },
    { data: files, error: fileError },
    { data: entitlements, error: entitlementError },
    { data: fileTypes, error: fileTypeError },
  ] = await Promise.all([
    subproductQuery,
    applyWorkspaceSubjectFilter(
      supabase
        .from('market_subproduct_categories')
        .select('id, name, slug'),
      workspaceSubject
    ),
    applyWorkspaceSubjectFilter(
      supabase
        .from('market_subproduct_files')
        .select('id, subproduct_id, file_type_id, original_file_name')
        .eq('item_id', itemId)
        .eq('is_active', true)
        .is('deleted_at', null)
        .order('sort_order', { ascending: true })
        .order('created_at', { ascending: true }),
      workspaceSubject
    ),
    userId
      ? applyWorkspaceSubjectFilter(
        supabase
          .from('market_entitlements')
          .select('scope, subproduct_id, created_at, source_order:market_purchase_orders!market_entitlements_order_workspace_fkey(purchase_type)')
          .eq('item_id', itemId)
          .eq('user_id', userId)
          .eq('status', 'active')
          .in('scope', ['item', 'subproduct']),
        workspaceSubject
      )
      : Promise.resolve({ data: [], error: null }),
    applyWorkspaceSubjectFilter(
      supabase
        .from('market_file_types')
        .select('id, code, label, extension'),
      workspaceSubject
    ),
  ])

  if (subproductError) {
    throw new Error(subproductError.message)
  }

  if (!subproducts || subproducts.length === 0) {
    return []
  }

  if (categoryError) {
    throw new Error(categoryError.message)
  }

  if (fileError) {
    throw new Error(fileError.message)
  }

  if (entitlementError) {
    throw new Error(entitlementError.message)
  }

  if (fileTypeError) {
    throw new Error(fileTypeError.message)
  }

  const categoryMap = new Map((categories ?? []).map((category) => [category.id, category]))
  const fileTypeMap = new Map((fileTypes ?? []).map((fileType) => [fileType.id, fileType]))
  const entitlementRows = entitlements ?? []
  const itemEntitlement = entitlementRows.find((entitlement) => entitlement.scope === 'item') ?? null
  const subproductEntitlementMap = new Map(
    entitlementRows
      .filter((entitlement) => entitlement.scope === 'subproduct' && entitlement.subproduct_id)
      .map((entitlement) => [entitlement.subproduct_id!, entitlement.created_at])
  )

  const filesBySubproduct = new Map<string, Array<{ id: string; subproduct_id: string; file_type_id: string; original_file_name: string }>>()
  for (const file of files ?? []) {
    const current = filesBySubproduct.get(file.subproduct_id) ?? []
    current.push(file)
    filesBySubproduct.set(file.subproduct_id, current)
  }

  const subproductIncludesPdf = (subproductId: string) => (
    (filesBySubproduct.get(subproductId) ?? []).some((file) => (
      fileTypeMap.get(file.file_type_id)?.code.toLowerCase() === 'pdf'
    ))
  )

  // 차액 업그레이드 후보: PDF 서브상품(scope=subproduct) 소유자에게 유일한 HWP 서브상품을 차액으로 제안.
  // 번들(scope=item) 소유자·HWP 복수·PDF 미포함 HWP·차액 0 이하는 전부 정가 폴백.
  const hwpSubproducts = subproducts.filter((subproduct) => categoryMap.get(subproduct.category_id)?.slug === 'question_hwp')
  const pdfSubproducts = subproducts.filter((subproduct) => categoryMap.get(subproduct.category_id)?.slug === 'question_pdf')
  const uniqueHwpSubproduct = hwpSubproducts.length === 1 ? hwpSubproducts[0] : null
  // 8번: 패키지 일부 환불로 갈라진 PDF 이용권(출처 주문이 패키지)은 차액 기준이 아니다(DB evaluate_market_targets R5 와 같은 규칙).
  const upgradeBaseSubproductIds = new Set(entitlementRows
    .filter((entitlement) => entitlement.scope === 'subproduct' && entitlement.subproduct_id
      && (entitlement as { source_order?: { purchase_type: string } | null }).source_order?.purchase_type !== 'bundle')
    .map((entitlement) => entitlement.subproduct_id!))
  const ownedPdfPrices = pdfSubproducts
    .filter((subproduct) => upgradeBaseSubproductIds.has(subproduct.id))
    .map((subproduct) => subproduct.price_credits)
  const ownedPdfMaxPrice = ownedPdfPrices.length > 0 ? Math.max(...ownedPdfPrices) : null
  const upgradeCandidate = (
    uniqueHwpSubproduct
    && subproductIncludesPdf(uniqueHwpSubproduct.id)
    && !itemEntitlement
    && !subproductEntitlementMap.has(uniqueHwpSubproduct.id)
    && ownedPdfMaxPrice !== null
    && uniqueHwpSubproduct.price_credits - ownedPdfMaxPrice > 0
  )
    ? { subproductId: uniqueHwpSubproduct.id, priceCredits: uniqueHwpSubproduct.price_credits - ownedPdfMaxPrice }
    : null

  return subproducts.map((subproduct) => {
    const category = categoryMap.get(subproduct.category_id)
    const fileRows = filesBySubproduct.get(subproduct.id) ?? []
    // 같은 유형 파일이 여러 개여도 유형은 한 번만 보인다.
    const fileTypesForSubproduct = Array.from(new Set(fileRows.map((file) => file.file_type_id)))
      .map((fileTypeId) => fileTypeMap.get(fileTypeId))
      .filter((fileType): fileType is NonNullable<typeof fileType> => Boolean(fileType))
      .sort((a, b) => a.code.localeCompare(b.code))
    const purchasedAt = itemEntitlement?.created_at ?? subproductEntitlementMap.get(subproduct.id) ?? null
    const ownedScope = itemEntitlement
      ? 'item' as const
      : subproductEntitlementMap.has(subproduct.id)
        ? 'subproduct' as const
        : null

    return {
      id: subproduct.id,
      itemId: subproduct.item_id,
      categoryId: subproduct.category_id,
      categoryName: category?.name ?? '분류 없음',
      categorySlug: category?.slug ?? 'uncategorized',
      title: resolveMarketSubproductDisplayTitle(category?.name, subproduct.title),
      description: subproduct.description,
      purchaseNoticeLabel: subproduct.purchase_notice_label,
      purchaseNoticeText: subproduct.purchase_notice_text,
      priceCredits: subproduct.price_credits,
      sortOrder: subproduct.sort_order,
      fileCount: fileRows.length,
      files: fileRows.map((file) => ({ id: file.id, name: file.original_file_name.trim().replace(/\.[^.]+$/, '') })),
      fileTypes: fileTypesForSubproduct.map((fileType) => ({
        id: fileType.id,
        code: fileType.code,
        label: fileType.label,
        extension: fileType.extension,
      })),
      owned: purchasedAt !== null,
      ownedScope,
      upgradePriceCredits: upgradeCandidate?.subproductId === subproduct.id
        ? upgradeCandidate.priceCredits
        : null,
      purchasedAt,
    }
  })
}

export async function getMarketBundlePublicSummary(
  itemId: string,
  userId?: string | null,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketBundlePublicSummary | null> {
  const supabase = getAdminSupabase()
  const bundleQuery = applyWorkspaceSubjectFilter(
    supabase
      .from('market_item_bundle_options')
      .select('id, item_id, label, description, price_credits')
      .eq('item_id', itemId)
      .eq('is_active', true)
      .maybeSingle(),
    workspaceSubject
  )

  // 전체구매 소유 여부는 묶음 옵션과 무관하게 읽을 수 있어 함께 조회한다(DB 왕복 1회).
  const [
    { data: bundle, error: bundleError },
    { data: entitlements, error: entitlementError },
  ] = await Promise.all([
    bundleQuery,
    userId
      ? applyWorkspaceSubjectFilter(
        supabase
          .from('market_entitlements')
          .select('created_at')
          .eq('item_id', itemId)
          .eq('user_id', userId)
          .eq('scope', 'item')
          .eq('status', 'active'),
        workspaceSubject
      )
      : Promise.resolve({ data: [], error: null }),
  ])
  if (bundleError) {
    throw new Error(bundleError.message)
  }

  if (!bundle) {
    return null
  }

  if (entitlementError) {
    throw new Error(entitlementError.message)
  }

  const purchasedAt = entitlements?.[0]?.created_at ?? null

  return {
    id: bundle.id,
    itemId: bundle.item_id,
    label: bundle.label,
    description: bundle.description,
    priceCredits: bundle.price_credits,
    owned: purchasedAt !== null,
    purchasedAt,
  }
}

export async function listMarketV2EntitlementsForItem(
  userId: string,
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketEntitlementWithDownloadPeriod[]> {
  const supabase = getAdminSupabase()
  // 28번: 출처 주문의 다운로드 기한을 함께 읽는다(캐시 없이 주문 행에서 — 다운로드 route·상품 상세가 같은 값으로 판정한다).
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_entitlements')
      .select('id, workspace_subject, user_id, item_id, scope, subproduct_id, file_id, legacy_asset_kind, source_order_id, source_purchase_id, status, created_at, updated_at, source_order:market_purchase_orders!market_entitlements_order_workspace_fkey(download_expires_at, download_first_at, download_after_days)')
      .eq('user_id', userId)
      .eq('item_id', itemId)
      .eq('status', 'active'),
    workspaceSubject
  )

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data).map(({ source_order: sourceOrder, ...entitlement }) => ({
    ...entitlement,
    download_expires_at: sourceOrder?.download_expires_at ?? null,
    download_first_at: sourceOrder?.download_first_at ?? null,
    download_after_days: sourceOrder?.download_after_days ?? null,
  }))
}

export async function getActiveMarketSubproductFileForDownload(
  itemId: string,
  fileId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<(MarketSubproductFile & { subproduct_title: string; file_type_code: string; file_type_label: string }) | null> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  // 숨김(hidden)은 새 노출·구매만 막는다. 이미 산 사람은 계속 내려받는다(권한 검사는 다운로드 route가 한다).
  const isDownloadableStatus = item?.status === 'published' || item?.status === 'hidden'
  if (!item || item.deleted_at !== null || item.is_active === false || !isDownloadableStatus) {
    return null
  }

  const { data: file, error: fileError } = await supabase
    .from('market_subproduct_files')
    .select('*')
    .eq('id', fileId)
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .eq('is_active', true)
    .is('deleted_at', null)
    .maybeSingle()

  if (fileError) {
    throw new Error(fileError.message)
  }

  if (!file) {
    return null
  }

  const [{ data: subproduct, error: subproductError }, { data: fileType, error: fileTypeError }] = await Promise.all([
    supabase
      .from('market_item_subproducts')
      .select('id, title, is_active, deleted_at')
      .eq('id', file.subproduct_id)
      .eq('item_id', itemId)
      .eq('workspace_subject', item.workspace_subject)
      .maybeSingle(),
    supabase
      .from('market_file_types')
      .select('id, code, label')
      .eq('id', file.file_type_id)
      .eq('workspace_subject', item.workspace_subject)
      .maybeSingle(),
  ])

  if (subproductError) {
    throw new Error(subproductError.message)
  }

  if (fileTypeError) {
    throw new Error(fileTypeError.message)
  }

  if (!subproduct || subproduct.is_active === false || subproduct.deleted_at !== null || !fileType) {
    return null
  }

  return {
    ...withWorkspaceSubject(file)!,
    subproduct_title: subproduct.title,
    file_type_code: fileType.code,
    file_type_label: fileType.label,
  }
}

type DownloadFileCategoryOrder = { sort_order: number; name: string }

// 구성 다운로드 파일을 분류 순서(sort_order → 이름)로 안정 정렬한다. 같은 구성 안은 기존 파일 순서를 유지한다.
// 상세 구매 영역(listMarketSubproductDownloadFilesForUser)과 자료 보관함이 같은 순서를 쓴다.
function sortDownloadFilesByCategoryOrder<T extends { subproductId: string }>(
  files: T[],
  categoryBySubproductId: Map<string, DownloadFileCategoryOrder | undefined>
) {
  return [...files].sort((left, right) => {
    const leftCategory = categoryBySubproductId.get(left.subproductId)
    const rightCategory = categoryBySubproductId.get(right.subproductId)
    if (!leftCategory || !rightCategory) return Number(!leftCategory) - Number(!rightCategory)
    return leftCategory.sort_order - rightCategory.sort_order || leftCategory.name.localeCompare(rightCategory.name, 'ko')
  })
}

export async function listMarketSubproductDownloadFilesForUser(
  userId: string,
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketSubproductDownloadFile[]> {
  const supabase = getAdminSupabase()
  // 1단계: 소유권과 상품(과목)을 함께 읽는다. 소유권이 없으면 여기서 끝난다.
  const [storedEntitlements, item, previewOrders] = await Promise.all([
    listMarketV2EntitlementsForItem(userId, itemId, workspaceSubject),
    getMarketItemById(itemId, workspaceSubject),
    readDownloadPeriodPreviewOrders(),
  ])
  const entitlements = applyDownloadPeriodPreview(storedEntitlements, previewOrders)
  if (entitlements.length === 0) {
    return []
  }

  if (!item) {
    return []
  }

  const sourceOrderIds = Array.from(new Set(entitlements
    .map((entitlement) => entitlement.source_order_id)
    .filter((orderId): orderId is string => Boolean(orderId))))

  // 2단계: 파일·서브상품·파일 유형·분류·심사 중인 환불 요청을 한 번에 읽는다(상품·과목 단위로 읽고 아래에서 id로 맞춘다).
  const [fileResult, subproductResult, fileTypeResult, categoryResult, pendingRefundResult] = await Promise.all([
    supabase
      .from('market_subproduct_files')
      .select('id, item_id, subproduct_id, file_type_id, original_file_name')
      .eq('item_id', itemId)
      .eq('workspace_subject', item.workspace_subject)
      .eq('is_active', true)
      .is('deleted_at', null)
      .order('sort_order', { ascending: true })
      .order('created_at', { ascending: true }),
    supabase
      .from('market_item_subproducts')
      .select('id, title, category_id')
      .eq('item_id', itemId)
      .eq('workspace_subject', item.workspace_subject),
    supabase
      .from('market_file_types')
      .select('id, code, label')
      .eq('workspace_subject', item.workspace_subject),
    supabase
      .from('market_subproduct_categories')
      .select('id, name, slug, sort_order')
      .eq('workspace_subject', item.workspace_subject),
    supabase
      .from('market_refund_requests')
      .select('order_id, refund_kind, refund_subproduct_ids')
      .eq('target_kind', 'v2_order')
      .eq('status', 'pending')
      .in('order_id', sourceOrderIds),
  ])

  if (fileResult.error) {
    throw new Error(fileResult.error.message)
  }

  const files = fileResult.data ?? []
  if (files.length === 0) {
    return []
  }

  if (subproductResult.error) {
    throw new Error(subproductResult.error.message)
  }

  if (fileTypeResult.error) {
    throw new Error(fileTypeResult.error.message)
  }

  if (categoryResult.error) {
    throw new Error(categoryResult.error.message)
  }

  const categoryMap = new Map((categoryResult.data ?? []).map((category) => [category.id, category.name]))
  const categorySlugMap = new Map((categoryResult.data ?? []).map((category) => [category.id, category.slug]))
  const subproductCategoryIdMap = new Map((subproductResult.data ?? []).map((subproduct) => [subproduct.id, subproduct.category_id]))
  const subproductMap = new Map((subproductResult.data ?? []).map((subproduct) => [
    subproduct.id,
    resolveMarketSubproductDisplayTitle(categoryMap.get(subproduct.category_id), subproduct.title),
  ]))
  const fileTypeMap = new Map((fileTypeResult.data ?? []).map((fileType) => [fileType.id, fileType]))
  const categoryById = new Map((categoryResult.data ?? []).map((category) => [category.id, category]))
  const categoryBySubproductId = new Map((subproductResult.data ?? []).map((subproduct) => [
    subproduct.id,
    categoryById.get(subproduct.category_id),
  ]))

  if (pendingRefundResult.error) {
    throw new Error(pendingRefundResult.error.message)
  }
  // 환불 심사 중(pending)인 주문. 그 주문의 권한으로만 받을 수 있는 파일은 화면에서 막아 보여 준다.
  // 8번: 부분 환불 심사 중이면 대상 자료(같은 분류의 교체본 포함)만 막는다(다운로드 route 와 같은 규칙).
  const pendingScopes = buildPendingMarketRefundScopes(pendingRefundResult.data ?? [], (subproductId) => {
    const categoryId = subproductCategoryIdMap.get(subproductId)
    return categoryId ? categorySlugMap.get(categoryId) ?? null : null
  })
  const coversFile = (entitlement: (typeof entitlements)[number], file: (typeof files)[number]) => (
    entitlement.scope === 'item' ||
    (entitlement.scope === 'subproduct' && entitlement.subproduct_id === file.subproduct_id) ||
    (entitlement.scope === 'file' && entitlement.file_id === file.id)
  )

  const downloadFiles = files
    .filter((file) => entitlements.some((entitlement) => coversFile(entitlement, file)))
    .map((file) => {
      const fileType = fileTypeMap.get(file.file_type_id)
      const categoryId = subproductCategoryIdMap.get(file.subproduct_id)
      // 다운로드 route 와 같은 함수(market-purchase.ts)로 판정한다: 파일을 덮는 권한 중 주문 정보가 있고
      // 그 주문이 이 파일을 막는 환불 심사 중이 아니며 다운로드 기한이 남은 것이 있으면 받을 수 있다(28번 5절).
      const fileSlug = (categoryId ? categorySlugMap.get(categoryId) : null) ?? null
      const downloadView = describeMarketSubproductFileDownload(
        { itemId: file.item_id, subproductId: file.subproduct_id, fileId: file.id },
        entitlements,
        sourceOrderIds.filter((orderId) => isPendingRefundBlockingFile(pendingScopes.get(orderId), {
          subproductId: file.subproduct_id,
          categorySlug: fileSlug,
        }))
      )
      return {
        id: file.id,
        itemId: file.item_id,
        subproductId: file.subproduct_id,
        categorySlug: (categoryId ? categorySlugMap.get(categoryId) : null) ?? null,
        subproductTitle: subproductMap.get(file.subproduct_id) ?? '서브상품',
        fileTypeCode: fileType?.code ?? 'file',
        fileTypeLabel: fileType?.label ?? '파일',
        originalFileName: file.original_file_name,
        downloadUrl: `/api/market/items/${file.item_id}/download?fileId=${file.id}`,
        ...downloadView,
      }
    })

  return sortDownloadFilesByCategoryOrder(downloadFiles, categoryBySubproductId)
}

// 32번 10-4: 회원권으로 받을 수 있는 파일 목록(상품 상세의 [회원권으로 받기] 버튼). 권한 대신 회원권 대상 여부(8-2 식)로 고른다 —
// 상품 published·활성·삭제 아님·회원권 제외 아님, 파일·서브상품·파일 유형 활성, 과목(workspace_subject)이 상품과 같음.
// 받기 주소는 개별 구매와 같은 다운로드 route 이고, 실제 허용·기록은 route 가 DB 함수(reserve_market_pass_download)로 다시 판정한다.
// 회원 기간·하루 상한은 여기서 보지 않는다(부르는 쪽이 get_market_pass_status 로 본다).
export async function listMarketPassDownloadFilesForItem(
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketSubproductDownloadFile[]> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)
  if (!item || item.status !== 'published' || item.is_active !== true || item.deleted_at !== null || item.pass_excluded === true) {
    return []
  }

  const [fileResult, subproductResult, fileTypeResult, categoryResult] = await Promise.all([
    supabase
      .from('market_subproduct_files')
      .select('id, item_id, subproduct_id, file_type_id, original_file_name')
      .eq('item_id', itemId)
      .eq('workspace_subject', item.workspace_subject)
      .eq('is_active', true)
      .is('deleted_at', null)
      .order('sort_order', { ascending: true })
      .order('created_at', { ascending: true }),
    supabase
      .from('market_item_subproducts')
      .select('id, title, category_id')
      .eq('item_id', itemId)
      .eq('workspace_subject', item.workspace_subject)
      .eq('is_active', true)
      .is('deleted_at', null),
    supabase
      .from('market_file_types')
      .select('id, code, label')
      .eq('workspace_subject', item.workspace_subject)
      .eq('is_active', true)
      .is('deleted_at', null),
    supabase
      .from('market_subproduct_categories')
      .select('id, slug, name, sort_order')
      .eq('workspace_subject', item.workspace_subject),
  ])

  for (const result of [fileResult, subproductResult, fileTypeResult, categoryResult]) {
    if (result.error) {
      throw new Error(result.error.message)
    }
  }

  const categoryById = new Map((categoryResult.data ?? []).map((category) => [category.id, category]))
  const subproductById = new Map((subproductResult.data ?? []).map((subproduct) => [subproduct.id, subproduct]))
  const fileTypeById = new Map((fileTypeResult.data ?? []).map((fileType) => [fileType.id, fileType]))
  const categoryBySubproductId = new Map((subproductResult.data ?? []).map((subproduct) => [
    subproduct.id,
    categoryById.get(subproduct.category_id),
  ]))

  const passFiles = (fileResult.data ?? [])
    .filter((file) => subproductById.has(file.subproduct_id) && fileTypeById.has(file.file_type_id))
    .map((file) => {
      const subproduct = subproductById.get(file.subproduct_id)!
      const fileType = fileTypeById.get(file.file_type_id)!
      const category = categoryById.get(subproduct.category_id)
      return {
        id: file.id,
        itemId: file.item_id,
        subproductId: file.subproduct_id,
        categorySlug: category?.slug ?? null,
        subproductTitle: resolveMarketSubproductDisplayTitle(category?.name, subproduct.title),
        fileTypeCode: fileType.code,
        fileTypeLabel: fileType.label,
        originalFileName: file.original_file_name,
        downloadUrl: `/api/market/items/${file.item_id}/download?fileId=${file.id}`,
      }
    })

  return sortDownloadFilesByCategoryOrder(passFiles, categoryBySubproductId)
}

// 32번 8-5: 장바구니 줄의 "회원권으로 받을 수 있는 자료예요" 안내 대상. 주어진 상품 중 회원권 대상(8-2 식의 상품 조건)이고
// 과목이 subjects(회원이 지금 유효한 회원권을 가진 과목)에 드는 상품 id. 결제(checkout_market_selection)는 바꾸지 않는다 — 안내만.
export async function listMarketPassCoveredItemIds(itemIds: string[], subjects: string[]): Promise<string[]> {
  const ids = Array.from(new Set(itemIds))
  if (ids.length === 0 || subjects.length === 0) {
    return []
  }
  // pass_excluded 는 M1 열이다(타입 파일 재생성 전). 회원권 상태 조회(DB 함수)가 성공한 뒤에만 부른다.
  const { data, error } = await (getAdminSupabase() as unknown as SupabaseClient)
    .from('market_items')
    .select('id, workspace_subject, status, is_active, deleted_at, pass_excluded')
    .in('id', ids)
    .in('workspace_subject', subjects)
    .eq('status', 'published')
    .eq('is_active', true)
    .is('deleted_at', null)
    .eq('pass_excluded', false)

  if (error) {
    throw new Error(error.message)
  }

  return ((data ?? []) as { id: string }[]).map((row) => row.id)
}

// 상품 과목은 카테고리 칸의 과목(workspace_subject, 라우트가 칸에서 읽어 넘김)이다. 새 상품은 게시판에 연결하지 않는다(S4).
export async function createMarketItem(
  input: Pick<TablesInsert<'market_items'>,
    'title' | 'summary' | 'description' | 'thumbnail_image_id' | 'exam_year' | 'exam_month' |
    'grade_level' | 'source_type' | 'source_1' | 'source_2' | 'source_3' | 'source_4' | 'question_count' |
    'pdf_price' | 'hwp_price' | 'zip_price' | 'sort_order' | 'status' | 'is_active' | 'published_at' | 'draft_source' | 'created_by' | 'updated_by'>
    & { workspace_subject: WorkspaceSubject; category_item_id: string } & MarketItemPassFields
): Promise<MarketItem | null> {
  const supabase = getAdminSupabase()
  const normalized = validateMarketItemInput(input)

  const payload: MarketItemInsert = {
    menu_entry_id: null,
    workspace_subject: input.workspace_subject,
    title: normalized.title,
    summary: normalizeNullableText(input.summary),
    description: normalizeNullableText(input.description),
    thumbnail_image_id: input.thumbnail_image_id ?? null,
    exam_year: input.exam_year ?? null,
    exam_month: input.exam_month ?? null,
    grade_level: normalizeNullableText(input.grade_level),
    source_type: normalizeNullableText(input.source_type),
    source_1: normalizeNullableText(input.source_1),
    source_2: normalizeNullableText(input.source_2),
    source_3: normalizeNullableText(input.source_3),
    source_4: normalizeNullableText(input.source_4),
    question_count: input.question_count ?? null,
    category_item_id: input.category_item_id,
    pdf_price: normalized.pdfPrice,
    hwp_price: normalized.hwpPrice,
    zip_price: normalized.zipPrice,
    sort_order: input.sort_order ?? 0,
    status: input.status ?? 'draft',
    draft_source: input.draft_source ?? 'manual',
    is_active: input.is_active ?? true,
    published_at: (input.status ?? 'draft') === 'published' ? (input.published_at ?? new Date().toISOString()) : null,
    created_by: input.created_by ?? null,
    updated_by: input.updated_by ?? null,
    // 32번 '회원권 제외': 값을 받았을 때만 쓴다(없으면 DB 기본값 false — 열을 모르는 저장 경로는 지금과 같다).
    ...(input.pass_excluded === undefined ? {} : { pass_excluded: input.pass_excluded }),
  }

  const { data, error } = await supabase
    .from('market_items')
    .insert(payload as TablesInsert<'market_items'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function updateMarketItem(
  id: string,
  input: Pick<TablesUpdate<'market_items'>,
    'title' | 'summary' | 'description' | 'thumbnail_image_id' | 'exam_year' | 'exam_month' |
    'grade_level' | 'source_type' | 'source_1' | 'source_2' | 'source_3' | 'source_4' | 'question_count' | 'category_item_id' |
    'pdf_price' | 'hwp_price' | 'zip_price' | 'sort_order' | 'status' | 'is_active' | 'published_at' | 'draft_source' | 'updated_by'>
    & MarketItemPassFields
): Promise<MarketItem | null> {
  const supabase = getAdminSupabase()
  const current = await getMarketItemById(id)

  if (!current) {
    throw new Error('수정할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const normalized = validateMarketItemInput({
    title: input.title ?? current.title,
    pdf_price: input.pdf_price ?? current.pdf_price,
    hwp_price: input.hwp_price ?? current.hwp_price,
    zip_price: input.zip_price ?? current.zip_price,
  })

  const nextStatus = input.status ?? current.status

  // menu_entry_id(예전 게시판 연결)는 수정하지 않는다.
  const payload: MarketItemInsert = {
    workspace_subject: current.workspace_subject,
    title: normalized.title,
    summary: normalizeNullableText(input.summary ?? current.summary),
    description: normalizeNullableText(input.description ?? current.description),
    // category_item_id와 같은 규칙: undefined = 변경 없음, null = 이미지 해제
    thumbnail_image_id: input.thumbnail_image_id === undefined ? current.thumbnail_image_id : input.thumbnail_image_id,
    exam_year: input.exam_year ?? current.exam_year,
    exam_month: input.exam_month ?? current.exam_month,
    grade_level: normalizeNullableText(input.grade_level ?? current.grade_level),
    source_type: normalizeNullableText(input.source_type ?? current.source_type),
    source_1: normalizeNullableText(input.source_1 ?? current.source_1),
    source_2: normalizeNullableText(input.source_2 ?? current.source_2),
    source_3: normalizeNullableText(input.source_3 ?? current.source_3),
    source_4: normalizeNullableText(input.source_4 ?? current.source_4),
    question_count: input.question_count === undefined ? current.question_count : input.question_count,
    // question_count 패턴: undefined = 변경 없음, null = 카테고리 해제
    category_item_id: input.category_item_id === undefined ? current.category_item_id : input.category_item_id,
    pdf_price: normalized.pdfPrice,
    hwp_price: normalized.hwpPrice,
    zip_price: normalized.zipPrice,
    sort_order: input.sort_order ?? current.sort_order,
    status: nextStatus,
    draft_source: input.draft_source ?? current.draft_source,
    is_active: input.is_active ?? current.is_active,
    published_at: nextStatus === 'published'
      ? (input.published_at ?? current.published_at ?? new Date().toISOString())
      : null,
    updated_by: input.updated_by ?? current.updated_by,
    // 32번 '회원권 제외': undefined = 변경 없음(열을 쓰지 않는다)
    ...(input.pass_excluded === undefined ? {} : { pass_excluded: input.pass_excluded }),
  }

  const { data, error } = await supabase
    .from('market_items')
    .update(payload as TablesUpdate<'market_items'>)
    .eq('id', id)
    .eq('workspace_subject', current.workspace_subject)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function archiveMarketItem(id: string, updatedBy?: string | null) {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(id)

  if (!item) {
    throw new Error('삭제할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_items')
    .update({
      status: 'archived',
      is_active: false,
      deleted_at: new Date().toISOString(),
      updated_by: updatedBy ?? null,
    })
    .eq('id', id)
    .eq('workspace_subject', item.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export async function replaceMarketItemFile(
  itemId: string,
  assetKind: 'sample' | 'pdf' | 'hwp' | 'zip',
  input: Pick<TablesInsert<'market_item_files'>,
    'storage_bucket' | 'storage_path' | 'original_file_name' | 'mime_type' | 'file_size_bytes' | 'checksum' | 'created_by'>
) {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId)
  if (!item) {
    throw new Error('파일을 연결할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const currentFiles = await listMarketItemFiles(itemId, true, item.workspace_subject)
  const previousVersion = currentFiles
    .filter((file) => file.asset_kind === assetKind)
    .reduce((maxVersion, file) => Math.max(maxVersion, file.version), 0)

  const { error: deactivateError } = await supabase
    .from('market_item_files')
    .update({
      is_active: false,
      deleted_at: new Date().toISOString(),
    })
    .eq('item_id', itemId)
    .eq('workspace_subject', item.workspace_subject)
    .eq('asset_kind', assetKind)
    .eq('is_active', true)
    .is('deleted_at', null)

  if (deactivateError) {
    throw new Error(deactivateError.message)
  }

  const payload: MarketItemFileInsert = {
    item_id: itemId,
    workspace_subject: item.workspace_subject,
    asset_kind: assetKind,
    storage_bucket: input.storage_bucket,
    storage_path: input.storage_path,
    original_file_name: input.original_file_name,
    mime_type: normalizeNullableText(input.mime_type),
    file_size_bytes: input.file_size_bytes ?? null,
    checksum: normalizeNullableText(input.checksum),
    version: previousVersion + 1,
    is_active: true,
    created_by: input.created_by ?? null,
  }

  const { data, error } = await supabase
    .from('market_item_files')
    .insert(payload as TablesInsert<'market_item_files'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function listUserMarketPurchases(
  userId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketPurchase[]> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_purchases')
      .select('*')
      .eq('user_id', userId)
      .order('created_at', { ascending: false }),
    workspaceSubject
  )

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function listCompletedMarketPurchasesForUser(
  userId: string,
  workspaceSubject: WorkspaceSubject = DEFAULT_WORKSPACE_SUBJECT
): Promise<MarketPurchase[]> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_purchases')
      .select('*')
      .eq('user_id', userId)
      .eq('status', 'completed')
      .order('purchased_at', { ascending: false }),
    workspaceSubject
  )

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function findCompletedMarketPurchase(
  userId: string,
  itemId: string,
  assetKind: 'pdf' | 'hwp' | 'zip',
  workspaceSubject?: WorkspaceSubject
) {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_purchases')
      .select('*')
      .eq('user_id', userId)
      .eq('item_id', itemId)
      .eq('asset_kind', assetKind)
      .eq('status', 'completed'),
    workspaceSubject
  )

  const { data, error } = await query.maybeSingle()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)
}

export async function listCompletedMarketPurchasesForItem(
  userId: string,
  itemId: string,
  workspaceSubject?: WorkspaceSubject
): Promise<MarketPurchase[]> {
  const supabase = getAdminSupabase()
  const query = applyWorkspaceSubjectFilter(
    supabase
      .from('market_purchases')
      .select('*')
      .eq('user_id', userId)
      .eq('item_id', itemId)
      .eq('status', 'completed')
      .order('purchased_at', { ascending: false }),
    workspaceSubject
  )

  const { data, error } = await query

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}

export async function createMarketPurchases(inputs: MarketPurchaseInsert[]): Promise<MarketPurchase[]> {
  if (inputs.length === 0) {
    return []
  }

  const supabase = getAdminSupabase()
  const itemIds = Array.from(new Set(inputs.map((input) => input.item_id)))
  const { data: items, error: itemsError } = await supabase
    .from('market_items')
    .select('*')
    .in('id', itemIds)

  if (itemsError) {
    throw new Error(itemsError.message)
  }

  const itemMap = new Map(withWorkspaceSubjects(items).map((item) => [item.id, item]))
  const payloads = inputs.map((input) => {
    const item = itemMap.get(input.item_id)
    if (!item) {
      throw new Error('구매할 문제마켓 상품을 찾을 수 없습니다.')
    }

    const workspaceSubject = input.workspace_subject ?? item.workspace_subject
    assertMatchingWorkspaceSubject('문제마켓 상품', workspaceSubject, item.workspace_subject)

    return {
      ...input,
      workspace_subject: workspaceSubject,
    } as TablesInsert<'market_purchases'>
  })

  const { data, error } = await supabase
    .from('market_purchases')
    .insert(payloads)
    .select('*')

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubjects(data)
}


export async function rollbackMarketPurchases(purchaseIds: string[], userId: string): Promise<void> {
  const ids = Array.from(new Set(purchaseIds.filter(Boolean)))
  if (ids.length === 0) {
    return
  }

  const supabase = getAdminSupabase()
  const { data: downloadEvents, error: eventsError } = await supabase
    .from('market_download_events')
    .select('purchase_id')
    .in('purchase_id', ids)

  if (eventsError) {
    throw new Error(eventsError.message)
  }

  const lockedPurchaseIds = new Set((downloadEvents ?? [])
    .map((event) => event.purchase_id)
    .filter((value): value is string => Boolean(value)))
  const rollbackIds = ids.filter((id) => !lockedPurchaseIds.has(id))
  if (rollbackIds.length === 0) {
    return
  }

  const { error } = await supabase
    .from('market_purchases')
    .delete()
    .eq('user_id', userId)
    .in('id', rollbackIds)

  if (error) {
    throw new Error(error.message)
  }
}


export async function recordMarketDownloadEvent(input: MarketDownloadEventInsert): Promise<MarketDownloadEvent> {
  const supabase = getAdminSupabase()
  const [item, file, purchase] = await Promise.all([
    getMarketItemById(input.item_id),
    getActiveMarketItemFile(input.item_id, input.asset_kind as 'sample' | 'pdf' | 'hwp' | 'zip'),
    input.purchase_id ? (
      supabase
        .from('market_purchases')
        .select('*')
        .eq('id', input.purchase_id)
        .maybeSingle()
    ) : Promise.resolve({ data: null, error: null }),
  ])

  if (!item) {
    throw new Error('다운로드할 문제마켓 상품을 찾을 수 없습니다.')
  }

  if (!file || file.id !== input.file_id) {
    throw new Error('다운로드할 파일 자산을 찾을 수 없습니다.')
  }

  const workspaceSubject = input.workspace_subject ?? item.workspace_subject
  assertMatchingWorkspaceSubject('문제마켓 상품', workspaceSubject, item.workspace_subject)
  assertMatchingWorkspaceSubject('문제마켓 파일', workspaceSubject, file.workspace_subject)

  if (purchase?.error) {
    throw new Error(purchase.error.message)
  }

  const purchaseRow = withWorkspaceSubject(purchase?.data ?? null)
  if (purchaseRow) {
    assertMatchingWorkspaceSubject('문제마켓 구매', workspaceSubject, purchaseRow.workspace_subject)
  }

  const payload: MarketDownloadEventInsert = {
    ...input,
    workspace_subject: workspaceSubject,
  }

  const { data, error } = await supabase
    .from('market_download_events')
    .insert(payload as TablesInsert<'market_download_events'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function recordMarketV2DownloadEvent(input: MarketDownloadEventInsert): Promise<MarketDownloadEvent> {
  const supabase = getAdminSupabase()
  const payload: MarketDownloadEventInsert = {
    ...input,
    event_target_type: 'subproduct_file',
    subproduct_file_id: input.subproduct_file_id,
    file_id: null,
    purchase_id: null,
  }

  const { data, error } = await supabase
    .from('market_download_events')
    .insert(payload as TablesInsert<'market_download_events'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function recordMarketItemView(input: MarketItemViewEventInsert): Promise<MarketItemViewEvent> {
  const supabase = getAdminSupabase()
  const item = await getPublishedMarketItemById(input.item_id)
  if (!item) {
    throw new Error('조회할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const payload: MarketItemViewEventInsert = {
    ...input,
    workspace_subject: input.workspace_subject ?? item.workspace_subject,
  }

  const { data, error } = await supabase
    .from('market_item_view_events')
    .insert(payload as TablesInsert<'market_item_view_events'>)
    .select('*')
    .single()

  if (error) {
    throw new Error(error.message)
  }

  return withWorkspaceSubject(data)!
}

export async function incrementMarketItemViewCount(itemId: string, workspaceSubject?: WorkspaceSubject): Promise<void> {
  const supabase = getAdminSupabase()
  const item = await getMarketItemById(itemId, workspaceSubject)

  if (!item) {
    throw new Error('조회할 문제마켓 상품을 찾을 수 없습니다.')
  }

  const { error } = await supabase
    .from('market_items')
    .update({ view_count: item.view_count + 1 })
    .eq('id', itemId)
    .eq('workspace_subject', item.workspace_subject)

  if (error) {
    throw new Error(error.message)
  }
}

export interface MarketLibraryItemCounts {
  total: number
  english: number
  korean: number
}

// 자료 보관함 기본 과목: 가장 최근 구매(또는 이용권 발급)가 속한 과목. 내역이 없으면 null.
export async function getMostRecentLibrarySubjectForUser(userId: string): Promise<WorkspaceSubject | null> {
  const supabase = getAdminSupabase()
  const [purchase, entitlement] = await Promise.all([
    supabase
      .from('market_purchases')
      .select('workspace_subject, purchased_at')
      .eq('user_id', userId)
      .eq('status', 'completed')
      .order('purchased_at', { ascending: false })
      .limit(1)
      .maybeSingle(),
    supabase
      .from('market_entitlements')
      .select('workspace_subject, created_at')
      .eq('user_id', userId)
      .eq('status', 'active')
      .order('created_at', { ascending: false })
      .limit(1)
      .maybeSingle(),
  ])

  if (purchase.error) {
    throw new Error(purchase.error.message)
  }
  if (entitlement.error) {
    throw new Error(entitlement.error.message)
  }

  const candidates = [
    purchase.data ? { subject: purchase.data.workspace_subject, at: purchase.data.purchased_at } : null,
    entitlement.data ? { subject: entitlement.data.workspace_subject, at: entitlement.data.created_at } : null,
  ].filter((entry): entry is { subject: string; at: string } => entry !== null)

  if (candidates.length === 0) {
    return null
  }

  candidates.sort((a, b) => b.at.localeCompare(a.at))
  return candidates[0].subject === 'korean' ? 'korean' : DEFAULT_WORKSPACE_SUBJECT
}

export async function countMarketLibraryItemsForUser(userId: string): Promise<MarketLibraryItemCounts> {
  const supabase = getAdminSupabase()
  const [purchases, entitlements] = await Promise.all([
    supabase
      .from('market_purchases')
      .select('item_id, workspace_subject')
      .eq('user_id', userId)
      .eq('status', 'completed'),
    supabase
      .from('market_entitlements')
      .select('item_id, workspace_subject')
      .eq('user_id', userId)
      .eq('status', 'active'),
  ])

  if (purchases.error) {
    throw new Error(purchases.error.message)
  }
  if (entitlements.error) {
    throw new Error(entitlements.error.message)
  }

  const itemKeys = new Set(
    [...(purchases.data ?? []), ...(entitlements.data ?? [])].map(
      (row) => `${row.workspace_subject ?? DEFAULT_WORKSPACE_SUBJECT}:${row.item_id}`
    )
  )

  let english = 0
  let korean = 0
  for (const key of itemKeys) {
    if (key.startsWith('korean:')) korean += 1
    else english += 1
  }

  return { total: itemKeys.size, english, korean }
}

export async function listMarketLibraryRowsForUser(
  userId: string,
  workspaceSubject: WorkspaceSubject = DEFAULT_WORKSPACE_SUBJECT
): Promise<MarketLibraryRow[]> {
  const supabase = getAdminSupabase()
  const [purchases, entitlements] = await Promise.all([
    listCompletedMarketPurchasesForUser(userId, workspaceSubject),
    supabase
      .from('market_entitlements')
      .select('*')
      .eq('user_id', userId)
      .eq('workspace_subject', workspaceSubject)
      .eq('status', 'active'),
  ])

  if (entitlements.error) {
    throw new Error(entitlements.error.message)
  }

  const entitlementRows = withWorkspaceSubjects(entitlements.data)

  if (purchases.length === 0 && entitlementRows.length === 0) {
    return []
  }

  const itemIds = Array.from(new Set([
    ...purchases.map((purchase) => purchase.item_id),
    ...entitlementRows.map((entitlement) => entitlement.item_id),
  ]))

  // 카테고리 칸은 과목당 소수라 아이템 조회 결과를 기다리지 않고 활성 칸 전체를 함께 가져온다(경로는 메모리에서 조립).
  const [{ data: items, error: itemsError }, { data: files, error: filesError }, { data: downloads, error: downloadsError }, { data: categoryNodes, error: categoryNodesError }] = await Promise.all([
    supabase
      .from('market_items')
      .select(`*, ${MARKET_THUMBNAIL_EMBED}`)
      .in('id', itemIds)
      .eq('workspace_subject', workspaceSubject)
      .returns<MarketItemPublicRow[]>(),
    supabase
      .from('market_item_files')
      .select('*')
      .in('item_id', itemIds)
      .eq('workspace_subject', workspaceSubject)
      .eq('is_active', true)
      .is('deleted_at', null),
    supabase
      .from('market_download_events')
      .select('*')
      .eq('user_id', userId)
      .in('item_id', itemIds)
      .eq('workspace_subject', workspaceSubject)
      .order('created_at', { ascending: false }),
    supabase
      .from('market_category_items')
      .select('id, workspace_subject, parent_id, depth, title, sort_order, created_at')
      .eq('workspace_subject', workspaceSubject)
      .eq('is_active', true),
  ])

  if (itemsError) {
    throw new Error(itemsError.message)
  }

  if (filesError) {
    throw new Error(filesError.message)
  }

  if (downloadsError) {
    throw new Error(downloadsError.message)
  }

  if (categoryNodesError) {
    throw new Error(categoryNodesError.message)
  }

  const itemMap = new Map(withWorkspaceSubjects(items).map((item) => [item.id, item]))
  const categoryRoots = buildCategoryTree(categoryNodes ?? [])[workspaceSubject]

  const fileMap = new Map<string, { pdf: MarketItemFile | null; hwp: MarketItemFile | null; zip: MarketItemFile | null }>()
  for (const file of withWorkspaceSubjects(files)) {
    const current = fileMap.get(file.item_id) ?? { pdf: null, hwp: null, zip: null }
    if (file.asset_kind === 'pdf') current.pdf = file
    if (file.asset_kind === 'hwp') current.hwp = file
    if (file.asset_kind === 'zip') current.zip = file
    fileMap.set(file.item_id, current)
  }

  const latestDownloadMap = new Map<string, string>()
  for (const event of downloads ?? []) {
    const key = `${event.item_id}:${event.asset_kind}`
    if (!latestDownloadMap.has(key)) {
      latestDownloadMap.set(key, event.created_at)
    }
  }

  const groupedPurchases = new Map<string, MarketPurchase[]>()
  for (const purchase of purchases) {
    const current = groupedPurchases.get(purchase.item_id) ?? []
    current.push(purchase)
    groupedPurchases.set(purchase.item_id, current)
  }

  const groupedEntitlements = new Map<string, MarketEntitlement[]>()
  for (const entitlement of entitlementRows) {
    const current = groupedEntitlements.get(entitlement.item_id) ?? []
    current.push(entitlement)
    groupedEntitlements.set(entitlement.item_id, current)
  }

  const v2OrderIds = Array.from(new Set(entitlementRows
    .map((entitlement) => entitlement.source_order_id)
    .filter((value): value is string => Boolean(value))))
  const purchaseIds = purchases.map((purchase) => purchase.id)
  // 엔타이틀먼트가 있고 상품이 실재하는 아이템만 v2 파일 조회 대상 (기존 per-item 헬퍼의 빈 결과 조건과 동일)
  const v2ItemIds = Array.from(groupedEntitlements.keys()).filter((itemId) => itemMap.has(itemId))

  // 아이템별·구매건별 개별 왕복(N+1) 대신 필요한 데이터 전체를 한 번에 배치 조회한다.
  const [
    subproductFilesResult,
    subproductsResult,
    fileTypesResult,
    categoriesResult,
    v2OrdersResult,
    v2OrderLinesResult,
    legacyRefundRequestsResult,
    v2RefundRequestsResult,
  ] = await Promise.all([
    supabase
      .from('market_subproduct_files')
      .select('*')
      .in('item_id', v2ItemIds)
      .eq('workspace_subject', workspaceSubject)
      .is('deleted_at', null)
      .order('sort_order', { ascending: true })
      .order('created_at', { ascending: true }),
    supabase
      .from('market_item_subproducts')
      .select('id, title, category_id')
      .in('item_id', v2ItemIds)
      .eq('workspace_subject', workspaceSubject),
    supabase
      .from('market_file_types')
      .select('id, code, label')
      .eq('workspace_subject', workspaceSubject),
    supabase
      .from('market_subproduct_categories')
      .select('id, name, slug, sort_order')
      .eq('workspace_subject', workspaceSubject),
    supabase
      .from('market_purchase_orders')
      .select('*')
      .in('id', v2OrderIds)
      .eq('user_id', userId)
      .eq('workspace_subject', workspaceSubject),
    supabase
      .from('market_purchase_lines')
      .select('order_id, subproduct_id')
      .in('order_id', v2OrderIds),
    supabase
      .from('market_refund_requests')
      .select('legacy_purchase_id, status, created_at')
      .eq('target_kind', 'legacy_purchase')
      .in('legacy_purchase_id', purchaseIds)
      .order('created_at', { ascending: false }),
    supabase
      .from('market_refund_requests')
      .select('id, order_id, status, created_at, refund_kind, refund_subproduct_ids, requested_refund_credits, approved_refund_credits, reject_code')
      .eq('target_kind', 'v2_order')
      .in('order_id', v2OrderIds)
      .order('created_at', { ascending: false }),
  ])

  for (const result of [subproductFilesResult, subproductsResult, fileTypesResult, categoriesResult, v2OrdersResult, legacyRefundRequestsResult, v2RefundRequestsResult, v2OrderLinesResult]) {
    if (result.error) {
      throw new Error(result.error.message)
    }
  }

  // v2 다운로드 파일 구성 — listMarketSubproductDownloadFilesForUser와 동일 규칙(is_active 필터, 엔타이틀먼트 커버리지, 정렬)
  const subproductCategoryNameMap = new Map((categoriesResult.data ?? []).map((category) => [category.id, category.name]))
  const subproductTitleMap = new Map((subproductsResult.data ?? []).map((subproduct) => [
    subproduct.id,
    resolveMarketSubproductDisplayTitle(subproductCategoryNameMap.get(subproduct.category_id), subproduct.title),
  ]))
  const fileTypeMap = new Map((fileTypesResult.data ?? []).map((fileType) => [fileType.id, fileType]))
  const categorySlugByCategoryId = new Map((categoriesResult.data ?? []).map((category) => [category.id, category.slug]))
  const categoryIdBySubproductId = new Map((subproductsResult.data ?? []).map((subproduct) => [subproduct.id, subproduct.category_id]))
  const v2DownloadFileMap = new Map<string, MarketSubproductDownloadFile[]>()
  const pendingV2Scopes = buildPendingMarketRefundScopes(
    (v2RefundRequestsResult.data ?? []).filter((request) => request.status === 'pending'),
    (subproductId) => {
      const categoryId = categoryIdBySubproductId.get(subproductId)
      return categoryId ? categorySlugByCategoryId.get(categoryId) ?? null : null
    }
  )
  // 28번: 권한에 출처 주문의 다운로드 기한을 싣는다(주문 행을 이미 읽었으므로 따로 조회하지 않는다). 개발 전용 미리보기는 여기 한 곳에서만 덮는다.
  const v2OrderRows: MarketPurchaseOrder[] = withWorkspaceSubjects(v2OrdersResult.data)
  const v2OrderById = new Map(v2OrderRows.map((order) => [order.id, order]))
  const previewOrders = await readDownloadPeriodPreviewOrders()
  const periodEntitlementsByItem = new Map<string, MarketEntitlementWithDownloadPeriod[]>()
  for (const [itemId, itemEntitlements] of groupedEntitlements) {
    periodEntitlementsByItem.set(itemId, applyDownloadPeriodPreview(itemEntitlements.map((entitlement) => {
      const order = entitlement.source_order_id ? v2OrderById.get(entitlement.source_order_id) : undefined
      return {
        ...entitlement,
        download_expires_at: order?.download_expires_at ?? null,
        download_first_at: order?.download_first_at ?? null,
        download_after_days: order?.download_after_days ?? null,
      }
    }), previewOrders))
  }
  for (const file of withWorkspaceSubjects(subproductFilesResult.data)) {
    if (!file.is_active) continue
    const itemEntitlements = periodEntitlementsByItem.get(file.item_id) ?? []
    const covered = itemEntitlements.some((entitlement) => (
      entitlement.scope === 'item' ||
      (entitlement.scope === 'subproduct' && entitlement.subproduct_id === file.subproduct_id) ||
      (entitlement.scope === 'file' && entitlement.file_id === file.id)
    ))
    if (!covered) continue
    // 다운로드 route 와 같은 함수(market-purchase.ts)로 판정한다: 파일을 덮는 권한 중 주문 정보가 있고
    // 그 주문이 이 파일을 막는 환불 심사 중이 아니며 다운로드 기한이 남은 것이 있으면 받을 수 있다(28번 5절).
    const fileCategoryId = categoryIdBySubproductId.get(file.subproduct_id)
    const fileSlug = (fileCategoryId ? categorySlugByCategoryId.get(fileCategoryId) : null) ?? null
    const downloadView = describeMarketSubproductFileDownload(
      { itemId: file.item_id, subproductId: file.subproduct_id, fileId: file.id },
      itemEntitlements,
      Array.from(pendingV2Scopes.keys()).filter((orderId) => isPendingRefundBlockingFile(pendingV2Scopes.get(orderId), {
        subproductId: file.subproduct_id,
        categorySlug: fileSlug,
      }))
    )
    const fileType = fileTypeMap.get(file.file_type_id)
    const current = v2DownloadFileMap.get(file.item_id) ?? []
    current.push({
      id: file.id,
      itemId: file.item_id,
      subproductId: file.subproduct_id,
      categorySlug: (fileCategoryId ? categorySlugByCategoryId.get(fileCategoryId) : null) ?? null,
      subproductTitle: subproductTitleMap.get(file.subproduct_id) ?? '서브상품',
      fileTypeCode: fileType?.code ?? 'file',
      fileTypeLabel: fileType?.label ?? '파일',
      originalFileName: file.original_file_name,
      downloadUrl: `/api/market/items/${file.item_id}/download?fileId=${file.id}`,
      ...downloadView,
    })
    v2DownloadFileMap.set(file.item_id, current)
  }
  const categoryById = new Map((categoriesResult.data ?? []).map((category) => [category.id, category]))
  const categoryBySubproductId = new Map((subproductsResult.data ?? []).map((subproduct) => [
    subproduct.id,
    categoryById.get(subproduct.category_id),
  ]))
  for (const [itemId, itemFiles] of v2DownloadFileMap) {
    v2DownloadFileMap.set(itemId, sortDownloadFilesByCategoryOrder(itemFiles, categoryBySubproductId))
  }

  const groupedOrders = new Map<string, MarketPurchaseOrder[]>()
  for (const order of v2OrderRows) {
    const current = groupedOrders.get(order.item_id) ?? []
    current.push(order)
    groupedOrders.set(order.item_id, current)
  }

  // 환불 자격 판정에 필요한 값들 — created_at desc 정렬이므로 대상별 첫 행이 최신 상태
  const latestLegacyRefundStatus = new Map<string, MarketRefundRequestStatus>()
  for (const request of legacyRefundRequestsResult.data ?? []) {
    if (request.legacy_purchase_id && !latestLegacyRefundStatus.has(request.legacy_purchase_id)) {
      latestLegacyRefundStatus.set(request.legacy_purchase_id, request.status as MarketRefundRequestStatus)
    }
  }
  const latestV2Request = new Map<string, { id: string; status: string; refund_kind: string; reject_code: string | null; requested_refund_credits: number; approved_refund_credits: number | null }>()
  for (const request of v2RefundRequestsResult.data ?? []) {
    if (request.order_id && !latestV2Request.has(request.order_id)) {
      latestV2Request.set(request.order_id, request)
    }
  }
  const latestV2RefundStatus = new Map<string, MarketRefundRequestStatus>()
  for (const request of v2RefundRequestsResult.data ?? []) {
    if (request.order_id && !latestV2RefundStatus.has(request.order_id)) {
      latestV2RefundStatus.set(request.order_id, request.status as MarketRefundRequestStatus)
    }
  }
  const downloadCountByPurchaseId = new Map<string, number>()
  const downloadCountByOrderId = new Map<string, number>()
  for (const event of downloads ?? []) {
    if (event.purchase_id) {
      downloadCountByPurchaseId.set(event.purchase_id, (downloadCountByPurchaseId.get(event.purchase_id) ?? 0) + 1)
    }
    if (event.order_id) {
      downloadCountByOrderId.set(event.order_id, (downloadCountByOrderId.get(event.order_id) ?? 0) + 1)
    }
  }

  // 환불 기간 설정은 요청당 한 번 읽는다. 못 읽어도 목록·다운로드는 그대로, 기간 판정이 필요한 칸만 "확인할 수 없음".
  const refundPolicy = await getMarketRefundPolicyCached()
  const refundTargetEntries = await Promise.all(itemIds.map(async (itemId) => {
    const itemPurchases = groupedPurchases.get(itemId) ?? []
    const itemOrders = groupedOrders.get(itemId) ?? []
    const targets = await Promise.all([
      ...itemPurchases.map(async (purchase) => {
        const eligibility = await getMarketRefundEligibility({
          userId,
          targetKind: 'legacy_purchase',
          targetId: purchase.id,
        }, {
          refundPolicy,
          preloaded: {
            target: buildRefundTargetSnapshotFromPurchase(purchase),
            downloadCount: downloadCountByPurchaseId.get(purchase.id) ?? 0,
            latestRequestStatus: latestLegacyRefundStatus.get(purchase.id) ?? null,
          },
        })

        return {
          targetKind: 'legacy_purchase' as const,
          targetId: purchase.id,
          label: getMarketAssetKindLabel(purchase.asset_kind),
          requestedRefundCredits: eligibility.requestedRefundCredits,
          purchasedAt: eligibility.purchasedAt,
          refundableUntil: eligibility.refundDeadline,
          downloadCount: eligibility.downloadCount,
          status: eligibility.status,
          reason: eligibility.reason,
          partialRefund: null,
          upgradeOrderIds: [],
        }
      }),
      ...itemOrders.map(async (order) => {
        const eligibility = await getMarketRefundEligibility({
          userId,
          targetKind: 'v2_order',
          targetId: order.id,
        }, {
          refundPolicy,
          // 업그레이드(HWP) 주문이 대기·승인 중이면 기준 PDF 주문도 신청할 수 있다(신청 API 와 같은 판정).
          allowPendingUpgradeRefund: true,
          preloaded: {
            target: buildRefundTargetSnapshotFromOrder(order),
            downloadCount: downloadCountByOrderId.get(order.id) ?? 0,
            latestRequestStatus: latestV2RefundStatus.get(order.id) ?? null,
          },
        })

        // 8번: 패키지의 받지 않은 자료 환불 미리보기(DB 판정). 대기 요청이 있거나 패키지가 아니면 없음.
        const latestRequest = latestV2Request.get(order.id)
        let partialRefund: MarketLibraryRefundTarget['partialRefund'] = null
        if (order.purchase_type === 'bundle' && order.status === 'completed' && latestRequest?.status !== 'pending') {
          try {
            const preview = await previewMarketPartialRefund(userId, order.id)
            if (preview.code === 'OK' && typeof preview.amount === 'number') {
              partialRefund = {
                amount: preview.amount,
                targetTitles: preview.targets.map((id) => subproductTitleMap.get(id) ?? '자료'),
                deadline: preview.deadline,
                // DB 미리보기가 신청 함수와 같은 규칙으로 고른 앞 신청(있으면 그 신청 시각으로 판정됨)
                priorRequestId: preview.priorRequestId,
              }
            }
          } catch {
            // 미리보기를 못 읽어도 목록·다운로드는 그대로(신청 버튼만 안 보임)
            partialRefund = null
          }
        }
        const shownCredits = latestRequest && (latestRequest.status === 'pending' || latestRequest.status === 'approved')
          ? latestRequest.approved_refund_credits ?? latestRequest.requested_refund_credits
          : eligibility.requestedRefundCredits

        // 개별 구매 건은 어떤 서브상품인지 라벨로 식별 (같은 아이템 다건 구매 시 구분)
        const lineTitles = (v2OrderLinesResult.data ?? [])
          .filter((line) => line.order_id === order.id && line.subproduct_id)
          .map((line) => subproductTitleMap.get(line.subproduct_id!) ?? '서브상품')

        return {
          targetKind: 'v2_order' as const,
          targetId: order.id,
          label: order.purchase_type === 'bundle'
            ? '전체구매'
            : lineTitles.length > 0 ? lineTitles.join(' · ') : '서브상품',
          requestedRefundCredits: shownCredits,
          purchasedAt: eligibility.purchasedAt,
          refundableUntil: eligibility.refundDeadline,
          downloadCount: eligibility.downloadCount,
          status: eligibility.status,
          reason: eligibility.reason,
          partialRefund,
          upgradeOrderIds: eligibility.upgradeOrderIds,
        }
      }),
    ])

    return [itemId, targets] as const
  }))
  const refundTargets = new Map(refundTargetEntries)

  return itemIds
    .map((itemId) => {
      const itemPurchases = groupedPurchases.get(itemId) ?? []
      const itemEntitlements = groupedEntitlements.get(itemId) ?? []
      const item = itemMap.get(itemId)
      const categoryId = item?.category_item_id ?? null
      const assetFiles = fileMap.get(itemId) ?? { pdf: null, hwp: null, zip: null }
      const pdfPurchase = itemPurchases.find((purchase) => purchase.asset_kind === 'pdf') ?? null
      const hwpPurchase = itemPurchases.find((purchase) => purchase.asset_kind === 'hwp') ?? null
      const zipPurchase = itemPurchases.find((purchase) => purchase.asset_kind === 'zip') ?? null
      const v2DownloadFiles = v2DownloadFileMap.get(itemId) ?? []
      const v2BundleOwned = itemEntitlements.some((entitlement) => entitlement.scope === 'item')
      const v2OwnedLabels = Array.from(new Set([
        ...v2DownloadFiles.map((file) => file.subproductTitle),
        ...(v2BundleOwned ? ['전체구매'] : []),
      ]))
      const purchasedAt = [
        ...itemPurchases.map((purchase) => purchase.purchased_at),
        ...itemEntitlements.map((entitlement) => entitlement.created_at),
      ]
        .sort((a, b) => b.localeCompare(a))[0]

      const lastDownloadedAt = [
        latestDownloadMap.get(`${itemId}:pdf`) ?? null,
        latestDownloadMap.get(`${itemId}:hwp`) ?? null,
        latestDownloadMap.get(`${itemId}:zip`) ?? null,
      ]
        .filter((value): value is string => Boolean(value))
        .sort((a, b) => b.localeCompare(a))[0] ?? null

      return {
        itemId,
        detailAvailable: item?.status === 'published' && item.is_active && item.deleted_at === null,
        categoryId,
        categoryPath: (categoryId ? findCategoryPath(categoryRoots, categoryId) ?? [] : [])
          .map(({ id, title }) => ({ id, title })),
        title: item?.title ?? '삭제되었거나 찾을 수 없는 상품',
        thumbnailUrl: item ? toMarketThumbnailUrl(supabase, item) : null,
        summary: item?.summary ?? null,
        examYear: item?.exam_year ?? null,
        gradeLevel: item?.grade_level ?? null,
        purchasedAt,
        lastDownloadedAt,
        pdfOwned: pdfPurchase !== null,
        hwpOwned: hwpPurchase !== null,
        zipOwned: zipPurchase !== null,
        pdfPurchasedAt: pdfPurchase?.purchased_at ?? null,
        hwpPurchasedAt: hwpPurchase?.purchased_at ?? null,
        zipPurchasedAt: zipPurchase?.purchased_at ?? null,
        pdfDownloadUrl: pdfPurchase ? `/api/market/items/${itemId}/download?assetKind=pdf` : null,
        hwpDownloadUrl: hwpPurchase ? `/api/market/items/${itemId}/download?assetKind=hwp` : null,
        zipDownloadUrl: zipPurchase ? `/api/market/items/${itemId}/download?assetKind=zip` : null,
        pdfAvailable: pdfPurchase !== null && assetFiles.pdf !== null,
        hwpAvailable: hwpPurchase !== null && assetFiles.hwp !== null,
        zipAvailable: zipPurchase !== null && assetFiles.zip !== null,
        pdfFileName: assetFiles.pdf?.original_file_name ?? null,
        hwpFileName: assetFiles.hwp?.original_file_name ?? null,
        zipFileName: assetFiles.zip?.original_file_name ?? null,
        v2BundleOwned,
        v2OwnedLabels,
        v2DownloadFiles,
        refundTargets: refundTargets.get(itemId) ?? [],
      }
    })
    .sort((a, b) => b.purchasedAt.localeCompare(a.purchasedAt))
}
