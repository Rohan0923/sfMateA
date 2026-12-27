import SwiftUI

/// The student's own reminders ("bring cleats, Tuesday 7 AM"): the same ones as the website's My page, kept on the
/// server (/my/reminders, sfmate/app/my.py). Saint Francis sees them on Today (and its All reminders sheet), Bellarmine
/// on the My tab.
/// (Reminders.swift is something else: the day-before notifications for liturgy and activity days.)
@Observable
final class MyReminders {
    static let shared = MyReminders()
    private static let iso = ISO8601DateFormatter()

    private(set) var due: [MyReminder] = []        // time has come, not ticked off
    private(set) var upcoming: [MyReminder] = []
    private(set) var done: [MyReminder] = []       // finished in the last week
    private(set) var loaded = false
    private var ticking: [Int: Bool] = [:]         // a box just tapped: shown right away while the server catches up

    private init() {}

    func isDone(_ reminder: MyReminder) -> Bool { ticking[reminder.id] ?? (reminder.done_at != nil) }

    /// What the Today tab lists: everything whose time has come, then what's due from now through the next seven days
    /// (earliest first), then what was finished today.
    var soon: [MyReminder] {
        let calendar = Calendar.current
        let end = calendar.date(byAdding: .day, value: Self.soonDays + 1, to: calendar.startOfDay(for: .now)) ?? .distantFuture
        return due + upcoming.filter { $0.dueDate < end }
            + done.filter { $0.doneDate.map(calendar.isDateInToday) ?? false }
    }
    static let soonDays = 7

    func load() async throws {
        guard API.shared.token != nil else { return }
        let listing: MyRemindersResponse = try await API.shared.send("my/reminders", timeout: 30)
        due = listing.due
        upcoming = listing.upcoming
        done = listing.done
        loaded = true
    }

    func add(_ text: String, at when: Date) async throws {
        struct Body: Encodable { let text: String; let due_at: String }
        let _: MyReminder = try await API.shared.send("my/reminders", method: "POST",
                                                      body: Body(text: text, due_at: Self.iso.string(from: when)), timeout: 30)
        try await load()
    }

    func setDone(_ reminder: MyReminder, _ done: Bool) async throws {
        ticking[reminder.id] = done
        defer { ticking[reminder.id] = nil }
        try await change(reminder, Change(done: done))
    }

    /// `how`: "hour" (an hour from now) or "tomorrow" (7 AM school time).
    func snooze(_ reminder: MyReminder, _ how: String) async throws {
        try await change(reminder, Change(snooze: how))
    }

    func edit(_ reminder: MyReminder, text: String, at when: Date) async throws {
        try await change(reminder, Change(text: text, due_at: Self.iso.string(from: when)))
    }

    func delete(_ reminder: MyReminder) async throws {
        struct OK: Decodable {}
        let _: OK = try await API.shared.send("my/reminders/\(reminder.id)", method: "DELETE", timeout: 30)
        try await load()
    }

    /// Signed out: the next person on this iPhone starts with an empty list.
    func reset() {
        due = []
        upcoming = []
        done = []
        ticking = [:]
        loaded = false
    }

    private struct Change: Encodable {   // only what's set is sent
        var text: String?
        var due_at: String?
        var done: Bool?
        var snooze: String?
    }

    private func change(_ reminder: MyReminder, _ change: Change) async throws {
        let _: MyReminder = try await API.shared.send("my/reminders/\(reminder.id)", method: "PATCH", body: change, timeout: 30)
        try await load()
    }

    fileprivate static func date(_ text: String) -> Date? { iso.date(from: text) }
}

extension MyReminder {
    var dueDate: Date { MyReminders.date(due_at) ?? .distantPast }
    var doneDate: Date? { done_at.flatMap { MyReminders.date($0) } }

    /// "1:15 PM" if it's for today, otherwise "Yesterday, 7:00 AM", "Fri, Dec 19, 7:00 AM".
    var whenText: String {
        let calendar = Calendar.current, time = dueDate.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(dueDate) { return time }
        let day = calendar.isDateInTomorrow(dueDate) ? "Tomorrow" : calendar.isDateInYesterday(dueDate) ? "Yesterday"
            : dueDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(day), \(time)"
    }
}

/// One reminder in a card: the round checkbox, the text, when it's for, and whatever goes on the right.
struct ReminderRow<Trailing: View>: View {
    let reminder: MyReminder
    var showsWhen = true
    let toggle: () -> Void
    @ViewBuilder var trailing: Trailing

    private var done: Bool { MyReminders.shared.isDone(reminder) }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                ZStack {
                    Circle().fill(done ? Color.sfGold : .white)
                    Circle().strokeBorder(done ? Color.sfGold : Color(hex: 0xc3c7e0), lineWidth: 2)
                    if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white) }
                }
                .frame(width: 24, height: 24)
                .frame(width: 32, height: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "Done: \(reminder.text). Mark as not done" : "Mark done: \(reminder.text)")
            Text(reminder.text)
                .font(.system(size: 16)).strikethrough(done).foregroundStyle(done ? Color.sfFaint : Color.sfText)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            if showsWhen && !done {
                Text(reminder.whenText).font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1).padding(.leading, 6)
            }
            trailing
        }
        .padding(.horizontal, 16).frame(minHeight: 46)
    }
}

extension ReminderRow where Trailing == EmptyView {
    init(reminder: MyReminder, showsWhen: Bool = true, toggle: @escaping () -> Void) {
        self.init(reminder: reminder, showsWhen: showsWhen, toggle: toggle) { EmptyView() }
    }
}

/// The sheet for a new reminder, or for changing one.
struct ReminderEditor: View {
    var editing: MyReminder? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var when = ReminderEditor.nextHour
    @State private var error = ""
    @State private var busy = false
    @FocusState private var focused: Bool

    private static var nextHour: Date {
        let calendar = Calendar.current
        return calendar.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(3600)
    }

    private var cleaned: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if !error.isEmpty { NoticeText(text: error) }
                TextField("Bring cleats, email Mr. K, wear uniform…", text: $text, axis: .vertical)
                    .lineLimit(1...3).focused($focused)
                    .sfField(focused: focused)
                DatePicker("When", selection: $when, in: Date()...)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfBrown)
                Text(app.fullApp ? "When its time comes, it moves to the top of My reminders on your Today page."
                                 : "When its time comes, it moves to “Time's up” at the top of your My tab.")
                    .font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                Spacer()
            }
            .padding(20)
            .background(Color.sfBackground)
            .navigationTitle(editing == nil ? "New reminder" : "Edit reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "Saving…" : (editing == nil ? "Add" : "Save"), action: save).disabled(cleaned.isEmpty || busy)
                }
            }
            .onAppear {
                if let editing {
                    text = editing.text
                    when = max(editing.dueDate, Date())
                } else {
                    focused = true
                }
            }
        }
        .tint(.sfGoldDark)
        .presentationDetents([.medium, .large])
    }

    private func save() {
        error = ""
        busy = true
        Task {
            do {
                if let editing {
                    try await MyReminders.shared.edit(editing, text: cleaned, at: when)
                } else {
                    try await MyReminders.shared.add(cleaned, at: when)
                }
                dismiss()
            } catch {
                app.handle(error)
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
