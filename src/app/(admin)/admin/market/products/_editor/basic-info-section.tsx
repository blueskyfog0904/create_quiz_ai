import { Checkbox } from '@/components/ui/checkbox'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { MarketImageField } from '@/components/admin/market-image-field'
import type { ProductAdminContext } from '../market-products-client'

export function BasicInfoSection({ ctx }: { ctx: ProductAdminContext }) {
  const {
    form, setForm, setThumbnailPreview, thumbnailFieldValue, selectedCategoryDefaultImage, sessionCopyItemIds,
  } = ctx
  // 32번 8-4(Q8): 복제본은 '회원권 제외'가 꺼진 채(포함)로 만들어진다 — 이 화면에서 만든 복제본이면 알린다.
  const isSessionCopy = Boolean(form.id && sessionCopyItemIds.includes(form.id))

  return (
    <>
              <div className="space-y-2">
                <Label htmlFor="product-title-input">제목 <span className="text-red-500">*</span></Label>
                <Input id="product-title-input" value={form.title} onChange={(event) => setForm((current) => ({ ...current, title: event.target.value }))} />
              </div>

              <div className="space-y-2">
                <Label>요약</Label>
                <Input value={form.summary} onChange={(event) => setForm((current) => ({ ...current, summary: event.target.value }))} />
                <p className="text-xs text-gray-500">상세 페이지 제목 아래에 한두 줄로 표시됩니다.</p>
              </div>

              <div className="space-y-1">
                <div className="flex items-center gap-2">
                  <Checkbox
                    id="product-pass-excluded"
                    checked={form.passExcluded}
                    onCheckedChange={(checked) => setForm((current) => ({ ...current, passExcluded: checked === true }))}
                  />
                  <Label htmlFor="product-pass-excluded">회원권 제외(회원권으로 받을 수 없음)</Label>
                </div>
                <p className="text-xs text-gray-500">체크하면 저장하는 순간부터 연간 회원권으로 받을 수 없습니다. 이미 받은 회원의 파일은 회수되지 않습니다.</p>
                {isSessionCopy ? (
                  <p className="text-xs text-gray-500">복제본은 원본과 관계없이 &apos;회원권 제외&apos;가 꺼진 채로 만들어집니다. 원본이 제외 상품이면 다시 체크하세요.</p>
                ) : null}
              </div>

              <div id="product-image-field" tabIndex={-1}>
              <MarketImageField
                label="상품 이미지"
                value={thumbnailFieldValue}
                onChange={(image) => {
                  setThumbnailPreview(image)
                  setForm((current) => ({ ...current, thumbnailImageId: image?.id ?? null }))
                }}
                fallback={selectedCategoryDefaultImage
                  ? { image: selectedCategoryDefaultImage, description: '상품 이미지가 없어 카테고리 기본 이미지가 표시됩니다.' }
                  : null}
              />
              </div>
    </>
  )
}
