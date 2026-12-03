/// Called by the iOS app right after a StoreKit purchase or restore. The app
/// sends the signed transaction(s) StoreKit gave it; this checks Apple's
/// signature, then grants the plan or top-up to the signed-in user.
///
/// Body: { "signedTransaction": "<JWS>" }  or  { "signedTransactions": ["<JWS>", ...] }
/// Reply: { "tier": "free" | "pro" | "titan", "results": [ { sku, kind, status } | { error } ] }
///
/// The app only finishes the StoreKit transaction once this returns 200 for
/// it, so a failed call is retried by StoreKit on the next launch.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";
import { corsHeaders, handleCors } from "../_shared/cors.ts";
import {
  AppleJwsError,
  type AppleTransaction,
  verifyAppleJws,
} from "../_shared/apple_jws.ts";
import { GrantRefused, grantTransaction } from "../_shared/apple_grant.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;

/// A restore can return many transactions; cap the work per call.
const MAX_TRANSACTIONS = 50;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  const cors = handleCors(req);
  if (cors) return cors;
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const jwt = (req.headers.get("Authorization") ?? "").replace(
    /^Bearer\s+/i,
    "",
  );
  if (!jwt) return json({ error: "Missing Authorization" }, 401);
  const userClient = createClient(SUPABASE_URL, ANON, {
    global: { headers: { Authorization: `Bearer ${jwt}` } },
  });
  const { data: userData, error: userErr } = await userClient.auth.getUser();
  if (userErr || !userData?.user) return json({ error: "Invalid token" }, 401);
  const user = userData.user;
  if ((user as { is_anonymous?: boolean }).is_anonymous === true) {
    return json({ error: "Please create an account before purchasing." }, 403);
  }

  const body = await req.json().catch(() => ({}));
  const tokens: string[] = Array.isArray(body.signedTransactions)
    ? body.signedTransactions.filter((t: unknown) => typeof t === "string")
    : typeof body.signedTransaction === "string"
    ? [body.signedTransaction]
    : [];
  if (tokens.length === 0) {
    return json({ error: "signedTransaction required" }, 400);
  }
  if (tokens.length > MAX_TRANSACTIONS) {
    return json({ error: "too many transactions" }, 400);
  }

  const supabase = createClient(SUPABASE_URL, SERVICE_ROLE);
  const results: unknown[] = [];
  let retryable = false;

  for (const token of tokens) {
    try {
      const tx = await verifyAppleJws<AppleTransaction>(token);
      const granted = await grantTransaction(supabase, tx, user.id);
      results.push({ transactionId: tx.transactionId, ...granted });
    } catch (e) {
      const message = e instanceof Error ? e.message : String(e);
      const permanent = e instanceof AppleJwsError || e instanceof GrantRefused;
      if (!permanent) retryable = true;
      console.error("apple-iap-verify", user.id, message);
      results.push({ error: message, permanent });
    }
  }

  const { data: tier } = await supabase.rpc("current_tier", {
    p_user_id: user.id,
  });

  // 500 tells the app to keep the transaction unfinished and try again later.
  // A permanent refusal (bad signature, someone else's receipt) gets a 200 so
  // StoreKit stops retrying it.
  return json({ tier: tier ?? "free", results }, retryable ? 500 : 200);
});
