import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

// 2026-12-07 대표 결정: 가입은 카카오만. 가입 주소를 직접 불러도 이메일·전화·익명 계정이 생기지 않게 Auth 'Before User Created' 훅 함수로 막는다.
const MIGRATION = readFileSync(new URL('../supabase/migrations/20270101110000_block_email_signup_hook.sql', import.meta.url), 'utf8')
const ROLLBACK = readFileSync(new URL('../supabase/rollback/20270101110000_block_email_signup_hook_down.sql', import.meta.url), 'utf8')

test('가입 훅: 카카오(익명 아님)만 통과, 나머지는 모두 거절', () => {
  assert.match(MIGRATION, /CREATE FUNCTION public\.hook_before_user_created\(event jsonb\)\s+RETURNS jsonb/)
  assert.match(MIGRATION, /SET search_path TO ''/)
  const body = MIGRATION.slice(MIGRATION.indexOf('AS $fn_hook_before_user_created$'), MIGRATION.lastIndexOf('$fn_hook_before_user_created$;'))
  // 허용 목록 방식: 첫 판정이 '카카오가 아니거나 익명이면 거절'이고, 통과({})는 그 뒤 한 곳뿐이다.
  assert.match(body, /IF COALESCE\(lower\(v_provider\), ''\) <> 'kakao'\s+OR event #> '\{user,is_anonymous\}' = 'true'::jsonb THEN\s+RETURN jsonb_build_object\('error'/)
  assert.equal(body.match(/RETURN '\{\}'::jsonb/g)?.length, 1)
  assert.ok(body.indexOf("RETURN '{}'::jsonb") > body.indexOf("<> 'kakao'"))
  assert.match(body, /'http_code', 403/)
  // 예외를 던지면 카카오 가입까지 실패하므로 본문에 RAISE·형 변환을 두지 않는다(VERIFY 블록 제외).
  assert.doesNotMatch(body, /RAISE|::boolean|::text/)
  // VERIFY 가 카카오 통과와 다른 로그인·익명·빈 입력 거절을 직접 확인한다.
  for (const marker of ['"provider":"kakao"', '"provider":"google"', '"provider":"web3"', '"provider":"email"', '"provider":"phone"', 'v_kakao_anon', 'hook_before_user_created(NULL)', "'{}'::jsonb) #>>"]) {
    assert.ok(MIGRATION.includes(marker), marker)
  }
  assert.match(MIGRATION, /VERIFY: kakao must pass/)
  assert.match(MIGRATION, /VERIFY: everything except kakao must be rejected/)
})

test('가입 훅: Auth 만 부를 수 있다', () => {
  assert.match(MIGRATION, /REVOKE ALL ON FUNCTION public\.hook_before_user_created\(jsonb\) FROM PUBLIC, anon, authenticated, service_role;/)
  assert.match(MIGRATION, /GRANT EXECUTE ON FUNCTION public\.hook_before_user_created\(jsonb\) TO supabase_auth_admin;/)
})

test('가입 훅 되돌리기: 대시보드에서 훅을 먼저 끄라고 적혀 있고 함수만 지운다', () => {
  assert.match(ROLLBACK, /먼저 대시보드/)
  assert.match(ROLLBACK, /DROP FUNCTION public\.hook_before_user_created\(jsonb\);/)
})
