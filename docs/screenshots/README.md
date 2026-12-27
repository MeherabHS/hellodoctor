# Screenshots

Captures of the shipping apps, linked from the main [README](../../README.md#screenshots). Replace
the file names below with real captures; the README picks them up by name.

## Rules

- Capture from a **current build** against a test or design-preview environment. Never use
  production data: no real patient names, phone numbers, records or messages.
- Phones: full-screen JPEG or PNG, light mode, English, status bar clean (full battery, no notifications).
- Web: 1440 × 900 PNG, browser chrome cropped.
- Do not add screenshots of features that are not live (for example payments while they are
  deferred), and never show star ratings or reviews.
- Optimise before committing (`pngquant` or WebP); keep each file under 500 KB.

## Files

| File | Screen | Status |
|---|---|---|
| `patient-home.jpg` | Patient Home | ✅ |
| `patient-prevention.jpg` | HIV Prevention & Sexual Health Education (Learn) | ✅ |
| `patient-find-doctor.jpg` | Find a Doctor | ✅ |
| `patient-chat.jpg` | Chat with a doctor | ✅ |
| `care-home.jpg` | Care app Home (doctor) | ✅ |
| `care-schedule.jpg` | Consultation schedule (10-minute slots) | ✅ |
| `care-appointments.jpg` | Appointments (today) | ✅ |
| `care-peer-home.jpg` | Care app Home (peer navigator) | ✅ |
| `doctor-web-dashboard.jpg` | Doctor Web dashboard (invented sample data) | ✅ |
| `doctor-web-chat.jpg` | Doctor Web patient chat (invented sample data) | ✅ |
| `admin-overview.jpg` | Admin programme dashboard (counts only, invented) | ✅ |
| `admin-verification.jpg` | Admin doctor verification | ✅ |

Phone captures are shown 180 px wide and web captures 400 px wide inside the README tables, each linked to the full-size file.
Re-encode before committing (this strips photo metadata), for example with Pillow:
`Image.open(src).convert("RGB").save(dst, "JPEG", quality=85, optimize=True)`.
