# Copy Text from Screen

`CommandID.copyTextFromScreen` selects an area of the screen and copies the text in it. It is a normal
command: searchable, with a global shortcut recorded in Settings › Commands.

## Invariants

- **Recognition never runs in the app.** `ScreenTextCapture` hands the image to `ClipboardTextWorker`,
  whose `ClipboardTextHelper` process does the Vision work and exits. The language is detected.
- **The capture is macOS's own**, `screencapture -i -s -x`, shared with the extension host. `-x` keeps
  the shutter silent.
- **The image is temporary.** It is written to a private folder that is deleted however the call ends,
  and never reaches the clipboard. The text is an ordinary copy, so Clipboard History records it.
- **Only found text changes the clipboard.** Escape does nothing at all, and an area without text only
  says so.
- **Reading shows a pill with Cancel.** Vision usually answers in under a second, but the first read by a
  newly installed build can take most of a minute, so it gets three minutes before it fails.
- One selection runs at a time; the shortcut is ignored while one is open.
- Lines join with a space, so a paragraph wrapped on screen pastes as one.

Screen Recording access is checked before the selection. If it is off, macOS asks once and a dialog
offers its System Settings pane.

`ScreenTextTests` covers the outcomes, the clean-up and the line joining with a stand-in capture. Check
the selection, Escape and the permission dialog by hand.
