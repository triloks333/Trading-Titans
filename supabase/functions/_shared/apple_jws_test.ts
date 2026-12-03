import {
  assertEquals,
  assertRejects,
} from "https://deno.land/std@0.208.0/assert/mod.ts";
import * as x509 from "npm:@peculiar/x509@1.12.3";
import { CompactSign } from "npm:jose@5.9.6";
import { AppleJwsError, verifyAppleJws } from "./apple_jws.ts";

// A throwaway chain shaped like Apple's: root -> intermediate -> leaf, with the
// same marker extensions. The verifier is pointed at this root's fingerprint,
// so every check except "is it really Apple's root" runs for real.

const alg = { name: "ECDSA", namedCurve: "P-256", hash: "SHA-256" } as const;
x509.cryptoProvider.set(crypto);

const marker = (oid: string) =>
  new x509.Extension(oid, false, new Uint8Array([5, 0]));

async function makeChain(opts: { leafMarker?: boolean } = {}) {
  const notBefore = new Date("2025-01-01T00:00:00Z");
  const notAfter = new Date("2035-01-01T00:00:00Z");
  const rootKeys = await crypto.subtle.generateKey(alg, true, [
    "sign",
    "verify",
  ]);
  const root = await x509.X509CertificateGenerator.createSelfSigned({
    serialNumber: "01",
    name: "CN=Test Root",
    notBefore,
    notAfter,
    keys: rootKeys,
    signingAlgorithm: alg,
    extensions: [new x509.BasicConstraintsExtension(true, undefined, true)],
  });
  const interKeys = await crypto.subtle.generateKey(alg, true, [
    "sign",
    "verify",
  ]);
  const inter = await x509.X509CertificateGenerator.create({
    serialNumber: "02",
    subject: "CN=Test Intermediate",
    issuer: root.subject,
    notBefore,
    notAfter,
    publicKey: interKeys.publicKey,
    signingKey: rootKeys.privateKey,
    signingAlgorithm: alg,
    extensions: [
      new x509.BasicConstraintsExtension(true, 0, true),
      marker("1.2.840.113635.100.6.2.1"),
    ],
  });
  const leafKeys = await crypto.subtle.generateKey(alg, true, [
    "sign",
    "verify",
  ]);
  const leaf = await x509.X509CertificateGenerator.create({
    serialNumber: "03",
    subject: "CN=Test Leaf",
    issuer: inter.subject,
    notBefore,
    notAfter,
    publicKey: leafKeys.publicKey,
    signingKey: interKeys.privateKey,
    signingAlgorithm: alg,
    extensions: opts.leafMarker === false
      ? []
      : [marker("1.2.840.113635.100.6.11.1")],
  });
  const b64 = (c: x509.X509Certificate) =>
    btoa(String.fromCharCode(...new Uint8Array(c.rawData)));
  const fp = Array.from(new Uint8Array(await root.getThumbprint("SHA-256")))
    .map((b) => b.toString(16).padStart(2, "0")).join("");
  return {
    x5c: [b64(leaf), b64(inter), b64(root)],
    leafKey: leafKeys.privateKey,
    rootSha256: fp,
  };
}

async function sign(payload: unknown, x5c: string[], key: CryptoKey) {
  return await new CompactSign(
    new TextEncoder().encode(JSON.stringify(payload)),
  )
    .setProtectedHeader({ alg: "ES256", x5c })
    .sign(key);
}

const now = new Date("2026-11-30T00:00:00Z");
const tx = {
  transactionId: "2000000001",
  productId: "pro_monthly",
  bundleId: "com.kwm.tradingtitans",
};

Deno.test("accepts a JWS signed by a chain ending at the pinned root", async () => {
  const c = await makeChain();
  const jws = await sign(tx, c.x5c, c.leafKey);
  const out = await verifyAppleJws<typeof tx>(jws, {
    rootSha256: c.rootSha256,
    now,
  });
  assertEquals(out.productId, "pro_monthly");
});

Deno.test("rejects a chain that ends at a different root", async () => {
  const c = await makeChain();
  const jws = await sign(tx, c.x5c, c.leafKey);
  // Default options pin Apple's real root, which this chain is not.
  await assertRejects(() => verifyAppleJws(jws, { now }), AppleJwsError);
});

Deno.test("rejects a payload edited after signing", async () => {
  const c = await makeChain();
  const jws = await sign(tx, c.x5c, c.leafKey);
  const [h, , s] = jws.split(".");
  const forged = btoa(JSON.stringify({ ...tx, productId: "titan_annual" }))
    .replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  await assertRejects(
    () =>
      verifyAppleJws(`${h}.${forged}.${s}`, { rootSha256: c.rootSha256, now }),
    AppleJwsError,
  );
});

Deno.test("rejects a JWS signed by a key that is not the leaf's", async () => {
  const c = await makeChain();
  const other = await crypto.subtle.generateKey(alg, true, ["sign", "verify"]);
  const jws = await sign(tx, c.x5c, other.privateKey);
  await assertRejects(
    () => verifyAppleJws(jws, { rootSha256: c.rootSha256, now }),
    AppleJwsError,
  );
});

Deno.test("rejects a leaf without Apple's marker extension", async () => {
  const c = await makeChain({ leafMarker: false });
  const jws = await sign(tx, c.x5c, c.leafKey);
  await assertRejects(
    () => verifyAppleJws(jws, { rootSha256: c.rootSha256, now }),
    AppleJwsError,
  );
});

Deno.test("rejects certificates outside their validity window", async () => {
  const c = await makeChain();
  const jws = await sign(tx, c.x5c, c.leafKey);
  await assertRejects(
    () =>
      verifyAppleJws(jws, {
        rootSha256: c.rootSha256,
        now: new Date("2040-01-01T00:00:00Z"),
      }),
    AppleJwsError,
  );
});

Deno.test("rejects garbage", async () => {
  await assertRejects(() => verifyAppleJws("not-a-jws"), AppleJwsError);
});
