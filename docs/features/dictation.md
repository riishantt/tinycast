# Dictation (experimental)

Dictation is off by default. A user-selected global shortcut records from the chosen microphone,
streams the audio to Antigravity's cloud transcription (the backend `agy`'s `/voice` uses) while the
user speaks, and sends the result through `TextInjector`. Only the words after the key is released
are waited on, typically under half a second.

This build carries the engine wisprlite used, folded in: there is no bundled model, no download and no
helper process. `AicodeWire` hand-encodes the few protobuf messages `PredictionService.
BidiGenerateContent` needs, and `AicodeConnection` carries them over one HTTP/2 stream with
`URLSession`'s streamed request body, which is all a bidirectional gRPC call needs; there is no gRPC
or protobuf library.

## Invariants

- `AppCore` owns the coordinator. The microphone session, panel and focused target belong only to
  `DictationCoordinator`; no recording starts merely by launching Tinycast or opening Settings.
- The enable switch is consent. It explains microphone and Accessibility access before enabling,
  and, like every Dictation preference, is excluded from backups so importing settings cannot arm
  a global recording shortcut.
- **The OAuth client secret never enters the repository or a build.** `AntigravityAuth` reads it at
  runtime from `~/.config/tinycast/antigravity.json` (`clientID`, `clientSecret`, `account`), and the
  account from `~/.gemini-accounts/account<N>.token`, the file `agy-save-account N` writes. Both are
  read, never written. Tokens are cached in memory only and refreshed five minutes before expiry.
- **Every request goes through a private `.ephemeral` session with `urlCache = nil`**, for the token
  exchange and for each dictation stream alike.
- Microphone status appears in Permissions and the Dictation pane. Neither pane prompts on display;
  only a user action requests access, while revoked access is refreshed from macOS.
- `HotKeyAction.dictation` uses the shared recorder and conflict handling. Toggle mode accepts any
  binding; hold-to-talk accepts a Carbon chord or a single physical modifier, including Globe (fn).
  Modifier holds begin after 250 ms alone and reserve their key across single and double taps.
  **With a single modifier, a double tap starts a hands-free session and the next tap finishes it**
  (`ModifierTapMonitor.onHoldTapped`). Another modifier or key cancels a hold without inserting
  text; a click does not, so the reader can point and click while talking.
- **The bar never takes the keyboard from Tinycast's own window.** With one key (Quick AI, AI Chat,
  a note) it is ordered front without becoming key, and a local monitor answers Return and Escape,
  because taking key would close Quick AI. Quick AI's field is a plain field editor rather than an
  `InjectableTextView`, so the coordinator keeps it as `ownField` and inserts there at the caret.
- Carbon or the shared modifier monitor reports release to stop a held recording. Return finishes,
  Escape cancels. Opening a shortcut recorder cancels a held recording before pausing its shortcuts.
  A session token prevents a cancelled or superseded transcription from inserting text later.
- **The stream opens at the press**, so sign-in and the handshake overlap the first words. Audio
  captured before the connection is up waits in the stream and is sent the moment it opens. Captured
  samples go out every 100 ms as 16 kHz little-endian 16-bit PCM. The server's own pause detection is
  off: the key hold is the turn, opened with `activity_start` and closed with `activity_end`.
- The transcript is the server's settled pieces (field 6) joined; the interim text (field 11) stands
  in only when a stream ends without them. A `generation_complete` or `turn_complete` that arrives
  before release is the server guessing at a pause and is ignored. After release, 15 seconds without
  a final answer delivers whatever arrived.
- A stale token or a dropped connection is retried once with the audio already sent; a quota, an
  ineligible account or a missing file is reported by `DictationFailure` with what fixes it.
- The last recording and the last transcript are kept in memory only, never on disk. **Paste Last
  Dictation** inserts the transcript again at the current caret, and **Transcribe Last Recording
  Again** sends the recording again; both are commands, unbound until the user records ⌃⌘V and ⌃⌘R.
- AI Chat's composer mic is always click-to-toggle into that field: `toggle(into:)` targets its
  `ComposerTextView` in process whatever has focus, `field` tells only that button it is running, and
  its transcript is inserted whatever the destination setting, never copied.
  Switching chats or closing the composer cancels only the session targeting that editor, including
  one started by a shortcut. The session token is checked again when queued insertion runs.
- The nonactivating panel preserves the target app. Text insertion reuses `TextInjector`, including
  its temporary clipboard ownership, focus, secure-input and protected-target checks. Copy-only
  writes the plain transcript without reading the caret; paste-and-copy writes the persistent copy
  after delivery or a failed insertion.
- The Liquid Glass capsule displays 21 fixed frequency bands driven by the microphone, sampled at
  most 20 times per second through a reused 512-point Accelerate transform on the capture queue.
  Transcription replaces them with a smaller travelling wave. Reduce Motion pauses the processing
  timeline; closing the panel releases its hosting view so no animation continues while hidden.
- Dictation fades the default output's software volume down by about 90% from shortcut press, or from
  the start cue when Play sounds is on, then restores it on completion, cancellation and normal quit,
  with crash recovery from a bundle-ID Application Support record. See `DictationAudioDucker`.
- Play sounds is on by default: `dt-begin.caf` on the microphone's first samples and `dt-confirm.caf`
  when recording stops; cancelling stays silent. With a Bluetooth microphone the start cue waits half
  a second more, for the headset's output to come back.
- Audio is bounded to five minutes of mono 16 kHz samples in memory.
- The `Model/` folder imports Foundation only. Context-sensitive spaces and capitalization are a
  pure decision driven by text around the caret; if an app does not expose that context through
  Accessibility, the plain transcript is inserted without guessing.

## Validation

`DictationTests` checks formatting, the wire encoding byte for byte against what the server accepted,
frame splitting, server-event parsing and the failure mapping. `DictationCueTests` and
`DictationVolumeTests` cover the cues and the volume ducker without audio output.

Also exercise, on the real backend: short and long dictations, hold and hands-free (double-tap fn),
Return and Escape, a missing or broken `antigravity.json`, an expired account, no network, both output
destinations, Paste Last Dictation and Transcribe Last Recording Again.
