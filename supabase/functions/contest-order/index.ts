// contest-order: places one market order in the caller's Weekly Contest entry.
//
// Same shape as place-order: the user comes from their JWT (never the body), a
// trusted price is warmed into quotes_cache from market-quote, and the money
// math happens in one database function, contest_execute_order(), under a row
// lock. Contest cash is separate from wallet_balance; nothing here touches the
// main wallet, orders or holdings.
//
// Body: { symbol: string, market: "stock" | "us_stock" | "crypto", side: "buy" | "sell", quantity: number }
import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";
import { fetchUsdInrRate, US_MARKET } from "../_shared/us_market.ts";
import { CONTEST_MARKETS, contestSymbolKey } from "./symbol.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, x-client-info, apikey",
};

function json(b: unknown, s = 200) {
  return new Response(JSON.stringify(b), { status: s, headers: { ...corsHeaders, "Content-Type": "application/json" } });
}

// Errors raised on purpose by contest_execute_order (P0001 rule breaks, 22023
// bad input) are messages for the player. Anything else is ours.
const PLAYER_ERRORS = new Set(["P0001", "22023"]);

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  try {
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!jwt) return json({ error: "Missing Authorization" }, 401);
    const userClient = createClient(SUPABASE_URL, ANON, { global: { headers: { Authorization: `Bearer ${jwt}` } } });
    const { data: userData, error: userErr } = await userClient.auth.getUser();
    if (userErr || !userData?.user) return json({ error: "Invalid token" }, 401);
    const userId = userData.user.id;

    const admin = createClient(SUPABASE_URL, SERVICE_ROLE);

    // 20 contest orders a minute per player (fail-open, like place-order).
    try {
      const { data: allowed } = await admin.rpc("check_rate_limit", { p_key: `contest-order:${userId}`, p_max: 20, p_window_seconds: 60 });
      if (allowed === false) return json({ error: "Too many orders in a short time. Please wait a moment and try again." }, 429);
    } catch (_) { /* fail open */ }

    const body = await req.json().catch(() => ({}));
    const market = typeof body.market === "string" ? body.market.trim().toLowerCase() : "";
    const side = typeof body.side === "string" ? body.side.trim().toLowerCase() : "";
    const quantity = Number(body.quantity);
    const symbol = contestSymbolKey(typeof body.symbol === "string" ? body.symbol : "", market);

    if (!symbol) return json({ error: "symbol required" }, 400);
    if (!CONTEST_MARKETS.includes(market)) return json({ error: "Contests trade Indian stocks, US stocks and crypto only" }, 400);
    if (side !== "buy" && side !== "sell") return json({ error: "side must be buy or sell" }, 400);
    if (!Number.isFinite(quantity) || quantity <= 0) return json({ error: "quantity must be more than 0" }, 400);

    // Warm a trusted price. If market-quote fails, the database refuses a quote
    // older than 2 minutes, so a stale price can never fill.
    try {
      const r = await fetch(
        `${SUPABASE_URL}/functions/v1/market-quote?symbol=${encodeURIComponent(symbol)}&market=${encodeURIComponent(market)}`,
        { headers: { Authorization: `Bearer ${ANON}`, apikey: ANON } },
      );
      if (r.ok) {
        const q = await r.json();
        if (q && typeof q.price === "number" && q.price > 0) {
          await admin.from("quotes_cache").upsert([{
            symbol, market, price: q.price, previous_close: q.previous_close ?? null, name: q.name ?? symbol,
            change: q.change ?? null, change_pct: q.change_pct ?? null, day_low: q.day_low ?? null,
            day_high: q.day_high ?? null, open: q.open ?? null, source: q.source ?? null,
            updated_at: new Date().toISOString(),
          }], { onConflict: "symbol,market" });
        }
      }
    } catch (_) { /* the freshness check in the database decides */ }

    // US quotes are dollars and contest cash is rupees. The first US order of the
    // week fixes the rate for everyone; the database ignores later ones. With no
    // real rate nothing is set, and the database refuses the order.
    if (market === US_MARKET) {
      const rate = await fetchUsdInrRate();
      if (rate) await admin.rpc("contest_set_usd_inr", { p_rate: rate });
    }

    const { data, error } = await admin.rpc("contest_execute_order", {
      p_user_id: userId, p_symbol: symbol, p_market: market, p_side: side, p_quantity: quantity,
    });
    if (error) {
      if (error.code && PLAYER_ERRORS.has(error.code)) return json({ error: error.message }, 400);
      console.error("contest_execute_order failed", error);
      return json({ error: "Could not place the contest order. Please try again." }, 500);
    }
    return json(data);
  } catch (e) {
    console.error("contest-order", e);
    return json({ error: "Could not place the contest order. Please try again." }, 500);
  }
});
