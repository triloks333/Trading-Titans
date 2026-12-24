import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { FLAT_VOL, loadVols, pickVol } from "./option_vol.ts";

const points = [
  { e: "2026-12-29", k: 200, v: 0.33 },
  { e: "2026-12-29", k: 205, v: 0.36 },
  { e: "2027-01-28", k: 205, v: 0.29 },
];

// The app's option_pricing_test.dart has the same cases: both must pick alike.
Deno.test("a strike uses its own volatility, else the nearest strike of that expiry", () => {
  assertEquals(pickVol(points, "2026-12-29", 205), 0.36);
  assertEquals(pickVol(points, "2026-12-29T00:00:00.000", 205), 0.36);
  assertEquals(pickVol(points, "2026-12-29", 260), 0.36);
  assertEquals(pickVol(points, "2026-12-29", 202.5), 0.33, "the lower strike on a tie");
  assertEquals(pickVol([...points].reverse(), "2026-12-29", 202.5), 0.33);
});

Deno.test("no close to read from means the flat volatility", () => {
  assertEquals(pickVol(points, "2027-02-25", 205), FLAT_VOL);
  assertEquals(pickVol([], "2026-12-29", 205), FLAT_VOL);
  assertEquals(pickVol(points, null, 205), FLAT_VOL);
});

Deno.test("a failed read never stops an order", async () => {
  assertEquals(await loadVols("DOWN", () => Promise.reject(new Error("timeout"))), []);
  assertEquals(await loadVols("ODD", () => Promise.resolve({ message: "no such function" })), []);
  assertEquals(await loadVols("OK", () => Promise.resolve(points)), points);
  assertEquals(await loadVols("OK", () => Promise.reject(new Error("timeout"))), points);
});
