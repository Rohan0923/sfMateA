import SwiftUI
import UIKit

/// The signed-in app: Today, Work, and Chat (just Chat and My at a school hsMate only has a chatbot for, see
/// AppModel.tabs), with the bar along the bottom to move between them.
/// A tab is built the first time it's opened and then kept, so a conversation is still there after a look at Today.
struct MainTabs: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var opened: Set<AppModel.Tab> = []
    @State private var keyboardUp = false
    @Bindable private var schoology = Schoology.shared
    private let reminders = MyReminders.shared

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if app.tabs.contains(.today) { screen(.today) { TodayView() } }
                screen(.chat) { ChatView() }
                if app.tabs.contains(.my) { screen(.my) { MyView() } }
                if app.tabs.contains(.work) { screen(.work) { WorkView() } }
            }
            if !keyboardUp { bar }   // typing: the keyboard takes the bar's place
        }
        .background(Color.sfBackground)
        .sheet(isPresented: $schoology.showingSignIn) { SchoologySignInView() }   // from Today or Work
        .onAppear { opened.insert(app.tab) }
        .onChange(of: app.tab) { _, tab in
            opened.insert(tab)
            // a box on the tab just left mustn't keep the keyboard up (and the bar away) over this one
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .task { if app.fullApp { await Reminders.shared.sync() } }   // Saint Francis's liturgy and activity day notifications
        .task { if app.fullApp { await Schoology.shared.refreshIfStale() } }   // the student's own Schoology, if they connected it
        .task {
            while !Task.isCancelled {   // each minute, like the website: a reminder whose time just came shows up
                await loadReminders()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await loadReminders() }
                guard app.fullApp else { return }
                Task { await Reminders.shared.sync() }
                Task { await Schoology.shared.refreshIfStale() }
            }
        }
    }

    @ViewBuilder
    private func screen<Content: View>(_ tab: AppModel.Tab, @ViewBuilder content: () -> Content) -> some View {
        if opened.contains(tab) || app.tab == tab {
            content()
                .opacity(app.tab == tab ? 1 : 0)
                .allowsHitTesting(app.tab == tab)
                .accessibilityHidden(app.tab != tab)
        }
    }

    private func loadReminders() async {
        do { try await reminders.load() } catch { app.handle(error) }
    }

    // ---------- the bar ----------
    private var bar: some View {
        HStack(spacing: 0) {
            ForEach(app.tabs, id: \.self) { tab in
                switch tab {
                // reminders whose time has come: on My where there's a My tab, otherwise on Today (its My reminders card)
                case .today: tabButton(.today, "Today", symbol: "calendar", badge: app.tabs.contains(.my) ? 0 : reminders.due.count)
                case .chat: tabButton(.chat, "Chat", symbol: "bubble")
                case .my: tabButton(.my, "My", symbol: "person", badge: reminders.due.count)
                case .work: tabButton(.work, "Work", symbol: "sum")
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 2)
        .frame(maxWidth: .infinity)
        .background(Color.white.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Color.sfBorder).frame(height: 1) }
    }

    private func tabButton(_ tab: AppModel.Tab, _ title: String, symbol: String, badge: Int = 0) -> some View {
        let on = app.tab == tab
        return Button { app.tab = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 21, weight: on ? .semibold : .regular))
                    .frame(height: 26)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text("\(min(badge, 99))")
                                .font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(Color.sfGold, in: Capsule())
                                .offset(x: 9, y: -3)
                        }
                    }
                Text(title).font(.system(size: 10.5, weight: on ? .semibold : .medium))
            }
            .foregroundStyle(on ? Color.sfGoldDark : Color.sfFaint)
            .frame(maxWidth: .infinity).frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) due" : title)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
