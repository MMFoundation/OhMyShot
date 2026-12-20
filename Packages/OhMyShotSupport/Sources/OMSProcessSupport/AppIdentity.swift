import Foundation

/// Which build of the app this is: its bundle identifier, which a debug build has apart from a release build, so the
/// two keep their own folders, settings, keychain items, and log, and never read each other's.
public enum AppIdentity {
    public static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "io.github.fzlzjerry.ohmyshot"

    /// The name the app goes by in windows' titles and menus: a debug build's says so ("OhMyShot Dev").
    public static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OhMyShot"
    }
}
