import Foundation

/// What the Today page keeps about the student's Schoology on this iPhone (and nowhere else): the assignments they
/// chose not to track in Upcoming Work, and the grades it has seen, to tell what was graded each day. Each read of
/// their gradebook is compared with the last: a score it hadn't seen (or a changed one) was graded that day.
@Observable
final class SchoologyTracking {
    static let shared = SchoologyTracking()

    struct Graded: Codable, Hashable {
        let key: String      // the assignment (Item.key)
        let day: String      // yyyy-MM-dd on this iPhone: the day sfMate first saw the grade
        let course: String
        let title: String
        let score: String    // "8/10"
    }

    /// One graded assignment in their gradebook, as the server reads it (POST schoology/snapshot).
    struct Item: Decodable {
        let key: String      // "COURSE|period|title|due": the same assignment from one read to the next
        let course: String
        let title: String
        let score: String
    }

    private struct Saved: Codable {
        var hidden: [String: String] = [:]   // assignment key -> the day they said not to track it
        var seen: [String: String] = [:]     // graded item key -> its score, as of the last read
        var courses: [String] = []           // the classes in their gradebook, graded yet or not
        var log: [Graded] = []               // newest first
    }

    private static let defaultsKey = "schoology.tracking"
    private static let keepDays = 60
    private var saved: Saved

    private init() {
        saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    // ---------- Upcoming Work: "Don't track" ----------
    func isHidden(_ key: String) -> Bool { saved.hidden[key] != nil }

    func hide(_ key: String) {
        saved.hidden[key] = Self.day()
        save()
    }

    func trackAgain(_ keys: [String]) {
        for key in keys { saved.hidden[key] = nil }
        save()
    }

    /// The To Do list as just read: a "Don't track" for something that's left it is forgotten two weeks on.
    func dropHidden(notIn keys: Set<String>) {
        let cutoff = Self.day(Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date())
        let kept = saved.hidden.filter { keys.contains($0.key) || $0.value >= cutoff }
        guard kept.count != saved.hidden.count else { return }
        saved.hidden = kept
        save()
    }

    // ---------- Graded today ----------
    var gradedToday: [Graded] {
        let today = Self.day()
        return saved.log.filter { $0.day == today }
    }

    /// A fresh read of their gradebook: its graded assignments, and every class in it. The first read only sets the
    /// starting point, and so does a class that wasn't in the gradebook before (its grades aren't new, just new to
    /// sfMate). A class that was there with nothing graded yet is known, so its first grades show.
    func noteGraded(_ items: [Item], courses: [String]) {
        guard !courses.isEmpty else { return }   // the gradebook didn't read: nothing to compare
        let today = Self.day()
        let known = Set(saved.courses)
        let new = items.filter { known.contains($0.course) && saved.seen[$0.key] != $0.score }
            .map { Graded(key: $0.key, day: today, course: $0.course, title: $0.title, score: $0.score) }
        let read = Set(courses)
        saved.seen = saved.seen.filter { !read.contains(Self.course(of: $0.key)) }   // a grade taken away drops out
        for item in items { saved.seen[item.key] = item.score }
        saved.courses = known.union(read).sorted()
        if !new.isEmpty {
            saved.log.removeAll { old in new.contains { $0.day == old.day && $0.key == old.key } }
            saved.log.insert(contentsOf: new, at: 0)
        }
        save()
    }

    /// Signing out, or disconnecting Schoology: none of it stays on this iPhone.
    func forget() {
        saved = Saved()
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }

    private func save() {
        let oldest = Self.day(Calendar.current.date(byAdding: .day, value: -Self.keepDays, to: Date()) ?? Date())
        saved.log.removeAll { $0.day < oldest }
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    private static func course(of key: String) -> String {
        String(key.prefix { $0 != "|" })
    }

    private static func day(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
