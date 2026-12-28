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
| No restricted permissions or unjustified foreground services | the merged manifest must not contain screen capture (`mediaProjection`), phone/call/SMS/contacts/location/storage/all-files/media-library permissions, `QUERY_ALL_PACKAGES`, `USE_FULL_SCREEN_INTENT`, `USE_EXACT_ALARM`, overlay or accessibility. The one foreground service allowed is each app's own `CallService` with the type `microphone` (section 2). The Agora video SDK adds screen sharing and `READ_PHONE_STATE`; both app manifests remove them. |

`release-info.txt` in each run's artifact lists the final permissions.

## 2. Permissions and how to declare them

| Permission | App | Why | Play Console |
|---|---|---|---|
| `CAMERA`, `RECORD_AUDIO` | both | Video consultations (Agora); asked at runtime before a call | Nothing to declare |
| `POST_NOTIFICATIONS` | both | Consultation reminders, messages | Nothing to declare |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | both | One-tap "let app run in background" dialog | **Declare.** Text in [PLAY_BATTERY_EXEMPTION_DECLARATION.md](PLAY_BATTERY_EXEMPTION_DECLARATION.md). If Google refuses, remove the line from that app's manifest (steps in that file). |
| `SCHEDULE_EXACT_ALARM` | Patient | The patient's own medication and health reminders at the time they set | Nothing to declare (user-granted; only `USE_EXACT_ALARM` is restricted) |
| `RECEIVE_BOOT_COMPLETED`, `WAKE_LOCK`, `FOREGROUND_SERVICE` (no type) | both | Re-schedule reminders after restart; WorkManager background sync | Nothing to declare |
| `FOREGROUND_SERVICE_MICROPHONE` | both | Keeps the voice of a running call going when the person looks at another app | **Declare**, see below |
| `BLUETOOTH_CONNECT`, `MODIFY_AUDIO_SETTINGS`, network state | both | Call audio routing (headsets) | Nothing to declare |

### Foreground service: microphone (both apps)

Since 2026-12-28 a connected call shows a quiet "Call in progress" notification
(`CallService.java`). Without it, Android 16 silenced the microphone a few
seconds after the person opened another app (measured on an Android 16 emulator).

**Declare it before the first release that contains it**: Play Console, App
content, Foreground service permissions, `FOREGROUND_SERVICE_MICROPHONE`, once
per app. Google's list has no exact "video call" choice for the microphone, so
use the free-text field if the listed audio choice does not fit. Texts to use:

- **What it does:** "Keeps the user's voice in a video consultation they joined
  themselves while they briefly look at another app. It starts when the call
  connects, shows a notification that leads back to the call, and stops when
  the user leaves the call. Nothing is recorded or stored."
- **If it is interrupted or deferred:** "The other person can no longer hear the
  user in the middle of a medical consultation."
- **Video (one per app, about 30 seconds):** join a consultation, press Home,
  show the notification, open another app, tap the notification, end the call,
  show that the notification is gone. Use test accounts only, never a real
  patient.

If Google refuses, remove the two `FOREGROUND_SERVICE` lines and the
`CallService` entry from that app's manifest. Calls keep working, but the voice
stops while the app is in the background.

## 3. App content forms

**Privacy policy:** the URLs above.

**App access:** both apps need a sign-in, and every sign-in (patient,
doctor, Peer Navigator) needs an emailed 6-digit code. Reviewers use the
closed review accounts and the fixed code described in
[PLAY_REVIEW_ACCESS.md](PLAY_REVIEW_ACCESS.md), which also has the text for
the App access form.

**Ads:** No ads. **Advertising ID:** No. Neither app includes an ads or
analytics SDK; Firebase is used for push notifications only. Before
answering, confirm that `release-info.txt` lists no
`com.google.android.gms.permission.AD_ID`.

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
| Other info: date of birth, gender (Patient); date of birth, KMPDC number, specialty, qualifications (Care) | Yes | No | Yes | App functionality, Account management, Fraud prevention (doctor verification) |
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

- Patient app: Profile → **Privacy & Security** opens "Legal & your data";
  its last row, **Delete my account**, opens the request with deletion
  selected (moved one level down from Profile on 2026-12-22 so it is not
  tapped by accident); one tap sends the request to the Data Protection
  Office (`POST /patients/me/data-requests`, type `DELETION`).
- Care app: doctors More → **Legal, privacy & account**; Peer Navigators
  Profile → **Legal, privacy & account**; both have *Request account
  deletion*, which opens the deletion form on the website.
- Web: https://afyamkononi.app/account-deletion works without the app
  (patients, doctors, Peer Navigators and guardians).
- What is deleted and what is kept: account and personal data are deleted;
  clinical records Kenyan law requires are kept (Privacy Policy and Data
  Retention Policy say so).

## 4. Store listing

Texts and graphics are in [play-store/](play-store/README.md): app names,
short and full descriptions for both apps, the 512 × 512 icons, the
1024 × 500 feature graphics and the phone screenshots.

Play's screenshot rule: JPEG or 24-bit PNG, each side 320 to 3,840 px, and
the long side at most twice the short side. Raw captures from modern phones
(about 20:9) break the 2:1 limit, so the listing screenshots are placed on a
1080 × 1920 (9:16) canvas.

- Short description (80 characters) and full description: no claims of
  diagnosis or cure, no "best/#1" claims, no medical-device claims; say that
  consultations are with KMPDC-licensed doctors and that the app is not for
  emergencies.
- Contact email and website: https://afyamkononi.app.

## 5. Open items before submitting

1. **Reviewer sign-in.** Built (closed review accounts with a fixed code;
   [PLAY_REVIEW_ACCESS.md](PLAY_REVIEW_ACCESS.md)). Deploy the backend with
   migration `20261222000027`, then follow that page before each review.
2. **Battery exemption.** Google may refuse it; the fallback is in
   [PLAY_BATTERY_EXEMPTION_DECLARATION.md](PLAY_BATTERY_EXEMPTION_DECLARATION.md).
3. **Deploy first.** Done for legal documents 2.2: production served
   `DOCTOR_TERMS` 2.2 on 2026-12-14. Migration `20261222000027` still has to
   be deployed before the review accounts can be used.
4. **Release.** Run *Google Play release bundle* on the merged `main`
   commit; the last successful runs (2026-12-09) were on feature branches.
   Upload each `.aab` to the Internal testing track, check it on a phone, then
   create the production release. Organisation accounts can go straight to
   production; use a staged rollout for later updates.
