'use client'

import { cn } from '@/lib/utils'

// 나란한 버튼 묶음(정렬·표시 개수처럼 값이 몇 개뿐인 선택). 회색 띠 위에서 고른 값만 강조 색 알약으로 보인다.
export function StudioSegmentedControl<T extends string | number>({
  label,
  options,
  value,
  onChange,
  disabled = false,
  className,
}: {
  // 화면 낭독용 묶음 이름(예: 정렬, 표시 개수)
  label: string
  options: readonly { value: T; label: string }[]
  value: T
  onChange: (value: T) => void
  disabled?: boolean
  className?: string
}) {
  return (
    <div
      role="group"
      aria-label={label}
      className={cn('inline-flex max-w-full flex-wrap rounded-[1.3rem] bg-[var(--studio-background-sunken)] p-[3px]', className)}
    >
      {options.map((option) => {
        const selected = option.value === value
        return (
          <button
            key={option.value}
            type="button"
            aria-pressed={selected}
            disabled={disabled}
            onClick={() => { if (!selected) onChange(option.value) }}
            className={cn(
              'min-h-9 whitespace-nowrap rounded-full px-3.5 text-sm font-semibold outline-none transition-colors focus-visible:ring-2 focus-visible:ring-[var(--studio-focus-ring)] disabled:opacity-60',
              selected
                ? 'bg-[var(--studio-primary)] text-white shadow-[0_2px_6px_rgb(105_80_229/0.3)]'
                : 'text-[var(--studio-muted)] hover:text-[var(--studio-ink)]'
            )}
          >
            {option.label}
          </button>
        )
      })}
    </div>
  )
}
