import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { load } from './helpers/market-images-harness.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 12-3 '화면': 회원 화면(상품 상세·장바구니·구매 완료 창·자료 보관함·처음 받기 확인 창)과
// 관리자 화면(구매 고지 카드의 두 일수·새 문구, 주문 상세의 [기한 다시 열기], 환불 승인 경고)의 계약.
// 서버 쪽 판정·저장 규칙은 bundle28-download-period.test.mjs, 동의 원문·지문은 bundle28-download-period-consent.test.mjs 가 본다.
const ROOT = new URL('../', import.meta.url).pathname
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

const policy = load('src/lib/market-purchase-policy.ts')
const rules = load('src/lib/market-refund-rules.ts')
const view = load('src/lib/market-download-period-view.ts', { '@/lib/market-purchase-policy': policy })
const permissions = load('src/lib/admin-permissions.ts')

const kst = (text) => new Date(`${text}+09:00`)
const iso = (text) => kst(text).toISOString()

const SOURCES = {
  viewLib: read('src/lib/market-download-period-view.ts'),
  lines: read('src/components/market/market-download-period-lines.tsx'),
  confirm: read('src/components/market/market-first-download-confirm-dialog.tsx'),
  info: read('src/components/market/market-purchase-info-section.tsx'),
  actions: read('src/components/market/market-item-actions.tsx'),
  complete: read('src/components/market/market-purchase-complete-dialog.tsx'),
  cartList: read('src/app/(solvook)/cart/_components/cart-line-list-view.tsx'),
  cartView: read('src/app/(solvook)/cart/_components/cart-view.tsx'),
  libraryPage: read('src/app/(solvook)/library/page.tsx'),
  libraryView: read('src/app/(solvook)/library/_components/library-view.tsx'),
  policyForm: read('src/app/(admin)/admin/footer/purchase-policy-form.tsx'),
  consentEditor: read('src/components/admin/checkout-consent-editor.tsx'),
  ordersClient: read('src/app/(admin)/admin/orders/market-orders-client.tsx'),
  extension: read('src/app/(admin)/admin/orders/market-download-extension-dialog.tsx'),
  exception: read('src/app/(admin)/admin/orders/market-exception-refund-dialog.tsx'),
  refundsPage: read('src/app/(admin)/admin/refunds/page.tsx'),
  refundsClient: read('src/app/(admin)/admin/refunds/market-refunds-client.tsx'),
  warning: read('src/components/admin/market-remaining-download-warning.tsx'),
  permissionsDialog: read('src/app/(admin)/admin/admin-accounts/admin-permissions-dialog.tsx'),
}
const MEMBER_SCREENS = ['viewLib', 'lines', 'confirm', 'info', 'actions', 'complete', 'cartList', 'cartView', 'libraryPage', 'libraryView']

const TEXTS = {
  libraryHoldDeadlineNotice: '{날짜}까지 받지 않으면 받을 수 없어요',
  libraryRedownloadDeadlineNotice: '{날짜}까지 다시 받을 수 있어요',
}
const NOW = kst('2026-12-05T10:00:00')
// 12월 31일 24시(= 1월 1일 00:00 한국 시간), 12월 10일 24시 — 줄 순서와 문장을 가려내려고 서로 다른 날을 쓴다(시행 값으로 센 날짜가 아니다).
// 시행 값(4판: 세 숫자가 모두 7)의 날짜는 아래 '세 숫자가 같을 때' 시험이 본다.
const HOLD_DEADLINE = iso('2027-01-01T00:00:00')
const REDOWNLOAD_DEADLINE = iso('2026-12-11T00:00:00')
const file = (label, extra = {}) => ({ label, downloadExpiresAt: null, downloadStarted: false, downloadExpired: false, pendingRefundBlocked: false, ...extra })

// ───── 1. 다운로드 기간 줄(자료 보관함·상품 상세가 같이 쓰는 규칙) ─────
test('기간 줄: 시행 전(두 일수 없음)에 기한 없는 주문은 아무 줄도 만들지 않는다 — 지금 모습 그대로', () => {
  assert.deepEqual(view.buildMarketDownloadPeriodLines([file('문제(PDF)'), file('해설(PDF)')], TEXTS, { showUnlimited: false, now: NOW }), [])
  // 문구를 읽지 못해도(null) 같다
  assert.deepEqual(view.buildMarketDownloadPeriodLines([file('문제(PDF)')], null, { showUnlimited: false, now: NOW }), [])
})

test('기간 줄: 시행 뒤에는 기한 없는 주문(시행 전 구매)에 기간 제한 없음 이름표를 붙인다', () => {
  const lines = view.buildMarketDownloadPeriodLines([file('문제(PDF)'), file('해설(PDF)')], TEXTS, { showUnlimited: true, now: NOW })
  assert.deepEqual(lines, [{ key: 'unlimited:', kind: 'unlimited', text: '기간 제한 없음', lastDay: false, fileLabels: [] }])
})

test('기간 줄: 받기 전·받은 뒤 문장은 DB 문장에 그 주문의 날짜를 채운다. 설정에 두 일수가 없어도(끄기 뒤) 기한이 찍힌 주문은 날짜를 보인다', () => {
  const hold = view.buildMarketDownloadPeriodLines([file('문제(PDF)', { downloadExpiresAt: HOLD_DEADLINE })], TEXTS, { showUnlimited: false, now: NOW })
  assert.deepEqual(hold, [{ key: `hold:${HOLD_DEADLINE}`, kind: 'hold', text: '12월 31일(한국 시간)까지 받지 않으면 받을 수 없어요', lastDay: false, fileLabels: [] }])
  const redownload = view.buildMarketDownloadPeriodLines(
    [file('문제(PDF)', { downloadExpiresAt: REDOWNLOAD_DEADLINE, downloadStarted: true }), file('해설(PDF)', { downloadExpiresAt: REDOWNLOAD_DEADLINE, downloadStarted: true })],
    TEXTS, { showUnlimited: true, now: NOW })
  // 같은 주문의 파일은 한 줄(버튼 이름을 붙이지 않는다)
  assert.deepEqual(redownload, [{ key: `redownload:${REDOWNLOAD_DEADLINE}`, kind: 'redownload', text: '12월 10일(한국 시간)까지 다시 받을 수 있어요', lastDay: false, fileLabels: [] }])
})

test('기간 줄: 날짜 문장 키가 비면 줄 이름과 날짜만 보인다(날짜 자체는 숨기지 않는다)', () => {
  for (const texts of [null, { libraryHoldDeadlineNotice: null, libraryRedownloadDeadlineNotice: null }]) {
    const [line] = view.buildMarketDownloadPeriodLines([file('문제(PDF)', { downloadExpiresAt: HOLD_DEADLINE })], texts, { showUnlimited: true, now: NOW })
    assert.equal(line.text, '다운로드 기간 12월 31일(한국 시간)까지')
  }
})

test('기간 줄: 파일마다 기한이 다르면(주문이 여러 개) 이른 기한부터 버튼 이름을 붙여 줄을 나누고, 기한 없는 주문은 마지막', () => {
  const lines = view.buildMarketDownloadPeriodLines([
    file('해설(PDF)'),
    file('문제(HWP)', { downloadExpiresAt: HOLD_DEADLINE }),
    file('문제(PDF)', { downloadExpiresAt: REDOWNLOAD_DEADLINE, downloadStarted: true }),
    file('정답(PDF)', { downloadExpiresAt: REDOWNLOAD_DEADLINE, downloadStarted: true }),
  ], TEXTS, { showUnlimited: true, now: NOW })
  assert.deepEqual(lines.map((line) => [line.kind, line.fileLabels]), [
    ['redownload', ['문제(PDF)', '정답(PDF)']],
    ['hold', ['문제(HWP)']],
    ['unlimited', ['해설(PDF)']],
  ])
})

test('기간 줄: 받을 수 없는 파일(환불 심사 중·다운로드 기간 종료)은 줄을 만들지 않는다(상태 이름표가 알린다)', () => {
  const lines = view.buildMarketDownloadPeriodLines([
    file('문제(PDF)', { downloadExpiresAt: iso('2026-12-01T00:00:00'), downloadStarted: true, downloadExpired: true }),
    file('해설(PDF)', { downloadExpiresAt: HOLD_DEADLINE, pendingRefundBlocked: true }),
  ], TEXTS, { showUnlimited: true, now: NOW })
  assert.deepEqual(lines, [])
  assert.equal(view.isMarketDownloadFileBlocked({ downloadExpired: true }), true)
  assert.equal(view.isMarketDownloadFileBlocked({ pendingRefundBlocked: true }), true)
  assert.equal(view.isMarketDownloadFileBlocked({ downloadExpiresAt: HOLD_DEADLINE }), false)
  assert.equal(view.isMarketDownloadFileBlocked({}), false)
})

test('기간 줄: 강조는 마지막 날에만 한다(며칠 전부터 강조하는 기준 숫자를 코드에 두지 않는다)', () => {
  const lastDayOf = (now) => view.buildMarketDownloadPeriodLines(
    [file('문제(PDF)', { downloadExpiresAt: REDOWNLOAD_DEADLINE, downloadStarted: true })], TEXTS, { showUnlimited: true, now: kst(now) })[0].lastDay
  assert.equal(lastDayOf('2026-12-09T23:59:59'), false)
  assert.equal(lastDayOf('2026-12-10T00:00:00'), true)
  assert.equal(lastDayOf('2026-12-10T23:59:59'), true)
  assert.doesNotMatch(SOURCES.viewLib, /\bDAY_MS\b|\* 24 \*|\d+\s*\*\s*60/)
})

test('짧은 이름표와 상세 전용 배지: 이름표 네 개만 코드에 두고, 배지의 숫자는 DB 의 지금 값', () => {
  assert.deepEqual({ ...view.MARKET_DOWNLOAD_PERIOD_LABELS }, { rowName: '다운로드 기간', lastDay: '오늘까지', expired: '다운로드 기간 종료', unlimited: '기간 제한 없음' })
  assert.equal(view.formatMarketDownloadPeriodBadge({ downloadHoldDays: 45, downloadAfterDays: 9 }), '보관 45일·받은 뒤 9일')
})

test('구매 완료 창의 두 날짜: 기한이 있는 주문의 가장 이른 날, 기한 없는 주문뿐이면(시행 전) null', () => {
  assert.equal(view.pickMarketPurchaseCompleteDeadlines([{ downloadExpiresAt: null, refundDeadline: iso('2026-12-31T00:00:00') }, {}]), null)
  assert.equal(view.pickMarketPurchaseCompleteDeadlines([]), null)
  assert.deepEqual(view.pickMarketPurchaseCompleteDeadlines([
    { downloadExpiresAt: HOLD_DEADLINE, refundDeadline: iso('2026-12-09T00:00:00') },
    { downloadExpiresAt: HOLD_DEADLINE, refundDeadline: iso('2026-12-09T00:00:00') },
  ]), { downloadExpiresAt: HOLD_DEADLINE, refundDeadline: iso('2026-12-09T00:00:00') })
  // 날짜가 다르면 이른 쪽, 환불 마감을 읽지 못한 주문뿐이면 그 줄만 비운다
  assert.deepEqual(view.pickMarketPurchaseCompleteDeadlines([
    { downloadExpiresAt: HOLD_DEADLINE, refundDeadline: null },
    { downloadExpiresAt: REDOWNLOAD_DEADLINE },
    { downloadExpiresAt: null, refundDeadline: iso('2026-12-02T00:00:00') },
  ]), { downloadExpiresAt: REDOWNLOAD_DEADLINE, refundDeadline: null })
})

// 4판(세 숫자가 모두 7): 받기 전 기한과 환불 마감이 같은 시각이다. 두 줄은 서로 다른 사실(받기·환불)이라 같은 날짜로 한 번씩 그대로 보인다.
test('세 숫자가 같을 때: 구매 완료 창과 자료 보관함의 받기 전 날짜와 환불 신청 마지막 날이 같은 날로 나온다(줄을 합치거나 숨기지 않는다)', () => {
  // 12월 1일 14시 구매 → 받기 전 기한 = 환불 마감 = 12월 8일 24시
  const SAME = rules.marketRefundDeadline(kst('2026-12-01T14:00:00'), 7).toISOString()
  assert.equal(SAME, iso('2026-12-09T00:00:00'))
  const picked = view.pickMarketPurchaseCompleteDeadlines([{ downloadExpiresAt: SAME, refundDeadline: SAME }])
  assert.deepEqual(picked, { downloadExpiresAt: SAME, refundDeadline: SAME })
  const holdText = (now) => view.buildMarketDownloadPeriodLines([file('문제(PDF)', { downloadExpiresAt: SAME })], TEXTS, { showUnlimited: true, now: kst(now) })
  assert.deepEqual(holdText('2026-12-05T10:00:00').map((line) => [line.kind, line.text, line.lastDay]), [['hold', '12월 8일(한국 시간)까지 받지 않으면 받을 수 없어요', false]])
  assert.equal(`환불 신청 ${rules.formatMarketRefundLastDay(picked.refundDeadline)}`, '환불 신청 12월 8일(한국 시간)까지')
  // 마지막 날(7일째)에는 받기 전 줄에 '오늘까지'가 붙는다 — 같은 날 환불 기간도 끝난다
  assert.equal(holdText('2026-12-08T23:59:00')[0].lastDay, true)
  // 8일째 0시부터는 서버가 '기간 종료'로 내려 주므로 날짜 줄이 없고 상태 이름표만 남는다
  assert.deepEqual(view.buildMarketDownloadPeriodLines([file('문제(PDF)', { downloadExpiresAt: SAME, downloadExpired: true })], TEXTS, { showUnlimited: true, now: kst('2026-12-09T00:00:00') }), [])
  // 7일째에 처음 받은 뒤: 받은 뒤 줄은 12월 15일(구매 뒤 14일째)까지이고, 환불 줄은 받기 전 줄이 있을 때만 붙으므로 더는 보이지 않는다
  const afterFirst = rules.marketRefundDeadline(kst('2026-12-08T23:59:00'), 7).toISOString()
  assert.deepEqual(view.buildMarketDownloadPeriodLines([file('문제(PDF)', { downloadExpiresAt: afterFirst, downloadStarted: true })], TEXTS, { showUnlimited: true, now: kst('2026-12-09T00:00:00') })
    .map((line) => [line.kind, line.text]), [['redownload', '12월 15일(한국 시간)까지 다시 받을 수 있어요']])
  // 상세 '구매 전 확인'의 배지는 지금 값 그대로(같은 숫자 두 개)
  assert.equal(view.formatMarketDownloadPeriodBadge({ downloadHoldDays: 7, downloadAfterDays: 7 }), '보관 7일·받은 뒤 7일')
})

// ───── 2. 회원 화면 ─────
test('하드코딩 금지: 회원 화면 코드에 기간 숫자(7일·30일)와 DB 문구 초안 문장이 없다', () => {
  for (const name of MEMBER_SCREENS) {
    const source = SOURCES[name]
    assert.doesNotMatch(source, /(?<![\d{}$])\b(7|30)\s*일/, `${name}: 기간 숫자`)
    for (const draft of [
      '받지 않으면 받을 수 없어요', '다시 받을 수 있어요', '다운로드 기간이 끝난 자료입니다', '다운로드 기간이 시작됩니다', '이미 구매한 자료입니다',
      '이미 보유한 자료입니다', '자료 보관함에서 받을 수 있어요', '날짜가 표시됩니다', '단순 변심으로 환불할 수 없습니다', '제한 없이',
    ]) assert.ok(!source.includes(draft), `${name}: ${draft}`)
  }
})

test('상품 상세 구매 전 확인: 다운로드 기간이 시행 중이면 첫 줄·배지·강조 바탕, 시행 전에는 이용 기간 줄 그대로, 빈 글은 줄을 숨긴다', () => {
  const info = SOURCES.info
  // 첫 줄(이용 범위·환불보다 먼저 넣는다)
  assert.ok(info.indexOf('policy.downloadPeriodNotice') < info.indexOf("label: '이용 범위'"))
  assert.match(info, /if \(policy\.downloadPeriodNotice\) \{\s*rows\.push\(policy\.downloadPeriod\s*\? \{\s*label: MARKET_DOWNLOAD_PERIOD_LABELS\.rowName,\s*emphasis: true,/)
  assert.match(info, /\{formatMarketDownloadPeriodBadge\(policy\.downloadPeriod\)\}/)
  assert.match(info, /: \{ label: '이용 기간', content: <p className="break-keep">\{policy\.downloadPeriodNotice\}<\/p> \}\)/)
  assert.match(info, /row\.emphasis && '[^']*bg-\[var\(--studio-primary-soft\)\]/)
  // 채울 숫자가 없어 서버가 비워 내려 준 환불 줄도 숨긴다
  assert.match(info, /if \(policy\.detailRefundNotice\) rows\.push\(\{\s*label: '환불',/)
  // 색은 있는 토큰만 쓴다
  assert.doesNotMatch(info, /#[0-9a-fA-F]{3,8}\b|amber-|red-|slate-/)
})

test('상품 상세 받기 영역: 날짜 줄·종료 이름표·처음 받기 확인 창은 자료 보관함과 같은 부품이고, 담기 아래 안내는 시행 중일 때만 본문 색', () => {
  const actions = SOURCES.actions
  assert.match(actions, /const firstDownload = useMarketFirstDownloadConfirm\(purchasePolicy\?\.downloadPeriodTexts \?\? null\)/)
  assert.match(actions, /const periodLines = buildMarketDownloadPeriodLines\(\s*files\.map\(\(file\) => \(\{ \.\.\.file, label: downloadLabels\.get\(file\.id\) \?\? '' \}\)\),\s*purchasePolicy\?\.downloadPeriodTexts \?\? null,\s*\{ showUnlimited: Boolean\(purchasePolicy\?\.downloadPeriod\) \}\s*\)/)
  assert.match(actions, /onClick=\{\(event\) => \{ firstDownload\.confirmIfFirst\(event, file, \{ href, label: downloadLabel \}\) \}\}/)
  assert.match(actions, /<MarketDownloadPeriodLines lines=\{periodLines\} onInk=\{onInk\}/)
  assert.match(actions, /\{firstDownload\.dialog\}/)
  assert.match(actions, /\{purchasePolicy\?\.purchaseCompleteNotice \? \(\s*<p className=\{`break-keep text-xs leading-5 \$\{purchasePolicy\.downloadPeriod \? 'text-\[var\(--studio-text\)\]' : 'text-\[var\(--studio-muted\)\]'\}`\}>/)
})

test('처음 받기 확인 창: 기간이 있는 주문을 처음 받을 때만 이동을 멈추고, [받기]는 같은 주소로 이동하며, 글은 DB 값이다', () => {
  const confirm = SOURCES.confirm
  assert.match(confirm, /if \(!needsFirstDownloadConfirm\(file\)\) return false\s*event\.preventDefault\(\)/)
  // 날짜는 그 주문에 고정된 받은 뒤 일수로 계산한다(설정의 지금 값이 아니다)
  assert.match(confirm, /deadline: marketFirstDownloadDeadline\(file\.downloadAfterDays as number\)\.toISOString\(\)/)
  assert.match(confirm, /<a\s+href=\{target\?\.href\}/)
  // 2026-12-05 운영 고장: 창을 먼저 닫으면 href 가 사라져 링크 이동이 취소됐다 — 주소를 먼저 잡고 기본 이동을 막은 뒤 직접 이동한다.
  assert.match(confirm, /const href = target\?\.href\s+event\.preventDefault\(\)\s+onDownload\(\)\s+onClose\(\)\s+if \(href\) window\.location\.assign\(href\)/)
  assert.match(confirm, /\{texts\?\.firstDownloadConfirmNotice \? \(/)
  assert.match(confirm, /texts\?\.firstDownloadDeadlineNotice\s*\? fillMarketDownloadDate\(texts\.firstDownloadDeadlineNotice, formatMarketDownloadLastDay\(target\.deadline\)\)\s*: `\$\{MARKET_DOWNLOAD_PERIOD_LABELS\.rowName\} \$\{formatMarketRefundLastDay\(target\.deadline\)\}`/)
  // 받은 뒤 화면을 다시 읽어 같은 주문을 다시 묻지 않는다
  assert.match(confirm, /window\.setTimeout\(\(\) => router\.refresh\(\), 1500\)/)
  // 확인 창은 다운로드 기록·주문을 직접 건드리지 않는다(처음 받은 시각은 DB 가 찍는다)
  assert.doesNotMatch(confirm, /fetch\(|supabase|download_first_at/)
})

test('장바구니: 이미 구매한 자료 안내는 DB 문구이고, 없으면 그 문장만 비운다. 구매 완료 창에는 기간 문구를 넘긴다', () => {
  assert.match(SOURCES.cartList, /if \(item\.reason === 'ALREADY_OWNED'\) \{\s*return alreadyOwnedNotice\s*\}/)
  assert.match(SOURCES.cartList, /\{unavailableReason \? \(/)
  assert.match(SOURCES.cartView, /alreadyOwnedNotice=\{view\.purchaseExtraTexts\?\.cartAlreadyOwnedNotice \?\? null\}/)
  assert.match(SOURCES.cartView, /periodTexts=\{view\.purchaseExtraTexts\}/)
})

test('구매 완료 창: 기한 있는 주문일 때만 받기 버튼 위 강조 상자에 안내 문장(DB)과 두 날짜를 보인다', () => {
  const dialog = SOURCES.complete
  assert.match(dialog, /const deadlines = result \? pickMarketPurchaseCompleteDeadlines\(result\.orders\) : null/)
  const box = dialog.slice(dialog.indexOf('{deadlines ? ('), dialog.indexOf('<StudioDialogFooter>'))
  assert.notEqual(box, '')
  assert.match(box, /\{periodTexts\?\.purchaseCompleteDialogNotice \? \(/)
  assert.match(box, /fillMarketDownloadDate\(periodTexts\.libraryHoldDeadlineNotice, formatMarketDownloadLastDay\(deadlines\.downloadExpiresAt\)\)/)
  assert.match(box, /환불 신청 \{formatMarketRefundLastDay\(deadlines\.refundDeadline\)\}/)
  // 강조 상자는 '자료 보관함에서 받기' 버튼 앞에 있다
  assert.ok(dialog.indexOf('{deadlines ? (') < dialog.indexOf('자료 보관함에서 받기</Link>'))
  // 결제 응답의 주문 줄에 실린 날짜를 그대로 받는다(읽지 못했으면 키가 없다)
  assert.match(dialog, /downloadExpiresAt\?: string \| null\n\s+refundDeadline\?: string \| null/)
})

test('자료 보관함: 안내 띠는 이동 표시가 있을 때만, 목록 위 안내와 기간 제한 없음은 시행 중일 때만, 날짜·종료 표시는 주문 기한만 본다', () => {
  const page = SOURCES.libraryPage
  assert.match(page, /params\[MARKET_DOWNLOAD_EXPIRED_QUERY_KEY\] === MARKET_DOWNLOAD_EXPIRED_QUERY_VALUE\s*\? purchasePolicy\?\.downloadPeriodTexts\.downloadExpiredNotice \?\? null\s*: null/)
  assert.match(page, /downloadPeriodOn=\{Boolean\(purchasePolicy\?\.downloadPeriod\)\}/)
  assert.match(page, /downloadPeriodTexts=\{purchasePolicy\?\.downloadPeriodTexts \?\? null\}/)
  const library = SOURCES.libraryView
  assert.match(library, /\{downloadExpiredNotice \? \(\s*<p role="status"/)
  assert.match(library, /\{downloadPeriodOn && downloadPeriodTexts\?\.libraryDownloadPeriodNotice \? \(/)
  assert.match(library, /const periodLines = buildMarketDownloadPeriodLines\(\s*visibleV2Files\.map\(\(file\) => \(\{ \.\.\.file, label: downloadLabels\.get\(file\.id\) \?\? '' \}\)\),\s*downloadPeriodTexts,\s*\{ showUnlimited: downloadPeriodOn \}\s*\)/)
  assert.match(library, /\{visibleV2Files\.some\(\(file\) => file\.downloadExpired\) && <MarketDownloadExpiredBadge \/>\}/)
  // 받기 전 줄이 있을 때만 환불 신청 마지막 날을 함께 보인다(지금 신청할 수 있는 구매 건)
  assert.match(library, /const holdRefundableUntil = periodLines\.some\(\(line\) => line\.kind === 'hold'\)/)
  assert.match(library, /target\.status === 'available' && target\.refundableUntil \? \[target\.refundableUntil\] : \[\]/)
  assert.match(library, /환불 신청 \{formatMarketRefundLastDay\(holdRefundableUntil\)\}/)
  // 처음 받는 주문이면 확인 창, 그 밖에는 지금처럼 바로 받고 화면을 다시 읽는다
  assert.match(library, /if \(firstDownload\.confirmIfFirst\(event, file, \{ href: file\.downloadUrl, label: downloadLabels\.get\(file\.id\) \?\? '' \}\)\) return\s*scheduleDownloadRefresh\(\)/)
  assert.match(library, /\{firstDownload\.dialog\}/)
})

test('기간 줄 부품: 오늘까지 강조와 종료 이름표는 있는 토큰만 쓴다', () => {
  const lines = SOURCES.lines
  assert.match(lines, /\{line\.lastDay \? \(\s*<span className="[^"]*bg-\[var\(--studio-highlight\)\][^"]*">\s*\{MARKET_DOWNLOAD_PERIOD_LABELS\.lastDay\}/)
  assert.match(lines, /\{MARKET_DOWNLOAD_PERIOD_LABELS\.expired\}/)
  for (const name of ['lines', 'confirm', 'complete']) {
    assert.doesNotMatch(SOURCES[name], /#[0-9a-fA-F]{3,8}\b|amber-|red-|slate-|shadow-\[/, name)
  }
})

// ───── 3. 관리자 화면 ─────
test('구매 고지 카드: 두 일수 칸은 시행 중일 때만 있고, 권한이 없으면 읽기 전용, 저장은 확인 창 뒤 전용 액션으로', () => {
  const form = SOURCES.policyForm
  assert.match(form, /saved\.downloadPeriod\.status === 'none' \? \(\s*<p className="[^"]*">아직 시행 전\(기간 제한 없음\)<\/p>/)
  assert.equal((form.match(/disabled=\{!initial\.canManagePeriods\}/g) ?? []).length, 2)
  assert.match(form, /\{initial\.canManagePeriods \? \(\s*<AdminSaveBar/)
  // 저장 함수: 막힘 조건 → 확인 창 → 액션(확인 전에는 요청을 보내지 않는다)
  const save = form.slice(form.indexOf('async function handleSaveDays()'), form.indexOf('const renderTextField'))
  assert.match(save, /if \(!saved \|\| !savedPeriod \|\| !draftDays \|\| !daysChanged \|\| daysInvalid \|\| isSavingDays \|\| !initial\.canManagePeriods\) return/)
  assert.ok(save.indexOf('await ask({') < save.indexOf('saveMarketDownloadPeriodDaysAction('))
  assert.match(save, /if \(!confirmed\) return/)
  // 확인 창: 새 구매부터 적용, 줄이는 변경 경고, 받은 뒤 일수가 환불 기간보다 짧을 때의 경고
  assert.match(save, /새로 구매하는 자료부터<\/strong> 적용되고 이미 구매한 자료는 바뀌지 않습니다/)
  assert.match(save, /const shortened = draftDays\.downloadHoldDays < savedPeriod\.downloadHoldDays \|\| draftDays\.downloadAfterDays < savedPeriod\.downloadAfterDays/)
  assert.match(save, /draftDays\.downloadAfterDays < saved\.policy\.refundDays \? \(/)
  // 저장 검사는 서버 액션과 같은 함수(1~3650 정수, 보관 일수 ≥ 환불 기간), 한도 숫자도 같은 상수
  assert.match(form, /const daysInvalid = saved && draftDays \? validateMarketDownloadPeriodDays\(draftDays, saved\.policy\.refundDays\) : null/)
  assert.match(form, /saveDisabled=\{!daysChanged \|\| Boolean\(daysInvalid\)\}/)
  assert.equal((form.match(/max=\{MARKET_REFUND_DAYS_MAX\}/g) ?? []).length, 2)
  // 숫자를 저장해도 문구 초안은 그대로 둔다(저장된 값만 새로 받는다)
  assert.doesNotMatch(save, /setDraft\(|setConsentDraft\(|setCartDraft\(|setExtraDraft\(/)
  // 환불 기간은 읽기 전용 그대로
  assert.match(form, /기간 값은 여기서 바꾸지 않습니다/)
  assert.doesNotMatch(form, /refundDays:\s*(?:Number|draft)/)
})

test('구매 고지 카드: 자리표시 규칙·미리보기는 두 일수를 따르고, 새 문구 칸은 이름·도움말·한도·미리보기를 갖춘다', () => {
  const form = SOURCES.policyForm
  assert.match(form, /const invalid = normalizedDraft \? validateMarketPurchasePolicyTexts\(normalizedDraft, savedPeriod\) : null/)
  // 미리보기는 숫자 칸에 적은 값이 올바르면 그 값으로(숫자를 바꾸면 바로 바뀐다)
  assert.match(form, /const previewPeriod = savedPeriod && draftDays && !daysInvalid \? draftDays : savedPeriod/)
  assert.match(form, /보이는 문장: \{fillMarketPolicyPlaceholders\(normalizeMarketPurchasePolicyText\(value\), previewValues\)\}/)
  assert.match(form, /buildCheckoutConsentDraft\('market', previewPeriod \? \{ \.\.\.merged, \.\.\.previewPeriod \} : merged, refundDays\)/)
  // 새 문구: 보이는 칸만 검사·전송(서버가 보낸 키만 저장), 날짜 문장은 {날짜} 자리를 예시 글로 채워 보인다
  assert.match(form, /const problem = checkMarketPurchaseExtraText\(key, normalizedExtra\[key\]\)/)
  assert.match(form, /extraTexts: extraDraft,/)
  assert.match(form, /\{MARKET_PURCHASE_EXTRA_TEXT_LABELS\[key\]\}/)
  assert.match(form, /maxLength=\{MARKET_PURCHASE_EXTRA_TEXT_LIMITS\[key\]\}/)
  assert.match(form, /<span>\{EXTRA_TEXT_HINTS\[key\]\}<\/span>/)
  assert.match(form, /보이는 문장\(예\): \{fillMarketDownloadDate\(normalizeMarketPurchasePolicyText\(value\), DATE_PREVIEW_LABEL\)\}/)
  for (const key of policy.MARKET_PURCHASE_EXTRA_TEXT_KEYS) assert.match(form, new RegExp(`\\n  ${key}: '`), key)
  // 시행 전에는 저장된 키가 있는 칸만, 시행 중에는 함께 넣는 7개가 늘 보인다
  assert.match(form, /const always = data\.downloadPeriod\.status === 'on' && \(MARKET_DOWNLOAD_PERIOD_TEXT_KEYS as readonly string\[\]\)\.includes\(key\)/)
  // 관리자 화면에도 기간 숫자를 글자로 박지 않는다
  assert.doesNotMatch(form, /(?<![\d{}$])\b(7|30)\s*일/)
})

test('동의 편집기: 자료는 그 값에 적용할 사양으로 그린다(두 일수가 있으면 다운로드 기간 줄이 맨 앞에 필수로 나온다)', () => {
  assert.match(SOURCES.consentEditor, /const spec = getCheckoutConsentSpec\(kind, policyValue\) \?\? CHECKOUT_CONSENT_SPECS\[kind\]/)
  assert.match(SOURCES.policyForm, /inFingerprint=\{saved\.storedFormat === 2\}\s*policyValue=\{merged\}/)
})

test('관리자 계정 권한 창: 새 권한 항목은 코드 목록에서 그대로 그려진다', () => {
  assert.ok(permissions.ADMIN_PERMISSION_KEYS.includes('purchase.periods.manage'))
  assert.deepEqual([...permissions.ADMIN_PERMISSIONS['purchase.periods.manage'].requires], ['site.manage'])
  assert.match(SOURCES.permissionsDialog, /\{ADMIN_PERMISSION_KEYS\.map\(\(key\) => \{\s*const definition = ADMIN_PERMISSIONS\[key\]/)
})

test('주문 상세: 다운로드 기한 줄과 [기한 다시 열기] — 구매 완료이고 기한이 있는 주문만, 저장 전 확인 단계를 거친다', () => {
  const orders = SOURCES.ordersClient
  assert.match(orders, /<DetailSection title="다운로드 기한">/)
  assert.match(orders, /\['지금 기한', '기한 없음\(다운로드 기간 시행 전 구매\)'\]/)
  assert.match(orders, /selectedOrder\.status === 'completed' && selectedOrder\.downloadPeriod\.expiresAt \? \(/)
  assert.match(orders, /onClick=\{\(\) => setExtensionTarget\(buildMarketDownloadExtensionTarget\(selectedOrder\)\)\}/)
  const dialog = SOURCES.extension
  const submit = dialog.slice(dialog.indexOf('const submit = async () => {'), dialog.indexOf('return (\n    <Dialog'))
  // 확인 창(지금 기한 → 새 기한, 늘어나는 기간) 뒤에만 요청을 보낸다
  assert.ok(submit.indexOf('await ask({') < submit.indexOf('fetch(`/api/admin/market/orders/${target.order.id}/download-extension`'))
  assert.match(submit, /\{ label: '지금 기한', value: formatMarketRefundLastDay\(period\.expiresAt\) \}/)
  assert.match(submit, /\{ label: '새 기한', value: formatMarketRefundLastDay\(marketDownloadDeadlineOfLastDay\(newLastDay\)\), emphasis: true \}/)
  assert.match(submit, /\{ label: '늘어나는 기간', value: `\$\{addedDays\}일`, emphasis: true \}/)
  // 화면이 본 기한을 그대로 보낸다(낙관적 잠금), 사유 5자 이상
  assert.match(submit, /expectedExpiresAt: period\.expiresAt,/)
  assert.match(dialog, /reason\.trim\(\)\.length >= 5/)
  // 직원 한도 안내는 그 주문에 고정된 값(받은 주문이면 받은 뒤 일수, 받지 않은 주문이면 보관 일수)
  assert.match(dialog, /const staffLimitDays = started \? period\?\.afterDays : period\?\.holdDays/)
  assert.match(dialog, /result\?\.code === 'LIMIT_EXCEEDED' && typeof result\.details\?\.max_last_day === 'string'/)
  // 받지 않은 주문의 안내: 처음 받으면 그 주문의 받은 뒤 일수로 다시 찍힌다
  assert.match(dialog, /회원이 처음 받으면 그날부터 \$\{period\.afterDays \?\? '-'\}일 동안 다시 받을 수 있습니다/)
  assert.doesNotMatch(dialog, /(?<![\d{}$])\b(7|30)\s*일/)
})

test('[기한 다시 열기] 날짜 셈: 고를 수 있는 가장 이른 날은 지금 기한의 다음 날과 오늘 중 늦은 날, 늘어나는 날 수', () => {
  const extension = load('src/lib/admin-market-download-extension.ts')
  // 기한(다음 날 00:00 한국 시간) ↔ 받을 수 있는 마지막 날
  assert.equal(extension.marketDownloadLastDayOf(HOLD_DEADLINE), '2026-12-31')
  assert.equal(extension.marketDownloadDeadlineOfLastDay('2026-12-31').toISOString(), HOLD_DEADLINE)
  // 기한이 남은 주문(12월 31일까지): 1월 1일부터
  assert.equal(extension.minMarketDownloadExtensionLastDay(HOLD_DEADLINE, kst('2026-12-20T09:00:00')), '2027-01-01')
  // 기한이 이미 끝난 주문(12월 10일까지): 오늘부터
  assert.equal(extension.minMarketDownloadExtensionLastDay(REDOWNLOAD_DEADLINE, kst('2026-12-20T09:00:00')), '2026-12-20')
  // 한국 날짜 경계: 한국 시간 12월 21일 00:30(UTC 로는 20일)
  assert.equal(extension.minMarketDownloadExtensionLastDay(REDOWNLOAD_DEADLINE, kst('2026-12-21T00:30:00')), '2026-12-21')
  // 12월 10일까지 → 12월 20일까지: 10일
  assert.equal(extension.marketDownloadExtensionAddedDays(REDOWNLOAD_DEADLINE, '2026-12-20'), 10)
  assert.equal(extension.marketDownloadExtensionAddedDays(HOLD_DEADLINE, '2027-01-01'), 1)
  // 화면은 창을 열 때(버튼 처리) 이 함수로 계산한다. 기한 없는 주문은 대상이 아니다.
  assert.match(SOURCES.extension, /if \(!expiresAt\) return null\s*return \{ order, minLastDay: minMarketDownloadExtensionLastDay\(expiresAt, new Date\(\)\) \}/)
})

test('환불 승인 경고: 대기 중인 일부 환불에만 읽어 붙이고, 승인 창·예외 환불 창에 경고와 그 주문으로 가는 길을 보이되 승인은 막지 않는다', () => {
  const page = SOURCES.refundsPage
  assert.match(page, /if \(row\.status !== 'pending' \|\| !row\.order_id \|\| targets\.length === 0\) return \{ \.\.\.row, remainingDownloadWarnings: \[\] \}/)
  assert.match(page, /remainingDownloadWarnings: await listMarketRefundRemainingDownloadWarnings\(\{ orderId: row\.order_id, refundSubproductIds: targets \}\)/)
  // 읽지 못해도 목록은 그대로(경고 없이 진행)
  assert.match(page, /return \{ \.\.\.row, remainingDownloadWarnings: null \}/)
  const client = SOURCES.refundsClient
  assert.match(client, /\{pending\?\.action === 'approve' \? <MarketRemainingDownloadWarning warnings=\{pending\.request\.remainingDownloadWarnings \?\? \[\]\} \/> : null\}/)
  // 승인 버튼의 막힘 조건에는 경고가 들어가지 않는다
  const approveButton = client.slice(client.indexOf("variant={pending?.action === 'reject' ? 'adminDanger' : 'brand'}"), client.indexOf('{confirmDialog}'))
  assert.doesNotMatch(approveButton, /remainingDownloadWarnings/)
  const exception = SOURCES.exception
  // 예외 환불: 패키지의 일부만 환불할 때, 환불하지 않고 남기는 구성 가운데 기한이 끝났거나 먼저 끝나는 것만
  // (빠지는 구성 = 이미 환불된 것 + 하자 환불은 고른 자료, 받지 않은 자료 환불은 받지 않은 자료)
  assert.match(exception, /component\.refunded \|\| \(claimType === 'withdrawal' && !component\.downloaded\)/)
  assert.match(exception, /\.\.\.\(claimType === 'defect' \? subproductIds : \[\]\),/)
  assert.match(exception, /const remainingWarnings = preview && isBundle && \(claimType === 'withdrawal' \|\| subproductIds\.length > 0\)\s*\? \(context\?\.otherOrderCoverage \?\? \[\]\)\.filter\(\(coverage\) => !leavingIds\.has\(coverage\.subproductId\) && \(coverage\.expired \|\| coverage\.endsEarlier\)\)\s*: \[\]/)
  assert.match(exception, /<MarketRemainingDownloadWarning warnings=\{remainingWarnings\} \/>/)
  const footer = exception.slice(exception.indexOf('<DialogFooter className="justify-center gap-2">'), exception.indexOf('{confirmDialog}'))
  assert.doesNotMatch(footer, /remainingWarnings/)
  // 경고는 그 주문의 [기한 다시 열기](주문 조회 › 마켓 구매)로 가는 길을 보인다
  assert.match(SOURCES.warning, /href=\{`\/admin\/orders\?tab=market&q=\$\{warning\.otherOrderId\}`\}/)
  assert.match(SOURCES.warning, /if \(warnings\.length === 0\) return null/)
})

// ───── 4. 장바구니 재시도(계획 9-2 '옛 동의 키를 다시 쓰는 길 막기'의 화면 쪽, 12-3) ─────
test('장바구니 재시도: 같은 키로 다시 보내는 중에 409 바뀜을 받으면 스냅숏을 버리고 새 글(두 일수 포함)로 다시 동의받는다', async () => {
  await import('../src/components/features/passages/node-test-register.mjs')
  const panel = await import('../src/lib/cart-checkout-panel.ts')
  const snapshot = { items: [{ cartItemId: 'a', expectedCredits: 100, acknowledgeNoDiscount: false }], idempotencyKey: 'k', acknowledgePurchaseNotice: true, noticeSha256: 'a'.repeat(64), cartTextsSha256: 'c'.repeat(64) }
  // DB 가 NOTICE_KEY_CONFLICT 로 돌려준 새 글(시행 뒤의 값 — 두 일수가 실린 2판 묶음)
  const details = {
    consentFormat: 2,
    consentTitle: '주문 내용 확인 및 동의',
    consentSummary: ['다운로드 기간 요약', '환불 요약'],
    consentItems: [{ key: 'purchaseNotice', label: '자료 환불 안내', view: 'text', texts: ['본문'] }],
    noticeSha256: 'b'.repeat(64),
    refundDays: 7,
    downloadHoldDays: 30,
    downloadAfterDays: 7,
  }
  const cartTexts = { cartCheckoutNotice: '한 번에 구매합니다.', partialOwnedConfirmLabel: '정가 구매를 확인했습니다.', cartTextsSha256: 'c'.repeat(64) }
  const outcome = panel.reduceCheckoutResponse({ snapshot }, { status: 409, payload: { success: false, error: { code: 'PURCHASE_NOTICE_CHANGED', message: '바뀜' }, details, cartTexts } })
  // 'retryable'(같은 키·같은 본문으로 다시 보냄)이 아니다 — 새 글을 받아 다시 체크하게 한다
  assert.equal(outcome.kind, 'noticeChanged')
  assert.equal(outcome.parseFailed, false)
  assert.equal(outcome.noticeCopy.consent.noticeSha256, 'b'.repeat(64))
  assert.equal(outcome.noticeCopy.consent.downloadHoldDays, 30)
  assert.equal(outcome.noticeCopy.consent.downloadAfterDays, 7)
  // 껍데기: retryable 일 때만 스냅숏을 남기고 그 밖의 응답에서는 모두 버린다 → 다음 결제는 새 키로 나간다
  const shell = SOURCES.cartView
  const submit = shell.slice(shell.indexOf('const submitCheckout = async'), shell.indexOf('const pay = () =>'))
  assert.ok(submit.indexOf("if (outcome.kind === 'retryable') {\n      setSnapshot(body)") >= 0)
  assert.ok(submit.indexOf('setSnapshot(null)\n\n    switch (outcome.kind)') > submit.indexOf("outcome.kind === 'retryable'"))
})
