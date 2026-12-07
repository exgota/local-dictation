# Changelog

## Unreleased

- Settings labels are shorter. Recording modes read Toggle, Push to talk, and Push to talk, double-press to lock.
  Remove fillers and format text is now Default style, Formatted or Unformatted. Learn from corrections is Learn from
  my fixes, and the vocabulary booster is Names on screen. Empty shortcut fields read Click to Record, and fn is
  written in lowercase, as in “⌃ fn”.
- A built-in app rule you changed shows a reset button that restores its default style.
- Long lists in Settings scroll inside their own section, with no scroll bar, and the add row stays in view, so App
  rules, Provider keys and Never send text from no longer make the window taller than the screen.
- Each provider in the Repair and Edit selection menus lists three models, with the rest under More Models.
- Settings now uses toolbar tabs: General, Text, AI and History. Each pane is a set of grouped sections with labels
  on the left and controls on the right, and the window fits the tab you choose, so History is short. The speech model moved to General, and Excluded apps
  moved to AI. Exclusions also protect those apps from context vocabulary harvesting.
- Settings shows each problem under the setting it affects, as one short line that ends in a link to the fix, such as
  “Microphone access is off. Turn it on in System Settings.” A small warning triangle on a tab’s icon shows which tabs
  have one, and holding the pointer over the tab names them. Choosing the tab highlights the problem.
- An available update is now a row in General, with an Install Update… button.
- VoiceOver announces a problem that appears while Settings is open, and no longer reads labels from tabs that are
  hidden.
- A mouse button can start and stop dictation. Map it to F18 in the mouse's own software.
  To turn this off, turn off F18 also starts dictation in Settings → General.
- If a settings change can’t be saved, an alert now says it will be undone when you quit and offers Try Again.
  Before, the change was lost silently.
- Turning history off no longer hides dictations you already saved. Show… and Show history stay available until you
  clear them.
- A shortcut recorder now refuses keys another shortcut already uses, so one shortcut can no longer silently disable
  another.
- A cloud repair error now stays until you change the repair settings, instead of disappearing when you change an
  unrelated setting.
- A speech model that fails to load now says “Couldn’t load” instead of “Download failed”.
- App rules and Excluded apps end in an Add App… row, and each app has its own remove button, replacing the
  plus and minus buttons under the list.
- Stop and send is available in General. Turn it on to finish dictating with ⌘↩. After the editor confirms the
  text at the original caret, the app sends ⌘↩ to that field. Escape cancels a pending send.
- Select-to-Edit rewrites selected text from a spoken instruction. Assign Edit selection in General. The replacement
  supports the editor’s Undo command. If focus moves before insertion, Paste last dictation recovers the edit.
- Edit selection accepts modifier-only shortcuts such as Fn + Control. In AI settings, Edit selection can
  inherit Repair’s model or use Apple Intelligence or a cloud model of its own.
- The Repair tab is now AI, arranged as routes over keys. Repair and Edit selection each pick Off or Same as Repair,
  Apple Intelligence, or a model listed under its provider, from one menu. Provider keys lists every provider with a
  saved key, with its official mark, which task uses it and whether the key works; a row opens the key, a connection
  check and Remove. Removing a provider a task uses moves that task to Apple Intelligence. A line under the menus says
  what leaves your Mac, and one Fallback switch covers both tasks. Keys saved by earlier versions appear without being
  entered again, and a custom server you used before stays listed.
- Voice snippets: say a phrase such as “my calendly” and Local Dictation inserts the text you saved for it. Edit them
  in Settings → Text. A snippet's saved text is never sent to a repair model.
- Dictated text now fits the text around the cursor: one space between words, no doubled spaces, no stray capital in
  the middle of a sentence, and no doubled period before existing punctuation. Terminals are left exactly as before.
- When the parakeet-ctc-110m model is already installed, dictation boosts up to 25 terms chosen for each dictation:
  names read from the focused window, identifiers from the developer repository it belongs to, and your own learned
  and manual vocabulary. The terms stay in memory for that dictation only. Without the model, nothing changes and
  nothing is downloaded.
- Changing a boosted word back where it was typed stops the booster from making that replacement again.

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
