# Phase 7 — REST & WebSocket API Specification

> **Document Version:** 1.0.0  
> **Backend Framework:** Rust `axum` 0.7+  
> **Serialization Engine:** `serde_json`  
> **Target Audience:** Claude Code Autonomous Implementation Agent

---

## 1. Global API Standards

### 1.1 Base URL & Content Negotiation
- **Base Route:** `/api/v1`
- **Request Headers:**
  - `Content-Type: application/json` (or `multipart/form-data` for file uploads)
  - `Authorization: Bearer <JWT_ACCESS_TOKEN>` (for authenticated routes)
  - `X-Request-Id: <UUIDv4>` (Traceability header auto-injected by proxy or client)
  - `Idempotency-Key: <UUIDv4>` (Required for financial mutations, booking mutations, AND file upload mutations.)
    Also honoured by `POST /grievances`, `/patients/me/profiles`, `/patients/me/qna/questions` and `/peer-requests`: the same key and body within 24 hours returns the row the first request created (`201`), never a second one; the same key with another body is `409`. Send the same key again when no clear answer arrived.

### 1.2 Authorization & ABAC Note
All authenticated endpoints employ Attribute-Based Access Control (ABAC) in addition to Role-Based Access Control (RBAC). Beyond checking the user's role, the system verifies:
- Ownership of the resource (e.g., patient accessing their own records)
- Active doctor-patient relationship
- Context of an ongoing or completed appointment

### 1.3 Standard Success Response Envelope
```json
{
  "success": true,
  "data": {},
  "meta": {
    "timestamp": "2026-10-01T05:30:00Z",
    "request_id": "c1f7b8a2-..."
  }
}
```

### 1.4 Standard Error Response Envelope
```json
{
  "success": false,
  "error": {
    "code": "VALIDATION_FAILED",
    "message": "Invalid consultation slot or overlapping schedule.",
    "details": [
      { "field": "slot_id", "issue": "Slot is already booked." }
    ]
  },
  "meta": {
    "timestamp": "2026-10-01T05:30:00Z",
    "request_id": "c1f7b8a2-..."
  }
}
```

---

## 2. Authentication & Profile Endpoints

### `POST /api/v1/auth/register-otp`
- **Purpose:** Initiates registration by sending an SMS verification OTP for patients.
- **Auth:** Public.
- **Request Body:**
  ```json
  { "phone_number": "+254700000002", "role": "PATIENT" }
  ```
- **Response:** `200 OK`
  ```json
  { "success": true, "data": { "session_token": "otp_sess_94812", "expires_in": 120 } }
  ```

### `POST /api/v1/auth/verify-otp-and-login`
- **Purpose:** Verifies OTP and returns JWT access and opaque refresh tokens.
- **Auth:** Public.
- **Request Body:**
  ```json
  { "session_token": "otp_sess_94812", "otp_code": "584920" }
  ```
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "access_token": "eyJhbGciOi...",
      "refresh_token": "a8f4c2e1b9d7...",
      "user": {
        "id": "u-9481",
        "phone_number": "+254700000002",
        "role": "PATIENT",
        "preferred_language": "en"
      }
    }
  }
  ```

### `POST /api/v1/auth/doctor/login`
- **Purpose:** Initiates doctor login. Registered email address + password. Professional registration is reviewed separately. (Step 1 of MFA).
- **Auth:** Public.
- **Request Body:**
  ```json
  { "email": "synthetic.doctor@example.test", "password": "SecurePassword123!" }
  ```
- **Response:** `200 OK`
  ```json
  { "success": true, "data": { "session_token": "mfa_sess_123", "requires_otp": true } }
  ```

### `POST /api/v1/auth/doctor/verify-otp`
- **Purpose:** Verifies the second factor OTP for doctor login (Step 2 of MFA).
- **Auth:** Public.
- **Request Body:**
  ```json
  { "session_token": "mfa_sess_123", "otp_code": "837194" }
  ```
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "access_token": "eyJhbGciOi...",
      "refresh_token": "a8f4c2e1b9d7...",
      "user": { "id": "doc-sabrina", "role": "DOCTOR" }
    }
  }
  ```

### `POST /api/v1/auth/admin/login`
- **Purpose:** Initiates admin login. Email + password (Step 1 of MFA). Identical
  two-step shape to doctor login above — Admin's mandatory TOTP second factor was
  removed (`20261202000002_remove_admin_totp`; see `AUTH_SECURITY.md` §2.4).
- **Auth:** Public.
- **Request Body:**
  ```json
  { "email": "admin@helodoc.com", "password": "SecurePassword123!" }
  ```
- **Response:** `200 OK`
  ```json
  { "success": true, "data": { "session_token": "mfa_sess_456", "requires_otp": true } }
  ```

### `POST /api/v1/auth/admin/verify-otp`
- **Purpose:** Verifies the emailed OTP for admin login (Step 2 of MFA; no second
  "totp_code" field — TOTP was removed).
- **Auth:** Public.
- **Request Body:**
  ```json
  { "session_token": "mfa_sess_456", "otp_code": "913627" }
  ```
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "access_token": "eyJhbGciOi...",
      "refresh_token": "a8f4c2e1b9d7...",
      "user": { "id": "adm-1", "role": "ADMIN" }
    }
  }
  ```

### `POST /api/v1/auth/refresh`
- **Purpose:** Exchanges a valid opaque refresh token for a new access/refresh token pair. Employs token rotation and reuse detection.
- **How long a session lasts:** set at the sign-in and never moved by a refresh: 6 hours for an Admin and for a doctor who signs in with `X-Client-Type: DOCTOR_WEB`, 7 days for the phone apps. After that both tokens answer `401`.
- **After a lost answer (2026-12-28):** a phone may repeat the call with the same refresh token, signed with its device key. It gets new tokens as long as the ones it missed were never used.
- **Auth:** Public.
- **Request Body:**
  ```json
  { "refresh_token": "a8f4c2e1b9d7..." }
  ```
- **Response:** `200 OK`

### `POST /api/v1/auth/logout`
- **Purpose:** Revokes the current session's refresh token.
- **Auth:** Authenticated.
- **Request Body:**
  ```json
  { "refresh_token": "a8f4c2e1b9d7..." }
  ```
- **Response:** `200 OK`

### `POST /api/v1/auth/logout-all`
- **Purpose:** Revokes all active sessions for the user.
- **Auth:** Authenticated.
- **Response:** `200 OK`

---

## 3. Doctor Catalog & Discovery Endpoints

### `GET /api/v1/doctors`
- **Purpose:** Filtered directory of Medical license-verified specialist doctors.
- **Auth:** Public / Optional Patient Token.
- **Query Parameters:**
  - `modality`: `all` | `video` | `chat` (Default: `all`)
  - `specialty`: String (e.g., `Internal Medicine`, `Cardiology`)
  - `search`: String (Doctor name or hospital; at most 80 characters, like `specialty`; `%` and `_` stand for themselves)
  - `page`: Integer (Default: 1)
  - `limit`: Integer (Default: 20)
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": [
      {
        "id": "doc-sabrina",
        "name": "Dr. Synthetic Doctor One",
        "license_number": "SYNTH-KE-0001",
        "specialty": "Internal Medicine",
        "experience_years": 12,
        "current_hospital": "Synthetic Nairobi Clinic",
        "qualifications": ["MBBS", "FCPS", "MD"],
        "fee_video": 800.00,
        "fee_chat": 500.00,
        "is_on_duty": true
      }
    ],
    "meta": { "total_count": 48, "page": 1, "limit": 20 }
  }
  ```

---

## 4. Slot Scheduling, Booking & Multi-Rx Upload

### `GET /api/v1/doctors/{id}/slots`
- **Purpose:** Retrieves available 15-minute consultation slots for a specific date.
- **Query Parameters:** `date` (YYYY-MM-DD, e.g., `2026-10-01`).
- **Response:** `200 OK`

### `POST /api/v1/doctors/{id}/slots/{slot_id}/hold`
- **Purpose:** Keeps an open slot for the patient for up to 2 minutes while they confirm. Other patients do not see it in the list meanwhile, and booking it answers them `409`. It opens again by itself. A patient holds one slot at a time; asking again for the same slot does not lengthen the hold. Booking works without a hold.
- **Auth:** `PATIENT`.
- **Response:** `200 OK` with `{"status": "HELD" | "BUSY" | "TAKEN", "seconds_left": 118}`. `BUSY`: another patient is confirming it. `TAKEN`: no longer open.
- `DELETE` on the same path ends the caller's own hold at once.

### `POST /api/v1/appointments/book`
- **Purpose:** Atomically reserves a slot and initiates payment authorization. The slot transitions to `LOCKED_IN_PAYMENT`.
- **Auth:** `PATIENT`.
- **Headers:** `Idempotency-Key: <UUID>`
- **Request Body:**
  ```json
  {
    "doctor_id": "doc-sabrina",
    "slot_id": "slot-01",
    "modality": "VIDEO",
    "gateway": "BKASH",
    "chief_complaint": "High fever, joint pain, suspected dengue"
  }
  ```
- **Response:** `201 Created`
  ```json
  {
    "success": true,
    "data": {
      "appointment_id": "apt-94812",
      "appointment_number": "APT-20261001-9481",
      "status": "PENDING_PAYMENT",
      "payment_session_id": "7baf3072-96bd-4fae-a735-e8d2c1f94b3a",
      "payment_redirect_url": "https://gateway.bkash.com/pay/provider-session-token",
      "amount": 800.00
    }
  }
  ```

### `POST /api/v1/webhooks/payment/{provider}`
- **Purpose:** Webhook endpoint for payment providers (e.g., BKASH) to confirm payment status. Transitions appointment from `PENDING_PAYMENT` to `CONFIRMED`.
- **Auth:** Provider-specific Signature / HMAC Verification.
- **Response:** `200 OK` (Provider specific acknowledgment).

### `POST /api/v1/appointments/{id}/prescriptions`
- **Purpose:** Uploads 1 to 5 physical prescription or lab report images for pre-consultation intake.
- **Auth:** `PATIENT`.
- **Headers:** `Idempotency-Key: <UUID>` (Required to prevent duplicate uploads on mobile network retries.)
- **Content-Type:** `multipart/form-data`
- **Form Fields:**
  - `files[]`: Up to 5 binary image or PDF attachments (max 10 MB per file).
- **Validation:** If current uploaded count + new files > 5, returns `422 Unprocessable Entity` with code `MAX_PRESCRIPTION_IMAGES_EXCEEDED`.
- **Response:** `201 Created`
  ```json
  {
    "success": true,
    "data": {
      "appointment_id": "apt-94812",
      "uploaded_count": 3,
      "documents": [
        { "id": "doc-01", "page_number": 1, "mime_type": "image/jpeg", "size_bytes": 1245000 },
        { "id": "doc-02", "page_number": 2, "mime_type": "image/jpeg", "size_bytes": 1450000 },
        { "id": "doc-03", "page_number": 3, "mime_type": "image/jpeg", "size_bytes": 980000 }
      ]
    }
  }
  ```

- **Several large pictures at once (2026-12-28):** a small file can need much memory while it is opened. All upload routes share one budget of 256 MiB (`services::image_memory`), reserved from the size in the picture's header before it is opened. A picture that does not fit yet waits up to 10 seconds, then `429`; one that could never fit gets `413`. The size limits of each route stay.
- **Slow connections (2026-12-28):** every photo or document upload has 75 seconds to arrive. `408 UPLOAD_TOO_SLOW` and `400 UPLOAD_INTERRUPTED` mean the server never had all of it and did nothing.

### `GET /api/v1/appointments/{id}/conversation`
- **Purpose:** The consultation chat of this appointment and when it can be used.
- **Auth:** `PATIENT` or `DOCTOR` of the appointment.
- **Times (2026-12-28):** `starts_at`, `expires_at` and `server_time` (the server's clock now). Clients count from `server_time`, never from the phone's own clock. `is_locked` is `true` once the chat is closed or its time is over.

### `GET /api/v1/appointments/{id}/documents/{document_id}`
- **Purpose:** Returns a short-lived pre-signed download URL for a specific document, enforcing ABAC authorization checks.
- **Auth:** `PATIENT` or `DOCTOR`.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "document_id": "doc-01",
      "download_url": "https://storage.helodoc.com/pre-signed/doc-01?expires=...",
      "expires_in": 300
    }
  }
  ```

---

## 5. Telehealth Video (Agora RTC) & Telemetry Capture

### `POST /api/v1/consultations/{appointment_id}/rtc-token`
- **Purpose:** Mints an authorized, short-lived Agora Dynamic RTC Token for entering a video consultation room. Note: Channel names are server-generated UUIDs. They must NOT be derived from appointment IDs, phone numbers, doctor IDs, or patient IDs.
- **Auth:** `PATIENT` or `DOCTOR` (Caller must be participant in the appointment).
- **Request Body:** Empty.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "channel_name": "rtc_7baf3072_96bd_4fae_a735_e8d2c1f94b3a",
      "token": "007eJxTYGCoM2y+5tW2Z1n380vP4...",
      "uid": 94812,
      "app_id": "a1b2c3d4e5f6...",
      "expires_in": 3600
    }
  }
  ```

### `POST /api/v1/consultations/{appointment_id}/telemetry`
- **Purpose:** Submits auto-captured technical telemetry upon consultation termination (derived from Agora's `onRtcStats`). Telemetry is cross-validated server-side with Agora webhooks/callbacks to ensure integrity.
- **Auth:** System / Doctor Client / Patient Client.
- **Request Body:**
  ```json
  {
    "call_duration_seconds": 15,
    "connection_state": "COMPLETED",
    "packet_loss_percent": 0.0,
    "round_trip_time_ms": 48,
    "premature_end": true,
    "prescription_issued": false
  }
  ```
- **Response:** `200 OK`
  ```json
  { "success": true, "data": { "telemetry_id": "telem-94812", "recorded": true } }
  ```

### `POST /api/v1/consultations/{appointment_id}/prescription`
- **Purpose:** Uploads a photo of the handwritten prescription after consultation.
- **Auth:** `DOCTOR` (must be the assigned doctor for this appointment).
- **Headers:** `Idempotency-Key: <UUID>` (Required to prevent duplicate uploads on mobile network retries.)
- **Content-Type:** `multipart/form-data`
- **Form Fields:**
  - `rx_image`: Single photo of handwritten prescription (JPEG/PNG, max 10MB)
  - `doctor_notes`: Optional text notes (max 500 chars)
- **Response:** `201 Created`
  ```json
  { "success": true, "data": { "rx_id": "rx-101", "document_id": "doc-505" } }
  ```

### `POST /api/v1/consultations/{appointment_id}/complete-no-rx`
- **Purpose:** Completes a consultation without a prescription.
- **Auth:** `DOCTOR`
- **Request Body:**
  ```json
  { "reason": "Follow-up consultation — lifestyle advice provided" }
  ```
- **Response:** `200 OK`
  ```json
  { "success": true, "data": { "status": "COMPLETED_NO_RX" } }
  ```

---

## 6. Doctor Wallet & Transparent 20% Fee Debarment

### `GET /api/v1/doctor/wallet/summary`
- **Purpose:** Retrieves doctor's earnings strictly formatted with 20% fee debarment. Doctor can only READ their earnings; monthly disbursement is handled by Finance Admin.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "doctor_name": "Dr. Synthetic Doctor One",
      "license_number": "SYNTH-KE-0001",
      "total_gross": 35562.50,
      "platform_charge_percent": 20.0,
      "withheld_fee": 7112.50,
      "final_net": 28450.00,
      "basis_note": "Total calculation is based including the platform charge 20%.",
      "recent_transactions": [
        {
          "consult_id": "CONS-9481",
          "patient_name": "Rafiq Ahmed",
          "service": "Video Consultation (10 min)",
          "gross": 800.00,
          "withheld_20_percent": 160.00,
          "net": 640.00,
          "trx_id": "BK-MER-7718290",
          "status": "Settled"
        }
      ]
    }
  }
  ```

### `POST /api/v1/admin/disbursements/initiate`
- **Purpose:** Initiates the monthly batch disbursement of funds to doctors.
- **Auth:** `FINANCE_ADMIN`
- **Request Body:**
  ```json
  { "period_start": "2026-09-01", "period_end": "2026-09-30" }
  ```
- **Response:** `201 Created`
  ```json
  {
    "success": true,
    "data": {
      "batch_id": "batch-1234",
      "total_doctors": 120,
      "total_amount": 450000.00
    }
  }
  ```

### `GET /api/v1/admin/disbursements/{batch_id}`
- **Purpose:** Retrieves batch details with per-doctor breakdown.
- **Auth:** `FINANCE_ADMIN`
- **Response:** `200 OK`

---

## 7. Clinical Grievance Redressal & Adjudication

### `POST /api/v1/grievances`
- **Purpose:** Lodges a formal clinical or technical dispute. Auto-binds session telemetry.
- **Auth:** `PATIENT`.
- **Request Body:**
  ```json
  {
    "consultation_id": "CONS-9481",
    "target": "DOCTOR",
    "category": "Rushed Consultation / Ended Abruptly",
    "claim_summary": "Doctor stayed only 2 minutes and abruptly disconnected call without prescribing medicine."
  }
  ```
- **Response:** `201 Created`
  ```json
  {
    "success": true,
    "data": {
      "grievance_id": "GRV-20261001-73",
      "status": "PENDING_REVIEW",
      "board_remedy": "Under Governance Review",
      "message": "Report submitted. Medical Administration is reviewing your claim."
    }
  }
  ```

### `POST /api/v1/admin/grievances/{id}/refund`
- **Purpose:** Admin Board disburses payment refund to patient MFS account.
- **Auth:** `FINANCE_ADMIN` or `PLATFORM_ADMIN`.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "grievance_id": "GRV-20261001-73",
      "status": "REFUNDED",
      "board_remedy": "Payment Refund Disbursed (৳800)",
      "refund_trx_id": "BK-REF-876862"
    }
  }
  ```

### `POST /api/v1/admin/grievances/{id}/warn`
- **Purpose:** Admin Board logs a formal internal compliance warning into doctor's dossier.
- **Auth:** `CLINICAL_ADMIN` or `PLATFORM_ADMIN`.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "grievance_id": "GRV-20261001-73",
      "status": "WARNED",
      "board_remedy": "Internal Platform Compliance Warning Logged",
      "doctor_license": "SYNTH-KE-0001"
    }
  }
  ```

### Grievance appeals (2026-11-14)
Recorded by an Admin on the patient's behalf (no Patient app endpoint). Migration `20261215000002_grievance_appeals` (reversible while no decision has been superseded). Writes run under the finance-worker role like adjudication; every step is audited (`GRIEVANCE_APPEAL_RECORDED`, `_UPHELD`, `_OVERTURNED`).

| Endpoint | Purpose |
|---|---|
| `GET /api/v1/admin/grievances/appeals` | Every appeal, newest first, with the grievance number, category, target, current grievance status and the appealed decision (`appealed_action` WARNING or DISMISS) |
| `POST /api/v1/admin/grievances/{id}/appeals` `{reason}` | Record an appeal (reason 8–2000 chars). Only a WARNED or DISMISSED grievance; refund decisions are not appealable. One open appeal per grievance (409 otherwise). `201` with `appeal_id` |
| `POST /api/v1/admin/grievance-appeals/{id}/decide` `{decision: "UPHOLD"\|"OVERTURN", note}` | UPHOLD keeps the decision. OVERTURN marks the decision superseded (kept as history; `grievance_adjudications.superseded_at`) and returns the grievance to `PENDING_REVIEW`, where it is decided again with the normal refund/warn/dismiss endpoints. A decided appeal returns 409 |

Admin only (`AdjudicateGrievance` / `ViewGrievanceQueue`). The admin grievance list shows the current (non-superseded) decision.

---

## 8. Admin Oversight & Dossier Endpoints

### Q&A answer audit (2026-11-14)
Migration `20261215000001_qna_answer_audit` (reversible). Admin only (`ReviewQnaAnswers`). The patient who asked is never returned.

| Endpoint | Purpose |
|---|---|
| `GET /api/v1/admin/qna/answers?status=UNREVIEWED\|APPROVED\|FLAGGED\|ALL&search=&limit=&offset=` | Answers with question text, `channel`, who answered (`doctor_*` or `peer_id`/`peer_name`), dates, `audit_status`, `last_review`; plus `total` and per-status `counts`. Search also covers the author's name |
| `GET /api/v1/admin/qna/answers/{id}/reviews` | Every review of an answer, newest first |
| `POST /api/v1/admin/qna/answers/{id}/reviews` `{decision: "APPROVED"\|"FLAGGED", note}` | Record a review (note required, ≤1000 chars). FLAGGED hides the answer from `GET /api/v1/patients/me/qna/questions` until it is APPROVED again. A trigger stops an Admin update from changing anything but the audit columns. Audited (`QNA_ANSWER_FLAGGED` / `_APPROVED`) |

### Admin team and invitations (2026-11-14)
Migration `20261216000001_admin_invitations` (reversible). There is no Admin self-registration: an existing Admin invites by email. Only a SHA-256 hash of the 64-hex-character token is stored; the link (`EMAIL_ADMIN_WEB_URL` + `/invite?token=…`, production `https://admin.afyamkononi.app`) is **single use and valid for 5 minutes**. Table has RLS forced, column-level grants, and a trigger that keeps the identity columns immutable and blocks accepting an expired or revoked invitation. One open invitation per email.

| Endpoint | Purpose |
|---|---|
| `GET /api/v1/admin/team` | `admins` (id, email, phone, `level`, is_active, created_at, `invited_by` email, `invited_at`) and the latest 200 `invitations` with `level` and status `PENDING`/`ACCEPTED`/`REVOKED`/`EXPIRED` |
| `POST /api/v1/admin/team/invitations` `{email, level?, current_password}` | Invite as `FOUNDING` or `CONTENT` (without a choice: `CONTENT`; strict email charset; 409 if already an account or an open invitation). Sends the `ADMIN_INVITATION` email. Audited |
| `POST /api/v1/admin/team/invitations/{id}/resend` `{current_password}` | Replace the token, keep the level, restart the 5 minutes, resend. Audited |
| `POST /api/v1/admin/team/invitations/{id}/revoke` | Link stops working. Audited |
| `POST /api/v1/auth/admin/invitations/lookup` `{token}` (public) | Email the invitation is for, if still valid. IP rate-limited and jailed after repeated bad tokens |
| `POST /api/v1/auth/admin/invitations/accept` `{token, phone_number, password}` (public) | Creates the Admin account (Argon2id) and consumes the invitation in one transaction |

### Admin levels and switching accounts off (2026-12-28)
Migration `20261228000001_additive_admin_levels`. The level is on the account and is read with every request, so a change counts at once whatever the access token says; an Admin without one counts as Content.

- **Founding Admin** (`FOUNDING`): every Admin right. Only they invite Admins, choose the level, and switch accounts off.
- **Content Admin** (`CONTENT`): `GET /admin/overview` and `/admin/programme-results` (without the Peer Navigators' names and the referrals per peer), articles, categories, quizzes, facilities, and their own profile. Every other route answers 403, including those open to any signed-in person. `abac.rs` has the rule; `admin_access_sweep.rs` checks it on every route.

| Endpoint | Purpose |
|---|---|
| `GET /api/v1/admin/me` | Now also `level`, and since 2027-01-02 `full_name` and `title` (both null until written) |
| `PATCH /api/v1/admin/me/details` `{full_name, title}` | The signed-in Admin's own name (1-100 characters, a person's name without numbers; 422 `INVALID_NAME`) and job title: `TECHNOLOGY_MANAGER`, `IT_ADMIN` or null, for a Founding Admin only (403 otherwise). The title gives no right; the level alone does. Kept in `users.admin_name` and `users.admin_title` (migration `20270102000006_additive_admin_name_and_title`), also in `GET /admin/team`, and written on every PDF Admin Web makes. Audited as `ADMIN_DETAILS_CHANGED`; saving the same again writes nothing |
| `POST /api/v1/admin/accounts/{user_id}/deactivate` `{reason, current_password}` | Switch an Admin's or a Patient's account off: signed out everywhere at once, no sign-in, no push messages. Nothing is deleted. Answers `open_bookings_count`. 409 for your own account, for a Doctor (withdraw) or Peer Navigator (suspend), or if already off. Audited as `ACCOUNT_DEACTIVATED` |
| `POST /api/v1/admin/accounts/{user_id}/reactivate` `{reason, current_password}` | Switch it on again; they sign in anew. Audited as `ACCOUNT_REACTIVATED` |
| `GET /api/v1/admin/patients/{id}/dossier` | Now also `account_active` (null for a family member and for a deleted account, which have nothing to switch), `open_bookings_count` and `open_bookings` (of the account and its family, soonest first, with the Doctor's name; each can be cancelled while the account is off) |

Admin Web asks for `GET /admin/me` first. A Content Admin gets their own portal (`components/shell/ContentAdminPortal.tsx`): the number cards and the content pages, with their email and the time across the page, nothing shown while they are in another window, and no printing. No website can prevent a screenshot, and none of this keeps data closed; the server does.

**Password confirmation:** inviting and resending re-check the signed-in Admin's password (Argon2id), so a hijacked session alone cannot add Admins. A wrong password answers 403 (the session stays valid) and is audited as `ADMIN_REAUTH_FAILED`; after 5 wrong passwords in 15 minutes the check answers 429 (correct passwords never count). Revoking needs no password, since it only removes access.

**Privilege sweep:** `tests/cases/admin_access_sweep.rs` reads every `/admin/...` route from the router and requires patient, doctor, missing and garbage tokens to be refused; a signed token whose role claim does not match the account's stored role is refused and audited (`AUTH_ROLE_MISMATCH`); deactivated or deleted Admins and revoked sessions lose access at once.

Admin Web forwards the public routes through `/api/invite/{lookup,accept}` (Turnstile on accept); the token is removed from the address bar on load and only ever sent in POST bodies.

### Sign-up and password reset do not say who has an account (2026-12-28)
`POST /api/v1/auth/patient/register`, `/auth/doctor/register` and `/auth/peer/register` answer an email
address or phone number that already has an account exactly like a new one: same status, same fields.
No account is made, and the patient's code never matches. The address gets an email instead: it
already has an account, or the phone number does. Doctors and Peer Navigators hear it at most three
times a day. A licence number already in use stays 409, since the register of licences is public.
The first sign-in with an emailed code confirms the address of a Doctor or Peer Navigator. A sign-up
that nobody confirmed or approved within 7 days gives way when the same address or number signs up again.
`POST /api/v1/auth/password-reset/request` looks the account up and sends the code after it answered,
and `/verify-otp` has one refusal for a wrong, expired or used-up code and for an unknown address.

### Admin password reset (2026-11-14)
Admins use the same protected flow as patients and doctors (`POST /api/v1/auth/password-reset/request` → `/verify-otp` → `/complete`), gated by `PASSWORD_RESET_ENABLED`. The request answers identically whether or not the email has an account; the 6-digit code is single use; the reset authorization is single use and short lived; completing signs out every session. The same completion sent again within 10 minutes (same authorization, same password), after its answer got lost, is answered as done and changes nothing. Admin Web: `/forgot-password`, BFF routes `/api/password-reset/{request,verify,complete}` (Turnstile action `admin_password_reset` on request; input shape checked before forwarding).

### Activity log (2026-11-14)
`GET /api/v1/admin/activity?limit=&before=&area=&search=&actor_id=&mine=` (Admin, `ViewLogs`). Newest first from `audit_events`; `limit` 1–100 (default 50); `before` is the cursor (`next_before` in the response). `area` = `content`, `people`, `operations`, `campaigns`, `finance`, `security` or `team`. `search` matches the action name (letters, digits, spaces, `_`). `mine=true` limits to the caller. Each item: `id, at, actor_role, actor_email` (Admins only; patients and doctors by role), `is_you, action, resource_type, resource_id, result`. Before/after data, reasons, IP hashes and request ids are never returned. Admin sign-ins are recorded as `ADMIN_SIGNED_IN`. Admin Web shows it as **Admin Team → Activity Log**, refreshed every 10 s. The word is looked up among the names of the actions first, so a word that is nowhere does not read the whole log.

### Programme results (2027-01-02)

What every figure means, with numerator and denominator: `docs/admin-ui/PROGRAMME_INDICATORS.md`. The first two take `days` (1–365, default 30), `period=all`, or `from` and `to` (Kenyan days, both included), and `county` (`Kisumu` or `Nairobi`).

| Endpoint | Answer |
|---|---|
| `GET /api/v1/admin/programme-results` | The six results with the period before, the visits by outcome, age and sex without small groups, both counties, six months, and the five Peer Navigators with the most referrals plus one sum for all the others |
| `GET /api/v1/admin/programme-peers` | Referrals of every Peer Navigator: `q`, `works_in` (the navigator's county), `sort`, `limit`, `offset`, and the totals of everybody found |
| `GET /api/v1/admin/programme-months` | All months, for the downloaded report |

**Counted once, shown to all** (`shared_answers.rs`). These pages, `/admin/overview`, `/admin/command/telemetry`, `/admin/system-errors`, `/admin/grievances`, `/admin/doctors/pending-verification`, `/admin/peers/page` and the three directories below are read from the database once for all Admins: who asks while it is being counted waits for that same count, and the answer is kept for 60 seconds (results), 30 seconds (lists) or 15 seconds (right now). After an Admin's change to people, visits, complaints or incidents the lists and "right now" are read anew; the results keep their 60 seconds, and only an erasure clears them too. Rights are checked for every request before the answer is given. `counted_at` says when it was counted. Different periods are counted one after the other. A request that waited longer than the time limit gets `408` and may be sent again: the website shows that it is counting and does so.

`GET /api/v1/admin/peers/page?status=&q=&limit=&offset=`: applications, those waiting first: `{totals: {all, pending, approved, rejected, suspended, matching}, people: [...]}`.

### The Admin's directories, page by page

The server searches, filters, sorts and counts; the browser gets one page. All three take `q` (up to 320 characters; every word has to be somewhere in the person's texts, in any order, without regard to case, accents and signs), `limit` (1–5001, default 20) and `offset`. Anything unknown or out of range answers 422. `totals` counts everybody, only `matching` follows the search and the filters.

| Endpoint | Searches | Filters | Order | Answer |
|---|---|---|---|---|
| `GET /api/v1/admin/patient-directory` | Name, patient ID | `gender`, `age_from`, `age_to`, `activity` (`active`: a visit in the last 30 days, `inactive`, `none`) | Newest visit first, then name | `{totals: {patients, active, video, chat, genders, matching}, patients: [...]}` |
| `GET /api/v1/admin/doctor-directory` | Name, registration number, specialty, hospital | – | Name | `{totals: {doctors, matching}, doctors: [...]}` |
| `GET /api/v1/admin/peer-directory/page` | Name, county, organisation, email, phone | `status` | Newest session first, then name | `{totals: {peers, approved, sessions_completed, patients_supported, matching}, peers: [...]}` |

The rows are those of `GET /admin/patients`, `/admin/doctors` and `/admin/peer-directory`, which answer with everybody at once. The first and the last of these are only there for an Admin Web from before the pages.

A directory's PDF holds up to 5,000 people and is read in two requests, with the same search and filters:

1. `only=letters` answers `{letters: {"A": 13, "B": 5}}`: how many people are listed under each letter. Titles ("Dr", "Prof"), case and accents do not count; a name that starts with no letter from A to Z is counted with Z.
2. `only=people&limit=5001` answers the rows without `totals`. `names_from` and `names_to` (one capital letter each, both included) choose a part, `order=name` sorts from A to Z. A 5,001st row shows that one file is too small.

Before the file is made, `POST /api/v1/admin/audit/exports` takes `{directory, rows, names_from?, names_to?, current_password}`: it checks the Admin's password and writes the audit row. `GET /api/v1/admin/activity` shows it with the Admin's email, the time and `file: {rows, names?}`.

### `GET /api/v1/admin/doctors/{id}/dossier`
- **Purpose:** Comprehensive physician dossier including verified phone, residential address and date of birth.
- **Auth:** `PLATFORM_ADMIN` or `COMPLIANCE`.
- **Response:** `200 OK`
  ```json
  {
    "success": true,
    "data": {
      "id": "doc-anika",
      "name": "Dr. Synthetic Doctor Two",
      "license_number": "SYNTH-KE-0002",
      "phone": "+254700000101",
      "residence": "Synthetic Nairobi, Kenya",
      "email": "dr.anika.dmch@helodoc.com",
      "hospital": "Synthetic Nairobi Clinic",
      "lifetime_consultations": 342,
      "disciplinary_warnings": []
    }
  }
  ```


## Current Kenya professional-registration API (2026-10-08)

Manual HelloDoctor review of submitted KMPDC registration; not an external registry
or annual practice-licence integration. Existing `license_number` is the submitted
registration number. New public/Admin-created Doctors are PENDING, off duty,
`license_authority=KMPDC`, `license_country=KE`. Public registration rejects
unknown/privileged fields rather than accepting client verification state.

All routes require JWT authentication except public registration/login:

| Route | Allowed reviewers | Contract |
| --- | --- | --- |
| `GET /api/v1/admin/doctors/pending-verification` | ClinicalAdmin, PlatformAdmin | Only PENDING profiles; VERIFIED and REJECTED excluded |
| `POST /api/v1/admin/doctors/{doctor_id}/verify` | Same | Optional note; PENDING → VERIFIED |
| `POST /api/v1/admin/doctors/{doctor_id}/reject` | Same | Optional note; PENDING → REJECTED |
| `POST /api/v1/admin/doctors/{doctor_id}/revoke` | Same | Required `reason` (1–1000 characters, shown to the Doctor); VERIFIED → REVOKED |
| `POST /api/v1/admin/doctors/{doctor_id}/reinstate` | Same | Required `reason`; REVOKED → VERIFIED, off duty |

Revoke and reinstate (2026-12-27) need the Admin's password (step-up), notify the
Doctor each time and are audited as `DOCTOR_PROFESSIONAL_REVOKE` and
`DOCTOR_PROFESSIONAL_REINSTATE`. A withdrawal never changes booked consultations and
does not tell the patients: the answer and the dossier list the ones still ahead as
`open_bookings` (appointment, patient, type, status, start and end), so an Admin can
contact them.

### Cancelling a booking that cannot take place (2026-12-28)
`POST /api/v1/admin/appointments/{id}/cancel` `{reason}` (`ManageSlots`, reason of 8 to 300
characters). Only for a booking that has not started, when the Doctor is not verified any
more or an account is switched off or deleted; otherwise 409, since it can be moved
instead. The Patient is told in the app and by email (`CONSULTATION_CANCELLED`), reminders
stop, and the time is free again. The reason stays in the audit log.

### Cancelling a support session that cannot take place (2026-12-28)
`POST /api/v1/admin/peer-sessions/{request_id}/cancel` `{reason}` (`ManagePeerNavigators`, reason of
8 to 300 characters). Only for an accepted session that has not ended, when the Peer Navigator is
suspended, rejected or deleted or the Patient's account is switched off or deleted; otherwise 409.
The Patient is told in the app and by email, a Peer Navigator who can still sign in hears it in the
app, and the time is free again. Audited as `ADMIN_CANCELLED_PEER_SESSION`; the timeline names the
Admin as actor. Migrations `20261228000006` and `20261228000007`; the first also takes a deleted
Patient's first name and age range out of their old support requests.

### New names of checked people (2026-12-28)
Migration `20261228000004_additive_name_change_requests`. A verified Doctor or approved Peer
Navigator who saves a new name keeps the old one until an Admin has compared the new one
with the register; the rest of the profile is saved at once. Their own profile shows the new
name as `pending_name`. Before the first approval a name still changes directly. The
database refuses a direct change, too.

| Route | Contract |
| --- | --- |
| `GET /api/v1/admin/name-changes` | Those waiting, oldest first: `id, role, profile_id, old_name, new_name, created_at` |
| `POST /api/v1/admin/name-changes/{id}/decide` | `{decision: APPROVE or REJECT, note}`; step-up; a rejection needs the note, which the person reads |

Mutation response: `{ "success": true, "data": { "doctor_id": "...",
"professional_verification_status": "VERIFIED", "status": "VERIFIED",
"is_verified": true } }`. Rejection returns REJECTED and false. Concurrent/repeated
terminal review returns 409 for the loser. Audit, metadata and notification share
the status transaction. The own profile includes the explicit status, review note,
review timestamp and reviewer; public directory records omit internal review metadata.
The overview count is `pending_professional_verification`. No old-country route alias
remains. See [schema/backfill and client mappings](KENYA_PROFESSIONAL_VERIFICATION.md).

## Doctor Articles ? current direct-publication contract

[Doctor Articles](DOCTOR_ARTICLES.md) defines the implemented `DRAFT / PUBLISHED / ARCHIVED` lifecycle, structured fields, APIs, optimistic versions, forced ownership/publication RLS and migration `20261025000001`. Doctors publish directly; no Admin review state or queue exists. Professional verification remains its separate existing state machine. [Session hardening](PUBLIC_EXPOSURE_HARDENING.md) requires an active JWT `sid` family on protected reads/writes.

## Legal & Professional Agreements consent gate (2026-10-27)

`POST /api/v1/auth/doctor/register` now additionally requires a non-empty
`accepted_documents` array, each entry `{ "type": "<DOCUMENT_TYPE>", "version": "<string>" }`.
The server independently re-checks this against its own current-documents
registry — the client supplies only a type and version, never a hash — and
rejects (422) if any CURRENTLY required document is missing or any submitted
document is not the current version. Required types: `DOCTOR_TERMS`,
`PRIVACY_NOTICE`, `PROFESSIONAL_VERIFICATION_DECLARATION`,
`TELEMEDICINE_PRACTITIONER_POLICY`. Optional: `MARKETING_COMMUNICATIONS`.
Acceptance rows are written in the same transaction as the `users`/
`doctor_profiles`/`doctor_wallets` inserts, so the account and its
acknowledgements land atomically or not at all. See
[ADR-011](ADR/ADR-011-legal-consent-ledger.md).

| Route | Auth | Contract |
| --- | --- | --- |
| `GET /api/v1/legal/documents` | Public | Returns all current documents: `[{ "document_type", "version", "title", "body", "required" }]`. Backs the mobile Legal & Consent screen — body text is always fetched from here, never duplicated as static strings client-side. |
| `POST /api/v1/auth/patient/register` | Public | Patient registration step 1: `{email, phone_number, password}`. Creates a short-lived email OTP challenge; account creation waits for OTP and current consent. |
| `POST /api/v1/auth/patient/login` | Public | Patient login step 1: `{email, password}`. Verifies the password and sends a short-lived Azure email OTP challenge. |
| `POST /api/v1/auth/patient/verify-otp` | Public | Patient MFA step 2: `{challenge_token, otp_code, accepted_documents?}`. Registration requires the current Patient data-sharing consent; login does not. |
| `POST /api/v1/auth/verify-otp-and-login` | Public | For a new Patient, accepts `accepted_documents: [{"type":"PATIENT_DATA_SHARING_CONSENT","version":"1.0"}]`; the current server version is required and is recorded atomically with account/profile creation. |
| `GET /api/v1/patients/legal/acceptances` | Patient (own) | Returns the Patient's immutable consent-evidence history. |
| `GET /api/v1/doctor/legal/acceptances` | Doctor (own) | That Doctor's own immutable acceptance history. |
| `GET /api/v1/admin/legal/acceptances/{user_id}` | Compliance, PlatformAdmin, ClinicalAdmin | Evidence view of a specific user's acceptance history (`abac::Action::ViewLegalAcceptances`). |

No role is ever granted `UPDATE`/`DELETE` on `legal_acceptances` — a changed
document version produces a new row, never a mutation of an old one. Forcing
re-consent at next login when a document version is bumped, and a dedicated
marketing-consent revoke endpoint, are both out of scope for this pass (the
data model supports detecting staleness; no login-time gate/UI is built yet).


### Patient Q&A owner-read correction (2026-10-14)

`GET /api/v1/patients/me/qna/questions?include_own_open=true` additively includes the authenticated Patient's own and guardian-dependent OPEN questions alongside the public ANSWERED feed. Omitting the parameter preserves the answered-only result. Each row includes `status` (`OPEN`/`ANSWERED`) and `answering_doctor_verified`; OPEN answer/doctor fields are null. Author IDs remain inaccessible and are never serialized. POST returns the server-created OPEN DTO with HTTP 201. CHAT consultation availability continues to use the existing positive-fee directory contract and requires slot selection/payment.

### Lists of Peer Navigators and doctors in parts, and the patient's county (2027-01-02)

- `GET /api/v1/peers?limit=&offset=&search=` (Patient): `{peers, total, county}`, the patient's own county first. Without `limit`, for an app from before: a plain list of the first 200.
- `GET /api/v1/peer/referral-doctors?limit=&offset=&search=&specialty=` (Peer Navigator): `{doctors, total, specialties}`. Without `limit`: a plain list of the first 100.
- `county` (`Kisumu` or `Nairobi`) is part of a patient's sign-up and of `GET` and `PATCH /api/v1/patients/me`; it is null for an account from before until the patient answers. Peer Navigators choose the same two counties; who chose Siaya before keeps it until they change it.

### Open questions for Peer Navigators (2026-12-24)
Migration `20261224000002_peer_open_questions` (reversible while no Peer Navigator question exists). A question is sent to one of two channels and stays on it: `DOCTOR` (the default, and what every earlier question and app version uses) or `PEER`. Verified doctors answer only DOCTOR questions, approved Peer Navigators only PEER questions, one answer each. The database enforces it: an answer has exactly one author, whose kind must match the question's channel.

| Endpoint | Purpose |
|---|---|
| `POST /api/v1/patients/me/qna/questions` `{question_text, category?, profile_id?, channel?}` | Asks the chosen channel |
| `GET /api/v1/patients/me/qna/questions?channel=PEER` | That channel's feed. Rows add `channel` and `answering_peer` (null once the peer is no longer approved) |
| `GET /api/v1/peer/qna/questions?status=OPEN\|ANSWERED\|ALL&limit=&offset=` | Approved Peer Navigators only. `answering_peer` is set on the caller's own answers and null on another peer's. Never says who asked |
| `POST /api/v1/peer/qna/questions/{id}/answers` `{answer_text}` | Publishes the one answer (1-4000 characters). 409 when it is already answered or not a PEER question |

Admins review and hide Peer Navigators' answers exactly like doctors' (section 8).

### Date of birth of Doctors and Peer Navigators (2026-12-26)
Migration `20261226000001_staff_date_of_birth` (reversible while no date is stored).
The notices accepted at sign-up name it since `PRIVACY_NOTICE` 1.2 and `PEER_PRIVACY_NOTICE` 1.1
(`20261227000001_staff_privacy_date_of_birth`); existing accounts are not asked again.

`POST /api/v1/auth/doctor/register` and `POST /api/v1/auth/peer/register` accept `date_of_birth` (`YYYY-MM-DD`). It is optional on the server, because earlier apps do not send it; the Care app and Doctor Web require it. Under 18 (by Kenya's date), over 120 or in the future is refused with 422, field `date_of_birth`, issue `INVALID_DATE_OF_BIRTH`, and no account is made.

Only an Admin who opens one record gets it back, as `date_of_birth` (null when never given), and both views are audited: `GET /api/v1/admin/doctors/{id}/dossier` and `GET /api/v1/admin/peers/{peer_id}/history`. No list, public profile or other role receives it.

### Directory downloads in Admin Web (2026-12-26)
`POST /api/v1/admin/audit/exports` `{directory, rows, current_password}` with `directory` one of `PATIENTS`, `DOCTORS`, `PEER_NAVIGATORS` and `rows` 1-100000. Admin Web calls it before it makes each PDF and makes none unless it succeeds. The password is needed every time; the two-minute step-up does not replace it. A wrong one is 403 and audited (`ADMIN_REAUTH_FAILED`), and after 5 in 15 minutes the answer is 429. Success writes `PATIENT_DIRECTORY_EXPORTED`, `DOCTOR_DIRECTORY_EXPORTED` or `PEER_DIRECTORY_EXPORTED` with the number of people.

`POST /api/v1/admin/audit/record-exports` `{resource_type, resource_id, current_password}` with `resource_type` `PATIENT` or `DOCTOR_PROFILE` does the same for "Export data (JSON)" on one person's record: the password every time, 403 when wrong, 429 after 5 (one count for all password checks), 404 when the record is gone. Success writes `PATIENT_RECORD_EXPORTED` or `DOCTOR_RECORD_EXPORTED` with the record's id.

`POST /api/v1/admin/audit/report-exports` `{report, kind, rows?, days? | period? | from? + to?, county?}` (2027-01-02) with `report` one of `PROGRAMME_RESULTS`, `REFERRALS_BY_PEER`, `INCIDENT_LOG` and `kind` one of `PDF`, `XLSX`, `CSV`, `JSON`. Admin Web calls it before it makes one of these files in the browser and makes none unless it succeeds. No password, since no patient is named in them. Success writes `PROGRAMME_RESULTS_EXPORTED`, `REFERRALS_BY_PEER_EXPORTED` or `INCIDENT_LOG_EXPORTED` with what the file covers, which the Activity Log shows. The server makes no file and counts nothing anew for it.

### Consultation client correction (2026-10-14)

No new booking, payment or messaging endpoint is introduced. Existing response projections add:

- `GET /appointments/:id`: nullable transaction `payment_status`, under the same authenticated role/ownership context as the appointment.
- `GET /appointments/:id`: `doctor_in_call`, display only: the doctor's own app last reported being in the call, at most 30 minutes ago and after any End call. During a call the doctor's page sends `POST /consultations/:appointment_id/telemetry/events` with no events once a minute; when that stops for 2.5 minutes, the field turns false. The waiting room shows it as "Your doctor has joined"; `doctor_present` stays the signed provider presence that the recovery rules use.
- A video call both people have left for 3 minutes ends like `POST /consultations/:appointment_id/end-call`: the consultation stays open, so the Doctor can still send the prescription and complete it, and both can rejoin within the joining window. An appointment becomes `IN_CONSULTATION` once both are in the call.
- `GET /patients/me/appointments`: `chat_has_messages`, true when the consultation's chat holds at least one message. Messages keeps a finished video consultation listed while it is true.
- `GET /patients/me/appointments`: nullable `chat_expires_at` and `chat_locked`, scoped to the requested authorized self/dependent profile; existing `consultation_fee`, Doctor identity and modality remain authoritative.
- `GET /doctor/appointments`: nullable `conversation_id`, `chat_expires_at` and `chat_locked`; Patient name and modality are still joined from authorized backend records.
- `GET /doctor/chats`: `modality` and `appointment_status` for modality-specific entry and read-only rendering.
- `GET /appointments/:id/conversation`: closed appointment states present `is_locked=true` without deleting authorized history. Resolution remains read-only and never creates a paid consultation.

`POST /chat/:id/messages` rejects unactivated/cancelled/refunded/no-show appointments as well as existing locked/expired conversations. RTC authorization rejects CHAT modality before minting. Opening the same paid booking repeatedly, or concurrent VIDEO authorization when the session was initially absent, resolves the one stored appointment-scoped conversation/session. Nonpositive configured modality fees return 409 from booking. Existing successful payment transitions and VIDEO follow-up messaging are preserved. See [verification contract and evidence](archive/PATIENT_CHAT_CONSULTATION_VERIFICATION.md).


## 2026-10-16 pre-E2E additive contracts

- Doctor appointments return database-calculated `queue_actionable`. `view=upcoming` filters to IN_CONSULTATION/current/future work, including an authorized still-active Chat window. The complete endpoint remains available for history. Default client surfaces use the flag and server ordering, not client clocks. Own-slot rows include `bookable`; Patient public slots require AVAILABLE and a future full UTC start timestamp. Booking revalidates using the wall clock after the row lock.
- `POST /appointments/:id/payment`: Patient-owned existing payment attempt only; role/RLS/guardian/state/start-time checks and booking rate limit. With the current absent collection adapter it returns controlled 409 and performs no economic mutation. Clients must never open the old `.invalid` booking URL or infer confirmation locally.
- **Approved Peer Navigators only:** the inbox, messages, photos, read marks, calls and a Patient's picture answer 403 to one who is suspended or rejected. The profile, which shows why, stays open.
- `GET /chat/unread` (2026-12-26): how many consultation messages wait for the caller, as `{total, conversations: [{conversation_id, appointment_id, unread_count}]}`. Verified Doctor: their own consultations. Patient: the profile in the optional `profile_id` (their own, or a dependant's they are the guardian of; otherwise 404). Other roles: 403. Counts what somebody else sent after the caller's read marker, in conversations with a message in the last 30 days. No message text; nothing is marked read. Peer support chats keep their number in `GET /peer-chats`.
- `POST /chat/:conversation_id/attachments`: verified Doctor, authorized active clinical context, JPEG/PNG `{mime_type, base64_content}` and required `Idempotency-Key`. Existing normalization guarantees at most 40 KiB per stored image. Same scoped key/image is concurrency-safe. Returns the authoritative chat message and safe attachment metadata, without private storage keys.
- `GET /chat/:conversation_id/messages/:message_id/attachment`: authenticated conversation/document authorization on every view, including the Doctor's 20-day window, which for a missed consultation counts from the booked end; returns `{mime_type, base64_content}` with no-store/private/nosniff headers. No public or bearer document URL is issued. Existing encrypted DocumentStorageService remains the only byte-storage path; unconfigured live storage fails honestly.

No database migration or new business enum was introduced. Video/Agora media remains deferred.

## Soft caching (2026-11-14)

To keep repeated reads from loading the database, two short-lived caches sit in front of content that is the same for every reader. Nothing patient-specific, clinical, session or permission-related is cached.

- **Backend (`services/backend/src/content_cache.rs`, one cache per running app in `AppState`):** `GET /api/v1/articles` and `/articles/{id}` (60 s), `GET /api/v1/facilities` and `/facilities/{id}` (30 s; `server_time` is always current, "open now" may lag by at most 30 s) and `/facilities/counties` (300 s). Only PUBLISHED rows are involved; keys include the caller's role and every query parameter; at most 1,024 entries. Any successful write under `/admin/articles`, `/admin/article-categories`, `/doctor/articles`, `/admin/facilities` or `/admin/facility-services`, and the scheduled-publish job (after its commit), clears the area at once on that instance; other instances catch up within the TTL. Metric: `content_cache_total{outcome=hit|miss|expired}`.
- **Admin Web (`src/lib/inflight.mjs` `createSoftReads`, used by `src/lib/api.ts`):** identical GETs share one request in flight and reuse the answer for 3 s (below every polling interval). Each hit is a deep copy. Any write through `request()`, media uploads, sign-out and account changes clear it; failures are never cached. Memory only, never disk.

## Admin upload sanitization (2026-11-14)

Everything an Admin uploads is checked on the backend before it is stored, so every reader (Patient app, Doctor app, Admin Web, email, exports) receives safe content.

- **Images** (article covers, facility photos): JPEG or PNG only; the declared type must match the file signature; at most 5 MB, 8192 px per side and 16 megapixels; decoded under memory limits and **re-encoded** to a fresh JPEG, which drops EXIF/GPS metadata and anything appended or embedded in the original. Admin Web checks type and size before forwarding and only relays image or JSON responses (`application/octet-stream` otherwise), with `nosniff`.
- **Text** (`services/backend/src/sanitize.rs` `content_issue`): article titles, bodies and tags, category names, quiz questions, options and explanations (including CSV/JSON import), facility name, location and description, campaign titles and messages, and Admin notes and reasons (grievance audit notes and appeals, Q&A review notes, verification, recovery, release and reschedule reasons, via `validate_admin_text_field`). Refused with a 422 that names the field: control characters (line breaks only where several lines are allowed), Unicode direction overrides and isolates, zero-width space, byte-order mark and line/paragraph separators, HTML tags or comments (a plain `<` as in "CD4 < 200" is fine), and `javascript:`/`vbscript:` links. In article bodies, Markdown link and image targets must use https, http, mailto or tel. Patient and doctor text (chat, grievances) is not rewritten or refused by these rules; every client renders it as text.
- **Rendering stays defensive too:** Admin Web renders Markdown without raw HTML and filters links through an allowlist; the Patient app ignores Markdown images and opens only allowlisted links.

## Security checklist review (2026-11-14)

Product-owner checklist, checked against the code. "Changed" items were fixed on this date.

| Item | Status |
|---|---|
| HTTP/2 Rapid Reset | Not exposed: `h2` 0.4.19 / `hyper` 1.11.1 include the fix; per-IP and admission limits sit in front of every route. |
| 52-char username (bcrypt 72-byte truncation) | Not exposed: Argon2id, no bcrypt, no username+password cache keys; passwords capped at 128. |
| SAML bypass / nOAuth email spoof | Not exposed: no SAML or OAuth/OIDC sign-in; accounts are keyed by internal id, email is verified by OTP. |
| GraphQL aliases | Not exposed: no GraphQL. |
| 2FA code replay | Not exposed: OTP challenges are deleted in the verifying transaction; attempts are capped; reset codes and authorizations are single use. |
| ReDoS | Not exposed: Rust `regex` is linear-time (no `fancy-regex`); no nested-quantifier patterns in Admin/Doctor Web. |
| JWT alg confusion | Not exposed: verification pinned to EdDSA with issuer, audience and expiry; the role in a token must match the account's stored role. |
| Request smuggling | Not exposed: hyper rejects ambiguous framing; Admin Web rebuilds every backend request. |
| Cache poisoning | **Changed:** every backend response without its own policy now sends `Cache-Control: no-store` (images keep theirs); Admin Web BFF responses were already `private, no-store`; the content cache keys on role and all parameters, never on headers. |
| Spoofed IP header | Not exposed: `X-Forwarded-For` is honoured only from `TRUSTED_PROXY_IPS`, as a single value; Admin Web forwards it only with the shared proxy secret (constant-time). |
| Views bypass RLS | Reviewed: the one view, `doctor_public_directory`, intentionally exposes only public profile columns (no contact, identity or clinical data) with `security_barrier`. |
| Math.random tokens | Not exposed: tokens and codes come from `OsRng`/`thread_rng` (CSPRNG); `Math.random` only jitters polling. |
| Timing attack | Not exposed: OTP/token checks use `constant_time_eq`; unknown accounts still run a dummy Argon2 verification. |
| Padding oracle | Not exposed: AES-GCM (authenticated), no CBC. |
| Prototype pollution | Not exposed: Admin Web middleware refuses `__proto__`/`constructor`/`prototype` keys in JSON bodies; backend uses typed `deny_unknown_fields` payloads. |
| Template injection | Not exposed: no template engine; email HTML is built in code with `html_escape`; Admin text refuses HTML. |
| XXE file read | Not exposed: no XML parsing; uploads are JPEG/PNG only and re-encoded. |
| WebSocket hijack | Not exposed: no WebSocket endpoints; real-time features use authenticated polling. |
| Unicode = SPOTIFY | **Changed:** emails must be printable ASCII; every lookup and store uses `normalize_email` (ASCII lowercase only), so lookalikes such as the Kelvin sign or Cyrillic "е" can never map onto another account. |

## Admin notifications (2026-11-14)

`GET /api/v1/admin/notifications?since=` (Admin, `ViewLogs`). Returns `{items, server_time}`; the client passes the previous `server_time` as `since` (absent = last 24 hours; at most 7 days back). Since 2027-01-02 one reading is shared by all Admins for up to 10 seconds, and `server_time` is the moment of that reading, so nothing is missed between two calls. Items, newest first, at most 60:

- `kind: "activity"` — other Admins' successful actions (not sign-ins or record views; never your own) plus `DOCTOR_PROFILE_CREATED`, `DATA_RIGHTS_ERASURE_REQUESTED`, `AUTH_ROLE_MISMATCH`, `CONCURRENT_LIVE_PARTICIPATION_DETECTED` and `LATE_PAYMENT_RECONCILIATION_REQUIRED`, and (2026-12-28) `ACCOUNT_DELETION_REQUESTED` and `PATIENT_DATA_REQUESTED`: `action`, `resource_type`, `result`, `actor_role`, `actor_email` (Admins only).
- `kind: "grievance"` — new grievances: `grievance_number` only.
- `kind: "incident"` — new app incidents: `severity` and `component` only.

`open_data_requests` is the number of patients' account and data requests still without a final answer, however old; the bell lists it until it is 0.

No patient names, complaint text, error messages or stack traces are returned. Admin Web (`components/shell/NotificationCenter.tsx`) polls every 15 s while visible, pops up each new item with a **View** link to its page, and keeps a bell list with an unread count (doctor applications still waiting are always listed first).

The App Errors & Incidents page no longer offers "Simulate failure"; Admin Web has no client for `/admin/system-errors/simulate` or `/admin/logs/simulate`. Those backend routes remain refused in production and are used only by backend tests.

## Account and data requests (2026-12-28)

- `POST /api/v1/patients/me/data-requests` (Patient): `{request_type, details}` with `Idempotency-Key`. Repeating the key returns the first request. Every Admin is notified; the notice never holds the patient's words.
- `GET /api/v1/patients/me/data-requests` (Patient): own requests with `status` and the Admin's `response`.
- `GET /api/v1/admin/patient-data-requests?closed=` (Admin): waiting requests, oldest first; `closed=true` gives the answered ones. Adds `patient_id` and `patient_name`. Every reading is audited.
- `PATCH /api/v1/admin/patient-data-requests/{id}` (Admin): `{status: IN_REVIEW|COMPLETED|DECLINED, response, current_password}`. Final answers cannot be changed (`409`).
- `POST /api/v1/admin/patients/{id}/data-rights/erase` (Admin): `{reason, current_password}`.

The deletion of a Patient includes their family members, who have no account of their own: each gets a job, and the answer says how many in `family_members`, beside `outcome` and `job_id`. It also empties the email address in the list of sent emails. Until every job is finished the outcome is `PENDING`, and the server goes on by itself. A family member cannot be added meanwhile (`403`).

`POST /api/v1/admin/peers/{peer_id}/data-rights/erase` (Admin, two-minute unlock, as for Doctors) deletes a Peer Navigator's account the same way: name, contact details, organization, bio and photo go, and they cannot be approved again (`409`). Not changed by a deletion: the short name ("Amina O.") in a past Peer Navigator session, which the database keeps fixed.

The patient's erase and the answer to a request need the Admin's own password every time; the two-minute unlock of `POST /admin/reauth` does not count. A wrong one answers `403`, is audited, and five in 15 minutes pause further checks.

## Email pictures (2026-12-23)

`GET /api/v1/email-assets/{name}`, no sign-in: the pictures transactional emails show (`email-logo.png`, `email-beads.png` and the `hero-*.png` header pictures). Built into the backend from a fixed list of names; `image/png` with `Cache-Control: public, max-age=604800`; any other name is a 404. Production sets `EMAIL_ASSET_BASE_URL=https://<API_HOST>/api/v1/email-assets`.

## Incident log origin (2026-12-23)

An incident for a refused request records the app that sent it (`client_context`: `client` from the allowlisted `x-client-type`, `build_number` from `x-client-build`, `source: "request"`) and, when the access token's signature verified, the account it named (`impacted_user_id`). `GET /api/v1/admin/system-errors` adds `impacted_accounts`: `{ "<user id>": { "role": "PATIENT" | "DOCTOR" | "PEER", "name": "<profile name>" } }`, read under the Admin's own row security (an account it may not see is left out). A request with no token, and a lock on one account after wrong passwords, are not incidents. Uploaded photos are turned upright from their EXIF orientation before the metadata is stripped.
