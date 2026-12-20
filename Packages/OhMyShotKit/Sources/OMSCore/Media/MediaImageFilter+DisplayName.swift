import Foundation
import OMSMedia

extension MediaImageFilter {
    public var displayName: String {
        switch self {
        case .none: String(localized: "No Filter", bundle: .module)
        case .vivid: String(localized: "Vivid", bundle: .module)
        case .warm: String(localized: "Warm", bundle: .module)
        case .cool: String(localized: "Cool", bundle: .module)
        case .chrome: String(localized: "Chrome", bundle: .module)
        case .fade: String(localized: "Fade", bundle: .module)
        case .instant: String(localized: "Instant", bundle: .module)
        case .process: String(localized: "Process", bundle: .module)
        case .transfer: String(localized: "Transfer", bundle: .module)
        case .sepia: String(localized: "Sepia", bundle: .module)
        case .mono: String(localized: "Mono", bundle: .module)
        case .tonal: String(localized: "Tonal", bundle: .module)
        case .noir: String(localized: "Noir", bundle: .module)
        case .cinematic: String(localized: "Cinematic", bundle: .module)
        }
    }
}
