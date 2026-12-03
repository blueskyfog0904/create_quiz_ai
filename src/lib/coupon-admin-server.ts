import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { z } from 'zod'
import { createAdminClient } from '@/lib/supabase/bypass'
import { normalizeListPage, normalizeListPageSize } from '@/lib/list-pagination'
import { COUPON_POLICY_SETTING_KEY } from '@/lib/coupon-redeem'
import {
  COUPON_ADMIN_GENERAL_ERROR,
  COUPON_ASSIGNEE_NAME_MAX,
  COUPON_REVOCATION_LIST_LIMIT,
  couponAssigneeLabel,
  couponLoginLabel,
  describeCouponAdminError,
  isCouponCodeStatus,
  isCouponKind,
  isCouponStatus,
  parseCouponPolicy,
  type CouponCodeStatus,
  type CouponKind,
  type CouponPolicy,
  type CouponStatus,
} from '@/lib/coupon-admin'

// 30번 묶음(쿠폰) 단계 5: 관리자 쿠폰 화면·route 의 서버 쪽(서비스 키). 코드 2차 — DB(M2) 적용 뒤에만 운영에 나간다.
// 번호 표(coupon_codes)는 서비스 키도 읽지 못하므로(계획 4-3) 번호·배포 집계는 DB 읽기 함수(get_coupon_detail·list_coupon_codes·
// list_coupon_distributions)로만 얻고, 그 밖의 쿠폰 표(쿠폰·사용·배포·배정 이력·회수)는 service_role SELECT 로 직접 읽는다(5-10).
// 새 함수·표 타입은 src/types/supabase.ts 를 다시 만들기 전이라(DB 가 운영에 아직 없음) 타입 없는 클라이언트 경계로 부르고 결과는 여기서 검사한다.
const db = () => createAdminClient() as unknown as SupabaseClient

export class CouponAdminError extends Error {
  constructor(public readonly status: number, message: string, public readonly code: string) {
    super(message)
  }
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
const text = (value: unknown): string | null => (typeof value === 'string' ? value : null)
const num = (value: unknown): number => {
  const number = Number(value)
  return Number.isFinite(number) ? number : 0
}

export type CouponAdminRpc =
  | 'create_coupon'
  | 'generate_coupon_codes'
  | 'take_coupon_codes'
  | 'set_coupon_distribution_assignee'
  | 'cancel_coupon_code_distribution'
  | 'reveal_taken_coupon_codes'
  | 'set_coupon_status'
  | 'revoke_coupon_credits'
  | 'preview_coupon_revoke'
  | 'set_coupon_policy'
  | 'save_coupon_content'

// 관리자 쿠폰 함수(SECURITY DEFINER — 행위자 권한은 함수가 다시 본다). 예외 이름은 한글 안내로 바꾸고, 모르는 예외는 500 일반 안내.
export async function callCouponAdminRpc(fn: CouponAdminRpc, params: Record<string, unknown>): Promise<Record<string, unknown>> {
  const { data, error } = await db().rpc(fn, params)
  if (error) {
    const rejection = describeCouponAdminError(error.message)
    if (rejection) throw new CouponAdminError(rejection.status, rejection.error, rejection.code)
    console.error('[coupon-admin] 쿠폰 함수 실패', { fn, code: error.code, message: error.message })
    throw new CouponAdminError(500, COUPON_ADMIN_GENERAL_ERROR, 'COUPON_ADMIN_FAILED')
  }
  if (!isPlainObject(data)) {
    console.error('[coupon-admin] 쿠폰 함수 응답 모양이 다름', { fn })
    throw new CouponAdminError(500, COUPON_ADMIN_GENERAL_ERROR, 'COUPON_ADMIN_BAD_RESPONSE')
  }
  return data
}

// 담당(배정) 입력(가져가기·담당 바꾸기 route 공통 — 계획 7-1): null(미지정) / 관리자 계정 / 이름 직접 입력 중 하나만. DB 가 다시 검사한다.
export const couponAssigneeSchema = z.union([
  z.null(),
  z.object({ type: z.literal('admin'), adminId: z.string().uuid() }).strict(),
  z.object({
    type: z.literal('name'),
    name: z.string().trim().min(1, '담당 이름을 적어 주세요.').max(COUPON_ASSIGNEE_NAME_MAX, `담당 이름은 ${COUPON_ASSIGNEE_NAME_MAX}자 이내로 적어 주세요.`)
      .regex(/^[^\u0000-\u001f\u007f]*$/, '담당 이름에 줄바꿈을 넣을 수 없습니다.'),
  }).strict(),
])

// route 의 catch: 알려진 거절은 그 상태·문구, 나머지는 500 일반 안내(기록은 남긴다).
export function couponAdminFailure(error: unknown, where: string): { status: number; body: { error: string; code: string } } {
  if (error instanceof CouponAdminError) return { status: error.status, body: { error: error.message, code: error.code } }
  console.error(`[coupon-admin] ${where} 실패`, error)
  return { status: 500, body: { error: COUPON_ADMIN_GENERAL_ERROR, code: 'COUPON_ADMIN_FAILED' } }
}

// ---------------------------------------------------------------------------------------------------------------
// 목록(/admin/coupons) — 쪽 크기 기본 20(50 선택), 만든 시각 최신 먼저(5회차 minor '쪽 크기·정렬 기본값').
// ---------------------------------------------------------------------------------------------------------------
export interface CouponListRow {
  id: string
  kind: CouponKind
  name: string
  creditsPerRedemption: number
  maxRedemptions: number
  redeemedCount: number
  status: CouponStatus
  redeemStartsAt: string
  redeemEndsAt: string | null
  createdBy: string | null
  createdAt: string
}

export interface CouponListResult {
  rows: CouponListRow[]
  totalCount: number
  page: number
  pageSize: number
  status: CouponStatus | null
  kind: CouponKind | null
}

export async function listCouponsForAdmin(input: { status?: string; kind?: string; page?: string; pageSize?: string }): Promise<CouponListResult> {
  const status = isCouponStatus(input.status) ? input.status : null
  const kind = isCouponKind(input.kind) ? input.kind : null
  const page = normalizeListPage(input.page)
  const pageSize = normalizeListPageSize(input.pageSize)
  let query = db()
    .from('coupons')
    .select('id, kind, name, credits_per_redemption, max_redemptions, redeemed_count, status, redeem_starts_at, redeem_ends_at, created_by_login, created_at', { count: 'exact' })
  if (status) query = query.eq('status', status)
  if (kind) query = query.eq('kind', kind)
  const { data, error, count } = await query
    .order('created_at', { ascending: false })
    .order('id', { ascending: true })
    .range((page - 1) * pageSize, page * pageSize - 1)
  if (error) throw new Error(`쿠폰 목록 조회 실패: ${error.code ?? error.message}`)
  const rows = (Array.isArray(data) ? data : []).map((row: Record<string, unknown>) => ({
    id: String(row.id),
    kind: isCouponKind(row.kind) ? row.kind : 'shared',
    name: String(row.name ?? ''),
    creditsPerRedemption: num(row.credits_per_redemption),
    maxRedemptions: num(row.max_redemptions),
    redeemedCount: num(row.redeemed_count),
    status: isCouponStatus(row.status) ? row.status : 'ended',
    redeemStartsAt: String(row.redeem_starts_at ?? ''),
    redeemEndsAt: text(row.redeem_ends_at),
    createdBy: couponLoginLabel(text(row.created_by_login)),
    createdAt: String(row.created_at ?? ''),
  }))
  return { rows, totalCount: count ?? rows.length, page, pageSize, status, kind }
}

// ---------------------------------------------------------------------------------------------------------------
// 상한 설정·마지막 변경(설정 화면·만들기 대화상자의 상한 표시)
// ---------------------------------------------------------------------------------------------------------------
export interface CouponPolicyState {
  // null: 키가 없음(DB 적용 전) 또는 형식이 틀림 — 화면은 '설정 확인 필요'
  policy: CouponPolicy | null
  lastChange: { login: string | null; at: string } | null
}

export async function readCouponPolicyState(): Promise<CouponPolicyState> {
  const [setting, change] = await Promise.all([
    db().from('system_settings').select('value').eq('key', COUPON_POLICY_SETTING_KEY).maybeSingle(),
    db().from('admin_audit_log').select('actor_email, created_at').eq('action', 'coupon_policy_update')
      .order('created_at', { ascending: false }).limit(1).maybeSingle(),
  ])
  if (setting.error) console.error('[coupon-admin] 상한 설정 조회 실패', { code: setting.error.code })
  if (change.error) console.error('[coupon-admin] 상한 설정 변경 기록 조회 실패', { code: change.error.code })
  const changeRow = change.error ? null : (change.data as { actor_email?: unknown; created_at?: unknown } | null)
  return {
    policy: setting.error ? null : parseCouponPolicy((setting.data as { value?: unknown } | null)?.value ?? null),
    lastChange: changeRow && typeof changeRow.created_at === 'string'
      ? { login: couponLoginLabel(text(changeRow.actor_email)), at: changeRow.created_at }
      : null,
  }
}

// ---------------------------------------------------------------------------------------------------------------
// 상세(get_coupon_detail — 행위자 권한 coupons.view 를 함수가 다시 본다)
// ---------------------------------------------------------------------------------------------------------------
export interface CouponDetail {
  id: string
  kind: CouponKind
  name: string
  creditsPerRedemption: number
  maxRedemptions: number
  validityDays: number
  onePerMember: boolean
  redeemStartsAt: string
  redeemEndsAt: string | null
  status: CouponStatus
  redeemedCount: number
  redeemedCredits: number
  revokedCredits: number
  createdBy: string | null
  createdAt: string
  statusChangedAt: string | null
  statusReason: string | null
  statusChangedBy: string | null
  statusChangedByOwner: boolean
  // 공용 번호 원문(공개용 — coupons.view 에게 보임). 1회용은 null.
  sharedCode: string | null
  codeCounts: Record<CouponCodeStatus, number>
  notDistributedAttempts: number
  recentFailures: number
}

// 쿠폰이 없으면 null(화면은 404).
export async function readCouponDetailForAdmin(actorId: string, couponId: string): Promise<CouponDetail | null> {
  const { data, error } = await db().rpc('get_coupon_detail', { p_actor: actorId, p_coupon_id: couponId })
  if (error) {
    if (describeCouponAdminError(error.message)?.code === 'COUPON_NOT_FOUND') return null
    throw new Error(`쿠폰 상세 조회 실패: ${describeCouponAdminError(error.message)?.code ?? error.code ?? error.message}`)
  }
  if (!isPlainObject(data) || !isPlainObject(data.coupon)) throw new Error('쿠폰 상세 응답 모양이 다름')
  const coupon = data.coupon
  const counts = isPlainObject(data.codeCounts) ? data.codeCounts : {}
  const codeCounts = { shared: 0, available: 0, distributed: 0, redeemed: 0, void: 0 } as Record<CouponCodeStatus, number>
  for (const [key, value] of Object.entries(counts)) if (isCouponCodeStatus(key)) codeCounts[key] = num(value)
  return {
    id: String(coupon.id),
    kind: isCouponKind(coupon.kind) ? coupon.kind : 'shared',
    name: String(coupon.name ?? ''),
    creditsPerRedemption: num(coupon.credits_per_redemption),
    maxRedemptions: num(coupon.max_redemptions),
    validityDays: num(coupon.validity_days),
    onePerMember: coupon.one_per_member !== false,
    redeemStartsAt: String(coupon.redeem_starts_at ?? ''),
    redeemEndsAt: text(coupon.redeem_ends_at),
    status: isCouponStatus(coupon.status) ? coupon.status : 'ended',
    redeemedCount: num(coupon.redeemed_count),
    redeemedCredits: num(coupon.redeemed_credits),
    revokedCredits: num(coupon.revoked_credits),
    createdBy: couponLoginLabel(text(coupon.created_by_login)),
    createdAt: String(coupon.created_at ?? ''),
    statusChangedAt: text(coupon.status_changed_at),
    statusReason: text(coupon.status_reason),
    statusChangedBy: couponLoginLabel(text(data.statusChangedByLogin)),
    statusChangedByOwner: data.statusChangedByOwner === true,
    sharedCode: text(data.sharedCode),
    codeCounts,
    notDistributedAttempts: num(data.notDistributedAttempts),
    recentFailures: num(data.recentFailures),
  }
}

// ---------------------------------------------------------------------------------------------------------------
// 번호 목록(list_coupon_codes) — 원문 없음, 끝 4자리·상태·담당(배정)·가져간 계정·메모. 정렬은 함수가 정함(만든 순).
// ---------------------------------------------------------------------------------------------------------------
export interface CouponCodeRow {
  id: string
  codeHint: string
  status: CouponCodeStatus
  distributionId: string | null
  distributedAt: string | null
  distributedBy: string | null
  distributedByRaw: string | null
  note: string | null
  assignee: string | null
  redeemedAt: string | null
  voidedAt: string | null
  voidReason: string | null
}

export interface CouponPageResult<Row> {
  rows: Row[]
  totalCount: number
  page: number
  pageSize: number
}

export async function listCouponCodesForAdmin(
  actorId: string,
  couponId: string,
  input: { status?: string; hint?: string; page?: string; pageSize?: string }
): Promise<CouponPageResult<CouponCodeRow> & { status: CouponCodeStatus | null; hint: string }> {
  const status = isCouponCodeStatus(input.status) ? input.status : null
  const hint = String(input.hint ?? '').trim().slice(0, 9)
  const page = normalizeListPage(input.page)
  const pageSize = normalizeListPageSize(input.pageSize)
  const { data, error } = await db().rpc('list_coupon_codes', {
    p_actor: actorId,
    p_coupon_id: couponId,
    p_status: status,
    p_hint: hint || null,
    p_limit: pageSize,
    p_offset: (page - 1) * pageSize,
  })
  if (error) throw new Error(`쿠폰 번호 목록 조회 실패: ${describeCouponAdminError(error.message)?.code ?? error.code ?? error.message}`)
  if (!isPlainObject(data) || !Array.isArray(data.rows)) throw new Error('쿠폰 번호 목록 응답 모양이 다름')
  const rows = data.rows.filter(isPlainObject).map((row) => ({
    id: String(row.id),
    codeHint: String(row.codeHint ?? ''),
    status: isCouponCodeStatus(row.status) ? row.status : 'available',
    distributionId: text(row.distributionId),
    distributedAt: text(row.distributedAt),
    distributedBy: couponLoginLabel(text(row.distributedByLogin)),
    distributedByRaw: text(row.distributedByLogin),
    note: text(row.note),
    assignee: couponAssigneeLabel({ adminLogin: text(row.assigneeAdminLogin), name: text(row.assigneeName) }),
    redeemedAt: text(row.redeemedAt),
    voidedAt: text(row.voidedAt),
    voidReason: text(row.voidReason),
  }))
  return { rows, totalCount: num(data.total), page, pageSize, status, hint }
}

// ---------------------------------------------------------------------------------------------------------------
// 배포 기록(list_coupon_distributions — 배포마다 사용·폐기·남은 수) + 담당 배정 이력(표 직접 읽기)
// ---------------------------------------------------------------------------------------------------------------
export interface CouponAssignmentHistoryRow {
  revision: number
  changedAt: string
  changedBy: string | null
  before: string | null
  after: string | null
  reason: string | null
}

export interface CouponDistributionRow {
  id: string
  createdAt: string
  actorId: string
  actorLogin: string | null
  count: number
  note: string
  assigneeAdminId: string | null
  assigneeName: string | null
  assignee: string | null
  assignmentRevision: number
  assignmentChangedAt: string | null
  redeemed: number
  voided: number
  remaining: number
  history: CouponAssignmentHistoryRow[]
}

export async function listCouponDistributionsForAdmin(
  actorId: string,
  couponId: string,
  input: { page?: string; pageSize?: string }
): Promise<CouponPageResult<CouponDistributionRow>> {
  const page = normalizeListPage(input.page)
  const pageSize = normalizeListPageSize(input.pageSize)
  const { data, error } = await db().rpc('list_coupon_distributions', {
    p_actor: actorId,
    p_coupon_id: couponId,
    p_limit: pageSize,
    p_offset: (page - 1) * pageSize,
  })
  if (error) throw new Error(`배포 기록 조회 실패: ${describeCouponAdminError(error.message)?.code ?? error.code ?? error.message}`)
  if (!isPlainObject(data) || !Array.isArray(data.rows)) throw new Error('배포 기록 응답 모양이 다름')
  const base = data.rows.filter(isPlainObject).map((row) => ({
    id: String(row.id),
    createdAt: String(row.createdAt ?? ''),
    actorId: String(row.actorId ?? ''),
    actorLogin: couponLoginLabel(text(row.actorLogin)),
    count: num(row.count),
    note: String(row.note ?? ''),
    assigneeAdminId: text(row.assigneeAdminId),
    assigneeName: text(row.assigneeName),
    assignee: couponAssigneeLabel({ adminLogin: text(row.assigneeAdminLogin), name: text(row.assigneeName) }),
    assignmentRevision: num(row.assignmentRevision),
    assignmentChangedAt: text(row.assignmentChangedAt),
    redeemed: num(row.redeemed),
    voided: num(row.voided),
    remaining: num(row.remaining),
    history: [] as CouponAssignmentHistoryRow[],
  }))

  // 담당이 한 번이라도 바뀐 배포만 이력을 읽는다(행을 펼치면 보임 — 7-2). 읽지 못하면 이력 없이 그린다(표시만 영향).
  const changedIds = base.filter((row) => row.assignmentRevision > 0).map((row) => row.id)
  if (changedIds.length > 0) {
    const history = await db()
      .from('coupon_distribution_assignments')
      .select('distribution_id, revision, before_admin_login, before_name, after_admin_login, after_name, actor_login, reason, created_at')
      .in('distribution_id', changedIds)
      .order('revision', { ascending: false })
    if (history.error) {
      console.error('[coupon-admin] 담당 배정 이력 조회 실패', { code: history.error.code })
    } else {
      for (const item of (history.data ?? []) as Record<string, unknown>[]) {
        const row = base.find((candidate) => candidate.id === item.distribution_id)
        row?.history.push({
          revision: num(item.revision),
          changedAt: String(item.created_at ?? ''),
          changedBy: couponLoginLabel(text(item.actor_login)),
          before: couponAssigneeLabel({ adminLogin: text(item.before_admin_login), name: text(item.before_name) }),
          after: couponAssigneeLabel({ adminLogin: text(item.after_admin_login), name: text(item.after_name) }),
          reason: text(item.reason),
        })
      }
    }
  }
  return { rows: base, totalCount: num(data.total), page, pageSize }
}

// ---------------------------------------------------------------------------------------------------------------
// 사용 기록 = coupon_redemptions ⟕ coupon_distributions ⟕ profiles(5-10). 회원 이메일은 page 가 열람 기록을 남긴 뒤에만 보인다.
// 쪽 크기 기본 20, 받은 시각 최신 먼저. 필터 '가져간 계정'·'담당'은 그 쿠폰의 배포 기록에서 고른다.
// ---------------------------------------------------------------------------------------------------------------
export interface CouponRedemptionRow {
  id: string
  userId: string | null
  // 열람 기록 전 원문(page 가 기록 실패면 지운다). 탈퇴·완전 삭제 회원은 null.
  email: string | null
  withdrawn: boolean
  credits: number
  expiresAt: string
  redeemedAt: string
  revokedAt: string | null
  revokedCredits: number | null
  codeHint: string
  distributionId: string | null
  taker: string | null
  assignee: string | null
  note: string | null
  distributedAt: string | null
}

export interface CouponRedemptionFilters {
  takers: string[]
  assignees: string[]
}

interface DistributionSummary {
  id: string
  actorLogin: string | null
  assignee: string | null
  note: string | null
  createdAt: string | null
}

export async function listCouponRedemptionsForAdmin(
  couponId: string,
  input: { page?: string; pageSize?: string; taker?: string; assignee?: string }
): Promise<CouponPageResult<CouponRedemptionRow> & { filters: CouponRedemptionFilters; taker: string; assignee: string }> {
  const page = normalizeListPage(input.page)
  const pageSize = normalizeListPageSize(input.pageSize)
  const taker = String(input.taker ?? '').trim()
  const assignee = String(input.assignee ?? '').trim()

  const distributions = await db()
    .from('coupon_distributions')
    .select('id, actor_login, assignee_admin_login, assignee_name, note, created_at')
    .eq('coupon_id', couponId)
  if (distributions.error) throw new Error(`배포 기록 조회 실패: ${distributions.error.code ?? distributions.error.message}`)
  const summaries: DistributionSummary[] = ((distributions.data ?? []) as Record<string, unknown>[]).map((row) => ({
    id: String(row.id),
    actorLogin: couponLoginLabel(text(row.actor_login)),
    assignee: couponAssigneeLabel({ adminLogin: text(row.assignee_admin_login), name: text(row.assignee_name) }),
    note: text(row.note),
    createdAt: text(row.created_at),
  }))
  const filters: CouponRedemptionFilters = {
    takers: [...new Set(summaries.map((row) => row.actorLogin).filter((value): value is string => Boolean(value)))].sort(),
    assignees: [...new Set(summaries.map((row) => row.assignee).filter((value): value is string => Boolean(value)))].sort(),
  }
  const matched = summaries.filter((row) => (!taker || row.actorLogin === taker) && (!assignee || row.assignee === assignee))
  const filtering = Boolean(taker || assignee)
  if (filtering && matched.length === 0) return { rows: [], totalCount: 0, page, pageSize, filters, taker, assignee }

  let query = db()
    .from('coupon_redemptions')
    .select('id, user_id, credits, expires_at, redeemed_at, revoked_at, revoked_credits, code_hint, distribution_id', { count: 'exact' })
    .eq('coupon_id', couponId)
  if (filtering) query = query.in('distribution_id', matched.map((row) => row.id))
  const { data, error, count } = await query
    .order('redeemed_at', { ascending: false })
    .order('id', { ascending: true })
    .range((page - 1) * pageSize, page * pageSize - 1)
  if (error) throw new Error(`사용 기록 조회 실패: ${error.code ?? error.message}`)
  const raw = (data ?? []) as Record<string, unknown>[]

  const userIds = [...new Set(raw.map((row) => text(row.user_id)).filter((value): value is string => Boolean(value)))]
  const profiles = new Map<string, { email: string | null; withdrawn: boolean }>()
  if (userIds.length > 0) {
    const read = await db().from('profiles').select('id, email, withdrawn_at').in('id', userIds)
    if (read.error) throw new Error(`사용 기록 회원 조회 실패: ${read.error.code ?? read.error.message}`)
    for (const row of (read.data ?? []) as Record<string, unknown>[]) {
      profiles.set(String(row.id), { email: text(row.email), withdrawn: Boolean(row.withdrawn_at) })
    }
  }
  const byDistribution = new Map(summaries.map((row) => [row.id, row]))

  const rows = raw.map((row) => {
    const userId = text(row.user_id)
    const profile = userId ? profiles.get(userId) : undefined
    const withdrawn = !userId || !profile || profile.withdrawn
    const distribution = text(row.distribution_id) ? byDistribution.get(String(row.distribution_id)) : undefined
    return {
      id: String(row.id),
      userId,
      email: withdrawn ? null : profile?.email ?? null,
      withdrawn,
      credits: num(row.credits),
      expiresAt: String(row.expires_at ?? ''),
      redeemedAt: String(row.redeemed_at ?? ''),
      revokedAt: text(row.revoked_at),
      revokedCredits: row.revoked_credits === null || row.revoked_credits === undefined ? null : num(row.revoked_credits),
      codeHint: String(row.code_hint ?? ''),
      distributionId: text(row.distribution_id),
      taker: distribution?.actorLogin ?? null,
      assignee: distribution?.assignee ?? null,
      note: distribution?.note ?? null,
      distributedAt: distribution?.createdAt ?? null,
    }
  })
  return { rows, totalCount: count ?? rows.length, page, pageSize, filters, taker, assignee }
}

// ---------------------------------------------------------------------------------------------------------------
// 회수 기록(최근 50건) · 여러 회차 회수가 끝나지 않았는지(5회차 minor — partial 회수 중 재개 막기)
// ---------------------------------------------------------------------------------------------------------------
export interface CouponRevocationRow {
  id: string
  scope: 'coupon' | 'redemption'
  actor: string | null
  reason: string
  redemptions: number
  revoked: number
  unrecoverable: number
  expired: number
  remaining: number
  createdAt: string
}

export async function listCouponRevocationsForAdmin(couponId: string): Promise<CouponRevocationRow[]> {
  const { data, error } = await db()
    .from('coupon_revocations')
    .select('id, scope, actor_login, reason, total_redemptions, revoked_credits, unrecoverable_credits, expired_credits, remaining_redemptions, created_at')
    .eq('coupon_id', couponId)
    .order('created_at', { ascending: false })
    .order('id', { ascending: true })
    .limit(COUPON_REVOCATION_LIST_LIMIT)
  if (error) throw new Error(`회수 기록 조회 실패: ${error.code ?? error.message}`)
  return ((data ?? []) as Record<string, unknown>[]).map((row) => ({
    id: String(row.id),
    scope: row.scope === 'redemption' ? 'redemption' : 'coupon',
    actor: couponLoginLabel(text(row.actor_login)),
    reason: String(row.reason ?? ''),
    redemptions: num(row.total_redemptions),
    revoked: num(row.revoked_credits),
    unrecoverable: num(row.unrecoverable_credits),
    expired: num(row.expired_credits),
    remaining: num(row.remaining_redemptions),
    createdAt: String(row.created_at ?? ''),
  }))
}

// 마지막 '쿠폰 전체' 회수가 여러 회차 중 끝나지 않았으면 아직 회수되지 않은 지급 건 수, 아니면 0.
// 읽지 못하면 null(화면은 재개 버튼을 막지 않고 '회수 진행 확인 불가' 안내).
export async function readCouponRevokeBacklog(couponId: string): Promise<number | null> {
  const latest = await db()
    .from('coupon_revocations')
    .select('remaining_redemptions')
    .eq('coupon_id', couponId)
    .eq('scope', 'coupon')
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  if (latest.error) {
    console.error('[coupon-admin] 회수 진행 조회 실패', { code: latest.error.code })
    return null
  }
  if (!latest.data || num((latest.data as { remaining_redemptions?: unknown }).remaining_redemptions) <= 0) return 0
  const left = await db()
    .from('coupon_redemptions')
    .select('id', { count: 'exact', head: true })
    .eq('coupon_id', couponId)
    .is('revoked_at', null)
  if (left.error) {
    console.error('[coupon-admin] 회수 남은 건수 조회 실패', { code: left.error.code })
    return null
  }
  return left.count ?? 0
}

// ---------------------------------------------------------------------------------------------------------------
// 담당 선택 목록(가져가기·담당 바꾸기 대화상자 — 5-10): 활성 관리자 계정의 id·로그인 ID 만. 회원 정보가 아니다.
// page 가 coupons.distribute·coupons.manage 가 있을 때만 부른다.
// ---------------------------------------------------------------------------------------------------------------
export interface CouponAssigneeOption {
  id: string
  login: string
}

export async function listCouponAssigneeOptions(): Promise<CouponAssigneeOption[]> {
  const { data, error } = await db()
    .from('profiles')
    .select('id, email')
    .eq('is_admin', true)
    .is('withdrawn_at', null)
    .order('email', { ascending: true })
  if (error) throw new Error(`관리자 계정 목록 조회 실패: ${error.code ?? error.message}`)
  return ((data ?? []) as Record<string, unknown>[]).flatMap((row) => {
    const login = couponLoginLabel(text(row.email))
    return login ? [{ id: String(row.id), login }] : []
  })
}
