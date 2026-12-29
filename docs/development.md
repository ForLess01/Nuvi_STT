# Developing Nuvi

Build the menu-bar app locally without replacing your installed copy. For usage
and installation, start with the [README](../README.md).

## Build & run

Use Apple Silicon, macOS 26 or later, and an Xcode toolchain with the macOS 26 SDK.
The package uses SwiftPM; see [Package.swift](../Package.swift) and the pinned
resolution in [Package.resolved](../Package.resolved).

```bash
git clone git@github.com:ForLess01/Nuvi_STT.git
cd Nuvi_STT
./scripts/build-app.sh release
open build/Nuvi.app
```

The build script compiles the executable, assembles resources and signs
`build/Nuvi.app`. It does not replace `/Applications/Nuvi.app`. Close an already
running Nuvi before opening another build: normal app launches enforce a single
instance. Launch the **app bundle**, not its inner executable, so macOS can
associate permission requests with Nuvi's identity and usage descriptions.

## Signing & local installation

The build script prefers an existing Apple Development or Developer ID identity.
To select a specific existing identity:

```bash
export NUVI_SIGN_IDENTITY="Apple Development: your existing identity"
./scripts/build-app.sh release
codesign --verify --deep --strict --verbose=2 build/Nuvi.app
```

Use the exact identity available in your keychain (prefer its SHA-1 fingerprint).
The build requires one unambiguous Apple Development or Developer ID Application
identity. Missing/ambiguous identities and signing failures stop the build: there
is **no ad-hoc fallback and no retry without entitlements**. The previous local
build is not removed until the new staged bundle has passed verification.

### Verified local replacement

Quit Nuvi normally, then run:

```bash
./scripts/install-app.sh release
# Or install an already-built candidate without rebuilding:
./scripts/install-verified-app.sh build/Nuvi.app
```

| Step | Protection |
| --- | --- |
| Candidate verification | Strict signature, certificate issued by Apple for the team, signed bundle identifier, hardened runtime, audio-input-only entitlements, version/build, arm64 and resources. |
| Existing installation | Requires the same Apple team, so a renewed certificate still installs; refuses replacement while Nuvi is running. No force-quit. |
| Fresh rollback | `ditto` preserves metadata; a fresh backup is verified against the original before any rename. |
| Staging and replacement | Candidate stages on the destination volume. The original is renamed aside, not deleted first. |
| Post-installation | Compares payload, ownership/modes, symlink targets, ACLs and extended attributes; failures restore the original when filesystem operations permit. |

Backups remain under `~/Library/Application Support/Nuvi/Install Backups/rollback.*/Nuvi.app`.
After a successful installation the three latest stay, and older ones are removed.
Only folders with the extended attribute `com.nuvi.app.rollback`, set when the copy is made,
that hold nothing but one app count. Anything else stays, and so do copies made before 2.5.1.
The installer reports the exact rollback path.
If recovery itself fails, it reports the retained original and backup locations;
do not delete these directories. A power loss or uncatchable kill can interrupt
renames: preserve the reported/remaining `.Nuvi-install.*` directory and restore
its `previous-Nuvi.app` or the verified rollback before retrying. A stale
`.Nuvi-install.lock` requires confirming no installer is running before removal.

`install-verified-app.sh` accepts `--destination /path/Nuvi.app` and
`--backup-root /path` for isolated local installations. The destination parent
must already exist. `verify-app.sh APP` accepts `--identity SHA1`, `--team TEAMID`,
`--version X.Y.Z`, `--build N`, and `--compare OTHER_APP` for explicit checks.
The installer does not launch the app, change trust/quarantine/privacy settings,
or notarize it. A valid development signature is not Gatekeeper approval.

Run the offline distribution regression suite (Python standard library only):

```bash
python3 Tests/ScriptTests/test_distribution.py
```

The suite uses disposable app fixtures and mocked signing/build/process tools;
it does not access private signing keys or replace the real installed app.

## Architecture

The transcription boundary is a domain port; macOS integrations remain in
infrastructure. The application layer coordinates recording, transcription and
text delivery.

| Layer | Responsibility | Entry point |
| --- | --- | --- |
| App | Launch routing, single-instance handling and composition | [AppEnvironment](../Sources/Nuvi/App/AppEnvironment.swift) |
| Application | Dictation state, cancellation, hotkeys and delivery orchestration | [DictationController](../Sources/Nuvi/Application/DictationController.swift) |
| Domain | Transcription contract, states and models | [TranscriptionEngine](../Sources/Nuvi/Domain/Dictation/TranscriptionEngine.swift) |
| Infrastructure | Audio, speech adapters, insertion, settings, translation and updates | [Infrastructure](../Sources/Nuvi/Infrastructure/) |
| Presentation | Menu bar popup, floating pill, ferrofluid simulation with its Metal renderer, and settings | [Presentation](../Sources/Nuvi/Presentation/) |

Speech adapters are `SpeechAnalyzerEngine`, `WhisperKitEngine`,
`ParakeetEngine` and `HybridTranscriptionEngine`. The default preference is
SpeechAnalyzer; Auto selects the hybrid adapter. `AudioCaptureService` is a
concrete infrastructure service, not a domain transcription port.

Every adapter must declare a `resultScope`, because the text alone cannot tell a
repeated word from a re-sent one:

| Scope | Adapters | How results are assembled |
| --- | --- | --- |
| `segment` | SpeechAnalyzer | Finals cover consecutive audio and are appended without deduplication. Partials revise only the segment in progress. |
| `session` | WhisperKit, Parakeet | The final replaces every earlier hypothesis. LIVE partials are merged by word overlap. |

Auto reports the scope of whichever engine `prepare` activated.

### Audio ownership

Native capture control is serialized off the main actor. Each PTT session owns
its stream; release closes callback admission and tears down the native graph
before completing delivery. Preserve callback lifetime and quarantine safety
when teardown fails.

Production capture uses fast HAL input paired with `OutputAudioDucker`
(guarded CoreAudio `VirtualMainVolume` ramps with manual-override detection,
rapid-PTT original-volume preservation, muted/unsettable output skip,
synchronous termination restore and a crash-recovery checkpoint) to avoid
multi-second `VPAUAggregateAudioDevice` cold starts on every PTT press. The sound
fades out in half a second, slowly at both ends, and comes back in 0.3 seconds. The
volume slider is logarithmic (80 % to 20 % is 38 dB on the speakers of a MacBook
Pro), so a short fade with equal steps is heard as a cut. The
VPIO backend path remains covered by direct `AudioDuckingStrategy.voiceProcessingIO`
regression tests. Do not infer audible restoration from frame delivery alone.

### Reliability boundaries

| Area | Current ownership rule |
| --- | --- |
| LIVE audio | Intake continues while Whisper computes a partial. Audio and refresh queues remain bounded; one Whisper dictation keeps up to an hour and is delivered when it ends; capture reports ring, stream, oversized-slice and allocation losses. |
| Text insertion | AX stays on MainActor, but waits suspend. A shared FIFO orders output and cancellation rollback; focused target and clipboard ownership are rechecked. Trusted, non-secure custom canvas/terminal containers (`AXWindow`, `AXGroup`, `AXScrollArea`, `AXUnknown`, etc.) fall back to clipboard paste with restore, while system shells (Finder, Dock, System Settings) and non-text AX controls stay clipboard-only. When no field is recognized, Nuvi asks the app for its accessibility tree once (`AXManualAccessibility`, for Electron) and otherwise copies the text as concealed and shows `NUVI-O01`. Pasted and typed text is not read back: the log calls it unconfirmed. Without AX trust, direct typing can check the application PID, not distinguish fields within that application. |
| In-app updates | The updates card offers **Update & Restart** only when the latest stable release exposes a `Nuvi.zip` asset whose GitHub `digest` (SHA-256), size (≤ 100 MB) and `github.com/ForLess01/Nuvi_STT/releases/download/<tag>/Nuvi.zip` URL validate. Downloads follow redirects only to GitHub HTTPS hosts and are discarded on any size/SHA-256 mismatch. The extracted bundle must pass strict `Security.framework` validation with a certificate that Apple issued for the **same Team ID** as the running app (a renewed certificate is accepted), hardened runtime, exactly the `audio-input` entitlement, arm64, and the expected newer version. A verified rollback copy goes to `~/Library/Application Support/Nuvi/Install Backups/rollback.selfupdate.*`, the candidate is staged beside the installed app, and a detached `/bin/sh` helper (paths passed as argv, never interpolated) waits for Nuvi to exit, swaps the bundle and relaunches. Any failure before the swap leaves the installed app untouched; read-only destinations (for example Homebrew-managed or non-writable folders) fall back to the release page or `brew upgrade --cask nuvi`. |
| Startup pre-warm | On launch and model switches, locally complete Parakeet/Whisper models (including cached Whisper tokenizers) warm in the background and coalesce with an early PTT press; `SpeechAnalyzer`, `Auto` and incomplete models are never pre-warmed automatically so launch never triggers downloads or permission prompts. |
| History | A private migration/clear marker prevents legacy history from reappearing. Physical deletion failures remain visible in Settings and can be retried with Clear all. Once the current file loads, the file of older versions is removed, or moved to the Trash if it holds entries that are only there. With automatic deletion on, it is always removed instead. Automatic deletion clears the whole history, in memory and in both files, when its oldest text reaches the chosen period: at launch, before saving a new text, and with a wall-clock timer that also counts while the Mac sleeps. A file that cannot be read counts from its last change. A failed deletion stays visible and is tried again every five minutes. Text for a password field is not stored; when the field cannot be recognized, secure keyboard input decides. |
| Translation | Known-source installed pairs translate headlessly via `TranslationSession(installedSource:target:)` with a 5-second budget. Uninstalled pairs or unknown sources use a dedicated pill-independent `TranslationHostController` (60-second preparation budget, then 5-second inference) so translation works even when the pill is hidden. |
| Model cache | SDK attempts write to session-prefixed roots; only validated private copies become canonical models. Engines read separate owned snapshots so deletion cannot invalidate an active reader. Complete Whisper models and cached tokenizers reload locally without creating `SDKAttempts`. |

Model isolation trades additional disk space and copy work for safe ownership.
Read snapshots are reused while owned, removed on release or normal app
termination, and any orphaned `Readers/`, `Publications/` or `SDKAttempts/`
directories from previous processes are reclaimed automatically at startup once
the single-instance lock is held. Active-process `SDKAttempts/` directories
remain untouched while Nuvi is running because the SDK cancellation API does
not prove its internal file writers have stopped. Do not confuse them with
canonical model data or installation rollback backups.

Local model-loader adapters deliberately avoid SDK fallbacks that delete or
download on a load error. A corrupt model instead produces an actionable error;
use Settings to delete and download that model again. Keep the adapters aligned
with the pinned SDK configuration when updating dependencies.

## Tests

Run deterministic tests with SwiftPM:

```bash
swift test
```

Distribution scripts also have offline failure-injection tests. They use only
temporary apps and mocked signing tools, never `/Applications` or the keychain:

```bash
python3 -m unittest discover -s Tests/ScriptTests -v
```

Bundle copy verification compares payload, ownership, modes, symlinks, ACLs and
extended attributes, including quarantine. It excludes only the exact
`com.apple.provenance` attribute from equality: on the verified local copy,
macOS assigned a different value despite `ditto --rsrc --extattr --acl`.
The verifier never deletes or rewrites that attribute, and signature validation
remains independent. This exception does not assert Gatekeeper acceptance.

For the audio-control regression group:

```bash
swift test --filter 'AudioCaptureBackendTests|AudioCaptureServiceTests|AudioChunkRingTests|OutputAudioDuckerTests|DictationControllerTests'
```

Opt-in hardware probes are not ordinary unit tests. Read their prerequisites
before enabling them: they can activate native audio and require a suitable local
machine. A skipped probe is not a passing hardware check.

### Verification boundaries

| Evidence | What it establishes—and what it does not |
| --- | --- |
| Injected/unit tests | State and ownership behavior under tested inputs; not acoustic ducking or permission behavior. |
| Build and strict signature | Compilation and signature integrity; not Gatekeeper notarization or physical acceptance. |
| File-based engine probe | Engine preparation/transcription on that Mac; not live microphone, hotkey, UI or insertion behavior. |
| Manual app test | Observed behavior in the tested devices/apps/scenarios; not a complete compatibility matrix. |

The L10 audio correction recorded **95 focused tests passing** and user-reported
acceptance of that installed build. Its full-suite run stopped at an
`AnalyzerInput` fixture with signal 5; the current correction separates the
buffer-order policy from the framework bridge without skipping those assertions.

On 2026-11-05, the integrated correction candidate completed **341 tests:
338 passed, 3 opt-in probes skipped**, with no failures. The exact same suite
first encountered pasteboard failures inside the tool sandbox and passed after
an approved unsandboxed rerun. This is unit-test evidence, not model, audio or
installed-app acceptance. See the
[current correction log](../odd/tasks/correctness-optimization.md) and the
[historical PTT log](../odd/tasks/ptt-audio-liveness.md#l10--release-vpio-completely-after-every-ptt-2026-11-04).

### Read the log

The pill shows a code, such as `NUVI-O01`. The log says what happened around it, with the app and the
kind of field, never the dictated text:

```sh
log show --last 10m --style compact --predicate 'subsystem == "com.nuvi.app"'
```

## Measuring the models

The figures of the Models Library come from `ModelMeasurementTests`, which transcribes the same recordings
with each model through Nuvi's own engines. Nothing in `ModelsCatalog.json` is estimated: a model that was not
measured shows no figures.

- **Recordings**: the first 100 of `es_419` and of `en_us` in
  [FluidInference/fleurs](https://huggingface.co/datasets/FluidInference/fleurs), a copy of Google's FLEURS.
  They are raised to the volume of somebody dictating.
- **Words right**: 100 minus the wrong, missing and extra words per 100 spoken. Capitals, punctuation and
  "25" for "twenty-five" are not errors. Accents are.
- **Speed**: seconds of speech per second of work, on a Mac with an M5 Pro and macOS 27, one model at a time.
- **Memory**: peak of the process plus what the Neural Engine holds for it.
- With 100 recordings, differences of a few tenths may be chance.

Measure an optimized build, with a separate home so that your own models are not touched. Models that are not
in that home are downloaded.

```sh
swift build -c release --build-tests -Xswiftc -enable-testing --scratch-path /tmp/nuvi-measure
CFFIXED_USER_HOME=/path/to/empty/home NUVI_MEASURE_AUDIO=/path/to/fleurs NUVI_MEASURE_MODEL=parakeet-ultra \
  xcrun xctest -XCTest NuviTests.ModelMeasurementTests/testMeasureModel \
  /tmp/nuvi-measure/out/Products/Release/NuviTests.xctest
```

`NUVI_MEASURE_DETAIL=1` also prints what was heard in each recording.

To stop offering a model, set `"retired": true` instead of deleting its entry: whoever downloaded it keeps
seeing and using it.

## File-based engine probe

Nuvi supports `--probe <audio-file> [locale]`. The runner attempts **SpeechAnalyzer,
WhisperKit and Parakeet**, rather than only the selected UI engine. It may load or
download models and request speech authorization. Results depend on the machine,
locale and available assets; use non-sensitive sample audio.

With Nuvi closed, launch the signed bundle with an absolute audio path:

```bash
open build/Nuvi.app --args --probe /absolute/path/sample.wav es-ES
```

The probe writes diagnostics to standard output; `open` does not display them in
the invoking terminal. Use a development launch configuration that captures
process output when inspecting results. A successful process exit is not a
per-engine PASS: inspect each engine's output and timeout/error result.

## Repository layout

| Path | Contents |
| --- | --- |
| `Sources/`, `Tests/` | Production Swift code and regression tests |
| `Resources/` | Bundle metadata, signing entitlements, icon and icon-generation source |
| `scripts/` | Build/install helpers and brand/icon generation |
| `docs/` | Developer and release guides, versioned notes and documentation media |
| `odd/tasks/` | Historical task decisions and verification evidence |
| `.build/`, `build/`, `graphify-out/` | Ignored local output; not shipped repository content |

Do not treat ignored directories as disposable by name alone. `build/` may also
contain signed candidates, installation receipts, Git preservation bundles and
rollback evidence. Confirm ownership and recovery needs before deleting them.
