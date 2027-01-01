// deno-lint-ignore-file no-explicit-any
/**
 * Price history for the What-If simulator.
 *
 * The app gets one series per stock and does all the arithmetic itself, so
 * changing the amount, the date or the plan never needs another request.
 *
 * Everything here except the three fetchers is pure and unit-tested in
 * whatif_data_test.ts.
 */
import { commodityUnitDivisor } from "./us_market.ts";

const YAHOO = "https://query1.finance.yahoo.com";
const UA =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36";
const DAY = 86400;

/** The furthest back a simulation can start. */
export const MAX_YEARS = 20;

/** An error whose message can be shown to the person as it is. */
export class WhatIfError extends Error {
  constructor(public code: "no_history" | "upstream" | "bad_request", message: string) {
    super(message);
  }
}

// ── Symbols ──────────────────────────────────────────────────────────────────

/** Yahoo suffix of each European exchange covered, and the country it is in. */
export const EUROPE_SUFFIXES: Record<string, string> = {
  AS: "Netherlands", AT: "Greece", BD: "Hungary", BR: "Belgium", CO: "Denmark", DE: "Germany",
  HE: "Finland", IR: "Ireland", IS: "Turkey", L: "UK", LS: "Portugal", MC: "Spain", MI: "Italy",
  OL: "Norway", PA: "France", PR: "Czechia", RO: "Romania", ST: "Sweden", SW: "Switzerland",
  VI: "Austria", WA: "Poland",
};

const suffixOf = (s: string) => (s.includes(".") ? s.slice(s.lastIndexOf(".") + 1) : "");

const INDIA_ALIASES: Record<string, string> = {
  NIFTY: "^NSEI", NIFTY50: "^NSEI", NSEI: "^NSEI", BANKNIFTY: "^NSEBANK", NSEBANK: "^NSEBANK",
  SENSEX: "^BSESN", BSESN: "^BSESN", NIFTYIT: "^CNXIT",
  // Renamed or split companies: the old ticker has no history on Yahoo any more.
  ZOMATO: "ETERNAL.NS", TATAMOTORS: "TMPV.NS",
};

/** Coins whose plain ticker is missing on Yahoo, or belongs to another coin. */
const COIN_IDS: Record<string, string> = {
  POL: "POL28321-USD", MATIC: "POL28321-USD", PEPE: "PEPE24478-USD", SUI: "SUI20947-USD",
};

/** Yahoo's symbol for something the app calls [symbol] on [market]. */
export function whatIfYahooSymbol(symbol: string, market: string): string {
  let s = (symbol || "").toUpperCase().trim();
  if (s.startsWith("^") || s.endsWith("=F")) return s;
  if (market === "crypto") return s.includes("-") ? s : COIN_IDS[s] ?? `${s}-INR`;
  const colon = s.indexOf(":");
  if (colon !== -1) s = s.slice(colon + 1);
  if (market === "us_stock") return s.replace(".", "-"); // BRK.B is BRK-B on Yahoo
  if (market === "pakistan_stock") return s.endsWith(".KA") ? s : `${s}.KA`;
  if (market === "italy_stock") return s.endsWith(".MI") ? s : `${s}.MI`;
  if (market === "europe") return s;
  s = s.replace(/-(EQ|BE|SM|BZ)$/, "");
  const alias = INDIA_ALIASES[s.replace(/ /g, "")];
  if (alias) return alias;
  return s.endsWith(".NS") || s.endsWith(".BO") ? s : `${s.split(" ")[0]}.NS`;
}

// ── Cleaning ─────────────────────────────────────────────────────────────────

/** One trading day: UTC day number, close, dividend-adjusted close. */
export type Bar = { d: number; c: number; a: number };
export type Split = { d: number; k: number };
export type Drop = { d: number; pct: number };

/**
 * Removes days on which the price jumps to another level and comes straight
 * back, such as Lucky Cement showing its split price for three days in
 * February 2025, two months before the split.
 */
export function removeGlitches(bars: Bar[], factor = 1.8, maxDays = 5): Bar[] {
  const out: Bar[] = [];
  for (let i = 0; i < bars.length; i++) {
    const prev = out[out.length - 1];
    if (prev) {
      const r = bars[i].c / prev.c;
      if (r > factor || r < 1 / factor) {
        let back = -1;
        for (let j = i + 1; j <= i + maxDays && j < bars.length; j++) {
          const q = bars[j].c / prev.c;
          if (q > 0.8 && q < 1.25) {
            back = j;
            break;
          }
        }
        if (back !== -1) {
          i = back - 1;
          continue;
        }
      }
    }
    out.push(bars[i]);
  }
  return out;
}

/**
 * Applies splits that Yahoo lists but did not adjust the older prices for.
 *
 * Common on the Pakistan Stock Exchange, where the price moves up to two weeks
 * before the date Yahoo gives, sometimes in two steps. A split whose drop is not
 * in the prices has been adjusted already and is left alone.
 */
export function applyMissedSplits(bars: Bar[], splits: Split[], minRatio = 1.5): Bar[] {
  let out = bars;
  for (const { d, k } of splits) {
    const big = k >= 1 ? k : 1 / k;
    if (big < minRatio) continue;
    const step = Math.min(1.5, 1 + (big - 1) * 0.7);
    const moves: number[] = [];
    let product = 1;
    for (let i = 1; i < out.length; i++) {
      if (out[i].d < d - 45) continue;
      if (out[i].d > d + 10) break;
      const r = out[i - 1].c / out[i].c;
      if (k >= 1 ? r >= step : r <= 1 / step) {
        moves.push(i);
        product *= r;
      }
    }
    if (!moves.length || Math.abs(Math.log(product / k)) > 0.2) continue;
    const first = moves[0], last = moves[moves.length - 1];
    out = [
      ...out.slice(0, first).map((b) => ({ d: b.d, c: b.c / k, a: b.a / k })),
      ...out.slice(last),
    ];
  }
  return out;
}

/** One-day falls so large that a demerger or a missed split may explain them. */
export function bigDrops(bars: Bar[], ratio = 1.5): Drop[] {
  const out: Drop[] = [];
  for (let i = 1; i < bars.length; i++) {
    const r = bars[i - 1].c / bars[i].c;
    if (r >= ratio) out.push({ d: bars[i].d, pct: Math.round((1 - 1 / r) * 100) });
  }
  return out;
}

// ── Exchange rates ───────────────────────────────────────────────────────────

export type Rate = { d: number; r: number };

/** London quotes in pence: the currency it stands for, and pence per pound. */
export function mainCurrency(code: string): { code: string; per: number } {
  return code === "GBp" || code === "GBX" ? { code: "GBP", per: 100 } : { code, per: 1 };
}

/**
 * The value of one unit of the stock's currency in the person's own, on each of
 * [days]. Both inputs are units per US dollar; null means the dollar itself.
 * Null for days before either rate is known.
 */
export function crossRates(days: number[], native: Rate[] | null, home: Rate[] | null): (number | null)[] {
  const walker = (rates: Rate[] | null) => {
    let i = -1;
    return (d: number) => {
      if (!rates) return 1;
      while (i + 1 < rates.length && rates[i + 1].d <= d) i++;
      return i < 0 ? null : rates[i].r;
    };
  };
  const n = walker(native), h = walker(home);
  return days.map((d) => {
    const a = n(d), b = h(d);
    return a && b ? b / a : null;
  });
}

const sig = (n: number, digits = 6) => Number(n.toPrecision(digits));

// ── Yahoo ────────────────────────────────────────────────────────────────────

async function yahoo(path: string): Promise<any> {
  let res: Response;
  try {
    res = await fetch(`${YAHOO}${path}`, { headers: { "User-Agent": UA } });
    if (res.status === 429 || res.status >= 500) {
      await res.body?.cancel();
      await new Promise((r) => setTimeout(r, 600));
      res = await fetch(`${YAHOO}${path}`, { headers: { "User-Agent": UA } });
    }
  } catch (_) {
    throw new WhatIfError("upstream", "Price history is not answering right now. Try again in a minute.");
  }
  if (res.status === 404 || res.status === 400 || res.status === 422) {
    await res.body?.cancel();
    return null;
  }
  if (!res.ok) {
    await res.body?.cancel();
    throw new WhatIfError("upstream", "Price history is not answering right now. Try again in a minute.");
  }
  return res.json();
}

type Chart = { meta: any; bars: Bar[]; splits: Split[]; tradedShare: number };

export function parseChart(result: any): Chart | null {
  if (!result) return null;
  const meta = result.meta ?? {};
  const offset = Number(meta.gmtoffset) || 0;
  const day = (t: number) => Math.floor((t + offset) / DAY);
  const ts: number[] = result.timestamp ?? [];
  const quote = result.indicators?.quote?.[0] ?? {};
  const adj = result.indicators?.adjclose?.[0]?.adjclose ?? [];
  const bars: Bar[] = [];
  const cutoff = (ts[ts.length - 1] ?? 0) - 366 * DAY;
  let recent = 0, traded = 0;
  for (let i = 0; i < ts.length; i++) {
    const c = quote.close?.[i];
    if (!(c > 0) || !Number.isFinite(c)) continue;
    const a = adj[i];
    const bar = { d: day(ts[i]), c, a: a > 0 && Number.isFinite(a) ? a : c };
    // Today's live price can follow today's bar on the same day; keep the later.
    if (bars.length && bars[bars.length - 1].d === bar.d) bars[bars.length - 1] = bar;
    else bars.push(bar);
    if (ts[i] >= cutoff) {
      recent++;
      if (quote.volume?.[i] > 0) traded++;
    }
  }
  const splits = Object.values(result.events?.splits ?? {})
    .map((s: any) => ({ d: day(Number(s.date)), k: Number(s.numerator) / Number(s.denominator) }))
    .filter((s) => Number.isFinite(s.k) && s.k > 0)
    .sort((x, y) => x.d - y.d);
  return { meta, bars, splits, tradedShare: recent ? traded / recent : 0 };
}

async function chart(yfSymbol: string): Promise<Chart | null> {
  const now = Math.floor(Date.now() / 1000);
  const from = now - Math.ceil(MAX_YEARS * 365.25 + 10) * DAY;
  const json = await yahoo(
    `/v8/finance/chart/${encodeURIComponent(yfSymbol)}?period1=${from}&period2=${now}&interval=1d&events=div%7Csplit`,
  );
  return parseChart(json?.chart?.result?.[0]);
}

/** A small cache: one isolate serves many people looking at the same stocks. */
class Cache<T> {
  private map = new Map<string, { at: number; value: Promise<T> }>();
  constructor(private ttlMs: number, private max: number) {}
  get(key: string, load: () => Promise<T>): Promise<T> {
    const hit = this.map.get(key);
    if (hit && Date.now() - hit.at < this.ttlMs) return hit.value;
    const value = load();
    this.map.delete(key);
    this.map.set(key, { at: Date.now(), value });
    value.catch(() => this.map.delete(key));
    if (this.map.size > this.max) this.map.delete(this.map.keys().next().value!);
    return value;
  }
}

const ratesCache = new Cache<Rate[] | null>(6 * 3600_000, 30);
const seriesCache = new Cache<Series>(10 * 60_000, 40);

/** Units of [code] per US dollar, daily. Null for the dollar itself. */
function usdRates(code: string): Promise<Rate[] | null> {
  if (code === "USD") return Promise.resolve(null);
  return ratesCache.get(code, async () => {
    const data = await chart(`${code}=X`);
    if (!data || data.bars.length < 2) {
      throw new WhatIfError("no_history", `There is no exchange rate history for ${code}.`);
    }
    return removeGlitches(data.bars, 1.08).map((b) => ({ d: b.d, r: b.c }));
  });
}

// ── Series ───────────────────────────────────────────────────────────────────

export type Series = {
  symbol: string;
  yf_symbol: string;
  name: string;
  /** Currency of `close`. */
  currency: string;
  /** Currency the results are worked out in. */
  home: string;
  /** Days since 1970-01-01, oldest first. */
  days: number[];
  close: number[];
  /** Dividend-adjusted close over close. Absent when no dividend was paid. */
  adj?: number[];
  /** `home` per `currency` on each day. Absent when they are the same. */
  fx?: number[];
  /** True when the first day is the first day it was listed or covered. */
  from_start: boolean;
  /** Unexplained one-day falls that may be a demerger. */
  drops: Drop[];
  /** Traded on fewer than half of the days in the past year. */
  thin: boolean;
};

/** Yahoo's PSX prices before 2013 are full of errors, above all in small stocks. */
const PSX_START = Math.floor(Date.UTC(2013, 0, 1) / 1000 / DAY);

export function buildSeries(
  symbol: string,
  yfSymbol: string,
  market: string,
  home: string,
  data: Chart,
  native: Rate[] | null,
  homeRates: Rate[] | null,
): Series {
  const crypto = market === "crypto", psx = yfSymbol.endsWith(".KA");
  let bars = data.bars;
  if (!crypto) bars = applyMissedSplits(removeGlitches(bars), data.splits, psx ? 1.15 : 1.5);
  if (psx) bars = bars.filter((b) => b.d >= PSX_START);
  const { code, per } = mainCurrency(data.meta.currency || "USD");
  const unit = per * commodityUnitDivisor(yfSymbol);

  let fx: (number | null)[] | null = null;
  if (code !== home) {
    fx = crossRates(bars.map((b) => b.d), native, homeRates);
    const known = fx.findIndex((r) => r !== null);
    if (known === -1) throw new WhatIfError("no_history", `There is no exchange rate history for ${code}.`);
    bars = bars.slice(known);
    fx = fx.slice(known);
  }
  if (bars.length < 5) {
    throw new WhatIfError("no_history", "This one has only just listed, so there is no history to look back on yet.");
  }
  const adj = bars.map((b) => sig(b.a / b.c, 5));
  const wanted = Math.floor(Date.now() / 1000 / DAY) - Math.floor(MAX_YEARS * 365.25);
  return {
    symbol,
    yf_symbol: yfSymbol,
    name: data.meta.longName ?? data.meta.shortName ?? symbol,
    currency: code,
    home,
    days: bars.map((b) => b.d),
    close: bars.map((b) => sig(b.c / unit)),
    ...(adj.some((x) => x < 0.9995) ? { adj } : {}),
    ...(fx ? { fx: fx.map((r) => sig(r!)) } : {}),
    from_start: bars[0].d > wanted + 10,
    // US spin-offs are already in Yahoo's prices, and coins do not demerge.
    drops: crypto || market === "us_stock" || market === "commodity" ? [] : bigDrops(bars),
    thin: !crypto && !yfSymbol.startsWith("^") && data.tradedShare < 0.5,
  };
}

export const HOME_CURRENCIES = ["INR", "USD", "EUR", "PKR"];

export function loadSeries(symbol: string, market: string, home = "INR"): Promise<Series> {
  const yf = whatIfYahooSymbol(symbol, market);
  return seriesCache.get(`${yf}|${home}`, async () => {
    const data = await chart(yf);
    if (!data || data.bars.length < 2) {
      throw new WhatIfError("no_history", `There is no price history for ${symbol.toUpperCase()}.`);
    }
    const { code } = mainCurrency(data.meta.currency || "USD");
    const same = code === home;
    const [native, homeRates] = same ? [null, null] : await Promise.all([usdRates(code), usdRates(home)]);
    return buildSeries(symbol.toUpperCase().trim(), yf, market, home, data, native, homeRates);
  });
}

// ── The answer older app versions expect ─────────────────────────────────────

const r2 = (n: number) => Math.round(n * 100) / 100;

/** One lump sum bought [yearsAgo] years ago, in the shape shipped since 2.0. */
export function lumpSum(s: Series, amount: number, yearsAgo: number, now = new Date()) {
  const start = new Date(now);
  start.setUTCFullYear(start.getUTCFullYear() - yearsAgo);
  const from = Math.floor(start.getTime() / 1000 / DAY);
  const i = s.days.findIndex((d) => d >= from);
  const last = s.close.length - 1;
  if (i === -1 || i === last) throw new WhatIfError("no_history", `There is no price history for ${s.symbol}.`);
  const worth = (k: number) => s.close[k] * (s.fx?.[k] ?? 1);
  const value = amount * worth(last) / worth(i);
  return {
    symbol: s.symbol,
    yf_symbol: s.yf_symbol,
    amount_invested: amount,
    purchase_date: new Date(s.days[i] * DAY * 1000).toISOString(),
    purchase_price: r2(s.close[i]),
    current_price: r2(s.close[last]),
    units: Math.round(amount / worth(i) * 10000) / 10000,
    current_value: r2(value),
    pnl: r2(value - amount),
    pnl_pct: r2((value / amount - 1) * 100),
  };
}

// ── Search ───────────────────────────────────────────────────────────────────

export type Hit = { symbol: string; name: string; market: string; place?: string };

/** Rows of a `SYMBOL|Name` list matching [query], best first. All for "". */
export function searchList(list: string[], query: string, market: string): Hit[] {
  const q = query.toUpperCase().trim();
  const scored: { hit: Hit; score: number; i: number }[] = [];
  list.forEach((row, i) => {
    const cut = row.indexOf("|");
    const symbol = row.slice(0, cut), name = row.slice(cut + 1);
    const ticker = symbol.replace(/\.[A-Z]+$/, "").replace("^", ""), upper = name.toUpperCase();
    let score = -1;
    if (!q) score = 0;
    else if (ticker === q || symbol === q) score = 0;
    else if (ticker.startsWith(q)) score = 1;
    else if (upper.startsWith(q)) score = 2;
    else if (upper.includes(` ${q}`)) score = 3;
    else if (ticker.includes(q) || upper.includes(q)) score = 4;
    if (score >= 0) scored.push({ hit: toHit(symbol, name, market), score, i });
  });
  return scored.sort((a, b) => a.score - b.score || a.i - b.i).map((s) => s.hit);
}

export function toHit(symbol: string, name: string, market: string): Hit {
  const place = market === "europe" ? EUROPE_SUFFIXES[suffixOf(symbol)] : undefined;
  return place ? { symbol, name, market, place } : { symbol, name, market };
}

const US_EXCHANGES = new Set(["NMS", "NYQ", "NGM", "NCM", "ASE", "PCX", "BTS", "BATS"]);

/** Keeps the search results that belong to [market], in the app's own symbols. */
export function filterYahooHits(quotes: any[], market: string): Hit[] {
  const out: Hit[] = [];
  for (const q of quotes ?? []) {
    const s = String(q.symbol ?? "").toUpperCase(), type = q.quoteType;
    if (!s || s.startsWith("0P")) continue;
    const name = q.longname ?? q.longName ?? q.shortname ?? q.shortName ?? s;
    if (market === "crypto") {
      if (type !== "CRYPTOCURRENCY" || !s.endsWith("-USD")) continue;
      out.push(toHit(s, String(name).replace(/ USD$/, ""), market));
    } else if (type !== "EQUITY" && type !== "ETF") {
      continue;
    } else if (market === "us_stock") {
      if (!s.includes(".") && US_EXCHANGES.has(q.exchange)) out.push(toHit(s, name, market));
    } else if (market === "europe") {
      if (EUROPE_SUFFIXES[suffixOf(s)]) out.push(toHit(s, name, market));
    } else if (market === "stock") {
      if (s.endsWith(".NS")) out.push(toHit(s.slice(0, -3), name, market));
    }
  }
  return out;
}

export async function searchYahoo(query: string, market: string): Promise<Hit[]> {
  const json = await yahoo(`/v1/finance/search?q=${encodeURIComponent(query)}&newsCount=0&enableFuzzyQuery=false`);
  return filterYahooHits(json?.quotes, market);
}

/** Drops results Yahoo has no recent prices for, which would fail when opened. */
export async function keepPriced(hits: Hit[]): Promise<Hit[]> {
  if (!hits.length) return hits;
  const good = new Set<string>();
  const symbols = [...new Set(hits.map((h) => whatIfYahooSymbol(h.symbol, h.market)))];
  const batches: string[][] = [];
  for (let i = 0; i < symbols.length; i += 20) batches.push(symbols.slice(i, i + 20));
  await Promise.all(batches.map(async (batch) => {
    const json = await yahoo(`/v7/finance/spark?symbols=${batch.map(encodeURIComponent).join(",")}&range=1mo&interval=1d`);
    for (const r of json?.spark?.result ?? []) {
      const closes = r.response?.[0]?.indicators?.quote?.[0]?.close ?? [];
      if (closes.filter((c: number | null) => c !== null && c > 0).length >= 5) good.add(String(r.symbol).toUpperCase());
    }
  }));
  return hits.filter((h) => good.has(whatIfYahooSymbol(h.symbol, h.market)));
}
