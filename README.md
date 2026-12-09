# Local Dictation

[![Continuous integration](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml/badge.svg)](https://github.com/exgota/local-dictation/actions/workflows/continuous-integration.yml)

Free, open-source dictation for macOS, built for people who prompt AI tools by voice. Press fn, talk, press fn again,
and your words are typed where the cursor is. Speech is recognized on your Mac, with no account, and audio never leaves
it. The app's text cleanup rules are written for English.

![The recording indicator while you talk](docs/screenshots/hud-listening.png)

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
  and F18, so a mouse button mapped to it can start dictation too. F18 is on for new installs and off after an upgrade.
- **Whispering works.** Voice activity detection only decides when to stop after silence. Every bit of audio reaches the
  speech model, so quiet speech is not cut.
- **You can start right after launch.** After setup, if the speech model is still loading when you press fn, the app
  records anyway and types your words once the model is ready. If the model fails to load, or is still not ready two
  minutes after you start recording, a sound plays and the recording stays in memory until the model recovers, you
  cancel it or you quit.
- **The text is typed where you were working,** and your clipboard is put back the way it was. A copy that arrived
  from another device is the exception: the app does not fetch it, so it is not put back. Typed text fits the text around
  the cursor: one space between words, no stray capital mid-sentence. Terminals are not fitted.
- **Stop and send with ⌘↩** is optional, in General. Press ⌘↩ instead of fn to finish, or while the text is still being
  transcribed, and once the text is in, the app presses ⌘↩ in that field, which sends the message in most chat and
  agent apps. Escape cancels it. If it cannot send, a sound plays and the menu says why.
- **When it cannot type,** because focus moved or there is no text field, the moon folds into a copy icon and the text
  goes on this Mac’s clipboard, not your other devices’: press ⌘V. The icon rises away after 5 seconds, or sooner if
  you paste. Your text stays on the clipboard until you copy something else. To get your last dictation back later, choose Paste Last Text from the menu.
  If the app could not confirm the text was typed, check before pasting, because it may already be there.
- **Cleanup depends on the app.** Most apps get no cleanup. Slack, Discord, Telegram, WhatsApp and Messages
  get light cleanup: "um" and similar fillers go, "comma" and "new line" become punctuation, sentences are capitalized,
  and "scratch that" deletes the last sentence of the current dictation. Set Default style to Formatted in
  Settings → Text for the same cleanup in other apps, or set an app’s style in Settings → Text. Terminals and code editors stay
  unformatted, and known password managers receive nothing, unless you change them there. Unformatted is not verbatim:
  your corrections, voice snippets, Names on screen and Repair still change words in any app, terminals included, when
  they are on.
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
  recognizer toward them. It skips a screen or project name made only of ordinary words, such as StatusMenu, unless
  your own vocabulary has it. It runs on your Mac and forgets the terms when the dictation ends. If Learn from my fixes is
  on and you change a swapped word back, it stops making that swap.
- **Edit selection** rewrites selected text from a spoken instruction, such as "make this a bulleted list". Assign a
  shortcut in Settings → General, such as ⌃ fn or ⌥⇧E, select some text, press it and speak. The menu has Edit
  Selection too. In Settings → AI it uses
  Repair's model by default, or Apple Intelligence or a cloud model of its own. Undo in the editor restores the
  original.
- **Repair** uses a bundled on-device model to remove fillers and repeated starts in the Default and Chat profiles.
  With the default Repair setting, Apple Intelligence can also fix misheard technical terms when available. In Settings → AI, add a key for Anthropic, OpenAI, OpenRouter or a custom OpenAI-compatible server under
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
| Whispered speech, hey-lemon (16 clips, one speaker), word error rate | 34.7% | 12.6% |
| Whispered speech, hey-lemon (16 clips, one speaker), dropped words | 25.7% | 1.2% |
| Whispered speech, EARS (45 clips, 15 speakers), word error rate | 14.6% | 3.6% |
| Whispered speech, EARS (45 clips, 15 speakers), dropped words | 11.9% | 0.4% |
| Names on screen, earnings22 test split (772 clips), hard-term recall with the right names supplied | 51.2% | 68.4% |
| Names on screen, same set, exact written form | 46.9% | 65.8% |

The two Names on screen rows are a best case: each clip's right names were in the list it was given, among others, up
to the app's 25. That limit of 25 was chosen by comparing 25, 40 and 100 on these same clips. With the right names left
out of the list, recall stayed at 50.9% and a wrong name was added to 4.7% of clips (35 of 742 eligible). With them in,
a wrong name was added to 1.9% (14 of 742). Neither run flipped a negation or a number. Transcribing a clip took a
median 0.14 seconds without it and 0.17 with it, on a busy M4 Mac mini. The test hands the app its names, so it does
not measure reading them off a screen. None of it uses the network.

Names on screen skips a screen or project name made only of ordinary words, such as StatusMenu, unless your own
vocabulary has it. In 96 synthetic clips that say such words in ordinary sentences, this took identifiers written into
the text from 33 clips to none. It also skips some real names built from ordinary words. On the earnings test that cost
1.3 points of recall, mostly on two-word company names.

Letting every window through has costs too. On the hey-lemon clips, wrong numbers rose from 3 to 6. Across all 85
clips of that run, the median time from end of speech to text went from 72.0 ms to 76.5 ms, and the 95th percentile from
108.6 ms to 269.5 ms. Every latency in this section times recognition only, not Repair or typing the text.

Learn from my fixes was replayed over 2,217 transcripts (163,340 words) of 217 clips from 20 speech recognizers, with
four styles of correcting. It fixed 30 to 64 words and changed no correct word, ignoring capitals. The same transcripts
were used to refine its guards, so this is not an unseen test. It is conservative by design: it waits for a fix to
repeat and skips risky ones. Without those guards, applying every fix as a rule made word errors rise by 354 to 14,866.
While it follows a field it uses 0.13% of one processor core, and 0.008% after.

The 0.8 to 2.1% word error rate published for 1.0.1 was measured with the older Bark model and no longer applies.

## Privacy

Local Dictation recognizes speech on your Mac. Audio never leaves the device and the app does not save recordings.
No cloud model is used until you choose one. If you pick a cloud model for Repair, that provider receives the dictated
text, and when Apply my corrections is on, your saved spellings and custom terms. Edit selection uses Repair's choice
unless you give it its own, and a cloud model there receives the selected text and your spoken instruction. Names on
screen sends nothing itself, but a name it puts into your text is part of that text: it goes to a cloud Repair model if
you chose one, and into history and text files if they are on.
Password fields, Secure Event Input, known password managers, apps set to Do not insert and apps in Never send text
from bypass every model. Learn from my fixes skips the same fields and apps, runs entirely on your Mac, and keeps
what it learned in `~/Library/Application Support/LocalDictation/learned-corrections.json`. The released app stores
each provider’s key in the macOS Keychain. A build signed ad hoc stores keys in owner-only files excluded from backups,
so a rebuild can still read them. Settings shows where each key was saved.
Transcripts are saved only if you turn on history (kept in `~/Library/Application Support/LocalDictation/`) or text
files. Clearing history does not delete text files. Your last dictation stays in memory until a newer one with words
replaces it or you quit, so you can paste it again. Once text is typed or pasted into another app, that app decides what
happens to it.

With no provider key or custom server saved, the app uses the network only to download its models from Hugging Face
and to check GitHub for app updates and download them. Once you save a key or add a server, opening Settings also asks
that provider for its list of models, at most once a day. The request holds no dictated text.

## Build from source

You need a Mac with Apple silicon, macOS 27 or later, and Xcode with the Swift 6.2 toolchain or later and the Metal
Toolchain (`xcodebuild -downloadComponent MetalToolchain` installs it).

```sh
git clone https://github.com/exgota/local-dictation.git
cd local-dictation
./build_application.sh --ad-hoc
```

The script builds, signs and installs the app to `~/Applications/Local Dictation.app`. An ad hoc signature changes with
every build, so macOS asks for the app's permissions again after each one. With a code-signing identity named Local
Dictation Development in your keychain, leave out `--ad-hoc` and the permissions carry over.
[BUILD.md](BUILD.md) shows how to create the identity, and covers releases, tests and benchmarks. [docs/SPEC.md](docs/SPEC.md) covers the architecture, the model and the measurements.
[AGENTS.md](AGENTS.md) gives a reading order for reviewers.

## Licenses

The code is under the [MIT License](LICENSE). The provider marks in Settings → AI are their owners' trademarks and are
not covered by it. Parakeet Ultra and its base model are CC BY 4.0, as is
Parakeet TDT-CTC 110M, the optional Names on screen model. Silero
VAD is MIT, FluidAudio is Apache 2.0 and Sparkle is MIT. See [Packaging/NOTICE](Packaging/NOTICE).
