// 32번 묶음(연간 회원권) 11-2~11-5: 관리자 회원권 화면·route 의 규칙(순수 — 화면·route·시험이 같이 쓴다. 의존성은 순수 모듈만).
// 숫자 범위(가격·기간·하루 상한·알림 일수)는 DB 함수(save_market_pass_product·save_market_pass_policy)가 판정한다 — 여기·화면에 범위 숫자를 두지 않는다.
// 여기 있는 글은 관리자 화면 글이다(회원 문구는 DB market_pass_content 에만 — src/lib/market-pass-content.ts).
import { formatWon } from '@/lib/admin-format'
import type { AdminTone } from '@/lib/admin-status-tone'
import type { MarketPassGrantStatus } from '@/lib/market-pass'
import {
  MARKET_PASS_CONTENT_GROUPS,
  MARKET_PASS_CONTENT_KEYS,
  MARKET_PASS_CONTENT_LIST_PATHS,
  type MarketPassContentGroup,
} from '@/lib/market-pass-content'

// 화면 탭(주소 tab 값). 'refunds' 는 대표 돈 처리 구역(pass-money-panel.tsx — 코드 2차 P6).
export const MARKET_PASS_ADMIN_TABS = ['products', 'settings', 'content', 'list', 'refunds'] as const
export type MarketPassAdminTab = (typeof MARKET_PASS_ADMIN_TABS)[number]
export const MARKET_PASS_ADMIN_TAB_LABELS: Record<MarketPassAdminTab, string> = {
  products: '상품',
  settings: '설정',
  content: '회원 문구',
  list: '회원권 목록',
  refunds: '환불',
}
export function isMarketPassAdminTab(value: unknown): value is MarketPassAdminTab {
  return typeof value === 'string' && (MARKET_PASS_ADMIN_TABS as readonly string[]).includes(value)
}

// DB 함수가 받는 사유 길이(save_market_pass_product·save_market_pass_policy 의 char_length(v_reason) > 500)
export const MARKET_PASS_ADMIN_REASON_MAX = 500
// list_market_pass_admin 의 이메일 검색어 길이(char_length(v_email) > 200 이면 예외)
export const MARKET_PASS_ADMIN_EMAIL_SEARCH_MAX = 200

// ── 기간 상태(market_pass_grants.status) — 관리자 이름표·색 ─────────────────────────────────────────────────────
export const MARKET_PASS_GRANT_STATUSES = ['active', 'refund_pending', 'held', 'refunded', 'revoked'] as const satisfies readonly MarketPassGrantStatus[]
export const MARKET_PASS_GRANT_STATUS_ADMIN_LABELS: Record<MarketPassGrantStatus, string> = {
  active: '이용 중',
  refund_pending: '환불 요청 처리 중',
  held: '확인 중(격리)',
  refunded: '환불됨',
  revoked: '회수됨',
}
export const MARKET_PASS_GRANT_STATUS_TONES: Record<MarketPassGrantStatus, AdminTone> = {
  active: 'success',
  refund_pending: 'warning',
  held: 'warning',
  refunded: 'info',
  revoked: 'danger',
}
export function isMarketPassGrantStatus(value: unknown): value is MarketPassGrantStatus {
  return typeof value === 'string' && (MARKET_PASS_GRANT_STATUSES as readonly string[]).includes(value)
}

// ── 회원 문구 편집 ─────────────────────────────────────────────────────────────────────────────────────────
export const MARKET_PASS_CONTENT_GROUP_ADMIN_LABELS: Record<MarketPassContentGroup, string> = {
  passesPage: '회원권 화면(/passes)',
  checkout: '결제 화면',
  'checkout.errors': '결제 화면 — 오류 안내(코드별)',
  result: '결제 결과 화면',
  itemDetail: '자료 상세',
  passBlock: '다운로드 막힘 안내(코드별)',
  mypage: '마이페이지 > 회원권',
  'mypage.refundRequestErrors': '마이페이지 — 환불 요청 오류 안내(코드별)',
  'mypage.refundWithdrawErrors': '마이페이지 — 요청 취소 오류 안내(코드별)',
  common: '공통',
  'common.statusLabels': '공통 — 기간 상태 이름',
  cart: '장바구니',
  email: '만료 알림 이메일(저장은 대표만)',
}

export const MARKET_PASS_CONTENT_EMAIL_GROUP: MarketPassContentGroup = 'email'

// 편집 칸 경로 전부('묶음.키') — 화면 칸과 route 검사가 같은 목록을 쓴다.
export const MARKET_PASS_CONTENT_PATHS: string[] = MARKET_PASS_CONTENT_GROUPS.flatMap((group) =>
  (MARKET_PASS_CONTENT_KEYS[group] as readonly string[]).map((key) => `${group}.${key}`)
)

export function isMarketPassContentListPath(path: string): boolean {
  return (MARKET_PASS_CONTENT_LIST_PATHS as readonly string[]).includes(path)
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

// 편집 칸 값(글: texts, 목록: lists) → DB 에 넣을 중첩 값(version 은 DB 함수가 +1 해서 붙인다).
// 목록 밖 경로가 있으면 거절한다. 빈 글·빈 목록은 키를 넣지 않는다(그 글만 없는 것으로 본다 — 4-5).
export function buildMarketPassContentValue(input: { texts?: unknown; lists?: unknown }):
  | { ok: true; value: Record<string, unknown> }
  | { ok: false; error: string } {
  const texts = input.texts ?? {}
  const lists = input.lists ?? {}
  if (!isPlainObject(texts) || !isPlainObject(lists)) return { ok: false, error: '문구 내용이 올바르지 않습니다.' }
  const known = new Set(MARKET_PASS_CONTENT_PATHS)
  for (const path of Object.keys(texts)) {
    if (!known.has(path) || isMarketPassContentListPath(path)) return { ok: false, error: `모르는 문구 칸입니다: ${path}` }
  }
  for (const path of Object.keys(lists)) {
    if (!isMarketPassContentListPath(path)) return { ok: false, error: `모르는 목록 칸입니다: ${path}` }
  }

  const value: Record<string, unknown> = {}
  const nodeOf = (group: string): Record<string, unknown> => {
    let node = value
    for (const part of group.split('.')) {
      if (!isPlainObject(node[part])) node[part] = {}
      node = node[part] as Record<string, unknown>
    }
    return node
  }
  for (const group of MARKET_PASS_CONTENT_GROUPS) {
    for (const key of MARKET_PASS_CONTENT_KEYS[group] as readonly string[]) {
      const path = `${group}.${key}`
      if (isMarketPassContentListPath(path)) {
        const raw = lists[path]
        if (raw === undefined) continue
        if (!Array.isArray(raw) || !raw.every((item) => typeof item === 'string')) return { ok: false, error: `목록 칸 값이 올바르지 않습니다: ${path}` }
        const items = raw.map((item) => item.trim()).filter((item) => item !== '')
        if (items.length > 0) nodeOf(group)[key] = items
      } else {
        const raw = texts[path]
        if (raw === undefined) continue
        if (typeof raw !== 'string') return { ok: false, error: `문구 칸 값이 올바르지 않습니다: ${path}` }
        const text = raw.trim()
        if (text !== '') nodeOf(group)[key] = text
      }
    }
  }
  return { ok: true, value }
}

// ── 설정: 알림 일수 입력('30, 7' — 쉼표·공백으로 나눔). 정수가 아닌 조각이 있으면 null(범위·개수는 DB 가 본다).
export function parseReminderDaysInput(text: string): number[] | null {
  const parts = text.split(/[\s,]+/).filter((part) => part !== '')
  if (!parts.every((part) => /^\d+$/.test(part))) return null
  return parts.map(Number)
}

// ── DB 함수 거절 코드 → 관리자 안내(상태 코드·글). 숫자는 DB 가 돌려준 값만 쓴다. ───────────────────────────────
type AdminErrorEntry = [status: number, message: (data: Record<string, unknown>) => string]
const text = (message: string) => () => message
const CONFLICT = '다른 관리자가 먼저 저장했습니다. 새로고침해 최신 값을 확인한 뒤 다시 고쳐 주세요.'

const MARKET_PASS_ADMIN_ERRORS: Record<string, AdminErrorEntry> = {
  // 상품(save_market_pass_product)
  PASS_PRODUCT_INPUT_INVALID: [400, text('상품 값이 올바르지 않습니다. 과목 코드(영문 소문자로 시작)·과목 이름·표시 이름·가격·기간과 사유를 확인해 주세요.')],
  PASS_PRODUCT_FORBIDDEN: [403, text('회원권 상품을 바꿀 권한이 없습니다.')],
  PASS_PRODUCT_SUBJECT_EXISTS: [409, text('이미 있는 과목 코드입니다.')],
  PASS_PRODUCT_NOT_FOUND: [404, text('상품을 찾지 못했습니다. 새로고침해 주세요.')],
  PASS_PRODUCT_REVISION_CONFLICT: [409, text(CONFLICT)],
  PASS_PRODUCT_SUBJECT_IMMUTABLE: [400, text('과목 코드는 바꿀 수 없습니다.')],
  PASS_PRODUCT_PRICE_ABOVE_MAX: [400, (data) => `가격이 가격 상한(${formatWon(Number(data.maxPriceWon))})보다 큽니다. 상한은 대표가 '설정' 탭에서 바꿉니다.`],
  PASS_PRODUCT_NO_ITEMS: [400, text('이 과목의 회원권 대상 자료가 0개라 판매를 켤 수 없습니다.')],
  // 설정(save_market_pass_policy)
  PASS_POLICY_INPUT_INVALID: [400, text('설정 값이 올바르지 않습니다. 변경 사유를 적었는지 확인해 주세요.')],
  PASS_POLICY_FORBIDDEN: [403, text('회원권 설정을 바꿀 권한이 없습니다.')],
  PASS_POLICY_VERSION_CONFLICT: [409, text(CONFLICT)],
  PASS_POLICY_REFUND_DAYS_LOCKED: [400, text('환불 일수는 이 화면에서 바꾸지 않습니다(약관 개정과 함께 바꿉니다).')],
  PASS_POLICY_INVALID: [400, text('설정 값이 허용 범위를 벗어났습니다(하루 상한·알림 일수 개수와 범위, 중복을 확인해 주세요).')],
  PASS_POLICY_PAYMENT_METHOD_UNKNOWN: [400, text('등록되지 않은 결제수단이 들어 있습니다.')],
  PASS_POLICY_OWNER_ONLY: [403, text('회원 공개 켜기·이메일 켜기·가격 상한 변경은 대표만 할 수 있습니다.')],
  PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED: [400, text('가격 상한을 올리려면 페이앱·카드사 결제 한도를 확인했다는 확인이 필요합니다.')],
  PASS_POLICY_MAX_BELOW_PRICE: [400, (data) => `판매 중인 상품 가격(${formatWon(Number(data.maxSalesPrice))})보다 낮게 내릴 수 없습니다.`],
  // 회원 문구(save_market_pass_content)
  PASS_CONTENT_INPUT_INVALID: [400, text('문구 내용이 올바르지 않습니다.')],
  PASS_CONTENT_FORBIDDEN: [403, text('회원 문구를 바꿀 권한이 없습니다.')],
  PASS_CONTENT_VERSION_CONFLICT: [409, text(CONFLICT)],
  PASS_CONTENT_INVALID: [400, (data) => `문구 형식이 맞지 않습니다${typeof data.field === 'string' ? `(${data.field})` : ''}. 글이 너무 길지 않은지 확인해 주세요.`],
  PASS_CONTENT_EMAIL_INVALID: [400, text('이메일 본문에는 HTML 기호(< >)나 주소(http·www)를 넣을 수 없습니다. 링크는 코드가 붙입니다.')],
  PASS_CONTENT_EMAIL_OWNER_ONLY: [403, text('이메일 문구는 대표만 바꿀 수 있습니다.')],
  PASS_CONTENT_PII: [400, text('문구에 전화번호·이메일·계좌번호처럼 보이는 글이 있어 저장하지 않았습니다.')],
}

export const MARKET_PASS_ADMIN_GENERAL_ERROR = '회원권 작업을 처리하지 못했습니다. 잠시 후 다시 시도해 주세요.'

export function describeMarketPassAdminError(code: string, data: Record<string, unknown> = {}): { status: number; error: string } | null {
  const entry = MARKET_PASS_ADMIN_ERRORS[code]
  return entry ? { status: entry[0], error: entry[1](data) } : null
}

export const MARKET_PASS_ADMIN_ERROR_CODES = Object.keys(MARKET_PASS_ADMIN_ERRORS)
