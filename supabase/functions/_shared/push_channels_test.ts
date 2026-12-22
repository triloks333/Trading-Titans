import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { channelFor } from "./push_channels.ts";

Deno.test("builds up to 2.1.2 get exactly the channels they had", () => {
  const had: Record<string, [string, string]> = {
    price_alert: ["price_alert_channel_v1", "price_alert"],
    order: ["order_executed_channel_v1", "order_executed"],
    order_executed: ["order_executed_channel_v1", "order_executed"],
    trade: ["order_executed_channel_v1", "order_executed"],
    expiry: ["order_executed_channel_v1", "order_executed"],
    order_pending: ["order_pending_channel_v1", "order_pending"],
    order_failed: ["order_failed_channel_v1", "order_failed"],
    reward: ["reward_channel_v1", "reward"],
    chat: ["chat_channel_v1", "chat"],
  };
  for (const t of ["league", "news", "risk_alert", "wallet", "general", "custom"]) {
    had[t] = ["broadcast_channel_v1", "broadcast"];
  }
  for (const set of [undefined, null, 1]) {
    for (const [t, [channel, type]] of Object.entries(had)) {
      assertEquals(channelFor(t, set), { channel, type }, `${t} on set ${set}`);
    }
    assertEquals(channelFor(null, set).channel, "broadcast_channel_v1");
  }
});

Deno.test("2.1.3 gets its own channels, and the rest unchanged", () => {
  assertEquals(channelFor("chat", 2), { channel: "chat_channel_v2", type: "chat" });
  assertEquals(channelFor("league", 2), { channel: "league_channel_v1", type: "league" });
  assertEquals(channelFor("news", 2), { channel: "news_channel_v1", type: "news" });
  assertEquals(channelFor("risk_alert", 2), { channel: "risk_alert_channel_v1", type: "risk_alert" });
  assertEquals(channelFor("wallet", 2), { channel: "reward_channel_v1", type: "reward" });
  for (const t of ["order", "order_pending", "price_alert", "reward", "general", null]) {
    assertEquals(channelFor(t, 2), channelFor(t, 1), String(t));
  }
});
