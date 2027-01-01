import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// Deletes chats older than 30 days: messages, the alerts that quote them, and
// their photos and voice messages. The rules, and the off switch, are in the
// database (migration 20261226000000_chat_30_days.sql).
//
// Called each night by the chat-cleanup cron job. Deploy with verify_jwt off: the
// job proves itself with x-cleanup-key, so no admin key sits in the cron command.
//
// Body: { dry_run }. Anything but `false` only counts.

const FILES_AT_ONCE = 100;
// Edge functions are stopped at 150 seconds; what is left waits for tomorrow.
const TIME_LIMIT_MS = 100_000;

type Found = { bucket: string; path: string };

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false },
  });
  const { data: settings, error } = await db.from("chat_retention").select("run_key, enabled").single();
  if (error) return json({ error: error.message }, 500);
  if (req.headers.get("x-cleanup-key") !== settings.run_key) return json({ error: "not allowed" }, 401);

  const body = await req.json().catch(() => ({}));
  if (body?.dry_run !== false || !settings.enabled) {
    const { data, error } = await db.rpc("chat_purge_preview");
    return error ? json({ error: error.message }, 500) : json({ dry_run: true, would_delete: data });
  }

  const started = Date.now();
  const inTime = () => Date.now() - started < TIME_LIMIT_MS;
  const deleted = { room_messages: 0, friend_messages: 0, alerts: 0, files: 0 };
  try {
    while (inTime()) {
      const { data, error } = await db.rpc("chat_purge_batch");
      if (error) throw error;
      // Switched off halfway through.
      if (!data.enabled) return json({ deleted, stopped: true });
      deleted.room_messages += data.room_messages;
      deleted.friend_messages += data.friend_messages;
      deleted.alerts += data.alerts;
      if (data.room_messages + data.friend_messages + data.alerts === 0) break;
    }
    // Only the Storage API really deletes a file; removing its row would leave it behind.
    while (inTime()) {
      const { data, error } = await db.rpc("chat_purge_files", { p_limit: FILES_AT_ONCE });
      if (error) throw error;
      let gone = 0;
      for (const bucket of new Set((data as Found[]).map((f) => f.bucket))) {
        const paths = (data as Found[]).filter((f) => f.bucket === bucket).map((f) => f.path);
        const { data: removed, error } = await db.storage.from(bucket).remove(paths);
        if (error) throw error;
        gone += removed.length;
      }
      deleted.files += gone;
      // Nothing left, or storage would not let go of these: do not ask for them forever.
      if (gone === 0) break;
    }
  } catch (e) {
    const message = (e as { message?: string }).message ?? String(e);
    console.error("chat-cleanup failed", message, deleted);
    return json({ error: message, deleted }, 500);
  }
  console.log("chat-cleanup", deleted);
  return json({ deleted });
});
