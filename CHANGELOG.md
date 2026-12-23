# Changelog

All notable changes to HUDKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are the contract version
`hello` reports as `hudkit` (`HUDKit.version`, kept equal to [VERSION](VERSION)). While HUDKit
is 0.x a contract addition bumps the minor version and additive API or fixes the patch.

## [Unreleased]

## [0.6.2] - 2026-12-23

### Added
- The Foundation-only HUDFileSearch library shares multiword filename matching between MacHUD and Sift.
- `HUDAccessibility`: whether an app may control other apps and how far that reaches (`Scope`:
  none, selected apps or system-wide), the name of the Privacy & Security pane that grants it on
  this macOS release, and opening it. MacHUD and Stash use it.

## [0.6.1] - 2026-12-20

### Added
- `HUDPanelWindow.allowsOffScreenFrame` (defaulting to `false` for `.windowed` panels and
  `true` for `.hover` and `.widget`) and `HUDPanelWindow.fitToVisibleScreen()`.
- `HUDParking.fittedFrame(for:in:minSize:resizable:)`, `HUDParking.visibleFrame(for:)`, and
  `HUDParking.ensureReachable(...)` for keeping windows sized and positioned inside a display's
  `visibleFrame`.
- ContextHUD family icon.

### Fixed
- Windowed `HUDPanelWindow`s no longer get stranded with their top drag bar above the menu bar
  or viewport when an external display is unplugged or the Mac wakes: constrained windows now
  enforce `visibleFrame` bounds in `constrainFrameRect`/`setFrame`, reconcile before order-in,
  and automatically re-fit on settled display/wake changes via `HUDWindowBoundsKeeper` (while
  preserving top-edge parking and notch anchoring).
- `HUDParking.restFrame(for:in:)` now aligns frames taller than `bounds` to the top edge
  (`bounds.maxY - frame.height`) instead of the bottom edge so the top drag bar stays reachable.

## [0.6.0] - 2026-12-16

### Added
- Commands: an app lists what you can run from MacHUD's search bar and shortcuts in its
  manifest (`commands`: show a panel, or run an action with fixed arguments and optionally
  one typed argument; a default shortcut; press or hold; ask before running; shortcut only;
  extra search words; kept away from agents). MacHUD reads them without launching the app. A
  command's action must be one the panel lists in `verbs`. A broken entry is left out and
  reported, never hiding the app. New API: `HUDCommand`, `HUDManifest.commands`,
  `problems`, `validate()`, `usableCommands`, `command(id:)`, and `HUDCommand.request`, the
  one translation of a command into a `panel` or `action` request.
- One owner for shortcuts: while MacHUD hosts shortcuts (`host.json` `hostsHotkeys`), apps
  leave their default shortcuts to it, and take them back when MacHUD quits or crashes. New
  API: `HUDCommandRunner` (runs a command through the app's own router),
  `HUDCommandHotKeys` (registers the defaults only while MacHUD does not host them, ends a hold
  that is in progress when it hands them over, and reports it in `hello` and `state` as `hotkeys`
  and as a `hotkeys` event; `HUDCommandHotKeys.State` reads it), `HUDMenuHost.hostsHotkeys`.
- App results in MacHUD's search bar: an app whose manifest has `search` answers the new
  `search` verb (`router.searchHandler`) with rows that open a panel or run an action, each
  optionally scored for ranking across apps. New API:
  `HUDSearchSpec`, `HUDSearchQuery`, `HUDSearchResult`, `HUDControlRouter.searchVerb`.
- `HUDHotKey.canonical`, `sameChord(as:)`, `problem`, `none` and `isNone`; a hotkey's
  `modifiers` may be left out when decoding.
- The app template declares its shortcut and a palette entry as commands and tests, without
  running any, that every command is valid and handled.
- VoiceKit: custom on-Mac wake words and the permitted-licence “Hey Computer” preset, trained
  natively in Swift with MLX and Kokoro-82M (no external negative-feature download). New API:
  `WakeFeaturePipeline`, `WakeMLPWeights`, `WakeMLPScorer` (Accelerate/vDSP), `NativeWakeEngine`,
  `WakePhraseAdvice`, `CustomWakeStore`, `CustomWakeTrainer`, `WakeModels.featuresManifest`, and
  `WakeModels.resolvedFeaturesDirectory(in:)`.

### Fixed
- VoiceKit: corrected `WakeModels` licence notes to state upstream Google TFHub Apache-2.0
  provenance and the lack of explicit per-file licence terms on openWakeWord v0.5.1's shared
  feature ONNX files.
- The app template's settings table no longer splits before its last row, and its isolation
  example sets `HUD_NO_ANNOUNCE=1`.
- App bundles with helpers keep the Swift frameworks required by every executable.

## [0.5.3] - 2026-11-14

### Fixed
- New apps made from the template preserve MacHUD's panel placement, keeping hover panels
  clear of both arms of a corner toolbar.
- Reopening a panel while it slides away restores its position, including when opened from
  a widget or keyboard shortcut.

## [0.5.2] - 2026-11-13

### Fixed
- Hover panels recover onto the current desktop when macOS leaves them attached to another
  desktop and restoring their all-desktop membership does not work. Recovery preserves
  keyboard focus, checks where the window ended up, and cancels cleanly when the panel hides.
  Apps pick this up by rebuilding.

## [0.5.1] - 2026-10-29

### Fixed
- Sliding or fading in a hover panel brings it back onto every desktop even when macOS
  still considers it open on another desktop, including when a show interrupts a hide.
  Hovering keeps focus in the app you are using. Apps pick this up by rebuilding.

## [0.5.0] - 2026-10-13

### Added
- BrainKit runtime plugins: an agent runtime installed apart from BrainKit, offered beside Codex,
  Claude Code and Hermes. A plugin is a folder
  `~/Library/Application Support/BrainKit/Runtimes/<id>/` (or under `BRAINKIT_RUNTIMES_DIR`,
  which may start with `~/` and must be absolute) with a `runtime.json` (id, title, version,
  adapter, the executable to find and where, optional install and login commands, required
  tools, a note, summary and docs link) and an `.mjs` adapter module whose factory receives a
  small kit of companion helpers. A plugin is used only when the `Runtimes` folder, the
  plugin's folder and everything in it belong to the user, nobody else can write them and none
  is a symbolic link; otherwise it is listed with the reason. Any program running as the user
  can install one, and it runs with the host app's permissions.
- `BrainService` reports plugins in `detections`, passes each available one to the companion
  (`--runtime-plugin`, `--runtime-executable`), and restarts the companion when the chosen
  plugin is new to it or its version or adapter changed (also on `refreshDetections()`); a
  plugin that is not chosen never restarts it. `BrainService.runtimePluginsProblem` says why no plugin is read.
- New API: `RuntimePlugin`; `BrainCatalog.detect(plugin:locator:override:)` and
  `BrainCatalog.detectAll(locator:overrides:readFile:)`; `ExecutableLocator.runtimesDirectory`,
  `runtimesDirectoryProblem`, `runtimePlugins()`, `defaultRuntimesDirectory(home:environment:)`,
  `expandingHome(_:)` and `locate(_:override:additionalDirectories:)`; `AgentRuntime.builtIns`,
  `isBuiltIn` and `isValidID(_:)`; `BrainCatalog.Detection` fields `title`, `installCommand`,
  `loginCommand`, `loginTitle`, `note`, `summary`, `docsURL`, `missingRequirements`, `refusal`,
  `plugin`, `isAvailable` and `unavailableReason`; `BrainSettings.plugins` (each plugin's
  executable override, `BrainSettings.PluginOptions`).

### Changed
- `hud-icon.sh` takes an app's icon from the app repo's own `Icons/<repo>.svg` when it has one,
  before `Icons/<repo>.svg` in HUDKit and the template placeholder.
- `AgentRuntime` is a struct holding a runtime id rather than an enum: `.codex`, `.hermes` and
  `.claude` work as before and a plugin's id is a runtime too. A `switch` over it needs a
  `default`, and `AgentRuntime.allCases` is now `AgentRuntime.builtIns`.
  `AgentRuntime(rawValue:)` accepts any valid id, so `BrainSettings` keeps a chosen plugin that is
  not installed (the service says why it cannot run) and only an invalid id decodes to Codex.
- `BrainCatalog.entry(for:)` returns an optional (nil for a plugin).
- `BrainServiceConfiguration.init` takes `pluginExecutablePaths:` in place of the removed
  runtime's path label.
- A runtime's saved state can no longer overwrite the companion state file's own keys
  (permissions, request IDs, the receipt, conversations).

### Removed
- BrainKit's fourth built-in runtime, with its `BrainSettings` key and options type,
  `BrainServiceConfiguration`'s path for it and the companion's flag; such a runtime is now a
  plugin. Its saved options are not carried over. A saved choice of it stays selected, as the id
  of a plugin that is not installed: the brain reports "No runtime plugin <id> is installed."
  until the user installs the plugin or picks another runtime.

## [0.4.0] - 2026-10-13

### Changed
- The family's backdrop (`HUDGlassView`: hover panels, widgets, dock labels and every other
  HUD glass) is the window server's own blur of what is behind the window, radius 25, under a
  tint the view draws (black at 20 % in dark appearance, white at 20 % in light), with the same
  border and sheen. HUDKit sets the blur on the window through a private call,
  `CGSSetWindowBackgroundBlurRadius`, looked up at run time. On a system without it, and while
  Reduce transparency is on, the backdrop is the classic `NSVisualEffectView` blur. The blur
  covers whatever the window draws, so a window holding glass must not be opaque, and a panel
  inside a screen-sized dimming overlay should use `material: .visualEffect`. A `maskImage` (a
  ring) shapes the blur and tint rather than switching to the classic blur. The default
  material is the new `HUDGlassView.Material.windowBlur`.
- The dock strip (`HUDDockStripView`, the MacHUD tool dock) is on the same backdrop, the tint
  drawn in the strip's outline, so a straight strip and a corner L are each one slab. Its
  hairline border is drawn just inside the slab, the same width all round, including along an
  L's inner sides.
- The wake word no longer wakes on a single stray sound: the phrase has to hold for two 80 ms
  frames in a row (the new voice setting `wakeFrames`, 1 to 4), so a real "Hey Jarvis" wakes
  about 80 ms later than before. On 14.7 hours of recorded dictation this halves the false
  wakes (4 to 2). For apps built on VoiceKit: `WakeDetector.arm(threshold:frames:)` replaces
  `arm(threshold:)`, and `WakeListener` needs `frames`. `InProcessWakeDetector.arm` throws the new
  `WakeDetectorError.invalidFrames` for a count outside `InProcessWakeDetector.framesRange`
  (1 to 4, also `VoiceSettings.wakeFramesRange`), so a `switch` over `WakeDetectorError` that
  lists every case stops compiling until it handles the new one.

### Removed
- `HUDGlassView.Material.automatic`, `HUDGlassView.usesLiquidGlass`,
  `HUDDockStripView.usesLiquidGlass` and `HUDDockStyle.fallbackMaterial`, which also takes the
  `fallbackMaterial:` parameter out of `HUDDockStyle.init`: a call that passes it stops compiling.

### Fixed
- The tool dock no longer shows white splotches while you switch desktops.
- Panels, widgets, dock labels and the tool dock are already blurred when a desktop switch
  lands, instead of showing opaque for a moment first.
- HUD windows that stay on screen for a long time (the voice orb, the tool dock, parking orbs,
  widgets) no longer go missing from a desktop. After a desktop switch, sleep and wake, or a
  display change, HUDKit checks each one and puts back any the system dropped from the desktop
  you are looking at, within a second or two. Windows that are fine are left alone. A window that
  does not come back at once (a wake still in progress, a widget on a Split View desktop) is
  tried again at most every 30 seconds while it stays hidden, and the log says when it is back.
- Switching desktops or waking the Mac no longer resets every widget's window in the middle of
  the transition; only a widget that actually went missing is put back.
- The full-screen check behind the notch orb can no longer get stuck: an invisible screen-sized
  window no longer counts as a full-screen app, a moment with no frontmost app keeps the last
  answer instead of counting any app's window, the check runs again once a desktop switch,
  wake or display change has settled, and while it reports full screen it re-checks every two
  seconds, so leaving full screen by any route brings the panel back within about two seconds.
- A dock strip's snapshot (`snapshot()`, `writeSnapshot(to:)`) draws the hairline border as the
  strip shows it on screen: only on the slab, never outside its edge.
- Scoring wake word audio faster than real time (the wake evaluation) no longer piles up
  memory: each model call frees its buffers as it returns.

### Added
- Each wake hands the app the last 2.5 seconds of audio the wake word heard
  (`WakeListener.heardSamples`, 40,000 samples at 16 kHz, is the most it hands over), with how
  many frames fired and their best score (`WakeDetection.audio`, `frames`, `peak`), so the app can
  transcribe it and confirm the phrase was really said before acting on it. The audio is
  handed over once and not kept. On a false wake it is whatever was said in the room, so the
  app transcribes it on the Mac and never keeps, logs or sends it; printing or logging a wake
  shows only how much audio it holds.
- An app that refuses a wake (the phrase was not in what it heard) can ask the wake word to
  ignore what it hears for a moment when it listens again (`quietFor:` on `WakeListener.rearm`
  and `start`), so the rest of the refused sound is not scored again. Nothing is ignored unless
  the app asks.
- `TriggerPhrase.transcript(_:contains:)`: whether a transcript contains a phrase, its words
  together and in order as whole words, ignoring case, accents, punctuation and the words
  around it.
- Diagnostics in the unified log (`log show --predicate 'subsystem == "xyz.machud.hudkit"'`):
  category `presence` names every HUD window HUDKit had to put back and what was wrong with it,
  and a window the system keeps reporting somewhere other than where it belongs (logged only,
  not moved); category `fullscreen` records every change of a screen's full-screen result with
  the window that caused it. Window titles and identifiers appear in these lines.
- `HUDEnvironmentMonitor`: one call once a desktop switch, wake, displays waking or screen
  change has settled (`HUDEnvironmentMonitor.shared.observeSettled { change in }`, with
  `Change` and `Observation`).
- `HUDFullscreenObserver.evidence(screenID:)` and `evidenceByScreenID`: the window that made a
  screen count as full screen. `HUDFullscreenObserver.recheckInterval` (default
  `defaultRecheckInterval`, 2 s): how often a screen reported full screen is checked again.
  `HUDWindowSnapshot.windowID` and `alpha`.
- `HUDSoftBackdropView`: a backdrop whose edge fades out instead of ending in a line, for a
  field such as a radial menu's. It shows a Gaussian blur of what is behind the window (radius
  25, `blurRadius`) through `field`, an alpha image stretched over the view, with an optional
  `tint` drawn through the same field, and has the blur from the window's first frame. While
  Reduce transparency is on, where the private pieces it uses are missing, where the blur does
  not stay, or where the system keeps putting its own material back, it shows the system's own
  material through the field. `path` and `pathReason` say which and why; the choice, and each
  time it had to put the blur back, are logged under category `softbackdrop`.

## [0.3.1] - 2026-10-02

### Fixed
- `hud-catalog.sh` lists an app that serves only widgets with kind `widget`, and takes an app's kind from its first hover or windowed panel (a panel without a kind is windowed, as in the manifest).
- Kokoro speech always synthesizes a reply's chunks one at a time in order, so on a busy Mac the
  first words are never held up behind later ones.

## [0.3.0] - 2026-10-02

### Added
- Desktop widgets (contract 0.3): a third panel kind, `widget`, so any MacHUD app can serve
  widget types next to its hover or windowed panels. A widget type is one manifest panel with a
  `widget` object (`sizes`, `defaultSize`, `multiple`, `refresh`, a per-instance
  `settingsSchema`; `HUDWidgetSpec`, `HUDWidgetSize`) and one SwiftUI view registered on a
  `HUDWidgetHost`, which owns the glass windows: on the desktop under every window or floating
  above them, on every Space, never focused, locked except in MacHUD's edit mode (drag, remove,
  settings and next-size controls).
- The `widget` verb (`router.widgetHost`): `create`, `update`, `remove`, `list`, `sync` (MacHUD
  restores an app's widgets after it relaunches), `edit`, `reveal` and `schema`; the user's
  changes come back as `widget` events. `HUDWidgetContext` gives a widget its instance, size,
  settings and edit state, lets it change its own settings and open its app.
- `quitting` event (contract 0.3): an app that terminates on purpose (Quit, ⌘Q, the `quit`
  verb) tells its subscribers once, whatever their `events` filter, before it exits, so MacHUD
  can tell a quit from a crash. `HUDSocketServer.farewellEvent` (armed by
  `HUDControlRouter.install()`) and `HUDControlRouter.quittingEvent`.
- `HUDWidgetContext.configure()`: a widget's own button can ask MacHUD to show the instance's
  settings, the event the edit-mode settings control reports.
- `HUDWidgetHost.writeSnapshot(type:size:settings:editing:to:)` renders a widget type to PNG.
- `HUDPanelWindow.Behavior.widget`, `widgetDesktopLevel`, `widgetCollectionBehavior`.
- `HUDManifest.dockPanels`, `widgetPanels`; `HUDSettingsSchema.load(widget:manifest:bundleURL:)`.
- `onActiveSpace` in `panel` replies, `state` and `state` events: whether a visible panel's
  window is on the Space the user is looking at, so MacHUD can tell a show that never reached
  the screen. `HUDPanelHost.panelWindow(_:)` (default `HUDPanelHostDefaults.panelWindow(_:of:)`:
  the `HUDPanelWindow` whose new `panelID` matches, else a one-panel app's only visible one)
  finds the window. `HUDPanelWindow.activeSpaceDidSettleNotification` makes the router push
  `state` when the value settles after a show.
- VoiceKit: replies are spoken as they stream. `SpeechStreamer` starts on an early first chunk
  (`SpeechChunker`: the first clause with five words, twelve words, or three whole words after
  a 400 ms pause, never splitting a word still arriving), then speaks sentences, splitting one
  longer than 160 characters at a clause; no cut leaves fewer than three words or falls inside
  inline markdown. A voice that can
  prefetch synthesizes each chunk as soon as it is queued, up to `prefetchDepth` (2) ahead of
  the one playing, so speech is gapless when text arrives faster than it is spoken and pauses
  only between chunks when it does not.
- VoiceKit: `SpeechVoice.warmUp()` (Kokoro loads its model and synthesizes a discarded word;
  other voices do nothing) and `SpeechStreamer.warmUp()`; `onChunkStarted` and
  `onChunkFinished` with a `SpeechChunk` (text, index and its range in the raw reply) for
  revealing a reply in step with the voice; `SpeechStreamMetrics` per reply (time to the first
  chunk queued and to the first audio, chunks, underruns and their silence, split into waiting
  for text and for synthesis), logged once and passed to `onMetrics`; `SpeechClock` and
  `SystemSpeechClock`; `KokoroVoice.unloadModels()`.

### Changed
- VoiceKit: `SpeechStreamer(voice:maximumSentenceLength:)` is now
  `SpeechStreamer(voice:rules:prefetchDepth:clock:)` (`SpeechChunker.Rules.maximumLength`).
  With a prefetching voice the streamer always prepares and plays chunks, never calling
  `speak`, so a chunk is never synthesized twice.
- VoiceKit: `PrefetchingSpeechVoice.prepare(_:completion:)` may have several preparations in
  flight (Kokoro and Grok no longer cancel an earlier one; Kokoro synthesizes them in the order
  asked); `stop()` cancels them all. A stream that fails stops its voice.
- VoiceKit: `KokoroVoice(modelDirectory:)` voices for one model folder share one
  `KokoroEngine`, so the model loads once instead of again for each voice, and stays loaded
  until `SpeechVoices.make` builds another kind of voice.
- A panel `kind` HUDKit does not know is kept as `HUDManifest.Panel.Kind.unknown` and never
  shown, instead of being read as `windowed`. `dockSorted` leaves out widget and unknown kinds.
- `HUDManifest.Panel.Kind` is no longer a `String` raw-value enum: `init(rawValue:)` cannot
  fail (an unknown string is `.unknown(_)`), and the new `.widget` and `.unknown` cases break
  exhaustive `switch`es over it. `kind: .hover`, `== .hover` and `.rawValue` still compile.
- `HUDPanelHostDefaults.panelWindow(_:of:)` never takes a widget window for a one-panel app's
  panel.

### Fixed
- The app template's `--snapshot` serves no control socket, registers no hotkey and adds no
  menu bar item, so a snapshot cannot take a running app's socket name or announce itself to
  MacHUD. The compliance checklist and CONVENTIONS state the rule for every app.
- Hover panels and dock labels appear on the Space the user is on, every time. The window
  server can drop a window's all-Spaces membership while AppKit still reports
  `.canJoinAllSpaces`, which left a panel answering `visible: true` from another desktop; every
  order-in of a hover `HUDPanelWindow` or a dock label now re-asserts the behaviour, and a
  hover panel still on another Space shortly after is brought over with `.moveToActiveSpace`,
  without taking focus or switching Spaces. Apps pick this up by rebuilding.
- `hud-release.sh` builds through the repo's `build.sh`, so a release carries the helpers it
  names in `HUD_HELPERS` (MacHUD's voice host and MCP server), and stops when one is missing.

## [0.2.0] - 2026-09-29

### Added
- `HUDNotchGeometry`: pure frame math for a panel anchored under the notch, or hanging from the
  menu bar (or the bare screen edge in full screen) on a screen without one.
- `HUDPanelWindow.anchorUnderNotch(size:on:)` and `.notchAnchorLevel`: places a panel at that
  frame, raised to `.statusBar` so it draws above the menu bar layer.
- `HUDFullscreenObserver`, `HUDScreenSnapshot` and `HUDWindowSnapshot`: publishes per-screen
  whether the frontmost app is full screen there, from positive window evidence (a layer-0
  window owned by the frontmost app sized to the screen's full frame), for a host to hide or
  fall back a notch-anchored panel.
- `HUDNotchGeometry.bodyPath(width:height:bottomRadius:)`: the notch-body shape a host draws
  extending the camera housing downward (square top corners, rounded bottom corners), so every
  app that needs the look shares one copy instead of porting it by hand.
- A socket request's `args` can now carry an object or array value (`args: {"settings": {…}}`):
  it arrives at the handler as that value's JSON text instead of Swift's plain description, so a
  client can send structured settings over the socket and the handler decodes real JSON. A
  string value is unaffected either way.
- `agent-sessions` manifest capability: a panel that shows agent sessions answers `action
  name=open-session id=<sessionKey>` and a `sessions` command, so a client can ask "who shows
  agent sessions" instead of naming an app. `HUDAgentSessions` and `HUDAgentSession` (see
  `docs/CONTRACT.md` § Agent sessions).
- `text-feed` manifest capability: a panel that keeps a history of finished text answers a `feed
  action=add text= source= [title=] [date=]` command, so a client can send it text (a dictation
  transcript, an agent reply, ...) without naming an app or writing to the clipboard.
  `HUDTextFeed` (see `docs/CONTRACT.md` § Text feed).

**BrainKit** (its own package in this repo: `.package(path: "../hudkit/Kits/BrainKit")`)
- A local agent brain for any app: Codex, Claude Code or Hermes behind a Node.js companion
  (Node 22 or later, no npm packages) that ships inside BrainKit with its tests.
- `BrainService` finds Node.js, launches and supervises the companion from a plain
  `BrainServiceConfiguration` (runtime, workspace, state directory, port, tool paths, assistant
  name), restarts it with backoff, stops it with the app, and hands out `AgentSessionClient`s.
  A change of runtime alone keeps the companion running and switches it once no turn is running,
  so a host only reconfigures.
- `BrainSettings`, the Codable brain choice and per-runtime options a settings tab binds to.
- `AgentSessionClient` (turns, approvals, cancel, reset, runtime switch, folder permissions),
  `TranscriptModel` for rendering a conversation, `ManagedService`, `ExecutableLocator` and
  `BrainCatalog`.
- The companion's `--assistant-name` names the assistant in its voice instructions; without it
  the instructions name none. Its environment variables use the `BRAINKIT_` prefix.
- BrainKit: snapshots name the external session a runtime drives, if any (`sessionKey`).
- BrainKit: a host can give its brain tools (`toolServers`, stdio MCP servers) and a description
  of its world (`hostContext`); Codex and Claude Code use them, Hermes reports it cannot.

**Build**
- `hud-build.sh` builds the executable products named in `HUD_HELPERS` and ships each in
  `Contents/Helpers`, signed with the app's entitlements before the app, for an app that runs a
  helper process of its own (MacHUD's voice host). Each helper finds the SwiftPM resource bundles
  through links beside it.
- `hud-build.sh` copies every `@rpath` framework the app or a helper links (such as
  `Sparkle.framework`) into `Contents/Frameworks` and signs it, so the bundle loads it at runtime.
- `hud-release.sh` builds a sibling path package at the remote branch its checkout tracks (else
  `origin/main`), and a `../hudkit/Kits/<Kit>` package from HUDKit at `HUDKIT_REF`.

**VoiceKit** (a separate package in `Kits/VoiceKit`; apps that depend only on HUDKit do not
fetch or build it)
- Wake word detection on the Mac with openWakeWord models, fed by the app's own microphone
  audio (`WakeListener`, `InProcessWakeDetector`, `OpenWakeWordEngine`). Wake models download
  only when asked; "Hey Jarvis" is for personal, non-commercial use and is never bundled.
- Trigger phrases: a list of phrases, each mapped to an action, matched from a wake model or
  from the start of a transcript ("Hey Computer" starts an agent turn).
- Reply voices behind one protocol: Kokoro on the Mac, the Mac's system voices, and Grok
  (xAI's cloud voice), with the system voice as the fallback, and sentence-by-sentence speech
  of a reply as it streams in (`SpeechStreamer`).
- Spoken replies read cleanly: markdown formatting (headings, emphasis, list markers, links) is
  stripped before a sentence is spoken, inline code is read as plain words, and fenced code
  blocks are skipped entirely instead of being read aloud.
- Kokoro and Grok both synthesize the next sentence while the current one plays, so a reply
  spoken sentence by sentence has no gap, and no flicker in the "speaking" indicator, between
  sentences.
- `VoiceSettings`: wake word on/off, phrase and sensitivity, reply voice, spoken replies (off by
  default) and each voice's options; the Grok key is kept in the Keychain, not in settings.
- Verified model downloads (`ModelStore`): pinned sizes and checksums, reuse of identical files
  another app already downloaded, and a one-time check of a complete folder installed elsewhere.

### Fixed
- `hud-build.sh` copies every SwiftPM resource bundle (`.build/<configuration>/*.bundle`) into
  `Contents/Resources` before signing, so an app using BrainKit's companion or VoiceKit's Kokoro
  voice has the bundle it needs at first use.

## [0.1.0] - 2026-09-27

The shared contract, visual language and build tooling for MacHUD apps, contract version 0.1.

### Added

**Socket**
- `HUDSocket`, `HUDSocketServer` and `HUDSocketClient`: JSON lines over a Unix socket in
  `~/Library/Application Support/MacHUD/sockets` (dir 0700, socket 0600), one request per
  connection, `subscribe` streams with `HUDSubscription`, a built-in `help`. A server serves
  additional paths with the same handlers, refuses to take over a socket another live process
  is serving and removes its socket files when the app terminates.
- `HUDSocketClient.runCLI`, the app CLIs' shared grammar, output and exit codes; a socket path
  over 103 bytes is reported as `socket path too long (<n> bytes, the limit is 103): <path>`.
- Launch announcement: `HUDSocketServer.start()` in an app whose bundle has a
  `Contents/Resources/machud.json` sends `apps announce path=<bundle>` to a running MacHUD
  (`MACHUD_SOCKET`, else `HUDSocket.path(for: "machud")`), once per process, on a background
  queue, ignoring every error; `HUD_NO_ANNOUNCE=1` turns it off. `HUDAnnounce` exposes the
  pieces (`machudSocketPath`, `skipReason`, `announce`).

**Manifest**
- `HUDManifest` (`machud.json`: id, name, socket, `iconName`, panels with `kind` `hover` or
  `windowed`, `order`, `symbol`, `defaultSize`, capabilities, verbs, `settingsSchema`),
  tolerant of unknown `kind` values; `HUDManifest.dockSorted`.
- `HUDManifestScanner`: directories, then single bundles (`bundles:`);
  `scanReport(keepingDuplicates:)` returns every bundle declaring an id, so MacHUD can choose
  between a dev build and an installed copy.

**Contract**
- `HUDPanelHost` and `HUDControlRouter`, serving the required verbs `hello`, `panel
  show|hide|toggle|frame|mode`, `state`, `subscribe`, `settings get|set|schema`, `action` and
  `quit`. `hello` reports `hudkit` (the contract version) and `version` (the app's
  `CFBundleShortVersionString`, `HUDControlRouter.appVersion`). The router publishes a `state`
  event after every `panel` command.
- Directional show and hide for the MacHUD tool dock: `panel show|toggle from= anchor= reason=`,
  `panel hide to=`, `HUDPanelTransition` and `showPanel/hidePanel/togglePanel(_:options:)`
  (defaulting to the plain variants). `panel mode parked` takes `edge=` and `peek=`
  (`setPanelMode(_:mode:options:)`).
- Actions as `action name=` or the bare verb (`action append`); file drops as `action drop
  paths=` (`HUDDrop`, percent-encoded paths) for panels with the `acceptsFileDrop` capability.
- Optional verbs `menu` and `menu-invoke id= [title=]` (`HUDControlRouter.optionalVerbs`, served
  once `router.menuProvider` is set).

**Settings**
- `HUDSettingsSchema`, the format MacHUD's settings window renders and `settings schema` serves:
  types `string`, `bool`, `int`, `number` (a decimal; aliases `double`, `float`, `decimal`),
  `enum` and `path`, and the keys `min`, `max` (inclusive bounds for `int` and `number`) and
  `step` (the stepper increment). `Field.parse` and `schema.validate(values)` check values;
  `HUDSettingValue.doubleValue`.
- `settings set` validates every value its host's `settingsSchema` describes (type, enum
  options, bounds) before calling `updateSettings`, all or nothing; keys the schema does not
  list are the host's to judge.

**Chrome and motion**
- `HUDGlassView` / `HUDGlass` / `.hudGlass()` (Liquid Glass on macOS 26, a `.hudWindow` blur
  elsewhere; styles `.panel`, `.strip`, `.plain`) and `HUDGlossView`.
- `HUDPanelWindow` with `Behavior` `.hover` (borderless, non-activating, floating, all Spaces,
  draggable by its background, frames unconstrained so panels can park past the top edge) and
  `.windowed` (the same glass as a normal window); `applyHUDRecipe(behavior:level:)`;
  `activateOnShow(_:)`. `HUDDockPolicy` gives a menu bar app a Dock tile while one of its
  windowed panels is on screen.
- `HUDSpring` and `HUDAnimation` (`reveal`/`conceal`, `slide(in:from:to:duration:)`,
  `slideOut(_:toward:duration:)`; a fade-in that interrupts a fade-out wins), `HUDParking`
  (edge parking with a visible sliver) and `HUDEdge`.
- `HUDEditMenu`: a hidden main menu so ⌘C/⌘V/⌘X/⌘A/⌘Z work in a menu bar app's text fields.

**Dock**
- `HUDDockPosition` (eight snap positions with sector snapping), `HUDDockLayout` (edge and L
  geometry, `avoiding(frame:others:along:in:)`, `panelFrame(dockFrames:)` so hover panels clear
  every arm of an L).
- `HUDDockRegistry`: `docks.json` with locked atomic writes and a debounced watch.
- `HUDDockStripView` and its SwiftUI wrapper `HUDDockStrip`: the MacHUD tool dock's strip
  (`HUDDockTile` items with badges and states, hover magnification and labels, indicator dots,
  file drops with spring loading, click versus drag at a 4 pt threshold, snapping reported
  through `HUDDockStripDelegate`, `writeSnapshot(to:)` without Screen Recording);
  `HUDDockStyle` and `HUDDockPlacement` hold its measurements and run/L geometry.

**Menu bar**
- `HUDHotKey` and `HUDHotKeyCenter`: global hotkeys.
- `HUDStatusIcon.image(fallbackSymbol:accessibilityDescription:)`: the bundled
  `MenuBarIcon.png` as a template image, or an SF Symbol.
- Menu bar consolidation: `HUDMenuBridge` (serializes an `NSMenu` with index-path ids and
  performs an item by id), `HUDMenuHost` (MacHUD's `host.json`, honouring `MACHUD_HOST_FILE`)
  and `HUDStatusItemPolicy.attach(_:appID:store:)`, which hides an app's status item while a
  live MacHUD hosts menus and shows it again when MacHUD quits, crashes or turns the feature
  off. The per-app `menuBar.consumed` opt-out is kept in a `Store` (`.home(<data directory>)`,
  `.file(_:)`, `.defaults(_:)`) and served by `settings get|set|schema`; `hello` reports
  `statusItem`.

**Scripts and template**
- `scripts/hud-build.sh` (bundle, sign with `--timestamp` for a Developer ID identity, announce
  the build to a running MacHUD), `hud-install.sh` (install to `/Applications`, link the CLI,
  relaunch; repo hooks in `scripts/install-hooks.sh`), `hud-new-app.sh` (a new app repo from
  `Templates/App`), `hud-release.sh` (a signed, notarized, stapled GitHub release and its
  catalog entry; in HUDKit, the tag and release notes), `hud-catalog.sh` (MacHUD's app
  catalog) and `hud-icon.sh` (renders `Icons/<repo>.svg` into `AppIcon.icns` and the menu bar
  PNGs).
- `scripts/hud-ci.yml`, the CI workflow every app repo shares.
- `Templates/App`: a minimal complete, compliant app (one hover panel, settings merged over the
  defaults key by key, menu bar consolidation, `HUDEditMenu`, placeholder icon, CLI, tests).
- Family icons: `Icons/<repo>.svg` for MacHUD and the seven panel apps and `Icons/template.svg`.

**Docs**
- `docs/CONTRACT.md` (the canonical MacHUD app contract with a compliance checklist),
  `docs/AGENT-GUIDE.md` (the playbook, with the TallyHUD worked example), `docs/CLI.md`,
  `docs/CONVENTIONS.md` (the app repo layout, versions, releasing, icons), `llms.txt` and the
  Claude Code skill `.claude/skills/hudkit-app`.
