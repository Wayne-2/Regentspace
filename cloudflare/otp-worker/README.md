# RegentSpace OTP Worker (Cloudflare + Resend + Firebase)

Email OTP codes for signup verification and forgot-password reset.
Codes are 6 digits, hashed with `OTP_PEPPER`, stored in Firestore
`otp_codes/{sha256(email|purpose)}` (10-min expiry, 5 attempts, 30s resend
cooldown), and emailed via [Resend](https://resend.com). Clients can never
read/write `otp_codes` (see `firestore.rules`); only this Worker
(service-account token) touches them.

## Endpoints

| Method | Path | Body | Response |
|---|---|---|---|
| POST | `/otp/send` | `{email, purpose: "verify"\|"reset"}` | `{ok:true}` / 429 cooldown |
| POST | `/otp/verify` | `{email, purpose, code, uid?}` | verify → `{ok:true}` (+ marks `users/{uid}.emailVerifiedOtp`); reset → `{ok:true, resetToken}` |
| POST | `/otp/reset-password` | `{email, resetToken, newPassword}` | `{ok:true}` |
| GET | `/health` | — | `{ok:true}` |

## One-time setup

1. **Firebase service account** — Firebase Console → Project settings →
   Service accounts → *Generate new private key*. Save the JSON; its value
   is the `FIREBASE_SERVICE_ACCOUNT_JSON` secret below. (Never commit it.)
2. **Resend** — API key from resend.com/api-keys; sending domain verified
   (SPF/DKIM DNS records on your domain).
3. **Fill `wrangler.toml` vars**: `OTP_FROM_EMAIL` (verified-domain sender),
   `FIREBASE_API_KEY` (web app key, same as `lib/firebase_options.dart`).
4. **Secrets:**
   ```bash
   cd cloudflare/otp-worker
   npx wrangler secret put RESEND_API_KEY
   npx wrangler secret put OTP_PEPPER            # long random string, e.g. openssl rand -hex 32
   npx wrangler secret put FIREBASE_SERVICE_ACCOUNT_JSON   # paste the whole JSON when prompted
   ```
5. **Deploy:**
   ```bash
   npx wrangler deploy
   ```
   Note the `https://regentspace-otp.<your-subdomain>.workers.dev` URL.
6. **Build the app with the Worker URL:**
   ```bash
   flutter build apk --release --dart-define=OTP_WORKER_URL=https://regentspace-otp.<your-subdomain>.workers.dev
   ```
   Without the define, the app transparently falls back to the classic
   Firebase verification/reset links.
7. **Firestore rules:** deploy the updated `firestore.rules` (adds the
   deny-all `otp_codes` collection):
   ```bash
   firebase deploy --only firestore:rules
   ```
