/*
 * Opens the Plans page as a signed-in user, with sample plans, and fails if it
 * throws or leaves a plan out. Run with `npm run check:plans`.
 *
 * It exists because the type checker, the build and a visit while signed out all
 * passed on a version that went blank for everyone signed in (2 Jan 2027).
 * Renders on the server with Vite, so it needs no browser, account or network.
 */
import assert from 'node:assert/strict'
import { createServer } from 'vite'
import { createElement as h } from 'react'
import { renderToStaticMarkup } from 'react-dom/server'
import { MemoryRouter } from 'react-router-dom'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'

globalThis.window = { location: { search: '', origin: 'http://localhost' }, localStorage: { getItem: () => null } }

// A signed-in user, in place of the real provider, which needs a session.
const fakeAuth = {
  name: 'fake-auth',
  enforce: 'pre',
  resolveId: (id) => (/(^@|\/src)\/lib\/auth$/.test(id) ? '\0fake-auth' : null),
  load: (id) => (id === '\0fake-auth' ? 'export const useAuth = () => globalThis.__auth' : null),
}

const plan = (sku, kind, tier, billing_interval, price_paise, price_usd_cents) => ({
  sku, kind, tier, billing_interval, price_paise, price_usd_cents,
  title: `Title ${sku}`, cash_grant: 50000, monthly_stipend: 50000, perks: ['One perk'],
  sort_order: 1, is_active: true,
})
const topup = plan('topup_mini', 'one_time', 'topup', null, 2900, 49)
const pro = plan('pro_monthly', 'subscription', 'pro', 'monthly', 5900, 69)
const titan = plan('titan_monthly', 'subscription', 'titan', 'monthly', 9900, 99)
const week = plan('pro_week', 'subscription', 'pro', 'weekly', 2900, null)
const proYear = plan('pro_annual', 'subscription', 'pro', 'annual', 49900, 599)

const server = await createServer({
  plugins: [fakeAuth],
  server: { middlewareMode: true, hmr: false, ws: false },
  appType: 'custom',
  logLevel: 'error',
  optimizeDeps: { noDiscovery: true },
})

try {
  const { Plans } = await server.ssrLoadModule('/src/pages/Plans.tsx')

  const open = ({ plans, tier = 'free', location = 'india', search = '' }) => {
    window.location.search = search
    globalThis.__auth = {
      session: { user: { id: 'u1', user_metadata: {} } },
      profile: { id: 'u1', email: 'a@example.com', name: 'A', phone: null, location },
      isGuest: false,
      refreshProfile: async () => {},
    }
    const client = new QueryClient()
    client.setQueryData(['plan-catalogue'], plans)
    client.setQueryData(['user-tiers', 'u1'], { u1: tier })
    return renderToStaticMarkup(
      h(QueryClientProvider, { client }, h(MemoryRouter, null, h(Plans))),
    )
  }

  const now = [topup, pro, titan, week]
  for (const tier of ['free', 'pro', 'titan']) {
    const page = open({ plans: now, tier })
    for (const text of ['Title topup_mini', 'Title pro_monthly', 'Title titan_monthly', '₹29', '₹59', '₹99']) {
      assert.ok(page.includes(text), `${tier}: "${text}" is missing`)
    }
    assert.ok(!page.includes('Title pro_week'), 'the 7-day pass is not sold here')
    assert.ok(!page.includes('>annual'), 'no yearly switch while yearly is off sale')
  }

  // An old link to a yearly plan still shows the 30-day plans.
  assert.ok(open({ plans: now, search: '?sku=pro_annual' }).includes('Title pro_monthly'))
  assert.ok(open({ plans: now, location: 'outside_india' }).includes('$0.69'))

  const yearly = open({ plans: [...now, proYear], search: '?sku=pro_annual' })
  assert.ok(yearly.includes('Title pro_annual') && !yearly.includes('Title pro_monthly'))

  open({ plans: [] })
  console.log('plans page: all checks passed')
} finally {
  await server.close()
}
