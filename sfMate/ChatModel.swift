import SwiftUI
import UIKit

struct ChatMessage: Identifiable {
    enum Role { case user, bot }
    enum State { case waiting, streaming, done, stopped, failed }

    let id = UUID()
    let role: Role
    var text: String
    var historyText: String? = nil      // what the server sees for this turn, if different from what's shown
    var sources: [Source] = []
    var state: State = .done
    var waking = false                   // no answer after a few seconds: the GPU is probably starting up
    var status: String? = nil            // the Work tab's step under way ("Planning the calculation")
    var prompt: AnnouncementStatus? = nil // "Daily announcements are out. Want me to summarize?"
}

/// The browser the Work tab's model drives (Schoology.swift).
protocol WorkBrowser: AnyObject {
    func look() async -> Schoology.BrowserPage?
    func perform(_ step: BrowseStep) async
    func beginDriving()
    func endDriving()
    func goHome() async
    var unavailable: String { get }
}

/// One conversation: what's on screen, what's sent as history, and the answer streaming in. The Chat tab's goes to
/// /chat. The Work tab's goes to /work one step at a time: the page the browser is on goes up, the model's step (a
/// click) comes back and is done in the browser, and the page it leads to goes up, until the answer comes.
@Observable
final class ChatModel {
    let path: String
    let browser: WorkBrowser?

    init(path: String = "chat", browser: WorkBrowser? = nil) {
        self.path = path
        self.browser = browser
    }

    static let historyTurns = 6   // messages of context sent with each question (the server keeps the last 6 too)
    static let pickups = 3        // tries at picking an answer back up after its connection drops
    static let browseSteps = 12   // clicks for one Work question, at most (the server stops the model at 8)

    var messages: [ChatMessage] = []
    var welcomeNote: String?
    var welcomeLoading = false
    var busy: Bool { task != nil }

    private var task: Task<Void, Never>?
    private var requestID: String?   // the answer being written (the server knows it by this, for pickups and Stop)
    private var shownAnnouncementID: String?
    private var welcomeFor: String?

    var showingWelcome: Bool { messages.allSatisfy { $0.prompt != nil } }

    // ---------- welcome ----------
    func loadWelcome(for app: AppModel) async {
        guard app.hasAIConsent, let profile = app.me?.profile, profile.skipped != true, app.firstName != nil else {
            welcomeNote = nil
            return
        }
        let key = "\(profile.first_name ?? "")|\(profile.grade ?? 0)|\(profile.hobbies ?? "")|\(profile.favorite_food ?? "")"
        guard key != welcomeFor else { return }
        welcomeFor = key
        welcomeLoading = true
        defer { welcomeLoading = false }
        do {
            let r: WelcomeResponse = try await API.shared.send("welcome", method: "POST")
            welcomeNote = r.message
        } catch {
            app.handle(error)
            welcomeNote = nil   // keep the generic welcome
        }
    }

    // ---------- asking ----------
    func send(_ raw: String, app: AppModel) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        if let browser {
            browse(text, history: history(), browser: browser, app: app)
            return
        }
        struct Body: Encodable { let message: String; let history: [[String: String]] }
        stream(path, body: Body(message: text, history: history()), shown: text, historyText: text, app: app)
    }

    func stop() {
        task?.cancel()
        if let requestID { Task { await API.shared.stopAnswer(requestID) } }
    }

    func newChat() {
        stop()
        messages = []
        shownAnnouncementID = nil
    }

    private func history() -> [[String: String]] {
        let turns = messages.filter { $0.prompt == nil && ($0.role == .user || $0.state == .done || $0.state == .stopped) }
            .filter { !($0.role == .bot && $0.text.isEmpty) }
            .map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.historyText ?? $0.text] }
        return Array(turns.suffix(Self.historyTurns))
    }

    private func stream(_ path: String, body: any Encodable, shown: String, historyText: String, app: AppModel) {
        guard app.hasAIConsent else {   // nothing goes to the AI before the student agrees (e.g. launched offline)
            Task { await app.requireConsent() }
            return
        }
        messages.append(ChatMessage(role: .user, text: shown, historyText: historyText))
        messages.append(ChatMessage(role: .bot, text: "", state: .waiting))
        let index = messages.count - 1

        task = Task {
            let waking = Task {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, messages.indices.contains(index), messages[index].text.isEmpty {
                    messages[index].waking = true
                }
            }
            let backgroundTime = BackgroundTime()
            defer { waking.cancel(); backgroundTime.end(); task = nil; self.requestID = nil }
            _ = await call(path, body: body, into: index, app: app)
        }
    }

    /// The Work tab: the model works through the student's Schoology in the browser, one step per call, until it answers.
    private func browse(_ text: String, history: [[String: String]], browser: WorkBrowser, app: AppModel) {
        guard app.hasAIConsent else {
            Task { await app.requireConsent() }
            return
        }
        messages.append(ChatMessage(role: .user, text: text))
        messages.append(ChatMessage(role: .bot, text: "", state: .waiting))
        let index = messages.count - 1
        task = Task {
            let backgroundTime = BackgroundTime()
            browser.beginDriving()
            await drive(text, history: history, browser: browser, app: app, into: index)
            await browser.goHome()   // every question ends back on Home, ready for the next
            browser.endDriving(); backgroundTime.end(); task = nil; self.requestID = nil
        }
    }

    private func drive(_ text: String, history: [[String: String]], browser: WorkBrowser, app: AppModel, into index: Int) async {
        struct Body: Encodable {
            let message: String
            let history: [[String: String]]
            let run: String
            let page: Schoology.BrowserPage
        }
        let run = UUID().uuidString   // this question: the server keeps its steps under this
        var modelStepped = false      // the model has taken a step (going to Home first is the server's, not the model's)
        messages[index].status = "Opening your Schoology"
        for step in 0... {
            let page = await browser.look()
            guard !Task.isCancelled, messages.indices.contains(index) else { return stopped(index) }
            guard let page else { return fail(index, browser.unavailable) }
            messages[index].status = "Reading “\(page.shortTitle)”"
            let body = Body(message: text, history: history, run: run, page: page)
            guard case .browse(let next) = await call(path, body: body, into: index, app: app,
                                                      wakingNote: !modelStepped) else { return }   // a cold GPU: its first step
            modelStepped = modelStepped || next.home != true
            guard step < Self.browseSteps else {
                return fail(index, "I couldn't find that in your Schoology. Try asking again, a bit more specifically.")
            }
            messages[index].status = next.home == true ? "Going to Home" : next.back == true ? "Going back"
                : next.open != nil ? "Opening “\(next.label ?? "a file")”" : "Clicking “\(next.label ?? "a link")”"
            await browser.perform(next)
            guard !Task.isCancelled, messages.indices.contains(index) else { return stopped(index) }
        }
    }

    private enum CallEnd { case answered, browse(BrowseStep), over }

    /// One streamed call, written into messages[index], picked back up if its connection drops. `.over` when it failed
    /// or was stopped (already shown) or the message is gone. With `wakingNote` (the Work tab's first step, where the
    /// text stays empty across several calls) the waking note shows when the model has sent nothing for a few seconds.
    private func call(_ path: String, body: any Encodable, into index: Int, app: AppModel, wakingNote: Bool = false) async -> CallEnd {
        let requestID = UUID().uuidString
        self.requestID = requestID
        let waking = wakingNote ? Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, messages.indices.contains(index) { messages[index].waking = true }
        } : nil
        defer {
            waking?.cancel()
            if wakingNote, messages.indices.contains(index) { messages[index].waking = false }
        }
        var call: (path: String, method: String, body: (any Encodable)?) = (path, "POST", body)
        var pickups = 0
        while true {
            var replaying = pickups > 0   // a pickup sends the whole answer again, from the start
            var browse: BrowseStep?
            do {
                for try await event in API.shared.stream(call.path, method: call.method, body: call.body,
                                                         requestID: requestID) {
                    guard messages.indices.contains(index) else { return .over }   // "New chat" cleared it
                    if replaying {
                        messages[index].text = ""
                        messages[index].sources = []
                        replaying = false
                    }
                    if case .sources = event {} else if wakingNote {   // the model's own first word, not the server's hello
                        waking?.cancel()
                        messages[index].waking = false
                    }
                    switch event {
                    case .sources(let sources): messages[index].sources = sources
                    case .delta(let piece):
                        messages[index].text += piece
                        messages[index].state = .streaming
                        messages[index].waking = false
                        messages[index].status = nil
                    case .status(let step): messages[index].status = step
                    case .browse(let step): browse = step
                    }
                }
                guard messages.indices.contains(index) else { return .over }
                if Task.isCancelled {   // Stop: the stream just ends
                    stopped(index)
                    return .over
                }
                if messages[index].text.isEmpty {
                    if let browse { return .browse(browse) }
                    fail(index, "Empty response from the model.")
                    return .over
                }
                messages[index].state = .done
                return .answered
            } catch let error as APIError where error.status == 0 && pickups < Self.pickups {
                // The connection dropped mid-answer, almost always because they switched apps and iOS suspended
                // this one. The server kept writing it: pick it back up once the app is on screen again.
                pickups += 1
                await Self.untilOnScreen()
                try? await Task.sleep(for: .seconds(pickups == 1 ? 0.3 : 2))   // let the network come back first
                guard !Task.isCancelled, messages.indices.contains(index) else {
                    if messages.indices.contains(index) { messages[index].state = .stopped }
                    return .over
                }
                call = ("answers/\(requestID)", "GET", nil)
            } catch {
                guard messages.indices.contains(index) else { return .over }
                if let error = error as? APIError, error.status == -1 {
                    messages[index].state = .stopped
                } else {
                    app.handle(error)
                    fail(index, error.localizedDescription)
                }
                return .over
            }
        }
    }

    private func stopped(_ index: Int) {
        guard messages.indices.contains(index) else { return }
        messages[index].state = .stopped
        messages[index].status = nil
    }

    /// A suspended app can't reconnect: wait until it's back on screen.
    private static func untilOnScreen() async {
        while UIApplication.shared.applicationState != .active, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func fail(_ index: Int, _ message: String) {
        guard messages.indices.contains(index) else { return }
        messages[index].state = .failed
        messages[index].waking = false
        messages[index].status = nil
        messages[index].text = message
    }

    // ---------- Daily Announcements ----------
    func checkAnnouncements(app: AppModel) async {
        guard app.isSchoolMember else { return }   // the Daily Announcements are for @sfhs.com accounts only
        do {
            let status: AnnouncementStatus = try await API.shared.send("announcements/status", timeout: 20)
            guard status.available, let id = status.id, id != shownAnnouncementID else { return }
            shownAnnouncementID = id
            messages.append(ChatMessage(role: .bot, text: status.message ?? "Daily announcements are out. Want me to summarize?",
                                        prompt: status))
        } catch {
            app.handle(error)   // offline for a moment: try again next time
        }
    }

    private func closePrompt(_ id: UUID) -> AnnouncementStatus? {
        guard let i = messages.firstIndex(where: { $0.id == id }), let status = messages[i].prompt else { return nil }
        messages[i].prompt = AnnouncementStatus(available: false, id: status.id, date: status.date, message: status.message)
        return status
    }

    func summarize(prompt id: UUID, app: AppModel) {
        guard !busy, let status = closePrompt(id), let annID = status.id else { return }
        struct Body: Encodable { let id: String }
        stream("announcements/summary", body: Body(id: annID), shown: "Yes",
               historyText: "Summarize the Daily Announcements from \(status.date ?? "today").", app: app)
    }

    func decline(prompt id: UUID) {
        guard let status = closePrompt(id), let annID = status.id else { return }
        struct Body: Encodable { let id: String }
        struct OK: Decodable {}
        Task { let _: OK? = try? await API.shared.send("announcements/dismiss", method: "POST", body: Body(id: annID), timeout: 20) }
        messages.append(ChatMessage(role: .user, text: "No thanks"))
        messages.append(ChatMessage(role: .bot, text: "No worries. If you change your mind, just ask me what's in today's announcements."))
    }
}

/// Extra running time from iOS (about 30 seconds) after the student switches apps, so a quick trip away doesn't cut the
/// answer off. Past that iOS suspends the app, and the answer is picked back up from the server when they return.
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "sfMate answer") { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
