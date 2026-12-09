import 'server-only'

import { cache } from 'react'
import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/bypass'
import {
  MARKET_PASS_POLICY_SETTING_KEY,
  parseMarketPassPolicy,
  type MarketPassCatalog,
  type MarketPassPolicy,
  type MarketPassStatus,
} from '@/lib/market-pass'
import { MARKET_PASS_CONTENT_SETTING_KEY, parseMarketPassContent, type MarketPassContent } from '@/lib/market-pass-content'
import { sendMemberNotification, type MemberNotificationSendResult } from '@/lib/member-notifications-server'

// 32번 묶음(연간 회원권) 코드 2차: 서버에서 서비스 키로 읽는 회원권 값과 공용 알림. DB(M2·M3) 적용 뒤에만 운영에 나간다.
// 새 함수·표 타입은 src/types/supabase.ts 를 다시 만들기 전이라(DB 가 운영에 아직 없음) 타입 없는 클라이언트 경계로 부르고
// 결과는 src/lib/market-pass.ts 의 손 타입으로 좁힌다(30번 쿠폰 관례). 쓰기는 DB 함수로만 한다.
export function marketPassDb(): SupabaseClient {
  return createAdminClient() as unknown as SupabaseClient
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

async function readSettingValue(key: string): Promise<unknown> {
  const { data, error } = await marketPassDb().from('system_settings').select('value').eq('key', key).maybeSingle()
  if (error) throw new Error(`${key} 읽기 실패: ${error.code ?? error.message}`)
  return (data as { value?: unknown } | null)?.value ?? null
}

// 회원 문구. 키가 없거나(DB 적용 전)·읽지 못하면 null — 화면은 글 없이 그린다(코드 기본 문구 없음).
export async function readMarketPassContent(): Promise<MarketPassContent | null> {
  try {
    return parseMarketPassContent(await readSettingValue(MARKET_PASS_CONTENT_SETTING_KEY))
  } catch (error) {
    console.error('[market-pass] 회원 문구 조회 실패', error instanceof Error ? error.message : error)
    return null
  }
}

// 설정(정책). 키가 없거나 검사에 어긋나거나 읽지 못하면 null. version 은 저장할 때 판 번호(save_market_pass_policy 의 기대 판).
export async function readMarketPassPolicy(): Promise<{ value: MarketPassPolicy; version: number } | null> {
  try {
    const value = parseMarketPassPolicy(await readSettingValue(MARKET_PASS_POLICY_SETTING_KEY))
    if (!value) {
      console.error('[market-pass] 설정 값이 없거나 형식이 맞지 않습니다.')
      return null
    }
    return { value, version: value.version }
  } catch (error) {
    console.error('[market-pass] 설정 조회 실패', error instanceof Error ? error.message : error)
    return null
  }
}

// 공개 상품 목록(비로그인 /passes). 실패하면 예외 — 부르는 화면이 잡는다.
export async function getMarketPassCatalog(): Promise<MarketPassCatalog> {
  const { data, error } = await marketPassDb().rpc('get_market_pass_catalog')
  if (error) throw new Error(`회원권 상품 목록 조회 실패: ${error.code ?? error.message}`)
  if (!isPlainObject(data) || !isPlainObject(data.policy) || !Array.isArray(data.products)) {
    throw new Error('회원권 상품 목록 응답 모양이 다름')
  }
  return data as unknown as MarketPassCatalog
}

// 본인 회원권 상태. 회원 id 는 부르는 서버가 세션에서 넣는다(요청 값으로 받지 않는다). 실패하면 예외.
export async function getMarketPassStatus(userId: string): Promise<MarketPassStatus> {
  const { data, error } = await marketPassDb().rpc('get_market_pass_status', { p_user_id: userId })
  if (error) throw new Error(`회원권 상태 조회 실패: ${error.code ?? error.message}`)
  if (!isPlainObject(data) || data.ok !== true || !Array.isArray(data.subjects)) {
    throw new Error('회원권 상태 응답 모양이 다름')
  }
  return data as unknown as MarketPassStatus
}

// 같은 요청 안에서 마이페이지 레이아웃(메뉴 숨김 판정)과 화면이 상태를 한 번만 읽게 한다.
export const getMarketPassStatusForRequest = cache((userId: string) => getMarketPassStatus(userId))

// 환불 완료 회원 알림(통보·대사 처리기와 대표 수동 완료가 같이 쓴다 — 계획 9-1). 알림은 부가 동작이라 예외를 던지지 않는다.
export async function notifyMarketPassRefundCompleted(input: { userId: string; subjectLabel: string; amount: number }): Promise<MemberNotificationSendResult> {
  return sendMemberNotification({
    kind: 'marketPassRefundCompleted',
    userId: input.userId,
    values: { '{과목}': input.subjectLabel, '{금액}': input.amount },
  })
}
