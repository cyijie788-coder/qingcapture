import SwiftUI
import ServiceManagement

@MainActor
final class LoginItemModel: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var needsApproval = false
    @Published var errorMessage: String?

    init() { refresh() }

    func refresh() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        enabled = SMAppService.mainApp.status == .enabled
        needsApproval = SMAppService.mainApp.status == .requiresApproval
    }

    func setEnabled(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refresh()
            errorMessage = nil
        } catch {
            refresh()
            errorMessage = "登录启动设置未完成：\(error.localizedDescription)"
        }
    }

    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
