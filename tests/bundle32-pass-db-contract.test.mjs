import assert from 'node:assert/strict'
import test from 'node:test'
import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'

// 32번 묶음(연간 회원권, 계획 docs/plan-bundle32-annual-pass.md 8판 14-1): 마이그레이션 5개·되돌리기 5개의 DB 쪽 글자 계약
// (⑦⑧⑨⑩⑱㉑㉓㉔㉕㉗㉘㉙ 의 SQL 부분). DB 동작은 리허설(13-4 — 운영 BEGIN … ROLLBACK)이 본다.
// ㉓ 의 끄기 스크립트(20270101_bundle32_notifications_off.sql) 부분은 이 파일 밖에서 본다.
// 함수 본문은 가장 최근 정의(M3 가 다시 정의한 함수는 M3)를 기준으로 자른다. 지문은 파일 글로 pg_get_functiondef 꼴을 다시 만들어 잰다(30번 방식).
// 계획 원문과 SQL 이 어긋나는 곳은 SQL 을 고치지 않고 { todo } 시험으로 남긴다(통과하지 않아도 실행은 성공 — 고치면 todo 를 푼다).
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const md5 = (text) => createHash('md5').update(text, 'utf8').digest('hex')

const M1 = read('supabase/migrations/20270102100000_market_pass_existing_ddl_1.sql')
const M2 = read('supabase/migrations/20270102101000_market_pass_core.sql')
const M3 = read('supabase/migrations/20270102102000_market_pass_payment_hooks.sql')
const M4 = read('supabase/migrations/20270102103000_market_pass_existing_ddl_2.sql')
const M5 = read('supabase/migrations/20270102110000_market_pass_reminder_cron.sql')
const D1 = read('supabase/rollback/20270102100000_market_pass_existing_ddl_1_down.sql')
const D2 = read('supabase/rollback/20270102101000_market_pass_core_down.sql')
const D3 = read('supabase/rollback/20270102102000_market_pass_payment_hooks_down.sql')
const D4 = read('supabase/rollback/20270102103000_market_pass_existing_ddl_2_down.sql')
const D5 = read('supabase/rollback/20270102110000_market_pass_reminder_cron_down.sql')
const PLAN = read('docs/plan-bundle32-annual-pass.md')
const ALL_FILES = { M1, M2, M3, M4, M5, D1, D2, D3, D4, D5 }

// 파일의 함수 정의 → { head, body, def, md5 } (머리말은 pg_get_functiondef 꼴, 같은 파일에서 두 번 정의하면 뒤의 것)
function functionsOf(sql) {
  const out = {}
  const re = /^(CREATE OR REPLACE FUNCTION public\.([a-z_0-9]+)\(([^\n]*)\)\n(?: [^\n]*\n)+)AS (\$[a-z_0-9]+\$)/gm
  for (const match of sql.matchAll(re)) {
    const [whole, head, name, , tag] = match
    const start = match.index + whole.length
    const body = sql.slice(start, sql.indexOf(tag, start))
    const def = `${head}AS $function$${body}$function$\n`
    out[name] = { head, body, def, md5: md5(def) }
  }
  return out
}
const F2 = functionsOf(M2)
const F3 = functionsOf(M3)
const REDEFINED_M2 = ['replace_admin_permission_grants', 'member_notification_texts_problem']
const REDEFINED_M3 = ['enforce_payment_reconciliation_health', 'payapp_sales_resume_blockers', 'member_withdrawal_facts']
const NEW_M2 = Object.keys(F2).filter((name) => !REDEFINED_M2.includes(name))
const NEW_M3 = Object.keys(F3).filter((name) => !REDEFINED_M3.includes(name))
// 가장 최근 정의(M3 → M2 순서)
const fn = (name) => {
  const found = F3[name] ?? F2[name]
  assert.ok(found, `함수 ${name} 없음`)
  return found
}
const noComments = (sql) => sql.replace(/--[^\n]*/g, '')
const body = (name) => noComments(fn(name).body)
const indexOrFail = (text, needle, label = needle) => {
  const at = text.indexOf(needle)
  assert.ok(at >= 0, `${label} 없음`)
  return at
}
// DO 블록 하나(이름 tag)
const doBlock = (sql, tag) => {
  const open = `DO $${tag}$`
  const start = indexOrFail(sql, open)
  return sql.slice(start, sql.indexOf(`$${tag}$;`, start + open.length) + tag.length + 3)
}
// 위치 at 을 담은 문장(앞뒤 ';' 사이)
const statementAt = (text, at) => text.slice(text.lastIndexOf(';', at) + 1, text.indexOf(';', at) + 1)
const lockStatements = (sql) => [...noComments(sql).matchAll(/^LOCK TABLE [^;]+;/gm)].map((m) => m[0].replace(/\s+/g, ' '))

// M3 재정의 함수의 '-- [32번] 시작' … '-- [32번] 끝' 표지 구역(함수 정의 글 안의 글자 위치)
function markerRegions(text) {
  const regions = []
  let start = -1
  for (const match of text.matchAll(/^-- \[32번\] (시작|끝)$/gm)) {
    if (match[1] === '시작') {
      assert.equal(start, -1, '표지 구역이 겹침')
      start = match.index
    } else {
      assert.ok(start >= 0, '시작 없는 끝 표지')
      regions.push({ start, end: match.index + match[0].length, text: text.slice(start, match.index + match[0].length) })
      start = -1
    }
  }
  assert.equal(start, -1, '끝나지 않은 표지 구역')
  return regions
}
const regionCode = (region) => region.text.split('\n').filter((line) => !line.startsWith('-- ')).join('\n')
// 계획 6-7 의 바탕 복원 절차: ⑴ '-- [32번 원래] ' 줄은 접두어만 벗겨 남김 → ⑵ 구역 안 나머지 줄 삭제 → ⑶ 시작·끝 표지 줄 삭제
function restoreBase(text) {
  const out = []
  let inside = false
  for (const line of text.split('\n')) {
    if (line.startsWith('-- [32번 원래] ')) { out.push(line.slice('-- [32번 원래] '.length)); continue }
    if (line === '-- [32번] 시작') { inside = true; continue }
    if (line === '-- [32번] 끝') { inside = false; continue }
    if (!inside) out.push(line)
  }
  return out.join('\n')
}
// plpgsql BEGIN … [EXCEPTION …] END; 블록(줄 단위 — END IF;·END LOOP; 는 블록이 아님)
function blocksOf(text) {
  const blocks = []
  const stack = []
  for (const match of text.matchAll(/^[ \t]*(BEGIN|EXCEPTION WHEN [A-Za-z_ ]+ THEN|END;)[ \t]*$/gm)) {
    if (match[1] === 'BEGIN') stack.push({ begin: match.index, handler: -1, handlerKind: null })
    else if (match[1] === 'END;') blocks.push({ ...stack.pop(), end: match.index + match[0].length })
    else Object.assign(stack.at(-1), { handler: match.index, handlerKind: match[1] })
  }
  assert.equal(stack.length, 0, '닫히지 않은 BEGIN')
  return blocks.sort((a, b) => a.begin - b.begin)
}
const blocksAround = (blocks, at) => blocks.filter((b) => b.begin < at && at < b.end).sort((a, b) => b.begin - a.begin)
const handlerText = (text, block) => (block.handler < 0 ? '' : text.slice(block.handler, block.end))
const reRaises = (handler) => /\bRAISE\s*;|\bRAISE\s+EXCEPTION\b/.test(noComments(handler))

// 계획 5-0 잠금 순위: ① 환불 작업 → ② 주문 → ②' profiles(부여만) → ③ 회원·과목 advisory → ④ 기간
const LOCK_KINDS = [
  [1, /FROM public\.market_pass_refund_requests[^;]*FOR UPDATE/g],
  [2, /FROM public\.market_pass_orders[^;]*FOR UPDATE/g],
  [2.5, /FROM public\.profiles[^;]*FOR NO KEY UPDATE/g],
  [3, /pg_advisory_xact_lock\(hashtextextended\('market_pass:'/g],
  [4, /FROM public\.market_pass_grants[^;]*FOR (?:UPDATE|SHARE)/g],
]
const lockRanks = (text) => LOCK_KINDS.flatMap(([rank, re]) => [...text.matchAll(re)].map((m) => [m.index, rank]))
  .sort((a, b) => a[0] - b[0]).map(([, rank]) => rank)

test('함수 목록: M2 = 새 함수 51개 + 재정의 2개, M3 = 새 함수 4개 + 재정의 3개(13-1), 재정의는 머리말(서명·성질) 그대로', () => {
  assert.equal(NEW_M2.length, 51)
  assert.deepEqual(Object.keys(F3).sort(), ['enforce_payment_reconciliation_health', 'get_my_market_pass_payments', 'list_market_pass_admin',
    'market_pass_health_snapshot', 'member_withdrawal_facts', 'payapp_sales_resume_blockers', 'report_market_pass_lines'])
  for (const name of REDEFINED_M2) assert.equal(F2[name].head, functionsOf(D2)[name].head, name)
  for (const name of REDEFINED_M3) assert.equal(F3[name].head, functionsOf(D3)[name].head, name)
})

test('⑦ 잠금 순서: 모든 회원권 함수가 작업 → 주문 → (profiles) → advisory → 기간 순서이고 거꾸로 잡지 않음, 다운로드만 다른 advisory 키', () => {
  const checked = []
  for (const name of [...NEW_M2, ...NEW_M3]) {
    const text = body(name)
    // 취소 처리는 본 경로와 '처리 중 예외 대체 경로'가 같은 순서로 따로 잡는다(5-3)
    let segments = [text]
    if (name === 'process_market_pass_cancellation') {
      const raw = fn(name).body
      const cut = indexOrFail(raw, '-- 처리 중 예외 대체 경로')
      segments = [noComments(raw.slice(0, cut)), noComments(raw.slice(cut))]
      for (const segment of segments) assert.deepEqual(lockRanks(segment), [1, 2, 3, 4], `${name}: 경로마다 작업 → 주문 → advisory → 기간`)
    }
    for (const segment of segments) {
      const ranks = lockRanks(segment)
      if (ranks.length) checked.push(name)
      for (let i = 1; i < ranks.length; i += 1) assert.ok(ranks[i] >= ranks[i - 1], `${name}: 잠금 순위 ${ranks.join(',')} 에 거꾸로 잡는 곳`)
    }
    // 회원·과목 advisory 키 모양: hashtextextended('market_pass:' || 회원 || ':' || 과목, 0)
    for (const m of text.matchAll(/pg_advisory_xact_lock\(([^;]*)\);/g)) {
      if (name === 'reserve_market_pass_download') continue
      assert.match(m[1], /^hashtextextended\('market_pass:' \|\| [a-z_.]+::text \|\| ':' \|\| [a-z_.]+, 0\)$/, `${name}: ${m[1]}`)
    }
  }
  for (const name of ['market_pass_fulfill_order_internal', 'request_market_pass_refund', 'admin_refund_market_pass', 'withdraw_market_pass_refund_request',
    'reject_market_pass_refund_request', 'retry_market_pass_refund', 'finalize_market_pass_refund', 'complete_manual_market_pass_refund',
    'admin_revoke_market_pass', 'release_market_pass_hold', 'confirm_market_pass_cancel_request', 'process_market_pass_cancellation']) {
    assert.ok(checked.includes(name), `${name} 잠금 문장 없음`)
  }
  assert.deepEqual(lockRanks(body('market_pass_fulfill_order_internal')), [2, 2.5, 3, 4], '부여: 주문 → profiles → advisory → 기간')
  // 다운로드 키는 다운로드 함수에만, 다운로드 함수는 회원·과목 키를 쓰지 않음
  const all = [...NEW_M2, ...NEW_M3].map((name) => [name, body(name)])
  assert.deepEqual(all.filter(([, text]) => text.includes("'market_pass_dl:'")).map(([name]) => name), ['reserve_market_pass_download'])
  assert.ok(!body('reserve_market_pass_download').includes("'market_pass:'"))
})

test('⑦ 다운로드: ⓐ market_pass_dl: advisory 가 기간 FOR SHARE·하루 수 세기·기록 INSERT 보다 앞, 기간 선택 문장은 모두 FOR SHARE + active(재조회 포함), 세기에 과목 조건', () => {
  const text = body('reserve_market_pass_download')
  const advisory = indexOrFail(text, "PERFORM pg_advisory_xact_lock(hashtextextended('market_pass_dl:' || p_user_id::text, 0));")
  const share = indexOrFail(text, 'FOR SHARE')
  const count = indexOrFail(text, 'FROM public.market_download_events e')
  const insert = indexOrFail(text, 'INSERT INTO public.market_download_events')
  assert.ok(advisory < share && share < count && count < insert, 'ⓐ → 기간 FOR SHARE → 하루 수 세기 → 기록')
  assert.equal(text.indexOf('pg_advisory_xact_lock'), advisory + 'PERFORM '.length, '첫 잠금이 ⓐ')
  assert.doesNotMatch(text, /FOR UPDATE/, '다운로드는 기간을 FOR UPDATE 로 잡지 않음')
  // 기간 행을 고르는 문장(SELECT * INTO v_grant): 둘(재조회 포함), 모두 FOR SHARE·status = 'active'
  const picks = [...text.matchAll(/SELECT \* INTO v_grant FROM public\.market_pass_grants g[^;]*;/g)].map((m) => m[0])
  assert.equal(picks.length, 2, '기간 조회 + 0행일 때 재조회')
  for (const pick of picks) {
    assert.match(pick, /\bFOR SHARE;$/)
    assert.match(pick, /g\.status = 'active'/)
  }
  // 하루 수 세기: 회원·pass_file·과목·KST 오늘
  const counting = statementAt(text, count)
  assert.match(counting, /e\.user_id = p_user_id AND e\.event_target_type = 'pass_file' AND e\.workspace_subject = v_subject AND e\.created_at >= v_day_start/)
  assert.match(text, /v_day_start timestamptz := \(date_trunc\('day', now\(\) AT TIME ZONE 'Asia\/Seoul'\) AT TIME ZONE 'Asia\/Seoul'\);/)
})

test('⑦ 환불 계열: 다운로드 세기는 기간 FOR UPDATE 와 다른 문장(그 뒤), 회원 요청은 주문 → advisory → 기간 → 판정 → 작업 INSERT·기간 UPDATE', () => {
  const grantLock = (text, name) => {
    const at = indexOrFail(text, 'PERFORM 1 FROM public.market_pass_grants g', `${name} 기간 잠금`)
    const statement = statementAt(text, at)
    assert.match(statement, /FOR UPDATE;$/, `${name}: 기간 FOR UPDATE 문장`)
    assert.ok(!/market_download_events|get_market_pass_refund_eligibility/.test(statement), `${name}: 잠금 문장에서 세지 않음`)
    return text.indexOf(';', at)
  }
  for (const name of ['request_market_pass_refund', 'admin_refund_market_pass', 'reject_market_pass_refund_request']) {
    const text = body(name)
    const lockEnd = grantLock(text, name)
    const judge = indexOrFail(text, 'v_elig := public.get_market_pass_refund_eligibility(', `${name} 판정`)
    assert.ok(judge > lockEnd, `${name}: 판정(다운로드 세기)은 기간 잠금 다음 문장`)
    assert.doesNotMatch(text, /market_download_events/, `${name}: 세기는 판정 함수 안에서만`)
  }
  const retry = body('retry_market_pass_refund')
  const retryLockEnd = grantLock(retry, 'retry_market_pass_refund')
  const retryCount = indexOrFail(retry, 'SELECT count(*)::integer INTO v_downloads FROM public.market_download_events e')
  assert.ok(retryCount > retryLockEnd, '재처리: 세기가 기간 잠금 다음 문장')
  // 판정 함수가 그 기간의 pass_file 기록 전부를 세고, 스스로 잠그지 않음
  const elig = body('get_market_pass_refund_eligibility')
  assert.match(elig, /SELECT count\(\*\)::integer INTO v_downloads FROM public\.market_download_events e\n\s+WHERE e\.pass_grant_id = v_grant\.id AND e\.event_target_type = 'pass_file';/)
  assert.doesNotMatch(elig, /FOR (UPDATE|SHARE)|pg_advisory/)
  // 회원 요청 순서
  const request = body('request_market_pass_refund')
  const order = ["FROM public.market_pass_orders WHERE id = v_grant.order_id FOR UPDATE;",
    "PERFORM pg_advisory_xact_lock(hashtextextended('market_pass:' || p_user_id::text || ':' || v_grant.workspace_subject, 0));",
    'ORDER BY g.starts_at, g.id\n     FOR UPDATE;', 'v_elig := public.get_market_pass_refund_eligibility(p_grant_id, v_now, NULL);',
    'INSERT INTO public.market_pass_refund_requests', 'UPDATE public.market_pass_grants'].map((needle) => indexOrFail(request, needle))
  assert.deepEqual([...order].sort((a, b) => a - b), order)
  assert.equal(request.indexOf('FOR UPDATE'), order[0] + 'FROM public.market_pass_orders WHERE id = v_grant.order_id '.length, '첫 잠금이 주문')
})

test('⑦ 철회·거절: 첫 잠금이 작업 FOR UPDATE → 주문 FOR UPDATE, 주문 취소 표식 직접 확인이 기간 UPDATE 보다 앞', () => {
  for (const name of ['withdraw_market_pass_refund_request', 'reject_market_pass_refund_request']) {
    const text = body(name)
    const request = indexOrFail(text, 'SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id FOR UPDATE;', name)
    const order = indexOrFail(text, 'SELECT * INTO v_order FROM public.market_pass_orders WHERE id = v_request.order_id FOR UPDATE;', name)
    assert.equal(text.indexOf('FOR UPDATE'), request + 'SELECT * INTO v_request FROM public.market_pass_refund_requests WHERE id = p_request_id '.length, `${name}: 첫 잠금`)
    assert.ok(request < order)
    const marker = indexOrFail(text,
      'IF (v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL) OR v_order.partial_cancel_feedback_at IS NOT NULL THEN', name)
    const grantUpdate = indexOrFail(text, 'UPDATE public.market_pass_grants', name)
    assert.ok(order < marker && marker < grantUpdate, `${name}: 주문 잠금 → 표식 확인 → 기간 UPDATE`)
  }
})

test('⑦ 판정 함수 get_market_pass_refund_eligibility: STABLE·IMMUTABLE 없음(VOLATILE — 계획 5-5·13-2), M2 VERIFY 도 v 를 확인', () => {
  const head = fn('get_market_pass_refund_eligibility').head
  assert.doesNotMatch(head, /\b(STABLE|IMMUTABLE)\b/)
  assert.doesNotMatch(head, /SECURITY DEFINER/, '내부 함수(postgres 만)')
  assert.match(doBlock(M2, 'verify_market_pass_core'),
    /WHERE p\.oid = 'public\.get_market_pass_refund_eligibility\(uuid,timestamp with time zone,uuid\)'::regprocedure\) <> 'v'/)
})

test('⑧ LOCK 순서: M1·M1 down = market_download_events → market_items → system_settings, M4 = market_download_events → profiles → 새 표', () => {
  const m1 = ['LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;', 'LOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;',
    'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;']
  assert.deepEqual(lockStatements(M1), m1)
  assert.deepEqual(lockStatements(D1), m1)
  assert.deepEqual(lockStatements(M4), ['LOCK TABLE public.market_download_events IN SHARE ROW EXCLUSIVE MODE;',
    'LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;',
    'LOCK TABLE public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests, public.market_pass_checkout_acks, public.market_pass_reminders IN SHARE ROW EXCLUSIVE MODE;'])
  // LOCK 은 사전 확인 뒤·DDL 앞(13-1 파일 안 순서), M2·M3 는 기존 표를 잠그지 않음
  for (const [sql, tag, ddl] of [[M1, 'market_pass_existing_ddl_1', 'ALTER TABLE'], [D1, 'market_pass_existing_ddl_1_down', 'ALTER TABLE'],
    [M4, 'market_pass_existing_ddl_2', 'ALTER TABLE']]) {
    const text = noComments(sql)
    const points = [text.indexOf('SET LOCAL lock_timeout'), text.indexOf(`DO $precheck_${tag}$`), text.indexOf('LOCK TABLE'),
      text.indexOf(`DO $recheck_${tag}$`), text.indexOf(ddl), text.indexOf(`DO $verify_${tag}$`)]
    assert.ok(points.every((p) => p >= 0), tag)
    assert.deepEqual([...points].sort((a, b) => a - b), points, tag)
  }
  assert.deepEqual(lockStatements(M2), [])
  assert.deepEqual(lockStatements(M3), [])
})

test('⑨ 새 설정 키마다 RESTRICTIVE 정책(M1): 이름 system_settings_<key>_no_client_write·TO public(기본)·FOR UPDATE·AS RESTRICTIVE, 기존 14개와 같은 모양', () => {
  const keys = [...noComments(M2).matchAll(/INSERT INTO public\.system_settings \(key, value, description\) VALUES \(\n  '([a-z_]+)'/g)].map((m) => m[1])
  assert.deepEqual(keys, ['market_pass_policy', 'market_pass_content'])
  const m1 = noComments(M1)
  const policies = [...m1.matchAll(/CREATE POLICY (\w+)\n[^;]*;/g)]
  assert.deepEqual(policies.map((m) => m[1]), keys.map((key) => `system_settings_${key}_no_client_write`))
  for (const key of keys) {
    assert.match(m1, new RegExp(`CREATE POLICY system_settings_${key}_no_client_write\\n  ON public\\.system_settings\\n  AS RESTRICTIVE\\n  FOR UPDATE\\n(?:  TO public\\n)?  USING \\(key <> '${key}'\\)\\n  WITH CHECK \\(key <> '${key}'\\);`), key)
  }
  // VERIFY 가 운영 모양(RESTRICTIVE·UPDATE·{public}·USING = WITH CHECK)을 대조, 사전 확인이 본뜨는 기존 정책 14개를 셈
  const verify = doBlock(M1, 'verify_market_pass_existing_ddl_1')
  assert.ok(verify.includes("FOREACH v_key IN ARRAY ARRAY['market_pass_policy', 'market_pass_content'] LOOP"))
  assert.ok(verify.includes("p.policyname = 'system_settings_' || v_key || '_no_client_write'"))
  assert.ok(verify.includes("p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[]"))
  assert.ok(verify.includes("p.qual = format('(key <> %L::text)', v_key) AND p.with_check = format('(key <> %L::text)', v_key)"))
  const precheck = doBlock(M1, 'precheck_market_pass_existing_ddl_1')
  assert.ok(precheck.includes("p.permissive = 'RESTRICTIVE' AND p.cmd = 'UPDATE' AND p.roles = '{public}'::name[] AND p.qual = p.with_check) <> 14"))
  // 정책은 M1 에만, M1 down 이 둘 다 지움
  for (const [name, sql] of Object.entries(ALL_FILES)) if (name !== 'M1') assert.doesNotMatch(noComments(sql), /CREATE POLICY/, name)
  assert.deepEqual([...noComments(D1).matchAll(/DROP POLICY (\w+) ON public\.system_settings;/g)].map((m) => m[1]),
    keys.map((key) => `system_settings_${key}_no_client_write`))
})

// 13-2 '그대로여야 하는 것' 가운데 M1·M2·M3 사전 확인에 없는 항목 — 없음(2026-12-09 M2 사전 확인에 다섯 항목을 더함)
const PRECHECK_GAPS = []
const PRECHECKS = [doBlock(M1, 'precheck_market_pass_existing_ddl_1'), doBlock(M2, 'precheck_market_pass_core'),
  doBlock(M3, 'precheck_market_pass_payment_hooks')].join('\n')
const planLine = (prefix) => PLAN.split('\n').find((line) => line.startsWith(prefix))
function precheckMisses() {
  const same = planLine('- **그대로여야 하는 것(전제)**')
  assert.ok(same)
  const missing = []
  for (const [, name, hash] of same.matchAll(/`([a-z_]+)(?:\([^`]*\))?` ([0-9a-f]{32})/g)) {
    if (!new RegExp(`ARRAY\\['public\\.${name}\\([^']*\\)', '${hash}'`).test(PRECHECKS)) missing.push(`${name} ${hash}`)
  }
  const nonFunction = {
    'admin_events 열 10개': ['kind', 'severity', 'title', 'body', 'link', 'ref_table', 'ref_id', 'required_permission', 'delivery', 'dedupe_key']
      .every((column) => PRECHECKS.includes(`'${column}'`)) && PRECHECKS.includes("c.table_name = 'admin_events'"),
    admin_events_severity_check: PRECHECKS.includes("'admin_events_severity_check'"),
    admin_events_delivery_check: PRECHECKS.includes("'admin_events_delivery_check'"),
    admin_events_dedupe_key_key: PRECHECKS.includes("'admin_events_dedupe_key_key', 'UNIQUE (dedupe_key)'"),
    prevent_admin_event_mutation: PRECHECKS.includes("t.tgname = 'prevent_admin_event_mutation'"),
    trg_market_download_events_first_download: PRECHECKS.includes("t.tgname = 'trg_market_download_events_first_download'"),
    'payment_webhook_events 열': PRECHECKS.includes("('payment_webhook_events', 'transmission_id')"),
    'payment_webhook_events CHECK': /payment_webhook_events_[a-z_]*check/.test(PRECHECKS),
    withdrawn_member_record_events_ref_key: PRECHECKS.includes("'public.withdrawn_member_record_events_ref_key'"),
    withdrawn_member_record_events_kind_check: PRECHECKS.includes("'withdrawn_member_record_events_kind_check'"),
    trg_admin_event_payment_alert: PRECHECKS.includes("t.tgname = 'trg_admin_event_payment_alert'"),
    payment_reconciliation_alerts_active_key: PRECHECKS.includes("'public.payment_reconciliation_alerts_active_key'"),
    'member_notification_texts kinds': PRECHECKS.includes("s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')"),
    trg_admin_event_payment_refund_needs_action: PRECHECKS.includes('trg_admin_event_payment_refund_needs_action'),
    'authenticator rolconfig': /rolconfig/.test(noComments(PRECHECKS)),
  }
  for (const [label, ok] of Object.entries(nonFunction)) if (!ok) missing.push(label)
  return missing
}

test('⑩ 사전 확인 배열: 13-2 그대로여야 하는 함수 지문·객체를 담음(finish_payment_reconciliation_run 포함, 1:1 문의 전제 없음), 바꾸는 함수 바탕 지문, 새 함수 이름 전부', () => {
  const missing = precheckMisses()
  for (const item of missing) assert.ok(PRECHECK_GAPS.includes(item), `13-2 항목이 사전 확인에 없음: ${item}`)
  assert.ok(!missing.some((item) => item.startsWith('finish_payment_reconciliation_run')))
  assert.match(PRECHECKS, /ARRAY\['public\.finish_payment_reconciliation_run\(uuid,boolean,text,text\)', 'd9d754c1300c8641329367eccfcbcae8'\]/)
  // 7판: 1:1 문의 전제는 뺌
  assert.doesNotMatch(PRECHECKS, /support_ticket|update_own_pending_support_ticket|guard_support_ticket_revisions_mutation/)
  // market_refund_deadline 성질(s·DEFINER 아님)은 pg_get_functiondef 지문(머리말에 STABLE·SECURITY DEFINER 가 들어감)으로 함께 묶임
  assert.match(PRECHECKS, /ARRAY\['public\.market_refund_deadline\(timestamp with time zone,integer\)', 'c84efdd69d9bdb2e8562945e47cf885d'\]/)
  // 바꾸는 객체(13-2 첫 줄): 재정의 5개 바탕 지문(M2 v_fn 2개·M3 v_fn 3개)과 성질
  const change = planLine('- **바꾸는 객체(바탕 md5, 2026-12-06)**')
  const changed = [...change.matchAll(/`([a-z_]+)\([^`]*\)` ([0-9a-f]{32})/g)].map((m) => [m[1], m[2]])
  assert.equal(changed.length, 5)
  const m2fn = doBlock(M2, 'precheck_market_pass_core').match(/v_fn text\[\]\[\] := ARRAY\[([\s\S]*?)\n  \];/)[1]
  const m3fn = doBlock(M3, 'precheck_market_pass_payment_hooks').match(/v_fn text\[\]\[\] := ARRAY\[([\s\S]*?)\n  \];/)[1]
  for (const [name, hash] of changed) assert.ok(`${m2fn}${m3fn}`.includes(`'public.${name}(`) && `${m2fn}${m3fn}`.includes(`'${hash}'`), name)
  assert.ok(m3fn.includes("'v:true:{postgres=X/postgres,service_role=X/postgres}'") && m3fn.includes("'s:true:{postgres=X/postgres}'")
    && m3fn.includes("'s:false:{postgres=X/postgres}'"), 'M3 재정의 성질')
  assert.match(doBlock(M2, 'precheck_market_pass_core'), /IS DISTINCT FROM 'i:false:\{postgres=X\/postgres\}'/)
  // 바꾸는 CHECK 2개(M1 v_con)
  const m1con = doBlock(M1, 'precheck_market_pass_existing_ddl_1')
  assert.ok(m1con.includes("ARRAY['market_download_events_event_target_type_check',") && m1con.includes("ARRAY['market_download_events_target_check',"))
  // 없어야 하는 것: 새 함수 이름(M2·M3 전부)·새 표·설정 키·passes.% 행·이력 행
  const m2new = doBlock(M2, 'precheck_market_pass_core').match(/v_new_fn text\[\] := ARRAY\[([\s\S]*?)\];/)[1]
  for (const name of [...NEW_M2, ...NEW_M3]) assert.ok(m2new.includes(`'${name}'`), `없어야 하는 함수 ${name}`)
  const m3new = doBlock(M3, 'precheck_market_pass_payment_hooks').match(/v_new_fn text\[\] := ARRAY\[([\s\S]*?)\];/)[1]
  assert.deepEqual([...m3new.matchAll(/'([a-z_]+)'/g)].map((m) => m[1]).sort(), [...NEW_M3].sort())
  for (const check of ["g.permission LIKE 'passes.%'", "s.key IN ('market_pass_policy', 'market_pass_content')",
    "m.version IN ('20270102101000', '20270102102000', '20270102103000', '20270102110000')"]) {
    assert.ok(doBlock(M2, 'precheck_market_pass_core').includes(check), check)
  }
})

test('⑩ 13-2 그대로여야 하는 것 전부가 사전 확인에 있음 — 인기 자료·상품 순위 함수 지문, payment_webhook_events CHECK, 환불 알림 트리거 정의, authenticator rolconfig',
  () => {
    assert.deepEqual(precheckMisses(), [])
  })

test('⑱ 권한 문장: 새 표·새 함수 모두 REVOKE ALL … FROM PUBLIC, anon, authenticated, anon·authenticated GRANT 는 get_my_market_pass_payments() 하나, 새 함수에 has_admin_permission( 0건', () => {
  const m2 = noComments(M2)
  const tables = [...m2.matchAll(/^CREATE TABLE public\.([a-z_]+) \(/gm)].map((m) => m[1])
  assert.deepEqual(tables, ['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants', 'market_pass_refund_requests', 'market_pass_reminders'])
  const revokeTables = m2.match(/REVOKE ALL ON TABLE([\s\S]*?)FROM PUBLIC, anon, authenticated, service_role;/)
  assert.deepEqual([...revokeTables[1].matchAll(/public\.([a-z_]+)/g)].map((m) => m[1]).sort(), [...tables].sort())
  for (const table of tables) assert.match(m2, new RegExp(`ALTER TABLE public\\.${table} ENABLE ROW LEVEL SECURITY;`), table)
  const grantTables = m2.match(/GRANT SELECT ON TABLE([\s\S]*?)TO service_role;/)
  assert.deepEqual([...grantTables[1].matchAll(/public\.([a-z_]+)/g)].map((m) => m[1]).sort(), [...tables].sort(), '새 표는 service_role SELECT 만')
  for (const [sql, names] of [[M2, NEW_M2], [M3, NEW_M3]]) {
    const revoke = noComments(sql).match(/REVOKE ALL ON FUNCTION([\s\S]*?)FROM PUBLIC, anon, authenticated, service_role;/)
    assert.ok(revoke)
    assert.deepEqual([...revoke[1].matchAll(/public\.([a-z_0-9]+)\(/g)].map((m) => m[1]).sort(), [...names].sort())
  }
  // 모든 파일의 GRANT 문장 중 anon·authenticated 를 담은 것은 정확히 한 줄
  const grants = Object.values(ALL_FILES).flatMap((sql) => [...noComments(sql).matchAll(/^GRANT [^;]+;/gm)].map((m) => m[0].replace(/\s+/g, ' ')))
  assert.deepEqual(grants.filter((g) => /\b(anon|authenticated)\b|\bTO PUBLIC\b/.test(g)),
    ['GRANT EXECUTE ON FUNCTION public.get_my_market_pass_payments() TO authenticated, service_role;'])
  assert.ok(grants.every((g) => !/^GRANT (SELECT|INSERT|UPDATE|DELETE|ALL)/.test(g) || /TO service_role;$/.test(g)), '표 GRANT 는 service_role 만')
  for (const name of [...NEW_M2, ...NEW_M3]) assert.ok(!body(name).includes('has_admin_permission('), name)
})

test('㉑ 재개 점검 합산: payapp_sales_resume_blockers 가 기존 키 3개 값에 회원권 수를 더함(새 키만 더하지 않음), resume_payment_sales 는 그대로', () => {
  const text = body('payapp_sales_resume_blockers')
  const sums = ['v_payapp_unfulfilled_count := v_payapp_unfulfilled_count + v_pass_unfulfilled;',
    'v_payapp_money_review_count := v_payapp_money_review_count + v_pass_money_review + CASE WHEN v_pass_check_failed THEN 1 ELSE 0 END;',
    'v_payapp_cancel_active_count := v_payapp_cancel_active_count + v_pass_cancel_active;'].map((needle) => indexOrFail(text, needle))
  const snapshot = indexOrFail(text, 'v_pass := public.market_pass_health_snapshot();')
  const ret = indexOrFail(text, 'RETURN jsonb_build_object(')
  assert.ok(sums.every((at) => snapshot < at && at < ret), '스냅숏 뒤·RETURN 앞에서 더함')
  // 기존 세 키는 합친 변수 그대로 돌려줌
  const returned = text.slice(ret)
  for (const pair of ["'paid_unfulfilled_count', v_payapp_unfulfilled_count", "'money_review_count', v_payapp_money_review_count",
    "'cancel_unprocessed_active_count', v_payapp_cancel_active_count"]) assert.ok(returned.includes(pair), pair)
  // 실패하면 막힘으로 셈(money_review +1), 재개 함수는 바뀌지 않음(기존 키만 읽음 — M3 사전 확인 지문)
  assert.match(doBlock(M3, 'precheck_market_pass_payment_hooks'), /ARRAY\['public\.resume_payment_sales\(text,text,text\)', 'e7b96a67c126f1a3487195d92f4c419b'\]/)
  assert.ok(!Object.keys(F3).includes('resume_payment_sales') && !Object.keys(F2).includes('resume_payment_sales'))
})

test('㉓ M2·M3 down 사전 확인: 주문·기간·pass_file·동의 0건, 알림 종류 없음, 재정의 3개 = 바탕 지문, 묶음 밖 market_pass_ 참조 0개, 지문 = 이 묶음이 만든 값; M3 down 은 되돌린 뒤 바탕 지문 VERIFY', () => {
  const d2 = doBlock(D2, 'precheck_market_pass_core_down')
  for (const needle of ["IF EXISTS (SELECT 1 FROM public.market_pass_orders) THEN\n    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ORDERS';",
    'EXISTS (SELECT 1 FROM public.market_pass_grants)', "RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_PASS_DOWNLOADS';",
    "e.event_target_type = 'pass_file' OR e.pass_grant_id IS NOT NULL",
    "IF EXISTS (SELECT 1 FROM public.market_pass_checkout_acks) THEN\n    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HAS_ACKS';",
    "WHERE s.key = 'member_notification_texts' AND k IN ('marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected')) THEN\n    RAISE EXCEPTION 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS';",
    "md5(pg_get_functiondef('public.enforce_payment_reconciliation_health()'::regprocedure)) IS DISTINCT FROM 'e563ade9c072b09e26844b655e918755'",
    "md5(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure)) IS DISTINCT FROM 'edbb1eb553719198ffa9f9bc0d3aca4c'",
    "md5(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure)) IS DISTINCT FROM '5515bae5fb739403517db0a5c44bf0a7'",
    "RAISE EXCEPTION 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED';",
    "WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc LIKE '%market\\_pass\\_%' AND NOT p.proname = ANY (v_names);",
    "RAISE EXCEPTION 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE (%)', v_foreign;"]) {
    assert.ok(d2.includes(needle), needle)
  }
  // v_names 는 v_fn(= M2 가 만든 함수 전부)에서 — 지문은 이 파일 글로 다시 잰 값
  assert.match(d2, /SELECT array_agg\(split_part\(substr\(v_fn\[s\.n\]\[1\], 8\), '\(', 1\)\) INTO v_names FROM generate_subscripts\(v_fn, 1\) AS s\(n\);/)
  const rowsOf = (block) => [...block.matchAll(/ARRAY\['public\.([a-z_0-9]+)\([^']*\)', '([0-9a-f]{32})'\]/g)].map((m) => [m[1], m[2]])
  const d2rows = rowsOf(d2.match(/v_fn text\[\]\[\] := ARRAY\[([\s\S]*?)\n  \];/)[1])
  assert.deepEqual(d2rows.map(([name]) => name).sort(), Object.keys(F2).sort())
  for (const [name, hash] of d2rows) assert.equal(hash, F2[name].md5, `M2 down 지문 ${name}`)
  const d3 = doBlock(D3, 'precheck_market_pass_payment_hooks_down')
  const d3rows = rowsOf(d3)
  assert.deepEqual(d3rows.map(([name]) => name).sort(), Object.keys(F3).sort())
  for (const [name, hash] of d3rows) assert.equal(hash, F3[name].md5, `M3 down 지문 ${name}`)
  // 사전 확인이 모든 바꾸기 앞
  for (const [sql, block] of [[D2, d2], [D3, d3]]) {
    assert.ok(noComments(sql.slice(0, sql.indexOf(block))).search(/CREATE OR REPLACE|DROP |DELETE |UPDATE /) < 0)
  }
  // M3 down: 되돌린 정의 = 바탕 지문, 끝 VERIFY 가 세 지문을 다시 잼
  const base = functionsOf(D3)
  assert.equal(base.enforce_payment_reconciliation_health.md5, 'e563ade9c072b09e26844b655e918755')
  assert.equal(base.payapp_sales_resume_blockers.md5, 'edbb1eb553719198ffa9f9bc0d3aca4c')
  assert.equal(base.member_withdrawal_facts.md5, '5515bae5fb739403517db0a5c44bf0a7')
  const verify = doBlock(D3, 'verify_market_pass_payment_hooks_down')
  for (const hash of ['e563ade9c072b09e26844b655e918755', 'edbb1eb553719198ffa9f9bc0d3aca4c', '5515bae5fb739403517db0a5c44bf0a7']) assert.ok(verify.includes(`'${hash}'`), hash)
  assert.ok(D3.indexOf('DO $verify_market_pass_payment_hooks_down$') > D3.lastIndexOf('CREATE OR REPLACE FUNCTION'))
  // M2 down 이 되돌리는 재정의 2개 = 바탕 지문
  const d2base = functionsOf(D2)
  assert.equal(d2base.replace_admin_permission_grants.md5, '1d0618b71a092534084c2498e94fe718')
  assert.equal(d2base.member_notification_texts_problem.md5, 'c310527f7d137dbb2117ac49f897d547')
})

test('㉔ 닫힌 주문 보호: apply·취소 처리 대체 경로·resolve 원문에 closed_without_grant_at 검사와 late_payment 검사가 있음', () => {
  const late = "e.kind = 'late_payment' AND e.ref_id = v_order.id"
  const apply = body('apply_market_pass_feedback')
  assert.match(apply, /IF v_order\.closed_without_grant_at IS NOT NULL THEN\n[^;]*;\n\s+RETURN jsonb_build_object\('result', 'closed_order_feedback'/, 'apply ⑷')
  assert.match(apply, /IF EXISTS \(SELECT 1 FROM public\.withdrawn_member_record_events e\n\s+WHERE e\.user_id = v_order\.user_id AND e\.kind = 'late_payment' AND e\.ref_id = v_order\.id\) THEN\n\s+RETURN jsonb_build_object\('result', 'withdrawn_member_hold'/, 'apply ⑸')
  const raw = fn('process_market_pass_cancellation').body
  const fallback = noComments(raw.slice(indexOrFail(raw, '-- 처리 중 예외 대체 경로')))
  assert.ok(fallback.includes('IF v_order.closed_without_grant_at IS NOT NULL THEN'), '대체 경로: 닫힌 주문')
  assert.ok(fallback.includes(late), '대체 경로: 탈퇴 보류')
  assert.ok(fallback.indexOf(late) < fallback.indexOf('IF v_order.closed_without_grant_at IS NOT NULL THEN'))
  const resolve = body('resolve_market_pass_order_review')
  assert.match(resolve, /IF v_order\.closed_without_grant_at IS NOT NULL THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'PASS_REVIEW_ORDER_CLOSED'\);/)
  assert.ok(resolve.includes(late))
})

test('㉕ M2(와 M3)에 REFERENCES public.profiles 0건 — 새 표 5개의 profiles FK 는 M4 에만', () => {
  assert.doesNotMatch(noComments(M2), /REFERENCES public\.profiles/)
  assert.doesNotMatch(noComments(M3), /REFERENCES public\.profiles/)
  const targets = [...noComments(M2).matchAll(/REFERENCES public\.([a-z_]+)/g)].map((m) => m[1])
  assert.ok(targets.length > 0 && targets.every((name) => name.startsWith('market_pass_')), 'M2 FK 는 새 표끼리만')
  const fks = [...noComments(M4).matchAll(/ALTER TABLE public\.(\w+) +ADD CONSTRAINT (\w+) +FOREIGN KEY \(user_id\) REFERENCES public\.profiles\(id\) ON DELETE (RESTRICT|CASCADE);/g)]
    .map((m) => `${m[1]} ${m[3]}`)
  assert.deepEqual(fks, ['market_pass_orders RESTRICT', 'market_pass_grants CASCADE', 'market_pass_refund_requests RESTRICT',
    'market_pass_checkout_acks RESTRICT', 'market_pass_reminders CASCADE'])
  assert.equal((noComments(M4).match(/REFERENCES public\.profiles/g) ?? []).length, 5)
})

const OPEN = "('requested', 'processing', 'retryable_failed', 'manual_required')"
const OPEN_ARRAY = "ARRAY['requested', 'processing', 'retryable_failed', 'manual_required']"
const regionsOf = (name) => markerRegions(fn(name).def)

test('㉗ 열린 작업 상태 집합 = (requested, processing, retryable_failed, manual_required) — 유일 인덱스·취소 처리·finalize·탈퇴 판정·판정 함수·회수·격리 해제', () => {
  assert.ok(noComments(M2).includes(`CREATE UNIQUE INDEX market_pass_refund_requests_one_open ON public.market_pass_refund_requests (grant_id)\n  WHERE status IN ${OPEN};`))
  const cancel = body('process_market_pass_cancellation')
  assert.ok(cancel.includes(`v_open text[] := ${OPEN_ARRAY};`))
  assert.ok((cancel.match(/r\.status = ANY \(v_open\)/g) ?? []).length >= 2, '본 경로·대체 경로 모두 v_open')
  assert.ok(body('finalize_market_pass_refund').includes(`IF v_request.status NOT IN ${OPEN} OR v_request.origin <> 'member_request' THEN`))
  assert.ok(body('get_market_pass_refund_eligibility').includes(`WHERE r.grant_id = v_grant.id AND r.status IN ${OPEN};`))
  assert.ok(body('admin_revoke_market_pass').includes(`WHERE r.grant_id = v_grant.id AND r.status IN ${OPEN}) THEN`))
  assert.equal(body('release_market_pass_hold').split(`WHERE r.grant_id = p_grant_id AND r.status IN ${OPEN};`).length, 3)
  // member_withdrawal_facts 의 [32번] 구역(passRefunds·환불 가능 기간)
  const facts = regionsOf('member_withdrawal_facts').map(regionCode).join('\n')
  assert.ok(facts.includes(`WHERE r.user_id = p_user_id AND r.status IN ${OPEN};`), 'passRefunds')
  assert.ok(facts.includes(`WHERE r.grant_id = g.id AND r.status IN ${OPEN})`), 'refundPeriodOpen')
  // 이 묶음의 원문(M2·M3 회원권 함수 + 표지 구역)에서 'requested' 와 'retryable_failed' 를 함께 담은 네 칸 목록은 모두 정본
  const own = [...NEW_M2.map(body), ...NEW_M3.map(body), ...REDEFINED_M3.flatMap((name) => regionsOf(name).map(regionCode))].join('\n')
  for (const m of own.matchAll(/(?:IN \(|ARRAY\[)('[a-z_]+'(?:, '[a-z_]+')*)[)\]]/g)) {
    const items = m[1].split(', ')
    if (items.includes("'requested'") && items.includes("'retryable_failed'") && items.length === 4) assert.equal(m[1], OPEN.slice(1, -1), m[0])
  }
})

test("㉗ 'pending_review' 없음(회원권 함수·표지 구역 — 바탕 충전 줄은 뺌), rejected·withdrawn 은 각 함수에서만 상태로 씀, origin 셋, 옛 이름 0건, Q32 support_ticket 0건", () => {
  const own = [...NEW_M2.map((name) => fn(name).body), ...NEW_M3.map((name) => fn(name).body),
    ...REDEFINED_M3.flatMap((name) => regionsOf(name).map((r) => r.text))].join('\n')
  assert.ok(!own.includes('pending_review'))
  // 뺀 바탕 줄(충전 refund_requests 상태 목록)은 표지 구역 밖에 그대로
  const factsDef = fn('member_withdrawal_facts').def
  const chargeLine = "WHERE rr.user_id = p_user_id AND rr.status IN ('pending_review', 'processing', 'retryable_failed', 'manual_review');"
  const at = indexOrFail(factsDef, chargeLine)
  assert.ok(!regionsOf('member_withdrawal_facts').some((r) => r.start < at && at < r.end), '충전 줄은 표지 구역 밖')
  // 상태 쓰기: rejected 는 거절 함수에서만, withdrawn 은 철회 함수에서만(읽기 조건·전이 표는 제외)
  const writers = (state) => [...NEW_M2, ...NEW_M3].filter((name) => new RegExp(`SET status = '${state}'|VALUES \\([^;]*'${state}'`).test(body(name)))
  assert.deepEqual(writers('rejected'), ['reject_market_pass_refund_request'])
  assert.deepEqual(writers('withdrawn'), ['withdraw_market_pass_refund_request'])
  for (const [state, allowed] of [['rejected', ['reject_market_pass_refund_request', 'guard_market_pass_refund_request_mutation', 'get_market_pass_status']],
    ['withdrawn', ['withdraw_market_pass_refund_request', 'guard_market_pass_refund_request_mutation', 'get_market_pass_status']]]) {
    const users = [...NEW_M2, ...NEW_M3].filter((name) => body(name).includes(`'${state}'`))
    assert.deepEqual(users.filter((name) => !allowed.includes(name)), [], `${state} 를 쓰는 함수`)
  }
  assert.ok(noComments(M2).includes("('requested', 'processing', 'retryable_failed', 'manual_required', 'completed', 'dismissed', 'rejected', 'withdrawn')"), '작업 표 CHECK')
  // 거절 함수의 경고 확인·콘솔 확인·사유 검사
  const reject = body('reject_market_pass_refund_request')
  assert.match(reject, /IF v_eligible AND p_eligible_acknowledged IS NOT TRUE THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'PASS_REFUND_REJECT_ACK_REQUIRED'/)
  assert.match(reject, /IF p_provider_not_cancelled_confirmed IS NOT TRUE THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED'\);/)
  assert.match(reject, /IF cardinality\(public\.member_facing_text_pii_hits\(v_reason\)\) > 0 THEN/)
  // origin 문자열은 셋뿐
  const sql = noComments(M2 + M3)
  assert.ok(sql.includes("origin text NOT NULL CHECK (origin IN ('member_request', 'external_cancel', 'partial_cancel'))"))
  const origins = new Set([...sql.matchAll(/origin\s*(?:=|<>)\s*'([a-z_]+)'|origin IN \(([^)]*)\)/g)]
    .flatMap((m) => (m[1] ? [m[1]] : [...m[2].matchAll(/'([a-z_]+)'/g)].map((x) => x[1]))))
  assert.deepEqual([...origins].sort(), ['external_cancel', 'member_request', 'partial_cancel'])
  assert.doesNotMatch(sql, /owner_refund/)
  // 7판 이름: 회원 요청 함수는 있고, 옛 이름은 없음
  assert.ok(F2.request_market_pass_refund)
  for (const [name, text] of Object.entries(ALL_FILES)) {
    assert.doesNotMatch(text, /claim_market_pass_refund|reject_market_pass_refund\(|close_market_pass_refund_request/, name)
  }
  // Q32 걷어냄: 이 묶음 원문(바탕 facts 의 문의 보관 줄은 뺌)에 support_ticket 0건
  assert.doesNotMatch(noComments(M2), /support_ticket/)
  assert.ok(!own.includes('support_ticket'))
})

test('㉘ resolve 순서: NOT_PENDING → 닫힌 주문 → late_payment(동작 조건 없이) 가 모든 동작 분기보다 앞, 허용 목록 = 5-2, cancel_handled·paid_confirmed 가드', () => {
  const text = body('resolve_market_pass_order_review')
  const notPending = indexOrFail(text, "IF v_order.status <> 'manual_review' THEN\n    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_NOT_PENDING');")
  const closed = indexOrFail(text, "RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_ORDER_CLOSED');")
  const late = indexOrFail(text, "IF EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e\n              WHERE e.user_id = v_order.user_id AND e.kind = 'late_payment' AND e.ref_id = v_order.id) THEN\n    RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');")
  const firstAction = indexOrFail(text, "p_action = '")
  assert.ok(notPending < closed && closed < late && late < firstAction, '공통 거절이 동작 분기보다 앞')
  assert.ok(!text.slice(text.indexOf('BEGIN'), late).replace(/p_action NOT IN \('paid_confirmed', 'unpaid_confirmed', 'cancel_handled'\)/, '').includes('p_action'),
    'late_payment 검사는 p_action 조건 없이')
  // 세 동작의 failure_code 허용 목록 = 계획 5-2
  const planRow = PLAN.split('\n').find((line) => line.startsWith('| `resolve_market_pass_order_review('))
  const planList = (action) => [...planRow.match(new RegExp('• \\*\\*`' + action + '`\\*\\*[^∈]*∈ \\(([^)]*)\\)'))[1].matchAll(/`([A-Z_]+)`/g)].map((m) => m[1])
  const paidAt = indexOrFail(text, "IF p_action = 'paid_confirmed' THEN\n    IF v_order.failure_code")
  const unpaidAt = indexOrFail(text, "ELSIF p_action = 'unpaid_confirmed' THEN")
  const handledAt = text.indexOf('\n  ELSE\n', unpaidAt)
  assert.ok(handledAt > unpaidAt, 'cancel_handled 분기')
  const paid = text.slice(paidAt, unpaidAt)
  const unpaid = text.slice(unpaidAt, handledAt)
  const handled = text.slice(handledAt, indexOrFail(text, 'PERFORM public.market_pass_resolve_order_alerts('))
  const sqlList = (part) => [...part.match(/failure_code NOT IN\s*\(([^)]*)\)/)[1].matchAll(/'([A-Z_]+)'/g)].map((m) => m[1])
  assert.deepEqual(sqlList(paid), planList('paid_confirmed'))
  assert.deepEqual(sqlList(unpaid), planList('unpaid_confirmed'))
  assert.deepEqual(sqlList(handled), planList('cancel_handled'))
  // cancel_handled: 기간 있음 거절(공통), 대표 검사, 직원 통과 조건 = 해제 안 된 승인취소 표식 AND cancelled AND provider_admin_cancel
  assert.ok(text.indexOf("RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_HAS_GRANT');") > 0)
  assert.match(text, /IF v_order\.grant_id IS NOT NULL THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'PASS_REVIEW_HAS_GRANT'\);/)
  assert.ok(text.includes('v_cancel_marker := v_order.cancel_feedback_at IS NOT NULL AND v_order.cancel_marker_dismissed_at IS NULL;'))
  assert.ok(handled.includes("IF NOT v_is_owner AND NOT (v_cancel_marker AND p_console_result = 'cancelled' AND p_external_method = 'provider_admin_cancel') THEN\n      RETURN jsonb_build_object('ok', false, 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');"))
  const staff = statementAt(handled, handled.indexOf('IF NOT v_is_owner'))
  assert.ok(!staff.includes('partial_cancel_feedback_at'), '부분취소 표식은 직원 통과 조건에 없음')
  // 기간 refunded·작업 INSERT 없음
  assert.doesNotMatch(text, /UPDATE public\.market_pass_grants|INSERT INTO public\.market_pass_refund_requests|'refunded'/)
  // paid_confirmed: 통보 없는 결제(paid_feedback_at IS NULL)는 대표만, 부여 호출은 EXCEPTION 블록 밖
  assert.match(paid, /IF v_order\.paid_feedback_at IS NOT NULL THEN[\s\S]*?ELSE\s+IF NOT v_is_owner THEN\n\s+RETURN jsonb_build_object\('ok', false, 'code', 'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY'\);/)
  assert.ok(paid.includes('v_fulfill := public.market_pass_fulfill_order_internal(v_order.id);'))
  assert.doesNotMatch(text, /EXCEPTION WHEN/, '부여 예외를 잡지 않음')
  // 격리 해제는 대표만
  assert.ok(body('release_market_pass_hold').includes("market_pass_actor_allowed(p_actor, 'owner')"))
  // 탈퇴 보류 닫기: 계좌이체 분기는 승인취소 표식 없음·부분취소 처리 확인, 그 밖 방법은 승인취소 처리 전이면 CANCEL_PENDING
  const close = body('close_withdrawn_member_market_pass_order')
  const bank = close.slice(indexOrFail(close, "IF p_external_method = 'bank_transfer' THEN"), indexOrFail(close, "  ELSE\n    IF v_order.cancel_feedback_at IS NULL OR v_order.cancel_processed_at IS NULL THEN"))
  assert.ok(bank.includes('AND v_order.cancel_feedback_at IS NULL) THEN'))
  assert.ok(bank.includes('v_order.partial_cancel_processed_at IS NULL'))
  assert.match(close, /  ELSE\n    IF v_order\.cancel_feedback_at IS NULL OR v_order\.cancel_processed_at IS NULL THEN\n      RETURN jsonb_build_object\('ok', false, 'code', 'PASS_HELD_ORDER_CANCEL_PENDING'\);/)
})

test('㉙ 대표 전용 함수 8개에 market_pass_actor_allowed(p_actor, \'owner\'), finalize 를 DB 에서 부르는 곳은 취소 처리뿐, 모든 UPDATE·DELETE 에 WHERE(safeupdate)', () => {
  for (const name of ['admin_refund_market_pass', 'reject_market_pass_refund_request', 'retry_market_pass_refund', 'complete_manual_market_pass_refund',
    'close_withdrawn_member_market_pass_order', 'admin_revoke_market_pass', 'release_market_pass_hold', 'confirm_market_pass_cancel_request']) {
    assert.ok(body(name).includes("IF NOT public.market_pass_actor_allowed(p_actor, 'owner') THEN"), name)
  }
  const callers = Object.keys({ ...F2, ...F3 }).filter((name) => name !== 'finalize_market_pass_refund' && body(name).includes('finalize_market_pass_refund('))
  assert.deepEqual(callers, ['process_market_pass_cancellation'])
  for (const name of Object.keys({ ...F2, ...F3 })) {
    const text = body(name)
    for (const m of text.matchAll(/\b(UPDATE public\.[a-z_]+|DELETE FROM public\.[a-z_]+)/g)) {
      assert.match(statementAt(text, m.index), /\bWHERE\b/, `${name}: ${m[1]} 에 WHERE`)
    }
  }
  const snapshot = fn('market_pass_health_snapshot')
  assert.match(snapshot.head, /\bSTABLE\b/)
  assert.doesNotMatch(noComments(snapshot.body), /\b(INSERT INTO|UPDATE public|DELETE FROM)\b/)
})

test('㉙ 점검 격리: enforce 의 [32번] 구역은 대입 한 줄 말고 모두 바깥 BEGIN … EXCEPTION WHEN OTHERS 안, 스냅숏·판매 끄기·경보·해소가 각자 하위 블록, 다시 던지지 않음, lock_timeout 2초·되돌림', () => {
  const text = fn('enforce_payment_reconciliation_health').def
  const regions = markerRegions(text)
  const ret = text.lastIndexOf('RETURN jsonb_build_object(')
  const firstBegin = text.indexOf('\nBEGIN\n')
  const main = regions.filter((r) => r.start > firstBegin && r.end <= ret)
  assert.equal(main.length, 1)
  const region = main[0].text
  const blocks = blocksOf(region)
  const outer = blocks[0]
  assert.equal(outer.handlerKind, 'EXCEPTION WHEN OTHERS THEN')
  assert.ok(blocks.every((b) => b === outer || (outer.begin < b.begin && b.end < outer.end)), '모든 블록이 바깥 블록 안')
  const before = noComments(region.slice(0, outer.begin)).split('\n').map((l) => l.trim()).filter(Boolean)
  assert.deepEqual(before, ["v_saved_lock_timeout := current_setting('lock_timeout');"])
  assert.deepEqual(noComments(region.slice(outer.end)).split('\n').map((l) => l.trim()).filter(Boolean), [])
  for (const block of blocks) {
    assert.equal(block.handlerKind, 'EXCEPTION WHEN OTHERS THEN', '모든 하위 블록이 WHEN OTHERS 로 잡음')
    assert.ok(!reRaises(handlerText(region, block)), '처리부에서 다시 던지지 않음')
  }
  const subBlock = (needle) => {
    const at = indexOrFail(region, needle)
    const around = blocksAround(blocks, at)
    assert.ok(around.length >= 2 && around[0] !== outer, `${needle}: 하위 블록 안`)
    assert.ok(around[0].handler < 0 || at < around[0].handler, `${needle}: 처리부가 아닌 본문`)
    return around[0]
  }
  const snap = subBlock('v_pass := public.market_pass_health_snapshot();')
  assert.equal(region.split('market_pass_health_snapshot(').length, 2, '스냅숏 호출 한 곳')
  for (const m of region.matchAll(/\(v_pass ->> '[a-z_]+'\)::(boolean|integer)/g)) {
    const around = blocksAround(blocks, m.index)
    assert.ok(around.length >= 2 && around[0] !== outer, `${m[0]}: 하위 블록 안`)
  }
  const stop = subBlock('UPDATE public.payment_runtime_config')
  const loopAlert = subBlock("PERFORM public.record_payment_alert(v_alert ->> 'code'")
  const failAlert = subBlock("PERFORM public.record_payment_alert(\n          CASE WHEN COALESCE((v_pass ->> 'retryable')::boolean, false) THEN 'PASS_HEALTH_CHECK_RETRYABLE'")
  const resolve = subBlock('UPDATE public.payment_reconciliation_alerts a')
  for (const other of [stop, loopAlert, failAlert, resolve]) assert.notEqual(other, snap, '스냅숏과 다른 하위 블록')
  // lock_timeout: 스냅숏 블록 앞 2초, 그 블록 뒤 되돌림
  const set2s = indexOrFail(region, "PERFORM set_config('lock_timeout', '2s', true);")
  const restore = indexOrFail(region, "PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);")
  assert.ok(set2s < snap.begin && snap.end < restore)
})

test('㉙ enforce 의 jsonb_array_elements( 가 자기 하위 블록 안에 있음(14-1 ㉙ 6판)',
  () => {
    const region = markerRegions(fn('enforce_payment_reconciliation_health').def)
      .find((r) => r.text.includes('market_pass_health_snapshot(')).text
    const blocks = blocksOf(region)
    const around = blocksAround(blocks, indexOrFail(region, 'jsonb_array_elements('))
    assert.ok(around.length >= 2, 'jsonb_array_elements( 가 하위 블록 안')
  })

test('㉙ 재개 점검: 스냅숏 호출은 BEGIN … EXCEPTION WHEN OTHERS 안에만·처리부에 다시 던짐 없음·lock_timeout 2초/되돌림, RETURN·DECLARE 구역에 :: ·함수 호출 없음', () => {
  for (const name of ['enforce_payment_reconciliation_health', 'payapp_sales_resume_blockers']) {
    const text = fn(name).def
    const blocks = blocksOf(text.slice(text.indexOf('AS $function$')))
    const offset = text.indexOf('AS $function$')
    const calls = [...text.matchAll(/market_pass_health_snapshot\(/g)]
    assert.equal(calls.length, 1, name)
    for (const call of calls) {
      const around = blocksAround(blocks, call.index - offset)
      assert.ok(around.length >= 1, `${name}: 스냅숏 호출이 블록 안`)
      // 호출을 감싼 가장 안쪽 블록이 WHEN OTHERS 로 잡고(본문 쪽), 그 처리부와 바깥 회원권 블록 처리부가 다시 던지지 않음
      assert.equal(around[0].handlerKind, 'EXCEPTION WHEN OTHERS THEN', name)
      assert.ok(call.index - offset < around[0].handler, `${name}: 처리부가 아닌 본문`)
      for (const block of around.filter((b) => b.handlerKind)) {
        assert.ok(!reRaises(handlerText(text.slice(offset), block)), `${name}: 처리부에서 다시 던지지 않음`)
      }
      const set2s = text.lastIndexOf("PERFORM set_config('lock_timeout', '2s', true);", call.index)
      const restore = text.indexOf("PERFORM set_config('lock_timeout', v_saved_lock_timeout, true);", call.index)
      assert.ok(set2s > 0 && restore > around[0].end + offset, `${name}: 2초 → 호출 → 블록 끝 → 되돌림`)
    }
    // RETURN·DECLARE 쪽 [32번] 구역: 형 변환·함수 호출 없음(바깥 블록 밖이라 오류를 잡지 못함)
    const ret = text.lastIndexOf('RETURN jsonb_build_object(')
    const firstBegin = text.indexOf('\nBEGIN\n')
    const outside = markerRegions(text).filter((r) => r.end <= firstBegin || r.start > ret)
    assert.equal(outside.length, 2, `${name}: DECLARE·RETURN 구역`)
    for (const region of outside) {
      const code = regionCode(region)
      assert.ok(!code.includes('::'), `${name}: ${code}`)
      assert.doesNotMatch(code, /[a-z_]\s*\(/, `${name}: 함수 호출 ${code}`)
    }
  }
})

test('㉙ 바탕 대조: 재정의 3개를 6-7 순서(⑴ 원래 줄 접두어 벗김 → ⑵ 구역 삭제 → ⑶ 표지 삭제)로 되돌리면 바탕(M3 down 원문 = 운영 지문) 과 글자까지 같음 — 순서 자기 점검 포함', () => {
  const base = functionsOf(D3)
  const expected = { enforce_payment_reconciliation_health: 'e563ade9c072b09e26844b655e918755', payapp_sales_resume_blockers: 'edbb1eb553719198ffa9f9bc0d3aca4c',
    member_withdrawal_facts: '5515bae5fb739403517db0a5c44bf0a7' }
  for (const name of REDEFINED_M3) {
    assert.equal(base[name].md5, expected[name], `${name} 바탕 = 운영 지문`)
    const restored = restoreBase(fn(name).def)
    assert.equal(restored, base[name].def, name)
    assert.equal(md5(restored), expected[name])
    assert.ok(regionsOf(name).length >= 2, `${name}: 표지 구역`)
  }
  // 충전 refund_requests 상태 목록이 바탕 그대로
  assert.ok(base.member_withdrawal_facts.def.includes("rr.status IN ('pending_review', 'processing', 'retryable_failed', 'manual_review')"))
  // 자기 점검: 원래 줄 하나를 둔 표본에서 순서를 바꾸면(⑵ 를 먼저) 바탕과 달라짐
  const sample = 'a\n-- [32번] 시작\n-- [32번 원래] b\nc\n-- [32번] 끝\nd'
  assert.equal(restoreBase(sample), 'a\nb\nd')
  const wrongOrder = (text) => {
    const out = []
    let inside = false
    for (const line of text.split('\n')) {
      if (line === '-- [32번] 시작') { inside = true; continue }
      if (line === '-- [32번] 끝') { inside = false; continue }
      if (inside) continue
      out.push(line.startsWith('-- [32번 원래] ') ? line.slice('-- [32번 원래] '.length) : line)
    }
    return out.join('\n')
  }
  assert.notEqual(wrongOrder(sample), 'a\nb\nd')
  // M3 VERIFY 도 같은 순서로 다시 잰다
  const verify = doBlock(M3, 'verify_market_pass_payment_hooks')
  assert.ok(verify.includes("SELECT string_agg(CASE WHEN l.line LIKE '-- [32번 원래] %' THEN substr(l.line, char_length('-- [32번 원래] ') + 1) ELSE l.line END, E'\\n' ORDER BY l.n)"))
  assert.ok(verify.includes("AND (l.starts = l.ends OR l.line LIKE '-- [32번 원래] %');"))
})
