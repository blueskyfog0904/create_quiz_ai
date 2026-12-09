'use client'

import { useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { StudioAlertDialog } from '@/components/design-system/studio-dialog'
import type { MarketPassStatus, MarketPassStatusSubject } from '@/lib/market-pass'
import { pickMarketPassErrorText, type MarketPassContent } from '@/lib/market-pass-content'
import { buildPassPeriodView, openPassRefundDialog, passText, type PassRefundDialogState } from './pass-period-model'

// 32번 묶음 10-5·7-1: 마이페이지 > 회원권. 과목별 기간 목록, 기간 카드의 [환불 요청]·[요청 취소], 환불 안내.
// 글은 모두 DB 문구(market_pass_content)다. 오류 코드는 문구 키로 바꿔 보이고 키가 없으면 common.genericError(그것도 없으면 글 없이).

const cardClassName =
  'rounded-[var(--studio-radius-card)] border border-[var(--studio-border)] bg-[var(--studio-surface)] p-5 sm:p-6'
const actionClassName =
  'inline-flex min-h-9 items-center rounded-[var(--studio-radius-control)] border border-[var(--studio-control-border)] bg-[var(--studio-surface)] px-3.5 text-sm font-medium text-[var(--studio-ink)] outline-none transition-colors hover:border-[var(--studio-primary-border)] hover:text-[var(--studio-primary)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] disabled:opacity-50'

interface WithdrawDialogState {
  grantId: string
  requestId: string
}

async function postJson(url: string, body?: unknown): Promise<{ ok: boolean; code: string | null }> {
  try {
    const response = await fetch(url, {
      method: 'POST',
      headers: body === undefined ? undefined : { 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    })
    const data = (await response.json().catch(() => null)) as { success?: unknown; code?: unknown } | null
    return { ok: response.ok && data?.success === true, code: typeof data?.code === 'string' ? data.code : null }
  } catch {
    return { ok: false, code: null }
  }
}

function SubjectSection({
  subject,
  content,
  notices,
  pending,
  onRefund,
  onWithdraw,
}: {
  subject: MarketPassStatusSubject
  content: MarketPassContent | null
  notices: Record<string, string | null>
  pending: boolean
  onRefund: (grantId: string) => void
  onWithdraw: (target: WithdrawDialogState) => void
}) {
  const todayText = subject.hasActivePass
    ? passText(content, 'itemDetail.todayCountLabel', { '{과목}': subject.subjectLabel, '{오늘수}': subject.todayCount, '{하루상한}': subject.dailyLimit })
    : null
  const listTitle = passText(content, 'mypage.periodListTitle', { '{과목}': subject.subjectLabel })
  return (
    <section className={cardClassName} aria-label={subject.displayName}>
      <h2 className="text-base font-bold text-[var(--studio-ink)] break-keep">{subject.displayName}</h2>
      {todayText ? <p className="mt-1 text-sm text-[var(--studio-text)] break-keep">{todayText}</p> : null}
      {listTitle ? <h3 className="mt-4 text-sm font-semibold text-[var(--studio-muted)] break-keep">{listTitle}</h3> : null}
      <ul className="mt-2 divide-y divide-[var(--studio-border)]">
        {subject.grants.map((grant) => {
          const view = buildPassPeriodView(grant, subject, content)
          const notice = notices[grant.grantId]
          return (
            <li key={grant.grantId} className="py-3">
              <div className="flex flex-wrap items-center gap-2">
                {view.statusLabel ? (
                  <span className="inline-flex items-center rounded-full bg-[var(--studio-primary-soft)] px-2.5 py-0.5 text-xs font-semibold text-[var(--studio-primary)]">
                    {view.statusLabel}
                  </span>
                ) : null}
                <span className="text-sm text-[var(--studio-ink)] tabular-nums">{view.startsAt} ~ {view.endsAt}</span>
              </div>
              {view.refundInfo ? <p className="mt-1 text-xs text-[var(--studio-muted)] break-keep">{view.refundInfo}</p> : null}
              {view.requestedText ? <p className="mt-1 text-sm text-[var(--studio-text)] break-keep">{view.requestedText}</p> : null}
              {view.rejectedText ? <p className="mt-1 text-sm text-[var(--studio-text)] break-keep">{view.rejectedText}</p> : null}
              {notice ? <p role="status" className="mt-1 text-sm font-medium text-[var(--studio-primary)] break-keep">{notice}</p> : null}
              {view.canRequestRefund || view.withdrawRequestId ? (
                <div className="mt-2 flex flex-wrap gap-2">
                  {view.canRequestRefund ? (
                    <button type="button" className={actionClassName} disabled={pending} onClick={() => onRefund(grant.grantId)}>
                      {passText(content, 'mypage.refundButton')}
                    </button>
                  ) : null}
                  {view.withdrawRequestId ? (
                    <button
                      type="button"
                      className={actionClassName}
                      disabled={pending}
                      onClick={() => onWithdraw({ grantId: grant.grantId, requestId: view.withdrawRequestId as string })}
                    >
                      {passText(content, 'mypage.refundWithdrawButton')}
                    </button>
                  ) : null}
                </div>
              ) : null}
            </li>
          )
        })}
      </ul>
    </section>
  )
}

export function MypagePassesView({
  content,
  status,
  passBlockText,
}: {
  content: MarketPassContent | null
  status: MarketPassStatus | null
  passBlockText: string | null
}) {
  const router = useRouter()
  const [refundDialog, setRefundDialog] = useState<PassRefundDialogState | null>(null)
  const [withdrawDialog, setWithdrawDialog] = useState<WithdrawDialogState | null>(null)
  const [dialogError, setDialogError] = useState<{ text: string | null } | null>(null)
  const [pending, setPending] = useState(false)
  // 기간별 안내(요청 취소 완료 등)
  const [notices, setNotices] = useState<Record<string, string | null>>({})

  const title = passText(content, 'mypage.cardTitle')
  const guide = status ? passText(content, 'mypage.refundGuide', { '{환불기간}': status.policy.refundDays }) : null
  const subjects = status?.subjects.filter((subject) => subject.grants.length > 0) ?? []
  const canBuyAny = status?.subjects.some((subject) => subject.purchasable) ?? false
  const emptyText = passText(content, 'mypage.cardEmpty')
  const genericError = passText(content, 'common.genericError')

  const closeDialogs = () => {
    setRefundDialog(null)
    setWithdrawDialog(null)
    setDialogError(null)
  }

  // 같은 창에서 다시 누르면 창을 열 때 만든 같은 requestKey 를 보낸다(실패하면 창을 열어 둔다)
  const submitRefund = async () => {
    if (!refundDialog || pending) return
    setPending(true)
    const result = await postJson('/api/market/passes/refund-requests', { grantId: refundDialog.grantId, requestKey: refundDialog.requestKey })
    setPending(false)
    if (result.ok) {
      setNotices((current) => ({ ...current, [refundDialog.grantId]: null }))
      closeDialogs()
      router.refresh()
      return
    }
    setDialogError({ text: pickMarketPassErrorText(content, 'mypage.refundRequestErrors', result.code) })
  }

  const submitWithdraw = async () => {
    if (!withdrawDialog || pending) return
    setPending(true)
    const result = await postJson(`/api/market/passes/refund-requests/${encodeURIComponent(withdrawDialog.requestId)}/withdraw`)
    setPending(false)
    if (result.ok) {
      setNotices((current) => ({ ...current, [withdrawDialog.grantId]: passText(content, 'mypage.refundWithdrawDone') }))
      closeDialogs()
      router.refresh()
      return
    }
    setDialogError({ text: pickMarketPassErrorText(content, 'mypage.refundWithdrawErrors', result.code) })
  }

  const dialogDescription = (text: string | null) => (
    <>
      {text}
      {dialogError?.text ? (
        <span role="alert" className="mt-2 block font-medium text-red-600">{dialogError.text}</span>
      ) : null}
    </>
  )

  const refundView = refundDialog
    ? subjects.flatMap((subject) => subject.grants.map((grant) => ({ grant, subject })))
      .find(({ grant }) => grant.grantId === refundDialog.grantId)
    : null
  const withdrawView = withdrawDialog
    ? subjects.flatMap((subject) => subject.grants.map((grant) => ({ grant, subject })))
      .find(({ grant }) => grant.grantId === withdrawDialog.grantId)
    : null

  return (
    <div>
      {title ? <h1 className="text-2xl font-bold text-[var(--studio-ink)] sm:text-3xl break-keep">{title}</h1> : null}

      {passBlockText ? (
        <p role="status" className="mt-4 rounded-[var(--studio-radius-control)] bg-[var(--studio-highlight)] px-4 py-3 text-sm text-[var(--studio-ink)] break-keep">
          {passBlockText}
        </p>
      ) : null}

      {guide ? (
        <p className="mt-4 rounded-[var(--studio-radius-control)] bg-[var(--studio-primary-soft)] px-4 py-3 text-sm font-medium text-[var(--studio-ink)] break-keep">
          {guide}
        </p>
      ) : null}

      <div className="mt-6 space-y-5">
        {!status ? (
          genericError ? <p className="text-sm text-[var(--studio-text)] break-keep">{genericError}</p> : null
        ) : subjects.length === 0 ? (
          emptyText ? (
            canBuyAny ? (
              <Link
                href="/passes"
                className="text-sm font-semibold text-[var(--studio-primary)] outline-none hover:text-[var(--studio-primary-hover)] focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] break-keep"
              >
                {emptyText}
              </Link>
            ) : (
              <p className="text-sm text-[var(--studio-text)] break-keep">{emptyText}</p>
            )
          ) : null
        ) : (
          subjects.map((subject) => (
            <SubjectSection
              key={subject.workspaceSubject}
              subject={subject}
              content={content}
              notices={notices}
              pending={pending}
              onRefund={(grantId) => {
                setDialogError(null)
                setRefundDialog(openPassRefundDialog(grantId))
              }}
              onWithdraw={(target) => {
                setDialogError(null)
                setWithdrawDialog(target)
              }}
            />
          ))
        )}
      </div>

      <StudioAlertDialog
        open={refundDialog !== null}
        onOpenChange={(open) => {
          if (!open) closeDialogs()
        }}
        title={passText(content, 'mypage.refundButton') ?? ''}
        description={dialogDescription(refundView ? buildPassPeriodView(refundView.grant, refundView.subject, content).refundConfirmText : null)}
        cancelLabel="취소"
        confirmLabel={passText(content, 'mypage.refundConfirmButton') ?? ''}
        pending={pending}
        onConfirm={() => void submitRefund()}
      />
      <StudioAlertDialog
        open={withdrawDialog !== null}
        onOpenChange={(open) => {
          if (!open) closeDialogs()
        }}
        title={passText(content, 'mypage.refundWithdrawButton') ?? ''}
        description={dialogDescription(withdrawView ? buildPassPeriodView(withdrawView.grant, withdrawView.subject, content).withdrawConfirmText : null)}
        cancelLabel="취소"
        confirmLabel={passText(content, 'mypage.refundWithdrawConfirmButton') ?? ''}
        pending={pending}
        onConfirm={() => void submitWithdraw()}
      />
    </div>
  )
}
