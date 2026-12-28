# Incident response runbook

## Payment provider outage

1. Stop treating uncertain callbacks as success.
2. Keep transactions in an explicit unknown/reconciliation queue.
3. Reconcile provider status before retrying a payment, refund, or payout.
4. Prevent duplicate effects with transaction/provider-reference idempotency.
5. Record the incident trace and notify finance/on-call staff.

## Authentication incident

Revoke the affected refresh-token families, rotate compromised signing secrets,
step up or disable affected admin accounts, and verify audit history.

A Founding Admin switches an Admin's or a Patient's account off with
`POST /api/v1/admin/accounts/{user_id}/deactivate` (docs/API_SPEC.md, "Admin
levels and switching accounts off"). It works at once on every device, deletes
nothing and can be undone. Withdraw a Doctor and suspend a Peer Navigator on
their own pages. Bookings stay: cancel the ones that cannot take place with
`POST /api/v1/admin/appointments/{id}/cancel`, which tells the Patient.

## PHI/document incident

Contain the account/object, disable affected download paths, preserve audit and
system-error evidence, and escalate jurisdiction-specific notification duties
to legal/privacy staff.

## Infrastructure incident

Protect database integrity first, fail closed for financial mutations, verify
Redis/PostgreSQL health, restore from a tested backup only under the documented
RPO/RTO decision, and run post-restore integrity checks.
