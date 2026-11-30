'use client'

import { useCallback, useState } from 'react'
import { useRouter } from 'next/navigation'
import { toast } from 'sonner'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { useUnsavedChangesGuard } from '@/hooks/use-unsaved-changes-guard'
import { CheckoutConsentEditor } from '@/components/admin/checkout-consent-editor'
import {
  MarketCheckoutConsentPreview,
  StoredCheckoutConsentFingerprint,
  type CheckoutPanelFit,
} from '@/components/admin/checkout-consent-admin-preview'
import {
  checkMarketPurchaseExtraText,
  fillMarketDownloadDate,
  fillMarketPolicyPlaceholders,
  hasMarketDownloadPlaceholder,
  MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER,
  MARKET_DOWNLOAD_DATE_PLACEHOLDER,
  MARKET_DOWNLOAD_DATE_TEXT_KEYS,
  MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER,
  MARKET_DOWNLOAD_PERIOD_TEXT_KEYS,
  MARKET_DOWNLOAD_PLACEHOLDER_REQUIRED,
  MARKET_PURCHASE_EXTRA_TEXT_KEYS,
  MARKET_PURCHASE_EXTRA_TEXT_LABELS,
  MARKET_PURCHASE_EXTRA_TEXT_LIMITS,
  MARKET_PURCHASE_POLICY_PLACEHOLDER_REQUIRED,
  MARKET_PURCHASE_POLICY_TEXT_KEYS,
  MARKET_PURCHASE_POLICY_TEXT_LABELS,
  MARKET_PURCHASE_POLICY_TEXT_LIMITS,
  MARKET_REFUND_DAYS_MAX,
  MARKET_REFUND_DAYS_PLACEHOLDER,
  normalizeMarketPurchasePolicyText,
  toMarketDownloadPeriodDays,
  validateMarketDownloadPeriodDays,
  validateMarketPurchasePolicyTexts,
  type MarketDownloadPeriodDays,
  type MarketPurchaseExtraTextKey,
  type MarketPurchasePolicy,
  type MarketPurchasePolicyTexts,
} from '@/lib/market-purchase-policy'
import {
  buildCheckoutConsentDraft,
  charLength,
  checkCheckoutConsentKeys,
  checkMarketCartInsufficientTexts,
  checkMarketCartTexts,
  MARKET_CART_INSUFFICIENT_KEYS,
  MARKET_CART_INSUFFICIENT_LABELS,
  MARKET_CART_INSUFFICIENT_MAX,
  type MarketCartInsufficientKey,
  MARKET_SHORTFALL_PLACEHOLDER,
  MARKET_CART_TEXT_KEYS,
  MARKET_CART_TEXT_LABELS,
  MARKET_CART_TEXT_MAX,
} from '@/lib/checkout-consent'
import {
  CHECKOUT_CONSENT_FINGERPRINT_HINT,
  CHECKOUT_PANEL_OVERFLOW_MESSAGE,
  checkoutConsentFingerprintFields,
  describeCheckoutConsentFormat,
  MARKET_CART_TEXT_HINT,
  normalizeCheckoutConsentKeysInput,
  normalizeMarketCartTextsInput,
  pickCheckoutConsentKeys,
  pickMarketCartTexts,
  type CheckoutConsentKeysInput,
  type MarketCartTextsInput,
} from '@/lib/checkout-consent-admin'
import type { MarketPurchasePolicyAdminData } from '@/lib/market-purchase-policy-server'
import { saveMarketDownloadPeriodDaysAction, saveMarketPurchasePolicyAction, type MarketPurchasePolicyAdminView } from './purchase-policy-actions'
import { useAdminConfirm } from '@/components/admin/kit/admin-confirm-dialog'
import { AdminNotice } from '@/components/admin/kit/admin-notice'
import { AdminSaveBar, countChangedFields } from '@/components/admin/kit/admin-save-bar'
import { ADMIN_TONE_TEXT_CLASSES } from '@/components/admin/kit/admin-tone-classes'
import { cn } from '@/lib/utils'

const TEXT_HINTS: Record<keyof MarketPurchasePolicyTexts, string> = {
  checkboxLabel: '장바구니 결제 칸(예전 방식)의 필수 체크 문구입니다.',
  confirmNotice: '장바구니 결제 칸(예전 방식)에서 체크 위에 보이는 고지이고, 새 방식에서는 세부 항목 창의 본문입니다.',
  usageScopeNotice: '상품 상세 "구매 전 확인"의 이용 범위 줄입니다(새 방식 세부 항목 본문으로도 고를 수 있음).',
  downloadPeriodNotice: '상품 상세 "구매 전 확인"의 다운로드 기간 줄입니다(다운로드 기간 시행 전에는 이용 기간 줄). 새 방식 세부 항목 본문으로도 고를 수 있습니다.',
  detailRefundNotice: '상품 상세 "구매 전 확인"의 환불 줄입니다.',
  refundExpiredReason: '환불 기간이 지난 구매 건에 보이는 안내입니다(자료 보관함·관리자 승인).',
  purchaseCompleteNotice: '상품 상세 담기 버튼 아래에 보이는 안내입니다.',
  partialRefundConfirmNotice: '자료 보관함에서 패키지의 받지 않은 자료 환불을 신청할 때 확인창에 보이는 안내입니다.',
}

// 28번(계획 8-2·8-3): 새 문구 8개의 도움말. 이미 구매한 자료에 보이는 글이라 기간 자리표시를 쓰지 않는다(날짜 문장 3개만 {날짜} 자리).
const EXTRA_TEXT_HINTS: Record<MarketPurchaseExtraTextKey, string> = {
  purchaseCompleteDialogNotice: '구매 완료 창에서 "자료 보관함에서 받기" 버튼 위 강조 상자에 보입니다. 바로 아래에 그 주문의 받을 수 있는 마지막 날과 환불 신청 마지막 날이 붙습니다.',
  libraryDownloadPeriodNotice: '자료 보관함 목록 위에 보이는 안내 한 줄입니다. 기간 제한이 없는 자료(시행 전 구매)를 가진 회원도 봅니다.',
  downloadExpiredNotice: '다운로드 기간이 끝난 뒤 받기를 누른 회원에게 자료 보관함 위쪽 띠로 보입니다.',
  firstDownloadConfirmNotice: '주문의 자료를 처음 받기 직전에 뜨는 확인 창의 안내입니다. 바로 아래에 날짜 문장이 붙습니다.',
  libraryHoldDeadlineNotice: '자료 보관함·상품 상세의 받기 전 줄과 구매 완료 창에 보입니다.',
  libraryRedownloadDeadlineNotice: '자료 보관함·상품 상세의 받은 뒤 줄에 보입니다.',
  firstDownloadDeadlineNotice: '처음 받기 확인 창에서 지금 받으면 언제까지 다시 받을 수 있는지 알리는 줄입니다.',
  cartAlreadyOwnedNotice: '장바구니에서 이미 구매한 자료 줄에 보입니다. 다운로드 기간이 끝난 자료에도 보이므로 받을 수 있다는 표현은 넣지 않습니다.',
}
// 날짜 문장 미리보기에 넣는 자리 글(화면에서는 그 주문의 날짜가 이 꼴로 들어간다)
const DATE_PREVIEW_LABEL = 'N월 N일(한국 시간)'

// 새 방식(접는 동의)일 때 예전 방식에만 쓰는 칸. '되돌리기용'으로 접되 검사는 그대로 한다.
const LEGACY_ONLY_KEYS: readonly (keyof MarketPurchasePolicyTexts)[] = ['checkboxLabel']
const PREVIEW_SHA = '0'.repeat(64)

function pickTexts(policy: MarketPurchasePolicy): MarketPurchasePolicyTexts {
  const texts = {} as MarketPurchasePolicyTexts
  for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) texts[key] = policy[key]
  return texts
}

function normalizeTexts(texts: MarketPurchasePolicyTexts): MarketPurchasePolicyTexts {
  const normalized = {} as MarketPurchasePolicyTexts
  for (const key of MARKET_PURCHASE_POLICY_TEXT_KEYS) normalized[key] = normalizeMarketPurchasePolicyText(texts[key])
  return normalized
}

// 자료 구매 고지(장바구니 결제 칸·상품 상세·환불 안내). 환불 기간 값과 동의 방식(판)은 여기서 바꾸지 않는다.
type InsufficientDraft = Record<MarketCartInsufficientKey, string>

// 저장된 원본에 세 키 중 하나라도 있으면 편집칸을 보인다(스크립트 A 가 초안을 넣음).
function pickInsufficientTexts(raw: unknown): InsufficientDraft | null {
  const record = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw as Record<string, unknown> : null
  if (!record || !MARKET_CART_INSUFFICIENT_KEYS.some((key) => Object.hasOwn(record, key))) return null
  return Object.fromEntries(MARKET_CART_INSUFFICIENT_KEYS.map((key) => [key, typeof record[key] === 'string' ? record[key] : ''])) as InsufficientDraft
}

function normalizeInsufficientTexts(draft: InsufficientDraft): InsufficientDraft {
  return Object.fromEntries(MARKET_CART_INSUFFICIENT_KEYS.map((key) => [key, normalizeMarketPurchasePolicyText(draft[key])])) as InsufficientDraft
}

type ExtraDraft = Partial<Record<MarketPurchaseExtraTextKey, string>>

// 28번: 새 문구 편집칸. 저장된 키가 있으면 보이고(스크립트가 초안을 넣음), 두 일수가 있으면 시행 때 함께 넣는 7개는 늘 보인다
// (두 일수가 있는데 하나가 비면 서버가 문구 저장을 거절하므로 화면에서 채울 수 있어야 한다).
function pickExtraTexts(data: MarketPurchasePolicyAdminData): ExtraDraft {
  const draft: ExtraDraft = {}
  for (const key of MARKET_PURCHASE_EXTRA_TEXT_KEYS) {
    const stored = data.raw[key]
    const always = data.downloadPeriod.status === 'on' && (MARKET_DOWNLOAD_PERIOD_TEXT_KEYS as readonly string[]).includes(key)
    if (Object.hasOwn(data.raw, key) || always) draft[key] = typeof stored === 'string' ? stored : ''
  }
  return draft
}

function normalizeExtraTexts(draft: ExtraDraft): ExtraDraft {
  return Object.fromEntries(Object.entries(draft).map(([key, text]) => [key, normalizeMarketPurchasePolicyText(text ?? '')])) as ExtraDraft
}

interface DaysDraft { hold: string; after: string }

function pickDays(data: MarketPurchasePolicyAdminData | null): DaysDraft | null {
  const days = data ? toMarketDownloadPeriodDays(data.downloadPeriod) : null
  return days ? { hold: String(days.downloadHoldDays), after: String(days.downloadAfterDays) } : null
}

// 숫자 칸의 글자를 정수로(정수 꼴이 아니면 NaN — 검사가 거절한다)
function parseDays(draft: DaysDraft): MarketDownloadPeriodDays {
  const toNumber = (text: string) => (/^\d+$/.test(text.trim()) ? Number(text.trim()) : Number.NaN)
  return { downloadHoldDays: toNumber(draft.hold), downloadAfterDays: toNumber(draft.after) }
}

export function PurchasePolicyForm({ initial }: { initial: MarketPurchasePolicyAdminView }) {
  const router = useRouter()
  const [saved, setSaved] = useState<MarketPurchasePolicyAdminData | null>(initial.data)
  const [draft, setDraft] = useState<MarketPurchasePolicyTexts | null>(initial.data ? pickTexts(initial.data.policy) : null)
  const [consentDraft, setConsentDraft] = useState<CheckoutConsentKeysInput | null>(initial.data ? pickCheckoutConsentKeys('market', initial.data.raw) : null)
  const [cartDraft, setCartDraft] = useState<MarketCartTextsInput | null>(initial.data ? pickMarketCartTexts(initial.data.raw) : null)
  // 잔액 부족 충전 안내·두 버튼 이름(지문과 무관). 저장된 키가 있을 때만 편집칸을 보인다(스크립트 A 가 초안을 넣음).
  const [insufficientDraft, setInsufficientDraft] = useState<InsufficientDraft | null>(initial.data ? pickInsufficientTexts(initial.data.raw) : null)
  // 28번: 새 문구 8개(지문과 무관)와 다운로드 기간 두 일수. 두 일수는 문구와 따로 저장한다(권한·저장 함수가 다르다 — 계획 2-2).
  const [extraDraft, setExtraDraft] = useState<ExtraDraft>(initial.data ? pickExtraTexts(initial.data) : {})
  const [daysDraft, setDaysDraft] = useState<DaysDraft | null>(pickDays(initial.data))
  const [isSavingDays, setIsSavingDays] = useState(false)
  const [daysSavedAt, setDaysSavedAt] = useState<number | null>(null)
  const [daysSaveError, setDaysSaveError] = useState<string | null>(null)
  const { ask, dialog: confirmDialog } = useAdminConfirm()
  const [legacyOpen, setLegacyOpen] = useState(false)
  const [fit, setFit] = useState<{ legacy: CheckoutPanelFit; consent: CheckoutPanelFit }>({ legacy: null, consent: null })
  const [isSaving, setIsSaving] = useState(false)
  // 저장 상태 줄(20번 3-2): 마지막 저장 시각·실패 문구. 알림(toast)은 그대로 띄운다. 이탈 경고는 아래 훅 하나 그대로.
  const [savedAt, setSavedAt] = useState<number | null>(null)
  const [saveError, setSaveError] = useState<string | null>(null)
  const onFitChange = useCallback((next: { legacy: CheckoutPanelFit; consent: CheckoutPanelFit }) => setFit(next), [])

  const normalizedDraft = draft ? normalizeTexts(draft) : null
  const normalizedConsent = consentDraft ? normalizeCheckoutConsentKeysInput('market', consentDraft) : null
  const normalizedCart = cartDraft ? normalizeMarketCartTextsInput(cartDraft) : null
  const merged: Record<string, unknown> | null = saved && normalizedDraft
    ? { ...saved.raw, ...normalizedDraft, ...(normalizedConsent ?? {}), ...(normalizedCart ?? {}) }
    : null
  const consentProblems = merged && normalizedConsent ? checkCheckoutConsentKeys('market', merged) : []
  const cartProblems = merged && normalizedCart ? checkMarketCartTexts(merged) : []
  const savedConsent = saved ? pickCheckoutConsentKeys('market', saved.raw) : null
  const savedCart = saved ? pickMarketCartTexts(saved.raw) : null
  const normalizedInsufficient = insufficientDraft === null ? null : normalizeInsufficientTexts(insufficientDraft)
  const insufficientProblems = normalizedInsufficient === null ? [] : checkMarketCartInsufficientTexts(normalizedInsufficient)
  // 28번: 새 문구는 보이는 칸만 검사하고 보낸다(서버가 보낸 키만 저장한다).
  const normalizedExtra = normalizeExtraTexts(extraDraft)
  const extraKeys = MARKET_PURCHASE_EXTRA_TEXT_KEYS.filter((key) => Object.hasOwn(extraDraft, key))
  const extraProblems = Object.fromEntries(extraKeys.flatMap((key) => {
    const problem = checkMarketPurchaseExtraText(key, normalizedExtra[key])
    return problem ? [[key, problem]] : []
  })) as Partial<Record<MarketPurchaseExtraTextKey, string>>
  const extraChanged = Boolean(saved) && JSON.stringify(normalizedExtra) !== JSON.stringify(saved ? normalizeExtraTexts(pickExtraTexts(saved)) : {})
  const hasChanges = Boolean(saved && normalizedDraft && (
    MARKET_PURCHASE_POLICY_TEXT_KEYS.some((key) => normalizedDraft[key] !== saved.policy[key])
    || JSON.stringify(normalizedConsent) !== JSON.stringify(savedConsent)
    || JSON.stringify(normalizedCart) !== JSON.stringify(savedCart)
    || JSON.stringify(normalizedInsufficient) !== JSON.stringify(saved ? pickInsufficientTexts(saved.raw) : null)
    || extraChanged
  ))
  // 28번 8-1: 자리표시 규칙은 저장된 두 일수에 달려 있다(서버 액션과 같은 값으로 검사한다).
  const savedPeriod = saved ? toMarketDownloadPeriodDays(saved.downloadPeriod) : null
  const invalid = normalizedDraft ? validateMarketPurchasePolicyTexts(normalizedDraft, savedPeriod) : null
  const fitBlocked = fit.legacy === false || fit.consent === false
  const blocked = Boolean(invalid) || consentProblems.length > 0 || cartProblems.length > 0 || insufficientProblems.length > 0 || fitBlocked
    || Object.keys(extraProblems).length > 0
  // 두 일수(숫자 칸): 바뀌었는지와 저장 검사(1~3650 정수, 보관 일수 ≥ 환불 기간)
  const draftDays = daysDraft ? parseDays(daysDraft) : null
  const daysChanged = Boolean(savedPeriod && draftDays
    && (draftDays.downloadHoldDays !== savedPeriod.downloadHoldDays || draftDays.downloadAfterDays !== savedPeriod.downloadAfterDays))
  const daysInvalid = saved && draftDays ? validateMarketDownloadPeriodDays(draftDays, saved.policy.refundDays) : null
  // 미리보기에 채우는 두 일수: 숫자 칸에 적은 값이 올바르면 그 값(숫자를 바꾸면 미리보기 문장이 바로 바뀐다), 아니면 저장된 값
  const previewPeriod = savedPeriod && draftDays && !daysInvalid ? draftDays : savedPeriod
  const fingerprintFields = saved && merged ? checkoutConsentFingerprintFields('market', saved.storedFormat, merged) : new Set<string>()
  const legacyCollapsed = saved?.storedFormat === 2
  const legacyInvalid = Boolean(invalid && LEGACY_ONLY_KEYS.some((key) => invalid.includes(MARKET_PURCHASE_POLICY_TEXT_LABELS[key])))
  useUnsavedChangesGuard(hasChanges || daysChanged)
  // 저장 안 된 변경 수(표시용): 바뀐 고지 문구 칸 수 + 바뀐 묶음(새 방식 문구·장바구니 문구·잔액 부족 안내·다운로드 기간 안내 문구) 수
  const changedCount = saved && normalizedDraft
    ? countChangedFields(normalizedDraft, pickTexts(saved.policy))
      + [
        JSON.stringify(normalizedConsent) !== JSON.stringify(savedConsent),
        JSON.stringify(normalizedCart) !== JSON.stringify(savedCart),
        JSON.stringify(normalizedInsufficient) !== JSON.stringify(pickInsufficientTexts(saved.raw)),
        extraChanged,
      ].filter(Boolean).length
    : 0

  const refundDays = saved?.policy.refundDays ?? 0
  const previewValues = {
    refundDays,
    downloadHoldDays: previewPeriod?.downloadHoldDays ?? null,
    downloadAfterDays: previewPeriod?.downloadAfterDays ?? null,
  }
  // 미리보기는 숫자 칸에 적은 두 일수로 그린다(저장하지 않음). 검사(consentProblems)는 저장된 값 기준 그대로다.
  const previewConsentDraft = merged && normalizedConsent && consentProblems.length === 0
    ? buildCheckoutConsentDraft('market', previewPeriod ? { ...merged, ...previewPeriod } : merged, refundDays) : null
  const previewConsent = previewConsentDraft ? { ...previewConsentDraft, noticeSha256: PREVIEW_SHA } : null
  const previewLegacy = normalizedDraft && saved ? {
    checkboxLabel: fillMarketPolicyPlaceholders(normalizedDraft.checkboxLabel, previewValues),
    confirmNotice: fillMarketPolicyPlaceholders(normalizedDraft.confirmNotice, previewValues),
    noticeSha256: PREVIEW_SHA,
    refundDays,
  } : null

  async function handleSave() {
    if (!draft || !saved || !hasChanges || isSaving) return
    if (blocked) {
      // 접힌 '되돌리기용' 칸에 오류가 있으면 펼치고 초점을 준다.
      if (legacyInvalid) {
        setLegacyOpen(true)
        requestAnimationFrame(() => document.getElementById('market-purchase-policy-checkboxLabel')?.focus())
      }
      return
    }
    setIsSaving(true)
    setSaveError(null)
    try {
      const result = await saveMarketPurchasePolicyAction({
        texts: draft,
        consentKeys: consentDraft,
        cartTexts: cartDraft,
        cartInsufficientTexts: insufficientDraft,
        extraTexts: extraDraft,
        expectedVersion: saved.policy.version,
      })
      if (!result.success) {
        toast.error(result.error)
        setSaveError(result.error)
        return
      }
      setSaved(result.data)
      setDraft(pickTexts(result.data.policy))
      setConsentDraft(pickCheckoutConsentKeys('market', result.data.raw))
      setCartDraft(pickMarketCartTexts(result.data.raw))
      setInsufficientDraft(pickInsufficientTexts(result.data.raw))
      setExtraDraft(pickExtraTexts(result.data))
      setSavedAt(Date.now())
      toast.success('구매 고지를 저장했습니다.')
      router.refresh()
    } catch {
      toast.error('구매 고지를 저장하지 못했습니다.')
      setSaveError('구매 고지를 저장하지 못했습니다.')
    } finally {
      setIsSaving(false)
    }
  }

  // 28번 2-2: 두 일수 저장(권한 purchase.periods.manage). 저장 전에 확인 창에서 바뀌는 값과 주의를 한 번 더 보인다.
  // 문구 초안은 건드리지 않는다(저장된 값만 새로 받아 문구 저장의 낙관적 잠금 번호를 맞춘다).
  async function handleSaveDays() {
    if (!saved || !savedPeriod || !draftDays || !daysChanged || daysInvalid || isSavingDays || !initial.canManagePeriods) return
    const shortened = draftDays.downloadHoldDays < savedPeriod.downloadHoldDays || draftDays.downloadAfterDays < savedPeriod.downloadAfterDays
    const confirmed = await ask({
      title: '자료 다운로드 기간을 바꿀까요?',
      description: (
        <span className="block space-y-2 text-left">
          <span className="block"><strong>새로 구매하는 자료부터</strong> 적용되고 이미 구매한 자료는 바뀌지 않습니다. 장바구니를 열어 둔 회원은 바뀐 내용을 다시 확인해야 결제됩니다.</span>
          {shortened ? (
            <span className={cn('block', ADMIN_TONE_TEXT_CLASSES.warning)}>기간을 줄이는 변경입니다. 회원에게 불리한 변경이라 약관의 사전 고지 대상인지 먼저 확인해 주세요.</span>
          ) : null}
          {draftDays.downloadAfterDays < saved.policy.refundDays ? (
            <span className={cn('block', ADMIN_TONE_TEXT_CLASSES.warning)}>받은 뒤 일수가 환불 기간({saved.policy.refundDays}일)보다 짧습니다. 전체 패키지에서 일부만 받은 회원에게 &lsquo;받을 수는 없고 환불만 되는&rsquo; 날이 생깁니다.</span>
          ) : null}
        </span>
      ),
      impacts: [
        { label: '보관 일수', value: `${savedPeriod.downloadHoldDays}일 → ${draftDays.downloadHoldDays}일`, emphasis: true },
        { label: '받은 뒤 일수', value: `${savedPeriod.downloadAfterDays}일 → ${draftDays.downloadAfterDays}일`, emphasis: true },
      ],
      confirmLabel: '바꾸기',
    })
    if (!confirmed) return
    setIsSavingDays(true)
    setDaysSaveError(null)
    try {
      const result = await saveMarketDownloadPeriodDaysAction({
        downloadHoldDays: draftDays.downloadHoldDays,
        downloadAfterDays: draftDays.downloadAfterDays,
        expectedVersion: saved.policy.version,
        expectedDownloadHoldDays: savedPeriod.downloadHoldDays,
        expectedDownloadAfterDays: savedPeriod.downloadAfterDays,
      })
      if (!result.success) {
        toast.error(result.error)
        setDaysSaveError(result.error)
        return
      }
      setSaved(result.data)
      setDaysDraft(pickDays(result.data))
      setDaysSavedAt(Date.now())
      toast.success('자료 다운로드 기간을 저장했습니다.')
      router.refresh()
    } catch {
      toast.error('자료 다운로드 기간을 저장하지 못했습니다.')
      setDaysSaveError('자료 다운로드 기간을 저장하지 못했습니다.')
    } finally {
      setIsSavingDays(false)
    }
  }

  const renderTextField = (key: keyof MarketPurchasePolicyTexts) => {
    if (!draft || !saved) return null
    const id = `market-purchase-policy-${key}`
    const value = draft[key]
    const required = MARKET_PURCHASE_POLICY_PLACEHOLDER_REQUIRED.includes(key)
    // 28번 8-1: 두 일수가 있으면 다운로드 기간 글과 예전 방식의 체크 문구에 두 자리표시가 모두 있어야 한다.
    const downloadRequired = savedPeriod !== null && MARKET_DOWNLOAD_PLACEHOLDER_REQUIRED.includes(key)
    return (
      <div key={key} className="space-y-2">
        <Label htmlFor={id}>
          {MARKET_PURCHASE_POLICY_TEXT_LABELS[key]}
          {required ? <span className="ml-1 text-xs font-normal text-[var(--studio-muted)]">({MARKET_REFUND_DAYS_PLACEHOLDER} 필수)</span> : null}
          {downloadRequired ? (
            <span className="ml-1 text-xs font-normal text-[var(--studio-muted)]">({MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER} · {MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER} 필수)</span>
          ) : null}
        </Label>
        <Textarea
          id={id}
          value={value}
          rows={key === 'confirmNotice' || key === 'detailRefundNotice' || key === 'partialRefundConfirmNotice' ? 4 : 2}
          maxLength={MARKET_PURCHASE_POLICY_TEXT_LIMITS[key]}
          disabled={isSaving}
          onChange={(event) => setDraft({ ...draft, [key]: event.target.value })}
        />
        <div className="flex flex-wrap justify-between gap-2 text-xs text-[var(--studio-muted)]">
          <span>{TEXT_HINTS[key]}</span>
          <span>{value.length}/{MARKET_PURCHASE_POLICY_TEXT_LIMITS[key]}</span>
        </div>
        {fingerprintFields.has(key) ? <p className={cn('text-xs', ADMIN_TONE_TEXT_CLASSES.warning)}>{CHECKOUT_CONSENT_FINGERPRINT_HINT}</p> : null}
        {value.includes(MARKET_REFUND_DAYS_PLACEHOLDER) || (previewPeriod !== null && hasMarketDownloadPlaceholder(value)) ? (
          <p className="rounded-[var(--studio-radius-control)] bg-[var(--studio-background)] px-3 py-2 text-xs text-[var(--studio-muted)]">
            보이는 문장: {fillMarketPolicyPlaceholders(normalizeMarketPurchasePolicyText(value), previewValues)}
          </p>
        ) : null}
      </div>
    )
  }

  // 28번: 새 문구 한 칸(이름·도움말·글자 수 한도·미리보기). 날짜 문장은 {날짜} 자리를 예시 글로 채워 보인다.
  const renderExtraField = (key: MarketPurchaseExtraTextKey) => {
    const id = `market-purchase-extra-${key}`
    const value = extraDraft[key] ?? ''
    const isDateText = (MARKET_DOWNLOAD_DATE_TEXT_KEYS as readonly string[]).includes(key)
    const problem = extraProblems[key]
    return (
      <div key={key} className="grid gap-1.5">
        <Label htmlFor={id}>
          {MARKET_PURCHASE_EXTRA_TEXT_LABELS[key]}
          {isDateText ? <span className="ml-1 text-xs font-normal text-[var(--studio-muted)]">({MARKET_DOWNLOAD_DATE_PLACEHOLDER} 한 번 필수)</span> : null}
        </Label>
        <Textarea
          id={id}
          value={value}
          rows={2}
          maxLength={MARKET_PURCHASE_EXTRA_TEXT_LIMITS[key]}
          onChange={(event) => setExtraDraft({ ...extraDraft, [key]: event.target.value })}
        />
        <div className="flex flex-wrap justify-between gap-2 text-xs text-[var(--studio-muted)]">
          <span>{EXTRA_TEXT_HINTS[key]}</span>
          <span>{value.length}/{MARKET_PURCHASE_EXTRA_TEXT_LIMITS[key]}</span>
        </div>
        {isDateText && value.includes(MARKET_DOWNLOAD_DATE_PLACEHOLDER) ? (
          <p className="rounded-[var(--studio-radius-control)] bg-[var(--studio-background)] px-3 py-2 text-xs text-[var(--studio-muted)]">
            보이는 문장(예): {fillMarketDownloadDate(normalizeMarketPurchasePolicyText(value), DATE_PREVIEW_LABEL)}
          </p>
        ) : null}
        {problem ? <p role="alert" className={cn('text-xs', ADMIN_TONE_TEXT_CLASSES.danger)}>{problem}</p> : null}
      </div>
    )
  }

  return (
    <Card>
      <CardHeader>
        <CardTitle>구매 고지</CardTitle>
        <CardDescription>
          장바구니 결제 칸, 상품 상세 &quot;구매 전 확인&quot;, 환불 안내에 쓰입니다.
          {saved ? (
            <> {MARKET_REFUND_DAYS_PLACEHOLDER} 자리에는 자료 환불 기간 <strong>{saved.policy.refundDays}일</strong>이 들어갑니다(기간 값은 여기서 바꾸지 않습니다).</>
          ) : null}
          {savedPeriod ? (
            <> {MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER} · {MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER} 자리에는 아래 자료 다운로드 기간의 보관 일수·받은 뒤 일수가 들어갑니다.</>
          ) : null}
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-5">
        {!saved || !draft ? (
          <AdminNotice kind="error">
            구매 고지 설정을 읽지 못했습니다. 새로고침한 뒤 다시 시도해 주세요. (덮어쓰지 않도록 저장을 막았습니다)
          </AdminNotice>
        ) : (
          <>
            <p className="rounded-[var(--studio-radius-control)] bg-[var(--studio-background)] px-3 py-2 text-sm">
              지금 결제 화면 동의 방식: <strong>{describeCheckoutConsentFormat(saved.storedFormat)}</strong>
              <span className="ml-1 text-xs text-[var(--studio-muted)]">(방식 바꾸기는 이 화면에서 하지 않습니다)</span>
            </p>

            {/* 28번 2-2: 자료 다운로드 기간(보관 일수·받은 뒤 일수). 처음 켜기와 끄기는 스크립트로만 하고, 화면은 이미 켜진 두 숫자만 바꾼다. */}
            <fieldset className="grid gap-3 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-4" disabled={isSavingDays}>
              <legend className="px-1 text-sm font-medium">자료 다운로드 기간</legend>
              {saved.downloadPeriod.status === 'none' ? (
                <p className="text-sm text-[var(--studio-muted)]">아직 시행 전(기간 제한 없음)</p>
              ) : saved.downloadPeriod.status === 'invalid' || !daysDraft ? (
                <AdminNotice kind="error">
                  저장된 자료 다운로드 기간 값이 올바르지 않아 자료 구매가 막혀 있습니다. 개발 담당에게 알려 주세요.
                </AdminNotice>
              ) : (
                <>
                  <div className="grid gap-3 sm:grid-cols-3">
                    <div className="grid gap-1.5">
                      <Label htmlFor="market-download-hold-days">보관 일수</Label>
                      <Input
                        id="market-download-hold-days"
                        type="number"
                        inputMode="numeric"
                        min={1}
                        max={MARKET_REFUND_DAYS_MAX}
                        step={1}
                        value={daysDraft.hold}
                        disabled={!initial.canManagePeriods}
                        onChange={(event) => setDaysDraft({ ...daysDraft, hold: event.target.value })}
                      />
                      <span className="text-xs text-[var(--studio-muted)]">한 번도 받지 않은 자료를 받을 수 있는 기간입니다(구매일 다음 날부터 셈). {MARKET_DOWNLOAD_HOLD_DAYS_PLACEHOLDER} 자리에 들어갑니다.</span>
                    </div>
                    <div className="grid gap-1.5">
                      <Label htmlFor="market-download-after-days">받은 뒤 일수</Label>
                      <Input
                        id="market-download-after-days"
                        type="number"
                        inputMode="numeric"
                        min={1}
                        max={MARKET_REFUND_DAYS_MAX}
                        step={1}
                        value={daysDraft.after}
                        disabled={!initial.canManagePeriods}
                        onChange={(event) => setDaysDraft({ ...daysDraft, after: event.target.value })}
                      />
                      <span className="text-xs text-[var(--studio-muted)]">주문의 자료를 처음 받은 뒤 다시 받을 수 있는 기간입니다(처음 받은 날 다음 날부터 셈). {MARKET_DOWNLOAD_AFTER_DAYS_PLACEHOLDER} 자리에 들어갑니다.</span>
                    </div>
                    <div className="grid content-start gap-1.5">
                      <span className="text-sm font-medium">환불 기간</span>
                      <span className="flex h-9 items-center text-sm tabular-nums">{saved.policy.refundDays}일</span>
                      <span className="text-xs text-[var(--studio-muted)]">여기서 바꾸지 않습니다. 보관 일수는 환불 기간보다 짧을 수 없습니다.</span>
                    </div>
                  </div>
                  <p className="text-xs text-[var(--studio-muted)]">
                    바꾼 값은 새로 구매하는 자료부터 적용되고, 이미 구매한 자료는 구매할 때의 값 그대로입니다. 기간 제한을 처음 켜거나 끄는 일은 이 화면에서 하지 않습니다.
                  </p>
                  {daysInvalid ? <p role="alert" className={cn('text-sm', ADMIN_TONE_TEXT_CLASSES.danger)}>{daysInvalid}</p> : null}
                  {initial.canManagePeriods ? (
                    <AdminSaveBar
                      variant="inline"
                      dirtyCount={daysChanged ? 1 : 0}
                      status={isSavingDays ? 'saving' : daysSaveError ? 'error' : daysSavedAt ? 'saved' : 'idle'}
                      savedAt={daysSavedAt}
                      errorMessage={daysSaveError}
                      applyNote="저장하면 결제 동의 글·상품 상세의 숫자가 함께 바뀝니다."
                      onSave={() => void handleSaveDays()}
                      saveLabel="다운로드 기간 저장"
                      saveDisabled={!daysChanged || Boolean(daysInvalid)}
                    />
                  ) : (
                    <p className="text-xs text-[var(--studio-muted)]">이 계정은 두 일수를 바꿀 수 없습니다(&lsquo;자료 다운로드 기간 변경&rsquo; 권한이 있는 계정만 바꿉니다).</p>
                  )}
                </>
              )}
            </fieldset>

            {MARKET_PURCHASE_POLICY_TEXT_KEYS.filter((key) => !(legacyCollapsed && LEGACY_ONLY_KEYS.includes(key))).map(renderTextField)}
            {legacyCollapsed ? (
              <details open={legacyOpen || legacyInvalid} onToggle={(event) => setLegacyOpen(event.currentTarget.open)} className="rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-3">
                <summary className="cursor-pointer text-sm font-medium">되돌리기용(예전 방식에만 쓰는 칸)</summary>
                <div className="mt-3 space-y-4">{LEGACY_ONLY_KEYS.map(renderTextField)}</div>
              </details>
            ) : null}
            {invalid && hasChanges ? <p role="alert" className={cn('text-sm', ADMIN_TONE_TEXT_CLASSES.danger)}>{invalid}</p> : null}

            {consentDraft ? (
              <CheckoutConsentEditor
                kind="market"
                idPrefix="market-consent"
                value={consentDraft}
                onChange={setConsentDraft}
                problems={consentProblems}
                disabled={isSaving}
                inFingerprint={saved.storedFormat === 2}
                policyValue={merged}
              />
            ) : (
              <p className="rounded-[var(--studio-radius-control)] border border-dashed border-[var(--studio-border)] px-3 py-2 text-sm text-[var(--studio-muted)]">새 방식 문구가 아직 없습니다.</p>
            )}

            {cartDraft ? (
              <fieldset className="grid gap-4 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-4" disabled={isSaving}>
                <legend className="px-1 text-sm font-medium">장바구니 결제 칸 문구</legend>
                {MARKET_CART_TEXT_KEYS.map((key) => {
                  const id = `market-cart-text-${key}`
                  const value = cartDraft[key]
                  const problems = cartProblems.filter((problem) => problem.field === key)
                  return (
                    <div key={key} className="grid gap-1.5">
                      <Label htmlFor={id}>{MARKET_CART_TEXT_LABELS[key]}(한 줄)</Label>
                      <Input id={id} value={value} onChange={(event) => setCartDraft({ ...cartDraft, [key]: event.target.value })} />
                      <div className="flex justify-between gap-2 text-xs text-[var(--studio-muted)]">
                        <span>{MARKET_CART_TEXT_HINT}</span>
                        <span>{charLength(value)}/{MARKET_CART_TEXT_MAX}</span>
                      </div>
                      {problems.length > 0 ? <p role="alert" className={cn('text-xs', ADMIN_TONE_TEXT_CLASSES.danger)}>{problems.map((problem) => problem.message).join(' ')}</p> : null}
                    </div>
                  )
                })}
                {insufficientDraft !== null ? MARKET_CART_INSUFFICIENT_KEYS.map((key) => {
                  const id = `market-cart-insufficient-${key}`
                  const value = insufficientDraft[key]
                  const problems = insufficientProblems.filter((problem) => problem.field === key)
                  return (
                    <div key={key} className="grid gap-1.5">
                      <Label htmlFor={id}>{MARKET_CART_INSUFFICIENT_LABELS[key]}(한 줄)</Label>
                      <Input id={id} value={value} onChange={(event) => setInsufficientDraft({ ...insufficientDraft, [key]: event.target.value })} />
                      <div className="flex justify-between gap-2 text-xs text-[var(--studio-muted)]">
                        <span>
                          {key === 'cartInsufficientNotice'
                            ? `잔액이 부족할 때 결제 칸 위쪽에 보입니다. ${MARKET_SHORTFALL_PLACEHOLDER} 에 부족한 크레딧 수가 들어갑니다. 그 수와 바로 뒤 낱말(예: 크레딧)은 강조 색으로, 나머지 문장은 빨간색으로 보입니다. 결제 동의 내용에는 들지 않습니다.`
                            : '잔액이 부족할 때 결제 칸·고정 막대의 버튼 이름입니다(충전 페이지로 가는 버튼·잔액을 다시 읽는 버튼). 결제 동의 내용에는 들지 않습니다.'}
                        </span>
                        <span>{charLength(value)}/{MARKET_CART_INSUFFICIENT_MAX[key]}</span>
                      </div>
                      {problems.length > 0 ? <p role="alert" className={cn('text-xs', ADMIN_TONE_TEXT_CLASSES.danger)}>{problems.map((problem) => problem.message).join(' ')}</p> : null}
                    </div>
                  )
                }) : null}
              </fieldset>
            ) : null}

            {extraKeys.length > 0 ? (
              <fieldset className="grid gap-4 rounded-[var(--studio-radius-control)] border border-[var(--studio-border)] p-4" disabled={isSaving}>
                <legend className="px-1 text-sm font-medium">이미 구매한 자료에 보이는 안내 문구</legend>
                <p className="text-xs text-[var(--studio-muted)]">
                  이미 구매한 자료에 보이는 글이라 기간 자리표시를 쓰지 않습니다(그 주문의 날짜가 붙습니다). 결제 동의 내용에는 들지 않습니다.
                </p>
                {extraKeys.map(renderExtraField)}
              </fieldset>
            ) : null}

            <section className="grid gap-3">
              <h3 className="text-sm font-medium">미리보기(장바구니 결제 칸 아래 묶음, 저장하지 않음)</h3>
              <MarketCheckoutConsentPreview
                legacyNotice={previewLegacy}
                consent={previewConsent}
                termsLink={initial.termsLink}
                refundPolicyLink={initial.refundPolicyLink}
                linksVisible={saved.linksVisible}
                onFitChange={onFitChange}
              />
              {fitBlocked ? <p role="alert" className={cn('text-sm', ADMIN_TONE_TEXT_CLASSES.danger)}>{CHECKOUT_PANEL_OVERFLOW_MESSAGE} 넘친 쪽의 문구를 줄여 주세요.</p> : null}
              <StoredCheckoutConsentFingerprint
                consent={saved.storedConsent}
                consentIgnoringLinks={saved.storedConsentIgnoringLinks}
                cartTextsSha256={saved.storedCartTexts?.cartTextsSha256 ?? null}
              />
            </section>

            {/* 저장 함수 하나 = 인라인 저장 줄 하나. 막힘 조건은 전과 같다(변경 없음·검사 실패(접힌 칸 오류는 펼치려고 누를 수 있음)·저장 중). */}
            <AdminSaveBar
              variant="inline"
              dirtyCount={hasChanges ? Math.max(1, changedCount) : 0}
              status={isSaving ? 'saving' : saveError ? 'error' : savedAt ? 'saved' : 'idle'}
              savedAt={savedAt}
              errorMessage={saveError}
              applyNote="저장하면 장바구니 결제 칸·상품 상세·환불 안내에 바로 반영됩니다."
              onSave={() => void handleSave()}
              saveLabel="구매 고지 저장"
              saveDisabled={!hasChanges || (blocked && !legacyInvalid)}
            />
          </>
        )}
        {confirmDialog}
      </CardContent>
    </Card>
  )
}
