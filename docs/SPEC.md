# Local Dictation: specification

Local Dictation requires macOS 27 or later on Apple Silicon. It is a menu-bar app that turns speech into text and
inserts the text where the cursor was. By default the user presses the Fn (Function) key, speaks, and presses Fn again. Speech recognition runs on the Mac, on
Core ML (Apple's on-device machine-learning framework), with Parakeet Ultra, a token-and-duration transducer. Audio stays on the Mac. The app downloads recognition models and checks GitHub for updates.
Opt-in cloud repair sends transcript text to the selected provider. It includes saved spellings only when Apply my corrections is on.
Opt-in learning from corrections reads the field a dictation went into for up to a minute. It uses no model and no network.

## Historical measurements

These measurements describe version 1.0.1 on one Mac running macOS 27 on October 26, 2026. That release used
Underdog Bark 3.0 Pro. They predate Parakeet Ultra and the current streaming windows.

| What | Value | Source |
|---|---|---|
| Model files | 1,234,585,331 bytes, 15 files, pinned revision `4b5c51e` (one fixed commit of the model repository) | [1.0.1 model files](https://huggingface.co/ConwayResearch/Underdog-Bark-3.0-Pro/tree/4b5c51e04aa8d16dda9ecdff71bc29f7360149e4/coreml) |
| Compiled cache (the model components listed under Speech model, after compilation on this Mac) | Encoder 1.1 GB, Decoder 23 MB, Joint 12 MB, Preprocessor 1.2 MB | on disk after install |
| Model load at launch | 6.2 s; 38.8 s on the first load ever, while macOS compiles the model for the Neural Engine (the Mac's machine-learning accelerator) | [measurements/model-benchmark-run2.txt](measurements/model-benchmark-run2.txt), [measurements/model-benchmark-run1.txt](measurements/model-benchmark-run1.txt) |
| Transcription speed | 324 s of audio in 1.4 to 2.4 s on the Neural Engine. The real-time factor (RTF, processing time divided by audio duration) is 0.004 to 0.007 | [measurements/model-benchmark-run1.txt](measurements/model-benchmark-run1.txt), [measurements/model-benchmark-run2.txt](measurements/model-benchmark-run2.txt) |
| Encoder on the GPU instead | The first prediction takes 34 to 60 s, so the Neural Engine is the default | [measurements/model-benchmark-run1.txt](measurements/model-benchmark-run1.txt), [measurements/model-benchmark-gpu-resources.txt](measurements/model-benchmark-gpu-resources.txt) |
| Stop to text, live | 0.11 to 0.80 s from the stop press to the finished transcript across the live scenarios that produced one, with one outlier of 2.5 s | [measurements/live-scenarios.txt](measurements/live-scenarios.txt) |
| Transcript to text in the field | 0.03 s in TextEdit, 0.05 s in Chrome. The first dictation in a Chromium-based browser or Electron app after launch takes 0.6 s more, once | [measurements/insertion-timing.txt](measurements/insertion-timing.txt) |
| Word error rate (word-level edit distance divided by the number of reference words) | 0.81 to 2.11 % on recordings fed to the streaming pipeline | [measurements/streaming-benchmark.txt](measurements/streaming-benchmark.txt) |
| Memory (physical footprint, the figure Activity Monitor shows) | 96 MB idle with the model loaded; 49 to 53 MB peak in the streaming benchmark for 3 and 16 minute inputs | [measurements/streaming-benchmark.txt](measurements/streaming-benchmark.txt) |
| Idle CPU | 0.0 % | [measurements/streaming-benchmark.txt](measurements/streaming-benchmark.txt) |
| Self-test | 11 of 12 synthetic fixtures pass | [measurements/selftest.txt](measurements/selftest.txt) |

## Architecture

```mermaid
flowchart LR
  Key[Fn key] --> Tap[HID event tap thread]
  Tap -->|lock-free queue| Main[Main thread: HotkeyStateMachine + DictationController]
  Main --> Capture[AVCaptureSession, 16 kHz mono]
  Capture -->|samples| Stream[StreamingTranscription worker]
  Stream --> VAD[Silero VAD, CPU, 256 ms frames]
  VAD --> Windows[Overlapping speech windows]
  Windows -->|14.5 s windows, 12.5 s hop| ASR[SpeechTranscriber: Parakeet Ultra on Core ML]
  ASR --> Text[TranscriptPipeline: profile, corrections]
  Text --> Repair[Optional transcript repair]
  Repair --> Insert[TextInserter: AX insert, then paste]
  Insert --> App[Focused app]
  Repair --> Files[History SQLite + Markdown files]
```

In the diagram, HID is the human interface device layer, where the system receives keyboard events. VAD is voice
activity detection, which rates each frame of audio as speech or not speech. AX is the macOS Accessibility interface.
Silero is the VAD model and Parakeet Ultra is the speech model.

| Module | Role | Main files |
|---|---|---|
| `DictationCore` | Pure logic with no AppKit dependency, unit tested | `HotkeyStateMachine.swift`, `EventTapSharedState.swift`, `TextInjection.swift`, `ClipboardPasteTransaction.swift`, `MicrophoneSilenceMonitor.swift`, `SpeechWindowBuffer.swift`, `TranscriptOverlapMerger.swift` |
| `DictationEngine` | Model download, validation, local loading, transcription, VAD, streaming | `ModelManifest.swift`, `ModelStore.swift`, `SpeechTranscriber.swift`, `StreamingTranscription.swift` |
| `TextProcessing` | Deterministic text cleanup and per-app profiles | `TranscriptProcessor.swift`, `VocabularyCorrections.swift`, `TranscriptProfile.swift`, `CorrectionObservation.swift`, `CorrectionExtractor.swift`, `LearnedCorrections.swift`, `WordLexicon.swift` |
| `TranscriptHistory` | SQLite history | `TranscriptHistoryStore.swift` |
| `MoonRendering` | Shared Metal drawing, surface maps, native canvas and deterministic offscreen captures | `MoonRenderer.swift`, `MoonCanvasView.swift`, `Moon.metal` |
| `LocalDictation` | The app: controller, event tap, audio capture, text insertion, interface | `Session/DictationController.swift`, `Hotkeys/HotkeyEventTap.swift`, `Recording/AudioRecorder.swift`, `Insertion/TextInserter.swift`, `Learning/CorrectionObserver.swift`, `Settings/SettingsWindow.swift`, `Display/HeadsUpDisplay.swift` |

### Threads

| Thread | Work | Constraint |
|---|---|---|
| Hotkey event tap (own thread, own run loop) | Copies each key event into a ring buffer of 512 slots (511 events fit), decides from atomic variables whether to swallow the event, and signals the main run loop | The callback allocates nothing and takes no locks or I/O. macOS disables a tap that takes too long |
| Main | State machine, controller and interface | |
| `LocalDictation.AudioCapture` queue | `AVCaptureAudioDataOutput` delivers 16 kHz mono Float32 samples, which go to `StreamingTranscription` | A lock guards the consumer reference and is not held while the consumer runs |
| Streaming worker (detached task, user-initiated priority) | VAD for each 4096-sample frame and transcription of each overlapping window while the user is still talking | A single consumer, so frames stay in order |
| Core ML | The encoder runs on the Neural Engine. The preprocessor, decoder, joint and VAD run on the CPU | |

## Lifecycle of one dictation

1. The user presses and releases Fn with no other key between the two events. In toggle mode, the default,
   `HotkeyStateMachine` then emits `toggle`. Hold modes are described under Hotkeys.
2. `DictationController` records the focused app and its focused Accessibility (AX) element, starts an
   `AVCaptureSession` (the AVFoundation capture session), and shows the HUD (heads-up display). A `RecordingTranscription`
   starts `StreamingTranscription` immediately when the model is ready. During loading it accepts audio into memory
   first, then hands the buffered and live samples to the same streaming worker in capture order. The start cue plays once the microphone delivers its first samples, so speech after the cue is never
   clipped. The microphone is on from this step until step 5.
3. The capture queue passes samples to the streaming worker, which evaluates 4096-sample (256 ms) frames with
   Silero. Speech starts at probability 0.5. After speech, the worker uses a 0.35 continuation threshold while no
   more than three preceding frames have been classified as nonspeech, then returns to 0.5. The detector reports trailing silence for the optional auto-stop only; windows are never trimmed or skipped by VAD before decoding so quiet and whispered speech are preserved.
4. The worker transcribes 14.5 s windows every 12.5 s, keeping two seconds of overlap in memory. It joins successive results at
   matching, similarly timed words near the middle of their overlap. A recording no longer than one window needs one
   decode. When timings are missing, empty, nonmonotonic or inconsistent with the model text, the worker keeps the existing result, decodes only audio not
   already covered, and starts a fresh window. The literal unknown-token marker is removed without guessing punctuation.
5. The user presses Fn again. Capture stops and, if audio extends beyond the last full window, the worker decodes at
   most one remaining window, plus a short fallback decode if timings are unusable. Recordings under 0.3 s are dropped
   without transcription, so a stray tap of Fn does nothing and Fn's own shortcuts keep working. The capture stream
   retains pending samples until the worker consumes them. It does not impose a fixed queue limit; the app's recording
   duration setting limits a session to at most 60 minutes.
6. `TranscriptPipeline` applies the target app’s profile and runs any eligible text repair (see Text processing). `TextInserter` then checks that the
   same element still has focus and inserts the text.
7. The app writes the text to the history and to `~/Desktop/Transcripts/<date>/<time> <first words>.md`, each only when
   turned on. It writes after insertion, or after the parked moon appears. A password-field refusal, a cancellation,
   the Suppressed profile and a recording cut short by a capture failure write nothing.
8. When Learn from my fixes is on, a confirmed insertion starts a `CorrectionObserver` on that field (see Learning
   from corrections). A parked or refused dictation starts none.

Fn pressed while an earlier dictation is still transcribing or inserting starts the next dictation at once. The press
is never ignored. Only one dictation records at a time. Earlier dictations keep transcribing and insert into their own
targets, and each waits for the dictation before it, so text arrives in the order it was spoken.

Recording does not wait for an installed model to finish loading. Buffered audio uses the existing recording limit,
with a sample-count cap as well as the recorder's duration timer. At 16 kHz Float32, the maximum 60-minute setting
holds at most 230,400,000 sample bytes per recording, excluding container overhead. Audio never reaches disk.
When the model becomes ready before stop, transcription catches up while capture continues. When stop comes first,
the completed recording waits, with the transcribing moon visible, and then uses the same focused-field validation,
text processing, insertion and Park paths as any other dictation.

A model load failure or 120-second wait from recording start ends the active wait and plays the existing failure
sound. Capture already in progress continues within its original limit. A recording still waiting for the speech model
has no deadline: it stays in memory until the model arrives, the user cancels it or the app quits. Once transcription
can start, a stopped recording has 120 seconds; the watchdog then cancels it and shows Park with a logged timeout,
without copying text it does not have. When the model recovers after the wait ended, these recordings retain their
delivery order and use Park instead of automatic insertion. Recovery respects suppressed profiles and secure fields. It copies only if the clipboard has not changed since stop; otherwise Paste
last text retains the result. Escape cancels retained recordings under the same rule as pending transcriptions.
Sleep ends capture, microphone interruption preserves the partial recording for Park, and another trigger press while
waiting starts a new recording without replacing the earlier one. Silence auto-stop starts evaluating speech once the
model is ready; the recording limit and Escape work throughout loading.

Every stopped delivery records exactly one terminal outcome: insertion, Park with its reason, or refusal. Empty
recognition, suppression, secure fields, cancellation and errors are logged refusals. A transcript has ten seconds
from recognition to delivery, including any wait for an earlier delivery. Expiry parks the text with a timeout
reason, preserves newer clipboard contents, and prevents the worker from later starting another insertion. Ordering
waits for the preceding delivery's terminal outcome, not its worker task or history write. Successful insertion into
setup's field is logged through the same boundary. Setup never receives a dictation captured for another application.

Paste Last Text works during other recording or transcription work. The last usable transcript stays in memory until
a newer usable result replaces it or the app exits; short, empty, suppressed and cancelled recordings do not erase it.
Missing text or a missing target is logged. Without a focused application, the command copies the text for recovery.

Escape cancels the recording if one is running. Otherwise it cancels every dictation that is still transcribing. Each
dictation has an identifier. A transcription that finishes after its dictation was cancelled never inserts.

## Speech model

The app loads [Parakeet Ultra](https://huggingface.co/FluidInference/parakeet-ultra-coreml/tree/95eaa59a39d4394f047a4dc5cce480388a60d1b6)
from the pinned model revision `95eaa59a39d4394f047a4dc5cce480388a60d1b6`.
The installer verifies each file's size and SHA-256 against the [manifest](model/model_manifest.json).
The 19 speech-model files total 632,165,199 bytes. With the five Silero files, the download totals 633,228,624 bytes.
The installer keeps the four precompiled Core ML directories, vocabulary and model card together under
`~/Library/Application Support/LocalDictation/Models/<speech-revision>/`. After verifying the installation and
loading Ultra and Silero, the app removes the old Bark cache and other identified speech-model revisions in the
background. It preserves the current revision and the separate `silero-vad/` directory. Ultra's int8 encoder accepts
a 15-second input and uses the Neural Engine by default. The preprocessor, decoder and joint run on the CPU. The app prefixes each window
with 250 ms of silence and subtracts that offset from the token timings. Each window starts with a fresh decoder
state. `SpeechTranscriber` reads the components and vocabulary from disk and selects
[`AsrModelVersion.ultra` in FluidAudio](https://github.com/FluidInference/FluidAudio/blob/5be40c5efd544dfa8dcc6feea22c8068e5a10763/Sources/FluidAudio/ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift).

The app loads one encoder and attempts one warm-up. A silent warm-up failure is logged and dictation remains ready.
At recording start it requests another warm-up only if the encoder
has never run or more than 25 seconds have passed since its last inference. Speech predictions reset the same
monotonic clock. The model card and app bundle carry the CC BY 4.0 attribution.

Silero VAD comes from the repository `FluidInference/silero-vad-coreml`, revision `b419383`, under the MIT license. It
is a precompiled `.mlmodelc` (the compiled Core ML format) of about 1 MB, pinned by SHA-256 digest like the speech model
and downloaded with it.

## Hotkeys

- The hotkey listener is a `CGEventTap` at the HID level, created with `.defaultTap` so that it can swallow keys. A tap
  swallows a key when its callback drops the event, so no app receives it. The tap requires the Accessibility
  permission. It does not need Input Monitoring.
- The trigger is Fn, Right Option, Right Command, or any non-modifier key with an exact set of modifiers (the set can be
  empty). A key with an exact set of modifiers is a chord.
- F18 with no modifiers is an additional trigger that acts exactly like the configured one. No Apple keyboard has
  F18, so a mouse button mapped to F18 in the mouse's own software, starts and stops dictation
  without a remapping tool running in the background. A mouse cannot send Fn itself. It is stored as
  `acceptsAdditionalTrigger`, on for a new installation. A settings file without the key, as an upgrade from 1.x has,
  leaves it off, so upgrading takes no key away from other apps. F18 also starts dictation, under the dictation key in
  General, turns it on and off.
- A press counts only when it is clean: no other modifier is held when the trigger goes down, and no other key goes down
  before the trigger comes up. Shortcuts that combine the trigger with another key, such as Fn with an arrow key,
  therefore keep working.
- The app has three modes. Toggle, the default, starts or stops recording on each clean press. Hold records while the
  trigger is held. Hold-with-double-tap-to-lock behaves as hold and, after a quick double tap (each tap at most 0.3 s,
  with at most 0.35 s between them), keeps recording on until the next clean press.
- The tap swallows these keys: the trigger when it is an ordinary key, F18 while the additional trigger is on, the
  re-paste chord (⌥⇧V by default), which inserts the last transcript again, the pause chord (unset by default), which
  turns the trigger and re-paste hotkeys off and on, and Escape while a dictation is active. It also swallows the
  autorepeats and key-ups of a swallowed key-down. Modifier changes always pass through.
- **Stop and send** in General is off by default. During ordinary recording, enabling it lets ⌘↩ finish the
  recording. The app runs the normal transcription, repair, snippet and insertion steps. Once insertion succeeds,
  it waits 100 ms, checks the original app, window and field, and verifies the inserted text at the caret. An editor that exposes only its value can confirm an exact append. Only then
  does it post one marked Command-Return key pair to the original process. The receiving app decides what the shortcut
  does. If the editor cannot confirm insertion or focus has moved, the app withholds the shortcut, plays the failure
  sound and says so in the menu. Escape cancels pending submission.
- ⌘↩ also works after the recording has stopped and before the text is in. The app keeps it from the target app and
  sends it after the text, once, however often it is pressed. This applies to the latest ordinary dictation while its
  app is in front. Pressed in another app, it passes through. It also passes through while that dictation cannot be
  sent: an edit, an interrupted recording, a password field, an app that takes no dictation, or a recording waiting for
  an unavailable model. A Right Option held to talk is not counted as part of the shortcut. Paused and Select-to-Edit
  sessions, and an idle app with nothing pending, keep the host app’s usual Command-Return behavior. A panel that takes
  keys without becoming the frontmost app, such as Spotlight, does not count as another app.
- **Edit selection** in General starts Select-to-Edit. Assign a regular shortcut such as ⌥⇧E or press and
  release two or more modifiers together, such as Fn + Control. A key pressed while a modifier-only chord is
  down cancels that Edit shortcut. Select text and press the shortcut to record a spoken instruction. Press it
  again to finish, or hold it for at least half a second and release it. The app reads the
  selection through Accessibility. Chromium and Electron editors can fall back to Command-C with clipboard restoration.
  AI settings let you choose Same as Repair, Apple Intelligence, or a separate cloud provider and model for
  Edit selection. Both features honor the shared app exclusions. Edit selection is also blocked in terminals and
  protected fields. The app checks focus and selection before pasting the replacement in one undoable step. If focus
  moves, the result is available through Paste last dictation (⌥⇧V by default).
- When macOS disables the tap, for a timeout or by user input, the callback re-enables it at once and the main thread
  logs the event.
- Secure Event Input is a macOS mode that an app enables to keep key events from other processes. While another app
  holds it, event taps receive no key events, so the hotkeys cannot work. The app polls for it every second, including
  while the menu is open, and adds a lock badge to the waveform menu-bar icon. The menu opens with a disabled row,
  “Shortcuts Blocked by <App>”, that names the application using secure input. Attribution first checks `kCGSSessionSecureInputPID` in
  `CGSessionCopyCurrentDictionary()`, then the current user's on-console entry in `IOConsoleUsers` at the I/O Registry
  root. The IOService plane entry does not expose these sessions on the release-check Mac. The PID key is not a
  guaranteed public API: when macOS omits it or the process name is unavailable, the app keeps “Another app” rather
  than guessing from the frontmost app. Terminal's Secure Keyboard Entry attribution still needs a desktop check.
  No on-screen notice appears.
- The app reinstalls the tap after the Mac wakes from sleep. It disables App Nap (the macOS feature that throttles idle
  apps) by starting an activity with the option `userInitiatedAllowingIdleSystemSleep`, which still lets the Mac sleep.

## Getting text in

`TextInserter` probes the focused AX element, and `InjectionPlanner` chooses the insertion methods from the result:

- Password fields (`AXSecureTextField`) are refused, and so is any element of an app that holds Secure Event Input. The
  moon fades out in place. The app does not copy or keep the text.
- No editable element: Park shows the copy mark if text was copied. The text is placed on the clipboard only if it
  has not changed since recording stopped.
- `AXSelectedText` settable and the value readable: insert through Accessibility first, then paste.
- Otherwise: paste.

Each method returns one of three results:

- Delivered: the text demonstrably arrived.
- Not delivered: the text demonstrably did not arrive, because the field reads back unchanged.
- Uncertain: something was sent that may still arrive.

The chain moves to the next method only after "not delivered". After "uncertain" it stops and shows the parked moon,
so the text is never inserted twice.

Accessibility insertion sets `AXSelectedText` and reads the field back for up to 0.5 s. Chromium-based browsers and
Electron apps accept the call without inserting, so their field reads back unchanged. The app remembers each application
where that happened and pastes first there for the rest of the session, which saves the 0.5 s read-back on every later
dictation. Each check reads the insertion
point and character count, and the full value only once one of them has changed, so a long document is not read in
full every 20 ms.

Stopping capture records the pasteboard change count before stopping the recorder. Every automatic clipboard write,
including no-field and focus-moved misses, Accessibility fallback, model or microphone recovery, delivery timeout and
paste insertion, uses that boundary. A newer copy is preserved and Park uses the newer-clipboard reason and VoiceOver
announcement, with no copy glyph. The transcript remains available through Paste Last Text. Explicit Paste Last Text
starts a new boundary at that command, so it can recover text without overwriting a copy made while recovery is pending.
Paste rechecks the count after snapshotting promised data, immediately before writing. Restoration and conversion from
on-demand to plain text require the transaction's own change count to remain current.

Contents that arrived from another device through Universal Clipboard, marked by the type
`com.apple.is-remote-clipboard`, are the one exception. They are not a copy made on this Mac, so they neither count as a
newer copy nor stop a write, and an unread transcript may replace them. The app never reads their data, because reading
fetches each type over the network on the main thread. Their snapshot is therefore empty: after a paste the clipboard
here is empty, and the other device still holds them. The Command-C fallback of Edit selection likewise ignores them.
Unit tests cover this with a private pasteboard that carries the marker. It has not been tested against a second device.

Every dictation the app puts on the clipboard by itself, for a paste or after a miss, is written with
`NSPasteboard.ContentsOptions.currentHostOnly`, so Universal Clipboard does not offer it to other devices. A restored
clipboard and the Copy button in History are written as ordinary copies. The option leaves nothing on the pasteboard
that a test can read back, but the system log shows its effect. On macOS 27.2 each of these writes was marked local
(`make-generation-local`) and no update was sent for it, while an ordinary write was advertised and another device asked
for its types three seconds later.

Paste writes the transcript to the clipboard as on-demand pasteboard data (`NSPasteboardItemDataProvider`), which calls
back into the app when a process reads it, and then posts Cmd-V. If the write fails, the app posts no shortcut and
restores the previous contents if it still owns the clipboard. The read confirms the paste. macOS calls back only for
the first read and serves later reads from its own copy, so a clipboard manager that reads first hides the target's
read. The app therefore restores the user's previous clipboard once the field shows the text, or 1 s after the first
read where the field cannot be read, unless another process wrote to the clipboard in the meantime. If no process reads the data within 1.5 s, the Cmd-V may still be
handled late. The transcript then stays on the clipboard, never the previous contents, which a late paste would insert,
and Park shows the copy mark. The chain has no typing step, because after an unread paste, typing could insert the
text twice.

Before each method the app resolves the currently focused element against the recording-time target. The same
frontmost process and `CFEqual` element identity remain the fast path, with a window mismatch rejected. A replacement
object requires the same window and immediate parent by `CFEqual`, identical role, subrole, AX identifier, DOM
identifier, placeholder and frame, and at least one nonempty identifier or placeholder. Capture reads the focused
element's own attributes and checks the parent's child count. If the count is one, it confirms that child is the
captured field. Only then can a changed reference qualify for insertion. At delivery the replacement must be the
unique matching child (up to 256 children). A changed reference without evidence from both times sends the text to Park.
Snapshots exclude text and selection. The current matched object is used for insertion and read-back, and secure or
noneditable replacements are refused before each attempt. Parent recreation, layout changes and unnamed fields can
still cause conservative fallback. Replacement during an unconfirmed Accessibility attempt cannot prove non-delivery
from the stale object's unchanged value, so it stops as uncertain without a paste retry. The parked moon offers recovery without displaying transcript text.

Before inserting, `TextInserter` reads up to two characters on each side of the selection (`AXStringForRange`, 50 ms
timeout) and `CursorInsertionFormatter` fits the text to them: a space after a word, closing punctuation, an
ellipsis, a closing straight quote or backtick, or an emoji, no space after an opening bracket, quote or backtick, a
slash or `@`, no doubled spaces, a trailing space before a following word, and no dictated period before a period or
comma already in the field. Profiles that capitalize lowercase an ordinary first word in the middle of a sentence and
capitalize one after a sentence end; names, acronyms and "I" keep their capitals, and text that opens with a voice
snippet keeps the case it was saved with. The
`.terminal` profile is never changed, and neither is a field whose selection lies outside its reported length, as a
stale Chromium caret does.

## Text processing

Voice snippets (`VoiceSnippetExpander`, stored as `voiceSnippets` in `settings.json`) run after the steps below: a
trigger matches whole words, ignoring case and punctuation, as the whole dictation (replaced by the saved text exactly)
or as a run of words inside it. Repair edits the text before expansion, so saved text never reaches a repair model.

Each step is optional and runs in this order:

1. Scratch that: the spoken command "scratch that" deletes everything from the start of its sentence through the
   command. When the command opens its own sentence, it deletes the previous sentence.
2. Spoken punctuation: words such as "period", "comma" and "new line" become symbols.
3. Filler removal: "um", "uh", "erm", "uhm" and "hmm" are removed, and so is "like" when it appears as ", like," or as
   "Like," at the start of a sentence.
4. Vocabulary corrections: listed mishearings are replaced with their canonical terms. Applied learned corrections
   run in the same step, after the listed ones.
5. Capitalization: the first letter of the text and of each sentence becomes a capital. A word that already contains a
   capital stays as it is.
6. Final punctuation: a period is appended when the text ends with a letter or digit.

Whitespace is then normalized: runs of spaces collapse, and the ends are trimmed.

A profile sets which steps run for the app that receives the text. The app identifies that app by its bundle
identifier. Per-app overrides in the settings take precedence over this table.

| Profile | Apps | Steps |
|---|---|---|
| Verbatim (default) | everything not listed | vocabulary corrections only, and only when turned on |
| Chat | Slack, Discord, Messages, Telegram, WhatsApp | all steps (vocabulary corrections only when turned on) |
| Code | VS Code, Cursor, Zed, Xcode, T3 Code | as Verbatim; never presses Return |
| Terminal | Terminal, iTerm2, Warp, Ghostty | as Code; kept separate so features that edit text already in the field can skip terminals |
| Suppressed | 1Password, Bitwarden, Passwords, Dashlane, LastPass, KeePassXC | nothing is inserted |

Vocabulary corrections are stored in `vocabulary.json`, shaped
`{"corrections": [{"canonical": "Claude Code", "mishearings": ["cloud code"]}]}`. Matching is case-insensitive, respects
word boundaries, and takes the longest match first. The app creates the file from its built-in list when the file does
not exist. A file that does not parse is left untouched, and the app uses the built-in list.

### Learning from corrections

Learn from my fixes is off by default and works only while Apply my corrections is on. When it is on, the app follows
the field it has just inserted text into, to see whether the user fixes a word there, and turns a repeated fix into a
correction of its own. The whole path is deterministic. It runs no model and opens no connection. The settings key is
`correctionLearning`, with `isEnabled` and `confirmationsRequired` (1 to 3, default 1).

**When a field is followed.** Only after a confirmed insertion, and only when the target passes the gate that text
repair uses (`TranscriptRepairContext.permitsRepair`): no password field, no Secure Event Input, no known password
manager, no “Do not insert” profile and no app excluded from repair. Setup's practice field is not followed. The
observation is discarded without a result when Secure Event Input turns on, when the focused object turns out to be a
password field, when the Mac sleeps, when the app quits and when either setting is turned off. The event log records
how an observation ended and how many corrections it produced. It never records words.

**Cost.** `CorrectionObserver` holds one repeating timer while it follows a field and none otherwise. It reads the
field's length and selection once a second and 0.2 s after the last key press, and copies the text only when one of them
moved or a key was pressed. Each of these calls waits at most 0.2 s for the other application, and an application that
stops answering ends the observation within about a second. When the observation
ends, the timers are invalidated and nothing is scheduled, so an idle app does no work for this feature. Measured in
TextEdit, Chrome and Electron, the process used 0.13 % of one core while it followed a field and 0.01 % afterwards.
Key presses
come from the events the hotkey tap already forwards to the main thread. The tap callback is unchanged. Pressing the
trigger stops the timers at once and takes the last reading on the next turn of the main run loop, so starting a
recording never waits on another application.

**Finding the passage.** `CorrectionObservation` is a state machine with no reference to the field. It finds the
inserted text in the field's value by its own words: a literal search that must start and end at word boundaries, after
no-break spaces (U+00A0, U+202F, U+2007) become spaces. Trailing whitespace is ignored, because web views add and
remove a final newline on their own. The insertion point is only a hint. It is used when the text occurs more than
once, and then it must sit zero to two units after exactly one occurrence. Otherwise the passage is ambiguous and
nothing is followed. A passage that has not appeared within 2 s is given up. Fields longer than 50,000 UTF-16 units are
not followed.

From then on a reading counts only when everything before and after the passage is unchanged and the passage still
holds a word, is at least a quarter of its original length and at most twice that plus 256 units. Anything else, such as
a value cut short, an emptied field or an edit elsewhere, is an unrecognized reading. One that lasts under a second is
ignored, which covers web views that report an empty value while they redraw.

| Ending | Condition | The edit is reported when |
|---|---|---|
| New dictation | The trigger is pressed, or text is about to be inserted again | every key press is at least 0.15 s older than the last reading |
| Committed | Return or Enter, then the field empties or is replaced within 2 s, as when a message is sent | the same |
| Field lost | The field is unreadable or unrecognized for 1 s | the text stood unchanged for 1 s after the last key press |
| Focus moved | Focus is elsewhere for 5 s | the same |
| Window | 60 s have passed, or up to 70 s while the user is still typing | the same |
| Passage not found | The inserted text never appeared as one unambiguous passage | never |

A correction that has stood for a second stays valid when the user later edits another part of the field. A fix typed
less than about 0.2 s before Return is not learned, because no reading shows it.

An observation also reports the passage the user kept, when that is known to be their finished text: after an edit
that is reported, or unchanged when they sent it or left it for the whole window. Dictating again, moving focus away
and a field that vanished without a Return are not decisions to keep the text, and report nothing. The kept passage
withdraws proposals, as described under Storage.

**What counts as a correction.** `CorrectionExtractor` compares the passage before and after, word by word, with
surrounding punctuation removed. It considers only replacements of one to three words by one to three words that touch
an unchanged word and do not cross clause punctuation or a line break. Words typed after the passage are ignored.
Deleted words yield nothing. An edit with more than three replaced or deleted runs is a rewrite and yields nothing, and
so is one that removes more than half of the words. A long passage may hold one run for every ten words, so four names
fixed in a 60-word dictation are four corrections. Each replacement must then pass every guard:

| Refused | Example |
|---|---|
| Numbers, money, percentages and number words that differ | “15” to “50”, “to” to “two” |
| Weekdays, months and times of day that differ | “Monday” to “Tuesday” |
| Negation added or removed | “can” to “can't”, “now” to “not” |
| Opposites: a listed pair, a negating prefix, or opposed prefixes or suffixes on one stem | “online” to “offline”, “internal” to “external”, “able” to “unable” |
| Function words on either side, also beside a word that only changed capitals | “in” to “on”, “a gold” to “the Gold” |
| A grammatical ending, apostrophes or quotation marks, or the case of a first letter | “test” to “tests”, “lets” to “let's” |
| The replacement is the beginning of the original, as while a word is being deleted | “codec” to “cod” |
| Web addresses, e-mail addresses, paths, handles and names with underscores | “docs/read me”, “@alice” to “@alicia” |
| A domain or file name changed into another | “github.com” to “gitlab.com”, “main.swift” to “app.swift” |
| Fewer than two letters, or one side over three times as long as the other | “x” to “y” |
| No unchanged word beside it, as when the whole field was retyped | |

**How much evidence is needed.** `WordLexicon` answers two questions. A word is everyday when it is written in
lowercase letters and is found, itself or as a regular inflection, in `/usr/share/dict/words`, which is mapped and
never loaded. A word is real when it is everyday in any capitals or when the system spell checker (`NSSpellChecker`,
English) accepts it as written. The word list dates from 1934, so “email”, “online” and “codec” are real words that
are not everyday words. Without a spell checker every word counts as real, which is the cautious answer. Two phrases
sound alike when their letters are at least 70 % similar by edit distance, or their consonant sounds are at least 66 %
similar. A plain word is a real word written in lowercase, and a hyphenated compound counts by its parts.

| Replacement | Example | Observations needed |
|---|---|---|
| Same letters with other spacing, capitals or punctuation, into a name or a term | “git hub” to “GitHub” | `confirmationsRequired` |
| Same letters, real words into plain words | “on call” to “on-call” | one more |
| Sounds alike, and the recognizer wrote a spelling that is not a real word | “Toshiva” to “Toshiba”, “kodex” to “Codex” | `confirmationsRequired` |
| Sounds alike, and the recognizer wrote real words | “codec” to “codex”, “email” to “Gmail”, “velvet tray” to “velvet trace” | one more |
| Does not sound alike, and one side is not plain words | | one more |
| Does not sound alike, plain words on both sides | “meet” to “talk” | never: it is a rewording |

The rule behind the table: when the recognizer wrote real words, the user may mean those words another time, so one
fix is not proof. Replaying recognizer output against human references showed the cost of ignoring this. One fix of
“email” to “Gmail” taught a rule that then rewrote every correct “email”.

A single ordinary word is never learned alone, because the rule would rewrite it everywhere. It is learned together
with the content word beside it, so “tray” to “trace” after “velvet” becomes “velvet tray” to “velvet trace”. With
no such word beside it, nothing is learned. One edit counts once per pair, however often the pair occurs in it.

**Storage.** Learned corrections live in `learned-corrections.json`, apart from `vocabulary.json`, which this feature
never writes. The file is owner-only and shaped
`{"version": 1, "corrections": [{"mishearing": "codec", "canonical": "codex", "observations": 1, "isActive": true,
"evidence": "soundsAlike", "needsExtraConfirmation": false, "applicationName": "Notes",
"applicationBundleIdentifier": "com.apple.Notes", "firstObserved": "…", "lastObserved": "…"}]}`. An entry is applied
once `isActive` is true. Hand edits apply while the app runs. A file that does not parse, or that a later version
wrote, is never overwritten: nothing is learned or applied until it reads again.

- `vocabulary.json` wins every disagreement. A pair that it already covers or that would contradict it is not recorded,
  and at apply time a learned entry that conflicts with it is dropped.
- One mishearing maps to one spelling. A second spelling stays a proposal until the first is removed, and learned
  corrections are never chained.
- Changing an applied spelling back to its mishearing removes the entry.
- A proposal is withdrawn when the user keeps its mishearing in a later dictation: they mean those words at least
  some of the time. An applied entry is never withdrawn this way, and neither is the pair corrected in the same edit.
- A proposal that is not confirmed within 30 days is dropped. The file holds at most 500 entries; proposals are dropped
  first, oldest first, and applied entries never.
- `LearnedCorrections.boostingTerms(preferringApplication:)` lists the applied spellings, those learned in the target
  application first, then most observed first. The context vocabulary uses it as part of Tier 3.
- An edit that removes a word the acoustic booster inserted records a `(term, original)` pair in `blockedBoosts` in the
  same file. The booster rejects any later window whose rescoring would make that replacement again, until the user
  allows it again in Learned Corrections.

### Context vocabulary

Settings > Text offers Names on screen, an optional 103 MB vocabulary booster. New installations and upgrades can dictate with
Parakeet Ultra and Silero while the booster is absent, downloading or unavailable. Download verifies the two
compiled Core ML components, vocabulary and tokenizer, 12 files totaling 102,802,455 bytes. Each file must match
its pinned size and SHA-256 before publication. Cancellation and retry reuse verified files. The installer writes
a separate receipt under `Models/parakeet-ctc-110m/<revision>/` when verification finishes. See the
[pinned inventory](model/ctc_110m_manifest.json) and
[FluidInference's conversion of NVIDIA's Parakeet model](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml/tree/accdafd8cf8a2ff1cabe3c11e54416b405d409aa).

At launch and after the optional download, `ModelController` checks the receipt, verifies the file digests off the main thread, then loads
the booster with `CtcModels.loadDirect`. Tokenization reads the same directory. Dictation can start during loading.
Once the booster is installed, the Names on screen switch in Settings > Text turns boosting and context collection off or
back on for subsequent recordings.
With the booster enabled, each recording ranks up to 25 terms from three sources:

1. The screen supplies the focused window title and about 800 characters before and 200 after the insertion point.
   Ghostty supplies the tail of its scrollback. In T3 Code, Claude, ChatGPT, Cursor, Slack, Chrome, Safari and Notes,
   a worker also samples visible static text, headings and links inside the focused window. It visits up to 120
   accessibility nodes and collects up to 4,000 UTF-16 units of pane text, skipping controls, navigation regions
   and sidebars. Focus and secure input are checked again after reading. Dictionary and spell checks remove ordinary
   words unless capitalized mid-sentence at least twice. Acronyms and technical identifiers can qualify directly.
2. In code editors and terminals, window document and title paths (including elided paths) and descendant process
   working directories identify a repository. If those processes point to several repositories, an exact directory
   name in the window title must identify just one. The app reads the branch and up to 12 recent file names. It uses
   `sysctl` and `proc_pidinfo` in process, skips symlinked and protected paths, and launches no helper.
3. When corrections are enabled, learned spellings and manual vocabulary supply personal terms.

The screen and the repository never offer a compound of ordinary words, such as `StatusMenu` or
`text_inserter.swift`, unless the user's own vocabulary holds it, because boosting one writes an identifier into
ordinary speech. A name is split at spaces, hyphens, underscores, slashes, dots and camel-case boundaries. It is dropped
when it has two or more words and each is ordinary: in the system word list or, for a word of three letters or more
that the list lacks, accepted by the spell checker. A word the checker has no time to judge counts as ordinary.

Terms in multiple sources rank first. The initial allocation gives 12 places to the screen, six to the repository
and five to personal vocabulary. Remaining places go to other qualifying terms. Accessibility requests use a
50 ms timeout and harvesting has a 400 ms work budget. Stopping a recording gives a pending vocabulary provider
at most another 150 ms. Chromium and Electron accessibility enablement is cached by process identifier.
Secure Event Input, password fields, password managers, suppressed profiles and repair exclusions disable all tiers.
The harvested list stays in memory for the recording, never enters an application log and is not part of a repair
request. A term that boosting put into the transcript is part of the text, so it reaches cloud repair, history and text
files when those are on. A replacement keeps the recognizer's start and end times for the words it covers, so
overlapping windows still merge by when each word was spoken.

Learned corrections are applied in the deterministic vocabulary step only. They are not added to the repair glossary,
so cloud repair never receives the list.

### Text repair

Repair runs after deterministic processing and before insertion. Local repair defaults on when Apple Intelligence is
available. The app proposes specific edits from saved corrections, known pronunciations, spelled acronyms and
repeated words. The on-device model can approve only those edits. The app checks every approved identifier, original
UTF-16 span and overlap before applying the selection.

Cloud mode sends prepared transcript text to the selected provider. Apply my corrections adds canonical spellings from
`vocabulary.json` and `textRepair.customTerms`. Aliases and audio stay on the Mac. The API key is a credential for the
selected provider or Custom origin. Test sends a fixed everyday sentence with an empty corrections list.

| Provider | Endpoint | Automatic model |
|---|---|---|
| OpenAI | OpenAI Responses, storage disabled | `gpt-6-luna`, then the newest listed Luna |
| Anthropic | Anthropic Messages | `claude-haiku-5-5`, then the newest listed Haiku |
| OpenRouter | OpenAI-compatible Chat Completions | `openai/gpt-6-luna`, then the newest listed OpenAI Luna |
| Custom (OpenAI-compatible) | Chat Completions at the configured base URL | The only listed model, if there is exactly one |

OpenAI starts at reasoning effort `none`. A parameter rejection retries with `low`, then omits reasoning. Anthropic
requests disabled thinking and low effort, removing an individual setting only on its recognized HTTP 400 rejection.
Chat Completions sends system and user messages and an output-token limit. A parameter rejection can remove the limit.
All three protocols refuse redirects and incomplete responses.

Saving a key validates it with `GET {base}/models`. Anthropic follows pagination. OpenRouter filters for active text
models; its menu groups every model after the recommended one by vendor under More Models. Other providers list three
models directly, the recommended model and the current choice among them, and put the rest under More Models; a
provider with four models or fewer lists them all. Catalogs belong to provider endpoints, not tasks, so both
task menus list the same models. Opening Settings reads which presets have saved keys and loads the catalog of each
listed provider; a provider without a key is never contacted. Where each key is saved is read from Keychain and the key
file once and kept in memory until a key is saved or removed in Settings, so a window that becomes key, an app
activation or a return to the AI tab reads nothing again. Each endpoint caches the last successful catalog for 24
hours under `~/Library/Caches/<bundle identifier>/CloudModelCatalogs.json`. A failed refresh retains the cached recommendation.
An explicit model ID survives catalog failure or removal from the list. Custom accepts a server without a key and a
manually entered model ID when the server has no catalog. Presets require a key. HTTPS works for internet services.
Plain HTTP is restricted to local names, loopback, private and link-local addresses. Custom credentials are scoped
to the normalized scheme, host and port. A capture-time choice of cloud destination cannot authorize a later endpoint.

The v1.2 Settings schema stores these fields in `settings.json` under `textRepair`:

| Field | Meaning |
|---|---|
| `mode` | `off`, `appleIntelligence` (initial default), or `cloud` |
| `offlineFallback` | Permit on-device fallback in Cloud mode, initially true |
| `provider` | `openai`, `anthropic`, `openrouter`, or `custom` |
| `baseURL` | Custom server URL, initially empty |
| `modelID` | Explicit selection, or an empty string to follow the recommendation |
| `excludedApplications`, `customTerms` | Existing repair exclusions and optional correction spellings |

The top-level `customServers` list holds the base URLs of custom servers added under Provider keys. It is optional and
reads as empty in older files. A custom server a task already uses is listed whether or not it is in the list, and is
written to it the first time a task moves away from it, so it stays listed.

The optional `selectionEdit` settings use `mode` (`followRepair`, `appleIntelligence`, or `cloud`) and
the same `provider`, `baseURL`, `modelID`, and `offlineFallback` fields for independent Cloud mode.
Existing settings default to Same as Repair. That uses Repair’s cloud model when enabled and otherwise
uses Apple Intelligence when available. Independent Cloud mode sends selected text and the spoken instruction
only for Edit selection. Both features share API keys by provider account and continue to use the exclusions in
`textRepair`. A regular Edit shortcut keeps its existing `editChord` format. A modifier-only shortcut stores
its modifier bits in `editModifierChord`.

Legacy settings migrate on read and use the new keys on the next save. The previous local-only and both-off choices
map to Apple Intelligence and Off. A valid legacy cloud consent maps to Cloud and retains the previous local switch
as its fallback permission. A legacy provider/model mismatch retains the old refusal to send. Malformed privacy
settings, including a null exclusion list, suspend repair. A Mac without Apple Intelligence treats that choice as Off
and preserves the stored preference.

Builds signed with an identity, releases among them, save separate provider credentials in the login Keychain. Ad-hoc
builds save them in a
`0700` directory in Application Support, with owner-only `0600` files excluded from backups. If an old Keychain
item has become inaccessible, saving a replacement key can use the same device-local store. Settings verifies
readability before showing the storage location. An inaccessible old credential may require entering the key again.

After recognition, long transcripts can send two finalized sentence groups at a time. The shared cloud deadline
is 3.5 seconds. A failed or slow request can use up to 1.5 seconds of local repair. The moon stays visible during
longer repairs and VoiceOver announces “Polishing…”. Insertions retain their recording order. Word-level validation
checks negations, numbers, alignment and the phonetic or correction evidence for each edit. Unjustified changes,
refusals and wrapped output leave the prepared text intact.

Both models skip secure fields, Secure Event Input, known password managers (including apps with a formatting
override), Do Not Insert profiles, excluded apps and unverified targets. The app checks the current field and consent
again before each send. A late Electron focus must match the recorded app and the insertion target. Disabling cloud
repair while recording revokes consent for that dictation. Unreadable privacy settings suspend repair. Audio stays local.

## Interface

Settings uses toolbar tabs in a 520 pt wide window. The title follows the selected tab, and the last tab chosen is
restored. Each pane is a native grouped form: full-width rounded sections, each row's label and an optional one-line
subtitle on the leading edge, and its switch, menu, shortcut field or button on the trailing edge. The window fits the
selected pane, up to 760 pt of content, and keeps its top-left corner in place. The form shows no scroll bar: lists
that grow with the person's data scroll inside their own sections instead, so every pane fits. A tab switch
animates the resize in a fixed 0.15 s ease-out through Core Animation unless Reduce Motion is on; a change within a pane
resizes at once. AppKit's own animated `setFrame` takes 0.2 s per 150 pt of change and holds the main thread until it
ends. App rows read their location, name and icon from Launch Services once, prepared in the background at launch, and
General shares one microphone list for the life of the app. At 2× the tab icons share the moon’s
1-bit ordered dither. At 1×, where the pattern erased their strokes, they are drawn solid with smooth edges. The four
panes are:

- **General** shows the Parakeet Ultra download state, an Update row while a new version waits, Open at login (through
  `SMAppService.mainApp`, its status read off the main thread), the dictation key, F18 also starts dictation (its help
  tag explains the mouse button), recording mode (Toggle, Push to talk, or Push to talk, double-press to lock), Paste last
  dictation, Edit selection, Pause all shortcuts, Stop and send with ⌘↩, microphone, sounds, silence stop and recording
  limit. An empty shortcut field reads Click to Record, and the fn key is written in lowercase after any modifier
  symbols, as in “⌃ fn”. Shortcut capture temporarily passes keys through the global event tap to the recorder. A recorder refuses,
  with a beep, a chord that the dictation key, Paste last dictation or Pause all shortcuts already uses, and keeps
  listening. A speech model that downloaded but failed to load reads “Couldn’t load”, not “Download failed”. A What’s
  New in 2.0… link sits below the form.
- **Text** has Default style (Formatted or Unformatted, the text style of apps without a rule), Apply my corrections
  and Learn from my fixes, each with Edit…, Names on screen (the context vocabulary booster, with its download button
  until it is installed), Voice snippets, and App rules.
- **AI** is routes over keys. Repair and Edit selection each have one pop-up menu: Off (Same as Repair for Edit
  selection), Apple Intelligence, then each listed provider's models under its name with its mark, then Add
  Provider…. A sentence under the menus says what leaves the Mac, such as “Audio stays on this Mac. Dictated text goes
  to Anthropic.” While either task uses a provider, one Fall back to Apple Intelligence switch lets both use Apple
  Intelligence when the provider can't be reached. These form the Models section. Provider keys is a grouped section of every preset with a
  saved key, every custom server and any provider a task uses: the provider's mark on a 20 pt tile, its name or
  host and port, the tasks that use it, and Saved, Key rejected, Can't read key or No key. A row opens a sheet with the
  key field, a connection check, the server URL for a custom server and Remove Provider…. Removing a provider a task
  uses asks first, then moves the task to Apple Intelligence, or to Off where Apple Intelligence can't run, so no task
  is left pointing at a provider without a key. Add Provider… picks a preset or a custom server, takes a key (optional
  for a custom server), can check it with the draft key before anything is saved, and loads the models on Add. Chosen
  from a task's menu, it also points that task at the new provider. Its footnote reads “Stored on this Mac and sent only
  to its provider.”, which holds for Keychain and for the private key file ad-hoc signed builds use. Never send text
  from, the excluded apps, follows, with the footnote “Known password managers are always excluded.” An unavailable Apple
  Intelligence item is dimmed and explained under the menus. Unsupported Macs omit it and the fallback.
- **History** has two sections: Save dictation history with Show…, and Also save as text files with its Folder.

Problems are shown where they occur; nothing gathers at the top of a pane. Microphone access, Accessibility, the fn
key conflict, Apple Intelligence turned off in macOS and a failed transcript write are each written under the control
they break, as a System Settings footer: one caption-sized sentence that ends in the link that fixes it, such as
“Microphone access is off. Turn it on in System Settings.” Accessibility and the fn key conflict sit under Dictation
key and read as one footer, microphone access sits under Microphone, Apple Intelligence under the AI task menus, and the
transcript folder under History’s Folder, where “Choose another folder…” opens the folder panel. A blocking problem has
an orange filled triangle and primary text. The fn key conflict is advisory, because fn still works when macOS also
uses it, so it has an outlined triangle and secondary text; Apple Intelligence is advisory unless it is the chosen
mode. Each footnote’s help tag says why it matters. The link is a link-style button, so the pointer becomes a pointing
hand over its words only. The speech model keeps its status beside its name: Download,
“Download failed” or “Couldn’t load” with Try again, or the progress bar. The cloud configuration shows its problems in
its own fields.

A tab whose pane holds an actionable problem carries a small caution triangle cut into the lower right of its dithered
glyph. The glyph stays a template image, so the triangle takes the toolbar’s tint: the accent color on the selected
tab, grey on the others. The tab’s help tag names each problem on it. Problems are microphone access, speech model
availability, Accessibility, the fn key conflict, the cloud configuration, disabled Apple Intelligence and a failed
transcript write. An available update is news, not a problem: it is an Update row in General with Install Update…, and
it does not mark a tab. Choosing a marked tab highlights the first affected control and focuses it when it is a text
field. Network timeouts and rate limits do not mark tabs. A cloud model or key problem clears only when the repair
settings change or a request succeeds. Open at login is in General, not in the status menu.

VoiceOver reads each footnote’s sentence, then its link as a button. Two footnotes can both link “System Settings”, so
each button is labeled with its subject, such as “Open System Settings, Accessibility access”, and carries the help tag
as its hint. A problem that appears while Settings is open is announced at high priority.
Only the selected pane is built, so VoiceOver reads only its labels.

When `settings.json` cannot be written, a warning alert titled “Your Change Wasn’t Saved” explains,
without the file name or the system error, that the change lasts until the app quits, and suggests checking free
space. The system error goes to the log. Try Again writes the file again; another failure shows the alert again. The
alert is a sheet on the settings window, or an application-modal alert when no window is key.

Corrections opens a table over the existing `vocabulary.json` format. Replace shows every mishearing, comma-separated.
Both columns show the full cell text in a native hover tooltip, so clipped corrections remain readable.
Untouched forms round-trip without normalization, including when only their replacement is edited. Done writes
atomically. Unreadable files and concurrent external edits are reported without overwriting them.

Learn from my fixes is a switch below Apply my corrections in Text, with Edit… beside it and a subtitle under it. The
switch is disabled while Apply my corrections is off; Edit… is not. Edit… opens Learned Corrections, a
table of every learned pair: Replace, With, Seen and In. Seen reads “Applied, 3×” for a correction in use and “1 of 2”
for one that awaits confirmation. In names the application of the latest observation. Remove deletes the selected
rows at once, Remove All asks first, and neither touches `vocabulary.json`. Apply after sets `confirmationsRequired`.
When the user has undone a swap made by Names on screen, a Blocked Swaps table below lists each one with the date, and
Allow Again removes the block.

App rules lists installed built-in applications and saved overrides alphabetically. Built-in entries can be overridden.
The list ends in an Add App… row (Exclude App… for Never send text from). Up to four app rules show at their full
height. Past that the rows keep the height of four and a half rows and scroll inside the section, with no scroll bar
and a fade at an edge with more rows beyond it, while the add row stays in view below them. Never send text from and
Provider keys, which share the AI pane under the Models section, do the same past three rows. Each removable row shows a remove button while
the pointer is over it and offers Remove in its context menu; built-in entries have neither. A built-in entry set to a
style other than its default shows a reset button (↺) and Restore Default in its context menu, which remove the
override. Choosing a built-in entry's default style also removes the override, so Code and Terminal apps keep their
own profiles.
Removing a custom rule restores its inherited formatting and retains any separate privacy exclusion. Apps in Never send text from,
known password managers and “Do not insert” profiles skip both Repair and Edit selection.

History opens from Settings or from the status menu while history is enabled or still holds dictations, so
dictations saved before history was turned off can still be read or cleared. Its list has no row separators or alternating
backgrounds. The selected dictation appears in full below, with selectable text, Add Correction, and Copy. Add Correction
starts with the selected words. Clear History requires confirmation. Empty states are No Dictations and No Selection.
The existing SQLite archive and Markdown format are unchanged, and history remains off by default.

![Settings in Dark appearance](screenshots/settings-dark.png)
![AI settings with Anthropic models for Repair and Edit selection, in Dark appearance](screenshots/settings-ai-dark.png)
![AI settings in Light appearance](screenshots/settings-ai-light.png)
![AI settings on first run, before any provider key is saved](screenshots/settings-ai-first-run-dark.png)
![Corrections in Dark appearance](screenshots/corrections-dark.png)
![Text settings in Dark appearance](screenshots/settings-text-dark.png)
![History settings in Dark appearance](screenshots/settings-history-dark.png)
![Learned corrections in Dark appearance](screenshots/learned-corrections-dark.png)
![History in Dark appearance](screenshots/history-dark.png)

Settings images show native windows populated with sample preferences. Corrections, Learned corrections and History use offscreen views with synthetic content.

### Recording indicator

The HUD is a 56 × 56 pt circular coin in a non-activating, mouse-transparent panel. It sits 32 pt above the bottom
of the visible screen containing the pointer, appears on every Space and over full-screen applications, and never
becomes key. Its surface is `rgba(20,20,20,0.94)`, with a 1 pt white edge at 8% opacity and a soft shadow. It fades in
for 150 ms along the cubic curve `(0.16,1,0.3,1)`, without scaling, timed from its first frame on screen. Formation rises from 0.72 to 1 over
the same 150 ms. Scattered, slightly enlarged dots pull inward without rotation during formation. The fully formed
listening moon retains its existing voice-level ripples.

The moon uses binary 4 × 4 Bayer ordered dithering. At 2× backing scale, one dot is one device pixel, or half a point.
Lit dots are RGB `(0.96,0.96,0.95)`. The normalized radius starts at 0.42 and grows by `0.2 × level^0.7`, with the
approved angular ripples. The microphone's -50 to -20 dBFS range maps to levels 0 to 1, measured after a second-order
200 Hz high-pass so that mains hum does not move the moon. Only the meter is filtered: transcription and the
dead-microphone check below use the audio as captured. Rise and fall time constants are 25 and 40 ms. The drawing has no
text.

At or below -100 dBFS for 3 s, or with no arriving audio, the same shader reshapes the moon into a struck microphone.
The warning approaches its target with a 75 ms time constant. Recording continues, and live sound restores the moon.
An unavailable microphone at the start shows the warning for 1.5 s without starting capture.

Stopping captures the currently lit dots. Each dot rises and curls along the approved deterministic smoke path.
The coin starts fading at 279 ms and is gone at 450 ms. Successful delivery cannot shorten, prolong or restart that
animation, and neither can a miss: Park waits for it to end, then fades in from the moon as it stopped.
A new recording interrupts the smoke immediately. Stopping under the silent-microphone warning uses a 120 ms fade
instead. A recording too short to transcribe still gets the normal stop animation.

Pressing the trigger while the installed model loads starts capture and shows the normal listening moon, including
its microphone level and silence warning. Stopping a recording that began during loading captures its appearance for
Park and shows the text-free transcribing orbit until the result arrives, a failure occurs, or it is cancelled.
The orbit has no refusal shake or automatic 4.2-second dismissal. VoiceOver receives “Transcribing”. A new recording
immediately restores listening. Recordings started with a ready model retain the normal 450 ms stop animation.

The Metal pipeline warms at application launch, before setup or the recording indicator can appear. Each window's
moon canvas draws its first frame while the window is still hidden. Its canvas owns a 60 Hz timer only while requested and
while its window is visible and unoccluded. Hiding, closing, detaching or occluding the canvas stops that timer.
The adjustable start and stop cues are unchanged.

### Setup

The setup window is 420 pt wide, with a hidden title bar and system window background, text colors and buttons. It
always uses the Dark appearance: the setup moon is light dots on a dark field, which disappear on a light window.
A centered 240 × 240 pt setup moon sits above one semibold title3 headline, one optional secondary line and one large
default action. Copy cross-fades with a 6 pt rise over 0.3 s ease-out. Reduce Motion removes the rise and step animation.
Installation runs before setup, at the start of the finished launch so that the alert has an accessibility tree: apps outside `/Applications` or `~/Applications` offer to move and reopen. The alert and every app window make Local Dictation a regular app (Dock icon, Command-Tab, main menu) while open, and the app activates itself as if the frontmost app had yielded, because macOS 27 refuses a plain activation request while System Settings is in front. An existing
bundle with the same bundle identifier in either folder is replaced in place, including a renamed bundle. Only when
neither folder contains a matching bundle does installation choose writable `/Applications`, otherwise `~/Applications`.
A failed replacement does not fall back to a second installation. The copy is made from the translocated bundle
when there is one, and the downloaded original stays in place: reading or deleting files in Downloads makes macOS ask
for access to that folder. A translocated copy whose original is already
installed clears the original bundle's quarantine and reopens silently. Both relaunch paths start a detached shell
helper that waits for the current process ID to exit, then opens the destination. The bundle path is passed as a
separate argument so quotes and shell syntax in its name remain literal. Starting the replacement before exit would
let the single-instance running-application check find the old process and discard the replacement. Setup has no installation or signing warning
line; `--doctor` retains those diagnostics.

The four steps follow live permission and model state:

1. Microphone: shape 1, “First, let it hear you.” and Allow Microphone. Denial keeps the headline and shows
   “Turn on Local Dictation in System Settings.” with Open System Settings. AVFoundation keeps a denial for the life of
   the process, so while the denial shows, a child process reads the current permission every two seconds. Once it is
   allowed, macOS's own Quit & Reopen restarts the app; if the person chooses Later, the app reopens itself when it
   next becomes active.
2. Accessibility: shape 2, “Next, let it type for you.” and Open System Settings. After the click, the secondary line
   becomes “Switch on Local Dictation, then come back.” The action stays disabled until access is granted or this
   window becomes key again. Permission status refreshes on return and every second.
3. Download: shape 0, “Last, the speech model.”, and one percentage for the whole installation, so 100% means the
   model is ready to use. Download starts automatically once both permissions are granted. The combined pinned speech
   and voice-activity manifests determine the download size and fill the first 80%. The URLSession download task
   reports arriving bytes at most ten times per second.
   Loading and warming the encoder fill the rest, shown as “Preparing for this Mac, 92%”. Core ML reports no progress there, so
   that part follows the clock from when the window sees preparation start: 80% + 19% × (1 − e^(−t / 25 s)), which
   shows 96% after 50 seconds and 98% after 80. When the model is usable the line shows “Ready, 100%” for one second while the moon plays its
   completion, then Try it follows. A model that was already usable when setup opened goes straight to Try it. The
   percentage never moves back, including through a failure and Try Again. Failure keeps the headline and shows “The
   download stopped.”, or “The model couldn’t load.” when the files downloaded but did not load, with Try Again. Failures never retry automatically, and the moon keeps its last progress. The download
   session's idle timeout is 15 seconds, and a timeout or missing connection is not retried, so a lost connection
   shows “The download stopped.” within about 15 seconds.
4. Try it: the completion ring, “Now press fn and talk.”, “Press fn again to stop.” and a real single-line text field.
   Both lines use the configured trigger's display name, with the Function key written as “fn”. Hold mode uses
   “Now hold fn and talk.” and “Let go to stop.” During recording the secondary line is “Listening…”, and while the recording is transcribed it is “Writing it
   down…”. Once text lands,
   it becomes “That's it.” and Done appears. The headline stays fixed within each step. The field receives focus on
   entry and on window return. Dictation uses the normal capture, transcription, processing and history path. This
   in-process field uses its native Accessibility selected-text setter, verifies the result and preserves the
   clipboard. Delivery checks that the original field and editor still have focus. A visible setup window never
   captures dictation intended for another application.

The try-it action area grows to fit the field and Done. Diagnostics-only `--render-setup DIRECTORY` renders twenty
production states in dark appearance at 2× without starting application services. Shader time and shape transition
are pinned for comparison. `--render-download DIRECTORY` samples the real download view from 0% through 100% in
120 frames at 30 fps. [BUILD.md](../BUILD.md#setup-comparison-renders) documents these commands and their limits.

The setup window opens only after its moon tile has drawn a frame, then fades in over 0.22 s with ease-out. Reduce
Motion makes the entrance immediate. Bringing an already visible setup window forward does not restart the fade.

The Function key carries the small “fn” at upper right and the globe at lower left; the back-face texture reverses
its horizontal coordinate so the legend remains readable from either side.

The setup objects float through 3% of their height over a three-second cosine cycle above a centered soft shadow.
As the object rises, the shadow radius shrinks from 0.56 to 0.47 world units and its peak tone falls from 0.16 to
0.104, with cubic radial falloff. Reduce Motion removes the float and holds the full-size shadow.

The moon turns at 1.15 radians per second. The microphone and the Function key rock 0.5 radians either side of facing
front at the same rate, so neither is seen edge on. A shape change takes 950 ms with cubic ease-in/ease-out, and the
shader adds one complete rotation during it. The moon's surface develops in quantized grains, with bright highlands
arriving before the dark seas. Incoming specks follow thirty angular streams. A scan line crosses the moon near the
end of progress. Real downloaded-byte progress feeds the drawing, capped at 99% until the model is ready. At readiness,
the completion ring expands over 800 ms; after 1.8 s the tile changes back to the Function key.

The NASA CGI Moon Kit LROC albedo and LOLA elevation are packed into a 1024 × 512 texture. Red is rounded luminance
`0.2126 R + 0.7152 G + 0.0722 B`; green is elevation; alpha is 255; the rows are reversed. The original generated mip
levels and Function-key legend are bundled so image decoding and mip generation do not differ between renderers.
NASA is credited in `Packaging/NOTICE`.

Reduce Motion follows the approved code: the general shader clock freezes at two seconds. Voice-level changes,
explicit shape transitions and smoke still advance. The transcribing orbit uses the frozen shader clock under Reduce Motion.
Park uses a 550 ms entry with Reduce Motion enabled or disabled, and release sends the displayed shape up as the 450 ms smoke. Reduce Motion blends the moon and mark tones before their single Bayer pass, without interpolating shapes.

### Park

A miss that finds the coin on screen after its stop, such as under the transcribing orbit, freezes the current shader
phase, voice level, radius and coin opacity. A miss that arrives during the recording or its smoke waits for the coin to
leave and starts from the stopped moon at zero opacity. When text was copied,
`copyMark` folds the moon's signed distance into the original document geometry inside `Moon.metal`, alongside the
struck-microphone warning. Park's progress runs linearly over 550 ms and `foldStages` eases three overlapping stages
from it: the moon settles into the front page (0 to 55%), the back page slides out from behind it (32 to 86%), then
the grooves draw in (62 to 100%). Each stage is one simple shape, so no frame passes through a blend of the circle and
the two-page outline. The approved warning keeps its 75 ms exponential response. The mark
uses the warning's bump normal and `.62 + .36 * lit` material, followed by the same single Bayer pass. There is no
second image, gathering, shrinking, repositioning, rising, continued smoke, punch, shake, spin or scaling. The panel
remains at its current position while visible. A hidden coin starts at zero opacity.

The copy mark retains the original 56-unit geometry and centered 1.3 transform: an outlined rounded back page,
a filled rounded front page, and three horizontal grooves, the third shorter. Its canvas is fitted to the microphone
mark's approximately .82-unit height. A 1.1-canvas-unit clearance separates the back outline from the front page.
If a miss interrupts already dispersed stop dots, their frozen signed-distance field and tone supply the morph's
starting surface. They do not move farther along the stop path or snap back to an earlier moon. Consecutive misses
begin from the displayed shape. The first frame and opacity are preserved exactly, with Park weight zero. The
presentation clock starts at the first visible canvas draw, after source capture and window preparation, not when
Park is requested. Hidden preparation cannot consume its duration. At 60 fps, entry spans 33 frame intervals.
The scratchy dots before a normal miss are the shared stop-particle animation, not a Park dither phase or a
transcribing shimmer: this HUD path leaves `uRate` at zero. Those pre-miss frames remain unchanged.

A Command-V of the current dictation or successful Paste Last Text releases Park; timeout or Escape uses the same
release. The fold stops where it is, and the shape on screen, normally the copy icon, rises away in the existing
450 ms successful-dictation smoke and coin fade. It does not turn back into the moon first. Passive AppKit global and local key-down monitors observe Command-V delivered
to other applications and this app while Park is displayed. This includes physical and synthetic events, including
session/targeted events that bypass the HID hotkey tap. Event-source markers and timestamps do not gate release;
the observer uses the presentation's monotonic clock. Repeated Command-V also releases. Key-up, other modifier combinations and a changed
clipboard do not release it. Paste Last Text from the menu and the configured re-paste shortcut share the same
successful-insertion release path. No observer swallows a paste or reads its text.
An early release sends the partly folded shape up without jumping. Without a paste, Park leaves by itself after its
visible duration: 5 s normally, 2.72 s for a newer clipboard and 1.57 s for secure fields, counted from its first
frame. Hover pauses that deadline.
Reduce Motion blends endpoint tones before dithering, at the same timing; it keeps the existing successful stop exit.

A secure-field refusal keeps its existing 250 ms in-place fade, without a copy mark or retained text. A newer
clipboard, transcription timeout or delivery timeout keeps the frozen moon without a copy cue. These cases use the
successful stop exit directly on release. Newer clipboard contents are never replaced by an unconfirmed delivery.
Each delivery retains its stopped appearance and screen. A new recording replaces Park immediately; a failure
arriving during another recording waits until that recording's stop animation has cleared. VoiceOver's reason and
recovery announcements are unchanged.

### Shader start-up

Release builds compile `Moon.metal` into `Moon.metallib` with fast math disabled. The live canvas presents shader
frames directly to a Metal layer. Offscreen captures use the bitmap path, including the source frame for stop smoke.
If Metal rejects the packaged library, the renderer logs the failure and compiles the bundled source. Swift
package builds use the same source fallback, and tone diagnostics compile it with their diagnostic flag.
The startup timing flag `--measure-moon-startup` is available only under `DEBUG` or `MOON_DIAGNOSTICS`.

### Release notes

Settings → General opens What’s New in 2.1. It covers first paste, on-device cleanup, and Names on screen in Electron.
The one-time upgrade announcement uses the existing preference: a user who already saw the window can reopen it
from Settings. A fresh install skips the announcement. A launch that opens setup leaves a pending announcement
for a later launch.

### Menu and icon

The menu is an `NSMenu` in Title Case, in four groups divided by separators, and every row carries an SF Symbol, so no
row reserves a checkmark column. The first group is Start Dictation (`mic`; Stop Dictation with a red
`stop.circle.fill` while recording), Edit Selection (`pencil.line`) when some model can do the edit under the current
settings, Paste Last Text (`doc.on.clipboard`), and History… (`clock`) when history is enabled or still holds
dictations. Edit Selection works while shortcuts are paused, is disabled during a recording and shows the edit shortcut
when one is set. The second is Pause Shortcuts (`pause.circle`) or Resume Shortcuts (`play.circle`).
The third is Install Update… (`arrow.down.circle`) only while a scheduled update awaits attention, then Settings…
(`gearshape`). Quit Local Dictation (`power`) stands alone at the bottom. Install Update… calls Sparkle's
`checkForUpdates` to bring the standard alert into focus.
Start Dictation carries the dictation key as a quiet badge, such as “fn” or “Right ⌥”, because a lone modifier cannot be
a key equivalent and a real one would also fire from the open menu. The badge is hidden while shortcuts are paused or
blocked, when the key does nothing. Start Dictation itself stays enabled then: pausing and secure input stop only the
keys, and the menu command starts recording either way. Paste Last Text and Pause Shortcuts use native key equivalents
for configured chords that macOS can draw; unsupported chords have no legend. Settings… and Quit retain `⌘,` and `⌘Q`.
Paste stays visible but disabled when no usable transcript is available. While another app uses secure input, the menu
opens with a disabled row, an amber `lock.fill` and “Shortcuts Blocked by <App>” (“Shortcuts Blocked by Secure Input”
for an unknown holder or `loginwindow`), with the subtitle “Resumes when secure input ends.” and a separator below it.
The menu rebuilds if secure input changes while it is open. Open at login is in General.

When something the user asked for does not happen, such as a send that was held back or an edit that was not applied,
the failure sound plays and `DictationController.lastMessage` keeps the reason. Until the next recording starts or the
user cancels, the menu opens with a disabled row, an amber warning triangle and “Last Action Not Completed”, with the
reason below it. A miss that the parked moon already shows adds no row.

![The status menu in Dark appearance](screenshots/menu-dark.png)

While another application uses secure input, the waveform has a small lower-right lock badge, separated by a clear
cutout. Both icons are template images that follow the menu-bar appearance. Releasing secure input restores the
ordinary icon. The status item's tooltip reads “<App name> is using secure input”, or “Another app is using secure
input” for an unknown holder or `loginwindow`. Clicking the lock icon opens the menu, including when setup also
needs attention. Other setup errors retain the click-to-open-setup behavior.

The application icon is an Icon Composer icon, `Packaging/AppIcon.icon`, so macOS draws it in its own shape and
appearances (default, dark, clear and tinted) instead of placing it inside a gray square. `icon.json` holds the approved
vertical gradient fill, `#2a2a2d` to `#0e0e0f`, and one moon layer without Liquid Glass. `Tools/GenerateApplicationIcon.swift` renders that
layer: a 64 × 64 dithered moon through the application renderer, each dot enlarged without smoothing into an 896 × 896
area at `(64,64)` on a transparent 1024 px canvas. `actool` compiles the icon into `Assets.car` and `AppIcon.icns`.

### Visual verification

Debug builds accept `--render-moon-parity STATES.json DIRECTORY` before constructing any application services.
It renders the live Metal shader offscreen at the requested scale, uses the same smoke implementation, and exports PNGs.
`--render-moon-tones STATES.json DIRECTORY` exports the pre-dither tone as a packed 24-bit value for precision checks.
`--benchmark-moon` measures the same drawing and layer-update path with synthetic levels and a detached idle canvas.
On an M4 Mac mini running macOS 27.0.1, the optimized offscreen diagnostic submitted 599 frames in 10 seconds
at 1.37% process CPU. The 95th percentile from frame request to GPU submission was 0.109 ms. The detached idle
canvas submitted zero frames in 10 seconds.
These entry points also exist in an optimized measurement build with `-DMOON_DIAGNOSTICS`; they do not connect to a
running instance, record audio, or access transcription settings.

Debug builds also accept `--render-release-notes DIRECTORY`, `--render-tab-icons DIRECTORY` and
`--render-setup-objects DIRECTORY` for the What’s New window, the tab icons at 1× and 2×, and the setup objects' motion.

Debug builds also accept `--render-interface DIRECTORY` and `--render-park-parity STATES.json DIRECTORY`. The former
uses the production SwiftUI views with temporary settings and synthetic entries, without constructing application
services. Its menu image uses the real menu model with AppKit text and separators; it does not capture
native menu tracking or compositor vibrancy. The latter exercises the same Park renderer as the live coin.
On a desktop, `--render-settings DIRECTORY` captures only the diagnostic Settings windows in both appearances.
Set `LOCAL_DICTATION_RENDER_SET=edit-selection` with `--render-interface DIRECTORY` to render the shortcut and
AI settings offscreen: first run, both tasks on Anthropic, and each task on a different provider.
`LOCAL_DICTATION_RENDER_SET=documentation` with `--render-settings DIRECTORY` renders the General, Text, AI and History frames
used in `docs/screenshots` in both appearances.
Its temporary preferences, model catalogs and credential-status fixture are isolated from the installed app.
`LOCAL_DICTATION_RENDER_SET=long-lists` with `--render-interface DIRECTORY` renders Text with four and ten app rules
and AI with six providers and eight excluded apps. `LOCAL_DICTATION_RENDER_SET=attention` limits it to the fixture states that show problems, and
`LOCAL_DICTATION_DUMP_ACCESSIBILITY=1` writes the accessibility tree VoiceOver reads beside each dark image. The
`attention_resolved_live` fixture grants microphone access while the window is on screen, to exercise the live update.

Debug builds also accept `--preview-settings FIXTURE`, which opens the Settings window in one of those fixture states
and leaves it open for clicking until the window is closed or Command-Q is pressed. The fixtures are `general`,
`general_downloading`, `general_failed`, `attention_one_problem`, `attention_update_only`, `attention_all_problems`,
`attention_folder`, `attention_other_tab`, `attention_ai` and `attention_resolved_live`.
`LOCAL_DICTATION_PREVIEW_APPEARANCE=dark` or `light` forces an appearance. Settings live in a temporary folder that is
removed on quit, the key store never opens Keychain, and the remembered tab is not written. Every fix is simulated and
printed to the terminal: a System Settings link grants its access 0.8 seconds later, Download runs a 4-second download,
Install Update… clears the update, and the Keyboard Settings and Apple Intelligence links clear their problem. Choose
another folder… opens a real folder panel, but the choice is written only to the temporary settings.

Park has a committed 3,408-frame RGBA-hash and opacity baseline for the shader fold and its smoke exit.
It covers 1×/2×, 60 fps entry and release, delayed misses during stop motion, hold, early departure, secure fields,
newer clipboard, transcription/delivery timeout and Reduce Motion. A separate 286-frame baseline, captured before
this change, requires the existing warning and pre-miss stop frames to remain byte-identical. Behavioral tests check
current radius and level, a single binary dither, frozen interrupted dots, tone-only Reduce Motion, and exact parity
with the successful stop exit. HUD tests cover source selection, delayed first draws, hidden preparation, hover,
timeout and paste observation from HID, session and private event sources, including marked events, repeats and zero timestamps. Recovery tests cover the menu, default and custom shortcuts,
and both successful insertion methods; unsuccessful recovery leaves Park available.
`--render-park-sequence STATES.json DIRECTORY` composites frames through the production coin layers at 2× in dark
mode. `--render-park-warning DIRECTORY` draws the existing microphone warning through `MoonAnimation` and those
same layers. `--render-park-miss DIRECTORY` and `--render-park-release DIRECTORY` render 421 frames at 60 fps,
including the unchanged stop frames, the first visible Park frame and its 550 ms fold. The miss uses the automatic
5 s timeout; the release feeds a constructed Command-V event through the HUD observer at 1.5 s, then captures the
copy icon's smoke exit. `timing.json` records weight, opacity and frame continuity. These are offscreen
samples, not live input or paste checks. They send no key events and do not read or write the system clipboard.

The shader fixes its sine/cosine approximation and the thirty angular stream seeds to avoid backend-dependent grain
and trajectory changes. Texture interpolation runs at full precision. Remaining isolated dither and grain-boundary
flips are measured separately from color rounding in scaled icons. Pixel captures, comparison reports and performance measurements live outside the repository. Offscreen
parity does not establish native window placement, menu tracking, spoken VoiceOver output, or total CPU while recording;
those require a signed desktop-session check.

## Automatic updates

Starting in 1.1, Sparkle 2.10.1 is an exact Swift package dependency. At launch, `SPUStandardUpdaterController` starts
with the standard update interface and a user driver delegate supporting gentle scheduled update reminders.
`SUEnableAutomaticChecks` is true, so there is no update-check permission prompt or setting. The feed is
`https://github.com/exgota/local-dictation/releases/latest/download/appcast.xml`. Checks do not enable silent
installation; the standard alert offers installation when a newer build is available. `SUShowReleaseNotes` is
false in `Packaging/Info.plist`, so the alert contains its message and buttons without a release-notes box.
Update requests contain no dictated audio or text.

Sparkle shows a scheduled alert itself only when it would be in immediate focus, such as just after launch.
Otherwise the app adds Install Update… above Settings… in the menu's third group and posts one quiet
notification if notification authorization already exists. The title is “Local Dictation update available” and the
body is “Version <display version> is ready to install.” No notification permission is requested for an update.
Selecting either reminder calls `checkForUpdates` to bring the standard alert into focus. Both reminders, including
pending notification delivery, are removed when the update receives user attention or the update session finishes.
The pill does not change.

`SUPublicEDKey` in `Packaging/Info.plist` holds the release public key. Source builds without a valid key skip
updater startup silently; a configured updater startup error is logged and leaves dictation available. The private key
stays in the release Mac's login keychain, with an offline copy kept by the maintainer. `build_application.sh` embeds Sparkle, its XPC services and helper applications, signing
inside out with the Local Dictation Development identity. It stops when that identity is missing, unless `--ad-hoc` asks
for a local ad hoc build. `Tools/generate_appcast.py` prepares signed appcasts
and changelog release notes in a local archive folder without publishing anything. Release notes remain in the
appcast even though the alert does not display them. [BUILD.md](../BUILD.md) covers release preparation and the
required desktop update test.

## Files and command line

| Path | Contents |
|---|---|
| `~/Library/Application Support/LocalDictation/settings.json` | All settings; hand edits apply while the app runs |
| `~/Library/Application Support/LocalDictation/vocabulary.json` | Vocabulary corrections |
| `~/Library/Application Support/LocalDictation/learned-corrections.json` | Corrections learned from the user's edits, created when the first one is learned |
| `~/Library/Application Support/LocalDictation/history.sqlite` | History, off until turned on |
| `~/Desktop/Transcripts/` | Markdown transcripts, off until turned on |
| `~/Library/Logs/LocalDictation/` | Event log (never transcript text), crash reports |

The executable `Local Dictation.app/Contents/MacOS/LocalDictation` accepts these flags:

- `--doctor` prints a diagnostic report on permissions, the Fn key mapping, Secure Event Input, the microphone, the
  model cache, event tap health and recent errors. Sample output: [measurements/doctor.txt](measurements/doctor.txt).
- `--selftest [DIR]` runs the fixtures in DIR (default: `~/Library/Application Support/LocalDictation/Fixtures`)
  through the real pipeline.
- `--toggle-transcription` starts or stops dictation in the running app.
- `--cancel` cancels dictation in the running app.
- `--bundle-logs` writes a zip of logs, crash reports and the `--doctor` output.

`--toggle-transcription`, `--cancel`, the report requests of `--doctor` and `--bundle-logs`, and the handoff from a
second launch reach the running app over a Unix socket in the per-user temporary folder (owner-only). `--selftest` does
not use the socket. The app accepts a command only from a process that runs as the same user and satisfies the app's own
code-signing requirement, which the app reads from the connection's audit token. No other process can start a recording
or read the report through the socket.

## Testing

- On the M4 Mac mini, the release streaming pipeline transcribed two synthetic English clips against a fresh Ultra
  installation. The 16.1 s clip used two windows and matched all 62 reference words. The 40.8 s clip used four windows
  and matched all 107. Comparison ignored case and punctuation. These samples exercise window boundaries.
- All 307 unit tests passed on that Mac. Tests cover the 25-second warm-up boundary, verified model-cache cleanup,
  short clips and window seams, lookalike fields, Metal drawable presentation and recovery from a corrupt shader library. The
  packaged Metal library also matched all 3,694 offscreen frame hashes.

The combined engine and repair suite passed 349 tests on macOS 27.0.1 with Swift 6.4.2.
The HTTP fixtures intercepted both providers in process. A synthetic on-device check preserved an everyday sentence
with zero edit candidates, restored a spoken acronym and retained the original text when a filename repair timed out.
A single live request per provider returned a fixed everyday sentence unchanged, in 0.47 seconds for Haiku and
1.68 seconds for Luna. A read-only check resolved late focus in the T3 Code editor. Two release-optimized binaries
with different ad-hoc code signatures saved, read and removed a disposable credential. The Settings captures used
a simulated saved-key status.

The redesigned Settings suite passed all 364 tests on the same Mac, with zero failures or skips.
The production configuration built successfully with `swift build -c release`. The hosted-provider tests used
in-process HTTP fixtures. A separate app bundle with the production transport settings successfully listed models
and sent the fixed Test sentence over plain HTTP to a local service through localhost, a Bonjour name,
a private IPv4 address and IPv6 loopback.

In a live grouped form, clicking the dimmed Apple Intelligence segment preserved the selection and produced
zero preference writes. Off and Cloud still accepted clicks. Open Settings reached the pane titled Siri on
macOS 27.0.1. A 468-model catalog supported keyboard selection through a vendor submenu, and a sidebar warning
scrolled its target row into view. Captures covered all four panes in light and dark appearance.

- `swift test` runs the unit suite. They cover the hotkey state machine driven by synthetic key events, the clipboard
  transaction against a slow fake target, the injection chain with a spy, overlapping windows and their merge, the silent
  microphone check, the text steps, corrections, profiles, repair deadlines, exclusions, constrained edits and cloud clients against in-process HTTP fixtures, and history.
  Correction learning tests feed `CorrectionObservation` scripted readings and key presses: no-break spaces, trailing
  newlines, a drifting insertion point, repeated passages, late pastes, cut-short and empty values, Return that sends,
  fast typing before Return, consecutive dictations and random timelines. Extractor tests cover every guard in both
  directions and random sentences. Store and observer tests cover confirmation, duplicates, reversal, conflicts with
  `vocabulary.json`, the file, and that no timer is scheduled before, after or without an observation.
  `CorrectionTrapTests` holds 90 edits that are not corrections (rewordings, deletions, half-deleted words, numbers and
  dates, negations and opposites, addresses and handles) and 12 timelines of rapid or unfinished edits. It asserts that
  none of them proposes anything, with the word list alone and with the spell checker, and that eight real corrections
  are still learned.
  Moon tests cover stop timing independent of text completion, rapid restart, silent fade, persistent transcription, level and
  warning smoothing, setup completion and permission changes, Reduce Motion, binary rendering, smoke expiry and hidden
  canvas scheduling. Recording readiness tests cover start during loading, stop before readiness, readiness before stop,
  load failure, timeout, cancellation, sample limits and buffered-to-live ordering.
- `--selftest` runs WAV fixtures through the real pipeline and checks three things. The word error rate must be at most
  8 % for quiet fixtures and 15 % for noise and headset fixtures. Behavior fixtures must match the expected text word
  for word, ignoring case and punctuation. Latency, from the end of the audio to the final text, must be at most 1.5 s
  for audio up to 30 s.
- The repository's fixtures are synthetic. `Tests/fixtures/synthetic/generate_synthetic_fixtures.py` generates them
  with the macOS `say` command. The repository holds their expected transcripts but not their WAV files. The self-test
  marks their results @weak, because generated speech does not show how accurate the model is on a real voice.
- `Tests/EndToEnd/run_scenarios.sh` plays speech from the speakers into the microphone and drives the installed app with
  synthetic key events. Results: [measurements/live-scenarios.txt](measurements/live-scenarios.txt).
- `Tests/EndToEnd/run_correction_learning.py` checks correction learning in live applications. A build with
  diagnostics runs as `LocalDictation --observe-corrections DIRECTORY` inside a bundle with its own identifier, takes
  each dictation as text on standard input, and from there runs the app's own pipeline, inserter, observer, event tap
  and store, with its settings in DIRECTORY. The script edits the field with synthetic key presses and reads what was
  learned. It covers backspace and retype, an edit in mid-sentence by arrow keys, a learned rule rewriting the next
  dictation, a fast edit before the next dictation, Return that sends, Return while a word is half typed, focus moving
  away, deleting everything, four edits that are not corrections, a kept word withdrawing a proposal, a password field,
  and focus moving into a password field. On macOS 27.2 it passed 23 of 23 checks in TextEdit, 63 of 63 in a Chrome
  textarea and editable region, and 63 of 63 in an Electron 45 window with the same fields. Results:
  [measurements/correction-learning-live.txt](measurements/correction-learning-live.txt).
- `CorrectionLearningBenchmark` replays what recognizers wrote for recorded clips against human references. Each
  recognizer is one user's dictation history: the rules learned so far are applied, a simulated user corrects the
  result toward the reference, and the edit goes through `CorrectionExtractor` and `LearnedCorrections` as in the app.
  A rule that later removes word errors from another clip is a fix, and one that adds word errors is harm. It also
  applies the final rules to the references themselves, where any changed word is damage. Four users are simulated,
  and a learner without guards runs beside the real one for comparison. The recordings and transcripts are not in the
  repository.

## Known limits

- The model card lists 25 languages. The app's cleanup rules and its dictation fixtures cover English.
- Chrome and Electron apps build their accessibility tree only when an assistive client asks. The app asks when the
  trigger is pressed and, if it finds no focused element, again every 250 ms for 3 s. That covers later dictations. The
  first dictation after Chrome itself launches can still end with a parked moon, with the text on the clipboard.
- Learning from corrections follows only fields whose text Accessibility can read, so terminals and canvas editors
  that expose none are never followed. The live check covers TextEdit, Chrome and Electron; a native password field
  with Secure Event Input is covered by unit tests only. Consonant similarity cannot tell every pair of different
  words apart, which is why real words need a second observation and everyday words a neighbor as well. A change of
  mind between two terms that sound alike, such as “npm” to “pnpm”, cannot be told from a correction: it is learned,
  and changing the word back removes the rule. A name shortened to its own beginning, such as “Gabrielle” to
  “Gabriel”, is taken for a word being deleted and is not learned. A learned rule matches the recognized text before
  repair, so it does not fix a word that repair itself changed.
- Not yet tested: Bluetooth microphones, the 20-minute recording limit, recovery after sleep, and a model download interrupted and resumed across an app relaunch.

## Open questions for review

These are leads, not findings.

1. How does the single fixed-size Ultra encoder affect latency on short dictations?
2. The decoder and joint run once per emitted token on the CPU with Float16 weights. Would fusing them, or running them
   on the Neural Engine or GPU, cut the per-window tail?
3. Every window starts with a fresh decoder state. Carrying the LSTM state across windows might improve accuracy at
   the boundaries.
4. How much do cold and warm Core ML load times vary across supported Macs?
5. Would fine-tuning for one voice pay off, and what data would it
   need?
6. Interface: which elements in the screenshots could be simpler.
