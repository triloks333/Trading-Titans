import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { contestSymbolKey } from "./symbol.ts";

Deno.test("Indian stocks lose exchange prefixes and series suffixes", () => {
  assertEquals(contestSymbolKey("NSE:RELIANCE-EQ", "stock"), "RELIANCE");
  assertEquals(contestSymbolKey("bse:tcs", "stock"), "TCS");
  assertEquals(contestSymbolKey("INFY.NS", "stock"), "INFY");
  assertEquals(contestSymbolKey("M&M", "stock"), "M&M");
  assertEquals(contestSymbolKey("BAJAJ-AUTO", "stock"), "BAJAJ-AUTO");
});

Deno.test("crypto drops its quote currency", () => {
  assertEquals(contestSymbolKey("btc", "crypto"), "BTC");
  assertEquals(contestSymbolKey("ETHINR", "crypto"), "ETH");
  assertEquals(contestSymbolKey("SOL-USDT", "crypto"), "SOL");
  assertEquals(contestSymbolKey("B/T", "crypto"), "");
});

Deno.test("US tickers use the stored class-share form", () => {
  assertEquals(contestSymbolKey("aapl", "us_stock"), "AAPL");
  assertEquals(contestSymbolKey("BRK.B", "us_stock"), "BRK-B");
  assertEquals(contestSymbolKey("^GSPC", "us_stock"), "");
});

Deno.test("junk is refused", () => {
  assertEquals(contestSymbolKey("", "stock"), "");
  assertEquals(contestSymbolKey("DROP TABLE", "stock"), "");
  assertEquals(contestSymbolKey("a'; --", "stock"), "");
});
