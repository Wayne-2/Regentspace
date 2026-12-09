// Monnify proxy as a Railway service (Bun). Keeps Monnify secrets off the device.
// Env: MONNIFY_API_KEY, MONNIFY_SECRET_KEY, MONNIFY_CONTRACT_CODE, MONNIFY_BASE_URL,
//      MONNIFY_WEBHOOK_KEY (webhook signature), FUNCTIONS_ADMIN_KEY (enables /monnifyDisburse)
import { createHmac, timingSafeEqual } from "node:crypto";

const env = process.env;
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

class HttpError extends Error {
  constructor(public status: number, msg: string) { super(msg); }
}

function creds() {
  const { MONNIFY_API_KEY: apiKey, MONNIFY_SECRET_KEY: secretKey, MONNIFY_CONTRACT_CODE: contractCode, MONNIFY_BASE_URL } = env;
  if (!apiKey || !secretKey || !MONNIFY_BASE_URL) throw new HttpError(500, "Monnify credentials not configured");
  return { apiKey, secretKey, contractCode: contractCode ?? "", baseUrl: MONNIFY_BASE_URL.replace(/\/$/, "") };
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

async function monnify(method: "GET" | "POST", path: string, payload?: unknown) {
  const { baseUrl } = creds();
  const res = await fetch(baseUrl + path, {
    method,
    headers: { Authorization: `Bearer ${await getToken()}`, "Content-Type": "application/json" },
    body: payload === undefined ? undefined : JSON.stringify(payload),
  });
  const text = await res.text();
  if (!res.ok) throw new HttpError(502, `Monnify ${res.status}: ${text}`);
  const data = JSON.parse(text);
  return data.responseBody || data;
}

// Clients post the payload directly; also accept a { data: {...} } wrapper.
const unwrap = (b: any) => (b && typeof b.data === "object" && b.data ? b.data : b ?? {});

const routes: Record<string, (b: any, req: Request) => Promise<unknown>> = {
  monnifyCreateReservedAccount: (b) =>
    monnify("POST", "/api/v2/bank-transfer/reserved-accounts", { ...b, contractCode: b.contractCode || creds().contractCode }),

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

  // Moves money: requires x-admin-key matching FUNCTIONS_ADMIN_KEY; disabled when unset.
  monnifyDisburse: (b, req) => {
    const key = env.FUNCTIONS_ADMIN_KEY;
    const got = req.headers.get("x-admin-key") ?? "";
    if (!key || got.length !== key.length || !timingSafeEqual(Buffer.from(got), Buffer.from(key)))
      throw new HttpError(401, "unauthorized");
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

async function webhook(req: Request) {
  const raw = await req.text();
  const key = env.MONNIFY_WEBHOOK_KEY;
  if (key) {
    // Monnify signs the raw body with HMAC-SHA512 (hex) in monnify-signature.
    const sig = req.headers.get("monnify-signature") ?? "";
    const expected = createHmac("sha512", key).update(raw).digest("hex");
    if (sig.length !== expected.length || !timingSafeEqual(Buffer.from(sig), Buffer.from(expected)))
      return json({ error: "signature_invalid" }, 401);
  }
  const event = JSON.parse(raw || "{}");
  console.log("[webhook]", event.eventType, event.eventData?.transactionReference ?? "");
  return json({ status: "ok" });
}

const server = Bun.serve({
  hostname: "0.0.0.0",
  port: Number(env.PORT) || 8080,
  async fetch(req) {
    const name = new URL(req.url).pathname.replace(/^\/+|\/+$/g, "");
    try {
      if (name === "health" || name === "") return json({ ok: true });
      if (req.method !== "POST" && name !== "monnifyGetBanks") return json({ error: "method_not_allowed" }, 405);
      if (name === "monnifyWebhook") return await webhook(req);
      const fn = routes[name];
      if (!fn) return json({ error: "not_found" }, 404);
      const body = req.method === "POST" ? unwrap(await req.json().catch(() => ({}))) : {};
      return json(await fn(body, req));
    } catch (e) {
      const status = e instanceof HttpError ? e.status : 500;
      console.error(`[${name}]`, e);
      return json({ error: String((e as Error).message ?? e) }, status);
    }
  },
});
console.log(`functions listening on :${server.port}`);
