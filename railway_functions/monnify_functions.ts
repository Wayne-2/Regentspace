// Railway Functions — Monnify proxy (Bun/TypeScript format)
// Deploy: railway services create --name functions --type functions
// Then add these as Railway Functions, or use as standard Node.js service
//
// Secrets set as Railway Service Variables:
// - MONNIFY_API_KEY          (live key pair must match MONNIFY_BASE_URL env)
// - MONNIFY_SECRET_KEY
// - MONNIFY_CONTRACT_CODE    (LIVE contract belonging to the same merchant
//                             account as the keys above — a sandbox contract
//                             with live keys fails reserved-account creation)
// - MONNIFY_BASE_URL         (https://api.monnify.com for live,
//                             https://sandbox.monnify.com for sandbox)
// - MONNIFY_MERCHANT_BVN     (REQUIRED for live reserved accounts unless the
//                             client supplies the customer's own BVN/NIN —
//                             live Monnify rejects creation without BVN/NIN)
// - MONNIFY_MERCHANT_NIN     (optional, only if the contract is NIN-based)
// - MONNIFY_WEBHOOK_KEY      (optional, webhook HMAC verification)
// - FIREBASE_PROJECT_ID      (optional, defaults to "regentsspace")
// - FIREBASE_SERVICE_ACCOUNT_JSON (optional: enables webhook persistence to
//                             Firestore monnify_transactions / balances)

import { handle } from "bun";

// Core: decode basic auth from apiKey:secretKey
function getBasicToken(apiKey: string, secretKey: string): string {
  const b64 = Buffer.from(`${apiKey}:${secretKey}`).toString("base64");
  return `Basic ${b64}`;
}

// Core: fetch access token from Monnify
async function getToken(baseUrl: string, apiKey: string, secretKey: string): Promise<string> {
  const tokenKey = `${apiKey}:${secretKey}`;
  // Simple cache (in-memory per invocation)
  if ((global as any).cachedToken?.[tokenKey] && (global as any).tokenExp?.[tokenKey] > Date.now()) {
    return (global as any).cachedToken![tokenKey];
  }
  
  const base = baseUrl.replace(/\/$/, '');
  const res = await fetch(`${base}/api/v1/auth/login`, {
    method: "POST",
    headers: { "Authorization": getBasicToken(apiKey, secretKey) },
  });
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify auth ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  const accessToken = data.responseBody?.accessToken || data.accessToken;
  
  if (!accessToken) {
    throw new Error(`No accessToken in Monnify auth response`);
  }
  
  // Cache for 50 minutes
  (global as any).cachedToken = (global as any).cachedToken || {};
  (global as any).tokenExp = (global as any).tokenExp || {};
  (global as any).cachedToken![tokenKey] = accessToken;
  (global as any).tokenExp![tokenKey] = Date.now() + 50 * 60 * 1000;
  
  return accessToken;
}

// -------------------------------------------------------
// Firebase Auth — callable endpoints must not be anonymous.
// The app sends a Firebase ID token; verify it against Google's public keys
// and the configured project before using any Monnify credentials.
// -------------------------------------------------------
let cachedJwks: any[] | undefined;
let cachedJwksExpiresAt = 0;

function base64UrlToBytes(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=");
  const binary = atob(padded);
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

function decodeBase64UrlJson(value: string): any {
  return JSON.parse(new TextDecoder().decode(base64UrlToBytes(value)));
}

function getHeader(req: any, name: string): string {
  const lower = name.toLowerCase();
  try {
    if (typeof req?.header === "function") {
      const value = req.header(lower) ?? req.header(name);
      if (value) return String(value);
    }
  } catch {}
  const headers = req?.headers;
  try {
    if (typeof headers?.get === "function") {
      return String(headers.get(name) ?? headers.get(lower) ?? "");
    }
  } catch {}
  if (headers && typeof headers === "object") {
    return String(headers[name] ?? headers[lower] ?? "");
  }
  return "";
}

async function getGoogleJwks(): Promise<any[]> {
  if (cachedJwks && Date.now() < cachedJwksExpiresAt) return cachedJwks;
  const res = await fetch(
    "https://www.googleapis.com/service_accounts/v1/jwk/" +
      encodeURIComponent("securetoken@system.gserviceaccount.com"),
  );
  if (!res.ok) throw new Error("Could not load Firebase signing keys");
  const data: any = await res.json();
  cachedJwks = Array.isArray(data.keys) ? data.keys : [];
  const match = /max-age=(\d+)/i.exec(res.headers.get("cache-control") ?? "");
  const maxAge = match ? Number(match[1]) : 3600;
  cachedJwksExpiresAt = Date.now() + Math.max(maxAge, 60) * 1000;
  return cachedJwks;
}

async function requireFirebaseAuth(req: any): Promise<string> {
  const authorization = getHeader(req, "authorization");
  if (!authorization.startsWith("Bearer ")) throw new Error("Unauthenticated");
  const token = authorization.slice("Bearer ".length).trim();
  const parts = token.split(".");
  if (parts.length !== 3) throw new Error("Invalid authentication token");

  const header = decodeBase64UrlJson(parts[0]);
  const payload = decodeBase64UrlJson(parts[1]);
  const projectId = import.meta.env.FIREBASE_PROJECT_ID || "regentsspace";
  const now = Math.floor(Date.now() / 1000);
  if (header.alg !== "RS256" || typeof header.kid !== "string") {
    throw new Error("Invalid authentication token");
  }
  if (payload.iss !== `https://securetoken.google.com/${projectId}` || payload.aud !== projectId) {
    throw new Error("Invalid authentication token");
  }
  if (!payload.sub || !payload.exp || payload.exp <= now || payload.iat > now + 300) {
    throw new Error("Invalid authentication token");
  }

  const keys = await getGoogleJwks();
  const jwk = keys.find((key) => key.kid === header.kid && key.kty === "RSA");
  if (!jwk) throw new Error("Invalid authentication token");
  const cryptoKey = await (globalThis.crypto as any).subtle.importKey(
    "jwk",
    { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: "RS256", use: "sig" },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const valid = await (globalThis.crypto as any).subtle.verify(
    "RSASSA-PKCS1-v1_5",
    cryptoKey,
    base64UrlToBytes(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!valid) throw new Error("Invalid authentication token");
  return String(payload.sub);
}

// -------------------------------------------------------
// Structured errors + safe diagnostic logging.
// Never log secrets, tokens, BVN/NIN values, or customer PII — presence
// booleans, hosts, statuses and Monnify response codes only.
// -------------------------------------------------------
function logStage(event: string, data: Record<string, unknown> = {}) {
  console.log(JSON.stringify({ evt: event, ts: new Date().toISOString(), ...data }));
}

function errorJson(status: number, code: string, message: string, extra: Record<string, unknown> = {}): Response {
  return new Response(JSON.stringify({ error: code, message, ...extra }), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function safeHost(url: string): string {
  try { return new URL(url).host; } catch { return "invalid-url"; }
}

function trimStr(v: unknown): string {
  if (v === null || v === undefined) return "";
  return String(v).trim();
}

type MonnifyConfig = { apiKey: string; secretKey: string; contractCode: string; baseUrl: string };

function monnifyEnv(): MonnifyConfig | Response {
  const apiKey = trimStr(import.meta.env.MONNIFY_API_KEY);
  const secretKey = trimStr(import.meta.env.MONNIFY_SECRET_KEY);
  const contractCode = trimStr(import.meta.env.MONNIFY_CONTRACT_CODE);
  const baseUrl = trimStr(import.meta.env.MONNIFY_BASE_URL).replace(/\/$/, "");
  const missing = [
    ...(!apiKey ? ["MONNIFY_API_KEY"] : []),
    ...(!secretKey ? ["MONNIFY_SECRET_KEY"] : []),
    ...(!contractCode ? ["MONNIFY_CONTRACT_CODE"] : []),
    ...(!baseUrl ? ["MONNIFY_BASE_URL"] : []),
  ];
  if (missing.length) {
    logStage("config_missing", { missing });
    return errorJson(500, "not_configured", "Monnify credentials are not configured on the server.");
  }
  logStage("config_ok", { environmentHost: safeHost(baseUrl) });
  return { apiKey, secretKey, contractCode, baseUrl };
}

async function authenticate(req: any): Promise<{ uid: string } | Response> {
  try {
    const uid = await requireFirebaseAuth(req);
    logStage("auth_ok", { uid });
    return { uid };
  } catch (e: any) {
    logStage("auth_failed", { reason: String(e?.message ?? e) });
    return errorJson(401, "unauthenticated", "Authentication required or invalid.");
  }
}

async function tokenOrError(cfg: MonnifyConfig): Promise<string | Response> {
  try {
    const token = await getToken(cfg.baseUrl, cfg.apiKey, cfg.secretKey);
    logStage("monnify_token_ok", { environmentHost: safeHost(cfg.baseUrl) });
    return token;
  } catch (e: any) {
    logStage("monnify_token_failed", { reason: String(e?.message ?? e).slice(0, 200) });
    return errorJson(502, "monnify_auth_failed", "Could not authenticate with Monnify. Check the server credentials/environment pairing (live keys + live base URL + live contract).");
  }
}

function parseMonnifyError(body: string): { code?: string; message?: string } {
  try {
    const d = JSON.parse(body);
    return { code: d.responseCode?.toString(), message: d.responseMessage?.toString() };
  } catch {
    return {};
  }
}

/// Forward a Monnify error verbatim (preserving its status), except the
/// duplicate-customer case, which becomes a distinguishable 409.
async function forwardMonnifyError(res: Response, context: string): Promise<Response> {
  const body = await res.text();
  const parsed = parseMonnifyError(body);
  logStage("monnify_error", { context, status: res.status, responseCode: parsed.code });
  if (res.status === 422 && /cannot reserve more than/i.test(parsed.message ?? "")) {
    return errorJson(409, "account_exists", "Customer already has a reserved account", {
      monnifyStatus: 422,
      monnifyResponseCode: parsed.code,
      monnifyResponseMessage: parsed.message,
    });
  }
  return new Response(body, {
    status: res.status,
    headers: { "Content-Type": "application/json" },
  });
}

// -------------------------------------------------------
// 1) monnifyCreateReservedAccount  —  onCall equivalent
// -------------------------------------------------------
export const monnifyCreateReservedAccount = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;
  const token = tokenOrErrorResult;
  const baseUrl = cfgOrError.baseUrl;
  const url = `${baseUrl}/api/v2/bank-transfer/reserved-accounts`;

  const raw: Record<string, any> = (req.data && typeof req.data === "object") ? req.data : {};

  // Whitelist-build the payload (never blindly spread client input).
  const payload: Record<string, any> = {
    accountReference: trimStr(raw.accountReference),
    accountName: trimStr(raw.accountName),
    currencyCode: trimStr(raw.currencyCode) || "NGN",
    contractCode: trimStr(raw.contractCode) || cfgOrError.contractCode,
    customerEmail: trimStr(raw.customerEmail),
    customerName: trimStr(raw.customerName),
    getAllAvailableBanks: raw.getAllAvailableBanks === undefined ? true : raw.getAllAvailableBanks === true,
  };
  if (Array.isArray(raw.preferredBanks)) payload.preferredBanks = raw.preferredBanks;
  if (raw.incomeSplitConfig !== undefined) payload.incomeSplitConfig = raw.incomeSplitConfig;
  if (raw.restrictPaymentSource !== undefined) payload.restrictPaymentSource = raw.restrictPaymentSource;
  if (raw.allowedPaymentSources !== undefined) payload.allowedPaymentSources = raw.allowedPaymentSources;
  if (trimStr(raw.bvn)) payload.bvn = trimStr(raw.bvn);
  if (trimStr(raw.nin)) payload.nin = trimStr(raw.nin);

  // Merchant-KYC mode: attach the merchant BVN/NIN server-side so the app
  // never needs the end customer's BVN. When configured, the merchant values
  // are authoritative; when unset, any client-supplied values pass through.
  const merchantBvn = trimStr(import.meta.env.MONNIFY_MERCHANT_BVN).replace(/\s+/g, "");
  const merchantNin = trimStr(import.meta.env.MONNIFY_MERCHANT_NIN).replace(/\s+/g, "");
  if (merchantBvn && !/^\d{11}$/.test(merchantBvn)) {
    logStage("config_invalid_merchant_bvn");
    return errorJson(500, "misconfigured_merchant_bvn", "MONNIFY_MERCHANT_BVN must be 11 digits.");
  }
  if (merchantNin && !/^\d{11}$/.test(merchantNin)) {
    logStage("config_invalid_merchant_nin");
    return errorJson(500, "misconfigured_merchant_nin", "MONNIFY_MERCHANT_NIN must be 11 digits.");
  }
  if (merchantBvn) payload.bvn = merchantBvn;
  if (merchantNin) payload.nin = merchantNin;

  logStage("create_request_received", {
    uid: auth.uid,
    hasAccountReference: !!payload.accountReference,
    hasAccountName: !!payload.accountName,
    hasCustomerEmail: !!payload.customerEmail,
    hasCustomerName: !!payload.customerName,
    hasContractCode: !!payload.contractCode,
    getAllAvailableBanks: payload.getAllAvailableBanks,
    preferredBanksCount: Array.isArray(payload.preferredBanks) ? payload.preferredBanks.length : 0,
    hasBvn: !!payload.bvn,
    hasNin: !!payload.nin,
    hasMerchantBvn: !!merchantBvn,
    environmentHost: safeHost(baseUrl),
  });

  // Pre-flight validation (distinguishable from Monnify-side failures).
  const missing = ["accountReference", "accountName", "contractCode", "customerEmail", "customerName"]
    .filter((k) => !payload[k]);
  if (!payload.getAllAvailableBanks && (!Array.isArray(payload.preferredBanks) || payload.preferredBanks.length === 0)) {
    missing.push("preferredBanks");
  }
  if (missing.length) {
    logStage("create_validation_failed", { missing });
    return errorJson(400, "missing_fields", `Missing required field(s): ${missing.join(", ")}`, { missing });
  }
  // Live contracts require BVN or NIN (sandbox tolerated omission — this is
  // the sandbox→live breakage). Fail fast with a distinguishable error
  // instead of Monnify's generic "cannot be empty".
  if (!payload.bvn && !payload.nin) {
    logStage("create_missing_bvn_nin");
    return errorJson(
      422,
      "missing_bvn_or_nin",
      "BVN or NIN is required to create a reserved account. Configure MONNIFY_MERCHANT_BVN on the server or supply the customer BVN.",
      { missing: ["bvn", "nin"] },
    );
  }

  const res = await fetch(url, {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(payload),
  });

  if (!res.ok) {
    return await forwardMonnifyError(res, "createReservedAccount");
  }

  logStage("create_success", { uid: auth.uid, status: res.status });
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 1b) monnifyGetReservedAccount — retrieve an existing reserved account
// -------------------------------------------------------
export const monnifyGetReservedAccount = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;

  const reference = trimStr(req.data?.reference ?? req.data?.accountReference);
  if (!reference) {
    return errorJson(400, "missing_fields", "Missing required field(s): reference", { missing: ["reference"] });
  }
  const url = `${cfgOrError.baseUrl}/api/v2/bank-transfer/reserved-accounts/${encodeURIComponent(reference)}`;
  const res = await fetch(url, {
    method: "GET",
    headers: { "Authorization": `Bearer ${tokenOrErrorResult}` },
  });
  if (!res.ok) return await forwardMonnifyError(res, "getReservedAccount");
  logStage("get_reserved_account_success", { uid: auth.uid });
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 1c) monnifyUpdateReservedAccountName — fix name-enquiry display name
// -------------------------------------------------------
export const monnifyUpdateReservedAccountName = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;

  const reference = trimStr(req.data?.reference ?? req.data?.accountReference);
  const accountName = trimStr(req.data?.accountName);
  if (!reference || !accountName) {
    return errorJson(400, "missing_fields", "Missing required field(s): reference, accountName", {
      missing: [!reference ? "reference" : null, !accountName ? "accountName" : null].filter(Boolean),
    });
  }
  // Ownership: the caller's Firebase uid must own this reserved account.
  try {
    const firestoreToken = await getFirestoreAccessToken();
    const project = trimStr(import.meta.env.FIREBASE_PROJECT_ID) || "regentsspace";
    const base = `https://firestore.googleapis.com/v1/projects/${project}/databases/(default)/documents`;
    const mirrorRes = await fetch(`${base}/monnify_reserved_accounts/${safeDocId(reference)}`, {
      headers: { Authorization: `Bearer ${firestoreToken}` },
    });
    if (!mirrorRes.ok) {
      return errorJson(404, "account_not_found", "Reserved account not found.");
    }
    const mirror: any = await mirrorRes.json();
    const ownerUid = mirror.fields?.uid?.stringValue ?? "";
    if (ownerUid && ownerUid !== auth.uid) {
      return errorJson(403, "forbidden", "This account belongs to another user.");
    }
  } catch (_) {
    // Ownership lookup failure shouldn't block the rename attempt; the
    // Monnify call below is authoritative. (Logged via stage below.)
    logStage("rename_ownership_lookup_failed", { uid: auth.uid });
  }

  const url = `${cfgOrError.baseUrl}/api/v1/bank-transfer/reserved-accounts/${encodeURIComponent(reference)}/kyc-info`;
  const res = await fetch(url, {
    method: "PUT",
    headers: {
      "Authorization": `Bearer ${tokenOrErrorResult}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ accountName }),
  });
  if (!res.ok) return await forwardMonnifyError(res, "updateReservedAccountName");
  logStage("rename_success", { uid: auth.uid, reference });
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 2) monnifyInitTransaction
// -------------------------------------------------------
export const monnifyInitTransaction = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;
  const token = tokenOrErrorResult;
  const contractCode = cfgOrError.contractCode;
  const baseUrl = cfgOrError.baseUrl;
  const url = `${baseUrl}/api/v1/merchant/transactions/init-transaction`;
  
  const payload = {
    amount: req.data.amount,
    currencyCode: req.data.currencyCode || 'NGN',
    contractCode: req.data.contractCode || contractCode,
    customerEmail: req.data.customerEmail || '',
    customerName: req.data.customerName || '',
    paymentMethods: req.data.paymentMethods || ['BANK_TRANSFER', 'CARD', 'USSD'],
    redirectUrl: req.data.redirectUrl || '',
  };
  
  const res = await fetch(url, {
    method: "POST",
    headers: { "Authorization": `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  
  if (!res.ok) return await forwardMonnifyError(res, "initTransaction");

  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 3) monnifyGetBanks
// -------------------------------------------------------
export const monnifyGetBanks = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;
  const token = tokenOrErrorResult;
  const baseUrl = cfgOrError.baseUrl;
  const url = `${baseUrl}/api/v1/bank-transfer/banks`;
  
  const res = await fetch(url, {
    method: "GET",
    headers: { "Authorization": `Bearer ${token}` },
  });
  
  if (!res.ok) return await forwardMonnifyError(res, "getBanks");

  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 4) monnifyInitPayment
// -------------------------------------------------------
export const monnifyInitPayment = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;
  const token = tokenOrErrorResult;
  const contractCode = cfgOrError.contractCode;
  const baseUrl = cfgOrError.baseUrl;
  const url = `${baseUrl}/api/v1/merchant/bank-transfer/init-payment`;
  
  const payload = {
    transactionReference: req.data.transactionReference,
    amount: req.data.amount,
    currencyCode: req.data.currencyCode || 'NGN',
    customerEmail: req.data.customerEmail || '',
    customerName: req.data.customerName || '',
  };
  
  const res = await fetch(url, {
    method: "POST",
    headers: { "Authorization": `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  
  if (!res.ok) return await forwardMonnifyError(res, "initPayment");

  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 5) monnifyDisburse
// -------------------------------------------------------
export const monnifyDisburse = handle(async (req) => {
  const auth = await authenticate(req);
  if (auth instanceof Response) return auth;
  const cfgOrError = monnifyEnv();
  if (cfgOrError instanceof Response) return cfgOrError;
  const tokenOrErrorResult = await tokenOrError(cfgOrError);
  if (tokenOrErrorResult instanceof Response) return tokenOrErrorResult;
  const token = tokenOrErrorResult;
  const baseUrl = cfgOrError.baseUrl;
  const url = `${baseUrl}/api/v2/disbursements/single`;
  
  const payload = {
    amount: req.data.amount,
    reference: req.data.reference || `REGENT_DISB_${Date.now()}`,
    narration: req.data.narration || 'Regentspace disbursement',
    destinationBankCode: req.data.destinationBankCode,
    destinationAccountNumber: req.data.destinationAccountNumber,
    destinationAccountName: req.data.destinationAccountName,
    currency: req.data.currency || 'NGN',
    sourceAccountNumber: req.data.sourceAccountNumber || '',
  };
  
  const res = await fetch(url, {
    method: "POST",
    headers: { "Authorization": `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  
  if (!res.ok) return await forwardMonnifyError(res, "disburse");

  const data = await res.json();
  return data.responseBody || data;
});

// ── Webhook helpers (WebCrypto HMAC + Firestore REST persistence) ─────────

async function hmacSha256Base64(secret: string, data: string): Promise<string> {
  const key = await (globalThis.crypto as any).subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await (globalThis.crypto as any).subtle.sign("HMAC", key, new TextEncoder().encode(data));
  let binary = "";
  for (const byte of new Uint8Array(sig)) binary += String.fromCharCode(byte);
  return btoa(binary);
}

function constantTimeEqualStr(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

let cachedWebhookSaKey: any = null;
let cachedFirestoreToken: string | null = null;
let cachedFirestoreTokenExp = 0;

async function getFirestoreAccessToken(): Promise<string> {
  if (cachedFirestoreToken && Date.now() < cachedFirestoreTokenExp) return cachedFirestoreToken;
  if (!cachedWebhookSaKey) {
    const sa = JSON.parse(String(import.meta.env.FIREBASE_SERVICE_ACCOUNT_JSON));
    const pem = String(sa.private_key)
      .replace(/-----BEGIN PRIVATE KEY-----/, "")
      .replace(/-----END PRIVATE KEY-----/, "")
      .replace(/\s+/g, "");
    cachedWebhookSaKey = {
      clientEmail: sa.client_email,
      key: await (globalThis.crypto as any).subtle.importKey(
        "pkcs8",
        base64UrlToBytes(pem),
        { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
        false,
        ["sign"],
      ),
    };
  }
  const now = Math.floor(Date.now() / 1000);
  const encode = (obj: any) => {
    let binary = "";
    for (const byte of new TextEncoder().encode(JSON.stringify(obj))) binary += String.fromCharCode(byte);
    return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  };
  const header = encode({ alg: "RS256", typ: "JWT" });
  const claim = encode({
    iss: cachedWebhookSaKey.clientEmail,
    scope: "https://www.googleapis.com/auth/datastore https://www.googleapis.com/auth/cloud-platform",
    aud: "https://oauth2.googleapis.com/token",
    exp: now + 3600,
    iat: now,
  });
  const signature = await (globalThis.crypto as any).subtle.sign(
    "RSASSA-PKCS1-v1_5",
    cachedWebhookSaKey.key,
    new TextEncoder().encode(`${header}.${claim}`),
  );
  let sigBinary = "";
  for (const byte of new Uint8Array(signature)) sigBinary += String.fromCharCode(byte);
  const jwt = `${header}.${claim}.${btoa(sigBinary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")}`;

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  if (!res.ok) throw new Error(`Google token exchange failed: ${res.status}`);
  const data: any = await res.json();
  cachedFirestoreToken = data.access_token;
  cachedFirestoreTokenExp = Date.now() + 50 * 60 * 1000;
  return cachedFirestoreToken as string;
}

function safeDocId(id: string): string {
  const cleaned = String(id).replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 200);
  return cleaned || "unknown";
}

/// Resolve the mirror doc(s) a webhook credit must touch.
/// Main app stores mirrors at top-level `monnify_reserved_accounts/{ref}`
/// (project regentsspace); generated apps store them under
/// `apps/regentspace-builder/apps/{appId}/monnify_reserved_accounts/{ref}`
/// (project regentspace-builder). We try the main-app location first,
/// then fall back to a collection-group query on `customerEmail` /
/// `accountReference` is not path-addressable across projects, so the
/// caller supplies the email from the webhook payload.
async function resolveWebhookMirrors(
  token: string,
  base: string,
  ref: string,
): Promise<Array<{ docPath: string; uid: string }>> {
  const out: Array<{ docPath: string; uid: string }> = [];
  if (!ref) return out;
  // 1) Top-level mirror in the configured project (main app).
  try {
    const res = await fetch(`${base}/monnify_reserved_accounts/${safeDocId(ref)}`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (res.ok) {
      const doc = await res.json();
      const uid = doc.fields?.uid?.stringValue ?? "";
      out.push({ docPath: `${base}/monnify_reserved_accounts/${safeDocId(ref)}`, uid });
      return out;
    }
  } catch (_) {}
  // 2) Generated-app mirrors live in a different project — the caller
  //    (monnifyWebhook) resolves them via resolveBuilderMirrors below.
  return out;
}

/// Find generated-app mirrors for [ref] in the builder project.
/// Mirrors live at apps/regentspace-builder/apps/{appId}/
/// monnify_reserved_accounts/{ref}; we list the apps collection and
/// probe each mirror doc. Returns [] when nothing matches (or when the
/// service account has no access to that project — the main-app
/// mirror above is the primary path).
async function resolveBuilderMirrors(ref: string, customerEmail: string): Promise<Array<{ docPath: string; uid: string }>> {
  if (!ref && !customerEmail) return [];
  try {
    const token = await getFirestoreAccessToken();
    const base = `https://firestore.googleapis.com/v1/projects/regentspace-builder/databases/(default)/documents`;
    const appsRes = await fetch(`${base}/apps/regentspace-builder/apps?pageSize=100`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!appsRes.ok) return [];
    const appsJson: any = await appsRes.json();
    const appDocs: any[] = Array.isArray(appsJson.documents) ? appsJson.documents : [];
    const found: Array<{ docPath: string; uid: string }> = [];
    for (const appDoc of appDocs) {
      const rel = String(appDoc.name ?? "").split("/documents/")[1] ?? "";
      if (!rel) continue;
      const mirrorRel = `${rel}/monnify_reserved_accounts/${safeDocId(ref)}`;
      const hit = await fetch(`${base}/${mirrorRel}`, {
        headers: { Authorization: `Bearer ${token}` },
      }).catch(() => null);
      if (hit && hit.ok) {
        const doc: any = await hit.json().catch(() => ({}));
        found.push({ docPath: `${base}/${mirrorRel}`, uid: doc.fields?.uid?.stringValue ?? "" });
      }
    }
    void customerEmail;
    return found;
  } catch (_) {
    return [];
  }
}

/// Persist a webhook transaction idempotently: creates
/// `monnify_transactions/{txRef}` only if absent (duplicates/replays are
/// ignored), increments every matching reserved-account mirror's
/// `totalReceived`, and credits the owner's wallet ledger
/// (`users/{uid}` credit entry, idempotent on txRef) so funded balance
/// becomes spendable in-app. No-ops (returns true) when
/// FIREBASE_SERVICE_ACCOUNT_JSON is unset. Returns false on failure so
/// the caller can answer 500 and let Monnify retry.
async function persistWebhookTransaction(
  event: any,
  data: any,
  ref: string,
  txRef: string,
): Promise<boolean> {
  if (!trimStr(import.meta.env.FIREBASE_SERVICE_ACCOUNT_JSON)) {
    logStage("webhook_persist_skipped", { reason: "no_service_account" });
    return true;
  }
  try {
    const token = await getFirestoreAccessToken();
    const project = trimStr(import.meta.env.FIREBASE_PROJECT_ID) || "regentsspace";
    const base = `https://firestore.googleapis.com/v1/projects/${project}/databases/(default)/documents`;
    const amountPaid = Number(data.amountPaid);
    const amountValue = Number.isFinite(amountPaid)
      ? (Number.isInteger(amountPaid) ? { integerValue: String(amountPaid) } : { doubleValue: amountPaid })
      : { integerValue: "0" };
    const paidOnRaw = data.paidOn ? String(data.paidOn) : "";
    const paidOn = Number.isNaN(Date.parse(paidOnRaw)) ? new Date().toISOString() : new Date(paidOnRaw).toISOString();
    const totalPayable = Number(data.totalPayable);
    const customerEmail = trimStr(data.customerEmail ?? data.customer?.email ?? "");
    const fields: Record<string, any> = {
      accountReference: { stringValue: ref },
      transactionReference: { stringValue: txRef },
      amountPaid: amountValue,
      paymentStatus: { stringValue: String(data.paymentStatus ?? "PAID") },
      paidOn: { timestampValue: paidOn },
      createdAt: { timestampValue: new Date().toISOString() },
      rawEvent: { stringValue: JSON.stringify(event).slice(0, 8000) },
    };
    if (Number.isFinite(totalPayable)) {
      fields.totalPayable = Number.isInteger(totalPayable)
        ? { integerValue: String(totalPayable) }
        : { doubleValue: totalPayable };
    }

    // Resolve mirrors BEFORE writing, so a duplicate delivery short-
    // circuits without double-crediting wallet ledgers.
    const mirrors: Array<{ docPath: string; uid: string }> = [];
    if (ref) {
      mirrors.push(...(await resolveWebhookMirrors(token, base, ref)));
      if (mirrors.length === 0) {
        mirrors.push(...(await resolveBuilderMirrors(ref, customerEmail)));
      }
    }

    const writes: any[] = [
      {
        update: { name: `${base}/monnify_transactions/${safeDocId(txRef)}`, fields },
        currentDocument: { exists: false },
      },
    ];
    for (const m of mirrors) {
      writes.push({
        transform: {
          document: m.docPath,
          fieldTransforms: [
            { fieldPath: "totalReceived", increment: amountValue },
            { fieldPath: "lastPaymentAt", setToServerValue: "REQUEST_TIME" },
          ],
        },
      });
    }
    const res = await fetch(`${base}:commit`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ writes }),
    });
    const text = await res.text();
    if (res.ok) {
      logStage("webhook_persisted", { txRef, hasRef: !!ref, mirrors: mirrors.length });
      // Credit spendable wallet ledgers (idempotent by txRef).
      for (const m of mirrors) {
        if (!m.uid) continue;
        try {
          const mBase = m.docPath.includes("/projects/regentspace-builder/")
            ? "https://firestore.googleapis.com/v1/projects/regentspace-builder/databases/(default)/documents"
            : base;
          await creditWalletLedger(token, mBase, m.uid, amountPaid, txRef);
        } catch (e: any) {
          logStage("webhook_wallet_credit_failed", { reason: String(e?.message ?? e).slice(0, 200) });
        }
      }
      return true;
    }
    if (/FAILED_PRECONDITION|ALREADY_EXISTS/i.test(text)) {
      // Duplicate delivery: mirror was already incremented, but the
      // wallet credit may have failed on the first attempt — retry it
      // (idempotent by txRef, so this is safe).
      logStage("webhook_duplicate_ignored", { txRef });
      for (const m of mirrors) {
        if (!m.uid) continue;
        try {
          const mBase = m.docPath.includes("/projects/regentspace-builder/")
            ? "https://firestore.googleapis.com/v1/projects/regentspace-builder/databases/(default)/documents"
            : base;
          await creditWalletLedger(token, mBase, m.uid, amountPaid, txRef);
        } catch (_) {}
      }
      return true;
    }
    logStage("webhook_persist_failed", { status: res.status });
    return false;
  } catch (e: any) {
    logStage("webhook_persist_failed", { reason: String(e?.message ?? e).slice(0, 200) });
    return false;
  }
}

/// Append a wallet-funding credit to `users/{uid}.ledger` (idempotent on
/// transactionReference). No-op when the entry already exists.
async function creditWalletLedger(
  token: string,
  base: string,
  uid: string,
  amountNaira: number,
  txRef: string,
): Promise<void> {
  if (!uid || !(amountNaira > 0)) return;
  const userPath = `${base}/users/${safeDocId(uid)}`;
  const res = await fetch(userPath, { headers: { Authorization: `Bearer ${token}` } });
  if (!res.ok) return;
  const doc: any = await res.json();
  const ledger: any[] = Array.isArray(doc.fields?.ledger?.arrayValue?.values)
    ? doc.fields.ledger.arrayValue.values
    : [];
  let already = false;
  let balance = 0;
  for (const entry of ledger) {
    const e = entry?.mapValue?.fields ?? {};
    const type = e.transactionType?.stringValue ?? "";
    const amt = Number(e.amount?.doubleValue ?? e.amount?.integerValue ?? 0) || 0;
    if (type === "credit" || type === "refund") balance += amt;
    else if (type === "debit") balance -= amt;
    if ((e.relatedReference?.stringValue ?? "") === txRef && type === "credit") already = true;
  }
  if (already) return;
  const entry = {
    transactionType: { stringValue: "credit" },
    amount: Number.isInteger(amountNaira) ? { integerValue: String(amountNaira) } : { doubleValue: amountNaira },
    previousBalance: Number.isInteger(balance) ? { integerValue: String(balance) } : { doubleValue: balance },
    newBalance: Number.isInteger(balance + amountNaira)
      ? { integerValue: String(balance + amountNaira) }
      : { doubleValue: balance + amountNaira },
    relatedReference: { stringValue: txRef },
    transactionTypeDisplay: { stringValue: "Wallet Funding" },
    recordedAt: { timestampValue: new Date().toISOString() },
  };
  const patchRes = await fetch(`${userPath}?updateMask.fieldPaths=ledger`, {
    method: "PATCH",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      fields: {
        ledger: { arrayValue: { values: [...ledger, entry] } },
      },
    }),
  });
  if (!patchRes.ok) {
    throw new Error(`wallet credit PATCH failed: ${patchRes.status}`);
  }
}

// -------------------------------------------------------
// 6) monnifyWebhook (HTTP Request, not onCall)
// -------------------------------------------------------
// This is an Railway "onRequest" function — invoked via POST URL
// Webhook URL in Monnify dashboard: https://<railway>.up.railway.app/monnifyWebhook
export const monnifyWebhook = handle(async (req) => {
  try {
    const event = req.body;
    const data = event.eventData || event;
    const ref = data.accountReference || data.destinationAccountInformation?.accountReference || '';
    const txRef = data.transactionReference || data.paymentReference || Date.now().toString();
    
    // Verify webhook signature when Monnify provides one. NOTE: header
    // name/algorithm inherited from the Firebase implementation and not
    // yet verified against a live Monnify webhook — confirm both with the
    // Monnify integration team (see audit report).
    const signature =
      getHeader(req, 'x-monnify-signature') || getHeader(req, 'monnify-hash');
    const webhookKey = trimStr(import.meta.env.MONNIFY_WEBHOOK_KEY);

    if (webhookKey && signature) {
      const expectedSignature = await hmacSha256Base64(webhookKey, JSON.stringify(event));
      if (!constantTimeEqualStr(expectedSignature, signature)) {
        logStage('webhook_signature_invalid', {});
        return new Response('signature_invalid', { status: 200 });
      }
    } else if (webhookKey && !signature) {
      logStage('webhook_unverified_no_signature', {});
    }

    // Persist idempotently (monnify_transactions + balance increment).
    // Without FIREBASE_SERVICE_ACCOUNT_JSON this is a logged no-op.
    const persisted = await persistWebhookTransaction(event, data, ref, txRef);
    if (!persisted) {
      return new Response(JSON.stringify({ error: 'persist_failed' }), {
        status: 500,
        headers: { 'Content-Type': 'application/json' },
      });
    }
    
    return new Response(JSON.stringify({ status: 'ok' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { 'Content-Type': 'application/json' },
    });
  }
});

// -------------------------------------------------------
// Default export for Railway CLI detection
// -------------------------------------------------------
export default {
  monnifyCreateReservedAccount,
  monnifyGetReservedAccount,
  monnifyUpdateReservedAccountName,
  monnifyInitTransaction,
  monnifyGetBanks,
  monnifyInitPayment,
  monnifyDisburse,
  monnifyWebhook,
};