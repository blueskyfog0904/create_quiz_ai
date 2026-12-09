import { NextRequest, NextResponse } from 'next/server'
import type { SupabaseClient } from '@supabase/supabase-js'
import { createClient } from '@/lib/supabase/server'
import { createAdminClient } from '@/lib/supabase/bypass'
import {
  findCompletedMarketPurchase,
  getMarketItemById,
  getActiveMarketItemFile,
  getActiveMarketSubproductFileForDownload,
  listMarketV2EntitlementsForItem,
  recordMarketDownloadEvent,
  recordMarketV2DownloadEvent,
} from '@/lib/market-items-server'
import {
  findMarketSubproductFileV2Entitlement,
  getMarketPurchaseKindsToCheck,
  getMarketSubproductFileDownloadBlock,
  listMarketSubproductFileV2Entitlements,
  isMarketAssetCoveredByPurchaseKind,
  type MarketPaidAssetKind,
} from '@/lib/market-purchase'
import { hasPendingMarketRefundRequestForTarget, listPendingMarketRefundScopes } from '@/lib/market-refunds'
import { isPendingRefundBlockingFile } from '@/lib/market-refund-rules'
import { createAdminClient as createScopeClient } from '@/lib/supabase/bypass'
import { checkMemberSuspensionForApi, memberSuspensionDownloadRedirect } from '@/lib/member-suspension-server'
import { MARKET_DOWNLOAD_EXPIRED_QUERY_KEY, MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE } from '@/lib/market-download-period'
import type { PassBlockCode } from '@/lib/market-pass'

export const dynamic = 'force-dynamic'

interface RouteContext {
  params: Promise<{ itemId: string }>
}

function getIpAddress(request: NextRequest) {
  const forwarded = request.headers.get('x-forwarded-for')
  return forwarded?.split(',')[0]?.trim() || null
}

function getUserAgent(request: NextRequest) {
  return request.headers.get('user-agent')
}

export async function GET(request: NextRequest, { params }: RouteContext) {
  const supabase = await createClient()
  const { itemId } = await params
  const { data: { user } } = await supabase.auth.getUser()

  if (!user) {
    return NextResponse.json({ success: false, error: { code: 'UNAUTHORIZED', message: '로그인이 필요합니다.' } }, { status: 401 })
  }
  // 12번 5-1: '다운로드도 막기'를 고른 정지면 안내 화면으로 303 이동(확인 실패도 ?check=failed 로 이동 — 날 JSON 없음).
  const suspension = await checkMemberSuspensionForApi(user.id, 'download')
  if (suspension) {
    return memberSuspensionDownloadRedirect(request, suspension)
  }

  const fileId = request.nextUrl.searchParams.get('fileId')
  if (fileId) {
    return handleMarketV2Download(request, user.id, itemId, fileId)
  }

  return handleLegacyMarketDownload(request, user.id, itemId)
}

async function handleMarketV2Download(
  request: NextRequest,
  userId: string,
  itemId: string,
  fileId: string
) {
  try {
    const file = await getActiveMarketSubproductFileForDownload(itemId, fileId)
    if (!file) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '요청한 파일을 찾을 수 없습니다.' } }, { status: 404 })
    }

    const entitlements = await listMarketV2EntitlementsForItem(userId, itemId, file.workspace_subject)
    // 같은 상품에 권한이 여러 개일 수 있다(구성 구매 뒤 묶음 구매 등). 파일을 덮는 권한을 정해진 순서로 보면서
    // 환불 심사 중이 아닌 주문의 권한을 찾으면 그 권한으로 내려받는다. 다른 주문이 심사 중이어도 막지 않는다.
    // 28번 5절: 권한에는 출처 주문의 다운로드 기한이 실려 있다(캐시 없이 주문 행에서 읽은 값). 기한이 지난 주문의 권한은 건너뛴다.
    const target = { itemId, subproductId: file.subproduct_id, fileId: file.id }
    const coveringEntitlements = listMarketSubproductFileV2Entitlements(target, entitlements)
    // 8번: 심사 중인 요청이 부분 환불이면 그 대상 자료(같은 분류의 교체본 포함)만 막는다. 전체·예외 요청은 그 주문 권한 전부.
    const pendingScopes = await listPendingMarketRefundScopes(
      coveringEntitlements.map((candidate) => candidate.source_order_id).filter((id): id is string => Boolean(id))
    )
    let fileCategorySlug: string | null = null
    if (pendingScopes.size > 0) {
      const { data: fileSubproduct, error: fileSubproductError } = await createScopeClient()
        .from('market_item_subproducts')
        .select('market_subproduct_categories(slug)')
        .eq('id', file.subproduct_id)
        .maybeSingle()
      // 분류를 못 읽으면 교체본 차단을 판단할 수 없으므로 내려주지 않는다(fail closed).
      if (fileSubproductError) throw new Error(fileSubproductError.message)
      fileCategorySlug = (fileSubproduct as { market_subproduct_categories: { slug: string } | null } | null)?.market_subproduct_categories?.slug ?? null
    }
    const pendingRefundOrderIds = coveringEntitlements
      .map((candidate) => candidate.source_order_id)
      .filter((orderId): orderId is string => Boolean(orderId) && isPendingRefundBlockingFile(
        pendingScopes.get(orderId as string), { subproductId: file.subproduct_id, categorySlug: fileCategorySlug }
      ))
    const entitlement = findMarketSubproductFileV2Entitlement(target, coveringEntitlements, pendingRefundOrderIds)

    if (!entitlement) {
      // 거절 우선순위(관리자 진단과 같은 함수): 권한 없음 → 환불 심사 중 → 다운로드 기간 종료 → 주문 정보 없음.
      const block = getMarketSubproductFileDownloadBlock(target, coveringEntitlements, pendingRefundOrderIds)
      // 32번 8-1: 개별 권한으로 받을 수 없을 때만 회원권을 본다(개별 권한이 늘 먼저). 주문 정보 없음(order_missing)은
      // 데이터 이상 신호라 회원권으로 가리지 않는다. 회원권이 없는 회원이면 null 이 와서 아래 지금 응답을 그대로 쓴다.
      if (block !== 'order_missing') {
        const passResponse = await tryMarketPassDownload(request, userId, itemId, file)
        if (passResponse) {
          return passResponse
        }
      }
      if (block === 'no_entitlement') {
        return NextResponse.json({ success: false, error: { code: 'FORBIDDEN', message: '구매 후 다운로드할 수 있습니다.' } }, { status: 403 })
      }

      if (block === 'pending_refund') {
        return NextResponse.json({
          success: false,
          error: { code: 'PENDING_REFUND', message: '환불 요청이 접수되어 심사 중입니다. 심사 중에는 다운로드할 수 없습니다.' },
        }, { status: 403 })
      }

      // DOWNLOAD_PERIOD_EXPIRED: 받기 버튼은 <a href> 이동이라 날 JSON 대신 자료 보관함으로 303 이동한다(안내 띠 문구는 DB downloadExpiredNotice).
      // 화면이 버튼을 미리 막으므로 '열어 둔 화면에서 기한이 지난 뒤 누른 경우'에만 온다. 거절된 시도는 다운로드 기록에 남기지 않는다
      // (기록이 환불 판정의 '받음'과 주문의 받은 뒤 기간 시작을 정한다). 보관함이 그 파일의 과목으로 열리게 과목을 싣는다.
      if (block === 'period_expired') {
        const libraryUrl = new URL('/library', request.url)
        libraryUrl.searchParams.set('subject', file.workspace_subject)
        libraryUrl.searchParams.set(MARKET_DOWNLOAD_EXPIRED_QUERY_KEY, MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE)
        return NextResponse.redirect(libraryUrl, 303)
      }

      return NextResponse.json({ success: false, error: { code: 'INVALID_ENTITLEMENT', message: '다운로드 권한의 구매 정보를 확인할 수 없습니다.' } }, { status: 500 })
    }

    const adminSupabase = createAdminClient()
    const { data, error } = await adminSupabase
      .storage
      .from(file.storage_bucket)
      .createSignedUrl(file.storage_path, 60 * 5, {
        download: file.original_file_name || true,
      })

    if (error || !data?.signedUrl) {
      return NextResponse.json({
        success: false,
        error: { code: 'SIGNED_URL_FAILED', message: error?.message || '다운로드 URL 생성에 실패했습니다.' },
      }, { status: 500 })
    }

    await recordMarketV2DownloadEvent({
      event_target_type: 'subproduct_file',
      asset_kind: 'subproduct_file',
      item_id: itemId,
      subproduct_file_id: file.id,
      order_id: entitlement.source_order_id,
      entitlement_id: entitlement.id,
      user_id: userId,
      ip_address: getIpAddress(request),
      user_agent: getUserAgent(request),
      signed_url_expires_at: new Date(Date.now() + (60 * 5 * 1000)).toISOString(),
      workspace_subject: file.workspace_subject,
    })

    return NextResponse.redirect(data.signedUrl)
  } catch (error) {
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '문제마켓 다운로드 처리에 실패했습니다.',
      },
    }, { status: 500 })
  }
}

async function handleLegacyMarketDownload(request: NextRequest, userId: string, itemId: string) {
  const assetKind = request.nextUrl.searchParams.get('assetKind')
  if (assetKind !== 'pdf' && assetKind !== 'hwp' && assetKind !== 'zip') {
    return NextResponse.json({ success: false, error: { code: 'INVALID_ASSET_KIND', message: 'assetKind는 pdf/hwp/zip 중 하나여야 합니다.' } }, { status: 400 })
  }

  try {
    const item = await getMarketItemById(itemId)

    if (item && item.deleted_at !== null) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '문제마켓 상품을 찾을 수 없습니다.' } }, { status: 404 })
    }

    if (!item) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '문제마켓 상품을 찾을 수 없습니다.' } }, { status: 404 })
    }

    const file = await getActiveMarketItemFile(itemId, assetKind, item.workspace_subject)
    if (!file) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '요청한 파일 자산을 찾을 수 없습니다.' } }, { status: 404 })
    }

    let purchaseId: string | null = null
    const purchaseCandidates = getMarketPurchaseKindsToCheck(assetKind as MarketPaidAssetKind)
    const purchases = await Promise.all(
      purchaseCandidates.map((purchaseKind) => findCompletedMarketPurchase(userId, itemId, purchaseKind, item.workspace_subject))
    )
    const purchase = purchases.find((candidate) => (
      candidate && isMarketAssetCoveredByPurchaseKind(assetKind as MarketPaidAssetKind, candidate.asset_kind as MarketPaidAssetKind)
    )) ?? null
    if (!purchase) {
      return NextResponse.json({ success: false, error: { code: 'FORBIDDEN', message: '구매 후 다운로드할 수 있습니다.' } }, { status: 403 })
    }
    purchaseId = purchase.id

    const hasPendingRefund = await hasPendingMarketRefundRequestForTarget({
      targetKind: 'legacy_purchase',
      legacyPurchaseId: purchaseId,
    })

    if (hasPendingRefund) {
      return NextResponse.json({
        success: false,
        error: { code: 'PENDING_REFUND', message: '환불 요청이 접수되어 심사 중입니다. 심사 중에는 다운로드할 수 없습니다.' },
      }, { status: 403 })
    }

    const adminSupabase = createAdminClient()
    const { data, error } = await adminSupabase
      .storage
      .from(file.storage_bucket)
      .createSignedUrl(file.storage_path, 60 * 5, {
        download: file.original_file_name || true,
      })

    if (error || !data?.signedUrl) {
      return NextResponse.json({
        success: false,
        error: { code: 'SIGNED_URL_FAILED', message: error?.message || '다운로드 URL 생성에 실패했습니다.' },
      }, { status: 500 })
    }

    await recordMarketDownloadEvent({
      asset_kind: assetKind,
      file_id: file.id,
      item_id: itemId,
      purchase_id: purchaseId,
      user_id: userId,
      ip_address: getIpAddress(request),
      workspace_subject: item.workspace_subject,
    })

    return NextResponse.redirect(data.signedUrl)
  } catch (error) {
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '문제마켓 다운로드 처리에 실패했습니다.',
      },
    }, { status: 500 })
  }
}

// ── 32번 연간 회원권(계획 8-1) ──────────────────────────────────────────────────────────────────────────
// 회원권 막힘은 날 JSON 대신 303 이동이다(받기 버튼은 <a href> 이동 — 28번 기한 종료 303 과 같은 이유). passBlock 값은 아래 허용 목록에서만 나온다.
// 상세로 보내는 3개(상세 화면이 market_pass_content.passBlock.<code> 안내 띠를 보인다). 과목을 함께 실어 상세가 과목 주소로 다시 보내며 값을 잃지 않게 한다.
const MARKET_PASS_ITEM_REDIRECT_CODES: readonly PassBlockCode[] = ['PASS_DAILY_LIMIT', 'PASS_ITEM_EXCLUDED', 'PASS_ON_HOLD']
// 기간은 있는데 상품이 공개가 아니게 된 경우(숨김 등). 비공개 상품 상세는 열리지 않을 수 있어 회원권 화면으로 보낸다.
const MARKET_PASS_NOT_AVAILABLE_CODE: PassBlockCode = 'PASS_ITEM_NOT_AVAILABLE'
const MARKET_PASS_PAGE_PATH = '/mypage/passes'

type MarketPassReserveResult =
  | { ok: true; storage_bucket: string; storage_path: string }
  | { ok: false; code: string; hasActivePass?: boolean }

function readMarketPassReserveResult(data: unknown): MarketPassReserveResult | null {
  if (typeof data !== 'object' || data === null) return null
  const row = data as Record<string, unknown>
  if (row.ok === true && typeof row.storage_bucket === 'string' && typeof row.storage_path === 'string') {
    return { ok: true, storage_bucket: row.storage_bucket, storage_path: row.storage_path }
  }
  if (row.ok === false && typeof row.code === 'string') {
    return { ok: false, code: row.code, hasActivePass: row.hasActivePass === true }
  }
  return null
}

// 개별 권한으로 받을 수 없는 파일을 회원권으로 받는다. DB 함수가 기간·제외·취소 표식·하루 상한을 보고 다운로드 기록(pass_file)을 남긴 뒤에만
// 서명 URL 을 만든다 — 이 기록이 회원권 환불 판정의 '받음'이다(거절된 시도는 함수가 기록 전에 막아 남지 않는다).
// 회원권이 없는 회원(PASS_NONE·기간 없는 PASS_ITEM_NOT_AVAILABLE·기간 없는 PASS_ITEM_EXCLUDED)이거나 함수를 부르지 못하면 null — 부른 쪽이 지금 응답을 그대로 낸다.
async function tryMarketPassDownload(
  request: NextRequest,
  userId: string,
  itemId: string,
  file: NonNullable<Awaited<ReturnType<typeof getActiveMarketSubproductFileForDownload>>>
): Promise<Response | null> {
  // 새 함수 타입은 src/types/supabase.ts 재생성 전이라 타입 없는 클라이언트로 부른다(30번 쿠폰 관례).
  const passDb = createAdminClient() as unknown as SupabaseClient
  const { data, error } = await passDb.rpc('reserve_market_pass_download', {
    p_user_id: userId,
    p_item_id: itemId,
    p_subproduct_file_id: file.id,
    p_ip_address: getIpAddress(request),
    p_user_agent: getUserAgent(request),
  })
  const result = error ? null : readMarketPassReserveResult(data)
  if (!result) {
    // 내주지 않는다(fail closed — 기록도 없음). 회원권이 없는 회원의 응답이 이 함수 때문에 바뀌지 않게 지금 응답으로 둔다.
    console.error('[market-download] 회원권 다운로드 판정 실패', error?.code ?? error?.message ?? 'invalid response')
    return null
  }

  if (result.ok) {
    const { data: signed, error: signError } = await passDb
      .storage
      .from(result.storage_bucket)
      .createSignedUrl(result.storage_path, 60 * 5, {
        download: file.original_file_name || true,
      })
    if (signError || !signed?.signedUrl) {
      // 기록은 남는다(그 기간은 '받음' — 계획 15절 R6). 회원이 알려 오면 대표가 콘솔에서 직접 처리한다(3-6).
      return NextResponse.json({
        success: false,
        error: { code: 'SIGNED_URL_FAILED', message: signError?.message || '다운로드 URL 생성에 실패했습니다.' },
      }, { status: 500 })
    }
    return NextResponse.redirect(signed.signedUrl)
  }

  const code = MARKET_PASS_ITEM_REDIRECT_CODES.find((allowed) => allowed === result.code)
  // 제외 상품은 기간이 없는 회원에게도 PASS_ITEM_EXCLUDED 가 온다 — 회원권이 없는 회원이므로 지금 응답 그대로.
  if (code && (code !== 'PASS_ITEM_EXCLUDED' || result.hasActivePass)) {
    const detailUrl = new URL(`/items/${encodeURIComponent(itemId)}`, request.url)
    detailUrl.searchParams.set('subject', file.workspace_subject)
    detailUrl.searchParams.set('passBlock', code)
    return NextResponse.redirect(detailUrl, 303)
  }
  if (result.code === MARKET_PASS_NOT_AVAILABLE_CODE && result.hasActivePass) {
    const passesUrl = new URL(MARKET_PASS_PAGE_PATH, request.url)
    passesUrl.searchParams.set('passBlock', MARKET_PASS_NOT_AVAILABLE_CODE)
    return NextResponse.redirect(passesUrl, 303)
  }
  return null
}
