import 'server-only'
import { createAdminClient } from '@/lib/supabase/bypass'

export type ExistingAccountProvider = 'kakao' | 'email' | 'unknown'

// 이미 인증을 마친 계정의 가입 방법(프로필 provider). 가입 요청이 캡챠를 통과하고
// Supabase 가 '이미 있는 계정'(identities 가 빈 사용자)으로 답한 뒤에만 부른다 — 캡챠 없이 가입 여부를 알아보는 길이 되지 않게.
export async function findExistingAccountProvider(email: string): Promise<ExistingAccountProvider> {
  try {
    const { data, error } = await createAdminClient()
      .from('profiles')
      .select('provider')
      .eq('email', email.trim().toLowerCase())
      .limit(1)
      .maybeSingle()
    if (error || !data) return 'unknown'
    return data.provider === 'kakao' ? 'kakao' : 'email'
  } catch {
    return 'unknown'
  }
}
