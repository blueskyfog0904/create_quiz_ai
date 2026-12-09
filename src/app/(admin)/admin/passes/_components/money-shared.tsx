'use client'

import type * as React from 'react'
import { toast } from 'sonner'
import { MARKET_PASS_ADMIN_GENERAL_ERROR } from '@/lib/market-pass-admin-actions'
import type { MarketPassAdminProduct } from '@/lib/market-pass'

// 32번 7-2·11-5 돈 처리 구역의 공용 도우미(요청 보내기·결과 알림·구역 틀·과목 이름).
export interface MoneyActionResult {
  ok: boolean
  status: number
  data: Record<string, unknown> | null
}

export async function postMoneyAction(path: string, body: Record<string, unknown> = {}): Promise<MoneyActionResult> {
  try {
    const response = await fetch(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
    const data = (await response.json().catch(() => null)) as Record<string, unknown> | null
    return { ok: response.ok && data?.success === true, status: response.status, data }
  } catch {
    return { ok: false, status: 0, data: null }
  }
}

export function moneyErrorText(result: MoneyActionResult): string {
  return typeof result.data?.error === 'string' ? result.data.error : MARKET_PASS_ADMIN_GENERAL_ERROR
}

// 성공이면 안내(+회원 알림 실패 경고), 실패면 오류. 성공 여부를 돌려준다.
export function reportMoneyResult(result: MoneyActionResult, successText: string): boolean {
  if (!result.ok) {
    toast.error(moneyErrorText(result))
    return false
  }
  toast.success(typeof result.data?.message === 'string' ? result.data.message : successText)
  if (result.data?.notificationFailed === true) toast.warning('회원 알림을 보내지 못했어요. 처리는 끝났어요.')
  return true
}

export function subjectLabelOf(products: MarketPassAdminProduct[], workspaceSubject: string): string {
  return products.find((product) => product.workspaceSubject === workspaceSubject)?.subjectLabel ?? workspaceSubject
}

// 요청 뒤 지난 시간(달력 기준 표시만 — 영업일 계산은 하지 않는다, 11-5).
export function elapsedSince(iso: string | null): string {
  if (!iso) return '-'
  const minutes = Math.max(0, Math.floor((Date.now() - new Date(iso).getTime()) / 60_000))
  const days = Math.floor(minutes / 1440)
  const hours = Math.floor((minutes % 1440) / 60)
  if (days > 0) return `${days}일 ${hours}시간 전`
  if (hours > 0) return `${hours}시간 전`
  return `${minutes}분 전`
}

export function MoneySection({ title, description, children }: { title: string; description?: React.ReactNode; children: React.ReactNode }) {
  return (
    <section className="space-y-3">
      <div>
        <h2 className="text-base font-semibold text-[var(--studio-text)]">{title}</h2>
        {description ? <p className="mt-1 text-sm text-[var(--studio-muted)]">{description}</p> : null}
      </div>
      {children}
    </section>
  )
}
