// Which Android notification channel, and FCM data.type, an action_type uses.
// The channel decides the sound, so the ids must match _categoryConfig in
// app/lib/services/notification_service.dart (app/test/notification_routing_test.dart
// checks this file against it).
//
// channelSet is push_tokens.channel_set: what the build on that phone created.
//   1 (or null)  builds up to 2.1.2
//   2            2.1.3 on: own channels for chat, league, news and risk alerts
//   3            the version with Settings > Notification sounds: friends chat too
// Naming a channel the phone does not have drops the push into Android's
// "Miscellaneous", with no pop-up, so never send a new id to an old set.
//
// soundChannels is push_tokens.sound_channels: type -> channel, for the alerts
// whose sound was changed on that phone. Such a channel replaces the usual one,
// which the phone has deleted. tag is action_data.tag; it tells friends chat from
// Titans Room, which share the action_type "chat".
export function channelFor(
  t: string | null | undefined,
  channelSet?: number | null,
  soundChannels?: unknown,
  tag?: unknown,
): { channel: string; type: string } {
  const usual = usualChannelFor(t, channelSet, tag);
  const own = (soundChannels as Record<string, unknown> | null | undefined)?.[usual.type];
  return typeof own === "string" && own.startsWith(`${usual.type}_sound_`)
    ? { channel: own, type: usual.type }
    : usual;
}

// The tray tag of a chat alert, so the app can clear a chat's alerts once it is
// read. One per message, because Android replaces an alert that has the same tag.
// Must match chatAlertTag() in app/lib/services/notification_service.dart.
export function chatAlertTag(
  t: string | null | undefined,
  data?: Record<string, unknown> | null,
): string | undefined {
  if (t !== "chat" || !data?.message_id) return undefined;
  if (data.tag !== "friends_chat") return `titans_room:${data.message_id}`;
  return data.chat_id ? `friends_chat:${data.chat_id}:${data.message_id}` : undefined;
}

function usualChannelFor(
  t: string | null | undefined,
  channelSet?: number | null,
  tag?: unknown,
): { channel: string; type: string } {
  if ((channelSet ?? 1) >= 3 && t === "chat" && tag === "friends_chat") {
    return { channel: "friends_chat_channel_v1", type: "friends_chat" };
  }
  if ((channelSet ?? 1) >= 2) {
    switch (t) {
      case "chat":
        return { channel: "chat_channel_v2", type: "chat" };
      case "league":
        return { channel: "league_channel_v1", type: "league" };
      case "news":
        return { channel: "news_channel_v1", type: "news" };
      case "risk_alert":
        return { channel: "risk_alert_channel_v1", type: "risk_alert" };
      case "wallet":
        return { channel: "reward_channel_v1", type: "reward" };
    }
  }
  switch (t) {
    case "price_alert":
      return { channel: "price_alert_channel_v1", type: "price_alert" };
    case "order":
    case "order_executed":
    case "trade":
    case "expiry":
      return { channel: "order_executed_channel_v1", type: "order_executed" };
    case "order_pending":
      return { channel: "order_pending_channel_v1", type: "order_pending" };
    case "order_failed":
      return { channel: "order_failed_channel_v1", type: "order_failed" };
    case "reward":
      return { channel: "reward_channel_v1", type: "reward" };
    case "chat":
      return { channel: "chat_channel_v1", type: "chat" };
    default:
      return { channel: "broadcast_channel_v1", type: "broadcast" };
  }
}
