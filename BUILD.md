# Building Local Dictation

This page is for anyone who builds, signs or tests the app from source. You need Apple Silicon, macOS 27 or later
and Xcode with Swift 6.2 or later. Packaging the app also requires the Metal Toolchain.
[README.md](README.md) covers installing a prebuilt copy.

```sh
./build_application.sh             # with the signing identity below
./build_application.sh --ad-hoc    # without it, for a local build
./build_application.sh --release   # the copy to publish, left in dist/ and not installed
```

The script builds the release product, assembles `dist/Local Dictation.app`, signs it, verifies the signature and
installs it to `~/Applications/Local Dictation.app`. `--release` stops before installing (see
[Automatic updates and releases](#automatic-updates-and-releases)).
The build compiles the moon shader into `Moon.metallib` and the indicator's icon shader into `IndicatorIcons.metallib`,
both with fast math disabled.
If Xcode reports that the Metal Toolchain is missing, install it with `xcodebuild -downloadComponent MetalToolchain`.

The app bundle requires macOS 27.0 through `LSMinimumSystemVersion`. The package uses `.macOS(.v26)`, the newest
named platform supported by the current Swift 6.3.3 toolchain; this does not lower the app's supported OS version.

To measure renderer initialization and the first offscreen setup frame in a fresh process without starting app services:

```sh
swift build -c release -Xswiftc -DMOON_DIAGNOSTICS
.build/release/LocalDictation --measure-moon-startup
```

A fresh process does not imply a cold system shader cache. The timing flag is excluded from ordinary release builds.

## Local cleanup model and helper

The app packaging scripts include the arm64 Hex 3.6.0 headless evaluator and the INT8 Core ML
CleanupTagger v3.1 model. The first packaging run downloads the two upstream release archives
(about 72 MB total) to `.build/hex-cleanup-archives/`. The packaging tool checks their SHA-256,
the original app signature and signer, and the individual model files. It re-signs the standalone
helper with the app's build identity. Model weights and executables stay out of the checkout's tracked files.

For an unbundled SwiftPM diagnostic executable, prepare its products directory once:

```sh
python3 Tools/package_hex_cleanup.py .build/release
```

For an offline build, place `hex-3.6.0-macos-arm64.zip` and `HexCleanupTagger-3-macos.zip` in
the cache before packaging. To package from another local archive directory with downloads disabled:

```sh
python3 Tools/package_hex_cleanup.py .build/release --offline --archive-directory /path/to/archives
```

The helper uses anonymous pipes for transcripts and runs with network access denied. Its first warmup
compiles the model under `~/Library/Caches/com.exgota.LocalDictation/HexCleanup/`. Each request uses
Parakeet, prose style, the upstream safety decoder and the terms supplied by Local Dictation. A failed
or unavailable helper leaves the text on the app's fallback path.

## Setup comparison renders

The debug build can render the production setup view without creating permission, model, recording or command
services. It does not install or activate the app, request permissions, download a model or start dictation:

```sh
swift build
.build/debug/LocalDictation --render-setup /tmp/local-dictation-setup-renders
```

For an optimized diagnostics build, use `swift build -c release -Xswiftc -DMOON_DIAGNOSTICS` and the release binary.
The command is excluded from ordinary release builds. The directory receives 20 PNGs: microphone, microphone denied,
Accessibility, Accessibility waiting, download at 0/25/50/75/99/100 percent, preparation, loading, download failed,
try-it empty/listening/text for toggle and hold modes, and a custom-trigger example.
All use dark appearance at 2 pixels per point. The actual setup shader drawing is pinned to 1.7 seconds and a settled
shape transition, with completion phase 1.25 (400 ms into the ring) and failed-download progress at 37%. Each view is
created directly in its final state, so no cross-fade is sampled. The text capture contains a synthetic fixture. These offscreen captures establish layout and drawing, not
live permission handoff, animation timing, microphone capture or speech recognition.

The reference `SetupPrototype` target accepts the same command and writes the same filenames. Its layout remains
unchanged, including its fixed action area, which clips Done in the try-it captures. Production allows this area to
grow so the real text field and Done both fit. Compare the moon and copy at their original coordinates; production's
try-it window is taller for this reason.

The same debug and diagnostics builds also accept:

```sh
.build/debug/LocalDictation --render-download "/tmp/Local Dictation/download"
.build/debug/LocalDictation --render-move-alert "/tmp/Local Dictation/move-to-applications"
.build/debug/LocalDictation --render-menu "/tmp/Local Dictation/menu"
.build/debug/LocalDictation --render-release-notes "/tmp/Local Dictation/release-notes"
.build/debug/LocalDictation --render-tab-icons "/tmp/Local Dictation/tab-icons"
.build/debug/LocalDictation --render-setup-objects "/tmp/Local Dictation/setup-objects"
```

The download command writes 120 frames at 30 fps over four seconds. Byte fractions progress from 0 to 100% through
`SetupPresentation` and the production SwiftUI and Metal views. The move alert command captures the actual `NSAlert`
frame view without running it modally or moving anything. If a headless SSH session omits the native alert
compositor layers, run that same debug executable in a logged-in desktop session for the capture. Menu captures use
the real menu model with AppKit text and separators, as in the interface diagnostics; native tracking and compositor
vibrancy still need a desktop check.

## Motion renders

Debug and `MOON_DIAGNOSTICS` builds also accept:

```sh
.build/debug/LocalDictation --render-setup-shadow "/tmp/Local Dictation/shadow"
.build/debug/LocalDictation --render-indicator "/tmp/Local Dictation/indicator"
.build/debug/LocalDictation --demonstrate-indicator copied --scale-1 --reduce-motion
```

The shadow command writes `microphone`, `function_key` and `downloading_moon` folders. Each has 90 dark PNG frames
at 480 × 480 pixels, the 240 pt tile at 2×, sampled at 30 fps over three seconds. The moon holds at 52%.
The production shadow is centered and soft. A three-second float lifts the shape through 3% of its height while
shrinking and fading the shadow. Reduce Motion removes the float and holds the full-size shadow.

The indicator command steps the production indicator model, drawing and icon renderer offscreen at 1/120 s through
fifteen sequences, at 1× and 2× with Reduce Motion off and on. It writes PNGs on mid grey at the acceptance moments
after each sequence's transition, and `timing.json` with every step's state, width and presence. Live sequences use a
synthetic voice level. It also writes `listening.png`, the settled listening pill at 2× on a transparent background,
which is `docs/screenshots/hud-listening.png`. The demonstrate command plays one sequence (`appear`, `stopped`, `cancelled`, `polishing`,
`waiting`, `editing`, `microphone_silent`, `copied`, `clipboard_newer`, `password_refused`, `delivery_timed_out`,
`transcription_timed_out`, `pasted`, `copied_to_recording` or `pasted_to_recording`) in the real panel over a grey
backdrop window, prints each action's time on the media clock, and exits. A 20 pt square in the backdrop's top-left
corner turns white and later black at logged times, so a recording can map its clock to the app's without relying on
when the panel first reached the screen. Record it with
`screencapture -v -R` from a Terminal window, which holds the screen recording permission. `--scale-1` draws at 1× and
shows it magnified on a Retina screen; `--reduce-motion` overrides the system setting for that run.

These commands start before relocation, permission, model and recording services. The shadow command's `render.txt`
records sampling details. The frames establish appearance and synthetic timing, not live microphone response or desktop
window behavior.

## Cue sounds

`build_application.sh` copies `Packaging/Cues/Start.wav` and `Stop.wav` into the bundle. Both files are generated.
Change the generator and run it. Do not edit the WAV files by hand:

```sh
swift -O Tools/GenerateCues.swift
```

The measurements behind them are in `docs/audio/README.md`.

## Application icon

`Packaging/AppIcon.icon` is an Icon Composer icon. Its fill, shadow and layer settings are in `icon.json`; open the
folder in Icon Composer (inside Xcode) to change them. The moon layer, `Assets/moon.png`, is generated:

```sh
swift Tools/GenerateApplicationIcon.swift
```

`build_application.sh` compiles the icon with `actool` into `Assets.car` and `AppIcon.icns`.

## Signing identity

Every build that finds the certificate below is signed with it, so macOS keeps the Microphone and Accessibility grants
across rebuilds. The certificate is self-signed:

| Field | Value |
|---|---|
| Common name | Local Dictation Development |
| Keychain | login |
| Certificate SHA-1 | 08C3908B94C45A28C421181CAD0B367880EBCE86 |
| Configuration | `Packaging/signing-certificate.cnf` (code signing extended key usage, self-signed) |

`build_application.sh` looks the identity up by common name. Without it the script stops before building, so a release
can never go out with another signature by accident. `--release` goes further and accepts only the certificate above,
by SHA-1, because a recreated certificate changes the designated requirement and resets every user's privacy grants.
`--ad-hoc` signs ad hoc instead, and macOS then asks for the permissions again after every build. To recreate the
identity on another Mac:

1. Generate a certificate and key from `Packaging/signing-certificate.cnf` with OpenSSL.
2. Import the certificate and key into the login keychain.
3. Trust the certificate for code signing.

At each launch the app records the SHA-1 digest of its signing certificate. If the digest differs from the one recorded
at the previous launch, `--doctor` warns, because the grants for the old identity no longer apply.

## Install location

Before setup, an app launched outside `/Applications` or `~/Applications` offers one native move alert. It prefers
`/Applications`, falling back to `~/Applications` when the system directory is not writable, and replaces an existing
copy. Not Now continues this launch and offers again next time. A translocated app resolves its original path through
Security.framework. If the original is already installed, it clears that bundle's quarantine and reopens silently.
Moves stage a complete copy before replacing the destination. Failures continue the current launch silently.
Diagnostics and command-line requests skip relocation. `--doctor` keeps its installation and signing checks.

## Tests

```sh
swift test                                   # unit tests
"$HOME/Applications/Local Dictation.app/Contents/MacOS/LocalDictation" --selftest Tests/fixtures/synthetic
"$HOME/Applications/Local Dictation.app/Contents/MacOS/LocalDictation" --doctor
```

`swift test` needs no speech model. The other two commands run the installed app, so run `./build_application.sh`
first. `--selftest` also needs the speech model, which you download from the setup window, and the WAV files of the
fixture directory you give it.

Continuous integration builds and tests with Xcode 26.6 (Swift 6.3.3), pinned in
`.github/workflows/continuous-integration.yml`. A newer Swift can accept code that 6.3.3 rejects, such as an expression
too complex to type-check in time. To see what continuous integration will see before pushing, build the tests with
Xcode 26.6:

```sh
DEVELOPER_DIR=/path/to/Xcode-26.6.app/Contents/Developer swift build --build-tests
```

`Tests/fixtures/synthetic/generate_synthetic_fixtures.py` generates the synthetic fixtures with `say`. The repository
holds their expected transcripts but not their WAV files. A `SYNTHETIC` file in the directory marks every result from
them @weak, because generated speech is not proof.

For real fixtures, supply mono 16 kHz WAV recordings and matching `.expected.txt` files to `--selftest DIRECTORY`.
With no directory, `--selftest` reads `~/Library/Application Support/LocalDictation/Fixtures`. Diagnostics remain
available from the command line; Settings contains no developer controls.

The memory check streams recordings through the pipeline in 20 ms pieces at up to 20 times real time. It prints the
memory footprint after the model loads, then for each file the maximum footprint sampled while streaming and the
footprint at the end. The paths point into the installed speech model, and the last command also reads
`Tests/fixtures/synthetic/06-quiet-long.wav`, one of the synthetic fixtures:

```sh
say -f Tests/fixtures/memory/long-15min.txt -o /tmp/long-15min.aiff
afconvert -f WAVE -d LEF32@16000 -c 1 /tmp/long-15min.aiff Tests/fixtures/memory/long-15min.wav
swift build -c release --product TranscriptionBenchmark
MODELS="$HOME/Library/Application Support/LocalDictation/Models"
ULTRA="$MODELS/95eaa59a39d4394f047a4dc5cce480388a60d1b6"
.build/release/TranscriptionBenchmark stream "$ULTRA" "$ULTRA/parakeet_vocab.json" \
  "$MODELS/silero-vad/b419383c55c110e2c9271fa6ee0ea83d03c70d96/silero-vad-unified-256ms-v6.2.1.mlmodelc" \
  Tests/fixtures/synthetic/06-quiet-long.wav Tests/fixtures/memory/long-15min.wav
```

### Correction learning

`swift test --filter CorrectionTrapTests` runs the edits that must never become a correction and prints how many of
each kind were refused.

The live check drives real applications with synthetic key presses. It needs Accessibility, Input Monitoring and
event posting for the process that starts it, TextEdit, and for the other surfaces Google Chrome and an Electron
distribution. It builds a bundle with its own identifier and never touches the installed app or its settings. It types
into windows it opens itself: a TextEdit document, a Chrome window with a profile of its own, and an Electron window.

```sh
Tests/EndToEnd/build_learning_test_application.sh /tmp/learning-test
swiftc -O Tests/EndToEnd/post_keyboard_events.swift -o Tests/EndToEnd/post_keyboard_events
npm install --prefix /tmp/learning-test/electron electron
Tests/EndToEnd/run_correction_learning.py \
  --diagnostic "/tmp/learning-test/Local Dictation Learning Test.app/Contents/MacOS/LocalDictation" \
  --keys Tests/EndToEnd/post_keyboard_events --work /tmp/learning-test/work \
  --electron /tmp/learning-test/electron/node_modules/electron/dist/Electron.app
```

`--surfaces textedit,chrome,electron` and `--scenarios NAME,…` narrow the run. The TextEdit surface waits a full
minute once, for the observation window to close.

The benchmark replays recognizer output against references that a person wrote. Each line of its input is
`{"clip_id", "slice", "system", "fold", "hypothesis", "reference", "terms"}`. It prints fixes, harm and the references
that the learned rules would change, for four simulated users and for a learner without guards. The repository holds
no recordings or transcripts, so you supply the file.

```sh
swift build -c release --product CorrectionLearningBenchmark
.build/release/CorrectionLearningBenchmark PAIRS.jsonl --fold heldout --report report.json
```

`--word-list` measures the fallback without the spell checker, and `--confirmations N` another setting.

## Automatic updates and releases

Sparkle 2.10.1 is pinned in `Package.swift`. The app carries the `com.apple.security.cs.disable-library-validation`
entitlement: the self-signed identity has no Apple team ID, and the hardened runtime otherwise refuses to load the
embedded Sparkle framework ("different Team IDs"). Sparkle's own helpers load only system libraries and need no
exception. The build embeds its framework, XPC services and helpers, signing inside out with the same identity. Run
`build_application.sh` only in the logged-in desktop session: SSH cannot unlock the signing identity that preserves
Microphone and Accessibility grants, nor the Sparkle key. Over SSH, use `swift build` and `swift test`, or start the
build as a launchd job in the desktop session (`gui/<uid>`). Without `--release` the script **installs** the app.

Scheduled checks use Sparkle's gentle reminder delegate. Near launch, Sparkle can show its standard alert in
immediate focus. Otherwise Install Update… appears in the menu's third group, above Settings….
One notification is posted only with existing notification authorization; an update never prompts for that permission.
The menu command and notification click both call `checkForUpdates` to focus the standard alert. User attention or
session completion clears the menu item and any pending or delivered notification. The pill stays unchanged.

Updates are signed with an EdDSA key. Its public half is `SUPublicEDKey` in `Packaging/Info.plist`. The private half
lives in the release Mac's login keychain, where `generate_appcast` reads it. To sign releases on another Mac, import
the maintainer's offline copy there with Sparkle's `generate_keys -f`. Source builds without a valid public key
silently skip updater startup.

For each release, increase `CFBundleShortVersionString` and `CFBundleVersion` (each published build is one above the
last), add its version section to `CHANGELOG.md`, and build in the desktop session. Then archive the bundle and
prepare the feed from the one published now:

```sh
./build_application.sh --release
mkdir release-archives
ditto -c -k --sequesterRsrc --keepParent "dist/Local Dictation.app" release-archives/Local-Dictation-2.3.zip
curl -fL -o published-appcast.xml https://github.com/exgota/local-dictation/releases/latest/download/appcast.xml
python3 Tools/generate_appcast.py release-archives --published-feed published-appcast.xml \
  --download-url-prefix https://github.com/exgota/local-dictation/releases/download/v2.3/
```

This example assumes 2.3. `release-archives` holds only the new archive. The script checks the published feed's
signature, refuses a build number that is not above every published one, and creates HTML notes from the version's
changelog section. Sparkle's `generate_appcast` writes the new item, the published items follow it byte for byte with
their own archive links, and `sign_update` signs the whole feed again with Sparkle's keychain key. The notes remain
in the appcast, but `SUShowReleaseNotes` is false in `Packaging/Info.plist`, so the standard update alert shows its
message and buttons without a release-notes box. No deltas are created and nothing is uploaded. Every archive URL
must remain downloadable. The latest GitHub release must contain `appcast.xml`, `Local-Dictation.zip` (a copy of the
versioned archive) and `Local-Dictation.dmg`; the README links to the disk image.

The disk image holds the same signed app beside an Applications shortcut, on the background in `Packaging/`, which
`Tools/render_disk_image_background.py` renders from the app's moon texture:

```sh
Tools/build_disk_image.sh "dist/Local Dictation.app" release-archives/Local-Dictation.dmg
```

The first run installs a pinned `dmgbuild` into `.build/disk-image-tools`. It needs Python 3.10 or later and stops with
a message when none is found; the `python3` of Apple's Command Line Tools is 3.9. The disk image itself stays unsigned:
the app's identity has no Apple team, and Gatekeeper assesses a signed but unnotarized disk image before it mounts.
Finder draws the icon labels black on any custom background in both appearances, so the area behind both labels stays
light. Before shipping, open the downloaded disk image in a clean macOS 27 machine in Light and Dark appearance, drag
the app to Applications, and also open it straight from the disk image to check the Move offer.

Before shipping, complete a real desktop update test:

1. In an isolated test checkout, use the same key and signing identity for 1.1/build 2 and a throwaway 1.1.1/build 3.
   Before signing, set both test plists' `SUFeedURL` to `http://127.0.0.1:8765/appcast.xml` and `SUDefaultsDomain` to a
   fresh test-only domain such as `com.exgota.LocalDictation.UpdateTest.20261103`.
2. Intentionally quit the normal app. Build and archive both test versions, then restore the signed 1.1 bundle as the
   installed test copy. Add temporary 1.1.1 changelog notes and generate the feed with
   `--download-url-prefix http://127.0.0.1:8765/`.
3. Serve it with `python3 -m http.server 8765 --bind 127.0.0.1 --directory release-archives`. Launch test 1.1 and confirm
   there is no permission prompt. Install through the standard alert; verify relaunch as 1.1.1/build 3, the deep code
   signature, and unchanged Microphone and Accessibility grants. Also check a scheduled update after the launch
   focus window while Chrome is frontmost: no hidden alert, one Install Update… above Settings…, and one notification
   if already authorized. With notifications denied or undecided, check that the menu reminder still appears without
   a permission prompt. Exercise both reminder entry points, verify the alert gains focus, and verify both reminders
   disappear on attention and session completion. Confirm the alert has no release-notes box even when the appcast
   contains notes.
   For repeat tests, delete only the test domain's `SULastCheckTime` before launch to make the check due.
4. Quit the test app, stop the server, and restore the intended signed bundle. Discard test feed/version overrides;
   do not publish the throwaway release.

Desktop checks must also cover real recording during loading, both stop/readiness orders, cancellation, another
recording, focus movement, sleep, microphone interruption and Reduce Motion. Unit tests use synthetic audio and model
streams; they do not prove live capture, model latency, insertion, keychain access or update installation.
