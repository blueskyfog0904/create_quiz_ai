import { revalidateTag } from 'next/cache'
import { NextResponse } from 'next/server'
import { z } from 'zod'
import { resolveAdminWorkspaceSubject } from '@/lib/admin-workspace'
import { getMarketCategoryItemWorkspaceSubject } from '@/lib/market-categories-server'
import { adminApiGuardMessage, requireAdminApiPermission } from '@/lib/admin-permissions-server'
import type { AdminPermissionRequirement } from '@/lib/admin-permissions'
import { recordAdminAudit } from '@/lib/admin-audit-log-server'
import { deleteOrHideMarketItem } from '@/lib/market-item-cleanup'
import { MARKET_IMAGE_NOT_FOUND_MESSAGE, isMarketImageReferenceError } from '@/lib/market-images-server'
import { MARKET_CATEGORY_TREE_CACHE_TAG, MARKET_PUBLIC_LIST_CACHE_TAG } from '@/lib/market-images'
import { MARKET_ITEM_SOURCE_MAX } from '@/lib/market-item-options'
import { findMarketItemProductOptionProblem } from '@/lib/market-item-options-server'
import {
  getMarketItemBundleOptionForAdmin,
  getMarketItemById,
  getMarketItemByIdForAdmin,
  listMarketItemFiles,
  listMarketItemSubproductsForAdmin,
  listMarketSubproductFilesForAdmin,
  updateMarketItem,
} from '@/lib/market-items-server'

export const dynamic = 'force-dynamic'

// 17번: 출처 1~4 는 각 0~100자(빈 값은 NULL). 학년·자료유형은 과목별 DB 목록에서 고른 값만(지금 값과 같으면 통과).
const SOURCE_TOO_LONG = `출처는 칸마다 ${MARKET_ITEM_SOURCE_MAX}자 이하로 입력해 주세요.`

const MarketItemUpdateSchema = z.object({
  title: z.string().trim().min(1),
  summary: z.string().trim().optional(),
  description: z.string().trim().optional(),
  // undefined = 변경 없음, null = 이미지 해제
  thumbnailImageId: z.string().uuid().nullable().optional(),
  examYear: z.number().int().nullable().optional(),
  examMonth: z.number().int().min(1).max(12).nullable().optional(),
  gradeLevel: z.string().trim().optional(),
  sourceType: z.string().trim().optional(),
  source1: z.string().trim().max(MARKET_ITEM_SOURCE_MAX, SOURCE_TOO_LONG).optional(),
  source2: z.string().trim().max(MARKET_ITEM_SOURCE_MAX, SOURCE_TOO_LONG).optional(),
  source3: z.string().trim().max(MARKET_ITEM_SOURCE_MAX, SOURCE_TOO_LONG).optional(),
  source4: z.string().trim().max(MARKET_ITEM_SOURCE_MAX, SOURCE_TOO_LONG).optional(),
  questionCount: z.number().int().min(0).nullable().optional(),
  // undefined = 변경 없음. 카테고리는 필수라 해제(null)는 받지 않는다.
  categoryItemId: z.string().uuid().optional(),
  pdfPrice: z.number().int().min(0),
  hwpPrice: z.number().int().min(0),
  zipPrice: z.number().int().min(0),
  sortOrder: z.number().int().min(0).optional(),
  status: z.enum(['draft', 'published', 'hidden', 'archived']).optional(),
  draftSource: z.enum(['manual', 'auto_upload']).optional(),
  isActive: z.boolean().optional(),
  // 32번 8-4: '회원권 제외'. undefined = 변경 없음(편집 화면은 바꾼 경우에만 보낸다)
  passExcluded: z.boolean().optional(),
})

interface RouteContext {
  params: Promise<{ id: string }>
}

// 상품 등록·수정 권한(products.edit)을 공용 가드로 확인한다. 오류 응답은 이 route의 기존 형식을 따른다.
async function requireAdminUser(permission: AdminPermissionRequirement = 'products.edit') {
  const guard = await requireAdminApiPermission(permission)
  if ('error' in guard) {
    const code = guard.status === 401 ? 'UNAUTHORIZED' : guard.status === 403 ? 'FORBIDDEN' : 'INTERNAL_SERVER_ERROR'
    return { user: null, denied: NextResponse.json({ success: false, error: { code, message: adminApiGuardMessage(guard) } }, { status: guard.status }) } as const
  }
  return { user: { id: guard.access.userId }, denied: null } as const
}

export async function GET(_: Request, { params }: RouteContext) {
  const { denied } = await requireAdminUser()
  const { id } = await params
  const workspaceSubject = resolveAdminWorkspaceSubject(new URL(_.url).searchParams.get('subject'))

  if (denied) {
    return denied
  }

  try {
    const item = await getMarketItemByIdForAdmin(id, workspaceSubject)
    if (!item) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '문제마켓 상품을 찾을 수 없습니다.' } }, { status: 404 })
    }

    const [files, subproducts, subproductFiles, bundleOption] = await Promise.all([
      listMarketItemFiles(id, true, workspaceSubject),
      listMarketItemSubproductsForAdmin(id, workspaceSubject),
      listMarketSubproductFilesForAdmin(id, undefined, workspaceSubject),
      getMarketItemBundleOptionForAdmin(id, workspaceSubject),
    ])

    return NextResponse.json({ success: true, data: { item, files, subproducts, subproductFiles, bundleOption } })
  } catch (error) {
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '문제마켓 상품을 불러오지 못했습니다.',
      },
    }, { status: 500 })
  }
}

export async function PATCH(request: Request, { params }: RouteContext) {
  const { user, denied } = await requireAdminUser()
  const { id } = await params
  const workspaceSubject = resolveAdminWorkspaceSubject(new URL(request.url).searchParams.get('subject'))

  if (denied) {
    return denied
  }

  try {
    const body = await request.json()
    const parsed = MarketItemUpdateSchema.safeParse(body)
    const currentItem = await getMarketItemById(id, workspaceSubject)

    if (!parsed.success) {
      return NextResponse.json({
        success: false,
        error: { code: 'INVALID_INPUT', message: parsed.error.issues[0]?.message || '입력이 올바르지 않습니다.' },
      }, { status: 400 })
    }

    if (!currentItem) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '문제마켓 상품을 찾을 수 없습니다.' } }, { status: 404 })
    }

    if (typeof parsed.data.categoryItemId === 'string') {
      const categorySubject = await getMarketCategoryItemWorkspaceSubject(parsed.data.categoryItemId)
      if (categorySubject !== currentItem.workspace_subject) {
        return NextResponse.json({
          success: false,
          error: { code: 'INVALID_INPUT', message: '상품과 같은 과목의 카테고리를 선택해주세요.' },
        }, { status: 400 })
      }
    }

    // 학년·자료유형은 그 과목의 사용 중 목록에 있거나 상품의 지금 값과 같아야 한다(숨긴 항목·옛 값 상품도 다른 칸을 고칠 수 있게).
    const optionProblem = await findMarketItemProductOptionProblem(currentItem.workspace_subject, {
      gradeLevel: parsed.data.gradeLevel,
      sourceType: parsed.data.sourceType,
    }, { gradeLevel: currentItem.grade_level, sourceType: currentItem.source_type })
    if (optionProblem) {
      return NextResponse.json({ success: false, error: { code: 'INVALID_INPUT', message: optionProblem } }, { status: 400 })
    }

    const item = await updateMarketItem(id, {
      title: parsed.data.title,
      summary: parsed.data.summary,
      description: parsed.data.description,
      thumbnail_image_id: parsed.data.thumbnailImageId,
      exam_year: parsed.data.examYear ?? null,
      exam_month: parsed.data.examMonth ?? null,
      grade_level: parsed.data.gradeLevel,
      source_type: parsed.data.sourceType,
      source_1: parsed.data.source1,
      source_2: parsed.data.source2,
      source_3: parsed.data.source3,
      source_4: parsed.data.source4,
      question_count: parsed.data.questionCount,
      // undefined 그대로 전달 (updateMarketItem에서 변경 없음으로 처리)
      category_item_id: parsed.data.categoryItemId,
      pdf_price: parsed.data.pdfPrice,
      hwp_price: parsed.data.hwpPrice,
      zip_price: parsed.data.zipPrice,
      sort_order: parsed.data.sortOrder,
      status: parsed.data.status,
      draft_source: parsed.data.draftSource,
      is_active: parsed.data.isActive,
      pass_excluded: parsed.data.passExcluded,
      updated_by: user.id,
    })

    // 표시 이미지가 바뀔 수 있는 경우(상품 이미지 또는 대체 이미지를 정하는 카테고리 항목 변경)에만
    // 공개 목록 캐시(홈·보드)를 바로 갱신한다.
    const imageChanged = parsed.data.thumbnailImageId !== undefined && parsed.data.thumbnailImageId !== currentItem.thumbnail_image_id
    const categoryChanged = parsed.data.categoryItemId !== undefined && parsed.data.categoryItemId !== currentItem.category_item_id
    if (imageChanged || categoryChanged) {
      revalidateTag(MARKET_PUBLIC_LIST_CACHE_TAG, { expire: 0 })
    }
    // 칸별 상품 수가 바뀔 수 있으면(칸 변경·공개 상태 변경) 카테고리 트리 캐시도 갱신한다.
    const publicStateChanged = (parsed.data.status !== undefined && parsed.data.status !== currentItem.status)
      || (parsed.data.isActive !== undefined && parsed.data.isActive !== currentItem.is_active)
    if (categoryChanged || publicStateChanged) {
      revalidateTag(MARKET_CATEGORY_TREE_CACHE_TAG, { expire: 0 })
    }

    // 상태(공개·숨김 등)와 가격이 바뀐 저장만 작업 기록에 남긴다(실패해도 응답은 그대로).
    if (publicStateChanged) {
      await recordAdminAudit({
        actorId: user.id,
        action: 'market_item_status_change',
        targetType: 'market_item',
        targetId: id,
        details: {
          title: currentItem.title,
          before: { status: currentItem.status, is_active: currentItem.is_active },
          after: { status: item?.status ?? null, is_active: item?.is_active ?? null },
        },
      })
    }
    const priceKeys = ['pdf_price', 'hwp_price', 'zip_price'] as const
    if (item && priceKeys.some((key) => currentItem[key] !== item[key])) {
      await recordAdminAudit({
        actorId: user.id,
        action: 'market_item_price_change',
        targetType: 'market_item',
        targetId: id,
        details: {
          title: currentItem.title,
          before: Object.fromEntries(priceKeys.map((key) => [key, currentItem[key]])),
          after: Object.fromEntries(priceKeys.map((key) => [key, item[key]])),
        },
      })
    }

    // 32번 8-4·5-8: '회원권 제외'가 바뀐 저장만 작업 기록에 남긴다(앱 기록 — 그 순간부터 회원권으로 받을 수 없다/있다).
    const passExcludedBefore = currentItem.pass_excluded === true
    if (parsed.data.passExcluded !== undefined && item && (item.pass_excluded === true) !== passExcludedBefore) {
      await recordAdminAudit({
        actorId: user.id,
        action: 'market_pass_item_exclusion_change',
        targetType: 'market_item',
        targetId: id,
        details: {
          title: currentItem.title,
          workspace_subject: currentItem.workspace_subject,
          before: { pass_excluded: passExcludedBefore },
          after: { pass_excluded: item.pass_excluded === true },
        },
      })
    }

    return NextResponse.json({ success: true, data: item })
  } catch (error) {
    if (isMarketImageReferenceError(error)) {
      return NextResponse.json({
        success: false,
        error: { code: 'IMAGE_NOT_FOUND', message: MARKET_IMAGE_NOT_FOUND_MESSAGE },
      }, { status: 404 })
    }
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '문제마켓 상품 수정에 실패했습니다.',
      },
    }, { status: 500 })
  }
}

export async function DELETE(_: Request, { params }: RouteContext) {
  // 완전 삭제는 수정 권한과 별도인 삭제 권한(products.delete)이 필요하다.
  const { user, denied } = await requireAdminUser('products.delete')
  const { id } = await params
  const workspaceSubject = resolveAdminWorkspaceSubject(new URL(_.url).searchParams.get('subject'))

  if (denied) {
    return denied
  }

  try {
    const item = await getMarketItemById(id, workspaceSubject)
    if (!item) {
      return NextResponse.json({ success: false, error: { code: 'NOT_FOUND', message: '문제마켓 상품을 찾을 수 없습니다.' } }, { status: 404 })
    }

    // 구매·환불·후기 이력이 있으면 지우지 않고 숨김으로 바꾼다.
    const { result } = await deleteOrHideMarketItem({
      itemId: id,
      workspaceSubject: item.workspace_subject,
      updatedBy: user.id,
    })
    // 상품이 사라지거나 숨겨지면 공개 목록과 칸별 상품 수가 바뀐다.
    revalidateTag(MARKET_PUBLIC_LIST_CACHE_TAG, { expire: 0 })
    revalidateTag(MARKET_CATEGORY_TREE_CACHE_TAG, { expire: 0 })

    await recordAdminAudit({
      actorId: user.id,
      action: 'market_item_delete',
      targetType: 'market_item',
      targetId: id,
      details: { title: item.title, result },
    })

    return NextResponse.json({ success: true, data: { result } })
  } catch (error) {
    return NextResponse.json({
      success: false,
      error: {
        code: 'INTERNAL_SERVER_ERROR',
        message: error instanceof Error ? error.message : '문제마켓 상품 완전 삭제에 실패했습니다.',
      },
    }, { status: 500 })
  }
}
