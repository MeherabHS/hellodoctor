# Google Play store listing

Text and graphics for the two store listings, in English. Paste each field
into Play Console → Grow users → Store presence → Main store listing. Rules
and form answers are in [../PLAY_STORE_SUBMISSION.md](../PLAY_STORE_SUBMISSION.md).

Policy limits checked for every text below: app name ≤ 30 characters, short
description ≤ 80, full description ≤ 4,000. There are no claims to diagnose,
cure or prevent disease, no "best" or "#1" claims, no ratings, no prices and
no medical-device claims. Each description says the app is not for
emergencies.

> **Confirm before publishing:** the last paragraph of each full description
> names who operates the app and who publishes it on Google Play (Circle
> Technology Ltd, the developer account). Make sure GHI agrees with this
> wording; a GHI authorisation letter on file helps if Google asks.

---

## Patient app: `app.afyamkononi.patient`

**App name** (11/30)

```
AfyaMkononi
```

**Short description** (78/80)

```
HIV prevention, peer support and doctor consultations in English and Kiswahili
```

**Full description**

```
AfyaMkononi brings HIV prevention, confidential support, trained peer navigators and doctor consultations together in one app, in English and Kiswahili. It is made for adults in Kenya (18 and over).

LEARN AND ASK
• Short guides on HIV prevention, PrEP, condoms, testing and healthy relationships
• Short videos and quizzes
• HIV Support Chat: ask a question anonymously and get an answer from a clinician

GET SUPPORT
• Peer Navigator Support: book a chat or call with a trained peer navigator for follow-up and encouragement
• Book a video or chat consultation with a doctor registered with the Kenya Medical Practitioners and Dentists Council (KMPDC)
• Consultations are free

STAY ON TRACK
• Reminders for medication, testing and appointments, at the times you choose
• Health records: prescriptions from your doctor and documents you upload, in one place
• A directory of youth-friendly health facilities and services
• Family profiles, so a parent or guardian can manage care for a child

PRIVACY
Your health information is encrypted in transit and is never sold or used for advertising. You can ask for a copy of your data, or for your account to be deleted, from inside the app or at afyamkononi.app/account-deletion. Notifications never show health details.

NOT FOR EMERGENCIES
AfyaMkononi does not replace emergency care. If you or someone else is in danger, call 999 or 112, or go to the nearest hospital.

AfyaMkononi is operated by Global Health Innovations (GHI). Research and Management Consultants Ltd (RMCL) is the technology partner, and Circle Technology Ltd publishes the app on Google Play.
Website: https://afyamkononi.app
```

---

## Care app: `app.afyamkononi.doctor`

**App name** (16/30)

```
AfyaMkononi Care
```

**Short description** (79/80)

```
For KMPDC-registered doctors and trained peer navigators working on AfyaMkononi
```

**Full description**

```
AfyaMkononi Care is the app for doctors and peer navigators who support patients on AfyaMkononi, a Kenyan health platform for HIV prevention and care. It works in English and Kiswahili.

Accounts are approved by the AfyaMkononi team. Doctors must hold a current registration with the Kenya Medical Practitioners and Dentists Council (KMPDC), which is checked before they can see patients.

FOR DOCTORS
• Today at a glance: upcoming, current and completed consultations
• Set your own hours in 10-minute slots and go online or offline
• Video and chat consultations, with the patient's consultation details before you start
• Send prescriptions to the patient's health records
• Answer anonymous health questions from the community
• Write educational articles for patients

FOR PEER NAVIGATORS
• Accept or decline support requests
• Chat or call with the young people you support, and follow up over time
• Refer someone to a doctor when they need clinical care
• Manage your availability

PRIVACY AND SAFETY
Patient information is encrypted in transit and shown only to the doctor or peer navigator the patient chose. Notifications never show health details. Calls are not recorded.

AfyaMkononi Care is not an emergency service.

AfyaMkononi is operated by Global Health Innovations (GHI). Research and Management Consultants Ltd (RMCL) is the technology partner, and Circle Technology Ltd publishes the app on Google Play.
Website: https://afyamkononi.app
```

---

## Shared fields

| Field | Value |
|---|---|
| Category | Medical |
| Tags | Health & fitness, Medical, Telehealth (pick the closest offered) |
| Contact email | info@rm-consultants.asia (the address on afyamkononi.app/contact) |
| Website | https://afyamkononi.app |
| Privacy policy | https://afyamkononi.app/privacy |

## Graphics

**Patient screenshots** (`patient-phone-1…6.png`) are the illustrated set
made on 2026-12-11: Kenyan illustrated scenes with the real app screens, using
the sample people Amina and Dr. Grace, inside the phone. They were copied as
they are from `Downloads\AfyaMkononi Play Store screenshots`. The 2026-12-10
ChatGPT drafts of the same scenes must not be used, because their phone
screens are invented (a different logo, star ratings, "Find Nearby Services"
with distances, a community feed).

**Everything else** is made by `tools/make_play_graphics.py` (in this folder)
from the app's launcher artwork and font, and the sample-content captures that
afyamkononi.app also uses (`apps/afyamkononi-website/assets/app`: fictional
people such as Dr. Grace, Amina Wanjiru and Neema K.). To rebuild them, run
`python docs/play-store/tools/make_play_graphics.py` from the repo root. It
needs Pillow, and it does not touch the patient screenshots.

| File | Size | Use |
|---|---|---|
| `graphics/patient-icon-512.png` | 512 × 512 | Patient app icon |
| `graphics/care-icon-512.png` | 512 × 512 | Care app icon |
| `graphics/patient-feature-1024x500.png` | 1024 × 500 | Patient feature graphic |
| `graphics/care-feature-1024x500.png` | 1024 × 500 | Care feature graphic |
| `graphics/patient-phone-1…6.png` | 1080 × 1920 | Patient phone screenshots: Healthcare in your hands, Find trusted doctors, Peer support that cares, Private support chat, Learn about your health, Stay on track |
| `graphics/care-phone-1…8-*.png` | 1080 × 1920 | Care phone screenshots: doctor home, appointments, patient details, availability, Q&A; peer navigator home, schedule, chat |

Upload the screenshots in the numbered order. Play shows the first three or
four in search results.

Captures left out of the Care set on purpose:

- `peer-02-requests`: shows patients aged "15–19", which contradicts the 18+
  target audience declared for the patient app.

Open points on the patient set before uploading:

1. **Screenshot 1, "Safe, friendly and easy support for young people".**
   Together with the teenage-looking characters, this can make Google treat
   the listing as aimed at children, which conflicts with the 18+ declaration
   (Families policy). Suggested change: "for young adults".
2. **Screenshot 4** shows "WhatsApp number coming soon" at the bottom of the
   support chat screen, a feature that is not live. Crop it out, or recapture
   once WhatsApp is live or removed.
3. Screenshot 2's caption ("compare options") is more general than the screen
   shown ("Consult a Doctor"). It is acceptable as is; "Book a video or chat
   consultation" would match the screen better.

The captures date from mid-November 2026. Before uploading, check each one
against the release build, and recapture any screen that has changed (same
file name, then run the script again). `docs/screenshots` is not used: those
captures show a team member's real name and photo and test data.
