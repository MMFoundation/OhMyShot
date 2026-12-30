# Keyboard reference

Every key OhMyShot answers once something of it is open. The shortcuts that start a capture are your own: set
them in Settings › Shortcuts, where this page is linked at the foot. While you choose an area, a small panel in a
corner of the screen lists the keys that work at that moment, each with a few words (Settings › Capture Setup › Shortcut
Hints shows it always, when you press **?**, or never). Press **?** to see the keys of what you are doing in full
sentences beside the screen's edge; Escape or any other key puts them away.

Keys marked *held* do their work while held down, during a drag or as it ends.

## Menu bar launcher

In Cards, the eight default capture commands fill two rows. Tools, including **Capture History…**, run
in two columns. Use the arrows to move between commands, Return or Space to run one, and Escape to
dismiss the launcher. Tab and Shift-Tab reach the shortcut buttons separately. Choosing a shortcut
button edits the binding without starting the command. Right-click the menu bar icon for the native menu.

If another command uses a shortcut, **Cancel** keeps the current binding and **Reassign** moves it.
When macOS uses a screenshot shortcut, you can still click the command. Click its shortcut button
to pick different keys, or right-click the button and choose **Open Keyboard Settings**. In macOS,
choose **Keyboard Shortcuts › Screenshots** to change the conflicting shortcut.

On the last page of Getting Started, click **Start Capture** or use the displayed Capture Area shortcut
while the guide is visible. OhMyShot skips automatic upload for this practice screenshot. If you hide
the guide or switch to a Space where the guide is absent, the shortcut follows your ordinary capture settings.

## Settings

Press **Command-F** to search for a pane, a section such as “Video Quality”, an option, or a path
such as “Settings › Recording & Replay › Frame rate”.
Press **Return** for the first result, or choose a specific setting under its pane. **Command-[** and
**Command-]** go back and forward between panes. On a long page, **Jump to Section** in the toolbar
takes you directly to a group such as Instant Replay or Annotation Editor.
You can paste a complete path, including “Settings › Capture Setup › Mark Up › Close after Copy or Save”.

In **Settings › Shortcuts**, **Open Keyboard Settings** is at the bottom of the pane. The launcher,
Settings and Instant Replay share global shortcuts. The **Annotation Editor** group checks its own
bindings and warns when a background preset would take precedence in Mark Up.

## Capture overlay

Capture Area (and its Copy, Save, Annotate, Pin, and Upload variants), Annotate Area, the Self-Timer's
choosing, Capture Text, Record Screen, and Scrolling Capture open the same overlay. A drag chooses an area.

In All-In-One or Scrolling Capture, select an area at least 16 points wide and 16 points tall. A smaller
selection lets you try again. If a frozen selection crosses displays and one frame is missing, choose
**Try Again** to wait for it, **Capture Live** to take the entire selection as it looks now, or Escape to
cancel. This also applies to frozen selections for text recognition and translation.

**Adjust an area before taking the shot.** Capture Area (⇧⌘4 by default) captures when you release the mouse.
Press **Tab** before dragging or while the mouse button is still down to keep the selection adjustable.
Move or resize it, then press **Return**. To get an adjustable frame every time, drag in
[All-In-One](#all-in-one) (⇧⌘5 by default) with *Go straight to Mark Up* off.
These are the release build’s defaults. If macOS uses those keys, turn off the matching screenshot shortcuts
in System Settings › Keyboard or assign different keys in OhMyShot › Settings › Shortcuts.

| Key | What it does |
| --- | --- |
| Arrows | Move the crosshair one captured pixel, ten with Shift. During a drag, they move the corner being dragged. |
| Shift *held* | Keeps the area to a square, or to the shape set in Settings › Capture Setup › Selecting › Shift keeps. |
| Option *held* | Grows the area from its center. In Capture Text, held as the drag ends, opens the OCR panel instead. |
| Control or Command *held* | With Snap the selection to text on, places the edges freely until the mouse button goes up. |
| Space | Before a drag, switches between choosing an area and choosing a window. During a drag, moves the area. |
| W | Opens the window chooser (Capture Area and Record Screen). |
| Tab | Before or during an area drag, opens the [adjustable frame](#the-size-control-tab) in Capture Area, Annotate Area, and the Self-Timer. |
| L | Brings back the last area taken since OhMyShot opened (Capture Area, Annotate Area, Record Screen, Scrolling Capture, All-In-One). |
| C | Copies the color under the crosshair and ends the capture; Option-C opens the color card instead (Capture Area, Annotate Area, the Self-Timer). |
| Delete | During a drag, starts the drag over. A right-click does the same. |
| ? | Shows these keys in full sentences, or puts them away. With Shortcut Hints set to When ? Is Pressed, the first ? shows the shortcut panel. |
| Escape | Cancels. |

**Snap to windows and panels** (Settings › Capture Setup › Selecting, off by default): before a drag, the panel, list,
button, or window under the pointer is highlighted, and a click takes it. The scroll wheel goes out to the whole
window and into smaller parts. A drag still chooses any area. If Accessibility is unavailable or an app
shares no parts, the highlight covers the whole window. OhMyShot leaves other apps’ accessibility settings alone.

With something highlighted, outside All-In-One:

| Key | What it does |
| --- | --- |
| Shift, Option or Control *held* | Change its size as the pointer moves: every side, two opposite sides, or one side. Command does as Control does, unless it brings up the guide lines. |
| Space | Switches to choosing a window. |
| Shift-Space *held* | Moves it with the pointer. |
| Click, Return | Takes it. Return only once its size or place has changed. |
| Escape | Discards an adjustment and resumes tracking the pointer. With no adjustment, cancels the capture. |

**Frame an area without dragging:** in Capture Text (also Capture Formula and Translate Area), Scrolling
Capture, All-In-One’s **Area Only** mode, or Measure, move the crosshair to the first corner with the arrows.
Press **Shift-Return** to anchor that corner. Extend the opposite corner with the arrows, one captured pixel
at a time or ten with Shift. Press **Return** to confirm. In Measure this sets the box; **Option-Return**
keeps it exactly as framed rather than snapping it, and a second Return copies the measurement and closes.

### Choosing a window

After Space, or in a purpose that starts on windows:

| Key | What it does |
| --- | --- |
| Click | Captures the window under the pointer. |
| Shift-click | Adds a window to the selection, or takes it away (screenshots, Annotate Area, Capture Text). |
| Return | Captures the selected windows, or the one under the pointer. |
| Tab, Shift-Tab, `]`, `[` | Highlight the next or previous window. |
| Space | Goes back to dragging an area. |
| Scroll | Picks a part of the window under the pointer, taken as an area (Capture Area and Annotate Area, with Accessibility on). |

### The window chooser (W)

| Key | What it does |
| --- | --- |
| Left, Right | Switch apps. |
| Up, Down | Switch between the chosen app's windows. |
| Command-F | Shows search. |
| Command-R | Reads the list of windows again. |
| Return | Captures or records the window shown. |
| Escape | Closes search, then goes back to choosing (or cancels Capture Window). |

### The size control (Tab)

Before a drag, the frame starts around the crosshair. During a drag, it uses the selection on the display
where the drag began. Drag inside to move it or drag an edge or corner to resize it.

| Key | What it does |
| --- | --- |
| Return | Confirms the frame. Capture Area takes the shot, Annotate Area opens Mark Up, and Self-Timer starts its countdown. |
| Arrows | Move the area a point, ten with Shift. With Option, they move its right or bottom edge. |
| B | On a frozen screen, fits the area to the edges of what it holds. |
| B again, Command-Z | Put back the area as it was before B. |
| Tab | Moves to the width, then the height, in pixels. In a field, Return applies the size and Escape restores it. Press Return again from the frame to confirm. |
| ? | Shows these keys. |
| Escape | Ends an adjustment, then cancels. |

## All-In-One

In Auto, All-In-One highlights the window under the pointer. Click to frame that window, or drag to frame a screen area. Space and the Auto button keep the selected purpose. With Settings › Capture Setup › All-In-One › Go straight to Mark Up on, the window or area is marked up in place instead of framed, and the Annotate Area (in place) keys below apply.

| Key | What it does |
| --- | --- |
| A or Area | Locks selection to an area and clears Text, Scrolling, or Record. |
| Auto | Restores automatic selection of windows and areas. |
| W or Window | Opens the window chooser for screenshots or recording. With Text or Scrolling active, switches to choosing a window on screen. |
| Space | In area selection, toggles between Auto and Area Only. In on-screen window selection, returns to the previous area mode. During a drag, moves the area. |
| Tab, Shift-Tab | In Auto, cycle the windows under the pointer when at least two overlap there. Otherwise cycle the windows on the active display. |
| Return | Frames the highlighted window or the windows selected with Shift-click. |
| F | Captures the whole screen. |
| O | Text: the next area is read and its text copied. |
| S | Scrolling: the next area becomes a scrolling capture. |
| R | Record: the next area is recorded. |
| M | Turns the overlay into Measure on the same frozen screen. |
| L, C, arrows, ?, Escape | As in the capture overlay. |

Once an area is framed:

| Key | What it does |
| --- | --- |
| Return, double-click | Captures the area. |
| Command-C, Command-S | Capture and copy, capture and save. |
| E, P, U | Capture and annotate, pin, or upload (U while a destination is set up). |
| O, S, R | Read its text, start a scrolling capture, record it. |
| F | Captures the whole display instead. |
| Arrows | Move the area a point, ten with Shift. With Option, they move its right or bottom edge. |
| B | On a frozen screen, fits the area to the edges of what it holds, as Measure fits a box. |
| B again, Command-Z | Put back the area as it was before B. |
| Tab | Goes to the width and height, to type them. |
| Delete, Space, W | Clear the frame and return to area selection, point at a window on screen, or open the window chooser, respectively. |
| Q | Opens the next QR code's or barcode's card, when codes were found in the area. |
| ? | Shows these keys. |
| Escape | Ends an adjustment, then cancels. |

A mode or a chip left out of All-In-One's bars (Settings › Capture Setup › All-In-One › Customize Toolbar…) keeps its key.
Two optional actions have no default shortcut. **Copy & Close** respects your history and clipboard preferences.
**Copy Without History** puts only the rendered image on the clipboard, even with File and picture selected.
It skips the history record, OCR index, Quick Access card, in-memory retry, automatic file save and upload for this capture.
Clipboard managers can still read the image. This action does not erase older captures or clear system caches.

## Capture Text

As the capture overlay: drag over text, or Space to choose a window. By default, recognized text is copied to the
clipboard; turn on **Open in Recognized Text window** in Settings › Text & Translation to open the full window by default instead
(or bind **Capture Text in Window** in Settings › Shortcuts). Holding Option while selecting flips whichever mode is
active. Escape cancels.

### The OCR panel (the Recognized Text window)

| Key | What it does |
| --- | --- |
| Shift-Command-C | Copies all the text, the table while Table shows, or the translation while Translate is on. |
| Shift-Command-T | Turns Translate on or off. |
| Shift-Command-R | Reads the picture with the cloud model set up in Settings, or goes back to this Mac's reading. |
| Command-V | Pastes a picture from the clipboard to read, unless the text is being edited. |
| Command-`=`, Command-`-` | Zoom the picture beside the text in or out. |
| Command-0, Command-1 | Fit the picture to its pane; actual size, as in the editor. |
| Option-drag on the picture | Reads only that area, as Select Area does. Escape leaves Select Area. |
| Return, F2 on a table cell | Edit the cell. Return saves the edit; Escape discards it and returns focus to the cell. |

After cropping, choose **Full Image** to see the whole original in its current orientation. A rotation
applies to the whole image even if you made it while looking at a crop.

### Translate Area

The translation lies over the area and takes the keys without bringing OhMyShot forward.

| Key | What it does |
| --- | --- |
| Option *held* | Shows the original under the translation. |
| Command-C | Copies the translation; it stays open. |
| Return | Opens the area in the OCR panel, translated. |
| Escape | Closes the translation. |

### Live Translate

Press the **Live Translate** shortcut (or choose it from the menu bar), then drag over the part you want to read.
For video subtitles, select just the subtitle strip. **Space** selects a window instead; **F** watches the whole
display under the pointer. **Escape** cancels without translating anything.

Scroll or turn the page without selecting again. While you scroll the watched content, the old translations
disappear instead of covering text that has moved. After the scroll and its momentum stop, Live Translate
reads the page you landed on. A video playing behind a selected subtitle strip doesn't count as a scroll.
The toolbar lets you replace text in place or show translations
beside it, change the area, window, or target language, and **Copy Translation** in reading order. You can also
refresh, pause, or include the overlay in recordings. Press the Live Translate shortcut again to stop.
While paused, you can choose a different area or window. Refresh stays unavailable until you choose
**Resume**. If macOS needs a language pack, start its download from the translation control.

## Pick Color

| Key | What it does |
| --- | --- |
| Click, Return, C | Copies the color under the crosshair and closes. |
| Option-click, Option-Return, Option-C | Opens the color card, with the color in every notation. |
| Tab, Shift-Tab | Cycle forward or backward through color notations in the picker. Return or C copies the current notation. |
| Arrows | Move the crosshair a pixel, ten with Shift. The keys follow the crosshair onto another display. |
| ? | Shows these keys. |
| Escape | Cancels. |

The color card, when opened from the keyboard: Command-C copies the lead notation, Tab moves through its
chips with Full Keyboard Access, and Escape closes it.

For **Contrast…**, click, Option-click, Return or C to compare the second color. Escape returns to
the color card. Choosing a comparison color leaves the clipboard alone.

## Measure

| Key | What it does |
| --- | --- |
| Command-C | Copies the measurement; the ruler stays. |
| Return | Copies the measurement and closes. |
| F | Keeps a screenshot of the frozen display with the current measurement as editable marks. With nothing measured, nothing is captured. |
| P | Pins the measurement to the screen. |
| Tab, U | Switch between points and pixels. |
| T | Cycles the edge tolerance. |
| `+` (or `=`), `-` | Raise or lower the edge tolerance. |
| C | Copies the color under the crosshair. |
| Arrows | Move the crosshair a pixel, ten with Shift. |
| Command, Shift, Option, or Control *held* | As a drag ends, keeps the box as drawn instead of fitting it. |
| Right-click | Opens a menu to pin the measurement, or only its width or height, and to clear pinned measurements. With nothing to pin or clear, cancels. During a drag, drops the box. |
| ? | Shows these keys. |
| Escape | Cancels. |

Copy, Return, Capture and Pin need a complete measurement. Wait for the edges to settle or keep the
size you drew with a modifier held at release.

Pinned measurements stay over the screen after Measure closes, on every Space and over full-screen apps, and
clicks go through them. Pin as many as you like, on any display; Measure shows them while it is open. With
Measure closed, press its shortcut again to clear them all, and once more to measure. They are never in a
capture.

See [measurement-snapping.md](measurement-snapping.md) for how boxes fit.

## Record Screen

Choosing is the capture overlay's: drag an area, click for the whole display, Space or W for a window. Once
the area is framed, Return (or a double-click inside) records and Escape ends an adjustment, then cancels.
For window and full-screen recordings, choose a resolution cap (Original, 4K, 1440p, 1080p, or 720p) or a target
file size on the recording bar. During the countdown, click inside the countdown circle to skip the remaining
seconds and start immediately, or click the `×` badge or press Escape to cancel. Either the Record Screen
or Record Audio shortcut cancels a countdown or stops an active recording. Right-click the timer for recording
controls and the full **OhMyShot** submenu. Option-click the timer to open your usual launcher without stopping.
By default a click stops the recording or opens the controls while paused. In Settings › Recording & Replay ›
While recording, turn on **Click the timer to open the OhMyShot menu** to use a single click for the launcher.
Stop Recording remains in the controls and the launcher.

### Live captions

1. In **Settings › Recording & Replay › Live Captions**, turn on **Caption recorded audio** and open
   **Caption Settings…**. Choose the spoken language and, optionally, a language to translate to. Use the
   download buttons there if a speech or translation language is missing. Macs using the earlier speech
   recognizer may ask you to allow Speech Recognition. Only on-device recognition is used.
2. Choose a font, size, position, background and opacity. **Preview on Screen** shows a sample you can drag
   and resize without recording. You can also move and resize the captions during a recording.
3. Choose a matching audio source on the recording bar. **Automatic** uses the microphone when enabled,
   otherwise computer audio. Selecting a source for captions never turns it on for recording. Muting the
   microphone silences its input to speech recognition. Pauses are removed from caption times.
4. **Include captions in the video** draws the finished words into the movie after Stop. Leave it off to
   see captions only on your Mac. **Offer to save an SRT file after recording** lets you choose where to save
   a separate subtitle file, including for audio-only recordings. Both options start off.

Availability depends on the languages installed on the Mac. For example, choose Japanese as the spoken
language and English as the translation target, or reverse the two to translate English into Japanese.
When translation is unavailable, captions fall back to the spoken language. Changes in Settings apply to the
next take. GIFs have no audio. A recovered draft does not restore an unfinished live transcript.

### Continue a recording

Right-click an MP4 or MOV thumbnail in Quick Access and choose **Continue Recording…**. Choose the next area,
display or window, check the audio sources and press Return. Stop as usual. OhMyShot creates a new MP4 with
both parts in order. It keeps the first movie unchanged and fits the new take inside the first frame. A segment
without audio stays silent. GIF and audio-only thumbnails do not offer this action.

The combined video stays local even when automatic upload is enabled. Choose Upload on the new card to share it.
If the first movie changes or combining fails, the next take is kept separately. Canceling the picker or countdown
leaves the first movie untouched. Continue uses Video for this take without changing the default recording format.
If you save subtitles, the SRT contains the new take's speech at its position in the combined video.
When the take is kept separately, its subtitles start on its own timeline.

## Instant Replay

On macOS 15 or later, enable Instant Replay in Settings › Recording & Replay. **Buffer length** and **Quick save length**
each default to 30 seconds. The buffer can hold 15 seconds to 5 minutes. Set the Quick Save Replay shortcut
in the replay panel to save the most recent part, up to the time available. The menu bar’s Quick Save Replay
command uses the same length. The [URL command, Shortcuts action, and Raycast command](automation.md#instant-replay)
save the full available buffer for each active display.

Changing a display, reducing the buffer or restarting an input can discard existing footage. Save
the clip first or cancel the change to keep the current buffer. A microphone choice made in recording
setup takes effect when you start the recording. **Save Replay** becomes available after the first frame.

## Scrolling Capture

Once the area is framed, Return (or a double-click inside) starts and Escape cancels. While it runs, the
app being scrolled receives normal keystrokes. Press the Scrolling Capture shortcut again, including a
custom shortcut you used to start it, or click Done to finish.
Escape, a click, or scrolling by hand pauses Auto-scroll. Once a picture exists, choose Cancel twice within
three seconds to discard it. Either the preview or the menu bar can handle either press. Done still keeps
the picture after the first press. Before the first picture, a single Cancel ends the capture.
Choosing a second scrolling area in All-In-One leaves the first one running.

## Annotate Area (in place)

Before an area is chosen, the capture overlay's keys. Once it is marked up in place:

| Key | What it does |
| --- | --- |
| Tool keys | As in the editor, for the tools the in-place toolbar offers. |
| Option-Tab | Opens the tools menu from the canvas. |
| Delete | Deletes the selected marks. |
| Arrows | Move the selected marks a point, ten with Shift. |
| Command-Z, Shift-Command-Z | Undo, redo. |
| Command-E | Opens the marked area in the editor, to zoom, crop, or set a background. |
| Command-C | Copies the area and finishes, as Return does. |
| Command-S | Saves the marked area to the export folder. |
| Shift-Command-B | Toggle the screenshot background for this area only. Available when a background preset is selected. |
| Shift-Command-P | Pins the marked area over the selection. |
| Shift-Command-U | Uploads the marked area to the default destination, when one is set up. |
| Return, Enter | Copy the area and finish when no mark or text edit is taking Return. |
| Space *held* | Drag inside the selection to move it. |
| Double-click inside | With Select active and no marks yet, copies the area and finishes. Once it has marks, a double-click stays in the canvas (for example, to edit a text mark); use Return or Copy to finish. |
| Escape | Ends an adjustment, then puts the tool down, then cancels. |

The tool keys, Command-C, and Command-S are the defaults: Settings › Shortcuts › Annotation Editor changes them
here as in the editor, and can give Space an action (see below).

Use **Screenshot background** on the toolbar to leave the preset off for this screenshot. The corner radius and
shadow under a drawing tool apply to the mark itself. Your preset stays selected for the next capture.

Use **Move Controls to Top** or **Move Controls to Bottom** to uncover a corner. The toolbar and
style controls move together. On a narrow display use the paging arrows to reach more tools.
Copy and Cancel stay visible. An older custom Shift-Command-B assignment still works in the editor
and in place when no background preset applies.

A window chosen to mark up (Space or W, then a click, or Tab and Return; Shift-click for several) is kept as a capture
of it is, its shadow and clear corners and all, unless the selection is moved or resized first: Return, Command-C,
Command-S, Shift-Command-P, Shift-Command-U, and Command-E all take that picture.

## Annotation editor

These are the defaults. In Settings › Shortcuts › Annotation Editor, the tools, Pick Color from Canvas, Smaller and
Larger, Copy, and Save can be given other keys, a single key or one with Command or Control, in place as in the
editor's window; Restore Defaults puts them back. Tooltips and the tool rail's right-click menu show the keys in
use. Space can be given too, on its own or with Command or Control: on its own, the action happens when you let go
of Space, unless you clicked, dragged, scrolled, or zoomed while holding it, so Space held for a drag still moves
around the picture (in place, the selection). Return, Escape, Tab, Delete, the arrows, 1 to 9, Q, and the editor's
other Command keys can't be given away: Settings says what the editor uses the key for instead. The menu bar's
Command-C and Command-S still copy and save unless they are given to another of the editor's actions.

| Key | Tool |
| --- | --- |
| V | Select |
| A | Arrow |
| L | Line |
| R | Rectangle |
| O | Ellipse |
| P | Pen |
| H | Highlighter (hold Command to draw freely over text) |
| M | Highlight Box |
| T | Text |
| N | Counter |
| B | Redact |
| S | Spotlight |
| Z | Magnifier |
| C | Crop |
| G | Background |
| I | Picks a color from the picture |

A right-click on the tool rail or Option-Tab on the canvas lists the tools and their keys.

Click a suggested redaction or choose **Redact All** to use the method, color and strength shown.
Suggestions remain until redactions cover the entire visible text box. For sensitive information,
use an opaque solid fill and inspect the flattened image before sharing it.

A tool that is put down after one mark (Arrow, Line, Rectangle, Ellipse, Highlight Box, Text, Spotlight, Magnifier)
stays in hand after a double-click on its chip, which then carries a ring; its tooltip says so. A click on the chip,
another tool, or Escape puts it down. The same holds in place. With Settings › Capture Setup › Mark Up › Keep tools in hand
on, each stays in hand, ring and all, as soon as it is picked up, and its tooltip leaves the double-click out.

| Key | What it does |
| --- | --- |
| Return, Enter | Copies the picture and closes, when nothing else takes Return: it opens a selected text mark, applies a crop, and leaves Background. |
| Command-Return | With a drawing tool active and nothing selected, inserts a mark at the placement cursor or the center of the visible picture. To position it first, choose the tool by its key, move the cursor with arrows (ten points with Shift), then press Return. |
| 1–9 | With a mark selected or a tool in hand, choose the style capsule's colors in order. |
| `[`, `]` | With a mark selected or a tool in hand, one size down or up: a line's width, or a text's type size. |
| Command-C | Copies the picture. |
| Option-Command-C | Copies the selected marks to paste into another editor. |
| Command-S | Saves an image to the export folder. In an open project the command is **Export Image**. |
| Shift-Command-S | Saves an image where you choose. In an open project the command is **Export Image As…**. |
| Option-Shift-Command-S | Saves a copy as a project, with its marks still editable. |
| Command-P | Prints. |
| Shift-Command-P, Shift-Command-U | Pin to Screen, Upload to the default destination. |
| Command-Z, Shift-Command-Z | Undo, redo. |
| Delete | Deletes the selected marks. |
| Arrows | Move the selected marks a point, ten with Shift. |
| Command-D | Duplicates the selected marks. |
| Shift-Command-`]`, Shift-Command-`[` | Bring the selected marks to the front, send them to the back. |
| Command-V | Pastes an image as a mark. |
| Command-`=`, Command-`-`, Command-0, Command-1 | Zoom in, zoom out, zoom to fit, actual size. |
| Option-Command-I | Image Size. |
| Command-L, Command-R | Rotate left, rotate right. |
| Space *held* | Drag to move around the picture. Given an action in Settings, Space pressed and let go with no click, scroll, or zoom in between does that action. |
| Escape | Backs out one step per press. It finishes text, cancels a drag, resets or leaves Crop, leaves Background, clears the selection, or puts down a tool chosen since opening. With nothing left to cancel, it closes the window like Command-W. |

Turn on **Settings › Capture Setup › Mark Up › Close after Copy or Save** to close the editor after a successful
Copy, Save, or Save As. This setting is off by default. Cancelling, an error, or further edits keep the window
open. **Copy Without Closing** and **Save a Copy as Project…** always leave it open.

With **Copy and Save replace the saved copy** on, the Copy shortcut (Command-C by default) and Save (Command-S)
both save the edited screenshot and copy it. The editor updates the last ordinary save only when the file is
unchanged, uses the same format and remains in the current export folder. Otherwise it saves a new copy.
If another app takes the clipboard during the save, its copy stays there and the editor remains open.
This option starts off. Return, Copy & Close, Copy Without Closing, Save As and open projects work as before.

In an open `.ohmyshot` project, **Save Project** writes editable changes to the project. Exporting an
image leaves those changes unsaved. If you edit during a save, the newer changes remain unsaved.

## Quick Access card

Click a card’s picture to give it the keyboard. You can assign a different action to that click in
Settings › Quick Access › Customize Buttons…. Close, deletion and direct uploads keep their own controls.
The Control Quick Access shortcut in Settings › Shortcuts always gives the card the keyboard. The app in front stays in front. Toss a card toward its screen edge to close it. Drag inward,
vertically or onto another display to drag the file. If you moved the stack away from the edge, a drag in
either direction takes the file. Cards awaiting recording recovery or a failed save also keep file dragging
in every direction, as do unsaved cards with Capture History off.

| Key | What it does |
| --- | --- |
| Command-C | Copy |
| Option-Command-C | Copy and keep the card open |
| Shift-Command-C | Copy Text |
| Command-S, Shift-Command-S | Save, Save As |
| Option-Command-S | Save All |
| Command-E | Annotate (Edit or Play for a recording) |
| Command-O | Open |
| Space | Quick Look; Space or Escape closes it |
| Shift-Command-T | Recognize Text |
| Shift-Command-P | Pin to Screen |
| Command-P | Print |
| Shift-Command-U | Upload to the default destination |
| Command-L, Command-R | Rotate left, rotate right |
| Command-Delete | Move to Trash (Delete alone does nothing) |
| Command-Z | Restores a removed card during the configured Undo interval of 2 or 5 seconds. Undo can be turned off in Quick Access settings. |
| Arrows | Up or Left to an older card, Down or Right to a newer one |
| Escape | Closes More Captures when it is open; otherwise hands the keys back to the app in front, and the card stays |
| Command-W | Close the card and hand the keys back |
| Option-Command-W | Close All |

A button left off the card in Settings › Quick Access › Customize Buttons… keeps its key. AirDrop and Share… have none.

While Undo is available, **Undo Capture Deletion** in the menu bar works even after you close the cards
or the History window. A manual save receipt includes **Show in Finder**. If the saved file moved or
changed, choose Save As to create a new copy.

With History and Quick Access off, **Unsaved Screenshots…** brings a failed manual copy back to the
keyboard. Choose **Copy Again** or **Save As…**. Canceling Save As keeps the image. Escape opens a
discard confirmation, where Return or Escape keeps the image available.

## Pins

A pin takes the keys when clicked; a new pin never does.

| Key | What it does |
| --- | --- |
| Command-`=`, Command-`-` | Zoom in or out around the center. |
| Command-0 | Actual size. |
| Arrows | Move the pin a point, ten with Shift. |
| Command-C | Copies the selected text, else the picture, the text, or the hex. |
| Command-A | Selects all visible text. In a shortened preview, use **Copy All Text** for the complete pin. |
| Command-S, Shift-Command-S, Command-P | Save, Save As, Print (pictures). |
| Command-E, Shift-Command-T | Annotate, Recognize Text (pictures). |
| Command-L, Command-R | Rotate left, rotate right (pictures). |
| Option-Command-G | Open Move to Group for the focused pin. Use the arrows and Return to move it, create a group, or manage its current group. Escape closes the menu. |
| Shift-Command-L | Locks the pin, so clicks go through it; unlock it from the lock on the pin or from the menu bar. |
| Option-scroll | Sets the opacity. |
| Middle click | Closes the pin. |
| Escape | Clears a text selection, then closes the pin. |
| Command-W | Closes the pin. |
| Option-Command-W | Closes all pins. |

In the menu bar, Pins lists the groups, including those with hidden or locked pins. Open a group to hide, show,
rename, or delete it. Deleting a group moves its pins to Ungrouped. Hide or Show Pins and its global shortcut
preserve each group’s visibility. Hidden groups stay out of captures. When pins are set to return after relaunch,
groups come back with them. Closing the last pin clears the saved list.

## Capture History

Select two or more screenshots to **Copy Combined Text** from the bar or context menu. The local reader
uses grid order and separates pages with a blank line. Missing pages are listed before a partial copy.
Retry a failed page or cancel to leave the clipboard alone. If you copy something else, the batch yields to it.

**Export as PDF…** can add a searchable text layer. The option starts off each time. Recognition uses the
final image for each page, including cropping and scaling. Lines touching a known redaction may be omitted
to keep covered words out of searches. Use the image-only option when you don't need searchable text.

| Key | What it does |
| --- | --- |
| Click, Command-click, Shift-click, Command-A | Select as in Finder. |
| Arrows | Move a single selection. |
| Return | Restores the selected captures to Quick Access. |
| Space | Quick Look. |
| Double-click, Command-E | Open in the editor (a recording in its window). |
| Command-O | Opens in the default app. |
| Command-C | Copies the selected captures. |
| Command-S, Shift-Command-S | Saves the selected captures; Save As for one. |
| Command-P, Shift-Command-P | Prints one selected screenshot, or pins it to the screen. |
| Period | Adds the selected captures to Favorites, or takes them out. |
| Escape | Brings a selection of several back to one capture. |
| Command-Delete | Moves to the Trash (several ask first). |
| Command-F | Goes to the search field; Return there selects the first capture found, Escape clears it. |

### Compare Screenshots

Select exactly two screenshots, then choose **Compare Selected Screenshots…** from the selection bar or the
shortcut menu. A and B follow the order in the grid. They share the same top-left corner, zoom, and
pan position. The labels show each image’s pixel dimensions and its capture scale, when known.
Smaller images leave the extra space blank. If either screenshot changes or disappears, the comparison
closes so you can select the current versions again.

| Key | What it does |
| --- | --- |
| Space *held* | Shows the other image until you release Space or switch windows. |
| A, B | Shows that screenshot. Clicking A or B does the same. |
| X | Swaps the images assigned to A and B. |
| Arrows | Pans both images. Hold Shift for larger steps. You can also drag or scroll. |
| Command-Plus, Command-Minus | Zooms in or out. Pinching zooms around the pointer. |
| Command-0 | Fits both images in the window. |
| Command-1 | Shows one source pixel per display pixel. |
| Escape | Closes the comparison. |

## Studio

In a Studio recording window, the timeline shortcuts work when you aren’t editing text. A focused mask,
timeline segment, or inspector control takes its own arrow keys.

| Key | What it does |
| --- | --- |
| Space | Plays or pauses. |
| J, K, L | Play backward, pause, and play forward. L again plays at 2×, then 4×; J again plays backward faster where the movie allows. A badge by the transport shows the speed. |
| Comma, Period | Step one frame back or forward. |
| Left Arrow, Right Arrow | Move the playhead; with Shift, a longer step. |
| Option-Left Arrow, Option-Right Arrow | Choose the previous or next edit. |
| I, O | Mark the start or end of a range. |
| Command-B | Splits the clip at the playhead if both parts retain at least 50 ms of source material. Exact joins cannot be split again. |
| Delete | Removes the range or the edit chosen, while the timeline has the keys (a click on it gives them) or nothing else has them; with an inspector control focused, Delete is that control's. |
| Command-`=`, Command-`-`, Command-0 | Zoom the timeline in, zoom it out, or fit it to the window again. |
| Escape | Clears what is chosen on the timeline; while exporting, cancels the export. |

A double-click on an empty part of the zoom lane adds a zoom there, as **Add Zoom** does at the playhead.
If a clip is too short for the requested transition, the inspector shows its effective duration.

**Redactions:** choose **Add Redaction** in the inspector, then focus the mask in the paused preview to edit
its position, or its segment on the Redaction timeline to edit when it appears. Once a redaction is no longer
chosen (Escape, Option-arrow, or a click elsewhere), the arrow keys move the playhead again.

| Where the keyboard focus is | Key | What it does |
|---|---|---|
| Mask body or corner | Arrows, Shift-Arrows | Move the mask body, or resize from the focused corner. Each press moves 0.5% of the source width or height, or 5% with Shift. |
| Redaction segment | Left, Right | Move the entire interval one frame earlier or later. |
| Redaction segment | Command-Left, Command-Right | Move the start by one frame, leaving the end in place. Control-Left and Control-Right do the same where macOS doesn’t keep them for changing Spaces. |
| Redaction segment | Shift-Left, Shift-Right | Move the end by one frame, leaving the start in place. |
| Mask body, corner, or redaction segment | Delete | Remove the mask. |

## Draw on Screen

1 to 9 choose a tool, `[` and `]` step line width, T turns Click Through on, Delete clears (Command-Delete too, as in Guides & Layout), Command-Z undoes, Shift-Command-Z redoes, and Escape stops. While text is being typed, Return or Escape finishes it and keeps it, as in the editor; the next Escape stops.

With Click Through on, clicks and keys go to the apps under the drawings, so none of these keys answers, T and Escape included: a note under the toolbar says so. Pick a tool in the toolbar, or click Click Through again, to draw again.

## Guides & Layout

| Key | What it does |
| --- | --- |
| 1, 2, 3, 4 | Choose Move Guides, Horizontal Guide, Vertical Guide, or Crosshair Guides. |
| Option *held* | While adding a horizontal or vertical guide, flips its orientation on the fly. While dragging, disables grid snapping for pixel precision. |
| Shift *held* | While placing or dragging a guide, snaps to the active grid spacing (or 8 pt). |
| Space, Return | Places a guide at the preview line position. |
| Arrows | Nudge the selected guide (or preview line) 1 pt, 10 pt with Shift, or 1 physical pixel with Option. |
| Tab, Shift-Tab | Select the next or previous guide on the display. |
| O | Flips the selected guide's orientation, or toggles Horizontal ↔ Vertical placement mode. |
| G | Toggles the Layout / Grid overlay on or off. |
| L | Toggles coordinate labels and inter-guide spacing readouts. |
| S | Toggles Snap to Grid. |
| D | Toggles solid or dashed guide style. |
| `[`, `]` | Step guide line width (Hairline 1 px, Thin 1 pt, Medium 2 pt). |
| U | Switches readings between points (`pt`) and pixels (`px`). |
| T | Turns Click Through on: clicks and keys reach the apps underneath while guides stay visible. None of the keys here answers until a tool is picked in the toolbar, or Click Through is clicked again; a note under the toolbar says so. |
| Command-D | Duplicates the selected guide. |
| Delete | Deletes the selected guide. Dragging a guide to a screen edge also deletes it. |
| Command-Delete | Clears all guides. |
| Command-Z, Shift-Command-Z | Undo, redo. |
| Escape | Dismisses the Layout popover if open, otherwise hides Guides & Layout (keeping your guides for next time). |

## Self-Timer

While choosing what to capture, **D** cycles the delay. **1–5** choose the first through fifth delay chips
(normally 2, 3, 5, 10, and 15 seconds). A custom delay from Settings appears in sorted order; **6** reaches
the sixth chip if present. This changes only the current capture. Once the countdown starts, press **Escape**,
click the countdown disc, or press the shortcut that started it again to cancel without taking a screenshot.
