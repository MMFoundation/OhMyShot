import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

@MainActor
struct SettingsStoreTests {
    @Test func openingTheMenuFromTheRecordingTimerIsOptIn() throws {
        try expectSettingPersists(\.recordingTimerOpensMenu, defaultValue: false)
        try expectSettingResets(\.recordingTimerOpensMenu, defaultValue: false)
    }

    @Test func recordingZoomChoicesIncludeDefaultsAndSavedIntermediateScales() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.recordingClickZoomScale == 2.5 && settings.recordingFollowZoomScale == 2)
        #expect(SettingsStore.recordingZoomPresets == [1.5, 2, 2.5, 3, 5, 8, 10])

        settings.recordingClickZoomScale = 2.51
        settings.recordingFollowZoomScale = 1.2
        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.recordingClickZoomScale == 2.51 && reopened.recordingFollowZoomScale == 1.2)
        for current in [reopened.recordingClickZoomScale, reopened.recordingFollowZoomScale] {
            let choices = SettingsStore.recordingZoomPresets(including: current)
            #expect(choices == (SettingsStore.recordingZoomPresets + [current]).sorted())
            #expect(Set(choices.map { SettingsStore.recordingZoomLabel($0) }).count == choices.count)
        }
        reopened.resetToDefaults()
        for store in [reopened, SettingsStore(defaults: defaults)] {
            #expect(store.recordingClickZoomScale == 2.5 && store.recordingFollowZoomScale == 2)
            #expect(SettingsStore.recordingZoomPresets(including: store.recordingClickZoomScale) == SettingsStore.recordingZoomPresets)
            #expect(SettingsStore.recordingZoomPresets(including: store.recordingFollowZoomScale) == SettingsStore.recordingZoomPresets)
        }
    }

    @Test func replayBadgeLabelsUseSecondsAndWholeMinutes() {
        #expect(ReplayDuration.allCases.map(\.shortLabel) == ["15s", "30s", "1m", "2m", "3m", "5m"])
    }

    @Test func theReplaysSoundIsKeptAndStartsWithBoth() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.replaySound == .all)
        settings.replaySound = .microphone
        #expect(SettingsStore(defaults: defaults).replaySound == .microphone)
        #expect(ReplaySound.system.keepsSystem && !ReplaySound.system.keepsMicrophone)
        #expect(!ReplaySound.none.keepsSystem && !ReplaySound.none.keepsMicrophone)
    }

    @Test func instantReplaySettingsPersistClampAndReset() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }

        #expect(!settings.replayEnabled)
        #expect(settings.replayDuration == .seconds30)
        #expect(settings.replayResolution == .p1080)
        #expect(settings.replayFrameRate == 30)
        #expect(settings.replayPrefersHEVC)
        #expect(!settings.replayMicrophoneMuted)
        #expect(settings.replayHUDPosition == .topRight)
        #expect(settings.replayShowsSaveToast)
        #expect(settings.replayPlaysSaveSound)
        #expect(settings.replayTargetMode == .activeDisplay)
        #expect(settings.replayDisplays.count == 0)
        #expect(!settings.replayPauseInLowPowerMode)

        settings.replayEnabled = true
        settings.replayDuration = .minutes2
        settings.replayResolution = .p1440
        settings.replayFrameRate = 60
        settings.replayPrefersHEVC = false
        settings.replayMicrophoneMuted = true
        settings.replayHUDPosition = .bottomLeft
        settings.replayShowsSaveToast = false
        settings.replayPlaysSaveSound = false
        settings.replayTargetMode = .selectedDisplays
        let display = DisplayInfo(
            id: 1, name: "Studio", frame: .zero, pixelSize: .zero, backingScale: 2, maximumPotentialEDR: 1,
            identity: .init(uuid: UUID(), vendor: 1, model: 2, serial: 3, isBuiltIn: false)
        )
        settings.replayDisplays.toggle(display, in: DisplayLayout(displays: [display]), revision: 1)
        settings.replayPauseInLowPowerMode = true

        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.replayEnabled)
        #expect(reopened.replayDuration == .minutes2)
        #expect(reopened.replayResolution == .p1440)
        #expect(reopened.replayFrameRate == 60)
        #expect(!reopened.replayPrefersHEVC)
        #expect(reopened.replayMicrophoneMuted)
        #expect(reopened.replayHUDPosition == .bottomLeft)
        #expect(!reopened.replayShowsSaveToast)
        #expect(!reopened.replayPlaysSaveSound)
        #expect(reopened.replayTargetMode == .selectedDisplays)
        #expect(reopened.replayDisplays.remembered == settings.replayDisplays.remembered)
        #expect(reopened.replayDisplays.count == 1)
        #expect(reopened.replayPauseInLowPowerMode)

        reopened.resetToDefaults()
        #expect(!reopened.replayEnabled)
        #expect(reopened.replayFrameRate == 30)
        #expect(reopened.replayDuration == .seconds30)
        #expect(reopened.replayHUDPosition == .topRight)
        #expect(reopened.replayTargetMode == .activeDisplay)
        #expect(reopened.replayDisplays.count == 0)
    }

    /// The bar reopens on Video or GIF. Studio applies to a single take and audio belongs to Record Audio.
    @Test(arguments: [RecordingOutput.studio, .audio])
    func transientOutputsDoNotReplaceTheRecordingBarsChoice(_ output: RecordingOutput) throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.recordingOutput == .video)
        settings.recordingOutput = .gif
        settings.recordingOutput = output
        #expect(settings.recordingOutput == .gif)
        #expect(SettingsStore(defaults: defaults).recordingOutput == .gif)
        // An earlier version might have saved this value.
        defaults.set(output.rawValue, forKey: "recordingOutput")
        #expect(SettingsStore(defaults: defaults).recordingOutput == .video)
    }

    /// Voice Isolation changes how a voice sounds: off until it is turned on, and kept once it is.
    @Test func voiceIsolationIsOffUntilTurnedOn() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(!settings.recordingIsolatesVoice)
        settings.recordingIsolatesVoice = true
        #expect(SettingsStore(defaults: defaults).recordingIsolatesVoice)
        settings.resetToDefaults()
        #expect(!settings.recordingIsolatesVoice)
        #expect(!SettingsStore(defaults: defaults).recordingIsolatesVoice)
    }

    @Test func watermarkStyleFileCounterAndExtendedPreferencesPersistAndClamp() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }

        #expect(settings.watermarkTone == .dark)
        #expect(settings.watermarkOpacity == 0.15)
        #expect(settings.watermarkSize == 0.035)
        #expect(settings.usesSecondReadingInCaptureText)
        #expect(settings.scrollingAutoSpeed == 1.0)
        #expect(settings.formulaDelimiter == .raw)
        #expect(settings.modelPackMirrorURL.isEmpty)
        #expect(!settings.hidesDesktopIconsWhileCapturing)
        #expect(settings.ocrLanguages.isEmpty)
        #expect(settings.isModelPackEnabled("ppocr-v6-small"))

        settings.addsWatermark = true
        settings.watermarkText = "Draft"
        settings.watermarkTone = .light
        settings.watermarkOpacity = 0.4
        settings.watermarkSize = 0.07
        settings.ocrLanguages = ["en-US", "zh-Hans"]
        settings.setModelPackEnabled(false, for: "ppocr-v6-small")
        settings.usesSecondReadingInCaptureText = false
        settings.scrollingAutoSpeed = 2.25
        settings.formulaDelimiter = .displayDollar
        settings.modelPackMirrorURL = "https://hf-mirror.com"
        settings.hidesDesktopIconsWhileCapturing = true
        settings.nextFileNumber = 9
        settings.resetFileCounter()
        #expect(settings.nextFileNumber == 1)

        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.screenshotOutput.watermark == Watermark(text: "Draft", tone: .light, opacity: 0.4, size: 0.07))
        #expect(reopened.ocrLanguages == ["en-US", "zh-Hans"])
        #expect(!reopened.isModelPackEnabled("ppocr-v6-small"))
        reopened.setModelPackEnabled(true, for: "ppocr-v6-small")
        #expect(reopened.isModelPackEnabled("ppocr-v6-small"))
        #expect(!reopened.usesSecondReadingInCaptureText)
        #expect(reopened.scrollingAutoSpeed == 2.25)
        #expect(reopened.formulaDelimiter == .displayDollar)
        #expect(reopened.modelPackMirrorURL == "https://hf-mirror.com")
        #expect(reopened.hidesDesktopIconsWhileCapturing)

        // Out-of-range persisted values clamp back into valid bounds.
        defaults.set(9.0, forKey: "scrollingAutoSpeed")
        defaults.set(9.0, forKey: "watermarkOpacity")
        defaults.set(0.0, forKey: "watermarkSize")
        let clamped = SettingsStore(defaults: defaults)
        #expect(clamped.scrollingAutoSpeed == 3.0)
        #expect(clamped.watermarkOpacity == Watermark.opacityRange.upperBound)
        #expect(clamped.watermarkSize == Watermark.sizeRange.lowerBound)
    }
}

@MainActor
struct FileSettingsTests {
    @Test func screenshotsAreSavedAsTheyAreTakenUnlessAskedOtherwise() throws {
        let (settings, _, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.screenshotOutput == .standard)
        #expect(settings.screenshotOutput.isUnchanged)
        #expect(settings.screenshotFormat == .png && settings.screenshotQuality == 0.9)
        #expect(!settings.savesRetinaAtOneX && !settings.convertsToSRGB && !settings.addsBorder)
        #expect(settings.fileNameTemplate == .standard)
        #expect(!settings.asksForFileName)
        #expect(settings.clipboardFormat == .pictureOnly)
        #expect(settings.nextFileNumber == 1)
    }

    @Test func theFileSettingsAreKept() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.screenshotFormat = .heic
        settings.screenshotQuality = 0.7
        settings.savesRetinaAtOneX = true
        settings.convertsToSRGB = true
        settings.addsBorder = true
        settings.fileNamePattern = "{app} {counter}"
        settings.asksForFileName = true
        settings.clipboardFormat = .fileAndPicture
        let again = SettingsStore(defaults: defaults)
        #expect(again.screenshotOutput == ScreenshotOutput(format: .heic, quality: 0.7, retinaAtOneX: true, convertsToSRGB: true, addsBorder: true))
        #expect(again.fileNamePattern == "{app} {counter}")
        #expect(again.asksForFileName)
        #expect(again.clipboardFormat == .fileAndPicture)
    }

    @Test func aQualityOutOfRangeIsBroughtBackIn() throws {
        let (_, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        defaults.set(5.0, forKey: "screenshotQuality")
        #expect(SettingsStore(defaults: defaults).screenshotQuality == 1)
        defaults.set(0.0, forKey: "screenshotQuality")
        #expect(SettingsStore(defaults: defaults).screenshotQuality == 0.5)
    }

    @Test func theCounterCountsFilesSavedUnderTheNameItOffered() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.fileNamePattern = "Shot {counter}"
        let date = Date(timeIntervalSince1970: 1_791_419_110)
        #expect(settings.nextFileName(date: date, appName: nil, windowTitle: nil) == "Shot 1")
        // Asking for the name takes no number.
        #expect(settings.nextFileName(date: date, appName: nil, windowTitle: nil) == "Shot 1")
        let first = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        #expect(first.name == "Shot 1" && first.number == 1)
        #expect(settings.nextFileName(date: date, appName: nil, windowTitle: nil) == "Shot 2")
        // A name the person typed is no file of the pattern's: the number goes back.
        let typed = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        #expect(typed.name == "Shot 2")
        settings.release(typed)
        #expect(settings.nextFileName(date: date, appName: nil, windowTitle: nil) == "Shot 2")
        // And the count outlives the app.
        #expect(SettingsStore(defaults: defaults).nextFileNumber == 2)
    }

    /// Two files named while the first still waits (its name asked for, a Save As panel up) take two numbers: the number
    /// is taken at once, not when the file is saved.
    @Test func filesNamedAtTheSameTimeTakeNumbersOfTheirOwn() throws {
        let (settings, _, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.fileNamePattern = "Shot {counter}"
        let date = Date(timeIntervalSince1970: 1_791_419_110)
        let first = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        let second = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        let third = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        #expect([first.name, second.name, third.name] == ["Shot 1", "Shot 2", "Shot 3"])
        // The latest number can be taken back, and is the next file's again.
        settings.release(third)
        #expect(settings.nextFileNumber == 3)
        // One a later file has gone past is left a gap: that file's number stays its own.
        settings.release(first)
        #expect(settings.nextFileNumber == 3)
        let fourth = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        #expect(fourth.name == "Shot 3")
        #expect(settings.nextFileNumber == 4)
    }

    @Test func aLateReleaseCannotReturnANumberReusedAfterResetOrCancellation() async throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        settings.fileNamePattern = "Shot {counter}"
        let old = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        // A renamed save finishes encoding after a reset and another save of Shot 1.
        let finished = Task { @MainActor in settings.release(old) }
        settings.resetFileCounter()
        let new = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        #expect(new.name == old.name)
        await finished.value
        #expect(settings.nextFileNumber == 2)
        settings.release(new)
        #expect(settings.nextFileNumber == 1)
        _ = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        settings.release(new)
        #expect(SettingsStore(defaults: defaults).nextFileNumber == 2)
    }

    @Test(arguments: [Int.max - 1, Int.max])
    func exhaustedFileCounterKeepsDistinctNamesAcrossCancellationAndRelaunch(start: Int) throws {
        let (_, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        defaults.set("Shot {counter}", forKey: "fileNamePattern")
        defaults.set(start, forKey: "nextFileNumber")
        let settings = SettingsStore(defaults: defaults)
        let preview = settings.nextFileName(date: .now, appName: nil, windowTitle: nil)
        let first = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        #expect(first.name == preview && first.number == start)
        let second = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        #expect(second.name != first.name && second.number == Int.max)
        settings.release(first)
        settings.release(second)
        #expect(settings.nextFileNumber == Int.max)
        let reopened = SettingsStore(defaults: defaults)
        let third = reopened.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        #expect(third.name != first.name && third.name != second.name)
        reopened.fileNamePattern = String(repeating: "色", count: 100) + "{counter}"
        let long = reopened.reserveFileName(date: .now, appName: nil, windowTitle: nil)
        #expect(long.name.utf8.count <= FilenameTemplate.longestName)
        #expect(long.name != reopened.nextFileName(date: .now, appName: nil, windowTitle: nil))
        reopened.resetFileCounter()
        reopened.release(third)
        #expect(reopened.nextFileNumber == 1)
    }

    @Test func aPatternWithNoCounterTakesNoNumbers() throws {
        let (settings, _, cleanUp) = try makeSettings()
        defer { cleanUp() }
        let date = Date(timeIntervalSince1970: 1_791_419_110)
        let reserved = settings.reserveFileName(date: date, appName: nil, windowTitle: nil)
        #expect(reserved.number == nil)
        settings.release(reserved)
        #expect(settings.nextFileNumber == 1)
    }
}

@MainActor
struct CopyLinkSettingTests {
    @Test func theLinkIsCopiedAfterAnUploadUnlessTurnedOff() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.copyLinkAfterUpload)
        settings.copyLinkAfterUpload = false
        #expect(!SettingsStore(defaults: defaults).copyLinkAfterUpload)
    }
}

@MainActor
struct UpdateSettingTests {
    @Test func releaseBuildsLookForUpdatesUnlessTurnedOff() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.checksForUpdates)
        settings.checksForUpdates = false
        #expect(!SettingsStore(defaults: defaults).checksForUpdates)
    }
}

@MainActor
struct UploadAfterCaptureSettingTests {
    @Test func capturesAreNotUploadedUnlessAskedFor() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(!settings.uploadAfterCapture)
        settings.uploadAfterCapture = true
        #expect(SettingsStore(defaults: defaults).uploadAfterCapture)
    }
}

@MainActor
struct SelectingSettingsTests {
    @Test func screenshotsLeaveOutThePointerUnlessAskedFor() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(!settings.screenshotShowsCursor)
        settings.screenshotShowsCursor = true
        #expect(SettingsStore(defaults: defaults).screenshotShowsCursor)
    }

    /// All-In-One opens with nothing chosen unless asked to remember its area. An area kept while remembering was on by
    /// default goes once it is off, so L doesn't bring it back long after it was taken; one kept by choice stays.
    @Test func allInOneRemembersItsAreaOnlyWhenAskedTo() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!SettingsStore(defaults: defaults).allInOneRemembersArea)
        let display = DisplayInfo(
            id: 1, name: "Test", frame: CGRect(x: 0, y: 0, width: 800, height: 600), pixelSize: CGSize(width: 1600, height: 1200),
            backingScale: 2, maximumPotentialEDR: 1
        )
        let kept = RememberedArea(area: CGRect(x: 100, y: 100, width: 300, height: 200), on: display)
        // Kept by a version that remembered by default, with remembering never chosen.
        defaults.set(try JSONEncoder().encode(kept), forKey: "allInOneArea")
        let upgraded = SettingsStore(defaults: defaults)
        #expect(!upgraded.allInOneRemembersArea && upgraded.allInOneArea == nil)
        #expect(defaults.data(forKey: "allInOneArea") == nil)

        upgraded.allInOneRemembersArea = true
        upgraded.allInOneArea = kept
        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.allInOneRemembersArea && reopened.allInOneArea == kept)
    }

    /// Shift keeps a square until Settings name another shape; a value that is no shape is a square too.
    @Test func shiftKeepsASquareUnlessAnotherShapeIsKept() throws {
        let (settings, defaults, cleanUp) = try makeSettings()
        defer { cleanUp() }
        #expect(settings.areaShape.isEmpty && settings.areaRatio == nil)
        settings.areaShape = "16:9"
        #expect(settings.areaRatio == AspectRatio(width: 16, height: 9))
        let reopened = SettingsStore(defaults: defaults)
        #expect(reopened.areaShape == "16:9" && reopened.areaRatio == AspectRatio(width: 16, height: 9))
        defaults.set("wide", forKey: "areaShape")
        let garbled = SettingsStore(defaults: defaults)
        #expect(garbled.areaShape.isEmpty && garbled.areaRatio == nil)
    }

    /// Only a shape the picker lists is kept: a square is the empty one, and an absurd or unlisted shape is a square.
    @Test func onlyAShapeThePickerListsIsKept() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        for shape in AspectRatio.presets.dropFirst().map(\.label) {
            defaults.set(shape, forKey: "areaShape")
            #expect(SettingsStore(defaults: defaults).areaShape == shape, "\(shape)")
        }
        for shape in ["1:1", "5:4", "1e300:1", "1e-9:1", "16 : 9", "16:9:1"] {
            defaults.set(shape, forKey: "areaShape")
            let settings = SettingsStore(defaults: defaults)
            #expect(settings.areaShape.isEmpty && settings.areaRatio == nil, "\(shape)")
        }
    }
}
