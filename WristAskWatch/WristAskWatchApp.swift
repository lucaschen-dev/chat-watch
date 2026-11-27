import SwiftUI
import WristAskCore

@main
struct WristAskWatchApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // The system can launch the app in the background, with no interface, to
        // deliver a sign-in result from the iPhone. Starting here rather than
        // when a view appears is what lets that launch finish the sign-in.
        Task { await model.start() }
    }

    var body: some Scene {
        WindowGroup {
            WatchSceneContent().environment(model)
        }
    }
}

private struct WatchSceneContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let appearance: ColorScheme = model.phoneAppearance == .dark ? .dark : .light
        RootView()
            .environment(\.locale, Locale(identifier: model.phoneLanguage ?? AppLanguage.preferred()))
            .environment(\.colorScheme, appearance)
            .preferredColorScheme(appearance)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    Task { await model.becameActive() }
                }
            }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    private var palette = WatchPalette()

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                LineMark().frame(width: 42, height: 42)
            case .signedOut, .connecting:
                ConnectView()
            case .signedIn:
                ChatView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.paper.ignoresSafeArea())
        .animation(.smooth(duration: 0.35), value: model.phase)
    }
}
