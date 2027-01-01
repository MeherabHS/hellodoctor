> Current canonical ownership / Doctor Q&A correction (2026-10-08): [identity enforcement, audited Compliance trace and Q&A rendering evidence](USER_ISOLATION_AND_QNA.md); [all-table ownership inventory](USER_OWNERSHIP_INVENTORY.md). Migration 20261026000001 adds the database guards. Q&A real-device inspection remains pending until a device is connected; widget/golden renders are separate evidence. Earlier verification counts below are historical.

> Current implemented session boundary (2026-10-08): access tokens require `sid` and an authoritative active refresh-family/account check on every protected request. Logout immediately revokes that family; unrelated devices remain valid. Session-store (PostgreSQL) failure fails closed. While Redis does not answer, the server goes on from its own memory within the same limits (§9). Development OTP is explicit and prohibited in production. Sensitive Admin step-up remains **STILL_OPEN**, and external TLS is required. Broader enrollment, KMS and pinning descriptions below are design requirements, not acceptance evidence. [Current controls and evidence](PUBLIC_EXPOSURE_HARDENING.md).

> Current professional-registration authorization: ClinicalAdmin/PlatformAdmin alone may consume PENDING into VERIFIED or REJECTED. New Doctors cannot assign review state/metadata. Professional state is independent of account activation, suspension, deletion, MFA, duty and payout readiness. The compatibility Doctor boolean never authorizes clinical work. See [Kenya correction](KENYA_PROFESSIONAL_VERIFICATION.md) and [session hardening](../services/backend/SECURITY_HARDENING.md).

# Phase 8 — Authentication, Authorization & Security Architecture

> **Document Version:** 1.0.0  
> **Security Standards:** HIPAA / GDPR Privacy, OWASP Mobile Top 10, Argon2id Password Hashing, JWT (Ed25519)  
> **Target Audience:** Claude Code Autonomous Implementation Agent

---

## 1. Authentication Lifecycle

### 1.1 Mobile OTP Authentication Flow (Patients)
HelloDoctor uses **Phone Number + OTP** as primary authentication for patients. For physicians, it uses **Registered email + Password + OTP** (which constitutes a true Multi-Factor Authentication flow).

```mermaid
sequenceDiagram
    autonumber
    actor User as Patient
    participant App as Flutter Mobile App
    participant API as Rust Backend (Axum)
    participant DB as PostgreSQL Auth Store
    participant SMS as Telco SMS Gateway

    User->>App: Enter Phone Number (+2547...)
    App->>API: POST /api/v1/auth/register-otp
    API->>API: Rate limit check (max 3 OTPs / 10 mins)
    API->>DB: Store hashed expiring OTP
    Note over API,SMS: SMS delivery integration remains open; production refuses unavailable delivery
    Note over API,App: Explicit development flag may return a random test OTP
    User->>App: Input 6-Digit OTP Code
    App->>API: POST /api/v1/auth/verify-otp-and-login
    API->>DB: Lock OTP, enforce attempts/expiry, verify hash and consume once
    API->>DB: Atomically create refresh family/session
    API->>API: Generate Access Token (JWT sid, 15m) & Refresh Token
    API-->>App: Return Tokens + User Profile
    App->>App: Store Tokens in secure storage
```

---

## 2. Token Specifications & Cryptography

### 2.1 Access Tokens
- **Algorithm:** Ed25519 (Asymmetric public/private key signing).
- **Key Generation:** Generated via the `ed25519-dalek` crate.
- **Key Storage:** Must be stored in KMS (Key Management Service) or secure environment variables.
- **Key Rotation (implemented 2026-11-20):** every access token carries a `kid` header, the first 16 hex characters of SHA-256 over the raw Ed25519 public key. Verification picks the key by `kid` from the current key and `JWT_ED25519_PREVIOUS_PUBLIC_KEYS_B64`; an unknown `kid` is refused, and a token without `kid` (issued before this change) is checked against the current key only. Refresh tokens are opaque and stored hashed, so a rotation never signs anyone out. To rotate:
  1. Generate a new pair (`openssl genpkey -algorithm ed25519`, export the PKCS#8 DER private key and SPKI DER public key, base64 both).
  2. Set the new pair as `JWT_ED25519_PRIVATE_KEY_B64` / `JWT_ED25519_PUBLIC_KEY_B64`, put the old public key in `JWT_ED25519_PREVIOUS_PUBLIC_KEYS_B64`, restart the backend.
  3. After 15 minutes (one access-token lifetime) remove the old key from `JWT_ED25519_PREVIOUS_PUBLIC_KEYS_B64` and restart. After a suspected key leak, skip the overlap: rotate without listing the old key, which signs every access token out at once (users stay signed in through their refresh tokens).
- **Verification:** Validate Ed25519 signature, issuer, audience, expiry and matching subject/user ID, then require the active account/current role and an unrevoked, unexpired active `auth_sessions` leaf in the JWT `sid` family. Database unavailability returns 503. Validation is server enforced on every protected request.
- **Lifespan:** 15 minutes.
- **Payload Schema:**
  ```json
  {
    "sub": "u-c1f7b8a2-9481-4b72-9132-841920842011",
    "user_id": "u-c1f7b8a2-9481-4b72-9132-841920842011",
    "sid": "9f16e123-b787-4896-8492-1d294e381a4b",
    "role": "PATIENT",
    "permissions": ["appointments:book", "records:read_own", "grievances:create"],
    "iss": "https://api.hellodoctor.asia", // The iss claim must exactly match the production API domain. For staging, use the staging domain.
    "aud": "hellodoctor-mobile",
    "exp": 1790835900,
    "iat": 1790835000
  }
  ```

### 2.2 Auth Sessions & Refresh Tokens
- **Type:** Opaque 64-byte cryptographically secure random hex string.
- **Lifespan:** 7 days in the phone apps; 6 hours for website sessions (every Admin, and doctors on Doctor Web), counted from the sign-in. Renewing keeps the end, so nothing stretches it.
- **Session Table:** Refresh tokens are bound to a session record in the database, establishing a "token family" concept.
- **Storage:** Only the cryptographic hash of the refresh token is stored in the database, never plaintext.
- **Rotation & Reuse Detection:**
  - Refresh tokens are strictly single-use.
  - Under a family lock, consume the old row and insert a valid successor in the same transaction. Preserve consumed token hashes to detect replay; successor insertion failure rolls back consumption.
  - **Security Rule:** If a previously used (rotated) refresh token is presented, this triggers reuse detection. The system will immediately revoke the entire token family, terminating all active sessions for that device and forcing a re-authentication.
  - **A lost answer is not reuse (2026-12-28):** on a weak network the phone may never get the new tokens and asks again with the old one. When the request is signed with that phone's own key and the tokens it missed were never used, those are withdrawn and new ones are given; the session's end does not move. If they were used, or the session has no device key (websites), it is reuse as above and Admins are alerted. The phones renew only when the access token ends within two minutes.
- **Many wrong passwords from one network (2026-12-28):** 20 in 15 minutes flag the address for 30 minutes and alert Admins once. A flagged address gets 10 sign-in tries a minute; people already signed in are not affected. Before, everyone on that network was shut out. An attack is slowed, not stopped, by this: what protects an account is its own lock after 5 wrong passwords and the emailed code. Admin invitation links still refuse a flagged address.
- **Many wrong passwords for one account (2027-01-01):** 5 in 15 minutes pause sign-in for that account for 15 minutes. The answer is `429 ACCOUNT_LOCKED` with `Retry-After`, so the apps and websites count the real time down; before, it was a `403` that read as "no permission". A new password set with an emailed code ends the pause at once, because only the owner can do that. The answer is the same whether or not the account exists.

#### How the mobile apps open (2026-12-26)

Both apps used to stay on the logo until the server had renewed the session. They now open on the session kept on the phone and renew it at the same moment, behind the page.

- **When:** only with a readable access token and a sign-in on this phone less than 7 days ago (`signed_in_at`, written with the tokens). A clock set before the sign-in, or no known sign-in time, means asking first, as before.
- **Nothing is sent with a run-out token:** requests wait for the renewal, 8 seconds at most, and the server checks every one of them as always.
- **A refusal ends it:** when the server rejects the renewal (4xx, except 408 and 429) the app signs out and wipes what it kept. No answer, a timeout or a 5xx keeps the session. An answer that belongs to an earlier session is ignored.
- **What remains:** a session ended elsewhere shows the saved Home until the server's answer arrives. The same pages could already be seen without a connection.
- **Peer Navigators:** the app opens with the kept profile only if it was approved; the server's answer replaces it, and a paused or refused account is closed.

**Request signatures.** The phone signs one request at a time and refuses the tenth in line (`PROOF_BUSY`), which the app reported as "Unable to reach AfyaMkononi". `DeviceProofSigner` now lines the requests up. The phone's own limit is unchanged.

#### How the websites keep a session (product owner, 2026-12-27)

Admin Web and Doctor Web share `session-seal.ts` (server), `session-key.ts` (browser) and `open-page.ts`; a test fails when the copies differ. The rules:

- **A copied cookie opens nothing.** Signing in makes a P-256 key in the browser that no script can read out (WebCrypto, not extractable, kept in IndexedDB). Every `/api` request is signed with it in `X-Session-Proof`: method, address, time and a random number. The website's server accepts a signature for one minute (five for a write, which is checked after its last byte arrived), once, and only together with the cookies that were sealed for that key. Otherwise it answers 428; the page then takes the server's clock and its newest key and signs once more, and a second 428 counts as signed out. A write that was already received is answered 409 and never repeated.
- **A cookie holds no usable token.** Access token, refresh token, the doctor's sign-in challenge and the doctor's reset right are sealed with AES-256-GCM; the key comes from `WEB_PROXY_SECRET`, and the cookie's name and browser key are part of the seal. Changing that secret signs everybody out on the websites. Locally, without the secret, sessions last until the server restarts.
- **The session ends with the browser.** The cookies have no lifetime of their own, so a closed browser drops them. A browser that brings back its last session brings the cookies back too, so an open page also reports every 10 seconds (`POST /api/alive`, `POST /api/auth/alive`) and that report counts for 45 seconds, 75 for a hidden tab. A visit without a fresh report ends the session here and on the backend, and starts at the sign-in page. Only opening the website checks this: a page that stays open keeps working through an outage or a sleeping laptop.
- **Waiting for the emailed code survives a refresh or a closed tab (2027-01-01).** `waiting-code.ts` (shared, same test) keeps which code the browser waits for in one more sealed cookie, for the 5 minutes the code works: the email address and, on Admin Web, the sign-in token, which the page does not get back. Never the password or the code. It is dropped when the code is used, after the fifth wrong code or a lock, and by "Use a different account". It is not tied to a browser key, because nobody is signed in yet: a copy of it still needs the emailed code.
- **So does choosing a new password (2027-01-01).** Once a reset code was right, the reset right is kept in a sealed cookie for the 10 minutes the server accepts it, on both websites, and the page never gets it. It can set a password, so it is tied to the browser key that entered the code: a copied cookie is answered 428. It is dropped when the password is set, when the server no longer accepts it, and by "Use a different email" or "Back to sign in". It signs nobody in: that still needs an emailed code, and the account's owner is emailed that the password changed. The apps keep it in the phone's encrypted storage in the same way.
- **Six hours at most,** checked by the website and by the backend. The last 15 minutes show a notice with the time.
- **Signing out** deletes the browser key first and tells the other tabs, so it also works offline: the cookies are worthless at once.
- **Files that open in their own tab** (verification documents) carry the signature in the address, good for one minute and one visit. Pictures are fetched by a signed request, because an `<img>` address cannot be signed.
- **What remains.** Malware that controls the computer can act as the user while they are signed in, and a copy of the whole browser profile can include the key; the 6 hours limit both. A browser that restores its tabs within about a minute may still be signed in. Reloading right after an outage of 35 seconds or more, or a hidden tab that the browser unloaded to save memory, starts at the sign-in page.

### 2.3 Password Security (Physicians & Administrators)
- **Algorithm:** Argon2id (`argon2` crate in Rust).
- **Parameters:** Memory: 19 MiB (`19456` KiB), Iterations: 2, Parallelism: 1, OWASP's recommended minimum. Written in `services/backend/src/crypto.rs`. After a change there, each password gets a new hash at its next sign-in.
- **Enforcement:** Minimum 8 characters, uppercase, lowercase, numbers, and symbols (`domain/validation.rs`), and not a well-known word, a row or a repeated letter with only digits and symbols around it, such as `Password1!` (`domain/common_passwords.rs`). Checked when a password is set, never at sign-in. Plaintext passwords must never be logged or transmitted in unencrypted protocols.

### 2.4 Administrator MFA (historical: TOTP removed)
Administrator login previously required an enrolled authenticator TOTP as a
mandatory second factor on top of the emailed OTP below. This was removed:
no self-service enrollment endpoint for it was ever built (a credential
could only be provisioned by hand-inserting a `mfa_credentials` row), the
"lost device"/recovery-code paths described in an earlier version of this
section were never implemented, and the second factor duplicated protection
the OTP challenge/attempt-count/`ip_jail` stack already provides for every
role. Admin login now uses the same single-factor shape documented in
§2.3/§2.5 for Doctor and Patient: password, then an emailed OTP
(`AuthService::admin_login_step1`/`admin_verify_otp`, identical in shape to
`doctor_login_step1`/`doctor_verify_otp_with_device`). The `mfa_credentials`
table and `mfa_method_enum` type were dropped
(`20261202000002_remove_admin_totp`). Step-up re-authentication for
sensitive Admin actions (disbursement initiation, etc.) remains unimplemented
and unverified, same as before this change — it was never actually wired to
the TOTP step this section used to describe.

---

## 3. Attribute-Based Access Control (ABAC) Matrix

Authorization relies on Attribute-Based Access Control (ABAC). Beyond standard roles, endpoints verify ownership, the active doctor-patient relationship, and the appointment context. Note: All admin roles (PLATFORM_ADMIN, CLINICAL_ADMIN, FINANCE_ADMIN, SUPPORT, COMPLIANCE, SECURITY_ADMIN) are defined in both AUTH_SECURITY and DATABASE_SCHEMA. The legacy generic ADMIN role has been removed to prevent overly broad permission grants.

| Resource / Endpoint | `PATIENT` | `DOCTOR` | Admins (`PLATFORM_ADMIN`, `CLINICAL_ADMIN`, `FINANCE_ADMIN`, `SUPPORT`, `COMPLIANCE`, `SECURITY_ADMIN`) |
|---|---|---|---|
| View Doctor Directory | READ | READ | READ (All Admin Roles) |
| Book Appointment Slot | WRITE (Own) | DENIED | WRITE (`SUPPORT`, `PLATFORM_ADMIN`) |
| Upload Intake Prescriptions | WRITE (Own context) | READ (Assigned context) | READ (`COMPLIANCE`, `CLINICAL_ADMIN`) |
| Upload Doctor Prescription Photo | DENIED | WRITE (Assigned context) | READ (`COMPLIANCE`, `CLINICAL_ADMIN`) |
| Inspect Doctor Wallet | DENIED | READ (Own) | READ (`FINANCE_ADMIN`), DISBURSE (`FINANCE_ADMIN`) |
| View Physician Dossier | DENIED | DENIED | READ (`COMPLIANCE`, `PLATFORM_ADMIN`) |
| Submit Clinical Grievance | WRITE (Own) | DENIED | READ (`SUPPORT`, `CLINICAL_ADMIN`) |
| Adjudicate Payment Refund | DENIED | DENIED | WRITE (`FINANCE_ADMIN`, `PLATFORM_ADMIN`) |
| Issue Internal Platform Compliance Warning | DENIED | DENIED | WRITE (`CLINICAL_ADMIN`, `COMPLIANCE`) |
| Subsystem Log Diagnostics | DENIED | DENIED | READ (`SECURITY_ADMIN`, `PLATFORM_ADMIN`) |
| Read Current Legal/Professional Documents | PUBLIC (no auth) | PUBLIC (no auth) | PUBLIC (no auth) |
| View Own Legal Acceptance History | DENIED | READ (Own) | DENIED |
| View Legal Acceptance Evidence (any user) | DENIED | DENIED | READ (`COMPLIANCE`, `PLATFORM_ADMIN`, `CLINICAL_ADMIN`) |

*(Note: The 'Subsystem Failure Simulator' is strictly for dev/staging environments and must be stripped from production builds).*

Doctor registration (`POST /api/v1/auth/doctor/register`) additionally requires
a server-independently-validated `accepted_documents` array covering every
CURRENTLY required legal/professional document — see
[ADR-011](ADR/ADR-011-legal-consent-ledger.md) and
[API_SPEC.md](API_SPEC.md#legal--professional-agreements-consent-gate-2026-10-27).
`legal_acceptances` is append-only: no role is ever granted `UPDATE` or
`DELETE` on it.

---

## 4. Protected Health Information (PHI) Safeguards

1. **Zero Client Secrets**: The Flutter mobile codebase must never contain embedded API secrets, private encryption keys, or administrative tokens.
2. **Secure Client Storage**:
   - iOS: Apple Keychain via `flutter_secure_storage`.
   - Android: Android Keystore with Hardware-Backed Security (`EncryptedSharedPreferences`).
3. **PHI Caching Rule**:
   - Medical images (like prescriptions or lab reports) must **NOT** be cached by generic disk caching libraries (e.g., `cached_network_image`).
   - Use encrypted, lifecycle-controlled storage with immediate session cleanup upon logout or expiration.
4. **Transport Layer Security**:
   - TLS 1.3 is preferred; the supported Android/iOS matrix is validated before production rollout, with HSTS (`Strict-Transport-Security`) enabled.
   - Flutter release builds use certificate pinning with a primary and backup SPKI pin. Rotation requires overlap, an emergency certificate-rotation path, and a remotely deliverable app/config update strategy so a legitimate renewal cannot brick installed clients.
- **Certificate Pinning Rotation Strategy:**
  - Pin against SPKI (Subject Public Key Info) hashes, not leaf certificates.
  - Always include a primary pin and at least one backup pin from a different CA.
  - Maintain a 30-day overlap period during certificate rotation.
  - Emergency certificate rotation: The app should include a remote configuration
    endpoint that can update pins without requiring an app store release.
  - The production pin configuration must be validated against every supported
    Android (API 26+) and iOS (14+) version before deployment.

---

## 5. Safe Logging & Telemetry

1. **Safe Logging Rule**:
   - Never dump entire request or response objects into logs.
   - Absolutely no logging of JWTs, Authorization headers, raw refresh tokens, prescription content, uploaded filenames, or PHI elements (e.g., patient name, chief complaint, diagnosis).
   - Use an allow-list approach in the Rust tracing layer (`tracing` crate) with custom formatters to scrub sensitive fields.
2. **Push Notifications**:
   - Push notification payloads must **NEVER** contain diagnoses, prescriptions, patient complaints, or any other PHI.
   - Always use generic messages (e.g., "You have a new message from your doctor" or "Your consultation is ready to begin").

---

## 6. Agora RTC Security

Video consultation channels must be strictly secured to prevent unauthorized access or interception:
- **App Certificate:** The Agora App Certificate must reside on the backend server ONLY and never be shipped in the client.
- **Short-lived Tokens:** RTC tokens are generated on demand and are short-lived, explicitly tied to the duration of the consultation.
- **Channel Authorization:** Channel access is authorized at the backend level; users can only acquire tokens for channels bound to their specific appointments.
- **Unpredictable Identifiers:** Channel names must be unpredictable (e.g., randomized UUIDs, not sequential IDs or easily guessable phone numbers).
- **UID Binding:** Tokens must be explicitly bound to the user's UID to prevent token sharing.
- **Recording Off by Default:** Cloud recording is disabled by default to minimize PHI footprint.
- **Vendor Compliance:** A valid DPA (Data Processing Agreement) and HIPAA/GDPR compliance contract with Agora must be maintained.

---

## 7. Anti-Injection Defense-in-Depth Architecture

HelloDoctor implements defense-in-depth controls to minimize injection risks across all system layers:

### 7.1 SQL Injection Elimination
- **Compile-Time Verification:** All SQL queries in Rust Axum services must be authored using `sqlx::query!` or `sqlx::query_as!`. String concatenation or runtime string formatting (`format!`) for SQL construction is strictly rejected by CI lint rules (`clippy::disallowed_methods`).
- **Parameterized Binding:** All parameters are bound as typed variables (`$1`, `$2`) with strict Rust types (`Uuid`, `BigDecimal`, `chrono::DateTime`, domain Enums).
- **PostgreSQL Cast Enforcement:** Database inputs are cast at query boundaries, ensuring malformed literals trigger database parse rejections rather than execution.

### 7.2 Cross-Site Scripting (XSS) Prevention
- **Mobile Layer:** Flutter's native rendering avoids DOM-based XSS in standard native screens; however, WebViews, deep links, external content rendering, and any embedded HTML still require explicit validation and sandboxing.
- **Admin Web Shell (Next.js):**
  - Strict Content Security Policy (CSP): `default-src 'self'; script-src 'self'; object-src 'none'; style-src 'self' 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none';`.
  - Zero `dangerouslySetInnerHTML` usage.
  - Automated input sanitization on all clinical notes and free-text inputs.

### 7.3 Command & Process Injection
- **No Subprocess Execution:** Invocation of shell binaries (`std::process::Command`, `sh`, `bash`) is forbidden in the backend. All integrations (malware scans, image re-encoding, PDF parsing) use memory-safe, pure-Rust or native C-FFI libraries directly in process memory.

### 7.4 Server-Side Request Forgery (SSRF)
- **Zero Arbitrary URL Fetching:** The backend never downloads or fetches arbitrary URLs supplied by patients or doctors.
- **Webhook Hardening:** Payment callbacks (`/api/v1/webhooks/payment/{provider}`) validate origin against static IP CIDR allowlists and verify HMAC-SHA256 request signatures before processing payloads.

### 7.5 Path Traversal & Object Injection
- **Opaque Storage Keys:** User-provided filenames are completely discarded. Object storage keys are generated server-side using UUIDv7 timestamps:
  ```rust
  let object_key = format!("rx/{}/{}.jpg", appointment_id, Uuid::now_v7());
  ```
- **Storage Isolation:** Files are written to isolated S3/MinIO buckets without local filesystem exposure.

---

## 8. API Key & Credential Protection Architecture

1. **Zero Client Secrets:** The Flutter client codebase and Web admin build bundle zero API secrets. No AWS S3 secret keys, Agora App Certificates, SMS gateway tokens, or payment gateway API secrets exist on client devices.
2. **Backend Secrets Management:**
   - Secrets are loaded at runtime from environment variables injected by secure secret managers (e.g., AWS Secrets Manager, HashiCorp Vault, or Doppler).
   - In-memory secrets (JWT signing keys, database passwords) use the `secrecy` crate with `SecretString` to ensure zeroization upon drop and prevention of accidental logging.
3. **Key Rotation & Asymmetric Signatures:**
   - Access tokens use asymmetric **Ed25519** signing: private keys exist only on the authentication service; public keys are distributed for stateless verification with `kid` (Key ID) header rotation.

---

## 9. Multi-Tier Rate Limiting & Form Abuse Defense

To prevent brute force, denial of wallet attacks, and resource exhaustion, HelloDoctor deploys a multi-tier sliding-window token bucket algorithm powered by Redis and Axum Tower middleware:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                            RATE LIMITING MATRIX                             │
├─────────────────────────┬──────────────────────────────┬────────────────────┤
│ Scope / Route           │ Limit & Window               │ Action on Breach   │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Global IP Rate Limit    │ 120 requests / minute / IP   │ 429 Too Many Req   │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Patient OTP Request     │ 3 requests / 10 min / phone  │ 429 (Cooldown 60s) │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Patient Sign-up         │ 20 sign-ups / 15 min / IP    │ 429 Too Many Req   │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Sign-up Email Codes     │ 15 / min of the 30 / min     │ 429; sign-in kept  │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Password Sign-in        │ 5 wrong / 15 min / account   │ 429 ACCOUNT_LOCKED │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Appointment Booking     │ 10 bookings / hour / user    │ 429 Slot Throttled │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ File Upload Intake      │ 10 files / 10 min / user     │ 429 Upload Blocked │
├─────────────────────────┼──────────────────────────────┼────────────────────┤
│ Grievance Submission    │ 3 grievances / day / user    │ 429 Report Limit   │
└─────────────────────────┴──────────────────────────────┴────────────────────┘
```

- **Without Redis** (`services/backend/src/short_memory.rs`, product owner, 2026-12-29): every limit, account lock, network flag, one-time ticket and nonce is kept in Redis and in the backend process at the same time. When Redis does not answer, the process decides, so nothing stops and no counter starts again from zero. After an outage the stricter of the two answers counts, because Redis knows nothing of what happened meanwhile.
  - A backend that restarts while Redis is away has lost that memory. For 30 minutes, the longest a network stays flagged, it refuses sign-in, sign-up, emailed codes and password confirmations with `503 RATE_LIMIT_SERVICE_UNAVAILABLE`. People who are signed in go on. The watchdog therefore restarts nothing while Redis is missing or sick.
  - The process keeps at most 100,000 entries (about 30 MB). When there is no room it refuses rather than forgets.
  - One backend process serves everyone. A second one would see only its own part: do not run two without changing this.
- **Idempotency Header Defense:**
  - All mutating financial, booking, and upload endpoints enforce `Idempotency-Key: <UUID>`.
  - Duplicate requests within the key window return the cached response without re-triggering business logic, preventing double-form submission or network retry storms.

---

## 10. Call / Video & SMS / Text Abuse Mitigation

### 10.1 SMS / Telco Cost Bleed Protection
1. **Per-Phone Cooldown:** Minimum 60-second enforced wait before an OTP resend can be dispatched to the same phone number.
2. **Daily Phone Cap:** Maximum 10 OTP dispatches per phone number in any 24-hour sliding window.
3. **Global Telco Velocity Breaker:** If outbound SMS volume exceeds 5x baseline within 5 minutes, an automated circuit breaker activates, switching secondary attempts to CAPTCHA/Turnstile verification and notifying the on-call engineer.

### 10.2 Agora Video Room & Token Abuse
1. **Appointment Validation:** Tokens are minted strictly if appointment status is `CONFIRMED` or `IN_CONSULTATION`.
2. **Temporal Window Gate:** Mints are accepted only within the scheduled consultation window:
   $$\text{Slot Start} - 10\text{ min} \le \text{Current Time} \le \text{Slot End} + 15\text{ min}$$
3. **Role & UID Lockdown:** The token binds `uid` and `agora_channel_name`. A patient cannot masquerade as a doctor, and third parties cannot join unauthorized rooms.
4. **Active Call Enforcer:** An Agora Webhook listener monitors session duration. If a room remains open past 30 minutes, the server dispatches a channel kick command via Agora REST API.

---

## 11. Upload Security & Malware Quarantine Pipeline

Every uploaded file (patient intake photo, doctor handwritten prescription photo, lab PDF) must traverse an end-to-end security pipeline:

```mermaid
flowchart TD
    A[Incoming Multipart Stream] --> B{Size <= 10MB?}
    B -- No --> C[Abort 413 Payload Too Large]
    B -- Yes --> D[Inspect Magic Bytes Header]
    D --> E{Valid JPEG / PNG / PDF?}
    E -- No --> F[Reject 422 Invalid File Type]
    E -- Yes --> G[Stream to Temporary Quarantine Bucket]
    G --> H[Async ClamAV / Malware Scanner]
    H --> I{Malware Detected?}
    I -- Yes --> J[Purge File + Log CRITICAL Security Alert]
    I -- No --> K{File Type}
    K -- Image --> L[Rust 'image' crate: Strip EXIF, Re-encode JPEG/PNG]
    K -- PDF --> M[Sanitize PDF: Strip Embedded JS, Actions & Macros]
    L & M --> N[Compute SHA-256 content_hash]
    N --> O[Write to Final Encrypted S3 Bucket with UUID Key]
    O --> P[Insert Metadata in DB + Return Opaque document_id]
```

- **Forbidden Formats:** SVGs, HTML files, `.exe`, `.sh`, `.php`, `.bat`, `.zip`, `.js` disguised as images are unconditionally rejected at the magic-byte inspection layer.
- **Zero Direct URLs:** The database only stores `object_bucket` and `object_key`. Clients never receive static URLs. Download access requires an authenticated call to `/api/v1/appointments/{id}/documents/{doc_id}`, which validates ABAC permissions and returns a pre-signed URL expiring in 300 seconds.

---

## 12. PostgreSQL Row-Level Security (RLS) Implementation

To ensure defense-in-depth even if an application-level query omits an ownership filter, PostgreSQL Row-Level Security is enabled and enforced:

1. **Transactional Session Context:**
   Every Axum database transaction begins by binding local session variables:
   ```sql
   SET LOCAL app.current_user_id = '$USER_UUID';
   SET LOCAL app.current_role = '$USER_ROLE';
   ```
   Because `SET LOCAL` is scoped strictly to the current transaction, connection reuse in `sqlx::PgPool` cannot leak credentials to subsequent requests.
2. **Forced Security:**
   All PHI tables execute `ALTER TABLE <table> FORCE ROW LEVEL SECURITY;`, ensuring table owners and administrative database roles are also bound by RLS rules.
3. **Service-write separation:**
   The schema defines separate, non-login capability roles for API reads/ordinary inserts, payment state transitions, timed system transitions, and finance/disbursements. They have no `BYPASSRLS`; application workers use the narrowest role and transaction-local identity context required for the operation. The ordinary API role cannot update payment, appointment, wallet, grievance, or chat lifecycle state.
4. **Defense-in-Depth Principle:**
   Application ABAC is authoritative; database RLS ensures that any accidental query flaw or compromised route handler physically cannot select, update, or delete rows outside the caller's tenancy.

## PUBLIC INTERNET EXPOSURE REQUIREMENTS

Development must not be internet-exposed. Production requires HTTPS termination, explicit safe environment configuration, no development OTP/seed fixtures, protected metrics, blocked simulation endpoints, fail-closed rate limiting and immediate session invalidation. The implemented application guards and exact proxy/client configuration are documented in [Public exposure hardening](PUBLIC_EXPOSURE_HARDENING.md). External TLS infrastructure is required and was not installed. Sensitive Admin step-up authentication remains open; these checks do not declare general production readiness.
