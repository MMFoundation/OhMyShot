import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// The menu bar icon and its menu.
extension CompositionRoot {
    /// The menu bar icon and its menu: the captures, the tools, the pictures to open or pin, the history, and the app.
    func makeStatusItem() -> StatusItemController {
        // In the Pins menu, and a tile in the launcher.
        let togglePins = StatusItemController.Entry(
            title: String(localized: "Hide Pins"),
            systemImage: "pin.slash",
            currentSystemImage: { [weak self] in self?.pins.areHidden == true ? "pin" : "pin.slash" },
            shortcut: .togglePins,
            isEnabled: { [weak self] in !(self?.pins.isEmpty ?? true) },
            currentTitle: { [weak self] in self?.pins.areHidden == true ? String(localized: "Show Pins") : String(localized: "Hide Pins") }
        ) { [weak self] in
            self?.handle(.togglePins, from: .menu)
        }
        let captureEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "All-In-One"), systemImage: "camera.viewfinder", shortcut: .allInOne) { [weak self] in self?.handle(.allInOne, from: .menu) },
            .init(title: String(localized: "Capture Area"), systemImage: "rectangle.dashed", shortcut: .captureArea) { [weak self] in self?.handle(.captureArea, from: .menu) },
            .init(title: String(localized: "Annotate Area"), systemImage: "pencil.and.scribble", shortcut: .annotateArea) { [weak self] in self?.handle(.annotateArea, from: .menu) },
            .init(title: String(localized: "Capture Area and Pin"), systemImage: "pin", shortcut: .pinArea) { [weak self] in self?.handle(.pinArea, from: .menu) },
            // The rest of what an area can go straight to, out of the way of the ones used most.
            moreAreaCapturesEntry(),
            customShortcutsEntry(),
            .init(title: String(localized: "Capture Window"), systemImage: "macwindow", shortcut: .captureWindow) { [weak self] in self?.handle(.captureWindow, from: .menu) },
            .init(title: String(localized: "Capture Fullscreen"), systemImage: "display", shortcut: .captureFullscreen) { [weak self] in self?.handle(.captureFullscreen, from: .menu) },
            .init(
                title: String(localized: "Self-Timer"),
                systemImage: "timer",
                shortcut: .selfTimer,
                currentTitle: { [weak self] in
                    self?.captures.isSelfTimerRunning == true ? String(localized: "Cancel Self-Timer") : String(localized: "Self-Timer")
                },
                isActiveStatus: { [weak self] in self?.captures.isSelfTimerRunning == true }
            ) { [weak self] in
                self?.handle(.selfTimer, from: .menu)
            },
            .init(
                title: String(localized: "Scrolling Capture"),
                systemImage: "arrow.up.and.down.text.horizontal",
                shortcut: .scrollingCapture,
                currentTitle: { [weak self] in self?.scrolling.menuTitle ?? String(localized: "Scrolling Capture") },
                isActiveStatus: { [weak self] in self?.scrolling.isCapturing == true }
            ) { [weak self] in
                self?.handle(.scrollingCapture, from: .menu)
            },
            .init(
                title: String(localized: "Cancel Scrolling Capture"),
                systemImage: "xmark.circle",
                isHidden: { [weak self] in self?.scrolling.isCapturing != true }
            ) { [weak self] in
                self?.scrolling.cancel()
            },
            .init(
                title: String(localized: "Record Screen"),
                systemImage: "record.circle",
                shortcut: .recordScreen,
                currentTitle: { [weak self] in
                    guard let self else { return String(localized: "Record Screen") }
                    if recordings.isRecording { return String(localized: "Stop Recording") }
                    if recordings.isCountingDown { return String(localized: "Cancel Recording") }
                    return String(localized: "Record Screen")
                },
                isActiveStatus: { [weak self] in
                    self?.recordings.isRecording == true || self?.recordings.isCountingDown == true
                }
            ) { [weak self] in
                self?.handle(.recordScreen, from: .menu)
            },
            // While a Studio movie is exported after its window closed, it can be stopped from here.
            .init(
                title: String(localized: "Cancel Studio Export"),
                systemImage: "xmark.circle",
                isHidden: { [weak self] in self?.recordings.isExportingStudio != true }
            ) { [weak self] in
                self?.recordings.cancelStudioExports()
            },
        ]
        let textCaptureEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "Capture Text"), systemImage: "text.viewfinder", shortcut: .captureText) { [weak self] in self?.handle(.captureText, from: .menu) },
            .init(
                title: String(localized: "Capture Formula"), systemImage: "function", shortcut: .captureFormula,
                isHidden: { [weak self] in self?.readerPacks.formula == nil }
            ) { [weak self] in
                self?.handle(.captureFormula, from: .menu)
            },
            .init(title: String(localized: "Translate Area"), systemImage: "translate", shortcut: .translateArea) { [weak self] in self?.handle(.translateArea, from: .menu) },
            .init(
                title: String(localized: "Live Translate"),
                systemImage: "captions.bubble",
                shortcut: .liveTranslate,
                currentTitle: { [weak self] in
                    self?.isLiveTranslationActive == true ? String(localized: "Stop Live Translate") : String(localized: "Live Translate")
                },
                isActiveStatus: { [weak self] in self?.isLiveTranslationActive == true }
            ) { [weak self] in
                self?.handle(.liveTranslate, from: .menu)
            },
        ]
        let toolEntries: [StatusItemController.Entry] = [
            .init(title: String(localized: "Pick Color"), systemImage: "eyedropper", shortcut: .pickColor) { [weak self] in self?.handle(.pickColor, from: .menu) },
            measureEntry(),
            .init(
                title: String(localized: "Draw on Screen"),
                // Its own symbol: `pencil.and.scribble` is Annotate's everywhere, and Annotate Area is a tile beside this one.
                systemImage: "hand.draw",
                shortcut: .drawOnScreen,
                currentTitle: { [weak self] in
                    self?.sketch.isActive == true ? String(localized: "Stop Drawing on Screen") : String(localized: "Draw on Screen")
                },
                isActiveStatus: { [weak self] in self?.sketch.isActive == true }
            ) { [weak self] in self?.handle(.drawOnScreen, from: .menu) },
            .init(
                title: String(localized: "Guides & Layout"),
                systemImage: "grid",
                shortcut: .screenGuides,
                currentTitle: { [weak self] in
                    self?.isGuidesActive == true ? String(localized: "Hide Guides & Layout") : String(localized: "Guides & Layout")
                },
                isActiveStatus: { [weak self] in self?.isGuidesActive == true }
            ) { [weak self] in self?.handle(.screenGuides, from: .menu) },
            .separator,
            .init(
                title: String(localized: "Hide Desktop Icons"),
                systemImage: "eye.slash",
                currentSystemImage: { [weak self] in self?.settings.hidesDesktopIcons == true ? "eye" : "eye.slash" },
                shortcut: .toggleDesktopIcons,
                currentTitle: { [weak self] in
                    self?.settings.hidesDesktopIcons == true ? String(localized: "Show Desktop Icons") : String(localized: "Hide Desktop Icons")
                }
            ) { [weak self] in
                self?.handle(.toggleDesktopIcons, from: .menu)
            },
        ]
        let imageEntries: [StatusItemController.Entry] = [
            // A picture already on disk or on the clipboard, to annotate, pin, or read.
            .init(id: "openImage", title: String(localized: "Open Image"), systemImage: "photo") { [weak self] in
                [
                    .init(title: String(localized: "Annotate…"), perform: { [weak self] in
                        self?.usedFromMenu("openAnnotate")
                        self?.chooseFilesToAnnotate()
                    }),
                    .init(title: String(localized: "Pin…"), perform: { [weak self] in
                        self?.usedFromMenu("pinImage")
                        self?.choosePicturesToPin()
                    }),
                    .init(title: String(localized: "Recognize Text…"), perform: { [weak self] in
                        self?.usedFromMenu("captureText")
                        self?.textCapture.openImageFile()
                    }),
                ]
            },
            .init(id: "fromClipboard", title: String(localized: "From Clipboard"), systemImage: "list.clipboard") { [weak self] in
                [
                    .init(
                        title: String(localized: "Annotate"),
                        shortcut: .openFromClipboard,
                        isEnabled: { PasteboardImage.mayHoldImage(.general) }
                    ) { [weak self] in
                        self?.handle(.openFromClipboard, from: .menu)
                    },
                    .init(title: String(localized: "Pin"), shortcut: .pinFromClipboard, isEnabled: { Self.clipboardMayHoldPin() }) { [weak self] in
                        self?.handle(.pinFromClipboard, from: .menu)
                    },
                    .init(
                        title: String(localized: "Recognize Text"),
                        shortcut: .recognizeClipboard,
                        isEnabled: { PasteboardImage.mayHoldImage(.general) }
                    ) { [weak self] in
                        self?.handle(.recognizeClipboard, from: .menu)
                    },
                ]
            },
            .init(id: "pins", title: String(localized: "Pins"), systemImage: "pin.circle") { [weak self] in
                [
                    togglePins,
                    .init(
                        title: String(localized: "Unlock Pins"),
                        isEnabled: { [weak self] in self?.pins.hasLockedPins ?? false }
                    ) { [weak self] in
                        self?.pins.unlockAll()
                    },
                    .init(
                        title: String(localized: "Restore Closed Pin"),
                        isEnabled: { [weak self] in self?.pins.canRestoreClosedPin ?? false }
                    ) { [weak self] in
                        _ = self?.pins.restoreLastClosedPin()
                    },
                    .init(
                        title: String(localized: "Close All Pins"),
                        isEnabled: { [weak self] in !(self?.pins.isEmpty ?? true) }
                    ) { [weak self] in
                        self?.pins.closeAll()
                    },
                ]
            },
        ]
        // The pin commands that take a shortcut, as tiles in the launcher; the menus above have them too.
        let pinEntries: [StatusItemController.Entry] = [
            .init(
                title: String(localized: "Pin from Clipboard"),
                systemImage: "doc.on.clipboard",
                shortcut: .pinFromClipboard,
                isEnabled: { Self.clipboardMayHoldPin() }
            ) { [weak self] in
                self?.handle(.pinFromClipboard, from: .menu)
            },
            togglePins,
        ]
        let statusItem = StatusItemController(
            captureEntries: captureEntries + replayEntries() + textCaptureEntries,
            // The status menu holds these in Tools; the launcher lists them.
            toolEntries: toolEntries,
            imageEntries: imageEntries,
            pinEntries: pinEntries,
            historyEntries: [
                .init(
                    title: String(localized: "Annotate Latest Capture"),
                    systemImage: "pencil.tip.crop.circle",
                    shortcut: .annotateLatestCapture,
                    isEnabled: { [weak self] in self?.history.latestScreenshot() != nil }
                ) { [weak self] in self?.handle(.annotateLatestCapture, from: .menu) },
                .init(title: String(localized: "Capture History…"), systemImage: "clock.arrow.circlepath", shortcut: .openHistory) { [weak self] in
                    self?.usedFromMenu("openHistory")
                    self?.showHistory()
                },
                .init(
                    title: String(localized: "Restore Recently Closed"),
                    systemImage: "arrow.uturn.backward.circle",
                    shortcut: .restoreRecentlyClosed,
                    isEnabled: { [weak self] in self?.quickAccess.canRestoreRecentlyClosed ?? false }
                ) { [weak self] in
                    self?.handle(.restoreRecentlyClosed, from: .menu)
                },
            ],
            priorityEntries: [
                .init(title: String(localized: "Check for Updates…"), systemImage: "arrow.down.circle.fill",
                      isEnabled: { [weak self] in self?.updates?.status.canCheck ?? false },
                      currentTitle: { [weak self] in self?.updates?.menuTitle ?? "" },
                      isHidden: { [weak self] in self?.updates?.status.waiting == nil }) { [weak self] in self?.updates?.checkNow() },
                .init(title: String(localized: "Update Model Packs…"), systemImage: "arrow.down.circle.fill",
                      currentTitle: { [weak self] in self?.packUpdates?.menuTitle ?? "" },
                      isHidden: { [weak self] in self?.packUpdates?.waiting.isEmpty ?? true }) { [weak self] in
                    self?.showSettings(.text, landingOn: SettingsWindowController.modelPacksRow)
                },
            ],
            appEntries: [
                .init(id: "gettingStarted", title: String(localized: "Getting Started…"), systemImage: "questionmark.circle") { [weak self] in self?.replayOnboarding() },
                .init(id: "joinDiscord", title: String(localized: "Join Discord"), systemImage: "bubble.left.and.bubble.right") { NSWorkspace.shared.open(CommunityInvite.discord) },
                .init(id: "donate", title: String(localized: "Donate"), systemImage: "heart") { [weak self] in self?.openDonationPage() },
                .init(
                    id: "checkForUpdates",
                    title: String(localized: "Check for Updates…"),
                    systemImage: "arrow.triangle.2.circlepath",
                    isEnabled: { [weak self] in self?.updates?.status.canCheck ?? false },
                    currentTitle: { [weak self] in self?.updates?.menuTitle ?? "" },
                    isHidden: { [weak self] in self?.updates == nil || self?.updates?.status.waiting != nil }
                ) { [weak self] in
                    self?.updates?.checkNow()
                },
                .init(id: "whatsNew", title: String(localized: "What’s New…"), systemImage: "sparkles", isHidden: { [weak self] in self?.updates == nil }) { [weak self] in self?.updates?.showReleaseNotes() },
            ],
            openSettings: { [weak self] in
                self?.usedFromMenu("openSettings")
                self?.showSettings()
            },
            // A shortcut's row in Settings › Shortcuts, lit up, or the pane's top for none.
            editShortcut: { [weak self] shortcut in self?.showSettings(.shortcuts, landingOn: shortcut?.title) },
            quit: { NSApp.terminate(nil) },
            debugEntries: debugMenuEntries()
        )
        statusItem.onDrop = { [weak self] pasteboard in
            self?.usedFromMenu("captureText")
            return self?.textCapture.openPanel(from: pasteboard, source: String(localized: "Dropped Image")) ?? false
        }
        return statusItem
    }

    /// Counts a menu item's feature in usage data, under its usage-data name, where the item doesn't run a shortcut
    /// through `handle(_:from:)`, which counts it there.
    private func usedFromMenu(_ feature: String) {
        usageTelemetry?.recordFeature(feature, from: .menu)
    }

    private func moreAreaCapturesEntry() -> StatusItemController.Entry {
        .init(id: "moreAreaCaptures", title: String(localized: "More Area Captures"), systemImage: "rectangle.dashed.badge.record") { [weak self] in
            [
                .init(
                    title: String(localized: "Capture Previous Area"),
                    shortcut: .capturePreviousArea,
                    isEnabled: { [weak self] in self?.captures.lastRecalledArea != nil }
                ) { [weak self] in
                    self?.handle(.capturePreviousArea, from: .menu)
                },
                .init(title: String(localized: "Capture Area and Copy"), shortcut: .captureAreaAndCopy) { [weak self] in self?.handle(.captureAreaAndCopy, from: .menu) },
                .init(title: String(localized: "Capture Area and Save"), shortcut: .captureAreaAndSave) { [weak self] in self?.handle(.captureAreaAndSave, from: .menu) },
                .init(title: String(localized: "Capture Area and Annotate"), shortcut: .captureAreaAndAnnotate) { [weak self] in self?.handle(.captureAreaAndAnnotate, from: .menu) },
                .init(
                    title: String(localized: "Capture Area and Upload"),
                    shortcut: .captureAreaAndUpload,
                    isHidden: { [weak self] in self?.uploads.destinations.menu.isHidden != false }
                ) { [weak self] in self?.handle(.captureAreaAndUpload, from: .menu) },
            ]
        }
    }

    private func customShortcutsEntry() -> StatusItemController.Entry {
        .init(
            id: "customShortcuts",
            title: String(localized: "Custom Shortcuts"),
            systemImage: "slider.horizontal.3",
            isHidden: { [weak self] in self?.customShortcuts.shortcuts.isEmpty != false }
        ) { [weak self] in
            guard let self else { return [] }
            return self.customShortcuts.shortcuts.map { preset in
                StatusItemController.Entry(
                    title: preset.displayTitle,
                    systemImage: preset.mode.symbolName,
                    shortcutName: preset.keyboardShortcutName,
                    isEnabled: { [weak self] in
                        guard let self else { return false }
                        let canUpload = uploads.canUpload
                        return canUpload || !preset.resolved(with: settings, hasUploadDestination: canUpload).explicitlyUploads
                    }
                ) { [weak self] in
                    self?.handleCustomShortcut(id: preset.id, from: .menu)
                }
            }
        }
    }

    /// Measure, which reads Clear Pinned Measurements, and clears them, while its shortcut would.
    private func measureEntry() -> StatusItemController.Entry {
        .init(
            title: String(localized: "Measure"),
            systemImage: "ruler",
            shortcut: .measure,
            currentTitle: { [weak self] in
                self?.clearsPinnedMeasurements(from: .menu) == true ? String(localized: "Clear Pinned Measurements") : String(localized: "Measure")
            },
            isActiveStatus: { [weak self] in self?.clearsPinnedMeasurements(from: .menu) == true }
        ) { [weak self] in self?.handle(.measure, from: .menu) }
    }

    /// Instant Replay menu bar entries: active top banner while buffering, quick overlay tile, and full options submenu.
    private func replayEntries() -> [StatusItemController.Entry] {
        guard replay != nil else { return [] }
        return [
            .init(
                title: String(localized: "Save Instant Replay"),
                systemImage: "arrow.counterclockwise.circle.fill",
                currentTitle: { [weak self] in
                    let length = self?.replay?.durationLabel ?? "30s"
                    return String(localized: "Save Instant Replay (\(length))")
                },
                isHidden: { [weak self] in self?.replay?.isOn != true }
            ) { [weak self] in
                self?.handle(.saveReplay, from: .menu)
            },
            .init(
                title: String(localized: "Instant Replay"),
                systemImage: "arrow.counterclockwise.circle",
                currentSystemImage: { [weak self] in
                    self?.replay?.isOn == true ? "arrow.counterclockwise.circle.fill" : "arrow.counterclockwise.circle"
                },
                shortcut: .toggleReplayOverlay,
                currentTitle: { [weak self] in
                    guard let replay = self?.replay, replay.isOn else {
                        return String(localized: "Instant Replay")
                    }
                    return String(localized: "Instant Replay (\(replay.durationLabel))")
                }
            ) { [weak self] in
                self?.handle(.toggleReplayOverlay, from: .menu)
            },
            .init(
                id: "keepLast15Seconds",
                title: String(localized: "Instant Replay Options"),
                systemImage: "gobackward"
            ) { [weak self] in self?.replayMenu() ?? [] },
        ]
    }

    /// Instant Replay submenu: master ON/OFF, Save, Overlay, Live Mic Mute, Length, Display target, Sound, Corner HUD, and Settings.
    private func replayMenu() -> [StatusItemController.Entry] {
        guard let replay else { return [] }
        let length = replay.durationLabel
        var entries: [StatusItemController.Entry] = [
            .init(
                title: replay.isArmed ? String(localized: "Turn Instant Replay Off") : String(localized: "Turn Instant Replay On"),
                shortcut: .toggleReplay,
                isChecked: { [weak replay] in replay?.isArmed == true }
            ) { [weak self] in
                self?.handle(.toggleReplay, from: .menu)
            },
            .init(
                title: String(localized: "Save Last \(length)"),
                shortcut: .saveReplay,
                isEnabled: { [weak replay] in replay?.canSave == true }
            ) { [weak self] in
                self?.handle(.saveReplay, from: .menu)
            },
            .init(
                title: String(localized: "Open Instant Replay Overlay"),
                shortcut: .toggleReplayOverlay
            ) { [weak self] in
                self?.handle(.toggleReplayOverlay, from: .menu)
            },
        ]

        if settings.replaySound.keepsMicrophone {
            entries.append(.init(
                title: settings.replayMicrophoneMuted ? String(localized: "Unmute Microphone") : String(localized: "Mute Microphone"),
                isEnabled: { [weak self] in self?.permissions.status(of: .microphone) != .denied },
                isChecked: { [weak self] in self?.settings.replayMicrophoneMuted == true }
            ) { [weak replay] in
                replay?.toggleMicrophoneMute()
            })
        }

        entries.append(.separator)
        entries.append(.init(title: String(localized: "Replay Length (\(length))"), children: { [weak self] in
            ReplayDuration.allCases.map { option in
                StatusItemController.Entry(
                    title: option.localizedTitle,
                    isChecked: { [weak self] in self?.settings.replayDuration == option }
                ) { [weak self] in
                    self?.settings.replayDuration = option
                }
            }
        }))

        entries.append(.init(title: String(localized: "Display"), children: { [weak self, weak replay] in
            guard let self else { return [] }
            var items: [StatusItemController.Entry] = [
                .init(
                    title: ReplayTargetMode.activeDisplay.localizedTitle,
                    isChecked: { [weak self] in self?.settings.replayTargetMode == .activeDisplay }
                ) { [weak self] in
                    self?.settings.replayTargetMode = .activeDisplay
                },
                .init(
                    title: ReplayTargetMode.primaryDisplay.localizedTitle,
                    isChecked: { [weak self] in self?.settings.replayTargetMode == .primaryDisplay }
                ) { [weak self] in
                    self?.settings.replayTargetMode = .primaryDisplay
                },
                .separator,
                .header(String(localized: "Specific Displays")),
            ]
            for display in displays.layout.displays {
                items.append(.init(
                    title: display.name,
                    isChecked: { [weak self, weak replay] in
                        self?.settings.replayTargetMode == .selectedDisplays && replay?.isKeeping(display.id) == true
                    }
                ) { [weak self, weak replay] in
                    guard self?.permissions.status(of: .screenRecording) == .granted else {
                        self?.showOnboarding()
                        return
                    }
                    replay?.toggle(display)
                })
            }
            return items
        }))

        entries.append(.init(title: String(localized: "Corner Status HUD"), children: { [weak self] in
            ReplayHUDPosition.allCases.map { position in
                StatusItemController.Entry(
                    title: position.localizedTitle,
                    isChecked: { [weak self] in self?.settings.replayHUDPosition == position }
                ) { [weak self] in
                    self?.settings.replayHUDPosition = position
                }
            }
        }))

        entries.append(.separator)
        entries.append(.header(String(localized: "Sound in Saved Clips")))
        for sound in ReplaySound.allCases {
            let title = switch sound {
            case .all: String(localized: "System and Microphone")
            case .system: String(localized: "System Only")
            case .microphone: String(localized: "Microphone Only")
            case .none: String(localized: "No Sound")
            }
            let needsMicrophone = sound.keepsMicrophone
            entries.append(.init(
                title: title,
                isEnabled: { [weak self] in !needsMicrophone || self?.permissions.status(of: .microphone) != .denied },
                isChecked: { [weak self] in self?.settings.replaySound == sound }
            ) { [weak self] in
                self?.settings.replaySound = sound
            })
        }

        entries.append(.separator)
        entries.append(.init(title: String(localized: "Instant Replay Settings…")) { [weak self] in
            self?.showSettings(.recording, landingOn: SettingsWindowController.instantReplayRow)
        })
        return entries
    }
}
