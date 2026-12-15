# YouTube Live Translate (Native macOS App)

[简体中文](README.md) | English

A ready-to-use macOS real-time bilingual subtitle and transcript app designed for watching English YouTube videos, with offline and free no-API-key translation options.

## Key Features

- **Offline English Speech Recognition**: Captures audio directly from your browser or system (no virtual audio driver like BlackHole needed) and transcribes English locally using an embedded offline speech model—no Siri/Dictation dependency and no 1-minute timeout.
- **5 Translation Engines (4 Completely Free, No API Key Required)**:
  1. **Apple Translation (Recommended)**: Uses macOS 15's built-in offline translation—free, fast, and no API key required.
  2. **Google Free Translate**: Public free endpoint with no API key required; smooth for conversational speech and long sentences.
  3. **MyMemory Free Translate**: Public free endpoint with no API key required; accurate for tech and domain terminology.
  4. **Argos Offline (OPUS-MT)**: Lightweight local offline model with ultra-fast response (~60 ms), works without internet.
  5. **DeepSeek API (Optional)**: Uses your own API key to translate with recent sentence context for natural idioms, jargon, and pronoun resolution.
- **Floating Bilingual Subtitle Overlay**: Translucent always-on-top bar that can be dragged below your YouTube video, with adjustable font size, opacity, and one-click lock (click-through).
- **Draggable Permission Bar**: Built-in drag handle so you can open System Settings and drag the app directly into the permission list.
- **Bilingual History & Export**: Keeps all recognized bilingual subtitles after pausing or finishing, with search, re-translate, copy, and export to `.md` notes or `.srt` subtitle files.

## Build Locally

```bash
# 1. Set up offline speech & translation environment (first time only)
chmod +x Scripts/setup_env.sh Scripts/build_app.sh
./Scripts/setup_env.sh

# 2. Build and package the macOS .app bundle
./Scripts/build_app.sh

# 3. Launch the app
open dist/YouTubeLiveTranslate.app
```

## Requirements

- macOS 14.0 or later (macOS 15.0+ required for Apple Translation)
- Xcode / Swift toolchain, Python 3.9+
