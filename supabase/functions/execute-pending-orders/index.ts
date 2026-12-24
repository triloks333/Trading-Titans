import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";
import { COMMODITY_MARKET, US_MARKET, getUsdInrRate, getPkrInrRate, getEurInrRate, isCommodityOpen, isUsMarketOpen } from "../_shared/us_market.ts";
import { isRestingLimit, resolveFillPrice } from "../_shared/fill_price.ts";
import { chargesFor, quantityForAmount } from "../_shared/charges.ts";
import { stopReached } from "../_shared/stop_order.ts";
import { pickLotSize } from "../_shared/lot_size.ts";
import { loadVols, pickVol } from "../_shared/option_vol.ts";
import { cryptoUnderlying } from "../_shared/crypto_symbol.ts";
// Session window lives in _shared so the four functions that gate on it cannot
// drift apart again; the old inline copy closed at 15:15 instead of 15:30.
import { isStockOpen } from "../_shared/market_hours.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;

/// How old a `quotes_cache` row may be and still be used to price a fill.
///
/// `refresh-quotes` rewrites open-market symbols every ~18s and its cron ticks
/// every minute, so a healthy row is under ~80s old. 10 minutes leaves generous
/// headroom for a few failed upstream passes while still refusing the multi-hour
/// and multi-day rows that orphaned cache entries accumulate.
///
/// ponytail: one flat threshold for every market, rather than per-market tuning.
/// The ceiling is that a market with a genuinely slower feed would be treated as
/// stale; the upgrade path is a per-market map keyed the same way as `priceMap`.
/// Safe today because the per-order `market_closed` check runs BEFORE this one,
/// so a closed market's frozen quotes never reach it.
const MAX_QUOTE_AGE_MS = 10 * 60 * 1000;

function json(b: unknown, s = 200) { return new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } }); }

function isPakistanMarketOpen(): boolean {
  const pkt = new Date(Date.now() + 5 * 3600 * 1000);
  const day = pkt.getUTCDay();
  if (day === 0 || day === 6) return false;
  const minutes = pkt.getUTCHours() * 60 + pkt.getUTCMinutes();
  return minutes >= 555 && minutes < 930;
}

function isItalyMarketOpen(): boolean {
  const cet = new Date(Date.now() + 2 * 3600 * 1000);
  const day = cet.getUTCDay();
  if (day === 0 || day === 6) return false;
  const minutes = cet.getUTCHours() * 60 + cet.getUTCMinutes();
  return minutes >= 540 && minutes < 1050;
}

function isMarketOpen(market: string): boolean {
  if (market === "crypto") return true;
  if (market === US_MARKET) return isUsMarketOpen();
  if (market === COMMODITY_MARKET) return isCommodityOpen();
  if (market === "pakistan_stock") return isPakistanMarketOpen();
  if (market === "italy_stock") return isItalyMarketOpen();
  return isStockOpen();
}

function extractUnderlying(symbolRaw: string): string {
  let s = (symbolRaw || "").toUpperCase().trim();
  if (s.startsWith("NSE:")) s = s.slice(4);
  if (s.startsWith("BSE:")) s = s.slice(4);
  s = s.replace("-EQ-", "-");
  if (s.endsWith("-EQ")) s = s.slice(0, -3);
  if (s.includes(" ")) s = s.split(" ")[0];
  if (s.includes("-")) s = s.split("-")[0];
  if (s === "^NSEI" || s === "NSEI" || s === "NIFTY50") return "NIFTY";
  if (s === "^NSEBANK" || s === "NSEBANK") return "BANKNIFTY";
  if (s === "^BSESN" || s === "SENSEX") return "SENSEX";
  const m = s.match(/\d/); if (m && (m.index ?? 0) > 0) s = s.slice(0, m.index);
  return s;
}

function nCDF(x: number): number { const t = 1 / (1 + 0.2316419 * Math.abs(x)); const d = 0.3989422804 * Math.exp(-x * x / 2); const p = d * t * (0.31938153 + t * (-0.356563782 + t * (1.781477937 + t * (-1.821255978 + t * 1.330274429)))); return x >= 0 ? 1 - p : p; }
function bs(opt: string, spot: number, strike: number, T: number, sig: number): number {
  if (spot <= 0 || strike <= 0) return 0.05;
  const intrinsic = opt === "CE" ? Math.max(0, spot - strike) : Math.max(0, strike - spot);
  if (T <= 0) return Math.max(0.05, Math.round(intrinsic * 100) / 100);
  const r = 0.065;
  const d1 = (Math.log(spot / strike) + (r + 0.5 * sig * sig) * T) / (sig * Math.sqrt(T));
  const d2 = d1 - sig * Math.sqrt(T);
  let p;
  if (opt === "CE") p = spot * nCDF(d1) - strike * Math.exp(-r * T) * nCDF(d2);
  else p = strike * Math.exp(-r * T) * nCDF(-d2) - spot * nCDF(-d1);
  return Math.max(0.05, Math.max(intrinsic, Math.round(p * 100) / 100));
}
function optionPremium(opt: string, spot: number, strike: number, days: number, vol: number): number { return bs(opt, spot, strike, Math.max(0.0001, days) / 365, vol); }
function futurePrice(spot: number, days: number): number { if (spot <= 0 || days <= 0) return spot; return spot * (1 + 0.065 * (days / 365)); }
function daysToExpiry(e: string | null): number | null {
  if (!e || e === "PERPETUAL") return null;
  // If e is "YYYY-MM-DD", treat expiry at 15:30 IST (10:00 UTC) market close
  const isoStr = e.includes("T") ? e : `${e}T15:30:00+05:30`;
  const ms = new Date(isoStr).getTime() - Date.now();
  return Number.isNaN(ms) ? null : ms / 86400000;
}

// Resolve the contract lot size. Prefer the contract whose expiry matches the
// ORDER's expiry (exact date, then year-month) because an underlying can have
// multiple active expiries with DIFFERENT lot sizes (e.g. HDFCBANK Jun=550,
// Jul=650). Falling back to an arbitrary first row silently produced a wrong
// lot, which made trunc(qty/lot)=0 and dropped the whole position.
async function getLotSize(supabase: any, symbol: string, expiryDate?: string | null): Promise<number> {
  const underlying = extractUnderlying(symbol);
  // The ORDER BY is load-bearing, not cosmetic: the pick below takes the first
  // matching row, and without an ordering Postgres was free to return the
  // colliding siblings (see _shared/lot_size.ts) in any order, so the same
  // contract could resolve to a different lot size between runs.
  const { data } = await supabase
    .from("instruments")
    .select("symbol, expiry_date, lot_size")
    .in("instrument_type", ["OPTION", "FUTURE"])
    .like("symbol", `NSE:${underlying}%`)
    .order("expiry_date", { ascending: true })
    .order("symbol", { ascending: true });
  return pickLotSize(data ?? [], underlying, symbol, expiryDate);
}

serve(async (req) => {
  let releaseLeases = async () => {};
  try {
    const url = new URL(req.url);
    const force = url.searchParams.get("force") === "1";
    const commit = url.searchParams.get("commit") === "1";
    const onlyUser = url.searchParams.get("user");
    const supabase = createClient(SUPABASE_URL, SERVICE_ROLE);

    const cfgRow = await supabase.from("charge_configurations").select("id, config").order("effective_from", { ascending: false }).limit(1).maybeSingle();
    const chargeConfigId = cfgRow.data?.id ?? null;
    const cfg = (cfgRow.data?.config ?? {}) as Record<string, number>;

    // Oldest first, grouped by user so one user's lease covers all their orders.
    let q = supabase.from("orders").select("*").eq("status", "pending").order("user_id").order("created_at");
    if (onlyUser) q = q.eq("user_id", onlyUser);
    const { data: pending, error } = await q;
    if (error) return json({ error: error.message }, 500);
    if (!pending || pending.length === 0) return json({ pending: 0, executed: 0, report: [] });

    const { data: cacheRows } = await supabase.from("quotes_cache").select("symbol, market, price, updated_at, source");
    const priceMap = new Map<string, { price: number; updatedAt: number; source: string | null }>();
    for (const r of (cacheRows ?? [])) {
      priceMap.set(`${r.symbol}\u001f${r.market}`, {
        price: Number(r.price),
        updatedAt: r.updated_at ? new Date(r.updated_at).getTime() : 0,
        source: r.source ?? null,
      });
    }

    // A stale or missing cache row used to end an order's life right here: the
    // engine reported `stale_price` / `no_cached_price` and moved on, so a limit
    // the real market had already crossed never filled.
    // `refresh-quotes` is best-effort — one failed upstream pass leaves a symbol
    // behind until the next tick — so before giving up the engine now asks
    // `market-quote` directly, which is exactly what the app itself does.
    //
    // This fallback was originally attributed to the AEROENTER sell that sat
    // pending with the print above it. That attribution was WRONG and the note
    // is corrected here so it stops misdirecting the next investigation: that
    // order was placed at 149 and modified to 145.80, but the app's modifyOrder
    // updated `price` without `limit_price`, so the engine went on testing the
    // 149 it had been given while the card displayed 145.80. Nothing was stale;
    // the limit really was not reached. The fallback below is still worth having
    // on its own merits — production had `quotes_cache` rows over 1000 hours old.
    //
    // Hits are memoised into `priceMap` and misses into `liveMisses`, so N
    // pending orders on one underlying cost at most one live fetch per run.
    //
    // ponytail: in-process memo only, with no write-back to `quotes_cache`, so
    // `refresh-quotes` stays the single writer of that table. The ceiling is one
    // extra fetch per stale symbol per cron minute; the upgrade path is upserting
    // the row here too if that ever shows up in this function's egress.
    const liveMisses = new Set<string>();
    const liveQuote = async (key: string, symbol: string, market: string) => {
      if (liveMisses.has(key)) return null;
      try {
        const qurl = `${SUPABASE_URL}/functions/v1/market-quote?symbol=${encodeURIComponent(symbol)}&market=${encodeURIComponent(market)}`;
        const r = await fetch(qurl, {
          headers: { Authorization: `Bearer ${ANON}`, apikey: ANON },
          signal: AbortSignal.timeout(8000),
        });
        if (r.ok) {
          const q = await r.json();
          if (q && typeof q.price === "number" && q.price > 0) {
            // Tagged `:live` so the executed-order report distinguishes a fill
            // priced off the cache from one the engine had to go and fetch.
            const fresh = { price: q.price, updatedAt: Date.now(), source: `${q.source ?? "live"}:live` };
            priceMap.set(key, fresh);
            return fresh;
          }
        }
      } catch (_) { /* fall through to the miss below */ }
      liveMisses.add(key);
      return null;
    };

    // Every fill reads the wallet and writes back a new total, so only one run may
    // work on a user at a time. The cron run skips a busy user until the next
    // minute; a run started by place-order waits a few seconds for its turn.
    const leaseToken = crypto.randomUUID();
    releaseLeases = async () => {
      if (commit) await supabase.rpc("release_order_leases", { p_token: leaseToken });
    };
    let leasedUser: string | null = null;
    const holdUser = async (uid: string): Promise<boolean> => {
      if (!commit) return true;
      if (leasedUser !== null && leasedUser !== uid) await releaseLeases();
      for (let attempt = 0; ; attempt++) {
        const { data, error } = await supabase.rpc("acquire_order_lease", { p_user: uid, p_token: leaseToken, p_seconds: 60 });
        if (error) throw new Error(`lease: ${error.message}`);
        if (data === true) { leasedUser = uid; return true; }
        leasedUser = null;
        if (!onlyUser || attempt >= 9) return false;
        await new Promise((done) => setTimeout(done, 500));
      }
    };

    const notify = (uid: string, title: string, body: string, symbol: string, market: string) =>
      supabase.from("notifications").insert({
        user_id: uid, title, body, is_read: false, action_type: "order_pending", action_data: { symbol, market, view: "orders" },
      });

    // Not enough cash when the order came due. It keeps waiting; the user hears
    // about it once rather than every minute.
    const waitForCash = async (o: any) => {
      if (!commit || o.waiting_reason === "insufficient_funds") return;
      const u = await supabase.from("orders").update({ waiting_reason: "insufficient_funds" }).eq("id", o.id).eq("status", "pending").select("id");
      if (u.data?.length) {
        await notify(o.user_id, "Order waiting for cash", `Your ${String(o.side).toUpperCase()} order for ${o.symbol} is ready to fill, but your balance is too low. It will fill when you have enough cash, or you can change or cancel it.`, o.symbol, o.market);
      }
    };

    let executed = 0;
    const report: Record<string, unknown>[] = [];

    for (const o of pending) {
      const market = (o.market || "stock").toLowerCase();
      const itype = o.instrument_type || "EQUITY";
      const side = o.side;
      let quantity = Number(o.quantity);
      if (!Number.isFinite(quantity) || quantity <= 0 || quantity > 10000000) {
        report.push({ id: o.id, skipped: "invalid_quantity", quantity });
        continue;
      }
      const orderType = o.order_type || "market";
      // Prefer the dedicated column now that it exists; `price` is only the limit
      // while a row is pending, so reading it is correct here but ambiguous.
      // Same currency in both (a pending US row carries USD in each), so the
      // limit comparison below is unaffected.
      const limit = Number(o.limit_price ?? o.price ?? 0);
      const isExit = o.is_exit === true;
      const userId = o.user_id;
      const isDerivative = itype === "FUTURE" || itype === "OPTION";

      if (isDerivative && o.expiry_date != null && !/^\d{4}-\d{2}-\d{2}/.test(String(o.expiry_date))) {
        report.push({ id: o.id, skipped: "unsupported_expiry" });
        continue;
      }

      if (!(isMarketOpen(market) || force)) { report.push({ id: o.id, skipped: "market_closed" }); continue; }

      // Commodities are quoted in USD too, so they take the same USD→INR fill path.
      const isUs = market === US_MARKET || market === COMMODITY_MARKET;
      // A crypto FUTURES order carries a CoinDCX contract symbol (`B-BTC_USDT`)
      // while the quote feed is keyed by the coin (`BTC`), so the raw symbol
      // matched nothing and the order was skipped on every run -- one had been
      // pending for six days. US symbols need no such mapping.
      const isForeign = isUs || market === "pakistan_stock" || market === "italy_stock";
      const underlyingKey = market === "crypto"
        ? cryptoUnderlying(String(o.symbol))
        : isForeign
          ? String(o.symbol).toUpperCase()
          : extractUnderlying(o.symbol);
      const quoteKey = `${underlyingKey}\u001f${market}`;
      let quote = priceMap.get(quoteKey);
      // Missing or stale: try the live feed before writing this order off. Keep
      // the cached row on failure so the report below still names the real age.
      // `force` skips the fetch as well as the freshness test — it already means
      // "market is closed, price this off the last known quote on purpose".
      if (!force && (Date.now() - (quote?.updatedAt ?? 0)) > MAX_QUOTE_AGE_MS) {
        quote = (await liveQuote(quoteKey, underlyingKey, market)) ?? quote;
      }
      if (quote == null) { report.push({ id: o.id, skipped: "no_cached_price" }); continue; }

      // Refuse to price a trade off a stale quote. `quotes_cache` keeps a row per
      // symbol forever, but `refresh-quotes` only rewrites symbols that are still
      // in its universe (holdings + pending orders + popular list) AND whose
      // market is open. Orphaned rows therefore sit at their last known price
      // indefinitely — production had rows over 1000 hours old. Without this
      // check the engine would happily trigger a limit order against a price from
      // weeks ago, in either direction.
      //
      // Reached only when the live fetch above also failed to produce a price, so
      // this now means "no usable quote from either feed" rather than "the cache
      // was behind" — the latter no longer costs anybody a fill.
      //
      // `force` deliberately bypasses it: force already means "the market is
      // closed, use the last known price on purpose", so gating it here would
      // break that existing flow rather than protect it.
      const ageMs = Date.now() - quote.updatedAt;
      if (!force && ageMs > MAX_QUOTE_AGE_MS) {
        report.push({ id: o.id, skipped: "stale_price", ageSeconds: Math.round(ageMs / 1000), source: quote.source });
        continue;
      }
      const spot = quote.price;

      // Prices a spot through this order's instrument model. Applied to BOTH the
      // live spot and the placement-time reference price, so the marketability
      // test below compares like with like: `execution_reference_price` stores
      // the underlying spot, while a derivative's limit is on the premium.
      const vol = itype === "OPTION"
        ? pickVol(await loadVols(underlyingKey, async (u) => (await supabase.rpc("option_vols_for", { p_user: userId, p_underlying: u })).data, userId), o.expiry_date, Number(o.strike_price ?? 0))
        : 0;
      const priceFor = (s: number): number => {
        if (itype === "FUTURE") return futurePrice(s, daysToExpiry(o.expiry_date) ?? 15);
        if (itype === "OPTION") return optionPremium(o.option_type || "CE", s, Number(o.strike_price ?? 0), daysToExpiry(o.expiry_date) ?? 7, vol);
        return s;
      };

      let execPrice = priceFor(spot);
      const refSpot = Number(o.execution_reference_price ?? 0);
      const refExec = refSpot > 0 ? priceFor(refSpot) : null;

      // A stop-loss sleeps until its trigger is reached, then carries on below as
      // a market (SL-M) or limit (SL) order. Same currency as the limit.
      const trigger = Number(o.trigger_price ?? 0);
      if (trigger > 0 && !o.triggered_at) {
        if (!stopReached(side, trigger, execPrice)) { report.push({ id: o.id, skipped: "trigger_not_reached" }); continue; }
        if (commit) {
          const t = await supabase.from("orders").update({ triggered_at: new Date().toISOString() }).eq("id", o.id).eq("status", "pending").eq("trigger_price", o.trigger_price).select("id");
          if (!t.data?.length) { report.push({ id: o.id, skipped: "changed" }); continue; }
        }
      }

      // The limit comparison happens in the order's own currency. For a US order
      // both the cached spot and the stored limit are USD, so this must run
      // BEFORE the conversion below.
      if (orderType === "limit") {
        if (side === "buy" && execPrice > limit) { report.push({ id: o.id, skipped: "limit_not_reached" }); continue; }
        if (side === "sell" && execPrice < limit) { report.push({ id: o.id, skipped: "limit_not_reached" }); continue; }
      }

      // Triggered. Book the fill at the limit for a resting order, or at the
      // polled price for one that was already marketable at placement. Stays in
      // native currency so the US conversion below still runs exactly once.
      const restingFill = isRestingLimit(side, orderType, limit, refExec);
      execPrice = resolveFillPrice(side, orderType, limit, execPrice, refExec);

      // Foreign equities are quoted and displayed in their native currencies (USD, PKR, EUR),
      // but the wallet is a single INR balance. Convert exactly once, here, so every downstream number
      // (total, margin, charges, realized P&L, wallet debit/credit) stays INR
      // and the money logic below is untouched. The rate is stored on the order
      // so the trade can be reconciled later.
      const nativeCurrency = isUs ? "USD" : market === "pakistan_stock" ? "PKR" : market === "italy_stock" ? "EUR" : null;
      const nativePrice = isForeign ? execPrice : null;
      let fxRate: number | null = null;
      if (isUs) fxRate = await getUsdInrRate();
      else if (market === "pakistan_stock") fxRate = await getPkrInrRate();
      else if (market === "italy_stock") fxRate = await getEurInrRate();

      if (isForeign) {
        if (!(fxRate! > 0)) { report.push({ id: o.id, skipped: "no_fx_rate" }); continue; }
        execPrice = execPrice * fxRate!;
      }
      const nativeCols = isForeign
        ? { native_price: nativePrice, native_currency: nativeCurrency, fx_rate: fxRate }
        : {};
      // Holdings keep a parallel foreign average purely so the app can show a
      // position's cost basis in native currency. Wallet math never reads it.
      const nativeAvg = (px: number | null) =>
        isForeign ? { native_avg_price: px, native_currency: nativeCurrency } : {};

      if (!(await holdUser(userId))) { report.push({ id: o.id, skipped: "busy" }); continue; }

      // Holdings are read under the lease: an earlier order in this run may have
      // changed them.
      const heldRes = isDerivative
        ? null
        : await supabase.from("holdings").select("*").eq("user_id", userId).eq("symbol", o.symbol).eq("market", market).maybeSingle();
      if (heldRes?.error) { report.push({ id: o.id, skipped: "holdings_unavailable" }); continue; }
      if (isExit && !isDerivative) {
        // An exit only ever closes what is held. If that has gone (a stop-loss
        // left behind after selling), filling it would open a new position.
        const heldQty = Number(heldRes?.data?.quantity ?? 0);
        const closable = side === "sell" ? Math.max(0, heldQty) : Math.max(0, -heldQty);
        if (closable <= 0) {
          if (commit) {
            const c = await supabase.from("orders").update({ status: "cancelled", waiting_reason: "nothing_to_exit" }).eq("id", o.id).eq("status", "pending").select("id");
            if (c.data?.length) await notify(userId, "Order cancelled", `Your ${side.toUpperCase()} order for ${o.symbol} was cancelled because you no longer hold it.`, o.symbol, market);
          }
          report.push({ id: o.id, cancelled: "nothing_to_exit" });
          continue;
        }
        quantity = Math.min(quantity, closable);
      }
      if (o.order_amount != null && side === "buy" && !isDerivative) {
        quantity = quantityForAmount(cfg, market, Number(o.order_amount), execPrice);
        if (quantity <= 0) { report.push({ id: o.id, skipped: "amount_too_small" }); continue; }
      }

      const total = execPrice * quantity;
      const marginPct = isDerivative ? 0.15 : 1.0;
      const marginRequired = total * marginPct;
      const charges = chargesFor(cfg, market, itype, side, quantity, execPrice);
      const totalCharges = charges.total_charges;

      const profRes = await supabase.from("profiles").select("wallet_balance, total_realized_pnl").eq("id", userId).maybeSingle();
      if (!profRes.data) { report.push({ id: o.id, skipped: "no_profile" }); continue; }
      let walletBalance = Number(profRes.data.wallet_balance);
      const totalRealizedPnl = Number(profRes.data.total_realized_pnl ?? 0);

      const claim = async (): Promise<boolean> => {
        if (!commit) return true;
        const c = await supabase.from("orders").update({ status: "executing" }).eq("id", o.id).eq("status", "pending").select();
        return Array.isArray(c.data) && c.data.length > 0;
      };
      const name = o.name || o.symbol;
      let realizedPnl = 0;

      try {
        if (isDerivative) {
          const sign = side === "buy" ? 1 : -1;
          const exRes = await supabase.from("fo_positions").select("*").eq("user_id", userId).eq("symbol", o.symbol).eq("instrument_type", itype).eq("option_type", o.option_type ?? "").eq("strike_price", o.strike_price ?? 0).eq("expiry_date", o.expiry_date ?? "").eq("is_settled", false).maybeSingle();
          const ex = exRes.data;
          // Prefer the lot size the position was opened with; otherwise resolve
          // by the order's expiry (an underlying can have multiple expiries with
          // different lot sizes). Re-deriving blindly broke the close/open math.
          const lotSize = (ex && Number(ex.lot_size) > 0) ? Number(ex.lot_size) : await getLotSize(supabase, o.symbol, o.expiry_date);
          let tradeQtyLots = Math.trunc(quantity / lotSize);
          if (tradeQtyLots < 1) tradeQtyLots = 1; // never silently drop a real order to 0 lots
          const existingQty = ex ? Number(ex.net_qty) : 0;
          const existingAvg = ex ? Number(ex.avg_entry_price) : 0;
          const oldMargin = ex ? Number(ex.margin_blocked) : 0;
          if (isExit && existingQty !== 0 && existingQty * sign < 0) tradeQtyLots = Math.min(Math.abs(tradeQtyLots), Math.abs(existingQty));
          const newNetQty = existingQty + tradeQtyLots * sign;
          let newAvg = 0, walletDebit = 0, walletCredit = 0, marginBlocked = 0;

          if (existingQty === 0 || existingQty * sign > 0) {
            newAvg = existingQty === 0 ? execPrice : ((existingAvg * Math.abs(existingQty)) + (execPrice * tradeQtyLots)) / (Math.abs(existingQty) + tradeQtyLots);
            if (itype === "OPTION" && newNetQty > 0) { marginBlocked = 0; walletDebit = execPrice * quantity; }
            else if (itype === "OPTION" && newNetQty < 0) { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; const delta = marginBlocked - oldMargin; const prem = execPrice * quantity; if (prem >= delta) walletCredit = prem - delta; else walletDebit = delta - prem; }
            else { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; walletDebit = marginBlocked - oldMargin; }
            const requiredCapital = (itype === "OPTION" && newNetQty > 0) ? execPrice * quantity : execPrice * tradeQtyLots * lotSize * 0.15;
            if (walletBalance < requiredCapital + totalCharges) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_funds" }); continue; }
          } else {
            newAvg = existingAvg;
            const closedQtyLots = Math.abs(tradeQtyLots) > Math.abs(existingQty) ? Math.abs(existingQty) : Math.abs(tradeQtyLots);
            const remainingQtyLots = Math.abs(tradeQtyLots) - closedQtyLots;
            realizedPnl = (existingQty > 0 ? (execPrice - existingAvg) : (existingAvg - execPrice)) * closedQtyLots * lotSize;
            if (newNetQty === 0) {
              marginBlocked = 0;
              if (itype === "OPTION" && existingQty > 0) walletCredit = execPrice * closedQtyLots * lotSize;
              else if (itype === "OPTION" && existingQty < 0) { const ni = oldMargin - (execPrice * closedQtyLots * lotSize); if (ni >= 0) walletCredit = ni; else walletDebit = Math.abs(ni); }
              else { const ni = oldMargin + realizedPnl; if (ni >= 0) walletCredit = ni; else walletDebit = Math.abs(ni); }
            } else if (newNetQty * existingQty > 0) {
              if (itype === "OPTION" && existingQty > 0) { marginBlocked = 0; walletCredit = execPrice * closedQtyLots * lotSize; }
              else if (itype === "OPTION" && existingQty < 0) { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; const rel = oldMargin - marginBlocked; const ni = rel - (execPrice * closedQtyLots * lotSize); if (ni >= 0) walletCredit = ni; else walletDebit = Math.abs(ni); }
              else { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; const rel = oldMargin - marginBlocked; const ni = rel + realizedPnl; if (ni >= 0) walletCredit = ni; else walletDebit = Math.abs(ni); }
            } else {
              let closedNI = 0;
              if (itype === "OPTION" && existingQty > 0) closedNI = execPrice * closedQtyLots * lotSize;
              else if (itype === "OPTION" && existingQty < 0) closedNI = oldMargin - (execPrice * closedQtyLots * lotSize);
              else closedNI = oldMargin + realizedPnl;
              newAvg = execPrice;
              let openD = 0, openC = 0;
              if (itype === "OPTION" && newNetQty > 0) { marginBlocked = 0; openD = execPrice * remainingQtyLots * lotSize; }
              else if (itype === "OPTION" && newNetQty < 0) { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; const prem = execPrice * remainingQtyLots * lotSize; if (prem >= marginBlocked) openC = prem - marginBlocked; else openD = marginBlocked - prem; }
              else { marginBlocked = newAvg * Math.abs(newNetQty) * lotSize * 0.15; openD = marginBlocked; }
              const ni = closedNI + openC - openD; if (ni >= 0) walletCredit = ni; else walletDebit = Math.abs(ni);
            }
          }

          let finalDebit = walletDebit, finalCredit = walletCredit;
          if (totalCharges > 0) { if (walletCredit >= totalCharges) finalCredit = walletCredit - totalCharges; else { finalCredit = 0; finalDebit = walletDebit + (totalCharges - walletCredit); } }
          if (finalDebit > finalCredit && walletBalance + finalCredit - finalDebit < 0) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_net" }); continue; }

          const positionData = { symbol: o.symbol, instrument_type: itype, option_type: o.option_type ?? "", strike_price: o.strike_price ?? 0, expiry_date: o.expiry_date ?? "", lot_size: lotSize, net_qty: newNetQty, avg_entry_price: newAvg };
          // `limit_price` is carried across explicitly: this path DELETES the
          // pending row and inserts a fresh executed one, so anything not copied
          // here is lost. The equity path below updates in place and keeps it.
          const orderData = { symbol: o.symbol, name, market, side, quantity, price: execPrice, limit_price: o.limit_price ?? null, total, realized_pnl: realizedPnl, status: "executed", order_type: orderType, instrument_type: itype, strike_price: o.strike_price ?? 0, option_type: o.option_type ?? "", expiry_date: o.expiry_date ?? "", charge_config_id: chargeConfigId, brokerage: charges.brokerage, stamp_duty: charges.stamp_duty, tax_charges: charges.tax_charges, total_charges: totalCharges };

          if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "FO", newNetQty, finalDebit, finalCredit, marginBlocked }); executed++; continue; }
          if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
          const rpc = await supabase.rpc("place_fo_order_transaction", { p_user_id: userId, p_wallet_debit: finalDebit, p_wallet_credit: finalCredit, p_margin_blocked: marginBlocked, p_margin_released: 0.0, p_position_data: positionData, p_order_data: orderData });
          if (rpc.error) throw new Error(rpc.error.message);
          await supabase.from("orders").delete().eq("id", o.id);
          executed++; report.push({ id: o.id, executed: true, kind: "FO", newNetQty });
          continue;
        }

        const ex = heldRes!.data;
        if (side === "buy") {
          if (!ex) {
            if (walletBalance < total + totalCharges) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_funds" }); continue; }
            if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_BUY_NEW" }); executed++; continue; }
            if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
            await supabase.from("profiles").update({ wallet_balance: walletBalance - total - totalCharges }).eq("id", userId);
            await supabase.from("holdings").insert({ user_id: userId, symbol: o.symbol, market, quantity, avg_price: execPrice, name, instrument_type: itype, strike_price: o.strike_price, option_type: o.option_type, expiry_date: o.expiry_date, ...nativeAvg(nativePrice) });
          } else {
            const oq = Number(ex.quantity), oa = Number(ex.avg_price);
            const oaNative = Number(ex.native_avg_price ?? 0);
            if (oq < 0) {
              const coverQty = quantity > -oq ? -oq : quantity;
              const remainingBuyQty = isExit ? 0 : quantity - coverQty;
              if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_COVER" }); executed++; continue; }
              if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
              const releasedMargin = coverQty * oa;
              realizedPnl += (oa - execPrice) * coverQty;
              await supabase.from("profiles").update({ wallet_balance: walletBalance + releasedMargin + realizedPnl - totalCharges, total_realized_pnl: totalRealizedPnl + realizedPnl - totalCharges }).eq("id", userId);
              const newQty = oq + coverQty;
              if (Math.abs(newQty) < 1e-8) await supabase.from("holdings").delete().eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
              else await supabase.from("holdings").update({ quantity: newQty }).eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
              if (remainingBuyQty > 0) {
                const remTotal = remainingBuyQty * execPrice;
                const up = await supabase.from("profiles").select("wallet_balance").eq("id", userId).maybeSingle();
                const upBal = Number(up.data?.wallet_balance ?? 0);
                if (upBal >= remTotal + totalCharges) { await supabase.from("profiles").update({ wallet_balance: upBal - remTotal }).eq("id", userId); await supabase.from("holdings").insert({ user_id: userId, symbol: o.symbol, market, quantity: remainingBuyQty, avg_price: execPrice, name, instrument_type: itype, strike_price: o.strike_price, option_type: o.option_type, expiry_date: o.expiry_date, ...nativeAvg(nativePrice) }); }
              }
            } else {
              if (walletBalance < total + totalCharges) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_funds" }); continue; }
              if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_ADD_LONG" }); executed++; continue; }
              if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
              await supabase.from("profiles").update({ wallet_balance: walletBalance - total - totalCharges }).eq("id", userId);
              const nq = oq + quantity; const na = nq > 0 ? ((oa * oq) + (execPrice * quantity)) / nq : execPrice;
              const naNative = isUs ? (nq > 0 ? ((oaNative * oq) + (nativePrice! * quantity)) / nq : nativePrice) : null;
              await supabase.from("holdings").update({ quantity: nq, avg_price: na, name, ...nativeAvg(naNative) }).eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
            }
          }
        } else {
          if (!ex) {
            if (walletBalance < marginRequired + totalCharges) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_funds" }); continue; }
            if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_SHORT_NEW" }); executed++; continue; }
            if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
            await supabase.from("profiles").update({ wallet_balance: walletBalance - marginRequired - totalCharges }).eq("id", userId);
            await supabase.from("holdings").insert({ user_id: userId, symbol: o.symbol, market, quantity: -quantity, avg_price: execPrice, name, instrument_type: itype, strike_price: o.strike_price, option_type: o.option_type, expiry_date: o.expiry_date, ...nativeAvg(nativePrice) });
          } else {
            const oq = Number(ex.quantity), oa = Number(ex.avg_price);
            const oaNative = Number(ex.native_avg_price ?? 0);
            if (oq > 0) {
              const sellQty = quantity > oq ? oq : quantity;
              const remainingSellQty = isExit ? 0 : quantity - sellQty;
              realizedPnl += (execPrice - oa) * sellQty;
              if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_SELL_CLOSE", realizedPnl }); executed++; continue; }
              if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
              await supabase.from("profiles").update({ wallet_balance: walletBalance + (sellQty * execPrice) - totalCharges, total_realized_pnl: totalRealizedPnl + realizedPnl - totalCharges }).eq("id", userId);
              const newQty = oq - sellQty;
              if (Math.abs(newQty) < 1e-8) await supabase.from("holdings").delete().eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
              else await supabase.from("holdings").update({ quantity: newQty, avg_price: oa, name }).eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
              if (remainingSellQty > 0) {
                const remTotal = remainingSellQty * execPrice;
                const up = await supabase.from("profiles").select("wallet_balance").eq("id", userId).maybeSingle();
                const upBal = Number(up.data?.wallet_balance ?? 0);
                if (upBal >= remTotal) { await supabase.from("profiles").update({ wallet_balance: upBal - remTotal }).eq("id", userId); await supabase.from("holdings").insert({ user_id: userId, symbol: o.symbol, market, quantity: -remainingSellQty, avg_price: execPrice, name, instrument_type: itype, strike_price: o.strike_price, option_type: o.option_type, expiry_date: o.expiry_date, ...nativeAvg(nativePrice) }); }
              }
            } else {
              if (walletBalance < marginRequired + totalCharges) { await waitForCash(o); report.push({ id: o.id, skipped: "insufficient_funds" }); continue; }
              if (!commit) { report.push({ id: o.id, wouldExecute: true, kind: "EQ_ADD_SHORT" }); executed++; continue; }
              if (!(await claim())) { report.push({ id: o.id, skipped: "claim_lost" }); continue; }
              await supabase.from("profiles").update({ wallet_balance: walletBalance - marginRequired - totalCharges }).eq("id", userId);
              const nq = oq - quantity; const oqAbs = Math.abs(oq); const na = (oqAbs + quantity) > 0 ? ((oa * oqAbs) + (execPrice * quantity)) / (oqAbs + quantity) : execPrice;
              const naNative = isUs ? ((oqAbs + quantity) > 0 ? ((oaNative * oqAbs) + (nativePrice! * quantity)) / (oqAbs + quantity) : nativePrice) : null;
              await supabase.from("holdings").update({ quantity: nq, avg_price: na, name, ...nativeAvg(naNative) }).eq("user_id", userId).eq("symbol", o.symbol).eq("market", market);
            }
          }
        }

        if (commit) {
          await supabase.from("orders").update({ status: "executed", quantity, waiting_reason: null, price: execPrice, total, realized_pnl: realizedPnl, executed_at: new Date().toISOString(), charge_config_id: chargeConfigId, brokerage: charges.brokerage, stamp_duty: charges.stamp_duty, tax_charges: charges.tax_charges, total_charges: totalCharges, ...nativeCols }).eq("id", o.id);
          // `priceSource` and `restingFill` make the two things that silently went
          // wrong before visible without a redeploy: which feed priced the fill
          // (Yahoo NSE quotes are delayed; the Fyers websocket is not), and
          // whether it filled at its limit or took price improvement.
          executed++; report.push({ id: o.id, executed: true, kind: "EQUITY", priceSource: quote.source, fillPrice: execPrice, restingFill });
        }
      } catch (e) {
        if (commit) { await supabase.from("orders").update({ status: "failed" }).eq("id", o.id).eq("status", "executing"); }
        report.push({ id: o.id, error: e instanceof Error ? e.message : String(e) });
      }
    }

    return json({ dryRun: !commit, pending: pending.length, executed, report });
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : String(e) }, 500);
  } finally {
    try { await releaseLeases(); } catch (_) { /* expires by itself in a minute */ }
  }
});
