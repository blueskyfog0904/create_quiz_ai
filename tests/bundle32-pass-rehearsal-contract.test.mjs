import assert from 'node:assert/strict'
import test from 'node:test'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'

// 32번 묶음(연간 회원권) 리허설 생성기 계약(계획 docs/plan-bundle32-annual-pass.md 8판 13-4·14-3). 리허설 실행은 대표 승인 뒤 새벽(운영 BEGIN … ROLLBACK).
// 여기서는 생성 파일이 생성기 결과와 같고(--check), 사본이 원본과 다른 곳이 시간 제한 줄과 정한 구역뿐이며, 거래 머리·결과 RAISE(ROLLBACK 강제)·
// 문장마다 커밋하는 실행기 방어(guard)·잠금 순서·시험 계정 조건·외부 호출 없음·13-4 경우가 빠지지 않았는지 본다.
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const rehearsal = await import('../supabase/scripts/bundle32_rehearsal/generate.mjs')
const DIR = 'supabase/scripts/bundle32_rehearsal'
const NAMES = ['a_apply.sql', 'b_order.sql', 'c_chain.sql', 'd_download.sql', 'e_refund.sql', 'f_cancel.sql', 'g_health.sql',
  'h_withdrawal_reports.sql', 'i_reminders.sql', 'j_down.sql', 'k_permissions.sql']
const files = rehearsal.buildRehearsalFiles()
const authored = Object.fromEntries(NAMES.map((name) => [name, rehearsal.authoredOf(files[name])]))

test('생성 파일 11개가 생성기 결과와 같다(--check)', () => {
  execFileSync(process.execPath, [`${DIR}/generate.mjs`, '--check'], { cwd: new URL('..', import.meta.url) })
  assert.deepEqual(Object.keys(files), NAMES)
  assert.deepEqual(Object.keys(rehearsal.FILES), NAMES)
  for (const name of NAMES) assert.equal(files[name], read(`${DIR}/${name}`), name)
})

test('사본은 원본과 시간 제한 줄·정한 light 구역만 다르다(되돌려 원본과 같아지는지)', () => {
  for (const [key, path] of Object.entries(rehearsal.SOURCES)) {
    const source = read(path)
    assert.equal(source.split(rehearsal.TIMEOUT_BLOCKS[key]).length, 2, `${key} timeout block once`)
    for (const light of [false, true]) {
      if (light && !rehearsal.LIGHT_CUTS[key]) continue
      let restored = rehearsal.copyOf(key, { light })
      assert.equal(restored.split(rehearsal.REHEARSAL_TIMEOUT).length >= 2, true, `${key} rehearsal timeout`)
      assert.ok(!restored.includes('SET LOCAL transaction_timeout') && !restored.includes('SET LOCAL statement_timeout'), `${key}: 사본은 거래 시간 상한을 다시 걸지 않는다`)
      restored = restored.replace(rehearsal.REHEARSAL_TIMEOUT, rehearsal.TIMEOUT_BLOCKS[key])
      if (light) {
        for (const cut of rehearsal.LIGHT_CUTS[key]) {
          const marker = rehearsal.lightMarker(cut.label)
          assert.equal(restored.split(marker).length, 2, `${key} marker ${cut.label}`)
          restored = restored.replace(marker, rehearsal.cutSegment(source, cut, key))
        }
      }
      assert.equal(restored, source, `${key}${light ? ' light' : ''}`)
    }
  }
})

test('light 사본: M1 의 설정 잠금·정책·정책 VERIFY 없음, M4 의 profiles 잠금·FK 없음(h·j 만 전체 — 13-4)', () => {
  const m1 = rehearsal.copyOf('M1', { light: true })
  assert.ok(!m1.includes('LOCK TABLE public.system_settings') && !m1.includes('CREATE POLICY'))
  assert.ok(m1.includes('LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;') && m1.includes('LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;'))
  assert.ok(m1.includes("event_target_type = 'pass_file' AND asset_kind = 'subproduct_file'"))
  assert.ok(!rehearsal.copyOf('M2', { light: true }).includes("PRECHECK: M1 (20270102100000) not applied"))
  const m4 = rehearsal.copyOf('M4', { light: true })
  assert.ok(!m4.includes('LOCK TABLE public.profiles') && !m4.includes('REFERENCES public.profiles(id)'))
  assert.ok(m4.includes('market_download_events_pass_grant_id_fkey') && m4.includes('idx_market_download_events_pass_user_created'))
  const d1 = rehearsal.copyOf('D1', { light: true })
  assert.ok(!/LOCK TABLE public\.system_settings|DROP POLICY/.test(d1))
  assert.equal(rehearsal.policyDropSection(),
    'DROP POLICY system_settings_market_pass_policy_no_client_write ON public.system_settings;\nDROP POLICY system_settings_market_pass_content_no_client_write ON public.system_settings;\n')
  for (const name of NAMES.filter((n) => n !== 'a_apply.sql')) {
    assert.ok(!/CREATE POLICY|LOCK TABLE public\.system_settings/.test(files[name]), name)
  }
  for (const name of NAMES) {
    const full = files[name].includes('REFERENCES public.profiles(id) ON DELETE RESTRICT')
    assert.equal(full, ['h_withdrawal_reports.sql', 'j_down.sql'].includes(name), `${name}: profiles FK 사본은 h·j 만`)
  }
})

test('파일마다 거래 머리(lock 2초·transaction 2.5초)·COMMIT 없음·결과 RAISE 로 ROLLBACK 강제·잠금 순서', () => {
  for (const name of NAMES) {
    const sql = files[name]
    assert.match(sql, /^-- 32번 묶음 리허설: /, name)
    // 실행 창(M1·M4 머리말과 같은 문구 — 검토 안전 minor 2)
    assert.ok(sql.includes('탈퇴 처리·관리자 예외 환불이 진행 중이 아닐 때') && sql.includes('5분 정각(pg_cron */5 — 대사·점검)을 피해')
      && sql.includes('03:30~03:50 KST 를 피해') && sql.includes('권장 창 02:30~03:25 KST'), name)
    assert.ok(sql.includes("BEGIN;\nSET LOCAL lock_timeout = '2s';\nSET LOCAL transaction_timeout = '2500ms';\n"), name)
    assert.equal(sql.split('SET LOCAL transaction_timeout').length, 2, `${name} transaction_timeout once`)
    assert.ok(!/^\s*COMMIT\s*;/m.test(sql), name)
    // 마지막 블록이 결과를 실은 RAISE EXCEPTION — 실행기가 COMMIT 해도 거래는 오류로 끝난다
    const tail = sql.slice(sql.lastIndexOf('DO $rh_finish$'))
    assert.ok(tail.includes("RAISE EXCEPTION 'RH32_RESULT_ROLLBACK " + name), name)
    assert.ok(tail.trimEnd().endsWith('$rh_finish$;\nROLLBACK;'), name)
    assert.ok(tail.includes('IF v_ms > 2500 THEN'), name)
    assert.ok(tail.includes(`v_expected constant text := '${rehearsal.EXPECTED_LOCKS[name]}'`), name)
    assert.deepEqual(rehearsal.lockStatements(sql), rehearsal.LOCK_ORDER[name], name)
  }
  // j: 맨 앞(임시 표·도우미보다 먼저)에서 down 이 잡을 가장 센 잠금을 market_download_events → market_items → profiles 순서로
  const j = files['j_down.sql']
  assert.ok(j.slice(0, j.indexOf('CREATE TEMP TABLE _rh_ctx')).endsWith(
    "SET LOCAL transaction_timeout = '2500ms';\nLOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;\nLOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;\nLOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;\n"))
  assert.equal(rehearsal.EXPECTED_LOCKS['a_apply.sql'], 'market_download_events:AccessExclusiveLock, market_items:AccessExclusiveLock, system_settings:AccessExclusiveLock')
  assert.equal(rehearsal.EXPECTED_LOCKS['h_withdrawal_reports.sql'], 'market_download_events:AccessExclusiveLock, market_items:AccessExclusiveLock, profiles:ShareRowExclusiveLock')
  assert.equal(rehearsal.EXPECTED_LOCKS['j_down.sql'], 'market_download_events:AccessExclusiveLock, market_items:AccessExclusiveLock, profiles:AccessExclusiveLock')
})

test('문장마다 커밋하는 실행기 방어: 모든 최상위 DO 블록이 guard 로 시작하고, 사본·down 은 DO 블록 안 EXECUTE 로만 돈다', () => {
  for (const name of NAMES) {
    const sql = files[name]
    assert.ok(sql.includes("INSERT INTO _rh_ctx (k, v) VALUES ('txid', txid_current()::text);"), name)
    assert.ok(sql.includes('CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;'), name)
    const blocks = [...sql.matchAll(/^DO \$(rh_[a-z0-9_]+)\$\n([\s\S]*?)^\$\1\$;$/gm)]
    assert.ok(blocks.length >= 6, `${name} blocks ${blocks.length}`)
    for (const block of blocks) assert.ok(/^(#variable_conflict use_column\n)?DECLARE[\s\S]*?BEGIN\n  PERFORM pg_temp\.guard\(\);|^BEGIN\n  PERFORM pg_temp\.guard\(\);/.test(block[2]), `${name}: ${block[1]}`)
    // 사본 문자열 밖(리허설이 직접 쓴 부분)에는 public 스키마 DDL 이 없다(경우 안의 시험용 트리거·밖 참조 함수는 EXECUTE/거래 안 — 아래 목록만)
    const ddl = [...authored[name].matchAll(/^(CREATE TABLE public|ALTER TABLE public\.(?!market_pass_[a-z_]+ (?:DIS|EN)ABLE TRIGGER)|DROP TABLE public|CREATE OR REPLACE FUNCTION public)/gm)]
    assert.deepEqual(ddl.map((m) => m[0]), [], name)
    for (const tag of ['m1', 'm2', 'm3', 'm4']) {
      assert.ok(sql.includes(`DO $rh_copy_${tag}$\nBEGIN\n  PERFORM pg_temp.guard();\n  EXECUTE $rh_src_${tag}$`), `${name} copy ${tag}`)
    }
  }
})

test('시험 계정·표지: profiles 쓰기는 @test.com 도우미 안에만, 실제 대표·직원 id 를 읽지 않음, 표지 rh32', () => {
  assert.throws(() => rehearsal.assertTestOnlyProfileWrites('UPDATE public.profiles SET credits = 0;', 'x'), /outside a pg_temp helper/)
  assert.throws(() => rehearsal.assertTestOnlyProfileWrites(
    'CREATE FUNCTION pg_temp.bad(p uuid) RETURNS void LANGUAGE sql AS $f$ UPDATE public.profiles SET credits = 0 WHERE id = p $f$;', 'x'), /without @test.com/)
  for (const name of NAMES) {
    const sql = authored[name]
    rehearsal.assertTestOnlyProfileWrites(sql, name)
    assert.ok(sql.includes("WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE"), name)
    assert.ok(sql.includes('실회원 id 로 대신하지 않고 멈춘다'), name)
    assert.ok(!/admin_role = 'owner' AND p\.withdrawn_at IS NULL ORDER BY/.test(sql), `${name}: 실제 대표 id 를 읽지 않음`)
    assert.ok(sql.includes("'PAYAPP_PASS_RH32_' || p") && sql.includes("'3203203' || p"), name)
    assert.ok(sql.includes("left(t.provider_transaction_id, 7) = '3203203'"), `${name}: 결제번호 접두 겹침 확인`)
    // 경우 밖 흔적(Z): 회원권 행·시험 계정 역할·판매 스위치·이 거래의 경보·관리자 알림·통보 흉내·외부 호출 대기열
    assert.ok(sql.includes("RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 시험 계정 역할·판매 스위치·경보·관리자 알림·통보 흉내가 남음'"), name)
    assert.ok(sql.includes("EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_q;"), name)
  }
  // 시험 자료는 거래 안에서 만든 'rh32 리허설 자료 …' 만 바꾼다(실제 자료 행 UPDATE 없음)
  for (const name of NAMES) {
    for (const m of authored[name].matchAll(/UPDATE public\.market_items [^;]*;/g)) assert.match(m[0], /AND title = 'rh32 리허설 자료 \d'/, `${name}: ${m[0]}`)
  }
})

test('역할: RESET ROLE 을 쓰지 않고 바꾸기 전 역할로 되돌린다(검토 안전 minor 1)', () => {
  for (const name of NAMES) {
    assert.ok(!/^\s*RESET ROLE;/m.test(authored[name]), name)
    assert.ok(!/^\s*SET LOCAL ROLE /m.test(authored[name]), `${name}: 역할 바꾸기는 pg_temp.as_role 로만`)
  }
  const h = authored['h_withdrawal_reports.sql']
  assert.ok(h.includes("v_s := pg_temp.as_role('authenticated');") && h.includes('PERFORM pg_temp.back_role(v_s);'))
  assert.ok(h.includes("EXECUTE format('SET LOCAL ROLE %I', p_prev);"))
})

test('외부 호출 없음: 리허설이 직접 쓴 부분에 pg_net·cron·관리자 알림 발송·페이앱 호출이 없다', () => {
  for (const name of NAMES) {
    const sql = authored[name]
    for (const bad of ['http_post', 'http_get', 'cron.schedule', 'cron.unschedule', 'dispatch_admin_events', 'configure_payment_reconciliation_http_cron', 'pg_notify']) {
      assert.ok(!sql.includes(bad), `${name}: ${bad}`)
    }
  }
  // M5(cron 작업 등록)는 어떤 파일도 적용하지 않는다(사본 포함 — cron.schedule 호출 없음). net 대기열은 행 수만 읽는다.
  for (const name of NAMES) {
    assert.ok(!files[name].includes('cron.schedule('), name)
    assert.ok(authored[name].includes("EXECUTE 'SELECT count(*) FROM net.http_request_queue'"), name)
  }
})

test('지문: 이 묶음 값은 M2·M3 VERIFY 에, 바탕 값은 down 사전 확인·VERIFY 에 있다', () => {
  const up = read(rehearsal.SOURCES.M2) + read(rehearsal.SOURCES.M3)
  for (const [sig, md5] of Object.entries(rehearsal.BUNDLE_MD5)) assert.ok(up.includes(md5), `${sig} ${md5}`)
  const down = read(rehearsal.SOURCES.D2) + read(rehearsal.SOURCES.D3)
  for (const [sig, md5] of Object.entries(rehearsal.BASE_MD5)) assert.ok(down.includes(md5), `${sig} ${md5}`)
  assert.ok(files['a_apply.sql'].includes("pg_temp.md5_of('public.member_withdrawal_facts(uuid,boolean)') = 'cebbff01644aa16ccf81468687d2c9d7'"))
  assert.ok(files['j_down.sql'].includes("pg_temp.md5_of('public.member_withdrawal_facts(uuid,boolean)') = '5515bae5fb739403517db0a5c44bf0a7'"))
})

test('13-4 경우 표: 파일마다 결과 코드·경우가 들어 있다(검토자가 로컬에서 본 계열 포함)', () => {
  const expectations = {
    'a_apply.sql': ['정책 기본값', 'anon: 이 묶음 새 함수 실행 권한 없음', 'get_my_market_pass_payments 하나', 'pg_temp.base_blockers()', 'pg_temp.base_facts(u, true)',
      "pg_temp.run_src('src_d1_policy')"],
    'b_order.sql': ["'PASS_PRODUCT_NO_ITEMS'", "'PASS_NOT_OPEN'", "'PASS_NOTICE_CHANGED'", "'PASS_PRICE_CHANGED'", "'PASS_ATTEMPT_PAYLOAD_CONFLICT'",
      "'order_not_found'", "'PAYAPP_FEEDBACK_AMOUNT_MISMATCH'", "'PASS_REVIEW_AMOUNT_MISMATCH'", "'already_fulfilled'", "'PASS_MUL_NO_MISMATCH'",
      "'PASS_SALES_CLOSED'", "'PASS_ACK_MISMATCH'", "'withdrawn_member_hold'", "'closed_order_feedback'", "'PASS_REVIEW_MEMBER_WITHDRAWN'",
      "'PASS_HELD_ORDER_OWNER_ONLY'", "'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY'", "'PASS_REVIEW_MUL_NO_FOREIGN'", "'PASS_REVIEW_MUL_NO_DUPLICATED'",
      "'PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK'", 'p2: 결과에 회원을 찾는 키 없음',
      "'PAYAPP_ORDER_REFERENCE_MISMATCH'", "'reference_mismatch', 'true'", 'p1: manual_review', 'p3: 결제 증거', "'recorded_pending'",
      'n1: B 금액', 'n2: 격리 해제 거절', "'PASS_HOLD_RELEASE_REFERENCE_MISMATCH'", "'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED'", 'n3: B 경보 해소',
      'S5a:', 'S5b:', "'PAYAPP_DOUBLE_REFUND_SUSPECTED'", 'S5c:', 'S5e:', "'pay_type_mismatch', 'true'",
      'T3 A 처리 → double_refund_suspected', 'T4 ④ already_quarantined', 'U1 B 의 다른 경보는 남음', 'U1 무관 주문 C 경보 그대로', 'U2 B 이중 환불 경보 1건',
      "'PASS_ORDER_WRITE_ONCE'", 'S5d 64 재통보 → already_recorded'],
    'c_chain.sql': ['겹치는 살아 있는 기간 0건', 'G2 기한 그대로', 'held 인 G2 도 앞당겨짐', 'refund_pending 인 뒤 기간도 앞당겨짐', "'PASS_REFUND_PERIOD_ENDED'",
      '관리자 확인 시각 기준', '받은 G2 → PASS_REFUND_DOWNLOADED'],
    'd_download.sql': ["'PASS_DAILY_LIMIT'", "'hasActivePass', 'true'", "'PASS_ITEM_NOT_AVAILABLE'", "'PASS_NONE'", "'PASS_ITEM_EXCLUDED'", "'PASS_ON_HOLD'",
      'KST 경계', '영어 자료 → 받음(따로 셈)', '판매 끈 뒤 보유자 → 받음', 'ip_address(text)'],
    'e_refund.sql': ["'PASS_REFUND_DOWNLOADED'", "'PASS_REFUND_GRANT_NOT_FOUND'", "'PASS_REFUND_KEY_CONFLICT'", "'PASS_REFUND_ALREADY_OPEN'",
      "'PASS_REFUND_WITHDRAW_NOT_FOUND'", "'PASS_REFUND_REJECT_ACK_REQUIRED'", "'PASS_REFUND_REJECT_REASON_INVALID'", "'PASS_REFUND_REJECT_REASON_PII'",
      "'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED'", "'PASS_REFUND_WITHDRAW_NOT_PENDING'", "'PASS_REFUND_REQUEST_NOT_PENDING'", "'PASS_REFUND_NO_CANCEL_EVIDENCE'",
      "'already_refunded'", "'PASS_REFUND_RETRY_PENDING'", "'PASS_REFUND_CANCEL_IN_FLIGHT'", "'finalize_only', 'true'", 'm1:', "'PASS_REFUND_CANCEL_FEEDBACK_IGNORED'",
      "'PASS_REFUND_RECHECK_FAILED'", "'PASS_REFUND_FINALIZE_PENDING'", "'PASS_REFUND_REJECT_CANCEL_PENDING'",
      'market_pass_refund_owner_denied', "reject_eligible' = 'false'", '접수 때 deadline_at 으로 판정 참', "'PASS_GRANT_STATUS_TRANSITION'", 'pg_temp.fake_dl(',
      "'cancel_feedback_pending'", 'm2:', "'PASS_REFUND_GRANT_STATE_CHANGED'", '기한 안 접수 → 기한 뒤 대표 처리 통과'],
    'f_cancel.sql': ["'external_cancel_quarantined'", "'refund_finalized'", "'partial_cancel_quarantined'", "'double_refund_suspected'",
      "'admin_confirmed_mul_no_unverified'", "'PASS_HOLD_RELEASE_OWNER_ONLY'", "'cancelled_before_fulfillment'", "'PASS_HELD_ORDER_STATE_INVALID'",
      "'PASS_HELD_ORDER_CANCEL_PENDING'", "'cancel_handling_failed'", "'PASS_MUL_NO_DUPLICATED'", 'requested → refund_finalized', 'manual_required → refund_finalized',
      "'PASS_REVIEW_CANCEL_OWNER_ONLY'", "'PASS_CANCEL_CONFIRM_NOT_APPLICABLE'", '트리거: release 밖에서 held → refund_pending 금지',
      "'PASS_GRANT_STATUS_TRANSITION'", "pg_temp.ctx_set('inject', 'request:' || g)", "pg_temp.ctx_set('inject', 'withdraw:' || rid)",
      "pg_temp.ctx_set('inject', 'reject:' || rid3)", '(i) 다시 처리 → ⑥ refund_finalized', '(ii) 다시 처리 → ⑦ external_cancel_quarantined',
      '(iii) 40001 은 처리 중 예외 대체 경로로 삼키지 않음', '(iii) 처리 중 40001 → 다시 던짐', "'40001'", '늦은 성공 기록 → double_refund_suspected',
      '늦은 확정 → double_refund_suspected', "'PAYAPP_PARTIAL_CANCEL_ABSORBED'", '환불액 전액'],
    'g_health.sql': ["'REHEARSAL_INVALID_LEASE_HELD'", 'H1', 'H2 재개 막힘', 'H2 재개 성공', 'pay-2', 'mig-2 lock_timeout 되돌림', 'H3 묶음 경보', 'H4 frozen',
      'H5 처리 멈춤 경고', 'H6 경고에 회원 키 없음', 'H7 경고는 G3C 하나(B1 의 B 제외)', 'H8 finish(true) 성공', "'retryable', 'true'", 'pg_temp.resume_blocked'],
    'h_withdrawal_reports.sql': ["'hasOrdersOrAttempts', 'true'", "'MARKET_PASS_ORDER'", "ARRAY['deadline', 'blockedUntil', 'inBuffer', 'refundDays']", 'inBuffer=true',
      'F3 dedupe 키 경보는 막지 않음', 'F3 주문 키 경보는 막음', "'passRefunds', '1'", 'm-a:', 'F5 충전 키 = 바탕', "'23503'", '매출: 결제·환불 2줄',
      'get_my_market_pass_payments()', '/admin/passes', '요청 eligibility = M2 판정 함수', '기간 refundNow = M2 판정 함수'],
    'i_reminders.sql': ['30일 단계', "'7:false,30:true'", "'30:true'", 'refund_pending 기간 → 안내 없음', "'emailAttempts', '3'", '연장 뒤 새 만료 시각으로 새 행'],
    'j_down.sql': ["'PASS_DOWN_BLOCKED_HAS_ORDERS'", "'PRECHECK: run M2 down (20270102101000) first'", "'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED'",
      "'PASS_DOWN_BLOCKED_OPEN_ALERTS'", "'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE'", "'PASS_DOWN_BLOCKED_HAS_ACKS'", "'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS'",
      'M3 down 이 두 경보를 닫음', '되돌린 뒤 바탕 지문'],
    'k_permissions.sql': ["'PASS_POLICY_OWNER_ONLY'", "'PASS_POLICY_REFUND_DAYS_LOCKED'", "'PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED'", "'PASS_POLICY_MAX_BELOW_PRICE'",
      "'PASS_CONTENT_EMAIL_OWNER_ONLY'", '직원 변경 → 대표 관리자 알림 +1', 'math', "'PASS_REVIEW_NOT_PENDING'", "'PASS_REVOKE_OWNER_ONLY'",
      "'PASS_CANCEL_CONFIRM_OWNER_ONLY'", "'PASS_POLICY_FORBIDDEN'", "'PASS_PRODUCT_FORBIDDEN'", "'PASS_REVIEW_FORBIDDEN'", '두 번째 대표', 'anon·authenticated 실행 불가'],
  }
  for (const [name, parts] of Object.entries(expectations)) {
    for (const part of parts) assert.ok(authored[name].includes(part), `${name}: ${part}`)
  }
  // 기대하는 결과 코드(PASS_·PAYAPP_·PAYMENT_ 대문자)는 이 묶음 원본(마이그레이션·되돌리기)에 있는 이름이어야 한다(오타 방지)
  const own = Object.values(rehearsal.SOURCES).map(read).join('\n')
  const external = new Set(['PAYAPP_FEEDBACK_AMOUNT_MISMATCH', 'PAYAPP_FOREIGN_FEEDBACK', 'PAYAPP_TIMEOUT', 'PAYAPP_REQUEST_REJECTED', 'PAYMENT_SALES_RESUME_BLOCKED',
    'PAYAPP_REQUEST_OUTCOME_EXPIRED'])
  const codes = new Set()
  for (const name of NAMES) {
    for (const m of authored[name].matchAll(/'((?:PASS|PAYAPP|PAYMENT)_[A-Z_]+)'/g)) codes.add(m[1])
  }
  assert.ok(codes.size >= 90, `codes ${codes.size}`)
  for (const code of codes) assert.ok(own.includes(code) || external.has(code), code)
})
