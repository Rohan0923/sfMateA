import SwiftUI

/// The My tab (Bellarmine): all of your reminders, and what hsMate knows about you. Saint Francis has no My tab: its
/// Today page shows the next week's reminders, three at a time, and All reminders there opens this list as a sheet
/// (`sheet`), without About you (that's Profile in Chat's account menu).
struct MyView: View {
    var sheet = false
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var editing: MyReminder?
    @State private var notice: String?
    private let reminders = MyReminders.shared

    private var noReminders: Bool { reminders.due.isEmpty && reminders.upcoming.isEmpty && reminders.done.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Color.sfBackground.frame(height: 1)   // keeps the cards from scrolling up under the status bar
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("My reminders").font(.system(size: 26, weight: .bold)).foregroundStyle(Color.sfBrown)
                        Spacer()
                        Button { adding = true } label: { PillLabel("+ Add") }.buttonStyle(.plain)
                        if sheet {
                            Button("Done") { dismiss() }
                                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                                .padding(.leading, 10)
                        }
                    }
                    .padding(.horizontal, 4).padding(.top, sheet ? 20 : 8)
                    if let notice { NoticeText(text: notice) }
                    if noReminders {
                        Text(reminders.loaded ? "No reminders yet. Add one here, or tell \(app.botName) in the chat: “remind me to bring cleats tomorrow at 7”."
                                              : "Loading…")
                            .font(.system(size: 15)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                            .padding(16)
                            .tabCard()
                    }
                    group("Time's up", reminders.due)
                    group("Coming up", reminders.upcoming)
                    group("Done this week", reminders.done)
                    if !sheet { aboutCard }
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.bottom, 22)
                .animation(.easeOut(duration: 0.2), value: (reminders.due + reminders.upcoming + reminders.done).map(\.id))
            }
            .refreshable { await act { try await reminders.load() } }
        }
        .background(Color.sfBackground)
        .sheet(isPresented: $adding) { ReminderEditor() }
        .sheet(item: $editing) { ReminderEditor(editing: $0) }
        .presentationDragIndicator(.visible)   // as the sheet from Today
        .task(id: app.tab) {
            if sheet || app.tab == .my { await act { try await reminders.load() } }
        }
    }

    // ---------- reminders ----------
    @ViewBuilder
    private func group(_ title: String, _ items: [MyReminder]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: title, note: "\(items.count)")
                ForEach(Array(items.enumerated()), id: \.element.id) { index, reminder in
                    if index > 0 { RowLine(inset: 52) }
                    ReminderRow(reminder: reminder, showsWhen: false, toggle: { toggle(reminder) }) { menu(reminder) }
                        .overlay(alignment: .bottomLeading) { whenLine(reminder) }
                        .padding(.bottom, reminders.isDone(reminder) ? 0 : 14)
                }
                Color.clear.frame(height: 6)
            }
            .tabCard()
        }
    }

    /// Under the text: when it's for.
    @ViewBuilder
    private func whenLine(_ reminder: MyReminder) -> some View {
        if !reminders.isDone(reminder) {
            Text(reminder.whenText)
                .font(.system(size: 13, weight: reminder.due ? .semibold : .regular))
                .foregroundStyle(reminder.due ? Color.sfGoldDark : Color.sfMuted)
                .padding(.leading, 52).offset(y: 10)
        }
    }

    private func menu(_ reminder: MyReminder) -> some View {
        Menu {
            if reminder.done_at == nil {
                if reminder.due {
                    Button("Remind me in 1 hour", systemImage: "clock") { run { try await reminders.snooze(reminder, "hour") } }
                    Button("Remind me tomorrow morning", systemImage: "sunrise") { run { try await reminders.snooze(reminder, "tomorrow") } }
                }
                Button("Edit", systemImage: "pencil") { editing = reminder }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { run { try await reminders.delete(reminder) } }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfMuted)
                .frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Options for \(reminder.text)")
    }

    private func toggle(_ reminder: MyReminder) {
        let done = !reminders.isDone(reminder)
        run { try await reminders.setDone(reminder, done) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { await act(work) }
    }

    private func act(_ work: () async throws -> Void) async {
        notice = nil
        do { try await work() } catch let error as APIError where error.status == -1 {
            // cancelled mid-request: nothing to say
        } catch {
            app.handle(error)
            notice = error.localizedDescription
        }
    }

    // ---------- about you ----------
    private var aboutCard: some View {
        let profile = app.me?.profile.flatMap { $0.skipped == true ? nil : $0 }
        let facts: [(String, String)] = [
            ("Name", profile?.first_name ?? ""),
            ("Grade", profile?.grade.map { "\($0) · \(SetupView.gradeNames[$0] ?? "")" } ?? ""),
            ("Into", profile?.hobbies ?? ""),
            ("Favorite food", profile?.favorite_food ?? ""),
        ].filter { !$0.1.isEmpty }
        return VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "About you") {
                Button { app.openProfile() } label: { LinkLabel("Edit") }.buttonStyle(.plain)
            }
            if facts.isEmpty {
                Text("You haven't told \(app.botName) about yourself yet. A name and a grade make its answers fit you better.")
                    .font(.system(size: 15)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                    .padding(.horizontal, 16).padding(.top, 2)
            }
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 { RowLine() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(fact.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.sfBrown)
                        .frame(width: 96, alignment: .leading)
                    Text(fact.1).font(.system(size: 15)).foregroundStyle(Color.sfText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
            }
            Text(!app.fullApp ? "Edit to change what \(app.botName) knows about you."
                 : app.isSchoolMember ? "Edit is also where you pick your announcement topics and turn on liturgy and activity day alerts."
                 : "Edit is also where you turn on liturgy and activity day alerts.")
                .font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
        }
        .tabCard()
    }
}
