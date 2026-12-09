import 'server-only'

import { marketPassAdminCodeMessage, marketPassAdminCodeStatus, MARKET_PASS_ADMIN_GENERAL_ERROR } from '@/lib/market-pass-admin-actions'
import type { MarketPassRefundOutcome } from '@/lib/market-pass-refund-processor'
import { marketPassDb, notifyMarketPassRefundCompleted } from '@/lib/market-pass-server'
import { notificationFailed } from '@/lib/member-notifications-server'

// 32번 묶음(연간 회원권) 7-2·11-5: 대표 돈 처리·주문 수동 확인·기간 조정 route 의 서버 쪽. DB(M2) 적용 뒤에만 운영에 나간다.
// 관리자 행위자 판정(대표·passes.manage)은 DB 함수가 market_pass_actor_allowed 로 다시 본다 — route 가드는 앞단.
// 페이앱 취소와 환불 확정(finalize)·성공 기록(record)·실패 기록(fail)은 여기서 부르지 않는다(처리기 market-pass-refund-processor.ts 만 — ㉙).
export type MarketPassAdminRpc =
  | 'reject_market_pass_refund_request'
  | 'complete_manual_market_pass_refund'
  | 'resolve_market_pass_order_review'
  | 'close_withdrawn_member_market_pass_order'
  | 'confirm_market_pass_cancel_request'
  | 'admin_revoke_market_pass'
  | 'release_market_pass_hold'

export class MarketPassAdminError extends Error {
  constructor(public readonly status: number, message: string, public readonly code: string) {
    super(message)
  }
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

// DB 가 RAISE 한 이름(예: PASS_REFUND_GRANT_STATE_CHANGED)을 꺼낸다. 없으면 null.
export function marketPassRaisedCode(message: string | null | undefined): string | null {
  return message?.match(/\b(PASS_[A-Z0-9_]+)\b/)?.[1] ?? null
}

export async function callMarketPassAdminRpc(fn: MarketPassAdminRpc, params: Record<string, unknown>): Promise<Record<string, unknown>> {
  const { data, error } = await marketPassDb().rpc(fn, params)
  if (error) {
    const raised = marketPassRaisedCode(error.message)
    if (raised) throw new MarketPassAdminError(409, marketPassAdminCodeMessage(raised), raised)
    console.error('[market-pass-admin] 함수 실패', { fn, code: error.code ?? null })
    throw new MarketPassAdminError(500, MARKET_PASS_ADMIN_GENERAL_ERROR, 'PASS_ADMIN_FAILED')
  }
  if (!isPlainObject(data)) {
    console.error('[market-pass-admin] 함수 응답 모양이 다름', { fn })
    throw new MarketPassAdminError(500, MARKET_PASS_ADMIN_GENERAL_ERROR, 'PASS_ADMIN_BAD_RESPONSE')
  }
  return data
}

// {ok:false, code} 반환 → 응답. ok 면 null.
export function marketPassAdminRejection(result: Record<string, unknown>): { status: number; body: Record<string, unknown> } | null {
  if (result.ok === true) return null
  const code = typeof result.code === 'string' ? result.code : null
  return { status: marketPassAdminCodeStatus(code), body: { error: marketPassAdminCodeMessage(code), code } }
}

// route 의 catch: 알려진 거절은 그 상태·문구, 나머지는 500 일반 안내.
export function marketPassAdminFailure(error: unknown, where: string): { status: number; body: { error: string; code: string } } {
  if (error instanceof MarketPassAdminError) return { status: error.status, body: { error: error.message, code: error.code } }
  console.error(`[market-pass-admin] ${where} 실패`, error instanceof Error ? error.message : error)
  return { status: 500, body: { error: MARKET_PASS_ADMIN_GENERAL_ERROR, code: 'PASS_ADMIN_FAILED' } }
}

// 환불 완료 회원 알림(처음 완료일 때 한 번 — 계획 5-3 끝). 회원 id·과목을 돌려받지 못하면 알림만 못 보낸 것으로 본다.
export async function notifyMarketPassRefundCompletedOnce(input: { userId: string | null; subjectLabel: string | null; amount: number | null }): Promise<boolean> {
  if (!input.userId || !input.subjectLabel || input.amount === null) return true
  return notificationFailed(await notifyMarketPassRefundCompleted({ userId: input.userId, subjectLabel: input.subjectLabel, amount: input.amount }))
}

const REPLAY_STATUS_MESSAGES: Record<string, string> = {
  withdrawn: '회원이 요청을 취소했어요.',
  rejected: '거절된 요청이에요.',
  completed: '이미 환불이 끝난 요청이에요.',
}

// 처리기 결과 → route 응답([회원권 환불]·[재처리] 공용). 처음 완료(transitioned)일 때만 환불 완료 알림을 보낸다.
export async function marketPassRefundResponse(outcome: MarketPassRefundOutcome): Promise<{ status: number; body: Record<string, unknown> }> {
  switch (outcome.outcome) {
    case 'rejected':
      return {
        status: marketPassAdminCodeStatus(outcome.code),
        body: { error: marketPassAdminCodeMessage(outcome.code), code: outcome.code, eligible: outcome.eligible ?? null, deadline: outcome.deadline ?? null, downloadCount: outcome.downloadCount ?? null },
      }
    case 'replay':
      return {
        status: 200,
        body: { success: true, replay: true, status: outcome.status, message: REPLAY_STATUS_MESSAGES[outcome.status] ?? '이미 처리를 시작한 요청이라 페이앱에 다시 보내지 않았어요. 지금 상태를 확인해 주세요.' },
      }
    case 'manual_required':
      return {
        status: 200,
        body: { success: true, status: 'manual_required', message: '통보 없이 관리자 결제 확인한 주문이라 페이앱 자동 취소를 보내지 않았어요. 콘솔에서 대조한 뒤 [수동 완료]로 닫아 주세요.' },
      }
    case 'completed': {
      if (outcome.doubleRefundSuspected) {
        return { status: 409, body: { error: '이미 수동으로 환불을 끝낸 결제에 페이앱 취소가 성공했어요(이중 환불 의심). 회원에게 두 번 돌려줬는지 확인해 주세요.', code: 'PAYAPP_DOUBLE_REFUND_SUSPECTED' } }
      }
      const failed = outcome.transitioned ? await notifyMarketPassRefundCompletedOnce(outcome) : false
      return {
        status: 200,
        body: { success: true, status: 'completed', message: outcome.transitioned ? '페이앱 취소와 회원권 환불이 끝났어요.' : '이미 환불이 끝난 요청이에요.', notificationFailed: failed },
      }
    }
    case 'cancel_failed': {
      const next = outcome.status === 'cancel_feedback_pending'
        ? '이미 페이앱에서 취소된 기록이 있어 취소 통보 처리로 확정돼요. 계좌로 따로 돌려주지 마세요.'
        : outcome.status === 'retryable_failed'
          ? '결과를 알 수 없어 재처리 대기로 두었어요. 콘솔에서 취소 여부를 확인한 뒤 [재처리]하세요.'
          : outcome.status === 'manual_required'
            ? '수동 확인으로 보냈어요. 콘솔에서 취소 여부를 확인한 뒤 [수동 완료]로 닫아 주세요.'
            : '작업 상태를 기록하지 못했어요. 새로고침해 지금 상태를 확인해 주세요.'
      return { status: 502, body: { error: `페이앱 취소가 되지 않았어요: ${outcome.message}. ${next}`, code: outcome.code, status: outcome.status } }
    }
    case 'record_failed':
      return {
        status: 502,
        body: { error: '페이앱 취소는 성공했지만 결과를 기록하지 못했어요. 10분 뒤 재처리 대기로 바뀌거나 취소 통보로 확정돼요 — 계좌로 따로 돌려주지 마세요.', code: 'PASS_REFUND_RECORD_FAILED' },
      }
    case 'finalize_failed':
      return {
        status: 502,
        body: { error: '페이앱 취소는 성공했고 환불 확정만 남았어요. 잠시 뒤 [재처리]로 확정만 다시 하세요. 계속 실패하면 [수동 완료]에서 ‘취소됨 + 콘솔 취소’로 닫아 주세요.', code: outcome.code, status: outcome.status },
      }
  }
}
