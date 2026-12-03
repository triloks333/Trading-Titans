/// Turns a verified App Store transaction into access and virtual cash, using
/// the same database functions as the Razorpay webhook:
///   - top-ups (consumables)  -> payment_orders row (status paid) + apply_paid_topup
///   - subscriptions          -> subscriptions row keyed on the original
///                               transaction + apply_subscription_charge
///
/// Every step is idempotent, so the app (apple-iap-verify) and Apple's server
/// notifications (apple-iap-notifications) can both report the same
/// transaction, in any order, any number of times.
///
/// Only call this with a payload returned by verifyAppleJws.

import type { AppleTransaction } from "./apple_jws.ts";

/// Reads a setting, treating "no permission to read env" (tests) as unset.
function setting(name: string): string | undefined {
  try {
    return Deno.env.get(name);
  } catch {
    return undefined;
  }
}

export const BUNDLE_ID = setting("IOS_BUNDLE_ID") ?? "com.kwm.tradingtitans";

/// App Review and TestFlight purchase in the sandbox, so sandbox transactions
/// must be honoured for review to pass. Set APPLE_IAP_SANDBOX=false to refuse
/// them once the app is live, if you want to.
function sandboxAllowed(): boolean {
  return (setting("APPLE_IAP_SANDBOX") ?? "true").toLowerCase() !== "false";
}

/// A transaction that will never succeed, however often it is retried.
export class GrantRefused extends Error {}

export type GrantResult = {
  sku: string;
  kind: "one_time" | "subscription";
  status: "credited" | "active" | "expired" | "revoked";
};

/// Checks that don't need the database. Exported for tests.
export function checkTransaction(
  tx: AppleTransaction,
  userId: string | null,
  opts: { allowSandbox?: boolean; bundleId?: string } = {},
): void {
  const bundleId = opts.bundleId ?? BUNDLE_ID;
  const allowSandbox = opts.allowSandbox ?? sandboxAllowed();
  if (tx.bundleId !== bundleId) {
    throw new GrantRefused(
      `transaction is for ${tx.bundleId}, not ${bundleId}`,
    );
  }
  if (
    tx.environment !== "Production" &&
    !(allowSandbox && tx.environment === "Sandbox")
  ) {
    throw new GrantRefused(`${tx.environment} transactions are not accepted`);
  }
  if (!tx.transactionId || !tx.originalTransactionId || !tx.productId) {
    throw new GrantRefused("transaction is missing its ids");
  }
  // The app sets appAccountToken to the buyer's user id. When it is present it
  // must match, so one user cannot replay another user's receipt.
  if (
    userId && tx.appAccountToken &&
    tx.appAccountToken.toLowerCase() !== userId.toLowerCase()
  ) {
    throw new GrantRefused("transaction belongs to a different account");
  }
}

export const appleSubscriptionId = (tx: AppleTransaction) =>
  `apple:${tx.originalTransactionId}`;
const appleOrderId = (tx: AppleTransaction) => `apple:${tx.transactionId}`;
const iso = (ms: number) => new Date(ms).toISOString();

/// Who owns this transaction. The app passes the signed-in user; Apple's
/// notifications carry only appAccountToken, or an existing row tells us.
export async function resolveOwner(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  tx: AppleTransaction,
): Promise<string | null> {
  const { data: sub } = await supabase.from("subscriptions")
    .select("user_id").eq("provider_subscription_id", appleSubscriptionId(tx))
    .maybeSingle();
  if (sub?.user_id) return sub.user_id;
  const { data: order } = await supabase.from("payment_orders")
    .select("user_id").eq("provider_order_id", appleOrderId(tx)).maybeSingle();
  if (order?.user_id) return order.user_id;
  return tx.appAccountToken ?? null;
}

export async function grantTransaction(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  tx: AppleTransaction,
  userId: string,
  now: Date = new Date(),
): Promise<GrantResult> {
  checkTransaction(tx, userId);

  const { data: plan } = await supabase.from("plan_catalogue")
    .select("sku, tier, kind, price_paise").eq("sku", tx.productId)
    .maybeSingle();
  if (!plan) throw new GrantRefused(`unknown product ${tx.productId}`);

  if (tx.revocationDate) {
    await revokeTransaction(supabase, tx, plan.kind);
    return { sku: plan.sku, kind: plan.kind, status: "revoked" };
  }

  if (plan.kind === "one_time") {
    return await grantTopup(supabase, tx, userId, plan, now);
  }
  return await grantSubscription(supabase, tx, userId, plan, now);
}

async function grantTopup(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  tx: AppleTransaction,
  userId: string,
  plan: { sku: string; price_paise: number },
  now: Date,
): Promise<GrantResult> {
  const providerOrderId = appleOrderId(tx);
  const { data: existing } = await supabase.from("payment_orders")
    .select("id, user_id, status").eq("provider_order_id", providerOrderId)
    .maybeSingle();

  let orderId: string;
  if (existing) {
    if (existing.user_id !== userId) {
      throw new GrantRefused(
        "transaction was already used by a different account",
      );
    }
    if (existing.status === "refunded") {
      return { sku: plan.sku, kind: "one_time", status: "revoked" };
    }
    orderId = existing.id;
  } else {
    const { data: inserted, error } = await supabase.from("payment_orders")
      .insert({
        user_id: userId,
        sku: plan.sku,
        kind: "one_time",
        provider: "apple",
        provider_order_id: providerOrderId,
        amount_paise: plan.price_paise,
        currency: "INR",
        status: "paid",
        paid_at: iso(tx.purchaseDate ?? now.getTime()),
      }).select("id").single();
    if (error) {
      // A parallel call inserted it first; go round once more.
      if (String(error.message).includes("duplicate key")) {
        return await grantTopup(supabase, tx, userId, plan, now);
      }
      throw new Error(error.message);
    }
    orderId = inserted.id;
  }

  // Credits once: apply_paid_topup is a no-op when credited_at is already set.
  const { error } = await supabase.rpc("apply_paid_topup", {
    p_order_id: orderId,
  });
  if (error) throw new Error(error.message);
  return { sku: plan.sku, kind: "one_time", status: "credited" };
}

async function grantSubscription(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  tx: AppleTransaction,
  userId: string,
  plan: { sku: string; tier: string; price_paise: number },
  now: Date,
): Promise<GrantResult> {
  const subId = appleSubscriptionId(tx);
  const { data: sub } = await supabase.from("subscriptions")
    .select("id, user_id, sku, current_period_end").eq(
      "provider_subscription_id",
      subId,
    )
    .maybeSingle();

  if (sub && sub.user_id !== userId) {
    throw new GrantRefused("subscription belongs to a different account");
  }

  // Upgrades and crossgrades keep the original transaction id but change the
  // product, so the row follows the newest transaction's plan.
  const newer = !sub?.current_period_end ||
    (tx.expiresDate ?? 0) >= new Date(sub.current_period_end).getTime();

  if (!sub) {
    const { error } = await supabase.from("subscriptions").insert({
      user_id: userId,
      sku: plan.sku,
      tier: plan.tier,
      provider: "apple",
      provider_subscription_id: subId,
      status: "created",
    });
    if (error && !String(error.message).includes("duplicate key")) {
      throw new Error(error.message);
    }
  } else if (newer && sub.sku !== plan.sku) {
    const { error } = await supabase.from("subscriptions")
      .update({ sku: plan.sku, tier: plan.tier, updated_at: now.toISOString() })
      .eq("id", sub.id);
    if (error) throw new Error(error.message);
  }

  // One payment_orders row per billing transaction, for revenue reporting.
  // apply_subscription_charge marks it paid.
  const { error: orderErr } = await supabase.from("payment_orders").insert({
    user_id: userId,
    sku: plan.sku,
    kind: "subscription",
    provider: "apple",
    provider_order_id: appleOrderId(tx),
    provider_subscription_id: subId,
    amount_paise: plan.price_paise,
    currency: "INR",
    status: "created",
  });
  if (orderErr && !String(orderErr.message).includes("duplicate key")) {
    throw new Error(orderErr.message);
  }

  const expires = tx.expiresDate ?? 0;
  if (expires <= now.getTime()) {
    // An old renewal (for example from a restore). Recorded, but it must not
    // re-open access that has already lapsed.
    return { sku: plan.sku, kind: "subscription", status: "expired" };
  }
  if (!newer) {
    // Already holding a later period than this transaction; nothing to extend.
    return { sku: sub.sku, kind: "subscription", status: "active" };
  }

  const { error } = await supabase.rpc("apply_subscription_charge", {
    p_provider_subscription_id: subId,
    p_period_start: iso(tx.purchaseDate),
    p_period_end: iso(expires),
  });
  if (error) throw new Error(error.message);
  return { sku: plan.sku, kind: "subscription", status: "active" };
}

/// Refunds and family-sharing revocations. Virtual cash already spent is not
/// clawed back; access ends at the revocation date.
export async function revokeTransaction(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  tx: AppleTransaction,
  kind: "one_time" | "subscription",
): Promise<void> {
  const { error: orderErr } = await supabase.from("payment_orders")
    .update({ status: "refunded" }).eq("provider_order_id", appleOrderId(tx));
  if (orderErr) throw new Error(orderErr.message);

  // An upgrade revokes the old product's transaction, but the subscription
  // carries on under the new product, so leave it alone.
  if (kind !== "subscription" || tx.isUpgraded) return;
  const { error } = await supabase.from("subscriptions")
    .update({
      status: "cancelled",
      current_period_end: iso(tx.revocationDate ?? Date.now()),
      updated_at: new Date().toISOString(),
    })
    .eq("provider_subscription_id", appleSubscriptionId(tx));
  if (error) throw new Error(error.message);
}

/// Status changes Apple reports that are not purchases.
export async function setSubscriptionStatus(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  originalTransactionId: string,
  patch: { status?: string; cancel_at_period_end?: boolean },
): Promise<void> {
  const { error } = await supabase.from("subscriptions")
    .update({ ...patch, updated_at: new Date().toISOString() })
    .eq("provider_subscription_id", `apple:${originalTransactionId}`);
  if (error) throw new Error(error.message);
}
