// 32번 묶음(연간 회원권) 10-4·8-1·8-3: 상품 상세에서 회원권을 어떻게 보일지 정한다(순수 — 서버 화면이 부르고 시험이 같은 함수를 돌린다).
// 재료는 DB 함수 get_market_pass_status(로그인)·get_market_pass_catalog(비로그인)의 결과와 회원 문구(market_pass_content)뿐이다.
// 문구는 DB 에만 있다 — 키가 비었으면 그 줄을 보이지 않는다(코드 기본 문구 없음).

import { formatKstDateTime } from '@/lib/kst-date-format'
import { isPassBlockCode, type MarketPassCatalog, type MarketPassStatus } from '@/lib/market-pass'
import {
  fillMarketPassText,
  pickMarketPassErrorText,
  type MarketPassContent,
  type MarketPassContentValues,
} from '@/lib/market-pass-content'

export const MARKET_PASS_PAGE_HREF = '/mypage/passes'
export const MARKET_PASS_SALES_HREF = '/passes'

export type MarketPassItemNoticeKind = 'passBlock' | 'passBanner' | 'todayCount' | 'excludedItem' | 'onHoldNotice' | 'promoLink'

export interface MarketPassItemNotice {
  kind: MarketPassItemNoticeKind
  text: string
  // 누르면 갈 곳(하루 상한 안내 → 내 회원권, 판매 안내 → 회원권 화면). 없으면 글만.
  href: string | null
}

export interface MarketPassItemDetailView {
  // 회원권이 유효하고 이 상품이 대상이다 → 체크박스·가격·전체구매·장바구니 대신 파일별 [회원권으로 받기](D11)
  covered: boolean
  // 위에서부터 보일 안내 줄
  notices: MarketPassItemNotice[]
  // [회원권으로 받기] 버튼 글(itemDetail.passDownloadLabel). 없으면 파일 이름표만 보인다.
  passDownloadLabel: string | null
  // 개별 구매로 받는 파일 옆 한 줄(itemDetail.ownedFileNotice — 3-7 부작용 안내)
  ownedFileNotice: string | null
}

export interface MarketPassItemDetailInput {
  // 상품(상세는 공개 상품만 연다). pass_excluded 는 M1 열 — DB 적용 전에는 없음(= 제외 아님).
  item: { workspace_subject: string; status: string; pass_excluded?: boolean }
  // 로그인 회원의 상태. 읽지 못했거나 비로그인이면 null.
  status: MarketPassStatus | null
  // 비로그인 판매 안내용 공개 목록. 읽지 못했으면 null.
  catalog: MarketPassCatalog | null
  content: MarketPassContent | null
  // 다운로드 route 의 303 이동 값(주소 ?passBlock=). 허용 목록 밖 값은 무시한다.
  passBlock: string | null | undefined
}

const EMPTY_VIEW: MarketPassItemDetailView = { covered: false, notices: [], passDownloadLabel: null, ownedFileNotice: null }

// 8-2 식의 상품 조건(파일 조건은 버튼 목록 함수 listMarketPassDownloadFilesForItem 이 본다)
export function isMarketPassEligibleItem(item: MarketPassItemDetailInput['item']): boolean {
  return item.status === 'published' && item.pass_excluded !== true
}

export function buildMarketPassItemDetailView(input: MarketPassItemDetailInput): MarketPassItemDetailView {
  const { item, status, catalog, content } = input
  if (!content) return EMPTY_VIEW
  const texts = content.texts
  const subject = status?.subjects.find((entry) => entry.workspaceSubject === item.workspace_subject) ?? null
  const eligible = isMarketPassEligibleItem(item)
  const values: MarketPassContentValues = subject
    ? {
      '{과목}': subject.subjectLabel,
      '{오늘수}': subject.todayCount,
      '{하루상한}': subject.dailyLimit,
      ...(subject.chainEndsAt ? { '{만료일}': formatKstDateTime(subject.chainEndsAt) } : {}),
    }
    : {}
  const notices: MarketPassItemNotice[] = []
  const push = (kind: MarketPassItemNoticeKind, template: string | null | undefined, href: string | null = null) => {
    if (template) notices.push({ kind, text: fillMarketPassText(template, values), href })
  }

  // 303 으로 돌아온 회원권 막힘 안내(로그인 회원만 — 그 사람의 수로 채운다). 하루 상한은 내 회원권 화면 링크와 함께(8-1).
  if (status && isPassBlockCode(input.passBlock)) {
    push('passBlock', pickMarketPassErrorText(content, 'passBlock', input.passBlock), input.passBlock === 'PASS_DAILY_LIMIT' ? MARKET_PASS_PAGE_HREF : null)
  }

  if (subject?.hasActivePass && eligible) {
    push('passBanner', texts['itemDetail.passBanner'])
    push('todayCount', texts['itemDetail.todayCountLabel'])
    return {
      covered: true,
      notices,
      passDownloadLabel: texts['itemDetail.passDownloadLabel'] ?? null,
      ownedFileNotice: texts['itemDetail.ownedFileNotice'] ?? null,
    }
  }

  if (subject?.hasActivePass) {
    // 회원권 유효 + 제외 상품: 지금 구매 UI + 한 줄
    push('excludedItem', texts['itemDetail.excludedItem'])
  } else if (subject?.onHold) {
    // 환불 처리 중·확인 중 기간뿐: 보유로 보지 않는다(Q27) — 지금 구매 UI + 한 줄, 판매 링크는 보이지 않음
    push('onHoldNotice', texts['itemDetail.onHoldNotice'])
  } else if (eligible) {
    // 회원권 없음·만료: 그 과목 상품이 판매 중이고 openToMembers 이거나 관리자 계정일 때만 판매 링크(DB 의 purchasable 이 이 둘을 본다)
    const product = catalog?.products.find((entry) => entry.workspaceSubject === item.workspace_subject) ?? null
    const purchasable = status
      ? subject?.purchasable === true
      : Boolean(product?.salesEnabled && catalog?.policy.openToMembers)
    const label = subject?.subjectLabel ?? product?.subjectLabel
    if (purchasable && texts['itemDetail.promoLink']) {
      notices.push({
        kind: 'promoLink',
        text: fillMarketPassText(texts['itemDetail.promoLink'], label ? { ...values, '{과목}': label } : values),
        href: MARKET_PASS_SALES_HREF,
      })
    }
  }

  return { ...EMPTY_VIEW, notices }
}
