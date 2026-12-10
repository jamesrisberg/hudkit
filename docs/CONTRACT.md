# The MacHUD app contract

**Contract version 0.6** (HUDKit 0.6.0, `HUDKit.version`). This is the canonical spec of what a
MacHUD app ships and serves, and what MacHUD does with it. Every statement here was checked
against HUDKit's code (`Sources/HUDKit`) and MacHUD's (`~/dev/machud/Sources/MacHUDCore`); when
another document disagrees, this one and the code win.

- **App**: a menu bar macOS app (Scratch, Sift, Stash, ...) built on HUDKit. It ships a manifest
  and serves a control socket.
- **MacHUD**: the umbrella app. It discovers apps by their manifest, supervises them, shows them
  in its tool dock and drives them over their sockets.
- **HUDKit**: the Swift package that implements the app side (`HUDSocketServer`,
  `HUDControlRouter`, `HUDPanelHost`); an app built from `Templates/App` is compliant as
  generated.

Keywords: **must** is required for MacHUD to work with the app; **should** is expected of a
family app; **may** is optional.

Contents: [Versioning](#versioning) · [Manifest](#manifest) · [Socket](#socket) ·
[Verbs](#verbs) · [subscribe](#subscribe-and-state-events) · [Settings schema](#settings-schema) ·
[docks.json](#docksjson) · [Behaviour](#behaviour-hover-and-windowed) · [Widgets](#widgets) ·
[Commands and shortcuts](#commands-and-shortcuts) · [App search results](#app-search-results) · [File drops](#file-drops) ·
[Agent sessions](#agent-sessions) · [Text feed](#text-feed) ·
[Launch announcement](#launch-announcement) · [Menu bar consolidation](#menu-bar-consolidation) ·
[What MacHUD guarantees](#what-machud-guarantees) · [Compliance checklist](#compliance-checklist)

## Versioning

`hello` reports `hudkit`, the contract version the app was built against (`HUDKit.version`),
and `version`, the app's own (`CFBundleShortVersionString`, which `hud-build.sh` fills from the
repo's `VERSION`). MacHUD gates contract features on `hudkit`, never on `version`. While HUDKit is
0.x, a contract addition bumps the minor version and additive API or fixes bump the patch.

What an app may leave out is marked **may** or optional where it appears (the `menu`/`menu-invoke`
verbs, widgets, file drops, `mode` and `frame`); `showPanel(_:options:)` and `hidePanel(_:options:)` default to `showPanel(_:)` and
`hidePanel(_:)`, so an app that ignores the dock's transition options needs no code for them.

Contract 0.3 adds [widgets](#widgets): the `widget` panel kind and the `widget` verb. A reader
built on HUDKit before 0.3 decodes `"kind": "widget"` as `windowed` and would offer the widget as
a windowed app, so an app that serves widgets needs a MacHUD built on HUDKit 0.3 or later. From
0.3 on, a kind the reader does not know is kept and ignored, never read as windowed.

Contract 0.6 adds [commands and shortcuts](#commands-and-shortcuts) (the manifest's `commands`,
`host.json`'s `hostsHotkeys`, `hello`'s `hotkeys` and the `hotkeys` event) and
[app search results](#app-search-results) (the manifest's `search` and the `search` verb). None
needs a version check: MacHUD sees `commands` and `search` in the manifest, and an app that
releases its shortcuts to MacHUD says so in `hello`. An app with no `commands` works as before,
including one built on older HUDKit.

## Manifest

`<App>.app/Contents/Resources/machud.json`, UTF-8 JSON. MacHUD reads it **without launching the
app**. In an app repo it lives at `Sources/<Product>/Resources/machud.json`; `hud-build.sh`
copies it into the bundle.

```json
{
  "id": "xyz.machud.tallyhud",
  "name": "TallyHUD",
  "socket": "tallyhud",
  "iconName": "number.circle",
  "panels": [
    {
      "id": "main",
      "title": "TallyHUD",
      "symbol": "number.circle",
      "kind": "hover",
      "order": 90,
      "defaultSize": [320, 160],
      "capabilities": ["acceptsFileDrop"],
      "verbs": ["show", "hide", "toggle", "frame", "mode", "say", "bump", "reset", "drop"],
      "settingsSchema": "settings.json"
    }
  ]
}
```

### Top level

| Key | Type | Required | Default | Meaning |
|---|---|---|---|---|
| `id` | string | yes | | The app's bundle identifier (`CFBundleIdentifier`). MacHUD's key for the app everywhere (`apps`, loadouts, `docks.json`). Family apps use `xyz.machud.<repo>`. |
| `name` | string | yes | | Display name (dock label, menus, settings tab). |
| `socket` | string | yes | | Socket **name**: the path is `~/Library/Application Support/MacHUD/sockets/<socket>.sock`. A value starting with `/` is used as an absolute path. Family apps use `<repo>`, which is also the CLI's name. |
| `panels` | array of Panel | no | `[]` | The app's panels. An app with none is discovered but has nothing to show. |
| `iconName` | string | no | none | SF Symbol MacHUD shows when the bundle has no icon. A non-string value is ignored. |
| `commands` | array of Command | no | `[]` | What the user can run from MacHUD's search bar and shortcuts ([Commands and shortcuts](#commands-and-shortcuts)). |
| `search` | object | no | none | Present when the app answers the `search` verb with rows for MacHUD's search bar ([App search results](#app-search-results)). |

### Panel

| Key | Type | Required | Default | Meaning |
|---|---|---|---|---|
| `id` | string | yes | | The panel id used in every `panel` command (`id=`). MacHUD names it `<app id>/<panel id>` (`xyz.machud.tallyhud/main`). |
| `title` | string | no | `id` | Display title. MacHUD also matches it against window titles when it has to move the window through Accessibility. |
| `symbol` | string | no | none (MacHUD uses `app.dashed`) | SF Symbol for menus and the dock. |
| `kind` | `"hover"` \| `"windowed"` \| `"widget"` | no | `"windowed"` | How MacHUD presents it: hover and windowed panels get a tool dock button (see [Behaviour](#behaviour-hover-and-windowed)); a `widget` panel is a widget type MacHUD places on the desktop (see [Widgets](#widgets)). An unknown string is kept verbatim (`HUDManifest.Panel.Kind.unknown`), round-trips through `hello`, and is never shown; a missing or non-string value reads as `windowed`. |
| `widget` | object | no | the defaults below | Only on `kind: widget` panels: the type's sizes, instances, refresh hint and per-instance settings schema ([Widgets](#widgets)). |
| `order` | integer | no | none | Sort key within its `kind` group on the dock, ascending; panels without one come after those with one, in manifest order (`HUDManifest.dockSorted`). A non-integer is ignored. Family hover apps use 1-5; the template uses 90. |
| `defaultSize` | `[width, height]` | no | none | Points. MacHUD uses it the first time it places or hover-shows the panel (else 420x480). |
| `compactSize` | `[width, height]` | no | none | Size in `compact` mode, informational. |
| `capabilities` | array of string | no | `[]` | Known values: `acceptsFileDrop` (see [File drops](#file-drops)), `agent-sessions` (see [Agent sessions](#agent-sessions)) and `text-feed` (see [Text feed](#text-feed)). Unknown values are carried but ignored (Scratch lists `acceptsTextDrop`, which MacHUD does not use). |
| `verbs` | array of string | no | `[]` | What the panel supports beyond the required commands. **Two effects:** MacHUD places the panel with `panel frame` over the socket only when `verbs` is empty or contains `"frame"` (otherwise it moves the window through Accessibility), and a [command](#commands-and-shortcuts)'s `action` must be listed in some panel's `verbs`. |
| `settingsSchema` | string | no | none | Path of a [settings schema](#settings-schema) file relative to `Contents/Resources`. The first panel that names one is the app's schema. |

Rules:

- A size that is not exactly two numbers, or a missing `id`/`name`/`socket` (top level) or `id`
  (panel), makes the whole manifest invalid: MacHUD skips the app and lists it under `failures`
  in `machud apps`. Unknown keys are ignored.
- `commands` and `search` are read leniently: an entry of the wrong shape is left out and
  reported in `HUDManifest.problems` (`commands[2]: args.all: expected a string`); it never makes
  the manifest invalid.
- `hello` returns the panels as JSON (`HUDManifest.Panel.json`): every key above, with
  `capabilities` and `verbs` always present and absent optionals omitted.
- An app keeps a `builtinManifest` in code that equals the file (used under `swift run` and in
  tests; `HUDManifest.main` is nil outside a bundle) and a test that asserts they are equal.

## Socket

### Location and permissions

- Path: `HUDSocket.path(for: <socket>)` = `~/Library/Application Support/MacHUD/sockets/<socket>.sock`.
  The directory is created with mode `0700` (and re-chmodded on every call); the socket file is
  `0600`. Only the user can connect.
- Maximum path length: **103 bytes** (`sun_path` is 104 including the terminator,
  `HUDSocket.maxPathLength`). A longer path fails to bind (the server logs `socket path too
  long`) and the CLIs report `socket path too long` with the path (`HUDSocketClient.failureMessage`). Keep socket names short; never put sockets
  under `$TMPDIR` (`/var/folders/...` paths are long).
- An app **must** read `<REPO>_SOCKET` and use it as the socket name instead of `<repo>`, so an
  isolated copy can run beside the real one (the CLI reads it too). The template does.
- On start the server removes a stale socket file, but **refuses to take over a socket another
  live process is serving** (`start()` returns false and logs `another server is already
  listening`). On normal termination (`NSApplicationWillTerminateNotification`) it removes the
  socket file.

### Framing and connections

- One JSON object per line, UTF-8, terminated by `\n`. A final line without `\n` is accepted when
  the client closes its write side.
- Request: `{"command": "<name>", "args": {"<key>": "<value>", ...}}`. `args` is optional.
- **One request per connection**: the server reads one line, writes one reply line and closes
  the connection. The only exception is `subscribe`, which stays open.
- A connection that sends an empty line or hangs up without a line is closed without a reply
  (liveness probes).
- A request line longer than 1,000,000 bytes is cut and answered as a malformed request.
- **Args are strings.** The server converts every arg value before a handler sees it: `"x"` →
  `"x"`, `3` → `"3"`, `1.5` → `"1.5"`, `true` → `"1"`, `false` → `"0"`, and an array or object
  → its compact JSON text (so `"settings": {"a": 1}` arrives as `{"a":1}`). Handlers receive
  `[String: String]`.
- Handlers run on the **main thread**, one at a time. A handler that does not answer within
  90 s (`HUDSocketServer.handlerTimeout`) is answered `{"ok": false, "error": "timeout"}`.
- Replies are compact JSON with unordered keys; `/` is escaped as `\/` (JSONSerialization).
  Parse them; do not compare strings.

### Replies

- Success: `{"ok": true, ...}` with command-specific keys.
- Failure: `{"ok": false, "error": "<human-readable message>"}`.

| Situation | Reply |
|---|---|
| Not JSON, or no string `command` | `{"ok": false, "error": "malformed request"}` |
| Unknown command | `{"ok": false, "error": "unknown command <name>", "commands": [...]}` |
| Handler timeout | `{"ok": false, "error": "timeout"}` |
| Command-specific errors | see each verb |

### Built-in `help`

`{"command": "help"}` → `{"ok": true, "commands": ["action", "hello", "menu", "menu-invoke", "panel", "quit", "settings", "state", "widget"]}`:
the registered handlers, sorted (HUDKit registers `menu`, `menu-invoke` and `widget` in every
app, answering `no menu` / `no widgets` without a provider). `help` itself and `subscribe` are built into the server
and are not listed.

## Verbs

Required: `hello`, `panel`, `state`, `subscribe`, `settings`, `action`, `quit`
(`HUDControlRouter.requiredVerbs`). Optional: `menu`, `menu-invoke`
(`HUDControlRouter.optionalVerbs`, see [Menu bar consolidation](#menu-bar-consolidation)),
`widget` (`HUDControlRouter.widgetVerb`, see [Widgets](#widgets)) and `search`
(`HUDControlRouter.searchVerb`, see [App search results](#app-search-results)).
`HUDControlRouter.install()` registers all of them on the server; `subscribe` is served by
`HUDSocketServer` itself. An app may register more commands
(`server.register("name") { args, done in ... }`), but app-specific operations belong under
`action` so that the CLI grammar and MacHUD stay uniform.

Examples below use the TallyHUD app from [AGENT-GUIDE.md](AGENT-GUIDE.md) with panel `main`.
Replies are shown with keys in a readable order.

### hello

```json
{"command": "hello"}
{"ok": true, "hudkit": "0.5.0", "app": "xyz.machud.tallyhud", "name": "TallyHUD", "version": "0.1.0",
 "panels": [{"id": "main", "title": "TallyHUD", "symbol": "number.circle", "kind": "hover", "order": 90,
             "defaultSize": [320, 160], "capabilities": ["acceptsFileDrop"],
             "verbs": ["show", "hide", "toggle", "frame", "mode", "say", "bump", "reset", "drop"],
             "settingsSchema": "settings.json"}],
 "verbs": ["hello", "panel", "state", "subscribe", "settings", "action", "quit", "menu", "menu-invoke"],
 "statusItem": {"visible": false, "consumed": true, "hostFile": "/Users/me/Library/Application Support/MacHUD/host.json",
                "store": "/Users/me/Library/Application Support/TallyHUD/menubar.json",
                "host": {"pid": 93944, "bundleID": "com.jrisberg.machud", "hostsMenus": true, "alive": true}}}
```

- `app`/`name` come from the router's manifest; absent if the router has none.
- `version` is absent outside a bundle (`swift run`).
- `panels` is `host.panelDescriptors` (default: the bundle manifest's panels).
- `verbs` is the seven required verbs, plus `menu` and `menu-invoke` when the app set
  `router.menuProvider`, plus `widget` when it set `router.widgetHost`; never the manifest's
  `verbs`.
- `statusItem` is present once the app attached a `HUDStatusItemPolicy` (`host` only while a
  `host.json` exists).
- `verbs` also lists `search` when the app set `router.searchHandler`.
- `hotkeys` is present once the app attached `HUDCommandHotKeys`:
  `{"hosted", "enabled", "registered": [<command id>], "failed": [<command id>], "hostFile", "host"?}`
  (`HUDCommandHotKeys.State`; see [The shortcut handoff](#the-shortcut-handoff)). `state` carries
  it too.

### state

```json
{"command": "state"}
{"ok": true, "panels": [{"id": "main", "visible": false, "mode": "full", "badge": "3", "status": "Hello from TallyHUD"}]}
```

Once the app attached `HUDCommandHotKeys`, the reply also carries `hotkeys`, as in `hello`.

A panel state (`HUDPanelState.json`):

| Key | Type | Meaning |
|---|---|---|
| `id` | string | panel id |
| `visible` | bool | the panel is meant to be on screen (use a flag, not `window.isVisible`, which stays true during a fade-out) |
| `mode` | `"full"` \| `"compact"` \| `"parked"` | current representation |
| `badge` | string, optional | short count or marker MacHUD may show (e.g. a number) |
| `status` | string, optional | one line describing what the panel shows |
| `onActiveSpace` | bool, optional | whether the panel's window is on the Space (desktop) the user is looking at. Present only while `visible` is true, the window is ordered in and the router can find it (`HUDPanelHost.panelWindow(_:)`: by default the `HUDPanelWindow` whose `panelID` is the panel id, else a one-panel app's only visible `HUDPanelWindow`). AppKit's view (`isOnActiveSpace`), which can lag the window server for a moment after a show that had to repair the window; a `state` event follows once it settles (see [Behaviour](#behaviour-hover-and-windowed)). Older apps never send it: treat absence as unknown. Not produced by `HUDPanelState`. |
| `frame` | optional | Not produced by `HUDPanelState`. MacHUD accepts `[x,y,w,h]`, `{"x","y","w","h"}` or `"x,y,w,h"` (AppKit screen coordinates) and uses it as the panel's frame for hover hit-testing and HUD capture; a state without it makes MacHUD forget the last one. |

### panel

Args: `id=<panel>` plus a sub-verb given either as `action=<sub>` (what MacHUD sends) or as a bare
key (what the CLI sends: `panel show id=main` → `{"show": "1", "_": "show", "id": "main"}`). With
no sub-verb, `toggle`. Every successful `panel` reply is
`{"ok": true, "visible": <bool>, "mode": "<mode>"}` (the state right after the call), plus
`onActiveSpace` when known (see [state](#state)), and the router then pushes a `state` event.

| Sub-verb | Extra args | Host method called |
|---|---|---|
| `show` | optional `from=`, `anchor=`, `reason=` | `showPanel(_:options:)` |
| `hide` | optional `to=`, `anchor=`, `reason=` | `hidePanel(_:options:)` |
| `toggle` | optional `from=`, `to=`, `anchor=`, `reason=` | `togglePanel(_:)` without options, else `togglePanel(_:options:)` (default: hide if visible, passing `from` on as `to` when `to` is absent, else show) |
| `frame` | `x= y= w= h=` (numbers, AppKit screen points, origin bottom-left of the main display) | `setPanelFrame(_:frame:)` |
| `mode` | `mode=full\|compact\|parked` or the bare mode; for `parked` optional `edge=left\|right\|top\|bottom`, `peek=<points>` | `setPanelMode(_:mode:options:)` |

Transition options (`HUDPanelTransition`), sent by MacHUD's tool dock:

| Option | Value | Meaning |
|---|---|---|
| `from` | `left`, `right`, `top`, `bottom` | show: the dock edge to slide out of |
| `to` | same | hide: the edge to slide back toward |
| `anchor` | `x,y,w,h` (exactly four numbers) | the dock button's frame, AppKit screen coordinates |
| `reason` | `hover`, `click`, `summon` | why: the pointer is resting on a hover button; a click; a hotkey, CLI, menu or loadout |

The router validates `from`, `to` and `anchor`; every other key except `id`, `action`, `_`,
`show`, `hide`, `toggle` is passed through in `options` (an unknown `reason` arrives in `options`
and parses as nil).

```json
{"command": "panel", "args": {"action": "show", "id": "main", "from": "bottom", "anchor": "1258,16,44,44", "reason": "hover"}}
{"ok": true, "visible": true, "mode": "full"}

{"command": "panel", "args": {"action": "hide", "id": "main", "to": "bottom", "reason": "hover"}}
{"ok": true, "visible": false, "mode": "full"}

{"command": "panel", "args": {"action": "frame", "id": "main", "x": "1120.0", "y": "78.0", "w": "320.0", "h": "160.0"}}
{"ok": true, "visible": false, "mode": "full"}

{"command": "panel", "args": {"action": "mode", "id": "main", "mode": "parked", "edge": "left", "peek": "12.0"}}
{"ok": true, "visible": true, "mode": "parked"}
```

Errors:

| Request | Error |
|---|---|
| missing or unknown `id` | `no such panel` |
| `from`/`to` not an edge | `from must be left, right, top or bottom` (or `to must ...`) |
| `anchor` not four numbers | `anchor must be x,y,w,h` |
| `frame` without all of `x y w h` | `panel frame needs x= y= w= h=` |
| `frame` on a host that does not implement it | `unsupported: panel frame` |
| `mode` without a valid mode | `panel mode needs compact, full or parked` |
| `mode` with a bad `edge` | `edge must be left, right, top or bottom` |
| `mode` on a host that does not implement it | `unsupported: panel mode` |
| any other sub-verb | `panel action must be one of show, hide, toggle, frame, mode` |
| an error the host throws | its description (`HUDControlError.invalid("frame too small")` → `frame too small`) |

A malformed `peek` is ignored (nil). `mode` and `frame` are optional for an app: without them
MacHUD parks and places the window through Accessibility instead.

### settings

Sub-verb as `action=get|set|schema`, or inferred: a `set` key means set, a `schema` key means
schema, anything else means get.

```json
{"command": "settings", "args": {"action": "get"}}
{"ok": true, "settings": {"greeting": "Hello from TallyHUD", "showCount": true, "defaultStep": 1, "menuBar.consumed": true}}

{"command": "settings", "args": {"action": "get", "key": "greeting"}}
{"ok": true, "key": "greeting", "value": "Hello from TallyHUD"}

{"command": "settings", "args": {"action": "set", "showCount": "false", "greeting": "Hi"}}
{"ok": true, "settings": {"greeting": "Hi", "showCount": false, "defaultStep": 1, "menuBar.consumed": true}}

{"command": "settings", "args": {"action": "set", "key": "greeting", "value": "Yo"}}
{"ok": true, "settings": {"greeting": "Yo", "showCount": false, "defaultStep": 1, "menuBar.consumed": true}}

{"command": "settings", "args": {"action": "schema"}}
{"ok": true, "schema": {"version": 1, "settings": [{"key": "greeting", "title": "Greeting", "type": "string", ...}]}}
```

- `get` values are typed JSON (bools are bools); `set` values arrive as strings.
- `set` removes the keys `action`, `set`, `get`, `schema`, `_` before calling
  `updateSettings`, and turns `key=K value=V` into `K=V`. So a setting must not be named
  `action`, `set`, `get`, `schema`, `_`, `key` or `value`.
- `set` **must** validate every value before applying any (all or nothing) and reply with the
  full settings after the change.
- Once a `HUDStatusItemPolicy` is attached, the router adds `menuBar.consumed` (bool, default
  `true`) to `get`, `set` and `schema` itself, stored where the policy's `store` says; the host
  never sees it. Do not define a setting with that key. Apps attach the policy with
  `store: .home(<data directory>)` (`<data directory>/menubar.json`), so it follows
  `<REPO>_HOME` like the app's other settings; the default, `.defaults(.standard)`, would write
  the user's real preference from a test instance.

| Request | Error |
|---|---|
| `get key=` of an unknown key | `no such setting <key>` |
| `set` with no values | `settings set needs key=value` |
| `set` on a host without `updateSettings` | `unsupported: settings set` |
| `set` with a value the schema rejects | `<key> <reason>` (`delay must be at least 0.1`), before the host sees anything |
| `set` with a bad value or unknown key | the host's message (template: `invalid value maybe for showCount`, `unknown setting colour`) |
| `schema` without a schema | `unsupported: no settings schema` |
| any other sub-verb | `settings action must be get, set or schema` |

### action

App-specific verbs. The verb is either `name=<verb>` (what MacHUD sends) or the CLI's first bare
word (`action bump by=2` → `{"_": "bump", "bump": "1", "by": "2"}`); when both are present the bare
word wins and `name` stays in the payload. The router strips `_`, the bare word's own key and
`name` (when it named the verb), then calls `performAction(_:args:done:)`, which **must** call
`done` exactly once.

```json
{"command": "action", "args": {"name": "bump", "by": "2"}}
{"ok": true, "count": 2}

{"command": "action", "args": {"name": "bump", "by": "lots"}}
{"ok": false, "error": "by must be a whole number, not lots"}
```

| Request | Error |
|---|---|
| no verb | `action verb required: action <verb> or name=<verb>` |
| unknown verb (default host) | `unknown action <verb>` (the template adds the list of known actions) |

Conventions: reply as soon as the request is accepted, not when slow work finishes (the
handler holds the main thread and the caller's connection); return the changed object
(`{"ok": true, "pad": {...}}`); name verbs in lower case with dashes.

### menu and menu-invoke (optional)

Served when the app sets `router.menuProvider` (its status item's menu). The menu is refreshed as
AppKit does before it opens (`menuNeedsUpdate`, validation) and serialized by `HUDMenuBridge`;
ids are index paths (`"2"`, `"5.1"` in a submenu); hidden and alternate items are omitted but keep
their index.

```json
{"command": "menu"}
{"ok": true, "items": [
  {"id": "0", "title": "Show/Hide TallyHUD", "kind": "item", "enabled": true, "state": "off"},
  {"id": "1", "title": "", "kind": "separator", "enabled": false, "state": "off"},
  {"id": "2", "title": "Quit TallyHUD", "kind": "item", "enabled": true, "state": "off", "keyEquivalent": "q", "modifiers": ["command"]}]}

{"command": "menu-invoke", "args": {"id": "0", "title": "Show/Hide TallyHUD"}}
{"ok": true, "id": "0", "title": "Show/Hide TallyHUD"}
```

`kind` is `item`, `separator` or `submenu` (with `items`); `state` is `on`, `off` or `mixed`.
`menu-invoke` replies first, then performs the item on the main thread (so a Quit item still
answers). `id` may also be the bare word (`menu-invoke 0`); `title=` guards against a menu that
changed since it was listed.

| Request | Error |
|---|---|
| no `menuProvider`, or it returned nil | `no menu` |
| `menu-invoke` without `id` | `menu-invoke needs id=` |
| unknown id | `no menu item <id>` |
| a separator or submenu | `menu item <id> is a separator or submenu` |
| a disabled item | `menu item <id> is disabled` |
| `title=` does not match | `menu item <id> changed; list the menu again` |

### quit

```json
{"command": "quit"}
{"ok": true}
```

The reply is written first; then `host.quit()` runs (default `NSApp.terminate(nil)`), and the
socket file is removed on termination. An app **must** quit on `quit`: `hud-install.sh` and
MacHUD's `apps quit` rely on it.

## subscribe and state events

```json
{"command": "subscribe", "args": {"events": "state"}}
{"ok": true, "subscribed": true}
{"event": "state", "panels": [{"id": "main", "visible": true, "mode": "full", "badge": "0", "status": "Hello from TallyHUD"}]}
{"event": "state", "panels": [{"id": "main", "visible": false, "mode": "full", "badge": "0", "status": "Hello from TallyHUD"}]}
```

- The connection stays open; the server pushes one line per published event until either side
  closes. Anything the client writes after the request is ignored.
- `events=a,b` limits the stream to those event names; without it every event is sent. The
  contract defines two events: `state`, `{"event": "state", "panels": [<panel state>, ...]}`
  (`router.publishState()`, all panels, or `router.publishPanel(id)`, one panel),
  `widget`, a user change to a widget (see [Widgets](#widgets)), and `hotkeys` (contract 0.6),
  `{"event": "hotkeys", <hello's hotkeys>}` whenever the app registers or releases its shortcuts
  (see [The shortcut handoff](#the-shortcut-handoff)). One more, `quitting`, is described below.
- **`quitting`** (contract 0.3, additive): `{"event": "quitting"}`. When an app terminates on
  purpose (its own Quit menu item, ⌘Q, the `quit` verb: any `NSApplication` termination, not a
  crash or a kill), the control server pushes it once to every subscriber, whatever its `events`
  filter, as it stops (`HUDSocketServer.stop()`, which the app's `applicationWillTerminate` and
  the server's own termination observer both reach; `HUDControlRouter.install()` arms it with
  `farewellEvent`). The write is non-blocking and best effort: a subscriber that is not reading
  is skipped, and termination is never delayed. Apps built on older HUDKit never send it, and
  consumers must not depend on it. **MacHUD treats an app that sent `quitting` as quit by the
  user: it is not relaunched** (a connection that closes without it is a crash).
- The stream carries **changes only**: a subscriber sends `state` once to learn the current
  state (MacHUD does). Events may repeat an unchanged state; consumers must be idempotent.
- The router publishes after every successful `panel` command. The app **must** call
  `router.publishState()` itself whenever panel state changes any other way (hotkey, menu
  item, close button, Esc, an action, a settings change that alters `badge`/`status`). MacHUD's
  dock indicators and hover logic depend on it.

## Settings schema

The file a panel's `settingsSchema` names (`HUDSettingsSchema`), rendered by MacHUD's shared
settings window without launching the app and served by `settings schema`.

```json
{
  "version": 1,
  "settings": [
    {"key": "greeting", "title": "Greeting", "type": "string", "default": "Hello from TallyHUD",
     "help": "What the panel says until `tallyhud say` changes it."},
    {"key": "showCount", "title": "Show how many times the panel was opened", "type": "bool", "default": true},
    {"key": "fadeTime", "title": "Fade time (seconds)", "type": "number", "min": 0.05, "max": 2, "step": 0.05, "default": 0.2},
    {"key": "collisionPolicy", "title": "When names collide", "type": "enum", "group": "Files",
     "options": [{"value": "keepBoth", "title": "Keep both"}, "skip"], "default": "keepBoth"}
  ]
}
```

| Field key | Type | Default | Meaning |
|---|---|---|---|
| `version` (top level) | int | 1 | schema format version |
| `key` | string | required | the setting's key in `settings get/set` |
| `title` | string | `key` | label |
| `type` | `string`, `bool`, `int`, `number`, `enum`, `path` | `string` | control and validation. `number` is a decimal (`Double`). Aliases: `boolean` → bool, `integer` → int, `double`/`float`/`decimal` → number, `text` → string; unknown types read as `string` |
| `default` | JSON string/bool/number | none | shown until the app reports a value |
| `options` | array of `{"value", "title"}` or bare strings | `[]` | `enum` choices |
| `group` | string | none (the app's name) | section heading |
| `help` | string | none | one line under the control |
| `min`, `max` | number | none | `int` and `number`: inclusive bounds `settings set` enforces |
| `step` | number > 0 | none | `int` and `number`: the settings window's stepper increment (MacHUD uses 1 for `int` and 0.1 for `number` without one) |

Wire values for `settings set` (`HUDSettingsSchema.Field.parse`): bool accepts
`true/false/1/0/yes/no/on/off`; int a whole number; number a finite decimal (`0.75`, `2`); both
within `min`/`max` when given; enum one of the option values (any value if there are no
options); string and path anything. `schema.validate(values)` checks all values and rejects
unknown keys. The router's `settings set` checks every value whose key the host's
`settingsSchema` lists before calling `updateSettings` (errors read `autosaveDelay must be at most
10`, `autosaveDelay must be a number`); keys the schema does not list go to the host unchecked.
`settings get` reports a `number` as a JSON number (`0.75`).

## docks.json

`~/Library/Application Support/MacHUD/docks.json` (`HUDDockRegistry.defaultURL`) records where
each dock strip sits, so sibling strips (MacHUD's tool dock, Sift's dock mode) avoid each other.
Only apps that draw their own screen-edge strip use it.

```json
{
  "com.jrisberg.machud": {"position": "topLeft", "frames": [[6, 1140, 64, 264], [6, 1340, 177, 64]],
                          "updatedAt": "2026-09-27T00:43:40.566Z", "pid": 66846},
  "xyz.machud.sift": {"position": "topLeft", "frames": [[6, 794, 64, 340]],
                      "updatedAt": "2026-09-27T00:18:41.847Z", "pid": 67602}
}
```

- Key: the app's bundle id. `position`: one of `top`, `bottom`, `left`, `right`, `topLeft`,
  `topRight`, `bottomLeft`, `bottomRight` (`HUDDockPosition`). `frames`: one `[x, y, w, h]` per
  strip segment (both arms of an L), AppKit screen coordinates. `updatedAt`: ISO 8601.
  `pid`: the publishing process.
- Write only through `HUDDockRegistry`: `publish(appID:position:frames:)` (atomic replace under
  an `flock` on `docks.json.lock`; no write when nothing changed) and `remove(appID:)` when the
  strip goes away. Read with `others(than:)` (entries whose `pid` is dead are ignored) and
  `watch { entries in ... }` (debounced 0.1 s).
- An isolated instance must use its own file: Sift reads `SIFT_DOCKS_FILE` and uses
  `<SIFT_HOME>/docks.json` under `SIFT_HOME`; MacHUD reads `MACHUD_DOCKS_FILE` and uses
  `docks.json` beside `MACHUD_CONFIG`. A second instance publishing under the same bundle id
  overwrites the real instance's entry.

## Behaviour: hover and windowed

The manifest's `kind` tells MacHUD how to present a panel; the app's window behaviour
(`HUDPanelWindow.Behavior`) **must** match it.

### What MacHUD sends

**Hover panels** (`kind: hover`: Scratch, Stash, ffmpegHUD, ...):

1. The pointer rests on the dock button for **60 ms** → MacHUD sends
   `panel frame` (the panel's last size or `defaultSize`, placed next to the button with
   `HUDDockLayout.panelFrame`), then `panel show from=<dock edge> anchor=<button frame> reason=hover`.
   It launches the app first if needed.
2. While the panel shows, the pointer may be anywhere in the dock bar, the panel, or the
   rectangle between them. Outside that for **120 ms** → `panel hide to=<dock edge> anchor=<button> reason=hover`.
3. Moving to another hover button switches at once: the new app's `panel show` goes out first,
   the old app's `panel hide` as soon as the new app has answered (at most **150 ms** later), so
   they cross-fade. Both apps must animate independently.
4. A click pins the panel open (MacHUD stops hiding it on leave); clicking again hides it.
   `machud summon` of a hover app opens it pinned, also with `reason=hover`.

**Windowed panels** (`kind: windowed`: Sift, Wormhole):

- A click on the button sends `panel frame` (the frame remembered at the last dismiss, if any)
  then `panel show from= anchor= reason=click`; if the panel is visible and frontmost, a click
  sends `panel hide to= anchor= reason=click` instead (a covered or off-Space window is summoned,
  not hidden). MacHUD yields activation to the app just before a click or summon show.
- `machud summon`/`dismiss`, menus, hotkeys and loadouts send `reason=summon`.

### What the app must do

Preserve the frame assigned by `panel frame` when showing the panel. MacHUD's placement
clears every arm of its dock; recomputing from the button's `anchor` alone loses that
clearance. Use `HUDPanelTransition.panelFrame(size:)` only when no frame has been assigned.
For a plain show, `HUDAnimation.fadeIn(window, to: assignedFrame)` keeps a newer placement
from being replaced by the destination of a hide that is still in progress.

| | Hover | Windowed |
|---|---|---|
| Window | `HUDPanelWindow(contentRect:)` (`.hover`: borderless, non-activating, `.floating`, every Space, never hides on deactivate) | `HUDPanelWindow(contentRect:behavior: .windowed)` (normal level, activates on click, current Space, Mission Control, Dock tile while shown via `HUDDockPolicy`) |
| `reason=hover` show | order in **without** taking focus or activating the app; never steal the keyboard from the app the user is in | not sent |
| `reason=click` / `summon` show | may make the panel key (a keyable non-activating panel does not activate the app) | bring forward and activate: `window.activateOnShow(transition)` |
| Show with `from=` | slide out of that edge: `HUDAnimation.slide(in: window, from: from, to: frame)` (0.22 s ease-out, 24 pt travel, fading in) | same |
| Hide with `to=` | slide back: `HUDAnimation.slideOut(window, toward: to)` (0.18 s ease-in, fading out, then ordered out with frame and alpha restored) | same |
| Show/hide without options | fade in/out in place: `HUDAnimation.fadeIn`/`fadeOut` | same |
| A show arriving mid-hide | the show wins (HUDAnimation's generation token does this; do not order out in your own completion blocks) | same |
| Handlers | return immediately; animate asynchronously | same |

`HUDPanelWindow.activateOnShow(_:)` implements the focus rules for both behaviours: with
`reason=hover` it only orders the window in; otherwise it makes it key, and a windowed window
also activates the app (moving it to the current Space first if needed).

Every order-in of a hover `HUDPanelWindow` (`orderFrontRegardless`, `orderFront`,
`makeKeyAndOrderFront`, `HUDAnimation`, `activateOnShow`) re-asserts the hover Spaces behaviour.
The window server can drop a window's all-Spaces membership while AppKit still reports
`.canJoinAllSpaces`, and AppKit does not resend an unchanged value. At 0.15 s after the
latest order-in, HUDPanelWindow checks the specific window's server on-screen flag, using
AppKit's active-Space reading only when the server cannot list it. An off-screen panel whose
frame belongs on a display is brought over with `.moveToActiveSpace`, without switching
Spaces or activating the app (a key panel stays key). The temporary move behaviour stays set
for 0.15 s so AppKit can process it before all-Spaces behaviour is restored; its result is
checked after another 0.15 s. A panel on another display's current desktop is left alone.
Hiding, closing or changing the window's behaviour cancels a pending move without ordering
it in again. A change found then posts `HUDPanelWindow.activeSpaceDidSettleNotification`
and the router pushes `state` with the settled `onActiveSpace`. If the server still has the
panel off screen, the presence keeper makes a verified repair attempt and logs a continuing
failure, using the same throttling as its environment checks.
`HUDAnimation.fadeIn` and `slide(in:)` order an already-visible hover
window in again too, so a show on another desktop or during a hide runs the same repair.
Dock labels (`HUDDockStripView`) re-assert their every-Space behaviour
on each show too. Apps get this by showing a `HUDPanelWindow` built against this
HUDKit; nothing to call. Setting `panelID` on the window (or overriding
`HUDPanelHost.panelWindow(_:)`) lets an app with several panels or windows report
`onActiveSpace`. Apps may shorten the
hover fades (Scratch and Sift fade a hover show in within 0.08 s and a hover hide out in 0.1 s).

A hover or widget window stays on the desktop the user is looking at for as long as it is
ordered in, not only when it is shown (the voice orb and the tool dock are ordered in once and
left there). Once a Space change, a wake, the displays waking or a screen change has settled
(`HUDEnvironmentMonitor`: 0.35 s after the last notification of a burst, at most 2 s after its
first), HUDKit checks each such window that is meant to be seen (visible, alpha above 0, on a
screen) and repairs only one the user cannot see: AppKit says it is not on the active Space or
the window server does not list it on screen. A hover window has its Spaces behaviour
re-asserted and, 0.15 s later, if the window server still has it off screen, is brought over;
a widget is re-asserted and ordered in. A widget on a screen showing a full-screen Space is
meant to be absent and is left alone. A repair after which the window server still has the
window off screen (a wake still in progress, or a full-screen Space the check does not
recognise, such as Split View) is logged once and tried again, unseen and unlogged, on later
settled signals at most every 30 s; one after which only AppKit calls the window away while the
window server shows it on screen is logged once and not tried again. A window back on the desktop
after a failed attempt is logged with the number of attempts; ordering it out and in starts
afresh. A healthy window is never touched. A window the window server reports away from its frame is only logged, never
moved: the server reports every all-Spaces window shifted while a Space switch is in flight, so
it is logged only when it is still shifted by the same amount 0.5 s later, and not when two or
more HUD windows of the app on that screen are all shifted by one common amount (a swipe held
in place). Each repair and report is logged:
`log show --predicate 'subsystem == "xyz.machud.hudkit"'` (category `presence`) names the window
(its class, then the first of `panelID`, `identifier`, title and accessibility label, and its
window number) and what was wrong. The log is public (not redacted), so keep user content out of
a HUD window's title, identifier and accessibility label. Apps that inspect their own windows or
screens after such a change do it on the same signal: `HUDEnvironmentMonitor.shared.observeSettled`.

A menu bar app has no main menu, so ⌘C/⌘V/⌘X/⌘A/⌘Z do nothing in its text fields. An app with
any text input **must** call `HUDEditMenu.install(appName:)` at launch. MacHUD does not do this for
other apps.

## Widgets

A **widget** is a small glass tile on the desktop that an app draws and MacHUD places. Any app
may serve widget types next to its hover or windowed panels (serversHUD's running servers, a
clock), and an app may serve only widgets. Contract 0.3; the app side is `HUDWidgetHost`.

- A **type** is one manifest panel with `"kind": "widget"`; its `id` is the type name.
- An **instance** is one placed widget: MacHUD's id, a type, a size, a frame, a layer and its
  own settings. A type may be placed several times, each instance with its own settings.
- **MacHUD owns the instance records**: it persists them, sends them to the app, and receives
  the user's changes as events. The app keeps instances in memory only and renders them.

### Manifest

```json
{"id": "clock", "title": "Clock", "symbol": "clock", "kind": "widget",
 "widget": {"sizes": ["small", "medium"], "defaultSize": "small", "multiple": true,
            "refresh": 1, "settingsSchema": "clock.widget.json"}}
```

| `widget` key | Type | Default | Meaning |
|---|---|---|---|
| `sizes` | array of size names | `[defaultSize]`, else `["small"]` | The sizes the type can be placed at, in order (the edit-mode resize control cycles through them). Unknown names are skipped. |
| `defaultSize` | size name | the first of `sizes` | A new instance's size; a value not in `sizes` reads as the first. |
| `multiple` | bool | `true` | Whether the type can be placed more than once. |
| `refresh` | number (seconds) | none | How often the content changes: a hint for MacHUD's gallery and the app's own timers. HUDKit does not redraw on it. |
| `settingsSchema` | string | none | Per-instance [settings schema](#settings-schema), relative to `Contents/Resources` (`HUDSettingsSchema.load(widget:manifest:bundleURL:)`). Not the app's settings: a widget panel's own `settingsSchema` key still names the app's schema like any panel's. |

The whole object is optional and read leniently (`HUDWidgetSpec`): a malformed value reads as
its default and never invalidates the manifest. `hello` returns it on the panel, defaults
filled in. `HUDManifest.dockPanels` and `dockSorted` leave widget panels out (no dock button;
an app with only widgets has none); `HUDManifest.widgetPanels` lists them.

**Sizes** are grid footprints (`HUDWidgetSize`). MacHUD chooses the cell size and gap and sends
frames; the nominal cell (170 pt, 16 pt gap; `points(cell:gap:)`) is for snapshots and for
instances created without a frame.

| Size | Cells (columns × rows) | Nominal points |
|---|---|---|
| `small` | 1 × 1 | 170 × 170 |
| `medium` | 2 × 1 | 356 × 170 |
| `large` | 2 × 2 | 356 × 356 |
| `extraLarge` | 4 × 2 | 728 × 356 |

### Instances

```json
{"instance": "8F0C1E2A", "type": "clock", "size": "small", "frame": [24, 820, 170, 170],
 "layer": "desktop", "settings": {"zone": "Europe/Oslo"}}
```

| Key | Type | Meaning |
|---|---|---|
| `instance` | string | MacHUD's id; opaque to the app. |
| `type` | string | The widget panel id. |
| `size` | size name | One of the type's `sizes`. |
| `frame` | `[x, y, w, h]` | AppKit screen coordinates (origin bottom-left of the main display). Also accepted: `"x,y,w,h"` and `{"x","y","w","h"}`, as values or as their JSON text (an array arg reaches the app as `"[x,y,w,h]"`). Positive width and height. |
| `layer` | `"desktop"` \| `"float"` | `desktop`: on the desktop, under every window. `float`: above windows (`.floating`). |
| `settings` | object | The instance's settings. Values the type's schema lists are checked and typed by it (a `bool` field turns `"on"` into `true`); keys it does not list are kept unchecked. |

### The widget verb

Served by `HUDWidgetHost` once the app sets `router.widgetHost`; without one every call answers
`{"ok": false, "error": "no widgets"}`. The sub-verb is `action=<sub>` (what MacHUD sends) or the
CLI's bare word (`widget edit on`). A bare `widget` (no args at all) is `list`; args without a
sub-verb are an error, so a `sync` that lost its `action` cannot pass for a list.

| Sub-verb | Args | Reply |
|---|---|---|
| `create` | `instance= type=` plus optional `size=` (default the type's `defaultSize`), `frame=` (default the nominal size centred on the main screen), `layer=` (default `desktop`), `settings=<JSON object>` | `{ok, instance: <instance>}` |
| `update` | `instance=` plus any of `size= frame= layer= settings=` (`settings` replaces the instance's settings; `size` without `frame` keeps the top-left corner at the nominal size) | `{ok, instance}` |
| `remove` | `instance=` | `{ok, removed: <id>}` |
| `list` | | `{ok, instances: [...], editing, revealed, types: [<registered type>, ...]}` |
| `sync` | `instances=<JSON array of instances>` plus optional `editing=on\|off` and `revealed=on\|off` (both default `off`) | `{ok, instances: [<accepted>], rejected: [{instance?, error}], droppedSettings: [{instance, key, error}], editing, revealed}` |
| `edit` | `state=on\|off` (also `true/false/1/0/yes/no`) or a bare `on`/`off` | `{ok, editing}` |
| `reveal` | same | `{ok, revealed}` |
| `schema` | `type=` | `{ok, type, schema}`: the type's per-instance settings schema |

`sync` is the whole state: it replaces every instance with the list (an instance whose id and
type survive keeps its window) and sets edit and reveal mode, off unless given, so a sync after
MacHUD restarted mid-edit leaves no widget unlocked or raised. It restores what it can: an entry
that fails validation (no `instance`/`type`, an unknown type, a bad size, frame or layer,
`settings` that is not an object, a duplicate id, a second instance of a `multiple: false` type)
is skipped and listed in `rejected`; a setting the schema rejects drops only that key, listed in
`droppedSettings`, and the instance is kept. A bad `editing`/`revealed` or `instances` fails the
whole call and changes nothing.

`create` and `update` are strict and change nothing when they fail. `settings` and `instances` may be sent as
JSON values or as their JSON text (see [Framing](#framing-and-connections)).

```json
{"command": "widget", "args": {"action": "create", "instance": "8F0C1E2A", "type": "clock", "size": "small",
                               "frame": "24,820,170,170", "settings": {"zone": "Europe/Oslo"}}}
{"ok": true, "instance": {"instance": "8F0C1E2A", "type": "clock", "size": "small", "frame": [24, 820, 170, 170],
                          "layer": "desktop", "settings": {"zone": "Europe/Oslo"}}}

{"command": "widget", "args": {"action": "edit", "state": "on"}}
{"ok": true, "editing": true}
```

| Request | Error |
|---|---|
| `create` without `instance`/`type` | `widget create needs instance=` / `widget create needs type=` |
| `update`/`remove` without `instance` | `widget update needs instance=` / `widget remove needs instance=` |
| a type not registered | `no widget type radar (clock, weather)` (the registered types) |
| an instance id in use (`create`) | `widget 8F0C1E2A exists` |
| a second instance of a `multiple: false` type | `weather allows one instance` |
| an unknown instance (`update`, `remove`) | `no such widget 8F0C1E2A` |
| a size name that does not exist | `size must be small, medium, large or extraLarge` |
| a size the type does not declare | `clock size must be one of small, medium` |
| a bad frame | `frame must be x,y,w,h` / `frame must have a positive width and height` |
| a bad layer | `layer must be desktop or float` |
| `settings` not a JSON object | `settings must be a JSON object` |
| a setting the schema rejects | `<key> <reason>` (`scale must be at most 2`) |
| `sync` without a JSON array | `widget sync needs instances=<JSON array>` / `instances must be a JSON array` |
| `edit`/`reveal` without a state | `widget edit needs on or off` |
| `sync` with a bad `editing`/`revealed` | `editing must be on or off` |
| `schema` of a type without one | `unsupported: no settings schema for clock` |
| any other sub-verb | `widget action must be one of create, update, remove, list, sync, edit, reveal, schema` |

### Events

What the user does to a widget is reported, not acted on, as a `widget` event; MacHUD's own
commands never echo one. MacHUD persists the change and, where it answers, answers with a
command.

```json
{"event": "widget", "instance": "8F0C1E2A", "type": "clock", "change": "frame", "frame": [40, 800, 170, 170]}
```

| `change` | Extra keys | When | MacHUD answers |
|---|---|---|---|
| `frame` | `frame` | the user dragged the widget in edit mode (the app has moved it) | `update frame=` with the snapped frame |
| `size` | `size` (the next declared size) | the edit-mode resize control | `update size= frame=` |
| `remove` | | the edit-mode remove control | `remove` |
| `configure` | | the edit-mode settings control (shown when the type has a per-instance schema), or the widget's own button through `HUDWidgetContext.configure()` | shows the instance's settings, then `update settings=` |
| `settings` | `settings` (all of the instance's settings) | the widget changed its own settings (`HUDWidgetContext.updateSettings`); already applied | persists them |
| `open` | | the widget asked to open its app (`openApp()`) and the app set no `onOpen` | may summon the app's first dock panel |

### Behaviour

| | Widget window (`HUDPanelWindow.Behavior.widget`) |
|---|---|
| Look | `HUDGlassView(.panel)`: the family backdrop (the window server's blur under a tint, border and sheen), corner radius 20 (`HUDWidgetStyle.cornerRadius`) |
| Level | `desktop`: `HUDPanelWindow.widgetDesktopLevel`, one above the desktop icons (`CGWindowLevelForKey(.desktopIconWindow) + 1`), under every app window; `float`: `.floating`. While `reveal` or `edit` is on, desktop widgets are raised to `.floating` too |
| Spaces | every Space, stationary (Mission Control leaves it in place), out of the ⌘` cycle, not on full-screen Spaces (`widgetCollectionBehavior`). The every-Space membership is re-asserted (`reassertAllSpaces`) on every `create`, `update` and `sync`; in between, HUDKit repairs a widget only when it goes missing from the user's desktop (see [Behaviour](#behaviour-hover-and-windowed)) |
| Focus | non-activating: a click never activates the app; never key or main, unless the type was registered `keyable` (text input) |
| Locked | not movable, and never by its background, outside edit mode |
| Edit mode | content dimmed and not clickable; a drag surface moves the window and reports `frame`; remove (top left), settings (top right, if the type has a per-instance schema) and next size (bottom right, if it has more than one size) controls report events |

### The app side

```swift
let widgets = HUDWidgetHost()                       // types' specs and schemas from the bundle
widgets.register("clock") { ClockWidget(context: $0) }
control.router.widgetHost = widgets                 // serves `widget`, publishes `widget` events
```

`HUDWidgetHost(manifest:bundleURL:)` defaults to the bundle's manifest; under `swift run` pass
the `builtinManifest` (and set `schemas[type]` for per-instance schemas, which are otherwise read
from the bundle). `register(_:keyable:content:)` takes the type and a SwiftUI view builder given
a `HUDWidgetContext`:

| `HUDWidgetContext` | |
|---|---|
| `instance`, `type`, `spec`, `schema` | which instance, its type, the type's `HUDWidgetSpec` and per-instance schema |
| `size`, `layer`, `settings`, `isEditing` | published; the view updates when MacHUD changes them |
| `context["key"]` | a setting, else the schema's default |
| `updateSettings([key: value])` | validates (all or nothing), applies, reports `change: settings` |
| `openApp()` | calls `widgets.onOpen`, else reports `change: open` |

`widgets.writeSnapshot(type:size:settings:editing:to:)` renders one type at one size to a PNG
(nominal points at 2x, over a dark stand-in for the glass) for an app's `--snapshot` path. It
uses SwiftUI's `ImageRenderer`, which draws AppKit-backed views (`NSViewRepresentable`) as a
placeholder.

### What MacHUD does (contract 0.3)

- Reads widget types from the manifest without launching the app, and per-instance schemas from
  the bundle (`HUDSettingsSchema.load(widget:manifest:bundleURL:)`) or `widget schema`.
- Sends `widget sync` with every instance it holds for the app, and its current `editing` and
  `revealed`, after each (re)connect, so an app
  that relaunches gets its widgets back, then `create`/`update`/`remove` as the user places,
  moves, resizes, configures and removes them.
- Sends `widget edit on|off` and `widget reveal on|off` to every app serving widgets.
- Never shows widget panels as dock buttons, and never sends `panel` commands for them.

## Commands and shortcuts

Contract 0.6. The manifest's `commands` say what the user can run from MacHUD's search bar
(mixed in with apps and files) and from shortcuts, statically, so MacHUD knows every command and
every default shortcut without launching an app. MacHUD owns every app's shortcuts: it registers
them, shows them on one page, lets the user change any of them and refuses clashes. An app
registers its own defaults only while MacHUD is not hosting them.

```json
"commands": [
  {"id": "toggle", "title": "Show TallyHUD", "panel": "main",
   "hotkey": {"key": "h", "modifiers": ["control", "option"]}},
  {"id": "reset", "title": "Reset the count", "help": "Sets the count back to zero.",
   "action": "reset", "args": {"to": "0"}, "confirm": true, "keywords": ["zero"]},
  {"id": "say", "title": "Say something", "action": "say",
   "input": {"arg": "text", "placeholder": "What to say"}},
  {"id": "wheel", "title": "Quick wheel", "action": "wheel", "trigger": "hold", "palette": false,
   "hotkey": {"key": "g", "modifiers": ["control", "option"]}}
]
```

### Command

`HUDCommand`. A command toggles a panel or runs an action, never both.

| Key | Type | Default | Meaning |
|---|---|---|---|
| `id` | string | required | Unique within the app: lower-case letters, digits and dashes. MacHUD names it `<app id>/<command id>` (`xyz.machud.tallyhud/toggle`), the key of the user's override. |
| `title` | string | required | What the search bar and the Shortcuts page show. Name the thing, not the app's verb: "Show servers", "New Scratch pad". |
| `help` | string | none | One line saying what it does. |
| `panel` | string | none | A dock panel (`hover` or `windowed`) the command toggles from a shortcut and shows from the search bar. |
| `action` | string | none | The action it runs: `action name=<action>`. |
| `args` | object of strings | `{}` | Fixed arguments sent with `action`. Values are strings (`{"all": "1"}`). |
| `input` | `{"arg", "placeholder"?}` | none | One text argument: the search bar turns into a field for it (the title as a chip, `placeholder` shown) and sends the text as `<arg>=<text>`. Absent from the request when the caller has no text. |
| `hotkey` | `{"key", "modifiers"}` | none | The default shortcut (`HUDHotKey`'s form, as in MacHUD's `layouts.json`): a key name `HUDHotKeyCenter.keyCode(for:)` knows, modifiers from `control`/`ctrl`, `option`/`alt`, `shift`, `command`/`cmd`. |
| `trigger` | `"press"` \| `"hold"` | `"press"` | `hold`: the action gets `phase=press` on key down and `phase=release` on key up (a wheel that is open while the key is held). An unknown value is kept, round-trips, and makes the command unusable. |
| `confirm` | bool | `false` | Destructive: the search bar asks inline before running it, and machud-mcp's `app_action` refuses it without an explicit confirmation argument. The app itself does not ask (its CLI runs the action directly). |
| `palette` | bool | `true` | `false`: shortcut only, never offered in the search bar. |
| `agents` | bool | `true` | `false`: machud-mcp neither lists nor runs it (a command that would give an agent a shell, such as typing into a terminal). |
| `keywords` | array of string | `[]` | More words the search bar matches, besides the title and the app's name. |

Rules, checked by `HUDManifest.problems` / `validate()` (an app's manifest test calls
`validate()`); MacHUD offers and runs only `usableCommands`, the commands without a problem:

- exactly one of `panel` and `action`; `panel` names a dock panel; a panel command has no `args`,
  no `input` and is not `hold`; an `action` is listed in some panel's `verbs` (the static
  declaration that the app answers it, so a test need never run a command);
- `args` and `input.arg` never use `name`, `phase` or `_` (`HUDCommand.reservedArgs`), and
  `input.arg` is not also a fixed arg;
- `hotkey`: a known key and known modifiers; a key other than F1-F12 needs control, option or
  command; no default `hotkey` on a `confirm` command or one with `input` (a key cannot type the
  argument or answer the question; the user may still bind one in MacHUD);
- `hold` needs an `action`, a `hotkey` and `"palette": false`;
- ids are unique, and no two commands share a chord (compared by `HUDHotKey.canonical`): the later
  one is unusable. Only a valid command claims its id and chord.

### Running a command

`HUDCommand.request(origin:input:phase:)` is the one translation of a command into a socket
request; MacHUD, machud-mcp and the app's own fallback (`HUDCommandRunner`) all use it, so a
command does the same thing whoever runs it. A command can only address `panel` and `action`:
an operation an app serves under a verb of its own (Stash's `snippets`) needs an `action` that
does the same before a command can run it.

| Command | From a shortcut (`origin: .hotkey`) | From the search bar or MCP (`origin: .palette`) |
|---|---|---|
| `panel` | `panel action=toggle id=<panel> reason=summon` | `panel action=show id=<panel> reason=summon` |
| `action` | `action name=<action> <args…>` | the same, plus `<input.arg>=<text>` |
| `action`, `hold` | `action name=<action> <args…> phase=press`, then `phase=release` | not offered |

`reason=summon` makes the panel take focus (`HUDPanelWindow.activateOnShow`). The app's reply is
the usual `panel`/`action` reply.

A hold action **must** treat a `phase=release` with no press before it as nothing to do, and a
second `phase=press` while pressed as the same press: either can arrive after a handoff or a
reconnect.

### The shortcut handoff

MacHUD announces that it hosts shortcuts in `host.json` (`HUDMenuHost`, the file of
[Menu bar consolidation](#menu-bar-consolidation)) with `"hostsHotkeys": true`. The app side is
two lines (`HUDCommandRunner`, `HUDCommandHotKeys`):

```swift
let runner = HUDCommandRunner(router: control.router)   // a command id → the router's panel/action
HUDCommandHotKeys.attach(runner, enabled: AppEnvironment.hotKeysEnabled)
```

- While `host.json` says `hostsHotkeys: true` and its pid is alive, the app holds none of its
  command shortcuts. Otherwise (no file, `hostsHotkeys: false`, a dead pid) it registers each
  usable command's default `hotkey` and runs the command through `runner` on a press (a hold
  command on press and release). It follows the file the way `HUDStatusItemPolicy` does: a file
  watch, and while hosted a check on every app termination and every 5 s, so a crashed MacHUD
  hands the keys back within seconds. A registration that failed is tried again at each check.
- A hold key that is down when the app hands its shortcuts over gets its `phase=release` from the
  app first: its key-up will go to MacHUD, which never saw the press.
- **The acknowledgement.** The app reports `hotkeys` (`HUDCommandHotKeys.State`) in `hello` and
  `state` and publishes each change as a `hotkeys` event. `State.hasReleased` (`registered` empty,
  and `hosted` or not `enabled`) means it holds none of its shortcuts. A reply with no `hotkeys`
  (`State(reply:)` is nil) is an app that registers its shortcuts itself (older HUDKit, or not
  adopted).
- **Why an acknowledgement:** macOS lets two processes register the same chord. Measured on
  macOS 27.2 with two processes and Carbon's `RegisterEventHotKey`: both registrations succeed
  (only a second registration in the same process fails, `eventHotKeyExistsErr`), so MacHUD
  cannot learn from its own registration that an app still holds a chord.
- The fallback uses the manifest's defaults, not the user's changes in MacHUD.
- `<REPO>_NO_HOTKEYS` (`enabled: false`): the app registers nothing and reports `"enabled": false`.

What MacHUD does with them:

1. Writes `host.json` with `hostsHotkeys: true` **before** registering any app's shortcut. An app
   that starts after that never registers its own.
2. For an app with no process running (by `NSRunningApplication` for its bundle id, not by a
   failed socket connect), registers each usable command's shortcut (the user's override from
   `layouts.json`, else the default) at once.
3. For a running app, registers its shortcuts only once it has acknowledged. On every
   connection to the app (the first and each reconnect) MacHUD **subscribes with `hotkeys` among
   its events first, then reads `state` or `hello`**: the event is published once per change and
   `subscribe` sends no snapshot, so this order cannot miss it. Until the acknowledgement the
   app's own registration serves the key.
4. When an app MacHUD registered shortcuts for (because it was not running) starts and its first
   `state`/`hello` has no `hotkeys`, MacHUD unregisters that app's shortcuts: the app registers
   its own, and two holders must not both fire. They stay listed, as registered by the app.
5. On a press, runs the command as in [Running a command](#running-a-command) with
   `origin: .hotkey`, launching the app first if it is not running (without activating it, as for
   any command, queued up to 20 s).
6. **Activation.** For every command it runs from a shortcut or its search bar, MacHUD calls
   `NSApp.yieldActivation(to:)` (macOS 14 and later) with the app's `NSRunningApplication` right
   before writing the request (after the launch, for an app it had to start). Without the yield,
   cooperative activation lets the app's own activation fail (`HUDPanelWindow.activateOnShow`
   calls `NSApp.activate(ignoringOtherApps:)` for a windowed panel): the window comes to the front
   without focus. A hover panel becomes key without activating its app and needs no yield, but
   the yield does no harm.
7. A **hold** command reaches only a running app: on key down MacHUD sends `phase=press`; on key
   up it sends `phase=release` once the press has replied or 1 s has passed, whichever is first
   (two connections may otherwise be served out of order; never wait without a bound), and it
   always sends a release for a press it sent, also when it stops hosting while the key is down.
   If the app is not running at key down, MacHUD launches it and sends neither phase: a wheel
   that opens after the key is already up would stay open. An app should still close a hold UI by
   itself when it sees the modifiers up.
8. A shortcut the user binds to a `confirm` command or one with `input` opens MacHUD's search bar
   at that command, which then asks for the confirmation or the text; the key never runs it
   directly.
9. Overrides use the same `{"key", "modifiers"}` form; `{"key": ""}` (`HUDHotKey.none`) turns a
   command's shortcut off.
10. To stop hosting (quit, or the user turns it off), MacHUD releases any hold in progress (7),
    unregisters every app shortcut, then removes the file or writes `hostsHotkeys: false`; the
    apps register their defaults again.
11. machud-mcp lists and runs only commands with `agents` true, and runs a `confirm` command only
    with an explicit confirmation argument.

Delay of a hold through MacHUD: the socket leg (MacHUD writes the request, the app's handler runs
on its main thread) measured on an idle Mac, 800 requests over `HUDSocketClient` to a
`HUDSocketServer` in another process: median 0.2-0.3 ms, 95th percentile 2-4 ms, 99th 5-10 ms,
worst 18 ms. The Carbon delivery before it is the same whichever process holds the chord.

## App search results

Contract 0.6. An app whose manifest has `search` answers the `search` verb with rows MacHUD mixes
into its search bar's results (Stash's snippets and images, Scratch's pads).

```json
"search": {"title": "Scratch pads"}
```

`title` (optional, default the app's name) says what the rows are, for MacHUD's settings.

```json
{"command": "search", "args": {"q": "gro", "limit": "8"}}
{"ok": true, "results": [
  {"id": "pad-3", "title": "Groceries", "subtitle": "milk, eggs", "kind": "pad", "symbol": "note.text",
   "action": "open", "args": {"id": "3"}, "score": 0.9},
  {"id": "img-12", "title": "diagram.png", "kind": "image", "image": "/Users/me/Library/Application Support/Stash/images/12.png",
   "action": "paste-image", "args": {"id": "12"}}]}
```

- `search` is a verb served by the router (`HUDControlRouter.searchVerb`), not an action, so it
  never collides with an app's own `action search`. The app sets `router.searchHandler`; `hello`
  lists `search` then. Without a handler: `{ok:false, error:"no search"}`.
- Request (`HUDSearchQuery`): `q` the text as typed (default empty: the app may offer recent rows
  or none), `limit` a whole number from 1 (default 10, at most 50; `limit must be a whole number
  from 1` otherwise).
- Row (`HUDSearchResult`): `id` (unique among the app's rows and stable across queries), `title`,
  optional `subtitle`, `kind` (the app's word for it), `image` (absolute path of an image file),
  `symbol` (SF Symbol), `score` (how well it matches, 0 to 1, for ranking across apps; rows
  without one keep the app's order), and what opening it runs: `panel` (shown) or `action` with `args`, as a
  command from the search bar (`HUDSearchResult.request()`). The router drops rows with a
  `problem` (no id or title, neither or both of `panel` and `action`, a reserved arg, a relative
  `image`, a `score` outside 0 to 1), repeated ids, and rows past `limit`, in the app's order.
- The handler is called on the main thread with a `reply` it calls once; answer within tens of
  milliseconds, and do slow work off the main thread before replying.
- MacHUD asks only **running** apps that declare `search`, never launching one for it, with a
  short time budget per app, and merges the rows that arrive in time.

## File drops

- Opt in per panel with `"capabilities": ["acceptsFileDrop"]` (`HUDDrop.capability`). Only then
  does MacHUD's dock button accept file drags: it highlights, resting **400 ms** opens the panel
  (spring loading), and the drop sends:

  ```json
  {"command": "action", "args": {"name": "drop", "paths": "/Users/me/a%20b.png|/Users/me/c.png"}}
  ```

  plus `"id": "<panel>"` when the app has more than one panel. MacHUD launches the app first if
  needed.
- `paths` encoding (`HUDDrop.encode`): each path is percent-encoded (everything except ASCII
  letters, digits and `/-._~`), then the paths are joined with `|`. Decode with
  `HUDDrop.urls(from: args)`; a segment that is not valid percent-encoding is taken literally and
  `file://` URLs are accepted.
- Reply `{"ok": true, ...}` as soon as the files are accepted (not necessarily processed);
  `{"ok": false, "error": ...}` makes MacHUD reject the drop. **An app that declares the
  capability must handle `action drop`**; otherwise every drop fails with `unknown action drop`.
- `machud tooldock drop id=<app> paths=<HUDDrop.encode or comma-separated plain paths>` performs
  the same drop from the shell.

## Agent sessions

- Opt in per panel with `"capabilities": ["agent-sessions"]` (`HUDAgentSessions.capability`) to
  offer agent sessions (a coding agent's running/idle sessions) that another
  app or the voice host can show and focus without naming this app.
- The panel's app answers two things on its own socket, both app-specific (not part of the
  required verbs):
  - `action name=open-session id=<sessionKey>` (`HUDAgentSessions.openSessionAction`): show and
    focus that session (`performAction`, like any other `action`). `sessionKey` is opaque to
    MacHUD, provider-defined (for example `claude:<sessionId>`).
  - `sessions` (`HUDAgentSessions.sessionsCommand`): a top-level command, registered like `state`,
    answering `{"ok": true, "sessions": [{"id", "title", "cwd", "state"}, ...]}` — the sessions
    the app currently shows. `state` is free-form (e.g. `idle`, `running`, `requires_action`).
    `HUDAgentSession.parseAll(_:)` reads a reply; entries missing `id` or `state` are skipped.
- MacHUD brokers the capability so a client can ask "who shows agent sessions" instead of naming
  an app: `sessions providers` → `{"ok": true, "providers": [{"app", "socket", "running"}, ...]}`
  (every discovered app with a panel declaring the capability), and `sessions open id=<sessionKey>`
  → forwards `action open-session` to the first running provider (launching an installed one if
  none runs) → `{"ok": true, "app": "<bundle id>"}`, or `{"ok": false, "error": "No app shows
  agent sessions"}` when none is discovered. See MacHUD's `docs/API.md`.

## Text feed

- Opt in per panel with `"capabilities": ["text-feed"]` (`HUDTextFeed.capability`) to accept
  finished text (a dictation transcript, an agent reply, ...) into the app's own history, from
  another app or the voice host, without naming this app.
- The panel's app answers one thing on its own socket, app-specific (not part of the required
  verbs): `feed` (`HUDTextFeed.command`), a top-level command like `state`. Its only action,
  `add` (`HUDTextFeed.addAction`, the default when `action` is absent), takes `text=`, `source=`
  (a short label the item is tagged with, e.g. `"Dictation"`, `"Agent"`), and optional `title=`
  and `date=`; it stores the item and replies `{"ok": true, "id": <string>}` (or `{"ok": false,
  "error": ...}`). The app **must not** treat the item as a clipboard write (no re-publishing it
  to the pasteboard, no clipboard-watcher dedup against it).
- MacHUD brokers the capability so a client can send fed text without naming an app: `feed add
  text= source= [title=]` → forwards `feed action=add ...` to every provider whose process is
  already up (never launching one just to feed it) → `{"ok": true, "delivered": [<bundle id>,
  ...]}` (the providers that accepted it; `[]` when none run). See MacHUD's `docs/API.md`.

## Launch announcement

`HUDSocketServer.start()` in an app bundle that has `Contents/Resources/machud.json` sends, once
per process, on a background queue, ignoring every error:

```json
{"command": "apps", "args": {"action": "announce", "path": "/Users/me/dev/tallyhud/build/TallyHUD.app"}}
```

to `MACHUD_SOCKET` if set, else MacHUD's contract socket
`~/Library/Application Support/MacHUD/sockets/machud.sock` (`HUDAnnounce`). `hud-build.sh` sends
the same after every successful build ("Announced to MacHUD" / "MacHUD not running" on stderr).
MacHUD registers the bundle at once (its dock button appears before the app is ever launched) and
remembers it in `apps.known`; an already-known bundle is a no-op. **`HUD_NO_ANNOUNCE=1` turns both
off**: set it for every test build and test launch, or a throwaway build joins the user's dock
(undo with `machud apps forget path=<.app>`). CLIs and test runners have no manifest and never
announce.

## Menu bar consolidation

While MacHUD runs it hosts each app's status menu in its own menu (a submenu per app) and the apps
hide their menu bar icons. The app side is two lines after the status item and router exist:

```swift
control.router.menuProvider = { [weak self] in self?.statusItem.menu }   // serves menu, menu-invoke
HUDStatusItemPolicy.attach(statusItem, appID: control.manifest.id,       // hides the icon while hosted
                           store: .home(AppEnvironment.baseDirectory))   // menuBar.consumed follows <REPO>_HOME
```

- MacHUD writes `~/Library/Application Support/MacHUD/host.json` (`HUDMenuHost`:
  `{pid, bundleID, hostsMenus, hostsHotkeys, updatedAt}`; `hostsHotkeys` is the
  [shortcut handoff](#the-shortcut-handoff)) at launch and every 60 s, with `hostsMenus: false` when
  its `menuBar.consumeSiblings` setting is off, and removes it on quit. `MACHUD_HOST_FILE`
  overrides the path on both sides; an isolated MacHUD writes its own file.
- `HUDStatusItemPolicy` sets `statusItem.isVisible = false` while that file says
  `hostsMenus: true` and its pid is alive, and shows the icon again when MacHUD quits, crashes
  (5 s poll while hidden) or turns the feature off. The app keeps its status item code as is.
- MacHUD fetches the menu with `menu` (cached 3 s), drops the app's own Quit item, and sends
  `menu-invoke id= title=` when the user picks an item (`machud apps menu id=<app>`,
  `machud apps menu-invoke id=<app> item=<id>`).
- The user opts an app out with its `menuBar.consumed` setting (MacHUD's settings window, "Menu
  Bar" group).

## What MacHUD guarantees

What an app gets without writing any code for it (MacHUD's `docs/API.md` has the commands).

- **Discovery.** MacHUD scans `/Applications`, `~/Applications` (each plus one level of plain
  subfolders), every `apps.searchPaths` entry of `~/.config/machud/layouts.json` (`~` and globs
  expand, e.g. `"~/dev/*/build"`) and every bundle in `apps.known` (announced ones, see
  [Launch announcement](#launch-announcement)) for `*.app/Contents/Resources/machud.json`.
  `"standardDirectories": false` skips the first two. It rescans at launch, on
  `machud apps rescan`, on an announcement, and 1 s after an `.app` appears, goes or is replaced
  in a watched directory. Invalid manifests are listed under `failures`. When several bundles
  declare the same `id` (an installed copy and a dev build), the one whose process is running
  wins, else the most recently modified, else the first found; `machud apps` lists them under
  `duplicates`.
- **Supervision.** MacHUD subscribes to each running app's `state` (health `running` when
  subscribed; `socketUnreachable` while the process is up without a subscription; `launching`,
  `notRunning`, `notInstalled`), seeds it with one `state` request, and reconnects a lost
  subscription with backoff (0.5 s doubling to 8 s, up to 8 attempts). Commands for an app that is
  not listening yet are queued for **20 s**; sending one launches the app (without activating
  it). Apps in `apps.autoLaunch` are started with MacHUD and relaunched after an unexpected exit
  (after 2 s, then 4 s; it gives up after 3 launches, `lastError: "gave up ..."`); 60 s of uptime
  resets the count. An app quit through `machud apps quit` (the `quit` verb), or one that sent
  [`quitting`](#subscribe-and-state-events) before it exited, is not relaunched.
- **Placement.** Loadout slots and `apps.<id>.placement` place a panel with `panel frame` when it
  is cooperative (listening, and `verbs` empty or containing `frame`), otherwise through
  Accessibility (the window titled like the panel, else the app's main window).
- **Parking.** A parked slot or `machud park` sends `panel frame` with the rest frame, then
  `panel mode id= mode=parked edge=<edge> peek=<points>`; hovering the orb (and `park reveal`)
  sends `panel mode mode=full`. An app without `mode` is parked through Accessibility.
- **Summon and dismiss.** `machud summon id=<app>` shows a panel where it was last dismissed
  (`panel frame`, then `panel show ... reason=summon`); `dismiss` hides it and remembers its frame
  (in `~/.config/machud/state/tooldock.json`). Dismiss never launches an app.
- **HUD loadouts.** `machud capture name=<n> hud=only` records the dock position and, per running
  app, each panel's `visible`, `mode`, frame and (if the app has one) its `dock.position` or
  `dock.edge` setting. Applying it launches missing apps and sends, in order, `settings set`,
  `panel mode`, `panel frame` (not for a parked panel) and `panel show|hide reason=summon`.
- **Settings window.** `machud settings-window show tab=<app>` renders a tab per app from
  `settings schema` over the socket, else the manifest's schema file, reads values with
  `settings get` and writes them with `settings set`. Keys without a schema show as text rows.
- **Tool dock.** One button per app, hover apps first, then windowed, each group by `order`
  then name; running dots from `state`; file drops for `acceptsFileDrop` panels; right-click
  Show/Hide/Park/Place/Quit/Launch/Settings.
- **Menu hosting.** With `menuProvider` and `HUDStatusItemPolicy` in the app, MacHUD shows the
  app's status menu in its own and the app's icon hides ([Menu bar consolidation](#menu-bar-consolidation)).
- **Shortcuts and the search bar** (contract 0.6). MacHUD registers the shortcuts of every app
  that acknowledges the handoff, with the user's overrides, and offers every usable command with
  `palette` in its search bar; it asks running apps that declare `search` for rows
  ([Commands and shortcuts](#commands-and-shortcuts), [App search results](#app-search-results)).
- **Not provided:** MacHUD does not install an Edit menu, register a shortcut that is not a
  manifest command, or restart an app that is not `autoLaunch`. An app handles those itself.

## Compliance checklist

Run against a running instance (preferably an isolated one: see
[AGENT-GUIDE.md](AGENT-GUIDE.md#8-verify)). Set `SOCK` to the socket path and `PANEL` to a panel
id, then paste the block into zsh or bash. Every line must print `PASS`. It shows and hides the
panel.

An app that serves only widgets has no dock panel to show: set `PANEL=` (empty) and the block
skips the panel checks (`hello lists panel`, `panel show` and `hide`, the hover, anchor and
frame checks, the panel id in `state`, the `state` event) and expects `"panels":[]` from
`state`. Those checks are skipped by design, not failed; the widget block below is the app's
panel check.

```sh
SOCK="$HOME/Library/Application Support/MacHUD/sockets/tallyhud-test.sock"; PANEL=main
q() { printf '%s\n' "$1" | nc -U "$SOCK"; }
check() { # check <name> <regex the reply must match> <request json>
  local got; got="$(q "$3")"
  if printf '%s' "$got" | grep -Eq -- "$2"; then echo "PASS $1"; else echo "FAIL $1: $got"; fi
}
[ "$(stat -f %Sp "$SOCK")" = "srw-------" ] && echo "PASS socket 0600" || echo "FAIL socket mode $(stat -f %Sp "$SOCK")"
check "hello"               '"hudkit":"[0-9]+\.[0-9]+\.[0-9]+"' '{"command":"hello"}'
check "hello verbs"         '"verbs":\["hello","panel","state","subscribe","settings","action","quit"' '{"command":"hello"}'
if [ -n "$PANEL" ]; then
  check "hello lists panel"   "\"id\":\"$PANEL\""               '{"command":"hello"}'
  check "state"               "\"id\":\"$PANEL\""               '{"command":"state"}'
else
  check "state has no panels" '"panels":\[\]' '{"command":"state"}'
fi
check "help"                '"commands":\['                   '{"command":"help"}'
if [ -n "$PANEL" ]; then
  check "panel show"          '"visible":true'                  "{\"command\":\"panel\",\"args\":{\"action\":\"show\",\"id\":\"$PANEL\"}}"
  check "panel hide"          '"visible":false'                 "{\"command\":\"panel\",\"args\":{\"action\":\"hide\",\"id\":\"$PANEL\"}}"
  check "hover show"          '"ok":true'                       "{\"command\":\"panel\",\"args\":{\"action\":\"show\",\"id\":\"$PANEL\",\"from\":\"bottom\",\"anchor\":\"600,6,44,44\",\"reason\":\"hover\"}}"
  check "hover hide"          '"ok":true'                       "{\"command\":\"panel\",\"args\":{\"action\":\"hide\",\"id\":\"$PANEL\",\"to\":\"bottom\",\"reason\":\"hover\"}}"
  check "bad from"            '"ok":false'                      "{\"command\":\"panel\",\"args\":{\"action\":\"show\",\"id\":\"$PANEL\",\"from\":\"diagonal\"}}"
  check "bad anchor"          '"ok":false'                      "{\"command\":\"panel\",\"args\":{\"action\":\"show\",\"id\":\"$PANEL\",\"anchor\":\"1,2,3\"}}"
  check "frame needs x y w h" '"error":"panel frame needs'      "{\"command\":\"panel\",\"args\":{\"action\":\"frame\",\"id\":\"$PANEL\",\"x\":\"1\"}}"
fi
check "unknown panel"       '"error":"no such panel"'         '{"command":"panel","args":{"action":"show","id":"no-such-panel"}}'
check "settings get"        '"settings":\{'                   '{"command":"settings","args":{"action":"get"}}'
check "settings schema"     '"schema":\{|"error":"unsupported: no settings schema"' '{"command":"settings","args":{"action":"schema"}}'
check "settings set bad"    '"ok":false'                      '{"command":"settings","args":{"action":"set","no.such.setting":"1"}}'
check "action needs verb"   '"error":"action verb required'  '{"command":"action","args":{}}'
check "unknown action"      '"ok":false'                      '{"command":"action","args":{"name":"no-such-action"}}'
check "unknown command"     '"error":"unknown command'        '{"command":"no-such-command"}'
check "malformed request"   '"error":"malformed request"'     'this is not json'
{ printf '%s\n' '{"command":"subscribe","args":{"events":"state"}}'; sleep 1; } | nc -U "$SOCK" > /tmp/hud-sub.$$ & SUB=$!
sleep 0.3
if [ -n "$PANEL" ]; then
  q "{\"command\":\"panel\",\"args\":{\"action\":\"toggle\",\"id\":\"$PANEL\"}}" >/dev/null
  q "{\"command\":\"panel\",\"args\":{\"action\":\"toggle\",\"id\":\"$PANEL\"}}" >/dev/null
fi
wait $SUB
if grep -q '"subscribed":true' /tmp/hud-sub.$$ && { [ -z "$PANEL" ] || grep -q '"event":"state"' /tmp/hud-sub.$$; }; then
  echo "PASS subscribe"; else echo "FAIL subscribe: $(cat /tmp/hud-sub.$$)"; fi; rm -f /tmp/hud-sub.$$
```

If the app serves widgets, set `TYPE` to one of its widget types (this puts a widget on the
desktop for a moment):

```sh
TYPE=clock
check "widget list"         '"instances":\['                  '{"command":"widget","args":{"action":"list"}}'
check "widget create"       '"instance":\{'                   "{\"command\":\"widget\",\"args\":{\"action\":\"create\",\"instance\":\"compliance\",\"type\":\"$TYPE\",\"frame\":\"40,40,170,170\"}}"
check "widget duplicate"    '"error":"widget compliance exists"' "{\"command\":\"widget\",\"args\":{\"action\":\"create\",\"instance\":\"compliance\",\"type\":\"$TYPE\"}}"
check "widget unknown type" '"error":"no widget type'         '{"command":"widget","args":{"action":"create","instance":"x","type":"no-such-type"}}'
check "widget edit"         '"editing":true'                  '{"command":"widget","args":{"action":"edit","state":"on"}}'
check "widget edit off"     '"editing":false'                 '{"command":"widget","args":{"action":"edit","state":"off"}}'
check "widget remove"       '"removed":"compliance"'          '{"command":"widget","args":{"action":"remove","instance":"compliance"}}'
check "widget sync"         '"rejected":\[\]'                 '{"command":"widget","args":{"action":"sync","instances":"[]"}}'
```

Then, if the app set `menuProvider`; for a panel with `acceptsFileDrop`; if it declares
`commands` (`HUDCommandHotKeys` attached) or `search`; and last of all `quit`:

```sh
check "menu"   '"items":\['  '{"command":"menu"}'
check "hotkeys ack" '"hotkeys":\{"' '{"command":"hello"}'
check "search" '"results":\['  '{"command":"search","args":{"q":"a","limit":"3"}}'
check "drop"   '"ok":true'   '{"command":"action","args":{"name":"drop","paths":"/tmp/a%20b.txt|/tmp/c.txt"}}'
check "quit" '"ok":true' '{"command":"quit"}'; sleep 1
[ -e "$SOCK" ] && echo "FAIL socket left behind" || echo "PASS quit removed the socket"
```

Beyond the socket, a compliant app also:

- [ ] ships `machud.json` that decodes (`HUDManifest.decode`), with `socket` = CLI name = repo name,
      and a `builtinManifest` equal to it (a test asserts both);
- [ ] declares its shortcuts and palette entries as `commands`: `validate()` passes (every
      `action` is in its panel's `verbs`) and every command's action is one `performAction`
      handles (the template's `testCommandsAreValidAndHandled` checks both without running any
      command); a hold action handles `phase=press` and `phase=release` as
      [Running a command](#running-a-command) says; a command an agent must not run has
      `"agents": false`;
- [ ] registers command shortcuts only through `HUDCommandHotKeys` (never `HUDHotKeyCenter`
      directly for a command's chord), so `hello` reports `hotkeys`;
- [ ] sets `router.searchHandler` if and only if the manifest declares `search`;
- [ ] uses the window behaviour matching each panel's `kind`, and never takes focus on
      `reason=hover` (a widget-only app has no hover or windowed panel: nothing to check);
- [ ] calls `router.publishState()` on every state change that does not come through `panel`;
- [ ] reads `<REPO>_HOME`, `<REPO>_SOCKET`, `<REPO>_NO_HOTKEYS` (and is tested with
      `HUD_NO_ANNOUNCE=1`);
- [ ] sets `router.menuProvider` and attaches `HUDStatusItemPolicy` (menu bar consolidation);
- [ ] `--snapshot` (and `--snapshot-widgets`) serves no socket, announces nothing, registers no
      hotkey and reads no token or other secret (run it with no isolation variables while the
      app is running: the running app's socket must be untouched);
- [ ] installs `HUDEditMenu` if it has text input;
- [ ] handles `action drop` if any panel declares `acceptsFileDrop`;
- [ ] registers a view for every `kind: widget` panel and sets `router.widgetHost`, if it has any;
- [ ] answers every handler quickly (nothing slow on the main thread).

Checked on 2026-09-26 against the template app, the TallyHUD worked example and the Scratch dev
build over isolated sockets: every socket check passes. Rechecked the same day against the
Scratch and Sift dev builds after they gained `action drop`: every line passes, `drop` included.
