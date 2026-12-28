import Foundation
import Security

// Talks to the same sfMate server as the website (sfmate/app/main.py), with the same bearer-token login.

struct APIError: LocalizedError {
    let status: Int          // 0: couldn't reach the server
    let message: String
    var errorDescription: String? { message }
    var isUnauthorized: Bool { status == 401 }
}

struct SessionResponse: Decodable {
    let token: String
    let name: String
    let setup_done: Bool
}

struct Profile: Codable, Equatable {
    var first_name: String?
    var grade: Int?
    var hobbies: String?
    var favorite_food: String?
    var announcements: [String]?
    var skipped: Bool?
}

struct Me: Decodable {
    let name: String
    let username: String
    let email: String
    let setup_done: Bool
    let profile: Profile?
    let ai_consent: Bool?    // agreed to questions being sent to the AI provider (POST /consent)
    let school_member: Bool? // signed up with an @sfhs.com email: also gets the Daily Announcements (nobody else does)
    let school: SchoolInfo?  // the school picked at sign-up; nil from a server from before schools (Saint Francis)
}

/// A school (sfmate/app/schools.py). `ready` false: hsMate has only a chatbot for it so far (Bellarmine), so the app shows
/// just Chat and My.
struct SchoolInfo: Decodable {
    let id: String
    let name: String
    let ready: Bool
}

struct PendingSignup: Decodable {
    let pending: Bool
    let email: String
}

struct WelcomeResponse: Decodable { let message: String? }

struct AnnouncementStatus: Decodable {
    let available: Bool
    let id: String?
    let date: String?
    let message: String?
}

/// A liturgy or activity day coming up, and the reminder for it (sfmate/app/reminders.py).
struct ReminderDay: Decodable {
    let date: String        // YYYY-MM-DD, the liturgy or activity day itself
    let kind: String        // "liturgy" or "activity"
    let remind_at: String   // ISO 8601: 6 PM school time the day before
    let title: String
    let body: String
}

struct RemindersResponse: Decodable { let days: [ReminderDay] }

/// One of the student's own reminders, "bring cleats" (sfmate/app/my.py). Not the liturgy and activity day ones above.
struct MyReminder: Decodable, Identifiable, Equatable {
    let id: Int
    let text: String
    let due_at: String      // ISO 8601, school time
    let due: Bool           // its time has come and it isn't ticked off
    let done_at: String?
}

struct MyRemindersResponse: Decodable {
    let due: [MyReminder]        // earliest first
    let upcoming: [MyReminder]   // earliest first
    let done: [MyReminder]       // finished in the last week, newest first
}

/// The Today tab (GET /today, sfmate/app/today.py): everything on it except the student's own reminders.
struct TodayPage: Decodable {
    struct Day: Decodable {
        let label: String     // "Wednesday, September 23"
        let badge: String?    // the day code, "B1", when the day has one
        let kind: String      // brown, gold, special (liturgy or activity schedule), off, other
        let title: String     // "Brown day", "No school", "Final Exams"
        let detail: String    // "8:05 AM – 2:30 PM", "Christmas Break"
        let note: String      // "Mass of St. Joseph"
    }
    struct Dish: Decodable, Hashable {
        let name: String      // the cafe's line cut down to the dish
        let price: String
        let note: String      // "Vegetarian"
        let full: String      // the cafe's own wording
    }
    struct Lunch: Decodable {
        let items: [Dish]
        let url: String
    }
    struct Line: Decodable, Hashable {
        let topic: String
        let label: String     // "Birthdays", "Clubs & events"
        let text: String
    }
    struct Announcements: Decodable {
        let state: String     // none (no email today), writing, unavailable, ready
        let lines: [Line]     // one per topic in the student's Announcement Preferences
    }
    struct Upcoming: Decodable, Hashable {
        let date: String      // YYYY-MM-DD
        let title: String
        let detail: String
        let days_away: Int
    }
    /// One thing in the To Do list on the student's own Schoology (Upcoming Work).
    struct Assignment: Decodable, Hashable, Identifiable {
        let key: String?      // "COURSE|title|YYYY-MM-DD": the same assignment from one read to the next
        let date: String      // YYYY-MM-DD
        let time: String      // "8:05 AM"
        let title: String
        let course: String
        let days_away: Int    // below 0 once it's past
        let overdue: Bool?
        var id: String { key ?? "\(course)|\(title)|\(date)" }
    }
    /// Their GPA now, from each class's current letter grade (not the official transcript GPA).
    struct GPA: Decodable {
        struct Class: Decodable, Hashable { let course: String; let letter: String; let honors: Bool }
        let weighted: Double
        let unweighted: Double
        let classes: [Class]
        let as_of: String     // when the gradebook was read (ISO 8601)
    }

    let day: Day
    let lunch: Lunch
    let announcements: Announcements?   // nil unless this is a school (@sfhs.com) account
    let coming_up: [Upcoming]
    let special_days: [Upcoming]?   // Saint Francis's liturgy and activity days after today; nil from an older server
    let assignments: [Assignment]?   // nil unless they've connected their Schoology
    let gpa: GPA?
    let calendar_url: String
}

struct Source: Decodable, Hashable, Identifiable {
    let n: Int
    let title: String
    let url: String
    var id: Int { n }
}

enum StreamEvent {
    case sources([Source])
    case delta(String)
    case status(String)         // the Work tab's steps: "Planning the calculation"
    case browse(BrowseStep)     // the Work tab: the model's next step in the browser
}

/// A step the Work tab's model takes in the Schoology browser: click one of the numbered links or buttons the page
/// was sent with, open a file linked there, or go back.
struct BrowseStep: Decodable {
    let click: Int?
    let back: Bool?
    let home: Bool?      // open Schoology's home page (an assignment question starts there, for its To Do list)
    let open: Int?       // open a file linked there (a PDF, a Google Doc, Slides, Sheet, or Form) and read it
    let label: String?   // the link's words, to show ("Grades")
}

private struct ErrorBody: Decodable { let detail: String? }
private struct EventBody: Decodable {
    let sources: [Source]?
    let delta: String?
    let status: String?
    let browse: BrowseStep?
    let error: String?
    let done: Bool?
}

final class API {
    static let shared = API()

    let baseURL: URL
    var token: String? {
        didSet { Keychain.save(token) }
    }

    private init() {
        #if DEBUG
        // Test builds only: SFMATE_API=http://127.0.0.1:8000 points at a server on this Mac; SFMATE_TOKEN signs in.
        let env = ProcessInfo.processInfo.environment
        if let override = env["SFMATE_API"], let url = URL(string: override) {
            baseURL = url
        } else {
            baseURL = URL(string: "https://sfmate.onrender.com")!
        }
        token = env["SFMATE_TOKEN"] ?? Keychain.load()
        #else
        baseURL = URL(string: "https://sfmate.onrender.com")!
        token = Keychain.load()
        #endif
    }

    private func request(_ path: String, method: String, body: (any Encodable)?, timeout: TimeInterval,
                         headers: [String: String] = [:]) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        return req
    }

    private static func failure(_ status: Int, _ data: Data) -> APIError {
        let detail = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.detail
        if status == 404 && (detail == nil || detail == "Not Found") {   // the server is older than this app
            return APIError(status: status, message: "This part of hsMate isn't on its server yet. Try again in a few minutes.")
        }
        return APIError(status: status, message: detail ?? "Something went wrong (\(status))")
    }

    private static let lost = APIError(status: 0, message: "Couldn't reach the hsMate server. Check your connection and try again.")

    private static func unreachable(_ error: Error) -> APIError {
        if (error as? URLError)?.code == .cancelled { return APIError(status: -1, message: "Stopped") }
        return lost
    }

    /// A JSON request; the server's "detail" message becomes the error.
    /// The 4-minute timeout covers the GPU waking up (the welcome message uses the model).
    func send<T: Decodable>(_ path: String, method: String = "GET", body: (any Encodable)? = nil,
                            timeout: TimeInterval = 240) async throws -> T {
        let req = try request(path, method: method, body: body, timeout: timeout)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw Self.unreachable(error)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.failure(status, data) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// A streamed answer (Server-Sent Events): {sources} and {delta} pieces, then {done}; {error} ends it with a message.
    /// With a `requestID` the server keeps writing the answer if the connection drops; GET answers/{id} picks it back up.
    func stream(_ path: String, method: String = "POST", body: (any Encodable)?,
                requestID: String? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try request(path, method: method, body: body, timeout: 300,   // cold starts can take minutes
                                          headers: requestID.map { ["X-Request-ID": $0] } ?? [:])
                    let (bytes, response): (URLSession.AsyncBytes, URLResponse)
                    do {
                        (bytes, response) = try await URLSession.shared.bytes(for: req)
                    } catch {
                        throw Self.unreachable(error)
                    }
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw Self.failure(status, data)
                    }
                    var done = false
                    for try await line in bytes.lines {   // ": ok" keep-alive comments are skipped
                        guard line.hasPrefix("data: "),
                              let event = try? JSONDecoder().decode(EventBody.self, from: Data(line.dropFirst(6).utf8))
                        else { continue }
                        if let sources = event.sources { continuation.yield(.sources(sources)) }
                        if let delta = event.delta { continuation.yield(.delta(delta)) }
                        if let status = event.status { continuation.yield(.status(status)) }
                        if let browse = event.browse { continuation.yield(.browse(browse)) }
                        if let error = event.error { throw APIError(status: 200, message: error) }
                        if event.done == true { done = true; break }
                    }
                    guard done else { throw Self.lost }   // ended without {done}: the connection dropped mid-answer
                    continuation.finish()
                } catch let error as APIError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? APIError(status: -1, message: "Stopped") : Self.unreachable(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The Stop button: otherwise the server would finish the answer, in case the app came back for it.
    func stopAnswer(_ requestID: String) async {
        struct OK: Decodable {}
        let _: OK? = try? await send("answers/\(requestID)", method: "DELETE", timeout: 20)
    }
}

/// The login token lives in the iPhone Keychain, not in plain app storage.
enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.sfmate.app",
        kSecAttrAccount as String: "session",
    ]

    static func save(_ token: String?) {
        SecItemDelete(query as CFDictionary)
        guard let token else { return }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
