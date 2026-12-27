# Google Play review access

Google's reviewers sign in to both apps on production. Every sign-in needs a
6-digit code sent by email, which reviewers cannot receive, and Play rejects
an app its reviewers cannot get into. This page covers how the review
accounts work, how to set them up for a review, and how to turn them off.

Code: `services/backend/src/services/play_review.rs`, migration
`20261222000027_play_review_accounts`, tests
`services/backend/tests/cases/play_review_accounts.rs`.

## How it works

A review account is an ordinary account with two extra marks. It needs both:

1. **Database flag:** `users.is_play_review = true`. This is set by hand
   with SQL. The API role can neither read nor change it.
2. **Server list:** its email is in `PLAY_REVIEW_ACCOUNTS`.

While `PLAY_REVIEW_UNTIL` has not passed, such an account signs in with
`PLAY_REVIEW_CODE` instead of an emailed code, and no email is sent.
Everything else stays as it is: the password check, the 5-minute code
expiry, the attempt limit per code, the account lock after repeated failures
and the delivery rate limit. Each such sign-in writes an `audit_events` row
(`PLAY_REVIEW_FIXED_CODE`) and a server warning log. If the audit row cannot
be written, the sign-in fails.

The three settings go together: startup fails if only some are set. The code
must be 6 digits and not a repeated or sequential number. The window can be
at most 60 days ahead.

### The review group is closed

Review accounts only see and reach each other. Real users never see them.

| Surface | Real users | Review accounts |
|---|---|---|
| Find a doctor, doctor profile, doctor's open slots | Review doctors hidden (profile is "not found") | Only review doctors |
| Booking a consultation | Booking a review doctor is refused | Booking a real doctor is refused |
| Peer Navigator list, slots, requests | Review Peer Navigators hidden; requests refused | Only review Peer Navigators |
| Peer Navigator referral to a doctor | n/a | Only review doctors |
| Doctors' Q&A queue and answering | Real doctors never see review patients' questions | Review doctors only see and answer review patients' questions |
| Public answered Q&A feed | Never shows review questions | Shows everything |
| Publishing an article | n/a | Refused (articles reach every patient) |

Everything else (chat, calls, prescriptions, Health Vault) only exists inside
a consultation or peer session, so it stays inside the group.

Admin still sees review accounts everywhere, including the programme KPIs,
which count them like any other account. Keep their activity small, or note
it when reading the figures for the review period.

## Before a review

**Creating the accounts on the droplet (instead of signing up in the apps).**
`play-review.sh provision` creates all three accounts in one transaction,
flagged as review accounts from creation:

```bash
sudo apt-get install -y argon2      # once: the Argon2 reference tool
cd <repo>/deploy/single-vm
sudo bash play-review.sh provision <patient-email> <doctor-email> <peer-email>
```

**Fastest: one command from a root-only file.** This creates the accounts,
flags them and turns on the review code in one go:

```bash
sudo install -m 600 /dev/null /root/play-review-accounts
sudo nano /root/play-review-accounts
```

with these lines (your own values; the repository is public, so this file
must never be committed):

```
patient  <patient-email>  <phone>  <password>
doctor   <doctor-email>   <phone>  <password>
peer     <peer-email>     <phone>  <password>
code     <6-digit review code>
```

then:

```bash
cd <repo>/deploy/single-vm
sudo bash play-review.sh provision --from-file /root/play-review-accounts
sudo shred -u /root/play-review-accounts
```

The script refuses a file that other users can read. An optional
`until <RFC 3339 time>` line sets the end of the review window (default
30 days). Without a `code` line it only creates the accounts.

**Interactively**, `provision <patient-email> <doctor-email> <peer-email>`
asks for each account's phone number (Kenyan; it must not belong to any
other account) and password (twice, not shown), checks both with the
server's own rules, and hashes the password with Argon2id using the backend's
exact parameters. `play-review-provision.sql` then writes the rows as
`hellodoctor_auth_worker` with the same per-user settings as app sign-up, so
RLS and the sign-up triggers (professional verification, identity, legal
acceptance) apply. Each account accepts its role's current legal documents.
The doctor (demo licence `GPLAY-REVIEW-DEMO`) and the Peer Navigator stay
pending until Admin Web approves them. It never changes an existing account:
if any email, phone or the demo licence is already in use, nothing is
written. Tested in CI by `tests/cases/play_review_provisioning.rs`, which runs
the real script and SQL.

**On the DigitalOcean droplet, steps 2 and 5 are one script.** Once the
accounts exist and the new backend is running, `git pull` the repo checkout on
the droplet, then run:

```bash
cd <repo>/deploy/single-vm
sudo bash play-review.sh enable <patient-email> <doctor-email> <peer-email>
```

The script:

- uses the production wrapper `/usr/local/sbin/hellodoctor-compose` when it
  exists, so the backend is recreated with the production overlays (Redis
  authentication, network segmentation);
- runs psql inside the postgres container, authenticated with that
  container's own credentials; no password reaches the host command line or
  the output;
- checks that the migration is applied and that each email is an active
  account with the right role;
- asks for the code and the end date and refuses values the server would
  refuse (weak code, a window in the past or more than 60 days ahead), so a
  typo cannot stop the backend from starting;
- flags the accounts in one transaction that is rolled back if any of them is
  already linked to a real user or real content (bookings, peer requests, Q&A
  answers, referrals, published articles);
- writes the `PLAY_REVIEW_*` lines to the backend env file, keeping a backup;
- recreates the backend and checks it is healthy on the same networks as
  before; otherwise it restores the backup and recreates the backend again.

`play-review.sh status` shows the state, and `play-review.sh disable` turns
the fixed code off.

### 1. Create the accounts

Use mailboxes you control: each account needs its emailed code once, at
sign-up. Suggested names:

| Account | App | Sign-up |
|---|---|---|
| `play.review.patient@…` | Patient app | Sign up in the app as a patient (18+). |
| `play.review.doctor@…` | Care app (or Doctor Web) | Doctor sign-up. **Flag it (step 2) before Admin approves it**, so it is never visible to real patients. |
| `play.review.peer@…` | Care app | Peer Navigator sign-up. Flag it before Admin approves it. |

Use clearly fictional names, such as "Demo Doctor (Google Play review)". For
the doctor, enter a placeholder licence and say in the Admin review note that
it is the Play review account. Use strong, unique passwords and store them in
the password manager.

### 2. Flag them

Run this as the database owner (not the API role):

```sql
UPDATE users SET is_play_review = true
 WHERE lower(email) IN ('play.review.patient@…', 'play.review.doctor@…', 'play.review.peer@…');

SELECT email, role, is_active, is_play_review FROM users WHERE is_play_review;
```

Flag fresh accounts only. Never flag an account a real person has used: its
bookings, chats and questions with real users would stay where they are.

### 3. Approve the doctor and Peer Navigator in Admin Web

After flagging, approve them as usual.

### 4. Give the review doctor and Peer Navigator open slots

Reviewers need something to book. Sign in as the review doctor and as the
review Peer Navigator, and open slots spread across the review window (Google
can take several days). Only the review patient can see them.

### 5. Turn on the fixed code

Choose a random 6-digit code. Add these lines to the backend env file
(`BACKEND_ENV_FILE`) and restart the backend:

```
PLAY_REVIEW_ACCOUNTS=play.review.patient@…,play.review.doctor@…,play.review.peer@…
PLAY_REVIEW_CODE=<6 digits>
PLAY_REVIEW_UNTIL=2027-01-31T21:00:00Z
```

Check it worked: sign in to each app with each account using the fixed code.
Then check that the Admin audit log shows `PLAY_REVIEW_FIXED_CODE` rows.

### 6. Fill in Play Console → App content → App access

For each app, choose "All or some functionality is restricted" and add these
instructions. While the review runs, the demo doctor needs free times close to
the present time, or the reviewer finds only locked chats.

**Patient app (AfyaMkononi):**

> Sign in with the email and password below. When the app asks for the
> 6-digit verification code, enter `<code>`; no email is needed for this
> account. This is a closed demo account: it sees one demo doctor and one
> demo peer navigator, whom you can book for a video or chat consultation.
> Calls connect only when the demo doctor is online, so a booked consultation
> may show as waiting. A chat booked for later opens 15 minutes before its
> time; to try the chat at once, book the earliest free time. The app is for
> adults (18+) in Kenya.
> Email: `play.review.patient@…` · Password: `…`

**Care app (AfyaMkononi Care):**

> The Care app is for licensed doctors and trained peer navigators. Sign in
> with either account below. When asked for the 6-digit verification code,
> enter `<code>`; no email is needed. Both are closed demo accounts that only
> see demo patients.
> Doctor: `play.review.doctor@…` / `…`
> Peer navigator: `play.review.peer@…` / `…`

## After approval

1. Remove the three `PLAY_REVIEW_*` lines (or leave them empty) and restart
   the backend. Review accounts then need an emailed code like everyone else.
2. Leave the accounts flagged. They stay fenced off and can be used again for
   the next review. To retire one, deactivate it in Admin.
3. Each later release that Google reviews needs the window opened again
   (steps 5 and 6).

## Residual risks

- Anyone with a review account's password and the code can sign in while the
  window is open. The accounts hold no real patient data and cannot reach
  real users. Keep the window short, and keep the passwords and the code in
  the Play Console form and the password manager only.
- A review account that publishes nothing still appears in Admin lists and
  KPIs (see above).
