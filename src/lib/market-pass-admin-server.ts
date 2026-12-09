import 'server-only'

import type { MarketPassAdminList, MarketPassGrantStatus } from '@/lib/market-pass'
import { MARKET_PASS_CONTENT_SETTING_KEY } from '@/lib/market-pass-content'
import {
  MARKET_PASS_ADMIN_EMAIL_SEARCH_MAX,
  MARKET_PASS_ADMIN_GENERAL_ERROR,
  describeMarketPassAdminError,
  isMarketPassGrantStatus,
} from '@/lib/market-pass-admin'
import { marketPassDb } from '@/lib/market-pass-server'

// 32번 묶음(연간 회원권) 11-2~11-5: 관리자 회원권 화면·route 의 서버 쪽(서비스 키). DB(M2·M3) 적용 뒤에만 운영에 나간다.
// 쓰기는 DB 함수(save_market_pass_product·save_market_pass_policy·save_market_pass_content)로만 — 행위자 권한·대표 전용 값은 함수가 다시 판정한다.
// DB 함수가 없는 읽기(상품 탭 제외 수·회원별 알림 기록)는 표를 직접 SELECT 한다(service_role SELECT — 설계 D4).
function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export class MarketPassAdminError extends Error {
  constructor(public readonly status: number, message: string, public readonly code: string) {
    super(message)
  }
}

export type MarketPassAdminRpc = 'save_market_pass_product' | 'save_market_pass_policy' | 'save_market_pass_content'

// 저장 함수 호출. {ok:false, code} 는 관리자 안내로 바꾸고, 모르는 코드·예외는 500 일반 안내(기록은 남긴다).
export async function callMarketPassAdminRpc(fn: MarketPassAdminRpc, params: Record<string, unknown>): Promise<Record<string, unknown>> {
  const { data, error } = await marketPassDb().rpc(fn, params)
  if (error) {
    const code = String(error.message ?? '').match(/PASS_[A-Z_]+/)?.[0]
    const known = code ? describeMarketPassAdminError(code) : null
    if (code && known) throw new MarketPassAdminError(known.status, known.error, code)
    console.error('[market-pass-admin] 회원권 함수 실패', { fn, code: error.code, message: error.message })
    throw new MarketPassAdminError(500, MARKET_PASS_ADMIN_GENERAL_ERROR, 'PASS_ADMIN_FAILED')
  }
  if (!isPlainObject(data)) {
    console.error('[market-pass-admin] 회원권 함수 응답 모양이 다름', { fn })
    throw new MarketPassAdminError(500, MARKET_PASS_ADMIN_GENERAL_ERROR, 'PASS_ADMIN_BAD_RESPONSE')
  }
  if (data.ok !== true) {
    const code = typeof data.code === 'string' ? data.code : 'PASS_ADMIN_FAILED'
    const known = describeMarketPassAdminError(code, data)
    if (known) throw new MarketPassAdminError(known.status, known.error, code)
    console.error('[market-pass-admin] 모르는 거절 코드', { fn, code })
    throw new MarketPassAdminError(500, MARKET_PASS_ADMIN_GENERAL_ERROR, code)
  }
  return data
}

// route 의 catch: 알려진 거절은 그 상태·문구, 나머지는 500 일반 안내.
export function marketPassAdminFailure(error: unknown, where: string): { status: number; body: { error: string; code: string } } {
  if (error instanceof MarketPassAdminError) return { status: error.status, body: { error: error.message, code: error.code } }
  console.error(`[market-pass-admin] ${where} 실패`, error)
  return { status: 500, body: { error: MARKET_PASS_ADMIN_GENERAL_ERROR, code: 'PASS_ADMIN_FAILED' } }
}

// ---------------------------------------------------------------------------------------------------------------
// 읽기
// ---------------------------------------------------------------------------------------------------------------
export interface MarketPassAdminFilters {
  email: string | null
  workspaceSubject: string | null
  grantStatus: MarketPassGrantStatus | null
}

export function normalizeMarketPassAdminFilters(input: { email?: string; subject?: string; status?: string }): MarketPassAdminFilters {
  const email = (input.email ?? '').trim()
  const subject = (input.subject ?? '').trim()
  return {
    email: email && email.length <= MARKET_PASS_ADMIN_EMAIL_SEARCH_MAX ? email : null,
    workspaceSubject: /^[a-z][a-z0-9_]{1,31}$/.test(subject) ? subject : null,
    grantStatus: isMarketPassGrantStatus(input.status) ? input.status : null,
  }
}

// 관리자 목록(list_market_pass_admin — 상품·환불 요청·열린 작업·수동 확인 주문·ⓔ 대상·기간·요청 이력). 실패하면 예외.
export async function listMarketPassAdmin(filters: MarketPassAdminFilters): Promise<MarketPassAdminList> {
  const params: Record<string, string> = {}
  if (filters.email) params.email = filters.email
  if (filters.workspaceSubject) params.workspaceSubject = filters.workspaceSubject
  if (filters.grantStatus) params.grantStatus = filters.grantStatus
  const { data, error } = await marketPassDb().rpc('list_market_pass_admin', { p_filters: params })
  if (error) throw new Error(`회원권 관리자 목록 조회 실패: ${error.code ?? error.message}`)
  const keys = ['products', 'refundRequests', 'openRefundJobs', 'manualReviewOrders', 'cancelRequestUnconfirmed', 'grants', 'requestHistory']
  if (!isPlainObject(data) || !keys.every((key) => Array.isArray(data[key]))) throw new Error('회원권 관리자 목록 응답 모양이 다름')
  return data as unknown as MarketPassAdminList
}

// 상품 탭 '제외 수'(과목별 — 판매 중·공개 자료 가운데 회원권 제외 체크된 것). 대상 수는 목록 함수의 itemCount.
export async function readMarketPassExcludedCounts(): Promise<Record<string, number>> {
  const { data, error } = await marketPassDb()
    .from('market_items')
    .select('workspace_subject')
    .eq('pass_excluded', true)
    .eq('status', 'published')
    .eq('is_active', true)
    .is('deleted_at', null)
  if (error) throw new Error(`회원권 제외 자료 수 조회 실패: ${error.code ?? error.message}`)
  const counts: Record<string, number> = {}
  for (const row of (Array.isArray(data) ? data : []) as { workspace_subject?: unknown }[]) {
    const subject = typeof row.workspace_subject === 'string' ? row.workspace_subject : ''
    counts[subject] = (counts[subject] ?? 0) + 1
  }
  return counts
}

// 회원별 만료 알림 기록(market_pass_reminders). 이메일로 찾은 회원의 것만 읽는다(오류 글은 싣지 않음).
export interface MarketPassReminderRow {
  id: string
  userId: string
  workspaceSubject: string
  expiresAt: string
  daysBefore: number
  siteSentAt: string | null
  siteSkipped: boolean
  emailSentAt: string | null
  emailAttempts: number
}

export async function readMarketPassReminders(userIds: string[]): Promise<MarketPassReminderRow[]> {
  if (userIds.length === 0) return []
  const { data, error } = await marketPassDb()
    .from('market_pass_reminders')
    .select('id, user_id, workspace_subject, expires_at, days_before, site_sent_at, site_skipped, email_sent_at, email_attempts')
    .in('user_id', userIds)
    .order('expires_at', { ascending: false })
    .order('days_before', { ascending: false })
  if (error) throw new Error(`회원권 알림 기록 조회 실패: ${error.code ?? error.message}`)
  return ((Array.isArray(data) ? data : []) as Record<string, unknown>[]).map((row) => ({
    id: String(row.id),
    userId: String(row.user_id),
    workspaceSubject: String(row.workspace_subject ?? ''),
    expiresAt: String(row.expires_at ?? ''),
    daysBefore: Number(row.days_before) || 0,
    siteSentAt: typeof row.site_sent_at === 'string' ? row.site_sent_at : null,
    siteSkipped: row.site_skipped === true,
    emailSentAt: typeof row.email_sent_at === 'string' ? row.email_sent_at : null,
    emailAttempts: Number(row.email_attempts) || 0,
  }))
}

// 회원 문구 저장 전 지금 값의 email 묶음(직원 저장 때 그대로 되돌려 넣는다 — DB 는 email 이 바뀌면 대표만 받는다).
// 키가 없으면 undefined.
export async function readMarketPassContentEmailGroup(): Promise<unknown> {
  const { data, error } = await marketPassDb().from('system_settings').select('value').eq('key', MARKET_PASS_CONTENT_SETTING_KEY).maybeSingle()
  if (error) throw new Error(`회원권 문구 조회 실패: ${error.code ?? error.message}`)
  const value = (data as { value?: unknown } | null)?.value
  return isPlainObject(value) ? value.email : undefined
}

// 이메일 켜기 가능 여부 표시용(9-2 — 발송 키·발신 주소는 환경변수). 값은 읽지 않고 있는지만 본다.
export function isMarketPassEmailConfigured(): boolean {
  return Boolean(process.env.RESEND_API_KEY) && Boolean(process.env.TRANSACTIONAL_EMAIL_FROM)
}
