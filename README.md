# Local Dictation

[![Continuous integration](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml/badge.svg)](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml)

Free, open-source dictation for macOS, built for people who prompt AI tools by voice. Press Fn, talk, press Fn again,
and your words are typed where the cursor is. Speech is recognized on your Mac, with no account. The app's text cleanup rules are written for English.

![The moon indicator while recording](docs/screenshots/hud-listening.png)

## Install

You need a Mac with Apple silicon and macOS 27 or later. The speech and voice activity model files take about 633 MB.

1. Download [`Local-Dictation.dmg`](https://github.com/exgota/local-dictation/releases/latest/download/Local-Dictation.dmg),
   open it, and drag Local Dictation onto the Applications folder in the window.
2. Open Local Dictation from Applications. The app is not notarized by Apple, so the first time macOS says it cannot
   verify the app. Click Done.
3. Open System Settings → Privacy & Security, scroll to Security, and click Open Anyway next to Local Dictation. Confirm
   with your password.

If you open the app from the disk image or from Downloads instead, it offers to move itself to Applications. Choose
Move to Applications, and it moves and reopens. `Local-Dictation.zip` on the same release holds the same app.

Setup then walks through four steps, one at a time:

1. **Microphone**, so it can hear you.
2. **Accessibility**, so it can notice the Fn key and type into other apps.
3. **The speech model**, a one-time download from
   [Hugging Face](https://huggingface.co/FluidInference/parakeet-ultra-coreml). The download takes the percentage to
   80%. Then "Preparing for this Mac" takes it the rest of the way as Core ML loads the model. "Ready, 100%" means you
   can start dictating. After an upgrade from Bark, the app removes the old model cache once Ultra and voice activity
   detection have loaded. If the download stops, choose Try Again.
4. **Try it.** Press Fn, say something, and press Fn again. Your words appear in the setup window.

![Setup downloading the speech model](docs/screenshots/setup-dark.png)

After setup the app lives in the menu bar as a waveform. Click it to start dictation, paste your last dictation, open
history, pause the shortcuts or open Settings. Paste Last Text has a shortcut too, Option-Shift-V (⌥⇧V) by default.
Open at login is in Settings, under General.

## Updates

The app checks GitHub for new versions on its own. When one is ready, you see an update alert, or an Install Update…
item in the menu if the alert would have interrupted you. Nothing installs until you choose Install Update. Versions
before 1.1 cannot check, so install the latest version by hand once.

## How it works

- **Fn starts and stops a dictation.** Escape cancels the one in progress. Settings offers hold to talk and other keys.
- **You can start right after launch.** After setup, if the speech model is still loading when you press Fn, the app
  records anyway and types your words once the model is ready. If the model fails to load, or is still not ready two
  minutes after you start recording, a sound plays and the recording stays in memory until the model recovers, you
  cancel it or you quit.
- **The text is typed where you were working,** and your clipboard is put back the way it was.
- **When it cannot type,** because focus moved or there is no text field, the moon folds into a copy icon and the text
  goes on the clipboard: press ⌘V. The icon rises away after 5 seconds, or sooner if you paste. Your text stays on the
  clipboard until you copy something else. To get your last dictation back later, choose Paste Last Text from the menu.
  If the app could not confirm the text was typed, check before pasting, because it may already be there.
- **Cleanup depends on the app.** Most apps get the words as recognized. Slack, Discord, Telegram, WhatsApp and Messages
  get light cleanup: "um" and similar fillers go, "comma" and "new line" become punctuation, sentences are capitalized,
  and "scratch that" deletes the last sentence of the current dictation. Set Default style to Formatted in
  Settings → Text for the same cleanup in other apps, or set an app’s style in Settings → Text. Terminals and code editors stay
  unformatted, and known password managers receive nothing, unless you change them there.
- **Corrections** are your own replacement rules for words it keeps getting wrong, for example "cloud code" to Claude
  Code. In Settings → Text, turn on Apply my corrections and choose Edit….
- **Learn from my fixes** is optional and off by default. When you fix a dictated word right where it was typed,
  the app can remember the fix and apply it next time. A fix of a real word, such as "codec" to "codex", applies
  after you make it twice. It watches only that text field, for up to a minute, and never
  a password field or an excluded app. It ignores rewrites, numbers, and changes of meaning such as "can" to "can't".
  In Settings → Text, Edit… beside Learn from my fixes lists every pair, where it was learned and how often, and lets
  you remove any.
- **Text repair** can fix misheard technical terms after formatting. Local repair uses Apple Intelligence when available.
  In Settings → AI, add a key for Anthropic, OpenAI, OpenRouter or a custom OpenAI-compatible server under Provider
  keys, then pick one of its models for Repair or Edit selection. Adding a key loads the provider’s models. A local
  server can work without a key. A line under the menus says what leaves your Mac. Hosted providers may charge for
  requests. To skip all repair in an app, add it to Never send text from in AI.
- **History and text files** are optional and off by default. History shows your dictations with Copy and Add
  Correction. Text files go in the Transcripts folder on your Desktop by default, in a folder for each day, as Markdown,
  a plain-text format.
- **The microphone is on only while you dictate.**
- **A lock on the menu bar icon** means another app, such as a password manager or Terminal's Secure Keyboard Entry, is
  protecting what you type, so Local Dictation cannot notice Fn. Hold the pointer over the icon to see which app it is,
  when the app can tell.

![Settings](docs/screenshots/settings-dark.png)

## Accuracy and speed

Parakeet Ultra runs on the Mac with Core ML. The app transcribes while you speak, using a 14.5-second window
with a two-second overlap. The published 0.8 to 2.1% word error rate was measured on one Mac with the older
Bark model in version 1.0.1. [docs/SPEC.md](docs/SPEC.md) describes the current model and historical measurements.

## Privacy

Local Dictation recognizes speech on your Mac. Audio stays on the device and the app does not save recordings.
With Cloud repair on, your chosen provider receives the dictated text. When Apply my corrections is on, it also receives
your saved canonical spellings and custom terms.
Password fields, Secure Event Input, known password managers, Do Not Insert apps and apps excluded from repair bypass
both repair models. Learning from corrections skips the same fields and apps, runs entirely on your Mac, and keeps
what it learned in `~/Library/Application Support/LocalDictation/learned-corrections.json`. Developer ID builds store each provider’s key in the macOS Keychain. Ad-hoc builds store keys in
owner-only files excluded from backups so a rebuild can still read them. Settings shows where each key was saved.
Transcripts are saved only if you turn on history (kept in `~/Library/Application Support/LocalDictation/`) or text
files. Clearing history does not delete text files. Your last dictation stays in memory until a newer one with words
replaces it or you quit, so you can paste it again. Once text is typed or pasted into another app, that app decides what
happens to it.

With Cloud repair off, the app uses the network to download its speech and voice activity models from Hugging Face
and to check GitHub for app updates and download them.

## Build from source

You need Xcode with the Swift 6.2 toolchain or later.

```sh
git clone https://github.com/exgota/local-dictation.git
cd local-dictation
./build_application.sh
```

The script builds, signs and installs the app to `~/Applications/Local Dictation.app`. It signs with a code-signing
identity named Local Dictation Development when your keychain has one. Without it the app is signed ad hoc, and macOS
asks for its permissions again after every rebuild. [BUILD.md](BUILD.md) shows how to create the identity, and covers
releases, tests and benchmarks. [docs/SPEC.md](docs/SPEC.md) covers the architecture, the model and the measurements.
[AGENTS.md](AGENTS.md) gives a reading order for reviewers.

## Licenses

The code is under the [MIT License](LICENSE). Parakeet Ultra and its base model are CC BY 4.0. Silero
VAD is MIT, FluidAudio is Apache 2.0 and Sparkle is MIT. See [Packaging/NOTICE](Packaging/NOTICE).
