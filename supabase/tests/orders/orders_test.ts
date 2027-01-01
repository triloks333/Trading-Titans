// Runs the real place-order, modify-order and execute-pending-orders handlers
// against a throwaway Postgres. Only the network and the clock gate are faked.
import { close, sql } from "./fake_supabase.ts";
import { handlers } from "./fake_serve.ts";

Deno.env.set("SUPABASE_URL", "http://fake"); Deno.env.set("SUPABASE_SERVICE_ROLE_KEY", "s"); Deno.env.set("SUPABASE_ANON_KEY", "a");
(Deno as any).serve = (h: any) => { handlers.push(h); };
await import("../../functions/place-order/index.ts"); const place = handlers.at(-1)!;
await import("../../functions/execute-pending-orders/index.ts"); const engine = handlers.at(-1)!;
await import("../../functions/modify-order/index.ts"); const modify = handlers.at(-1)!;

const prices: Record<string, number> = {};
let open = false; // whether place-order's hand-off to the engine fills anything
globalThis.fetch = (async (input: any) => {
  const u = new URL(String(input));
  if (u.pathname.endsWith("/market-quote")) return Response.json({ price: prices[u.searchParams.get("symbol")!], name: "x" });
  if (u.pathname.endsWith("/execute-pending-orders")) return open ? run(u.searchParams.get("user")!) : Response.json({});
  return Response.json({ chart: { result: [{ meta: { regularMarketPrice: 80 } }] } }); // any FX feed: 80
}) as any;

const run = (user?: string) => engine(new Request(`http://fake/e?commit=1&force=1${user ? `&user=${user}` : ""}`));
const setPrice = async (s: string, p: number, market = "stock") => {
  prices[s] = p;
  await sql("insert into quotes_cache(symbol,market,price) values($1,$2,$3) on conflict(symbol,market) do update set price=excluded.price, updated_at=now()", [s, market, p]);
};
const newUser = async (cash: number) => { const u = crypto.randomUUID(); await sql("insert into profiles(id,wallet_balance) values($1,$2)", [u, cash]); return u; };
const hold = (u: string, s: string, q: number, avg = 100) => sql("insert into holdings(user_id,symbol,market,quantity,avg_price,instrument_type) values($1,$2,'stock',$3,$4,'EQUITY')", [u, s, q, avg]);
const call = async (h: any, u: string, body: any) => {
  const r = await h(new Request("http://fake/f", { method: "POST", headers: { Authorization: `Bearer ${u}` }, body: JSON.stringify(body) }));
  return { http: r.status, ...(await r.json()) };
};
const buy = (u: string, x: any = {}) => call(place, u, { symbol: "ABC", market: "stock", side: "buy", quantity: 1, isMarket: true, price: prices.ABC, ...x });
const order = async (id: string) => (await sql("select status, quantity::float q, price::float p, total::float t, total_charges::float c, waiting_reason w, triggered_at tr, order_amount::float a, trigger_price::float tp, reserved_inr::float r from orders where id=$1", [id]))[0];
const cash = async (u: string) => (await sql("select wallet_balance::float w from profiles where id=$1", [u]))[0].w;
const held = async (u: string, s = "ABC") => (await sql("select quantity::float q from holdings where user_id=$1 and symbol=$2", [u, s]))[0]?.q ?? 0;
const ok = (c: unknown, m: string) => { if (!c) throw new Error(m); };
const near = (a: number, b: number, m: string, tol = 0.02) => ok(Math.abs(a - b) <= tol, `${m}: ${a} vs ${b}`);
const t = (name: string, fn: () => Promise<void>) => Deno.test({ name, sanitizeOps: false, sanitizeResources: false, fn: async () => { open = false; await sql("delete from notifications; "); await sql("update orders set status='cancelled' where status='pending'"); await fn(); } });

t("sell stop-loss sleeps, then sells at the market price", async () => {
  await setPrice("ABC", 100); const u = await newUser(0); await hold(u, "ABC", 5);
  const r = await call(place, u, { symbol: "ABC", side: "sell", quantity: 5, isMarket: true, triggerPrice: 95 });
  ok(r.status === "pending", JSON.stringify(r));
  await run(); ok((await order(r.order_id)).status === "pending", "fired too early");
  await setPrice("ABC", 94); await run();
  const o = await order(r.order_id);
  ok(o.status === "executed" && o.p === 94, JSON.stringify(o)); ok(await held(u) === 0, "still held");
  near(await cash(u), 5 * 94 - o.c, "cash");
});
t("SL waits for its limit after the trigger, and never fills below it", async () => {
  await setPrice("ABC", 100); const u = await newUser(0); await hold(u, "ABC", 1);
  const r = await call(place, u, { symbol: "ABC", side: "sell", quantity: 1, isMarket: false, price: 94, triggerPrice: 95 });
  await setPrice("ABC", 90); await run();
  let o = await order(r.order_id); ok(o.status === "pending" && o.tr, JSON.stringify(o));
  await setPrice("ABC", 96); await run(); o = await order(r.order_id); ok(o.status === "executed" && o.p >= 94, JSON.stringify(o));
});
t("stop-loss refusals: nothing held, too many, wrong side of the price, F&O", async () => {
  await setPrice("ABC", 100); const u = await newUser(1000);
  const s = (x: any) => call(place, u, { symbol: "ABC", side: "sell", quantity: 1, isMarket: true, triggerPrice: 95, ...x });
  ok((await s({})).http === 400, "nothing held"); await hold(u, "ABC", 2);
  ok((await s({ quantity: 3 })).http === 400, "too many"); ok((await s({ triggerPrice: 101 })).http === 400, "above price");
  ok((await s({ isMarket: false, price: 97 })).http === 400, "limit above trigger");
  ok((await s({ instrumentType: "FUTURE", expiryDate: "2099-01-01" })).http === 400, "F&O");
});
t("a stop-loss left behind after selling is cancelled, never opens a short", async () => {
  await setPrice("ABC", 100); const u = await newUser(0); await hold(u, "ABC", 5);
  const r = await call(place, u, { symbol: "ABC", side: "sell", quantity: 5, isMarket: true, triggerPrice: 95 });
  await sql("delete from holdings where user_id=$1", [u]); await setPrice("ABC", 90); await run();
  ok((await order(r.order_id)).status === "cancelled", "not cancelled"); ok(await held(u) === 0, "opened a short");
});
t("a stop-loss for more than is left sells only what is left", async () => {
  await setPrice("ABC", 100); const u = await newUser(0); await hold(u, "ABC", 5);
  const r = await call(place, u, { symbol: "ABC", side: "sell", quantity: 5, isMarket: true, triggerPrice: 95 });
  await sql("update holdings set quantity=2 where user_id=$1", [u]); await setPrice("ABC", 90); await run();
  const o = await order(r.order_id); ok(o.status === "executed" && o.q === 2 && o.t === 180, JSON.stringify(o));
  near(await cash(u), 180 - o.c, "cash");
});
t("the same share sold three times overnight is sold once, never shorted", async () => {
  await setPrice("ABC", 100); const u = await newUser(1000); await hold(u, "ABC", 1); const ids: string[] = [];
  for (const k of ["s1", "s2", "s3"]) ids.push((await call(place, u, { symbol: "ABC", side: "sell", quantity: 1, isMarket: true, price: 100, clientOrderId: k })).order_id);
  await run(); await run();
  const s = (await Promise.all(ids.map(order))).map((o) => o.status).sort().join();
  ok(s === "cancelled,cancelled,executed", s); ok(await held(u) === 0, "opened a short");
});
t("a short is still opened on purpose, and a repeat buy to close it never goes long", async () => {
  await setPrice("ABC", 100); const u = await newUser(1000);
  const go = (side: string, quantity: number, k: string) => call(place, u, { symbol: "ABC", side, quantity, isMarket: true, price: 100, clientOrderId: k });
  await hold(u, "ABC", 1); await go("sell", 3, "a"); await run(); ok(await held(u) === -2, `sell past the holding: ${await held(u)}`);
  const v = await newUser(1000); const w = (side: string, k: string) => call(place, v, { symbol: "ABC", side, quantity: 1, isMarket: true, price: 100, clientOrderId: k });
  await w("sell", "b"); await run(); ok(await held(v) === -1, "short not opened");
  await w("buy", "c"); await w("buy", "d"); await run(); await run(); ok(await held(v) === 0, `after closing: ${await held(v)}`);
});
t("buy by amount: whole wallet, part share, still fits after an overnight jump", async () => {
  await setPrice("ABC", 1300); const u = await newUser(1100);
  const r = await buy(u, { amount: 1100, quantity: 0.8 }); ok(r.status === "pending", JSON.stringify(r));
  await setPrice("ABC", 1400); await run();
  const o = await order(r.order_id); ok(o.status === "executed" && o.q < 1 && o.q > 0.78, JSON.stringify(o));
  near(await held(u), o.q, "held", 1e-9); const left = await cash(u); ok(left >= 0 && left < 0.05, `left ${left}`);
  ok((await buy(u, { amount: 50 })).http === 400, "under the minimum");
  // and the part share can be sold again
  const s = await call(place, u, { symbol: "ABC", side: "sell", quantity: o.q, isMarket: true, isExitOrder: true });
  await run(); ok((await order(s.order_id)).status === "executed" && await held(u) === 0, "part share not sold");
});
t("the same order sent four times at once is stored once", async () => {
  await setPrice("ABC", 100); const u = await newUser(1100);
  const legacy = await Promise.all([1, 2, 3, 4].map(() => buy(u)));
  ok(new Set(legacy.map((r) => r.order_id)).size === 1, JSON.stringify(legacy));
  const v = await newUser(1100);
  const ids = await Promise.all([1, 2, 3].map(() => buy(v, { clientOrderId: "k1" })));
  ok(new Set(ids.map((r) => r.order_id)).size === 1, "client id");
  ok((await buy(v, { clientOrderId: "k2" })).order_id !== ids[0].order_id, "a second order on purpose must go in");
});
t("cash promised to a waiting order is not promised twice", async () => {
  await setPrice("ABC", 700); const u = await newUser(1100);
  ok((await buy(u, { clientOrderId: "a" })).status === "pending", "first");
  const r = await buy(u, { clientOrderId: "b" }); ok(r.http === 400 && /Insufficient.*set aside/.test(r.error), JSON.stringify(r));
});
t("short of cash at the open: waits, says so once, fills after a top-up", async () => {
  await setPrice("ABC", 1000); const u = await newUser(1100); const r = await buy(u);
  await setPrice("ABC", 1200); await run(); await run();
  ok((await order(r.order_id)).w === "insufficient_funds", "reason");
  ok((await sql("select 1 from notifications where user_id=$1 and title='Order waiting for cash'", [u])).length === 1, "one notice");
  await sql("update profiles set wallet_balance=5000 where id=$1", [u]); await run();
  ok((await order(r.order_id)).status === "executed", "after top-up");
});
t("US order: needs rupees at today's rate, and fills in rupees", async () => {
  await setPrice("USX", 10, "us_stock"); const poor = await newUser(300), u = await newUser(5000);
  const x = { symbol: "USX", market: "us_stock", price: 10 };
  ok((await buy(poor, x)).http === 400, "$10 is not Rs 10");
  const r = await buy(u, x); await run(); const o = await order(r.order_id);
  ok(o.status === "executed" && o.p > 500, JSON.stringify(o)); near(await cash(u), 5000 - o.t, "cash");
});
t("the daily sweep leaves waiting orders alone and clears ended contracts", async () => {
  await setPrice("ABC", 100); await setPrice("USX", 10, "us_stock"); const u = await newUser(5000);
  const a = await buy(u), b = await buy(u, { symbol: "USX", market: "us_stock", price: 10 });
  const f = (await sql("insert into orders(user_id,symbol,market,side,quantity,price,total,status,instrument_type,expiry_date) values($1,'F','stock','buy',1,1,1,'pending','FUTURE','2020-01-30') returning id", [u]))[0].id;
  await sql("select expire_pending_stock_orders()");
  ok((await order(a.order_id)).status === "pending" && (await order(b.order_id)).status === "pending", "swept"); ok((await order(f)).status === "cancelled", "contract");
  ok((await sql("select 1 from cron.job")).length === 2, "old jobs still scheduled");
});
t("two runs at once keep the wallet right", async () => {
  await setPrice("ABC", 100); const u = await newUser(10000); const ids: string[] = [];
  for (let i = 0; i < 6; i++) ids.push((await buy(u, { clientOrderId: `r${i}` })).order_id);
  await Promise.all([run(u), run(u), run()]); await run();
  let spent = 0; for (const i of ids) { const o = await order(i); ok(o.status === "executed", o.status); spent += o.t + o.c; }
  near(await cash(u), 10000 - spent, "cash"); ok(await held(u) === 6, "held");
});
t("market open: an order fills straight away", async () => {
  await setPrice("ABC", 100); const u = await newUser(1000); open = true;
  ok((await buy(u)).status === "executed", "not filled");
});
t("changing a stop-loss and an amount order", async () => {
  await setPrice("ABC", 100); const u = await newUser(1000); await hold(u, "ABC", 2);
  const s = await call(place, u, { symbol: "ABC", side: "sell", quantity: 2, isMarket: true, triggerPrice: 95 });
  ok((await call(modify, u, { orderId: s.order_id, triggerPrice: 105 })).http === 400, "above price");
  ok((await call(modify, u, { orderId: s.order_id, triggerPrice: 90 })).ok, "lower it"); ok((await order(s.order_id)).tp === 90, "trigger");
  const a = await buy(u, { amount: 500 });
  ok((await call(modify, u, { orderId: a.order_id, amount: 2000 })).http === 400, "over the wallet");
  ok((await call(modify, u, { orderId: a.order_id, amount: 800 })).ok, "raise"); const o = await order(a.order_id); ok(o.a === 800 && o.r === 800, JSON.stringify(o));
  ok((await call(modify, u, { orderId: a.order_id, quantity: 3 })).ok, "to shares"); const p = await order(a.order_id); ok(p.a === null && p.q === 3 && p.r > 300 && p.r < 305, JSON.stringify(p));
});
t("holidays stop US fills on New York's date", async () => {
  await setPrice("USX", 1, "us_stock"); const u = await newUser(5000); const r = await buy(u, { symbol: "USX", market: "us_stock", price: 1 });
  await sql("insert into market_holidays values('us_stock',(now() at time zone 'America/New_York')::date,'t') on conflict do nothing"); await run();
  ok((await order(r.order_id)).status === "pending", "filled on a holiday"); await sql("delete from market_holidays where name='t'");
});
// NSE's own numbers for WIPRO on 21 Dec 2026, eight days before expiry.
const istDay = (plus: number) => new Date(Date.now() + 5.5 * 3600e3 + plus * 86400e3).toISOString().slice(0, 10);
const nseClose = async (s: string, strike: number, type: string, close: number, traded = 1, underlying: number | null = null) => {
  await sql(`insert into nse_fo_bhavcopy(symbol,expiry_date,strike_price,option_type,trading_symbol,close_price,volume_value,trading_date,underlying_price)
    values($1,$2,$3,$4,$5,$6,$7,$8,$9)`, [s, istDay(7), strike, type, `${s}${strike}${type}`, close, traded, istDay(-1), underlying]);
};
/** What app 2.1.4 and newer does before it shows an option's price. */
const openInNewApp = (u: string, s: string) => sql("with me as materialized (select set_config('request.jwt.claim.sub', $1, true) id) select option_vols($2) from me where id is not null", [u, s]);
const optionFill = async (s: string, strike: number, type: string, newApp = true, u = "") => {
  u ||= await newUser(1e6);
  if (newApp) await openInNewApp(u, s);
  await sql(`insert into orders(user_id,symbol,market,side,quantity,price,total,status,instrument_type,strike_price,option_type,expiry_date)
    values($1,$2,'stock','buy',3000,1,3000,'pending','OPTION',$3,$4,$5)`, [u, `${s}-${istDay(7)}-${strike}-${type}`, strike, type, istDay(7)]);
  await run(u);
  return (await sql("select price::float p from orders where user_id=$1 and status='executed' order by created_at desc limit 1", [u]))[0]?.p;
};
const chain = async (s: string, underlying: number | null) => {
  await nseClose(s, 0, "", 188.97, 1, underlying);
  await nseClose(s, 177.5, "PE", 0.24, 1, underlying); await nseClose(s, 190, "CE", 2.14, 1, underlying); await nseClose(s, 205, "CE", 0.23, 1, underlying);
  await nseClose(s, 172.5, "CE", 29.5, 0, underlying); await nseClose(s, 217.5, "CE", 9, 0, underlying); // stale: did not trade
};
t("options: with the flag off the price is the old flat-volatility one", async () => {
  await chain("OFF", 189.6); await setPrice("OFF", 188.7);
  ok(await optionFill("OFF", 205, "CE") === 0.05, "changed with the flag off");
});
t("options: with the flag on an order fills near the NSE price and moves with the share", async () => {
  await sql("update app_flags set enabled = true where key = 'option_vols_enabled'");
  await chain("WIP", 189.6); await setPrice("WIP", 188.7);
  const call205 = await optionFill("WIP", 205, "CE"), put = await optionFill("WIP", 177.5, "PE");
  ok(call205 > 0.12 && call205 < 0.23, `205 call ${call205}`); ok(put > 0.12 && put < 0.35, `177.5 put ${put}`);
  await setPrice("WIP", 189.6); near(await optionFill("WIP", 190, "CE"), 2.14, "at the money", 0.25);
  await setPrice("WIP", 192); ok(await optionFill("WIP", 205, "CE") > call205, "did not move with the share");
});
t("options: an app older than 2.1.4 fills at the flat price it shows, and moves over on updating", async () => {
  await chain("AGE", 189.6); await setPrice("AGE", 188.7);
  const u = await newUser(1e6);
  ok(await optionFill("AGE", 205, "CE", false, u) === 0.05, "old app got a price it never showed");
  ok(await optionFill("AGE", 205, "CE", true, u) > 0.12, "still flat after updating");
  ok(await optionFill("AGE", 205, "CE", false) === 0.05, "one person's update changed another's price");
});
t("options: opening one while the flag is off does not move a person to the new price", async () => {
  await sql("update app_flags set enabled = false where key = 'option_vols_enabled'");
  const u = await newUser(1e6); await openInNewApp(u, "AGE");
  await sql("update app_flags set enabled = true where key = 'option_vols_enabled'");
  ok(await optionFill("AGE", 205, "CE", false, u) === 0.05, "moved too early");
});
t("options: strikes that did not trade are ignored, and older files without a share price still work", async () => {
  await chain("OLD", null);
  const v = (await sql("select option_vols('OLD') v"))[0].v;
  ok(v.map((x: any) => x.k).join() === "177.5,190,205", JSON.stringify(v)); ok(v.every((x: any) => x.v > 0.15 && x.v < 0.6), JSON.stringify(v));
  ok((await sql("select option_vols('NOPE') v"))[0].v.length === 0, "unknown underlying");
});
Deno.test({ name: "close", sanitizeOps: false, sanitizeResources: false, fn: close });
