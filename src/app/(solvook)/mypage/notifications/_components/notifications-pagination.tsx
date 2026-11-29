'use client'

import { useRouter, useSearchParams } from 'next/navigation'
import { StudioListPagination } from '@/components/design-system/studio-list-pagination'
import { updateListQuery } from '@/lib/list-pagination'

// 알림 목록의 쪽·표시 개수(다른 목록과 같은 부품). 쪽은 서버가 읽으므로 주소(page·pageSize)를 바꿔 이동한다.
export function NotificationsPagination({ page, pageSize, totalCount }: { page: number; pageSize: number; totalCount: number }) {
  const router = useRouter()
  const searchParams = useSearchParams()
  const hrefWith = (changes: Record<string, string | number | null>) => {
    const query = updateListQuery(searchParams.toString(), changes)
    return `/mypage/notifications${query ? `?${query}` : ''}`
  }

  return (
    <StudioListPagination
      page={page}
      pageSize={pageSize}
      totalCount={totalCount}
      getPageHref={(next) => hrefWith({ page: next })}
      // 쪽 번호는 링크가 직접 이동한다(검색 화면과 같은 방식)
      onPageChange={() => {}}
      onPageSizeChange={(size) => router.push(hrefWith({ pageSize: size, page: 1 }))}
    />
  )
}
