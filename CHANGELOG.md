# Changelog

## Unreleased

- A custom server over plain `http://` now has to run on this Mac (`localhost`, `127.x.x.x` or `[::1]`). Servers
  elsewhere on your network need `https://`, so your text and any key never cross the network unencrypted. A saved
  `http://` server on another machine shows as unusable until you change its URL to `https://`.

## 2.2.1 (December 9, 2026)

- The recording indicator's bars now rest when you pause. In 2.2 they stayed up for the whole recording, even on a
  quiet microphone, because the capsule measured the room before the first audio arrived.

## 2.2 (December 8, 2026)

- A new recording indicator replaces the moon: a grey capsule at the bottom of the screen with 20 bars that follow
  your voice. The first bar shows within 100 ms of starting.
- After you stop, the bars ripple while the text is polished or an edit is applied. The ripple starts on the first
  frame after the stop, without the earlier 180 ms delay. If the speech model is still loading, the capsule closes
  around a turning ring after 1.2 s.
- Every notice has an icon, and a notice that needs something from you says what to do. When the text was copied
  instead of typed, the capsule shows the ⌘V key with a 5-second countdown that pauses while the pointer is over it,
  and pressing ⌘V turns it into a check. A newer clipboard shows your Paste Last Text shortcut, and the two timeouts
  say “Check what got typed” or “Say it again”. VoiceOver still reads the full sentence for each.
- With Reduce Motion on, the capsule appears without scaling or turning icons, and the working bars hold still.
  The live bars still follow your voice.

## 2.1 (December 8, 2026)

- The first dictation into a web text area in Chrome or an Electron app now goes straight to paste. On an
  8 GB A18 Pro MacBook, the median time from the start of insertion to the complete text in a fresh field
  fell from 609 to 91 ms in Chrome and from 617 to 79 ms in Electron, across five trials per version and editor.
- With on-device Repair selected, the Default and Chat profiles use a bundled Hex model to remove fillers and
  repeated starts. It also works on Macs where Apple Intelligence is unavailable. Choose Off in Settings → AI
  to skip cleanup. The bundled helper and model add about 137 MB before compression.
- Names on screen prepares supported Electron windows when you switch to them, so names visible on the page
  can reach the vocabulary booster when you start dictating.

## 2.0 (December 8, 2026)

### Recognition and vocabulary

- Whispered and quiet speech is no longer dropped. Voice activity detection now only decides when to stop after
  silence, and every window of audio reaches the speech model.
- Names on screen is an optional 103 MB download in Settings → Text. During each dictation it boosts up to 25 names
  and terms read from the active window, the developer project open in it and your own vocabulary. It skips a screen
  or project name made only of ordinary words, such as StatusMenu, unless your own vocabulary has it. It runs on your
  Mac and keeps the list of terms in memory for that dictation only. A name it puts into your text goes wherever the
  text goes, including a cloud Repair model if you chose one. If Learn from my fixes is on and you change a swapped word
  back, it stops making that swap.
- Learn from my fixes, in Settings → Text, is optional and off by default. When you fix a dictated word where it was
  typed, the app remembers the fix and applies it next time. A fix of a real word, such as “codec” to “codex”, needs
  to happen twice. It uses no model and no network, skips password fields and apps in Never send text from, and
  ignores rewrites, numbers and changes of meaning such as “can” to “can’t”. Edit… lists every pair and removes any.

### Editing and workflow

- Edit selection rewrites selected text from a spoken instruction, such as “make this shorter”. Assign a shortcut in
  Settings → General: a regular one such as ⌥⇧E, or two modifiers pressed together such as ⌃ fn. The menu also has
  Edit Selection. Undo in the editor restores the original. If focus moves before the edit lands, Paste Last Text recovers it.
- Stop and send with ⌘↩, in General, finishes dictating and presses ⌘↩ in the same field once the text is in.
  Pressed while the text is still being transcribed, it waits for the text. Escape cancels a pending send.
- Voice snippets: say a phrase such as “my calendly” and the app inserts the text you saved for it. Edit them in
  Settings → Text. A snippet’s saved text is never sent to a repair model.
- Dictated text fits the text around the cursor: one space between words, no stray capital mid-sentence, and no
  doubled period before existing punctuation. Terminals are not fitted.
- A mouse button can start and stop dictation. Map it to F18 in the mouse’s own software. F18 is on for new installs.
  After an upgrade, turn on F18 also starts dictation in General.

### Settings and menu bar

- Settings has four toolbar tabs: General, Text, AI and History. Each is a set of grouped sections, and the window
  fits the tab you choose. The speech model and Open at login are in General.
- Labels are shorter. Recording mode reads Toggle, Push to talk, or Push to talk, double-press to lock. Default style
  is Formatted or Unformatted. Apply my corrections replaces Apply corrections. Empty shortcut fields read Click to
  Record, and the fn key is written in lowercase, as in “⌃ fn”.
- The AI tab replaces Models & repair. Repair and Edit selection each pick a model from one menu: Off (or Same as
  Repair for Edit selection), Apple Intelligence, or a model listed under its provider, three per provider with the
  rest under More Models. Provider keys lists each saved key with the provider’s mark, the tasks that use it and
  whether it works. A line under the menus says what leaves your Mac. One switch falls back to Apple Intelligence when
  a provider can’t be reached. Keys saved by 1.2 carry over.
- Never send text from, in the AI tab, lists apps whose text never reaches Repair, Edit selection or Names on screen.
  Known password managers are always excluded.
- A problem shows under the setting it affects, as one line that ends in a link to the fix. A warning triangle on a
  tab’s icon shows which tabs have one, and VoiceOver announces it.
- An available update is a row in General with an Install Update… button.
- Long lists scroll inside their own section, and each app or key has its own remove button. A built-in app rule you
  changed shows a reset button.
- The menu bar menu uses Title Case with a symbol on every row: Start Dictation, Paste Last Text, History…, Pause
  Shortcuts, Settings… and Quit Local Dictation. Start Dictation shows the dictation key, such as fn.
- What’s New in 2.0 opens once after an upgrade, and from a link in General.
- Learned Corrections lists the swaps by Names on screen that you undid, with Allow Again.

### Reliability

- Mains hum no longer holds the listening moon larger than it should be while you’re quiet.
- A paste that fails as you stop no longer turns the moon into a sliver. The copy icon appears once the stop animation
  ends.
- History… stays in the menu after you turn history off, until you clear the dictations you saved.
- A shortcut recorder refuses keys another shortcut already uses.
- If a settings change can’t be saved, an alert says so and offers Try Again, instead of losing the change silently.
- A cloud repair error stays until you change the repair settings.
- When something you asked for doesn’t happen, such as a send that was held back or an edit that couldn’t be applied,
  a sound plays and the menu says why.
- A recording that is waiting for the speech model is no longer discarded two minutes after you stop. It stays until
  the model loads, you cancel it or you quit.
- A speech model that downloaded but failed to load says “Couldn’t load” instead of “Download failed”.
- A copy made on an iPhone or another Mac no longer stops a dictation from pasting, and the app no longer fetches it
  first. Because it is never read, it can’t be put back: after the paste this Mac’s clipboard is empty, and the other
  device still has the copy.
- A dictation the app puts on the clipboard stays on this Mac, so Universal Clipboard no longer offers it to your other
  devices. A copy you make from History still goes to them.

## 1.2 (December 3, 2026)

- Parakeet Ultra now recognizes speech on your Mac. On the first launch after upgrading from Bark, setup downloads
  the new model. Once the app has checked the files and loaded the new model, it removes the old Bark files.
- Apple Intelligence can fix misheard names and technical terms on your Mac when it’s available. Choose a repair
  mode in Settings → Models & repair, or choose Off to skip repair.
- Cloud repair is optional. Your chosen provider receives the dictated text and, when Apply corrections is on,
  your saved spellings and custom terms. Audio stays on your Mac. Hosted providers may charge for requests.
  You can exclude individual apps in Privacy & history.
- Settings now has four tabs. General holds the dictation key and microphone. Models & repair holds the speech model
  and text repair. Text & rules holds formatting, corrections and per-app rules. Privacy & history holds repair
  exclusions and the options for saving transcripts.

## 1.1.2 (November 5, 2026)

- When text cannot be typed, the moon folds into the copy icon in three clean steps: it becomes a page, a second page
  slides out from behind it, then the lines draw in.
- After you paste, the copy icon itself rises away like the moon does, instead of turning back into the moon first.
- The copy icon stays for 5 seconds instead of about 2, so there is time to click into a field and press ⌘V.
- Setup shows one percentage for the download and for preparing the model for this Mac, so 100% means the model is
  ready to use. The separate “Almost ready…” wait is gone, and the percentage no longer drops back after Try Again.
- Setup's practice step says “Writing it down…” while your words are transcribed, instead of asking you to press the
  key again. A long sentence in the practice field ends in an ellipsis instead of being cut off.

## 1.1.1 (November 5, 2026)

- Text copied after you stop dictating stays on the clipboard, even if focus moves or no text field is selected. Use
  Paste last text to recover the dictation.
- The small parked moon turns into the original document copy icon when the dictation is on the clipboard.
- Paste last text works while another dictation is recording or transcribing. Short or empty recordings keep the
  previous usable text available.
- Text delivery has a time limit. A stalled insertion leaves the text available for recovery and lets later
  dictations continue in order.
- Setup's practice field accepts dictation and shows Done after text arrives. An open setup window cannot take text
  intended for another app.
- Model downloads show arriving progress, report a lost connection within about 15 seconds and offer Try Again. The moon stays just
  below complete until the model is ready.
- Setup and the recording indicator fade in smoothly. Reduce Motion keeps these transitions still.
- The menu uses standard shortcut labels and removes the extra moon and status heading. The secure-input lock keeps
  the menu available and names the app blocking shortcuts when macOS identifies it.
- Opening a copy outside Applications offers to move it. An existing installation is replaced in its current folder,
  including a renamed copy. The downloaded copy stays in Downloads, so macOS does not ask for access to that folder.
- Setup, Settings, History and the Move alert come to the front by themselves, including after System Settings, and
  show Local Dictation in the Dock and in Command-Tab while they are open.
- The app icon uses Apple's Icon Composer format, so System Settings and Finder no longer show it inside a gray box.
- Setup opens centered, stays dark in Light appearance so its moon stays visible, and the Move alert can be read by
  VoiceOver.
- After you allow the microphone in System Settings following a denial, macOS's Quit & Reopen brings setup back on the
  next step.
- Moving the app or reopening a quarantined installation waits for the old process to quit, so the replacement can
  stay running.

## 1.1 (November 3, 2026)

- The indicator is a dithered moon that swells as you talk. Setup, the menu and the app icon use the same moon.
- Setup goes one step at a time: microphone, Accessibility, the speech model download, then a place to try it.
- Settings is a single page. History opens in its own window. Corrections and App Exceptions open as sheets, and
  corrections are edited in a table instead of a text file.
- After setup, you can dictate while the speech model is still loading. The recording waits in memory and is typed once
  the model is ready.
- A parked moon replaces the copy panel. When text cannot be typed, ⌘V or Paste last text recovers it. If the app could
  not confirm the text was typed, check the field first, because it may already be there.
- Fewer failed insertions in apps that rebuild their text field while you talk.
- The menu shows what the app is doing, and adds Show history and Open at login.
- A lock on the menu bar icon shows when another app holds secure input. This replaces the on-screen banner.
- The app checks for updates on its own and asks before installing one.
- Requires macOS 27.
- Removed: automatic sending in chat apps, and the separate text styles. Formatting is now one checkbox, Remove fillers
  and format text, with per-app choices under App Exceptions.

## 1.0.2 (October 31, 2026)

- Long recordings use overlapping speech windows to join words across boundaries.
- Unknown-token markers are removed from transcribed text.
- The recording indicator warns when the microphone is silent or unavailable.

## 1.0.1 (October 30, 2026)

- Long dictation is more accurate where speech is split into chunks. Each chunk is decoded with the audio around it,
  which removes false sentence breaks and misheard words at the joins.
- The last audio before you stop always reaches the transcript.
- Dictations stay in order when a transcription fails, and hotkeys reinstall cleanly after sleep.
- A failed clipboard write no longer pastes old clipboard contents, and an unconfirmed paste no longer overwrites a newer
  copy.
- An out-of-range recording limit in the settings file can no longer crash the app, and a vocabulary file that cannot be
  inspected is no longer replaced.
- Settings banners update as permissions and secure input change.
- Application source is organized by feature.

## 1.0 (October 30, 2026)

First public release.

- Fn starts and stops dictation, and Escape cancels it. Settings offers hold-to-talk, double-tap-to-lock and other
  trigger keys.
- Underdog Bark 3.0 Pro runs on the Neural Engine through Core ML. Speech is transcribed while you talk, in chunks cut
  at pauses, and the audio never touches the disk.
- Text goes into the focused field by Accessibility insertion or paste. When delivery cannot be confirmed, a panel shows
  the text with a Copy button. Password fields never receive text. After a paste, the previous clipboard is restored.
- Per-app text styles, vocabulary corrections, opt-in history and opt-in Markdown transcript files.
- Start and stop sounds with a volume setting.
