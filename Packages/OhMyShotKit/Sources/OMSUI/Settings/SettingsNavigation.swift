import AppKit
import OMSCore
import SwiftUI

extension SettingsTab {
    /// The tile behind the pane's symbol in the sidebar, in a system color as System Settings has them.
    var tint: Color {
        switch self {
        case .general: .gray
        case .capture: .blue
        case .screenshots: .purple
        case .quickAccess: .orange
        case .recording: .red
        case .text: .green
        case .tools: .indigo
        case .sharing: .cyan
        case .shortcuts: .gray
        case .automation: .green
        case .permissions: .blue
        case .about: .teal
        }
    }

    private var captureSearchRows: [SettingsSearchRow] {
        [
            SettingsSearchRow(String(localized: "On Screen", bundle: .module), terms: [
                String(localized: "Freeze the screen", bundle: .module),
                String(localized: "Show the pointer in screenshots", bundle: .module),
                String(localized: "Hide desktop icons while capturing", bundle: .module),
            ], keywords: String(localized: "SEARCH_KEYWORDS_CAPTURE_DISPLAY", defaultValue: "cursor, mouse, desktop icons", bundle: .module)),
            SettingsSearchRow(String(localized: "Selecting", bundle: .module), terms: [
                String(localized: "Shift keeps", bundle: .module),
                String(localized: "A square", bundle: .module),
                String(localized: "Snap to windows and panels", bundle: .module),
                String(localized: "Snap the selection to text", bundle: .module),
                String(localized: "Find QR codes and barcodes", bundle: .module),
            ], keywords: String(localized: "SEARCH_KEYWORDS_SELECTING", defaultValue: "aspect ratio, ratio, scan code", bundle: .module)),
            SettingsSearchRow(String(localized: "Previous Selection", bundle: .module), terms: [
                String(localized: "All-In-One remembers the last area", bundle: .module),
                String(localized: "Capture Area remembers Area or Window", bundle: .module),
            ]),
            SettingsSearchRow(String(localized: "All-In-One", bundle: .module), terms: [
                String(localized: "Go straight to Mark Up", bundle: .module),
                String(localized: "Customize Toolbar…", bundle: .module),
                String(localized: "All-In-One Toolbar", bundle: .module),
            ], keywords: String(localized: "SEARCH_KEYWORDS_ALL_IN_ONE", defaultValue: "toolbar, buttons, modes, reorder, rearrange, copy and close, copy & close", bundle: .module)),
            SettingsSearchRow(String(localized: "Magnifier", bundle: .module), terms: [
                String(localized: "Size", bundle: .module),
            ], keywords: String(localized: "SEARCH_KEYWORDS_MAGNIFIER", defaultValue: "loupe, zoom, lens, pixel", bundle: .module)),
            SettingsSearchRow(String(localized: "Magnifier Style", bundle: .module), terms: [
                String(localized: "Size", bundle: .module),
                String(localized: "Position", bundle: .module),
                String(localized: "Zoom", bundle: .module),
                String(localized: "Border", bundle: .module),
                String(localized: "Cross or grid", bundle: .module),
                String(localized: "Position and color", bundle: .module),
            ]),
            SettingsSearchRow(String(localized: "Guide Lines", bundle: .module), terms: [
                String(localized: "Magnifier with ⌘", bundle: .module),
            ]),
            SettingsSearchRow(String(localized: "Shortcut Hints", bundle: .module), keywords: String(
                localized: "SEARCH_KEYWORDS_SHORTCUT_HINTS",
                defaultValue: "keys, keyboard, cheat sheet, key list, question mark, tips, overlay hints",
                bundle: .module
            )),
            SettingsSearchRow(String(localized: "Self-Timer", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_SELF_TIMER", defaultValue: "timer, delay, delayed capture, countdown, wait", bundle: .module)),
            SettingsSearchRow(String(localized: "Windows", bundle: .module), terms: [
                String(localized: "Include window shadow", bundle: .module),
                String(localized: "Background around windows", bundle: .module),
                String(localized: "Screenshot background", bundle: .module),
                String(localized: "Transparent background", bundle: .module),
                String(localized: "Desktop wallpaper", bundle: .module),
                String(localized: "All-In-One captures a window in one click", bundle: .module),
            ], keywords: String(localized: "SEARCH_KEYWORDS_WINDOWS", defaultValue: "window screenshot, drop shadow, padding, no background", bundle: .module)),
            SettingsSearchRow(String(localized: "Mark Up", bundle: .module), terms: [
                String(localized: "Start with", bundle: .module),
                String(localized: "Last tool used", bundle: .module),
                String(localized: "Keep tools in hand", bundle: .module),
                String(localized: "Close after Copy or Save", bundle: .module),
                String(localized: "Copy and Save replace the saved copy", bundle: .module),
            ], keywords: String(
                localized: "SEARCH_KEYWORDS_MARK_UP",
                defaultValue: "annotate, annotation, default tool, first tool, starting tool, continuous, sticky tool, keep tool selected, lock tool, repeat",
                bundle: .module
            )),
        ]
    }

    /// The rows of the pane as a search finds them: each row's title, where a search for it lands, the names of its
    /// controls and choices, and the words people type for it that the pane doesn't show.
    var searchRows: [SettingsSearchRow] {
        switch self {
        case .general:
            [
                SettingsSearchRow(String(localized: "Language", bundle: .module), terms: [
                    String(localized: "System default", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_LANGUAGE", defaultValue: "locale, interface language, display language", bundle: .module)),
                SettingsSearchRow(String(localized: "Startup", bundle: .module), terms: [
                    String(localized: "Launch at login", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_STARTUP", defaultValue: "login item, open at login, start automatically, autostart", bundle: .module)),
                SettingsSearchRow(String(localized: "Updates", bundle: .module), terms: [
                    String(localized: "Check for updates automatically", bundle: .module),
                    String(localized: "Check Now", bundle: .module),
                    String(localized: "Show Update…", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_UPDATES", defaultValue: "upgrade, new version, latest version, release notes", bundle: .module)),
                SettingsSearchRow(String(localized: "Menu bar", bundle: .module), terms: [
                    String(localized: "Show icon", bundle: .module),
                    String(localized: "Customize…", bundle: .module),
                    String(localized: "Customize Menu Bar", bundle: .module),
                    String(localized: "Cards", bundle: .module),
                    String(localized: "Compact List", bundle: .module),
                    String(localized: "Native Menu", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_MENU_BAR", defaultValue: "status bar, menubar, tray, hide icon, tiles, list view, reorder, rearrange, declutter", bundle: .module)),
                SettingsSearchRow(String(localized: "Appearance", bundle: .module), terms: [
                    String(localized: "Liquid Glass background", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_APPEARANCE", defaultValue: "glass, translucent, transparent, transparency, see-through, blur, frosted, theme", bundle: .module)),
                SettingsSearchRow(String(localized: "Sound", bundle: .module), terms: [
                    String(localized: "Play sounds", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_SOUND", defaultValue: "shutter sound, mute, silent", bundle: .module)),
                SettingsSearchRow(String(localized: "Save to", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_SAVE_TO", defaultValue: "folder, location, directory, path, desktop, export, save folder, save location, screenshot folder, recording folder", bundle: .module)),
                SettingsSearchRow(String(localized: "Keep captures", bundle: .module), terms: [
                    String(localized: "Open Capture History", bundle: .module),
                    String(localized: "Keep Forever", bundle: .module),
                ] + HistoryRetention.allCases.map(\.title), keywords: String(localized: "SEARCH_KEYWORDS_KEEP_CAPTURES", defaultValue: "retention, history, delete old captures, expire, disk space", bundle: .module)),
                SettingsSearchRow(String(localized: "Deleting", bundle: .module), terms: [
                    String(localized: "Delete captures immediately", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_DELETING", defaultValue: "trash, permanently, erase, remove, skip the trash, delete forever", bundle: .module)),
                SettingsSearchRow(String(localized: "Usage Data", bundle: .module), terms: [
                    String(localized: "Send optional usage data", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_USAGE_DATA", defaultValue: "telemetry, analytics, statistics, privacy", bundle: .module)),
                SettingsSearchRow(String(localized: "Getting Started", bundle: .module), terms: [
                    String(localized: "Show the Getting Started Guide…", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_GETTING_STARTED", defaultValue: "onboarding, tutorial, guide, welcome, help", bundle: .module)),
                SettingsSearchRow(String(localized: "Reset", bundle: .module), terms: [
                    String(localized: "Reset to Default Settings…", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_RESET", defaultValue: "defaults, factory settings, restore", bundle: .module)),
            ]
        case .capture: captureSearchRows
        case .screenshots:
            [
                SettingsSearchRow(String(localized: "After screenshot", bundle: .module), terms: [
                    String(localized: "Copy", bundle: .module),
                    String(localized: "Quick Access", bundle: .module),
                    String(localized: "Save", bundle: .module),
                    String(localized: "Upload", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_AFTER_SCREENSHOT", defaultValue: "clipboard, auto save, automatically", bundle: .module)),
                SettingsSearchRow(String(localized: "Background", bundle: .module), terms: [
                    String(localized: "Rounded corners and shadow", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_BACKGROUND", defaultValue: "padding, backdrop, gradient, beautify, frame", bundle: .module)),
                SettingsSearchRow(String(localized: "Hide", bundle: .module), terms: [
                    String(localized: "Menu bar", bundle: .module),
                    String(localized: "Dock", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_HIDE_CHROME", defaultValue: "hide menu bar, hide dock, clean desktop, status bar, taskbar", bundle: .module)),
                SettingsSearchRow(String(localized: "Format", bundle: .module), terms: [
                    String(localized: "Quality", bundle: .module),
                    "PNG",
                    "JPEG",
                    "HEIC",
                ], keywords: String(localized: "SEARCH_KEYWORDS_FORMAT", defaultValue: "JPG, file type, image format, compression, screenshot format", bundle: .module)),
                SettingsSearchRow(String(localized: "Pictures", bundle: .module), terms: [
                    String(localized: "Save Retina screenshots at 1×", bundle: .module),
                    String(localized: "Convert to sRGB", bundle: .module),
                    String(localized: "Add a 1 px border", bundle: .module),
                    String(localized: "Add a watermark", bundle: .module),
                    String(localized: "Watermark text", bundle: .module),
                    String(localized: "Tone", bundle: .module),
                    String(localized: "Opacity", bundle: .module),
                    String(localized: "Size", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_PICTURES", defaultValue: "resolution, 2x, HiDPI, color profile, color space, outline", bundle: .module)),
                SettingsSearchRow(String(localized: "File name", bundle: .module), terms: [
                    String(localized: "Ask for a name when saving", bundle: .module),
                    String(localized: "Edit as Text", bundle: .module),
                    String(localized: "Restore Default", bundle: .module),
                    String(localized: "Reset Counter", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_FILE_NAME", defaultValue: "filename, naming, pattern, template, date, counter", bundle: .module)),
                SettingsSearchRow(String(localized: "Clipboard", bundle: .module), terms: [
                    String(localized: "Picture only", bundle: .module),
                    String(localized: "File and picture", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CLIPBOARD", defaultValue: "paste, pasteboard, copy as file", bundle: .module)),
            ]
        case .quickAccess:
            [
                SettingsSearchRow(String(localized: "Position", bundle: .module), terms: [
                    String(localized: "Bottom Left", bundle: .module),
                    String(localized: "Bottom Right", bundle: .module),
                    String(localized: "Top Left", bundle: .module),
                    String(localized: "Top Right", bundle: .module),
                    String(localized: "Move and resize the cards", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_QUICK_ACCESS_POSITION", defaultValue: "corner, placement, overlay, thumbnail", bundle: .module)),
                SettingsSearchRow(String(localized: "Size", bundle: .module), terms: [
                    String(localized: "Small", bundle: .module),
                    String(localized: "Medium", bundle: .module),
                    String(localized: "Large", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_QUICK_ACCESS_SIZE", defaultValue: "card size, bigger, smaller", bundle: .module)),
                SettingsSearchRow(String(localized: "Buttons", bundle: .module), terms: [
                    String(localized: "Customize Buttons…", bundle: .module),
                    String(localized: "Card Buttons", bundle: .module),
                    String(localized: "Click on Picture", bundle: .module),
                    String(localized: "Button Size", bundle: .module),
                    String(localized: "Button Color", bundle: .module),
                    String(localized: "Button Background", bundle: .module),
                    String(localized: "AirDrop", bundle: .module),
                    String(localized: "Share…", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_QUICK_ACCESS_BUTTONS", defaultValue: "card buttons, reorder, rearrange, hide buttons, share, sharing, airdrop", bundle: .module)),
                SettingsSearchRow(String(localized: "Display", bundle: .module), terms: [
                    String(localized: "Show on the display with the pointer", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_QUICK_ACCESS_DISPLAY", defaultValue: "monitor, screen, multiple displays, external display", bundle: .module)),
                SettingsSearchRow(String(localized: "Auto-hide", bundle: .module), terms: [
                    String(localized: "Automatically hide at screen edge", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_QUICK_ACCESS_AUTO_HIDE", defaultValue: "edge, tuck, dock, peek, slide, auto hide, hide at edge", bundle: .module)),
                SettingsSearchRow(String(localized: "Close cards", bundle: .module), terms: [
                    String(localized: "Save and close", bundle: .module),
                    String(localized: "Close card after action", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CLOSE_CARDS", defaultValue: "auto close, dismiss, timeout, hide automatically", bundle: .module)),
                SettingsSearchRow(String(localized: "Undo after deleting", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_UNDO_AFTER_DELETING", defaultValue: "undo, delete, trash, restore, grace period", bundle: .module)),
            ]
        case .recording:
            [
                SettingsSearchRow(String(localized: "Countdown", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_COUNTDOWN", defaultValue: "delay, timer, wait", bundle: .module)),
                SettingsSearchRow(String(localized: "While recording", bundle: .module), terms: [
                    String(localized: "Show controls", bundle: .module),
                    String(localized: "Click the timer to open the OhMyShot menu", bundle: .module),
                    String(localized: "Show the pointer", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_WHILE_RECORDING", defaultValue: "cursor, mouse, toolbar, stop button", bundle: .module)),
                SettingsSearchRow(String(localized: "Hide", bundle: .module), terms: [
                    String(localized: "Menu bar", bundle: .module),
                    String(localized: "Dock", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_HIDE_CHROME", defaultValue: "hide menu bar, hide dock, clean desktop, status bar, taskbar", bundle: .module)),
                SettingsSearchRow(String(localized: "Recorded area", bundle: .module), terms: [
                    String(localized: "Outline", bundle: .module),
                    String(localized: "Dim the rest of the screen", bundle: .module),
                    String(localized: "Red frame", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_RECORDED_AREA", defaultValue: "highlight, border, dim, mask", bundle: .module)),
                SettingsSearchRow(String(localized: "Audio", bundle: .module), terms: [
                    String(localized: "Voice Isolation", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_AUDIO", defaultValue: "microphone, mic, system audio, sound, voice", bundle: .module)),
                SettingsSearchRow(String(localized: "Live Captions", bundle: .module), terms: [
                    String(localized: "Caption recorded audio", bundle: .module),
                    String(localized: "Caption Settings…", bundle: .module),
                    String(localized: "Spoken language", bundle: .module),
                    String(localized: "Translate to", bundle: .module),
                    String(localized: "Font size", bundle: .module),
                    String(localized: "Background opacity", bundle: .module),
                    String(localized: "Include captions in the video", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CAPTIONS", defaultValue: "SRT, subtitles, speech", bundle: .module)),
                SettingsSearchRow(String(localized: "Clicks", bundle: .module), terms: [
                    String(localized: "Accent rings", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CLICKS", defaultValue: "mouse clicks, click highlight, cursor", bundle: .module)),
                SettingsSearchRow(String(localized: "Keystrokes", bundle: .module), terms: [
                    String(localized: "All keys", bundle: .module),
                    String(localized: "Shortcuts only", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_KEYSTROKES", defaultValue: "keyboard, typing, key presses, show keys", bundle: .module)),
                SettingsSearchRow(String(localized: "Studio", bundle: .module), terms: [
                    String(localized: "Keep the keys pressed", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_STUDIO", defaultValue: "keystrokes, key presses, record keys, Input Monitoring", bundle: .module)),
                SettingsSearchRow(String(localized: "Cursor camera", bundle: .module), terms: [
                    String(localized: "Click to zoom", bundle: .module),
                    String(localized: "Follow mouse", bundle: .module),
                    String(localized: "Keep text sharp when zoomed", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CURSOR_CAMERA", defaultValue: "click zoom, 10x, follow cursor, track mouse, sharp text, smooth capture, pan, zoom", bundle: .module)),
                SettingsSearchRow(String(localized: "Frame rate", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_FRAME_RATE", defaultValue: "fps, frames per second, smooth", bundle: .module)),
                SettingsSearchRow(String(localized: "Resolution", bundle: .module), terms: [
                    String(localized: "Original", bundle: .module),
                    String(localized: "4K (2160p)", bundle: .module),
                    "1440p",
                    "1080p",
                    "720p",
                ], keywords: String(localized: "SEARCH_KEYWORDS_RECORDING_RESOLUTION", defaultValue: "size, downscale, 4K, 1080p, 1440p, 720p, full HD, quality", bundle: .module)),
                SettingsSearchRow(String(localized: "Target file size", bundle: .module), terms: [
                    String(localized: "Stop recording automatically when limit is reached", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_TARGET_FILE_SIZE", defaultValue: "file size, MB, size limit, cap, Discord, GitHub, auto stop, size tester", bundle: .module)),
                SettingsSearchRow(String(localized: "Video format", bundle: .module), terms: [
                    String(localized: "HEVC", bundle: .module),
                    "H.264",
                ], keywords: String(localized: "SEARCH_KEYWORDS_VIDEO_FORMAT", defaultValue: "codec, MP4, H.265, compression, video quality", bundle: .module)),
                SettingsSearchRow(String(localized: "GIF", bundle: .module), terms: [
                    String(localized: "GIF frame rate", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_GIF", defaultValue: "animated, animation", bundle: .module)),
                SettingsSearchRow(String(localized: "Instant Replay", bundle: .module), terms: [
                    String(localized: "Keep Instant Replay on", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_INSTANT_REPLAY", defaultValue: "replay, shadowplay, geforce, highlight, clip, last 15 seconds, last 30 seconds, rolling buffer", bundle: .module)),
                SettingsSearchRow(String(localized: "Buffer length", bundle: .module), terms: ReplayDuration.allCases.map(\.localizedTitle),
                                  keywords: String(localized: "SEARCH_KEYWORDS_REPLAY_LENGTH", defaultValue: "replay duration, buffer length, clip length, minutes, seconds", bundle: .module)),
                SettingsSearchRow(String(localized: "Quick save length", bundle: .module), terms: [
                    String(localized: "Quick save shortcut", bundle: .module),
                ]),
                SettingsSearchRow(String(localized: "Replay quality", bundle: .module), terms: [
                    String(localized: "Use HEVC (smaller memory buffer)", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_REPLAY_QUALITY", defaultValue: "replay resolution, replay fps, replay codec, memory", bundle: .module)),
                SettingsSearchRow(String(localized: "Replay audio", bundle: .module), terms: [
                    String(localized: "System and Microphone", bundle: .module),
                    String(localized: "System Only", bundle: .module),
                    String(localized: "Microphone Only", bundle: .module),
                    String(localized: "No Sound", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_REPLAY_AUDIO", defaultValue: "replay sound, replay microphone, replay mic", bundle: .module)),
                SettingsSearchRow(String(localized: "Replay display", bundle: .module), terms: ReplayTargetMode.allCases.map(\.localizedTitle),
                                  keywords: String(localized: "SEARCH_KEYWORDS_REPLAY_DISPLAY", defaultValue: "replay monitor, replay screen, active screen", bundle: .module)),
                SettingsSearchRow(String(localized: "Replay HUD", bundle: .module), terms: [
                    String(localized: "Show toast notification after saving", bundle: .module),
                    String(localized: "Play confirmation sound after saving", bundle: .module),
                    String(localized: "Pause in Low Power Mode", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_REPLAY_HUD", defaultValue: "status indicator, corner badge, overlay, toast, chime, low power", bundle: .module)),
                SettingsSearchRow(String(localized: "After recording", bundle: .module), terms: [
                    String(localized: "Copy", bundle: .module),
                    String(localized: "Quick Access", bundle: .module),
                    String(localized: "Save", bundle: .module),
                    String(localized: "Upload", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_AFTER_RECORDING", defaultValue: "clipboard, auto save, video, movie", bundle: .module)),
            ]
        case .text:
            [
                SettingsSearchRow(String(localized: "Capture Text", bundle: .module), terms: [
                    String(localized: "Open in Recognized Text window", bundle: .module),
                    String(localized: "Animate the selection", bundle: .module),
                    String(localized: "Show the copied text", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_CAPTURE_TEXT", defaultValue: "OCR, text recognition, extract text, copy text, full window, animation, fade, breathing, highlight", bundle: .module)),
                SettingsSearchRow(String(localized: "Text card position", bundle: .module), terms: [
                    String(localized: "Below selection", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_TEXT_CARD_POSITION", defaultValue: "result card, popup, OCR result", bundle: .module)),
                SettingsSearchRow(String(localized: "Close text card", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_CLOSE_TEXT_CARD", defaultValue: "dismiss, timeout, hide, result card", bundle: .module)),
                SettingsSearchRow(String(localized: "Image line breaks", bundle: .module), terms: [
                    String(localized: "Keep line breaks", bundle: .module),
                    String(localized: "Join lines", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_LINE_BREAKS", defaultValue: "newline, paragraph, merge lines, OCR", bundle: .module)),
                SettingsSearchRow(String(localized: "Recognized Text", bundle: .module), terms: [
                    String(localized: "Wrap text to window", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_RECOGNIZED_TEXT", defaultValue: "OCR panel, OCR window, word wrap", bundle: .module)),
                SettingsSearchRow(String(localized: "Recognition languages", bundle: .module), terms: [
                    String(localized: "Automatic", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_RECOGNITION_LANGUAGES", defaultValue: "OCR, languages, Korean, Russian, Arabic, Japanese, Chinese, script, BCP-47", bundle: .module)),
                SettingsSearchRow(String(localized: "Text from apps", bundle: .module), terms: [
                    String(localized: "Use the app’s own characters", bundle: .module),
                    String(localized: "Accessibility", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_TEXT_FROM_APPS", defaultValue: "exact text, characters, app text, AppText", bundle: .module)),
                SettingsSearchRow(String(localized: "Translate into", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_TRANSLATE_INTO", defaultValue: "translation, translate, target language", bundle: .module)),
                SettingsSearchRow(String(localized: "Live Translate", bundle: .module), terms: [
                    String(localized: "Replace original text", bundle: .module),
                    String(localized: "Beside original text", bundle: .module),
                    String(localized: "Show live translations in recordings", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_LIVE_TRANSLATE", defaultValue: "live translation, real-time, manga, Japanese, Chinese, overlay, stream, recording, speech bubble", bundle: .module)),
                SettingsSearchRow(String(localized: "Cloud translation", bundle: .module), terms: [
                    String(localized: "Translation Services", bundle: .module),
                    "DeepL",
                    "Lara Translate",
                ], keywords: String(localized: "SEARCH_KEYWORDS_CLOUD_TRANSLATION", defaultValue: "machine translation, model translation, translate with a model, cloud translate", bundle: .module)),
                SettingsSearchRow(String(localized: "Model packs", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_MODEL_PACKS", defaultValue: "download, model, formula, LaTeX, math, table, VLM, PaddleOCR", bundle: .module)),
                SettingsSearchRow(String(localized: "Download mirror", bundle: .module), terms: [
                    String(localized: "Default (Hugging Face)", bundle: .module),
                    "hf-mirror.com",
                ], keywords: String(localized: "SEARCH_KEYWORDS_DOWNLOAD_MIRROR", defaultValue: "mirror, Hugging Face, hf-mirror, proxy", bundle: .module)),
                SettingsSearchRow(String(localized: "Formula format", bundle: .module), terms: [
                    "$…$",
                    "$$…$$",
                    #"\(…\)"#,
                ], keywords: String(localized: "SEARCH_KEYWORDS_FORMULA_FORMAT", defaultValue: "Plain LaTeX, formula delimiter, math delimiter, dollar", bundle: .module)),
                SettingsSearchRow(String(localized: "Cloud reading", bundle: .module), terms: [
                    String(localized: "API key", bundle: .module),
                    String(localized: "Base URL", bundle: .module),
                    String(localized: "Model", bundle: .module),
                    String(localized: "Cloud AI", bundle: .module),
                    String(localized: "Local AI", bundle: .module),
                    "LM Studio",
                    "Jan",
                    "Osaurus",
                ], keywords: String(localized: "SEARCH_KEYWORDS_CLOUD_READING", defaultValue: "AI, LLM, OpenAI, cloud OCR, GPT, Gemini, Claude, Ollama, Qwen, local model", bundle: .module)),
            ]
        case .tools:
            [
                SettingsSearchRow(String(localized: "Copy colors as", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_COPY_COLORS", defaultValue: "color picker, eyedropper, hex, RGB, HSL, OKLCH, P3", bundle: .module)),
                SettingsSearchRow(String(localized: "Measure in", bundle: .module), terms: [
                    String(localized: "Points", bundle: .module),
                    String(localized: "Pixels", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_MEASURE_IN", defaultValue: "ruler, measure, units", bundle: .module)),
                SettingsSearchRow(String(localized: "Measurement snapping", bundle: .module), terms: [
                    String(localized: "Snap selections to content", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_MEASUREMENT_SNAPPING", defaultValue: "ruler, snap, edges, magnetic", bundle: .module)),
                SettingsSearchRow(String(localized: "Edge tolerance", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_EDGE_TOLERANCE", defaultValue: "ruler, snap sensitivity, threshold", bundle: .module)),
                SettingsSearchRow(String(localized: "Pins", bundle: .module), terms: [
                    String(localized: "Corners", bundle: .module),
                    String(localized: "Shadow", bundle: .module),
                    String(localized: "Border", bundle: .module),
                    String(localized: "Show in screenshots", bundle: .module),
                    String(localized: "Bring pins back after relaunch", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_PINS", defaultValue: "float, always on top, sticky, pinned image", bundle: .module)),
                SettingsSearchRow(String(localized: "Guides & Layout", bundle: .module), terms: [
                    String(localized: "Show in screenshots", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_GUIDES", defaultValue: "redlines, grid, columns, layout overlay, alignment, guides, UI design", bundle: .module)),
            ]
        case .sharing:
            [
                SettingsSearchRow(String(localized: "Destinations", bundle: .module), terms: [
                    String(localized: "Add Destination", bundle: .module),
                    String(localized: "Import ShareX Uploader…", bundle: .module),
                    "S3",
                    "WebDAV",
                ], keywords: String(localized: "SEARCH_KEYWORDS_DESTINATIONS", defaultValue: "upload, cloud, R2, Cloudflare, server, storage, image host", bundle: .module)),
                SettingsSearchRow(String(localized: "After upload", bundle: .module), terms: [
                    String(localized: "Copy link after upload", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_AFTER_UPLOAD", defaultValue: "link, URL, share link, clipboard", bundle: .module)),
                SettingsSearchRow(String(localized: "Recent uploads", bundle: .module), terms: [
                    String(localized: "Forget All", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_RECENT_UPLOADS", defaultValue: "upload history, links, uploaded files", bundle: .module)),
            ]
        case .shortcuts:
            [
                SettingsSearchRow(String(localized: "Custom shortcuts", bundle: .module), terms: [
                    String(localized: "New Capture Shortcut…", bundle: .module),
                ], keywords: String(
                    localized: "SEARCH_KEYWORDS_CUSTOM_SHORTCUTS",
                    defaultValue: "custom capture, per shortcut, override, fixed size, preset, workflow",
                    bundle: .module
                )),
            ] + CaptureShortcut.allCases.filter(\.isAvailable).map { SettingsSearchRow($0.title) } + [
                SettingsSearchRow(EditorShortcutsGroup.title, terms: EditorShortcut.allCases.map(\.title), keywords: String(
                    localized: "SEARCH_KEYWORDS_EDITOR_SHORTCUTS",
                    defaultValue: "annotate, mark up, markup, tool keys, single-key shortcuts, eyedropper, line width, font size",
                    bundle: .module
                )),
            ]
        case .automation:
            [
                SettingsSearchRow(String(localized: "URL scheme", bundle: .module), terms: [
                    String(localized: "Allow other apps to control OhMyShot", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_URL_SCHEME", defaultValue: "API, deep link, scripting, automation, CleanShot, Raycast, Alfred", bundle: .module)),
                SettingsSearchRow(String(localized: "Approved apps", bundle: .module), terms: [
                    String(localized: "Command-line tools", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_APPROVED_APPS", defaultValue: "Terminal, CLI, command line, scripts", bundle: .module)),
                SettingsSearchRow(String(localized: "Blocked apps", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_BLOCKED_APPS", defaultValue: "denied, refused, unblock, callers", bundle: .module)),
                SettingsSearchRow(String(localized: "AI video editing (MCP)", bundle: .module), terms: [
                    String(localized: "Enable local MCP server", bundle: .module),
                    String(localized: "Copy Claude Code Setup", bundle: .module),
                    String(localized: "Copy Codex Setup", bundle: .module),
                    String(localized: "Copy Cursor Config", bundle: .module),
                ], keywords: String(localized: "SEARCH_KEYWORDS_AI_MCP", defaultValue: "MCP, Model Context Protocol, Claude Code, Codex, Cursor, AI video editing, agent, studio", bundle: .module)),
            ]
        case .permissions:
            Permission.allCases.map { SettingsSearchRow($0.title, keywords: $0.searchKeywords) }
        case .about:
            [SettingsSearchRow(String(localized: "Acknowledgments", bundle: .module), keywords: String(localized: "SEARCH_KEYWORDS_ACKNOWLEDGMENTS", defaultValue: "licenses, open source, credits, GPL, version", bundle: .module))]
        }
    }

    /// Words a search finds the whole pane by, as it finds its title, and never shows: for a pane whose rows are its
    /// commands, where no one row is meant.
    var searchKeywords: [String] {
        switch self {
        case .recording:
            SettingsSearchRow.words(in: String(
                localized: "SEARCH_KEYWORDS_RECORDING_PANE", defaultValue: "screen recording, screen recorder, record video", bundle: .module
            ))
        case .shortcuts:
            SettingsSearchRow.words(in: String(
                localized: "SEARCH_KEYWORDS_SHORTCUTS", defaultValue: "hotkeys, keyboard shortcuts, key bindings, global shortcuts", bundle: .module
            ))
        default: []
        }
    }

    /// Whether a search finds the pane by its title, or by a word it is known by.
    private func isNamed(by query: String) -> Bool {
        title.localizedStandardContains(query) || paneTitle.localizedStandardContains(query)
            || searchKeywords.contains { $0.localizedStandardContains(query) }
    }

    // Labels and aliases change with the app language at relaunch. Visibility is
    // evaluated separately on every search, including when destinations or packs change.
    private static let searchIndex = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.searchRows) })

    /// The rows the pane draws now: all but those `hidden`, as Sharing hides Recent uploads until an upload finishes.
    private func drawnRows(hiding hidden: Set<String>) -> [SettingsSearchRow] {
        let upload = String(localized: "Upload", bundle: .module)
        let customizeMenu = String(localized: "Customize Menu Bar", bundle: .module)
        let customizeToolbar = String(localized: "Customize Toolbar…", bundle: .module)
        return (Self.searchIndex[self] ?? []).compactMap { row in
            guard !hidden.contains(row.title) else { return nil }
            // The All-In-One shortcut is independent of the Capture pane's optional toolbar row.
            if self == .capture, hidden.contains(customizeToolbar), row.terms.contains(customizeToolbar) { return nil }
            var visible = row
            if self == .screenshots || self == .recording, hidden.contains(upload) {
                visible.terms.removeAll { $0 == upload }
            }
            if self == .general, hidden.contains(customizeMenu), row.terms.contains(customizeMenu) {
                visible.terms.removeAll { $0 == customizeMenu || $0 == String(localized: "Customize…", bundle: .module) }
                visible.keywords = SettingsSearchRow.words(in: String(
                    localized: "SEARCH_KEYWORDS_MENU_BAR_BASIC", defaultValue: "status bar, menubar, tray, hide icon, list view", bundle: .module
                ))
            }
            return visible
        }
    }

    private func findsAddDestination(_ query: String, hiding hidden: Set<String>) -> Bool {
        let upload = String(localized: "Upload", bundle: .module)
        return self == .sharing && hidden.contains(upload) && query.localizedCaseInsensitiveCompare(upload) == .orderedSame
    }

    /// Index a matching control under its actual row. A row with several
    /// matching controls still has just one scroll target in the sidebar.
    private func results(for query: String, hiding hidden: Set<String>) -> SettingsSearchGroup? {
        guard !query.isEmpty else { return nil }
        if query.contains("›") { return matchingPath(query, hiding: hidden) }
        if let direct = matchingGroup(query, hiding: hidden) { return direct }
        // Without separators, prefer a full control name before trying a pane prefix.
        guard query.contains(where: \.isWhitespace) else { return nil }
        for name in [paneTitle, title] + searchKeywords {
            guard let prefix = query.range(of: name, options: [.anchored, .caseInsensitive, .diacriticInsensitive], locale: .current),
                  let next = query[prefix.upperBound...].first, next.isWhitespace else { continue }
            let rest = query[prefix.upperBound...].drop(while: \.isWhitespace)
            if !rest.isEmpty, let group = matchingGroup(String(rest), hiding: hidden) { return group }
        }
        return nil
    }

    private static func samePathSegment(_ label: String, _ typed: String) -> Bool {
        let suffix = CharacterSet(charactersIn: "….")
        return label.trimmingCharacters(in: suffix).compare(
            typed.trimmingCharacters(in: suffix), options: [.caseInsensitive, .diacriticInsensitive], locale: .current
        ) == .orderedSame
    }

    /// A copied Help path names a pane, then a row, then optionally one of that row's controls.
    /// Do not silently jump to a similarly named control under a different parent.
    private func matchingPath(_ query: String, hiding hidden: Set<String>) -> SettingsSearchGroup? {
        let parts = query.components(separatedBy: " › ")
        guard (2...3).contains(parts.count), !parts.contains(""),
              ([paneTitle, title] + searchKeywords).contains(where: { Self.samePathSegment($0, parts[0]) })
        else { return nil }
        if parts.count == 2 {
            // “Mark Up” and “All-In-One” also occur in earlier rows' controls.
            // A copied row name takes precedence over substring hits elsewhere.
            let leaf = parts[1]
            let rows = drawnRows(hiding: hidden)
            if let exact = Self.searchIndex[self]?.first(where: { Self.samePathSegment($0.title, leaf) }) {
                guard rows.contains(where: { $0.title == exact.title }) else { return nil }
                return .init(tab: self, rank: .row, hits: [.init(row: exact.title, label: exact.title)])
            }
            for row in rows {
                if let label = row.terms.first(where: { Self.samePathSegment($0, leaf) }) {
                    return .init(tab: self, rank: .row, hits: [.init(row: row.title, label: label)])
                }
            }
            return matchingGroup(leaf, hiding: hidden)
        }
        let parent = parts[1], leaf = parts[2]
        for row in drawnRows(hiding: hidden) where Self.samePathSegment(row.title, parent) {
            if let label = row.terms.first(where: { $0.localizedStandardContains(leaf) }) {
                return .init(tab: self, rank: .row, hits: [.init(row: row.title, label: label)])
            }
            if row.keywords.contains(where: { $0.localizedStandardContains(leaf) }) {
                return .init(tab: self, rank: .keyword, hits: [.init(row: row.title, label: row.title)])
            }
        }
        return nil
    }

    private func matchingGroup(_ query: String, hiding hidden: Set<String>) -> SettingsSearchGroup? {
        if findsAddDestination(query, hiding: hidden) {
            return SettingsSearchGroup(tab: self, rank: .pane, hits: [
                .init(row: String(localized: "Destinations", bundle: .module),
                      label: String(localized: "Add Destination", bundle: .module))
            ])
        }
        var visible: [SettingsSearchHit] = []
        var aliases: [SettingsSearchHit] = []
        for row in drawnRows(hiding: hidden) {
            if row.title.localizedStandardContains(query) {
                visible.append(.init(row: row.title, label: row.title))
            } else if let term = row.terms.first(where: { $0.localizedStandardContains(query) }) {
                visible.append(.init(row: row.title, label: term))
            } else if row.keywords.contains(where: { $0.localizedStandardContains(query) }) {
                aliases.append(.init(row: row.title, label: row.title))
            }
        }
        let named = isNamed(by: query)
        if !named && visible.isEmpty {
            // Prefer an existing control (Instant Replay) over its group, and
            // an exact heading (Video Quality) over a hidden keyword for a single row.
            let headings = SettingsSections.titles(in: self, hiding: hidden).filter {
                aliases.isEmpty ? $0.localizedStandardContains(query) : $0.localizedCaseInsensitiveCompare(query) == .orderedSame
            }
            if !headings.isEmpty {
                return SettingsSearchGroup(tab: self, rank: .row, hits: headings.map(SettingsSearchHit.init(section:)))
            }
            guard !aliases.isEmpty else { return nil }
        }
        let rank: SettingsSearchGroup.Rank = named ? .pane : visible.isEmpty ? .keyword : .row
        return SettingsSearchGroup(tab: self, rank: rank, hits: visible + aliases)
    }

    /// Accept the full path shown in help, including localized menus like 「設定」›「テキストと翻訳」.
    private static func searchText(_ typed: String) -> String {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.contains("›") else { return query }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "「」“”"))
        var parts = query.components(separatedBy: "›").map { $0.trimmingCharacters(in: trim) }
        if let first = parts.first, samePathSegment(String(localized: "Settings…", bundle: .module), first) {
            parts.removeFirst()
        }
        return parts.joined(separator: " › ")
    }

    func matches(_ query: String, hiding hidden: Set<String> = []) -> [String]? {
        results(for: Self.searchText(query), hiding: hidden)?.rows
    }

    /// Prefer a named pane, then visible controls and finally their aliases.
    /// Keep the existing tie order so a tool precedes its keyboard shortcut.
    static func found(_ typed: String, hiding hidden: Set<String> = []) -> [SettingsSearchGroup] {
        let query = searchText(typed)
        guard !query.isEmpty else { return [] }
        let groups = allCases.compactMap { $0.results(for: query, hiding: hidden) }
        return SettingsSearchGroup.Rank.allCases.flatMap { rank in groups.filter { $0.rank == rank } }
    }

    func anchor(matching typed: String, hiding hidden: Set<String> = []) -> SettingsAnchor? {
        results(for: Self.searchText(typed), hiding: hidden)?.hits.first?.id
    }

    func row(matching typed: String, hiding hidden: Set<String> = []) -> String? {
        anchor(matching: typed, hiding: hidden)?.row
    }
}

extension Permission {
    /// Words a search finds the permission's row by, never shown.
    var searchKeywords: String {
        switch self {
        case .screenRecording: String(localized: "SEARCH_KEYWORDS_SCREEN_RECORDING", defaultValue: "privacy, screen capture, permission", bundle: .module)
        case .microphone: String(localized: "SEARCH_KEYWORDS_MICROPHONE", defaultValue: "mic, audio, voice, privacy", bundle: .module)
        case .camera: String(localized: "SEARCH_KEYWORDS_CAMERA", defaultValue: "webcam, FaceTime camera, video, privacy", bundle: .module)
        case .accessibility: String(localized: "SEARCH_KEYWORDS_ACCESSIBILITY", defaultValue: "privacy, permission, control", bundle: .module)
        case .inputMonitoring: String(localized: "SEARCH_KEYWORDS_INPUT_MONITORING", defaultValue: "keyboard, keystrokes, privacy, permission", bundle: .module)
        }
    }
}

/// Rows and headings can have the same localized title.
enum SettingsAnchor: Hashable, Sendable {
    case row(String)
    case section(String)

    var row: String? {
        if case .row(let name) = self { return name }
        return nil
    }
}

struct SettingsSearchHit: Identifiable, Equatable {
    let id: SettingsAnchor
    let label: String

    init(row: String, label: String) {
        id = .row(row)
        self.label = label
    }

    init(section: String) {
        id = .section(section)
        label = section
    }
}

struct SettingsSearchGroup: Identifiable {
    enum Rank: CaseIterable { case pane, row, keyword }
    let tab: SettingsTab
    let rank: Rank
    let hits: [SettingsSearchHit]
    var id: SettingsTab { tab }
    var rows: [String] { hits.map(\.label) }
}

struct SettingsDestination: Hashable {
    let tab: SettingsTab
    let anchor: SettingsAnchor?
}

/// A row of a settings pane as a search finds it.
struct SettingsSearchRow {
    /// The row's title, as `SettingsRow` shows it: what a search lands on.
    let title: String
    /// The names of its controls and choices.
    var terms: [String] = []
    /// Words people type for the row that the pane doesn't show ("OCR", "hotkey", "JPG"), in each language as its
    /// catalog lists them: a search finds the row by them, and lists it by its title.
    var keywords: [String] = []

    /// - Parameter keywords: the catalog's list of the words, apart by commas.
    init(_ title: String, terms: [String] = [], keywords: String = "") {
        self.title = title
        self.terms = terms
        self.keywords = Self.words(in: keywords)
    }

    /// The words of a catalog's list, apart by commas, or by the 、 and ， Chinese and Japanese write.
    static func words(in list: String) -> [String] {
        list.split { ",，、".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

/// Where a search sends the pane it opens: the row to scroll to and light up for a moment.
@Observable
final class SettingsSearchTarget {
    struct Request: Equatable {
        let id = UUID()
        let tab: SettingsTab
        let destination: SettingsAnchor
        var row: String? { destination.row }
    }

    private(set) var request: Request?
    private(set) var sections: [SettingsTab: [String]] = [:]
    private var scrollingPanes: Set<SettingsTab> = []
    /// Counts requests to present the Menu Bar customization sheet immediately in General settings.
    var menuBarCustomizeRequest = 0

    func land(on row: String?, in tab: SettingsTab) {
        land(at: row.map(SettingsAnchor.row), in: tab)
    }

    func land(at anchor: SettingsAnchor?, in tab: SettingsTab) {
        request = anchor.map { Request(tab: tab, destination: $0) }
    }

    func setSections(_ names: [String], for tab: SettingsTab) {
        var seen: Set<String> = []
        let unique = names.filter { seen.insert($0).inserted }
        if sections[tab] != unique { sections[tab] = unique }
    }

    func setScrollable(_ scrollable: Bool, for tab: SettingsTab) {
        guard scrollable != scrollingPanes.contains(tab) else { return }
        if scrollable { scrollingPanes.insert(tab) }
        else { scrollingPanes.remove(tab) }
    }

    func menuSections(for tab: SettingsTab) -> [String] {
        guard scrollingPanes.contains(tab), let names = sections[tab], names.count > 1 else { return [] }
        return names
    }

    func jump(to section: String, in tab: SettingsTab) {
        guard sections[tab]?.contains(section) == true else { return }
        land(at: .section(section), in: tab)
    }

    func request(for tab: SettingsTab?) -> Request? {
        request?.tab == tab ? request : nil
    }

    func clear(_ finished: Request? = nil) {
        guard finished == nil || finished == request else { return }
        request = nil
    }
}

let sidebarWidth: CGFloat = 215

/// The smallest and largest the settings window's content gets. Wider than the maximum, a pane's rows sit in a band
/// of empty space; taller, there is nothing more to show.
let settingsMinSize = CGSize(width: sidebarWidth + paneWidth, height: 420)
let settingsMaxSize = CGSize(width: settingsMinSize.width + 280, height: 900)

/// The pane's symbol, white on a rounded tile of its color, as System Settings draws its panes.
struct SettingsIcon: View {
    let tab: SettingsTab
    var size: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Image(systemName: tab.symbolName)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .foregroundStyle(.white)
            .padding(size * 0.2)
            .frame(width: size, height: size)
            .background(tab.tint.gradient, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            .accessibilityHidden(true)
    }
}

/// The pane on show, the panes visited before and after it, and the sidebar's search.
@Observable
final class SettingsNavigator {
    private(set) var tab: SettingsTab = .general {
        didSet {
            if tab != oldValue {
                selection = nil
                target.clear()
                onChange?(tab)
            }
        }
    }

    var query = "" {
        didSet { if oldValue != query { selection = nil } }
    }
    private(set) var selection: SettingsDestination?
    /// Where a search sends the pane it opens.
    let target = SettingsSearchTarget()

    private var back: [SettingsTab] = []
    private var forward: [SettingsTab] = []

    @ObservationIgnored var onChange: ((SettingsTab) -> Void)?
    /// The titles of the rows the panes don't draw now, which the search leaves out.
    @ObservationIgnored var hiddenRows: @MainActor () -> Set<String> = { [] }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// Shows a pane, which Back then leaves for the one shown now.
    func go(to tab: SettingsTab) {
        guard tab != self.tab else { return }
        back.append(self.tab)
        forward.removeAll()
        self.tab = tab
    }

    /// Shows a pane with no history either side of it.
    func start(at tab: SettingsTab) {
        query = ""
        selection = nil
        target.clear()
        back.removeAll()
        forward.removeAll()
        self.tab = tab
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(tab)
        tab = previous
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(tab)
        tab = next
    }

    /// Opens a pane the search found, on the first row it found there.
    func open(_ tab: SettingsTab, searchedFor query: String) {
        open(SettingsDestination(tab: tab, anchor: tab.anchor(matching: query, hiding: hiddenRows())))
    }

    func openFirstResult() {
        guard let first = SettingsTab.found(query, hiding: hiddenRows()).first else { return }
        open(SettingsDestination(tab: first.tab, anchor: first.hits.first?.id))
    }

    func jump(to section: String) {
        guard target.sections[tab]?.contains(section) == true else { return }
        query = ""
        target.jump(to: section, in: tab)
    }

    func open(_ destination: SettingsDestination) {
        go(to: destination.tab)
        selection = destination
        target.land(at: destination.anchor, in: destination.tab)
    }
}

/// The window's content: the sidebar of panes with its search field, and the chosen pane beside it, titled in the
/// toolbar after the Back and Forward buttons, as in System Settings.
struct SettingsRootView: View {
    @Bindable var navigator: SettingsNavigator
    /// Whether the window is Liquid Glass (Settings › General › Appearance), which it follows as it changes.
    let settings: SettingsStore
    /// The pane for a tab, made the first time it is asked for and the same one after.
    let pane: (SettingsTab) -> NSViewController
    @FocusState private var isSearching: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(navigator: navigator)
                .toolbar(removing: .sidebarToggle)
                // The sidebar can't be dragged: not wider or narrower, and not shut, as it could not be opened again
                // with no sidebar button.
                .navigationSplitViewColumnWidth(min: sidebarWidth, ideal: sidebarWidth, max: sidebarWidth)
                .background(FixedSidebar())
        } detail: {
            SettingsPaneHost(controller: pane(navigator.tab))
                .id(navigator.tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(navigator.tab.paneTitle)
                .toolbar {
                    let sections = navigator.target.menuSections(for: navigator.tab)
                    if !sections.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            Menu {
                                ForEach(sections, id: \.self) { section in
                                    Button {
                                        navigator.jump(to: section)
                                    } label: {
                                        Text(verbatim: section)
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "list.bullet")
                                    Text("Jump to Section", bundle: .module)
                                }
                            }
                            .help(Text("Jump to Section", bundle: .module))
                        }
                    }
                    ToolbarItemGroup(placement: .navigation) {
                        Button {
                            navigator.goBack()
                        } label: {
                            Label { Text("Back", bundle: .module) } icon: { Image(systemName: "chevron.left") }
                        }
                        .disabled(!navigator.canGoBack)
                        .keyboardShortcut("[", modifiers: .command)
                        .help(Text("Show the previous pane", bundle: .module))
                        Button {
                            navigator.goForward()
                        } label: {
                            Label { Text("Forward", bundle: .module) } icon: { Image(systemName: "chevron.right") }
                        }
                        .disabled(!navigator.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .help(Text("Show the next pane", bundle: .module))
                    }
                }
        }
        .searchable(text: $navigator.query, placement: .sidebar, prompt: Text("Search", bundle: .module))
        .searchFocused($isSearching)
        .onSubmit(of: .search) { navigator.openFirstResult() }
        .background {
            // Command-F goes to the search field, as in System Settings.
            Button { isSearching = true } label: { EmptyView() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .settingsWindowGlass(SettingsWindowGlass.isShown(
            chosen: settings.settingsWindowUsesGlass, reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased
        ))
        .frame(
            minWidth: settingsMinSize.width, maxWidth: settingsMaxSize.width,
            minHeight: settingsMinSize.height, maxHeight: settingsMaxSize.height
        )
    }
}

/// Keeps the sidebar from collapsing, which SwiftUI has no way to say: it finds the split view the sidebar sits in and
/// marks the sidebar's column as one that can't collapse, neither by dragging its edge nor by narrowing the window.
/// SwiftUI marks it collapsible again each time it updates the split view (on choosing a pane, say), so it is
/// watched and set back.
private struct FixedSidebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        private var observation: NSKeyValueObservation?
        private weak var sidebar: NSSplitViewItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = nil
            guard window != nil else { return }
            // The split view is laid out around the sidebar a moment after the sidebar joins the window.
            DispatchQueue.main.async { [weak self] in self?.pin() }
        }

        private func pin() {
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            guard let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController,
                  let sidebar = controller.splitViewItems.first else { return }
            self.sidebar = sidebar
            fix()
            observation = sidebar.observe(\.canCollapse) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.fix() }
            }
        }

        private func fix() {
            guard let sidebar else { return }
            if sidebar.canCollapse { sidebar.canCollapse = false }
            if sidebar.canCollapseFromWindowResize { sidebar.canCollapseFromWindowResize = false }
        }
    }
}

/// Browse related tasks or go directly to a matching row, including when
/// several matches belong to the same pane.
private struct SettingsSidebar: View {
    let navigator: SettingsNavigator

    var body: some View {
        let query = navigator.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            List(selection: Binding<SettingsTab?>(
                get: { navigator.tab },
                set: { if let tab = $0 { navigator.go(to: tab) } }
            )) {
                ForEach(SettingsCategory.allCases, id: \.self) { category in
                    Section {
                        ForEach(category.tabs, id: \.self) { tab in
                            SettingsSidebarRow(tab: tab).tag(tab)
                        }
                    } header: {
                        Text(verbatim: category.title)
                    }
                    .collapsible(false)
                }
            }
        } else {
            let groups = SettingsTab.found(query, hiding: navigator.hiddenRows())
            if groups.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                // A different query can replace every section in the outline.
                // Begin at the top with fresh native selection and expansion state.
                SettingsResultsList(navigator: navigator, groups: groups).id(query)
            }
        }
    }
}

private struct SettingsSidebarRow: View {
    let tab: SettingsTab

    var body: some View {
        Label {
            Text(verbatim: tab.paneTitle)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            SettingsIcon(tab: tab)
        }
        .padding(.vertical, 1)
    }
}

private struct SettingsResultsList: View {
    let navigator: SettingsNavigator
    let groups: [SettingsSearchGroup]

    var body: some View {
        List(selection: Binding<SettingsDestination?>(
            get: { navigator.selection },
            set: { if let destination = $0 { navigator.open(destination) } }
        )) {
            ForEach(groups) { group in
                if group.hits.isEmpty {
                    selectable(SettingsSidebarRow(tab: group.tab), in: group.tab, anchor: nil)
                } else {
                    Section {
                        ForEach(group.hits) { hit in
                            selectable(SettingsResultRow(hit: hit), in: group.tab, anchor: hit.id)
                        }
                    } header: {
                        Label {
                            Text(verbatim: group.tab.paneTitle)
                        } icon: {
                            SettingsIcon(tab: group.tab, size: 16)
                        }
                    }
                    .collapsible(false)
                }
            }
        }
    }

    private func selectable(_ content: some View, in tab: SettingsTab, anchor: SettingsAnchor?) -> some View {
        let destination = SettingsDestination(tab: tab, anchor: anchor)
        let selected = navigator.selection == destination
        return content
            .tag(destination)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                // A second click on the selected result should scroll and highlight again.
                if selected { navigator.open(destination) }
            })
    }
}

private struct SettingsResultRow: View {
    let hit: SettingsSearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: hit.label).lineLimit(2)
            if let row = hit.id.row, hit.label != row {
                Text(verbatim: row).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .help(Text(verbatim: hit.label))
    }
}

/// A pane made in AppKit, kept by the window between visits so it is made once.
private struct SettingsPaneHost: NSViewControllerRepresentable {
    let controller: NSViewController

    func makeNSViewController(context: Context) -> NSViewController {
        controller
    }

    func updateNSViewController(_ controller: NSViewController, context: Context) {}
}
