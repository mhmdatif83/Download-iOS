# Nazzel for iPhone · نزّل

A native iPhone app for downloading video and audio from YouTube, TikTok, Instagram, Facebook,
X and the other sites [yt-dlp](https://github.com/yt-dlp/yt-dlp) supports, plus any direct file
link. Arabic and English, light and dark, in the look of the
[Nazzel desktop app](https://github.com/ahmed-el5hatib/nazzel).

- **Pick the quality**: every resolution the iPhone can play (up to 1080p on YouTube), or sound only (M4A).
- **Playlists, channels and multi-video posts**: tick the items you want, one quality for all.
- **A queue** with pause, resume (it continues from where it stopped), retry and search
  (Arabic matching: "محاضره" finds "محاضرة").
- **Finished files** play inside the app, go to Photos, or anywhere through the Share sheet. They
  are also in the Files app under **On My iPhone › Nazzel**.
- **Accounts**: sign in to Instagram, Facebook, TikTok, X or YouTube inside the app for videos
  that are hidden from visitors. The cookies stay on the phone.

## How it works

yt-dlp is a Python program, so the app carries Python with it (the official CPython build for
iOS) and runs yt-dlp in its own process. Two things the desktop relies on do not exist on iPhone,
and the app replaces them:

- **YouTube's JavaScript challenges**: yt-dlp runs its solver script in Deno or Node; an iPhone
  app cannot start another program. `app/nazzel_jsc.py` hands the same script to
  **JavaScriptCore**, the engine iOS already has, through its C interface.
- **ffmpeg**: high-quality YouTube and Instagram videos come as separate picture and sound
  streams. The app downloads both and joins them with Apple's **AVFoundation**, without
  re-encoding. It only picks formats the iPhone can play (H.264/HEVC video, AAC audio).

## Install it (Windows, no Mac needed)

Apple does not allow video downloaders in the App Store, so the app is installed from your PC
with **Sideloadly** and your Apple ID.

1. On the PC, install **iTunes** and **iCloud** from Apple's website (the versions from
   apple.com, *not* the Microsoft Store ones). Sideloadly needs them to talk to the iPhone.
2. Install **Sideloadly** from https://sideloadly.io.
3. Download **Nazzel.ipa** from this repository's **Releases** (the "Nazzel for iPhone" release).
4. Connect the iPhone with a cable and tap **Trust** on the phone.
5. Open Sideloadly, drag **Nazzel.ipa** into it, type your Apple ID, press **Start** and sign in
   when asked.
6. On the iPhone: **Settings › General › VPN & Device Management**, tap your Apple ID, **Trust**.
7. On iOS 16 and later, turn on **Settings › Privacy & Security › Developer Mode** and restart
   when asked (once).

**With a free Apple ID the app stops opening after 7 days.** Your downloads stay. Install the
same `.ipa` again with Sideloadly (step 5) to renew it; Sideloadly can also renew automatically
over Wi-Fi while the PC is on.

## Sending links from other apps

The app has the address scheme `nazzel://add?url=…`. To get **Nazzel** in the Share sheet of the
YouTube, TikTok or Instagram app, make a Shortcut once:

1. Open **Shortcuts**, tap **+**.
2. Tap the **(i)** button and turn on **Show in Share Sheet**; set it to receive **URLs** and **Text**.
3. Add the action **URL** with the text `nazzel://add?url=` followed by the **Shortcut Input**
   variable, then **Open URLs**.
4. Name it **نزّل**.

Now Share › نزّل opens the app with the link and shows the quality choices.

## Good to know

- **Leaving the app pauses downloads** after about half a minute (an iPhone rule). Coming back
  continues them from where they stopped. A switch in Settings keeps the screen on meanwhile.
- **Some videos need you to sign in**, Instagram and Facebook especially. Settings › Accounts.
- **Google may refuse sign-in inside apps**; YouTube rarely needs it.
- **No 4K on YouTube**: above 1080p YouTube only offers VP9/AV1 streams, which the iPhone cannot
  join without ffmpeg.
- **Sites change**: each build takes the newest yt-dlp. If a site stops working, rebuild
  (Actions › Build iPhone app › Run workflow) and install the new `.ipa`.

## Building

Every push to `main` builds on GitHub's Macs (`.github/workflows/build.yml`):

- **Build Nazzel.ipa** makes the unsigned app and publishes it as the `latest` release.
- **Self-test in the iPhone simulator** starts the app with `--selftest`: Python and yt-dlp start,
  JavaScriptCore runs, a YouTube video downloads as picture + sound and is joined, a direct file
  downloads.

`scripts/prepare.sh` fetches what is not in the repository (Python for iOS, yt-dlp, the project
file via XcodeGen), so on a Mac: `./scripts/prepare.sh && open Nazzel.xcodeproj`.

| | |
| --- | --- |
| `app/nazzel_engine.py` | probe, choose formats, download, progress, cancel |
| `app/nazzel_jsc.py` | YouTube's challenges solved with JavaScriptCore |
| `Nazzel/Python/PythonBridge.c` | starts the embedded Python, calls into it from any thread |
| `Nazzel/Engine/` | queue, joining with AVFoundation, sign-in cookies |
| `Nazzel/UI/` | the screens |

## Licence

MIT, like the desktop app. yt-dlp is Unlicense; Python is PSF; the fonts are SIL OFL.
Download only what you have the right to download.
