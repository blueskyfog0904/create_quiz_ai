'use client'

import { useEffect, useState } from 'react'
import Link from 'next/link'
import { CheckCircle2, CircleAlert, LoaderCircle } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { fillMarketPassText, type MarketPassContent } from '@/lib/market-pass-content'
import { formatKstDateTime } from '@/lib/kst-date-format'
import { isWorkspaceSubject } from '@/lib/workspace-subject'

// 32번 묶음 계획 6-3: 결과 화면. 본인 주문 상태 route 를 충전 결과 화면과 같은 간격(2초 × 약 60초)으로 폴링한다.
// 공개 상태 5개(completed·pending·failed·expired·refunded)는 result.<상태> 문구, 찾지 못하면 common.genericError.
// 완료면 result.completed("{과목} 회원권 {만료일}까지") + [자료 보러 가기](그 과목 문제마켓 홈).

type PassResultStatus = 'pending' | 'completed' | 'failed' | 'expired' | 'refunded' | 'invalid'

interface PassOrderStatus {
  status: PassResultStatus
  workspaceSubject?: string | null
  subjectLabel?: string | null
  endsAt?: string | null
}

const POLL_INTERVAL_MS = 2_000
const MAX_POLL_ATTEMPTS = 30
const PUBLIC_STATUSES: PassResultStatus[] = ['pending', 'completed', 'failed', 'expired', 'refunded']

export function PassResultClient({ orderId, content }: { orderId: string; content: MarketPassContent | null }) {
  const [result, setResult] = useState<PassOrderStatus>({ status: orderId ? 'pending' : 'invalid' })
  const [loading, setLoading] = useState(Boolean(orderId))

  useEffect(() => {
    if (!orderId) return
    let active = true
    let timeoutId: ReturnType<typeof setTimeout> | undefined
    let attempt = 0

    const load = async () => {
      attempt += 1
      try {
        const response = await fetch(`/api/market/passes/orders/status?orderId=${encodeURIComponent(orderId)}`, { cache: 'no-store' })
        const body = await response.json() as PassOrderStatus
        if (!active) return
        const status = response.ok && PUBLIC_STATUSES.includes(body.status) ? body.status : 'invalid'
        setResult({ ...body, status })
        setLoading(false)
        if (status === 'pending' && attempt < MAX_POLL_ATTEMPTS) {
          timeoutId = setTimeout(load, POLL_INTERVAL_MS)
        }
      } catch {
        if (!active) return
        // 일시적인 네트워크 오류는 남은 횟수 안에서 다시 확인한다.
        setLoading(false)
        if (attempt < MAX_POLL_ATTEMPTS) {
          timeoutId = setTimeout(load, POLL_INTERVAL_MS)
        }
      }
    }

    void load()
    return () => {
      active = false
      if (timeoutId) clearTimeout(timeoutId)
    }
  }, [orderId])

  const status = result.status
  const isPending = loading || status === 'pending'
  const isCompleted = status === 'completed'
  const template = status === 'invalid' ? content?.texts['common.genericError'] : content?.texts[`result.${status}`]
  const message = template
    ? fillMarketPassText(template, {
        ...(result.subjectLabel ? { '{과목}': result.subjectLabel } : {}),
        ...(result.endsAt ? { '{만료일}': formatKstDateTime(result.endsAt) } : {}),
      })
    : null
  const goToItems = isCompleted ? content?.texts['result.goToItems'] ?? null : null
  const itemsHref = result.workspaceSubject && isWorkspaceSubject(result.workspaceSubject) ? `/?subject=${result.workspaceSubject}` : '/'

  return (
    <div
      aria-busy={isPending}
      className="rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-6 text-center sm:p-8"
    >
      <div className="mx-auto flex size-12 items-center justify-center rounded-full bg-[var(--studio-primary-soft)] text-[var(--studio-primary)]">
        {isPending ? (
          <LoaderCircle aria-hidden="true" className="size-6 animate-spin motion-reduce:animate-none" />
        ) : isCompleted ? (
          <CheckCircle2 aria-hidden="true" className="size-6" />
        ) : (
          <CircleAlert aria-hidden="true" className="size-6" />
        )}
      </div>
      {message ? (
        <p role="status" aria-live="polite" className="mt-5 whitespace-pre-line break-keep text-base font-bold leading-7 text-[var(--studio-ink)]">
          {message}
        </p>
      ) : null}
      {goToItems ? (
        <div className="mt-7 flex justify-center">
          <Button asChild variant="brand" className="w-full sm:w-auto">
            <Link href={itemsHref}>{goToItems}</Link>
          </Button>
        </div>
      ) : null}
    </div>
  )
}
