# Showcase

Shows the Patient app and the Care app (once as a doctor, once as a peer
navigator) side by side in one Android emulator, with an invented clinic day
that all three share. No real person, record or service is involved, and the
only things that need the internet are the health videos, which open in YouTube.

On the presenting PC it lives in `%USERPROFILE%\AfyaMkononi-Showcase`, with two
Desktop shortcuts: open, and start over. A story older than three hours starts
over by itself, because its visits are set around the clock.

| File | What it is |
| :--- | :--- |
| `Showcase.cmd` | The double-click: demo server, phone, three apps. `Showcase.cmd -Reset` puts the story back, `-Stop` closes everything. |
| `Start-Showcase.ps1` | What the double-click runs. |
| `demo_server.py`, `content.py` | The stand-in for the backend, on 127.0.0.1:8787 only. State is in memory. |
| `media/`, `make_media.py` | Portraits cropped from the apps' own artwork, a sample prescription and lab form. |
| `test_demo_server.py` | Walks the story: `python tools/showcase/test_demo_server.py`. |

The apps are the real ones, started from `lib/dev/showcase_main.dart` and built
by `.github/workflows/showcase-apks.yml` under their own ids
(`app.afyamkononi.demo.*`), so they never replace the real apps. They refuse to
start against any server except the emulator's own computer. Only the picture
in a video call is drawn, because a real call needs the paid video service.

People: Amina Wanjiru (patient), Dr. Grace Otieno (doctor), Joy Atieno (peer
navigator). Everyone else answers by themselves after a few seconds. After
logging out, any email address, password and six digits sign in again; in the
Care apps an address with "peer" in it signs in as the peer navigator.
