import Foundation
import PDFKit
import WebKit

/// A file linked from the student's Schoology that the Work tab's model can read: a PDF (a Schoology attachment or a
/// Drive file), or a Google Doc, Slides, Sheet, or Form. The browser shows it, so the student sees what's read, and its
/// text is fetched here on the phone with the browser's own sign-in (its Schoology and Google cookies): Docs, Slides, and
/// Sheets by Google's text export, a Form from its page, a PDF by its bytes through PDFKit. The server never contacts
/// Schoology or Google (sfmate/app/files.py has what the model sees of it, and the same rules for which links are files).
struct LinkedFile {
    enum Kind: String { case pdf, doc, slides, sheet, form, drive }

    let kind: Kind
    let url: URL       // the file's own address (Schoology's /link?path= redirect opened up)
    let id: String?    // a Google file's id

    static let maxBytes = 25_000_000
    static let maxText = 60_000

    /// The file a link goes to, if it's one the app can read.
    init?(_ link: URL) {
        var url = link
        if BrowseGuard.isSchoology(url.host), url.path == "/link" || url.path == "/link/",
           let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "path" })?.value,
           let target = URL(string: inner), ["http", "https"].contains(target.scheme?.lowercased() ?? "") {
            url = target
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let host = url.host?.lowercased() ?? "", path = url.path
        self.url = url
        if BrowseGuard.isSchoology(host) {
            guard path.lowercased().hasSuffix(".pdf") else { return nil }   // an attachment: /attachment/<id>/source/<x>.pdf
            kind = .pdf; id = nil
        } else if host == "docs.google.com" {
            let kinds: [Substring: Kind] = ["document": .doc, "presentation": .slides, "spreadsheets": .sheet, "forms": .form]
            guard let match = path.firstMatch(of: #/^\/(document|presentation|spreadsheets|forms)\/(u\/\d+\/)?d\/(e\/)?([\w-]{10,})/#),
                  let found = kinds[match.output.1] else { return nil }
            kind = found; id = String(match.output.4)
        } else if host == "forms.gle" || host == "forms.google.com" {
            guard path.count > 2 else { return nil }
            kind = .form; id = nil
        } else if host == "drive.google.com" {
            if let match = path.firstMatch(of: #/^\/file\/(u\/\d+\/)?d\/([\w-]{10,})/#) {
                id = String(match.output.2)
            } else if path == "/open" || path == "/uc",
                      let found = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value,
                      !found.isEmpty {
                id = found
            } else {
                return nil
            }
            kind = .drive
        } else {
            return nil
        }
    }

    /// Google's own pages for its files (any view of one), which the browser may show while the model drives.
    static func isViewer(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? "", path = url.path
        if host == "docs.google.com" {
            return path.firstMatch(of: #/^\/(document|presentation|spreadsheets|forms)\/(u\/\d+\/)?d\//#) != nil
        }
        if host == "drive.google.com" { return path.hasPrefix("/file/") || path == "/open" || path == "/uc" }
        return host == "forms.gle" || host == "drive.usercontent.google.com"
    }

    /// What the browser opens: the file itself, in Google's read-only view where there is one.
    var showURL: URL {
        switch kind {
        case .doc: URL(string: "https://docs.google.com/document/d/\(id!)/preview")!
        case .slides: URL(string: "https://docs.google.com/presentation/d/\(id!)/preview")!
        case .sheet: URL(string: "https://docs.google.com/spreadsheets/d/\(id!)/preview")!
        case .drive: URL(string: "https://drive.google.com/file/d/\(id!)/preview")!
        case .pdf, .form: url
        }
    }

    /// Where its text comes from: Google's export, or the file's own bytes. A Form is read from its page.
    var textURL: URL? {
        switch kind {
        case .doc: URL(string: "https://docs.google.com/document/d/\(id!)/export?format=txt")
        case .slides: URL(string: "https://docs.google.com/presentation/d/\(id!)/export/txt")
        case .sheet: URL(string: "https://docs.google.com/spreadsheets/d/\(id!)/export?format=csv")
        case .drive: URL(string: "https://drive.google.com/uc?export=download&id=\(id!)")
        case .pdf: url
        case .form: nil
        }
    }

    // ---------- reading it ----------
    struct Read: Codable {
        var name: String
        let kind: String
        let url: String
        var text: String = ""
        var pages: Int? = nil
        var error: String? = nil
    }

    enum Failure: Error {
        case why(String)
        var message: String { switch self { case .why(let text): text } }
    }

    /// The file's bytes (or Google's text export of it) and their type, fetched with the browser's own cookies, copied
    /// into a session of its own that's kept in memory only.
    func download(cookies: [HTTPCookie], userAgent: String?) async throws -> (Data, String) {
        guard let source = textURL else { throw Failure.why("there's nothing to fetch for it") }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        if let userAgent { config.httpAdditionalHeaders = ["User-Agent": userAgent] }
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: source)
        defer { try? FileManager.default.removeItem(at: file) }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size <= Self.maxBytes else { throw Failure.why("it's too big to read here") }
        if let landed = response.url, landed.host == "accounts.google.com" || (BrowseGuard.isSchoology(landed.host) && landed.path.contains("login")) {
            throw Failure.why("it asked you to sign in, so it may not be shared with your school account")
        }
        let http = response as? HTTPURLResponse
        guard let http, (200..<300).contains(http.statusCode) else {
            let code = http?.statusCode ?? 0
            throw Failure.why(code == 401 || code == 403 || code == 404 ? "you may not have access to it" : "it didn't load (\(code))")
        }
        return (try Data(contentsOf: file), (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased())
    }

    /// The text in what `download` fetched: a PDF's through PDFKit (with its page count), a Google export's as it is.
    func text(of data: Data, type: String) throws -> (String, Int?) {
        if data.starts(with: Array("%PDF".utf8)) { return try Self.pdfText(data) }
        if type.contains("text/html") {   // a sign-in page or Drive's "can't scan this file" page, not the file
            throw Failure.why(kind == .drive ? "Drive wouldn't hand it over (it may be too big, or not a PDF)" : "it asked you to sign in")
        }
        guard kind != .pdf, kind != .drive || type.hasPrefix("text/") else {
            throw Failure.why("it isn't a PDF, and only PDFs and Google files can be read")
        }
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return (String(text.prefix(Self.maxText)), nil)
    }

    static func pdfText(_ data: Data) throws -> (String, Int?) {
        guard let pdf = PDFDocument(data: data) else { throw Failure.why("it isn't a PDF that can be opened") }
        guard !pdf.isLocked else { throw Failure.why("it's password-protected") }
        var text = ""
        for i in 0..<pdf.pageCount where text.count < maxText {
            if let page = pdf.page(at: i)?.string { text += page + "\n" }
        }
        return (String(text.prefix(maxText)), pdf.pageCount)
    }
}
