import SwiftUI

@main
struct sfMateApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .preferredColorScheme(.light)   // the website's look is light only
                .tint(.sfGold)
                #if DEBUG
                .task { await LinkSelfTest.runIfAsked() }   // SFMATE_LINKS_SELFTEST: the Work tab's guard, on stand-in pages
                #endif
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            screen
            if app.showingDemo {
                DemoView { withAnimation(.easeOut(duration: 0.3)) { app.showingDemo = false } }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
    }

    @ViewBuilder
    private var screen: some View {
        switch app.screen {
        case .launching:
            ZStack {
                Color.sfBackground.ignoresSafeArea()
                MascotAvatar(size: 96)
            }
        case .signedOut:
            AuthView()
        case .setup:
            SetupView()
        case .consent:
            ConsentView()
        case .chat:
            MainTabs()
        }
    }
}
