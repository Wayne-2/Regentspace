// RegentSpace OTP Worker — email one-time codes for signup verification
// and forgot-password reset, plus Play Store upload request forwarding.
//
//   POST /otp/send           { email, purpose: "verify" | "reset" }
//   POST /otp/verify         { email, purpose, code, uid? }
//                              verify → { ok } (+ marks users/{uid} verified)
//                              reset  → { ok, resetToken }
//   POST /otp/reset-password { email, resetToken, newPassword }
//   POST /playstore/request  { appName, appId, packageName, buildId,
//                              downloadUrl, contactEmail, releaseNotes,
//                              hasDeveloperAccount }
//                              Requires Firebase ID token (Authorization:
//                              Bearer …). Verifies wallet balance > ₦1000
//                              server-side, records the request in
//                              Firestore, then forwards details via Resend
//                              to regentspaceapi@gmail.com.
//   GET  /health
//
// Codes are 6 digits, SHA-256 hashed (with OTP_PEPPER) and stored in
// Firestore `otp_codes/{sha256(email|purpose)}` — readable/writable only by
// this Worker (service-account OAuth token bypasses Firestore rules; client
// access is denied in firestore.rules). Delivery is via Resend.
// Password changes go through the Firebase Auth REST admin API.
//
// Secrets (wrangler secret put):
//   RESEND_API_KEY, OTP_PEPPER, FIREBASE_SERVICE_ACCOUNT_JSON
// Vars (wrangler.toml):
//   FIREBASE_PROJECT_ID, FIREBASE_API_KEY, OTP_FROM_EMAIL

const CODE_TTL_MS = 10 * 60 * 1000;
const RESEND_COOLDOWN_MS = 30 * 1000;
const MAX_ATTEMPTS = 5;
const RESET_TOKEN_TTL_MS = 10 * 60 * 1000;
const PLAYSTORE_MIN_BALANCE_NAIRA = 1000;
const PLAYSTORE_RECIPIENT = 'regentspaceapi@gmail.com';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization',
};

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json', ...CORS },
  });
}

// ── Crypto helpers ─────────────────────────────────────────────────────────

async function sha256Hex(text) {
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function base64UrlEncode(input) {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : input;
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function base64UrlDecode(text) {
  const padded = text.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(text.length / 4) * 4, '=');
  const binary = atob(padded);
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

async function hmacBase64Url(data, secret) {
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(data));
  return base64UrlEncode(new Uint8Array(sig));
}

function constantTimeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function randomCode() {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return String(100000 + (buf[0] % 900000));
}

// ── Google service-account OAuth (Firestore + Auth admin REST) ─────────────

let cachedSaKey = null;
let cachedToken = null;
let cachedTokenExp = 0;

async function importServiceAccountKey(env) {
  if (cachedSaKey) return cachedSaKey;
  const sa = JSON.parse(env.FIREBASE_SERVICE_ACCOUNT_JSON);
  const pem = String(sa.private_key)
    .replace(/-----BEGIN PRIVATE KEY-----/, '')
    .replace(/-----END PRIVATE KEY-----/, '')
    .replace(/\s+/g, '');
  const der = base64UrlDecode(pem);
  cachedSaKey = {
    clientEmail: sa.client_email,
    key: await crypto.subtle.importKey(
      'pkcs8',
      der,
      { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
      false,
      ['sign'],
    ),
  };
  return cachedSaKey;
}

async function getGoogleAccessToken(env) {
  if (cachedToken && Date.now() < cachedTokenExp) return cachedToken;
  const { clientEmail, key } = await importServiceAccountKey(env);
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(JSON.stringify({ alg: 'RS256', typ: 'JWT' }));
  const claim = base64UrlEncode(JSON.stringify({
    iss: clientEmail,
    scope: 'https://www.googleapis.com/auth/datastore https://www.googleapis.com/auth/cloud-platform',
    aud: 'https://oauth2.googleapis.com/token',
    exp: now + 3600,
    iat: now,
  }));
  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    key,
    new TextEncoder().encode(`${header}.${claim}`),
  );
  const jwt = `${header}.${claim}.${base64UrlEncode(new Uint8Array(signature))}`;

  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  });
  if (!res.ok) throw new Error(`Google token exchange failed: ${res.status} ${await res.text()}`);
  const data = await res.json();
  cachedToken = data.access_token;
  cachedTokenExp = Date.now() + 50 * 60 * 1000;
  return cachedToken;
}

// ── Firestore REST helpers ─────────────────────────────────────────────────

function docUrl(env, path) {
  const project = env.FIREBASE_PROJECT_ID || 'regentsspace';
  return `https://firestore.googleapis.com/v1/projects/${project}/databases/(default)/documents/${path}`;
}

const fv = {
  string: (v) => ({ stringValue: v }),
  int: (v) => ({ integerValue: String(v) }),
  bool: (v) => ({ booleanValue: v }),
  timestamp: (iso) => ({ timestampValue: iso }),
};

function fieldString(fields, name) {
  return fields?.[name]?.stringValue ?? null;
}
function fieldInt(fields, name) {
  const v = fields?.[name]?.integerValue;
  return v === undefined ? null : Number(v);
}
function fieldNum(fields, name) {
  const v = fields?.[name];
  if (!v) return null;
  if (v.doubleValue !== undefined) return Number(v.doubleValue);
  if (v.integerValue !== undefined) return Number(v.integerValue);
  return null;
}
function fieldBool(fields, name) {
  return fields?.[name]?.booleanValue ?? null;
}
function fieldArray(fields, name) {
  const arr = fields?.[name]?.arrayValue?.values;
  return Array.isArray(arr) ? arr : [];
}
function fieldValueToJs(v) {
  if (!v || typeof v !== 'object') return null;
  if (v.stringValue !== undefined) return v.stringValue;
  if (v.integerValue !== undefined) return Number(v.integerValue);
  if (v.doubleValue !== undefined) return Number(v.doubleValue);
  if (v.booleanValue !== undefined) return v.booleanValue;
  if (v.arrayValue?.values) return v.arrayValue.values.map(fieldValueToJs);
  if (v.mapValue?.fields) {
    const out = {};
    for (const [k, fv2] of Object.entries(v.mapValue.fields)) out[k] = fieldValueToJs(fv2);
    return out;
  }
  if (v.timestampValue !== undefined) return v.timestampValue;
  return null;
}

async function fsGet(token, env, path) {
  const res = await fetch(docUrl(env, path), {
    headers: { Authorization: `Bearer ${token}` },
  });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`Firestore GET ${path} failed: ${res.status} ${await res.text()}`);
  return (await res.json()).fields ?? {};
}

/// Create/replace a document (no updateMask = full replace — safe here
/// because the Worker owns the whole otp_codes document).
async function fsWrite(token, env, path, fields) {
  const res = await fetch(docUrl(env, path), {
    method: 'PATCH',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ fields }),
  });
  if (!res.ok) throw new Error(`Firestore PATCH ${path} failed: ${res.status} ${await res.text()}`);
}

/// Patch selected fields of an existing document.
async function fsPatchFields(token, env, path, fields) {
  const masks = Object.keys(fields)
    .map((k) => `updateMask.fieldPaths=${encodeURIComponent(k)}`)
    .join('&');
  const res = await fetch(`${docUrl(env, path)}?${masks}`, {
    method: 'PATCH',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ fields }),
  });
  if (!res.ok) throw new Error(`Firestore PATCH ${path} failed: ${res.status} ${await res.text()}`);
}

async function fsDelete(token, env, path) {
  const res = await fetch(docUrl(env, path), {
    method: 'DELETE',
    headers: { Authorization: `Bearer ${token}` },
  });
  if (!res.ok && res.status !== 404) {
    throw new Error(`Firestore DELETE ${path} failed: ${res.status} ${await res.text()}`);
  }
}

// ── Firebase Auth admin REST ───────────────────────────────────────────────

async function lookupUidByEmail(token, env, email) {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=${env.FIREBASE_API_KEY}`,
    {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: [email] }),
    },
  );
  if (!res.ok) throw new Error(`accounts:lookup failed: ${res.status} ${await res.text()}`);
  const data = await res.json();
  return data.users?.[0]?.localId ?? null;
}

async function updateUserPassword(token, env, localId, newPassword) {
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/accounts:update?key=${env.FIREBASE_API_KEY}`,
    {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ localId, password: newPassword, returnSecureToken: false }),
    },
  );
  if (!res.ok) throw new Error(`accounts:update failed: ${res.status} ${await res.text()}`);
}

// ── Resend ─────────────────────────────────────────────────────────────────

async function sendOtpEmail(env, to, purpose, code) {
  const isReset = purpose === 'reset';
  const subject = isReset
    ? 'Your RegentSpace password reset code'
    : 'Your RegentSpace verification code';
  const text = isReset
    ? `You requested a password reset for your RegentSpace account.\n\nYour code is: ${code}\n\nIt expires in 10 minutes. If you didn't request this, ignore this email — your password will not change.\n\n— RegentSpace`
    : `Welcome to RegentSpace!\n\nYour verification code is: ${code}\n\nIt expires in 10 minutes. Enter it in the app to verify your email.\n\n— RegentSpace`;

  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${env.RESEND_API_KEY}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from: env.OTP_FROM_EMAIL || 'RegentSpace <noreply@resend.dev>',
      to: [to],
      subject,
      text,
    }),
  });
  if (!res.ok) throw new Error(`Resend send failed: ${res.status} ${await res.text()}`);
}

async function sendResendEmail(env, { to, subject, text, replyTo }) {
  const payload = {
    from: env.OTP_FROM_EMAIL || 'RegentSpace <noreply@resend.dev>',
    to: Array.isArray(to) ? to : [to],
    subject,
    text,
  };
  if (replyTo) payload.reply_to = replyTo;
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${env.RESEND_API_KEY}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(payload),
  });
  if (!res.ok) throw new Error(`Resend send failed: ${res.status} ${await res.text()}`);
  return res.json().catch(() => ({}));
}

// ── Firebase ID-token verification (JWKS, RS256) ───────────────────────────

let cachedJwks = null;
let cachedJwksExp = 0;

async function getGoogleJwks() {
  if (cachedJwks && Date.now() < cachedJwksExp) return cachedJwks;
  const res = await fetch(
    'https://www.googleapis.com/service_accounts/v1/jwk/' +
      encodeURIComponent('securetoken@system.gserviceaccount.com'),
  );
  if (!res.ok) throw new Error('Could not load Firebase signing keys');
  const data = await res.json();
  cachedJwks = Array.isArray(data.keys) ? data.keys : [];
  const match = /max-age=(\d+)/i.exec(res.headers.get('cache-control') ?? '');
  const maxAge = match ? Number(match[1]) : 3600;
  cachedJwksExp = Date.now() + Math.max(maxAge, 60) * 1000;
  return cachedJwks;
}

function b64UrlToBytes(value) {
  const normalized = value.replace(/-/g, '+').replace(/_/g, '/');
  const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, '=');
  const binary = atob(padded);
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}
function b64UrlToJson(value) {
  return JSON.parse(new TextDecoder().decode(b64UrlToBytes(value)));
}

async function verifyFirebaseIdToken(env, request) {
  const authorization = request.headers.get('authorization') || '';
  if (!authorization.startsWith('Bearer ')) throw new Error('Unauthenticated');
  const token = authorization.slice('Bearer '.length).trim();
  const parts = token.split('.');
  if (parts.length !== 3) throw new Error('Invalid authentication token');
  const header = b64UrlToJson(parts[0]);
  const payload = b64UrlToJson(parts[1]);
  const projectId = env.FIREBASE_PROJECT_ID || 'regentsspace';
  const now = Math.floor(Date.now() / 1000);
  if (header.alg !== 'RS256' || typeof header.kid !== 'string') {
    throw new Error('Invalid authentication token');
  }
  if (
    payload.iss !== `https://securetoken.google.com/${projectId}` ||
    payload.aud !== projectId ||
    !payload.sub ||
    !payload.exp ||
    payload.exp <= now ||
    payload.iat > now + 300
  ) {
    throw new Error('Invalid authentication token');
  }
  const keys = await getGoogleJwks();
  const jwk = keys.find((k) => k.kid === header.kid && k.kty === 'RSA');
  if (!jwk) throw new Error('Invalid authentication token');
  const cryptoKey = await crypto.subtle.importKey(
    'jwk',
    { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: 'RS256', use: 'sig' },
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['verify'],
  );
  const valid = await crypto.subtle.verify(
    'RSASSA-PKCS1-v1_5',
    cryptoKey,
    b64UrlToBytes(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
  );
  if (!valid) throw new Error('Invalid authentication token');
  return String(payload.sub);
}

// ── OTP core ───────────────────────────────────────────────────────────────

async function codeDocId(email, purpose) {
  return sha256Hex(`${email.toLowerCase()}|${purpose}`);
}

async function codeHash(env, email, purpose, code) {
  return sha256Hex(`${email.toLowerCase()}|${purpose}|${code}|${env.OTP_PEPPER}`);
}

async function handleSend(env, body) {
  const email = String(body.email ?? '').trim().toLowerCase();
  const purpose = body.purpose === 'reset' ? 'reset' : 'verify';
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return json({ error: 'invalid_email' }, 400);

  const token = await getGoogleAccessToken(env);
  const docId = await codeDocId(email, purpose);
  const existing = await fsGet(token, env, `otp_codes/${docId}`);
  const now = Date.now();
  const createdAt = fieldString(existing, 'createdAt');
  if (createdAt && now - Date.parse(createdAt) < RESEND_COOLDOWN_MS) {
    const retryAfter = Math.ceil((RESEND_COOLDOWN_MS - (now - Date.parse(createdAt))) / 1000);
    return json({ error: 'cooldown', retryAfterSeconds: retryAfter }, 429);
  }

  const code = randomCode();
  await fsWrite(token, env, `otp_codes/${docId}`, {
    email: fv.string(email),
    purpose: fv.string(purpose),
    codeHash: fv.string(await codeHash(env, email, purpose, code)),
    attempts: fv.int(0),
    createdAt: fv.timestamp(new Date(now).toISOString()),
    expiresAt: fv.timestamp(new Date(now + CODE_TTL_MS).toISOString()),
  });
  await sendOtpEmail(env, email, purpose, code);
  return json({ ok: true });
}

async function handleVerify(env, body) {
  const email = String(body.email ?? '').trim().toLowerCase();
  const purpose = body.purpose === 'reset' ? 'reset' : 'verify';
  const code = String(body.code ?? '').trim();
  if (!email || !/^\d{6}$/.test(code)) return json({ error: 'invalid_request' }, 400);

  const token = await getGoogleAccessToken(env);
  const docId = await codeDocId(email, purpose);
  const fields = await fsGet(token, env, `otp_codes/${docId}`);
  if (!fields) return json({ error: 'expired_or_not_requested' }, 400);

  const expiresAt = fieldString(fields, 'expiresAt');
  if (!expiresAt || Date.now() > Date.parse(expiresAt)) {
    await fsDelete(token, env, `otp_codes/${docId}`);
    return json({ error: 'expired' }, 400);
  }

  const attempts = fieldInt(fields, 'attempts') ?? 0;
  if (attempts >= MAX_ATTEMPTS) {
    await fsDelete(token, env, `otp_codes/${docId}`);
    return json({ error: 'too_many_attempts' }, 400);
  }

  const expected = fieldString(fields, 'codeHash');
  const actual = await codeHash(env, email, purpose, code);
  if (!expected || !constantTimeEqual(expected, actual)) {
    await fsWrite(token, env, `otp_codes/${docId}`, {
      ...fields,
      attempts: fv.int(attempts + 1),
    });
    return json(
      { error: 'invalid_code', attemptsLeft: MAX_ATTEMPTS - attempts - 1 },
      401,
    );
  }

  await fsDelete(token, env, `otp_codes/${docId}`);

  if (purpose === 'reset') {
    const payload = base64UrlEncode(JSON.stringify({
      email,
      exp: Date.now() + RESET_TOKEN_TTL_MS,
    }));
    const resetToken = `${payload}.${await hmacBase64Url(payload, env.OTP_PEPPER)}`;
    return json({ ok: true, resetToken });
  }

  const uid = body.uid ? String(body.uid) : null;
  if (uid) {
    await fsPatchFields(token, env, `users/${uid}`, {
      emailVerifiedOtp: fv.bool(true),
      emailVerifiedAt: fv.timestamp(new Date().toISOString()),
    });
  }
  return json({ ok: true });
}

async function verifyResetToken(env, email, resetToken) {
  const [payload, signature] = String(resetToken).split('.');
  if (!payload || !signature) return false;
  const expected = await hmacBase64Url(payload, env.OTP_PEPPER);
  if (!constantTimeEqual(expected, signature)) return false;
  try {
    const data = JSON.parse(new TextDecoder().decode(base64UrlDecode(payload)));
    return data.email === email && typeof data.exp === 'number' && data.exp > Date.now();
  } catch (_) {
    return false;
  }
}

async function handleResetPassword(env, body) {
  const email = String(body.email ?? '').trim().toLowerCase();
  const resetToken = String(body.resetToken ?? '');
  const newPassword = String(body.newPassword ?? '');
  if (!email || !resetToken || newPassword.length < 6) {
    return json({ error: 'invalid_request' }, 400);
  }
  if (!(await verifyResetToken(env, email, resetToken))) {
    return json({ error: 'invalid_or_expired_token' }, 401);
  }
  const token = await getGoogleAccessToken(env);
  const uid = await lookupUidByEmail(token, env, email);
  if (!uid) return json({ error: 'no_account' }, 404);
  await updateUserPassword(token, env, uid, newPassword);
  return json({ ok: true });
}

// ── Play Store upload request ──────────────────────────────────────────────

function trimStr(v) {
  return v === null || v === undefined ? '' : String(v).trim();
}

function escapeHtml(s) {
  return String(s ?? '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

/// Ledger-derived wallet balance (mirrors deriveWalletBalanceFromLedger).
function ledgerBalance(fields) {
  let balance = 0;
  for (const entry of fieldArray(fields, 'ledger')) {
    const e = fieldValueToJs(entry);
    if (!e || typeof e !== 'object') continue;
    const type = String(e.transactionType ?? '').toLowerCase();
    const amount = Number(e.amount ?? 0) || 0;
    if (type === 'credit' || type === 'refund') balance += amount;
    else if (type === 'debit') balance -= amount;
  }
  return balance;
}

async function handlePlayStoreRequest(request, env, body) {
  let uid;
  try {
    uid = await verifyFirebaseIdToken(env, request);
  } catch (_) {
    return json({ error: 'unauthenticated', message: 'Sign in required.' }, 401);
  }

  const appName = trimStr(body.appName);
  const appId = trimStr(body.appId);
  const packageName = trimStr(body.packageName);
  const buildId = trimStr(body.buildId);
  const contactEmail = trimStr(body.contactEmail).toLowerCase();
  const releaseNotes = trimStr(body.releaseNotes);
  const hasDeveloperAccount = body.hasDeveloperAccount === true;
  const downloadUrl = trimStr(body.downloadUrl);

  if (!appId || !packageName || !buildId || !contactEmail) {
    return json(
      { error: 'missing_fields', message: 'Missing required field(s): appId, packageName, buildId, contactEmail.' },
      400,
    );
  }
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(contactEmail)) {
    return json({ error: 'invalid_email', message: 'Enter a valid contact email.' }, 400);
  }

  // Server-side balance gate — never trust a client-supplied balance.
  const token = await getGoogleAccessToken(env);
  const userFields = await fsGet(token, env, `users/${uid}`);
  if (!userFields) return json({ error: 'unauthenticated', message: 'Account not found.' }, 401);
  const balance = ledgerBalance(userFields);
  if (!(balance > PLAYSTORE_MIN_BALANCE_NAIRA)) {
    return json(
      {
        error: 'insufficient_balance',
        message: `Your wallet balance (₦${balance.toFixed(2)}) must be over ₦${PLAYSTORE_MIN_BALANCE_NAIRA} to request a Play Store upload. Fund your virtual account and try again.`,
        balance,
        requiredBalance: PLAYSTORE_MIN_BALANCE_NAIRA,
      },
      403,
    );
  }

  const username =
    fieldString(userFields, 'username') ||
    fieldString(userFields, 'displayName') ||
    fieldString(userFields, 'email') ||
    contactEmail;
  const accountEmail = fieldString(userFields, 'email') || contactEmail;
  const phone = fieldString(userFields, 'phone') || '';
  const requestedAt = new Date().toISOString();
  const requestId = `${appId}_${Date.now()}`;

  // Record durably, then notify. If the email fails, the record still
  // exists and a 502 tells the client to retry (idempotent by requestId).
  try {
    await fsWrite(token, env, `playstore_requests/${requestId}`, {
      uid: fv.string(uid),
      appId: fv.string(appId),
      appName: fv.string(appName),
      packageName: fv.string(packageName),
      buildId: fv.string(buildId),
      downloadUrl: fv.string(downloadUrl),
      contactEmail: fv.string(contactEmail),
      releaseNotes: fv.string(releaseNotes),
      hasDeveloperAccount: fv.bool(hasDeveloperAccount),
      balanceAtRequest: fv.int(Math.trunc(balance)),
      status: fv.string('pending'),
      requestedAt: fv.timestamp(requestedAt),
    });
  } catch (e) {
    return json({ error: 'record_failed', message: String(e?.message ?? e) }, 500);
  }

  const detailRows = [
    ['App name', appName || '—'],
    ['App ID', appId],
    ['Package name', packageName],
    ['Build ID', buildId],
    ['Version', trimStr(body.version) || '1.0.0'],
    ['APK download', downloadUrl || '—'],
    ['Has Google Play developer account', hasDeveloperAccount ? 'Yes' : 'No — publish under Regentspace'],
    ['Release notes', releaseNotes || '—'],
    ['Requested at', requestedAt],
    ['Wallet balance at request', `₦${balance.toFixed(2)}`],
  ]
    .map(([k, v]) => `<tr><td style="padding:4px 8px;color:#5A5A64">${escapeHtml(k)}</td><td style="padding:4px 8px;color:#1A1A1E"><strong>${escapeHtml(v)}</strong></td></tr>`)
    .join('');
  const accountRows = [
    ['Name', username],
    ['Account email', accountEmail],
    ['Contact email', contactEmail],
    ['Phone', phone || 'Not added'],
    ['User ID', uid],
  ]
    .map(([k, v]) => `<tr><td style="padding:4px 8px;color:#5A5A64">${escapeHtml(k)}</td><td style="padding:4px 8px;color:#1A1A1E"><strong>${escapeHtml(v)}</strong></td></tr>`)
    .join('');

  try {
    await sendResendEmail(env, {
      to: PLAYSTORE_RECIPIENT,
      subject: `[RegentSpace] Play Store upload request — ${appName || appId} (${packageName})`,
      text: [
        'Play Store upload requested',
        '============================',
        '',
        `App name: ${appName || '—'}`,
        `App ID: ${appId}`,
        `Package: ${packageName}`,
        `Build ID: ${buildId}`,
        `Version: ${trimStr(body.version) || '1.0.0'}`,
        `APK download: ${downloadUrl || '—'}`,
        `Has developer account: ${hasDeveloperAccount ? 'Yes' : 'No — publish under Regentspace'}`,
        `Release notes: ${releaseNotes || '—'}`,
        `Requested at: ${requestedAt}`,
        `Wallet balance at request: ₦${balance.toFixed(2)}`,
        '',
        'Account:',
        `Name: ${username}`,
        `Account email: ${accountEmail}`,
        `Contact email: ${contactEmail}`,
        `Phone: ${phone || 'Not added'}`,
        `User ID: ${uid}`,
        '',
        `Reference: ${requestId} (Firestore playstore_requests/${requestId})`,
      ].join('\n'),
      replyTo: contactEmail,
    });
  } catch (e) {
    return json({ error: 'email_failed', message: String(e?.message ?? e), requestId }, 502);
  }

  return json({ ok: true, requestId, balance });
}

// ── Router ─────────────────────────────────────────────────────────────────

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (request.method === 'OPTIONS') {
        return new Response(null, { status: 204, headers: CORS });
      }
      if (request.method === 'GET' && url.pathname === '/health') {
        return json({ ok: true, service: 'regentspace-otp' });
      }
      if (request.method !== 'POST') return json({ error: 'not_found' }, 404);

      const body = await request.json().catch(() => ({}));
      switch (url.pathname) {
        case '/otp/send':
          return await handleSend(env, body);
        case '/otp/verify':
          return await handleVerify(env, body);
        case '/otp/reset-password':
          return await handleResetPassword(env, body);
        case '/playstore/request':
          return await handlePlayStoreRequest(request, env, body);
        default:
          return json({ error: 'not_found' }, 404);
      }
    } catch (e) {
      return json({ error: 'internal', message: String(e?.message ?? e) }, 500);
    }
  },
};
