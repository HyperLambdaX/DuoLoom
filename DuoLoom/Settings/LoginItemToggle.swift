import ServiceManagement
import SwiftUI

/// "Open at Login". The system keeps the setting; DuoLoom stores nothing (SPEC §5.2).
struct LoginItemToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var message: String?

    var body: some View {
        Toggle(isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: update)) {
            Text("Open at Login")
            if let message {
                Text(message).quiet()
            } else if status == .requiresApproval {
                Text("Allow DuoLoom in System Settings › General › Login Items.").quiet()
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func update(_ isOn: Bool) {
        message = nil
        do {
            try isOn ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        } catch {
            message = "macOS did not change this setting. Use System Settings › General › Login Items."
        }
        status = SMAppService.mainApp.status
    }
}
