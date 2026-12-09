// 32번 묶음(연간 회원권) 리허설 생성기(계획 docs/plan-bundle32-annual-pass.md 8판 13-4·14-3 — 29·30번 방식: 생성기 + --check 계약 시험).
//   node supabase/scripts/bundle32_rehearsal/generate.mjs           → 이 폴더의 *.sql 11개를 다시 쓴다
//   node supabase/scripts/bundle32_rehearsal/generate.mjs --check   → 다시 만든 값과 파일이 다르면 실패(계약 시험 tests/bundle32-pass-rehearsal-contract.test.mjs 가 부른다)
// 실행(운영 DB, 대표 승인 뒤 새벽 — 5분 정각(대사·점검 */5)을 피해 한 파일씩):
//   supabase db query --remote --yes -o json --file supabase/scripts/bundle32_rehearsal/<파일>
// 거래(13-4): 파일마다 BEGIN → lock_timeout 2초·transaction_timeout 2.5초 → … → 마지막 문장이 언제나 RAISE EXCEPTION → ROLLBACK.
//   통과면 'RH32_RESULT_ROLLBACK <파일>: 확인 N건 모두 통과 …'(항목 전체가 메시지에 이어 붙는다), 실패면 'RH FAIL [경우] …'.
//   어느 쪽이든 거래는 오류로 끝나므로 실행기가 자동으로 COMMIT 해도 남는 것이 없다.
// 실행기가 문장마다 따로 커밋하는 경우의 방어: 첫 문장 뒤 모든 쓰기는 DO 블록 안에서만 하고, 각 DO 블록은 맨 앞에서 pg_temp.guard() 로
//   'ON COMMIT DROP 임시 표 _rh_ctx 에 적어 둔 이 거래의 txid' 를 확인한다(문장마다 커밋되면 임시 표가 이미 없어 첫 줄에서 멈춘다).
//   M1~M4·down 사본도 파일에 그대로 두지 않고 그 DO 블록 안의 EXECUTE 로만 돌린다.
// 외부 호출 없음: 페이앱·메일·관리자 알림 발송을 부르지 않는다(결제 통보는 함수를 직접 불러 흉내). pg_net 대기열(net.http_request_queue) 행 수가
//   파일 시작 때와 같은지 끝에서 확인한다(관리자 알림 발송 dispatch_admin_events 는 cron 이 커밋된 행만 읽는다 — ROLLBACK 이라 0).
// 계정: @test.com 시험 계정 5개(T1 대표 역할·T2 직원 역할·T3~T5 회원)만 쓴다. 역할은 거래 안에서만 바꾸고(경우마다 되돌림),
//   profiles 를 바꾸는 문장은 @test.com 조건이 있는 pg_temp 도우미 안에만 둔다(생성기가 확인). 표지: 주문 번호 'PAYAPP_PASS_RH32_…',
//   결제번호 '3203203…'(파일 시작 때 운영 기록과 겹치지 않는지 확인), 사유·메모 'rh32 …', 시험 자료 제목 'rh32 리허설 자료 …'.
// 잠금(13-4): 모든 파일이 M1 사본으로 market_download_events·market_items 에 ACCESS EXCLUSIVE 를 ROLLBACK 까지 쥔다(a_apply 는 system_settings 도).
//   profiles FK 사본(M4 전체)은 h·j 만. 파일 끝에서 '기존 표(파일 시작 때 있던 public 표)에 걸린 ShareUpdateExclusive 이상'을 EXPECTED_LOCKS 와 대조한다.
// 경우마다 표지 예외(RH_ISOLATE)로 격리한다 — 경우 안에서 만든 행·바꾼 역할·설정은 그 경우가 끝나면 되돌려진다(PL/pgSQL 예외 블록 = SAVEPOINT).
// 이 생성기가 다루지 못하는 것: 두 세션 동시 실행(C1~C23 — 계약 시험 ⑦과 운영 적용 뒤 두 탭 확인), M5(cron 작업 등록 — 리허설에서 cron.job 을 건드리지 않는다),
//   시행·끄기 스크립트(아직 없음 — j 는 알림 종류 값을 직접 넣고 빼서 흉내), 실제 페이앱 호출(처리기 단위 시험 14-2).
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = join(HERE, '../../..')
const read = (path) => readFileSync(join(ROOT, path), 'utf8')

export const SOURCES = {
  M1: 'supabase/migrations/20270102100000_market_pass_existing_ddl_1.sql',
  M2: 'supabase/migrations/20270102101000_market_pass_core.sql',
  M3: 'supabase/migrations/20270102102000_market_pass_payment_hooks.sql',
  M4: 'supabase/migrations/20270102103000_market_pass_existing_ddl_2.sql',
  D1: 'supabase/rollback/20270102100000_market_pass_existing_ddl_1_down.sql',
  D2: 'supabase/rollback/20270102101000_market_pass_core_down.sql',
  D3: 'supabase/rollback/20270102102000_market_pass_payment_hooks_down.sql',
  D4: 'supabase/rollback/20270102103000_market_pass_existing_ddl_2_down.sql',
}

// 사본이 원본과 다른 곳 ①: 시간 제한 줄(원본마다 정확히 1번). 리허설은 파일 머리의 두 줄(lock 2초·transaction 2.5초)이 정하고,
//   사본은 lock 2초만 다시 건다(statement_timeout·transaction_timeout 을 거래 중간에 다시 걸지 않는다 — 13-4 ㉒).
const SHORT_TIMEOUT = "SET LOCAL lock_timeout = '2s';\nSET LOCAL statement_timeout = '5s';\nSET LOCAL transaction_timeout = '10s';\n"
const CORE_TIMEOUT = "SET LOCAL lock_timeout = '3s';\nSET LOCAL statement_timeout = '60s';\n"
export const TIMEOUT_BLOCKS = {
  M1: SHORT_TIMEOUT, M2: CORE_TIMEOUT, M3: CORE_TIMEOUT, M4: SHORT_TIMEOUT,
  D1: SHORT_TIMEOUT, D2: CORE_TIMEOUT, D3: CORE_TIMEOUT, D4: SHORT_TIMEOUT,
}
export const REHEARSAL_TIMEOUT = "SET LOCAL lock_timeout = '2s';\n"
export const HEAD_TIMEOUT = "SET LOCAL lock_timeout = '2s';\nSET LOCAL transaction_timeout = '2500ms';\n"

// 사본이 원본과 다른 곳 ②: light 사본에서 빼는 구역. from 은 원본에 정확히 1번, to 는 from 뒤 처음 나오는 곳(포함). to 가 null 이면 from 한 줄만.
//   M1 light = system_settings 잠금·정책 2개·정책 VERIFY 를 뺀 것(정책은 클라이언트 쓰기 막기라 함수 시험에 필요 없다 — a_apply 만 만든다, 13-4).
//   M2 light = 'M1 적용됨(열·정책)' 사전 확인을 뺀 것(정책이 없으므로). M4 light = profiles 잠금·FK 5개·FK VERIFY 를 뺀 것(h·j 만 전체 — 13-4).
//   D1 light = 정책 사전 확인·system_settings 잠금·정책 DROP 을 뺀 것(정책 DROP 구역은 a_apply 맨 끝에서 따로 확인).
export const LIGHT_CUTS = {
  M1: [
    { label: 'system_settings 잠금', from: 'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;\n', to: null },
    { label: '정책 2개 만들기', from: '-- 3-3. 화면 세션 직접 쓰기 차단', to: "  WITH CHECK (key <> 'market_pass_content');\n" },
    { label: '정책 VERIFY', from: "  FOREACH v_key IN ARRAY ARRAY['market_pass_policy', 'market_pass_content'] LOOP\n", to: '  END LOOP;\n' },
  ],
  M2: [
    { label: 'M1 적용 확인(정책 포함)', from: '  -- 앞 파일(M1) 적용됨: 열 2개·정책 2개\n',
      to: "    RAISE EXCEPTION 'PRECHECK: M1 (20270102100000) not applied';\n  END IF;\n" },
  ],
  M4: [
    { label: 'profiles 잠금', from: 'LOCK TABLE public.profiles IN SHARE ROW EXCLUSIVE MODE;\n', to: null },
    { label: 'profiles FK 5개', from: 'ALTER TABLE public.market_pass_orders          ADD CONSTRAINT market_pass_orders_user_id_fkey',
      to: 'ALTER TABLE public.market_pass_reminders       ADD CONSTRAINT market_pass_reminders_user_id_fkey       FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;\n' },
    { label: 'FK VERIFY', from: '  -- 정의 문자열은 search_path 에 따라 스키마 이름이 붙기도 해서',
      to: "    RAISE EXCEPTION 'VERIFY: bundle 32 M4 foreign keys';\n  END IF;\n" },
  ],
  D1: [
    { label: '정책 사전 확인', from: "  FOREACH v_key IN ARRAY ARRAY['market_pass_policy', 'market_pass_content'] LOOP\n", to: '  END LOOP;\n' },
    { label: 'system_settings 잠금', from: 'LOCK TABLE public.system_settings IN ACCESS EXCLUSIVE MODE;\n', to: null },
    { label: '정책 DROP', from: 'DROP POLICY system_settings_market_pass_policy_no_client_write ON public.system_settings;\n',
      to: 'DROP POLICY system_settings_market_pass_content_no_client_write ON public.system_settings;\n' },
  ],
}
export const lightMarker = (label) => `-- [rh32 light 사본: ${label} 뺌]\n`

// 이 묶음이 만든 지문(M2·M3 VERIFY 와 같은 값 — 계약 시험이 원본 파일에 있는지 확인)과 바탕 지문(되돌린 뒤 — 2026-12-07 운영 조회)
export const BUNDLE_MD5 = {
  'public.replace_admin_permission_grants(uuid,uuid,jsonb)': '80690faa489e0986ba6e53754b74d3f6',
  'public.member_notification_texts_problem(jsonb)': '10b1a8055ca3a4124242386e50a851c4',
  'public.enforce_payment_reconciliation_health()': '1b54b9575e194b64c9ae4f22f3eae369',
  'public.payapp_sales_resume_blockers()': '02bb9d8204fac54b8cb5c2c9e3506553',
  'public.member_withdrawal_facts(uuid,boolean)': 'cebbff01644aa16ccf81468687d2c9d7',
}
export const BASE_MD5 = {
  'public.replace_admin_permission_grants(uuid,uuid,jsonb)': '1d0618b7',
  'public.member_notification_texts_problem(jsonb)': 'c310527f',
  'public.enforce_payment_reconciliation_health()': 'e563ade9c072b09e26844b655e918755',
  'public.payapp_sales_resume_blockers()': 'edbb1eb553719198ffa9f9bc0d3aca4c',
  'public.member_withdrawal_facts(uuid,boolean)': '5515bae5fb739403517db0a5c44bf0a7',
}

// 파일별 기대 잠금(13-4): 기존 표에 걸린 ShareUpdateExclusive 이상을 표별 가장 강한 단계로(표 이름 순)
const AE = 'AccessExclusiveLock'
const SRE = 'ShareRowExclusiveLock'
const LIGHT_LOCKS = `market_download_events:${AE}, market_items:${AE}`
export const EXPECTED_LOCKS = {
  'a_apply.sql': `market_download_events:${AE}, market_items:${AE}, system_settings:${AE}`,
  'b_order.sql': LIGHT_LOCKS,
  'c_chain.sql': LIGHT_LOCKS,
  'd_download.sql': LIGHT_LOCKS,
  'e_refund.sql': LIGHT_LOCKS,
  'f_cancel.sql': LIGHT_LOCKS,
  'g_health.sql': LIGHT_LOCKS,
  'h_withdrawal_reports.sql': `market_download_events:${AE}, market_items:${AE}, profiles:${SRE}`,
  'i_reminders.sql': LIGHT_LOCKS,
  'j_down.sql': `market_download_events:${AE}, market_items:${AE}, profiles:${AE}`,
  'k_permissions.sql': LIGHT_LOCKS,
}
// 파일의 LOCK 순서(사본·down 사본의 LOCK 문을 실행 순서대로) — 13-1 교착 분석 'market_download_events → market_items → system_settings',
//   M4 'market_download_events → profiles → 새 표'. j 는 맨 앞에서 down 이 잡을 가장 센 단계를 같은 순서로 먼저 잡는다.
const LOCK_M1 = ['public.market_download_events ACCESS EXCLUSIVE', 'public.market_items ACCESS EXCLUSIVE']
const LOCK_M1_FULL = [...LOCK_M1, 'public.system_settings ACCESS EXCLUSIVE']
const LOCK_M4_LIGHT = ['public.market_download_events SHARE ROW EXCLUSIVE',
  'public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,\n  public.market_pass_checkout_acks, public.market_pass_reminders SHARE ROW EXCLUSIVE']
const LOCK_M4_FULL = [LOCK_M4_LIGHT[0], 'public.profiles SHARE ROW EXCLUSIVE', LOCK_M4_LIGHT[1]]
const LOCK_D2 = ['public.market_pass_products, public.market_pass_checkout_acks, public.market_pass_orders, public.market_pass_grants,\n  public.market_pass_refund_requests, public.market_pass_reminders ACCESS EXCLUSIVE']
const LOCK_D4 = ['public.market_download_events ACCESS EXCLUSIVE', 'public.profiles ACCESS EXCLUSIVE',
  'public.market_pass_grants, public.market_pass_orders, public.market_pass_refund_requests,\n  public.market_pass_checkout_acks, public.market_pass_reminders ACCESS EXCLUSIVE']
const LIGHT_ORDER = [...LOCK_M1, ...LOCK_M4_LIGHT]
export const LOCK_ORDER = {
  'a_apply.sql': [...LOCK_M1_FULL, ...LOCK_M4_LIGHT],
  'b_order.sql': LIGHT_ORDER,
  'c_chain.sql': LIGHT_ORDER,
  'd_download.sql': LIGHT_ORDER,
  'e_refund.sql': LIGHT_ORDER,
  'f_cancel.sql': LIGHT_ORDER,
  'g_health.sql': LIGHT_ORDER,
  'h_withdrawal_reports.sql': [...LOCK_M1, ...LOCK_M4_FULL],
  'i_reminders.sql': LIGHT_ORDER,
  'j_down.sql': ['public.market_download_events ACCESS EXCLUSIVE', 'public.market_items ACCESS EXCLUSIVE', 'public.profiles ACCESS EXCLUSIVE',
    ...LOCK_M1, ...LOCK_M4_FULL, ...LOCK_D4, ...LOCK_D2, ...LOCK_M1],
  'k_permissions.sql': LIGHT_ORDER,
}

export const FILES = {
  'a_apply.sql': 'a — 사본 적용(M1 정책 포함·M2·M3·M4)·VERIFY·권한(ACL)·재정의 지문·충전 키 바탕과 같음·M1 down 정책 DROP 구역',
  'b_order.sql': 'b — 주문·결제 통보(동의→주문→선점→저장→결제완료, 금액 불일치, 탈퇴 보류, 관리자 결제 확인, B1 주문 불일치, p1~p4, n1~n3, S5)',
  'c_chain.sql': 'c — 이어 붙임·앞당김(held·refund_pending 포함)·겹침 0·환불 기한 기준(결제 승인 시각·관리자 확인 시각)',
  'd_download.sql': 'd — 다운로드(서로 다른 자료 수 상한·과목별 상한·KST 경계·제외·숨김·표식·요청 접수 중 막힘)',
  'e_refund.sql': 'e — 회원 요청→대표 처리·철회·거절·재처리·requeue·요청 시각 기준·m1·m2',
  'f_cancel.sql': 'f — 승인취소·부분취소(③⑤⑥⑦⑧⑫·처리 중 예외·이중 환불 의심·열린 작업 네 상태·격리 해제)',
  'g_health.sql': 'g — 자동 점검·재개 점검(ⓐ~ⓕ·pay-2·mig-2·스냅숏 오류 격리·대사 종료 경로·리스 판정)',
  'h_withdrawal_reports.sql': 'h — 탈퇴 판정·충전 키 보존·매출 줄·결제 내역·관리자 목록·profiles FK(RESTRICT)',
  'i_reminders.sql': 'i — 만료 안내 고르기(가장 작은 단계·늦게 산 기간 건너뜀·중복 없음·refund_pending 제외·메일 실패 알림)',
  'j_down.sql': 'j — 되돌리기 M4→M3→M2→M1 사본(막힘 조건: 주문·M3 건너뜀·밖 참조·동의·알림 종류·열린 경보, 성공 뒤 바탕 지문)',
  'k_permissions.sql': 'k — 권한(대표만·직원·passes.view·두 번째 대표·refunds.payment·회원 함수 ACL)',
}

function countOf(text, part) {
  return text.split(part).length - 1
}

export function cutSegment(sql, cut, key) {
  if (countOf(sql, cut.from) !== 1) throw new Error(`${key}: light cut '${cut.label}' start not found exactly once`)
  const start = sql.indexOf(cut.from)
  if (cut.to === null) return cut.from
  const end = sql.indexOf(cut.to, start + cut.from.length)
  if (end < 0) throw new Error(`${key}: light cut '${cut.label}' end not found`)
  return sql.slice(start, end + cut.to.length)
}

// 사본 만들기: 시간 제한 줄 바꿈 + (light 면) 구역 빼기
export function copyOf(key, { light = false } = {}) {
  let sql = read(SOURCES[key])
  const timeout = TIMEOUT_BLOCKS[key]
  if (countOf(sql, timeout) !== 1) throw new Error(`${key}: timeout block not found exactly once`)
  sql = sql.replace(timeout, REHEARSAL_TIMEOUT)
  if (light) {
    if (!LIGHT_CUTS[key]) throw new Error(`${key}: no light cuts`)
    for (const cut of LIGHT_CUTS[key]) sql = sql.replace(cutSegment(sql, cut, key), lightMarker(cut.label))
  }
  return sql
}

// M1 down 의 정책 DROP 구역(a_apply 맨 끝에서 따로 실행)
export const policyDropSection = () => cutSegment(read(SOURCES.D1), LIGHT_CUTS.D1.find((cut) => cut.label === '정책 DROP'), 'D1')

function dollar(tag, text) {
  if (text.includes(`$${tag}$`)) throw new Error(`source contains $${tag}$`)
  return `$${tag}$${text}$${tag}$`
}
const sqlString = (text) => `'${text.replaceAll("'", "''")}'`

// ── 공통 머리: 거래·시간 제한·(j 는 잠금 먼저)·임시 표 ─────────────────────────────────────────────────────────────
const LOCK_FIRST_J = 'LOCK TABLE public.market_download_events IN ACCESS EXCLUSIVE MODE;\nLOCK TABLE public.market_items IN ACCESS EXCLUSIVE MODE;\n'
  + 'LOCK TABLE public.profiles IN ACCESS EXCLUSIVE MODE;\n'
function preludeHead(name, { lockFirst }) {
  return `-- 32번 묶음 리허설: ${FILES[name]}
-- 생성 파일(손으로 고치지 않는다): node supabase/scripts/bundle32_rehearsal/generate.mjs 가 원본(마이그레이션·되돌리기)에서 만든다.
-- 실행(운영, 대표 승인 뒤 새벽 — 5분 정각을 피해 한 파일씩): supabase db query --remote --yes -o json --file supabase/scripts/bundle32_rehearsal/${name}
-- 언제(M1·M4 머리말과 같은 창): 탈퇴 처리·관리자 예외 환불이 진행 중이 아닐 때(관리자 화면에서 작업 중인 사람이 없을 때),
--   5분 정각(pg_cron */5 — 대사·점검)을 피해, (미인증 계정 정리 20270101100000 적용 뒤에는) 03:30~03:50 KST 를 피해 — 권장 창 02:30~03:25 KST.
--   ${lockFirst ? 'j 는 profiles·market_download_events·market_items 를 ROLLBACK 까지 ACCESS EXCLUSIVE 로 쥔다(최대 2.5초) — 위 창을 꼭 지킨다.' : name === 'a_apply.sql' ? 'a 는 system_settings 까지 ROLLBACK 까지 ACCESS EXCLUSIVE 로 쥔다(최대 2.5초) — 위 창을 꼭 지킨다.' : 'market_download_events·market_items 를 ROLLBACK 까지 ACCESS EXCLUSIVE 로 쥔다(최대 2.5초).'}
-- 결과: 마지막 문장이 언제나 RAISE EXCEPTION 으로 거래를 끝낸다(ROLLBACK). 통과 = 'RH32_RESULT_ROLLBACK …', 실패 = 'RH FAIL […] …'.
--   'REHEARSAL_INVALID_LEASE_HELD'(g 만) = 실제 대사가 리스를 쥐고 있어 무효 — 몇 분 뒤 다시(돈 영향 없음, 실패로 세지 않음).
BEGIN;
${HEAD_TIMEOUT}${lockFirst ? LOCK_FIRST_J : ''}CREATE TEMP TABLE _rh_ctx (k text PRIMARY KEY, v text) ON COMMIT DROP;
INSERT INTO _rh_ctx (k, v) VALUES ('txid', txid_current()::text);
CREATE TEMP TABLE _rh_log (n serial PRIMARY KEY, test text NOT NULL, msg text NOT NULL) ON COMMIT DROP;
CREATE TEMP TABLE _rh_locks (n serial PRIMARY KEY, test text NOT NULL, lock text NOT NULL) ON COMMIT DROP;
-- 기존 표 = 이 파일이 시작할 때 있던 public 표(새 회원권 표·임시 표는 잠금 대조에서 빠진다)
CREATE TEMP TABLE _rh_rel0 ON COMMIT DROP AS SELECT c.oid FROM pg_class c WHERE c.relkind IN ('r', 'p') AND c.relnamespace = 'public'::regnamespace;
GRANT ALL ON _rh_ctx, _rh_log, _rh_locks, _rh_rel0 TO PUBLIC;
GRANT USAGE ON SEQUENCE _rh_log_n_seq, _rh_locks_n_seq TO PUBLIC;
`
}

// ── 도우미(거래 안에서만 산다). 회원권 표를 읽는 도우미는 PL/pgSQL(만들 때 표를 확인하지 않는다 — 표는 사본 적용 뒤에 생긴다) ─────────
const PRELUDE_HELPERS = `
CREATE FUNCTION pg_temp.ctx_set(p_k text, p_v text) RETURNS void LANGUAGE sql AS $f$
  INSERT INTO _rh_ctx (k, v) VALUES (p_k, p_v) ON CONFLICT (k) DO UPDATE SET v = EXCLUDED.v
$f$;
CREATE FUNCTION pg_temp.ctx(p_k text) RETURNS text LANGUAGE sql AS $f$ SELECT v FROM _rh_ctx WHERE k = p_k $f$;
CREATE FUNCTION pg_temp.uid(p_k text) RETURNS uuid LANGUAGE sql AS $f$ SELECT v::uuid FROM _rh_ctx WHERE k = p_k $f$;
-- 이 거래 안인지(문장마다 커밋하는 실행기면 _rh_ctx 가 이미 없어 여기서 멈춘다)
CREATE FUNCTION pg_temp.guard() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF (SELECT v FROM _rh_ctx WHERE k = 'txid') IS DISTINCT FROM txid_current()::text THEN
    RAISE EXCEPTION 'RH FAIL [guard] 리허설 거래 밖에서 실행됨 — 멈춘다';
  END IF;
END $f$;
CREATE FUNCTION pg_temp.fail(p_msg text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  RAISE EXCEPTION 'RH FAIL [%] %', COALESCE(pg_temp.ctx('case'), '-'), left(p_msg, 1500);
END $f$;
CREATE FUNCTION pg_temp.ok(p_label text, p_got jsonb, p_key text, p_want text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF (p_got ->> p_key) IS DISTINCT FROM p_want THEN
    PERFORM pg_temp.fail(p_label || ': ' || p_key || '=' || COALESCE(p_got ->> p_key, 'NULL') || ' (기대 ' || COALESCE(p_want, 'NULL') || ') 전체=' || COALESCE(left(p_got::text, 900), 'NULL'));
  END IF;
  RETURN p_label;
END $f$;
CREATE FUNCTION pg_temp.yes(p_label text, p_cond boolean) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF p_cond IS NOT TRUE THEN
    PERFORM pg_temp.fail(p_label || ' — 거짓');
  END IF;
  RETURN p_label;
END $f$;
-- 동적 SQL 이 오류로 끝나야 한다: 메시지가 p_prefix 로 시작(또는 SQLSTATE 가 p_prefix). 그 문장의 변경은 되돌려진다.
CREATE FUNCTION pg_temp.err(p_label text, p_sql text, p_prefix text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_msg text;
  v_state text;
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    v_msg := SQLERRM;
    v_state := SQLSTATE;
  END;
  IF v_msg IS NULL THEN
    PERFORM pg_temp.fail(p_label || ' — 오류가 나야 하는데 통과');
  ELSIF left(v_msg, length(p_prefix)) <> p_prefix AND v_state <> p_prefix THEN
    PERFORM pg_temp.fail(p_label || ' — 기대 ' || p_prefix || ', 실제 ' || v_msg || ' [' || v_state || ']');
  END IF;
  RETURN p_label;
END $f$;
CREATE FUNCTION pg_temp.n(p bigint) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$ SELECT jsonb_build_object('n', p) $f$;
CREATE FUNCTION pg_temp.lock_list() RETURNS text[] LANGUAGE sql AS $f$
  SELECT COALESCE(array_agg(DISTINCT c.relname || ':' || l.mode), '{}')
    FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
   WHERE l.pid = pg_backend_pid() AND l.locktype = 'relation' AND l.granted
     AND l.mode IN ('ShareUpdateExclusiveLock', 'ShareLock', 'ShareRowExclusiveLock', 'ExclusiveLock', 'AccessExclusiveLock')
     AND l.relation IN (SELECT r.oid FROM _rh_rel0 r)
$f$;
CREATE FUNCTION pg_temp.mode_rank(p_mode text) RETURNS integer LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE p_mode WHEN 'ShareUpdateExclusiveLock' THEN 4 WHEN 'ShareLock' THEN 5 WHEN 'ShareRowExclusiveLock' THEN 6
                     WHEN 'ExclusiveLock' THEN 7 WHEN 'AccessExclusiveLock' THEN 8 ELSE 0 END
$f$;
CREATE FUNCTION pg_temp.md5_of(p_sig text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure(p_sig) IS NULL THEN 'missing' ELSE md5(pg_get_functiondef(to_regprocedure(p_sig))) END
$f$;

-- 시험 계정 역할·상태(이 도우미 밖에서 profiles 를 바꾸지 않는다 — 생성기가 확인)
CREATE FUNCTION pg_temp.set_admin(p_user uuid, p_role text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET is_admin = (p_role IS NOT NULL), admin_role = p_role
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;
CREATE FUNCTION pg_temp.set_perms(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user AND u.email LIKE '%@test.com') THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  DELETE FROM public.admin_permission_grants WHERE user_id = p_user;
  INSERT INTO public.admin_permission_grants (user_id, permission, granted_by)
  SELECT p_user, x, pg_temp.uid('T1') FROM unnest(p_perms) AS x;
END $f$;
CREATE FUNCTION pg_temp.staff(p_user uuid, p_perms text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.set_admin(p_user, 'staff');
  PERFORM pg_temp.set_perms(p_user, p_perms);
END $f$;
-- 경우의 행위자: T1 대표 역할, T2 직원(passes.view·passes.manage·orders.view·members.view)
CREATE FUNCTION pg_temp.actors() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.set_admin(pg_temp.uid('T1'), 'owner');
  PERFORM pg_temp.staff(pg_temp.uid('T2'), ARRAY['passes.view', 'passes.manage', 'orders.view', 'members.view']);
END $f$;
-- 탈퇴한 시험 회원 흉내(거래 안에서만): withdrawn_at + 탈퇴 기록 행(표지 operation_key 'rh32-wd-…')
CREATE FUNCTION pg_temp.mark_withdrawn(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.profiles p SET withdrawn_at = now()
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
  INSERT INTO public.withdrawn_member_records (user_id, operation_key, withdrawn_at, method, actor_id, had_payment, result, policy_snapshot)
  VALUES (p_user, 'rh32-wd-' || p_user, now(), 'owner', pg_temp.uid('T1'), true, '{"rh": "rh32"}', '{"rh": "rh32"}');
END $f$;
CREATE FUNCTION pg_temp.delete_test_profile(p_user uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  DELETE FROM public.profiles p
   WHERE p.id = p_user AND EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p.id AND u.email LIKE '%@test.com');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'RH FAIL [role] @test.com 시험 계정이 아님: %', p_user;
  END IF;
END $f$;

-- 회원권 상품·설정
CREATE FUNCTION pg_temp.prod(p_subject text) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT p.id FROM public.market_pass_products p WHERE p.workspace_subject = p_subject);
END $f$;
CREATE FUNCTION pg_temp.rev(p_product uuid) RETURNS integer LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT p.revision FROM public.market_pass_products p WHERE p.id = p_product);
END $f$;
CREATE FUNCTION pg_temp.pol() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT s.value FROM public.system_settings s WHERE s.key = 'market_pass_policy');
END $f$;
CREATE FUNCTION pg_temp.save_pol(p_actor uuid, p_values jsonb, p_confirm boolean DEFAULT false) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.save_market_pass_policy(p_actor, (pg_temp.pol() ->> 'version')::integer, p_values, 'rh32 리허설', '{"rh": "rh32"}', p_confirm);
END $f$;
CREATE FUNCTION pg_temp.save_prod(p_actor uuid, p_subject text, p_values jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.save_market_pass_product(p_actor, pg_temp.prod(p_subject), pg_temp.rev(pg_temp.prod(p_subject)), p_values, 'rh32 리허설', '{"rh": "rh32"}');
END $f$;
-- 국어 판매 켜기 + 회원 공개 + 하루 상한(대표 T1)
CREATE FUNCTION pg_temp.open_sales(p_limit integer DEFAULT 30) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
BEGIN
  PERFORM pg_temp.actors();
  v := pg_temp.save_prod(pg_temp.uid('T1'), 'korean', '{"salesEnabled": true}');
  IF v ->> 'ok' IS DISTINCT FROM 'true' THEN
    PERFORM pg_temp.fail('국어 판매 켜기 실패: ' || v::text);
  END IF;
  v := pg_temp.save_pol(pg_temp.uid('T1'), jsonb_build_object('openToMembers', true, 'dailyDownloadLimit', p_limit));
  IF v ->> 'ok' IS DISTINCT FROM 'true' THEN
    PERFORM pg_temp.fail('회원권 공개 실패: ' || v::text);
  END IF;
END $f$;

-- 주문·통보 흉내(결제번호는 '3203203' 접두, 주문 번호는 'PAYAPP_PASS_RH32_' 접두)
CREATE FUNCTION pg_temp.mul(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p IS NULL THEN NULL ELSE '3203203' || p END $f$;
CREATE FUNCTION pg_temp.oid_(p text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN p IS NULL THEN NULL ELSE 'PAYAPP_PASS_RH32_' || p END $f$;
-- 동의 → 주문(→ 선점 → 저장 → 결제완료). 반환 = 주문 uuid
CREATE FUNCTION pg_temp.order_(p_user uuid, p_tag text, p_mul text, p_pay boolean, p_subject text DEFAULT 'korean') RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v_prod uuid := pg_temp.prod(p_subject);
  v_att uuid := gen_random_uuid();
  n jsonb; a jsonb; o jsonb; f jsonb;
BEGIN
  n := public.build_market_pass_checkout_notice(v_prod);
  a := public.record_market_pass_checkout_ack(p_user, v_prod, v_att, n ->> 'sha256', repeat('a', 64));
  o := public.prepare_market_pass_order(p_user, v_prod, v_att, (a ->> 'ack_id')::uuid, pg_temp.ctx('pm'),
         (SELECT p.price FROM public.market_pass_products p WHERE p.id = v_prod), 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_(p_tag), 30);
  IF o ->> 'order_uuid' IS NULL THEN
    PERFORM pg_temp.fail('주문 만들기 실패(' || p_tag || '): ' || COALESCE(o::text, 'NULL') || ' / 동의 ' || COALESCE(a::text, 'NULL'));
  END IF;
  PERFORM public.begin_market_pass_payapp_request((o ->> 'order_uuid')::uuid);
  IF p_mul IS NOT NULL THEN
    PERFORM public.store_market_pass_payapp_request((o ->> 'order_uuid')::uuid, pg_temp.mul(p_mul), 'https://rh32.invalid/pay');
  END IF;
  IF p_pay THEN
    f := pg_temp.fb(p_mul, p_tag, 4, (SELECT p.price FROM public.market_pass_products p WHERE p.id = v_prod));
    IF f ->> 'result' IS DISTINCT FROM 'fulfilled' THEN
      PERFORM pg_temp.fail('결제완료 흉내 실패(' || p_tag || '): ' || f::text);
    END IF;
  END IF;
  RETURN (o ->> 'order_uuid')::uuid;
END $f$;
-- 페이앱 통보 흉내: 4 = 결제완료(pay_date), 8·16·32 = 요청 취소류, 9·64 = 승인취소(canceldate)
CREATE FUNCTION pg_temp.fb(p_mul text, p_tag text, p_state integer, p_price integer, p_pay_date timestamptz DEFAULT now(), p_pay_type integer DEFAULT 1)
RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.apply_market_pass_feedback(pg_temp.ctx('merchant'), pg_temp.mul(p_mul), NULL, pg_temp.oid_(p_tag), p_state, p_price, NULL, p_pay_type,
    CASE WHEN p_state = 4 THEN p_pay_date END, CASE WHEN p_state IN (9, 64) THEN now() END);
END $f$;
-- 부분취소(70): 새 mul_no·원 mul_no·부분 금액·원금
CREATE FUNCTION pg_temp.fb70(p_mul text, p_orig text, p_price integer, p_orig_price integer, p_tag text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN public.apply_market_pass_feedback(pg_temp.ctx('merchant'), pg_temp.mul(p_mul), pg_temp.mul(p_orig), pg_temp.oid_(p_tag), 70, p_price, p_orig_price, 1, NULL, now());
END $f$;
CREATE FUNCTION pg_temp.ord(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_orders x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.grt(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_grants x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.req(p uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(x) FROM public.market_pass_refund_requests x WHERE x.id = p);
END $f$;
CREATE FUNCTION pg_temp.grant_of(p_order uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT g.id FROM public.market_pass_grants g WHERE g.order_id = p_order);
END $f$;
CREATE FUNCTION pg_temp.req_of(p_order uuid, p_status text) RETURNS uuid LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT r.id FROM public.market_pass_refund_requests r WHERE r.order_id = p_order AND r.status = p_status ORDER BY r.created_at DESC LIMIT 1);
END $f$;
CREATE FUNCTION pg_temp.request(p_user uuid, p_grant uuid) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb := public.request_market_pass_refund(p_user, p_grant, gen_random_uuid());
BEGIN
  IF v ->> 'request_id' IS NULL THEN
    PERFORM pg_temp.fail('회원 환불 요청 실패: ' || v::text);
  END IF;
  RETURN (v ->> 'request_id')::uuid;
END $f$;
-- 시각 앞당기기(가드 트리거를 거래 안에서만 잠시 끈다 — 새 표라 기존 표 잠금이 아니다)
CREATE FUNCTION pg_temp.backdate(p_order uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  EXECUTE format('UPDATE public.market_pass_orders SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_order;
  ALTER TABLE public.market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $f$;
CREATE FUNCTION pg_temp.backdate_grant(p_grant uuid, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_grants DISABLE TRIGGER market_pass_grants_guard;
  UPDATE public.market_pass_grants SET starts_at = starts_at - p_interval, ends_at = ends_at - p_interval, created_at = created_at - p_interval
   WHERE id = p_grant;
  ALTER TABLE public.market_pass_grants ENABLE TRIGGER market_pass_grants_guard;
END $f$;
CREATE FUNCTION pg_temp.backdate_req(p_req uuid, p_col text, p_interval interval) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_refund_requests DISABLE TRIGGER market_pass_refund_requests_guard;
  EXECUTE format('UPDATE public.market_pass_refund_requests SET %I = %I - $1 WHERE id = $2', p_col, p_col) USING p_interval, p_req;
  ALTER TABLE public.market_pass_refund_requests ENABLE TRIGGER market_pass_refund_requests_guard;
END $f$;
CREATE FUNCTION pg_temp.set_order(p_order uuid, p_values jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  ALTER TABLE public.market_pass_orders DISABLE TRIGGER market_pass_orders_guard;
  UPDATE public.market_pass_orders o SET (status, failure_code, admin_paid_confirmed_at, admin_paid_confirmed_by, closed_without_grant_at, closed_without_grant_method)
    = (SELECT x.status, x.failure_code, x.admin_paid_confirmed_at, x.admin_paid_confirmed_by, x.closed_without_grant_at, x.closed_without_grant_method
         FROM jsonb_populate_record(o, p_values) x)
   WHERE o.id = p_order;
  ALTER TABLE public.market_pass_orders ENABLE TRIGGER market_pass_orders_guard;
END $f$;
-- 경보(이 거래가 만든 것만 — created_at = 거래 시작 시각 이후)
CREATE FUNCTION pg_temp.open_alert(p_code text) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code = p_code AND a.created_at >= now()));
END $f$;
CREATE FUNCTION pg_temp.codes_of(p_order uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN jsonb_build_object('codes', COALESCE((SELECT string_agg(a.code, ',' ORDER BY a.code) FROM public.payment_reconciliation_alerts a
                                               WHERE a.resolved_at IS NULL AND a.created_at >= now() AND a.details ->> 'payment_order_id' = p_order::text), '-'));
END $f$;
-- 그 기간에 회원권 다운로드 기록 1행(판정을 거짓으로 만드는 사본 — 다운로드 함수가 넣는 열과 같다. 시험 자료 1 의 파일)
CREATE FUNCTION pg_temp.fake_dl(p_grant uuid) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  INSERT INTO public.market_download_events (user_id, item_id, asset_kind, ip_address, workspace_subject, event_target_type,
                                             subproduct_file_id, pass_grant_id, user_agent)
  SELECT g.user_id, pg_temp.uid('K1'), 'subproduct_file', '203.0.113.32', g.workspace_subject, 'pass_file', pg_temp.uid('F1'), g.id, 'rh32 사본'
    FROM public.market_pass_grants g WHERE g.id = p_grant;
END $f$;
-- 거래 안에서 함수 본문을 고친 사본으로 바꾼다(경우가 끝나면 되돌려짐). 고칠 곳이 정확히 한 번 있어야 한다.
CREATE FUNCTION pg_temp.swap_fn(p_sig text, p_from text, p_to text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_def text := pg_get_functiondef(to_regprocedure(p_sig));
BEGIN
  IF array_length(string_to_array(v_def, p_from), 1) <> 2 THEN
    PERFORM pg_temp.fail('사본 만들기: ' || p_sig || ' 에서 고칠 곳이 한 번이 아님');
  END IF;
  EXECUTE replace(v_def, p_from, p_to);
  RETURN v_def;
END $f$;
-- 5-3 '잠금 뒤 다시 읽기' 사이에 다른 세션이 커밋한 변화를 흉내(_rh_ctx 'inject' = 'request:<기간>' | 'withdraw:<요청>' | 'reject:<요청>').
--   처리 함수의 사본이 잠금 없는 읽기와 잠금 뒤 다시 읽기 사이에서 부른다(pg_temp.swap_fn). 직접 불러 '그 변화가 커밋돼 있는 상태'도 만든다.
CREATE FUNCTION pg_temp.rh32_inject() RETURNS void LANGUAGE plpgsql AS $f$
DECLARE
  v text := pg_temp.ctx('inject');
  v_kind text := split_part(v, ':', 1);
  v_id uuid := NULLIF(split_part(v, ':', 2), '')::uuid;
BEGIN
  IF v_kind = 'request' THEN
    INSERT INTO public.market_pass_refund_requests (user_id, grant_id, order_id, request_key, origin, requested_at, deadline_at, status, refund_amount)
    SELECT g.user_id, g.id, g.order_id, gen_random_uuid(), 'member_request', now(), public.market_pass_refund_deadline(g.id), 'requested', o.expected_amount
      FROM public.market_pass_grants g JOIN public.market_pass_orders o ON o.id = g.order_id WHERE g.id = v_id;
    UPDATE public.market_pass_grants SET status = 'refund_pending', status_reason = 'rh32_inject', status_changed_at = now() WHERE id = v_id;
  ELSIF v_kind IN ('withdraw', 'reject') THEN
    IF v_kind = 'withdraw' THEN
      UPDATE public.market_pass_refund_requests SET status = 'withdrawn', withdrawn_at = now() WHERE id = v_id;
    ELSE
      UPDATE public.market_pass_refund_requests
         SET status = 'rejected', rejected_at = now(), reject_member_reason = 'rh32 사유입니다', reject_eligible = true, resolved_by = pg_temp.uid('T1')
       WHERE id = v_id;
    END IF;
    PERFORM set_config('market_pass.request_reopen', 'on', true);
    UPDATE public.market_pass_grants SET status = 'active', status_reason = 'rh32_inject', status_changed_at = now()
     WHERE id = (SELECT r.grant_id FROM public.market_pass_refund_requests r WHERE r.id = v_id);
    PERFORM set_config('market_pass.request_reopen', 'off', true);
  ELSE
    RAISE EXCEPTION 'RH FAIL [inject] 모르는 흉내: %', v;
  END IF;
END $f$;
-- 역할을 바꿨다 되돌리기(RESET ROLE 은 로그인 역할로 가므로 쓰지 않는다 — 바꾸기 전 역할로 되돌린다)
CREATE FUNCTION pg_temp.as_role(p_role text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_prev text := current_user;
BEGIN
  EXECUTE format('SET LOCAL ROLE %I', p_role);
  RETURN v_prev;
END $f$;
CREATE FUNCTION pg_temp.back_role(p_prev text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE format('SET LOCAL ROLE %I', p_prev);
END $f$;
CREATE FUNCTION pg_temp.alert_of(p_code text) RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT to_jsonb(a) FROM public.payment_reconciliation_alerts a WHERE a.resolved_at IS NULL AND a.code = p_code AND a.created_at >= now()
           ORDER BY a.created_at DESC LIMIT 1);
END $f$;
-- 판매 스위치(거래 안에서만 바꾼다 — ROLLBACK 으로 원래대로)
CREATE FUNCTION pg_temp.sales() RETURNS jsonb LANGUAGE plpgsql AS $f$
BEGIN
  RETURN (SELECT jsonb_build_object('on', c.payapp_accepts_new_orders) FROM public.payment_runtime_config c WHERE c.id = true);
END $f$;
CREATE FUNCTION pg_temp.sales_off() RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  UPDATE public.payment_runtime_config SET payapp_accepts_new_orders = false WHERE id = true;
END $f$;
-- 충전 쪽이 깨끗할 때만 판매 스위치·재개 결과를 단정한다(파일 시작 때 바탕 재개 점검이 0 이고 스위치가 켜져 있었는지 — setup 이 적어 둠)
CREATE FUNCTION pg_temp.sw(p_label text, p_want text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  IF pg_temp.ctx('charge_ok') = 'true' THEN
    RETURN pg_temp.ok(p_label, pg_temp.sales(), 'on', p_want);
  END IF;
  RETURN p_label || ' (건너뜀: 파일 시작 때 충전 쪽 재개 막힘이 있었음)';
END $f$;
CREATE FUNCTION pg_temp.resume_ok(p_label text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v jsonb;
  v_msg text;
  v_detail text;
BEGIN
  IF pg_temp.ctx('charge_ok') <> 'true' THEN
    RETURN p_label || ' (건너뜀: 파일 시작 때 충전 쪽 재개 막힘이 있었음)';
  END IF;
  IF (pg_temp.sales() ->> 'on') = 'true' THEN
    PERFORM pg_temp.sales_off();
  END IF;
  BEGIN
    v := public.resume_payment_sales('payapp', 'owner', 'rh32 리허설 재개');
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    PERFORM pg_temp.fail(p_label || ' — 재개 거절: ' || v_msg || ' ' || COALESCE(v_detail, ''));
  END;
  RETURN pg_temp.ok(p_label, v, 'changed', 'true');
END $f$;
-- 재개가 막히는지(DO 하위 EXCEPTION 으로 SQLSTATE·DETAIL 을 읽는다 — 13-4 g 구현 주의). 스위치가 켜져 있으면 먼저 끈다.
CREATE FUNCTION pg_temp.resume_blocked(p_label text, p_detail_key text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE
  v_msg text;
  v_detail text;
BEGIN
  IF (pg_temp.sales() ->> 'on') = 'true' THEN
    PERFORM pg_temp.sales_off();
  END IF;
  BEGIN
    PERFORM public.resume_payment_sales('payapp', 'owner', 'rh32 리허설 재개');
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
  END;
  IF v_msg IS DISTINCT FROM 'PAYMENT_SALES_RESUME_BLOCKED' THEN
    PERFORM pg_temp.fail(p_label || ' — 재개가 막히지 않음: ' || COALESCE(v_msg, '통과'));
  END IF;
  IF p_detail_key IS NOT NULL AND (v_detail::jsonb ->> p_detail_key) IS NULL THEN
    PERFORM pg_temp.fail(p_label || ' — DETAIL 에 ' || p_detail_key || ' 없음: ' || COALESCE(v_detail, 'NULL'));
  END IF;
  RETURN p_label;
END $f$;
-- 통보 기록 행 흉내(이 거래 안에서만 — 표지 event_type 'rh32')
CREATE FUNCTION pg_temp.webhook(p_mul text, p_state integer, p_status text, p_code text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  INSERT INTO public.payment_webhook_events (transmission_id, event_type, payload_hash, processing_status, last_error_code)
  VALUES ('payapp:' || pg_temp.mul(p_mul) || ':' || p_state, 'rh32', 'rh32', p_status, p_code);
END $f$;
-- 회원권 키를 뺀 탈퇴 판정(충전 키만 — 바탕과 비교)
CREATE FUNCTION pg_temp.charge_keys(p jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT (p - 'activePasses') || jsonb_build_object('inProgress', (p -> 'inProgress') - 'passRefunds' - 'passOrders')
$f$;
CREATE FUNCTION pg_temp.blocker_charge_keys(p jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
  SELECT p - 'pass_paid_unfulfilled_count' - 'pass_money_review_count' - 'pass_cancel_unprocessed_active_count' - 'pass_check_failed'
$f$;
`

// ── setup(사본 전, 읽기만 — 바탕 함수 사본은 pg_temp 에) ───────────────────────────────────────────────────────────
const SETUP = `
-- ===== setup: 시험 계정·가맹점·결제번호 접두·바탕 함수 사본(재정의 전 원문 — 충전 키 비교용) =====
DO $rh_setup$
DECLARE
  v_pool uuid[];
  i integer;
  v_q bigint;
  v_b jsonb;
BEGIN
  PERFORM pg_temp.guard();
  -- 비관리자·탈퇴 안 함·탈퇴 기록·대기 탈퇴 요청·정지 없는 @test.com 계정(가입 순)
  SELECT COALESCE(array_agg(x.id ORDER BY x.created_at, x.id), '{}') INTO v_pool
    FROM (SELECT p.id, u.created_at
            FROM public.profiles p JOIN auth.users u ON u.id = p.id
           WHERE u.email LIKE '%@test.com' AND p.withdrawn_at IS NULL AND p.is_admin IS NOT TRUE
             AND NOT EXISTS (SELECT 1 FROM public.withdrawn_member_records w WHERE w.user_id = p.id)
             AND NOT EXISTS (SELECT 1 FROM public.member_withdrawal_requests r WHERE r.user_id = p.id AND r.status = 'pending')
             AND public.member_active_suspension(p.id) IS NULL) x;
  IF cardinality(v_pool) < 5 THEN
    RAISE EXCEPTION 'RH FAIL [setup] @test.com 시험 계정이 모자람(%개, 필요 5) — 실회원 id 로 대신하지 않고 멈춘다', cardinality(v_pool);
  END IF;
  FOR i IN 1 .. 5 LOOP
    PERFORM pg_temp.ctx_set('T' || i, v_pool[i]::text);
  END LOOP;
  PERFORM pg_temp.ctx_set('prof0', (SELECT jsonb_agg(jsonb_build_array(p.id, p.is_admin, p.admin_role, p.withdrawn_at) ORDER BY p.id)::text
                                       FROM public.profiles p WHERE p.id = ANY (v_pool[1:5])));
  PERFORM pg_temp.ctx_set('merchant', (SELECT c.payapp_merchant_id FROM public.payment_runtime_config c WHERE c.id = true));
  IF pg_temp.ctx('merchant') IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [setup] payment_runtime_config.payapp_merchant_id 없음';
  END IF;
  PERFORM pg_temp.ctx_set('sw0', (SELECT jsonb_build_array(c.master_accepts_new_orders, c.payapp_accepts_new_orders)::text FROM public.payment_runtime_config c WHERE c.id = true));
  -- 시험 결제번호 접두가 운영 기록과 겹치지 않는다
  IF EXISTS (SELECT 1 FROM public.payment_provider_transactions t WHERE left(t.provider_transaction_id, 7) = '3203203')
     OR EXISTS (SELECT 1 FROM public.payment_webhook_events w WHERE left(w.transmission_id, 14) = 'payapp:3203203') THEN
    RAISE EXCEPTION 'RH FAIL [setup] 시험 결제번호 접두 3203203 이 운영 기록과 겹친다';
  END IF;
  -- 외부 호출 대기열(pg_net) 행 수 — 끝에서 같아야 한다
  IF to_regclass('net.http_request_queue') IS NOT NULL THEN
    EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_q;
    PERFORM pg_temp.ctx_set('netq0', v_q::text);
  ELSE
    PERFORM pg_temp.ctx_set('netq0', '-');
  END IF;
  -- 바탕 지문 확인 후 pg_temp 사본(재정의 전 원문)
  IF pg_temp.md5_of('public.enforce_payment_reconciliation_health()') <> 'e563ade9c072b09e26844b655e918755'
     OR pg_temp.md5_of('public.payapp_sales_resume_blockers()') <> 'edbb1eb553719198ffa9f9bc0d3aca4c'
     OR pg_temp.md5_of('public.member_withdrawal_facts(uuid,boolean)') <> '5515bae5fb739403517db0a5c44bf0a7' THEN
    RAISE EXCEPTION 'RH FAIL [setup] 재정의할 함수 3개가 바탕 지문이 아님(이미 적용됐거나 바뀜)';
  END IF;
  EXECUTE replace(pg_get_functiondef('public.member_withdrawal_facts(uuid,boolean)'::regprocedure),
                  'FUNCTION public.member_withdrawal_facts(', 'FUNCTION pg_temp.base_facts(');
  EXECUTE replace(pg_get_functiondef('public.payapp_sales_resume_blockers()'::regprocedure),
                  'FUNCTION public.payapp_sales_resume_blockers(', 'FUNCTION pg_temp.base_blockers(');
  -- 충전 쪽이 깨끗한지(바탕 재개 점검의 수 모두 0·참거짓 모두 거짓·판매 켜짐) — 아니면 판매 스위치·재개 단정을 건너뛴다(회원권 키 단정은 그대로)
  v_b := pg_temp.base_blockers();
  PERFORM pg_temp.ctx_set('charge_ok', (NOT EXISTS (SELECT 1 FROM jsonb_each(v_b) e
                                                     WHERE (jsonb_typeof(e.value) = 'number' AND (e.value #>> '{}')::numeric <> 0)
                                                        OR (jsonb_typeof(e.value) = 'boolean' AND e.value = 'true'::jsonb))
                                         AND (pg_temp.sales() ->> 'on') = 'true')::text);
  INSERT INTO _rh_log (test, msg) VALUES ('setup', '시험 계정 ' || cardinality(v_pool) || '개(필요 5)·가맹점·결제번호 접두 겹침 없음·바탕 지문 3개 확인, 충전 쪽 깨끗함=' || pg_temp.ctx('charge_ok'));
END
$rh_setup$;
`

// ── 사본 적용(DO 블록 안 EXECUTE — guard 뒤에만 돈다) ───────────────────────────────────────────────────────────
const copyBlock = (tag, label, sql) => `
-- ===== 사본: ${label} =====
DO $rh_copy_${tag}$
BEGIN
  PERFORM pg_temp.guard();
  EXECUTE ${dollar(`rh_src_${tag}`, sql)};
  INSERT INTO _rh_log (test, msg) VALUES ('copy', ${sqlString(`${label} 적용(사본의 사전 확인·VERIFY 통과)`)});
END
$rh_copy_${tag}$;
`
// 되돌리기 사본은 경우 안에서 pg_temp.run_src('<키>') 로 부른다(문자열은 _rh_ctx 에)
const sourceBlock = (sources) => Object.keys(sources).length === 0 ? '' : `
-- ===== 되돌리기 사본(문자열로만 둔다 — 경우 안에서 실행) =====
DO $rh_sources$
BEGIN
  PERFORM pg_temp.guard();
${Object.entries(sources).map(([key, text]) => `  PERFORM pg_temp.ctx_set('${key}', ${dollar(`rh_src_${key}`, text)});\n`).join('')}END
$rh_sources$;
CREATE FUNCTION pg_temp.run_src(p_key text) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  EXECUTE pg_temp.ctx(p_key);
END $f$;
`

// ── 시험 자료(거래 안에서 만든 국어 자료 4개 — 자료 1 은 파일 2개)·회원 문구 ────────────────────────────────────────────
const FIXTURE = `
-- ===== 시험 자료·회원 문구(사본 뒤) =====
DO $rh_fixture$
DECLARE
  v_cat uuid;
  v_ft uuid;
  v_item uuid;
  v_sub uuid;
  v_file uuid;
  i integer;
BEGIN
  PERFORM pg_temp.guard();
  SELECT c.id INTO v_cat FROM public.market_subproduct_categories c WHERE c.workspace_subject = 'korean' ORDER BY c.id LIMIT 1;
  SELECT t.id INTO v_ft FROM public.market_file_types t WHERE t.workspace_subject = 'korean' ORDER BY t.id LIMIT 1;
  IF v_cat IS NULL OR v_ft IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [fixture] 국어 분류·파일 종류 없음';
  END IF;
  FOR i IN 1 .. 4 LOOP
    INSERT INTO public.market_items (title, status, workspace_subject, subject_code)
    VALUES ('rh32 리허설 자료 ' || i, 'published', 'korean', 'korean') RETURNING id INTO v_item;
    INSERT INTO public.market_item_subproducts (item_id, workspace_subject, category_id, title)
    VALUES (v_item, 'korean', v_cat, 'rh32 리허설') RETURNING id INTO v_sub;
    INSERT INTO public.market_subproduct_files (item_id, subproduct_id, workspace_subject, file_type_id, storage_bucket, storage_path, original_file_name)
    VALUES (v_item, v_sub, 'korean', v_ft, 'rh32', 'rh32/' || i || '/a', 'rh32.pdf') RETURNING id INTO v_file;
    PERFORM pg_temp.ctx_set('K' || i, v_item::text);
    PERFORM pg_temp.ctx_set('S' || i, v_sub::text);
    PERFORM pg_temp.ctx_set('F' || i, v_file::text);
    INSERT INTO public.market_subproduct_files (item_id, subproduct_id, workspace_subject, file_type_id, storage_bucket, storage_path, original_file_name)
    VALUES (v_item, v_sub, 'korean', v_ft, 'rh32', 'rh32/' || i || '/b', 'rh32b.pdf') RETURNING id INTO v_file;
    PERFORM pg_temp.ctx_set('F' || i || 'b', v_file::text);
  END LOOP;
  UPDATE public.system_settings
     SET value = value || '{"checkout": {"checkoutItems": ["{과목} 회원권 {가격}원 · {기간}일", "하루 {하루상한}개 · 환불 {환불기간}일"]}}'::jsonb
   WHERE key = 'market_pass_content';
  -- 결제수단: 정책 허용 목록 중 켜진 페이앱 수단
  PERFORM pg_temp.ctx_set('pm', (SELECT m FROM jsonb_array_elements_text(public.market_pass_policy_value() -> 'allowedPaymentMethods') m
                                  WHERE EXISTS (SELECT 1 FROM public.payment_methods pm WHERE pm.code = m AND pm.provider = 'payapp' AND pm.is_enabled)
                                  ORDER BY m LIMIT 1));
  IF pg_temp.ctx('pm') IS NULL THEN
    RAISE EXCEPTION 'RH FAIL [fixture] 회원권 정책이 허용한 켜진 페이앱 결제수단 없음';
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('fixture', '시험 자료 4개(파일 각 2개)·회원 문구·결제수단 준비');
END
$rh_fixture$;
`

function isolatedCase(tag, test, body) {
  if (body.includes('\\')) throw new Error(`${tag}: backslash in case body`)
  return `
DO $rh_${tag}$
#variable_conflict use_column
DECLARE
  v_log text[] := '{}';
  v_locks text[] := '{}';
  v_owner uuid := pg_temp.uid('T1'); v_staff uuid := pg_temp.uid('T2');
  v_m1 uuid := pg_temp.uid('T3'); v_m2 uuid := pg_temp.uid('T4'); v_m3 uuid := pg_temp.uid('T5');
  v_k1 uuid := pg_temp.uid('K1'); v_k2 uuid := pg_temp.uid('K2'); v_k3 uuid := pg_temp.uid('K3'); v_k4 uuid := pg_temp.uid('K4');
  v_f1 uuid := pg_temp.uid('F1'); v_f2 uuid := pg_temp.uid('F2'); v_f3 uuid := pg_temp.uid('F3'); v_f4 uuid := pg_temp.uid('F4');
  v_f1b uuid := pg_temp.uid('F1b'); v_f3b uuid := pg_temp.uid('F3b');
  v_prod uuid; v_en uuid;
  o uuid; o2 uuid; o3 uuid; o4 uuid; a uuid; b uuid;
  g uuid; g1 uuid; g2 uuid; g3 uuid; ga uuid; rid uuid; rid2 uuid; rid3 uuid; rid4 uuid; v_id uuid;
  r jsonb; r2 jsonb; f jsonb; n jsonb; ak jsonb; oj jsonb;
  v_x bigint; v_y bigint; v_t timestamptz; v_t2 timestamptz; v_s text; v_b boolean;
BEGIN
  PERFORM pg_temp.guard();
  BEGIN
    PERFORM pg_temp.ctx_set('case', ${sqlString(test)});
    v_prod := pg_temp.prod('korean');
    v_en := pg_temp.prod('english');
${body}
    v_locks := pg_temp.lock_list();
    RAISE EXCEPTION 'RH_ISOLATE';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'RH_ISOLATE' THEN
      RAISE;
    END IF;
  END;
  INSERT INTO _rh_log (test, msg) SELECT ${sqlString(test)}, m FROM unnest(v_log) m;
  INSERT INTO _rh_locks (test, lock) SELECT ${sqlString(test)}, x FROM unnest(v_locks) x;
END
$rh_${tag}$;
`
}

// ── 파일 끝: 경우 밖 흔적·외부 호출·잠금·시간 → 결과를 실은 RAISE(ROLLBACK 강제) ───────────────────────────────────
const LEFTOVER = `
-- ===== Z: 경우 밖에 남은 리허설 흔적 없음·외부 호출 대기열 그대로(ROLLBACK 전) =====
DO $rh_leftover$
DECLARE
  v_q bigint;
BEGIN
  PERFORM pg_temp.guard();
  IF to_regclass('public.market_pass_orders') IS NOT NULL THEN
    EXECUTE 'SELECT (SELECT count(*) FROM public.market_pass_orders) + (SELECT count(*) FROM public.market_pass_grants)'
         || ' + (SELECT count(*) FROM public.market_pass_checkout_acks) + (SELECT count(*) FROM public.market_pass_refund_requests)'
         || ' + (SELECT count(*) FROM public.market_pass_reminders)' INTO v_q;
    IF v_q <> 0 THEN
      RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 회원권 행이 남음(%)', v_q;
    END IF;
  END IF;
  IF (SELECT jsonb_agg(jsonb_build_array(p.id, p.is_admin, p.admin_role, p.withdrawn_at) ORDER BY p.id)::text
        FROM public.profiles p WHERE p.id IN (SELECT c.v::uuid FROM _rh_ctx c WHERE c.k IN ('T1', 'T2', 'T3', 'T4', 'T5'))) IS DISTINCT FROM pg_temp.ctx('prof0')
     OR (SELECT jsonb_build_array(c.master_accepts_new_orders, c.payapp_accepts_new_orders)::text FROM public.payment_runtime_config c WHERE c.id = true)
        IS DISTINCT FROM pg_temp.ctx('sw0')
     OR EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.created_at >= now())
     OR EXISTS (SELECT 1 FROM public.admin_events e WHERE e.created_at >= now())
     OR EXISTS (SELECT 1 FROM public.payment_webhook_events w WHERE w.event_type = 'rh32') THEN
    RAISE EXCEPTION 'RH FAIL [Z] 경우 밖에 시험 계정 역할·판매 스위치·경보·관리자 알림·통보 흉내가 남음';
  END IF;
  IF pg_temp.ctx('netq0') <> '-' THEN
    EXECUTE 'SELECT count(*) FROM net.http_request_queue' INTO v_q;
    IF v_q::text <> pg_temp.ctx('netq0') THEN
      RAISE EXCEPTION 'RH FAIL [Z] 외부 호출 대기열(net.http_request_queue)이 바뀜(% → %)', pg_temp.ctx('netq0'), v_q;
    END IF;
  END IF;
  INSERT INTO _rh_log (test, msg) VALUES ('Z', '경우 밖 흔적 없음: 회원권 행 0·시험 계정 역할 그대로·판매 스위치 그대로·이 거래의 경보·관리자 알림 0·외부 호출 대기열 그대로');
END
$rh_leftover$;
`
function finishBlock(name) {
  return `
-- ===== 잠금·시간(13-4: 기존 표 잠금 = 기대 목록, 걸린 시간 ≤ 2.5초) → 결과를 실은 RAISE 로 거래를 끝낸다 =====
DO $rh_finish$
DECLARE
  v_expected constant text := ${sqlString(EXPECTED_LOCKS[name])};
  v_raw text;
  v_eff text;
  v_ms numeric;
  v_n integer;
  v_detail text;
BEGIN
  PERFORM pg_temp.guard();
  INSERT INTO _rh_locks (test, lock) SELECT 'top', x FROM unnest(pg_temp.lock_list()) x;
  SELECT string_agg(DISTINCT l.lock, ', ' ORDER BY l.lock) INTO v_raw FROM _rh_locks l;
  SELECT string_agg(t.rel || ':' || t.mode, ', ' ORDER BY t.rel) INTO v_eff
    FROM (SELECT split_part(l.lock, ':', 1) AS rel,
                 (array_agg(split_part(l.lock, ':', 2) ORDER BY pg_temp.mode_rank(split_part(l.lock, ':', 2)) DESC))[1] AS mode
            FROM _rh_locks l GROUP BY 1) t;
  v_ms := round(extract(epoch FROM clock_timestamp() - now()) * 1000);
  IF v_eff IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 'RH FAIL [locks] 기존 표 잠금이 기대와 다름: % / 기대 % / 전체 %', COALESCE(v_eff, '없음'), v_expected, COALESCE(v_raw, '');
  END IF;
  IF v_ms > 2500 THEN
    RAISE EXCEPTION 'RH FAIL [time] 2.5초 넘음(%ms) — 파일을 나눈다', v_ms;
  END IF;
  SELECT count(*) INTO v_n FROM _rh_log;
  SELECT string_agg(l.n || '. [' || l.test || '] ' || l.msg, chr(10) ORDER BY l.n) INTO v_detail FROM _rh_log l;
  RAISE EXCEPTION 'RH32_RESULT_ROLLBACK ${name}: 확인 %건 모두 통과 · 걸린 시간 %ms · 기존 표 잠금 % — 거래는 되돌린다%', v_n, v_ms, v_eff, chr(10) || v_detail
    USING DETAIL = v_detail;
END
$rh_finish$;
ROLLBACK;
`
}

// ═════ 경우(13-4 표) ═══════════════════════════════════════════════════════════════════════════════════════════
const BUNDLE_NEW_FUNCTIONS = () => {
  const names = new Set()
  for (const key of ['M2', 'M3']) {
    for (const m of read(SOURCES[key]).matchAll(/^CREATE OR REPLACE FUNCTION public\.([a-z_]+)\(/gm)) names.add(m[1])
  }
  for (const redefined of ['replace_admin_permission_grants', 'member_notification_texts_problem', 'enforce_payment_reconciliation_health',
    'payapp_sales_resume_blockers', 'member_withdrawal_facts']) names.delete(redefined)
  return [...names].sort()
}
const NEW_TABLES = "ARRAY['market_pass_products', 'market_pass_checkout_acks', 'market_pass_orders', 'market_pass_grants', 'market_pass_refund_requests', 'market_pass_reminders']"

// 회원권 다운로드 호출(시험 IP·UA)
const DL = (user, item, file) => `public.reserve_market_pass_download(${user}, ${item}, ${file}, '203.0.113.32', 'rh32')`
// ── a: 적용 ──
const A1 = () => isolatedCase('a1', 'A1', `
    v_log := v_log || pg_temp.yes('설정 쓰기 막기 정책 2개(M1 전체 사본)·기존 no_client_write 14개 그대로',
      (SELECT count(*) FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
         AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write')) = 2
      AND (SELECT count(*) FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
             AND right(p.policyname, 16) = '_no_client_write' AND left(p.policyname, 16) = 'system_settings_') = 16);
    v_log := v_log || pg_temp.yes('정책 기본값: 판 1·비공개·하루 30·환불 7·알림 [30,7]·상한 300,000·card·메일 꺼짐',
      pg_temp.pol() = '{"version": 1, "dailyDownloadLimit": 30, "refundDays": 7, "reminderDaysBefore": [30, 7], "maxPriceWon": 300000, "allowedPaymentMethods": ["card"], "openToMembers": false, "emailEnabled": false}'::jsonb);
    v_log := v_log || pg_temp.yes('상품 2행(국어·영어)·판매 꺼짐·300,000원·365일',
      (SELECT count(*) FROM public.market_pass_products p WHERE NOT p.sales_enabled AND p.price = 300000 AND p.duration_days = 365) = 2);
    v_log := v_log || pg_temp.yes('새 표 6개 RLS 켜짐', (SELECT count(*) FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace
      AND c.relname = ANY (${NEW_TABLES}) AND c.relrowsecurity) = 6);
    v_log := v_log || pg_temp.yes('anon·authenticated: 새 표 권한 없음', NOT EXISTS (
      SELECT 1 FROM unnest(${NEW_TABLES}) t, unnest(ARRAY['anon', 'authenticated']) r
       WHERE has_table_privilege(r, 'public.' || t, 'SELECT') OR has_table_privilege(r, 'public.' || t, 'INSERT')
          OR has_table_privilege(r, 'public.' || t, 'UPDATE') OR has_table_privilege(r, 'public.' || t, 'DELETE')));
    v_log := v_log || pg_temp.yes('service_role: 새 표 읽기만(쓰기 권한 없음 — 함수로만)', NOT EXISTS (
      SELECT 1 FROM unnest(${NEW_TABLES}) t
       WHERE NOT has_table_privilege('service_role', 'public.' || t, 'SELECT') OR has_table_privilege('service_role', 'public.' || t, 'INSERT')
          OR has_table_privilege('service_role', 'public.' || t, 'UPDATE') OR has_table_privilege('service_role', 'public.' || t, 'DELETE')));
    v_log := v_log || pg_temp.yes('anon: 이 묶음 새 함수 실행 권한 없음', NOT EXISTS (
      SELECT 1 FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname = ANY (pg_temp.ctx('new_functions')::text[])
         AND has_function_privilege('anon', p.oid, 'EXECUTE')));
    v_log := v_log || pg_temp.ok('authenticated: 실행 가능한 새 함수는 get_my_market_pass_payments 하나', jsonb_build_object('x',
      (SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname = ANY (pg_temp.ctx('new_functions')::text[]) AND has_function_privilege('authenticated', p.oid, 'EXECUTE'))), 'x', 'get_my_market_pass_payments');
    v_log := v_log || pg_temp.yes('service_role: 내부 도우미(지급·경보·스냅숏·앞당김) 실행 불가',
      NOT has_function_privilege('service_role', 'public.market_pass_fulfill_order_internal(uuid)', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.market_pass_record_alert(text,text,text,jsonb)', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.market_pass_health_snapshot()', 'EXECUTE')
      AND NOT has_function_privilege('service_role', 'public.market_pass_rechain(uuid,text)', 'EXECUTE'));
    v_log := v_log || pg_temp.yes('service_role: route 함수(통보·다운로드·환불 요청·보고·관리자 목록) 실행 가능',
      has_function_privilege('service_role', 'public.apply_market_pass_feedback(text,text,text,text,integer,integer,integer,integer,timestamp with time zone,timestamp with time zone)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.request_market_pass_refund(uuid,uuid,uuid)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.report_market_pass_lines(timestamp with time zone,timestamp with time zone)', 'EXECUTE')
      AND has_function_privilege('service_role', 'public.list_market_pass_admin(jsonb)', 'EXECUTE'));
    v_log := v_log || pg_temp.yes('재정의 함수 5개 = 이 묶음 지문(M2 2개·M3 3개)',
${Object.entries(BUNDLE_MD5).map(([sig, md5]) => `      pg_temp.md5_of('${sig}') = '${md5}'`).join('\n      AND\n')});
    v_log := v_log || pg_temp.yes('재정의 함수 성질: 점검 VOLATILE·재개 점검 STABLE SECURITY DEFINER·탈퇴 판정 STABLE(SECURITY DEFINER 아님)',
      (SELECT p.provolatile = 'v' FROM pg_proc p WHERE p.oid = 'public.enforce_payment_reconciliation_health()'::regprocedure)
      AND (SELECT p.provolatile = 's' AND p.prosecdef FROM pg_proc p WHERE p.oid = 'public.payapp_sales_resume_blockers()'::regprocedure)
      AND (SELECT p.provolatile = 's' AND NOT p.prosecdef FROM pg_proc p WHERE p.oid = 'public.member_withdrawal_facts(uuid,boolean)'::regprocedure));`)
const A2 = isolatedCase('a2', 'A2', `
    -- 회원권 사고가 없을 때 재개 점검·탈퇴 판정의 충전 키가 바탕(재정의 전 원문)과 같다
    r := public.payapp_sales_resume_blockers();
    v_log := v_log || pg_temp.yes('재개 점검: 회원권 키 4개를 빼면 바탕과 같음', pg_temp.blocker_charge_keys(r) = pg_temp.base_blockers());
    v_log := v_log || pg_temp.yes('재개 점검: 회원권 키 0·점검 성공', r ->> 'pass_paid_unfulfilled_count' = '0' AND r ->> 'pass_money_review_count' = '0'
      AND r ->> 'pass_cancel_unprocessed_active_count' = '0' AND r ->> 'pass_check_failed' = 'false');
    v_log := v_log || pg_temp.yes('탈퇴 판정: 시험 계정 5개 모두 회원권 키를 빼면 바탕과 같음', NOT EXISTS (
      SELECT 1 FROM unnest(ARRAY[v_owner, v_staff, v_m1, v_m2, v_m3]) u
       WHERE pg_temp.charge_keys(public.member_withdrawal_facts(u, true)) IS DISTINCT FROM pg_temp.base_facts(u, true)
          OR pg_temp.charge_keys(public.member_withdrawal_facts(u, false)) IS DISTINCT FROM pg_temp.base_facts(u, false)));
    v_log := v_log || pg_temp.yes('탈퇴 판정: 회원권 키(activePasses 빈 배열·passOrders 0·passRefunds 0)', NOT EXISTS (
      SELECT 1 FROM unnest(ARRAY[v_m1, v_m2, v_m3]) u
       WHERE public.member_withdrawal_facts(u, true) -> 'activePasses' <> '[]'::jsonb
          OR public.member_withdrawal_facts(u, true) -> 'inProgress' ->> 'passOrders' <> '0'
          OR public.member_withdrawal_facts(u, true) -> 'inProgress' ->> 'passRefunds' <> '0'));`)
const AZ = isolatedCase('az', 'AZ', `
    PERFORM pg_temp.run_src('src_d1_policy');
    v_log := v_log || pg_temp.yes('M1 down 의 정책 DROP 구역: 회원권 정책 2개만 사라지고 기존 14개는 그대로',
      NOT EXISTS (SELECT 1 FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
                   AND p.policyname IN ('system_settings_market_pass_policy_no_client_write', 'system_settings_market_pass_content_no_client_write'))
      AND (SELECT count(*) FROM pg_policies p WHERE p.schemaname = 'public' AND p.tablename = 'system_settings'
             AND right(p.policyname, 16) = '_no_client_write' AND left(p.policyname, 16) = 'system_settings_') = 14);`)
const NEW_FUNCTIONS_CTX = () => `
DO $rh_new_functions$
BEGIN
  PERFORM pg_temp.guard();
  PERFORM pg_temp.ctx_set('new_functions', ${sqlString(`{${BUNDLE_NEW_FUNCTIONS().join(',')}}`)});
END
$rh_new_functions$;
`

// ── b: 주문·결제 통보 ──
const B1 = isolatedCase('b1', 'B1', `
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('영어 판매 켜기 → 대상 자료 없음(운영 영어 공개 자료 0)', pg_temp.save_prod(v_owner, 'english', '{"salesEnabled": true}'), 'code', 'PASS_PRODUCT_NO_ITEMS');
    v_log := v_log || pg_temp.ok('국어 판매 켜기(대표)', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": true}'), 'ok', 'true');
    n := public.build_market_pass_checkout_notice(v_prod);
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m1, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    v_log := v_log || pg_temp.ok('비공개: 일반 회원 주문 → PASS_NOT_OPEN', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B1X'), 30), 'code', 'PASS_NOT_OPEN');
    v_log := v_log || pg_temp.ok('대표 공개(하루 30)', pg_temp.save_pol(v_owner, '{"openToMembers": true}'), 'ok', 'true');
    n := public.build_market_pass_checkout_notice(v_prod);
    v_log := v_log || pg_temp.ok('결제 고지 문구(과목·가격·기간·하루 상한·환불 일수)', n, 'text', '국어 회원권 300,000원 · 365일' || chr(10) || '하루 30개 · 환불 7일');
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m1, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    v_log := v_log || pg_temp.ok('동의 기록', ak, 'ok', 'true');
    v_log := v_log || pg_temp.ok('고지 해시 다름 → PASS_NOTICE_CHANGED', public.record_market_pass_checkout_ack(v_m1, v_prod, gen_random_uuid(), repeat('b', 64), repeat('a', 64)), 'code', 'PASS_NOTICE_CHANGED');
    v_log := v_log || pg_temp.ok('가격 다름 → PASS_PRICE_CHANGED', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 290000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B1A'), 30), 'code', 'PASS_PRICE_CHANGED');
    oj := public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid, pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B1A'), 30);
    v_log := v_log || pg_temp.ok('주문 preparing', oj, 'status', 'preparing');
    o := (oj ->> 'order_uuid')::uuid;
    v_log := v_log || pg_temp.ok('같은 시도·같은 지문 → 그 주문', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B1A'), 30), 'reused', 'true');
    v_log := v_log || pg_temp.ok('같은 시도·다른 지문 → PASS_ATTEMPT_PAYLOAD_CONFLICT', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 300000, 'rh32-fp2', pg_temp.ctx('merchant'), pg_temp.oid_('B1A'), 30), 'code', 'PASS_ATTEMPT_PAYLOAD_CONFLICT');
    v_log := v_log || pg_temp.ok('선점', public.begin_market_pass_payapp_request(o), 'claimed', 'true');
    v_log := v_log || pg_temp.ok('선점 다시 → claimed:false', public.begin_market_pass_payapp_request(o), 'claimed', 'false');
    v_log := v_log || pg_temp.ok('결제창 저장 → ready', public.store_market_pass_payapp_request(o, pg_temp.mul('1001'), 'https://rh32.invalid/pay'), 'status', 'ready');
    -- 사이트 밖 통보(모르는 mul_no·var1 없음) → order_not_found·회원권 표·경보 행 변화 0
    v_x := (SELECT count(*) FROM public.market_pass_orders) + (SELECT count(*) FROM public.payment_reconciliation_alerts a WHERE a.created_at >= now());
    v_log := v_log || pg_temp.ok('사이트 밖 통보 → order_not_found', pg_temp.fb('9999', NULL, 4, 300000), 'result', 'order_not_found');
    v_log := v_log || pg_temp.ok('사이트 밖 통보: 회원권 주문·경보 행 변화 0', pg_temp.n((SELECT count(*) FROM public.market_pass_orders)
      + (SELECT count(*) FROM public.payment_reconciliation_alerts a WHERE a.created_at >= now()) - v_x), 'n', '0');
    -- 금액 불일치 → ignored + manual_review(paid_feedback_at 기록 안 됨, observed_paid_amount 기록)
    r := pg_temp.fb('1001', 'B1A', 4, 290000);
    v_log := v_log || pg_temp.ok('금액 불일치 → 사유 PAYAPP_FEEDBACK_AMOUNT_MISMATCH', r, 'reason', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH');
    v_log := v_log || pg_temp.ok('금액 불일치 주문 manual_review(PAYAPP_FEEDBACK_MISMATCH)', pg_temp.ord(o), 'failure_code', 'PAYAPP_FEEDBACK_MISMATCH');
    v_log := v_log || pg_temp.yes('paid_feedback_at 기록 안 됨·observed_paid_amount 290000', (pg_temp.ord(o) ->> 'paid_feedback_at') IS NULL
      AND pg_temp.ord(o) ->> 'observed_paid_amount' = '290000');
    v_log := v_log || pg_temp.ok('관측 금액 불일치 주문에 대표 paid_confirmed → PASS_REVIEW_AMOUNT_MISMATCH', public.resolve_market_pass_order_review(v_owner, o,
      'paid_confirmed', 'rh32 확인', pg_temp.mul('1001'), now(), NULL, NULL, NULL), 'code', 'PASS_REVIEW_AMOUNT_MISMATCH');
    r := pg_temp.fb('1001', 'B1A', 4, 300000);
    v_log := v_log || pg_temp.ok('맞는 금액 결제완료 → 부여', r, 'result', 'fulfilled');
    v_log := v_log || pg_temp.ok('같은 통보 두 번 → already_fulfilled', pg_temp.fb('1001', 'B1A', 4, 300000), 'result', 'already_fulfilled');
    -- 같은 과목 두 번째 결제: 통보가 저장보다 먼저(mul_no 묶기) → 저장 같은 값 성공·상태 그대로, 다른 값 → PASS_MUL_NO_MISMATCH
    o2 := pg_temp.order_(v_m1, 'B1B', NULL, false);
    v_log := v_log || pg_temp.ok('통보가 저장보다 먼저 → 부여', pg_temp.fb('1002', 'B1B', 4, 300000), 'result', 'fulfilled');
    v_log := v_log || pg_temp.ok('그 뒤 저장(같은 mul_no) → 상태 그대로 completed', public.store_market_pass_payapp_request(o2, pg_temp.mul('1002'), 'u'), 'status', 'completed');
    v_log := v_log || pg_temp.ok('다른 mul_no 저장 → PASS_MUL_NO_MISMATCH', public.store_market_pass_payapp_request(o2, pg_temp.mul('1003'), 'u'), 'code', 'PASS_MUL_NO_MISMATCH');
    v_log := v_log || pg_temp.yes('두 번째 기간은 첫 기간 끝에 이어 붙음', (pg_temp.grt(pg_temp.grant_of(o2)) ->> 'starts_at')::timestamptz
      = (pg_temp.grt(pg_temp.grant_of(o)) ->> 'ends_at')::timestamptz);`)
const B2 = isolatedCase('b2', 'B2', `
    PERFORM pg_temp.open_sales(30);
    -- 판매 끔 → prepare 거절
    v_log := v_log || pg_temp.ok('판매 끄기(대표)', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": false}'), 'ok', 'true');
    n := public.build_market_pass_checkout_notice(v_prod);
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m1, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    v_log := v_log || pg_temp.ok('판매 끔 → PASS_SALES_CLOSED', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B2A'), 30), 'code', 'PASS_SALES_CLOSED');
    v_log := v_log || pg_temp.ok('판매 다시 켜기', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": true}'), 'ok', 'true');
    -- prepare 뒤 판매 끔 → begin 거절·그 preparing 주문만 failed(PASS_SALES_CLOSED). 이미 ready 인 주문에 begin 다시 → claimed:false·그대로
    n := public.build_market_pass_checkout_notice(v_prod);
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m2, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    o := (public.prepare_market_pass_order(v_m2, v_prod, v_id, (ak ->> 'ack_id')::uuid, pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B2B'), 30) ->> 'order_uuid')::uuid;
    o2 := pg_temp.order_(v_m3, 'B2C', '2003', false);
    v_log := v_log || pg_temp.ok('판매 끄기', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": false}'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('prepare 뒤 판매 끔 → begin claimed:false', public.begin_market_pass_payapp_request(o), 'claimed', 'false');
    v_log := v_log || pg_temp.yes('그 preparing 주문만 failed(PASS_SALES_CLOSED)', pg_temp.ord(o) ->> 'status' = 'failed' AND pg_temp.ord(o) ->> 'failure_code' = 'PASS_SALES_CLOSED');
    v_log := v_log || pg_temp.ok('이미 ready 인 주문에 begin 다시 → claimed:false', public.begin_market_pass_payapp_request(o2), 'claimed', 'false');
    v_log := v_log || pg_temp.ok('ready 주문 상태 그대로(failed 로 덮지 않음)', pg_temp.ord(o2), 'status', 'ready');
    v_log := v_log || pg_temp.ok('판매 다시 켜기', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": true}'), 'ok', 'true');
    -- 동의 기록의 하루 상한이 지금 설정과 다름 → PASS_ACK_MISMATCH
    n := public.build_market_pass_checkout_notice(v_prod);
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m1, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    v_log := v_log || pg_temp.ok('하루 상한 20 으로', pg_temp.save_pol(v_owner, '{"dailyDownloadLimit": 20}'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('동의 때 상한과 다름 → PASS_ACK_MISMATCH', public.prepare_market_pass_order(v_m1, v_prod, v_id, (ak ->> 'ack_id')::uuid,
      pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B2D'), 30), 'code', 'PASS_ACK_MISMATCH');
    -- ready_unknown(mul_no NULL) 주문에 결제완료 → mul_no 한 번 채우고 부여
    o3 := pg_temp.order_(v_m1, 'B2E', NULL, false);
    v_log := v_log || pg_temp.ok('ready_unknown 결제완료 → 부여', pg_temp.fb('2005', 'B2E', 4, 300000), 'result', 'fulfilled');
    v_log := v_log || pg_temp.ok('mul_no 채워짐', pg_temp.ord(o3), 'mul_no', pg_temp.mul('2005'));
    -- 요청 취소(8) → expired, 늦은 결제완료(expired 주문) → 부여
    o4 := pg_temp.order_(v_m2, 'B2F', '2006', false);
    r := pg_temp.fb('2006', 'B2F', 8, 300000);
    v_log := v_log || pg_temp.ok('요청 취소(8) → expired', pg_temp.ord(o4), 'status', 'expired');
    v_log := v_log || pg_temp.ok('expired 주문에 늦은 결제완료 → 부여', pg_temp.fb('2006', 'B2F', 4, 300000), 'result', 'fulfilled');
    -- pay_date NULL 결제완료 → paid_at_effective = paid_feedback_at, 환불 기한 NULL 아님 / pay_type 불일치 → warning 경보·부여
    o := pg_temp.order_(v_m3, 'B2G', '2007', false);
    r := pg_temp.fb('2007', 'B2G', 4, 300000, NULL, 99);
    v_log := v_log || pg_temp.ok('pay_date NULL·pay_type 다름 결제완료 → 부여', r, 'result', 'fulfilled');
    v_log := v_log || pg_temp.ok('pay_type 불일치 표시(경보는 처리기가 남김 — 6-4)', r, 'pay_type_mismatch', 'true');
    v_log := v_log || pg_temp.yes('pay_date NULL → 환불 기한 NULL 아님(통보 기록 시각 기준)', public.market_pass_refund_deadline(pg_temp.grant_of(o)) IS NOT NULL
      AND (pg_temp.ord(o) ->> 'paid_feedback_at') IS NOT NULL);
    -- 금액이 다른 결제완료가 다시 옴 → 금액 검증에서 ignored(PAYAPP_FEEDBACK_AMOUNT_MISMATCH)·주문·기간 그대로
    --   (계획 13-4 b 의 'paid_amount_conflict:true' 는 기대 금액과 같은데 기록된 paid_amount 와 다를 때만 — 다른 금액은 먼저 ignored 로 끝난다)
    r := pg_temp.fb('2007', 'B2G', 4, 1000);
    v_log := v_log || pg_temp.ok('부여 뒤 다른 금액 결제완료 → ignored', r, 'reason', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH');
    v_log := v_log || pg_temp.yes('주문 completed·기간 active 그대로', pg_temp.ord(o) ->> 'status' = 'completed' AND pg_temp.grt(pg_temp.grant_of(o)) ->> 'status' = 'active');`)
const B3 = isolatedCase('b3', 'B3', `
    PERFORM pg_temp.open_sales(30);
    -- 탈퇴 회원 결제 → 보류(PAYMENT_FOR_WITHDRAWN_MEMBER·late_payment), 재통보 → 그대로, resolve 거절, 직원 닫기 거절
    o := pg_temp.order_(v_m3, 'B3A', '3001', false);
    PERFORM pg_temp.mark_withdrawn(v_m3);
    v_log := v_log || pg_temp.ok('탈퇴 회원 결제 → withdrawn_member_hold', pg_temp.fb('3001', 'B3A', 4, 300000), 'result', 'withdrawn_member_hold');
    v_log := v_log || pg_temp.yes('부여 없음·manual_review(PAYMENT_FOR_WITHDRAWN_MEMBER)·late_payment 기록', pg_temp.grant_of(o) IS NULL
      AND pg_temp.ord(o) ->> 'status' = 'manual_review' AND pg_temp.ord(o) ->> 'failure_code' = 'PAYMENT_FOR_WITHDRAWN_MEMBER'
      AND EXISTS (SELECT 1 FROM public.withdrawn_member_record_events e WHERE e.user_id = v_m3 AND e.kind = 'late_payment' AND e.ref_id = o));
    v_log := v_log || pg_temp.ok('보류 주문에 4 재통보 → withdrawn_member_hold', pg_temp.fb('3001', 'B3A', 4, 300000), 'result', 'withdrawn_member_hold');
    v_log := v_log || pg_temp.ok('보류 주문 상태 그대로', pg_temp.ord(o), 'failure_code', 'PAYMENT_FOR_WITHDRAWN_MEMBER');
    v_log := v_log || pg_temp.ok('보류 주문에 금액 불일치 4 → ignored(상태 그대로)', pg_temp.fb('3001', 'B3A', 4, 1000), 'result', 'ignored');
    v_log := v_log || pg_temp.ok('보류 주문 금액 불일치 critical 경보', pg_temp.open_alert('PASS_HELD_OR_CLOSED_ORDER_FEEDBACK_MISMATCH'), 'n', '1');
    v_log := v_log || pg_temp.ok('보류 주문 resolve(cancel_handled) → PASS_REVIEW_MEMBER_WITHDRAWN', public.resolve_market_pass_order_review(v_owner, o,
      'cancel_handled', 'rh32', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
    v_log := v_log || pg_temp.ok('보류 주문 paid_confirmed → PASS_REVIEW_MEMBER_WITHDRAWN', public.resolve_market_pass_order_review(v_owner, o,
      'paid_confirmed', 'rh32', NULL, NULL, NULL, NULL, NULL), 'code', 'PASS_REVIEW_MEMBER_WITHDRAWN');
    v_log := v_log || pg_temp.ok('직원 탈퇴 보류 닫기 → PASS_HELD_ORDER_OWNER_ONLY', public.close_withdrawn_member_market_pass_order(v_staff, o, 'bank_transfer', 'rh32', 'rh32-op1'), 'code', 'PASS_HELD_ORDER_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 닫기(계좌이체)', public.close_withdrawn_member_market_pass_order(v_owner, o, 'bank_transfer', 'rh32 송금', 'rh32-op2'), 'closed', 'true');
    v_log := v_log || pg_temp.ok('닫은 뒤 4 재통보 → closed_order_feedback', pg_temp.fb('3001', 'B3A', 4, 300000), 'result', 'closed_order_feedback');
    v_log := v_log || pg_temp.ok('닫은 주문 failed 그대로', pg_temp.ord(o), 'status', 'failed');
    v_log := v_log || pg_temp.yes('닫힌 주문 늦은 결제완료 경보: 회원을 찾는 키 없음', NOT EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
      WHERE a.code = 'PASS_CLOSED_ORDER_PAID_FEEDBACK' AND a.created_at >= now()
        AND (a.details ? 'payment_order_id' OR a.details ? 'mul_no' OR a.details ? 'order_id' OR a.details ? 'user_id'))
      AND EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.code = 'PASS_CLOSED_ORDER_PAID_FEEDBACK' AND a.created_at >= now()));
    -- PAYAPP_READY_CANCEL_FAILED 를 cancel_handled(bank_transfer) 로 닫은 뒤 늦은 4 → closed_order_feedback, 다시 resolve → PASS_REVIEW_ORDER_CLOSED
    o2 := pg_temp.order_(v_m1, 'B3B', '3002', false);
    PERFORM public.mark_market_pass_order_terminal(o2, 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    v_log := v_log || pg_temp.ok('대표 cancel_handled(계좌이체·취소 안 됨)', public.resolve_market_pass_order_review(v_owner, o2, 'cancel_handled', 'rh32',
      NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'after_status', 'failed');
    v_log := v_log || pg_temp.ok('닫은 뒤 늦은 4 → closed_order_feedback', pg_temp.fb('3002', 'B3B', 4, 300000), 'result', 'closed_order_feedback');
    v_log := v_log || pg_temp.ok('닫은 주문 paid_confirmed → PASS_REVIEW_NOT_PENDING', public.resolve_market_pass_order_review(v_owner, o2, 'paid_confirmed', 'rh32',
      NULL, NULL, NULL, NULL, NULL), 'code', 'PASS_REVIEW_NOT_PENDING');`)
const B4 = isolatedCase('b4', 'B4', `
    PERFORM pg_temp.open_sales(30);
    -- 관리자 결제 확인(통보 없는 PAYAPP_READY_CANCEL_FAILED): 직원 → 대표만, 사이트 밖 번호 → 거절, 다른 표 번호 → 거절, 대표 → 부여
    o := pg_temp.order_(v_m1, 'B4A', NULL, false);
    v_log := v_log || pg_temp.ok('끝 상태 manual_review', public.mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED'), 'changed', 'true');
    v_log := v_log || pg_temp.ok('직원 paid_confirmed(통보 없음) → PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY', public.resolve_market_pass_order_review(v_staff, o,
      'paid_confirmed', 'rh32', pg_temp.mul('4001'), now(), NULL, NULL, NULL), 'code', 'PASS_REVIEW_PAID_CONFIRM_OWNER_ONLY');
    PERFORM pg_temp.webhook('4999', 4, 'ignored', 'PAYAPP_FOREIGN_FEEDBACK');
    v_log := v_log || pg_temp.ok('사이트 밖 통보 번호 → PASS_REVIEW_MUL_NO_FOREIGN', public.resolve_market_pass_order_review(v_owner, o,
      'paid_confirmed', 'rh32', pg_temp.mul('4999'), now(), NULL, NULL, NULL), 'code', 'PASS_REVIEW_MUL_NO_FOREIGN');
    o2 := pg_temp.order_(v_m2, 'B4B', '4002', false);
    v_log := v_log || pg_temp.ok('다른 주문에 있는 번호 → PASS_REVIEW_MUL_NO_DUPLICATED', public.resolve_market_pass_order_review(v_owner, o,
      'paid_confirmed', 'rh32', pg_temp.mul('4002'), now(), NULL, NULL, NULL), 'code', 'PASS_REVIEW_MUL_NO_DUPLICATED');
    v_log := v_log || pg_temp.ok('대표 paid_confirmed → completed', public.resolve_market_pass_order_review(v_owner, o,
      'paid_confirmed', 'rh32 콘솔 확인', pg_temp.mul('4001'), now(), NULL, NULL, NULL), 'after_status', 'completed');
    v_log := v_log || pg_temp.yes('admin_paid_confirmed_at 기록·기간 부여', (pg_temp.ord(o) ->> 'admin_paid_confirmed_at') IS NOT NULL AND pg_temp.grant_of(o) IS NOT NULL);
    -- 관리자 확인 주문에 var1 없는 결제완료(같은 금액) → ignored(PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK)·paid_feedback_at NULL, 결과에 회원 키 없음(p2)
    r := pg_temp.fb('4001', NULL, 4, 300000);
    v_log := v_log || pg_temp.ok('var1 없는 결제완료 → PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK', r, 'reason', 'PASS_ADMIN_CONFIRMED_UNVERIFIED_FEEDBACK');
    v_log := v_log || pg_temp.yes('paid_feedback_at 그대로 NULL', (pg_temp.ord(o) ->> 'paid_feedback_at') IS NULL);
    v_log := v_log || pg_temp.yes('p2: 결과에 회원을 찾는 키 없음', NOT (r ?| ARRAY['payment_order_id', 'order_id', 'mul_no', 'user_id']));`)
const B5 = isolatedCase('b5', 'B5', `
    PERFORM pg_temp.open_sales(30);
    -- B1(8판): 대표가 B 의 결제번호 X 로 A 를 결제 확인 → X 결제완료(var1=B) 불일치 → B manual_review → 콘솔 취소(var1=B) 가 A 에 기록 → A 격리 → 수동 완료
    a := pg_temp.order_(v_m1, 'B5A', NULL, false);
    b := pg_temp.order_(v_m2, 'B5B', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    v_log := v_log || pg_temp.ok('A 를 X 로 결제 확인(잘못 대조)', public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32 콘솔',
      pg_temp.mul('5001'), now(), NULL, NULL, NULL), 'after_status', 'completed');
    ga := pg_temp.grant_of(a);
    r := pg_temp.fb('5001', 'B5B', 4, 300000);
    v_log := v_log || pg_temp.ok('X 결제완료(var1=B) → PAYAPP_ORDER_REFERENCE_MISMATCH', r, 'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');
    v_log := v_log || pg_temp.ok('B manual_review(PAYAPP_FEEDBACK_MISMATCH)', pg_temp.ord(b), 'failure_code', 'PAYAPP_FEEDBACK_MISMATCH');
    r := pg_temp.fb('5001', 'B5B', 9, 300000);
    v_log := v_log || pg_temp.ok('X 승인취소(var1=B) → A 에 표식', r, 'result', 'cancel_marker_recorded');
    v_log := v_log || pg_temp.ok('표식 주문 = A', r, 'payment_order_id', a::text);
    v_log := v_log || pg_temp.ok('reference_mismatch 표시', r, 'reference_mismatch', 'true');
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('A 처리 → 외부 취소 격리', public.process_market_pass_cancellation(a), 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.ok('A 기간 held', pg_temp.grt(ga), 'status', 'held');
    v_log := v_log || pg_temp.yes('B 는 그대로(manual_review·표식 없음)', pg_temp.ord(b) ->> 'status' = 'manual_review' AND (pg_temp.ord(b) ->> 'cancel_feedback_at') IS NULL);
    v_log := v_log || pg_temp.ok('A 수동 완료(콘솔 취소 확인)', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(a, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 11-5 정리', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('A refunded', pg_temp.ord(a), 'status', 'refunded');
    v_log := v_log || pg_temp.ok('직원은 B 를 못 닫음 → PASS_REVIEW_CANCEL_OWNER_ONLY', public.resolve_market_pass_order_review(v_staff, b, 'cancel_handled', 'rh32',
      NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 B 닫기(콘솔 취소로 돌려줌)', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32 A 쪽 취소로 돌려줌',
      NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'after_status', 'failed');
    -- 통보로 확인된 주문에 var1 다른 결제완료 → 무시
    o := pg_temp.order_(v_m3, 'B5C', '5003', true);
    v_log := v_log || pg_temp.ok('통보 확인 주문의 번호에 var1 다른 통보 → PAYAPP_ORDER_REFERENCE_MISMATCH', pg_temp.fb('5003', 'B5B', 9, 300000),
      'reason', 'PAYAPP_ORDER_REFERENCE_MISMATCH');`)
const B6 = isolatedCase('b6', 'B6', `
    PERFORM pg_temp.open_sales(30);
    -- p1: 돈 위험 manual_review 는 끝 상태 함수로 닫지 못함 / p3: 결제 증거 있는 주문 직접 failed 금지 / 8 은 관측 금액이 있으면 그대로
    o := pg_temp.order_(v_m1, 'B6A', '6001', false);
    PERFORM pg_temp.fb('6001', 'B6A', 4, 290000);
    v_log := v_log || pg_temp.ok('관측 금액 기록', pg_temp.ord(o), 'observed_paid_amount', '290000');
    v_log := v_log || pg_temp.err('p1: manual_review 를 끝 상태 함수로 닫기 → PASS_INPUT_INVALID',
      format('SELECT public.mark_market_pass_order_terminal(%L::uuid, %L, %L, %L)', o, 'manual_review', 'failed', 'X'), 'PASS_INPUT_INVALID');
    v_log := v_log || pg_temp.err('p3: 결제 증거 있는 주문 직접 failed → PASS_ORDER_PAID_TERMINAL_FORBIDDEN',
      format('UPDATE public.market_pass_orders SET status = %L WHERE id = %L::uuid', 'failed', o), 'PASS_ORDER_PAID_TERMINAL_FORBIDDEN');
    v_log := v_log || pg_temp.ok('관측 금액 있는 주문에 8 → unchanged', pg_temp.fb('6001', 'B6A', 8, 300000), 'result', 'unchanged');
    -- p4: preparing 주문에 결제완료 → recorded_pending·manual_review → 직원 paid_confirmed(통보 확인) → completed
    n := public.build_market_pass_checkout_notice(v_prod);
    v_id := gen_random_uuid();
    ak := public.record_market_pass_checkout_ack(v_m2, v_prod, v_id, n ->> 'sha256', repeat('a', 64));
    o2 := (public.prepare_market_pass_order(v_m2, v_prod, v_id, (ak ->> 'ack_id')::uuid, pg_temp.ctx('pm'), 300000, 'rh32-fp', pg_temp.ctx('merchant'), pg_temp.oid_('B6B'), 30) ->> 'order_uuid')::uuid;
    v_log := v_log || pg_temp.ok('p4: preparing 결제완료 → recorded_pending', pg_temp.fb('6002', 'B6B', 4, 300000), 'result', 'recorded_pending');
    v_log := v_log || pg_temp.ok('p4: manual_review', pg_temp.ord(o2), 'status', 'manual_review');
    v_log := v_log || pg_temp.ok('p4: 직원 paid_confirmed(통보로 확인된 주문) → completed', public.resolve_market_pass_order_review(v_staff, o2, 'paid_confirmed', 'rh32 통보 확인',
      NULL, NULL, NULL, NULL, NULL), 'after_status', 'completed');
    v_log := v_log || pg_temp.yes('p4: 직원 확인 → 대표 관리자 알림(같은 거래)', EXISTS (SELECT 1 FROM public.admin_events e WHERE e.created_at >= now() AND e.required_permission = 'owner'));`)
const B7 = isolatedCase('b7', 'B7', `
    PERFORM pg_temp.open_sales(30);
    -- n1~n3: A(300,000) 에 B(250,000 — 가격 변경 뒤) 결제번호가 잘못 붙은 경우
    a := pg_temp.order_(v_m1, 'B7A', NULL, false);
    v_log := v_log || pg_temp.ok('가격 250,000 으로', pg_temp.save_prod(v_owner, 'korean', '{"price": 250000}'), 'ok', 'true');
    b := pg_temp.order_(v_m2, 'B7B', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    v_log := v_log || pg_temp.ok('A 를 X 로 결제 확인', public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32 콘솔',
      pg_temp.mul('7101'), now(), NULL, NULL, NULL), 'after_status', 'completed');
    ga := pg_temp.grant_of(a);
    PERFORM pg_temp.fb('7101', 'B7B', 4, 250000);
    r := pg_temp.fb('7101', 'B7B', 9, 250000);
    v_log := v_log || pg_temp.ok('n1: B 금액(250,000) 취소(var1=B) → A 에 표식', r, 'result', 'cancel_marker_recorded');
    v_log := v_log || pg_temp.ok('n1: 참조 주문 = B', r, 'reference_order_uuid', b::text);
    v_log := v_log || pg_temp.ok('n1: A 의 reference_mismatch_order_id = B', pg_temp.ord(a), 'reference_mismatch_order_id', b::text);
    v_log := v_log || pg_temp.ok('n3: critical 경보는 B 열쇠', pg_temp.alert_of('PASS_REFERENCE_MISMATCH_CANCEL') -> 'details', 'payment_order_id', b::text);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('n1: A 격리', public.process_market_pass_cancellation(a), 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.yes('n2: A 경보 문구(다른 회원권 주문의 결제)', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts x
      WHERE x.code = 'PAYAPP_EXTERNAL_CANCEL' AND x.details ->> 'payment_order_id' = a::text AND position('다른 회원권 주문의 결제가' IN x.message) = 1));
    v_log := v_log || pg_temp.ok('n2: 격리 해제 거절', public.release_market_pass_hold(v_owner, ga, 'rh32 콘솔 대조', NULL), 'code', 'PASS_HOLD_RELEASE_REFERENCE_MISMATCH');
    v_log := v_log || pg_temp.ok('n2: A 수동 완료', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(a, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 11-5 정리', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('n3: B 계좌이체로 닫기 거절', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32',
      NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
    v_log := v_log || pg_temp.ok('n3: B 취소 요청으로 닫기 거절', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32',
      NULL, NULL, 'payapp_cancel_request', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
    v_log := v_log || pg_temp.ok('n3: B 콘솔 취소됨으로 닫기', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32 콘솔 취소로 돌려줌',
      NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'after_status', 'failed');
    v_log := v_log || pg_temp.ok('n3: B 경보 해소', pg_temp.open_alert('PASS_REFERENCE_MISMATCH_CANCEL'), 'n', '0');`)
const B8 = isolatedCase('b8', 'B8', `
    PERFORM pg_temp.open_sales(30);
    -- S5(p1·p2): B 쪽 경보의 생성 조건과 해소. A 는 관리자 결제 확인(X), B 는 var1
    -- S5a: B 를 먼저 '취소됨'+콘솔 취소로 닫음 → X 취소 → B 경보 없음
    a := pg_temp.order_(v_m1, 'B8A1', NULL, false);
    b := pg_temp.order_(v_m2, 'B8B1', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32', pg_temp.mul('8301'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.fb('8301', 'B8B1', 4, 300000);
    PERFORM public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
    v_log := v_log || pg_temp.ok('S5a: X 취소 → A 표식', pg_temp.fb('8301', 'B8B1', 9, 300000), 'reference_mismatch', 'true');
    v_log := v_log || pg_temp.ok('S5a: 이미 닫힌 B 에 경보 없음', pg_temp.codes_of(b), 'codes', '-');
    -- S5b: B 를 먼저 계좌이체로 닫음 → X 취소 → 이중 환불 의심(5-3 ②)
    a := pg_temp.order_(v_m1, 'B8A2', NULL, false);
    b := pg_temp.order_(v_m2, 'B8B2', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32', pg_temp.mul('8302'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.fb('8302', 'B8B2', 4, 300000);
    PERFORM public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL);
    PERFORM pg_temp.fb('8302', 'B8B2', 9, 300000);
    v_log := v_log || pg_temp.ok('S5b: B 이중 환불 의심', pg_temp.codes_of(b), 'codes', 'PAYAPP_DOUBLE_REFUND_SUSPECTED');
    -- S5c: B 가 ready_unknown → X 취소 → B 경보 → B 만료(결제 증거 없음)로 해소
    a := pg_temp.order_(v_m1, 'B8A3', NULL, false);
    b := pg_temp.order_(v_m2, 'B8B3', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32', pg_temp.mul('8303'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.fb('8303', 'B8B3', 9, 300000);
    v_log := v_log || pg_temp.ok('S5c: B 경보', pg_temp.codes_of(b), 'codes', 'PASS_REFERENCE_MISMATCH_CANCEL');
    v_log := v_log || pg_temp.ok('S5c: B 만료', public.mark_market_pass_order_terminal(b, 'ready_unknown', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED'), 'changed', 'true');
    v_log := v_log || pg_temp.ok('S5c: B 경보 해소', pg_temp.codes_of(b), 'codes', '-');
    -- S5e: B 가 manual_review 로 열린 채 A 수동 완료 → B 경보 해소(B 닫기 가드는 그대로)
    a := pg_temp.order_(v_m1, 'B8A4', NULL, false);
    b := pg_temp.order_(v_m2, 'B8B4', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32', pg_temp.mul('8304'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.fb('8304', 'B8B4', 4, 300000);
    PERFORM pg_temp.fb('8304', 'B8B4', 9, 300000);
    v_log := v_log || pg_temp.ok('S5e: B 경보', pg_temp.codes_of(b), 'codes', 'PASS_REFERENCE_MISMATCH_CANCEL');
    PERFORM public.process_market_pass_cancellation(a);
    v_log := v_log || pg_temp.ok('S5e: A 수동 완료', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(a, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 11-5', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('S5e: B 경보 해소', pg_temp.codes_of(b), 'codes', '-');
    v_log := v_log || pg_temp.ok('S5e: B 닫기 가드 그대로', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32',
      NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');`)

// A = 관리자 결제 확인(X) 주문, B = var1 주문(ready_unknown) — B1 계열 도우미
const ADMIN_A = (v, user, tag, mul) => `    ${v} := pg_temp.order_(${user}, '${tag}', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(${v}, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, ${v}, 'paid_confirmed', 'rh32 콘솔', pg_temp.mul('${mul}'), now(), NULL, NULL, NULL);`
const B9 = isolatedCase('b9', 'B9', `
    PERFORM pg_temp.open_sales(30);
    PERFORM pg_temp.actors();
    -- S4 T3: A 가 이미 계좌이체로 환불된 관리자 확인 주문 → 늦은 X 취소(var1=B) → A 에 표식 → 이중 환불 의심
    b := pg_temp.order_(v_m2, 'B9B1', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A1', '9301')}
    rid := pg_temp.request(v_m1, pg_temp.grant_of(a));
    v_log := v_log || pg_temp.ok('T3 관리자 확인 주문 대표 처리 → manual_required', public.admin_refund_market_pass(v_owner, rid, NULL, NULL), 'status', 'manual_required');
    v_log := v_log || pg_temp.ok('T3 계좌이체 완료', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32 계좌', 'not_cancelled'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('T3 X 취소(var1=B) → A 표식', pg_temp.fb('9301', 'B9B1', 9, 300000), 'reference_mismatch', 'true');
    v_log := v_log || pg_temp.ok('T3 A 처리 → double_refund_suspected', public.process_market_pass_cancellation(a), 'result', 'double_refund_suspected');
    -- S4 T4: 부분취소(70) X(var1=B) → A 부분 표식 → ⑫ → 잔액 승인취소(9) → ④ → 수동 완료(취소됨), B 그대로
    b := pg_temp.order_(v_m2, 'B9B2', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A2', '9302')}
    v_log := v_log || pg_temp.ok('T4 부분취소 X(var1=B) → A 표식', pg_temp.fb70(NULL, '9302', 100000, 300000, 'B9B2'), 'reference_mismatch', 'true');
    v_log := v_log || pg_temp.ok('T4 ⑫', public.process_market_pass_cancellation(a), 'result', 'partial_cancel_quarantined');
    v_log := v_log || pg_temp.ok('T4 잔액 승인취소(var1=B) → A 표식', pg_temp.fb('9302', 'B9B2', 9, 200000), 'reference_mismatch', 'true');
    v_log := v_log || pg_temp.ok('T4 ④ already_quarantined', public.process_market_pass_cancellation(a), 'result', 'already_quarantined');
    v_log := v_log || pg_temp.ok('T4 수동 완료(콘솔 전액 취소)', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(a, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 콘솔 전액 취소', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('T4 B 그대로 ready_unknown', pg_temp.ord(b), 'status', 'ready_unknown');
    -- s6 U1: A 수동 완료는 B 의 PASS_REFERENCE_MISMATCH_CANCEL 만 닫고 B 의 다른 경보·무관 주문 C 의 같은 코드 경보는 그대로
    b := pg_temp.order_(v_m2, 'B9B3', NULL, false);
    o3 := pg_temp.order_(v_m3, 'B9C3', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A3', '9303')}
    PERFORM pg_temp.fb('9303', 'B9B3', 4, 300000);
    PERFORM public.market_pass_record_alert('PAYAPP_FEEDBACK_MISMATCH', 'critical', 'rh32 B 다른 경보', jsonb_build_object('payment_order_id', b));
    PERFORM public.market_pass_record_alert('PASS_REFERENCE_MISMATCH_CANCEL', 'critical', 'rh32 C 무관 경보', jsonb_build_object('payment_order_id', o3));
    PERFORM pg_temp.fb('9303', 'B9B3', 9, 300000);
    PERFORM public.process_market_pass_cancellation(a);
    v_log := v_log || pg_temp.ok('U1 A 수동 완료', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(a, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 콘솔', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('U1 B 의 다른 경보는 남음', pg_temp.codes_of(b), 'codes', 'PAYAPP_FEEDBACK_MISMATCH');
    v_log := v_log || pg_temp.ok('U1 무관 주문 C 경보 그대로', pg_temp.codes_of(o3), 'codes', 'PASS_REFERENCE_MISMATCH_CANCEL');
    v_log := v_log || pg_temp.ok('U1 B 계좌이체 닫기 가드 그대로', public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32', NULL, NULL,
      'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_REFERENCE_MISMATCH_CANCELLED');
    PERFORM public.mark_market_pass_order_terminal(o3, 'ready_unknown', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED');
    v_log := v_log || pg_temp.ok('U1 C 만료는 B 경보에 영향 없음', pg_temp.codes_of(b), 'codes', 'PAYAPP_FEEDBACK_MISMATCH');
    -- s6 U2: B 가 페이앱 취소 요청으로 닫힘 → X 취소 → B 경보 없음 / B 계좌이체 닫힘 → 9 → 64 반복 → 오류 없이 이중 환불 경보 1건(A 열쇠 아님)
    b := pg_temp.order_(v_m2, 'B9B4', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A4', '9304')}
    PERFORM pg_temp.fb('9304', 'B9B4', 4, 300000);
    PERFORM public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32 요청', NULL, NULL, 'payapp_cancel_request', 'not_cancelled', NULL);
    PERFORM pg_temp.fb('9304', 'B9B4', 9, 300000);
    v_log := v_log || pg_temp.ok('U2 취소 요청으로 닫은 B → 이중 환불 아님', pg_temp.codes_of(b), 'codes', '-');
    b := pg_temp.order_(v_m3, 'B9B5', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A5', '9305')}
    PERFORM pg_temp.fb('9305', 'B9B5', 4, 300000);
    PERFORM public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32 계좌', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL);
    PERFORM pg_temp.fb('9305', 'B9B5', 9, 300000);
    v_log := v_log || pg_temp.ok('U2 64 반복 → 오류 없이 기록', pg_temp.fb('9305', 'B9B5', 64, 300000), 'result', 'cancel_marker_recorded');
    v_log := v_log || pg_temp.ok('U2 B 이중 환불 경보 1건', pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts x WHERE x.code = 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
      AND x.created_at >= now() AND x.details ->> 'payment_order_id' = b::text)), 'n', '1');
    v_log := v_log || pg_temp.ok('U2 A 열쇠 이중 환불 경보 0', pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts x WHERE x.code = 'PAYAPP_DOUBLE_REFUND_SUSPECTED'
      AND x.created_at >= now() AND x.details ->> 'payment_order_id' = a::text)), 'n', '0');
    -- S5d: reference_mismatch_order_id 한 번 쓰기, 같은 X 의 64 재통보 → 이미 기록·열 그대로
    b := pg_temp.order_(v_m2, 'B9B6', NULL, false);
${ADMIN_A('a', 'v_m1', 'B9A6', '9306')}
    PERFORM pg_temp.fb('9306', 'B9B6', 4, 300000);
    PERFORM pg_temp.fb('9306', 'B9B6', 9, 300000);
    v_log := v_log || pg_temp.err('S5d reference_mismatch_order_id 다시 쓰기 → PASS_ORDER_WRITE_ONCE',
      format('UPDATE public.market_pass_orders SET reference_mismatch_order_id = %L::uuid WHERE id = %L::uuid', a, a), 'PASS_ORDER_WRITE_ONCE');
    v_log := v_log || pg_temp.ok('S5d 64 재통보 → already_recorded', pg_temp.fb('9306', 'B9B6', 64, 300000), 'already_recorded', 'true');
    v_log := v_log || pg_temp.ok('S5d 열 그대로 B', pg_temp.ord(a), 'reference_mismatch_order_id', b::text);`)

// ── c: 이어 붙임·앞당김·기한 ──
const NO_OVERLAP = `    v_log := v_log || pg_temp.ok('겹치는 살아 있는 기간 0건', pg_temp.n((SELECT count(*) FROM public.market_pass_grants x JOIN public.market_pass_grants y
      ON x.user_id = y.user_id AND x.workspace_subject = y.workspace_subject AND x.id < y.id
     WHERE x.status IN ('active', 'refund_pending', 'held') AND y.status IN ('active', 'refund_pending', 'held')
       AND x.starts_at < y.ends_at AND y.starts_at < x.ends_at)), 'n', '0');`
const C1 = isolatedCase('c1', 'C1', `
    PERFORM pg_temp.open_sales(30);
    -- 지금 기간 G1 환불(회원 요청 → 대표 처리 → 성공 기록 → 확정) → 뒤 기간 G2 앞당김, G2 기한은 그대로(결제 승인 시각 기준)
    o := pg_temp.order_(v_m1, 'C1A', '1101', true);
    o2 := pg_temp.order_(v_m1, 'C1B', '1102', true);
    g1 := pg_temp.grant_of(o);
    g2 := pg_temp.grant_of(o2);
    v_log := v_log || pg_temp.yes('G2 는 G1 끝에 이어 붙음', (pg_temp.grt(g2) ->> 'starts_at')::timestamptz = (pg_temp.grt(g1) ->> 'ends_at')::timestamptz);
${NO_OVERLAP}
    v_t := public.market_pass_refund_deadline(g2);
    rid := pg_temp.request(v_m1, g1);
    v_log := v_log || pg_temp.ok('대표 처리 → processing', public.admin_refund_market_pass(v_owner, rid, 'rh32', NULL), 'status', 'processing');
    PERFORM public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('1101'), now());
    v_log := v_log || pg_temp.ok('확정', public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('1101'), now(), 'processor'), 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('G2 앞당겨짐(지금 시작)', (pg_temp.grt(g2) ->> 'starts_at')::timestamptz <= now());
    v_log := v_log || pg_temp.yes('G2 기한 그대로(시작일이 아니라 결제 승인 시각 기준)', public.market_pass_refund_deadline(g2) = v_t);
${NO_OVERLAP}
    -- S3a: 앞당겨진 G2 에서 받으면 G2 는 환불 불가
    v_log := v_log || pg_temp.ok('앞당겨진 G2 로 다운로드', ${DL('v_m1', 'v_k1', 'v_f1')}, 'grant_id', g2::text);
    v_log := v_log || pg_temp.ok('받은 G2 → PASS_REFUND_DOWNLOADED', public.request_market_pass_refund(v_m1, g2, gen_random_uuid()), 'code', 'PASS_REFUND_DOWNLOADED');`)
const C2 = isolatedCase('c2', 'C2', `
    PERFORM pg_temp.open_sales(30);
    -- 뒤 기간이 held 인 채 앞 기간 환불 → 뒤 기간도 앞당겨짐 → 격리 해제(held → active) → 겹침 0
    -- (격리 해제는 관리자 결제 확인 주문에만 — 12-2) G2 = 관리자 결제 확인 주문
    o := pg_temp.order_(v_m1, 'C2A', '1201', true);
    o2 := pg_temp.order_(v_m1, 'C2B', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(o2, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o2, 'paid_confirmed', 'rh32', pg_temp.mul('1202'), now(), NULL, NULL, NULL);
    g1 := pg_temp.grant_of(o);
    g2 := pg_temp.grant_of(o2);
    PERFORM pg_temp.fb('1202', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('G2 콘솔 취소 → 외부 취소 격리', public.process_market_pass_cancellation(o2), 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.ok('G2 held', pg_temp.grt(g2), 'status', 'held');
    rid := pg_temp.request(v_m1, g1);
    PERFORM public.admin_refund_market_pass(v_owner, rid, 'rh32', NULL);
    PERFORM public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('1201'), now());
    v_log := v_log || pg_temp.ok('G1 확정', public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('1201'), now(), 'processor'), 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('held 인 G2 도 앞당겨짐', (pg_temp.grt(g2) ->> 'starts_at')::timestamptz <= now());
    v_log := v_log || pg_temp.ok('격리 해제(대표) → active', public.release_market_pass_hold(v_owner, g2, 'rh32 콘솔 대조 — 다른 결제의 취소', NULL), 'grant_status', 'active');
${NO_OVERLAP}
    -- 뒤 기간이 refund_pending 인 채 앞 기간 대표 회수 → 뒤 기간도 앞당겨짐
    o3 := pg_temp.order_(v_m2, 'C2C', '1203', true);
    o4 := pg_temp.order_(v_m2, 'C2D', '1204', true);
    g3 := pg_temp.grant_of(o4);
    rid2 := pg_temp.request(v_m2, g3);
    v_log := v_log || pg_temp.ok('뒤 기간 refund_pending', pg_temp.grt(g3), 'status', 'refund_pending');
    v_log := v_log || pg_temp.ok('직원 회수 → PASS_REVOKE_OWNER_ONLY', public.admin_revoke_market_pass(v_staff, pg_temp.grant_of(o3), 'rh32 계정 공유', NULL), 'code', 'PASS_REVOKE_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 회수', public.admin_revoke_market_pass(v_owner, pg_temp.grant_of(o3), 'rh32 계정 공유', NULL), 'ok', 'true');
    v_log := v_log || pg_temp.yes('refund_pending 인 뒤 기간도 앞당겨짐', (pg_temp.grt(g3) ->> 'starts_at')::timestamptz <= now());
${NO_OVERLAP}`)
const C3 = isolatedCase('c3', 'C3', `
    PERFORM pg_temp.open_sales(30);
    -- 결제 승인 9일 뒤 부여(대사 재시도 흉내) → 기한 지남
    o := pg_temp.order_(v_m1, 'C3A', '1301', false);
    v_log := v_log || pg_temp.ok('9일 전 승인 결제완료 → 부여', pg_temp.fb('1301', 'C3A', 4, 300000, now() - interval '9 days'), 'result', 'fulfilled');
    g := pg_temp.grant_of(o);
    v_log := v_log || pg_temp.ok('판정 eligible=false', public.get_market_pass_refund_eligibility(g, now()), 'eligible', 'false');
    v_log := v_log || pg_temp.yes('상태 조회 canRequestRefund=false', (public.get_market_pass_status(v_m1))::text LIKE '%"canRequestRefund": false%');
    v_log := v_log || pg_temp.ok('요청 → PASS_REFUND_PERIOD_ENDED', public.request_market_pass_refund(v_m1, g, gen_random_uuid()), 'code', 'PASS_REFUND_PERIOD_ENDED');
    -- 관리자 결제 확인 주문 → 기한이 입력한 admin_paid_confirmed_at 기준(8일 전 입력 → 지남, 1일 전 → 요청 가능)
    o2 := pg_temp.order_(v_m2, 'C3B', NULL, false);
    PERFORM pg_temp.backdate(o2, 'created_at', interval '10 days');
    PERFORM public.mark_market_pass_order_terminal(o2, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    v_log := v_log || pg_temp.ok('8일 전 결제로 관리자 확인', public.resolve_market_pass_order_review(v_owner, o2, 'paid_confirmed', 'rh32',
      pg_temp.mul('1302'), now() - interval '8 days', NULL, NULL, NULL), 'after_status', 'completed');
    v_log := v_log || pg_temp.ok('관리자 확인 시각 기준 기한 지남', public.request_market_pass_refund(v_m2, pg_temp.grant_of(o2), gen_random_uuid()), 'code', 'PASS_REFUND_PERIOD_ENDED');
    o3 := pg_temp.order_(v_m3, 'C3C', NULL, false);
    PERFORM pg_temp.backdate(o3, 'created_at', interval '10 days');
    PERFORM public.mark_market_pass_order_terminal(o3, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o3, 'paid_confirmed', 'rh32', pg_temp.mul('1303'), now() - interval '1 day', NULL, NULL, NULL);
    v_log := v_log || pg_temp.ok('1일 전 확인 → 요청 가능', public.request_market_pass_refund(v_m3, pg_temp.grant_of(o3), gen_random_uuid()), 'status', 'requested');`)

// ── d: 다운로드 ──
const D1 = isolatedCase('d1', 'D1', `
    PERFORM pg_temp.open_sales(3);
    o := pg_temp.order_(v_m1, 'D1A', '1401', true);
    g := pg_temp.grant_of(o);
    v_log := v_log || pg_temp.ok('자료 1 받기 → 1', ${DL('v_m1', 'v_k1', 'v_f1')}, 'used', '1');
    v_log := v_log || pg_temp.yes('기록 1행·pass_grant_id·ip_address(text)', (SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m1
      AND e.event_target_type = 'pass_file' AND e.pass_grant_id = g AND e.ip_address::text = '203.0.113.32') = 1);
    v_log := v_log || pg_temp.ok('같은 자료의 다른 파일 → 세지 않음', ${DL('v_m1', 'v_k1', 'v_f1b')}, 'used', '1');
    v_log := v_log || pg_temp.ok('같은 파일 다시 → 세지 않음', ${DL('v_m1', 'v_k1', 'v_f1')}, 'used', '1');
    v_log := v_log || pg_temp.ok('다른 상품의 파일 id 섞음 → PASS_ITEM_NOT_AVAILABLE', ${DL('v_m1', 'v_k2', 'v_f1')}, 'code', 'PASS_ITEM_NOT_AVAILABLE');
    v_log := v_log || pg_temp.ok('자료 2 → 2', ${DL('v_m1', 'v_k2', 'v_f2')}, 'used', '2');
    v_log := v_log || pg_temp.ok('자료 3 → 3', ${DL('v_m1', 'v_k3', 'v_f3')}, 'used', '3');
    v_x := (SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m1);
    r := ${DL('v_m1', 'v_k4', 'v_f4')};
    v_log := v_log || pg_temp.ok('자료 4 → PASS_DAILY_LIMIT', r, 'code', 'PASS_DAILY_LIMIT');
    v_log := v_log || pg_temp.ok('상한 응답 hasActivePass=true', r, 'hasActivePass', 'true');
    v_log := v_log || pg_temp.ok('상한이면 기록 증가 없음', pg_temp.n((SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m1) - v_x), 'n', '0');
    v_log := v_log || pg_temp.ok('상한 상태에서 이미 받은 자료 3 의 다른 파일 → 받음', ${DL('v_m1', 'v_k3', 'v_f3b')}, 'used', '3');
    v_log := v_log || pg_temp.ok('회원권 없는 회원 → PASS_NONE', ${DL('v_m2', 'v_k1', 'v_f1')}, 'code', 'PASS_NONE');
    v_log := v_log || pg_temp.yes('28번 첫 다운로드 트리거는 pass_file 에서 돌지 않음(subproduct_file 만)', (SELECT pg_get_triggerdef(t.oid) FROM pg_trigger t
      WHERE t.tgname = 'trg_market_download_events_first_download') LIKE '%subproduct_file%');`)
const D2 = isolatedCase('d2', 'D2', `
    PERFORM pg_temp.open_sales(30);
    o := pg_temp.order_(v_m1, 'D2A', '1501', true);
    g := pg_temp.grant_of(o);
    UPDATE public.market_items SET pass_excluded = true WHERE id = v_k1 AND title = 'rh32 리허설 자료 1';
    v_log := v_log || pg_temp.ok('제외 상품 → PASS_ITEM_EXCLUDED', ${DL('v_m1', 'v_k1', 'v_f1')}, 'code', 'PASS_ITEM_EXCLUDED');
    UPDATE public.market_items SET pass_excluded = false WHERE id = v_k1 AND title = 'rh32 리허설 자료 1';
    v_log := v_log || pg_temp.ok('제외를 되돌리면 → 받음', ${DL('v_m1', 'v_k1', 'v_f1')}, 'used', '1');
    UPDATE public.market_items SET status = 'hidden' WHERE id = v_k2 AND title = 'rh32 리허설 자료 2';
    v_log := v_log || pg_temp.ok('hidden 상품 → PASS_ITEM_NOT_AVAILABLE', ${DL('v_m1', 'v_k2', 'v_f2')}, 'code', 'PASS_ITEM_NOT_AVAILABLE');
    UPDATE public.market_items SET status = 'published', is_active = false WHERE id = v_k2 AND title = 'rh32 리허설 자료 2';
    v_log := v_log || pg_temp.ok('is_active=false 상품 → PASS_ITEM_NOT_AVAILABLE', ${DL('v_m1', 'v_k2', 'v_f2')}, 'code', 'PASS_ITEM_NOT_AVAILABLE');
    -- 판매를 꺼도 기존 보유자는 받음(D12)
    v_log := v_log || pg_temp.ok('판매 끄기', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": false}'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('판매 끈 뒤 보유자 → 받음', ${DL('v_m1', 'v_k3', 'v_f3')}, 'used', '2');
    -- 회원 요청 접수(refund_pending) → PASS_ON_HOLD·기록 없음 → [요청 취소] 뒤 → 받음
    PERFORM pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": true}');
    o2 := pg_temp.order_(v_m2, 'D2C', '1503', true);
    rid := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    v_x := (SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m2);
    v_log := v_log || pg_temp.ok('요청 접수 기간 → PASS_ON_HOLD', ${DL('v_m2', 'v_k1', 'v_f1')}, 'code', 'PASS_ON_HOLD');
    v_log := v_log || pg_temp.ok('막힘이면 기록 없음', pg_temp.n((SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m2) - v_x), 'n', '0');
    v_log := v_log || pg_temp.ok('[요청 취소]', public.withdraw_market_pass_refund_request(v_m2, rid), 'can_request_again', 'true');
    v_log := v_log || pg_temp.ok('[요청 취소] 뒤 → 받음', ${DL('v_m2', 'v_k1', 'v_f1')}, 'used', '1');
    -- 승인취소 표식만 기록되고 처리 전 → PASS_ON_HOLD
    o3 := pg_temp.order_(v_m3, 'D2D', '1504', true);
    PERFORM pg_temp.fb('1504', NULL, 9, 300000);
    v_log := v_log || pg_temp.ok('처리 전 승인취소 표식 → PASS_ON_HOLD', ${DL('v_m3', 'v_k1', 'v_f1')}, 'code', 'PASS_ON_HOLD');
    -- 만료 기간 → 막힘
    PERFORM pg_temp.backdate_grant(g, interval '400 days');
    v_log := v_log || pg_temp.ok('만료 기간 → PASS_NONE', ${DL('v_m1', 'v_k4', 'v_f4')}, 'code', 'PASS_NONE');`)
const D3 = isolatedCase('d3', 'D3', `
    PERFORM pg_temp.open_sales(3);
    -- 과목별 상한(Q35): 국어 3개 받은 상태에서 영어 시험 자료 → 받음(따로 셈), 국어 회원권으로 영어 자료 → PASS_NONE
    INSERT INTO public.market_items (title, status, workspace_subject, subject_code) VALUES ('rh32 리허설 영어 자료', 'published', 'english', 'english') RETURNING id INTO a;
    INSERT INTO public.market_item_subproducts (item_id, workspace_subject, category_id, title)
    VALUES (a, 'english', (SELECT c.id FROM public.market_subproduct_categories c WHERE c.workspace_subject = 'english' ORDER BY c.id LIMIT 1), 'rh32 리허설') RETURNING id INTO v_id;
    INSERT INTO public.market_subproduct_files (item_id, subproduct_id, workspace_subject, file_type_id, storage_bucket, storage_path, original_file_name)
    VALUES (a, v_id, 'english', (SELECT t.id FROM public.market_file_types t WHERE t.workspace_subject = 'english' ORDER BY t.id LIMIT 1), 'rh32', 'rh32/en', 'rh32.pdf')
    RETURNING id INTO b;
    v_log := v_log || pg_temp.ok('영어 판매 켜기(시험 영어 자료 1)', pg_temp.save_prod(v_owner, 'english', '{"salesEnabled": true}'), 'ok', 'true');
    o := pg_temp.order_(v_m1, 'D3A', '1601', true);
    v_log := v_log || pg_temp.ok('국어 회원권만 → 영어 자료 PASS_NONE', ${DL('v_m1', 'a', 'b')}, 'code', 'PASS_NONE');
    o2 := pg_temp.order_(v_m1, 'D3B', '1602', true, 'english');
    PERFORM ${DL('v_m1', 'v_k1', 'v_f1')};
    PERFORM ${DL('v_m1', 'v_k2', 'v_f2')};
    PERFORM ${DL('v_m1', 'v_k3', 'v_f3')};
    v_log := v_log || pg_temp.ok('국어 상한 도달', ${DL('v_m1', 'v_k4', 'v_f4')}, 'code', 'PASS_DAILY_LIMIT');
    v_x := (SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m1);
    v_log := v_log || pg_temp.ok('영어 자료 → 받음(따로 셈)', ${DL('v_m1', 'a', 'b')}, 'used', '1');
    v_log := v_log || pg_temp.ok('영어 기록 1 증가', pg_temp.n((SELECT count(*) FROM public.market_download_events e WHERE e.user_id = v_m1) - v_x), 'n', '1');
    -- KST 경계: 어제 23:59:59 KST 기록은 오늘 수에 안 들어감, 오늘 00:00:00 KST 기록은 들어감
    o3 := pg_temp.order_(v_m2, 'D3C', '1603', true);
    PERFORM ${DL('v_m2', 'v_k1', 'v_f1')};
    UPDATE public.market_download_events SET created_at = (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul') - interval '1 second'
     WHERE user_id = v_m2 AND item_id = v_k1 AND event_target_type = 'pass_file';
    PERFORM ${DL('v_m2', 'v_k2', 'v_f2')};
    UPDATE public.market_download_events SET created_at = (date_trunc('day', now() AT TIME ZONE 'Asia/Seoul') AT TIME ZONE 'Asia/Seoul')
     WHERE user_id = v_m2 AND item_id = v_k2 AND event_target_type = 'pass_file';
    v_log := v_log || pg_temp.ok('KST 경계: 어제 23:59:59 빼고 오늘 00:00:00 포함 → 자료 3 이 2번째', ${DL('v_m2', 'v_k3', 'v_f3')}, 'used', '2');`)

// ── e: 환불 ──
const E1 = isolatedCase('e1', 'E1', `
    PERFORM pg_temp.open_sales(30);
    o := pg_temp.order_(v_m1, 'E1A', '2101', true);
    o2 := pg_temp.order_(v_m1, 'E1B', '2102', true);
    g1 := pg_temp.grant_of(o);
    g2 := pg_temp.grant_of(o2);
    PERFORM ${DL('v_m1', 'v_k1', 'v_f1')};
    v_log := v_log || pg_temp.ok('1건 받은 기간 → PASS_REFUND_DOWNLOADED', public.request_market_pass_refund(v_m1, g1, gen_random_uuid()), 'code', 'PASS_REFUND_DOWNLOADED');
    v_log := v_log || pg_temp.yes('거절이면 작업 없음·기간 active', NOT EXISTS (SELECT 1 FROM public.market_pass_refund_requests x WHERE x.grant_id = g1)
      AND pg_temp.grt(g1) ->> 'status' = 'active');
    v_log := v_log || pg_temp.ok('남의 기간 → PASS_REFUND_GRANT_NOT_FOUND', public.request_market_pass_refund(v_m2, g2, gen_random_uuid()), 'code', 'PASS_REFUND_GRANT_NOT_FOUND');
    v_id := gen_random_uuid();
    r := public.request_market_pass_refund(v_m1, g2, v_id);
    v_log := v_log || pg_temp.ok('요청 → requested', r, 'status', 'requested');
    rid := (r ->> 'request_id')::uuid;
    v_log := v_log || pg_temp.yes('requested_at = now()·기간 refund_pending', (pg_temp.req(rid) ->> 'requested_at')::timestamptz = now() AND pg_temp.grt(g2) ->> 'status' = 'refund_pending');
    v_log := v_log || pg_temp.yes('대표 관리자 알림 1행(owner·market_pass_refund_requested·본문에 이메일 없음)', (SELECT count(*) FROM public.admin_events e
      WHERE e.dedupe_key = 'pass_refund_request:' || rid AND e.required_permission = 'owner' AND e.kind = 'market_pass_refund_requested'
        AND position('@' IN e.body) = 0) = 1);
    v_log := v_log || pg_temp.ok('같은 키 다시 → replay', public.request_market_pass_refund(v_m1, g2, v_id), 'replay', 'true');
    v_log := v_log || pg_temp.ok('같은 키·다른 기간 → PASS_REFUND_KEY_CONFLICT', public.request_market_pass_refund(v_m1, g1, v_id), 'code', 'PASS_REFUND_KEY_CONFLICT');
    v_log := v_log || pg_temp.ok('열린 작업 있음 → PASS_REFUND_ALREADY_OPEN', public.request_market_pass_refund(v_m1, g2, gen_random_uuid()), 'code', 'PASS_REFUND_ALREADY_OPEN');
    v_log := v_log || pg_temp.ok('남의 요청 철회 → PASS_REFUND_WITHDRAW_NOT_FOUND', public.withdraw_market_pass_refund_request(v_m2, rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_FOUND');
    r := public.withdraw_market_pass_refund_request(v_m1, rid);
    v_log := v_log || pg_temp.ok('[요청 취소] → 다시 요청 가능', r, 'can_request_again', 'true');
    v_log := v_log || pg_temp.yes('철회 결과 기한 = 접수 때 deadline_at', (r ->> 'deadline')::timestamptz = (pg_temp.req(rid) ->> 'deadline_at')::timestamptz);
    v_log := v_log || pg_temp.yes('기간 active(member_refund_withdrawn)·작업 withdrawn', pg_temp.grt(g2) ->> 'status' = 'active'
      AND pg_temp.grt(g2) ->> 'status_reason' = 'member_refund_withdrawn' AND pg_temp.req(rid) ->> 'status' = 'withdrawn');
    v_log := v_log || pg_temp.yes('철회 관리자 알림(info·owner·이메일 없음)', (SELECT count(*) FROM public.admin_events e WHERE e.dedupe_key = 'pass_refund_withdraw:' || rid
      AND e.severity = 'info' AND e.required_permission = 'owner' AND e.kind = 'market_pass_refund_withdrawn' AND position('@' IN e.body) = 0) = 1);
    v_log := v_log || pg_temp.ok('철회된 요청 대표 처리 → 지금 상태(withdrawn)', public.admin_refund_market_pass(v_owner, rid, NULL, NULL), 'status', 'withdrawn');
    -- 거절(Q36 b): 확인 없이 → ACK_REQUIRED, 직원 → OWNER_ONLY, 사유 검사, 콘솔 확인 거짓 → 거절
    rid := pg_temp.request(v_m1, g2);
    v_log := v_log || pg_temp.ok('직원 거절 → PASS_REFUND_OWNER_ONLY', public.reject_market_pass_refund_request(v_staff, rid, 'rh32 사유입니다', NULL, true, true, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('콘솔 확인 거짓 → PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED', public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', NULL, false, true, NULL), 'code', 'PASS_REFUND_REJECT_CONSOLE_UNCONFIRMED');
    r := public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', NULL, true, false, NULL);
    v_log := v_log || pg_temp.ok('판정 참인데 경고 확인 없음 → PASS_REFUND_REJECT_ACK_REQUIRED', r, 'code', 'PASS_REFUND_REJECT_ACK_REQUIRED');
    v_log := v_log || pg_temp.ok('그 응답 eligible:true', r, 'eligible', 'true');
    v_log := v_log || pg_temp.ok('사유 없음 → PASS_REFUND_REJECT_REASON_INVALID', public.reject_market_pass_refund_request(v_owner, rid, '   ', NULL, true, true, NULL), 'code', 'PASS_REFUND_REJECT_REASON_INVALID');
    v_log := v_log || pg_temp.ok('301자 → PASS_REFUND_REJECT_REASON_INVALID', public.reject_market_pass_refund_request(v_owner, rid, repeat('가', 301), NULL, true, true, NULL), 'code', 'PASS_REFUND_REJECT_REASON_INVALID');
    v_log := v_log || pg_temp.ok('전화번호 모양 → PASS_REFUND_REJECT_REASON_PII', public.reject_market_pass_refund_request(v_owner, rid, 'rh32 010-1234-5678 로 연락', NULL, true, true, NULL), 'code', 'PASS_REFUND_REJECT_REASON_PII');
    r := public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', 'rh32 메모', true, true, NULL);
    v_log := v_log || pg_temp.ok('거절(확인과 함께) → transitioned', r, 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('작업 rejected·reject_eligible=true·기간 active', pg_temp.req(rid) ->> 'status' = 'rejected' AND pg_temp.req(rid) ->> 'reject_eligible' = 'true'
      AND pg_temp.grt(g2) ->> 'status' = 'active');
    v_log := v_log || pg_temp.ok('거절된 요청 다시 거절 → replay', public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', NULL, true, true, NULL), 'replay', 'true');
    v_log := v_log || pg_temp.ok('거절 뒤 철회 → PASS_REFUND_WITHDRAW_NOT_PENDING', public.withdraw_market_pass_refund_request(v_m1, rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_PENDING');
    -- 거절 뒤 받지 않고 다시 요청(Q39) → 대표 처리 → processing·mul_no → 재처리 replay → 성공 기록 → 확정 → 늦은 승인취소 → already_refunded
    rid := pg_temp.request(v_m1, g2);
    v_log := v_log || pg_temp.ok('직원 대표 처리 → PASS_REFUND_OWNER_ONLY', public.admin_refund_market_pass(v_staff, rid, NULL, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 처리 → mul_no', public.admin_refund_market_pass(v_owner, rid, 'rh32', NULL), 'mul_no', pg_temp.mul('2102'));
    r := public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    v_log := v_log || pg_temp.yes('대표 처리 다시 → replay:true·status processing·mul_no 없음(처리기 페이앱 호출 0)', r ->> 'replay' = 'true' AND r ->> 'status' = 'processing' AND NOT r ? 'mul_no');
    v_log := v_log || pg_temp.ok('같은 키(요청) 다시 → replay·지금 상태 processing', public.request_market_pass_refund(v_m1, g2, (pg_temp.req(rid) ->> 'request_key')::uuid), 'status', 'processing');
    v_log := v_log || pg_temp.ok('processing 철회 → PASS_REFUND_WITHDRAW_NOT_PENDING', public.withdraw_market_pass_refund_request(v_m1, rid), 'code', 'PASS_REFUND_WITHDRAW_NOT_PENDING');
    v_log := v_log || pg_temp.ok('processing 거절 → PASS_REFUND_REQUEST_NOT_PENDING', public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', NULL, true, true, NULL), 'code', 'PASS_REFUND_REQUEST_NOT_PENDING');
    v_log := v_log || pg_temp.err('성공 기록 없이 확정 → PASS_REFUND_NO_CANCEL_EVIDENCE',
      format('SELECT public.finalize_market_pass_refund(%L::uuid, %L, now(), %L)', rid, 'payapp-cancel:' || pg_temp.mul('2102'), 'processor'), 'PASS_REFUND_NO_CANCEL_EVIDENCE');
    v_log := v_log || pg_temp.ok('성공 기록', public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('2102'), now()), 'recorded', 'true');
    v_log := v_log || pg_temp.ok('확정', public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('2102'), now(), 'processor'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('확정 다시 → already_completed', public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('2102'), now(), 'processor'), 'already_completed', 'true');
    v_log := v_log || pg_temp.yes('기간·주문 refunded', pg_temp.grt(g2) ->> 'status' = 'refunded' AND pg_temp.ord(o2) ->> 'status' = 'refunded');
    v_log := v_log || pg_temp.ok('늦은 승인취소 통보 → 표식', pg_temp.fb('2102', NULL, 9, 300000), 'result', 'cancel_marker_recorded');
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('처리 → already_refunded', public.process_market_pass_cancellation(o2), 'result', 'already_refunded');
    v_log := v_log || pg_temp.ok('다시 처리 → nothing_to_process', public.process_market_pass_cancellation(o2), 'result', 'nothing_to_process');
    v_log := v_log || pg_temp.ok('G1 그대로 active', pg_temp.grt(g1), 'status', 'active');`)
const E2 = isolatedCase('e2', 'E2', `
    PERFORM pg_temp.open_sales(30);
    -- 처리기 실패 → 재처리 → 실패(최종) → 수동 완료 / 수동 완료 뒤 늦은 성공 기록 → 기록 안 함 → [취소 요청 확인]
    o := pg_temp.order_(v_m1, 'E2A', '2201', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    v_log := v_log || pg_temp.ok('대표 처리', public.admin_refund_market_pass(v_owner, rid, NULL, NULL), 'status', 'processing');
    v_log := v_log || pg_temp.ok('일시 실패 → retryable_failed', public.fail_market_pass_refund(rid, 'PAYAPP_TIMEOUT', true), 'status', 'retryable_failed');
    v_log := v_log || pg_temp.ok('재처리 대기 중 수동 완료 → PASS_REFUND_RETRY_PENDING', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32', 'not_cancelled'), 'code', 'PASS_REFUND_RETRY_PENDING');
    v_log := v_log || pg_temp.ok('직원 재처리 → PASS_REFUND_OWNER_ONLY', public.retry_market_pass_refund(v_staff, rid), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('재처리 → mul_no', public.retry_market_pass_refund(v_owner, rid), 'mul_no', pg_temp.mul('2201'));
    v_log := v_log || pg_temp.ok('최종 실패 → manual_required', public.fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'manual_required');
    v_log := v_log || pg_temp.ok('취소 요청이 나간 뒤 계좌이체 → PASS_REFUND_CANCEL_IN_FLIGHT', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32', 'not_cancelled'), 'code', 'PASS_REFUND_CANCEL_IN_FLIGHT');
    v_log := v_log || pg_temp.ok('금액 다름 → PASS_REFUND_AMOUNT_MISMATCH', public.complete_manual_market_pass_refund(v_owner, rid, 'provider_admin_cancel', 100000, 'rh32', 'cancelled'), 'code', 'PASS_REFUND_AMOUNT_MISMATCH');
    v_log := v_log || pg_temp.ok('직원 수동 완료 → PASS_REFUND_OWNER_ONLY', public.complete_manual_market_pass_refund(v_staff, rid, 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('수동 완료(콘솔 취소 확인)', public.complete_manual_market_pass_refund(v_owner, rid, 'provider_admin_cancel', 300000, 'rh32 콘솔 취소 확인', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('수동 완료 뒤 늦은 성공 기록 → 기록 안 함', public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('2201'), now()), 'recorded', 'false');
    v_log := v_log || pg_temp.ok('[취소 요청 확인]', public.confirm_market_pass_cancel_request(v_owner, o, 'rh32 콘솔 취소 완료 확인', NULL), 'closed_method', 'provider_admin_cancel');
    -- requeue: 10분 전엔 안 됨 → 11분 지나면 대사 배치에 잡히고 requeue → 성공 기록 → 재처리 finalize_only → 확정
    o2 := pg_temp.order_(v_m2, 'E2B', '2202', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM public.admin_refund_market_pass(v_owner, rid2, NULL, NULL);
    v_log := v_log || pg_temp.ok('10분 전 requeue → changed:false', public.requeue_stuck_market_pass_refund(rid2), 'changed', 'false');
    PERFORM pg_temp.backdate_req(rid2, 'last_attempt_at', interval '11 minutes');
    v_log := v_log || pg_temp.yes('대사 배치 stuckRefunds 에 잡힘', (public.claim_market_pass_reconciliation_batch(10) -> 'stuckRefunds')::text LIKE '%' || rid2 || '%');
    v_log := v_log || pg_temp.ok('requeue', public.requeue_stuck_market_pass_refund(rid2), 'changed', 'true');
    v_log := v_log || pg_temp.ok('성공 기록(재처리 대기 중)', public.record_market_pass_refund_provider_cancel(rid2, 'payapp-cancel:' || pg_temp.mul('2202'), now()), 'recorded', 'true');
    v_log := v_log || pg_temp.ok('재처리 → finalize_only', public.retry_market_pass_refund(v_owner, rid2), 'finalize_only', 'true');
    v_log := v_log || pg_temp.ok('확정', public.finalize_market_pass_refund(rid2, 'payapp-cancel:' || pg_temp.mul('2202'), now(), 'processor'), 'transitioned', 'true');`)
const E3 = isolatedCase('e3', 'E3', `
    PERFORM pg_temp.open_sales(30);
    -- m1: 거절 응답 뒤 같은 mul_no 의 승인취소 통보가 ignored → PASS_REFUND_CANCEL_FEEDBACK_IGNORED, 처리 대기 통보 → cancel_feedback_pending, completed 행만 → manual_required
    o := pg_temp.order_(v_m1, 'E3A', '2301', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    PERFORM public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    PERFORM pg_temp.webhook('2301', 9, 'ignored', 'PAYAPP_FEEDBACK_AMOUNT_MISMATCH');
    v_log := v_log || pg_temp.ok('m1: ignored 통보 → PASS_REFUND_CANCEL_FEEDBACK_IGNORED', public.fail_market_pass_refund(rid, 'PAYAPP_REQUEST_REJECTED', false), 'code', 'PASS_REFUND_CANCEL_FEEDBACK_IGNORED');
    o2 := pg_temp.order_(v_m2, 'E3B', '2302', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM public.admin_refund_market_pass(v_owner, rid2, NULL, NULL);
    PERFORM pg_temp.webhook('2302', 64, 'pending', NULL);
    v_log := v_log || pg_temp.ok('m1: 처리 대기 통보 → cancel_feedback_pending', public.fail_market_pass_refund(rid2, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'cancel_feedback_pending');
    UPDATE public.payment_webhook_events SET processing_status = 'completed' WHERE transmission_id = 'payapp:' || pg_temp.mul('2302') || ':64' AND event_type = 'rh32';
    v_log := v_log || pg_temp.ok('m1: completed 행만 → manual_required', public.fail_market_pass_refund(rid2, 'PAYAPP_REQUEST_REJECTED', false), 'status', 'manual_required');
    -- m2: 요청 중 기간 상태가 바뀌어 있으면 [요청 취소]·[거절]은 전체를 되돌린다
    o3 := pg_temp.order_(v_m3, 'E3C', '2303', true);
    g := pg_temp.grant_of(o3);
    rid3 := pg_temp.request(v_m3, g);
    ALTER TABLE public.market_pass_grants DISABLE TRIGGER market_pass_grants_guard;
    UPDATE public.market_pass_grants SET status = 'held' WHERE id = g;
    ALTER TABLE public.market_pass_grants ENABLE TRIGGER market_pass_grants_guard;
    v_log := v_log || pg_temp.err('m2: 철회 → PASS_REFUND_GRANT_STATE_CHANGED', format('SELECT public.withdraw_market_pass_refund_request(%L::uuid, %L::uuid)', v_m3, rid3), 'PASS_REFUND_GRANT_STATE_CHANGED');
    v_log := v_log || pg_temp.err('m2: 거절 → PASS_REFUND_GRANT_STATE_CHANGED', format('SELECT public.reject_market_pass_refund_request(%L::uuid, %L::uuid, %L, NULL, true, true, NULL)',
      v_owner, rid3, 'rh32 사유입니다'), 'PASS_REFUND_GRANT_STATE_CHANGED');
    v_log := v_log || pg_temp.ok('m2: 요청 그대로 requested', pg_temp.req(rid3), 'status', 'requested');`)
const E4 = isolatedCase('e4', 'E4', `
    PERFORM pg_temp.open_sales(30);
    -- 요청 시각 기준(Q32 대체): 기한 안에 접수된 요청을 기한 다음 날 대표가 처리 → 통과 / 철회 뒤 원래 기한이 지나면 다시 요청 → PASS_REFUND_PERIOD_ENDED
    o := pg_temp.order_(v_m1, 'E4A', '2401', true);
    g := pg_temp.grant_of(o);
    rid := pg_temp.request(v_m1, g);
    PERFORM pg_temp.backdate(o, 'paid_feedback_at', interval '8 days');
    PERFORM pg_temp.backdate(o, 'approved_at', interval '8 days');
    PERFORM pg_temp.backdate_req(rid, 'requested_at', interval '2 days');
    PERFORM pg_temp.backdate_req(rid, 'deadline_at', interval '8 days');
    v_log := v_log || pg_temp.ok('기한 안 접수 → 기한 뒤 대표 처리 통과', public.admin_refund_market_pass(v_owner, rid, 'rh32', NULL), 'status', 'processing');
    o2 := pg_temp.order_(v_m2, 'E4B', '2402', true);
    g2 := pg_temp.grant_of(o2);
    rid2 := pg_temp.request(v_m2, g2);
    PERFORM pg_temp.backdate(o2, 'paid_feedback_at', interval '8 days');
    PERFORM pg_temp.backdate(o2, 'approved_at', interval '8 days');
    PERFORM pg_temp.backdate_req(rid2, 'deadline_at', interval '8 days');
    v_log := v_log || pg_temp.ok('원래 기한 지난 철회 → can_request_again=false', public.withdraw_market_pass_refund_request(v_m2, rid2), 'can_request_again', 'false');
    v_log := v_log || pg_temp.ok('다시 요청 → PASS_REFUND_PERIOD_ENDED', public.request_market_pass_refund(v_m2, g2, gen_random_uuid()), 'code', 'PASS_REFUND_PERIOD_ENDED');`)

const E5 = isolatedCase('e5', 'E5', `
    PERFORM pg_temp.open_sales(30);
    -- 재처리 방어 다시 확인이 거짓 → manual_required(PASS_REFUND_RECHECK_FAILED) + critical 경보 (기간 held·그 기간 다운로드 1건 두 경우)
    o := pg_temp.order_(v_m1, 'E5A', '2501', true);
    g := pg_temp.grant_of(o);
    rid := pg_temp.request(v_m1, g);
    PERFORM public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    PERFORM public.fail_market_pass_refund(rid, 'PAYAPP_TIMEOUT', true);
    UPDATE public.market_pass_grants SET status = 'held', status_reason = 'rh32', status_changed_at = now() WHERE id = g;
    v_log := v_log || pg_temp.ok('기간 held 인데 재처리 → PASS_REFUND_RECHECK_FAILED', public.retry_market_pass_refund(v_owner, rid), 'code', 'PASS_REFUND_RECHECK_FAILED');
    v_log := v_log || pg_temp.yes('작업 manual_required(PASS_REFUND_RECHECK_FAILED)·critical 경보', pg_temp.req(rid) ->> 'status' = 'manual_required'
      AND pg_temp.req(rid) ->> 'failure_code' = 'PASS_REFUND_RECHECK_FAILED'
      AND EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a WHERE a.code = 'PASS_REFUND_RECHECK_FAILED' AND a.severity = 'critical'
                   AND a.resolved_at IS NULL AND a.created_at >= now() AND a.details ->> 'payment_order_id' = o::text));
    o2 := pg_temp.order_(v_m2, 'E5B', '2502', true);
    g2 := pg_temp.grant_of(o2);
    rid2 := pg_temp.request(v_m2, g2);
    PERFORM public.admin_refund_market_pass(v_owner, rid2, NULL, NULL);
    PERFORM public.fail_market_pass_refund(rid2, 'PAYAPP_TIMEOUT', true);
    PERFORM pg_temp.fake_dl(g2);
    v_log := v_log || pg_temp.ok('그 기간 다운로드 1건 사본 → 재처리 PASS_REFUND_RECHECK_FAILED', public.retry_market_pass_refund(v_owner, rid2), 'code', 'PASS_REFUND_RECHECK_FAILED');
    -- 성공 기록 뒤 확정 실패 → fail → retryable_failed(PASS_REFUND_FINALIZE_PENDING)
    o3 := pg_temp.order_(v_m3, 'E5C', '2503', true);
    rid3 := pg_temp.request(v_m3, pg_temp.grant_of(o3));
    PERFORM public.admin_refund_market_pass(v_owner, rid3, NULL, NULL);
    PERFORM public.record_market_pass_refund_provider_cancel(rid3, 'payapp-cancel:' || pg_temp.mul('2503'), now());
    r := public.fail_market_pass_refund(rid3, 'PAYAPP_TIMEOUT', false);
    v_log := v_log || pg_temp.ok('성공 기록 뒤 실패 → retryable_failed', r, 'status', 'retryable_failed');
    v_log := v_log || pg_temp.ok('그 코드 PASS_REFUND_FINALIZE_PENDING', r, 'code', 'PASS_REFUND_FINALIZE_PENDING');
    -- refund_pending → active 는 request_reopen 표시 없이 트리거가 막는다
    v_log := v_log || pg_temp.err('표시 없이 refund_pending → active → PASS_GRANT_STATUS_TRANSITION',
      format('UPDATE public.market_pass_grants SET status = %L WHERE id = %L::uuid', 'active', pg_temp.grant_of(o3)), 'PASS_GRANT_STATUS_TRANSITION');`)
const E6 = isolatedCase('e6', 'E6', `
    PERFORM pg_temp.open_sales(30);
    -- [거절] 승인취소 표식 → PASS_REFUND_REJECT_CANCEL_PENDING (주문 manual_review 사본도 같은 코드 — 판정 순서에 기대지 않음)
    o := pg_temp.order_(v_m1, 'E6A', '2601', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    PERFORM pg_temp.fb('2601', NULL, 9, 300000);
    v_log := v_log || pg_temp.ok('표식 있음 → PASS_REFUND_REJECT_CANCEL_PENDING', public.reject_market_pass_refund_request(v_owner, rid, 'rh32 사유입니다', NULL, true, true, NULL),
      'code', 'PASS_REFUND_REJECT_CANCEL_PENDING');
    o2 := pg_temp.order_(v_m2, 'E6B', '2602', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM pg_temp.fb('2602', NULL, 9, 300000);
    PERFORM pg_temp.set_order(o2, '{"status": "manual_review", "failure_code": "PAYAPP_FEEDBACK_MISMATCH"}');
    v_log := v_log || pg_temp.ok('주문 manual_review + 표식 → 같은 코드', public.reject_market_pass_refund_request(v_owner, rid2, 'rh32 사유입니다', NULL, true, true, NULL),
      'code', 'PASS_REFUND_REJECT_CANCEL_PENDING');
    -- 판정 거짓(그 기간 다운로드 사본): 대표 처리 거절·owner_denied 기록 → 경고 확인 없이 거절 성공·reject_eligible=false
    o3 := pg_temp.order_(v_m3, 'E6C', '2603', true);
    g3 := pg_temp.grant_of(o3);
    rid3 := pg_temp.request(v_m3, g3);
    PERFORM pg_temp.fake_dl(g3);
    v_log := v_log || pg_temp.ok('판정 거짓 → 대표 처리 PASS_REFUND_DOWNLOADED', public.admin_refund_market_pass(v_owner, rid3, 'rh32', NULL), 'code', 'PASS_REFUND_DOWNLOADED');
    v_log := v_log || pg_temp.yes('market_pass_refund_owner_denied 기록 1행', (SELECT count(*) FROM public.admin_audit_log l WHERE l.action = 'market_pass_refund_owner_denied'
      AND l.target_id = rid3::text AND l.created_at >= now()) = 1);
    v_log := v_log || pg_temp.ok('경고 확인 없이 거절 → 성공', public.reject_market_pass_refund_request(v_owner, rid3, 'rh32 사유입니다', NULL, true, false, NULL), 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('reject_eligible=false·failure_code PASS_REFUND_DOWNLOADED', pg_temp.req(rid3) ->> 'reject_eligible' = 'false'
      AND pg_temp.req(rid3) ->> 'failure_code' = 'PASS_REFUND_DOWNLOADED');
    -- 기한 고정(요청 시각 기준): 접수 뒤 refundDays 를 동의 일수보다 낮춰도, approved_at 이 더 이른 값으로 채워져도 대표 처리 판정은 참
    o4 := pg_temp.order_(v_owner, 'E6D', '2604', true);
    rid4 := pg_temp.request(v_owner, pg_temp.grant_of(o4));
    UPDATE public.system_settings SET value = value || '{"refundDays": 1}' WHERE key = 'market_pass_policy';
    PERFORM pg_temp.backdate(o4, 'approved_at', interval '30 days');
    v_log := v_log || pg_temp.ok('설정 1일·approved_at 30일 전으로 바뀐 뒤에도 접수 때 deadline_at 으로 판정 참', public.get_market_pass_refund_eligibility(pg_temp.grant_of(o4),
      (pg_temp.req(rid4) ->> 'requested_at')::timestamptz, rid4), 'eligible', 'true');
    v_log := v_log || pg_temp.ok('대표 처리 통과', public.admin_refund_market_pass(v_owner, rid4, 'rh32', NULL), 'status', 'processing');`)

// ── f: 승인취소·부분취소 ──
const F1 = isolatedCase('f1', 'F1', `
    PERFORM pg_temp.open_sales(30);
    -- ⑦ 부여 뒤 콘솔 취소(작업 없음) → held + 외부 취소 작업 manual_required + PAYAPP_EXTERNAL_CANCEL → 대표 수동 완료 → refunded
    o := pg_temp.order_(v_m1, 'F1A', '3101', true);
    v_log := v_log || pg_temp.ok('승인취소 표식', pg_temp.fb('3101', NULL, 9, 300000), 'marker', 'cancel');
    v_log := v_log || pg_temp.ok('처리 전 다운로드 → PASS_ON_HOLD', ${DL('v_m1', 'v_k1', 'v_f1')}, 'code', 'PASS_ON_HOLD');
    PERFORM pg_temp.actors();
    r := public.process_market_pass_cancellation(o);
    v_log := v_log || pg_temp.ok('⑦ 외부 취소 격리', r, 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.yes('기간 held·작업 manual_required(external_cancel)·경보 PAYAPP_EXTERNAL_CANCEL', pg_temp.grt(pg_temp.grant_of(o)) ->> 'status' = 'held'
      AND pg_temp.req(pg_temp.req_of(o, 'manual_required')) ->> 'origin' = 'external_cancel' AND pg_temp.codes_of(o) ->> 'codes' LIKE '%PAYAPP_EXTERNAL_CANCEL%');
    v_log := v_log || pg_temp.yes('외부 취소 작업은 회원 요청 알림을 만들지 않음', NOT EXISTS (SELECT 1 FROM public.admin_events e WHERE e.kind = 'market_pass_refund_requested' AND e.created_at >= now()));
    rid := pg_temp.req_of(o, 'manual_required');
    v_log := v_log || pg_temp.ok('직원 수동 완료 → PASS_REFUND_OWNER_ONLY', public.complete_manual_market_pass_refund(v_staff, rid, 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('표식 있는데 계좌이체 → PASS_REFUND_ALREADY_PROVIDER_CANCELLED', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32', 'not_cancelled'), 'code', 'PASS_REFUND_ALREADY_PROVIDER_CANCELLED');
    v_log := v_log || pg_temp.ok('대표 수동 완료(콘솔 취소)', public.complete_manual_market_pass_refund(v_owner, rid, 'provider_admin_cancel', 300000, 'rh32 콘솔 확인', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('기간·주문 refunded·이 주문 경보 0', pg_temp.ord(o) ->> 'status' = 'refunded' AND pg_temp.codes_of(o) ->> 'codes' = '-');
    -- ⑥ 회원 요청 뒤 대표가 콘솔에서 먼저 취소 → 통보 경로 확정
    o2 := pg_temp.order_(v_m2, 'F1B', '3102', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM pg_temp.fb('3102', NULL, 9, 300000);
    v_log := v_log || pg_temp.ok('표식 뒤 철회 → PASS_REFUND_WITHDRAW_CANCEL_PENDING', public.withdraw_market_pass_refund_request(v_m2, rid2), 'code', 'PASS_REFUND_WITHDRAW_CANCEL_PENDING');
    r := public.process_market_pass_cancellation(o2);
    v_log := v_log || pg_temp.ok('⑥ refund_finalized', r, 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('⑥ transitioned', r, 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('처리기 finalize 멱등 → already_completed', public.finalize_market_pass_refund(rid2, 'payapp-cancel:' || pg_temp.mul('3102'), now(), 'processor'), 'already_completed', 'true');
    -- 부여 전 승인취소 → failed(③ 이전 상태)
    o3 := pg_temp.order_(v_m3, 'F1C', '3103', false);
    PERFORM pg_temp.fb('3103', 'F1C', 9, 300000);
    v_log := v_log || pg_temp.ok('부여 전 승인취소 → cancelled_before_fulfillment', public.process_market_pass_cancellation(o3), 'result', 'cancelled_before_fulfillment');
    v_log := v_log || pg_temp.ok('그 주문 failed', pg_temp.ord(o3), 'status', 'failed');
    v_log := v_log || pg_temp.ok('취소 표식 뒤 결제완료 → cancelled_before_fulfillment', pg_temp.fb('3103', 'F1C', 4, 300000), 'result', 'cancelled_before_fulfillment');`)
const F2 = isolatedCase('f2', 'F2', `
    PERFORM pg_temp.open_sales(30);
    -- ⑫ 부분취소(살아 있는 기간) → held·manual_required → 수동 완료(계좌) → 잔액 승인취소 → 이중 환불 의심
    o := pg_temp.order_(v_m1, 'F2A', '3201', true);
    v_log := v_log || pg_temp.ok('부분취소(70) 표식', pg_temp.fb70('3201P', '3201', 100000, 300000), 'marker', 'partial_cancel');
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('⑫ partial_cancel_quarantined', public.process_market_pass_cancellation(o), 'result', 'partial_cancel_quarantined');
    v_log := v_log || pg_temp.ok('기간 held', pg_temp.grt(pg_temp.grant_of(o)), 'status', 'held');
    v_log := v_log || pg_temp.ok('격리 해제 거절(부분취소)', public.release_market_pass_hold(v_owner, pg_temp.grant_of(o), 'rh32', NULL), 'code', 'PASS_HOLD_RELEASE_NOT_ALLOWED');
    v_log := v_log || pg_temp.ok('수동 완료(계좌이체 — 잔액 송금)', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(o, 'manual_required'), 'bank_transfer', 300000,
      'rh32 잔액 200000 송금', 'not_cancelled'), 'transitioned', 'true');
    PERFORM pg_temp.fb('3201', NULL, 9, 200000);
    v_log := v_log || pg_temp.ok('잔액 승인취소 → double_refund_suspected', public.process_market_pass_cancellation(o), 'result', 'double_refund_suspected');
    -- requested 작업이 있는 기간에 부분취소 → ⑫ manual_required·기간 held
    o2 := pg_temp.order_(v_m2, 'F2B', '3202', true);
    rid := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM pg_temp.fb70('3202P', '3202', 100000, 300000);
    PERFORM public.process_market_pass_cancellation(o2);
    v_log := v_log || pg_temp.yes('requested 기간 부분취소 → 작업 manual_required·기간 held', pg_temp.req(rid) ->> 'status' = 'manual_required'
      AND pg_temp.grt(pg_temp.grant_of(o2)) ->> 'status' = 'held');
    -- 부분취소(부여 전) → 직원 cancel_handled 거절·대표 성공
    o3 := pg_temp.order_(v_m3, 'F2C', '3203', false);
    PERFORM pg_temp.fb70('3203P', '3203', 100000, 300000);
    PERFORM public.process_market_pass_cancellation(o3);
    v_log := v_log || pg_temp.ok('부여 전 부분취소 → manual_review(PAYAPP_PARTIAL_CANCEL)', pg_temp.ord(o3), 'failure_code', 'PAYAPP_PARTIAL_CANCEL');
    v_log := v_log || pg_temp.ok('직원 cancel_handled → PASS_REVIEW_CANCEL_OWNER_ONLY', public.resolve_market_pass_order_review(v_staff, o3, 'cancel_handled', 'rh32',
      NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_CANCEL_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 cancel_handled(취소 안 됨·계좌이체)', public.resolve_market_pass_order_review(v_owner, o3, 'cancel_handled', 'rh32',
      NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'after_status', 'failed');`)
const F3 = isolatedCase('f3', 'F3', `
    PERFORM pg_temp.open_sales(30);
    -- ⑤ 관리자 결제 확인 주문 + requested + 사이트 밖 승인취소 → manual_required·held → 격리 해제(둘째 경우) → refund_pending → 수동 완료(계좌)
    o := pg_temp.order_(v_m1, 'F3A', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o, 'paid_confirmed', 'rh32', pg_temp.mul('3301'), now(), NULL, NULL, NULL);
    g := pg_temp.grant_of(o);
    rid := pg_temp.request(v_m1, g);
    v_log := v_log || pg_temp.ok('관리자 확인 주문 대표 처리 → manual_required(페이앱 호출 없음)', public.admin_refund_market_pass(v_owner, rid, NULL, NULL), 'status', 'manual_required');
    PERFORM pg_temp.fb('3301', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('⑤ admin_confirmed_mul_no_unverified', public.process_market_pass_cancellation(o), 'reason', 'admin_confirmed_mul_no_unverified');
    v_log := v_log || pg_temp.ok('기간 held', pg_temp.grt(g), 'status', 'held');
    v_log := v_log || pg_temp.ok('직원 격리 해제 → PASS_HOLD_RELEASE_OWNER_ONLY', public.release_market_pass_hold(v_staff, g, 'rh32', NULL), 'code', 'PASS_HOLD_RELEASE_OWNER_ONLY');
    v_log := v_log || pg_temp.err('트리거: release 밖에서 held → refund_pending 금지', format('UPDATE public.market_pass_grants SET status = %L WHERE id = %L::uuid',
      'refund_pending', g), 'PASS_GRANT_STATUS_TRANSITION');
    v_log := v_log || pg_temp.ok('대표 격리 해제(둘째) → refund_pending', public.release_market_pass_hold(v_owner, g, 'rh32 콘솔 대조 — 다른 결제의 취소', NULL), 'grant_status', 'refund_pending');
    v_log := v_log || pg_temp.yes('주문 cancel_marker_dismissed_at·작업 manual_required 그대로', (pg_temp.ord(o) ->> 'cancel_marker_dismissed_at') IS NOT NULL
      AND pg_temp.req(rid) ->> 'status' = 'manual_required');
    v_log := v_log || pg_temp.ok('수동 완료(취소 안 됨·계좌이체)', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32 정산 뒤 계좌이체', 'not_cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('[취소 요청 확인] 해당 없음', public.confirm_market_pass_cancel_request(v_owner, o, 'rh32', NULL), 'code', 'PASS_CANCEL_CONFIRM_NOT_APPLICABLE');
    -- ③ 탈퇴 보류 주문에 승인취소 → failed → 대표 닫기: 계좌이체 → STATE_INVALID, 콘솔 취소 → 성공·replay·경보 해소
    o2 := pg_temp.order_(v_m3, 'F3B', '3302', false);
    o3 := pg_temp.order_(v_m3, 'F3C', '3303', false);
    PERFORM pg_temp.mark_withdrawn(v_m3);
    PERFORM pg_temp.fb('3302', 'F3B', 4, 300000);
    PERFORM pg_temp.fb('3303', 'F3C', 4, 300000);
    PERFORM pg_temp.fb70('3303P', '3303', 100000, 300000);
    v_log := v_log || pg_temp.ok('보류 주문 부분취소 처리 전 계좌이체 닫기 → PASS_HELD_ORDER_CANCEL_PENDING',
      public.close_withdrawn_member_market_pass_order(v_owner, o3, 'bank_transfer', 'rh32', 'rh32-op-f3x'), 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    PERFORM pg_temp.fb('3302', 'F3B', 9, 300000);
    v_log := v_log || pg_temp.ok('보류 주문 승인취소 표식 처리 전 콘솔 취소 닫기 → PASS_HELD_ORDER_CANCEL_PENDING',
      public.close_withdrawn_member_market_pass_order(v_owner, o2, 'provider_admin_cancel', 'rh32', 'rh32-op-f3a'), 'code', 'PASS_HELD_ORDER_CANCEL_PENDING');
    v_log := v_log || pg_temp.ok('보류 주문 승인취소 표식이 있는데 계좌이체 닫기 → PASS_HELD_ORDER_STATE_INVALID',
      public.close_withdrawn_member_market_pass_order(v_owner, o2, 'bank_transfer', 'rh32', 'rh32-op-f3y'), 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    v_log := v_log || pg_temp.ok('③ 보류 주문 승인취소 → cancelled_before_fulfillment', public.process_market_pass_cancellation(o2), 'result', 'cancelled_before_fulfillment');
    v_log := v_log || pg_temp.ok('취소 뒤 계좌이체 닫기 → PASS_HELD_ORDER_STATE_INVALID', public.close_withdrawn_member_market_pass_order(v_owner, o2, 'bank_transfer', 'rh32', 'rh32-op-f3b'), 'code', 'PASS_HELD_ORDER_STATE_INVALID');
    v_log := v_log || pg_temp.ok('콘솔 취소 닫기', public.close_withdrawn_member_market_pass_order(v_owner, o2, 'provider_admin_cancel', 'rh32 콘솔 취소 확인', 'rh32-op-f3c'), 'closed', 'true');
    v_log := v_log || pg_temp.ok('같은 멱등키 → replay', public.close_withdrawn_member_market_pass_order(v_owner, o2, 'provider_admin_cancel', 'rh32 콘솔 취소 확인', 'rh32-op-f3c'), 'replay', 'true');
    v_log := v_log || pg_temp.ok('PAYMENT_FOR_WITHDRAWN_MEMBER 경보 해소', pg_temp.codes_of(o2), 'codes', '-');`)
const F4 = isolatedCase('f4', 'F4', `
    PERFORM pg_temp.open_sales(30);
    -- 회수 뒤 콘솔 취소 ⑧ / 처리 중 예외 대체 경로(시험용 트리거로 ⑦ 의 주문 갱신을 실패시킴 — 거래 안에서만)
    o := pg_temp.order_(v_m1, 'F4A', '3401', true);
    o2 := pg_temp.order_(v_m1, 'F4B', '3402', true);
    v_log := v_log || pg_temp.ok('대표 회수', public.admin_revoke_market_pass(v_owner, pg_temp.grant_of(o), 'rh32 계정 공유', NULL), 'ok', 'true');
    PERFORM pg_temp.fb('3401', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('⑧ 회수 뒤 콘솔 취소 → 외부 취소 작업', public.process_market_pass_cancellation(o), 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.ok('회수 기간 그대로 revoked', pg_temp.grt(pg_temp.grant_of(o)), 'status', 'revoked');
    v_log := v_log || pg_temp.ok('⑧ 수동 완료', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(o, 'manual_required'), 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'transitioned', 'true');
    CREATE FUNCTION pg_temp.rh32_boom() RETURNS trigger LANGUAGE plpgsql AS $b$
    BEGIN
      IF NEW.failure_code = 'PAYAPP_EXTERNAL_CANCEL' THEN
        RAISE EXCEPTION 'rh32 boom';
      END IF;
      RETURN NEW;
    END $b$;
    CREATE TRIGGER zz_rh32_boom BEFORE UPDATE ON public.market_pass_orders FOR EACH ROW EXECUTE FUNCTION pg_temp.rh32_boom();
    PERFORM pg_temp.fb('3402', NULL, 9, 300000);
    r := public.process_market_pass_cancellation(o2);
    v_log := v_log || pg_temp.ok('처리 중 예외 → cancel_handling_failed', r, 'result', 'cancel_handling_failed');
    v_log := v_log || pg_temp.yes('주문 PAYAPP_CANCEL_HANDLING_FAILED·기간 held', pg_temp.ord(o2) ->> 'failure_code' = 'PAYAPP_CANCEL_HANDLING_FAILED'
      AND pg_temp.grt(pg_temp.grant_of(o2)) ->> 'status' = 'held');
    DROP TRIGGER zz_rh32_boom ON public.market_pass_orders;
    v_log := v_log || pg_temp.ok('대체 경로 수동 완료', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(o2, 'manual_required'), 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'transitioned', 'true');
    -- 두 표에 같은 mul_no → PASS_MUL_NO_DUPLICATED 경보
    o3 := pg_temp.order_(v_m2, 'F4C', NULL, false);
    v_log := v_log || pg_temp.ok('다른 회원권 주문의 mul_no 저장 → PASS_MUL_NO_DUPLICATED', public.store_market_pass_payapp_request(o3, pg_temp.mul('3401'), 'u'), 'code', 'PASS_MUL_NO_DUPLICATED');`)
const F5 = isolatedCase('f5', 'F5', `
    PERFORM pg_temp.open_sales(30);
    -- 열린 회원 요청 작업이 requested·processing·retryable_failed·manual_required 인 각 경우에 같은 mul_no 승인취소 → 모두 ⑥ refund_finalized
    o := pg_temp.order_(v_m1, 'F5A', '3501', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    o2 := pg_temp.order_(v_m2, 'F5B', '3502', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM public.admin_refund_market_pass(v_owner, rid2, NULL, NULL);
    o3 := pg_temp.order_(v_m3, 'F5C', '3503', true);
    rid3 := pg_temp.request(v_m3, pg_temp.grant_of(o3));
    PERFORM public.admin_refund_market_pass(v_owner, rid3, NULL, NULL);
    PERFORM public.fail_market_pass_refund(rid3, 'PAYAPP_TIMEOUT', true);
    o4 := pg_temp.order_(v_owner, 'F5D', '3504', true);
    rid4 := pg_temp.request(v_owner, pg_temp.grant_of(o4));
    PERFORM public.admin_refund_market_pass(v_owner, rid4, NULL, NULL);
    PERFORM public.fail_market_pass_refund(rid4, 'PAYAPP_REQUEST_REJECTED', false);
    v_log := v_log || pg_temp.yes('작업 네 상태 준비', pg_temp.req(rid) ->> 'status' = 'requested' AND pg_temp.req(rid2) ->> 'status' = 'processing'
      AND pg_temp.req(rid3) ->> 'status' = 'retryable_failed' AND pg_temp.req(rid4) ->> 'status' = 'manual_required');
    PERFORM pg_temp.fb('3501', NULL, 9, 300000);
    PERFORM pg_temp.fb('3502', NULL, 9, 300000);
    PERFORM pg_temp.fb('3503', NULL, 9, 300000);
    PERFORM pg_temp.fb('3504', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('requested → refund_finalized', public.process_market_pass_cancellation(o), 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('processing → refund_finalized', public.process_market_pass_cancellation(o2), 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('retryable_failed → refund_finalized', public.process_market_pass_cancellation(o3), 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('manual_required → refund_finalized', public.process_market_pass_cancellation(o4), 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('PAYAPP_CANCEL_HANDLING_FAILED 경보 0', pg_temp.open_alert('PAYAPP_CANCEL_HANDLING_FAILED'), 'n', '0');
    v_log := v_log || pg_temp.ok('점검: 회원권 판매 유지', public.enforce_payment_reconciliation_health() -> 'market_pass', 'stop_sales', 'false');`)

const REREAD_ANCHOR = "'  BEGIN' || chr(10) || '    -- ① 열린 작업 → ② 주문 → 다시 읽기'"
const SWAP_REREAD = `pg_temp.swap_fn('public.process_market_pass_cancellation(uuid)', ${REREAD_ANCHOR}, 'PERFORM pg_temp.rh32_inject();' || chr(10) || ${REREAD_ANCHOR})`
const F6 = isolatedCase('f6', 'F6', `
    PERFORM pg_temp.open_sales(30);
    -- 5-3 '잠금 뒤 다시 읽기 → 40001'(13-4 f): 처리 함수 사본이 잠금 없는 읽기와 다시 읽기 사이에서 다른 세션의 변화를 흉내(거래 안에서만)
    -- (i) 열린 작업 없이 읽은 뒤 회원 요청이 끼어듦 → 40001 → (그 요청이 커밋된 상태에서) 다시 처리 → ⑥
    o := pg_temp.order_(v_m1, 'F6A', '3601', true);
    g := pg_temp.grant_of(o);
    PERFORM pg_temp.fb('3601', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    PERFORM pg_temp.ctx_set('inject', 'request:' || g);
    v_s := ${SWAP_REREAD};
    v_log := v_log || pg_temp.err('(i) 읽은 뒤 회원 요청이 끼어듦 → 40001', format('SELECT public.process_market_pass_cancellation(%L::uuid)', o), '40001');
    v_log := v_log || pg_temp.yes('(iii) 40001 은 처리 중 예외 대체 경로로 삼키지 않음 — 주문·기간·처리 시각 그대로·PAYAPP_CANCEL_HANDLING_FAILED 0',
      pg_temp.ord(o) ->> 'status' = 'completed' AND (pg_temp.ord(o) ->> 'cancel_processed_at') IS NULL AND pg_temp.grt(g) ->> 'status' = 'active'
      AND pg_temp.open_alert('PAYAPP_CANCEL_HANDLING_FAILED') ->> 'n' = '0');
    EXECUTE v_s;
    PERFORM pg_temp.rh32_inject();
    v_log := v_log || pg_temp.ok('(i) 다시 처리 → ⑥ refund_finalized', public.process_market_pass_cancellation(o), 'result', 'refund_finalized');
    v_log := v_log || pg_temp.ok('(i) 기간 refunded', pg_temp.grt(g), 'status', 'refunded');
    -- (ii) 열린 요청을 읽은 뒤 그 요청이 철회로 닫힘 → 40001 → 다시 처리 → ⑦ → 대표 수동 완료
    o2 := pg_temp.order_(v_m2, 'F6B', '3602', true);
    g2 := pg_temp.grant_of(o2);
    rid := pg_temp.request(v_m2, g2);
    PERFORM pg_temp.fb('3602', NULL, 9, 300000);
    PERFORM pg_temp.ctx_set('inject', 'withdraw:' || rid);
    v_s := ${SWAP_REREAD};
    v_log := v_log || pg_temp.err('(ii) 읽은 뒤 요청이 철회됨 → 40001', format('SELECT public.process_market_pass_cancellation(%L::uuid)', o2), '40001');
    EXECUTE v_s;
    PERFORM pg_temp.rh32_inject();
    v_log := v_log || pg_temp.ok('(ii) 다시 처리 → ⑦ external_cancel_quarantined', public.process_market_pass_cancellation(o2), 'result', 'external_cancel_quarantined');
    v_log := v_log || pg_temp.yes('(ii) 기간 held·외부 취소 작업·PAYAPP_EXTERNAL_CANCEL', pg_temp.grt(g2) ->> 'status' = 'held'
      AND pg_temp.req_of(o2, 'manual_required') IS NOT NULL AND pg_temp.codes_of(o2) ->> 'codes' LIKE '%PAYAPP_EXTERNAL_CANCEL%');
    v_log := v_log || pg_temp.ok('(ii) 대표 수동 완료(provider_admin_cancel)', public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(o2, 'manual_required'),
      'provider_admin_cancel', 300000, 'rh32 콘솔 확인', 'cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.yes('(ii) 기간·주문 refunded', pg_temp.grt(g2) ->> 'status' = 'refunded' AND pg_temp.ord(o2) ->> 'status' = 'refunded');
    -- (ii') 같은 경우를 거절로 닫힘 → 40001 → ⑦
    o3 := pg_temp.order_(v_m3, 'F6C', '3603', true);
    g3 := pg_temp.grant_of(o3);
    rid3 := pg_temp.request(v_m3, g3);
    PERFORM pg_temp.fb('3603', NULL, 9, 300000);
    PERFORM pg_temp.ctx_set('inject', 'reject:' || rid3);
    v_s := ${SWAP_REREAD};
    v_log := v_log || pg_temp.err('(ii) 읽은 뒤 요청이 거절됨 → 40001', format('SELECT public.process_market_pass_cancellation(%L::uuid)', o3), '40001');
    EXECUTE v_s;
    PERFORM pg_temp.rh32_inject();
    v_log := v_log || pg_temp.ok('(ii) 거절 뒤 다시 처리 → ⑦', public.process_market_pass_cancellation(o3), 'result', 'external_cancel_quarantined');
    -- (iii) 다시 읽기 뒤 처리 중 40001(시험용 트리거) → 대체 경로(cancel_handling_failed)로 가지 않고 다시 던져짐
    o4 := pg_temp.order_(v_owner, 'F6D', '3604', true);
    PERFORM pg_temp.fb('3604', NULL, 9, 300000);
    CREATE FUNCTION pg_temp.rh32_conflict() RETURNS trigger LANGUAGE plpgsql AS $b$
    BEGIN
      IF NEW.failure_code = 'PAYAPP_EXTERNAL_CANCEL' THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'rh32 serialization';
      END IF;
      RETURN NEW;
    END $b$;
    CREATE TRIGGER zz_rh32_conflict BEFORE UPDATE ON public.market_pass_orders FOR EACH ROW EXECUTE FUNCTION pg_temp.rh32_conflict();
    v_log := v_log || pg_temp.err('(iii) 처리 중 40001 → 다시 던짐', format('SELECT public.process_market_pass_cancellation(%L::uuid)', o4), '40001');
    DROP TRIGGER zz_rh32_conflict ON public.market_pass_orders;
    v_log := v_log || pg_temp.yes('(iii) 처리 실패 경보·대체 경로 흔적 없음', pg_temp.codes_of(o4) ->> 'codes' = '-' AND (pg_temp.ord(o4) ->> 'cancel_processed_at') IS NULL);`)
const F7 = isolatedCase('f7', 'F7', `
    PERFORM pg_temp.open_sales(30);
    -- 처리기 경로의 이중 환불 의심: 계좌이체로 끝난 작업에 늦은 성공 기록·확정 → critical PAYAPP_DOUBLE_REFUND_SUSPECTED
    o := pg_temp.order_(v_m1, 'F7A', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o, 'paid_confirmed', 'rh32', pg_temp.mul('3701'), now(), NULL, NULL, NULL);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    PERFORM public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    v_log := v_log || pg_temp.ok('계좌이체 수동 완료', public.complete_manual_market_pass_refund(v_owner, rid, 'bank_transfer', 300000, 'rh32 송금', 'not_cancelled'), 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('늦은 성공 기록 → double_refund_suspected', public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('3701'), now()),
      'double_refund_suspected', 'true');
    v_log := v_log || pg_temp.ok('늦은 확정 → double_refund_suspected', public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('3701'), now(), 'processor'),
      'double_refund_suspected', 'true');
    v_log := v_log || pg_temp.yes('critical PAYAPP_DOUBLE_REFUND_SUSPECTED(주문 열쇠)', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
      WHERE a.code = 'PAYAPP_DOUBLE_REFUND_SUSPECTED' AND a.severity = 'critical' AND a.resolved_at IS NULL AND a.created_at >= now()
        AND a.details ->> 'payment_order_id' = o::text));
    -- ⑪ᵃ 계좌이체로 끝난 뒤 부분취소 → 이중 환불 의심
    PERFORM pg_temp.fb70('3701P', '3701', 100000, 300000);
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('⑪ᵃ 계좌이체 환불 뒤 부분취소 → double_refund_suspected', public.process_market_pass_cancellation(o), 'result', 'double_refund_suspected');
    -- ⑪ᵃ 페이앱 취소로 끝난 뒤 부분취소 → 흡수(warning PAYAPP_PARTIAL_CANCEL_ABSORBED)
    o2 := pg_temp.order_(v_m2, 'F7B', '3702', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    PERFORM public.admin_refund_market_pass(v_owner, rid2, NULL, NULL);
    PERFORM public.record_market_pass_refund_provider_cancel(rid2, 'payapp-cancel:' || pg_temp.mul('3702'), now());
    PERFORM public.finalize_market_pass_refund(rid2, 'payapp-cancel:' || pg_temp.mul('3702'), now(), 'processor');
    PERFORM pg_temp.fb70('3702P', '3702', 100000, 300000);
    v_log := v_log || pg_temp.ok('⑪ᵃ 환불 뒤 부분취소 → already_refunded', public.process_market_pass_cancellation(o2), 'result', 'already_refunded');
    v_log := v_log || pg_temp.ok('⑪ᵃ warning PAYAPP_PARTIAL_CANCEL_ABSORBED', pg_temp.codes_of(o2), 'codes', 'PAYAPP_PARTIAL_CANCEL_ABSORBED');
    -- ⑫ 로 manual_required 가 된 처리 중 작업 → 처리기의 전취소 성공이 뒤늦게 옴 → 기록·확정 받음·환불액 전액
    o3 := pg_temp.order_(v_m3, 'F7C', '3703', true);
    rid3 := pg_temp.request(v_m3, pg_temp.grant_of(o3));
    PERFORM public.admin_refund_market_pass(v_owner, rid3, NULL, NULL);
    PERFORM pg_temp.fb70('3703P', '3703', 100000, 300000);
    v_log := v_log || pg_temp.ok('⑫ 처리 중 작업에 부분취소', public.process_market_pass_cancellation(o3), 'result', 'partial_cancel_quarantined');
    v_log := v_log || pg_temp.ok('⑫ 작업 manual_required', pg_temp.req(rid3), 'status', 'manual_required');
    v_log := v_log || pg_temp.ok('늦은 전취소 성공 기록 받음', public.record_market_pass_refund_provider_cancel(rid3, 'payapp-cancel:' || pg_temp.mul('3703'), now()), 'recorded', 'true');
    r := public.finalize_market_pass_refund(rid3, 'payapp-cancel:' || pg_temp.mul('3703'), now(), 'processor');
    v_log := v_log || pg_temp.ok('늦은 전취소 확정', r, 'transitioned', 'true');
    v_log := v_log || pg_temp.ok('환불액 전액', r, 'amount', '300000');
    v_log := v_log || pg_temp.ok('기간 refunded', pg_temp.grt(pg_temp.grant_of(o3)), 'status', 'refunded');`)

// ── g: 점검 ──
const G0 = isolatedCase('g0', 'G0', `
    -- 파일 머리 판정(리스): 실제 대사 run 이 리스를 쥐고 있으면 이 파일은 무효(ROLLBACK 뒤 다시 실행 — 실패로 세지 않음)
    r := public.start_payment_reconciliation_run(50);
    IF (r ->> 'acquired') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'REHEARSAL_INVALID_LEASE_HELD';
    END IF;
    r2 := public.finish_payment_reconciliation_run((r ->> 'run_id')::uuid, true, NULL, NULL);
    v_log := v_log || pg_temp.ok('대사 종료 경로(회원권 사고 없음) 성공', r2, 'already_completed', 'false');
    v_log := v_log || pg_temp.yes('스케줄러 last_succeeded_at 기록', (SELECT s.last_succeeded_at = now() FROM public.payment_reconciliation_scheduler s WHERE s.id = 1));
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H1 점검 회원권 키 정상', r -> 'market_pass', 'stop_sales', 'false');
    v_log := v_log || pg_temp.sw('H1 판매 켜진 그대로', 'true');
    r := public.payapp_sales_resume_blockers();
    v_log := v_log || pg_temp.yes('H1 재개 점검: 회원권 키 0·충전 키 바탕과 같음', r ->> 'pass_paid_unfulfilled_count' = '0' AND r ->> 'pass_check_failed' = 'false'
      AND pg_temp.blocker_charge_keys(r) = pg_temp.base_blockers());`)
const G1 = isolatedCase('g1', 'G1', `
    PERFORM pg_temp.open_sales(30);
    -- H2 ⓐ 미부여 결제(탈퇴 보류) 10분 → 판매 중지·재개 막힘 → 대표 닫기 → 정상·재개 성공
    o := pg_temp.order_(v_m3, 'G1A', '4101', false);
    PERFORM pg_temp.mark_withdrawn(v_m3);
    v_log := v_log || pg_temp.ok('H2 보류', pg_temp.fb('4101', 'G1A', 4, 300000), 'result', 'withdrawn_member_hold');
    PERFORM pg_temp.backdate(o, 'paid_feedback_at', interval '11 minutes');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H2 판매 중지 판정', r -> 'market_pass', 'stop_sales', 'true');
    v_log := v_log || pg_temp.ok('H2 판매 꺼짐', pg_temp.sales(), 'on', 'false');
    v_log := v_log || pg_temp.ok('H2 경보 PASS_PAID_UNFULFILLED', pg_temp.open_alert('PASS_PAID_UNFULFILLED'), 'n', '1');
    r := public.payapp_sales_resume_blockers();
    v_log := v_log || pg_temp.ok('H2 재개 점검 회원권 키', r, 'pass_paid_unfulfilled_count', '1');
    v_log := v_log || pg_temp.yes('H2 기존 키에 합산', (r ->> 'paid_unfulfilled_count')::integer = (pg_temp.base_blockers() ->> 'paid_unfulfilled_count')::integer + 1);
    v_log := v_log || pg_temp.resume_blocked('H2 재개 막힘(PAYMENT_SALES_RESUME_BLOCKED)', 'pass_paid_unfulfilled_count');
    v_log := v_log || pg_temp.ok('H2 대표 닫기', public.close_withdrawn_member_market_pass_order(v_owner, o, 'bank_transfer', 'rh32 송금', 'rh32-op-g1'), 'closed', 'true');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H2 정상', r -> 'market_pass', 'stop_sales', 'false');
    v_log := v_log || pg_temp.ok('H2 경보 해소', pg_temp.open_alert('PASS_PAID_UNFULFILLED'), 'n', '0');
    v_log := v_log || pg_temp.resume_ok('H2 재개 성공');
    -- pay-2: 관리자 결제 확인 정상(같은 거래에서 부여)은 잡지 않고, 확인 뒤 미부여로 남은 주문(보류)은 잡는다
    o2 := pg_temp.order_(v_m1, 'G1B', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(o2, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o2, 'paid_confirmed', 'rh32', pg_temp.mul('4102'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.backdate(o2, 'admin_paid_confirmed_at', interval '11 minutes');
    v_log := v_log || pg_temp.ok('pay-2 정상 관리자 확인은 ⓐ 아님', public.payapp_sales_resume_blockers(), 'pass_paid_unfulfilled_count', '0');
    o3 := pg_temp.order_(v_m2, 'G1C', '4103', false);
    PERFORM pg_temp.set_order(o3, jsonb_build_object('status', 'manual_review', 'failure_code', 'PAYMENT_FOR_WITHDRAWN_MEMBER',
      'admin_paid_confirmed_at', now() - interval '11 minutes', 'admin_paid_confirmed_by', v_owner));
    v_log := v_log || pg_temp.ok('pay-2 관리자 확인 뒤 미부여 보류 → ⓐ', public.payapp_sales_resume_blockers(), 'pass_paid_unfulfilled_count', '1');
    PERFORM pg_temp.set_order(o3, jsonb_build_object('admin_paid_confirmed_at', now()));
    v_log := v_log || pg_temp.ok('pay-2 10분 안이면 아직 아님', public.payapp_sales_resume_blockers(), 'pass_paid_unfulfilled_count', '0');
    -- mig-2: 재개 점검이 lock_timeout 을 바꿔 둔 채 끝나지 않는다
    PERFORM set_config('lock_timeout', '7s', true);
    PERFORM public.payapp_sales_resume_blockers();
    v_log := v_log || pg_temp.ok('mig-2 lock_timeout 되돌림', jsonb_build_object('v', current_setting('lock_timeout')), 'v', '7s');`)
const G2 = isolatedCase('g2', 'G2', `
    PERFORM pg_temp.open_sales(30);
    -- H3 ⓒ 돈 위험 manual_review(PAYAPP_READY_CANCEL_FAILED) → 판매 중지(주문별·묶음 경보) → 미결제 확인 → 정상
    o := pg_temp.order_(v_m1, 'G2A', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(o, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H3 돈 위험 1', r -> 'market_pass', 'money_review_count', '1');
    v_log := v_log || pg_temp.ok('H3 판매 꺼짐', pg_temp.sales(), 'on', 'false');
    v_log := v_log || pg_temp.ok('H3 묶음 경보', pg_temp.open_alert('PASS_MONEY_REVIEW'), 'n', '1');
    v_log := v_log || pg_temp.ok('H3 주문 경보', pg_temp.codes_of(o), 'codes', 'PAYAPP_READY_CANCEL_FAILED');
    v_log := v_log || pg_temp.ok('H3 탈퇴 판정 진행 중', public.member_withdrawal_facts(v_m1, true) -> 'inProgress', 'passOrders', '1');
    PERFORM public.resolve_market_pass_order_review(v_owner, o, 'unpaid_confirmed', 'rh32 결제 안 됨 확인', NULL, NULL, NULL, NULL, NULL);
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H3 정상', r -> 'market_pass', 'stop_sales', 'false');
    v_log := v_log || pg_temp.ok('H3 묶음 경보 해소', pg_temp.open_alert('PASS_MONEY_REVIEW'), 'n', '0');
    v_log := v_log || pg_temp.ok('H3 탈퇴 판정 회원권 진행 0', public.member_withdrawal_facts(v_m1, true) -> 'inProgress', 'passOrders', '0');
    v_log := v_log || pg_temp.resume_ok('H3 재개 성공');
    -- H4 ⓑ 취소 표식 10분 미처리 + 기간 active → 판매 중지, 기간 held → 판매 유지(_FROZEN 경고) → 처리 → 정상
    o2 := pg_temp.order_(v_m2, 'G2B', '4201', true);
    PERFORM pg_temp.fb('4201', NULL, 9, 300000);
    PERFORM pg_temp.backdate(o2, 'cancel_feedback_at', interval '11 minutes');
    o3 := pg_temp.order_(v_m3, 'G2C', '4202', false);
    PERFORM pg_temp.fb('4202', NULL, 9, 300000);
    PERFORM pg_temp.backdate(o3, 'cancel_feedback_at', interval '11 minutes');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H4 active 기간 표식 → 중지 대상 1', r -> 'market_pass', 'cancel_unprocessed_active_count', '1');
    v_log := v_log || pg_temp.ok('H4 기간 없는 표식 → frozen 1', r -> 'market_pass', 'cancel_unprocessed_frozen_count', '1');
    v_log := v_log || pg_temp.ok('H4 판매 꺼짐', pg_temp.sales(), 'on', 'false');
    v_log := v_log || pg_temp.ok('H4 frozen 경고', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE_FROZEN'), 'n', '1');
    PERFORM pg_temp.actors();
    PERFORM public.process_market_pass_cancellation(o2);
    PERFORM public.process_market_pass_cancellation(o3);
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H4 정상', r -> 'market_pass', 'stop_sales', 'false');
    v_log := v_log || pg_temp.ok('H4 표식 경보 해소', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE'), 'n', '0');
    v_log := v_log || pg_temp.ok('H4 frozen 해소', pg_temp.open_alert('PASS_CANCEL_MARKER_STALE_FROZEN'), 'n', '0');
    v_log := v_log || pg_temp.ok('H4 외부 취소(⑦)는 판매를 끄지 않음', r -> 'market_pass', 'money_review_count', '0');`)
const G3 = isolatedCase('g3', 'G3', `
    PERFORM pg_temp.open_sales(30);
    -- H5 ⓓ processing 20분 → 경고(판매 유지) → requeue → 해소 / H6 ⓕ requested 24시간 → 경고 → 철회 → 해소
    o := pg_temp.order_(v_m1, 'G3A', '4301', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    PERFORM public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    PERFORM pg_temp.backdate_req(rid, 'last_attempt_at', interval '21 minutes');
    o2 := pg_temp.order_(v_m1, 'G3B', '4302', true);
    rid2 := pg_temp.request(v_m1, pg_temp.grant_of(o2));
    PERFORM pg_temp.backdate_req(rid2, 'requested_at', interval '25 hours');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H5 판매 유지 판정', r -> 'market_pass', 'stop_sales', 'false');
    v_log := v_log || pg_temp.sw('H5 판매 켜진 그대로', 'true');
    v_log := v_log || pg_temp.ok('H5 처리 멈춤 경고', pg_temp.open_alert('PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'), 'n', '1');
    v_log := v_log || pg_temp.ok('H6 요청 대기 경고', pg_temp.open_alert('PASS_REFUND_REQUEST_WAITING'), 'n', '1');
    v_log := v_log || pg_temp.yes('H6 경고에 회원 키 없음', NOT (pg_temp.alert_of('PASS_REFUND_REQUEST_WAITING') -> 'details' ?| ARRAY['payment_order_id', 'user_id', 'order_id', 'mul_no']));
    v_log := v_log || pg_temp.ok('H6 탈퇴 판정 passRefunds 2', public.member_withdrawal_facts(v_m1, true) -> 'inProgress', 'passRefunds', '2');
    PERFORM public.requeue_stuck_market_pass_refund(rid);
    PERFORM public.withdraw_market_pass_refund_request(v_m1, rid2);
    PERFORM public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H5 해소', pg_temp.open_alert('PASS_REFUND_PROCESSING_STUCK_UNREQUEUED'), 'n', '0');
    v_log := v_log || pg_temp.ok('H6 해소', pg_temp.open_alert('PASS_REFUND_REQUEST_WAITING'), 'n', '0');
    -- H7 ⓔ 콘솔 취소로 닫았는데 승인취소 통보 없음 24시간 → 경고(그 회원 탈퇴 막음) → [취소 요청 확인] → 해소. B1 의 B 는 ⓔ 대상 아님
    o3 := pg_temp.order_(v_m2, 'G3C', '4303', false);
    PERFORM public.mark_market_pass_order_terminal(o3, 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o3, 'cancel_handled', 'rh32 콘솔 취소', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
    PERFORM pg_temp.backdate(o3, 'closed_without_grant_at', interval '25 hours');
    a := pg_temp.order_(v_m3, 'G3D', NULL, false);
    b := pg_temp.order_(v_owner, 'G3E', NULL, false);
    PERFORM public.mark_market_pass_order_terminal(a, 'ready_unknown', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, a, 'paid_confirmed', 'rh32', pg_temp.mul('4399'), now(), NULL, NULL, NULL);
    PERFORM pg_temp.fb('4399', 'G3E', 4, 300000);
    PERFORM pg_temp.fb('4399', 'G3E', 9, 300000);
    PERFORM public.resolve_market_pass_order_review(v_owner, b, 'cancel_handled', 'rh32 콘솔 취소', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
    PERFORM pg_temp.backdate(b, 'closed_without_grant_at', interval '25 hours');
    PERFORM public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H7 경고는 G3C 하나(B1 의 B 제외)', pg_temp.open_alert('PASS_CANCEL_REQUEST_UNCONFIRMED'), 'n', '1');
    v_log := v_log || pg_temp.ok('H7 경고 열쇠 = 그 주문', pg_temp.alert_of('PASS_CANCEL_REQUEST_UNCONFIRMED') -> 'details', 'payment_order_id', o3::text);
    v_x := (public.member_withdrawal_facts(v_m2, true) -> 'inProgress' ->> 'alerts')::bigint;
    v_log := v_log || pg_temp.yes('H7 그 회원 탈퇴 막힘(경보 1 이상)', v_x >= 1);
    PERFORM public.confirm_market_pass_cancel_request(v_owner, o3, 'rh32 콘솔 취소 완료 확인', NULL);
    v_log := v_log || pg_temp.ok('H7 확인 뒤 경보 하나 줄어듦', pg_temp.n(v_x - (public.member_withdrawal_facts(v_m2, true) -> 'inProgress' ->> 'alerts')::bigint), 'n', '1');
    PERFORM public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H7 해소', pg_temp.open_alert('PASS_CANCEL_REQUEST_UNCONFIRMED'), 'n', '0');`)
const G4 = isolatedCase('g4', 'G4', `
    PERFORM pg_temp.open_sales(30);
    -- H8 스냅숏 오류 격리: 거래 안에서 스냅숏을 RAISE 하는 사본으로 바꿈(경우가 끝나면 되돌려짐)
    EXECUTE 'CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''public'', ''pg_temp'' AS $x$ BEGIN RAISE EXCEPTION ''rh32 BOOM''; END $x$';
    r := public.start_payment_reconciliation_run(50);
    IF (r ->> 'acquired') IS DISTINCT FROM 'true' THEN
      RAISE EXCEPTION 'REHEARSAL_INVALID_LEASE_HELD';
    END IF;
    v_log := v_log || pg_temp.ok('H8 finish(true) 성공', public.finish_payment_reconciliation_run((r ->> 'run_id')::uuid, true, NULL, NULL), 'already_completed', 'false');
    v_log := v_log || pg_temp.yes('H8 스케줄러 기록 정상', (SELECT s.last_succeeded_at = now() FROM public.payment_reconciliation_scheduler s WHERE s.id = 1));
    v_log := v_log || pg_temp.ok('H8 점검 경보 PASS_HEALTH_CHECK_FAILED 1', pg_temp.open_alert('PASS_HEALTH_CHECK_FAILED'), 'n', '1');
    v_log := v_log || pg_temp.sw('H8 판매 스위치 그대로', 'true');
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H8 cron 경로도 성공·실패 표시', r -> 'market_pass', 'pass_check_failed', 'true');
    r := public.payapp_sales_resume_blockers();
    v_log := v_log || pg_temp.ok('H8 재개 점검 실패 표시', r, 'pass_check_failed', 'true');
    v_log := v_log || pg_temp.yes('H8 재개 점검 막힘으로 셈(money_review +1)', (r ->> 'money_review_count')::integer = (pg_temp.base_blockers() ->> 'money_review_count')::integer + 1);
    v_log := v_log || pg_temp.resume_blocked('H8 재개 막힘(DETAIL 에 pass_check_failed)', 'pass_check_failed');
    -- 같은 시뮬레이션에서 55P03(잠금 대기) → 다시 던지지 않고 retryable
    EXECUTE 'CREATE OR REPLACE FUNCTION public.market_pass_health_snapshot() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''public'', ''pg_temp'' AS $x$ BEGIN RAISE EXCEPTION USING ERRCODE = ''55P03'', MESSAGE = ''rh32 LOCKED''; END $x$';
    r := public.enforce_payment_reconciliation_health();
    v_log := v_log || pg_temp.ok('H8 잠금 대기 → retryable', r -> 'market_pass', 'retryable', 'true');
    v_log := v_log || pg_temp.ok('H8 PASS_HEALTH_CHECK_RETRYABLE 1', pg_temp.open_alert('PASS_HEALTH_CHECK_RETRYABLE'), 'n', '1');`)

// ── h: 탈퇴 판정·보고 ──
const H1 = isolatedCase('h1', 'H1', `
    PERFORM pg_temp.open_sales(30);
    -- 동의만 있는 회원 → hasOrdersOrAttempts·완전 삭제 아님
    n := public.build_market_pass_checkout_notice(v_prod);
    PERFORM public.record_market_pass_checkout_ack(v_m1, v_prod, gen_random_uuid(), n ->> 'sha256', repeat('a', 64));
    f := public.member_withdrawal_facts(v_m1, true);
    v_log := v_log || pg_temp.ok('F1 동의만 → hasOrdersOrAttempts', f, 'hasOrdersOrAttempts', 'true');
    v_log := v_log || pg_temp.ok('F1 동의만 → fullDeleteAllowed=false', f, 'fullDeleteAllowed', 'false');
    -- 결제한 회원 → 결제 회원·환불 기간 열림(키 4개)·남은 회원권
    o := pg_temp.order_(v_m2, 'H1A', '5101', true);
    f := public.member_withdrawal_facts(v_m2, true);
    v_log := v_log || pg_temp.ok('F2 결제 회원', f, 'hadPayment', 'true');
    v_log := v_log || pg_temp.yes('F2 사유 MARKET_PASS_ORDER', f -> 'hadPaymentReasons' ? 'MARKET_PASS_ORDER');
    v_log := v_log || pg_temp.yes('F2 환불 기간 항목(kind·deadline·blockedUntil·inBuffer·refundDays)', EXISTS (SELECT 1 FROM jsonb_array_elements(f -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass' AND x ?& ARRAY['deadline', 'blockedUntil', 'inBuffer', 'refundDays'] AND x ->> 'inBuffer' = 'false'));
    v_log := v_log || pg_temp.yes('F2 본인 탈퇴 사유 REFUND_PERIOD_OPEN', f -> 'selfReasons' ? 'REFUND_PERIOD_OPEN');
    v_log := v_log || pg_temp.ok('F2 남은 회원권 1', pg_temp.n(jsonb_array_length(f -> 'activePasses')), 'n', '1');
    v_log := v_log || pg_temp.yes('F2 기한이 결제 승인 시각 기준(M2 기한 함수와 같음)', EXISTS (SELECT 1 FROM jsonb_array_elements(f -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass' AND (x ->> 'deadline')::timestamptz = public.market_pass_refund_deadline(pg_temp.grant_of(o))));
    PERFORM ${DL('v_m2', 'v_k1', 'v_f1')};
    v_log := v_log || pg_temp.yes('F2 받은 뒤 → 회원권 환불 기간 항목 없음', NOT EXISTS (SELECT 1 FROM jsonb_array_elements(public.member_withdrawal_facts(v_m2, true) -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass'));
    -- 기한 지남 + 버퍼 안(다운로드 0) → inBuffer=true, 버퍼도 지남 → 항목 없음
    o2 := pg_temp.order_(v_m3, 'H1B', '5102', true);
    PERFORM pg_temp.backdate(o2, 'paid_feedback_at', interval '10 days');
    PERFORM pg_temp.backdate(o2, 'approved_at', interval '10 days');
    v_log := v_log || pg_temp.yes('기한 지남·버퍼 안 → inBuffer=true', EXISTS (SELECT 1 FROM jsonb_array_elements(public.member_withdrawal_facts(v_m3, true) -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass' AND x ->> 'inBuffer' = 'true'));
    PERFORM pg_temp.backdate(o2, 'paid_feedback_at', interval '60 days');
    PERFORM pg_temp.backdate(o2, 'approved_at', interval '60 days');
    v_log := v_log || pg_temp.yes('버퍼도 지남 → 항목 없음', NOT EXISTS (SELECT 1 FROM jsonb_array_elements(public.member_withdrawal_facts(v_m3, true) -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass'));`)
const H2 = isolatedCase('h2', 'H2', `
    PERFORM pg_temp.open_sales(30);
    -- 결제창 미확인(만료·mul_no 있음) → providerUnverified +1, 회원을 찾는 키 없는 경보는 막지 않음, payment_order_id 경보는 막음
    v_x := jsonb_array_length(public.member_withdrawal_facts(v_m1, true) -> 'providerUnverified');
    o := pg_temp.order_(v_m1, 'H2A', '5201', false);
    PERFORM public.mark_market_pass_order_terminal(o, 'ready', 'expired', 'PAYAPP_REQUEST_OUTCOME_EXPIRED');
    f := public.member_withdrawal_facts(v_m1, true);
    v_log := v_log || pg_temp.ok('F3 결제창 미확인 +1', pg_temp.n(jsonb_array_length(f -> 'providerUnverified') - v_x), 'n', '1');
    v_log := v_log || pg_temp.ok('F3 완전 삭제 아님', f, 'fullDeleteAllowed', 'false');
    v_y := (f -> 'inProgress' ->> 'alerts')::bigint;
    PERFORM public.record_payment_alert('PASS_CLOSED_ORDER_PAID_FEEDBACK', 'warning', 'rh32', jsonb_build_object('dedupe_key', 'pass_closed_order_paid_feedback:' || o, 'pass_order_uuid', o));
    v_log := v_log || pg_temp.ok('F3 dedupe 키 경보는 막지 않음', pg_temp.n((public.member_withdrawal_facts(v_m1, true) -> 'inProgress' ->> 'alerts')::bigint - v_y), 'n', '0');
    PERFORM public.record_payment_alert('PASS_REFUND_CANCEL_FEEDBACK_IGNORED', 'critical', 'rh32', jsonb_build_object('payment_order_id', o));
    v_log := v_log || pg_temp.ok('F3 주문 키 경보는 막음', pg_temp.n((public.member_withdrawal_facts(v_m1, true) -> 'inProgress' ->> 'alerts')::bigint - v_y), 'n', '1');
    -- 열린 환불 작업(requested 포함) → passRefunds, 철회 뒤 0·기한 안이면 refundPeriodOpen 에 다시
    o2 := pg_temp.order_(v_m2, 'H2B', '5202', true);
    rid := pg_temp.request(v_m2, pg_temp.grant_of(o2));
    v_log := v_log || pg_temp.ok('requested → passRefunds 1', public.member_withdrawal_facts(v_m2, true) -> 'inProgress', 'passRefunds', '1');
    PERFORM public.withdraw_market_pass_refund_request(v_m2, rid);
    f := public.member_withdrawal_facts(v_m2, true);
    v_log := v_log || pg_temp.ok('철회 뒤 passRefunds 0', f -> 'inProgress', 'passRefunds', '0');
    v_log := v_log || pg_temp.yes('철회 뒤 refundPeriodOpen 에 다시', EXISTS (SELECT 1 FROM jsonb_array_elements(f -> 'refundPeriodOpen') x WHERE x ->> 'kind' = 'market_pass'));
    -- 외부 취소를 닫은 뒤 진행 0(경보도 해소)
    PERFORM pg_temp.fb('5202', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    PERFORM public.process_market_pass_cancellation(o2);
    v_log := v_log || pg_temp.ok('외부 취소 열린 작업 → passRefunds 1', public.member_withdrawal_facts(v_m2, true) -> 'inProgress', 'passRefunds', '1');
    PERFORM public.complete_manual_market_pass_refund(v_owner, pg_temp.req_of(o2, 'manual_required'), 'provider_admin_cancel', 300000, 'rh32', 'cancelled');
    v_log := v_log || pg_temp.yes('외부 취소 닫은 뒤 진행 0·이 주문 경보 0', public.member_withdrawal_facts(v_m2, true) -> 'inProgress' ->> 'passRefunds' = '0'
      AND public.member_withdrawal_facts(v_m2, true) -> 'inProgress' ->> 'passOrders' = '0' AND pg_temp.codes_of(o2) ->> 'codes' = '-');
    -- m-a: 표시 환불 일수(설정 3650 초과·잘못 → 동의 당시 일수)
    o3 := pg_temp.order_(v_m3, 'H2C', '5203', true);
    v_x := (pg_temp.ord(o3) ->> 'refund_days_snapshot')::bigint;
    UPDATE public.system_settings SET value = value || '{"refundDays": "9999"}' WHERE key = 'market_pass_policy';
    v_log := v_log || pg_temp.yes('m-a: 3650 초과 → 동의 당시 일수', EXISTS (SELECT 1 FROM jsonb_array_elements(public.member_withdrawal_facts(v_m3, true) -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass' AND (x ->> 'refundDays')::bigint = v_x
        AND (x ->> 'deadline')::timestamptz = public.market_pass_refund_deadline(pg_temp.grant_of(o3))));
    UPDATE public.system_settings SET value = value || jsonb_build_object('refundDays', (v_x + 3)::text) WHERE key = 'market_pass_policy';
    v_log := v_log || pg_temp.yes('m-a: 더 긴 설정은 씀', EXISTS (SELECT 1 FROM jsonb_array_elements(public.member_withdrawal_facts(v_m3, true) -> 'refundPeriodOpen') x
      WHERE x ->> 'kind' = 'market_pass' AND (x ->> 'refundDays')::bigint = v_x + 3));`)
const H3 = isolatedCase('h3', 'H3', `
    -- 충전 키 보존(5판 blocking 2): 회원권이 없는 시험 계정 5개는 회원권 키를 빼면 바탕(재정의 전 원문)과 같다
    v_log := v_log || pg_temp.yes('F5 충전 키 = 바탕(시험 계정 5개·보존 동의 true/false)', NOT EXISTS (
      SELECT 1 FROM unnest(ARRAY[v_owner, v_staff, v_m1, v_m2, v_m3]) u, unnest(ARRAY[true, false]) t
       WHERE pg_temp.charge_keys(public.member_withdrawal_facts(u, t)) IS DISTINCT FROM pg_temp.base_facts(u, t)));
    -- profiles FK(M4 전체 사본): 회원권 주문이 있는 시험 회원 삭제 → RESTRICT(23503)
    PERFORM pg_temp.open_sales(30);
    o := pg_temp.order_(v_m1, 'H3A', '5301', true);
    v_log := v_log || pg_temp.err('주문 있는 회원 profiles 삭제 → 23503(RESTRICT)', format('SELECT pg_temp.delete_test_profile(%L::uuid)', v_m1), '23503');
    v_log := v_log || pg_temp.yes('FK 5개 ON DELETE(주문·요청·동의 RESTRICT, 기간·알림 CASCADE)', (SELECT string_agg(t.relname || ':' || c.confdeltype::text, ',' ORDER BY t.relname)
      FROM pg_constraint c JOIN pg_class t ON t.oid = c.conrelid WHERE c.contype = 'f' AND c.confrelid = 'public.profiles'::regclass
       AND t.relname = ANY (${NEW_TABLES})) = 'market_pass_checkout_acks:r,market_pass_grants:c,market_pass_orders:r,market_pass_refund_requests:r,market_pass_reminders:c');`)
const H4 = isolatedCase('h4', 'H4', `
    PERFORM pg_temp.open_sales(30);
    -- 매출 줄: 대표 환불 → 결제·환불 2줄, 부여 없이 닫은 주문 → 줄 없음 / 결제 내역(authenticated) / 관리자 목록 / 탈퇴 보류 경보 링크
    o := pg_temp.order_(v_m1, 'H4A', '5401', true);
    rid := pg_temp.request(v_m1, pg_temp.grant_of(o));
    PERFORM public.admin_refund_market_pass(v_owner, rid, NULL, NULL);
    PERFORM public.record_market_pass_refund_provider_cancel(rid, 'payapp-cancel:' || pg_temp.mul('5401'), now());
    PERFORM public.finalize_market_pass_refund(rid, 'payapp-cancel:' || pg_temp.mul('5401'), now(), 'processor');
    v_log := v_log || pg_temp.ok('매출: 결제·환불 2줄', pg_temp.n((SELECT count(*) FROM public.report_market_pass_lines(now() - interval '1 day', now() + interval '1 day') x
      WHERE x.order_id = pg_temp.oid_('H4A'))), 'n', '2');
    o2 := pg_temp.order_(v_m2, 'H4B', '5402', false);
    PERFORM public.mark_market_pass_order_terminal(o2, 'ready', 'manual_review', 'PAYAPP_READY_CANCEL_FAILED');
    PERFORM public.resolve_market_pass_order_review(v_owner, o2, 'cancel_handled', 'rh32', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL);
    v_log := v_log || pg_temp.ok('매출: 부여 없이 닫은 주문 줄 없음', pg_temp.n((SELECT count(*) FROM public.report_market_pass_lines(now() - interval '1 day', now() + interval '1 day') x
      WHERE x.order_id = pg_temp.oid_('H4B'))), 'n', '0');
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', v_m1, 'role', 'authenticated')::text, true);
    PERFORM set_config('request.jwt.claim.sub', v_m1::text, true);
    v_s := pg_temp.as_role('authenticated');
    v_x := (SELECT count(*) FROM public.get_my_market_pass_payments() p WHERE p.refunded_amount = 300000);
    PERFORM pg_temp.back_role(v_s);
    v_log := v_log || pg_temp.yes('역할 되돌림(바꾸기 전 역할)', current_user = v_s);
    v_log := v_log || pg_temp.ok('결제 내역(authenticated·본인): 환불된 1건', pg_temp.n(v_x), 'n', '1');
    r := public.list_market_pass_admin('{}'::jsonb);
    v_log := v_log || pg_temp.ok('관리자 목록: 상품 2', pg_temp.n(jsonb_array_length(r -> 'products')), 'n', '2');
    v_log := v_log || pg_temp.yes('관리자 목록 키(refundRequests·cancelRequestUnconfirmed·requestHistory)', r ? 'refundRequests' AND r ? 'cancelRequestUnconfirmed' AND r ? 'requestHistory');
    o4 := pg_temp.order_(v_m2, 'H4D', '5404', true);
    rid2 := pg_temp.request(v_m2, pg_temp.grant_of(o4));
    o2 := pg_temp.order_(v_m2, 'H4E', '5405', true);
    r := public.list_market_pass_admin('{}'::jsonb);
    v_log := v_log || pg_temp.yes('관리자 목록: 요청 eligibility = M2 판정 함수(요청 시각·요청 id)', EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'refundRequests') x
      WHERE (x ->> 'requestId')::uuid = rid2
        AND x -> 'eligibility' = public.get_market_pass_refund_eligibility(pg_temp.grant_of(o4), (pg_temp.req(rid2) ->> 'requested_at')::timestamptz, rid2)
        AND x -> 'eligibility' ->> 'eligible' = 'true'));
    v_log := v_log || pg_temp.yes('관리자 목록: 기간 refundNow = M2 판정 함수(지금)', EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'grants') x
      WHERE (x ->> 'grantId')::uuid = pg_temp.grant_of(o2)
        AND x -> 'refundNow' = public.get_market_pass_refund_eligibility(pg_temp.grant_of(o2), now(), NULL) AND x -> 'refundNow' ->> 'eligible' = 'true')
      AND EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'grants') x
      WHERE (x ->> 'grantId')::uuid = pg_temp.grant_of(o4)
        AND x -> 'refundNow' = public.get_market_pass_refund_eligibility(pg_temp.grant_of(o4), now(), NULL)));
    o3 := pg_temp.order_(v_m3, 'H4C', '5403', false);
    PERFORM pg_temp.mark_withdrawn(v_m3);
    PERFORM pg_temp.fb('5403', 'H4C', 4, 300000);
    v_log := v_log || pg_temp.yes('탈퇴 보류 경보 문구가 /admin/passes 를 가리킴', EXISTS (SELECT 1 FROM public.payment_reconciliation_alerts a
      WHERE a.code = 'PAYMENT_FOR_WITHDRAWN_MEMBER' AND a.details ->> 'payment_order_id' = o3::text AND position('/admin/passes' IN a.message) > 0));`)

// ── i: 만료 안내 ──
const I1 = isolatedCase('i1', 'I1', `
    PERFORM pg_temp.open_sales(30);
    -- 340일 전에 산 기간(만료 25일 전) → 30일 단계만 사이트 알림, 같은 날 다시 → 중복 없음
    o := pg_temp.order_(v_m1, 'I1A', '6101', true);
    PERFORM pg_temp.backdate_grant(pg_temp.grant_of(o), interval '340 days');
    r := public.claim_market_pass_reminders(100);
    v_log := v_log || pg_temp.ok('만료 25일 전 → 고른 행 1(30일 단계)', pg_temp.n((SELECT count(*) FROM jsonb_array_elements(r -> 'rows') x
      WHERE (x ->> 'userId')::uuid = v_m1 AND x ->> 'daysBefore' = '30' AND x ->> 'sendSite' = 'true')), 'n', '1');
    v_log := v_log || pg_temp.ok('다시 고르기 → 이 회원 새 행 없음', pg_temp.n((SELECT count(*) FROM jsonb_array_elements(public.claim_market_pass_reminders(100) -> 'rows') x
      WHERE (x ->> 'userId')::uuid = v_m1)), 'n', '0');
    v_id := (SELECT m.id FROM public.market_pass_reminders m WHERE m.user_id = v_m1 AND m.days_before = 30);
    v_log := v_log || pg_temp.ok('사이트 보냄 기록', public.mark_market_pass_reminder(v_id, 'site', true, NULL), 'ok', 'true');
    -- 만료 5일 전(두 단계 동시) → 가장 작은 단계(7)만 보내고 30 은 건너뜀
    o2 := pg_temp.order_(v_m2, 'I1B', '6102', true);
    PERFORM pg_temp.backdate_grant(pg_temp.grant_of(o2), interval '360 days');
    PERFORM public.claim_market_pass_reminders(100);
    v_log := v_log || pg_temp.ok('두 단계 동시 → 7 만 사이트 알림·30 은 건너뜀', jsonb_build_object('x', (SELECT string_agg(m.days_before || ':' || m.site_skipped, ',' ORDER BY m.days_before)
      FROM public.market_pass_reminders m WHERE m.user_id = v_m2)), 'x', '7:false,30:true');
    -- refund_pending 기간은 만료 계산에서 빠짐
    o3 := pg_temp.order_(v_m3, 'I1C', '6103', true);
    PERFORM pg_temp.request(v_m3, pg_temp.grant_of(o3));
    PERFORM pg_temp.backdate_grant(pg_temp.grant_of(o3), interval '340 days');
    PERFORM public.claim_market_pass_reminders(100);
    v_log := v_log || pg_temp.ok('refund_pending 기간 → 안내 없음', pg_temp.n((SELECT count(*) FROM public.market_pass_reminders m WHERE m.user_id = v_m3)), 'n', '0');
    -- 메일 실패 3번 → 관리자 알림(passes.view, 이메일 없음)
    PERFORM public.mark_market_pass_reminder(v_id, 'email', false, 'rh32 실패');
    PERFORM public.mark_market_pass_reminder(v_id, 'email', false, 'rh32 실패');
    v_log := v_log || pg_temp.ok('메일 실패 3번째', public.mark_market_pass_reminder(v_id, 'email', false, 'rh32 실패'), 'emailAttempts', '3');
    v_log := v_log || pg_temp.yes('메일 실패 관리자 알림 1(passes.view·이메일 없음)', (SELECT count(*) FROM public.admin_events e WHERE e.dedupe_key = 'pass_reminder_email:' || v_id
      AND e.required_permission = 'passes.view' AND position('@' IN e.body) = 0) = 1);`)
const I2 = isolatedCase('i2', 'I2', `
    PERFORM pg_temp.open_sales(30);
    -- 기간 20일짜리 결제 직후 → 30일 단계는 늦게 산 것이라 건너뜀(site_skipped), 7일 단계는 아직
    v_log := v_log || pg_temp.ok('국어 기간 20일로', pg_temp.save_prod(v_owner, 'korean', '{"durationDays": 20}'), 'ok', 'true');
    o := pg_temp.order_(v_m1, 'I2A', '6201', true);
    PERFORM public.claim_market_pass_reminders(100);
    v_log := v_log || pg_temp.ok('20일짜리 → 30일 단계 site_skipped 만', jsonb_build_object('x', (SELECT string_agg(m.days_before || ':' || m.site_skipped, ',' ORDER BY m.days_before)
      FROM public.market_pass_reminders m WHERE m.user_id = v_m1)), 'x', '30:true');
    -- 연장(같은 과목 다음 결제) 뒤에는 새 만료 시각으로 새 키
    o2 := pg_temp.order_(v_m1, 'I2B', '6202', true);
    PERFORM pg_temp.backdate_grant(pg_temp.grant_of(o), interval '15 days');
    PERFORM pg_temp.backdate_grant(pg_temp.grant_of(o2), interval '15 days');
    PERFORM public.claim_market_pass_reminders(100);
    v_log := v_log || pg_temp.yes('연장 뒤 새 만료 시각으로 새 행', (SELECT count(DISTINCT m.expires_at) FROM public.market_pass_reminders m WHERE m.user_id = v_m1) = 2);`)

// ── j: 되돌리기 ──
const J_DOWN_OK = (key, label) => `    PERFORM pg_temp.run_src('${key}');
    v_log := v_log || ${sqlString(label)}::text;`
const J1 = isolatedCase('j1', 'J1', `
    PERFORM pg_temp.open_sales(30);
    o := pg_temp.order_(v_m1, 'J1A', '7101', true);
    PERFORM ${DL('v_m1', 'v_k1', 'v_f1')};
${J_DOWN_OK('src_d4', 'M4 down(주문 있어도 FK 만)')}
    v_log := v_log || pg_temp.err('주문 있음 → M3 down 멈춤', 'SELECT pg_temp.run_src(''src_d3'')', 'PASS_DOWN_BLOCKED_HAS_ORDERS');
    v_log := v_log || pg_temp.err('M3 down 건너뛰고 M2 down → PASS_DOWN_BLOCKED_HAS_ORDERS(주문 먼저)', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HAS_ORDERS');
    v_log := v_log || pg_temp.err('M2 down 전이면 M1 down 도 멈춤', 'SELECT pg_temp.run_src(''src_d1'')', 'PRECHECK: run M2 down (20270102101000) first');
    v_log := v_log || pg_temp.yes('멈춘 뒤 표·기간·기록 그대로', to_regclass('public.market_pass_orders') IS NOT NULL
      AND (SELECT count(*) FROM public.market_download_events e WHERE e.event_target_type = 'pass_file' AND e.user_id = v_m1) = 1);`)
const J2 = isolatedCase('j2', 'J2', `
${J_DOWN_OK('src_d4', 'M4 down')}
    v_log := v_log || pg_temp.err('M3 down 을 건너뛰고 M2 down → PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HOOKS_NOT_REVERTED');
    -- 열린 PASS_HEALTH_CHECK_FAILED·PASS_RECONCILE_FAILED → M3 down 이 닫음 / 그 밖 PASS_ 열린 경보 → 멈춤
    PERFORM public.record_payment_alert('PASS_PAID_UNFULFILLED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'rh32-j2'));
    v_log := v_log || pg_temp.err('그 밖 PASS_ 열린 경보 → PASS_DOWN_BLOCKED_OPEN_ALERTS', 'SELECT pg_temp.run_src(''src_d3'')', 'PASS_DOWN_BLOCKED_OPEN_ALERTS');
    UPDATE public.payment_reconciliation_alerts SET resolved_at = now() WHERE code = 'PASS_PAID_UNFULFILLED' AND details ->> 'dedupe_key' = 'rh32-j2' AND resolved_at IS NULL;
    PERFORM public.record_payment_alert('PASS_HEALTH_CHECK_FAILED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'pass_health_check_failed'));
    PERFORM public.record_payment_alert('PASS_RECONCILE_FAILED', 'critical', 'rh32', jsonb_build_object('dedupe_key', 'pass_reconcile_failed'));
${J_DOWN_OK('src_d3', 'M3 down(점검 경보 2개가 열린 채)')}
    v_log := v_log || pg_temp.ok('M3 down 이 두 경보를 닫음', pg_temp.n((SELECT count(*) FROM public.payment_reconciliation_alerts a
      WHERE a.resolved_at IS NULL AND a.code IN ('PASS_HEALTH_CHECK_FAILED', 'PASS_RECONCILE_FAILED'))), 'n', '0');
    -- 이 묶음 밖 이름의 함수가 market_pass_ 를 참조 → M2 down 멈춤
    EXECUTE 'CREATE FUNCTION public.rh32_foreign_ref() RETURNS bigint LANGUAGE sql AS $x$ SELECT count(*) FROM public.market_pass_orders $x$';
    v_log := v_log || pg_temp.err('밖 참조 함수 → PASS_DOWN_BLOCKED_FOREIGN_REFERENCE', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_FOREIGN_REFERENCE');`)
const J3 = isolatedCase('j3', 'J3', `
    -- 동의 기록만(주문 0) → PASS_DOWN_BLOCKED_HAS_ACKS / 알림 종류 값 → PASS_DOWN_BLOCKED_NOTIFICATION_KINDS → 빼면 M2·M1 down 통과
    PERFORM pg_temp.open_sales(30);
    n := public.build_market_pass_checkout_notice(v_prod);
    PERFORM public.record_market_pass_checkout_ack(v_m1, v_prod, gen_random_uuid(), n ->> 'sha256', repeat('a', 64));
${J_DOWN_OK('src_d4', 'M4 down')}
${J_DOWN_OK('src_d3', 'M3 down(주문 0)')}
    v_log := v_log || pg_temp.err('동의 기록만 → PASS_DOWN_BLOCKED_HAS_ACKS', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_HAS_ACKS');`)
const J4 = isolatedCase('j4', 'J4', `
${J_DOWN_OK('src_d4', 'M4 down')}
${J_DOWN_OK('src_d3', 'M3 down')}
    UPDATE public.system_settings SET value = jsonb_set(COALESCE(value, '{}'::jsonb), '{kinds}', COALESCE(value -> 'kinds', '{}'::jsonb) || '{"marketPassExpiring": {"rh": "rh32"}}'::jsonb)
     WHERE key = 'member_notification_texts';
    v_log := v_log || pg_temp.yes('알림 문구 설정 행 있음(운영)', FOUND);
    v_log := v_log || pg_temp.err('회원권 알림 종류 값 → PASS_DOWN_BLOCKED_NOTIFICATION_KINDS', 'SELECT pg_temp.run_src(''src_d2'')', 'PASS_DOWN_BLOCKED_NOTIFICATION_KINDS');
    UPDATE public.system_settings SET value = jsonb_set(value, '{kinds}', (value -> 'kinds') - 'marketPassExpiring') WHERE key = 'member_notification_texts';
${J_DOWN_OK('src_d2', 'M2 down(끄기 흉내 뒤)')}
${J_DOWN_OK('src_d1', 'M1 down(light)')}
    v_log := v_log || pg_temp.yes('되돌린 뒤 바탕 지문(재정의 함수 5개)',
${Object.entries(BASE_MD5).map(([sig, md5]) => md5.length === 32 ? `      pg_temp.md5_of('${sig}') = '${md5}'` : `      left(pg_temp.md5_of('${sig}'), 8) = '${md5}'`).join('\n      AND\n')});
    v_log := v_log || pg_temp.yes('되돌린 뒤 표·설정 키·열 없음', to_regclass('public.market_pass_orders') IS NULL AND to_regclass('public.market_pass_products') IS NULL
      AND NOT EXISTS (SELECT 1 FROM public.system_settings s WHERE s.key IN ('market_pass_policy', 'market_pass_content'))
      AND NOT EXISTS (SELECT 1 FROM information_schema.columns c WHERE c.table_schema = 'public'
                       AND ((c.table_name = 'market_items' AND c.column_name = 'pass_excluded') OR (c.table_name = 'market_download_events' AND c.column_name = 'pass_grant_id'))));
    v_log := v_log || pg_temp.yes('충전 키: 되돌린 재개 점검·탈퇴 판정 = 바탕', public.payapp_sales_resume_blockers() = pg_temp.base_blockers()
      AND NOT EXISTS (SELECT 1 FROM unnest(ARRAY[v_m1, v_m2, v_m3]) u WHERE public.member_withdrawal_facts(u, true) IS DISTINCT FROM pg_temp.base_facts(u, true)));`)

// ── k: 권한 ──
const K1 = isolatedCase('k1', 'K1', `
    PERFORM pg_temp.actors();
    v_log := v_log || pg_temp.ok('직원 공개 켜기 → PASS_POLICY_OWNER_ONLY', pg_temp.save_pol(v_staff, '{"openToMembers": true}'), 'code', 'PASS_POLICY_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('refundDays 변경 → 대표도 PASS_POLICY_REFUND_DAYS_LOCKED', pg_temp.save_pol(v_owner, '{"refundDays": 8}'), 'code', 'PASS_POLICY_REFUND_DAYS_LOCKED');
    v_log := v_log || pg_temp.ok('직원 가격 상한 → PASS_POLICY_OWNER_ONLY', pg_temp.save_pol(v_staff, '{"maxPriceWon": 400000}'), 'code', 'PASS_POLICY_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('대표 상한 올림(확인 없음) → PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED', pg_temp.save_pol(v_owner, '{"maxPriceWon": 400000}'), 'code', 'PASS_POLICY_PROVIDER_LIMIT_UNCONFIRMED');
    v_log := v_log || pg_temp.ok('대표 상한 올림(확인) → 성공', pg_temp.save_pol(v_owner, '{"maxPriceWon": 400000}', true), 'ok', 'true');
    v_log := v_log || pg_temp.yes('상한 변경 작업 기록', EXISTS (SELECT 1 FROM public.admin_audit_log l WHERE l.action = 'market_pass_policy_update' AND l.created_at >= now()));
    v_log := v_log || pg_temp.ok('국어 판매 켜기', pg_temp.save_prod(v_owner, 'korean', '{"salesEnabled": true}'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('판매 중 가격보다 낮은 상한 → PASS_POLICY_MAX_BELOW_PRICE', pg_temp.save_pol(v_owner, '{"maxPriceWon": 200000}'), 'code', 'PASS_POLICY_MAX_BELOW_PRICE');
    v_log := v_log || pg_temp.ok('직원 메일 켜기 → PASS_POLICY_OWNER_ONLY', pg_temp.save_pol(v_staff, '{"emailEnabled": true}'), 'code', 'PASS_POLICY_OWNER_ONLY');
    v_x := (SELECT count(*) FROM public.admin_events e WHERE e.created_at >= now() AND e.required_permission = 'owner');
    v_log := v_log || pg_temp.ok('직원 하루 상한 변경 → 성공', pg_temp.save_pol(v_staff, '{"dailyDownloadLimit": 25}'), 'ok', 'true');
    v_log := v_log || pg_temp.ok('직원 변경 → 대표 관리자 알림 +1', pg_temp.n((SELECT count(*) FROM public.admin_events e WHERE e.created_at >= now() AND e.required_permission = 'owner') - v_x), 'n', '1');
    v_log := v_log || pg_temp.ok('직원 email.* 문구 → PASS_CONTENT_EMAIL_OWNER_ONLY', public.save_market_pass_content(v_staff, ((SELECT s.value FROM public.system_settings s
      WHERE s.key = 'market_pass_content') ->> 'version')::integer, '{"email": {"bodyText": "rh32"}}', NULL), 'code', 'PASS_CONTENT_EMAIL_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('직원 가격 변경 → 성공', pg_temp.save_prod(v_staff, 'korean', '{"price": 290000}'), 'ok', 'true');
    -- 새 과목 행(결정 C): 저장됨·판매 꺼짐, 판매 켜기 → PASS_PRODUCT_NO_ITEMS, 형식 밖 코드 → 거절
    r := public.save_market_pass_product(v_owner, NULL, NULL, '{"workspaceSubject": "math", "subjectLabel": "수학", "displayName": "rh32 수학 연간 회원권", "price": 300000, "durationDays": 365}', 'rh32', NULL);
    v_log := v_log || pg_temp.ok('새 과목 math 행 저장', r, 'ok', 'true');
    v_log := v_log || pg_temp.ok('새 과목 판매 꺼짐', (SELECT to_jsonb(p) FROM public.market_pass_products p WHERE p.workspace_subject = 'math'), 'sales_enabled', 'false');
    v_log := v_log || pg_temp.ok('새 과목 판매 켜기 → PASS_PRODUCT_NO_ITEMS', pg_temp.save_prod(v_owner, 'math', '{"salesEnabled": true}'), 'code', 'PASS_PRODUCT_NO_ITEMS');
    v_log := v_log || pg_temp.yes('형식 밖 과목 코드(Math·한 글자) → 거절', (public.save_market_pass_product(v_owner, NULL, NULL, '{"workspaceSubject": "Math", "subjectLabel": "수학", "displayName": "rh32", "price": 300000, "durationDays": 365}', 'rh32', NULL) ->> 'ok') = 'false'
      AND (public.save_market_pass_product(v_owner, NULL, NULL, '{"workspaceSubject": "m", "subjectLabel": "수학", "displayName": "rh32", "price": 300000, "durationDays": 365}', 'rh32', NULL) ->> 'ok') = 'false');`)
const K2 = isolatedCase('k2', 'K2', `
    PERFORM pg_temp.open_sales(30);
    -- 주문 수동 확인 제한
    o := pg_temp.order_(v_m1, 'K2A', '8101', true);
    v_log := v_log || pg_temp.ok('completed 주문 → PASS_REVIEW_NOT_PENDING', public.resolve_market_pass_order_review(v_staff, o, 'unpaid_confirmed', 'rh32', NULL, NULL, NULL, NULL, NULL), 'code', 'PASS_REVIEW_NOT_PENDING');
    o2 := pg_temp.order_(v_m2, 'K2B', '8102', false);
    v_log := v_log || pg_temp.ok('ready 주문 → PASS_REVIEW_NOT_PENDING', public.resolve_market_pass_order_review(v_staff, o2, 'cancel_handled', 'rh32', NULL, NULL, 'bank_transfer', 'not_cancelled', NULL), 'code', 'PASS_REVIEW_NOT_PENDING');
    PERFORM pg_temp.fb('8101', NULL, 9, 300000);
    PERFORM pg_temp.actors();
    PERFORM public.process_market_pass_cancellation(o);
    v_log := v_log || pg_temp.ok('기간 있는 외부 취소 주문 cancel_handled → 거절', public.resolve_market_pass_order_review(v_owner, o, 'cancel_handled', 'rh32', NULL, NULL, 'provider_admin_cancel', 'cancelled', NULL), 'ok', 'false');
    -- 대표만 함수: 직원 → 거절
    rid := pg_temp.req_of(o, 'manual_required');
    v_log := v_log || pg_temp.ok('직원 수동 완료 → 거절', public.complete_manual_market_pass_refund(v_staff, rid, 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('직원 격리 해제 → 거절', public.release_market_pass_hold(v_staff, pg_temp.grant_of(o), 'rh32', NULL), 'code', 'PASS_HOLD_RELEASE_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('직원 [취소 요청 확인] → 거절', public.confirm_market_pass_cancel_request(v_staff, o, 'rh32', NULL), 'code', 'PASS_CANCEL_CONFIRM_OWNER_ONLY');
    o3 := pg_temp.order_(v_m3, 'K2C', '8103', true);
    v_log := v_log || pg_temp.ok('직원 회수 → 거절', public.admin_revoke_market_pass(v_staff, pg_temp.grant_of(o3), 'rh32', NULL), 'code', 'PASS_REVOKE_OWNER_ONLY');
    rid2 := pg_temp.request(v_m3, pg_temp.grant_of(o3));
    v_log := v_log || pg_temp.ok('회원 요청은 관리자 권한과 무관(일반 시험 회원 성공)', pg_temp.req(rid2), 'status', 'requested');
    v_log := v_log || pg_temp.ok('직원 [회원권 환불] → 거절', public.admin_refund_market_pass(v_staff, rid2, NULL, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
    v_log := v_log || pg_temp.ok('직원 [거절] → 거절', public.reject_market_pass_refund_request(v_staff, rid2, 'rh32 사유입니다', NULL, true, true, NULL), 'code', 'PASS_REFUND_OWNER_ONLY');
    -- passes.view 만 가진 직원의 저장 → 거절, refunds.payment 만 → 회원권 함수 거절
    PERFORM pg_temp.staff(v_staff, ARRAY['passes.view']);
    v_log := v_log || pg_temp.ok('passes.view 만 → 설정 저장 거절', pg_temp.save_pol(v_staff, '{"dailyDownloadLimit": 20}'), 'code', 'PASS_POLICY_FORBIDDEN');
    PERFORM pg_temp.staff(v_staff, ARRAY['refunds.payment']);
    v_log := v_log || pg_temp.ok('refunds.payment 만 → 상품 저장 거절', pg_temp.save_prod(v_staff, 'korean', '{"price": 290000}'), 'code', 'PASS_PRODUCT_FORBIDDEN');
    v_log := v_log || pg_temp.ok('refunds.payment 만 → 수동 확인 거절', public.resolve_market_pass_order_review(v_staff, o2, 'unpaid_confirmed', 'rh32', NULL, NULL, NULL, NULL, NULL), 'code', 'PASS_REVIEW_FORBIDDEN');
    -- 대표 역할을 받은 두 번째 계정 → 모두 성공(Q33)
    PERFORM pg_temp.set_admin(v_staff, 'owner');
    v_log := v_log || pg_temp.ok('두 번째 대표 [회원권 환불] → 성공', public.admin_refund_market_pass(v_staff, rid2, 'rh32', NULL), 'status', 'processing');
    v_log := v_log || pg_temp.ok('두 번째 대표 수동 완료 → 성공', public.complete_manual_market_pass_refund(v_staff, rid, 'provider_admin_cancel', 300000, 'rh32', 'cancelled'), 'transitioned', 'true');
    -- 회원 함수 ACL: anon·authenticated 실행 불가(서비스 키 route 로만)
    v_log := v_log || pg_temp.yes('회원 함수(요청·철회·다운로드·상태) anon·authenticated 실행 불가', NOT EXISTS (
      SELECT 1 FROM unnest(ARRAY['public.request_market_pass_refund(uuid,uuid,uuid)', 'public.withdraw_market_pass_refund_request(uuid,uuid)',
                                 'public.reserve_market_pass_download(uuid,uuid,uuid,text,text)', 'public.get_market_pass_status(uuid)']) f,
                    unnest(ARRAY['anon', 'authenticated']) r
       WHERE has_function_privilege(r, f, 'EXECUTE')));`)

// ── 파일 조립 ──────────────────────────────────────────────────────────────────────────────────────────────────
const LIGHT_COPIES = () => copyBlock('m1', 'M1 light', copyOf('M1', { light: true })) + copyBlock('m2', 'M2 light', copyOf('M2', { light: true }))
  + copyBlock('m3', 'M3', copyOf('M3'))
const M4_LIGHT = () => copyBlock('m4', 'M4 light(profiles FK 없음)', copyOf('M4', { light: true }))
const M4_FULL = () => copyBlock('m4', 'M4 전체(profiles FK 포함)', copyOf('M4'))

// 생성기 검사: profiles 를 바꾸는 문장은 @test.com 조건이 있는 pg_temp 도우미 안에만
export function assertTestOnlyProfileWrites(authored, name) {
  const re = /UPDATE public\.profiles|DELETE FROM public\.profiles/g
  for (const match of authored.matchAll(re)) {
    const start = authored.lastIndexOf('CREATE FUNCTION pg_temp.', match.index)
    const end = authored.indexOf('$f$;', match.index)
    if (start < 0 || end < 0 || authored.lastIndexOf('$f$;', match.index) > start) {
      throw new Error(`${name}: profiles write outside a pg_temp helper`)
    }
    if (!authored.slice(start, end).includes("u.email LIKE '%@test.com'")) throw new Error(`${name}: profiles write without @test.com condition`)
  }
}

// 파일의 LOCK 문(사본 문자열 안 포함 — 실행 순서대로). 파일 머리 LOCK + $rh_src_…$ 안의 LOCK
export function lockStatements(content) {
  return [...content.matchAll(/^LOCK TABLE ([\s\S]+?) IN ([A-Z ]+) MODE;$/gm)].map((m) => `${m[1]} ${m[2]}`)
}
// 리허설이 직접 쓴 부분(사본 문자열을 뺀 나머지)
export function authoredOf(sql) {
  return sql.replace(/\$rh_src_([a-z0-9_]+)\$[\s\S]*?\$rh_src_\1\$/g, '')
}

function assemble(name, { lockFirst = false, copies, fixture = true, sources = {}, cases, before = '' }) {
  const head = preludeHead(name, { lockFirst }) + PRELUDE_HELPERS + SETUP
  const content = head + copies + sourceBlock(sources) + (fixture ? FIXTURE : '') + before + cases + LEFTOVER + finishBlock(name)
  assertTestOnlyProfileWrites(authoredOf(content), name)
  return content
}


export function buildRehearsalFiles() {
  const files = {}
  files['a_apply.sql'] = assemble('a_apply.sql', {
    copies: copyBlock('m1', 'M1 전체(정책 포함)', copyOf('M1')) + copyBlock('m2', 'M2', copyOf('M2')) + copyBlock('m3', 'M3', copyOf('M3')) + M4_LIGHT(),
    sources: { src_d1_policy: policyDropSection() }, fixture: false, before: NEW_FUNCTIONS_CTX(), cases: A1() + A2 + AZ,
  })
  files['b_order.sql'] = assemble('b_order.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: B1 + B2 + B3 + B4 + B5 + B6 + B7 + B8 + B9 })
  files['c_chain.sql'] = assemble('c_chain.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: C1 + C2 + C3 })
  files['d_download.sql'] = assemble('d_download.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: D1 + D2 + D3 })
  files['e_refund.sql'] = assemble('e_refund.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: E1 + E2 + E3 + E4 + E5 + E6 })
  files['f_cancel.sql'] = assemble('f_cancel.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: F1 + F2 + F3 + F4 + F5 + F6 + F7 })
  files['g_health.sql'] = assemble('g_health.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: G0 + G1 + G2 + G3 + G4 })
  files['h_withdrawal_reports.sql'] = assemble('h_withdrawal_reports.sql', { copies: LIGHT_COPIES() + M4_FULL(), cases: H1 + H2 + H3 + H4 })
  files['i_reminders.sql'] = assemble('i_reminders.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: I1 + I2 })
  files['j_down.sql'] = assemble('j_down.sql', {
    lockFirst: true, copies: LIGHT_COPIES() + M4_FULL(),
    sources: { src_d4: copyOf('D4'), src_d3: copyOf('D3'), src_d2: copyOf('D2'), src_d1: copyOf('D1', { light: true }) },
    cases: J1 + J2 + J3 + J4,
  })
  files['k_permissions.sql'] = assemble('k_permissions.sql', { copies: LIGHT_COPIES() + M4_LIGHT(), cases: K1 + K2 })

  for (const [name, content] of Object.entries(files)) {
    if (/^\s*COMMIT\s*;/m.test(content)) throw new Error(`${name} contains a COMMIT statement`)
    if (!content.trimEnd().endsWith('$rh_finish$;\nROLLBACK;')) throw new Error(`${name} must end with the result RAISE block and ROLLBACK`)
    if (countOf(content, 'SET LOCAL transaction_timeout') !== 1) throw new Error(`${name}: SET LOCAL transaction_timeout must appear once`)
    const locks = lockStatements(content)
    if (JSON.stringify(locks) !== JSON.stringify(LOCK_ORDER[name])) throw new Error(`${name}: LOCK order ${JSON.stringify(locks)}`)
    if (name !== 'a_apply.sql' && /CREATE POLICY|LOCK TABLE public\.system_settings/.test(content)) throw new Error(`${name}: light copy still touches system_settings policies`)
    // 첫 임시 표 뒤의 모든 최상위 DO 블록은 guard 로 시작한다
    for (const m of content.matchAll(/^DO \$(rh_[a-z0-9_]+)\$\n([\s\S]*?)^\$\1\$;$/gm)) {
      if (!m[2].includes('PERFORM pg_temp.guard();')) throw new Error(`${name}: DO $${m[1]}$ without guard`)
    }
  }
  return files
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const files = buildRehearsalFiles()
  const check = process.argv.includes('--check')
  let stale = 0
  for (const [name, content] of Object.entries(files)) {
    const path = join(HERE, name)
    if (check) {
      let current = ''
      try { current = readFileSync(path, 'utf8') } catch { /* 없음 */ }
      if (current !== content) { stale += 1; console.error(`stale: ${name}`) }
    } else {
      writeFileSync(path, content)
      console.log(`wrote ${name} (${content.split('\n').length} lines)`)
    }
  }
  if (stale) process.exit(1)
}
