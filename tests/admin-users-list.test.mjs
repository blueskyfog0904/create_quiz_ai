import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { load, createFakeAdmin, op } from './helpers/market-images-harness.mjs'

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8')
const listPagination = load('src/lib/list-pagination.ts')

const profile = (index) => ({
  id: `00000000-0000-4000-8000-${String(index).padStart(12, '0')}`,
  email: `user${index}@example.com`, display_tag: `T${String(index).padStart(3, '0')}`, phone: null, organization: null,
  role: null, is_admin: false, provider: 'email', created_at: '2026-11-01T00:00:00Z',
})

// total: 조건에 맞는 전체 회원 수, sources: credit_sources 응답, sourcesError: 잔액 조회 오류
function loadUsers({ total = 0, sources = [], sourcesError = null, rpc } = {}) {
  const queries = []
  const { client } = createFakeAdmin(({ table, ops }) => {
    queries.push({ table, ops })
    if (table === 'profiles') {
      const select = op(ops, 'select')
      if (select[2]?.head) return { count: total, error: null }
      const [, from, to] = op(ops, 'range')
      if (from >= total && total > 0) return { data: null, count: null, error: { code: 'PGRST103', message: 'Requested range not satisfiable' } }
      const rows = Array.from({ length: Math.max(0, Math.min(to, total - 1) - from + 1) }, (_, offset) => profile(from + offset))
      return { data: rows, count: total, error: null }
    }
    if (table === 'credit_sources') {
      return sourcesError ? { data: null, error: { message: sourcesError } } : { data: sources, error: null }
    }
    return { data: [], error: null }
  }, { rpc })
  const errors = []
  const users = load('src/lib/admin-users-server.ts', {
    '@/lib/supabase/bypass': { createAdminClient: () => client },
    '@/lib/list-pagination': listPagination,
  }, errors)
  return { users, queries, errors }
}

test('목록은 화면에 쓰는 컬럼만 읽고, 서버에서 페이지를 나눈다', async () => {
  const { users, queries } = loadUsers({ total: 45 })
  const result = await users.listAdminUsers({ page: '2', pageSize: '20' })
  assert.equal(result.totalCount, 45)
  assert.equal(result.page, 2)
  assert.equal(result.totalPages, 3)
  assert.equal(result.users.length, 20)
  assert.equal(result.users[0].email, 'user20@example.com')
  const select = op(queries.find((query) => query.table === 'profiles').ops, 'select')
  assert.equal(select[1], 'id, email, display_tag, phone, organization, role, is_admin, provider, created_at, withdrawn_at')
  assert.deepEqual(op(queries.find((query) => query.table === 'profiles').ops, 'range'), ['range', 20, 39])
})

test('마지막 페이지를 넘는 요청은 마지막 페이지로 맞춘다', async () => {
  const { users } = loadUsers({ total: 45 })
  const result = await users.listAdminUsers({ page: '99' })
  assert.equal(result.page, 3)
  assert.equal(result.users.length, 5)
  assert.equal(result.users[0].email, 'user40@example.com')
})

test('검색은 이메일·전화·소속에서 찾고, 와일드카드 문자는 글자 그대로 취급한다', async () => {
  const { users, queries } = loadUsers({ total: 1 })
  const result = await users.listAdminUsers({ q: '  50%_a\\b  ' })
  assert.equal(result.query, '50%_a\\b')
  // profiles에는 name 컬럼이 없다
  assert.doesNotMatch(users.buildAdminUserSearchFilter('x'), /name\.ilike/)
  const filter = op(queries.find((query) => query.table === 'profiles').ops, 'or')[1]
  assert.equal(filter, ['email', 'phone', 'organization'].map((column) => `${column}.ilike.${JSON.stringify('%50\\%\\_a\\\\b%')}`).join(','))
  assert.equal(users.buildAdminUserSearchFilter('a,b(c)'), ['email', 'phone', 'organization'].map((column) => `${column}.ilike."%a,b(c)%"`).join(','))
  // 검색어가 없으면 조건을 걸지 않는다
  const plain = loadUsers({ total: 1 })
  await plain.users.listAdminUsers({})
  assert.equal(op(plain.queries.find((query) => query.table === 'profiles').ops, 'or'), undefined)
})

test('잔액은 사용 중이고 만료되지 않은 원천의 남은 수량 합이다(원천이 없으면 0)', async () => {
  const first = profile(0).id
  const { users, queries } = loadUsers({
    total: 2,
    sources: [{ user_id: first, remaining_credits: 300 }, { user_id: first, remaining_credits: 50 }, { user_id: first, remaining_credits: null }],
  })
  const result = await users.listAdminUsers({})
  assert.deepEqual(result.users.map((user) => user.credit_balance), [350, 0])
  const ops = queries.find((query) => query.table === 'credit_sources').ops
  assert.deepEqual(op(ops, 'eq'), ['eq', 'status', 'active'])
  assert.deepEqual(op(ops, 'gt'), ['gt', 'remaining_credits', 0])
  assert.match(op(ops, 'or')[1], /^expires_at\.is\.null,expires_at\.gt\.\d{4}-/)
  assert.deepEqual(op(ops, 'in')[2], [first, profile(1).id])
})

test('잔액을 읽지 못하면 0이 아니라 null(확인 불가)로 돌려주고 목록은 그대로 보여 준다', async () => {
  const { users, errors } = loadUsers({ total: 2, sourcesError: 'boom' })
  const result = await users.listAdminUsers({})
  assert.equal(result.users.length, 2)
  assert.deepEqual(result.users.map((user) => user.credit_balance), [null, null])
  assert.equal(errors.length, 1)
})

test('회원이 없으면 잔액 조회를 하지 않는다', async () => {
  const { users, queries } = loadUsers({ total: 0 })
  const result = await users.listAdminUsers({ q: '없는사람' })
  assert.deepEqual(result.users, [])
  assert.equal(result.totalCount, 0)
  assert.equal(queries.some((query) => query.table === 'credit_sources'), false)
})

test('화면: 없는 표·전체 컬럼 조회·화면 안 검색·고정 페이지 버튼이 없고, 서버 결과를 그대로 그린다', () => {
  const page = read('src/app/(admin)/admin/users/page.tsx')
  assert.doesNotMatch(page, /user_credits|select\('\*'|\.limit\(20\)/)
  assert.match(page, /await requireAdminPagePermission\('members\.view'\)/)
  // 12번: '정지 중만 보기'(suspended=1)도 서버가 고른다.
  assert.match(page, /listAdminUsers\(\{ q: params\?\.q, page: params\?\.page, pageSize: params\?\.pageSize, suspended: params\?\.suspended \}\)/)

  const client = read('src/app/(admin)/admin/users/users-client.tsx')
  assert.doesNotMatch(client, /useState\(initialUsers\)|users\.filter\(|1 \/ 1/)
  assert.match(client, /<StudioListPagination/)
  assert.match(client, /router\.push\(buildHref\(\{ q: search\.trim\(\) \|\| null, page: 1 \}\)\)/)
  assert.match(client, /user\.credit_balance === null \? '잔액 확인 불가'/)
  assert.match(client, /onSuccess=\{\(\) => router\.refresh\(\)\}/)
  assert.match(client, /query \|\| suspendedOnly \? '검색 결과가 없습니다\.' : '가입한 사용자가 없습니다\.'/)
})

test('메일 인증 대기: 이 페이지 회원 id 로 DB 함수에 묻고, 결과에 든 회원만 표시한다', async () => {
  const calls = []
  const { users } = loadUsers({
    total: 2,
    rpc: (name, args) => { calls.push({ name, args }); return { data: [profile(1).id], error: null } },
  })
  const result = await users.listAdminUsers({})
  assert.deepEqual(result.users.map((user) => user.email_unconfirmed), [false, true])
  assert.deepEqual(calls, [{ name: 'unconfirmed_signup_user_ids', args: { p_user_ids: [profile(0).id, profile(1).id] } }])
})

test('메일 인증 여부를 못 읽으면(DB 함수 적용 전 등) null 로 두고 목록은 그대로 보여 준다', async () => {
  const { users, errors } = loadUsers({ total: 2, rpc: () => ({ data: null, error: { code: 'PGRST202', message: 'function not found' } }) })
  const result = await users.listAdminUsers({})
  assert.equal(result.users.length, 2)
  assert.deepEqual(result.users.map((user) => user.email_unconfirmed), [null, null])
  assert.equal(errors.length, 1)
  const client = read('src/app/(admin)/admin/users/users-client.tsx')
  assert.match(client, /\{user\.email_unconfirmed && \(\s*<AdminStatusBadge label="메일 인증 대기"/)
})

test('정리 마이그레이션: 7일·매일 1회, 인증 전·로그인 없음·이메일만·관리자 아님, 재발송 시각 기준, 권한 제한', () => {
  const sql = read('supabase/migrations/20270101100000_unconfirmed_signup_cleanup.sql')
  assert.match(sql, /'unconfirmed-signup-cleanup-daily',\s*'40 18 \* \* \*',\s*\$cron\$SELECT public\.purge_unconfirmed_signups\(7\);\$cron\$/)
  const purge = sql.slice(sql.indexOf('CREATE FUNCTION public.purge_unconfirmed_signups'), sql.indexOf('$fn_purge_unconfirmed_signups$;'))
  for (const rule of [/u\.email_confirmed_at IS NULL/, /u\.last_sign_in_at IS NULL/, /u\.invited_at IS NULL/,
    /GREATEST\(u\.created_at, COALESCE\(u\.confirmation_sent_at, u\.created_at\), COALESCE\(u\.recovery_sent_at, u\.created_at\)\) < v_cutoff/,
    /i\.provider = 'email'/, /i\.provider <> 'email'/, /p\.is_admin IS TRUE/, /EXCEPTION WHEN OTHERS THEN/, /SET lock_timeout TO '3s'/]) {
    assert.match(purge, rule)
  }
  // 삭제 문에서 조건을 다시 본다
  assert.match(purge, /DELETE FROM auth\.users u\s+WHERE u\.id = v_id\s+AND u\.email_confirmed_at IS NULL\s+AND u\.last_sign_in_at IS NULL/)
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.purge_unconfirmed_signups\(integer\) FROM PUBLIC, anon, authenticated, service_role;/)
  assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION public\.purge_unconfirmed_signups/)
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.unconfirmed_signup_user_ids\(uuid\[\]\) TO service_role;/)
  // 대시보드 보고 함수는 21번 금지어(email 등)를 본문에 쓰지 않는다
  const report = sql.slice(sql.indexOf('CREATE OR REPLACE FUNCTION public.report_activity_daily'), sql.indexOf('$fn_report_activity_daily$;', sql.indexOf('CREATE OR REPLACE FUNCTION public.report_activity_daily') + 200))
  assert.doesNotMatch(report.slice(report.indexOf('AS $fn_report_activity_daily$')), /email|phone|display_tag|payment_orders/)
  assert.equal((report.match(/unconfirmed_signup_user_ids\(NULL\)/g) ?? []).length, 2)
  const down = read('supabase/rollback/20270101100000_unconfirmed_signup_cleanup_down.sql')
  assert.match(down, /cron\.unschedule/)
  assert.match(down, /DROP FUNCTION IF EXISTS public\.purge_unconfirmed_signups\(integer\);/)
  assert.doesNotMatch(down, /unconfirmed_signup_user_ids\(NULL\)/)
})
