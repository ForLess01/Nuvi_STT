<p align="center">
  <img src="docs/assets/cover.png" alt="Nuvi. Speak. Let go. Keep writing. On-device dictation for macOS." width="100%">
</p>

<p align="center">
  <a href="https://github.com/ForLess01/Nuvi_STT/releases/latest"><img src="https://img.shields.io/github/v/release/ForLess01/Nuvi_STT?label=release&color=B89BFF&labelColor=0F1116" alt="Latest release"></a>
  <a href="https://github.com/ForLess01/Nuvi_STT/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ForLess01/Nuvi_STT/ci.yml?branch=main&label=tests&labelColor=0F1116" alt="Tests"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-B89BFF?labelColor=0F1116" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-B89BFF?labelColor=0F1116" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-B89BFF?labelColor=0F1116" alt="MIT license"></a>
</p>

# Nuvi

Nuvi lives in the menu bar of your Mac and writes what you say where the cursor is.
Hold a shortcut, speak, let go: the text appears in the app you were already using.
Your voice is transcribed on the Mac and never sent anywhere.

It is a native app in Swift, AppKit, SwiftUI and Metal, with no Electron or Python.

[Install](#install) · [First dictation](#first-dictation) · [Features](#features) · [Models & privacy](#models--privacy) · [Contributing](#contributing)

<p align="center">
  <img src="docs/assets/demo.gif" alt="The pill listens, transcribes and inserts a sentence in a document" width="80%">
</p>

## Install

**Requires macOS 26 or later and Apple Silicon.**

```bash
brew tap ForLess01/tap
brew install --cask nuvi
```

> [!IMPORTANT]
> The documented Homebrew distribution is **not notarized**. macOS may block
> first launch. Review the source and release you are installing before allowing
> it through macOS Privacy & Security; do not disable Gatekeeper globally.

Models are downloaded separately when needed. Allow time and an internet
connection for the selected engine's initial setup; the app download does not
include speech models. Prefer a source build? See [development](docs/development.md).

## First dictation

1. Open Nuvi and click its menu-bar icon; it does not use a Dock window.
2. Allow **Microphone**, **Speech Recognition** for Apple's engine, and
   **Accessibility** for insertion into other apps. Finish any requested model setup.
3. Focus an editable field, press **⌥ Space**, speak, then press it again to finish.
   Prefer hold-to-record? Set a push-to-talk shortcut in Settings.

| Shortcut | Action |
| --- | --- |
| **⌥ Space** | Toggle dictation |
| **Your push-to-talk shortcut** | Hold to record, release to finish |
| **⌥⇧K** | Cycle mode |
| **Esc** | Cancel recording |

Shortcuts are customizable in **Settings → Configuration → Keyboard Shortcuts**. Use
a key with ⌘, ⌥ or ⌃, a function or page key, or modifiers alone such as `fn`.
The interface supports English and Spanish.

<details>
<summary><strong>Permissions & insertion troubleshooting</strong></summary>

Open **System Settings → Privacy & Security** to review Nuvi's access:

| Permission | Used for |
| --- | --- |
| Microphone | Recording your voice |
| System Audio Recording | Transcribing what the Mac plays, only if you choose the system audio or an app |
| Speech Recognition | Authorizing Apple's speech engine |
| Accessibility | Inserting text into the focused application |

Without Accessibility access, Nuvi types the text without being able to check it
and asks for the permission. When it does not recognize the focused field, it
leaves the text on the clipboard and says so. The pill distinguishes **Inserted**
from **Copied** without showing the transcript, and failures end with a code such
as `NUVI-O01`. LIVE insertion is Beta: unsupported or secure fields
fail closed rather than forcing text into them.

After rebuilding from source, a changed signing identity can affect permissions.
See the [signing notes](docs/development.md#signing--local-installation).

</details>

## Features

<p align="center">
  <img src="docs/assets/menu.png" alt="The menu bar popup: dictation, modes and recent transcriptions on one page, quick settings on the other" width="80%">
</p>

| Dictate | |
| --- | --- |
| **Push to talk or toggle** | Hold a shortcut and let go to finish, or dictate hands-free. |
| **Modes** | Change how the text is written with one click, or on its own per app: as you say it, a chat message without the final period, a search, a list item, uppercase, or your own. |
| **Vocabulary & history** | Replace words that are always heard wrong. Copy or insert recent transcriptions again. |
| **Live & translation · Beta** | Write the text while you speak, or translate it with Apple's Translation framework. |

| Listen | |
| --- | --- |
| **Any input** | Choose any device by its own name, or transcribe what the Mac or a single app is playing (a call, a video, a voice note) with no extra drivers. |
| **Long recordings** | With Parakeet, a talk, a call or a podcast is transcribed while it plays, however long it is. A timer can show the time or end the dictation. |
| **Audio ducking** | Other sound fades out gently while you speak and comes back when you finish. |

| See | |
| --- | --- |
| **Ferrofluid** | A real fluid simulation driven by your voice: eight pitch bands power eight magnets that pull and stretch a pool of black liquid. A second style raises magnetic spikes, like the one on the cover. |
| **As visible as you want** | A dark Liquid Glass pill that you can place anywhere, a status in the menu bar, or neither. |

## Models & privacy

<p align="center">
  <img src="docs/assets/models.png" alt="The Models Library compares accuracy, speed and memory of each model" width="80%">
</p>

Transcription runs on-device. **On-device does not mean network-free setup:**
model downloads, translation language assets and update checks may need a connection.
Offline dictation depends on having compatible assets installed for your chosen
engine and language.

<details>
<summary><strong>Choose an engine</strong></summary>

| Preference | Implementation | Notes |
| --- | --- | --- |
| **SpeechAnalyzer** · default | Apple's `SpeechAnalyzer` and `SpeechTranscriber` | Language availability depends on supported locales and installed Apple speech assets. |
| **Auto** | SpeechAnalyzer with WhisperKit fallback | May need assets for either engine. |
| **WhisperKit** | Whisper models through CoreML | Select and manage models in the Models Library. One dictation lasts up to an hour, then it ends and is delivered. |
| **Parakeet** | NVIDIA Parakeet TDT, and Moondream's Parakeet Ultra based on it, through FluidAudio | Activating a Parakeet model selects this engine. It detects the language by itself; v2 only understands English. **Ultra** is the recommended one. |

Engine and model changes apply to the next dictation. An active recording keeps
its original configuration. The accuracy, speed and memory in the library were
[measured](docs/development.md#measuring-the-models) with Nuvi, with the same
recordings for every model. Your voice, microphone and Mac will give others.

</details>

<details>
<summary><strong>History, translation & network activity</strong></summary>

- **History is enabled by default.** Recent Transcriptions lets you recover, copy
  or insert results. History controls let you opt out of storing new dictation.
  The standard bundle stores its local history at
  `~/Library/Application Support/com.nuvi.app/history.json`. Text dictated into a
  password field is never stored.
- **The history can delete itself.** In **Settings → History**, choose every
  hour, 24 hours, 7 days or 30 days. When the oldest text reaches that age, all
  of the history is deleted, without going through the Trash. Off by default.
  A history file of an older version that Nuvi had already moved to the Trash
  stays there until you empty it.
  Copies made by Time Machine or another backup are out of Nuvi's reach.
- **Translation is optional and Beta.** Output can remain in the original
  language or target English (US), English (UK), Portuguese (Brazil), Spanish,
  French, German or Italian. Supported pairs and downloaded language assets
  depend on Apple's framework.
- **Models are local after download.** Availability and preparation differ by
  engine; selecting a model is not proof that it is ready for offline use.
- **Update checks contact GitHub for release metadata**, never your recordings
  or transcriptions. An update is downloaded only when you choose **Update & Restart**.

</details>

<details>
<summary><strong>Update Nuvi</strong></summary>

Nuvi checks for stable releases on startup and every 12 hours, with throttling
across restarts. **Settings → Configuration → Updates** shows the installed and
available versions, last check and manual refresh. Notifications are optional;
the Settings notice remains available if macOS blocks alerts.

From 2.4.0 on, **Update & Restart** downloads the release, verifies its checksum and
signer, keeps a rollback copy and relaunches Nuvi.

To upgrade a Homebrew installation:

```bash
brew update
brew upgrade --cask nuvi
```

</details>

## Contributing

Bug reports, ideas and pull requests are welcome. Start with the
[contributing guide](CONTRIBUTING.md); to build and test Nuvi you need a Mac with
Apple Silicon, macOS 26 and Xcode.

| Looking for… | Start here |
| --- | --- |
| Building, architecture, tests and engine probes | [Development guide](docs/development.md) |
| What changed in each version | [Release notes](docs/releases/) |
| Packaging, signing and publishing | [Release guide](docs/releasing.md) |
| Images of this page | [Asset guide](docs/assets/README.md) |

## License

Nuvi is available under the [MIT License](LICENSE). It uses
[WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT) and
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0). The speech
models are downloaded from their authors and keep their own licenses.
