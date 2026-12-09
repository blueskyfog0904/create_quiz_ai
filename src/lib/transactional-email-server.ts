import 'server-only'

// 32번 묶음(연간 회원권) 9-2: 거래 안내 메일 보내기(Resend HTTP API — 라이브러리 없이 fetch).
// 키(RESEND_API_KEY)와 발신 주소(TRANSACTIONAL_EMAIL_FROM — Resend 에서 인증한 도메인 주소)는 서버 환경변수다(대표가 Vercel 에 등록, 코드·DB 에 두지 않음).
// 하나라도 없으면 보내지 않고 기록만 남긴다(not_configured). 발신 이름·제목·본문 틀은 부르는 쪽이 DB 문구에서 채워 넘긴다(코드에 문구 없음).
// 본문 HTML 은 여기서 만든다: 글 전체를 HTML 이스케이프한 뒤 줄바꿈만 <br>, 링크는 사이트 주소의 경로 하나만 코드가 붙인다
// (문구 편집 권한이 털려도 다른 도메인 링크·스크립트를 넣을 수 없게). 받는 주소는 응답·로그에 싣지 않는다.

const RESEND_EMAILS_ENDPOINT = 'https://api.resend.com/emails'
const RESEND_TIMEOUT_MS = 10_000

export type TransactionalEmailResult =
  | { sent: true }
  | { sent: false; reason: 'not_configured' | 'rejected' | 'failed'; status: number | null }

interface TransactionalEmailConfig {
  apiKey: string
  fromAddress: string
  siteOrigin: string
}

// 메일 링크의 사이트 주소. 요청 헤더가 아니라 NEXT_PUBLIC_SITE_URL 의 origin 만 쓴다(예약 실행에는 요청한 회원이 없다).
function resolveSiteOrigin(value: string | undefined): string | null {
  const trimmed = value?.trim()
  if (!trimmed) return null
  try {
    const { origin, protocol } = new URL(trimmed)
    return protocol === 'http:' || protocol === 'https:' ? origin : null
  } catch {
    return null
  }
}

function readConfig(): TransactionalEmailConfig | null {
  const apiKey = process.env.RESEND_API_KEY?.trim()
  const fromAddress = process.env.TRANSACTIONAL_EMAIL_FROM?.trim()
  const siteOrigin = resolveSiteOrigin(process.env.NEXT_PUBLIC_SITE_URL)
  if (!apiKey || !fromAddress || !siteOrigin) return null
  return { apiKey, fromAddress, siteOrigin }
}

// 메일을 보낼 설정이 다 있는가(없으면 부르는 쪽이 메일 단계를 건너뛴다).
export function isTransactionalEmailConfigured(): boolean {
  return readConfig() !== null
}

export function escapeEmailHtml(text: string): string {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
}

// 머리글에 들어가는 한 줄 값(발신 이름·제목): 줄바꿈과 주소 구분 글자를 뺀다.
function singleLine(value: string): string {
  return value.replace(/[\r\n]+/g, ' ').trim()
}

function displayName(value: string): string {
  return singleLine(value).replace(/["<>\\]/g, '')
}

// 본문(HTML·텍스트). linkUrl 은 코드가 만든 사이트 주소 하나다.
export function buildTransactionalEmailBody(input: { bodyText: string; linkUrl: string }): { html: string; text: string } {
  const paragraphs = escapeEmailHtml(input.bodyText).replace(/\r\n|\r|\n/g, '<br>')
  const link = escapeEmailHtml(input.linkUrl)
  return {
    html: `<div>${paragraphs}</div><p><a href="${link}">${link}</a></p>`,
    text: `${input.bodyText}\n\n${input.linkUrl}`,
  }
}

// 사이트 안 경로만 받는다('/…', 다른 도메인·'//' 시작 거절).
function siteLink(origin: string, linkPath: string): string | null {
  if (!linkPath.startsWith('/') || linkPath.startsWith('//')) return null
  const url = new URL(linkPath, origin)
  return url.origin === origin ? url.toString() : null
}

export async function sendTransactionalEmail(input: {
  to: string
  fromName: string
  subject: string
  bodyText: string
  linkPath: string
}): Promise<TransactionalEmailResult> {
  const config = readConfig()
  if (!config) {
    console.error('[transactional-email] 메일 설정(RESEND_API_KEY·TRANSACTIONAL_EMAIL_FROM·NEXT_PUBLIC_SITE_URL)이 없어 보내지 않았습니다.')
    return { sent: false, reason: 'not_configured', status: null }
  }
  const linkUrl = siteLink(config.siteOrigin, input.linkPath)
  if (!linkUrl) {
    console.error('[transactional-email] 링크 경로가 사이트 안 경로가 아니어서 보내지 않았습니다.')
    return { sent: false, reason: 'not_configured', status: null }
  }
  const body = buildTransactionalEmailBody({ bodyText: input.bodyText, linkUrl })
  const name = displayName(input.fromName)
  try {
    const response = await fetch(RESEND_EMAILS_ENDPOINT, {
      method: 'POST',
      headers: { Authorization: `Bearer ${config.apiKey}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        from: name ? `${name} <${config.fromAddress}>` : config.fromAddress,
        to: [input.to],
        subject: singleLine(input.subject),
        html: body.html,
        text: body.text,
      }),
      signal: AbortSignal.timeout(RESEND_TIMEOUT_MS),
    })
    if (response.ok) return { sent: true }
    // 4xx: 요청 자체가 거절됨(주소·발신 도메인·키 문제) / 5xx: Resend 쪽 실패 — 둘 다 부르는 쪽이 실패로 기록하고 다음 실행이 다시 한다
    console.error('[transactional-email] 메일을 보내지 못했습니다.', { status: response.status })
    return { sent: false, reason: response.status >= 400 && response.status < 500 ? 'rejected' : 'failed', status: response.status }
  } catch (error) {
    console.error('[transactional-email] 메일 요청이 실패했습니다.', error instanceof Error ? error.name : 'unknown')
    return { sent: false, reason: 'failed', status: null }
  }
}
