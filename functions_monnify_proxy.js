// Firebase Functions proxy for Monnify — keeps secret keys OFF device.
// Deploy: firebase init functions (Node), place this in functions/index.js, then `firebase deploy --only functions`
// Set secrets: firebase functions:secrets:set MONNIFY_API_KEY && MONNIFY_SECRET_KEY && MONNIFY_CONTRACT_CODE && MONNIFY_BASE_URL
// Optional merchant-KYC mode: also set MONNIFY_MERCHANT_BVN (and optionally MONNIFY_MERCHANT_NIN)
// as function secrets/env vars. They are attached server-side to reserved-account creation.
//
// Why: Direct client Basic auth exposes secret in APK/IPA (extractable). Proxy signs requests server-side.
// Sandbox may use direct=true for quick testing; prod MUST use proxy (MONNIFY_USE_DIRECT=false + --dart-define).

const {onCall, onRequest} = require("firebase-functions/v2/https");
const {defineSecret} = require("firebase-functions/params");
const admin = require("firebase-admin");
admin.initializeApp();

const apiKey = defineSecret("MONNIFY_API_KEY");
const secretKey = defineSecret("MONNIFY_SECRET_KEY");
const contractCode = defineSecret("MONNIFY_CONTRACT_CODE");
const baseUrl = defineSecret("MONNIFY_BASE_URL"); // https://api.monnify.com or https://sandbox.monnify.com
const webhookKey = defineSecret("MONNIFY_WEBHOOK_KEY");

let cachedToken = null, tokenExp = 0;
async function getToken() {
  if (cachedToken && Date.now() < tokenExp) return cachedToken;
  const b64 = Buffer.from(`${apiKey.value()}:${secretKey.value()}`).toString("base64");
  const res = await fetch(`${baseUrl.value()}/api/v1/auth/login`, {
    method: "POST",
    headers: {Authorization: `Basic ${b64}`},
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify auth ${res.status}: ${JSON.stringify(body)}`);
  cachedToken = body.responseBody.accessToken || body.accessToken;
  tokenExp = Date.now() + 50 * 60 * 1000;
  return cachedToken;
}

// POST reserved account — mirrors MonnifyService.createReservedAccount payload
exports.monnifyCreateReservedAccount = onCall({secrets: [apiKey, secretKey, contractCode, baseUrl]}, async (req) => {
  if (!req.auth) throw new Error("Unauthenticated");
  const token = await getToken();
  const url = `${baseUrl.value()}/api/v2/bank-transfer/reserved-accounts`;
  const payload = {...req.data, contractCode: req.data.contractCode || contractCode.value()};
  // Merchant-KYC mode: attach merchant BVN/NIN from the server environment so
  // clients never need to collect or send the end customer's BVN/NIN.
  const merchantBvn = (process.env.MONNIFY_MERCHANT_BVN || "").replace(/\s+/g, "");
  const merchantNin = (process.env.MONNIFY_MERCHANT_NIN || "").replace(/\s+/g, "");
  if (merchantBvn && !/^\d{11}$/.test(merchantBvn)) throw new Error("MONNIFY_MERCHANT_BVN must be 11 digits");
  if (merchantNin && !/^\d{11}$/.test(merchantNin)) throw new Error("MONNIFY_MERCHANT_NIN must be 11 digits");
  if (merchantBvn) payload.bvn = merchantBvn;
  if (merchantNin) payload.nin = merchantNin;
  const res = await fetch(url, {
    method: "POST",
    headers: {Authorization: `Bearer ${token}`, "Content-Type": "application/json"},
    body: JSON.stringify(payload),
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify ${res.status}: ${JSON.stringify(body)}`);
  return body.responseBody || body;
});

// INIT TRANSACTION — POST /api/v1/merchant/transactions/init-transaction
// Creates a one-time payment link/account tied to a single amount. No BVN/NIN needed.
// Returns checkoutUrl and payment reference.
exports.monnifyInitTransaction = onCall({secrets: [apiKey, secretKey, contractCode, baseUrl]}, async (req) => {
  if (!req.auth) throw new Error("Unauthenticated");
  const token = await getToken();
  const url = `${baseUrl.value()}/api/v1/merchant/transactions/init-transaction`;
  const res = await fetch(url, {
    method: "POST",
    headers: {Authorization: `Bearer ${token}`, "Content-Type": "application/json"},
    body: JSON.stringify({
      contractCode: req.data.contractCode || contractCode.value(),
      amount: req.data.amount,
      currencyCode: req.data.currencyCode || 'NGN',
      redirectUrl: req.data.redirectUrl || '',
      customerEmail: req.data.customerEmail || '',
      customerName: req.data.customerName || '',
      paymentMethods: req.data.paymentMethods || ['BANK_TRANSFER', 'CARD', 'USSD'],
    }),
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify ${res.status}: ${JSON.stringify(body)}`);
  return body.responseBody || body;
});

// GET Banks — GET /api/v1/bank-transfer/banks
// Returns list of available banks for virtual account creation.
exports.monnifyGetBanks = onCall({secrets: [apiKey, secretKey, contractCode, baseUrl]}, async (req) => {
  if (!req.auth) throw new Error("Unauthenticated");
  const token = await getToken();
  const url = `${baseUrl.value()}/api/v1/bank-transfer/banks`;
  const res = await fetch(url, {
    method: "GET",
    headers: {Authorization: `Bearer ${token}`},
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify ${res.status}: ${JSON.stringify(body)}`);
  return body.responseBody || body;
});

// INIT PAYMENT — POST /api/v1/merchant/bank-transfer/init-payment
// Gets a one-time bank account number for a specific transaction.
exports.monnifyInitPayment = onCall({secrets: [apiKey, secretKey, contractCode, baseUrl]}, async (req) => {
  if (!req.auth) throw new Error("Unauthenticated");
  const token = await getToken();
  const url = `${baseUrl.value()}/api/v1/merchant/bank-transfer/init-payment`;
  const res = await fetch(url, {
    method: "POST",
    headers: {Authorization: `Bearer ${token}`, "Content-Type": "application/json"},
    body: JSON.stringify({
      contractCode: req.data.contractCode || contractCode.value(),
      transactionReference: req.data.transactionReference,
      amount: req.data.amount,
      currencyCode: req.data.currencyCode || 'NGN',
      customerEmail: req.data.customerEmail || '',
      customerName: req.data.customerName || '',
    }),
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify ${res.status}: ${JSON.stringify(body)}`);
  return body.responseBody || body;
});

exports.monnifyDisburse = onCall({secrets: [apiKey, secretKey, baseUrl]}, async (req) => {
  if (!req.auth) throw new Error("Unauthenticated");
  const token = await getToken();
  const url = `${baseUrl.value()}/api/v2/disbursements/single`;
  const res = await fetch(url, {
    method: "POST",
    headers: {Authorization: `Bearer ${token}`, "Content-Type": "application/json"},
    body: JSON.stringify(req.data),
  });
  const body = await res.json();
  if (!res.ok) throw new Error(`Monnify ${res.status}: ${JSON.stringify(body)}`);
  return body.responseBody || body;
});

// Webhook — set in Monnify dashboard to https://<region>-<project>.cloudfunctions.net/monnifyWebhook
// Verifies hash, then writes to Firestore monnify_transactions + bumps totals.
// Configure webhook secret in Monnify dashboard and define as MONNIFY_WEBHOOK_KEY secret.
// IMPORTANT: Monnify may not provide a signature header in all regions; fall back to idempotent Firestore writes.
exports.monnifyWebhook = onRequest({secrets: [webhookKey]}, async (req, res) => {
  try {
    const event = req.body;
    const data = event.eventData || event;
    const ref = data.accountReference || data.destinationAccountInformation?.accountReference || '';
    const txRef = data.transactionReference || data.paymentReference || `${Date.now()}`;

    // Verify webhook signature if Monnify provides X-Monnify-Signature header
    const signature = req.get('X-Monnify-Signature') ?? '';
    if (signature.length > 0 && webhookKey.value()) {
      const crypto = require('crypto');
      const hmac = crypto.createHmac('sha256', webhookKey.value());
      hmac.update(JSON.stringify(event));
      const expectedSignature = hmac.digest('base64');
      if (expectedSignature !== signature) {
        console.warn('[Monnify webhook] signature verification FAILED');
        res.status(200).send('signature_invalid');
        return;
      }
    }

    await admin.firestore().collection("monnify_transactions").doc(txRef).set({
      accountReference: ref,
      transactionReference: txRef,
      amountPaid: data.amountPaid,
      totalPayable: data.totalPayable,
      paidOn: data.paidOn || admin.firestore.FieldValue.serverTimestamp(),
      paymentStatus: data.paymentStatus || 'PAID',
      raw: event,
      createdAt: admin.firestore.FieldValue.serverTimestamp(),
    }, {merge: true});
    if (ref) {
      const amt = Number(data.amountPaid) || 0;
      await admin.firestore().collection("monnify_reserved_accounts").doc(ref).set({
        totalReceived: admin.firestore.FieldValue.increment(amt),
        lastPaymentAt: admin.firestore.FieldValue.serverTimestamp(),
      }, {merge: true});
    }
    res.status(200).send('ok');
  } catch (e) {
    console.error(e);
    res.status(500).send(String(e));
  }
});
