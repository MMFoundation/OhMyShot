import Foundation
import OMSCore

/// Resolved after-capture delivery flags and output profile for a single capture.
struct CaptureDeliveryPlan {
    struct Request {
        let followUp: CaptureFollowUp
        let copiesToClipboard: Bool
        let copy: CaptureCoordinator.Copy
        let savesCopy: Bool
        let showsCard: Bool
    }

    let copies: Bool
    let saves: Bool
    let uploads: Bool
    let opensEditor: Bool
    let pins: Bool
    let carded: Bool
    let profile: ScreenshotFiles.OutputProfile
    let hasCustomProfile: Bool

    static func resolve(
        _ request: Request,
        settings: SettingsStore,
        defaultProfile: ScreenshotFiles.OutputProfile
    ) -> CaptureDeliveryPlan {
        let options = request.followUp.options
        if request.followUp.copiesAndCloses {
            return resolveCopyAndClose(request, profile: options.map(outputProfile(for:)) ?? defaultProfile, hasCustomProfile: options != nil)
        }
        if let options {
            return resolveCustom(request, options: options)
        }
        return resolveStandard(request, settings: settings, defaultProfile: defaultProfile)
    }

    private static func outputProfile(for options: ResolvedCaptureOptions) -> ScreenshotFiles.OutputProfile {
        ScreenshotFiles.OutputProfile(output: options.output, clipboardFormat: options.clipboardFormat)
    }

    /// All-In-One's Copy & Close: copied as Copy copies it, in the same format, size, and clipboard form, and nothing
    /// more. Without a card none of what Settings do after a capture with its card happens (saving, uploading), as for
    /// Pin and Annotate, and none of what a shortcut adds either (saving, uploading, pinning, the editor). History keeps
    /// it as it keeps every capture, for as long as Settings say.
    private static func resolveCopyAndClose(
        _ request: Request, profile: ScreenshotFiles.OutputProfile, hasCustomProfile: Bool
    ) -> CaptureDeliveryPlan {
        CaptureDeliveryPlan(
            copies: resolvesCopy(.always, allowed: request.copiesToClipboard, defaultCopy: true),
            saves: false,
            uploads: false,
            opensEditor: false,
            pins: false,
            carded: false,
            profile: profile,
            hasCustomProfile: hasCustomProfile
        )
    }

    private static func resolveCustom(_ request: Request, options: ResolvedCaptureOptions) -> CaptureDeliveryPlan {
        let profile = outputProfile(for: options)
        let action = request.followUp.action
        return CaptureDeliveryPlan(
            copies: resolvesCopy(action == .copy ? .always : request.copy, allowed: request.copiesToClipboard, defaultCopy: options.copies),
            saves: request.savesCopy || options.saves || action == .save,
            uploads: action == .upload || (request.followUp.origin != .practice && options.uploads),
            opensEditor: options.annotate == .editor || action == .annotate,
            pins: options.pins || action == .pin,
            carded: request.showsCard && options.showsQuickAccess,
            profile: profile,
            hasCustomProfile: true
        )
    }

    private static func resolveStandard(
        _ request: Request,
        settings: SettingsStore,
        defaultProfile: ScreenshotFiles.OutputProfile
    ) -> CaptureDeliveryPlan {
        let action = request.followUp.action
        // Saving and uploading can be enabled even when the user hides Quick Access.
        let appliesDefaults = request.showsCard && action != .annotate && action != .pin
        let carded = appliesDefaults && (settings.showQuickAccess || request.followUp.deliverCard != nil)
        let copying = effectiveCopyMode(action: action, requested: request.copy,
                                        copyLinkAfterUpload: request.followUp.intent?.wantsLink ?? settings.copyLinkAfterUpload)
        return CaptureDeliveryPlan(
            copies: resolvesCopy(copying, allowed: request.copiesToClipboard, defaultCopy: settings.copyAfterCapture),
            saves: request.savesCopy || action == .save || (settings.saveAfterCapture && appliesDefaults),
            uploads: action == .upload || (request.followUp.origin != .practice && appliesDefaults
                && (request.followUp.intent?.uploadsAutomatically ?? settings.uploadAfterCapture)),
            opensEditor: action == .annotate,
            pins: action == .pin,
            carded: carded,
            profile: defaultProfile,
            hasCustomProfile: false
        )
    }

    private static func effectiveCopyMode(
        action: CaptureAction?,
        requested: CaptureCoordinator.Copy,
        copyLinkAfterUpload: Bool
    ) -> CaptureCoordinator.Copy {
        switch action {
        case .copy: .always
        case .annotate, .pin: .never
        case .upload: copyLinkAfterUpload ? .never : requested
        case .save, nil: requested
        }
    }

    private static func resolvesCopy(_ mode: CaptureCoordinator.Copy, allowed: Bool, defaultCopy: Bool) -> Bool {
        switch mode {
        case .asSet: allowed && defaultCopy
        case .always: allowed
        case .never: false
        }
    }
}
