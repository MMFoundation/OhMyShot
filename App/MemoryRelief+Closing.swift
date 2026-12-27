import OMSCore

extension MemoryRelief {
    /// A same-turn reopen must get a fresh controller, but AppKit still needs the closing delegate
    /// until its callback returns. Remove the lookup synchronously and keep just the delegate alive.
    @MainActor
    static func unlinkOnClose<Controller: AnyObject>(
        _ controller: Controller, _ unlink: @escaping @MainActor (Controller) -> Void
    ) -> () -> Void {
        { [weak controller] in
            guard let controller else { return }
            unlink(controller)
            releasingOnNextTurn { withExtendedLifetime(controller) {} }()
        }
    }

    /// A window controller's `onClose`: `release` lets go of the window on the next turn, never inside the window's own
    /// close, where it would be deallocated inside its own delegate call; then the pages it freed go back to the system.
    static func releasingOnNextTurn(_ release: @escaping @MainActor () async -> Void) -> () -> Void {
        {
            Task { @MainActor in
                await release()
                returnFreedPages()
            }
        }
    }
}
