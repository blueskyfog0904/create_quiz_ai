import assert from 'node:assert/strict'
import test from 'node:test'
import { existsSync, readFileSync } from 'node:fs'
import { NextResponse, createFakeAdmin, load } from './helpers/market-images-harness.mjs'
import { memberNotificationRules as rules, memberNotificationsServer, seedMemberNotificationTexts } from './helpers/member-notifications-harness.mjs'

// 28번 계획(docs/plan-bundle28-download-period.md) 11절 '기한 하루 전 알림'의 계약·단위 시험.
// DB 동작(고르기·잡기·풀기·스크립트·down)은 리허설 supabase/scripts/bundle28_rehearsal/e_reminder.sql 이 본다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const MIGRATION = read('supabase/migrations/20261228101000_market_download_reminder.sql')
const DOWN = read('supabase/rollback/20261228101000_market_download_reminder_down.sql')
const CRON = read('supabase/migrations/20261228110000_market_download_reminder_cron.sql')
const CRON_DOWN = read('supabase/rollback/20261228110000_market_download_reminder_cron_down.sql')
const BUNDLE16 = read('supabase/migrations/20261218100000_bundle16_member_notifications.sql')
const PERIODS_ON = read('supabase/scripts/20261228_bundle28_periods_on.sql')
const PERIODS_OFF = read('supabase/scripts/20261228_bundle28_periods_off.sql')
const SERVER_SOURCE = read('src/lib/market-download-reminders-server.ts')
const ROUTE_PATH = 'src/app/api/cron/market/download-reminders/route.ts'
const ROUTE_SOURCE = read(ROUTE_PATH)
const KINDS = ['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring']
// 32번(연간 회원권)이 28번 두 종류 뒤에 더한 세 종류 — 32번 재정의(M2)가 가지며 tests/market-pass-notification-kinds.test.mjs 가 대조한다
const PASS_KINDS = ['marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected']
const withoutPassKinds = (list) => list.filter((kind) => !PASS_KINDS.includes(kind))
const JOB = 'market-download-reminder-daily'

const fnText = (source, name) => {
  const match = source.match(new RegExp(`CREATE OR REPLACE FUNCTION public\\.${name}\\([\\s\\S]*?\\$fn_${name}\\$;`))
  assert.ok(match, name)
  return match[0]
}
const sqlArrayItems = (text) => [...text.matchAll(/'([^']+)'/g)].map((match) => match[1])
const pinned = (source, start) => {
  const from = source.indexOf(start)
  assert.ok(from >= 0, start)
  return Object.fromEntries([...source.slice(from, source.indexOf('];', from)).matchAll(/ARRAY\['([^']+)', '([0-9a-f]{32})'\]/g)].map((m) => [m[1], m[2]]))
}
// 시행 스크립트의 알림 글(데이터)
const scriptKinds = () => JSON.parse(PERIODS_ON.match(/c_kinds constant jsonb := \$kinds\$([\s\S]*?)\$kinds\$;/)[1])
const textsWithReminders = () => {
  const texts = seedMemberNotificationTexts()
  return { ...texts, kinds: { ...texts.kinds, ...scriptKinds() } }
}

// ─── 알림 종류(코드 = DB 함수) ──────────────────────────────────────────────────────────────────────────
test('알림 종류: 끝의 두 종류가 다운로드 기한 알림이고 값에 없어도 된다(끌 수 있음, 자료 보관함으로 연결)', () => {
  assert.deepEqual(withoutPassKinds(rules.MEMBER_NOTIFICATION_KIND_KEYS).slice(-2), KINDS)
  assert.deepEqual(withoutPassKinds(rules.MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS), KINDS)
  for (const kind of KINDS) {
    const spec = rules.MEMBER_NOTIFICATION_KINDS[kind]
    assert.equal(spec.canDisable, true, kind)
    assert.equal(spec.type, 'info', kind)
    assert.equal(spec.link, '/library', kind)
    assert.deepEqual([...spec.placeholders], ['{기한}', '{건수}'], kind)
    assert.deepEqual([...spec.required], [], kind)
    assert.ok(!spec.titleOnly, kind)
  }
  assert.ok(existsSync(new URL('../src/app/(solvook)/library/page.tsx', import.meta.url)), '연결 화면 /library')
  for (const token of ['{기한}', '{건수}']) assert.ok(rules.MEMBER_NOTIFICATION_PLACEHOLDERS.includes(token), token)
})

test('DB 검사 함수(28번 재정의)의 종류 목록·순서 = 코드, 16번 정의에서 [28번] 표시한 세 곳만 다르다', () => {
  const next = fnText(MIGRATION, 'member_notification_texts_problem')
  const base = fnText(BUNDLE16, 'member_notification_texts_problem')
  assert.deepEqual(sqlArrayItems(next.match(/v_kinds text\[\] := ARRAY\[([\s\S]*?)\];/)[1]), withoutPassKinds(rules.MEMBER_NOTIFICATION_KIND_KEYS))
  assert.deepEqual(sqlArrayItems(next.match(/v_optional text\[\] := ARRAY\[([\s\S]*?)\];/)[1]), withoutPassKinds(rules.MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS))
  // 16번 파일(이미 적용된 마이그레이션 — 고치지 않는다)의 목록은 값에 꼭 있어야 하는 종류와 같다
  assert.deepEqual(sqlArrayItems(base.match(/v_kinds text\[\] := ARRAY\[([\s\S]*?)\];/)[1]),
    withoutPassKinds(rules.MEMBER_NOTIFICATION_KIND_KEYS).filter((kind) => !KINDS.includes(kind)))
  // 28번 표시를 되돌리면 16번 정의와 글자 그대로 같다(다른 검사는 하나도 바뀌지 않았다)
  const reverted = next
    .replace(". [28번] 끝의 두 종류를 더했다.", '')
    .replace(", 'marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];\n  -- [28번] 값에 없어도 되는 종류(MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 와 같은 목록). 없으면 보내지 않는다. 있으면 다른 종류와 같은 검사를 받는다.\n  v_optional text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'];", '];')
    .replace("  -- [28번] 모르는 키가 없고, 값에 없어도 되는 종류 말고는 모두 있어야 한다\n", '')
    .replace("     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_value -> 'kinds') k WHERE NOT k = ANY (v_kinds))\n     OR EXISTS (SELECT 1 FROM unnest(v_kinds) k WHERE NOT k = ANY (v_optional) AND NOT (p_value -> 'kinds') ? k) THEN",
      "     OR ARRAY(SELECT k FROM jsonb_object_keys(p_value -> 'kinds') k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_kinds) k ORDER BY k) THEN")
    .replace("    CONTINUE WHEN v_kind = ANY (v_optional) AND NOT (p_value -> 'kinds') ? v_kind;\n", '')
  assert.equal(reverted, base)
  // down 은 16번 정의를 글자 그대로 되돌린다
  assert.equal(fnText(DOWN, 'member_notification_texts_problem'), base)
})

test('구조 검사: 두 종류는 없어도·하나만 있어도·둘 다 있어도 통과, 있으면 다른 종류와 같은 검사', () => {
  const seed = seedMemberNotificationTexts()
  const item = { enabled: true, title: '제목', message: '{기한}까지 {건수}건' }
  assert.equal(rules.memberNotificationTextsProblem(seed), null, '지금 운영 값 꼴(12종)')
  assert.equal(rules.memberNotificationTextsProblem({ ...seed, kinds: { ...seed.kinds, marketDownloadAfterExpiring: item } }), null)
  const both = { ...seed, kinds: { ...seed.kinds, marketDownloadHoldExpiring: item, marketDownloadAfterExpiring: item } }
  assert.equal(rules.memberNotificationTextsProblem(both), null)
  assert.equal(rules.validateMemberNotificationTextsInput(both), null)
  assert.equal(rules.memberNotificationTextsProblem({ ...seed, kinds: { ...seed.kinds, marketDownloadHoldExpiring: { enabled: true, title: '제목' } } }), 'kinds.marketDownloadHoldExpiring')
  assert.equal(rules.memberNotificationTextsProblem({ ...seed, kinds: { ...seed.kinds, marketDownloadHoldExpiring: { ...item, title: ' ' } } }), 'kinds.marketDownloadHoldExpiring.title')
  assert.equal(rules.memberNotificationTextsProblem({ ...seed, kinds: { ...seed.kinds, marketDownloadHoldExpiring: { ...item, enabled: 'yes' } } }), 'kinds.marketDownloadHoldExpiring.enabled')
  assert.equal(rules.memberNotificationTextsProblem({ ...seed, kinds: { ...seed.kinds, unknownKind: item } }), 'kinds')
  // 허용 밖 자리표시는 저장 전 검사가 막는다
  assert.equal(rules.validateMemberNotificationTextsInput({ ...both, kinds: { ...both.kinds, marketDownloadHoldExpiring: { ...item, message: '{자료명}' } } }),
    'kinds.marketDownloadHoldExpiring.message')
  assert.equal(rules.validateMemberNotificationTextsInput({ ...both, kinds: { ...both.kinds, chargeCompleted: { ...both.kinds.chargeCompleted, message: '{기한}' } } }),
    'kinds.chargeCompleted.message')
  // 저장할 때 다듬기: 없는 종류를 더하지 않고, 있는 종류는 그대로 둔다
  assert.deepEqual(Object.keys(rules.normalizeMemberNotificationTexts(seed).kinds), Object.keys(seed.kinds))
  assert.deepEqual(rules.normalizeMemberNotificationTexts(both).kinds.marketDownloadAfterExpiring, item)
  assert.deepEqual(rules.memberNotificationKindsIn(seed), withoutPassKinds(rules.MEMBER_NOTIFICATION_KIND_KEYS).filter((kind) => !KINDS.includes(kind)))
  assert.deepEqual(rules.memberNotificationKindsIn(both), withoutPassKinds(rules.MEMBER_NOTIFICATION_KIND_KEYS))
})

test('문구가 없으면 보내지 않는다: 값에 없는 종류는 꺼진 것과 같고, 꺼 두면 보내지 않는다', async () => {
  const seed = seedMemberNotificationTexts()
  for (const kind of KINDS) {
    assert.equal(rules.isMemberNotificationEnabled(kind, seed), false, kind)
    assert.equal(rules.renderMemberNotification(kind, seed, { values: { '{기한}': '12월 8일(한국 시간)', '{건수}': 1 } }), null, kind)
  }
  const server = memberNotificationsServer({ texts: seed })
  assert.deepEqual(await server.sendMemberNotification({ kind: KINDS[0], userId: 'u', values: {} }), { sent: false, reason: 'disabled' })
  const on = textsWithReminders()
  for (const kind of KINDS) assert.equal(rules.isMemberNotificationEnabled(kind, on), true, kind)
  const off = { ...on, kinds: { ...on.kinds, marketDownloadHoldExpiring: { ...on.kinds.marketDownloadHoldExpiring, enabled: false } } }
  assert.equal(rules.isMemberNotificationEnabled('marketDownloadHoldExpiring', off), false)
  assert.equal(rules.isMemberNotificationEnabled('marketDownloadAfterExpiring', off), true)
})

// ─── 시행·끄기 스크립트의 알림 블록(글·며칠 전 값은 스크립트의 데이터) ─────────────────────────────────────────────
test('시행 스크립트의 알림 글 초안이 코드 규칙을 통과하고, 받기 전 글에는 환불도 받을 수 없다는 뜻이 들어 있다', () => {
  const kinds = scriptKinds()
  assert.deepEqual(Object.keys(kinds), KINDS)
  const texts = textsWithReminders()
  assert.equal(rules.memberNotificationTextsProblem(texts), null)
  assert.equal(rules.validateMemberNotificationTextsInput(texts), null)
  const values = { '{기한}': '12월 8일(한국 시간)', '{건수}': 2 }
  const hold = rules.renderMemberNotification('marketDownloadHoldExpiring', texts, { values })
  const after = rules.renderMemberNotification('marketDownloadAfterExpiring', texts, { values })
  assert.equal(hold.link, '/library')
  assert.match(hold.message, /2건을 12월 8일\(한국 시간\)까지 받지 않으면 그 뒤에는 받을 수 없어요\./)
  assert.match(hold.message, /환불도 받을 수 없/)
  assert.match(after.message, /남아 있는 구매가 2건 있어요\. 12월 8일\(한국 시간\)까지만 받을 수 있/)
  assert.notEqual(hold.title, after.title)
  for (const kind of KINDS) {
    assert.equal(kinds[kind].enabled, true, kind)
    assert.ok(kinds[kind].message.includes('{기한}') && kinds[kind].message.includes('{건수}'), kind)
    // 며칠·몇 일 같은 숫자를 글에 직접 적지 않는다(값을 바꾸면 틀려진다) — '내일'도 쓰지 않는다(늦게 돈 실행은 마지막 날에 보낸다)
    assert.doesNotMatch(kinds[kind].title + kinds[kind].message, /[0-9]|내일|하루/, kind)
  }
  // 값이 빠지면 그리지 않는다(보내지 않는다)
  assert.equal(rules.renderMemberNotification('marketDownloadHoldExpiring', texts, { values: { '{기한}': '12월 8일(한국 시간)' } }), null)
})

test('시행 스크립트: 같은 거래의 두 번째 블록이 며칠 전 값·알림 글을 넣고, 예약 실행이 없으면 멈춘다', () => {
  const first = PERIODS_ON.indexOf('DO $bundle28_periods_on$')
  const block = PERIODS_ON.indexOf('DO $bundle28_reminder_on$')
  assert.ok(first >= 0 && block > PERIODS_ON.indexOf('$bundle28_periods_on$;') && block < PERIODS_ON.indexOf('\nCOMMIT;'), '기간 블록 뒤·COMMIT 앞(같은 거래)')
  assert.equal(PERIODS_ON.split('\nCOMMIT;').length, 2)
  const body = PERIODS_ON.slice(block, PERIODS_ON.indexOf('$bundle28_reminder_on$;'))
  assert.match(body, /c_reminder_days_before constant integer := 1;/)
  assert.match(body, new RegExp(`c_cron_job constant text := '${JOB}';`))
  assert.match(body, /IF NOT EXISTS \(SELECT 1 FROM cron\.job j WHERE j\.jobname = c_cron_job AND j\.active\) THEN\s+RAISE EXCEPTION/)
  assert.match(body, /market_purchase_download_hold_days\(\) IS NULL OR public\.market_purchase_download_after_days\(\) IS NULL THEN\s+RAISE EXCEPTION/)
  assert.match(body, /VALUES \('market_download_reminder', jsonb_build_object\('daysBefore', c_reminder_days_before\)/)
  assert.match(body, /jsonb_set\(jsonb_set\(v_texts, '\{kinds\}', \(v_texts -> 'kinds'\) \|\| c_kinds\), '\{revision\}', to_jsonb\(v_revision \+ 1\)\)/)
  assert.match(body, /public\.member_notification_texts_problem\(v_texts_new\) IS NOT NULL THEN\s+RAISE EXCEPTION/)
  assert.match(body, /'member_notification_texts_update'/)
  // 며칠 전 값은 이 상수 한 곳뿐이다(코드·마이그레이션에 숫자가 없다)
  assert.doesNotMatch(MIGRATION, /daysBefore'?\s*[,:=]\s*[0-9]/)
  assert.doesNotMatch(SERVER_SOURCE + ROUTE_SOURCE, /daysBefore|days_before/)
})

test('끄기 스크립트: 같은 거래에서 며칠 전 값과 알림 글 두 종류를 지운다(끈 뒤에는 보내지 않는다)', () => {
  const block = PERIODS_OFF.indexOf('DO $bundle28_reminder_off$')
  assert.ok(block > PERIODS_OFF.indexOf('$bundle28_periods_off$;') && block < PERIODS_OFF.indexOf('\nCOMMIT;'))
  const body = PERIODS_OFF.slice(block, PERIODS_OFF.indexOf('$bundle28_reminder_off$;'))
  assert.match(body, /c_kind_keys constant text\[\] := ARRAY\['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring'\];/)
  assert.match(body, /DELETE FROM public\.system_settings WHERE key = 'market_download_reminder';/)
  assert.match(body, /\(v_texts -> 'kinds'\) - c_kind_keys\)/)
  assert.match(body, /IF EXISTS \(SELECT 1 FROM public\.market_download_reminder_candidates\(c_kind_keys, 1, '\{\}'\)\) THEN\s+RAISE EXCEPTION 'VERIFY: reminder candidates must be empty after off'/)
  // 지운 글은 작업 기록에 남긴다
  assert.match(body, /'before', f\.value, 'after', NULL/)
})

// ─── 마이그레이션·되돌리기·예약 실행 ───────────────────────────────────────────────────────────────────────
test('알림 틀 마이그레이션: 열 하나·함수 4개·권한, 지문이 VERIFY·down·스크립트에서 같다', () => {
  assert.match(MIGRATION, /ADD COLUMN IF NOT EXISTS download_reminded_expires_at timestamptz;/)
  assert.doesNotMatch(MIGRATION.replace(/--[^\n]*/g, ''), /DEFAULT|NOT NULL,/)
  const verify = pinned(MIGRATION, '  v_md5 text[][] := ARRAY[')
  assert.deepEqual(Object.keys(verify), [
    'public.member_notification_texts_problem(jsonb)', 'public.market_download_reminder_days_before()',
    'public.market_download_reminder_candidates(text[],integer,uuid[])', 'public.claim_market_download_reminders(uuid[],text,timestamp with time zone)',
    'public.release_market_download_reminders(uuid[],timestamp with time zone)',
  ])
  const problem = verify['public.member_notification_texts_problem(jsonb)']
  // 사전 점검: 바탕 값(16번 운영 값)이나 이 파일의 새 값만 받는다
  assert.ok(MIGRATION.includes(`ARRAY['public.member_notification_texts_problem(jsonb)', 'a4da56aadb20f668d99e5bf3121ad0e1', '${problem}']`))
  assert.ok(DOWN.includes(`<> '${problem}' THEN`), 'down 사전 검사는 28번 값일 때만')
  assert.match(DOWN, /<> 'a4da56aadb20f668d99e5bf3121ad0e1' THEN\s+RAISE EXCEPTION 'DOWN VERIFY/)
  for (const [script, start] of [[PERIODS_ON, 'DO $bundle28_reminder_on$'], [PERIODS_OFF, 'DO $bundle28_reminder_off$']]) {
    const listed = pinned(script.slice(script.indexOf(start)), '  c_functions constant text[][] := ARRAY[')
    for (const [sig, md5] of Object.entries(listed)) {
      if (sig.startsWith('public.record_admin_audit')) continue
      assert.equal(md5, verify[sig], sig)
    }
  }
  assert.equal(Object.keys(pinned(PERIODS_ON.slice(PERIODS_ON.indexOf('DO $bundle28_reminder_on$')), '  c_functions constant text[][] := ARRAY[')).length, 6)
  // 권한: 고르기·잡기·풀기만 service_role, 나머지는 아무에게도
  const grants = [...MIGRATION.matchAll(/^GRANT EXECUTE ON FUNCTION public\.([a-z_]+)\(/gm)].map((m) => m[1])
  assert.deepEqual(grants, ['market_download_reminder_candidates', 'claim_market_download_reminders', 'release_market_download_reminders'])
  assert.equal([...MIGRATION.matchAll(/^REVOKE ALL ON FUNCTION public\.[a-z_]+\([^)]*\) FROM PUBLIC, anon, authenticated, service_role;/gm)].length, 4)
  for (const name of ['market_download_reminder_candidates', 'claim_market_download_reminders', 'release_market_download_reminders']) {
    assert.match(fnText(MIGRATION, name), /SECURITY DEFINER\n SET search_path TO 'public', 'pg_temp'/, name)
  }
  // 설정 값·알림 글·예약 실행은 이 파일에 없다(적용만으로는 아무것도 보내지 않는다)
  assert.doesNotMatch(MIGRATION.replace(/--[^\n]*/g, ''), /INSERT INTO|cron\.schedule/)
  // 본 마이그레이션의 가드 함수가 없으면 사전 점검이 준비한 글로 멈춘다(열만 남은 상태 = 본 down 뒤). VERIFY 는 없는 함수에 regprocedure 형 변환을 쓰지 않는다
  const precheck = MIGRATION.slice(MIGRATION.indexOf('DO $precheck_market_download_reminder$'), MIGRATION.indexOf('$precheck_market_download_reminder$;'))
  assert.match(precheck, /IF to_regprocedure\('public\.guard_market_purchase_orders_periods\(\)'\) IS NULL THEN\s+RAISE EXCEPTION 'PRECHECK: /)
  assert.doesNotMatch(MIGRATION.replace(/--[^\n]*/g, ''), /'::regprocedure/)
})

test('고르기 함수: 기한이 남았고 마지막 날이 오늘 + 며칠 전 값 이하, 아직 알리지 않은 기한, 완료·권리 있음·심사 중 아님, 넘겨받은 주문 빼기', () => {
  const candidates = fnText(MIGRATION, 'market_download_reminder_candidates')
  for (const line of [
    "o.status = 'completed'",
    'o.download_expires_at IS NOT NULL',
    'o.download_expires_at > now()',
    'o.download_expires_at <= public.market_refund_deadline(now(), public.market_download_reminder_days_before())',
    'o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at',
    "EXISTS (SELECT 1 FROM public.market_entitlements e WHERE e.source_order_id = o.id AND e.status = 'active')",
    "NOT EXISTS (SELECT 1 FROM public.market_refund_requests r WHERE r.order_id = o.id AND r.status = 'pending')",
    "CASE WHEN o.download_first_at IS NULL THEN 'marketDownloadHoldExpiring' ELSE 'marketDownloadAfterExpiring' END",
    "AND NOT o.id = ANY (COALESCE(p_skip_order_ids, '{}'))) c",
    'ORDER BY c.download_expires_at, c.user_id, c.kind, c.id',
  ]) assert.ok(candidates.includes(line), line)
  // 받은 뒤 주문의 '아직 받지 않은 파일' 판정은 SQL 에 없다 — 예약 실행 route 가 화면과 같은 TS 규칙으로 한 곳에서만 한다(계획 11-4)
  const code = MIGRATION.replace(/--[^\n]*/g, '')
  assert.doesNotMatch(code, /market_download_order_has_unreceived|market_bundle_refund_state|market_download_events/)
  assert.match(candidates, /WHERE c\.kind = ANY \(p_kinds\)\n   ORDER BY/)
  const refundCalc = read('supabase/migrations/20261228100000_market_download_period.sql')
  // 잡기: 한 문장 UPDATE, 고를 때 본 기한·종류가 그대로일 때만
  const claim = fnText(MIGRATION, 'claim_market_download_reminders')
  assert.match(claim, /SET download_reminded_expires_at = o\.download_expires_at\s+WHERE o\.id = ANY \(p_order_ids\)/)
  for (const line of ['o.download_expires_at = p_expires_at', 'o.download_expires_at > now()', 'o.download_reminded_expires_at IS DISTINCT FROM o.download_expires_at',
    "(o.download_first_at IS NULL) = (p_kind = 'marketDownloadHoldExpiring')", 'RETURNING o.id']) assert.ok(claim.includes(line), line)
  const release = fnText(MIGRATION, 'release_market_download_reminders')
  assert.match(release, /SET download_reminded_expires_at = NULL\s+WHERE o\.id = ANY \(p_order_ids\)\s+AND o\.download_reminded_expires_at = p_expires_at/)
  // 28번 가드 트리거는 알린 기한 열을 보지 않는다
  const guard = refundCalc.slice(refundCalc.indexOf('CREATE OR REPLACE FUNCTION public.guard_market_purchase_orders_periods()'), refundCalc.indexOf('$fn_guard_market_purchase_orders_periods$;'))
  assert.ok(guard.length > 0 && !guard.includes('download_reminded_expires_at'))
})

test('down: 알림 글·설정 행·예약 실행이 남아 있으면 멈추고, 함수만 지우며 열은 남긴다', () => {
  assert.match(DOWN, /\? 'marketDownloadHoldExpiring' OR \(v_value -> 'kinds'\) \? 'marketDownloadAfterExpiring' THEN\s+RAISE EXCEPTION 'DOWN PRECHECK/)
  assert.match(DOWN, /WHERE s\.key = 'market_download_reminder'\) THEN\s+RAISE EXCEPTION 'DOWN PRECHECK/)
  assert.match(DOWN, new RegExp(`j\\.jobname = '${JOB}'\\) THEN\\s+RAISE EXCEPTION 'DOWN PRECHECK`))
  assert.equal([...DOWN.matchAll(/^DROP FUNCTION IF EXISTS public\./gm)].length, 4)
  assert.doesNotMatch(DOWN.replace(/--[^\n]*/g, ''), /DROP COLUMN/)
})

test('예약 실행: route 주소·작업 이름·인증값이 선례와 같은 꼴이고, 한 번에 고르는 수는 예약 실행이 보낸다', () => {
  assert.ok(CRON.includes("|| '/api/cron/market/download-reminders'"))
  assert.ok(existsSync(new URL(`../${ROUTE_PATH}`, import.meta.url)))
  assert.match(CRON, new RegExp(`PERFORM cron\\.schedule\\(\\s+'${JOB}',\\s+'[0-9*/, -]+',`))
  // 실행 시각은 데이터다. 날짜가 바뀐 직후(한국 시간 0시대 = 15시대 UTC)의 실행이 꼭 들어 있다 — '하루 전' 하루가 온전히 남는다(계획 11-6)
  const [, minute, hours] = CRON.match(new RegExp(`'${JOB}',\\s+'([0-9]+) ([0-9,]+) \\* \\* \\*',`))
  assert.ok(Number(minute) < 60 && hours.split(',').includes('15'), `${minute} ${hours}`)
  assert.match(CRON, /WHERE name = 'payment_reconcile_origin'/)
  assert.match(CRON, /WHERE name = 'payment_reconcile_cron_secret'/)
  assert.match(CRON, /body := jsonb_build_object\('limit', [0-9]+\),/)
  assert.match(CRON, /to_regprocedure\('public\.market_download_reminder_candidates\(text\[\],integer,uuid\[\]\)'\) IS NULL/)
  assert.match(CRON_DOWN, new RegExp(`WHERE jobname = '${JOB}';`))
  assert.match(CRON_DOWN, /PERFORM cron\.unschedule\(v_job_id\);/)
  // route 에는 한 번에 고르는 수의 기본값이 없다
  assert.match(ROUTE_SOURCE, /limit: z\.number\(\)\.int\(\)\.min\(1\)\.max\(500\),/)
  assert.doesNotMatch(ROUTE_SOURCE, /limit[^\n]*\.optional\(\)|\.default\(/)
})

// ─── 보내기(서버 모듈) ───────────────────────────────────────────────────────────────────────────────
const periodView = load('src/lib/market-download-period-view.ts', { '@/lib/market-purchase-policy': load('src/lib/market-purchase-policy.ts') })
// 받은 뒤 판정에 쓰는 화면 목록·권리·route 확인은 가짜(market-items-server). orders: 주문 id → { user, item, files, entitlements, received, rejected }
// 기본값(orders 없음): 받은 뒤 주문마다 받지 않은 파일 하나가 있다(판정을 거치되 보내는 쪽).
function loadReminders({ texts = textsWithReminders(), candidates = [], claim, insert, orders = null } = {}) {
  const calls = []
  const rounds = Array.isArray(candidates[0]) ? [...candidates] : [candidates]
  const notifications = memberNotificationsServer({ texts, insert })
  const rpc = async (name, args) => {
    calls.push({ name, args })
    if (name === 'market_download_reminder_candidates') return { data: rounds.shift() ?? [], error: null }
    if (name === 'claim_market_download_reminders') return { data: claim ? claim(args) : args.p_order_ids, error: null }
    return { data: 1, error: null }
  }
  const orderOf = (id) => orders?.[id] ?? { user: 'U', item: `item-${id}`, files: [F(`f-${id}`, 'S', 'answer', 'pdf', `item-${id}`)], entitlements: [ent(id, 'item', {}, `item-${id}`)] }
  // 그 회원의 그 상품 주문 전부(화면 목록·권리를 만드는 실제 함수와 같은 범위)
  const ordersOf = (user, item) => (orders ? Object.values(orders) : [orderOf(item.slice('item-'.length))]).filter((order) => order.user === user && order.item === item)
  const { client } = createFakeAdmin(({ table, ops }) => {
    const inIds = ops.find(([name]) => name === 'in')?.[2] ?? []
    if (table === 'market_purchase_orders') {
      return { data: inIds.map((id) => ({ id, user_id: orderOf(id).user, item_id: orderOf(id).item, workspace_subject: 'korean' })), error: null }
    }
    if (table === 'market_download_events') {
      const user = ops.find(([name, column]) => name === 'eq' && column === 'user_id')[2]
      const received = Object.values(orders ?? {}).filter((order) => order.user === user).flatMap((order) => order.received ?? [])
      // 받은 기록은 받은 횟수만큼 줄이 있다. range 와 한 번에 돌려주는 줄 수 한도(PostgREST max_rows 1000)를 흉내 낸다
      const rows = received.filter((id) => inIds.includes(id)).map((id) => ({ subproduct_file_id: id }))
      const range = ops.find(([name]) => name === 'range')
      return { data: (range ? rows.slice(range[1], range[2] + 1) : rows).slice(0, 1000), error: null }
    }
    throw new Error(`unexpected table ${table}`)
  }, { rpc: (name, args) => rpc(name, args) })
  const items = {
    listMarketSubproductDownloadFilesForUser: async (user, item) => ordersOf(user, item).flatMap((order) => order.files)
      .filter((file, index, all) => all.findIndex((other) => other.id === file.id) === index),
    listMarketV2EntitlementsForItem: async (user, item) => ordersOf(user, item).flatMap((order) => order.entitlements),
    // 다운로드 route 가 거절하는 파일(rejected)이면 null
    getActiveMarketSubproductFileForDownload: async (itemId, fileId) => (
      Object.values(orders ?? {}).some((order) => (order.rejected ?? []).includes(fileId)) ? null : { id: fileId, item_id: itemId }),
  }
  const reminders = load('src/lib/market-download-reminders-server.ts', {
    'server-only': {},
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/member-notifications': rules,
    '@/lib/member-notifications-server': notifications,
    '@/lib/market-download-period-view': periodView,
    '@/lib/market-items-server': items,
    '@/lib/workspace-subject': load('src/lib/workspace-subject.ts'),
    '@/lib/read-all-query-rows': load('src/lib/read-all-query-rows.ts'),
  })
  return { reminders, calls, notifications }
}
// 화면 목록의 파일 한 줄(MarketSubproductDownloadFile 꼴)과 권리 한 줄
function F(id, subproductId, categorySlug, fileTypeCode, itemId = 'I', extra = {}) {
  return { id, itemId, subproductId, categorySlug, subproductTitle: '자료', fileTypeCode, fileTypeLabel: fileTypeCode, originalFileName: `${id}.${fileTypeCode}`,
    downloadUrl: `/api/market/items/${itemId}/download?fileId=${id}`, pendingRefundBlocked: false, downloadExpired: false, ...extra }
}
function ent(orderId, scope, target = {}, itemId = 'I', status = 'active') {
  return { id: `e-${orderId}-${scope}-${target.subproduct_id ?? target.file_id ?? ''}`, item_id: itemId, scope, subproduct_id: target.subproduct_id ?? null,
    file_id: target.file_id ?? null, source_order_id: orderId, status }
}
const E1 = '2026-12-08T15:00:00+00:00' // 12월 8일 24:00(한국 시간)
const E2 = '2026-12-09T15:00:00+00:00'
const row = (order_id, user_id, kind, expires_at) => ({ order_id, user_id, kind, expires_at })
const far = () => Date.now() + 60_000

test('보내기: 한 회원의 같은 종류·같은 기한 주문은 알림 하나로 묶고, 잡은 주문에만 보낸다', async () => {
  const rows = []
  const { reminders, calls, notifications } = loadReminders({
    candidates: [row('o1', 'U', KINDS[0], E1), row('o2', 'U', KINDS[0], E1), row('o3', 'U', KINDS[1], E1), row('o4', 'A', KINDS[0], E2)],
    insert: async (inserted) => { rows.push(inserted); return { error: null } },
  })
  const result = await reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() })
  assert.deepEqual(result, { status: 'done', rounds: 1, notified: 3, orders: 4, failed: 0 })
  assert.deepEqual(calls[0], { name: 'market_download_reminder_candidates', args: { p_kinds: KINDS, p_limit: 50, p_skip_order_ids: [] } })
  assert.deepEqual(calls.filter((call) => call.name === 'claim_market_download_reminders').map((call) => call.args), [
    { p_order_ids: ['o1', 'o2'], p_kind: KINDS[0], p_expires_at: E1 },
    { p_order_ids: ['o3'], p_kind: KINDS[1], p_expires_at: E1 },
    { p_order_ids: ['o4'], p_kind: KINDS[0], p_expires_at: E2 },
  ])
  assert.deepEqual(notifications.sent.map((request) => [request.kind, request.userId, request.values]), [
    [KINDS[0], 'U', { '{기한}': '12월 8일(한국 시간)', '{건수}': 2 }],
    [KINDS[1], 'U', { '{기한}': '12월 8일(한국 시간)', '{건수}': 1 }],
    [KINDS[0], 'A', { '{기한}': '12월 9일(한국 시간)', '{건수}': 1 }],
  ])
  assert.equal(rows.length, 3)
  assert.ok(rows.every((inserted) => inserted.link === '/library' && inserted.type === 'info' && !/[{}]/.test(inserted.title + inserted.message)))
  assert.match(rows[0].message, /2건을 12월 8일\(한국 시간\)까지/)
  assert.equal(calls.filter((call) => call.name === 'release_market_download_reminders').length, 0)
})

test('보내기: 고른 뒤 기한이 바뀌었거나 다른 실행이 먼저 잡은 주문에는 보내지 않고, 일부만 잡히면 그 건수로 보낸다', async () => {
  const { reminders, notifications } = loadReminders({
    candidates: [row('o1', 'U', KINDS[0], E1), row('o2', 'U', KINDS[0], E1), row('o3', 'A', KINDS[0], E1)],
    claim: (args) => (args.p_order_ids.includes('o3') ? [] : ['o2']),
  })
  const result = await reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() })
  assert.deepEqual(result, { status: 'done', rounds: 1, notified: 1, orders: 1, failed: 0 })
  assert.deepEqual(notifications.sent.map((request) => [request.userId, request.values['{건수}']]), [['U', 1]])
})

test('보내기: 문구가 없거나(시행 전·끄기 뒤) 둘 다 꺼져 있으면 고르지도 잡지도 않는다. 한 종류만 켜져 있으면 그 종류만 고른다', async () => {
  const none = loadReminders({ texts: null })
  assert.equal((await none.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() })).status, 'texts_unavailable')
  assert.equal(none.calls.length, 0)
  const before = loadReminders({ texts: seedMemberNotificationTexts(), candidates: [row('o1', 'U', KINDS[0], E1)] })
  assert.deepEqual(await before.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() }), { status: 'idle', rounds: 0, notified: 0, orders: 0, failed: 0 })
  assert.equal(before.calls.length, 0)
  assert.equal(before.notifications.sent.length, 0)
  const on = textsWithReminders()
  const oneOff = { ...on, kinds: { ...on.kinds, marketDownloadHoldExpiring: { ...on.kinds.marketDownloadHoldExpiring, enabled: false } } }
  const half = loadReminders({ texts: oneOff, candidates: [] })
  await half.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() })
  assert.deepEqual(half.calls[0].args.p_kinds, [KINDS[1]])
})

test('보내기: 알림을 넣지 못하면 잡은 주문을 풀고 이번 실행은 거기서 끝낸다(다음 실행이 다시 고른다)', async () => {
  let n = 0
  const { reminders, calls } = loadReminders({
    candidates: [[row('o1', 'U', KINDS[0], E1), row('o2', 'A', KINDS[0], E1)], [row('o9', 'B', KINDS[0], E1)]],
    insert: async () => ({ error: (n += 1) === 1 ? { code: 'X' } : null }),
  })
  const result = await reminders.sendMarketDownloadReminders({ limit: 2, deadlineAt: far() })
  assert.deepEqual(result, { status: 'partial', rounds: 1, notified: 0, orders: 0, failed: 1 })
  assert.deepEqual(calls.filter((call) => call.name === 'release_market_download_reminders').map((call) => call.args), [{ p_order_ids: ['o1'], p_expires_at: E1 }])
  // 글을 채우지 못한 경우(허용 밖 자리표시가 DB 에 들어간 경우)도 같다
  const on = textsWithReminders()
  const broken = { ...on, kinds: { ...on.kinds, marketDownloadHoldExpiring: { ...on.kinds.marketDownloadHoldExpiring, message: '{자료명}' } } }
  const bad = loadReminders({ texts: broken, candidates: [row('o1', 'U', KINDS[0], E1)] })
  assert.deepEqual(await bad.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() }), { status: 'partial', rounds: 1, notified: 0, orders: 0, failed: 1 })
  assert.equal(bad.calls.filter((call) => call.name === 'release_market_download_reminders').length, 1)
})

test('보내기: 상한까지 찬 줄의 마지막 묶음은 다음 차례로 넘기고, 남은 주문이 없을 때까지 이어서 돈다(시간이 다 되면 멈춘다)', async () => {
  const { reminders, calls, notifications } = loadReminders({
    candidates: [
      [row('o1', 'U', KINDS[0], E1), row('o2', 'A', KINDS[0], E1), row('o3', 'A', KINDS[0], E1)],
      [row('o3', 'A', KINDS[0], E1), row('o4', 'A', KINDS[0], E1)],
    ],
    // 첫 차례에서 A 의 묶음(o2·o3)은 잘렸을 수 있어 넘긴다 → 둘째 차례에서 고르기 함수가 A 의 남은 주문을 준다(시험에서는 o3·o4)
  })
  const result = await reminders.sendMarketDownloadReminders({ limit: 3, deadlineAt: far() })
  assert.deepEqual(result, { status: 'done', rounds: 2, notified: 2, orders: 3, failed: 0 })
  assert.deepEqual(notifications.sent.map((request) => [request.userId, request.values['{건수}']]), [['U', 1], ['A', 2]])
  assert.equal(calls.filter((call) => call.name === 'market_download_reminder_candidates').length, 2)
  // 묶음이 하나뿐이면 상한까지 찼어도 그대로 보낸다(넘기면 끝나지 않는다)
  assert.equal(reminders.groupMarketDownloadReminderCandidates([row('o1', 'U', KINDS[0], E1), row('o2', 'U', KINDS[0], E1)], 2).length, 1)
  // 모르는 종류의 줄은 버린다
  assert.equal(reminders.groupMarketDownloadReminderCandidates([row('o1', 'U', 'chargeCompleted', E1)], 50).length, 0)
  // 시간이 이미 다 됐으면 고르지 않는다
  const late = loadReminders({ candidates: [row('o1', 'U', KINDS[0], E1)] })
  assert.deepEqual(await late.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: Date.now() - 1 }), { status: 'partial', rounds: 0, notified: 0, orders: 0, failed: 0 })
  assert.equal(late.calls.length, 0)
})

// ─── 받은 뒤 알림의 판정(계획 11-4 — 대표: "이미 파일을 다 받았다면 알림은 없어도 돼") ─────────────────────────────────────────
// 판정은 파일 단위이고 기준은 자료 보관함의 받기 버튼 목록이다. 같은 상품의 자료: 문제(PDF) P(p.pdf), 문제(HWP) H(h.hwp + 같은 PDF h.pdf), 해설 A(a.pdf).
const itemFiles = (tag, extra = {}) => ({
  p: F(`${tag}p`, 'P', 'question_pdf', 'pdf', 'I', extra.p), h: F(`${tag}h`, 'H', 'question_hwp', 'hwp', 'I', extra.h),
  hp: F(`${tag}hp`, 'H', 'question_hwp', 'PDF', 'I', extra.hp), a: F(`${tag}a`, 'A', 'answer', 'pdf', 'I', extra.a),
})

test('받은 뒤 판정(경우 표): 그 주문으로 지금 받을 수 있는 파일 가운데 회원이 한 번도 받지 않은 파일이 남았는가 — 화면이 숨기는 같은 PDF 는 세지 않는다', () => {
  const { reminders } = loadReminders()
  const left = (files, orderEntitlements, received = []) => reminders.listUnreceivedMarketReminderFiles({ files, orderEntitlements, receivedFileIds: new Set(received) })
    .map((file) => file.id)
  const { p, h, hp, a } = itemFiles('')
  const sub = (order, subproductId) => ent(order, 'subproduct', { subproduct_id: subproductId })
  const bundle = [ent('B', 'item')]
  // ① 파일 하나짜리 개별 자료를 받음 → 남은 것 없음(안 보냄)
  assert.deepEqual(left([a], [sub('O', 'A')], ['a']), [])
  // ② 파일 둘짜리 개별 자료(문제(HWP) — HWP + PDF)에서 PDF 만 받음 → HWP 가 남음(보냄). 문제(PDF)를 사지 않았으면 화면은 h.pdf 를 숨기지 않는다
  assert.deepEqual(left([h, hp], [sub('O', 'H')], ['hp']), ['h'])
  // ③ 둘 다 받음 → 안 보냄
  assert.deepEqual(left([h, hp], [sub('O', 'H')], ['h', 'hp']), [])
  // ④ 전체 패키지에서 자료 하나의 파일만 받음 → 보냄(화면이 숨기는 h.pdf 는 세지 않는다)
  assert.deepEqual(left([p, h, hp, a], bundle, ['a']), ['p', 'h'])
  // ⑤ 전체 패키지의 보이는 파일을 모두 받음(숨긴 같은 PDF h.pdf 는 받지 않음) → 안 보냄
  assert.deepEqual(left([p, h, hp, a], bundle, ['p', 'h', 'a']), [])
  //    숨긴 쪽(h.pdf)만 받고 보이는 p.pdf 는 받지 않았으면 보낸다(같은 내용이지만 화면에 받기 버튼이 남아 있다 — 기준은 화면)
  assert.deepEqual(left([p, h, hp, a], bundle, ['hp', 'h', 'a']), ['p'])
  // ⑥ 패키지 일부가 환불됨: 상품 전체 권리는 refunded, 남은 자료(P·A)만 이 주문의 자료 단위 권리 → 환불된 H 의 파일은 세지 않는다
  const refunded = [ent('B', 'item', {}, 'I', 'refunded'), sub('B', 'P'), sub('B', 'A')]
  assert.deepEqual(left([p, a], refunded, ['p', 'a']), [])
  assert.deepEqual(left([p, a], refunded, ['p']), ['a'])
  //    환불된 자료의 파일이 다른 주문 덕에 화면에 있어도 이 주문에서는 세지 않는다
  assert.deepEqual(left([p, h, hp, a], refunded, ['p', 'a']), [])
  // ⑦ 두 주문이 같은 파일을 덮음(개별 문제(HWP) 주문 O 와 패키지 B): 받지 않았으면 두 주문 모두에서 센다(애매하면 보냄)
  assert.deepEqual(left([p, h, hp, a], [sub('O', 'H')], ['p', 'a']), ['h'])
  assert.deepEqual(left([p, h, hp, a], bundle, ['p', 'a']), ['h'])
  // ⑧ 구성 기록 없는 패키지: 판정에 구성 기록을 쓰지 않는다 — 상품 전체 권리가 덮는 지금 파일로 본다(④·⑤와 같다).
  //    구매 뒤 자료가 더해지면 그 파일도 받을 수 있으므로 센다(보냄)
  const added = F('n', 'N', 'extra', 'pdf')
  assert.deepEqual(left([p, h, hp, a, added], bundle, ['p', 'h', 'a']), ['n'])
  // ⑨ 받을 수 없게 된 파일만 남음: 화면이 막은 파일(다운로드 기간 종료·환불 심사 중)은 세지 않는다(다운로드 route 가 거절하는 파일은 아래 서버 판정 시험)
  assert.deepEqual(left([F('x', 'A', 'answer', 'pdf', 'I', { downloadExpired: true }), F('y', 'A', 'answer', 'hwp', 'I', { pendingRefundBlocked: true })], bundle), [])
  // ⑩ 같은 파일을 다른 주문의 권리로 이미 받음 → 받은 것(받은 기록은 회원 단위 — 어느 주문의 권리로 받았는지 보지 않는다)
  assert.deepEqual(left([h, hp], [sub('O2', 'H')], ['h', 'hp']), [])
  // 문제(PDF) 쪽이 기간 종료로 막히면 화면은 h.pdf 를 남긴다 → 그 파일을 센다(받을 수 있는 쪽을 남기는 화면 규칙 그대로)
  const blockedP = itemFiles('', { p: { downloadExpired: true } }).p
  assert.deepEqual(left([blockedP, h, hp], [sub('O', 'H')], ['h']), ['hp'])
  // 화면과 같은 함수를 쓴다(판정을 두 곳에 두지 않는다)
  assert.match(SERVER_SOURCE, /return dedupeQuestionPdfFiles\(input\.files\)\.filter\(\(file\) => \(\n\s+!isMarketDownloadFileBlocked\(file\)/)
  assert.match(SERVER_SOURCE, /listMarketSubproductDownloadFilesForUser\(order\.user_id, order\.item_id, subject\)/)
  assert.match(SERVER_SOURCE, /if \(await getActiveMarketSubproductFileForDownload\(file\.itemId, file\.id, subject\)\) \{/)
})

test('받은 뒤 판정(서버): 화면 목록·이 주문의 살아 있는 권리·회원의 받은 기록으로 판정하고, 남은 파일을 다운로드 route 가 거절하면 보내지 않는다', async () => {
  const f1 = itemFiles('1'); const f2 = itemFiles('2'); const f3 = itemFiles('3'); const f4 = itemFiles('4'); const f5 = itemFiles('5'); const f6 = itemFiles('6')
  const { reminders } = loadReminders({ orders: {
    // ② 개별 문제(HWP)에서 PDF 만 받음 → 남음
    A: { user: 'U1', item: 'I1', files: [f1.h, f1.hp], entitlements: [ent('A', 'subproduct', { subproduct_id: 'H' })], received: ['1hp'] },
    // ⑤ 패키지의 보이는 파일을 모두 받음
    B: { user: 'U2', item: 'I2', files: [f2.p, f2.h, f2.hp, f2.a], entitlements: [ent('B', 'item')], received: ['2p', '2h', '2a'] },
    // ⑨ 남은 파일(3a)을 route 가 거절(상품 삭제·자료 비활성 등) → 남은 것 없음
    C: { user: 'U3', item: 'I3', files: [f3.a], entitlements: [ent('C', 'item')], received: [], rejected: ['3a'] },
    // ⑩ 같은 회원·상품의 다른 주문(E)으로 이미 받음 → D 에는 남은 것 없음
    D: { user: 'U4', item: 'I4', files: [f4.h, f4.hp], entitlements: [ent('D', 'subproduct', { subproduct_id: 'H' })], received: [] },
    E: { user: 'U4', item: 'I4', files: [], entitlements: [ent('E', 'file', { file_id: '4h' }), ent('E', 'file', { file_id: '4hp' })], received: ['4h', '4hp'] },
    // ⑦ 같은 회원·상품의 두 주문이 받지 않은 파일(5h)을 함께 덮음 → 둘 다 보냄
    G: { user: 'U5', item: 'I5', files: [f5.h], entitlements: [ent('G', 'subproduct', { subproduct_id: 'H' })], received: [] },
    K: { user: 'U5', item: 'I5', files: [f5.h], entitlements: [ent('K', 'item')], received: [] },
    // 같은 회원·상품이어도 다른 주문(N)만 덮는 파일은 M 에서 세지 않는다(M 은 자기 자료를 다 받음)
    M: { user: 'U6', item: 'I6', files: [f6.p], entitlements: [ent('M', 'subproduct', { subproduct_id: 'P' })], received: ['6p'] },
    N: { user: 'U6', item: 'I6', files: [f6.h], entitlements: [ent('N', 'subproduct', { subproduct_id: 'H' })], received: [] },
  } })
  assert.deepEqual(await reminders.filterMarketDownloadOrdersWithUnreceivedFiles(['K', 'A', 'B', 'C', 'D', 'G', 'M', 'N']), ['K', 'A', 'G', 'N'])
})

test('받은 뒤 판정(서버): 받은 기록이 한 번에 돌려주는 줄 수 한도를 넘어도 끝까지 읽는다(다 받은 주문을 받지 않은 것으로 보지 않는다)', async () => {
  const f7 = itemFiles('7'); const f8 = itemFiles('8')
  const { reminders } = loadReminders({ orders: {
    // PDF 를 1200번 받은 뒤 HWP 를 받음 → 다 받음(한도에서 잘리면 HWP 가 '받지 않음'으로 보인다)
    Z: { user: 'U7', item: 'I7', files: [f7.h, f7.hp], entitlements: [ent('Z', 'subproduct', { subproduct_id: 'H' })], received: [...Array(1200).fill('7hp'), '7h'] },
    // PDF 만 1200번 받음 → HWP 가 남음
    W: { user: 'U8', item: 'I8', files: [f8.h, f8.hp], entitlements: [ent('W', 'subproduct', { subproduct_id: 'H' })], received: Array(1200).fill('8hp') },
  } })
  assert.deepEqual(await reminders.filterMarketDownloadOrdersWithUnreceivedFiles(['Z', 'W']), ['W'])
})

test('보내기: 받은 뒤 주문은 다 받았으면 잡지도 보내지도 않고(알린 기한도 적지 않음), 그 주문을 다음 차례의 고르기에서 뺀다', async () => {
  const f1 = itemFiles('1'); const f2 = itemFiles('2'); const f3 = itemFiles('3')
  const { reminders, calls, notifications } = loadReminders({
    candidates: [
      [row('B', 'U2', KINDS[1], E1), row('C', 'U3', KINDS[1], E1), row('A', 'U1', KINDS[1], E1)],
      [row('A', 'U1', KINDS[1], E1)],
    ],
    orders: {
      A: { user: 'U1', item: 'I1', files: [f1.h, f1.hp], entitlements: [ent('A', 'subproduct', { subproduct_id: 'H' })], received: ['1hp'] },
      B: { user: 'U2', item: 'I2', files: [f2.a], entitlements: [ent('B', 'item')], received: ['2a'] },
      C: { user: 'U3', item: 'I3', files: [f3.a], entitlements: [ent('C', 'item')], received: [], rejected: ['3a'] },
    },
  })
  const result = await reminders.sendMarketDownloadReminders({ limit: 3, deadlineAt: far() })
  assert.deepEqual(result, { status: 'done', rounds: 2, notified: 1, orders: 1, failed: 0 })
  assert.deepEqual(calls.filter((call) => call.name === 'market_download_reminder_candidates').map((call) => call.args.p_skip_order_ids), [[], ['B', 'C']])
  assert.deepEqual(calls.filter((call) => call.name === 'claim_market_download_reminders').map((call) => call.args.p_order_ids), [['A']])
  assert.deepEqual(notifications.sent.map((request) => [request.kind, request.userId, request.values['{건수}']]), [[KINDS[1], 'U1', 1]])
  // 한 묶음 안에서 일부만 남았으면 남은 주문만 잡고 그 건수로 보낸다. 받기 전 알림에는 이 판정이 없다
  const mixed = loadReminders({
    candidates: [row('A', 'U', KINDS[1], E1), row('B', 'U', KINDS[1], E1), row('H1', 'U', KINDS[0], E1)],
    orders: {
      A: { user: 'U', item: 'I1', files: [f1.h], entitlements: [ent('A', 'item')], received: [] },
      B: { user: 'U', item: 'I2', files: [f2.a], entitlements: [ent('B', 'item')], received: ['2a'] },
    },
  })
  await mixed.reminders.sendMarketDownloadReminders({ limit: 50, deadlineAt: far() })
  assert.deepEqual(mixed.calls.filter((call) => call.name === 'claim_market_download_reminders').map((call) => [call.args.p_kind, call.args.p_order_ids]),
    [[KINDS[1], ['A']], [KINDS[0], ['H1']]])
  assert.deepEqual(mixed.notifications.sent.map((request) => [request.kind, request.values['{건수}']]), [[KINDS[1], 1], [KINDS[0], 1]])
})

test('보내기 모듈: 알림은 공용 함수로만 넣고, 회원 화면 문구·기간 숫자가 코드에 없다', () => {
  assert.match(SERVER_SOURCE, /sendMemberNotification\(\{/)
  assert.doesNotMatch(SERVER_SOURCE, /\.from\(['"`]notifications['"`]\)/)
  const code = SERVER_SOURCE.replace(/\/\/[^\n]*/g, '')
  assert.doesNotMatch(code, /받지 않으면|환불|끝나요|[0-9]+\s*일/)
  for (const line of code.split('\n').filter((text) => /console\./.test(text))) {
    assert.doesNotMatch(line, /group\.|claimed|userId|orderIds|user_id|order_id/, '회원·주문 id 를 로그에 싣지 않는다')
  }
})

// ─── route ───────────────────────────────────────────────────────────────────────────────────────
test('route: CRON_SECRET 이 맞을 때만 돌고, limit 이 없거나 모르는 키가 있으면 거절한다', async () => {
  const runs = []
  const route = load(ROUTE_PATH, {
    'next/server': { NextResponse },
    '@/lib/market-download-reminders-server': {
      sendMarketDownloadReminders: async (input) => { runs.push(input); return { status: 'done', rounds: 1, notified: 2, orders: 3, failed: 0 } },
    },
  })
  const request = (body, authorization) => new Request('http://localhost/api/cron/market/download-reminders', {
    method: 'POST', headers: { 'Content-Type': 'application/json', ...(authorization ? { Authorization: authorization } : {}) }, body: JSON.stringify(body),
  })
  const saved = process.env.CRON_SECRET
  try {
    delete process.env.CRON_SECRET
    assert.equal((await route.POST(request({ limit: 10 }, 'Bearer undefined'))).status, 403)
    process.env.CRON_SECRET = 'test-secret'
    assert.equal((await route.POST(request({ limit: 10 }))).status, 403)
    assert.equal((await route.POST(request({ limit: 10 }, 'Bearer wrong'))).status, 403)
    assert.equal(runs.length, 0)
    assert.equal((await route.POST(request({}, 'Bearer test-secret'))).status, 400)
    assert.equal((await route.POST(request({ limit: 0 }, 'Bearer test-secret'))).status, 400)
    assert.equal((await route.POST(request({ limit: 10, dryRun: true }, 'Bearer test-secret'))).status, 400)
    assert.equal(runs.length, 0)
    const before = Date.now()
    const response = await route.POST(request({ limit: 200 }, 'Bearer test-secret'))
    assert.equal(response.status, 200)
    assert.deepEqual(await response.json(), { success: true, data: { status: 'done', rounds: 1, notified: 2, orders: 3, failed: 0 } })
    assert.equal(runs[0].limit, 200)
    assert.ok(runs[0].deadlineAt > before && runs[0].deadlineAt < before + 55_000, '예약 실행의 대기 시간(55초) 안에 끝낸다')
  } finally {
    if (saved === undefined) delete process.env.CRON_SECRET
    else process.env.CRON_SECRET = saved
  }
})

// ─── 관리자 화면·타입·리허설 ────────────────────────────────────────────────────────────────────────────
test('관리자 알림 문구 화면: 값에 있는 종류만 나오고(시행 전에는 지금과 같다), 새 자리표시의 예시 값이 있다', () => {
  const admin = read('src/app/(admin)/admin/notifications/notifications-admin.tsx')
  assert.match(admin, /const item = draft\.kinds\[kind\]\n\s+\/\/[^\n]*\n\s+if \(!item\) return null/)
  assert.match(admin, /'\{기한\}': '[^']+',\n\s+'\{건수\}': [0-9]+,/)
  const types = read('src/types/supabase.ts')
  assert.equal(types.split('download_reminded_expires_at').length - 1, 3, 'Row·Insert·Update')
})

test('리허설: 알림 파일(E)은 생성기가 만들고 COMMIT 없이 ROLLBACK 으로 끝나며, 서비스 키 역할로 고르기·잡기·풀기를 본다', async () => {
  const generator = await import('../supabase/scripts/bundle28_rehearsal/generate.mjs')
  assert.equal(generator.REMINDER_FILE, 'e_reminder.sql')
  const files = generator.buildRehearsalFiles()
  const sql = read(`supabase/scripts/bundle28_rehearsal/${generator.REMINDER_FILE}`)
  assert.equal(sql, files[generator.REMINDER_FILE], '생성기로 다시 만든 값과 같다')
  assert.doesNotMatch(sql, /^\s*COMMIT\s*;/m)
  assert.ok(sql.trimEnd().endsWith('ROLLBACK;'))
  assert.equal(generator.reminderPinnedFunctions().length, 5)
  for (const tag of ['rh_e0', 'rh_e1', 'rh_e2', 'rh_leftover_reminder']) assert.ok(sql.includes(`DO $${tag}$`), tag)
  assert.ok(sql.split('SET LOCAL ROLE service_role;').length - 1 >= 4)
  // 원본을 그대로 싣는다(시간 제한 두 줄만 리허설 값)
  assert.ok(sql.includes(MIGRATION.replace(generator.TIMEOUT_LINES[0], generator.TIMEOUT_LINES[1])))
  assert.ok(sql.includes(PERIODS_ON.slice(PERIODS_ON.indexOf('DO $bundle28_reminder_on$'), PERIODS_ON.indexOf('$bundle28_reminder_on$;') + '$bundle28_reminder_on$;'.length)))
  assert.ok(sql.includes(PERIODS_OFF.slice(PERIODS_OFF.indexOf('DO $bundle28_reminder_off$'), PERIODS_OFF.indexOf('$bundle28_reminder_off$;') + '$bundle28_reminder_off$;'.length)))
})
