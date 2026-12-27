import CoreMediaIO
import Foundation

// The service is launched by macOS. A missing signing identity publishes no device.
do {
    let camera = try CameraProvider(bundle: .main)
    withExtendedLifetime(camera) {
        CMIOExtensionProvider.startService(provider: camera.provider)
        CFRunLoopRun()
    }
} catch {
    exit(EXIT_FAILURE)
}
