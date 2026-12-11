<p align="center">
  <img src="android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="112" alt="Vidora icon">
</p>

<h1 align="center">Vidora</h1>

<p align="center">
  Download videos and music from YouTube, Instagram, Facebook, TikTok and 1000+ sites,<br>
  and save WhatsApp statuses. Everything runs on your phone: no servers, no ads, no account.
</p>

<p align="center">
  <a href="../../releases/latest"><b>⬇ Download the latest APK</b></a>
</p>

---

## Features

**Downloading**
- Share a link from any app → **Share → Vidora** → pick a quality, or let it start with your default.
- Paste a link or copy one: Vidora notices it and offers to download.
- Every quality up to 4K, plus **MP3** (with cover art and title) and **M4A** audio.
- **Download only part** of a video: type exact start and end times.
- **Subtitles**: pick a language; they're embedded in the video (and shifted correctly for clips).
- **Playlists and channels**: choose which videos, see estimated total sizes.
- Background download queue with pause / resume / retry, Wi-Fi-only mode and 1–3 parallel downloads.

**Library**
- Search, filter (videos / audio), sort, multi-select delete.
- Built-in player with background audio for music.
- Storage tools: free space, delete all audio, delete downloads older than 30 days.

**Photos**
- Share an Instagram, X, TikTok or Pinterest post with pictures: tick the ones you want and save them to Pictures/Vidora.

**WhatsApp status saver**
- See the photo and video statuses you've watched, save them to the Gallery, share them.
- Works with WhatsApp and WhatsApp Business. Asks once for access to the statuses folder only.

**App**
- English and Arabic (full right-to-left), light / dark / system theme.
- The download engine ([yt-dlp](https://github.com/yt-dlp/yt-dlp)) updates itself daily, so sites keep working.

## Install

1. Download `Vidora-x.y.z.apk` from [Releases](../../releases/latest)
   (use the `old-phones` file only if the normal one says "App not installed").
2. Open it on your phone and allow installing from this source when Android asks.
3. Play Protect may warn that the app is unknown (it isn't on the Play Store): **More details → Install anyway**.

Requires Android 7.0 or newer.

## Build from source

Requirements: Flutter 3.35+, JDK 17 or 21, Android SDK.

```bash
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
```

Release signing: create `android/key.properties` pointing at your own keystore
(see [Flutter's guide](https://docs.flutter.dev/deployment/android#sign-the-app)).
Without it, release builds are signed with the debug key.

## How it works

| Part | Where |
|---|---|
| UI (Flutter) | `lib/` |
| yt-dlp + ffmpeg on the phone, via [youtubedl-android](https://github.com/yausername/youtubedl-android) | `android/.../Ytdl.kt` |
| Background download queue (foreground service) | `JobManager.kt`, `DownloadService.kt` |
| Saving to Movies / Music / Pictures (MediaStore) | `MediaSaver.kt` |
| Subtitles for trimmed clips | `ClipSubtitles.kt` |
| WhatsApp statuses (Storage Access Framework) | `StatusSaver.kt`, `lib/pages/status_page.dart` |

## Disclaimer

Vidora is a tool. Downloading content may be against a website's terms of service or copyright law
where you live. Only download what you own or have permission to save. The authors are not
responsible for how the app is used. Vidora is not affiliated with YouTube, Google, Meta, WhatsApp
or TikTok.

## License

Copyright © 2026 Ali Haidar Farhat.

Vidora is **free**. The only official source is this repository: if someone asks you to pay
for Vidora, it isn't from me. Modified versions must not use the Vidora name or icon or
claim to be the official app.

Licensed under [GPL-3.0](LICENSE). Built on [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense),
[youtubedl-android](https://github.com/yausername/youtubedl-android) (GPL-3.0) and
[FFmpeg](https://ffmpeg.org) (GPL).
