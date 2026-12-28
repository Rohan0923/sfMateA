import SwiftUI

/// The Today tab's page from the server (GET /today). The student's own reminders come from MyReminders.
@Observable
final class TodayModel {
    private(set) var page: TodayPage?
    private(set) var loadedAt: Date?
    private(set) var error: String?
    private var loading = false

    /// The model is writing today's announcement lines (the first school account to open Today starts it): check back.
    var writingLines: Bool { page?.announcements?.state == "writing" }

    func load(app: AppModel) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            page = try await API.shared.send("today", timeout: 30)
            loadedAt = Date()
            error = nil
        } catch let error as APIError where error.status == -1 {
            // the request was cancelled (the screen changed mid-load): keep what's showing
        } catch {
            app.handle(error)
            self.error = error.localizedDescription
        }
    }
}

/// Today at a glance, top to bottom: what was graded today and your Schoology's To Do list, your GPA, what's coming up
/// on the school calendar, the day type, your reminders, lunch, the announcements for your topics, and (until it's
/// connected) Connect Schoology.
struct TodayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var model = TodayModel()
    @State private var adding = false
    @State private var allReminders = false   // the full list, to edit, snooze, or delete (there's no My tab here)
    @State private var allLines = false
    @State private var allSpecialDays = false
    @State private var notice: String?
    @State private var gpaClasses = false
    private let reminders = MyReminders.shared
    private let schoology = Schoology.shared
    private let tracking = SchoologyTracking.shared

    private static let shownLines = 3       // announcement lines before "Read all"
    private static let shownSpecialDays = 4 // liturgy and activity days before "Show all"
    private static let shownReminders = 3   // reminders at a time; the rest wait for these to be ticked off

    var body: some View {
        VStack(spacing: 0) {
            Color.sfBackground.frame(height: 1)   // keeps the cards from scrolling up under the status bar
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.page?.day.label ?? Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
                        .textCase(.uppercase)
                        .font(.system(size: 13, weight: .semibold)).tracking(0.6).foregroundStyle(Color.sfMuted)
                        .padding(.horizontal, 4).padding(.top, 6)
                    if let error = model.error, model.page == nil { NoticeText(text: error) }
                    if let page = model.page {
                        dayCard(page.day)
                        gradedTodayCard(page)
                        upcomingWorkCard(page)
                        gpaCard(page)
                        comingUpCard(page)
                        remindersCard
                        lunchCard(page)
                        announcementsCard(page)
                        connectSchoologyCard(page)
                        specialDaysCard(page)   // last, whatever else is on the page
                        if let loadedAt = model.loadedAt {
                            Text("Updated \(loadedAt.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 12)).foregroundStyle(Color.sfFaint)
                                .frame(maxWidth: .infinity).padding(.top, 2)
                                .id("bottom")
                        }
                    } else {
                        if model.error == nil {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
                        }
                        remindersCard   // they're not part of the page, so they show even when it can't load
                    }
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.bottom, 22)
            }
            .refreshable { await refresh() }
            #if DEBUG
            .task(id: model.loadedAt) {   // test builds only: SFMATE_TODAY=bottom scrolls to the last cards (for screenshots)
                guard ProcessInfo.processInfo.environment["SFMATE_TODAY"] == "bottom", model.loadedAt != nil else { return }
                try? await Task.sleep(for: .milliseconds(400))
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            #endif
            }
        }
        .background(Color.sfBackground)
        .sheet(isPresented: $adding) { ReminderEditor() }
        .sheet(isPresented: $allReminders) { MyView(sheet: true) }
        .task(id: app.tab) {   // every time the tab is opened
            if app.tab == .today { await refresh() }
        }
        .task(id: model.writingLines) {
            while model.writingLines && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if app.tab == .today { await model.load(app: app) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && app.tab == .today { Task { await refresh() } }
        }
        .onChange(of: Schoology.shared.lastRead) { _, _ in   // Schoology just read: Upcoming Work, Graded today, GPA
            Task { await model.load(app: app) }
        }
        .onChange(of: model.page?.assignments) { _, list in
            if let list { tracking.dropHidden(notIn: Set(list.map(\.id))) }
        }
    }

    private func refresh() async {
        async let page: Void = model.load(app: app)
        do { try await reminders.load() } catch { app.handle(error) }
        await page
    }

    // ---------- the day ----------
    private func dayCard(_ day: TodayPage.Day) -> some View {
        HStack(spacing: 14) {
            DayBadge(day: day)
            VStack(alignment: .leading, spacing: 3) {
                Text(day.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Color.sfBrown)
                if !day.detail.isEmpty {
                    Text(day.detail).font(.system(size: 15)).foregroundStyle(Color.sfMuted)
                }
                if !day.note.isEmpty {   // what the liturgy or activity is; on other days, a second line of times
                    Text(day.note)
                        .font(.system(size: 15, weight: day.badge == nil ? .regular : .semibold))
                        .foregroundStyle(day.badge == nil ? Color.sfMuted : Color.sfGoldDark)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .tabCard()
        .accessibilityElement(children: .combine)
    }

    // ---------- my reminders ----------
    private var remindersCard: some View {
        let soon = reminders.soon
        let left = soon.filter { !reminders.isDone($0) }.count
        let waiting = soon.dropFirst(Self.shownReminders).filter { !reminders.isDone($0) }.count
        let anyAtAll = !(reminders.due.isEmpty && reminders.upcoming.isEmpty && reminders.done.isEmpty)
        return VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "My reminders", note: soon.isEmpty ? "" : left == 0 ? "all done" : "\(left) this week") {
                Button { adding = true } label: { PillLabel("+ Add") }.buttonStyle(.plain)
            }
            if let notice { NoticeText(text: notice).padding(.horizontal, 16).padding(.bottom, 8) }
            if soon.isEmpty {
                Text(reminders.loaded ? "Nothing in the next \(MyReminders.soonDays) days. Add one here, or tell hsMate in the chat." : "Loading…")
                    .font(.system(size: 15)).foregroundStyle(Color.sfMuted)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
            } else {
                ForEach(Array(soon.prefix(Self.shownReminders).enumerated()), id: \.element.id) { index, reminder in
                    if index > 0 { RowLine(inset: 52) }
                    ReminderRow(reminder: reminder) { toggle(reminder) }
                }
            }
            if anyAtAll {   // every reminder (past the three here, or past this week), to edit, snooze, or delete
                RowLine()
                Button {
                    if app.tabs.contains(.my) { app.tab = .my } else { allReminders = true }
                } label: {
                    HStack {
                        if waiting > 0 { Text("\(waiting) more").font(.system(size: 13)).foregroundStyle(Color.sfMuted) }
                        Spacer()
                        LinkLabel("All reminders")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if !soon.isEmpty {
                Color.clear.frame(height: 6)
            }
        }
        .tabCard()
        .animation(.easeOut(duration: 0.2), value: soon.map(\.id))
    }

    private func toggle(_ reminder: MyReminder) {
        let done = !reminders.isDone(reminder)
        notice = nil
        Task {
            do { try await reminders.setDone(reminder, done) } catch {
                app.handle(error)
                notice = error.localizedDescription
            }
        }
    }

    // ---------- lunch ----------
    @ViewBuilder
    private func lunchCard(_ page: TodayPage) -> some View {
        if !page.lunch.items.isEmpty || page.day.kind != "off" {   // a day off with no menu: nothing to say
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Lunch today") {
                    if let url = URL(string: page.lunch.url), !page.lunch.url.isEmpty {
                        Button { openURL(url) } label: { LinkLabel("Full menu") }.buttonStyle(.plain)
                    }
                }
                if page.lunch.items.isEmpty {
                    Text("The cafe hasn't posted a lunch menu for today.")
                        .font(.system(size: 15)).foregroundStyle(Color.sfMuted)
                        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
                } else {
                    ForEach(Array(page.lunch.items.enumerated()), id: \.offset) { index, dish in
                        if index > 0 { RowLine() }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            (Text(dish.name).foregroundStyle(Color.sfText)
                             + Text(dish.note.isEmpty ? "" : "  \(dish.note)").font(.system(size: 13)).foregroundStyle(Color.sfMuted))
                                .font(.system(size: 16))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(dish.price).font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(dish.full)
                    }
                    Color.clear.frame(height: 6)
                }
            }
            .tabCard()
        }
    }

    // ---------- announcements (school accounts only) ----------
    @ViewBuilder
    private func announcementsCard(_ page: TodayPage) -> some View {
        if let announcements = page.announcements, announcements.state != "none" || page.day.kind != "off" {
            let lines = announcements.lines
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Announcements", note: announcements.state == "ready" && !lines.isEmpty ? "picked for you" : "")
                switch announcements.state {
                case "ready" where !lines.isEmpty:
                    ForEach(Array(lines.prefix(allLines ? lines.count : Self.shownLines).enumerated()), id: \.element) { index, line in
                        if index > 0 { RowLine() }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.label).textCase(.uppercase)
                                .font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(Color.sfGoldDark)
                            Text(line.text).font(.system(size: 15.5)).foregroundStyle(Color.sfText).lineSpacing(2)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .accessibilityElement(children: .combine)
                    }
                    if lines.count > Self.shownLines {
                        RowLine()
                        Button { withAnimation(.easeOut(duration: 0.2)) { allLines.toggle() } } label: {
                            HStack {
                                Text(allLines ? "That's all of your topics" : "\(lines.count - Self.shownLines) more in today's email")
                                    .font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                                Spacer()
                                if allLines {
                                    Text("Show less").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                                } else {
                                    LinkLabel("Read all")
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Color.clear.frame(height: 5)
                    }
                case "ready":
                    cardNote("Nothing in today's email for the topics you picked.")
                case "writing":
                    HStack(spacing: 10) {
                        TypingDots()
                        Text("hsMate is reading today's announcements…").font(.system(size: 15)).foregroundStyle(Color.sfMuted)
                    }
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
                case "unavailable":
                    cardNote("hsMate couldn't sum up today's announcements just now. It'll try again in a few minutes.")
                default:
                    cardNote("Today's announcements haven't come in yet.")
                }
            }
            .tabCard()
        }
    }

    private func cardNote(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).foregroundStyle(Color.sfMuted)
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
    }

    // ---------- Upcoming Work: the To Do list on their Schoology (its Upcoming sidebar) ----------
    /// Their Schoology is connected on this iPhone (the server can still have what it read before they signed out).
    private var linked: Bool { schoology.state != .off && schoology.isConnected }

    @ViewBuilder
    private func upcomingWorkCard(_ page: TodayPage) -> some View {
        if linked, page.assignments != nil || schoology.state == .needsSignIn {
            let assignments = page.assignments ?? []
            let shown = assignments.filter { !tracking.isHidden($0.id) }
            let hidden = assignments.filter { tracking.isHidden($0.id) }.map(\.id)
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Upcoming Work", note: shown.isEmpty ? "" : "from your Schoology To Do")
                if schoology.state == .needsSignIn {
                    NoticeText(text: "Schoology signed you out. Sign in again on the Work tab to keep this up to date.")
                        .padding(.horizontal, 16).padding(.bottom, page.assignments == nil ? 14 : 8)
                }
                if page.assignments == nil {
                    EmptyView()
                } else if shown.isEmpty {
                    cardNote(hidden.isEmpty ? "Nothing in your Schoology To Do list." : "Nothing else in your Schoology To Do list.")
                } else {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowLine() }
                        assignmentRow(item)
                    }
                }
                if !hidden.isEmpty {
                    RowLine()
                    HStack {
                        Text("\(hidden.count) not tracked").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                        Spacer()
                        Button { withAnimation(.easeOut(duration: 0.2)) { tracking.trackAgain(hidden) } } label: {
                            Text("Track again").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                } else if !shown.isEmpty {
                    Color.clear.frame(height: 6)
                }
            }
            .tabCard()
        }
    }

    private func assignmentRow(_ item: TodayPage.Assignment) -> some View {
        HStack(spacing: 12) {
            DateTile(date: item.date, near: item.days_away < 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfText).lineLimit(2)
                Text([item.course, item.time].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            VStack(alignment: .trailing, spacing: 7) {
                if item.overdue == true {
                    Text("Overdue")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Color.sfOverdue, in: Capsule())
                } else if item.days_away < 0 {
                    Text("Past due").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                } else {
                    daysAway(item.days_away)
                }
                Button { withAnimation(.easeOut(duration: 0.2)) { tracking.hide(item.id) } } label: {
                    Text("Don't track").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.sfMuted)
                        .padding(.vertical, 2).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Don't track \(item.title)")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    // ---------- Graded today: new grades since the last read of their gradebook ----------
    @ViewBuilder
    private func gradedTodayCard(_ page: TodayPage) -> some View {
        if linked, page.assignments != nil {
            let graded = tracking.gradedToday
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Graded today")
                if graded.isEmpty {
                    cardNote("Nothing new in your gradebook today.")
                } else {
                    ForEach(Array(graded.enumerated()), id: \.element.key) { index, item in
                        if index > 0 { RowLine() }
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfText)
                                    .lineLimit(2)
                                Text(item.course).font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(item.score).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfBrown)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .accessibilityElement(children: .combine)
                    }
                    Color.clear.frame(height: 6)
                }
            }
            .tabCard()
        }
    }

    // ---------- coming up on the school calendar ----------
    @ViewBuilder
    private func comingUpCard(_ page: TodayPage) -> some View {
        if !page.coming_up.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Coming up") {
                    if let url = URL(string: page.calendar_url), !page.calendar_url.isEmpty {
                        Button { openURL(url) } label: { LinkLabel("Calendar") }.buttonStyle(.plain)
                    }
                }
                ForEach(Array(page.coming_up.enumerated()), id: \.element) { index, item in
                    if index > 0 { RowLine() }
                    upcomingRow(item)
                }
                Color.clear.frame(height: 6)
            }
            .tabCard()
        }
    }

    private func upcomingRow(_ item: TodayPage.Upcoming) -> some View {
        HStack(spacing: 12) {
            DateTile(date: item.date, near: item.days_away < 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfText)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            daysAway(item.days_away)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    // ---------- liturgy and activity days (Saint Francis): every one still ahead on the schedule calendar ----------
    @ViewBuilder
    private func specialDaysCard(_ page: TodayPage) -> some View {
        if app.fullApp, let days = page.special_days, !days.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Liturgy & activity days")
                ForEach(Array(days.prefix(allSpecialDays ? days.count : Self.shownSpecialDays).enumerated()),
                        id: \.element) { index, item in
                    if index > 0 { RowLine() }
                    upcomingRow(item)
                }
                if days.count > Self.shownSpecialDays {
                    RowLine()
                    Button { withAnimation(.easeOut(duration: 0.2)) { allSpecialDays.toggle() } } label: {
                        HStack {
                            Text(allSpecialDays ? "That's all on the calendar" : "\(days.count - Self.shownSpecialDays) more on the calendar")
                                .font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                            Spacer()
                            if allSpecialDays {
                                Text("Show less").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                            } else {
                                LinkLabel("Show all")
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(height: 6)
                }
            }
            .tabCard()
        }
    }

    // ---------- GPA: from each class's current letter grade, worked out in code ----------
    @ViewBuilder
    private func gpaCard(_ page: TodayPage) -> some View {
        if linked, page.assignments != nil || page.gpa != nil {
            let reading = schoology.state == .reading
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "GPA", note: page.gpa.map { Self.asOf($0.as_of) } ?? "") {
                    Button { Task { await schoology.read() } } label: {
                        if reading {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Reading…").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.sfMuted)
                            }
                        } else {
                            PillLabel("Evaluate now")
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(reading || schoology.driving)
                }
                if let gpa = page.gpa {
                    HStack(spacing: 0) {
                        gpaNumber(gpa.weighted, "Weighted")
                        gpaNumber(gpa.unweighted, "Unweighted")
                    }
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
                    RowLine()
                    Button { withAnimation(.easeOut(duration: 0.2)) { gpaClasses.toggle() } } label: {
                        HStack {
                            Text("From \(gpa.classes.count) classes' current letter grades")
                                .font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                            Spacer()
                            Image(systemName: gpaClasses ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.sfGoldDark)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if gpaClasses {
                        ForEach(gpa.classes, id: \.self) { course in
                            HStack(spacing: 6) {
                                Text(course.course).font(.system(size: 15)).foregroundStyle(Color.sfText).lineLimit(1)
                                if course.honors {
                                    Text("+1").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.sfGoldDark)
                                }
                                Spacer()
                                Text(course.letter).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfBrown)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 5)
                        }
                        Text("Not your official transcript GPA: it's worked out from your grades right now, with +1 for Honors and AP.")
                            .font(.system(size: 12)).foregroundStyle(Color.sfFaint)
                            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 12)
                    }
                } else {
                    cardNote(reading ? "Reading your grades…" : "hsMate couldn't find letter grades in your Schoology gradebook.")
                }
            }
            .tabCard()
        }
    }

    // ---------- Schoology isn't connected: what connecting adds here ----------
    /// Also stands in while the first read after connecting is under way (or if it failed), until Graded today, Upcoming
    /// Work, and GPA have something to show at the top of the page.
    @ViewBuilder
    private func connectSchoologyCard(_ page: TodayPage) -> some View {
        let state = schoology.state
        let failed: String? = if case .failed(let why) = state { why } else { nil }
        let firstRead = page.assignments == nil && page.gpa == nil && (state == .reading || failed != nil)
        if !schoology.isConnected || firstRead {
            VStack(alignment: .leading, spacing: 0) {
                CardHead(title: "Schoology", note: schoology.isConnected ? "" : "not connected")
                VStack(alignment: .leading, spacing: 12) {
                    Text(!schoology.isConnected
                         ? "Connect your Schoology to see your upcoming work, what was graded today, and your GPA right here. You sign in on Schoology's own page, and your password never reaches hsMate."
                         : failed ?? "Reading your classes, calendar, and grades…")
                        .font(.system(size: 15)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !schoology.isConnected {
                        Button { schoology.connect() } label: { PillLabel("Connect Schoology") }.buttonStyle(.plain)
                    } else if failed != nil {
                        Button { Task { await schoology.read() } } label: { PillLabel("Try again") }.buttonStyle(.plain)
                            .disabled(schoology.driving)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
            }
            .tabCard()
        }
    }

    private func gpaNumber(_ value: Double, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(format: "%.2f", value)).font(.system(size: 30, weight: .bold)).foregroundStyle(Color.sfBrown)
            Text(label).textCase(.uppercase)
                .font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(Color.sfGoldDark)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "as of 9:40 AM" today, "as of Dec 19" before.
    private static func asOf(_ iso: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: iso) else { return "" }
        return "as of " + (Calendar.current.isDateInToday(date)
                           ? date.formatted(date: .omitted, time: .shortened)
                           : date.formatted(.dateTime.month(.abbreviated).day()))
    }

    private func daysAway(_ days: Int) -> some View { DaysAway(days: days) }
}

/// The big square with the day code: brown on Brown days, gold on Gold days, outlined for a liturgy or activity
/// schedule, and a picture when the day has no code (no school, finals). (The demo uses it too.)
struct DayBadge: View {
    let day: TodayPage.Day

    private var fill: Color {
        switch day.kind {
        case "brown": .schoolBrown
        case "gold": .schoolGold
        default: .sfCream
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(fill)
            if day.kind == "special" { RoundedRectangle(cornerRadius: 18).strokeBorder(Color.sfGold, lineWidth: 2) }
            if let badge = day.badge {
                Text(badge).font(.system(size: 38, weight: .heavy))
                    .foregroundStyle(day.kind == "special" ? Color.sfBrown : .white)
            } else {
                Image(systemName: day.kind == "off" ? "sun.max.fill" : "calendar")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(day.kind == "off" ? Color.sfGold : Color.sfBrown)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 78, height: 78)
    }
}

/// "Today" and "Tomorrow" in a gold pill, "in 5 days" after that. (The demo uses it too.)
struct DaysAway: View {
    let days: Int

    var body: some View {
        if days <= 1 {
            Text(days == 1 ? "Tomorrow" : "Today")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Color.sfGold, in: Capsule())
        } else {
            Text("in \(days) days").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
        }
    }
}

/// The little calendar square beside something coming up: "THU 24" this week, "OCT 9" further out. (The demo uses it too.)
struct DateTile: View {
    let date: String   // YYYY-MM-DD
    let near: Bool

    private static let reader: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt   // a calendar date, read and written in the same zone so it can't slip a day
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func part(_ format: String) -> String {
        guard let day = Self.reader.date(from: date) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = .gmt
        formatter.dateFormat = format
        return formatter.string(from: day)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(part(near ? "EEE" : "MMM")).textCase(.uppercase)
                .font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(Color.sfGoldDark)
            Text(part("d")).font(.system(size: 19, weight: .bold)).foregroundStyle(Color.sfBrown)
        }
        .frame(width: 44, height: 46)
        .background(Color.sfCream, in: RoundedRectangle(cornerRadius: 10))
    }
}
