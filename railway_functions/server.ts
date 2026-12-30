// Monnify proxy as a Railway service (Bun). Keeps Monnify secrets off the device.
// Env: MONNIFY_API_KEY, MONNIFY_SECRET_KEY, MONNIFY_CONTRACT_CODE, MONNIFY_BASE_URL,
//      MONNIFY_WEBHOOK_KEY (webhook signature), FUNCTIONS_ADMIN_KEY (enables /monnifyDisburse),
//      MONNIFY_MERCHANT_BVN / MONNIFY_MERCHANT_NIN (11 digits, attached to reserved accounts),
//      FIREBASE_PROJECT_ID (default regentsspace), FIREBASE_SERVICE_ACCOUNT_JSON (webhook persistence)
// ID tokens are accepted from FIREBASE_PROJECT_ID and from the builder project (generated apps).
// Client routes require a Firebase ID token (Authorization: Bearer ...).
import { createHmac, createPublicKey, createSign, createVerify, timingSafeEqual } from "node:crypto";

const env = process.env;
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

class HttpError extends Error {
  constructor(public status: number, msg: string, public extra: Record<string, unknown> = {}, public code = "") { super(msg); }
}
const log = (evt: string, data: Record<string, unknown> = {}) =>
  console.log(JSON.stringify({ evt, ts: new Date().toISOString(), ...data }));
const trim = (v: unknown) => (v === null || v === undefined ? "" : String(v).trim());

function creds() {
  const apiKey = trim(env.MONNIFY_API_KEY), secretKey = trim(env.MONNIFY_SECRET_KEY);
  const contractCode = trim(env.MONNIFY_CONTRACT_CODE), base = trim(env.MONNIFY_BASE_URL);
  if (!apiKey || !secretKey || !base) throw new HttpError(500, "Monnify credentials not configured", {}, "not_configured");
  return { apiKey, secretKey, contractCode, baseUrl: base.replace(/\/$/, "") };
}

let cached = { token: "", exp: 0 };
async function getToken() {
  if (cached.token && Date.now() < cached.exp) return cached.token;
  const { apiKey, secretKey, baseUrl } = creds();
  const b64 = Buffer.from(`${apiKey}:${secretKey}`).toString("base64");
  const res = await fetch(`${baseUrl}/api/v1/auth/login`, { method: "POST", headers: { Authorization: `Basic ${b64}` } });
  const body: any = await res.json().catch(() => ({}));
  if (!res.ok) throw new HttpError(502, `Monnify auth ${res.status}: ${JSON.stringify(body)}`);
  const token = body.responseBody?.accessToken || body.accessToken;
  if (!token) throw new HttpError(502, "No accessToken in Monnify auth response");
  cached = { token, exp: Date.now() + 50 * 60 * 1000 };
  return token as string;
}

async function monnify(method: "GET" | "POST" | "PUT", path: string, payload?: unknown) {
  const { baseUrl } = creds();
  const res = await fetch(baseUrl + path, {
    method,
    headers: { Authorization: `Bearer ${await getToken()}`, "Content-Type": "application/json" },
    body: payload === undefined ? undefined : JSON.stringify(payload),
  });
  const text = await res.text();
  if (!res.ok) {
    let p: any = {};
    try { p = JSON.parse(text); } catch {}
    log("monnify_error", { path, status: res.status, responseCode: p.responseCode });
    if (res.status === 422 && /cannot reserve more than/i.test(String(p.responseMessage ?? "")))
      throw new HttpError(409, "Customer already has a reserved account", { monnifyStatus: 422, monnifyResponseCode: p.responseCode, monnifyResponseMessage: p.responseMessage }, "account_exists");
    throw new HttpError(res.status, text, { monnify: p }, "monnify_error");
  }
  const data = JSON.parse(text);
  return data.responseBody || data;
}


// --- Firebase ID token verification (RS256 against Google's public keys) ---
let jwks: any[] = [], jwksExp = 0;
const b64u = (v: string) => Buffer.from(v, "base64url");
async function firebaseUid(req: Request): Promise<string> {
  const h = req.headers.get("authorization") ?? "";
  if (!h.startsWith("Bearer ")) throw new HttpError(401, "Authentication required or invalid.", {}, "unauthenticated");
  const bad = () => new HttpError(401, "Authentication required or invalid.", {}, "unauthenticated");
  const parts = h.slice(7).trim().split(".");
  if (parts.length !== 3) throw bad();
  let header: any, payload: any;
  try { header = JSON.parse(b64u(parts[0]).toString()); payload = JSON.parse(b64u(parts[1]).toString()); } catch { throw bad(); }
  const project = trim(env.FIREBASE_PROJECT_ID) || "regentsspace";
  const now = Math.floor(Date.now() / 1000);
  if (header.alg !== "RS256" || typeof header.kid !== "string") throw bad();
  const projects = [project, "regentspace-builder"]; // main app, generated apps
  if (!projects.includes(payload.aud) || payload.iss !== `https://securetoken.google.com/${payload.aud}`) throw bad();
  if (!payload.sub || !payload.exp || payload.exp <= now || payload.iat > now + 300) throw bad();
  if (Date.now() > jwksExp) {
    const r = await fetch("https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com");
    if (!r.ok) throw new HttpError(502, "Could not load Firebase signing keys");
    jwks = ((await r.json()) as any).keys ?? [];
    const m = /max-age=(\d+)/i.exec(r.headers.get("cache-control") ?? "");
    jwksExp = Date.now() + Math.max(m ? Number(m[1]) : 3600, 60) * 1000;
  }
  const jwk = jwks.find((k) => k.kid === header.kid && k.kty === "RSA");
  if (!jwk) throw bad();
  const ok = createVerify("RSA-SHA256").update(`${parts[0]}.${parts[1]}`).verify(createPublicKey({ key: jwk, format: "jwk" }), b64u(parts[2]));
  if (!ok) throw bad();
  log("auth_ok", { uid: payload.sub });
  return String(payload.sub);
}

// Clients post the payload directly; also accept a { data: {...} } wrapper.
const unwrap = (b: any) => (b && typeof b.data === "object" && b.data ? b.data : b ?? {});

// Both apps create accounts as REGENT_{uid}, so the reference itself proves ownership.
function ownReference(b: any, uid: string): string {
  const ref = trim(b.reference ?? b.accountReference);
  if (!ref) throw new HttpError(400, "Missing required field(s): reference", { missing: ["reference"] }, "missing_fields");
  const own = `REGENT_${uid.replace(/[^A-Za-z0-9_-]/g, "_")}`;
  if (ref !== own && !ref.startsWith(`${own}_`)) throw new HttpError(403, "This account belongs to another user.", {}, "forbidden");
  return encodeURIComponent(ref);
}

const routes: Record<string, (b: any, req: Request, uid: string) => Promise<unknown>> = {
  monnifyGetReservedAccount: (b, _req, uid) =>
    monnify("GET", `/api/v2/bank-transfer/reserved-accounts/${ownReference(b, uid)}`),

  monnifyUpdateReservedAccountName: (b, _req, uid) => {
    const ref = ownReference(b, uid);
    const accountName = trim(b.accountName);
    if (!accountName) throw new HttpError(400, "Missing required field(s): accountName", { missing: ["accountName"] }, "missing_fields");
    return monnify("PUT", `/api/v1/bank-transfer/reserved-accounts/${ref}/kyc-info`, { accountName });
  },

  monnifyCreateReservedAccount: (b) => {
    const cfg = creds();
    const p: Record<string, any> = {
      accountReference: trim(b.accountReference),
      accountName: trim(b.accountName),
      currencyCode: trim(b.currencyCode) || "NGN",
      contractCode: trim(b.contractCode) || cfg.contractCode,
      customerEmail: trim(b.customerEmail),
      customerName: trim(b.customerName),
      getAllAvailableBanks: b.getAllAvailableBanks === undefined ? true : b.getAllAvailableBanks === true,
    };
    if (Array.isArray(b.preferredBanks)) p.preferredBanks = b.preferredBanks;
    for (const k of ["incomeSplitConfig", "restrictPaymentSource", "allowedPaymentSources"]) if (b[k] !== undefined) p[k] = b[k];
    if (trim(b.bvn)) p.bvn = trim(b.bvn);
    if (trim(b.nin)) p.nin = trim(b.nin);
    // Merchant KYC: when configured, the merchant BVN/NIN are authoritative.
    const mBvn = trim(env.MONNIFY_MERCHANT_BVN).replace(/\s+/g, "");
    const mNin = trim(env.MONNIFY_MERCHANT_NIN).replace(/\s+/g, "");
    if (mBvn && !/^\d{11}$/.test(mBvn)) throw new HttpError(500, "MONNIFY_MERCHANT_BVN must be 11 digits.", {}, "misconfigured_merchant_bvn");
    if (mNin && !/^\d{11}$/.test(mNin)) throw new HttpError(500, "MONNIFY_MERCHANT_NIN must be 11 digits.", {}, "misconfigured_merchant_nin");
    if (mBvn) p.bvn = mBvn;
    if (mNin) p.nin = mNin;
    const missing = ["accountReference", "accountName", "contractCode", "customerEmail", "customerName"].filter((k) => !p[k]);
    if (!p.getAllAvailableBanks && !(Array.isArray(p.preferredBanks) && p.preferredBanks.length)) missing.push("preferredBanks");
    if (missing.length) throw new HttpError(400, `Missing required field(s): ${missing.join(", ")}`, { missing }, "missing_fields");
    if (!p.bvn && !p.nin)
      throw new HttpError(422, "BVN or NIN is required to create a reserved account. Configure MONNIFY_MERCHANT_BVN on the server or supply the customer BVN.", { missing: ["bvn", "nin"] }, "missing_bvn_or_nin");
    return monnify("POST", "/api/v2/bank-transfer/reserved-accounts", p);
  },

  monnifyInitTransaction: (b) =>
    monnify("POST", "/api/v1/merchant/transactions/init-transaction", {
      amount: b.amount,
      currencyCode: b.currencyCode || "NGN",
      contractCode: b.contractCode || creds().contractCode,
      customerEmail: b.customerEmail || "",
      customerName: b.customerName || "",
      paymentMethods: b.paymentMethods || ["BANK_TRANSFER", "CARD", "USSD"],
      redirectUrl: b.redirectUrl || "",
    }),

  monnifyGetBanks: () => monnify("GET", "/api/v1/bank-transfer/banks"),

  monnifyInitPayment: (b) =>
    monnify("POST", "/api/v1/merchant/bank-transfer/init-payment", {
      transactionReference: b.transactionReference,
      amount: b.amount,
      currencyCode: b.currencyCode || "NGN",
      customerEmail: b.customerEmail || "",
      customerName: b.customerName || "",
    }),

  // Moves money. Auth: x-admin-key matching FUNCTIONS_ADMIN_KEY (server
  // operators), OR a valid Firebase ID token (app withdrawals — the app
  // never ships the admin key). Disabled when neither is present/valid.
  monnifyDisburse: async (b, req, uid) => {
    const key = trim(env.FUNCTIONS_ADMIN_KEY);
    const got = req.headers.get("x-admin-key") ?? "";
    const adminOk = !!key && got.length === key.length && timingSafeEqual(Buffer.from(got), Buffer.from(key));
    if (!adminOk && !uid) throw new HttpError(401, "unauthorized");
    if (!adminOk) log("disburse_via_firebase_auth", { uid });
    return monnify("POST", "/api/v2/disbursements/single", {
      amount: b.amount,
      reference: b.reference || `REGENT_DISB_${Date.now()}`,
      narration: b.narration || "Regentspace disbursement",
      destinationBankCode: b.destinationBankCode,
      destinationAccountNumber: b.destinationAccountNumber,
      destinationAccountName: b.destinationAccountName,
      currency: b.currency || "NGN",
      sourceAccountNumber: b.sourceAccountNumber || "",
    });
  },
};


// --- Firestore persistence for webhook events (REST; no-op without a service account) ---
let saTok = { token: "", exp: 0 };
async function firestoreToken(): Promise<string> {
  if (saTok.token && Date.now() < saTok.exp) return saTok.token;
  const sa = JSON.parse(String(env.FIREBASE_SERVICE_ACCOUNT_JSON));
  const now = Math.floor(Date.now() / 1000);
  const enc = (o: unknown) => Buffer.from(JSON.stringify(o)).toString("base64url");
  const unsigned = `${enc({ alg: "RS256", typ: "JWT" })}.${enc({ iss: sa.client_email, scope: "https://www.googleapis.com/auth/datastore", aud: "https://oauth2.googleapis.com/token", exp: now + 3600, iat: now })}`;
  const sig = createSign("RSA-SHA256").update(unsigned).sign(sa.private_key).toString("base64url");
  const r = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${unsigned}.${sig}` }),
  });
  if (!r.ok) throw new Error(`Google token exchange failed: ${r.status}`);
  saTok = { token: ((await r.json()) as any).access_token, exp: Date.now() + 50 * 60 * 1000 };
  return saTok.token;
}
const docId = (id: string) => String(id).replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 200) || "unknown";
const num = (n: number) => (Number.isInteger(n) ? { integerValue: String(n) } : { doubleValue: n });

type Mirror = { docPath: string; uid: string; base: string };

/// Top-level mirror in the configured project (main app).
async function resolveWebhookMirrors(token: string, base: string, ref: string): Promise<Mirror[]> {
  if (!ref) return [];
  try {
    const res = await fetch(`${base}/monnify_reserved_accounts/${docId(ref)}`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!res.ok) return [];
    const doc: any = await res.json();
    return [{ docPath: `${base}/monnify_reserved_accounts/${docId(ref)}`, uid: doc.fields?.uid?.stringValue ?? "", base }];
  } catch { return []; }
}

/// Generated-app mirrors in the builder project (best-effort).
async function resolveBuilderMirrors(ref: string): Promise<Mirror[]> {
  if (!ref) return [];
  try {
    const token = await firestoreToken();
    const base = `https://firestore.googleapis.com/v1/projects/regentspace-builder/databases/(default)/documents`;
    const appsRes = await fetch(`${base}/apps/regentspace-builder/apps?pageSize=100`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!appsRes.ok) return [];
    const appsJson: any = await appsRes.json();
    const appDocs: any[] = Array.isArray(appsJson.documents) ? appsJson.documents : [];
    const found: Mirror[] = [];
    for (const appDoc of appDocs) {
      const rel = String(appDoc.name ?? "").split("/documents/")[1] ?? "";
      if (!rel) continue;
      const mirrorRel = `${rel}/monnify_reserved_accounts/${docId(ref)}`;
      const hit = await fetch(`${base}/${mirrorRel}`, { headers: { Authorization: `Bearer ${token}` } }).catch(() => null);
      if (hit && hit.ok) {
        const doc: any = await hit.json().catch(() => ({}));
        found.push({ docPath: `${base}/${mirrorRel}`, uid: doc.fields?.uid?.stringValue ?? "", base });
      }
    }
    return found;
  } catch { return []; }
}

/// Append an idempotent wallet-funding credit to users/{uid}.ledger.
async function creditWalletLedger(token: string, base: string, uid: string, amountNaira: number, txRef: string): Promise<void> {
  if (!uid || !(amountNaira > 0)) return;
  const userPath = `${base}/users/${docId(uid)}`;
  const res = await fetch(userPath, { headers: { Authorization: `Bearer ${token}` } });
  if (!res.ok) return;
  const doc: any = await res.json();
  const ledger: any[] = Array.isArray(doc.fields?.ledger?.arrayValue?.values) ? doc.fields.ledger.arrayValue.values : [];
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
    amount: num(amountNaira),
    previousBalance: num(balance),
    newBalance: num(balance + amountNaira),
    relatedReference: { stringValue: txRef },
    transactionTypeDisplay: { stringValue: "Wallet Funding" },
    recordedAt: { timestampValue: new Date().toISOString() },
  };
  const patchRes = await fetch(`${userPath}?updateMask.fieldPaths=ledger`, {
    method: "PATCH",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ fields: { ledger: { arrayValue: { values: [...ledger, entry] } } } }),
  });
  if (!patchRes.ok) throw new Error(`wallet credit PATCH failed: ${patchRes.status}`);
}

// Creates monnify_transactions/{txRef} only if absent, increments every
// matching reserved-account mirror, and credits spendable wallet ledgers.
async function persist(event: any, data: any, ref: string, txRef: string): Promise<boolean> {
  if (!trim(env.FIREBASE_SERVICE_ACCOUNT_JSON)) { log("webhook_persist_skipped"); return true; }
  const baseFor = (p: string) => `https://firestore.googleapis.com/v1/projects/${p}/databases/(default)/documents`;
  try {
    const token = await firestoreToken();
    const base = baseFor(trim(env.FIREBASE_PROJECT_ID) || "regentsspace");
    const paid = Number(data.amountPaid);
    const amount = Number.isFinite(paid) ? num(paid) : { integerValue: "0" };
    const paidOnRaw = data.paidOn ? String(data.paidOn) : "";
    const paidOn = Number.isNaN(Date.parse(paidOnRaw)) ? new Date().toISOString() : new Date(paidOnRaw).toISOString();
    const fields: Record<string, any> = {
      accountReference: { stringValue: ref }, transactionReference: { stringValue: txRef }, amountPaid: amount,
      paymentStatus: { stringValue: String(data.paymentStatus ?? "PAID") },
      paidOn: { timestampValue: paidOn }, createdAt: { timestampValue: new Date().toISOString() },
      rawEvent: { stringValue: JSON.stringify(event).slice(0, 8000) },
    };
    const payable = Number(data.totalPayable);
    if (Number.isFinite(payable)) fields.totalPayable = num(payable);
    let mirrors: Mirror[] = [];
    if (ref) {
      mirrors.push(...(await resolveWebhookMirrors(token, base, ref)));
      if (mirrors.length === 0) mirrors.push(...(await resolveBuilderMirrors(ref)));
    }
    const writes: any[] = [{ update: { name: `${base}/monnify_transactions/${docId(txRef)}`, fields }, currentDocument: { exists: false } }];
    for (const m of mirrors) writes.push({ transform: { document: m.docPath, fieldTransforms: [
      { fieldPath: "totalReceived", increment: amount }, { fieldPath: "lastPaymentAt", setToServerValue: "REQUEST_TIME" }] } });
    const r = await fetch(`${base}:commit`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: JSON.stringify({ writes }) });
    const text = await r.text();
    const creditAll = async () => {
      for (const m of mirrors) {
        if (!m.uid) continue;
        try { await creditWalletLedger(token, m.base, m.uid, paid, txRef); }
        catch (e: any) { log("webhook_wallet_credit_failed", { reason: String(e?.message ?? e).slice(0, 200) }); }
      }
    };
    if (r.ok) { log("webhook_persisted", { txRef, mirrors: mirrors.length }); await creditAll(); return true; }
    if (/FAILED_PRECONDITION|ALREADY_EXISTS/i.test(text)) { log("webhook_duplicate_ignored", { txRef }); await creditAll(); return true; }
    log("webhook_persist_failed", { status: r.status });
    return false;
  } catch (e) {
    log("webhook_persist_failed", { reason: String((e as Error).message).slice(0, 200) });
    return false;
  }
}

async function webhook(req: Request) {
  const raw = await req.text();
  const key = trim(env.MONNIFY_WEBHOOK_KEY);
  if (key) {
    // Dual verification (scheme still unconfirmed live — accept either):
    //  1) HMAC-SHA512 hex over the RAW body, header `monnify-signature`
    //  2) HMAC-SHA256 base64 over re-serialized JSON (main-app legacy)
    // Verify-if-present: no signature header → log + proceed (Monnify
    // may not send one in all regions); a present-but-wrong signature
    // is rejected. On mismatch we return 200 `signature_invalid` to
    // stop Monnify retry storms, matching prior behaviour.
    const sig512 = req.headers.get("monnify-signature") ?? "";
    const sig256 =
      req.headers.get("x-monnify-signature") ?? req.headers.get("monnify-hash") ?? "";
    let verified = false;
    let anyPresent = false;
    if (sig512) {
      anyPresent = true;
      const expected = createHmac("sha512", key).update(raw).digest("hex");
      if (sig512.length === expected.length && timingSafeEqual(Buffer.from(sig512), Buffer.from(expected))) verified = true;
    }
    if (!verified && sig256) {
      anyPresent = true;
      let parsed: any = {};
      try { parsed = JSON.parse(raw || "{}"); } catch {}
      const expected256 = createHmac("sha256", key).update(JSON.stringify(parsed)).digest("base64");
      if (sig256.length === expected256.length && timingSafeEqual(Buffer.from(sig256), Buffer.from(expected256))) verified = true;
    }
    if (anyPresent && !verified) {
      log("webhook_signature_invalid");
      return json({ error: "signature_invalid" }, 200);
    }
    if (!anyPresent) log("webhook_unverified_no_signature");
  }
  const event = JSON.parse(raw || "{}");
  const data = event.eventData || event;
  const ref = data.accountReference || data.destinationAccountInformation?.accountReference || "";
  const txRef = data.transactionReference || data.paymentReference || Date.now().toString();
  log("webhook", { eventType: event.eventType, txRef });
  // 500 lets Monnify retry when persistence fails.
  if (!(await persist(event, data, ref, txRef))) return json({ error: "persist_failed" }, 500);
  return json({ status: "ok" });
}

const server = Bun.serve({
  hostname: "::",
  port: Number(env.PORT) || 8080,
  async fetch(req) {
    const name = new URL(req.url).pathname.replace(/^\/+|\/+$/g, "");
    try {
      if (name === "health" || name === "") return json({ ok: true });
      if (req.method !== "POST" && name !== "monnifyGetBanks") return json({ error: "method_not_allowed" }, 405);
      if (name === "monnifyWebhook") return await webhook(req);
      const fn = routes[name];
      if (!fn) return json({ error: "not_found" }, 404);
      // Disburse: admin key wins; otherwise fall back to Firebase auth so
      // app withdrawals work without shipping the admin key in the APK.
      let uid = "";
      if (name === "monnifyDisburse") {
        const key = trim(env.FUNCTIONS_ADMIN_KEY);
        const got = req.headers.get("x-admin-key") ?? "";
        if (!(key && got.length === key.length && timingSafeEqual(Buffer.from(got), Buffer.from(key)))) {
          uid = await firebaseUid(req);
        }
      } else {
        uid = await firebaseUid(req);
      }
      const body = req.method === "POST" ? unwrap(await req.json().catch(() => ({}))) : {};
      return json(await fn(body, req, uid));
    } catch (e) {
      if (e instanceof HttpError) {
        log("request_failed", { name, status: e.status, code: e.code });
        // Monnify errors are forwarded verbatim; everything else gets a code + message.
        if (e.code === "monnify_error") return new Response(e.message, { status: e.status, headers: { "Content-Type": "application/json" } });
        return json({ error: e.code || "error", message: e.message, ...e.extra }, e.status);
      }
      console.error(`[${name}]`, e);
      return json({ error: "internal_error", message: String((e as Error).message ?? e) }, 500);
    }
  },
});
console.log(`functions listening on :${server.port}`);
