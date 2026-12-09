// 32번 묶음(연간 회원권) 4-5: 회원 화면 문구(system_settings 'market_pass_content')의 규칙. 문구 자체는 DB 에만 있다(코드에 기본 문구 없음 —
// M2 는 { "version": 1 } 만 넣고 초안은 시행 스크립트가 넣는다). DB 검사(market_pass_content_valid)는 모양만 보므로 키 목록의 기준은 이 파일이다.
// 값 모양: { version, passesPage: {...}, checkout: { ..., errors: {...} }, result, itemDetail, passBlock, mypage: { ..., refundRequestErrors, refundWithdrawErrors },
//           common: { statusLabels: {...}, genericError }, cart, email }. 글은 문자열, 목록 키(cautions·checkoutItems)는 문자열 또는 문자열 배열.
// 키가 없거나 비었으면 그 글만 없는 것으로 본다(화면은 오류 글 대신 common.genericError, 그것도 없으면 글 없이 실패 표시 — 날 코드를 보이지 않음).
// 화면(클라이언트)에서도 쓰므로 의존성 없이 둔다.

import {
  MARKET_PASS_CHECKOUT_ERROR_CODES,
  MARKET_PASS_NOTICE_CHANGED_CODE,
  MARKET_PASS_REFUND_REQUEST_ERROR_CODES,
  MARKET_PASS_STATUS_LABEL_KEYS,
  MARKET_PASS_WITHDRAW_ERROR_CODES,
  PASS_BLOCK_CODES,
} from '@/lib/market-pass'

export const MARKET_PASS_CONTENT_SETTING_KEY = 'market_pass_content'

// 묶음 경로(값 안의 위치, 점으로 잇는다) → 키 목록. 글 하나의 경로는 '묶음.키'(예: 'checkout.errors.PASS_PRICE_CHANGED').
export const MARKET_PASS_CONTENT_KEYS = {
  passesPage: [
    'title',
    'intro',
    'scopeDescription',
    'cardPriceLabel',
    'cardDurationLabel',
    'cardDailyLimitLabel',
    'cardRefundSummary',
    'refundNotice',
    'cardItemCountLabel',
    'buyButton',
    'extendButton',
    'extendNotice',
    'myStatusActive',
    'myStatusNext',
    'myStatusNextWaiting',
    'comingSoon',
    'noProducts',
    'cautions',
  ],
  checkout: ['checkoutItems', 'agreeLabel', 'phoneLabel', 'payButton', 'noticeChanged', 'loginRequired'],
  'checkout.errors': MARKET_PASS_CHECKOUT_ERROR_CODES,
  result: ['completed', 'pending', 'failed', 'expired', 'refunded', 'goToItems'],
  itemDetail: ['passDownloadLabel', 'passBanner', 'todayCountLabel', 'excludedItem', 'promoLink', 'onHoldNotice', 'ownedFileNotice'],
  passBlock: PASS_BLOCK_CODES,
  mypage: [
    'cardTitle',
    'cardEmpty',
    'periodListTitle',
    'refundGuide',
    'periodRefundInfo',
    'refundButton',
    'refundConfirm',
    'refundConfirmButton',
    'refundRequested',
    'refundWithdrawButton',
    'refundWithdrawConfirm',
    'refundWithdrawConfirmButton',
    'refundWithdrawDone',
    'refundRequestRejected',
    'paymentsLineLabel',
  ],
  'mypage.refundRequestErrors': MARKET_PASS_REFUND_REQUEST_ERROR_CODES,
  'mypage.refundWithdrawErrors': MARKET_PASS_WITHDRAW_ERROR_CODES,
  common: ['genericError'],
  'common.statusLabels': MARKET_PASS_STATUS_LABEL_KEYS,
  cart: ['passCoveredNotice'],
  // 저장은 대표만(DB save_market_pass_content). 발신 주소는 문구가 아니라 환경변수(9-2).
  email: ['fromName', 'subject', 'bodyText'],
} as const

export type MarketPassContentGroup = keyof typeof MARKET_PASS_CONTENT_KEYS
export const MARKET_PASS_CONTENT_GROUPS = Object.keys(MARKET_PASS_CONTENT_KEYS) as MarketPassContentGroup[]

export type MarketPassContentPath = {
  [G in MarketPassContentGroup]: `${G}.${(typeof MARKET_PASS_CONTENT_KEYS)[G][number]}`
}[MarketPassContentGroup]

// 목록 키(문자열 또는 문자열 배열). checkoutItems 는 DB 가 줄바꿈으로 이어 정본 고지를 만든다(build_market_pass_checkout_notice).
export const MARKET_PASS_CONTENT_LIST_PATHS = ['passesPage.cautions', 'checkout.checkoutItems'] as const
export type MarketPassContentListPath = (typeof MARKET_PASS_CONTENT_LIST_PATHS)[number]
export type MarketPassContentTextPath = Exclude<MarketPassContentPath, MarketPassContentListPath>

export interface MarketPassContent {
  version: number
  // 있는(비지 않은) 글만 들어 있다(앞뒤 공백 뺌)
  texts: Partial<Record<MarketPassContentTextPath, string>>
  lists: Partial<Record<MarketPassContentListPath, string[]>>
}

// 자리표시(4-5). 과목 이름은 문구에 글자로 쓰지 않고 {과목} 으로 쓴다.
export const MARKET_PASS_CONTENT_PLACEHOLDERS = [
  '{과목}',
  '{가격}',
  '{기간}',
  '{시작일}',
  '{만료일}',
  '{다음시작일}',
  '{하루상한}',
  '{환불기간}',
  '{환불기한}',
  '{요청시각}',
  '{남은일수}',
  '{오늘수}',
  '{받은수}',
  '{사유}',
] as const
export type MarketPassContentPlaceholder = (typeof MARKET_PASS_CONTENT_PLACEHOLDERS)[number]

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

const isListPath = (path: string): path is MarketPassContentListPath =>
  (MARKET_PASS_CONTENT_LIST_PATHS as readonly string[]).includes(path)

function readGroup(value: Record<string, unknown>, group: string): Record<string, unknown> | null {
  let node: unknown = value
  for (const part of group.split('.')) {
    if (!isPlainObject(node)) return null
    node = node[part]
  }
  return isPlainObject(node) ? node : null
}

// DB 값 → 문구. 값이 객체가 아니거나 version 이 양의 정수가 아니면 null(키가 없음·읽기 실패와 같게 다룬다).
// 목록에 없는 키는 버리고, 비었거나 문자열이 아닌 글은 없는 것으로 본다.
export function parseMarketPassContent(value: unknown): MarketPassContent | null {
  if (!isPlainObject(value)) return null
  const version = value.version
  if (typeof version !== 'number' || !Number.isInteger(version) || version < 1) return null
  const content: MarketPassContent = { version, texts: {}, lists: {} }
  for (const group of MARKET_PASS_CONTENT_GROUPS) {
    const node = readGroup(value, group)
    if (!node) continue
    for (const key of MARKET_PASS_CONTENT_KEYS[group]) {
      const path = `${group}.${key}` as MarketPassContentPath
      const raw = node[key]
      if (isListPath(path)) {
        const items = (Array.isArray(raw) ? raw : [raw])
          .filter((item): item is string => typeof item === 'string')
          .map((item) => item.trim())
          .filter((item) => item !== '')
        if (items.length > 0) content.lists[path] = items
      } else if (typeof raw === 'string' && raw.trim() !== '') {
        content.texts[path] = raw.trim()
      }
    }
  }
  return content
}

export type MarketPassContentValues = Partial<Record<MarketPassContentPlaceholder, string | number>>

const PLACEHOLDER_TOKEN = /\{[^{}]*\}/g

// 자리표시 치환(한 번에 바꾼다 — 값 속 {…} 는 다시 풀리지 않음). 숫자는 천 단위 쉼표(가격은 DB 고지와 같은 꼴).
// 값이 없는 자리표시는 그대로 둔다.
export function fillMarketPassText(template: string, values: MarketPassContentValues): string {
  return template.replace(PLACEHOLDER_TOKEN, (token) => {
    const value = values[token as MarketPassContentPlaceholder]
    if (value === undefined || value === null) return token
    return typeof value === 'number' ? value.toLocaleString('ko-KR') : value
  })
}

// 회원 route 오류 코드 → 문구. 그 코드의 글이 없으면 common.genericError, 그것도 없으면 null(화면은 글 없이 실패 표시만).
// 결제 주문의 PASS_NOTICE_CHANGED(409 다시 동의)는 checkout.noticeChanged 를 쓴다.
export type MarketPassErrorGroup = 'checkout.errors' | 'passBlock' | 'mypage.refundRequestErrors' | 'mypage.refundWithdrawErrors'

export function pickMarketPassErrorText(content: MarketPassContent | null, group: MarketPassErrorGroup, code: string | null | undefined): string | null {
  if (!content) return null
  const own = group === 'checkout.errors' && code === MARKET_PASS_NOTICE_CHANGED_CODE
    ? content.texts['checkout.noticeChanged']
    : code
      ? content.texts[`${group}.${code}` as MarketPassContentTextPath]
      : undefined
  return own ?? content.texts['common.genericError'] ?? null
}
