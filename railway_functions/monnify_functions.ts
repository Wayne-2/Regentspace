// Railway Functions — Monnify proxy (Bun/TypeScript format)
// Deploy: railway services create --name functions --type functions
// Then add these as Railway Functions, or use as standard Node.js service
//
// Secrets set as Railway Service Variables:
// - MONNIFY_API_KEY
// - MONNIFY_SECRET_KEY  
// - MONNIFY_CONTRACT_CODE
// - MONNIFY_BASE_URL
// - MONNIFY_MERCHANT_BVN (optional: merchant KYC BVN attached to reserved-account creation)
// - MONNIFY_MERCHANT_NIN (optional: merchant KYC NIN attached only if configured)
// - MONNIFY_WEBHOOK_KEY (optional, for webhook verification)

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
// 1) monnifyCreateReservedAccount  —  onCall equivalent
// -------------------------------------------------------
export const monnifyCreateReservedAccount = handle(async (req) => {
  await requireFirebaseAuth(req);
  // Railway Functions auto-auth checks are different; Firebase ID token verified above.
  const apiKey = import.meta.env.MONNIFY_API_KEY;
  const secretKey = import.meta.env.MONNIFY_SECRET_KEY;
  const contractCode = import.meta.env.MONNIFY_CONTRACT_CODE;
  const baseUrl = import.meta.env.MONNIFY_BASE_URL;
  
  if (!apiKey || !secretKey || !contractCode || !baseUrl) {
    throw new Error("Monnify credentials not configured in Railway environment variables");
  }
  
  const token = await getToken(baseUrl, apiKey, secretKey);
  const url = `${baseUrl.replace(/\/$/, '')}/api/v2/bank-transfer/reserved-accounts`;
  
  const payload = {
    ...req.data,  // all fields from Dart call
    contractCode: req.data.contractCode || contractCode,
  };

  // Merchant-KYC mode: attach the merchant BVN/NIN server-side so the app
  // never needs the end customer's BVN. When configured, the merchant values
  // are authoritative; when unset, any client-supplied values pass through.
  const merchantBvn = (import.meta.env.MONNIFY_MERCHANT_BVN || "").replace(/\s+/g, "");
  const merchantNin = (import.meta.env.MONNIFY_MERCHANT_NIN || "").replace(/\s+/g, "");
  if (merchantBvn && !/^\d{11}$/.test(merchantBvn)) {
    throw new Error("MONNIFY_MERCHANT_BVN must be 11 digits");
  }
  if (merchantNin && !/^\d{11}$/.test(merchantNin)) {
    throw new Error("MONNIFY_MERCHANT_NIN must be 11 digits");
  }
  if (merchantBvn) payload.bvn = merchantBvn;
  if (merchantNin) payload.nin = merchantNin;
  
  const res = await fetch(url, {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(payload),
  });
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 2) monnifyInitTransaction
// -------------------------------------------------------
export const monnifyInitTransaction = handle(async (req) => {
  await requireFirebaseAuth(req);
  const apiKey = import.meta.env.MONNIFY_API_KEY;
  const secretKey = import.meta.env.MONNIFY_SECRET_KEY;
  const contractCode = import.meta.env.MONNIFY_CONTRACT_CODE;
  const baseUrl = import.meta.env.MONNIFY_BASE_URL;
  
  if (!apiKey || !secretKey || !contractCode || !baseUrl) {
    throw new Error("Monnify credentials not configured");
  }
  
  const token = await getToken(baseUrl, apiKey, secretKey);
  const url = `${baseUrl.replace(/\/$/, '')}/api/v1/merchant/transactions/init-transaction`;
  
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
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 3) monnifyGetBanks
// -------------------------------------------------------
export const monnifyGetBanks = handle(async (req) => {
  await requireFirebaseAuth(req);
  const apiKey = import.meta.env.MONNIFY_API_KEY;
  const secretKey = import.meta.env.MONNIFY_SECRET_KEY;
  const baseUrl = import.meta.env.MONNIFY_BASE_URL;
  
  if (!apiKey || !secretKey || !baseUrl) {
    throw new Error("Monnify credentials not configured");
  }
  
  const token = await getToken(baseUrl, apiKey, secretKey);
  const url = `${baseUrl.replace(/\/$/, '')}/api/v1/bank-transfer/banks`;
  
  const res = await fetch(url, {
    method: "GET",
    headers: { "Authorization": `Bearer ${token}` },
  });
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 4) monnifyInitPayment
// -------------------------------------------------------
export const monnifyInitPayment = handle(async (req) => {
  await requireFirebaseAuth(req);
  const apiKey = import.meta.env.MONNIFY_API_KEY;
  const secretKey = import.meta.env.MONNIFY_SECRET_KEY;
  const contractCode = import.meta.env.MONNIFY_CONTRACT_CODE;
  const baseUrl = import.meta.env.MONNIFY_BASE_URL;
  
  if (!apiKey || !secretKey || !contractCode || !baseUrl) {
    throw new Error("Monnify credentials not configured");
  }
  
  const token = await getToken(baseUrl, apiKey, secretKey);
  const url = `${baseUrl.replace(/\/$/, '')}/api/v1/merchant/bank-transfer/init-payment`;
  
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
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  return data.responseBody || data;
});

// -------------------------------------------------------
// 5) monnifyDisburse
// -------------------------------------------------------
export const monnifyDisburse = handle(async (req) => {
  await requireFirebaseAuth(req);
  const apiKey = import.meta.env.MONNIFY_API_KEY;
  const secretKey = import.meta.env.MONNIFY_SECRET_KEY;
  const baseUrl = import.meta.env.MONNIFY_BASE_URL;
  
  if (!apiKey || !secretKey || !baseUrl) {
    throw new Error("Monnify credentials not configured");
  }
  
  const token = await getToken(baseUrl, apiKey, secretKey);
  const url = `${baseUrl.replace(/\/$/, '')}/api/v2/disbursements/single`;
  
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
  
  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Monnify ${res.status}: ${body}`);
  }
  
  const data = await res.json();
  return data.responseBody || data;
});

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
    
    // Verify webhook signature if Monnify provides X-Monnify-Signature header
    const signature = req.header('x-monnify-signature') || '';
    const webhookKey = import.meta.env.MONNIFY_WEBHOOK_KEY;
    
    if (webhookKey && signature) {
      const crypto = require('crypto');
      const hmac = crypto.createHmac('sha256', webhookKey);
      hmac.update(JSON.stringify(event));
      const expectedSignature = hmac.digest('base64');
      
      if (expectedSignature !== signature) {
        return new Response('signature_invalid', { status: 200 });
      }
    }
    
    // Write to Firestore via admin (need to init if using)
    // For Railway, you could write to a different DB or just log
    // The original Firebase version wrote to monnify_transactions collection
    // For Railway, you have options: PostgreSQL, MongoDB, or just Firestore via HTTP
    // For now, we'll just acknowledge — the Dart side handles Firestore updates
    
    // If you want Firestore on Railway, you'd use Firebase Admin HTTP API or a different DB
    // For this migration, we'll return success and let the app handle persistence
    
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
  monnifyInitTransaction,
  monnifyGetBanks,
  monnifyInitPayment,
  monnifyDisburse,
  monnifyWebhook,
};