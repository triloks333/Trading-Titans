import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { stopProblem, stopReached } from "./stop_order.ts";
import { chargesFor, quantityForAmount } from "./charges.ts";

Deno.test("a sell stop fires at or below its trigger, a buy stop at or above", () => {
  assertEquals([96, 95, 94].map((p) => stopReached("sell", 95, p)), [false, true, true]);
  assertEquals([104, 105, 106].map((p) => stopReached("buy", 105, p)), [false, true, true]);
});

Deno.test("a stop on the wrong side of the price is refused", () => {
  assert(stopProblem("sell", 101, 100, null));
  assert(stopProblem("buy", 99, 100, null));
  assertEquals(stopProblem("sell", 95, 100, 94), null);
  assertEquals(stopProblem("buy", 105, 100, 106), null);
  assert(stopProblem("sell", 95, 100, 96));
});

Deno.test("shares plus charges never cost more than the amount", () => {
  for (const amount of [100, 500, 1000, 1100, 99999]) {
    for (const price of [0.5, 37.15, 1300, 130000]) {
      const q = quantityForAmount({}, "stock", amount, price);
      const cost = q * price + chargesFor({}, "stock", "EQUITY", "buy", q, price).total_charges;
      assert(q > 0 && cost <= amount + 0.01, `${amount} at ${price}: ${cost}`);
    }
  }
});
