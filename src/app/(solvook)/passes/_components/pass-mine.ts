import type { MarketPassStatusGrant, MarketPassStatusSubject } from '@/lib/market-pass'

// 32번 묶음 10-2: 회원권 화면의 '내 상태'(과목별). 순수 함수 — 시각은 DB 가 돌려준 now 기준.
// 이어 붙이기 대상(살아 있는 기간)은 active·refund_pending·held(계획 3-3).
const LIVE_STATUSES: ReadonlySet<MarketPassStatusGrant['status']> = new Set(['active', 'refund_pending', 'held'])

export interface PassMine {
  // 지금 이용 중이면 이어진 마지막 끝(빈틈 없이 이어진 active 기간)
  activeEndsAt: string | null
  // 지금 기간 뒤에 따로 시작하는 다음 기간(이미 결제한 active 미래 기간)
  nextStartsAt: string | null
  // 앞 기간이 확인 중·환불 요청 처리 중이라 다음 기간이 예정일을 기다림(myStatusNextWaiting)
  waiting: boolean
  // 지금을 덮는 기간이 환불 요청 처리 중·확인 중뿐이면 그 상태(이름표 common.statusLabels.<상태>)
  heldStatus: 'refund_pending' | 'held' | null
  // 새로 사면 이어 붙는 시작 시각 = 살아 있는 기간의 가장 늦은 끝(extendNotice 의 {만료일})
  extendFrom: string | null
}

const at = (value: string) => Date.parse(value)

export function buildPassMine(subject: MarketPassStatusSubject, nowIso: string): PassMine | null {
  const now = at(nowIso)
  const live = subject.grants.filter((grant) => LIVE_STATUSES.has(grant.status) && at(grant.endsAt) > now)
  if (live.length === 0) return null

  const activeEndsAt = subject.hasActivePass ? subject.chainEndsAt ?? subject.current?.endsAt ?? null : null
  const next = live
    .filter((grant) => grant.status === 'active' && at(grant.startsAt) > now)
    .sort((a, b) => at(a.startsAt) - at(b.startsAt))
    .find((grant) => !activeEndsAt || at(grant.startsAt) >= at(activeEndsAt)) ?? null
  const covering = live.find((grant) => grant.status !== 'active' && at(grant.startsAt) <= now)
  const heldStatus = !subject.hasActivePass && covering ? (covering.status as 'refund_pending' | 'held') : null
  const extendFrom = live.reduce<string | null>((latest, grant) => (!latest || at(grant.endsAt) > at(latest) ? grant.endsAt : latest), null)

  return {
    activeEndsAt,
    nextStartsAt: next?.startsAt ?? null,
    waiting: Boolean(heldStatus && next),
    heldStatus,
    extendFrom,
  }
}
