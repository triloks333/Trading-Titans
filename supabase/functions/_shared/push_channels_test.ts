import { assertEquals } from "https://deno.land/std@0.177.0/testing/asserts.ts";
import { channelFor, chatAlertTag } from "./push_channels.ts";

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

Deno.test("a sound chosen on the phone replaces only that alert's channel", () => {
  const own = { chat: "chat_sound_abc", order_executed: "order_executed_sound_abc" };
  assertEquals(channelFor("chat", 2, own), { channel: "chat_sound_abc", type: "chat" });
  assertEquals(channelFor("trade", 2, own), { channel: "order_executed_sound_abc", type: "order_executed" });
  assertEquals(channelFor("news", 2, own), channelFor("news", 2));
});

Deno.test("anything unexpected in sound_channels is ignored", () => {
  for (const own of [undefined, null, {}, [], "x", 3, { chat: null }, { chat: 5 }, { chat: "" }, { chat: "news_sound_abc" }]) {
    assertEquals(channelFor("chat", 2, own), channelFor("chat", 2), JSON.stringify(own));
  }
});

Deno.test("friends chat has its own channel from set 3, and stays with chat before it", () => {
  assertEquals(channelFor("chat", 3, {}, "friends_chat"), { channel: "friends_chat_channel_v1", type: "friends_chat" });
  assertEquals(
    channelFor("chat", 3, { friends_chat: "friends_chat_sound_a", chat: "chat_sound_b" }, "friends_chat"),
    { channel: "friends_chat_sound_a", type: "friends_chat" },
  );
  assertEquals(channelFor("chat", 3, {}, "@everyone"), channelFor("chat", 2));
  assertEquals(channelFor("chat", 2, {}, "friends_chat"), channelFor("chat", 2));
  assertEquals(channelFor("chat", 1, null, "friends_chat"), channelFor("chat", 1));
  for (const t of ["order", "league", "news", "risk_alert", "wallet", null]) {
    assertEquals(channelFor(t, 3), channelFor(t, 2), String(t));
  }
});

Deno.test("a chat alert's tag names its chat, and other alerts have none", () => {
  assertEquals(chatAlertTag("chat", { tag: "friends_chat", chat_id: "c1", message_id: "m1" }), "friends_chat:c1:m1");
  assertEquals(chatAlertTag("chat", { tag: "friends_chat", message_id: "m1" }), undefined);
  assertEquals(chatAlertTag("chat", { tag: "@everyone", message_id: "m1" }), "titans_room:m1");
  assertEquals(chatAlertTag("chat", { message_id: "m1" }), "titans_room:m1");
  assertEquals(chatAlertTag("chat", null), undefined);
  assertEquals(chatAlertTag("user_report", { message_id: "m1" }), undefined);
});
