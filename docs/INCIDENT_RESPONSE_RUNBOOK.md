# Incident response runbook

A broken server, database, Redis or disk: [SERVER_RECOVERY.md](SERVER_RECOVERY.md). This page is about people and
accounts.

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

See [SERVER_RECOVERY.md](SERVER_RECOVERY.md).
