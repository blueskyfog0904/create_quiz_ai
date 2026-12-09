import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import '../src/components/features/passages/node-test-register.mjs'

import {
  ADMIN_MARKET_MENU_HREFS,
  ADMIN_PAYMENT_MENU_HREFS,
  ADMIN_QUESTION_BANK_MENU_HREFS,
  DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG,
  moveAdminSidebarHref,
  moveAdminSidebarNavigationNode,
  expandAdminSidebarSubjectGroups,
  normalizeAdminSidebarNavigationConfig,
  resolveAdminSidebarMenuItems,
  resolveAdminSidebarNavigationNodes,
} from '../src/lib/admin-sidebar.ts'

const adminSidebarSource = readFileSync(
  new URL('../src/components/layout/admin-sidebar.tsx', import.meta.url),
  'utf8'
)
const adminSidebarClientSource = readFileSync(
  new URL('../src/components/layout/admin-sidebar-client.tsx', import.meta.url),
  'utf8'
)
const menuManagementSource = readFileSync(
  new URL('../src/app/(admin)/admin/menu-management/menu-management-client.tsx', import.meta.url),
  'utf8'
)

test('normalizeAdminSidebarNavigationConfig de-dupes saved hrefs and appends missing defaults', () => {
  const normalized = normalizeAdminSidebarNavigationConfig({
    items: [
      '/admin/passages',
      '/admin/passages',
      '/not-real',
      '/admin/questions',
    ],
  })

  const remainingDefaults = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items.filter(
    (href) => !['/admin/passages', '/admin/questions'].includes(href)
  )

  assert.deepEqual(normalized.items, [
    '/admin/passages',
    '/admin/questions',
    ...remainingDefaults,
  ])
})

test('resolveAdminSidebarMenuItems applies saved order and subject-specific labels', () => {
  const items = resolveAdminSidebarMenuItems('korean', {
    items: ['/admin/passages', '/admin/footer', '/admin/menu-management'],
  })

  assert.equal(items[0].href, '/admin/passages')
  assert.equal(items[0].name, '국어지문 관리')
  assert.equal(items[0].icon, 'bookOpen')
  assert.equal(items[1].href, '/admin/footer')
  assert.equal(items[1].name, 'Footer 설정')
  assert.equal(items[2].href, '/admin/menu-management')
  assert.equal(items[2].name, '메뉴관리')
  assert.equal(items.some((item) => item.href === '/admin/users'), true)
})

test('admin sidebar includes AI API connection management near AI problem type settings', () => {
  const defaultItems = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items
  const problemTypeIndex = defaultItems.indexOf('/admin/problem-types')
  const connectionIndex = defaultItems.indexOf('/admin/ai-connections')
  const generationRunsIndex = defaultItems.indexOf('/admin/ai-question-generation-runs')
  const items = resolveAdminSidebarMenuItems('english')
  const connectionItem = items.find((item) => item.href === '/admin/ai-connections')
  const generationRunsItem = items.find((item) => item.href === '/admin/ai-question-generation-runs')

  assert.notEqual(problemTypeIndex, -1)
  assert.notEqual(connectionIndex, -1)
  assert.notEqual(generationRunsIndex, -1)
  assert.equal(connectionIndex, problemTypeIndex + 1)
  assert.equal(generationRunsIndex, connectionIndex + 1)
  assert.ok(connectionItem)
  assert.equal(connectionItem.name, 'AI API 연결 관리')
  assert.equal(connectionItem.icon, 'settings')
  assert.ok(generationRunsItem)
  assert.equal(generationRunsItem.name, 'AI 생성 로그')
  assert.equal(generationRunsItem.icon, 'fileText')
})

test('admin sidebar exposes the temporary main ad settings page', () => {
  const defaultItems = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items
  const landingIndex = defaultItems.indexOf('/admin/landing-pages')
  const mainAdIndex = defaultItems.indexOf('/admin/main-ad-settings')
  const item = resolveAdminSidebarMenuItems('english')
    .find((entry) => entry.href === '/admin/main-ad-settings')

  assert.notEqual(mainAdIndex, -1)
  assert.equal(mainAdIndex, landingIndex + 1)
  assert.ok(item)
  assert.equal(item.name, '(임시)메인광고설정')
})

test('admin sidebar exposes temporary market main management after main ad settings', () => {
  const defaultItems = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items
  const mainAdIndex = defaultItems.indexOf('/admin/main-ad-settings')
  const marketMainIndex = defaultItems.indexOf('/admin/market-main-settings')
  const items = resolveAdminSidebarMenuItems('english')
  const mainAdItem = items.find((entry) => entry.href === '/admin/main-ad-settings')
  const marketMainItem = items.find((entry) => entry.href === '/admin/market-main-settings')

  assert.notEqual(marketMainIndex, -1)
  assert.equal(marketMainIndex, mainAdIndex + 1)
  assert.equal(mainAdItem?.name, '(임시)메인광고설정')
  assert.equal(marketMainItem?.name, '(임시) 문제마켓 메인 관리')
})

test('resolveAdminSidebarNavigationNodes groups question bank admin services under one parent', () => {
  const nodes = resolveAdminSidebarNavigationNodes('english', {
    items: [
      '/admin/questions/upload',
      '/admin/users',
      '/admin/questions',
      '/admin/question-bank/problem-types',
      '/admin/question-bank/options',
      '/admin/question-bank/backfill',
    ],
  })

  const questionBankNode = nodes.find((node) => node.type === 'group' && node.id === 'questionBank')

  assert.ok(questionBankNode)
  assert.equal(questionBankNode.name, '문제은행')
  assert.equal(questionBankNode.icon, 'database')
  assert.deepEqual(
    questionBankNode.items.map((item) => item.href),
    [
      '/admin/questions/upload',
      '/admin/questions',
      '/admin/question-bank/problem-types',
      '/admin/question-bank/options',
      '/admin/question-bank/backfill',
    ]
  )
  assert.deepEqual([...ADMIN_QUESTION_BANK_MENU_HREFS], [
    '/admin/questions',
    '/admin/questions/upload',
    '/admin/question-bank/options',
    '/admin/question-bank/problem-types',
    '/admin/question-bank/backfill',
  ])
  assert.equal(nodes.some((node) => node.type === 'item' && node.item.href === '/admin/questions'), false)
  assert.equal(nodes.some((node) => node.type === 'item' && node.item.href === '/admin/questions/upload'), false)
})

test('resolveAdminSidebarNavigationNodes groups market admin services under 문제마켓 at the first member position', () => {
  const nodes = resolveAdminSidebarNavigationNodes('korean', {
    items: [
      '/admin',
      '/admin/market/products',
      '/admin/users',
      '/admin/market-categories',
      '/admin/main-ad-settings',
    ],
  })

  const marketIndex = nodes.findIndex((node) => node.type === 'group' && node.id === 'market')
  const marketNode = nodes[marketIndex]

  assert.equal(marketIndex, 1)
  assert.equal(marketNode.name, '문제마켓')
  assert.deepEqual(marketNode.items.slice(0, 3).map((item) => item.href), [
    '/admin/market/products',
    '/admin/market-categories',
    '/admin/main-ad-settings',
  ])
  assert.deepEqual(
    [...marketNode.items.map((item) => item.href)].sort(),
    [...ADMIN_MARKET_MENU_HREFS].sort()
  )
  for (const href of ADMIN_MARKET_MENU_HREFS) {
    assert.equal(nodes.some((node) => node.type === 'item' && node.item.href === href), false)
  }
})

test('resolveAdminSidebarMenuItems remains a flat compatibility resolver', () => {
  const items = resolveAdminSidebarMenuItems('english', {
    items: ['/admin/questions', '/admin/questions/upload'],
  })

  assert.equal(Array.isArray(items), true)
  assert.equal(items[0].href, '/admin/questions')
  assert.equal(items[1].href, '/admin/questions/upload')
  assert.equal(items.some((item) => item.name === '문제 목록'), true)
  assert.equal(items.some((item) => item.name === '문제 업로드'), true)
})

test('moveAdminSidebarNavigationNode moves the question bank group as one href block', () => {
  const items = [
    '/admin',
    '/admin/questions',
    '/admin/questions/upload',
    '/admin/question-bank/options',
    '/admin/question-bank/problem-types',
    '/admin/question-bank/backfill',
    '/admin/passages',
  ]
  const nodes = resolveAdminSidebarNavigationNodes('english', { items })
  const moved = moveAdminSidebarNavigationNode(items, nodes, 'questionBank', 'down')

  assert.deepEqual(moved.slice(0, 2), ['/admin', '/admin/passages'])
  assert.deepEqual(moved.slice(2, 7), [...ADMIN_QUESTION_BANK_MENU_HREFS])
  assert.equal(Array.isArray(moved), true)
})

test('moveAdminSidebarNavigationNode condenses scattered question bank hrefs into one moved block', () => {
  const items = [
    '/admin/questions/upload',
    '/admin/users',
    '/admin/questions',
    '/admin/question-bank/problem-types',
    '/admin/question-bank/options',
    '/admin/question-bank/backfill',
    '/admin/passages',
  ]
  const nodes = resolveAdminSidebarNavigationNodes('english', { items })
  const moved = moveAdminSidebarNavigationNode(items, nodes, 'questionBank', 'down')
  const nonQuestionBankHrefs = moved.filter((href) => !ADMIN_QUESTION_BANK_MENU_HREFS.includes(href))

  assert.deepEqual(moved.slice(0, 6), [
    '/admin/users',
    '/admin/questions/upload',
    '/admin/questions',
    '/admin/question-bank/problem-types',
    '/admin/question-bank/options',
    '/admin/question-bank/backfill',
  ])
  assert.deepEqual(nonQuestionBankHrefs.slice(0, 2), ['/admin/users', '/admin/passages'])
  assert.equal(new Set(moved).size, moved.length)
})

test('moveAdminSidebarHref reorders only question bank child href peers', () => {
  const items = [
    '/admin',
    '/admin/questions',
    '/admin/questions/upload',
    '/admin/question-bank/options',
    '/admin/passages',
  ]
  const moved = moveAdminSidebarHref(
    items,
    '/admin/questions/upload',
    ['/admin/questions', '/admin/questions/upload', '/admin/question-bank/options'],
    'up'
  )

  assert.deepEqual(moved, [
    '/admin',
    '/admin/questions/upload',
    '/admin/questions',
    '/admin/question-bank/options',
    '/admin/passages',
  ])
})

test('admin sidebar server wrapper loads one navigation config shared by both subjects', () => {
  // 순서·이름은 과목과 상관없이 하나다(2026-11-20). 국어·영어 마켓 묶음도 같은 설정을 쓴다.
  assert.match(adminSidebarSource, /const navigationConfig = await getAdminSidebarNavigationConfig\(\)/)
  assert.doesNotMatch(adminSidebarSource, /getAdminSidebarNavigationConfig\('(english|korean)'\)/)
  assert.match(adminSidebarSource, /AdminSidebarClient/)
})

test('admin sidebar client expands subject groups and only subject menus carry the subject query', () => {
  assert.match(adminSidebarClientSource, /resolveAdminSidebarNavigationNodes/)
  assert.match(adminSidebarClientSource, /expandAdminSidebarSubjectGroups\(/)
  assert.match(adminSidebarClientSource, /aria-current=\{active \? 'page' : undefined\}/)
  assert.match(adminSidebarClientSource, /href=\{item\.subject \? withAdminWorkspaceSubject\(item\.href, item\.subject\) : item\.href\}/)
  // 사이드바 위쪽의 전역 과목 전환기는 없앴다
  assert.doesNotMatch(adminSidebarClientSource, /AdminWorkspaceSwitcher|현재 관리 대상/)
  assert.doesNotMatch(adminSidebarClientSource, /subjectScopedAdminHrefs/)
})

test('subject market group is drawn once per subject (korean then english) with subject-scoped items', () => {
  const nodes = resolveAdminSidebarNavigationNodes('korean', { items: ['/admin', '/admin/market/products', '/admin/orders'] })
  const expanded = expandAdminSidebarSubjectGroups(nodes, { korean: '국어', english: '영어' })
  const marketGroups = expanded.filter((node) => node.type === 'group' && node.labelKey === 'market')
  assert.deepEqual(marketGroups.map((node) => [node.id, node.name, node.subject]), [
    ['market:korean', '국어 문제마켓', 'korean'],
    ['market:english', '영어 문제마켓', 'english'],
  ])
  assert.ok(marketGroups.every((group) => group.items.every((item) => item.subject === group.subject)))
  const payments = expanded.find((node) => node.type === 'group' && node.id === 'payments')
  assert.ok(payments)
  assert.ok(payments.items.every((item) => item.subject === undefined))
  // 공통 묶음에는 과목별 메뉴가 섞이지 않는다
  for (const href of ADMIN_MARKET_MENU_HREFS) {
    assert.equal(payments.items.some((item) => item.href === href), false)
  }
})

test('menu management presents question bank entries as an admin sidebar group without changing storage shape', () => {
  assert.match(menuManagementSource, /관리자 패널 메뉴 순서/)
  assert.match(menuManagementSource, /resolveAdminSidebarNavigationNodes/)
  assert.match(menuManagementSource, /문제은행/)
  assert.match(menuManagementSource, /saveAdminSidebarNavigationConfigAction/)
  assert.match(menuManagementSource, /관리자 패널 순서 저장/)
  assert.match(menuManagementSource, /handleMoveAdminSidebarNode/)
  assert.match(menuManagementSource, /handleMoveAdminSidebarChild/)
  assert.match(menuManagementSource, /aria-label=\{`\$\{node\.name\} 대메뉴 위로 이동`\}/)
  assert.match(menuManagementSource, /aria-label=\{`\$\{node\.name\} \$\{item\.name\} 위로 이동`\}/)
})

test('문제마켓 상품 등록과 상품 관리는 별도 메뉴이고, 상품 관리는 등록 주소에서 함께 강조되지 않는다', () => {
  const defaults = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items
  assert.equal(defaults.indexOf('/admin/market/products/new') + 1, defaults.indexOf('/admin/market/products'))
  assert.ok(ADMIN_MARKET_MENU_HREFS.includes('/admin/market/products/new'))
  const items = resolveAdminSidebarMenuItems('korean')
  assert.equal(items.find((item) => item.href === '/admin/market/products/new')?.name, '문제마켓 상품 등록')
  const manage = items.find((item) => item.href === '/admin/market/products')
  assert.equal(manage?.name, '문제마켓 상품 관리')
  assert.equal(manage?.exact, true)
})

test('32번 회원권 메뉴는 주문·결제 묶음에 있고, 기본 순서는 쿠폰 다음이며 기본 이름은 회원권이다', () => {
  const defaults = DEFAULT_ADMIN_SIDEBAR_NAVIGATION_CONFIG.items
  assert.equal(defaults.indexOf('/admin/coupons') + 1, defaults.indexOf('/admin/passes'))
  assert.ok(ADMIN_PAYMENT_MENU_HREFS.includes('/admin/passes'))
  const item = resolveAdminSidebarMenuItems('korean').find((menu) => menu.href === '/admin/passes')
  assert.equal(item?.name, '회원권')
  assert.equal(item?.icon, 'idCard')
  const payments = resolveAdminSidebarNavigationNodes('korean').find((node) => node.type === 'group' && node.id === 'payments')
  assert.ok(payments?.items.some((menu) => menu.href === '/admin/passes'))
})
