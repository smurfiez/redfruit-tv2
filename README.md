# Redfruit TV2

**Short dramas on the big screen, with your phone as the remote.**

Redfruit TV2 is an Apple-TV-style app for Android TV boxes and projectors.
Browse and search short dramas, pick up where you left off, and use your phone
to find something to watch without typing on a TV remote.

> **Unofficial app.** This is an educational, personal-study project. It is not
> affiliated with, endorsed by, or sponsored by Hongguo or any related entity.
> See [`NOTICE.md`](NOTICE.md) for the full disclaimer and attribution.

## What you can do

- **Browse** a Home feed with live previews, Discover categories, and Rankings.
- **Search** by typing on the TV, or scan a QR code and search from your phone.
- **Phone remote** - results show up on your phone; tap a drama and it starts
  playing on the TV.
- **Keep watching** - progress is remembered per episode, and Home offers to
  resume where you stopped.
- **Favorites and history** - saved on the device, and synced to the cloud when
  you sign in.
- **QR sign-in** - scan once with the Hongguo mobile app to load cloud
  favorites, cloud history, and upcoming reservations.
- **A real player** - seek, previous/next episode, quality selection, rotation,
  danmaku, and auto-play of the next episode.
- **Make it yours** - five themes (Midnight, Daylight, Warm Paper, Forest, Deep
  Sea), three glass styles, and 中文 ↔ English.
- **Phone layout included** - on a phone the app switches to a touch-friendly
  layout with its own tab bar.
- **Runs on old hardware** - Android 7.0 (API 24) and 32-bit ARM boxes are
  supported, which covers most cheap projectors and TV sticks.

## What you need

- An Android TV box or projector on **Android 7.0 (API 24) or newer**.
- A network connection.
- Optional: a phone on the same Wi-Fi to use as a remote.
- Optional: a Hongguo account for cloud sync.

## Install

1. Get the APK onto your device: `app-armeabi-v7a-exo-release.apk`.
2. Install it - over USB debugging:

   ```bash
   adb install -r app-armeabi-v7a-exo-release.apk
   ```

   or copy it to the box and open it with a file manager (allow "install
   unknown apps" when asked).
3. Open **Redfruit TV** from the Android TV launcher.

If video stutters or stays black on a very old box, install the `mpv` build
instead (`app-armeabi-v7a-mpv-release.apk`). It installs alongside the main app
as `com.redfruit.tv2.mpv`.

## Getting around

- Use the D-pad: arrows to move, `OK` to select, `BACK` to go back.
- The main tabs are **Home**, **Discover**, **Rankings**, **Search**, and
  **Library**, with **Account** and **Settings** reachable from the shell.
- In **Settings** you can change the theme, glass style, and language, or turn
  on the optional FPS counter.

### Use your phone as a remote

1. On the TV, open **Search**.
2. Scan the QR code with your phone (same Wi-Fi network).
3. Search on the phone, scroll the results, and tap a series - it plays on the
   TV while the TV stays where it is.

### Sign in

Open **Account**, choose sign-in, and scan the QR code with the Hongguo mobile
app. Signing out leaves local favorites and watch history untouched.

## Troubleshooting

- **Nothing loads, or you see codes like `10001`, `10002`, `110001`** - the
  online service has probably changed or is limiting requests. Wait a little
  and retry, or update to a newer version of the app.
- **HTTP 429 / too many requests** - you have been rate limited; give it time.
- **Posters are missing but video plays** - check your network connection.
- **Video stutters or is black on an old box** - try the `mpv` build.
- **The phone remote page will not open** - make sure phone and TV are on the
  same Wi-Fi (guest networks often block device-to-device traffic).

## Privacy

- Favorites, watch history, and settings are stored on your device.
- On first launch the app registers an anonymous device identity with the
  service so it can request streams.
- Cloud data (favorites, history, reservations) is only used when you sign in.

## About

Redfruit TV2 is an unofficial, educational client for watching short dramas on
Android TV. The interface is Flutter; protocol, signing, and stream resolution
live in a Rust engine. Playback ships with two engines — Media3/ExoPlayer and
libmpv (MPV) — both bundled in each APK and selectable at runtime in
Settings, each with Auto / Hardware / Software video decoding; the phone layout doubles as a LAN remote.

It targets Android 7.0 (API 24) boxes and ships separate 32-bit and 64-bit APKs.
It is not affiliated with or endorsed by the service it talks to; see
[`NOTICE.md`](NOTICE.md) for attribution and the full disclaimer.

Licensed under **GPL-3.0-only**.

## For developers

```bash
cargo test --workspace                 # Rust tests (offline fixtures)
cargo clippy --workspace --all-targets -- -D warnings

cd app                                # Flutter checks
flutter gen-l10n && flutter analyze && flutter test

# Verified Android 7 release APKs (32-bit + 64-bit); ExoPlayer and MPV are
# both bundled in each APK and selectable in Settings.
bash scripts/build_android.sh --abi all
```
