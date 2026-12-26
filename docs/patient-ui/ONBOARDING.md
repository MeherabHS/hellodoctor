# Patient onboarding: "In your hands"

Design 1 of four, chosen by the product owner on 2026-12-26. It replaces the
four picture slides of 2026-11-20. "Afya Mkononi" means "health in your hands",
so the guide holds each card of the Home screen on her palm and explains it.

## What the patient sees

1. **Welcome.** The sun rises over the savanna, she comes up from behind the
   hill, says "Karibu!" and has a card in her hand. Button: "Show me around".
2. **The tour.** The nine Home cards, in Home's own order and colours. The
   first is explained straight away. Tapping any card sends it into her hand
   and she explains it; "Next: ..." goes to the next card she has not explained.
   Explained cards get a red tick. After the ninth the button says "Finish".
3. **Ready.** Thumb up, "You're ready. Twende!", and "Get Started" opens Home.

EN | SW and Skip are on every screen. Android Back goes one screen back, and
leaves the app from the first.

It is shown once per patient account on the phone, right after signing in or
creating the account. The flag (`onboarding_seen_v1:<account>`) stays when the
patient signs out. Patients who saw the old slides have the flag already and
do not see the tour.

## How it is built

In `apps/mobile_patient/lib/features/onboarding/`:

| File | What it holds |
| --- | --- |
| `onboarding_page.dart` | The "seen" gate, the three screens, all movement |
| `onboarding_plan.dart` | Where everything goes on a phone of any size |
| `onboarding_scene.dart` | Sky, sun, land, acacias and the green hill, drawn in code |
| `onboarding_guide.dart` | Her two poses and how she nods, blinks and talks |
| `onboarding_parts.dart` | Bubble, cards, buttons, type |

The cards come from `homeTileRows` and `patientModules`, the same lists Home
uses, so a card that moves or changes its name there does so here too. A new
card also needs a sentence in `_explanation`.

**Her pictures** are made by `docs/design/onboarding-guide/make_guide.py` from
the Care app's first peer onboarding pictures (its `source` folder). `guide_palm` and `guide_thumb` are
the two poses; the `_face` files hold her lowered eyelids and the three other
shapes of her mouth. The places of those parts are in both the script and
`GuidePose`; a test compares the files with the app's numbers.

**Movement.** Each picture is laid over a net of points, and moving the points
turns her head or hand. Her lips follow the letters of the words as they
appear. Between two blinks nothing is drawn, to spare the battery. With
Android's "remove animations", and on weak phones, everything is still and all
words are there at once.

**Kept light for weak phones** (2026-12-26). Drawing a picture for the first
time is slow, and that used to happen while she was coming up. So she, her card
and her bubble are drawn once beforehand, hidden behind the gold button, and she
only starts moving after three finished frames. Her pictures are unpacked at the
size the phone needs, the thumb pose only after she has arrived. Below the hill
nothing is painted: the page itself has the hill's colour there. The scenery is
cut off at that line, or the rising sun would shine through the hill.

Until the phone has said whether the onboarding is due, the app's opening
picture stays, never a white page.

**Small phones and large text.** The page scrolls when it does not fit, and the
gold button stays in place. Tapping a card scrolls back up to her.

**TalkBack** reads the name and explanation of a card as soon as it is chosen,
whole, not word by word. She and the scenery are left out.

## Not checked yet

- A real phone.
- The Swahili sentences, by a fluent speaker (`onboarding*` in `app_sw.arb`).
