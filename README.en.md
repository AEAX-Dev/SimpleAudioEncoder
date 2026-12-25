# SimpleAudioEncoder

[日本語](README.md) | English

A lightweight app for lossless audio encoding and metadata editing, currently available for macOS. The macOS version is built with Swift and SwiftUI, with no third-party dependencies.

Convert WAV to ALAC or FLAC, compress DSF to WavPack, and edit audio file metadata in one simple native app.

It also supports AI-assisted metadata lookup, JSON-based metadata editing, and a custom lightweight FLAC encoding mode.

No external commands such as `ffmpeg` or `flac`, and no third-party libraries are used. Everything runs solely on standard OS frameworks and built-in encoders.

---

## Features

- **Lossless Encoding (WAV → ALAC / FLAC)**
  - Converts WAV files to ALAC (`.m4a`) or FLAC (`.flac`), embedding metadata during encoding.
  - Standard FLAC outputs 32-bit integer WAV files as 24-bit FLAC. If you want to compress 32-bit integer WAV while preserving 32-bit precision, use ALAC or **FLAC for Audio** described below.

- **Metadata Editing**
  - Batch-edit metadata (title, artist, album, etc.) for WAV / FLAC / ALAC / DSF / WavPack files in a single table view.
  - Performs fast in-place updates whenever possible instead of rewriting the entire file, keeping edits quick even for large audio files.
  - Export and import metadata in JSON format, or edit JSON directly and apply it back to your files.

- **Automatic Metadata Lookup (Music Database + AI)**
  - Identifies albums from track counts, track durations, and minimal existing info, then fills in metadata for the whole album. You can configure preferences such as track title language and numbering format in Settings.
  - Some albums may not be identified automatically.
  - Requires a Gemini API key, which can be obtained with a Google account. Usage fees depend on the selected model and your Google plan.

## Unique Features

- **AI Request JSON Generation**
  - Generates a JSON template for asking an external AI (such as Gemini or ChatGPT) to fill in missing metadata. Paste the completed JSON back into the app to apply it to your album.

- **FLAC for Audio**
  - A custom FLAC encoding mode designed to keep playback decoding as light and simple as possible.
  - Avoids LPC (Linear Predictive Coding) and stereo decorrelation to minimize decoding workload and processing jitter on playback devices.
  - Produces 100% standard-compliant FLAC files, at the trade-off of slightly larger file sizes than standard FLAC.
  - Supports 32-bit integer WAV files and encodes them as 32-bit FLAC.

- **DSF Compression**
  - Losslessly compresses DSF (DSD) files into WavPack 5 format (`.wv`), with metadata embedded.

---

## Requirements

- **macOS 14.0 (Sonoma)** or later (Apple Silicon / Intel)

---

## Installation

1. Download the latest release (`.dmg` or `.zip`) from the GitHub [Releases page](https://github.com/AEAX-Dev/SimpleAudioEncoder/releases/latest).
2. Copy `SimpleAudioEncoder.app` into your `Applications` folder and launch it.

---

## Usage

1. Drag and drop audio files (`.wav` / `.flac` / `.m4a` / `.dsf` / `.wv`) into the window.
2. Edit metadata in the **File Info** tab. Right-click options such as "Apply to All Tracks" and automatic track numbering are also available.
   - Use **Auto-Fetch Metadata (AI)** to identify the disc and fill in missing fields automatically (save your Gemini API key in Settings beforehand).
   - If the disc cannot be found or you prefer another AI, click **Copy AI Request JSON**, have your AI fill in the blanks, and paste the result into the **Metadata (JSON)** tab to apply it.
3. Run the desired action:
   - **Apply to Files**: Writes edited metadata directly back to the loaded files without re-encoding or degrading audio quality.
   - **Encode**: Choose the output format and destination folder to convert files (WAV → ALAC / FLAC / FLAC for Audio, DSF → WavPack).

---

## Building from Source

### Using Xcode

1. Open `SimpleAudioEncoder.xcodeproj` in Xcode.
2. Select the `SimpleAudioEncoder` scheme and build/run (`⌘R`).

### Using the Command Line

```bash
xcodebuild -project SimpleAudioEncoder.xcodeproj -scheme SimpleAudioEncoder -configuration Release build
```

### Tests

```bash
swift test
```

> **Developer note**: The execution log panel at the bottom is hidden by default. To build with it visible, set `AppFeatures.isLogDisplayEnabled` to `true` in `SimpleAudioEncoderApp.swift`.

---

## Notes & Disclaimer

- When using automatic metadata lookup, your music file metadata is sent to a music database (MusicBrainz) and an AI service (Gemini). Audio data itself is never uploaded.
- Automatic metadata lookup uses your own API key, so any token usage and charges are your responsibility. A typical lookup is expected to use around 5,000 tokens, but the author assumes no responsibility for unexpected token consumption or charges. Using the free tier is recommended.
- **Apply to Files** modifies existing audio files directly (via in-place update or file rewrite).
- Always back up important audio files beforehand in case of unexpected issues or mistakes.
- The author assumes no responsibility for any loss or unintended modification of metadata, file corruption, or any other damages resulting from use of this app. This software is provided "AS IS" under the MIT License without warranty of any kind.

---

## License

This project is licensed under the [MIT License](LICENSE).
