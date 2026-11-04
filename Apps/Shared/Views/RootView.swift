import SwiftUI
import VaultCore

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .needsSetup: CreateVaultView()
            case .locked: UnlockView()
            case .unlocked: MainView()
            }
        }
        .animation(.default, value: model.phase)
        .errorAlert(Binding(get: { model.alertMessage }, set: { model.alertMessage = $0 }))
    }
}
