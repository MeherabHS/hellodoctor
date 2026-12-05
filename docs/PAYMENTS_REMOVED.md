# Payment integration removed (2026-12-04)

Product owner decision: "remove payment integration from the full source code", with
**code + screens + database** in scope and consultation **fees hidden**. Consultations are free
and every booking is `CONFIRMED` the moment it is made. Production already ran with
`FINANCIAL_MODULE_MODE=deferred`, so the user-visible booking flow does not change.

Older documents in `docs/` (audits, evidence reports, milestone notes) describe the payment,
wallet, payout and refund machinery as it was. They are kept unchanged as historical records.

## What was removed

| Area | Removed |
|---|---|
| Backend routes | `POST /webhooks/payment/:provider`, `POST /appointments/:id/payment`, `GET /config/booking-policy`, `/patients/me/payment-methods*`, `/doctor/wallet/*`, `/admin/finance/*`, `/admin/disbursements/*`, `/admin/platform-payment-methods*`, `/admin/grievances/:id/refund` |
| Backend code | wallet/transaction/payment-method/payment-event repositories, disbursement and provider-verification services, the payment-hold sweep and hold notifications, earning/payout/refund notifications, payment-confirmed and refund-processed emails, `FinancialModuleMode`, `PAYMENT_RESERVATION_WINDOW_SECS`, `WEBHOOK_HMAC_SECRET` (the Agora webhook keeps `AGORA_WEBHOOK_HMAC_SECRET`) |
| Booking | `POST /appointments/book` takes no gateway or payment method and returns `{appointment_id, appointment_number, status, server_time}` only |
| Database (migration `20261222000024_remove_payments`) | 15 tables: `transactions`, `payment_events`, `doctor_wallets`, `doctor_payout_destinations`, `doctor_payout_methods`, `disbursement_batches`, `disbursement_items`, `financial_periods`, `financial_adjustments`, `financial_economic_effects`, `financial_refund_requests`, `monthly_payout_statements`, `monthly_statement_transactions`, `patient_payment_methods`, `platform_payment_methods`; columns `appointments.consultation_fee/payment_policy/hold_expires_at`, `doctor_profiles.consultation_fee_video/chat`; their trigger functions and enum types; `doctor_public_directory` without fees; `doctor_complete_consultation` without settlement; the compliance trace without financial resources |
| Admin Web | Finance section (payments, settlements, payment settings), refund decisions and refund queue, payout routing, finance activity area; "Settlements & Payouts" became the plain **Doctors Directory** under People & Care |
| Doctor Web | Earnings page, statement and payout dialogs, fee receipt |
| Care app | Earnings & Wallet page, payout binding, the `FINANCIAL_V3` notification channel (deleted from phones as a legacy channel) |
| Patient app | payment-method sheet and models, booking-policy gating, fees on directory and referral cards |

## Safety rails

* The migration refuses to run (`object_not_in_prerequisite_state`) if any record still carries
  money or an unfinished payment state: transactions, non-zero wallets, disbursement items, refund
  requests, financial adjustments, payout statements, `PENDING_PAYMENT`/`REFUNDED` appointments,
  `LOCKED_IN_PAYMENT` slots, or refund-state grievances. Such data needs a separately reviewed
  reconciliation first (AGENTS.md); nothing is converted automatically.
* The down migration restores the schema exactly (verified by an up → down → up schema diff), but
  not the dropped data.
* Enum labels `PENDING_PAYMENT`, `REFUNDED`, `LOCKED_IN_PAYMENT`, `REFUND_APPROVED` stay in the
  database because PostgreSQL cannot drop enum labels; the guard proves no row uses them.
* Historical notification rows and their types are kept; the apps no longer create or route them.
* Doctor apps delete any earnings data an older build cached on the phone.

## Behaviour changes to note

* **Doctor erasure:** erasure anonymizes a profile only when other records reference it. Every
  doctor used to have a wallet row, so doctors were always anonymized. Now a doctor with no
  consultations is hard-deleted, as a patient with no history already was; a doctor with
  consultations is still anonymized and keeps the KMPDC registration record.
* **Consultation recovery:** Admin can record only `RESOLVED_NO_SETTLEMENT`; `PENDING_FINANCE_ACTION`
  remains readable on historical rows.
* **Admission control:** the booking lane is `Cost::Booking` (metrics label `booking`, previously
  `payment`). The database role stays `hellodoctor_payment_worker` because deployment secrets use
  that name.
