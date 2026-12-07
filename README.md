# Local Dictation

[![Continuous integration](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml/badge.svg)](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml)

Free, open-source dictation for macOS, built for people who prompt AI tools by voice. Press fn, talk, press fn again,
and your words are typed where the cursor is. Speech is recognized on your Mac, with no account, and audio never leaves
it. The app's text cleanup rules are written for English.

![The moon indicator while recording](docs/screenshots/hud-listening.png)

## Install

You need a Mac with Apple silicon and macOS 27 or later. The speech and voice activity model files take about 633 MB.
The optional Names on screen model adds 103 MB.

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
2. **Accessibility**, so it can notice the fn key and type into other apps. In macOS 27, System Settings →
   Privacy & Security lists it as Device Control and Data Access.
3. **The speech model**, a one-time download from
   [Hugging Face](https://huggingface.co/FluidInference/parakeet-ultra-coreml). The download takes the percentage to
   80%. Then "Preparing for this Mac" takes it the rest of the way as Core ML loads the model. "Ready, 100%" means you
   can start dictating. After an upgrade from Bark, the app removes the old model cache once Ultra and voice activity
   detection have loaded. If the download stops, choose Try Again.
4. **Try it.** Press fn, say something, and press fn again. Your words appear in the setup window.

![Setup downloading the speech model](docs/screenshots/setup-dark.png)

After setup the app lives in the menu bar as a waveform. Click it to start dictation, paste your last dictation, open
history, pause the shortcuts or open Settings. Paste Last Text has a shortcut too, Option-Shift-V (⌥⇧V) by default.
Open at login is in Settings, under General.

![The menu bar menu](docs/screenshots/menu-dark.png)

## Updates

The app checks GitHub for new versions on its own. When one is ready, you see an update alert, or an Install Update…
item in the menu if the alert would have interrupted you. Nothing installs until you choose Install Update. Versions
before 1.1 cannot check, so install the latest version by hand once.

## How it works

- **fn starts and stops a dictation.** Escape cancels the one in progress. Settings offers push to talk and other keys,
  and F18, so a mouse button mapped to it can start dictation too.
- **Whispering works.** Voice activity detection only decides when to stop after silence. Every bit of audio reaches the
  speech model, so quiet speech is not cut.
- **You can start right after launch.** After setup, if the speech model is still loading when you press fn, the app
  records anyway and types your words once the model is ready. If the model fails to load, or is still not ready two
  minutes after you start recording, a sound plays and the recording stays in memory until the model recovers, you
  cancel it or you quit.
- **The text is typed where you were working,** and your clipboard is put back the way it was. It fits the text around
  the cursor: one space between words, no stray capital mid-sentence. Terminals get exactly what was recognized.
- **Stop and send with ⌘↩** is optional, in General. Press ⌘↩ instead of fn to finish, and once the text is in, the app
  presses ⌘↩ in that field, which sends the message in most chat and agent apps. Escape cancels it.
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
- **Voice snippets** insert saved text when you say a phrase, such as "my calendly". Edit them in Settings → Text.
- **Learn from my fixes** is optional and off by default. When you fix a dictated word right where it was typed,
  the app can remember the fix and apply it next time. A fix of a real word, such as "codec" to "codex", applies
  after you make it twice. It watches only that text field, for up to a minute, and never
  a password field or an app in Never send text from. It ignores rewrites, numbers, and changes of meaning such as
  "can" to "can't". It uses no model and no network. In Settings → Text, Edit… beside Learn from my fixes lists every
  pair, where it was learned and how often, and lets you remove any.
- **Names on screen** is an optional 103 MB download in Settings → Text. When you start a dictation it reads up to 25
  names and terms from the active window, the developer project open in it and your own vocabulary, and nudges the
  recognizer toward them. It runs on your Mac and forgets the terms when the dictation ends. If you change a swapped
  word back, it stops making that swap.
- **Edit selection** rewrites selected text from a spoken instruction, such as "make this a bulleted list". Assign a
  shortcut in Settings → General, such as ⌃ fn or ⌥⇧E, select some text, press it and speak. In Settings → AI it uses
  Repair's model by default, or Apple Intelligence or a cloud model of its own. Undo in the editor restores the
  original.
- **Repair** can fix misheard technical terms after formatting. By default it uses Apple Intelligence on your Mac when
  available. In Settings → AI, add a key for Anthropic, OpenAI, OpenRouter or a custom OpenAI-compatible server under
  Provider keys, then pick one of its models for Repair or Edit selection. Adding a key loads the provider’s models. A
  local server can work without a key. A line under the menus says what leaves your Mac. Hosted providers may charge for
  requests. To skip all repair in an app, add it to Never send text from in AI.
- **History and text files** are optional and off by default. History shows your dictations with Copy and Add
  Correction. Text files go in the Transcripts folder on your Desktop by default, in a folder for each day, as Markdown,
  a plain-text format.
- **The microphone is on only while you dictate.**
- **A lock on the menu bar icon** means another app, such as a password manager or Terminal's Secure Keyboard Entry, is
  protecting what you type, so Local Dictation cannot notice fn. Hold the pointer over the icon to see which app it is,
  when the app can tell.

![Settings, General](docs/screenshots/settings-dark.png)

![Settings, Text](docs/screenshots/settings-text-dark.png)

![Settings, AI](docs/screenshots/settings-ai-dark.png)

## Accuracy and speed

Parakeet Ultra runs on the Mac with Core ML. The app transcribes while you speak, using a 14.5-second window
with a two-second overlap. [docs/SPEC.md](docs/SPEC.md) describes the model, and
[docs/measurements](docs/measurements) holds raw output.

What 2.0 measured, offline. Before is without the change, after is with it. The whispered speech runs used an M4 Mac
mini.

| What | Before | After |
| --- | --- | --- |
| Whispered speech, hey-lemon (16 clips), word error rate | 34.7% | 12.6% |
| Whispered speech, hey-lemon (16 clips), dropped words | 25.7% | 1.2% |
| Whispered speech, EARS (45 clips), word error rate | 14.6% | 3.6% |
| Whispered speech, EARS (45 clips), dropped words | 11.9% | 0.4% |
| Names on screen, earnings22 held-out set of 772 unseen clips, hard-term recall | 51.2% | 69.4% |
| Names on screen, same set, exact written form | 46.9% | 67.0% |

On that set Names on screen also added a false term to 2.16% of clips (16 of 742 eligible), and made no negation or
number flips. Its vocabulary model ran only on the 224 clips whose first transcript had a word close to one of the
terms, and skipped the other 71%. That moved final-window latency from 37.4 ms median (69.7 ms at the 95th
percentile) to 39.0 ms (71.3 ms). Run on every window, it takes 55.1 ms (87.2 ms). None of it uses the network.

Learn from my fixes was replayed over 2,217 held-out dictations (163,340 words) with four styles of correcting. It
fixed 30 to 64 words and changed no correct word. It is conservative by design: it waits for a fix to repeat and skips
risky ones. Without those guards, applying every fix as a rule changed 444 to 22,717 correct words. While it follows a
field it uses 0.13% of one processor core, and 0.008% after.

The 0.8 to 2.1% word error rate published for 1.0.1 was measured with the older Bark model and no longer applies.

## Privacy

Local Dictation recognizes speech on your Mac. Audio never leaves the device and the app does not save recordings.
Cloud use is opt-in for each task. If you pick a cloud model for Repair, that provider receives the dictated text,
and when Apply my corrections is on, your saved spellings and custom terms. If you pick one for Edit selection, it
receives the selected text and your spoken instruction. Names on screen never sends anything.
Password fields, Secure Event Input, known password managers, apps set to Do not insert and apps in Never send text
from bypass every model. Learn from my fixes skips the same fields and apps, runs entirely on your Mac, and keeps
what it learned in `~/Library/Application Support/LocalDictation/learned-corrections.json`. Developer ID builds store each provider’s key in the macOS Keychain. Ad-hoc builds store keys in
owner-only files excluded from backups so a rebuild can still read them. Settings shows where each key was saved.
Transcripts are saved only if you turn on history (kept in `~/Library/Application Support/LocalDictation/`) or text
files. Clearing history does not delete text files. Your last dictation stays in memory until a newer one with words
replaces it or you quit, so you can paste it again. Once text is typed or pasted into another app, that app decides what
happens to it.

With no cloud model chosen, the app uses the network only to download its models from Hugging Face and to check
GitHub for app updates and download them.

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

The code is under the [MIT License](LICENSE). Parakeet Ultra and its base model are CC BY 4.0, as is
Parakeet TDT-CTC 110M, the optional Names on screen model. Silero
VAD is MIT, FluidAudio is Apache 2.0 and Sparkle is MIT. See [Packaging/NOTICE](Packaging/NOTICE).
