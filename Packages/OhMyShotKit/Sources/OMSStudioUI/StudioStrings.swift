import Foundation
@_spi(StudioUI) import OMSStudio

// Use one localization table for Studio's rendering and window code.
extension Bundle {
    nonisolated static var module: Bundle { StudioProject.resourceBundle }
}
