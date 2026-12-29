# Automation

OhMyShot can be driven three ways: the `ohmyshot://` URL scheme, Shortcuts (which also puts the actions in
Spotlight), and the Raycast extension in `Integrations/Raycast`. All three run what the menu and the keyboard
shortcuts run.

Debug builds answer `ohmyshot-dev://` instead, and show up in Shortcuts as "OhMyShot Dev".

## URL scheme

Use `ohmyshot://` in place of `cleanshot://` for the [CleanShot X commands](https://cleanshot.com/docs-api)
listed below. OhMyShot adds commands such as `run-preset`, `translate-area`, and `capture-formula`.
Unknown parameters are ignored. A successful `open` only means macOS accepted the URL. The capture may
still be refused, cancelled, or interrupted. To pass a finished screenshot to another step, use
[Shortcuts](#shortcuts-and-spotlight).

The first time an app or a script sends a command, OhMyShot asks whether it may. Apps are approved one by one, by
bundle identifier. Identified command-line tools (including scripts that use `open` or `osascript`) share one
approval or refusal. OhMyShot identifies the sender when the event arrives, including on launch. If macOS
doesn’t supply a verifiable sender, for example because it has already exited, the command is refused; it doesn’t
inherit the command-line approval. Settings › Automation lists approvals and refusals and can turn URL commands off. A refusal lasts
until you remove it there or quit the app.

Approving a caller lets it take screenshots, open files, and upload captures to the storage you configured.
The URL can’t supply an upload destination. Commands that capture the screen open the permissions window when
Screen Recording is off. The [Share extension handoff](#the-share-extensions-url) is the only exception to
caller approval.

Developer diagnostics such as `ohmyshot-dev://debug/ping` exist only in Debug builds and use the same switch
and caller approval. Before running an unattended diagnostic script, start OhMyShot Dev and approve its
actual sender once. If a short-lived `open` exits too soon to identify, use `open -W -g 'ohmyshot-dev://debug/ping'`
in a separate terminal; `-W` keeps the sender alive and waits for the app to quit.

### Areas

`x`, `y`, `width`, and `height` come together or not at all. They are points on one display, measured from its
bottom-left corner. Both dimensions must be positive. `display` numbers the displays in macOS order at
the time of the request, starting with 1 for the main display. Without `display`, coordinates refer to the
display under the pointer. An area extending past the display is clipped to fit.

An unavailable display, an incomplete or off-screen area, or an invalid timer length stops the request.
OhMyShot shows a brief notice and logs the error. Nothing goes to History, the clipboard, a file, or an
upload destination. If the display layout changes during a countdown, the timer is cancelled. Reconnecting
the display does not restart it.

To stop an active recording or finish a scrolling capture after the display layout changes, send
`ohmyshot://record-screen` or `ohmyshot://scrolling-capture` without coordinates or a display.
Caller approval still applies. If you supply a target, OhMyShot validates it before approval.
Choosing a second scrolling area in All-In-One leaves the original running until you finish it.

For `capture-fullscreen` and `self-timer`, `cursor=true` includes the pointer when it is inside the capture
and `cursor=false` leaves it out. Omit `cursor` to use Settings. The option applies to this capture only.

### After a capture: `action`

The `action` parameter accepts `copy`, `save`, `annotate`, `upload`, or `pin`. Annotate and Pin skip automatic
copying, saving, uploading and the Quick Access card. Other actions retain the applicable settings below.

OhMyShot remembers the destination when you start a capture, including a timer or scrolling capture.
Changing the destination before the transfer starts stops that request. Turning off automatic upload
also stops a pending automatic request. After changing the folder, access policy or private parameters
of a custom request, choose Upload again to use the new settings. Retry uses the original target.

Scripts should check their result before continuing. The in-memory recovery notice for failed manual
screenshots is reserved for interactive use.

| `action`   | What happens                                                                                   |
|------------|------------------------------------------------------------------------------------------------|
| `copy`     | The capture is copied, even if Copy after capture is off.                                      |
| `save`     | A copy is saved to the export folder, even if Save after capture is off. It is written in the format Settings › Screenshots chooses, and never asks for a name. |
| `annotate` | The capture opens in the editor. No Quick Access card, nothing copied.                         |
| `upload`   | The capture goes to the default destination. If Copy Link After Upload is enabled, the clipboard receives the link instead of the picture. With no destination set up, nothing is captured. |
| `pin`      | The capture stays on screen as a pin where it was taken. No card, nothing copied.              |

### Commands

| Command | Parameters | What it does |
|---|---|---|
| `all-in-one` | area | Opens All-In-One. With an area, the area comes framed with All-In-One's bar, to adjust and then capture, copy, save, annotate, pin, upload, read, scroll, or record. |
| `run-preset` (or `custom-shortcut`) | exactly one of `id`, `name` | Runs a saved custom capture shortcut with its own capture and delivery settings. Pass its stable UUID or its exact display name. A missing or ambiguous name runs nothing; use the UUID if two presets share a name. |
| `capture-area` | area, `action` | With coordinates, captures immediately. Otherwise, drag and release to capture, or [press Tab before releasing](keyboard.md#the-size-control-tab) to adjust the area first. |
| `capture-previous-area` | `action` | Repeats the last area capture if its screens are still in place. Before the first area of a session it can use the area remembered by All-In-One. If no valid area is available, choose a new one. |
| `capture-fullscreen` | `display`, `cursor`, `action` | Captures the numbered display or, by default, the one under the pointer. Use `capture-area` for a rectangle. |
| `capture-window` | `action` | Opens Capture Window. |
| `self-timer` | area, `display`, `seconds`, `cursor`, `action` | All four coordinates start the countdown immediately. Without coordinates, choose interactively, on the specified display if given. Use a whole number from 1 to 99 for `seconds`, or omit it for the delay in Settings. |
| `scrolling-capture` | area, `start`, `autoscroll` | Opens Scrolling Capture. With an area, the scrolling bar comes up around it. `start=true` starts the capture without the bar, at once when there is an area. `autoscroll=true` lets the app scroll (needs Accessibility). While a scrolling capture runs, finishes it. |
| `pin` | `filepath` | Pins the picture at `filepath`. Without one, asks for a file. |
| `record-screen` | area | Opens Record Screen. With an area, the recording bar comes up around it. While recording, stops. |
| `capture-text` | `filepath`, area, `linebreaks` | Opens Capture Text. With an area, reads that area at once. With `filepath`, reads the picture's text without showing it. The text is copied, each formula in it as LaTeX (`$…$`, or `$$…$$` on a line of its own) while the Math Formulas pack is installed, and each table and chart a row a line, cells apart by tabs, while the Tables and Charts pack is. `linebreaks=false` joins wrapped lines; `true` keeps detected line breaks. Omitted, it follows Settings › Text › Image line breaks. |
| `capture-formula` | `filepath`, area | Reads one formula from the area you select, the supplied area, or the picture at `filepath`. Needs the Math Formulas pack. Copies LaTeX using Settings › Text › Formula format. |
| `annotate-area` | area | Opens Annotate Area to mark up the selection in place. With coordinates, captures the area directly and opens it in the editor. |
| `translate-area` | area | Opens Translate Area, or translates the supplied area directly. Shows the translation over the original, rather than returning text. |
| `pick-color` | | Opens the screen color picker. |
| `measure` | | Opens the on-screen ruler. |
| `draw-on-screen` | | Starts drawing over the screen, or stops if already drawing. |
| `open-annotate` | `filepath` | Opens the picture or `.ohmyshot` project at `filepath` in the editor, or the MP4 or MOV in the recording window. Without one, asks for a file. Pictures and movies are added to Capture History first. |
| `open-from-clipboard` | | Opens the clipboard's picture in the editor. |
| `pin-from-clipboard` | | OhMyShot's own. Pins what the clipboard holds: a picture, then a color (or text that is exactly a color's value), then any other text. Beeps when there is nothing to pin. |
| `toggle-pins` | | OhMyShot's own. Hides every pin, or shows them again where they were. Does nothing while no pin is open. |
| `screen-guides` (or `guides`) | | OhMyShot's own. Shows or hides live alignment guides and layout grids over the screen. |
| `toggle-replay` | | Turns Instant Replay buffering on or off. |
| `replay-overlay` (or `toggle-replay-overlay`) | | Shows or hides the replay controls. |
| `save-replay` | | Saves the [full available buffer](#instant-replay) for each active display. Leaves Replay off if it was off. |
| `toggle-desktop-icons`, `hide-desktop-icons`, `show-desktop-icons` | | Covers the desktop icons with a picture of the wallpaper, or removes the cover. See [Desktop icons](#desktop-icons). |
| `add-quick-access-overlay` | `filepath` (required) | Adds a copy of a picture, an MP4 or MOV, or a GIF to Capture History and shows its Quick Access card, whatever Settings says about cards. The file itself is left where it is. |
| `open-history` | | Opens Capture History. |
| `restore-recently-closed` | | Brings back the capture whose card closed last. |
| `open-settings` | `tab` | Opens Settings. Our tab names work, and so do CleanShot's: `wallpaper` and `screenshots` open Screenshots; `quickaccess` opens Quick Access; `annotate` opens Tools; `cloud` opens Sharing; `advanced` opens Automation. |

`filepath` must be an absolute path. A leading `~` is expanded. Percent-encode the path. A `+` is read as a plus
sign, not as a space.

Run the examples individually. The two commands with `display=2` require a second display.
The timer with coordinates starts immediately. The one with only `seconds=3` waits for your selection.

```sh
open "ohmyshot://capture-area?x=0&y=0&width=800&height=600&display=1&action=save"
open "ohmyshot://capture-fullscreen?display=2&cursor=false&action=copy"
open "ohmyshot://self-timer?display=2&x=100&y=80&width=640&height=360&seconds=7&cursor=true&action=save"
open "ohmyshot://self-timer?seconds=3"
open "ohmyshot://capture-text?filepath=$HOME/Desktop/receipt.png&linebreaks=false"
open "ohmyshot://capture-formula?filepath=$HOME/Desktop/equation.png"
open "ohmyshot://run-preset?name=Window%20for%20Docs"
```

### Instant Replay

Instant Replay is available on macOS 15 or later and starts off on a fresh install. Enable it in
Settings › Recording before saving a clip. **Buffer length** and **Quick save length** both default
to 30 seconds. Choose a buffer of 15 or 30 seconds, or 1, 2, 3, or 5 minutes.

For example, set the buffer to 2 minutes and Quick Save to 15 seconds. With two minutes available, the
menu bar’s **Quick Save Replay** and its global shortcut save the latest 15 seconds. The URL
`ohmyshot://save-replay`, the **Save Instant Replay** action in Shortcuts, and Raycast’s **Save Replay**
save all two minutes. Each active display produces its own clip. If less time is buffered, only that
part is saved.

With **Selected Displays**, unplugging a screen pauses its buffer. If none of your selections remain
available, both video and audio pause. Reconnecting a recognized screen resumes buffering while Replay
is enabled and permissions and power settings allow it. If a screen cannot be identified, select it
again in the replay panel.

### Desktop icons

Hiding the desktop icons lays a picture of the wallpaper over them on every display. The picture sits just above
the icons, so every window stays above it, and Finder is never restarted. It is taken from the windows that draw
the wallpaper, so dynamic and photo wallpapers look as they do on screen. Without Screen Recording permission,
the picture is drawn from the wallpaper's file instead.

The picture is taken again when you switch Spaces, when the Mac wakes, and when Dark Mode turns on or off. In
between, a wallpaper that changes on its own stays as it was. While the icons are hidden, clicks on the desktop
do nothing: hidden icons can't be selected or opened by accident, but the desktop's menu isn't there either.
Screenshots show the desktop as it looks, without the icons. The choice is remembered when OhMyShot restarts.

The menu bar menu has Hide Desktop Icons too.

### The Share extension's URL

The `share` command is not part of CleanShot's API, and nothing else should send it: it is how OhMyShot's Share
extension (OhMyShot in other apps' Share menus) tells the app that pictures are waiting. It is answered without
approval, and works with the URL scheme turned off, because choosing OhMyShot in a Share menu is the approval.
It carries no path, only the name of a folder in the app's own Share Inbox (`~/Library/Application Support/<bundle
identifier>/Share Inbox`) and what to do with it (`action=annotate`, `pin`, or `recognize-text`). The app opens only the pictures it
finds directly in that folder, and removes the folder afterwards. If only some pictures could be staged, the
extension identifies the failed items and lets you send the available pictures or cancel before it opens the app.

## Shortcuts and Spotlight

These actions appear in the Shortcuts app under OhMyShot. The optional After Capture choice follows the
same [delivery rules](#after-a-capture-action) as the URL scheme. Pin and Annotate still return the
screenshot file to the next action.

| Action | Input | Output |
|---|---|---|
| Run Custom Capture Shortcut | A saved preset from Settings › Shortcuts | Runs its capture and delivery settings; no returned file. Shortcuts refers to the preset by UUID, so renaming it doesn’t break the action. |
| All-In-One | None | Opens the interactive All-In-One overlay; no returned file. |
| Capture Area, Capture Window, Capture Fullscreen, Capture Previous Area, Self-Timer | After Capture (optional): Copy, Save, Annotate, Upload, Pin | The screenshot, as a file in the format Settings › Screenshots chooses (PNG, JPEG, or HEIC, at 1×, in sRGB, with a border, as set; a save a shortcut asks for never asks for a name), or nothing when the capture was cancelled. It is handed on whatever Keep Captures and Quick Access say; with Keep Captures at Never and Quick Access off, the capture is deleted once the shortcut has read it, unless the editor it opened in or its upload still holds it, and a pinned capture is left as Capture Area and Pin leaves it |
| Capture Text | Keep Line Breaks | The text copied, or nothing; formulas as LaTeX while the Math Formulas pack is installed, tables and charts a row a line while the Tables and Charts pack is |
| Recognize Text in Image | An image, Keep Line Breaks | The image's text, formulas as LaTeX while the Math Formulas pack is installed, tables and charts a row a line while the Tables and Charts pack is. Nothing is copied or shown. |
| Capture Formula | None | Returns raw LaTeX or nothing. The screen capture also copies LaTeX using the configured delimiters. |
| Recognize Formula in Image | An image | Returns raw LaTeX or nothing. Does not change the clipboard. |
| Pin Image | An image | |
| Annotate Image | An image | |
| Upload Image | An image | The uploaded image’s URL from your default storage destination. |
| Annotate Area | | Starts in-place annotation. No returned file. |
| Translate Area | | Shows the translation on screen. No returned text. |
| Pick Color | | Opens the picker; copies the chosen color to the clipboard. |
| Measure Screen | | Opens Measure. |
| Draw on Screen | | Starts or stops drawing. |
| Save Instant Replay | | Saves the [full available buffer](#instant-replay) for each active display on macOS 15 or later. No returned file. |
| Toggle Instant Replay | | Turns buffering on or off. |
| Instant Replay Overlay | | Shows or hides the replay controls. |
| Record Screen | | |
| Scrolling Capture | Auto-scroll | |
| Open Capture History | | |
| Guides & Layout | | |
| Hide or Show Desktop Icons | Hide, Show, or Toggle | |

Run Custom Capture Shortcut, All-In-One, Capture Area, Capture Window, Capture Fullscreen, Capture Text,
Record Screen, Scrolling Capture, Open Capture History, and Desktop Icons are also App Shortcuts. They work
in Spotlight and with Siri without making a shortcut first.

Shortcuts need no approval in Settings › Automation, because you built the shortcut yourself. The URL scheme
being off doesn't affect them. The capture actions wait until the capture is kept, so the next action gets the
picture. That is what CleanShot's URL API can't do. Actions that capture the screen fail with a message when
Screen Recording is off. The two formula actions are listed whether or not the Math Formulas pack is installed (an
action's list can't change); without it they fail with a message that says where to download it.

**Formula output:** both Formula intents pass the reader’s LaTeX to the next action without adding delimiters.
Only Capture Formula writes to the clipboard. It and the `capture-formula` URL (screen or file) use Settings ›
Text › Formula format: plain LaTeX by default, or `$…$`, `$$…$$`, or `\(…\)`. For example, with inline dollars,
Capture Formula returns `x^2` to the shortcut and puts `$x^2$` on the clipboard. Raycast uses the URL, so it
copies the formatted value and does not return raw text.

## Raycast

`Integrations/Raycast` sends URL commands and uses the same caller approval as a script. Depending on how
Raycast opens the URL, the prompt names Raycast or command-line tools.

| Commands | Input or behavior |
|---|---|
| Capture Area, Capture Previous Area, Capture Fullscreen, Capture Window, Self-Timer | Optional After Capture choice. |
| Run Custom Capture Shortcut | Enter a preset’s UUID or display name. A UUID is sent as `id`; other text as `name`. |
| All-In-One, Record Screen, Annotate Area, Translate Area | Open their interactive tools. Record Screen also stops an active recording. |
| Scrolling Capture | Choose manual or automatic scrolling. |
| Capture Text, Capture Formula | Select text or a formula on screen. Capture Text offers a line-break choice; Capture Formula uses the Math Formulas pack and the clipboard format above. |
| Recognize Text in Image, Pin Image, Annotate Image | Use the Finder selection. Recognize Text in Image requires one; the other two open a file picker if there is none. |
| Annotate Clipboard Image | Opens the clipboard image in the editor. |
| Pick Color, Measure, Draw on Screen, Guides & Layout | Open or toggle the corresponding screen tools. |
| Save Replay | Runs `save-replay` on macOS 15 or later and saves the [full available buffer](#instant-replay) for each active display. |
| Toggle Desktop Icons, Open Capture History, Restore Recently Closed, Open OhMyShot Settings | Toggle desktop icons, show history, undo a pending card deletion or restore the last closed card (repeat to restore more), or open Settings. |

To try it, run `npm install && npm run dev` in `Integrations/Raycast`. Raycast then lists the commands. Its App
preference chooses between OhMyShot and OhMyShot Dev. Before publishing to the Raycast Store, set `author` in
`package.json` to your Raycast username. `ray lint` rejects any name Raycast doesn't know. The extension's own
files are MIT-licensed, as the Store requires.

## AI video editing (MCP)

OhMyShot bundles a local Model Context Protocol (MCP) stdio server at
`OhMyShot.app/Contents/MacOS/ohmyshot-mcp` so AI coding tools — **Claude Code**, **Codex**, and **Cursor** — can
inspect and edit OhMyShot Studio timelines on your Mac.

The live bridge is **off by default** (zero background sockets or wakeups). Turn it on in
**Settings › Automation › AI video editing (MCP)**, where you can also copy ready-to-use setup commands.

### Setup

**Claude Code:**

```sh
claude mcp add ohmyshot -- "/Applications/OhMyShot.app/Contents/MacOS/ohmyshot-mcp"
```

**Codex:**

```sh
codex mcp add ohmyshot -- "/Applications/OhMyShot.app/Contents/MacOS/ohmyshot-mcp"
```

**Cursor** (`.cursor/mcp.json`):

```json
{
  "mcpServers": {
    "ohmyshot": {
      "command": "/Applications/OhMyShot.app/Contents/MacOS/ohmyshot-mcp"
    }
  }
}
```

### Tools

| Tool | What it does |
|---|---|
| `list_projects` | Lists open Studio windows and recent recordings in Capture History with IDs, durations, and dimensions. |
| `open_in_studio` | Opens a Capture History recording (`project_id`) or any local video / `.omsstudio` package (`file_path`) in Studio. |
| `get_project_state` | Returns structured JSON of zooms (up to 10×), follow-mouse settings, cuts, speeds, multi-clip segments & transitions, titles, freeze frames, audio, framing, and color adjustments. |
| `get_telemetry` | Returns recorded clicks, keystroke counts, pointer metadata, and detected silent audio pauses (`detect_pauses`). |
| `render_frame` | Renders a frame of the current timeline at `time` (seconds) and returns a PNG image so the agent can visually verify its edits. |
| `apply_edits` | Applies an ordered batch of timeline edits (`add_zoom`, `update_zoom`, `remove_zoom`, `clear_zooms`, `add_cut`, `restore_cut`, `trim_start`, `trim_end`, `add_speed`, `remove_speed`, `split_clip`, `move_clip`, `duplicate_clip`, `delete_clip`, `update_clip`, `add_title`, `update_title`, `remove_title`, `add_freeze_frame`, `remove_freeze_frame`, `set_camera_options`, `set_frame`, `set_audio`, `set_color`). |
| `remove_pauses` | Runs on-device silence detection and cuts long pauses. |
| `undo` / `redo` | Undoes or redoes the last edit step in the open Studio window. |
| `export_video` | Renders and writes the finished MP4 to `output_path`. |

### Selecting a project and checking edits

Pass the project's UUID as `project_id` to target an open window. Leaving it out uses the frontmost Studio window. An invalid or unknown UUID returns an error, so a request for a closed window cannot change the active project. Supply only one project selector per request.

For `split_clip`, `trim_start` and `trim_end`, give times in seconds on the source recording until you have a clip timeline. Then use seconds on the edited movie. Zoom times always refer to the primary recording. `render_frame` takes movie time and reports the actual frame time, the corresponding source time and the zoom scale. During a crossfade it reports both scales, with the incoming clip at the top level.

Check `applied` and `warnings` after a batch. Only operations that changed the project count toward `applied`. If the connection closes before the bridge replies, inspect the project before trying again. The first request may already have changed it.

### Privacy and headless editing

- The live bridge listens only on a user-owned Unix domain socket (`~/Library/Application Support/<bundle-id>/mcp.sock`, mode `0600`) — never on TCP or the network.
- Changes from one `apply_edits` batch share a single named Undo step (`⌘Z`) in the Studio window.
- Pass `project_path` pointing to an exported `.omsstudio` package to inspect, edit, render preview frames, or export headlessly even when OhMyShot isn't running. These edits write directly to the package and have no Undo history. Keep a copy before editing.
