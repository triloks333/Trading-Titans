import { assert, assertAlmostEquals, assertEquals } from "jsr:@std/assert@1";
import {
  applyMissedSplits, type Bar, bigDrops, buildSeries, crossRates, filterYahooHits, lumpSum, mainCurrency,
  parseChart, removeGlitches, searchList, whatIfYahooSymbol,
} from "./whatif_data.ts";
import { EUROPE_LIST, PAKISTAN_LIST, US_LIST } from "./whatif_universe.ts";

const bars = (...prices: number[]): Bar[] => prices.map((c, i) => ({ d: 20000 + i, c, a: c }));
const closes = (b: Bar[]) => b.map((x) => Math.round(x.c * 100) / 100);

Deno.test("symbols: the tickers that used to fail now reach Yahoo", () => {
  const cases: [string, string, string][] = [
    ["RELIANCE", "stock", "RELIANCE.NS"], ["NSE:RELIANCE-EQ", "stock", "RELIANCE.NS"],
    ["BAJAJ-AUTO", "stock", "BAJAJ-AUTO.NS"], ["NIFTY 50", "stock", "^NSEI"], ["BANKNIFTY", "stock", "^NSEBANK"],
    ["ZOMATO", "stock", "ETERNAL.NS"], ["TATAMOTORS", "stock", "TMPV.NS"],
    ["BTC", "crypto", "BTC-INR"], ["POL", "crypto", "POL28321-USD"], ["PEPE24478-USD", "crypto", "PEPE24478-USD"],
    ["AAPL", "us_stock", "AAPL"], ["BRK.B", "us_stock", "BRK-B"], ["BRK-B", "us_stock", "BRK-B"],
    ["HBL", "pakistan_stock", "HBL.KA"], ["HBL.KA", "pakistan_stock", "HBL.KA"],
    ["NOVO-B.CO", "europe", "NOVO-B.CO"], ["ENI", "italy_stock", "ENI.MI"], ["GC=F", "commodity", "GC=F"],
    // A coin's ticker on the Indian market is a share, not the coin.
    ["ADA", "stock", "ADA.NS"],
  ];
  for (const [s, m, want] of cases) assertEquals(whatIfYahooSymbol(s, m), want, `${s}/${m}`);
});

Deno.test("glitch: a few days at another level are dropped, a real fall is kept", () => {
  assertEquals(closes(removeGlitches(bars(1456, 292, 288, 285, 1413, 1420))), [1456, 1413, 1420]);
  assertEquals(closes(removeGlitches(bars(47, 94, 47.5))), [47, 47.5]);
  assertEquals(closes(removeGlitches(bars(100, 40, 41, 42, 40, 39, 41, 42))), [100, 40, 41, 42, 40, 39, 41, 42]);
});

Deno.test("splits: a missed one is applied, an adjusted one is left alone", () => {
  // LUCK.KA: 5:1, the price moved 11 days before Yahoo's date.
  assertEquals(closes(applyMissedSplits(bars(1500, 1561, 320, 325), [{ d: 20013, k: 5 }])), [300, 312.2, 320, 325]);
  // SYS.KA: the same 5:1 showed up in two steps.
  assertEquals(closes(applyMissedSplits(bars(540, 543.8, 270, 268.8, 108.8, 110), [{ d: 20010, k: 5 }])), [108, 108.76, 108.8, 110]);
  // Already adjusted by Yahoo.
  assertEquals(closes(applyMissedSplits(bars(100, 101, 102, 103), [{ d: 20002, k: 2 }])), [100, 101, 102, 103]);
  // A 2:1 split does not explain an 80% crash.
  assertEquals(closes(applyMissedSplits(bars(100, 20, 21), [{ d: 20001, k: 2 }])), [100, 20, 21]);
});

Deno.test("drops: a demerger-sized fall is reported with its date", () => {
  assertEquals(bigDrops(bars(660.75, 395.45, 400)), [{ d: 20001, pct: 40 }]);
  assertEquals(bigDrops(bars(100, 80, 70)), []);
});

Deno.test("exchange rates carry over holidays and start when both are known", () => {
  const inr = [{ d: 10, r: 80 }, { d: 12, r: 90 }], pkr = [{ d: 11, r: 200 }];
  assertEquals(crossRates([9, 10, 11, 12, 13], null, inr), [null, 80, 80, 90, 90]);
  assertEquals(crossRates([10, 11, 12], pkr, inr), [null, 0.4, 0.45]);
  assertEquals(mainCurrency("GBp"), { code: "GBP", per: 100 });
});

const chartOf = (currency: string, prices: (number | null)[], adj?: number[]) =>
  parseChart({
    meta: { currency, gmtoffset: 0, longName: "Test" },
    timestamp: prices.map((_, i) => (20000 + i) * 86400),
    indicators: { quote: [{ close: prices, volume: prices.map(() => 10) }], adjclose: [{ adjclose: adj ?? prices }] },
  })!;

Deno.test("series: pence become pounds, rupees come from both rates, gaps are skipped", () => {
  const s = buildSeries("VOD.L", "VOD.L", "europe", "INR", chartOf("GBp", [100, null, 110, 120, 130, 140, 150]),
    [{ d: 19990, r: 0.8 }], [{ d: 19990, r: 80 }, { d: 20006, r: 88 }]);
  assertEquals([s.currency, s.home], ["GBP", "INR"]);
  assertEquals(s.close, [1, 1.1, 1.2, 1.3, 1.4, 1.5]);
  assertEquals([s.fx![0], s.fx![5]], [100, 110]);
  assertEquals(s.adj, undefined);
  assertEquals(s.from_start, true);
});

Deno.test("older apps get the same answer shape, including the currency move", () => {
  const s = buildSeries("T", "T", "us_stock", "INR", chartOf("USD", [10, 11, 12, 13, 14, 20]), null,
    [{ d: 19990, r: 80 }, { d: 20005, r: 88 }]);
  const r = lumpSum(s, 10000, 1, new Date((20000 + 365) * 86400_000));
  assertAlmostEquals(r.current_value, 22000, 0.01); // doubled in dollars, and the dollar rose 10%
  assertEquals([r.purchase_price, r.current_price, r.pnl_pct], [10, 20, 120]);
});

Deno.test("search: best match first, right market only", () => {
  assertEquals(searchList(PAKISTAN_LIST, "hbl", "pakistan_stock")[0].symbol, "HBL.KA");
  assertEquals(searchList(PAKISTAN_LIST, "lucky cement", "pakistan_stock")[0].symbol, "LUCK.KA");
  assertEquals(searchList(EUROPE_LIST, "sap", "europe")[0], { symbol: "SAP.DE", name: "SAP", market: "europe", place: "Germany" });
  assertEquals(searchList(US_LIST, "", "us_stock").length, US_LIST.length);
  const hits = [
    { symbol: "SHEL", exchange: "NYQ", quoteType: "EQUITY", longname: "Shell plc" },
    { symbol: "SHEL.L", exchange: "LSE", quoteType: "EQUITY", longname: "Shell plc" },
    { symbol: "SHEL.BA", exchange: "BUE", quoteType: "EQUITY", longname: "Shell plc" },
    { symbol: "RYDAF", exchange: "PNK", quoteType: "EQUITY", longname: "Shell plc" },
    { symbol: "PEPE24478-USD", exchange: "CCC", quoteType: "CRYPTOCURRENCY", shortname: "Pepe USD" },
  ];
  assertEquals(filterYahooHits(hits, "us_stock").map((h) => h.symbol), ["SHEL"]);
  assertEquals(filterYahooHits(hits, "europe").map((h) => h.symbol), ["SHEL.L"]);
  assertEquals(filterYahooHits(hits, "crypto"), [{ symbol: "PEPE24478-USD", name: "Pepe", market: "crypto" }]);
});

Deno.test("lists: no duplicates, every row has a name", () => {
  for (const list of [US_LIST, EUROPE_LIST, PAKISTAN_LIST]) {
    assertEquals(new Set(list.map((r) => r.split("|")[0])).size, list.length);
    assert(list.every((r) => /^[^|]+\|[^|]+$/.test(r)));
  }
});
