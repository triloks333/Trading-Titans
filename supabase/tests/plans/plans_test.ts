import { assert, assertEquals, assertStringIncludes } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { close, sql } from "../orders/fake_supabase.ts";

for (const [k, v] of Object.entries({
  SUPABASE_URL: "http://x", SUPABASE_SERVICE_ROLE_KEY: "x", SUPABASE_ANON_KEY: "x",
  RAZORPAY_KEY_ID: "k", RAZORPAY_KEY_SECRET: "s", RAZORPAY_WEBHOOK_SECRET: "hook",
})) Deno.env.set(k, v);
Deno.env.delete("SUPABASE_DB_URL");

type Handler = (r: Request) => Promise<Response>;
const load = async (name: string): Promise<Handler> => {
  let h: Handler | null = null;
  // deno-lint-ignore no-explicit-any
  (Deno as any).serve = (f: Handler) => { h = f; };
  await import(`../../functions/${name}/index.ts`);
  return h!;
};
const order = await load("create-payment-order");
const webhook = await load("razorpay-webhook");
const winback = await load("winback-reminders");

// A Razorpay that remembers what it was asked.
let seq = 0;
// deno-lint-ignore no-explicit-any
const links = new Map<string, any>();
const calls: string[] = [];
globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const url = String(input), method = init?.method ?? "GET";
  const path = url.replace("https://api.razorpay.com/v1", "");
  calls.push(`${method} ${path}`);
  const reply = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status });
  if (path === "/orders") return reply({ id: `order_${++seq}` });
  if (path === "/payment_links") {
    const b = JSON.parse(String(init!.body)), id = `plink_${++seq}`;
    links.set(id, { id, status: "created", amount: b.amount, notes: b.notes, short_url: `https://rzp.io/${id}` });
    return reply(links.get(id));
  }
  const m = path.match(/^\/payment_links\/(\w+)(.*)$/);
  if (m && links.has(m[1])) {
    if (m[2] === "/cancel") links.get(m[1]).status = "cancelled";
    return reply(links.get(m[1]));
  }
  if (m) return reply({}, 500);
  throw new Error(`unexpected call ${url}`);
}) as typeof fetch;

const user = async (location = "india") => {
  const id = crypto.randomUUID();
  await sql("insert into profiles (id, name, email, location) values ($1, 'Asha', $2, $3)", [id, `${id}@t.in`, location]);
  return id;
};
const buy = async (uid: string, sku: string, extra = {}) => {
  const r = await order(new Request("http://x", { method: "POST", headers: { Authorization: `Bearer ${uid}` }, body: JSON.stringify({ sku, ...extra }) }));
  return { status: r.status, body: await r.json() };
};
const pay = async (orderId: string, amount: number, currency = "INR", event = "order.paid") => {
  const raw = JSON.stringify({ event, payload: { order: { entity: { id: orderId, amount_paid: amount, currency } } } });
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode("hook"), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = [...new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw)))].map((b) => b.toString(16).padStart(2, "0")).join("");
  const r = await webhook(new Request("http://x", { method: "POST", headers: { "X-Razorpay-Signature": sig }, body: raw }));
  assertEquals(r.status, 200, await r.clone().text());
};
const usage = async (uid: string) => (await sql("select set_config('t.uid', $1, false), my_plan_usage() u", [uid]))[0].u;
const daysLeft = (iso: string) => (new Date(iso).getTime() - Date.now()) / 86400000;
const near = (a: number, b: number) => assert(Math.abs(a - b) < 0.01, `${a} is not ${b}`);
const opts = { sanitizeResources: false, sanitizeOps: false };

Deno.test({ name: "every pack on sale costs under Rs 100, and that is what checkout charges", ...opts, async fn() {
  const rows = await sql("select sku, price_paise p, price_usd_cents c from plan_catalogue where is_active");
  assertEquals(Object.fromEntries(rows.map((r: { sku: string; p: number }) => [r.sku, r.p])), {
    pro_trial_week: 100, pro_week: 2900, topup_mini: 2900, topup_boost: 4900, topup_plus: 7900, topup_max: 9900, pro_monthly: 5900, titan_monthly: 9900,
  });
  for (const r of rows) {
    assertEquals((await buy(await user(), r.sku)).body.amountPaise, r.p, r.sku);
    if (r.c) assertEquals((await buy(await user("outside_india"), r.sku)).body.amountPaise, r.c, r.sku);
  }
  assertEquals((await buy(await user(), "titan_annual")).status, 404);
} });

Deno.test({ name: "buying the running plan again adds 30 days and its demo cash", ...opts, async fn() {
  const u = await user();
  const a = await buy(u, "pro_monthly", { recurring: true });
  assertEquals(a.body.isPrepaidOrder, true, "there is no recurring path any more");
  await pay(a.body.orderId, 5900);
  near(daysLeft((await usage(u)).plan_ends_at), 30);

  const b = await buy(u, "pro_monthly");
  assertEquals(b.status, 200);
  await pay(b.body.orderId, 5900);
  await pay(b.body.orderId, 5900, "INR", "payment.captured"); // Razorpay sends both
  const now = await usage(u);
  near(daysLeft(now.plan_ends_at), 60);
  assertEquals(now.tier, "pro");
  assertEquals((await sql("select wallet_balance::int w from profiles where id = $1", [u]))[0].w, 100000);
} });

Deno.test({ name: "a 7-day pass is not a plan, and its days are kept when Pro is bought", ...opts, async fn() {
  const u = await user();
  await pay((await buy(u, "pro_trial_week")).body.orderId, 100);
  const pass = await usage(u);
  assertEquals(pass.plan_ends_at, null);
  near(daysLeft(pass.pass_ends_at), 7);
  assertEquals((await buy(u, "pro_week")).status, 409, "no pass on top of a pass");
  const again = await buy(u, "pro_trial_week");
  assertEquals(again.status, 409);
  assert(!again.body.error.includes("29"), again.body.error);
  await pay((await buy(u, "pro_monthly")).body.orderId, 5900);
  near(daysLeft((await usage(u)).plan_ends_at), 37);
} });

Deno.test({ name: "Pro can move up to Titan; Titan cannot buy Pro", ...opts, async fn() {
  const u = await user();
  await pay((await buy(u, "pro_monthly")).body.orderId, 5900);
  await pay((await buy(u, "titan_monthly")).body.orderId, 9900);
  const now = await usage(u);
  assertEquals(now.tier, "titan");
  near(daysLeft(now.plan_ends_at), 30);
  assertEquals((await buy(u, "pro_monthly")).status, 409);
  assertEquals((await buy(u, "titan_monthly")).status, 200);
} });

Deno.test({ name: "the day-before reminder quotes today's price, once, for the last end date", ...opts, async fn() {
  await sql("delete from notifications");
  await sql("delete from subscriptions");
  const add = (u: string, sku: string, tier: string, hours: number) =>
    sql("insert into subscriptions (user_id, sku, tier, status, current_period_end) values ($1, $2, $3, 'active', now() + make_interval(hours => $4))", [u, sku, tier, hours]);
  const [pro, extended, later, pass, abroad] = [await user(), await user(), await user(), await user(), await user("outside_india")];
  await add(pro, "pro_monthly", "pro", 36);
  await add(extended, "pro_monthly", "pro", 36);
  await add(extended, "pro_monthly", "pro", 36 + 720);
  await add(later, "titan_monthly", "titan", 60);
  await add(pass, "pro_trial_week", "pro", 30);
  await add(abroad, "titan_monthly", "titan", 36);
  assertEquals((await sql("select rp_plan_ending() n"))[0].n, 3);
  const got = Object.fromEntries((await sql("select user_id, title, body from notifications")).map((r: { user_id: string }) => [r.user_id, r]));
  assertStringIncludes(got[pro].title, "Your Pro plan ends on");
  assertEquals(got[pro].body, "Get Pro for 30 more days for ₹59. Nothing is charged by itself.");
  assertStringIncludes(got[pass].title, "Your 7-day Pro pass ends on");
  assertEquals(got[abroad].body, "Get Titan for 30 more days. Nothing is charged by itself.");
} });

Deno.test({ name: "win-back never sends or leaves open an old-price link", ...opts, async fn() {
  for (const t of ["payment_orders", "subscriptions", "notifications", "winback_reminder_log"]) await sql(`delete from ${t}`);
  const old = async (sku: string, amount: number, link: string | null) => {
    const u = await user();
    await sql("insert into payment_orders (user_id, sku, kind, amount_paise, currency, status) values ($1, $2, 'x', $3, 'INR', 'created')", [u, sku, amount]);
    if (link) {
      links.set(link, { id: link, status: "created", amount });
      await sql("insert into winback_reminder_log (user_id, email, sku, payment_link_id, short_url, last_sent_at) values ($1, 'a@b.c', $2, $3, 'https://rzp.io/old', now() - interval '6 days')", [u, sku, link]);
    }
    return u;
  };
  const max = await old("topup_max", 99900, "plink_max");
  const mini = await old("topup_mini", 2900, "plink_mini");
  const annual = await old("titan_annual", 599900, "plink_annual");
  const week = await old("pro_week", 2900, null);
  const stuck = await old("topup_boost", 19900, "plink_stuck");
  links.delete("plink_stuck"); // Razorpay errors for this one

  const run = async (b: unknown) => await (await winback(new Request("http://x", { method: "POST", body: JSON.stringify(b) }))).json();
  const cleared = await run({ links_only: true });
  assertEquals([cleared.checked, cleared.stale_cancelled, cleared.could_not_check], [4, 2, 1]);
  assertEquals([links.get("plink_max").status, links.get("plink_annual").status, links.get("plink_mini").status], ["cancelled", "cancelled", "created"]);
  assertEquals((await sql("select count(*)::int n from notifications"))[0].n, 0, "links_only messages nobody");

  await run({});
  const log = Object.fromEntries((await sql("select * from winback_reminder_log")).map((r: { user_id: string }) => [r.user_id, r]));
  assertEquals(links.get(log[max].payment_link_id).amount, 9900);
  assertEquals(log[mini].payment_link_id, "plink_mini");
  assertEquals([log[annual].sku, links.get(log[annual].payment_link_id).amount], ["titan_monthly", 9900]);
  assertEquals([log[week].sku, links.get(log[week].payment_link_id).amount], ["pro_monthly", 5900]);
  const notes = await sql("select user_id, title, body, action_data from notifications");
  assertEquals(notes.length, 4);
  assert(!notes.some((n: { user_id: string }) => n.user_id === stuck), "held back until its link can be checked");
  assert(!JSON.stringify(notes).includes("149"));
} });

Deno.test({ name: "close", ...opts, fn: () => close() });
