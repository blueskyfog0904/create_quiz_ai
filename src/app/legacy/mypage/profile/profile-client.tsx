'use client'

import { useState, useEffect } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { TurnstileField, useTurnstileGate } from '@/components/auth/turnstile-field'
import { isCaptchaError } from '@/lib/turnstile'
import { useRouter } from 'next/navigation'
import { Database } from '@/types/supabase'

type Profile = Database['public']['Tables']['profiles']['Row']

interface ProfileClientProps {
  profile: Profile | null
  fallbackEmail: string
}

export function ProfileClient({ profile, fallbackEmail }: ProfileClientProps) {
  const router = useRouter()
  const [isChangingPassword, setIsChangingPassword] = useState(false)
  const [isCurrentPasswordVerified, setIsCurrentPasswordVerified] = useState(false)
  // 31번: 기능 스위치(DB)로 닫혀 있어도 다시 열 수 있으므로 같은 방식으로 캡챠 토큰을 붙인다
  const turnstile = useTurnstileGate(isChangingPassword && !isCurrentPasswordVerified)
  const [currentPassword, setCurrentPassword] = useState('')
  const [newPassword, setNewPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [isSubmitting, setIsSubmitting] = useState(false)
  
  // Profile editing states
  const [isEditingProfile, setIsEditingProfile] = useState(false)
  const [phone, setPhone] = useState(profile?.phone || '')
  const [isSavingProfile, setIsSavingProfile] = useState(false)

  useEffect(() => {
    if (profile) {
      setPhone(profile.phone || '')
    }
  }, [profile])

  const formatPhoneNumber = (value: string) => {
    const cleaned = value.replace(/\D/g, '')
    
    if (cleaned.length <= 3) {
      return cleaned
    } else if (cleaned.length <= 7) {
      return `${cleaned.slice(0, 3)}-${cleaned.slice(3)}`
    } else {
      return `${cleaned.slice(0, 3)}-${cleaned.slice(3, 7)}-${cleaned.slice(7, 11)}`
    }
  }

  const handlePhoneChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const formatted = formatPhoneNumber(e.target.value)
    setPhone(formatted)
  }

  const handleProfileSave = async () => {
    if (!profile) return

    setIsSavingProfile(true)

    try {
      const response = await fetch('/api/profile', {
        method: 'PATCH',
        headers: {
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          action: 'update_phone',
          phone: phone?.trim() || '',
        }),
      })
      const result = await response.json()

      if (!response.ok) {
        throw new Error(result.error || '프로필 업데이트에 실패했습니다.')
      }

      toast.success('프로필 정보가 성공적으로 업데이트되었습니다.')
      setIsEditingProfile(false)
      router.refresh()
    } catch (error: unknown) {
      console.error('Profile update error:', error)
      const message = error instanceof Error ? error.message : '프로필 업데이트에 실패했습니다.'
      toast.error(message)
    } finally {
      setIsSavingProfile(false)
    }
  }

  const handleProfileCancel = () => {
    if (profile) {
      setPhone(profile.phone || '')
    }
    setIsEditingProfile(false)
  }

  const handleVerifyCurrentPassword = async () => {
    if (!currentPassword.trim()) {
      toast.error('기존 비밀번호를 입력해주세요.')
      return
    }

    setIsSubmitting(true)
    const supabase = createClient()
    const email = profile?.email || fallbackEmail
    const captchaToken = turnstile.token
    const statusAtSubmit = turnstile.status

    try {
      if (!email) {
        throw new Error('계정 이메일을 확인할 수 없습니다.')
      }

      const { error: currentPasswordError } = await supabase.auth.signInWithPassword({
        email,
        password: currentPassword,
        ...(captchaToken ? { options: { captchaToken } } : {}),
      })

      if (currentPasswordError) {
        throw new Error(isCaptchaError(currentPasswordError) ? turnstile.failureMessage(statusAtSubmit) : '기존 비밀번호가 올바르지 않습니다.')
      }

      setIsCurrentPasswordVerified(true)
      setCurrentPassword('')
      toast.success('기존 비밀번호가 확인되었습니다. 새 비밀번호를 입력해주세요.')
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : '기존 비밀번호 확인에 실패했습니다.'
      toast.error(message)
    } finally {
      setIsSubmitting(false)
      turnstile.reset()
    }
  }

  const handlePasswordChange = async (e: React.FormEvent) => {
    e.preventDefault()

    if (!isCurrentPasswordVerified) {
      toast.error('먼저 기존 비밀번호를 확인해주세요.')
      return
    }

    if (newPassword !== confirmPassword) {
      toast.error('새 비밀번호가 일치하지 않습니다.')
      return
    }

    if (newPassword.length < 6) {
      toast.error('비밀번호는 최소 6자 이상이어야 합니다.')
      return
    }

    setIsSubmitting(true)
    const supabase = createClient()

    try {
      const { error } = await supabase.auth.updateUser({
        password: newPassword
      })

      if (error) {
        throw error
      }

      toast.success('비밀번호가 성공적으로 변경되었습니다.')
      setIsChangingPassword(false)
      setIsCurrentPasswordVerified(false)
      setCurrentPassword('')
      setNewPassword('')
      setConfirmPassword('')
    } catch (error: unknown) {
      const message = error instanceof Error ? error.message : '비밀번호 변경에 실패했습니다.'
      toast.error(message)
    } finally {
      setIsSubmitting(false)
    }
  }

  return (
    <div className="space-y-6">
      {/* Profile Information */}
      <Card>
        <CardHeader>
          <CardTitle>내정보</CardTitle>
          <CardDescription>계정 기본 정보입니다.</CardDescription>
        </CardHeader>
        <CardContent className="space-y-6">
          <div className="grid gap-4 md:grid-cols-2">
            <div className="space-y-2">
              <Label className="text-gray-500">이메일</Label>
              <div className="p-3 bg-gray-50 rounded-lg border">
                <span className="font-medium">{profile?.email || fallbackEmail || '미설정'}</span>
                <span className="text-xs text-gray-400 ml-2">(변경 불가)</span>
              </div>
            </div>

            <div className="space-y-2">
              <Label className="text-gray-500">휴대폰 번호</Label>
              {isEditingProfile ? (
                <Input
                  value={phone}
                  onChange={handlePhoneChange}
                  placeholder="010-1234-5678"
                  maxLength={13}
                />
              ) : (
                <div className="p-3 bg-gray-50 rounded-lg border">
                  <span className="font-medium">{profile?.phone || '미설정'}</span>
                </div>
              )}
            </div>

            <div className="space-y-2">
              <Label className="text-gray-500">가입일</Label>
              <div className="p-3 bg-gray-50 rounded-lg border">
                <span className="font-medium">
                  {profile?.created_at 
                    ? new Date(profile.created_at).toLocaleDateString('ko-KR')
                    : '알 수 없음'}
                </span>
              </div>
            </div>
          </div>
          
          {!isEditingProfile ? (
            <Button onClick={() => setIsEditingProfile(true)} className="mt-4">
              정보 수정하기
            </Button>
          ) : (
            <div className="flex gap-2 mt-4">
              <Button onClick={handleProfileSave} disabled={isSavingProfile}>
                {isSavingProfile ? '저장 중...' : '저장하기'}
              </Button>
              <Button variant="outline" onClick={handleProfileCancel} disabled={isSavingProfile}>
                취소
              </Button>
            </div>
          )}
        </CardContent>
      </Card>

      {/* Password Change */}
      <Card>
        <CardHeader>
          <CardTitle>비밀번호 변경</CardTitle>
          <CardDescription>계정 보안을 위해 주기적으로 비밀번호를 변경해주세요.</CardDescription>
        </CardHeader>
        <CardContent>
          {!isChangingPassword ? (
            <Button onClick={() => setIsChangingPassword(true)}>
              비밀번호 변경하기
            </Button>
          ) : (
            <div className="space-y-4 max-w-md">
              {!isCurrentPasswordVerified ? (
                <>
                  <div className="space-y-2">
                    <Label htmlFor="currentPassword">기존 비밀번호</Label>
                    <Input
                      id="currentPassword"
                      type="password"
                      value={currentPassword}
                      onChange={(e) => setCurrentPassword(e.target.value)}
                      placeholder="기존 비밀번호 입력"
                      required
                    />
                  </div>

                  <TurnstileField gate={turnstile} />

                  <div className="flex gap-2">
                    <Button type="button" onClick={handleVerifyCurrentPassword} disabled={isSubmitting || turnstile.submitBlocked}>
                      {isSubmitting ? '확인 중...' : '기존 비밀번호 확인'}
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => {
                        setIsChangingPassword(false)
                        setIsCurrentPasswordVerified(false)
                        setCurrentPassword('')
                        setNewPassword('')
                        setConfirmPassword('')
                      }}
                    >
                      취소
                    </Button>
                  </div>
                </>
              ) : (
                <form onSubmit={handlePasswordChange} className="space-y-4">
                  <div className="rounded-lg border border-emerald-200 bg-emerald-50 px-3 py-2 text-sm text-emerald-700">
                    기존 비밀번호 확인이 완료되었습니다. 새 비밀번호를 입력해주세요.
                  </div>

                  <div className="space-y-2">
                    <Label htmlFor="newPassword">새 비밀번호</Label>
                    <Input
                      id="newPassword"
                      type="password"
                      value={newPassword}
                      onChange={(e) => setNewPassword(e.target.value)}
                      placeholder="새 비밀번호 입력"
                      required
                      minLength={6}
                    />
                  </div>
                  
                  <div className="space-y-2">
                    <Label htmlFor="confirmPassword">새 비밀번호 확인</Label>
                    <Input
                      id="confirmPassword"
                      type="password"
                      value={confirmPassword}
                      onChange={(e) => setConfirmPassword(e.target.value)}
                      placeholder="새 비밀번호 확인"
                      required
                    />
                    {confirmPassword && newPassword !== confirmPassword && (
                      <p className="text-sm text-red-500">비밀번호가 일치하지 않습니다.</p>
                    )}
                  </div>

                  <div className="flex gap-2">
                    <Button type="submit" disabled={isSubmitting}>
                      {isSubmitting ? '변경 중...' : '변경하기'}
                    </Button>
                    <Button 
                      type="button" 
                      variant="outline" 
                      onClick={() => {
                        setIsChangingPassword(false)
                        setIsCurrentPasswordVerified(false)
                        setCurrentPassword('')
                        setNewPassword('')
                        setConfirmPassword('')
                      }}
                    >
                      취소
                    </Button>
                  </div>
                </form>
              )}
            </div>
          )}
        </CardContent>
      </Card>
    </div>
  )
}
