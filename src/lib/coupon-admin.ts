// 30번 묶음(쿠폰) 단계 5: 관리자 쿠폰 화면·route 가 같이 쓰는 규칙(의존은 순수 모듈만 — 화면·서버·시험이 같이 쓴다).
// 데이터(쿠폰·번호·상한 값·회원 문구)는 DB 에만 있다. 여기는 이름표(관리자 내부 용어 — 코드 관례, 계획 6-2 끝)·입력 검사·
// DB 예외 이름 → 한글 안내 표(계획 7-1 '모든 관리자 route')·담당(배정) 규칙(계획 3-7 4-1)만 둔다.
// 이 파일은 코드 2차다(DB M2 적용 뒤에만 운영에 나간다 — 계획 6-2 '코드 1차·2차 나누기').
import { extractAdminLoginId } from '@/lib/admin-accounts-shared'
import { formatCount } from '@/lib/admin-format'

export const COUPON_KIND_LABELS = { shared: '공용 번호', single_use: '1회용 번호 묶음' } as const
export type CouponKind = keyof typeof COUPON_KIND_LABELS
export const COUPON_KINDS = Object.keys(COUPON_KIND_LABELS) as CouponKind[]

export const COUPON_STATUS_LABELS = { active: '진행 중', paused: '일시 중지', ended: '종료' } as const
export type CouponStatus = keyof typeof COUPON_STATUS_LABELS
export const COUPON_STATUSES = Object.keys(COUPON_STATUS_LABELS) as CouponStatus[]

export const COUPON_CODE_STATUS_LABELS = {
  shared: '공용',
  available: '미배포',
  distributed: '배포됨',
  redeemed: '사용됨',
  void: '폐기',
} as const
export type CouponCodeStatus = keyof typeof COUPON_CODE_STATUS_LABELS
export const COUPON_CODE_STATUSES = Object.keys(COUPON_CODE_STATUS_LABELS) as CouponCodeStatus[]

export function isCouponKind(value: unknown): value is CouponKind {
  return typeof value === 'string' && Object.prototype.hasOwnProperty.call(COUPON_KIND_LABELS, value)
}
export function isCouponStatus(value: unknown): value is CouponStatus {
  return typeof value === 'string' && Object.prototype.hasOwnProperty.call(COUPON_STATUS_LABELS, value)
}
export function isCouponCodeStatus(value: unknown): value is CouponCodeStatus {
  return typeof value === 'string' && Object.prototype.hasOwnProperty.call(COUPON_CODE_STATUS_LABELS, value)
}

// 입력 글자 수(DB CHECK 와 같은 값 — 계획 4-2·5-1·5-3·5-3-1)
export const COUPON_NAME_MAX = 60
export const COUPON_REASON_MAX = 500
export const COUPON_NOTE_MAX = 200
export const COUPON_ASSIGNEE_NAME_MAX = 40

// 상세 화면 탭(주소 ?tab=)
export const COUPON_DETAIL_TABS = ['codes', 'redemptions', 'distributions', 'revocations'] as const
export type CouponDetailTab = (typeof COUPON_DETAIL_TABS)[number]
export const COUPON_DETAIL_TAB_LABELS: Record<CouponDetailTab, string> = {
  codes: '번호 목록',
  redemptions: '사용 기록',
  distributions: '배포 기록',
  revocations: '회수 기록',
}
export function resolveCouponDetailTab(value: unknown, kind: CouponKind): CouponDetailTab {
  const tab = (COUPON_DETAIL_TABS as readonly string[]).includes(String(value)) ? (value as CouponDetailTab) : null
  // 공용 쿠폰에는 번호 목록·배포 기록이 없다(번호 1개 — 상세 위쪽에 원문이 보인다).
  if (kind === 'shared') return tab === 'revocations' ? 'revocations' : 'redemptions'
  return tab ?? 'codes'
}
export function couponDetailTabs(kind: CouponKind): CouponDetailTab[] {
  return kind === 'shared' ? ['redemptions', 'revocations'] : [...COUPON_DETAIL_TABS]
}

// 회수 기록 탭은 최근 몇 건만 보인다(회수는 드물다 — 쪽 나눔 없음).
export const COUPON_REVOCATION_LIST_LIMIT = 50

// ---------------------------------------------------------------------------------------------------------------
// 상한 설정(system_settings 'coupon_policy', 계획 4-4). 값은 DB 에만 있다 — 여기는 키 목록·검사 규칙(DB coupon_policy_valid 와 같음).
// 충전 환불 일수와의 관계('최대 유효일수 + 충전 환불 일수 + 1 < 365')는 화면이 모르는 값이라 DB 가 저장할 때 다시 본다.
// ---------------------------------------------------------------------------------------------------------------
export const COUPON_POLICY_NUMBER_KEYS = [
  'maxCreditsPerRedemption',
  'maxTotalCreditsPerCoupon',
  'staffDailyTotalCredits',
  'maxCodesPerBatch',
  'maxTakePerAction',
  'defaultValidityDays',
  'maxValidityDays',
  'failLimit',
  'failWindowMinutes',
  'revokeBatchSize',
] as const
export type CouponPolicyNumberKey = (typeof COUPON_POLICY_NUMBER_KEYS)[number]

export const COUPON_POLICY_LABELS: Record<CouponPolicyNumberKey, { label: string; unit: string }> = {
  maxCreditsPerRedemption: { label: '1장당 최대 크레딧', unit: '크레딧' },
  maxTotalCreditsPerCoupon: { label: '쿠폰 1개 총 지급량 최대', unit: '크레딧' },
  staffDailyTotalCredits: { label: '직원 하루 내보내기 총량(공용 만들기 + 번호 가져가기)', unit: '크레딧' },
  maxCodesPerBatch: { label: '한 번에 만드는 1회용 번호 최대', unit: '개' },
  maxTakePerAction: { label: '한 번에 가져가는 번호 최대', unit: '개' },
  defaultValidityDays: { label: '받은 크레딧 기본 유효일수', unit: '일' },
  maxValidityDays: { label: '받은 크레딧 최대 유효일수', unit: '일' },
  failLimit: { label: '회원 실패 허용 횟수', unit: '번' },
  failWindowMinutes: { label: '실패를 세는 시간(넘으면 이 시간 동안 막음)', unit: '분' },
  revokeBatchSize: { label: '회수 한 번에 처리하는 지급 건수', unit: '건' },
}

export interface CouponPolicy extends Record<CouponPolicyNumberKey, number> {
  version: number
  redeemEnabled: boolean
}

const INT_MAX = 2147483647
const isPositiveInteger = (value: unknown): value is number =>
  typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= INT_MAX

// DB 값 → 설정. 키가 정확히 12개(모르는 키·빠진 키 없음)이고 형식이 맞을 때만. 아니면 null(화면은 '설정 확인 필요').
export function parseCouponPolicy(value: unknown): CouponPolicy | null {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return null
  const source = value as Record<string, unknown>
  const expected = ['version', 'redeemEnabled', ...COUPON_POLICY_NUMBER_KEYS]
  const keys = Object.keys(source)
  if (keys.length !== expected.length || !expected.every((key) => keys.includes(key))) return null
  if (typeof source.redeemEnabled !== 'boolean' || !isPositiveInteger(source.version)) return null
  for (const key of COUPON_POLICY_NUMBER_KEYS) if (!isPositiveInteger(source[key])) return null
  return source as unknown as CouponPolicy
}

// 저장 전 검사(DB coupon_policy_valid 와 같은 범위 — 충전 환불 일수 관계만 빼고). 틀린 곳 문구 목록(빈 배열 = 통과).
export function validateCouponPolicyInput(value: Record<CouponPolicyNumberKey, number>): string[] {
  const problems: string[] = []
  for (const key of COUPON_POLICY_NUMBER_KEYS) {
    if (!isPositiveInteger(value[key])) problems.push(`${COUPON_POLICY_LABELS[key].label}: 1 이상의 정수로 입력해 주세요.`)
  }
  if (problems.length > 0) return problems
  if (value.defaultValidityDays > value.maxValidityDays) problems.push('기본 유효일수는 최대 유효일수보다 클 수 없습니다.')
  if (value.maxValidityDays > 300) problems.push('최대 유효일수는 300일 이하여야 합니다.')
  if (value.maxCreditsPerRedemption > value.maxTotalCreditsPerCoupon) problems.push('1장당 최대 크레딧은 쿠폰 1개 총 지급량보다 클 수 없습니다.')
  if (value.maxTotalCreditsPerCoupon > 100000000) problems.push('쿠폰 1개 총 지급량은 100,000,000 크레딧 이하여야 합니다.')
  if (value.maxCodesPerBatch > 5000) problems.push('한 번에 만드는 번호는 5,000개 이하여야 합니다.')
  if (value.maxTakePerAction > 5000) problems.push('한 번에 가져가는 번호는 5,000개 이하여야 합니다.')
  if (value.failWindowMinutes > 1440) problems.push('실패를 세는 시간은 1,440분(하루) 이하여야 합니다.')
  if (value.revokeBatchSize > 2000) problems.push('회수 한 번에 처리하는 건수는 2,000건 이하여야 합니다.')
  return problems
}

// ---------------------------------------------------------------------------------------------------------------
// 담당(배정) — 2026-12-03 대표 답 Q5(계획 3-7 4-1). 기록·표시용이고 권한·하루 상한에 끼지 않는다.
// ---------------------------------------------------------------------------------------------------------------
export type CouponAssigneeInput = null | { type: 'admin'; adminId: string } | { type: 'name'; name: string }

const CONTROL_CHARACTER = /[\u0000-\u001f\u007f]/

// 이름 직접 입력 검사(DB CHECK 와 같음: 앞뒤 공백 뺀 1~40자, 줄바꿈·제어 문자 없음). 통과면 null.
export function couponAssigneeNameProblem(name: string): string | null {
  const trimmed = name.trim()
  if (!trimmed) return '담당 이름을 적어 주세요.'
  if (trimmed.length > COUPON_ASSIGNEE_NAME_MAX) return `담당 이름은 ${COUPON_ASSIGNEE_NAME_MAX}자 이내로 적어 주세요.`
  if (CONTROL_CHARACTER.test(trimmed)) return '담당 이름에 줄바꿈을 넣을 수 없습니다.'
  return null
}

// route → DB 인자. 둘 다 null = 미지정. 계정과 이름을 함께 넘기지 않는다(DB 도 다시 거절).
export function couponAssigneeRpcArgs(input: CouponAssigneeInput): { p_assignee_admin_id: string | null; p_assignee_name: string | null } {
  if (!input) return { p_assignee_admin_id: null, p_assignee_name: null }
  if (input.type === 'admin') return { p_assignee_admin_id: input.adminId, p_assignee_name: null }
  return { p_assignee_admin_id: null, p_assignee_name: input.name.trim() }
}

// 화면 표시: 계정이면 로그인 ID(관리자 도메인이 아니면 이메일 전체 — 기존 extractAdminLoginId 규칙, 계획 1-2 Q5), 이름이면 이름, 없으면 null.
export function couponAssigneeLabel(assignee: { adminLogin?: string | null; name?: string | null } | null | undefined): string | null {
  if (!assignee) return null
  if (assignee.adminLogin) return extractAdminLoginId(assignee.adminLogin)
  if (assignee.name) return assignee.name
  return null
}

// 로그인 ID 스냅샷(이메일) → 화면 표시
export function couponLoginLabel(login: string | null | undefined): string | null {
  return login ? extractAdminLoginId(login) : null
}

// [담당 바꾸기] 를 보일지(최종 판정은 DB set_coupon_distribution_assignee): 그 배포의 실행자 본인이고 distribute 가 있음,
// 또는 manage(대표 포함). 담당으로 배정된 관리자라는 것만으로는 보이지 않는다(계획 4-5 표).
export function canChangeCouponAssignee(input: { actorId: string; viewerId: string; canDistribute: boolean; canManage: boolean }): boolean {
  return input.canManage || (input.canDistribute && input.actorId === input.viewerId)
}

// ---------------------------------------------------------------------------------------------------------------
// 만들기 입력의 총량 미리 보기(최종 판정은 DB — 계획 7-2 '입력 중 총 지급량과 상한을 함께 보이고 넘으면 버튼을 막는다').
// ---------------------------------------------------------------------------------------------------------------
export function couponCreateTotal(credits: number, count: number): number {
  return Number.isFinite(credits) && Number.isFinite(count) ? credits * count : 0
}

// ---------------------------------------------------------------------------------------------------------------
// DB 예외 이름 → 한글 안내(계획 7-1: 관리자 지급 route 방식). 알 수 없는 예외는 null(route 가 500 + 일반 안내).
// 이름 목록은 계획 5-0 예외 전부와 같다(계약 시험이 M2 의 RAISE 이름과 대조). COUPON_SELF_TARGET 은 M2 가 쓰지 않아 뺐다(구현 기록 U2 5).
// 보호 트리거(…_APPEND_ONLY)·받기 이중 안전(COUPON_CODE_STATE_CHANGED)은 정상 경로로 나오지 않는 코드 오류라 일반 안내(500)로 둔다.
// ---------------------------------------------------------------------------------------------------------------
type CouponAdminErrorEntry = readonly [status: number, message: (value: number | null) => string]

const credits = (value: number | null) => (value === null ? '' : `${formatCount(value)} `)

export const COUPON_ADMIN_ERRORS: Readonly<Record<string, CouponAdminErrorEntry>> = {
  COUPON_ACTOR_FORBIDDEN: [403, () => '이 작업을 할 권한이 없습니다.'],
  COUPON_INPUT_INVALID: [400, () => '입력 내용이 올바르지 않습니다. 다시 확인해 주세요.'],
  COUPON_POLICY_INVALID: [409, () => '쿠폰 상한 설정이 올바르지 않아 처리하지 못했습니다. 쿠폰 설정 화면에서 값을 확인해 주세요(충전 환불 일수와의 관계 포함).'],
  COUPON_CREDITS_OVER_LIMIT: [409, (limit) => `1장 크레딧은 ${credits(limit)}크레딧 이하로 정해 주세요(쿠폰 설정 상한).`],
  COUPON_TOTAL_OVER_LIMIT: [409, (limit) => `쿠폰 1개 총 지급량이 상한(${credits(limit)}크레딧)을 넘습니다.`],
  COUPON_STAFF_DAILY_LIMIT: [403, (remaining) => `오늘 직원 쿠폰 내보내기 상한을 넘습니다. 오늘 남은 양: ${credits(remaining)}크레딧. 대표 관리자에게 요청해 주세요.`],
  COUPON_VALIDITY_OVER_LIMIT: [409, (limit) => `유효일수는 ${limit ?? ''}일 이하로 정해 주세요(쿠폰 설정 상한).`],
  COUPON_BATCH_OVER_LIMIT: [409, (limit) => `한 번에 만드는 번호는 ${limit ?? ''}개 이하로 정해 주세요.`],
  COUPON_TAKE_OVER_LIMIT: [409, (limit) => `한 번에 가져가는 번호는 ${limit ?? ''}개 이하로 정해 주세요.`],
  COUPON_NOT_FOUND: [404, () => '쿠폰을 찾을 수 없습니다. 새로고침해 주세요.'],
  COUPON_KIND_MISMATCH: [409, () => '이 쿠폰 종류에서는 할 수 없는 작업입니다.'],
  COUPON_NOT_ACTIVE: [409, () => '지금 상태에서는 할 수 없습니다. 번호 가져가기는 진행 중이고 사용 기간이 남은 쿠폰만, 쿠폰 전체 회수는 일시 중지한 쿠폰만 할 수 있습니다.'],
  COUPON_ENDED: [409, () => '종료된 쿠폰입니다. 종료는 되돌릴 수 없습니다.'],
  COUPON_CODES_NOT_ENOUGH: [409, (available) => `남은 미배포 번호가 ${available ?? 0}개뿐입니다. 개수를 줄이거나 번호를 더 만들어 주세요.`],
  COUPON_CODE_NOT_CANCELLABLE: [409, () => '배포 취소할 수 없는 번호가 있습니다(이미 사용·폐기됨). 새로고침해 확인해 주세요.'],
  COUPON_CODE_NOT_YOURS: [403, () => '다른 관리자가 가져간 번호는 쿠폰 발급·관리 권한이 있어야 배포 취소할 수 있습니다.'],
  COUPON_IDEMPOTENCY_CONFLICT: [409, () => '이 창에서 보낸 이전 요청이 이미 처리되었습니다. 창을 닫고 새로고침해 결과를 확인한 뒤 다시 시도해 주세요.'],
  COUPON_CODE_GENERATION_FAILED: [500, () => '번호를 만들지 못했습니다. 잠시 후 다시 시도해 주세요.'],
  COUPON_REVOKE_NOT_FOUND: [404, () => '회수할 지급 기록이 없습니다(이미 회수했거나 다른 쿠폰의 기록). 새로고침해 주세요.'],
  COUPON_CONTENT_REVISION_CONFLICT: [409, () => '다른 관리자가 먼저 문구를 저장했습니다. 새로고침해 바뀐 문구를 확인해 주세요.'],
  COUPON_CONTENT_INVALID: [400, () => '문구 형식이 올바르지 않습니다. 빈 칸·줄바꿈·허용되지 않은 자리표시가 없는지 확인해 주세요.'],
  COUPON_ONE_PER_MEMBER_OWNER_ONLY: [403, () => "'회원당 1번'을 끈 쿠폰은 대표 관리자만 만들 수 있습니다."],
  COUPON_RESUME_OWNER_ONLY: [403, () => '대표 관리자가 중지한 쿠폰은 대표 관리자만 재개할 수 있습니다.'],
  COUPON_ASSIGNEE_INVALID: [400, () => '담당 값이 올바르지 않습니다. 활성 관리자 계정을 고르거나 이름을 1~40자로 적어 주세요.'],
  COUPON_DISTRIBUTION_NOT_FOUND: [404, () => '배포 기록을 찾을 수 없습니다. 새로고침해 주세요.'],
  COUPON_ASSIGNMENT_FORBIDDEN: [403, () => '담당은 그 번호를 가져간 계정, 쿠폰 발급·관리 권한자, 대표 관리자만 바꿀 수 있습니다.'],
  COUPON_ASSIGNMENT_REVISION_CONFLICT: [409, () => '다른 관리자가 먼저 바꿨어요 — 새로 고친 값을 확인해 주세요.'],
  COUPON_POLICY_VERSION_CONFLICT: [409, () => '다른 관리자가 먼저 설정을 저장했습니다. 새로고침해 바뀐 값을 확인해 주세요.'],
}

export interface CouponAdminRejection {
  status: number
  code: string
  error: string
}

// 예외 글 'COUPON_X' 또는 'COUPON_X limit=123'(remaining=·available=·revision=·version=) → 안내. 모르면 null.
export function describeCouponAdminError(message: string | null | undefined): CouponAdminRejection | null {
  const match = String(message ?? '').match(/(COUPON_[A-Z_]+)(?: [a-z]+=(\d+))?/)
  if (!match) return null
  const entry = COUPON_ADMIN_ERRORS[match[1]]
  if (!entry) return null
  const value = match[2] === undefined ? null : Number(match[2])
  return { status: entry[0], code: match[1], error: entry[1](value) }
}

export const COUPON_ADMIN_GENERAL_ERROR = '쿠폰 작업을 처리하지 못했습니다. 잠시 후 다시 시도해 주세요.'
