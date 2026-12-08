# Google Play submission: AfyaMkononi (Patient) and AfyaMkononi Care

What Play checks, what the build already guarantees, and the answer to every
Play Console form for both apps. Written 2026-12-08 against the Play policies
in force then (target API 36 since 31 August 2026).

| | Patient app | Care app |
|---|---|---|
| Package | `app.afyamkononi.patient` | `app.afyamkononi.doctor` |
| Users | Patients, 18 and over (children only through a guardian's family profile) | Doctors (KMPDC-licensed) and Peer Navigators |
| Category | Medical | Medical |
| Privacy policy URL | https://afyamkononi.app/privacy | https://afyamkononi.app/privacy (links the Doctor and Peer Navigator notices) |
| Account deletion URL | https://afyamkononi.app/account-deletion | https://afyamkononi.app/account-deletion |
| Developer account | Organization (Circle Technology Ltd). Health apps must be published by an organization account; the 12-tester/14-day closed test applies only to personal accounts. | same |

## 1. Guaranteed by the build

`.github/workflows/play-release-aab.yml` (manual, approval-gated) builds both
bundles and fails the release if any of these is wrong:

| Play requirement | Check |
|---|---|
| Target API 36 (new apps and updates since 31 Aug 2026) | `targetSdkVersion` read from the bundle, must be ≥ 36 (today: 36, min 24) |
| 64-bit code and 16 KB memory pages | every arm64-v8a/x86_64 `.so` has LOAD alignment ≥ 16 KB |
| Signed with the Play upload key | certificate compared with `PLAY_UPLOAD_CERT_SHA256` |
| Not debuggable, right package and version code | from the bundle manifest |
| No restricted permissions or unjustified foreground services | the merged manifest must not contain screen capture (`mediaProjection`), phone/call/SMS/contacts/location/storage/all-files/media-library permissions, `QUERY_ALL_PACKAGES`, `USE_FULL_SCREEN_INTENT`, `USE_EXACT_ALARM`, overlay or accessibility. The Agora video SDK adds screen sharing and `READ_PHONE_STATE`; both app manifests remove them. |

`release-info.txt` in each run's artifact lists the final permissions.

## 2. Permissions and how to declare them

| Permission | App | Why | Play Console |
|---|---|---|---|
| `CAMERA`, `RECORD_AUDIO` | both | Video consultations (Agora); asked at runtime before a call | Nothing to declare |
| `POST_NOTIFICATIONS` | both | Consultation reminders, messages | Nothing to declare |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | both | One-tap "let app run in background" dialog | **Declare.** Text in [PLAY_BATTERY_EXEMPTION_DECLARATION.md](PLAY_BATTERY_EXEMPTION_DECLARATION.md). If Google refuses, remove the line from that app's manifest (steps in that file). |
| `SCHEDULE_EXACT_ALARM` | Patient | The patient's own medication and health reminders at the time they set | Nothing to declare (user-granted; only `USE_EXACT_ALARM` is restricted) |
| `RECEIVE_BOOT_COMPLETED`, `WAKE_LOCK`, `FOREGROUND_SERVICE` (no type) | both | Re-schedule reminders after restart; WorkManager background sync | Nothing to declare |
| `BLUETOOTH_CONNECT`, `MODIFY_AUDIO_SETTINGS`, network state | both | Call audio routing (headsets) | Nothing to declare |

Foreground service types: **none**. If the Console still shows the
foreground-service declaration, answer that the app has no foreground service
types.

## 3. App content forms

**Privacy policy:** the URLs above.

**App access:** both apps need a sign-in. **Open item, see §5.1:** reviewers
need accounts they can use without receiving an email code or an
authenticator code.

**Ads:** No ads.

**Content rating questionnaire:** category "Utility, Productivity,
Communication, or Other" (not Reference/Education, not Social). Answers: no violence, sexual content (sexual-health education about HIV
is medical information, not sexual content), gambling, drugs (prescriptions are
clinical, not promotion) or profanity. **Users can interact or exchange
content: Yes** (patient–doctor and patient–Peer Navigator chat and video).
Shares user location: No. Digital purchases: No.

**Target audience and content:** 18 and over only. Not designed for children;
not in the Families programme.

**News app:** No. **Government app:** No. **Financial features:** None
(payments were removed on 2026-12-04).

**Health apps declaration** (required for every app):

- Patient app: *Healthcare services and management*: telehealth
  consultations, medical appointment booking and reminders, health records
  (consultation history, prescriptions), medication reminders; plus health
  education content.
- Care app: *Healthcare services and management*: healthcare-provider app for
  telehealth consultations, clinical documentation and prescriptions; peer
  support.
- Neither app is a medical device, reads Health Connect or sensors, or
  claims to diagnose; the website and Terms carry the medical-device and
  emergency disclaimers.

**Data safety** (same answers for both apps unless noted). All data is
encrypted in transit (HTTPS/TLS). Users can request deletion (in the app and
at the deletion URL). No data is sold or used for advertising. Service
providers acting on AfyaMkononi's behalf (DigitalOcean hosting, Cloudflare,
Resend email, Firebase Cloud Messaging, Agora calls) do not count as sharing.
Information a patient sends to the doctor or Peer Navigator they chose is a
user-initiated transfer, so it is not "shared" either.

| Data type | Collected | Shared | Required | Purposes |
|---|---|---|---|---|
| Name | Yes | No | Yes | App functionality, Account management |
| Email address | Yes | No | Yes | Account management, App functionality (sign-in codes) |
| Phone number | Yes | No | Yes | Account management |
| Address (residential address; county) | Yes | No | Yes | App functionality |
| Other info: date of birth, gender (Patient); KMPDC number, specialty, qualifications (Care) | Yes | No | Yes | App functionality, Account management, Fraud prevention (doctor verification) |
| Health info (consultation details, clinical notes, prescriptions, reminders) | Yes | No | Yes | App functionality |
| Messages: in-app messages (consultation and peer chat) | Yes | No | Yes | App functionality |
| Photos (profile photo; images attached to a consultation; prescription photos) | Yes | No | Optional (Patient), Yes for prescriptions (Care) | App functionality |
| Files and docs (PDF attachments) | Yes | No | Optional | App functionality |
| Crash logs and diagnostics (app errors sent to our server) | Yes | No | Yes | App functionality (fixing faults) |
| Device or other IDs (push notification token) | Yes | No | Yes | App functionality (notifications) |
| Voice or video | No: calls are streamed live and never recorded or stored (processed ephemerally) | | | |
| Location, contacts, calendar, financial info, web history, installed apps | No | | | |

Ephemeral processing note: say "No" for audio/video only while calls stay
unrecorded, as the Privacy Policy states.

**Account deletion:**

- Patient app: Profile → **Delete Account** (and Profile → Privacy &
  Security) opens "Legal & your data" with *Delete my account* selected; one
  tap sends the request to the Data Protection Office (`POST
  /patients/me/data-requests`, type `DELETION`).
- Care app: doctors More → **Legal, privacy & account**; Peer Navigators
  Profile → **Legal, privacy & account**; both have *Request account
  deletion*, which opens the deletion form on the website.
- Web: https://afyamkononi.app/account-deletion works without the app
  (patients, doctors, Peer Navigators and guardians).
- What is deleted and what is kept: account and personal data are deleted;
  clinical records Kenyan law requires are kept (Privacy Policy and Data
  Retention Policy say so).

## 4. Store listing (manual)

- App icon 512 × 512 PNG, feature graphic 1024 × 500, at least 2 phone
  screenshots per app (screens without any real patient data).
- Short description (80 characters) and full description: no claims of
  diagnosis or cure, no "best/#1" claims, no medical-device claims; say that
  consultations are with KMPDC-licensed doctors and that the app is not for
  emergencies.
- Contact email and website: https://afyamkononi.app.

## 5. Open items before submitting

1. **Reviewer sign-in (blocker).** Patient sign-in always emails a one-time
   code, and doctors also use an authenticator code; Google's reviewers can
   receive neither, and Play rejects apps whose reviewers cannot get in. It
   needs a decision: for example, named review accounts (patient, doctor, Peer
   Navigator) whose code is a fixed value set in the server's environment,
   limited to those accounts, audited, and removed after approval.
2. **Battery exemption.** Google may refuse it; the fallback is in
   [PLAY_BATTERY_EXEMPTION_DECLARATION.md](PLAY_BATTERY_EXEMPTION_DECLARATION.md).
3. **Deploy first.** Publish the backend (legal documents 2.2, migration
   `20261222000026`) and the website before the apps reach reviewers, so the
   texts in the app and on the policy URL agree.
4. **Release.** Run *Google Play release bundle* on the merged commit, upload
   each `.aab` to the Internal testing track, then promote.
