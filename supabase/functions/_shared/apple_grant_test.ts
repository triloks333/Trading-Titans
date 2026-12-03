import { assertThrows } from "https://deno.land/std@0.208.0/assert/mod.ts";
import { checkTransaction, GrantRefused } from "./apple_grant.ts";
import type { AppleTransaction } from "./apple_jws.ts";

const user = "6f1c1a52-6c1e-4b8c-9d2a-1f6e2b3c4d5e";
const base: AppleTransaction = {
  transactionId: "2000000002",
  originalTransactionId: "2000000001",
  bundleId: "com.kwm.tradingtitans",
  productId: "pro_monthly",
  purchaseDate: Date.parse("2026-11-30T00:00:00Z"),
  expiresDate: Date.parse("2026-12-30T00:00:00Z"),
  type: "Auto-Renewable Subscription",
  appAccountToken: user,
  environment: "Production",
};

Deno.test("accepts the buyer's own production transaction", () => {
  checkTransaction(base, user, { allowSandbox: false });
});

Deno.test("accepts sandbox only when allowed", () => {
  const tx = { ...base, environment: "Sandbox" as const };
  checkTransaction(tx, user, { allowSandbox: true });
  assertThrows(
    () => checkTransaction(tx, user, { allowSandbox: false }),
    GrantRefused,
  );
});

Deno.test("refuses Xcode test transactions", () => {
  assertThrows(
    () =>
      checkTransaction({ ...base, environment: "Xcode" }, user, {
        allowSandbox: true,
      }),
    GrantRefused,
  );
});

Deno.test("refuses another app's transaction", () => {
  assertThrows(
    () => checkTransaction({ ...base, bundleId: "com.other.app" }, user),
    GrantRefused,
  );
});

Deno.test("refuses a transaction bought by a different account", () => {
  assertThrows(
    () => checkTransaction(base, "00000000-0000-0000-0000-000000000000"),
    GrantRefused,
  );
});

Deno.test("accepts a transaction without an account token", () => {
  checkTransaction({ ...base, appAccountToken: undefined }, user);
});
