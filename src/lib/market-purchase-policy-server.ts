import 'server-only'

import { createHash } from 'node:crypto'
import { revalidateTag, unstable_cache } from 'next/cache'
import { createAdminClient } from '@/lib/supabase/bypass'
import {
  buildMarketPurchaseNoticeText,
  buildMarketPurchaseNoticeTexts,
  fillMarketPurchasePolicyTexts,
  hasMarketDownloadPlaceholder,
  MARKET_PURCHASE_POLICY_SETTING_KEY,
  MARKET_PURCHASE_POLICY_TEXT_KEYS,
  parseMarketPurchaseNotice,
  parseMarketPurchasePolicy,
  readMarketDownloadPeriodSetting,
  readMarketPurchaseExtraTexts,
  toMarketDownloadPeriodDays,
  type MarketDownloadPeriodDays,
  type MarketDownloadPeriodSetting,
  type MarketPurchaseExtraTextKey,
  type MarketPurchaseExtraTexts,
  type MarketPurchaseNotice,
  type MarketPurchasePolicy,
  type MarketPurchasePolicyTexts,
  type MarketPurchasePolicyView,
} from '@/lib/market-purchase-policy'
import type { Json } from '@/types/supabase'
import {
  areCheckoutConsentLinksVisible,
  parseCheckoutConsentBundle,
  parseMarketCartTexts,
  readMarketCartInsufficientTexts,
  readCheckoutConsentFormat,
  type CheckoutConsentBundle,
  type CheckoutConsentFormat,
  type MarketCartInsufficientKey,
  type MarketCartInsufficientTexts,
  type MarketCartTexts,
} from '@/lib/checkout-consent'
import {
  buildCheckoutConsentBundle,
  buildCheckoutConsentBundleIgnoringLinks,
  buildMarketCartTexts,
  readRawSiteFooterValue,
  recordCheckoutConsentUnavailableAlert,
} from '@/lib/checkout-consent-server'
import { isCheckoutConsentPreview, readCheckoutConsentPreviewKeys } from '@/lib/checkout-consent-preview'

// 지문 = sha256(채운 체크 문구 + "\n" + 채운 고지 본문). DB 함수 record_purchase_notice_ack 와 같은 규칙.
export function computeMarketPurchaseNoticeSha256(checkboxLabel: string, confirmNotice: string): string {
  return createHash('sha256').update(buildMarketPurchaseNoticeText(checkboxLabel, confirmNotice), 'utf8').digest('hex')
}

// setting·extraTexts 를 넘기지 않으면 두 일수 없음·새 문구 없음(28번 전과 같은 값)으로 만든다.
export function toMarketPurchasePolicyView(
  policy: MarketPurchasePolicy,
  setting: MarketDownloadPeriodSetting = { status: 'none' },
  extraTexts: MarketPurchaseExtraTexts = readMarketPurchaseExtraTexts(null)
): MarketPurchasePolicyView {
  const downloadPeriod = toMarketDownloadPeriodDays(setting)
  const filled = fillMarketPurchasePolicyTexts(policy, downloadPeriod)
  // 28번 8-1 실패 범위 표: 두 일수가 없거나 틀려 채울 숫자가 없는데 새 자리표시가 남은 글은 비워 내려 준다(화면이 그 줄을 숨긴다 — 중괄호를 그대로 보이지 않음).
  if (!downloadPeriod) {
    for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) {
      if (hasMarketDownloadPlaceholder(filled[key])) filled[key] = ''
    }
  }
  return {
    ...filled,
    refundDays: policy.refundDays,
    noticeSha256: computeMarketPurchaseNoticeSha256(filled.checkboxLabel, filled.confirmNotice),
    downloadPeriod,
    downloadPeriodTexts: extraTexts,
  }
}

// 28번 9-2: 1판(펼친 고지). 두 일수 규칙으로 구매를 닫아야 하면 null(DB record_purchase_notice_ack 의 1판 갈래와 같은 규칙).
export function buildMarketPurchaseNotice(policy: MarketPurchasePolicy, setting: MarketDownloadPeriodSetting): MarketPurchaseNotice | null {
  const texts = buildMarketPurchaseNoticeTexts(policy, setting)
  if (!texts) return null
  return {
    ...texts,
    noticeSha256: computeMarketPurchaseNoticeSha256(texts.checkboxLabel, texts.confirmNotice),
    refundDays: policy.refundDays,
  }
}

export function toMarketPurchaseNotice(view: MarketPurchasePolicyView): MarketPurchaseNotice {
  return {
    checkboxLabel: view.checkboxLabel,
    confirmNotice: view.confirmNotice,
    noticeSha256: view.noticeSha256,
    refundDays: view.refundDays,
  }
}

// 정책 한 행을 읽어 나눈 값. policy(필수 문구 8개·환불 기간)가 틀리면 throw 하고, 28번의 두 일수·새 문구는 따로 읽어
// 없거나 깨져도 여기서 멈추지 않는다(8-1: 다운로드 기간 값 하나가 깨졌을 때 환불 처리까지 멈추지 않게).
interface MarketPurchasePolicyRead {
  policy: MarketPurchasePolicy
  downloadPeriod: MarketDownloadPeriodSetting
  extraTexts: MarketPurchaseExtraTexts
}

function toMarketPurchasePolicyRead(raw: Json | null): MarketPurchasePolicyRead {
  const policy = parseMarketPurchasePolicy(raw)
  if (!policy) throw new Error('MARKET_PURCHASE_POLICY_INVALID')
  return { policy, downloadPeriod: readMarketDownloadPeriodSetting(raw), extraTexts: readMarketPurchaseExtraTexts(raw) }
}

async function readMarketPurchasePolicyRawFromDb(): Promise<Json | null> {
  const supabase = createAdminClient()
  const { data, error } = await supabase.from('system_settings')
    .select('value').eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY).maybeSingle()
  if (error) throw error
  return data?.value ?? null
}

async function readMarketPurchasePolicyFromDb(): Promise<MarketPurchasePolicyRead> {
  return toMarketPurchasePolicyRead(await readMarketPurchasePolicyRawFromDb())
}

// 캐시 함수 안에서는 실패를 throw 해서 null 이 캐시되지 않게 한다.
const readCachedMarketPurchasePolicy = unstable_cache(
  readMarketPurchasePolicyFromDb,
  // 8번: 키가 늘어(partialRefundConfirmNotice) 옛 캐시를 쓰지 않게 버전을 붙인다. 11번: 2판 키·판이 늘어 v3. 28번: 두 일수·새 문구가 늘어 v4.
  [`${MARKET_PURCHASE_POLICY_SETTING_KEY}:v4`],
  { revalidate: 60, tags: [MARKET_PURCHASE_POLICY_SETTING_KEY] }
)

// 화면용(상품 상세·자료 보관함): 읽지 못하면 null — 상세 블록은 숨기고, 구매 버튼은 막는다.
export async function getMarketPurchasePolicyView(): Promise<MarketPurchasePolicyView | null> {
  try {
    // 28번 12-3 개발 스위치: 미리보기 키 파일(두 일수·새 문구 초안)을 저장된 정책 위에 덮어 화면용 값을 만든다(캐시를 거치지 않음, 결제·기록 경로와 무관).
    const previewKeys = isCheckoutConsentPreview() ? await readCheckoutConsentPreviewKeys('market') : null
    if (previewKeys) {
      const raw = await readMarketPurchasePolicyRawFromDb()
      const screenRaw = { ...(raw as Record<string, Json>), ...(previewKeys as Record<string, Json>) }
      const preview = toMarketPurchasePolicyRead(screenRaw)
      return toMarketPurchasePolicyView(preview.policy, preview.downloadPeriod, preview.extraTexts)
    }
    const read = await readCachedMarketPurchasePolicy()
    return toMarketPurchasePolicyView(read.policy, read.downloadPeriod, read.extraTexts)
  } catch (error) {
    console.error('구매 고지 설정 조회에 실패했습니다.', error)
    return null
  }
}

// 돈이 움직이는 경로(환불 신청·관리자 승인)와 관리자 화면용: 캐시 없이 매번 읽는다. 읽지 못하면 null.
export async function readMarketPurchasePolicyUncached(): Promise<MarketPurchasePolicy | null> {
  try {
    return (await readMarketPurchasePolicyFromDb()).policy
  } catch (error) {
    console.error('구매 고지 설정 조회에 실패했습니다.', error)
    return null
  }
}

// 환불 판정에 쓰는 부분(refundExpiredReason 은 채우기 전 문구 — 판정 함수가 채운다).
export interface MarketRefundPolicy {
  refundDays: number
  refundExpiredReason: string
}

function toMarketRefundPolicy(policy: MarketPurchasePolicy): MarketRefundPolicy {
  return { refundDays: policy.refundDays, refundExpiredReason: policy.refundExpiredReason }
}

// 자료 보관함 목록용(요청당 한 번, 캐시 사용). 읽지 못하면 null — 목록·다운로드는 그대로, 환불 칸만 "확인할 수 없음".
export async function getMarketRefundPolicyCached(): Promise<MarketRefundPolicy | null> {
  try {
    return toMarketRefundPolicy((await readCachedMarketPurchasePolicy()).policy)
  } catch (error) {
    console.error('환불 기간 설정 조회에 실패했습니다.', error)
    return null
  }
}

// 환불 신청·관리자 승인용(캐시 없음). 읽지 못하면 null — 부르는 쪽이 멈춘다.
export async function readMarketRefundPolicyUncached(): Promise<MarketRefundPolicy | null> {
  const policy = await readMarketPurchasePolicyUncached()
  return policy ? toMarketRefundPolicy(policy) : null
}

// 11번 4-4: 결제 화면용 읽기(캐시 없음). 1판 해석 실패만 throw 하고, 2판 묶음·장바구니 문구는 따로 성공·실패(실패면 null).
// consentFormat 은 화면에 그릴 판이다(개발 스위치가 켜지면 2). 판 값 자체가 틀리면 null(결제 닫힘).
export interface MarketPurchaseConsentRead {
  policy: MarketPurchasePolicy
  consentFormat: CheckoutConsentFormat | null
  // 판 1 이면 1판 고지, 판 2 면 null
  notice: MarketPurchaseNotice | null
  // 판 2 이고 검사(문구·링크 문서)를 지나면 2판 묶음, 그 밖은 null
  consent: CheckoutConsentBundle | null
  cartTexts: MarketCartTexts | null
  // 잔액 부족 충전 안내 틀({부족크레딧} 채우기 전)과 두 버튼 이름. 하나라도 없거나 깨지면 null.
  insufficientTexts: MarketCartInsufficientTexts | null
  // 28번: 새 문구 8개(장바구니 '이미 구매한 자료' 안내·구매 완료 창 안내 등). 지문과 무관하고, 없거나 깨진 키만 null.
  extraTexts: MarketPurchaseExtraTexts
  // 개발 스위치(10-1)가 켜져 있을 때만: 2판 키가 없거나 깨졌는지(띠에 보임)
  preview: { keysMissing: boolean } | null
}

export async function readMarketPurchaseConsentUncached(): Promise<MarketPurchaseConsentRead> {
  const supabase = createAdminClient()
  const { data, error } = await supabase.from('system_settings')
    .select('value').eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY).maybeSingle()
  if (error) throw error
  const raw = data?.value ?? null
  const policy = parseMarketPurchasePolicy(raw)
  if (!policy) throw new Error('MARKET_PURCHASE_POLICY_INVALID')

  const preview = isCheckoutConsentPreview()
  const storedFormat = readCheckoutConsentFormat(raw)
  const consentFormat = preview ? 2 : storedFormat
  // 개발 스위치일 때만: 미리보기 키 파일(스크립트 A 초안)을 저장된 정책 위에 덮어 화면용 값을 만든다(결제·기록 경로와 무관).
  const previewKeys = preview ? await readCheckoutConsentPreviewKeys('market') : null
  const screenRaw = previewKeys ? { ...(raw as Record<string, unknown>), ...previewKeys } : raw
  const cartTexts = buildMarketCartTexts(screenRaw)
  let consent: CheckoutConsentBundle | null = null
  if (consentFormat === 2) {
    try {
      consent = buildCheckoutConsentBundle('market', screenRaw, policy.refundDays, await readRawSiteFooterValue())
    } catch (footerError) {
      console.error('약관 문서 원본 조회에 실패했습니다.', footerError)
      consent = null
    }
    // 경보는 DB 에 저장된 판이 2 일 때만(스위치가 판을 바꾼 값에서는 남기지 않는다).
    if (!consent && !preview && storedFormat === 2) {
      await recordCheckoutConsentUnavailableAlert('market', { screen: 'cart' })
    }
  }
  // 판 값 자체가 틀리면(글자 "2"·3·null 등) 결제가 닫히므로 경보를 남긴다(스위치가 켜진 값에서는 남기지 않음).
  if (!preview && storedFormat === null) {
    await recordCheckoutConsentUnavailableAlert('market', { screen: 'cart', reason: 'consent_format_invalid' })
  }
  // 28번 2-1·9-2: 1판 고지도 두 일수 규칙으로 닫힐 수 있다(값이 틀림·하나만 있음, 체크 문구에 두 자리표시가 없음). 닫히면 경보를 남긴다.
  const notice = consentFormat === 1 ? buildMarketPurchaseNotice(policy, readMarketDownloadPeriodSetting(raw)) : null
  if (!preview && storedFormat === 1 && !notice) {
    await recordCheckoutConsentUnavailableAlert('market', { screen: 'cart', reason: 'download_period_invalid' })
  }
  return {
    policy,
    consentFormat,
    notice,
    consent,
    cartTexts,
    insufficientTexts: readMarketCartInsufficientTexts(screenRaw),
    extraTexts: readMarketPurchaseExtraTexts(screenRaw),
    preview: preview ? { keysMissing: consent === null } : null,
  }
}

export type RecordPurchaseNoticeAckResult =
  | { status: 'ok' }
  | { status: 'changed'; notice: MarketPurchaseNotice | null; consent: CheckoutConsentBundle | null; cartTexts: MarketCartTexts | null }
  | { status: 'unavailable' }
  | { status: 'invalid' }

// 구매 고지 동의 기록(장바구니 결제 API 가 결제 RPC 앞에서 부른다). 실패면 결제하지 않는다(fail closed).
// 11번: 장바구니 문구 지문을 함께 넘기고, 응답에 consentFormat 키가 없으면(11번 전 함수) 닫는다.
export async function recordPurchaseNoticeAck(input: {
  userId: string
  idempotencyKey: string
  noticeSha256: string
  cartTextsSha256: string
}): Promise<RecordPurchaseNoticeAckResult> {
  // 10-1 개발 스위치: RPC 를 부르기 전에 닫는다(미리보기 화면에서 몇 번을 눌러도 기록·차감 없음).
  if (isCheckoutConsentPreview()) return { status: 'unavailable' }
  const supabase = createAdminClient()
  const { data, error } = await supabase.rpc('record_purchase_notice_ack', {
    p_user_id: input.userId,
    p_idempotency_key: input.idempotencyKey,
    p_notice_sha256: input.noticeSha256,
    p_cart_texts_sha256: input.cartTextsSha256,
  })
  if (error || !data || typeof data !== 'object' || Array.isArray(data)) {
    if (error) console.error('구매 고지 동의 기록에 실패했습니다.', error)
    return { status: 'unavailable' }
  }
  const result = data as Record<string, unknown>
  // 5-2: 11번 함수는 모든 응답에 consentFormat 키를 둔다(값 null 이어도). 없으면 옛 함수 — 화면이 판을 오가지 않게 닫는다.
  if (!Object.hasOwn(result, 'consentFormat')) return { status: 'unavailable' }
  if (result.ok === true) return { status: 'ok' }
  switch (result.code) {
    case 'NOTICE_CHANGED':
    case 'NOTICE_KEY_CONFLICT':
      return {
        status: 'changed',
        notice: parseMarketPurchaseNotice(result.details),
        consent: parseCheckoutConsentBundle(result.details),
        cartTexts: parseMarketCartTexts(result.cartTexts),
      }
    case 'NOTICE_INPUT_INVALID':
      return { status: 'invalid' }
    default:
      // 판 2 에서 DB 만 닫은 경우(정책 문서 사본 없음처럼 화면 쪽 검사가 보지 않는 이유)도 경보를 남긴다(최선 노력).
      if (result.code === 'NOTICE_POLICY_UNAVAILABLE' && result.consentFormat === 2) {
        await recordCheckoutConsentUnavailableAlert('market', { screen: 'record' })
      }
      return { status: 'unavailable' }
  }
}

export interface PurchaseNoticeFailure {
  status: number
  code: string
  message: string
  details?: Record<string, unknown>
  // 11번 5-2: 409 의 최상위 장바구니 문구(새 해석기로 검사한 값만)
  cartTexts?: MarketCartTexts | null
}

// 구매 API 공통: 본문 검사 직후 체크 여부를, 판매 중지·itemId 검사 뒤(결제 RPC 바로 앞)에서 동의 기록을 확인한다.
export function checkPurchaseNoticeAcknowledged(acknowledged: boolean): PurchaseNoticeFailure | null {
  if (acknowledged) return null
  return {
    status: 400,
    code: 'PURCHASE_NOTICE_ACK_REQUIRED',
    message: '구매 전 환불 안내를 확인하고 체크해 주세요.',
  }
}

export async function enforcePurchaseNoticeAck(input: {
  userId: string
  idempotencyKey: string
  noticeSha256: string
  cartTextsSha256: string
}): Promise<PurchaseNoticeFailure | null> {
  const result = await recordPurchaseNoticeAck(input)
  switch (result.status) {
    case 'ok':
      return null
    case 'changed':
      return {
        status: 409,
        code: 'PURCHASE_NOTICE_CHANGED',
        message: '구매 안내 문구가 바뀌었습니다. 바뀐 내용을 확인한 뒤 다시 체크해 주세요.',
        // 새 해석기를 지난 고지만 넘긴다: 1판이면 1판 고지(+ consentFormat 1), 2판이면 2판 묶음.
        details: result.consent
          ? { ...result.consent }
          : result.notice ? { ...result.notice, consentFormat: 1 } : undefined,
        cartTexts: result.cartTexts,
      }
    case 'invalid':
      return { status: 400, code: 'INVALID_INPUT', message: '구매 요청이 올바르지 않습니다.' }
    default:
      return {
        status: 503,
        code: 'PURCHASE_NOTICE_UNAVAILABLE',
        message: '구매 안내를 확인하지 못했습니다. 잠시 후 다시 시도해 주세요.',
      }
  }
}

// 11번 9절: 관리자 화면용 읽기(캐시 없음). 판·2판 키·장바구니 문구 원본과, 저장된 값으로 서버가 만든 지문(단계 6 대조용)을 함께 준다.
// 읽지 못하면 null(화면은 저장을 막는다). 개발 스위치는 보지 않는다(관리자 화면은 DB 에 저장된 판을 그대로 보인다).
export interface MarketPurchasePolicyAdminData {
  policy: MarketPurchasePolicy
  raw: Record<string, Json>
  storedFormat: CheckoutConsentFormat | null
  linksVisible: boolean
  // 저장된 값으로 채운 1판 고지(두 일수가 있으면 세 자리표시를 모두 채운다). 1판이 닫히는 값인지는 legacyNoticeAvailable 로 본다.
  legacyNotice: MarketPurchaseNotice
  // 28번: 1판으로 되돌렸을 때 결제가 열리는 값인지(두 일수 규칙 — buildMarketPurchaseNotice 가 null 이 아님)
  legacyNoticeAvailable: boolean
  // 28번: 저장된 두 일수(none = 아직 시행 전·끄기, on = 값 있음, invalid = 값이 틀려 결제가 닫힘)와 새 문구 8개(없거나 깨진 키는 null)
  downloadPeriod: MarketDownloadPeriodSetting
  extraTexts: MarketPurchaseExtraTexts
  // 저장된 값의 2판 묶음(링크 문서 검사 포함 — 결제 때와 같은 값). 키가 없거나 깨졌거나 링크가 닫히면 null.
  storedConsent: CheckoutConsentBundle | null
  // 링크 검사 없이 문구만으로 만든 묶음(링크가 닫혀도 문구 지문은 보여 준다)
  storedConsentIgnoringLinks: CheckoutConsentBundle | null
  storedCartTexts: MarketCartTexts | null
}

export async function readMarketPurchasePolicyAdminUncached(): Promise<MarketPurchasePolicyAdminData | null> {
  try {
    const { data, error } = await createAdminClient().from('system_settings')
      .select('value').eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY).maybeSingle()
    if (error) throw error
    const raw = data?.value
    const policy = parseMarketPurchasePolicy(raw ?? null)
    if (!raw || typeof raw !== 'object' || Array.isArray(raw) || !policy) return null
    let rawFooter: unknown = null
    try {
      rawFooter = await readRawSiteFooterValue()
    } catch (footerError) {
      console.error('약관 문서 원본 조회에 실패했습니다.', footerError)
    }
    const downloadPeriod = readMarketDownloadPeriodSetting(raw)
    return {
      policy,
      raw: raw as Record<string, Json>,
      storedFormat: readCheckoutConsentFormat(raw),
      linksVisible: areCheckoutConsentLinksVisible(rawFooter),
      legacyNotice: toMarketPurchaseNotice(toMarketPurchasePolicyView(policy, downloadPeriod)),
      legacyNoticeAvailable: buildMarketPurchaseNotice(policy, downloadPeriod) !== null,
      downloadPeriod,
      extraTexts: readMarketPurchaseExtraTexts(raw),
      storedConsent: buildCheckoutConsentBundle('market', raw, policy.refundDays, rawFooter),
      storedConsentIgnoringLinks: buildCheckoutConsentBundleIgnoringLinks('market', raw, policy.refundDays),
      storedCartTexts: buildMarketCartTexts(raw),
    }
  } catch (error) {
    console.error('구매 고지 설정 조회에 실패했습니다.', error)
    return null
  }
}

export interface MarketPurchasePolicySaveInput {
  texts: MarketPurchasePolicyTexts
  // 2판 키(제목·요약 줄·항목). null 이면 건드리지 않는다. consentFormat 은 받지 않는다(판 바꾸기는 스크립트로만).
  consentKeys: { consentTitle: string; consentSummary: Record<string, string>; consentItems: unknown[] } | null
  // 장바구니 결제 칸 문구 2개. null 이면 건드리지 않는다.
  cartTexts: { cartCheckoutNotice: string; partialOwnedConfirmLabel: string } | null
  // 잔액 부족 충전 안내와 두 버튼 이름(지문과 무관). undefined·null 이면 건드리지 않는다.
  cartInsufficientTexts?: Partial<Record<MarketCartInsufficientKey, string>> | null
  // 28번: 새 문구 8개 가운데 화면이 보낸 키(지문과 무관). undefined·null 이면 건드리지 않는다.
  extraTexts?: Partial<Record<MarketPurchaseExtraTextKey, string>> | null
  // 폼을 연 때의 편집 번호(낙관적 잠금)
  expectedVersion: number
}

// 관리자 저장: 읽은 원본 jsonb 위에 문구 키만 덮고 version+1(11번: 자료도 낙관적 잠금). refundDays·consentFormat·두 일수는 DB 값 그대로.
// 폼을 연 뒤 다른 곳에서 저장했으면(version·refundDays·두 일수가 다르면) 저장하지 않는다. 검사는 부르는 쪽에서 먼저 한다.
export async function saveMarketPurchasePolicyTexts(input: MarketPurchasePolicySaveInput): Promise<{
  before: Record<string, Json>
  after: Record<string, Json>
  beforePolicy: MarketPurchasePolicy
  afterPolicy: MarketPurchasePolicy
}> {
  const supabase = createAdminClient()
  // 8번: 읽은 원본 jsonb 위에 문구 키만 덮는다(모르는 키 보존). 그사이 기간 값이 바뀌었으면 저장하지 않는다.
  const { data: row, error: readError } = await supabase.from('system_settings')
    .select('value').eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY).maybeSingle()
  if (readError) throw new Error('구매 고지 설정을 읽지 못했습니다. 잠시 후 다시 시도해 주세요.')
  const raw = row?.value
  const current = parseMarketPurchasePolicy(raw ?? null)
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) || !current) {
    throw new Error('구매 고지 설정을 읽지 못했습니다. 잠시 후 다시 시도해 주세요.')
  }
  const before = raw as Record<string, Json>
  const storedVersion = before.version
  if (current.version !== input.expectedVersion) {
    throw new Error('다른 곳에서 구매 고지 문구가 바뀌었습니다. 새로고침한 뒤 다시 저장해 주세요.')
  }
  const nextVersion = current.version + 1
  const after: Record<string, Json> = {
    ...before,
    ...input.texts,
    ...(input.consentKeys ? {
      consentTitle: input.consentKeys.consentTitle,
      consentSummary: input.consentKeys.consentSummary,
      consentItems: input.consentKeys.consentItems as Json[],
    } : {}),
    ...(input.cartTexts ? {
      cartCheckoutNotice: input.cartTexts.cartCheckoutNotice,
      partialOwnedConfirmLabel: input.cartTexts.partialOwnedConfirmLabel,
    } : {}),
    ...(input.cartInsufficientTexts ? Object.fromEntries(Object.entries(input.cartInsufficientTexts).filter(([, text]) => typeof text === 'string')) : {}),
    ...(input.extraTexts ? Object.fromEntries(Object.entries(input.extraTexts).filter(([, text]) => typeof text === 'string')) : {}),
    version: nextVersion,
  }
  // 판은 입력으로 받지 않는다: 저장 전 원본 값 그대로(없으면 없음).
  if (Object.hasOwn(before, 'consentFormat')) after.consentFormat = before.consentFormat
  else delete after.consentFormat
  let query = supabase.from('system_settings')
    .update({ value: after as unknown as Json, updated_at: new Date().toISOString() })
    .eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY)
    .eq('value->>refundDays', String(current.refundDays))
  query = typeof storedVersion === 'number' ? query.eq('value->>version', String(storedVersion)) : query.is('value->version', null)
  // 28번: 문구를 검사한 뒤 두 일수가 바뀌었으면(다른 관리자의 숫자 저장·스크립트) 저장하지 않는다 — 자리표시 규칙이 두 일수에 달려 있다.
  query = typeof before.downloadHoldDays === 'number' ? query.eq('value->>downloadHoldDays', String(before.downloadHoldDays)) : query.is('value->downloadHoldDays', null)
  query = typeof before.downloadAfterDays === 'number' ? query.eq('value->>downloadAfterDays', String(before.downloadAfterDays)) : query.is('value->downloadAfterDays', null)
  const { data, error } = await query.select('key')
  if (error) throw new Error('구매 고지 저장에 실패했습니다.')
  if (!data || data.length !== 1) throw new Error('다른 곳에서 구매 고지 문구가 바뀌었습니다. 새로고침한 뒤 다시 저장해 주세요.')
  revalidateTag(MARKET_PURCHASE_POLICY_SETTING_KEY, { expire: 0 })
  return { before, after, beforePolicy: current, afterPolicy: { ...current, ...input.texts, version: nextVersion } }
}

export interface MarketDownloadPeriodDaysSaveInput extends MarketDownloadPeriodDays {
  // 폼을 연 때의 편집 번호와 두 일수(낙관적 잠금 — 그대로일 때만 저장)
  expectedVersion: number
  expectedDownloadHoldDays: number
  expectedDownloadAfterDays: number
}

// 28번 2-2: 관리자 화면의 두 일수 저장. 두 키만 바꾸고 version+1. 값 검사(1~3650 정수, 보관 일수 ≥ 환불 기간)와 권한 확인은 부르는 쪽(서버 액션)이 먼저 한다.
// 처음 켜기·끄기는 여기서 하지 않는다(스크립트로만 — 문구·요약 줄·환불 기간을 함께 넣어야 한다): 저장된 두 일수가 없으면 거절.
// 새 값으로 동의 글을 만들어 보고 만들어지지 않으면(결제가 닫히는 값) 저장하지 않는다.
export async function saveMarketDownloadPeriodDays(input: MarketDownloadPeriodDaysSaveInput): Promise<{
  before: Record<string, Json>
  after: Record<string, Json>
  policy: MarketPurchasePolicy
  beforeDays: MarketDownloadPeriodDays
  afterDays: MarketDownloadPeriodDays
  versionBefore: number
  versionAfter: number
}> {
  const supabase = createAdminClient()
  const { data: row, error: readError } = await supabase.from('system_settings')
    .select('value').eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY).maybeSingle()
  if (readError) throw new Error('구매 고지 설정을 읽지 못했습니다. 잠시 후 다시 시도해 주세요.')
  const raw = row?.value
  const policy = parseMarketPurchasePolicy(raw ?? null)
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) || !policy) {
    throw new Error('구매 고지 설정을 읽지 못했습니다. 잠시 후 다시 시도해 주세요.')
  }
  const before = raw as Record<string, Json>
  const stored = readMarketDownloadPeriodSetting(before)
  if (stored.status === 'none') {
    throw new Error('자료 다운로드 기간이 아직 시행 전입니다. 처음 켜기와 끄기는 스크립트로만 합니다.')
  }
  if (stored.status === 'invalid') {
    throw new Error('저장된 자료 다운로드 기간 값이 올바르지 않습니다. 개발 담당에게 알려 주세요.')
  }
  if (policy.version !== input.expectedVersion
    || stored.downloadHoldDays !== input.expectedDownloadHoldDays || stored.downloadAfterDays !== input.expectedDownloadAfterDays) {
    throw new Error('다른 곳에서 구매 고지 설정이 바뀌었습니다. 새로고침한 뒤 다시 저장해 주세요.')
  }
  const versionAfter = policy.version + 1
  const after: Record<string, Json> = {
    ...before,
    downloadHoldDays: input.downloadHoldDays,
    downloadAfterDays: input.downloadAfterDays,
    version: versionAfter,
  }
  // 결제가 닫히는 값은 저장하지 않는다: 저장된 판의 동의 글이 새 값으로도 만들어져야 한다(링크 문서 검사는 숫자와 무관해 넣지 않는다).
  const format = readCheckoutConsentFormat(before)
  const afterSetting = readMarketDownloadPeriodSetting(after)
  const builds = format === 2
    ? buildCheckoutConsentBundleIgnoringLinks('market', after, policy.refundDays) !== null
    : format === 1 && buildMarketPurchaseNotice(policy, afterSetting) !== null
  if (!builds) {
    throw new Error('이 값으로는 결제 동의 글을 만들 수 없어 저장하지 않았습니다. 구매 고지 문구(다운로드 기간 자리표시)를 먼저 확인해 주세요.')
  }
  const storedVersion = before.version
  let query = supabase.from('system_settings')
    .update({ value: after as unknown as Json, updated_at: new Date().toISOString() })
    .eq('key', MARKET_PURCHASE_POLICY_SETTING_KEY)
    .eq('value->>refundDays', String(policy.refundDays))
    .eq('value->>downloadHoldDays', String(stored.downloadHoldDays))
    .eq('value->>downloadAfterDays', String(stored.downloadAfterDays))
  query = typeof storedVersion === 'number' ? query.eq('value->>version', String(storedVersion)) : query.is('value->version', null)
  const { data, error } = await query.select('key')
  if (error) throw new Error('자료 다운로드 기간 저장에 실패했습니다.')
  if (!data || data.length !== 1) throw new Error('다른 곳에서 구매 고지 설정이 바뀌었습니다. 새로고침한 뒤 다시 저장해 주세요.')
  revalidateTag(MARKET_PURCHASE_POLICY_SETTING_KEY, { expire: 0 })
  return {
    before,
    after,
    policy,
    beforeDays: { downloadHoldDays: stored.downloadHoldDays, downloadAfterDays: stored.downloadAfterDays },
    afterDays: { downloadHoldDays: input.downloadHoldDays, downloadAfterDays: input.downloadAfterDays },
    versionBefore: policy.version,
    versionAfter,
  }
}
