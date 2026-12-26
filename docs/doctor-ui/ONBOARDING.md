# Doctor and Peer Navigator onboarding (one screen each)

Product owner, 2026-12-26: "straightforward, not like the patient app". It
replaces the four picture slides of 2026-11-20 in both roles.

## What they see

One screen and one button, in the look of the Patient app's onboarding: the sun
comes up over the savanna and a colleague comes up from behind the green hill.
Below, a welcome, one sentence, and three things the app does with the pictures
and names they have in the app:

| Doctor | Peer Navigator |
| --- | --- |
| Availability | Schedule & Availability |
| My Appointments | Support Requests |
| Open questions | Chats |

**Get Started** opens Home. EN | SW is in the sky. There is no Skip: the button
does the same. The words are there from the first frame, and after a second
nothing moves any more. With Android's "remove animations", and on weak phones,
nothing moves at all.

## When it shows

Once per approved account on a phone, after the verification gate: at the first
login, or the first launch after the account is approved (product owner,
2026-11-20). Doctors awaiting verification do not see it.

- The flag is `onboarding_seen_v1:doctor:<account>` or `onboarding_seen_v1:peer:<account>`
  (`onboardingSeenKey`). A second person on the same phone still sees it, and
  signing out does not show it again. Whoever saw the slides has the flag
  already and does not see this screen.
- Until it is known whether it is due, the app's opening screen stays; a
  returning user gets Home straight away. A storage error counts as "seen".
- The battery and notification questions wait until it is closed.

## How it is built

In `apps/mobile/lib/features/onboarding/`:

| File | What it holds |
| --- | --- |
| `account_onboarding_gate.dart` | When it shows |
| `role_welcome_page.dart` | The screen, for both roles |
| `savanna.dart` | Sky, sun, land, acacias and the green hill, drawn in code |
| `doctor_onboarding_page.dart`, `peer_onboarding_page.dart` | Words and picture of each role |

`savanna.dart` is a smaller copy of the Patient app's scene; the two apps share
no package. The two people are the Patient app's `doctor_consult_hero` and
`peer_navigator_hero`, with the faint specks around them removed. The words are
`doctorWelcome*`, `peerWelcome*` and `welcomeStart` in the ARB files.

The slides' pictures are in the git history; the peer ones are also in
`docs/design/onboarding-guide/source`, from which the Patient guide is made.

## Not checked yet

- A real phone.
- The Swahili sentences, by a fluent speaker.
