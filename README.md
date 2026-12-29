<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/cover.png">
    <img src="docs/assets/cover.gif" alt="Nuvi. Speak. Let go. Keep writing. On-device dictation for macOS." width="100%">
  </picture>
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

[Install](#install) · [First dictation](#first-dictation) · [Examples](#examples) · [Models](#models) · [Appearance](#appearance) · [Privacy](#privacy) · [Problems](#when-something-fails) · [Contributing](#contributing)

<p align="center">
  <img src="docs/assets/demo.gif" alt="While a key is held the pill listens; when it is released, the sentence is written in the document" width="85%">
</p>

- **Private.** No account, no server, no telemetry. The speech models run on your Mac.
- **Fast.** The recommended model transcribes 10 seconds of speech in 0.07 s on an M5 Pro.
- **It listens to more than you.** It can also write what a call, a video or a podcast says.
- **Native and small.** Swift, AppKit, SwiftUI and Metal, in a 5 MB download.
- **Free and open source**, with the interface in English and Spanish.

## Install

You need a Mac with **Apple Silicon** and **macOS 26 or later**.

### With Homebrew

```bash
brew tap ForLess01/tap
brew install --cask nuvi
```

### By hand

1. Download `Nuvi.zip` from the [latest release](https://github.com/ForLess01/Nuvi_STT/releases/latest).
2. Unzip it and move **Nuvi** to the Applications folder.
3. Open it. The first time, macOS will say that it cannot verify the app: go to
   **System Settings → Privacy & Security** and choose **Open Anyway**.

> [!IMPORTANT]
> Nuvi is signed but **not notarized** by Apple, which requires a paid developer
> account. That is why macOS warns about it when you install it by hand. The Homebrew
> cask removes the quarantine mark, so it opens without the warning. Do not turn
> Gatekeeper off for the whole Mac.

### From source

You need Xcode with the macOS 26 SDK and an Apple Development certificate in your keychain.

```bash
git clone https://github.com/ForLess01/Nuvi_STT.git
cd Nuvi_STT
./scripts/build-app.sh release
open build/Nuvi.app
```

The [development guide](docs/development.md) explains signing and how to replace an installed copy.

## First dictation

1. **Open Nuvi** and click its icon in the menu bar. It has no Dock icon.
2. **Choose a model.** Nuvi starts with Apple's own speech engine. For the recommended one, open
   **Settings → Models library**, and choose **Download** and then **Use** on **Parakeet Ultra**.
3. **Put the cursor** where you want to write, in any app.
4. **Press ⌥ Space, speak, and press it again.** macOS asks for the permissions the first time.

| Shortcut | What it does |
| --- | --- |
| **⌥ Space** | Starts and finishes a dictation |
| **Push to talk** | Hold to record, let go to finish. Off until you choose a key, such as `fn` |
| **⌥⇧K** | Changes to the next mode |
| **Esc** | Cancels the recording |

Change them in **Settings → Configuration → Keyboard Shortcuts**.

<details>
<summary><strong>What each permission is for</strong></summary>

| Permission | Used for | Needed |
| --- | --- | --- |
| Microphone | Recording your voice | To dictate |
| Accessibility | Writing in the app you are using, and push to talk with only `fn`, ⌘, ⌥, ⌃ or ⇧ | To write in other apps |
| Speech Recognition | Apple's speech engine | Only with that engine |
| System Audio Recording | Transcribing what the Mac plays | Only if you choose it |

You can review them in **System Settings → Privacy & Security**.

</details>

## Examples

### Write in a different way in each place

<p align="center">
  <img src="docs/assets/modes.gif" alt="The same sentence written with each of the five modes of the menu" width="85%">
</p>

You always say the same: *"Let's move the review to Thursday at ten."* The **mode** decides how it is written.

| Mode | What it writes | Good for |
| --- | --- | --- |
| **Default** | `Let's move the review to Thursday at ten.` | Documents and email |
| **Message** | `Let's move the review to Thursday at ten` | Chats, where a final period looks serious |
| **Search** | `let's move the review to thursday at ten` | Search fields |
| **List item** | `- Let's move the review to Thursday at ten.` | Notes and Markdown |
| **Uppercase** | `LET'S MOVE THE REVIEW TO THURSDAY AT TEN.` | Titles and labels |

Create yours in **Settings → Modes** with a prefix, a suffix, the capitals and the final period. A prefix of
`- [ ] `, for example, turns what you say into a Markdown task. A mode can also turn on by itself when you
write in the app you choose, so your chat always gets **Message**.

### See the text while you speak

<p align="center">
  <img src="docs/assets/live.gif" alt="With Live on, the words appear in the document while the pill is still listening" width="85%">
</p>

Turn on **Live** in the menu and the words are written as Nuvi hears them, and corrected as the sentence
advances. It is in beta and uses more energy. In a field where it cannot do it safely, such as a password,
it does not write.

### Transcribe a call, a video or a podcast

<p align="center">
  <img src="docs/assets/app.gif" alt="The pill says that it is listening to Podcasts, and then the text appears in the notes" width="85%">
</p>

In **Listen to**, choose **System audio** or a single app instead of a microphone. You do not have to install
an audio driver. With a Parakeet model the text is prepared while it plays, so a talk of an hour does not
make you wait an hour more; with Whisper, one recording lasts up to an hour.

Tell the other people when you transcribe a call: in many places the law requires it.

### Teach it your words

If a name is always heard wrong, add it in **Settings → Vocabulary**. It only replaces whole words.

| Heard | Replace with | You get |
| --- | --- | --- |
| `git hub` | `GitHub` | Push it to **GitHub** before lunch. |
| `nubi` | `Nuvi` | **Nuvi** wrote this. |

### And also

| You want to… | Do this |
| --- | --- |
| Speak in one language and write in another | **Translation** (beta), with Apple's translator: English, Spanish, Portuguese, French, German or Italian |
| Dictate with free hands | **Auto-stop on silence** finishes when you stop speaking |
| Limit how long it listens | The **Timer** counts down from 30 seconds to 10 minutes and then finishes |
| Not hear the music while you speak | The rest of the sound fades out and comes back at the end |
| Recover something you dictated | **Recent Transcriptions**, in the menu, or **Settings → History** |

## Models

<p align="center">
  <img src="docs/assets/models.png" alt="The Models Library shows the accuracy, speed, size and memory of each model" width="85%">
</p>

| Model | Words right, English | Words right, Spanish | 10 s of speech takes | Download | Memory | Languages |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Parakeet Ultra** · recommended | 95.7% | 97.2% | **0.07 s** | 632 MB | 642 MB | 25 |
| **Parakeet TDT v3** | 95.4% | 96.6% | 0.08 s | 483 MB | 351 MB | 25 |
| **Parakeet TDT v2** | **95.8%** | – | 0.09 s | 464 MB | 438 MB | English |
| **Whisper Large v3 Turbo** | 95.2% | 96.6% | 1.4 s | 627 MB | 1.0 GB | 99 |
| **Whisper Large v3** | 95.4% | **97.4%** | 4 s | 948 MB | 1.3 GB | 99 |
| **Whisper Small** | 94.0% | 93.8% | 0.5 s | 486 MB | 629 MB | 99 |
| **Whisper Base** | 85.4% | 88.4% | 0.2 s | 147 MB | 203 MB | 99 |
| **Whisper Tiny** | 85.7% | 80.3% | 0.1 s | 77 MB | 139 MB | 99 |

Measured with Nuvi itself on a Mac with an M5 Pro, with the same 100 public recordings per language for every
model. A few tenths of difference may be chance, and an older Mac takes longer.
[How they are measured](docs/development.md#measuring-the-models).

### Which one should I use?

| If you… | Use |
| --- | --- |
| Do not want to think about it | **Parakeet Ultra** |
| Have a Mac with little memory | **Parakeet TDT v3**, with almost the same accuracy and half the memory |
| Prefer not to download a model | **Apple's engine**, the one Nuvi starts with. macOS takes care of the files of each language |
| Dictate in Spanish and can wait | **Whisper Large v3**, the most accurate in Spanish and the slowest |

### Languages

- **Parakeet** detects the language by itself, even if you change it between dictations. Nuvi asks it for the
  Latin alphabet, so the four of its 25 languages that use another one (Bulgarian, Greek, Russian and
  Ukrainian) are not supported yet.
- **Whisper and Apple's engine** use the one in **Settings → Configuration → Language**: English, Spanish,
  Portuguese, French, German or Italian. Whisper knows 99, but Nuvi does not offer the rest yet.

<details>
<summary><strong>The four options of Settings → Configuration → Engine</strong></summary>

| Engine | What it is |
| --- | --- |
| **SpeechAnalyzer** | Apple's engine. The one Nuvi starts with |
| **Parakeet** | NVIDIA's Parakeet TDT, and Moondream's Parakeet Ultra based on it, through FluidAudio |
| **WhisperKit** | OpenAI's Whisper models, through Core ML |
| **Auto** | Apple's engine, and WhisperKit if it is not available |

Choosing **Use** on a model also changes the engine. The change applies to the next dictation.

</details>

## Appearance

<p align="center">
  <img src="docs/assets/styles.gif" alt="The five presets of the liquid and the Magnetic Spikes style, moved by the same voice" width="100%">
</p>

The liquid is a fluid simulation that your voice moves: eight bands of the sound drive eight magnets, and they
pull and stretch it. In **Settings → Appearance** choose a preset, adjust its size, reach, viscosity and speed,
and try it with your own voice.

<p align="center">
  <img src="docs/assets/menu.png" alt="The two pages of the menu: dictation, modes and recent transcriptions, and quick settings" width="85%">
</p>

The pill can go in 17 places of the screen or wherever you drag it. If you would rather not see it, hide it and
leave only the status in the menu bar, or nothing.

## Privacy

| Question | Answer |
| --- | --- |
| Where is my voice transcribed? | On your Mac, with every engine. The audio is not uploaded |
| What does Nuvi use the internet for? | To download the models and languages you choose, and to look for new versions on GitHub |
| Does it work offline? | Yes, once the model or the language is downloaded |
| Does it keep what I say? | The text of the last 500 dictations, on your Mac, in `~/Library/Application Support/com.nuvi.app/history.json` |
| Can I avoid that? | Turn off **Save dictation history**, which also deletes what is stored, or let it delete itself every hour, day, week or 30 days |
| And passwords? | Text dictated in a password field is never stored |

Deleting the history does not reach copies made by Time Machine or another backup.

## When something fails

The pill ends its message with a code. These are the most common ones:

| Code | What happens | What to do |
| --- | --- | --- |
| `NUVI-A01` | It cannot use the microphone | Allow **Microphone** in Privacy & Security |
| `NUVI-A05` | No sound arrives from the microphone | Choose another one in **Listen to** |
| `NUVI-A07` | No sound arrives from the Mac or the app | Check that it is playing, and allow **System Audio Recording** |
| `NUVI-T03` | The model is not installed | Download it in **Settings → Models library** |
| `NUVI-T05` | It did not hear any speech | Speak closer, or check which microphone is chosen |
| `NUVI-T08` | Apple's engine has no permission | Allow **Speech Recognition**, or use another engine |
| `NUVI-T09` | The model did not load | Delete it in the library and download it again |
| `NUVI-O01` | It does not recognize the text field | The text is on the clipboard: press **⌘V** |
| `NUVI-O05` | The app did not confirm the text | Check that it was written; if not, copy it from the menu |
| `NUVI-O06` | It cannot write in other apps | Allow **Accessibility** in Privacy & Security |

If it keeps failing, [open an issue](https://github.com/ForLess01/Nuvi_STT/issues/new/choose) with the code. The
[log](docs/development.md#read-the-log) helps, and it never contains what you dictated.

## Update or uninstall

Nuvi looks for a new version every 12 hours and tells you. **Settings → Configuration → Update & Restart**
downloads it, checks its signature and keeps a copy of the previous one. With Homebrew:

```bash
brew update && brew upgrade --cask nuvi
```

To remove it:

```bash
brew uninstall --cask nuvi         # keeps your history, models and settings
brew uninstall --cask --zap nuvi   # use this one instead to remove them too
```

The copies that the updates keep are in `~/Library/Application Support/Nuvi`.

## Contributing

Bug reports, ideas and pull requests are welcome. Start with the [contributing guide](CONTRIBUTING.md). To work
on the code you need Xcode and [Bun](https://bun.com) 1.5 or later:

```bash
bun install
bun test    # the app and the scripts
bun lint
bun check   # types
bun fmt
```

| Looking for… | Start here |
| --- | --- |
| Building, architecture and tests | [Development guide](docs/development.md) |
| What changed in each version | [Release notes](docs/releases/) |
| Packaging, signing and publishing | [Release guide](docs/releasing.md) |
| The images of this page | [Asset guide](docs/assets/README.md) |

## License

Nuvi is available under the [MIT License](LICENSE). It uses
[WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT) and
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0). The speech
models are downloaded from their authors and keep their own licenses.
