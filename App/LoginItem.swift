import ServiceManagement

/// "Open at login" through `SMAppService`. The system owns the state (the user can also flip it in System Settings ▸
/// General ▸ Login Items), so it is read back from the service rather than stored in `Preferences`.
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// True when macOS wants the user to approve the item in System Settings before it takes effect.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Registers or unregisters the app; returns the error text on failure.
    @discardableResult static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
