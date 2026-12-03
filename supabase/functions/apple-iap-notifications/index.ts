/// App Store Server Notifications V2. Apple calls this for renewals,
/// cancellations, billing problems, refunds and expiries, including ones that
/// happen while the app is closed. Set its URL in App Store Connect → App →
/// App Information → App Store Server Notifications (Production and Sandbox):
///   https://<project>.supabase.co/functions/v1/apple-iap-notifications
///
/// There is no shared secret: the body is a JWS signed by Apple, and it is
/// rejected unless its certificate chain ends at Apple's root. Deploy with
/// --no-verify-jwt, since Apple sends no Supabase token.
///
/// Each notification is logged once in payment_events (provider 'apple',
/// keyed on notificationUUID). Apple retries anything that does not get a 200.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";
import {
  type AppleNotification,
  type AppleTransaction,
  verifyAppleJws,
} from "../_shared/apple_jws.ts";
import {
  BUNDLE_ID,
  GrantRefused,
  grantTransaction,
  resolveOwner,
  revokeTransaction,
  setSubscriptionStatus,
} from "../_shared/apple_grant.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const ok = (extra: Record<string, unknown> = {}) =>
  new Response(JSON.stringify({ ok: true, ...extra }), {
    headers: { "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method not allowed", { status: 405 });
  }

  const body = await req.json().catch(() => ({}));
  let note: AppleNotification;
  try {
    note = await verifyAppleJws<AppleNotification>(
      String(body.signedPayload ?? ""),
    );
  } catch (_) {
    return new Response("Invalid signature", { status: 401 });
  }
  if (note.data?.bundleId && note.data.bundleId !== BUNDLE_ID) {
    return ok({ ignored: "other bundle" });
  }

  const supabase = createClient(SUPABASE_URL, SERVICE_ROLE);
  const eventType = note.subtype
    ? `${note.notificationType}.${note.subtype}`
    : note.notificationType;

  const { data: event, error: claimErr } = await supabase
    .from("payment_events")
    .upsert(
      {
        provider: "apple",
        provider_event_id: `apple:${note.notificationUUID}`,
        event_type: eventType,
        payload: note,
      },
      { onConflict: "provider_event_id" },
    )
    .select("id, handled_at")
    .single();
  if (claimErr || !event) {
    return new Response("Could not record event", { status: 500 });
  }
  if (event.handled_at) return ok({ duplicate: true });

  try {
    await handle(supabase, note);
    await supabase.from("payment_events")
      .update({ handled_at: new Date().toISOString(), handler_error: null })
      .eq("id", event.id);
    return ok();
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    const permanent = e instanceof GrantRefused;
    await supabase.from("payment_events")
      .update({
        handler_error: message,
        handled_at: permanent ? new Date().toISOString() : null,
      })
      .eq("id", event.id);
    console.error("apple-iap-notifications", eventType, message);
    return new Response(JSON.stringify({ ok: permanent, error: message }), {
      status: permanent ? 200 : 500,
      headers: { "Content-Type": "application/json" },
    });
  }
});

// deno-lint-ignore no-explicit-any
async function handle(supabase: any, note: AppleNotification): Promise<void> {
  if (note.notificationType === "TEST") return;
  const signedTx = note.data?.signedTransactionInfo;
  if (!signedTx) return; // e.g. CONSUMPTION_REQUEST; nothing to change.
  const tx = await verifyAppleJws<AppleTransaction>(signedTx);

  switch (note.notificationType) {
    case "SUBSCRIBED":
    case "DID_RENEW":
    case "OFFER_REDEEMED":
    case "DID_CHANGE_RENEWAL_PREF": // an upgrade takes effect immediately
    case "ONE_TIME_CHARGE": {
      const owner = await resolveOwner(supabase, tx);
      // Bought without an account token and never reported by the app:
      // nothing to attach it to. The app's restore picks it up later.
      if (!owner) throw new GrantRefused("no account for this transaction yet");
      await grantTransaction(supabase, tx, owner);
      return;
    }
    case "DID_CHANGE_RENEWAL_STATUS":
      if (note.subtype === "AUTO_RENEW_DISABLED") {
        await setSubscriptionStatus(supabase, tx.originalTransactionId, {
          status: "cancelled",
          cancel_at_period_end: true,
        });
      } else if (note.subtype === "AUTO_RENEW_ENABLED") {
        await setSubscriptionStatus(supabase, tx.originalTransactionId, {
          status: "active",
          cancel_at_period_end: false,
        });
      }
      return;
    case "DID_FAIL_TO_RENEW":
      // Access still ends at current_period_end, which current_tier respects.
      await setSubscriptionStatus(supabase, tx.originalTransactionId, {
        status: "pending",
      });
      return;
    case "EXPIRED":
    case "GRACE_PERIOD_EXPIRED":
      await setSubscriptionStatus(supabase, tx.originalTransactionId, {
        status: "expired",
      });
      return;
    case "REFUND":
    case "REVOKE": {
      const { data: plan } = await supabase.from("plan_catalogue")
        .select("kind").eq("sku", tx.productId).maybeSingle();
      await revokeTransaction(supabase, tx, plan?.kind ?? "subscription");
      return;
    }
    default:
      return; // PRICE_INCREASE, RENEWAL_EXTENDED and others are logged only.
  }
}
