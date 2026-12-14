import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { quoteKey } from "./quote_universe.ts";

Deno.test("quoteKey keeps ETF and share symbols whole", () => {
  assertEquals(quoteKey("NV20BEES", "stock"), "NV20BEES");
  assertEquals(quoteKey("NV20", "stock"), "NV20");
  assertEquals(quoteKey("3MINDIA", "stock"), "3MINDIA");
  assertEquals(quoteKey("M&M", "stock"), "M&M");
});

Deno.test("quoteKey strips exchange prefixes and series suffixes like the app", () => {
  assertEquals(quoteKey("NSE:RELIANCE-EQ", "stock"), "RELIANCE");
  assertEquals(quoteKey("CREDENT-SM", "stock"), "CREDENT");
  assertEquals(quoteKey("^NSEI", "stock"), "NIFTY");
});

Deno.test("quoteKey prices F&O contracts off their underlying", () => {
  assertEquals(quoteKey("WIPRO-2026-12-29-205-CE", "stock"), "WIPRO");
  assertEquals(quoteKey("NTPC-2026-12-29-327.5-CE", "stock"), "NTPC");
  assertEquals(quoteKey("NIFTY26DECFUT", "stock"), "NIFTY");
  assertEquals(quoteKey("HDFCBANK26DEC1700CE", "stock"), "HDFCBANK");
});

Deno.test("quoteKey leaves other markets' symbols as typed", () => {
  assertEquals(quoteKey("BRK-B", "us_stock"), "BRK-B");
  assertEquals(quoteKey("GC=F", "commodity"), "GC=F");
});
