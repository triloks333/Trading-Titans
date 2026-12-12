import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { prefKeyFor } from "./notification_prefs.ts";

Deno.test("each Settings switch covers its action types", () => {
  for (const t of ["price_alert", "portfolio", "big_mover"]) {
    assertEquals(prefKeyFor(t), "price", t);
  }
  for (
    const t of [
      "order",
      "order_executed",
      "order_pending",
      "order_failed",
      "trade",
      "expiry",
      "risk_alert",
    ]
  ) {
    assertEquals(prefKeyFor(t), "orders", t);
  }
  for (const t of ["reward", "league", "streak"]) {
    assertEquals(prefKeyFor(t), "league", t);
  }
  assertEquals(prefKeyFor("news"), "news");
});

Deno.test("chat, account and broadcast messages are never switched off here", () => {
  for (
    const t of [
      "chat",
      "chat_digest",
      "wallet",
      "custom",
      "broadcast",
      "general",
      null,
      undefined,
    ]
  ) {
    assertEquals(prefKeyFor(t), null, String(t));
  }
});
