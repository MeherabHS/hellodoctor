# Data retention policy template

Durations require product, clinical, and jurisdiction-specific legal approval.

| Data class | Duration | Disposal/archive rule | Owner |
|---|---|---|---|
| OTPs and MFA challenges (incl. password-reset codes) | **7 days after expiry** (product owner, 2026-11-21) | purged hourly by `security_retention` | Security |
| Refresh sessions/revocations | **90 days after the session ended** (product owner, 2026-11-21) | purged hourly; sessions referenced by audit/trace/reschedule records are kept | Security |
| Kept answers to repeated requests (idempotency) | **7 days after expiry** (product owner, 2026-12-28) | purged hourly by `security_retention`; the periods stand in the database function | Engineering |
| Record of emails that were sent, failed, expired or replaced | **90 days** (product owner, 2026-12-28) | purged hourly; an email still to be sent is never touched | Engineering |
| Daily greetings, positive, birthday and holiday messages in the inbox | **30 days** (product owner, 2026-12-28) | purged hourly; every other notification is kept | Product |
| Closed error reports (resolved or ignored) | **180 days after closing** (product owner, 2026-12-28) | purged hourly; open ones are kept | Engineering |
| Doctor and Peer Navigator sign-ups never confirmed by a first sign-in and never approved | **from 7 days**, when somebody signs up with the same email or phone (product owner, 2026-12-28) | the ordinary account deletion | Security |
| Medical documents/clinical records | LEGAL_POLICY_REQUIRED | archive or delete only under approved policy/legal hold | Clinical/Privacy |
| Financial transactions/refunds/payouts | LEGAL_POLICY_REQUIRED | immutable audit retention | Finance |
| Audit events | LEGAL_POLICY_REQUIRED | append-only retention | Security/Compliance |
| Other system errors/telemetry | LEGAL_POLICY_REQUIRED | aggregate then purge detailed events | Engineering |

No deletion job should be enabled until the duration, legal hold behavior, and
restore implications are approved. Only the rows above with a period in bold are
approved and purged; every other class is kept until its duration is approved.
