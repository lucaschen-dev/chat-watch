import SwiftUI

@main
struct WristAskApp: App {
    @State private var model: PhoneModel

    init() {
        let model = PhoneModel()
        _model = State(initialValue: model)
        model.start()
    }

    var body: some Scene {
        WindowGroup {
            PhoneSceneContent().environment(model)
        }
    }
}

private struct PhoneSceneContent: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ContentView()
            .onChange(of: colorScheme, initial: true) { _, scheme in
                model.setAppearance(scheme == .dark ? .dark : .light)
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    Task { await model.becameActive() }
                case .background:
                    model.enteredBackground()
                default:
                    break
                }
            }
    }
}
