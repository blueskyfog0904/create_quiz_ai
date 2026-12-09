import 'server-only'

import { cancelPayAppPayment, PayAppError } from '@/lib/payapp-server'
import { marketPassDb } from '@/lib/market-pass-server'

// 32번 묶음(연간 회원권) 7-2: 회원권 환불 처리기(대표 [회원권 환불]·[재처리]). point-charge-refund-processor.ts 의 순서를 본뜬다
// (공통 부분을 억지로 합치지 않는다 — 충전 경로 회귀 방지):
//   ① DB 판정·작업 잡기(admin_refund_market_pass / retry_market_pass_refund)
//   ② 페이앱 전취소(cancelPayAppPayment) — replay:true 면 부르지 않는다, finalize_only 면 건너뛴다
//   ③ 성공 기록(record_market_pass_refund_provider_cancel — 별도 짧은 거래)
//   ④ 확정(finalize_market_pass_refund) / 실패 기록(fail_market_pass_refund)
// ③ 호출이 실패하면 fail 을 부르지 않는다(페이앱은 취소됐는데 실패로 적히면 계좌 이중 환불 위험 — R19). 작업은 processing 에 남아
// 10분 requeue·취소 통보가 닫는다. finalize·record·fail 을 부르는 앱 코드는 이 파일 하나뿐이다(계약 시험 ㉙). 대사는 재취소하지 않는다.

export type MarketPassRefundStart =
  | { kind: 'process'; requestId: string; actorId: string; note: string | null; requestMeta: Record<string, unknown> }
  | { kind: 'retry'; requestId: string; actorId: string }

export type MarketPassRefundOutcome =
  // DB 가 처리 전에 거절(판정 거짓·권한·상태) — 돈·기간 변화 없음
  | { outcome: 'rejected'; code: string; eligible?: boolean; deadline?: string | null; downloadCount?: number | null }
  // 요청이 이미 requested 가 아님(두 대표 동시 처리·새로고침·회원 취소·거절) — 페이앱을 부르지 않았다
  | { outcome: 'replay'; status: string }
  // 통보 없이 관리자 결제 확인한 주문 — 자동 취소 없이 수동 확인으로 보냄
  | { outcome: 'manual_required' }
  | { outcome: 'completed'; transitioned: boolean; doubleRefundSuspected: boolean; userId: string | null; subjectLabel: string | null; amount: number | null }
  // 페이앱 취소 실패. status 는 실패 기록 뒤 작업 상태(null = 기록하지 못함)
  | { outcome: 'cancel_failed'; code: string; message: string; status: string | null }
  // 페이앱은 취소됐는데 성공 기록을 남기지 못함 — 작업은 processing 그대로
  | { outcome: 'record_failed' }
  // 성공 기록 뒤 확정 실패 — fail 이 retryable_failed(PASS_REFUND_FINALIZE_PENDING)로 둔다
  | { outcome: 'finalize_failed'; code: string; status: string | null }

export class MarketPassRefundRpcError extends Error {
  constructor(readonly fn: string, readonly code: string) {
    super(`${fn} 실패: ${code}`)
    this.name = 'MarketPassRefundRpcError'
  }
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
const text = (value: unknown): string | null => (typeof value === 'string' && value ? value : null)
const numberOrNull = (value: unknown): number | null => (typeof value === 'number' && Number.isFinite(value) ? value : null)

async function rpc(fn: string, params: Record<string, unknown>): Promise<Record<string, unknown>> {
  const { data, error } = await marketPassDb().rpc(fn, params)
  if (error) throw new MarketPassRefundRpcError(fn, error.message?.match(/\b(PASS_[A-Z0-9_]+)\b/)?.[1] ?? error.code ?? 'DB_ERROR')
  if (!isPlainObject(data)) throw new MarketPassRefundRpcError(fn, 'PASS_BAD_RESPONSE')
  return data
}

// 페이앱 취소 오류 → 실패 기록 값. 확정 거절(state=0: 정산 뒤·기간 경과·이미 취소 등)만 재시도 불가(fail 이 표식·통보를 다시 본 뒤 수동 확인).
// 설정·입력 오류는 취소를 보내지 않은 것이고, 시간 초과·네트워크는 결과를 모르는 것이라 재처리 대기(자동으로 다시 보내지 않음).
function describeCancelError(error: unknown): { code: string; message: string; retryable: boolean } {
  if (error instanceof PayAppError) {
    const provider = [error.providerErrorCode, error.providerMessage].filter(Boolean).join(': ')
    return { code: error.code, message: provider ? `${error.message} (${provider})` : error.message, retryable: error.code !== 'PAYAPP_REQUEST_REJECTED' }
  }
  return { code: 'PASS_REFUND_PROCESSING_FAILED', message: '환불 처리 결과를 확인해야 합니다.', retryable: true }
}

// 실패 기록. 작업이 processing 이 아니면 DB 가 바꾸지 않고 지금 상태를 돌려준다. 기록 자체가 실패하면 null.
async function recordFailure(requestId: string, code: string, retryable: boolean): Promise<string | null> {
  try {
    const failed = await rpc('fail_market_pass_refund', { p_request_id: requestId, p_code: code, p_retryable: retryable })
    return text(failed.status)
  } catch (error) {
    console.error('[MarketPassRefund] 실패 기록 실패', { requestId, code: error instanceof MarketPassRefundRpcError ? error.code : 'UNKNOWN' })
    return null
  }
}

function completedFrom(result: Record<string, unknown>): MarketPassRefundOutcome {
  return {
    outcome: 'completed',
    transitioned: result.transitioned === true,
    doubleRefundSuspected: result.double_refund_suspected === true,
    userId: text(result.user_id),
    subjectLabel: text(result.subject_label),
    amount: numberOrNull(result.amount),
  }
}

// 그사이 통보·대사가 같은 환불을 끝냈으면(실패 기록이 completed 를 돌려줌) 성공으로 본다 — 알림은 그쪽이 보냈다.
const alreadyCompleted: Extract<MarketPassRefundOutcome, { outcome: 'completed' }> = {
  outcome: 'completed', transitioned: false, doubleRefundSuspected: false, userId: null, subjectLabel: null, amount: null,
}

async function finalize(requestId: string, cancelKey: string | null, cancelledAt: string | null): Promise<MarketPassRefundOutcome> {
  try {
    return completedFrom(await rpc('finalize_market_pass_refund', {
      p_request_id: requestId,
      p_cancel_key: cancelKey,
      p_cancelled_at: cancelledAt,
      p_via: 'processor',
    }))
  } catch (error) {
    const code = error instanceof MarketPassRefundRpcError ? error.code : 'PASS_REFUND_FINALIZE_FAILED'
    const status = await recordFailure(requestId, code, true)
    if (status === 'completed') return alreadyCompleted
    return { outcome: 'finalize_failed', code, status }
  }
}

export async function processMarketPassRefund(input: MarketPassRefundStart): Promise<MarketPassRefundOutcome> {
  const { requestId } = input

  // ① DB 판정·작업 잡기. 이 호출의 DB 오류는 그대로 던진다(거래가 되돌아가 아무것도 바뀌지 않았다).
  const started = input.kind === 'process'
    ? await rpc('admin_refund_market_pass', {
        p_actor: input.actorId,
        p_request_id: requestId,
        p_note: input.note,
        p_request_meta: input.requestMeta,
      })
    : await rpc('retry_market_pass_refund', { p_actor: input.actorId, p_request_id: requestId })

  if (started.ok !== true) {
    return {
      outcome: 'rejected',
      code: text(started.code) ?? 'PASS_REFUND_FAILED',
      eligible: typeof started.eligible === 'boolean' ? started.eligible : undefined,
      deadline: text(started.deadline),
      downloadCount: numberOrNull(started.downloadCount),
    }
  }
  if (started.replay === true) return { outcome: 'replay', status: text(started.status) ?? 'unknown' }

  // 재처리: 취소 성공 기록이 이미 있으면 페이앱에 다시 보내지 않고 확정만(재취소 → '이미 취소' 거절 → 계좌 이중 환불을 막음)
  if (started.finalize_only === true) return finalize(requestId, text(started.cancel_key), text(started.cancelled_at))

  if (started.status === 'manual_required') return { outcome: 'manual_required' }

  // ② 페이앱 전취소. 원 결제 번호가 없으면 보내지 않고 수동 확인으로(충전 처리기 invalidRefundSnapshot 과 같음).
  const mulNo = text(started.mul_no)
  if (!mulNo) {
    const code = 'PASS_REFUND_SNAPSHOT_INVALID'
    const status = await recordFailure(requestId, code, false)
    if (status === 'completed') return alreadyCompleted
    return { outcome: 'cancel_failed', code, message: '환불할 원 결제 정보를 확인할 수 없습니다', status }
  }
  try {
    await cancelPayAppPayment({ mulNo, memo: `회원권 환불 요청 ${requestId}` })
  } catch (error) {
    const failure = describeCancelError(error)
    const status = await recordFailure(requestId, failure.code, failure.retryable)
    if (status === 'completed') return alreadyCompleted
    return { outcome: 'cancel_failed', code: failure.code, message: failure.message, status }
  }

  // ③ 성공 기록(별도 짧은 거래). 실패하면 fail 을 부르지 않는다.
  const cancelKey = `payapp-cancel:${mulNo}`
  const cancelledAt = new Date().toISOString()
  let recorded: Record<string, unknown>
  try {
    recorded = await rpc('record_market_pass_refund_provider_cancel', { p_request_id: requestId, p_cancel_key: cancelKey, p_cancelled_at: cancelledAt })
  } catch (error) {
    console.error('[MarketPassRefund] 페이앱 취소 성공 기록 실패 — 작업을 processing 에 둔다', {
      requestId,
      code: error instanceof MarketPassRefundRpcError ? error.code : 'UNKNOWN',
    })
    return { outcome: 'record_failed' }
  }
  // 그사이 대표가 수동 완료로 닫은 작업: 기록하지 않았고(계좌·취소 요청이었으면 DB 가 이중 환불 의심 경보) 확정할 것이 없다
  if (recorded.status === 'completed') {
    return { ...alreadyCompleted, doubleRefundSuspected: recorded.double_refund_suspected === true }
  }

  // ④ 확정
  return finalize(requestId, cancelKey, cancelledAt)
}
