import { corsHeaders, handleCors } from "../_shared/cors.ts";
import {
  type Hit,
  HOME_CURRENCIES,
  keepPriced,
  loadSeries,
  lumpSum,
  searchList,
  searchYahoo,
  WhatIfError,
  whatIfYahooSymbol,
} from "../_shared/whatif_data.ts";
import { COMMODITIES } from "../_shared/us_market.ts";
import { EUROPE_LIST, PAKISTAN_LIST, US_LIST } from "../_shared/whatif_universe.ts";

/**
 * What-If simulator.
 *
 * POST { action: "series", symbol, market, home }  daily history for one stock
 * POST { action: "search", q, market }             stocks that have a history
 * POST { symbol, market, amount, years_ago }       the answer app 2.1.4 and older expect
 */
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } });

/** Shown before anyone types; typing searches every NSE share and every coin. */
const INDIA_POPULAR = [
  "RELIANCE|Reliance Industries", "TCS|Tata Consultancy Services", "HDFCBANK|HDFC Bank", "INFY|Infosys",
  "ICICIBANK|ICICI Bank", "SBIN|State Bank of India", "BHARTIARTL|Bharti Airtel", "ITC|ITC", "LT|Larsen & Toubro",
  "HINDUNILVR|Hindustan Unilever", "BAJFINANCE|Bajaj Finance", "MARUTI|Maruti Suzuki", "TITAN|Titan Company",
  "ASIANPAINT|Asian Paints", "SUNPHARMA|Sun Pharma", "WIPRO|Wipro", "TATASTEEL|Tata Steel", "ADANIENT|Adani Enterprises",
  "TMPV|Tata Motors (Passenger)", "TMCV|Tata Motors (Commercial)", "ETERNAL|Eternal (Zomato)", "BAJAJ-AUTO|Bajaj Auto",
  "M&M|Mahindra & Mahindra", "NIFTY|Nifty 50 index", "BANKNIFTY|Nifty Bank index", "SENSEX|Sensex index",
];
const CRYPTO_POPULAR = [
  "BTC|Bitcoin", "ETH|Ethereum", "SOL|Solana", "BNB|BNB", "XRP|XRP", "ADA|Cardano", "DOGE|Dogecoin", "POL|Polygon",
  "AVAX|Avalanche", "DOT|Polkadot", "LINK|Chainlink", "TRX|Tron", "SHIB|Shiba Inu", "PEPE|Pepe", "SUI|Sui",
];

const LISTS: Record<string, string[]> = {
  stock: INDIA_POPULAR,
  crypto: CRYPTO_POPULAR,
  us_stock: US_LIST,
  europe: EUROPE_LIST,
  pakistan_stock: PAKISTAN_LIST,
  commodity: COMMODITIES.map((c) => `${c.symbol}|${c.name.replace(" (1g)", "")}`),
};

/** Indian shares by ticker or name, from our own instruments table. */
async function searchIndia(q: string): Promise<Hit[]> {
  const base = Deno.env.get("SUPABASE_URL") ?? "", key = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  // Letters, digits, spaces, & and - only: anything else has a meaning in the filter.
  const safe = q.replace(/[^\w &-]/g, " ").replace(/_/g, " ").trim();
  if (!safe) return [];
  const url = `${base}/rest/v1/instruments?select=symbol,name&market=eq.stock&instrument_type=eq.EQUITY&tradeable=eq.true` +
    `&symbol=like.*-EQ&or=${encodeURIComponent(`(symbol.ilike."*${safe}*",name.ilike."*${safe}*")`)}&order=symbol&limit=200`;
  const res = await fetch(url, { headers: { apikey: key, Authorization: `Bearer ${key}` } });
  if (!res.ok) {
    console.error(`[whatif] instruments search failed: ${res.status} ${await res.text()}`);
    return [];
  }
  const rows: { symbol: string; name: string }[] = await res.json();
  return searchList(rows.map((r) => `${r.symbol.replace(/^(NSE|BSE):/, "").replace(/-EQ$/, "")}|${r.name}`), q, "stock");
}

async function search(q: string, market: string): Promise<Hit[]> {
  const list = LISTS[market];
  const listed = list ? searchList(list, q, market) : [];
  // Checked when the list was made, and Yahoo's search knows no Pakistani stock.
  if (!q || market === "pakistan_stock" || market === "commodity") return listed;
  const [found, india] = await Promise.all([
    searchYahoo(q, market).catch(() => [] as Hit[]),
    market === "stock" ? searchIndia(q) : Promise.resolve([] as Hit[]),
  ]);
  // The same share or coin can come back twice: once as BTC, once as BTC-USD.
  const id = (h: Hit) => whatIfYahooSymbol(h.symbol, h.market).replace(/-(INR|USD)$/, "");
  const seen = new Set(listed.map(id));
  const extra = [...india, ...found].filter((h) => !seen.has(id(h)) && seen.add(id(h))).slice(0, 40);
  return [...listed, ...await keepPriced(extra)].slice(0, 50);
}

Deno.serve(async (req) => {
  const cors = handleCors(req);
  if (cors) return cors;
  if (req.method !== "POST") return json({ error: "POST required" }, 405);

  let what = "";
  try {
    const body = await req.json().catch(() => ({}));
    const symbol = String(body.symbol ?? "").trim(), market = String(body.market ?? "stock");
    what = `${body.action ?? "lump"} ${market} ${symbol || body.q || ""}`;

    if (body.action === "search") return json(await search(String(body.q ?? "").trim().slice(0, 40), market));
    if (!symbol) return json({ error: "symbol and amount required", code: "bad_request" }, 400);
    if (body.action === "series") {
      const home = String(body.home ?? "INR").toUpperCase();
      if (!HOME_CURRENCIES.includes(home)) return json({ error: "unknown currency", code: "bad_request" }, 400);
      return json(await loadSeries(symbol, market, home));
    }
    const amount = Number(body.amount) || 0, years = Number(body.years_ago) || 1;
    if (amount <= 0) return json({ error: "symbol and amount required", code: "bad_request" }, 400);
    return json(lumpSum(await loadSeries(symbol, market), amount, years));
  } catch (err) {
    const known = err instanceof WhatIfError;
    console.error(`[whatif] ${what}: ${err instanceof Error ? err.message : err}`);
    return json(
      { error: known ? err.message : "Something went wrong. Try again in a minute.", code: known ? err.code : "internal" },
      known && err.code === "no_history" ? 404 : 502,
    );
  }
});
