import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/bypass'
import { COUPON_CONTENT_SETTING_KEY, parseCouponContent, type CouponContent } from '@/lib/coupon-content'

// 30번 묶음(쿠폰) 코드 2차: 서버에서 서비스 키로 읽는 쿠폰 값. DB(M2·M3) 적용 뒤에만 운영에 나간다(계획 6-2 '코드 1차·2차 나누기').
// 새 함수 타입은 src/types/supabase.ts 를 다시 만들기 전이라(DB 가 운영에 아직 없음) 타입 없는 클라이언트 경계로 부르고 결과는 여기서 검사한다.
const db = () => createAdminClient() as unknown as SupabaseClient

export interface CouponLineageSource {
  sourceId: string
  // 맨 위 쿠폰 원천의 쿠폰(못 찾으면 null — 관리자 회원 상세의 '쿠폰 화면에서 회수' 링크는 목록으로)
  couponId: string | null
}

// 한 회원의 쿠폰 계통 원천(쿠폰 원천 + 뿌리가 쿠폰인 재지급 원천, 5-0). 재지급 연결 표는 회원 세션으로 읽을 수 없어 서비스 키로 부른다.
// 회원 id 는 호출하는 서버가 세션(회원 화면)이나 화면 주소(관리자 회원 상세)에서 넣는다 — 요청 값으로 받지 않는다.
// 읽지 못하면 예외 — 부르는 곳이 잡아 계통 없이 그린다(표시만 영향).
export async function readCouponLineageSources(userId: string): Promise<CouponLineageSource[]> {
  const { data, error } = await db().rpc('list_coupon_lineage_sources', { p_user_id: userId })
  if (error) throw new Error(`쿠폰 계통 조회 실패: ${error.code ?? error.message}`)
  if (!Array.isArray(data)) throw new Error('쿠폰 계통 조회 결과가 목록이 아님')
  return data.flatMap((row: unknown) => {
    const record = row as { source_id?: unknown; coupon_id?: unknown } | null
    return typeof record?.source_id === 'string'
      ? [{ sourceId: record.source_id, couponId: typeof record.coupon_id === 'string' ? record.coupon_id : null }]
      : []
  })
}

// 쿠폰 문구(관리자 화면용 — 서비스 키). 키가 없거나(DB 적용 전)·읽지 못하면 null — 화면은 코드의 일반 안내를 쓴다.
export async function readCouponContentForAdmin(): Promise<CouponContent | null> {
  try {
    const { data, error } = await db().from('system_settings').select('value').eq('key', COUPON_CONTENT_SETTING_KEY).maybeSingle()
    if (error) {
      console.error('[coupon] 쿠폰 문구 조회 실패', { code: error.code })
      return null
    }
    return parseCouponContent((data as { value?: unknown } | null)?.value ?? null)
  } catch (error) {
    console.error('[coupon] 쿠폰 문구 조회 실패', error)
    return null
  }
}
