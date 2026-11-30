/// Verifies data signed by the App Store: StoreKit 2 transactions and App Store
/// Server Notifications V2. Both arrive as a JWS whose header carries the
/// signing certificate chain in `x5c` (leaf, Apple intermediate, Apple root).
///
/// Nothing here calls Apple. The signature and the chain are checked locally,
/// the way Apple documents it:
///   1. every certificate is inside its validity window
///   2. each certificate is signed by the next one in the chain
///   3. the last one is Apple Root CA - G3, matched by its SHA-256 fingerprint
///   4. the leaf and intermediate carry Apple's marker extensions
///   5. the JWS signature (ES256) verifies with the leaf's public key
///
/// A payload that fails any step is rejected. Because the root is pinned, a
/// client cannot forge a purchase by signing its own JWS: it would need a
/// certificate chain that ends at Apple's root.

import * as x509 from "npm:@peculiar/x509@1.12.3";
import {
  compactVerify,
  decodeProtectedHeader,
  importX509,
} from "npm:jose@5.9.6";

/// SHA-256 of Apple Root CA - G3
/// (https://www.apple.com/certificateauthority/AppleRootCA-G3.cer).
export const APPLE_ROOT_CA_G3_SHA256 =
  "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179";

/// Present on the leaf that signs App Store receipts and transactions.
const LEAF_MARKER_OID = "1.2.840.113635.100.6.11.1";
/// Present on Apple's WWDR intermediate.
const INTERMEDIATE_MARKER_OID = "1.2.840.113635.100.6.2.1";

export class AppleJwsError extends Error {}

export interface VerifyOptions {
  /// Overrides the pinned root, for tests only.
  rootSha256?: string;
  /// Overrides the clock, for tests only.
  now?: Date;
}

function toHex(buf: ArrayBuffer): string {
  return Array.from(new Uint8Array(buf))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

async function verifyChain(x5c: string[], opts: VerifyOptions): Promise<void> {
  if (x5c.length !== 3) {
    throw new AppleJwsError(
      `expected 3 certificates in x5c, got ${x5c.length}`,
    );
  }
  const certs = x5c.map((b64) => new x509.X509Certificate(b64));
  const now = opts.now ?? new Date();

  for (const c of certs) {
    if (now < c.notBefore || now > c.notAfter) {
      throw new AppleJwsError(
        `certificate ${c.subject} is outside its validity period`,
      );
    }
  }

  for (let i = 0; i < certs.length - 1; i++) {
    const ok = await certs[i].verify({
      publicKey: await certs[i + 1].publicKey.export(),
      signatureOnly: true,
    });
    if (!ok) {
      throw new AppleJwsError(
        `certificate ${i} is not signed by certificate ${i + 1}`,
      );
    }
  }

  const root = certs[certs.length - 1];
  const rootOk = await root.verify({ signatureOnly: true }); // self-signed
  const fingerprint = toHex(await root.getThumbprint("SHA-256"));
  const expected = (opts.rootSha256 ?? APPLE_ROOT_CA_G3_SHA256).toLowerCase();
  if (!rootOk || fingerprint !== expected) {
    throw new AppleJwsError(
      "certificate chain does not end at Apple Root CA - G3",
    );
  }

  if (!certs[0].getExtension(LEAF_MARKER_OID)) {
    throw new AppleJwsError(
      "signing certificate is not an App Store certificate",
    );
  }
  if (!certs[1].getExtension(INTERMEDIATE_MARKER_OID)) {
    throw new AppleJwsError("intermediate certificate is not Apple's");
  }
}

/// Verifies [token] and returns its decoded payload.
export async function verifyAppleJws<T = Record<string, unknown>>(
  token: string,
  opts: VerifyOptions = {},
): Promise<T> {
  if (typeof token !== "string" || token.split(".").length !== 3) {
    throw new AppleJwsError("not a compact JWS");
  }

  let header: { alg?: string; x5c?: string[] };
  try {
    header = decodeProtectedHeader(token) as typeof header;
  } catch {
    throw new AppleJwsError("unreadable JWS header");
  }
  if (header.alg !== "ES256") {
    throw new AppleJwsError(`unexpected alg ${header.alg}`);
  }
  if (!Array.isArray(header.x5c)) throw new AppleJwsError("missing x5c");

  await verifyChain(header.x5c, opts);

  const pem = `-----BEGIN CERTIFICATE-----\n${
    header.x5c[0]
  }\n-----END CERTIFICATE-----`;
  const key = await importX509(pem, "ES256");
  let payload: Uint8Array;
  try {
    ({ payload } = await compactVerify(token, key, { algorithms: ["ES256"] }));
  } catch {
    throw new AppleJwsError("JWS signature does not verify");
  }
  return JSON.parse(new TextDecoder().decode(payload)) as T;
}

/// The fields of a signed transaction this app uses.
/// https://developer.apple.com/documentation/appstoreserverapi/jwstransactiondecodedpayload
export interface AppleTransaction {
  transactionId: string;
  originalTransactionId: string;
  bundleId: string;
  productId: string;
  /// Milliseconds since the epoch.
  purchaseDate: number;
  /// Milliseconds since the epoch; subscriptions only.
  expiresDate?: number;
  /// "Auto-Renewable Subscription" | "Non-Consumable" | "Consumable" | "Non-Renewing Subscription"
  type: string;
  appAccountToken?: string;
  environment: "Sandbox" | "Production" | "Xcode" | "LocalTesting";
  revocationDate?: number;
  isUpgraded?: boolean;
  /// Price in milliunits of [currency].
  price?: number;
  currency?: string;
  storefront?: string;
}

/// https://developer.apple.com/documentation/appstoreservernotifications/responsebodyv2decodedpayload
export interface AppleNotification {
  notificationType: string;
  subtype?: string;
  notificationUUID: string;
  data?: {
    bundleId?: string;
    environment?: string;
    signedTransactionInfo?: string;
    signedRenewalInfo?: string;
  };
}
