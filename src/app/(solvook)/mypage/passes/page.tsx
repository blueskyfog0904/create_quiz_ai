import type { Metadata } from 'next'
import { redirect } from 'next/navigation'
import { connection } from 'next/server'
import { getRequestAuthUserId } from '@/lib/request-auth'
import { isMarketPassVisible } from '@/lib/market-pass'
import { getMarketPassStatusForRequest, readMarketPassContent } from '@/lib/market-pass-server'
import { MypagePassesView } from './_components/mypage-passes-view'

// 메뉴 이름표와 같은 글(마이페이지 메뉴 이름표는 코드 고정 — 계획 10-1 D13 예외)
export const metadata: Metadata = {
  title: '회원권',
}

// 다운로드 route 가 이 화면으로 보내는 회원권 막힘 코드(계획 8-1 — 비공개·삭제 상품이라 상세로 보낼 수 없는 경우만). 다른 값은 무시한다.
const MYPAGE_PASS_BLOCK_CODE = 'PASS_ITEM_NOT_AVAILABLE'

export default async function MypagePassesPage({
  searchParams,
}: {
  searchParams: Promise<{ passBlock?: string | string[] }>
}) {
  await connection()
  const userId = await getRequestAuthUserId()
  if (!userId) {
    redirect(`/login?next=${encodeURIComponent('/mypage/passes')}`)
  }

  const [{ passBlock }, content, status] = await Promise.all([
    searchParams,
    readMarketPassContent(),
    // 회원 id 는 세션에서만. 읽지 못하면(DB 적용 전 포함) 목록 대신 일반 실패 문구
    getMarketPassStatusForRequest(userId).catch((error: unknown) => {
      console.error('[mypage/passes] 회원권 상태를 읽지 못했습니다.', error instanceof Error ? error.message : 'unknown')
      return null
    }),
  ])
  // '회원 공개' 꺼짐이면 관리자 계정·회원권 기록 있는 회원만 이 화면을 본다(메뉴와 같은 판정). 나머지는 마이페이지 홈으로.
  if (status && !isMarketPassVisible(status)) {
    redirect('/mypage')
  }
  const passBlockText = passBlock === MYPAGE_PASS_BLOCK_CODE ? content?.texts[`passBlock.${MYPAGE_PASS_BLOCK_CODE}`] ?? null : null

  return <MypagePassesView content={content} status={status} passBlockText={passBlockText} />
}
