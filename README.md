# Nuvi

<p align="center">
  <img src="docs/assets/brand/cover.png" alt="Nuvi — native on-device dictation for macOS" width="100%">
</p>

**Speak. Release the shortcut. Keep writing.**

Nuvi lives in your Mac's menu bar and turns speech into text at the cursor. Hold a
push-to-talk shortcut or toggle dictation, watch a simulated ferrofluid react to your voice
in a dark glass pill, and continue in the app you were already using.

Native Swift, AppKit, SwiftUI and Metal — no Electron or Python runtime.

[Install](#install) · [First dictation](#first-dictation) · [Models & privacy](#models--privacy) · [Development](docs/development.md) · [Release notes](docs/releases/)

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

## Made for dictation on your Mac

| Feature | What it does |
| --- | --- |
| **Toggle or push to talk** | Dictate hands-free, or hold a shortcut and release to finish. |
| **Audio ducking** | Smoothly lower output audio while recording and restore it on stop; enabled by default. |
| **On-device engines** | Choose Apple SpeechAnalyzer, WhisperKit or Parakeet in the Models Library. |
| **Long recordings** | With Parakeet, a talk, a call or a podcast is transcribed while it plays, however long it is. The pill can show the listening time, or a countdown that ends the dictation. |
| **A visible—or quiet—interface** | Dark Liquid Glass pill and menu-bar status, with independent visibility controls. |
| **Any audio input** | Choose any input device by its own name, or transcribe what the Mac or a single app is playing (a call, a video, a voice note) with no extra drivers. |
| **Simulated ferrofluid** | A real fluid simulation driven by the sound itself: eight pitch bands power eight magnets that pull and stretch a pool of black liquid, a whisper as much as a song, and silence gathers it again. A second style raises magnetic spikes. |
| **Menu bar popup** | Start or stop dictation, switch modes, copy recent transcriptions and change everyday settings. |
| **LIVE & translation · Beta** | Insert text progressively or translate output with Apple's Translation framework. |
| **Modes** | Change how the text is written with one click in the menu bar, or on its own per app: as you say it, a chat message without the final period, a search, a list item, uppercase, or your own. |
| **Your writing workflow** | Recent transcriptions and vocabulary replacements. |

<details>
<summary><strong>Watch Nuvi in action</strong></summary>

<p align="center">
  <img src="docs/assets/demo.gif" alt="Nuvi dictating into an application" width="100%">
</p>

The [v2.1 menu-bar recording](docs/assets/releases/v2.1.0/menubar-status.gif)
shows the earlier status presentation; current UI details may differ.

</details>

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

## Models & privacy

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

## Project guide

Release notes: [Nuvi 2.5.1](docs/releases/v2.5.1.md).

| Looking for… | Start here |
| --- | --- |
| Building, architecture, tests and engine probes | [Development guide](docs/development.md) |
| Packaging, signing and release checklist | [Maintainer release guide](docs/releasing.md) |
| Version-specific changes | [Release notes](docs/releases/) |
| Artwork and documentation media | [Asset guide](docs/assets/README.md) |

LIVE insertion, translation and native audio behavior need testing on real Macs
and in real target apps. See [verification boundaries](docs/development.md#verification-boundaries)
for the difference between automated checks and hardware acceptance.
