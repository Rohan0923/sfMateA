import Security
import SwiftUI
import WebKit

/// The student's own Schoology (sfhs.schoology.com), in a browser inside the app.
///
/// - The student signs in on Schoology's (and Google's) own pages. sfMate never sees the password or the Schoology
///   login; it gets only the text of the pages read.
/// - The Work tab: sfMate's model drives this browser, on screen, one step at a time. The app sends the page it's on
///   (its text and its numbered links and buttons), the model picks one to click (or answers), the app clicks it, and
///   so on (`look` and `perform`; the server side is sfmate/app/work.py).
/// - It only reads: while it drives, BrowseGuard refuses form submissions, other sites, and action buttons (Submit,
///   Post, Start, Mark as Complete), and leaves those unnumbered. The student's own taps are never limited.
/// - It can open a file linked from a Schoology page (a PDF, or a Google Doc, Slides, Sheet, or Form): the browser
///   shows it, and its text is read here with the browser's own sign-in (`open`, LinkedFile.swift).
/// - For the Chat tab and the Today page: the app reads the same pages the student would (home, courses, grades, this
///   month's and next month's calendar) and sends their text (`read`; sfmate/app/schoology.py builds the summary).
/// - Schoology's login is a browser-session cookie, which iOS drops when the app closes. It's kept in the Keychain and
///   put back on the next launch, so the student doesn't sign in again every time.
/// - The server keeps what it's sent in memory for a few hours. The app reads again when it's opened, if it's been a while.
@Observable
final class Schoology: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = Schoology()
    #if DEBUG   // test builds only: SFMATE_SCHOOLOGY=http://127.0.0.1:8765 stands in pages on this Mac (LinkSelfTest)
    static let base = URL(string: ProcessInfo.processInfo.environment["SFMATE_SCHOOLOGY"] ?? "https://sfhs.schoology.com")!
    #else
    static let base = URL(string: "https://sfhs.schoology.com")!
    #endif
    static let staleAfter: TimeInterval = 15 * 60

    enum State: Equatable {
        case off            // never connected, or disconnected
        case signingIn      // the sign-in sheet is up
        case reading
        case connected
        case needsSignIn    // Schoology ended the login: the student signs in again
        case failed(String)
    }

    var state: State
    var showingSignIn = false
    private(set) var currentPage = "sfhs.schoology.com"   // shown above the Work tab's live browser
    private(set) var lastRead: Date?
    private(set) var driving = false       // the Work tab's model is using the browser
    private(set) var activity: String?     // what it's doing, shown on the browser ("Clicking “Grades”")
    private var navigationsStarted = 0
    private var reading: LinkedFile.Read?          // the file the model opened, while the browser shows it
    private var cameFrom: WKBackForwardListItem?   // the Schoology page it was opened from: BACK goes there
    private var filesOpened = 0                    // this question's (the server allows 2; this is the app's own stop)
    private var refused: String?                   // a step the guard refused, told to the model with the next page
    let webView: WKWebView

    private var connected: Bool {
        get { UserDefaults.standard.bool(forKey: "schoology.connected") }
        set { UserDefaults.standard.set(newValue, forKey: "schoology.connected") }
    }
    private var loadWaiter: CheckedContinuation<Void, Never>?
    private var cookiesRestored = false

    /// Keeps the data the calendar page fetches for itself: its events, each with its date and course. And notes each
    /// request a page makes that isn't a GET (what "Like" or "Mark as Complete" sends, without leaving the page), and
    /// refuses them after a click by the model when BrowseGuard.requests is "block".
    private static let captureScript = """
    (function(){
      window.__sfCaptured = []; window.__sfmSent = [];
      function acts(m, url){
        m = String(m || 'GET').toUpperCase();
        if (m === 'GET' || m === 'HEAD') return false;
        var block = window.__sfmGuard === 'block';
        if (window.__sfmSent.length < 50) window.__sfmSent.push((block ? 'blocked ' : '') + m + ' ' + String(url).slice(0, 200));
        return block;
      }
      var fetch0 = window.fetch;
      if (fetch0) window.fetch = function(input, init){
        if (acts((init && init.method) || (input && input.method), (input && input.url) || input))
          return Promise.reject(new TypeError('hsMate only reads'));
        return fetch0.apply(this, arguments); };
      function keep(url, body){ try { if (/\\/calendar\\//.test(String(url)) && body && body.length < 3000000)
        window.__sfCaptured.push(body); } catch(e){} }
      var open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(m, u){ this.__sfUrl = u; this.__sfMethod = m; return open.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function(){ var x = this;
        if (acts(x.__sfMethod, x.__sfUrl)) throw new DOMException('hsMate only reads', 'NotAllowedError');
        x.addEventListener('load', function(){ if (typeof x.responseText === 'string') keep(x.__sfUrl, x.responseText); });
        return send.apply(this, arguments); };
    })();
    """

    /// What's read from each page: its text, its table rows (the gradebook's scores sit in collapsed rows, which
    /// innerText skips), and any calendar events captured.
    private static let readScript = """
    (function(){
      var events = [];
      (window.__sfCaptured || []).forEach(function(body){
        try { var d = JSON.parse(body); if (Array.isArray(d)) d.forEach(function(e){ if (e && e.start) events.push({
          title: String(e.title || ''), start: String(e.start), course: String(e.content_title || ''), type: String(e.e_type || '')}); });
        } catch(err){}
      });
      return JSON.stringify({text: document.body ? document.body.innerText : '',
        rows: Array.from(document.querySelectorAll('tr')).map(function(tr){ return tr.textContent.replace(/\\s+/g, ' ').trim(); })
              .filter(function(t){ return t; }),
        events: events});
    })()
    """

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.addUserScript(WKUserScript(source: Self.captureScript, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        state = .off
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        state = connected ? .connected : .off
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif
    }

    var isConnected: Bool { connected }

    #if DEBUG
    /// LinkSelfTest only: as if Schoology were connected (its pages are stand-ins served on this Mac).
    func connectForSelfTest() {
        connected = true
        cookiesRestored = true
        state = .connected
    }
    #endif

    // ---------- connecting ----------
    func connect() {
        state = .signingIn
        showingSignIn = true
        webView.load(URLRequest(url: Self.base))
    }

    func cancelSignIn() {
        showingSignIn = false
        state = connected ? .needsSignIn : .off
    }

    /// The sign-in reached Schoology itself: close the sheet and read.
    private func signedIn() {
        guard state == .signingIn else { return }
        showingSignIn = false
        connected = true
        Task {
            await saveCookies()
            await read()
        }
    }

    /// Takes everything off this iPhone (the login, the Google sign-in in this browser, what was read) and off the server.
    func disconnect() async {
        struct OK: Decodable {}
        let _: OK? = try? await API.shared.send("schoology", method: "DELETE", timeout: 20)
        await forgetHere()
    }

    /// Signing out of sfMate: the next person to sign in on this iPhone mustn't get this student's Schoology.
    func forgetHere() async {
        connected = false
        lastRead = nil
        SchoologyTracking.shared.forget()
        cookiesRestored = false
        CookieVault.save(nil)
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        state = .off
    }

    // ---------- reading ----------
    /// When the app comes to the front: read again if it's been a while, or if the server lost it (a restart).
    func refreshIfStale() async {
        guard connected, state != .reading, state != .signingIn, state != .needsSignIn else { return }
        if let lastRead, Date().timeIntervalSince(lastRead) < Self.staleAfter {
            struct Status: Decodable { let connected: Bool }
            if let status: Status = try? await API.shared.send("schoology", timeout: 20), status.connected { return }
        }
        await read()
    }

    func read() async {
        guard connected, state != .reading, !driving else { return }   // the Work tab's model has the browser
        state = .reading
        await restoreCookies()
        do {
            let courses = try await page("courses")
            var calendar = try await page("calendar")
            if let next = Self.nextMonth(of: webView.url) {   // "what's due next week?" near the end of a month
                let more = try await page(next)
                calendar.events += more.events
            }
            let grades = try await page("grades/grades")
            let home = try await page("home")   // last, so the Work tab's browser is left on Home
            struct Snapshot: Encodable {
                let home_text: String, courses_text: String, grades_text: String
                let grade_rows: [String], events: [PageRead.Event]
            }
            struct Saved: Decodable { let connected: Bool; let graded: [SchoologyTracking.Item]?; let courses: [String]? }
            let saved: Saved = try await API.shared.send("schoology/snapshot", method: "POST", body: Snapshot(
                home_text: home.text, courses_text: courses.text, grades_text: grades.text,
                grade_rows: grades.rows, events: calendar.events), timeout: 60)
            if connected {   // not signed out while it was sending
                SchoologyTracking.shared.noteGraded(saved.graded ?? [], courses: saved.courses ?? [])   // for Today
            }
            await saveCookies()
            lastRead = Date()
            state = .connected
        } catch ReadError.signedOut {
            state = .needsSignIn
        } catch {
            state = .failed((error as? APIError)?.message ?? "Couldn't read your Schoology. Try again in a bit.")
        }
    }

    private enum ReadError: Error { case signedOut, empty }

    struct PageRead: Decodable {
        struct Event: Codable { let title: String; let start: String; let course: String; let type: String }
        var text: String
        var rows: [String]
        var events: [Event]
    }

    /// Opens one Schoology page and reads it. A page that comes back empty gets one more try.
    private func page(_ path: String) async throws -> PageRead {
        for attempt in 0..<2 {
            await load(Self.base.appendingPathComponent(path))
            try? await Task.sleep(for: .seconds(attempt == 0 ? 2 : 4))   // pages that fill in with JavaScript
            guard let url = webView.url, url.host == Self.base.host, !url.path.contains("login") else {
                throw ReadError.signedOut   // sent to Google or Schoology's sign-in page
            }
            if let json = try? await webView.evaluateJavaScript(Self.readScript) as? String,
               let read = try? JSONDecoder().decode(PageRead.self, from: Data(json.utf8)),
               !read.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return read
            }
        }
        throw ReadError.empty
    }

    /// The calendar lands on /calendar/<id>/2026-12; next month is /calendar/<id>/2027-01.
    private static func nextMonth(of url: URL?) -> String? {
        guard let url, url.pathComponents.count >= 4, url.pathComponents[1] == "calendar" else { return nil }
        let month = url.pathComponents[3]
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        let (year, m) = parts[1] == 12 ? (parts[0] + 1, 1) : (parts[0], parts[1] + 1)
        return "calendar/\(url.pathComponents[2])/\(String(format: "%04d-%02d", year, m))"
    }

    private func load(_ url: URL) async {
        await withCheckedContinuation { cont in
            loadWaiter?.resume()
            loadWaiter = cont
            webView.load(URLRequest(url: url))
        }
    }

    private func finishLoad() {
        loadWaiter?.resume()
        loadWaiter = nil
    }

    // ---------- the Work tab's model, driving the browser ----------
    /// The page as the model reads it: its text, its table rows (the gradebook's scores sit in collapsed rows, which
    /// innerText skips), calendar events captured, and every visible link and button, numbered. Each gets a
    /// data-sfm-id, so the number the model picks is the element that gets clicked. Links to other sites come apart
    /// ("external": a Google Doc it can open, a Canva link it can't), and action buttons (BrowseGuard) aren't numbered:
    /// only their words go, as "locked".
    private static let lookScript = "(function(){\n" + BrowseGuard.lockScript + """
      document.querySelectorAll('[data-sfm-id]').forEach(function(e){ e.removeAttribute('data-sfm-id'); });
      function clean(t){ return String(t || '').replace(/\\s+/g, ' ').trim(); }
      function cut(t, n){ t = t.slice(0, n); return /[\\uD800-\\uDBFF]$/.test(t) ? t.slice(0, -1) : t; }   // not half an emoji
      function shown(el){
        if (!el.getClientRects().length || el.closest('[aria-hidden="true"]')) return false;
        var s = getComputedStyle(el); return s.visibility !== 'hidden' && s.display !== 'none';
      }
      var CLICKABLE = 'a[href], button, [role=button], [role=link], [role=menuitem], [role=tab], summary, input[type=submit]';
      function label(el){
        var t = clean(el.innerText || el.textContent);
        if (!t) t = clean(el.getAttribute('aria-label') || el.getAttribute('title') || (el.querySelector('img[alt]') || {}).alt);
        if (!t) t = clean((el.getAttribute('href') || '').replace(/^https?:\\/\\/[^\\/]+/, '').replace(/[\\/_#?=-]+/g, ' '));
        if (t.length < 14) {   // "Section 2", "View": add the words of the card or row it's the only link in
          for (var p = el.parentElement, i = 0; p && i < 4 && p.querySelectorAll(CLICKABLE).length === 1; p = p.parentElement, i++) {
            var around = clean(p.innerText);
            if (around.length > 140) break;
            if (around.length > t.length + 2) { t = around; break; }
          }
        }
        return cut(t, 140);
      }
      var links = [], external = [], locked = [], seen = {}, n = 0;
      var els = document.querySelectorAll(CLICKABLE);
      for (var i = 0; i < els.length && links.length < 400; i++) {
        var el = els[i];
        if (!shown(el)) continue;
        var href = el.getAttribute('href') || '';
        if (/^(mailto|tel):/i.test(href)) continue;
        if (sfmLock(el)) {   // only the student may use it: its words go, without a number
          var names = [el.innerText, el.value, el.getAttribute('aria-label'), el.getAttribute('title')].map(clean);
          var own = cut(names.filter(function(t){ return SFM_ACTION.test(sfmLabel(t)); })[0] || names.filter(Boolean)[0] || '', 80);
          if (own && locked.indexOf(own) < 0 && locked.length < 30) locked.push(own);
          continue;
        }
        var away = el.tagName === 'A' && el.host && el.host !== location.host;   // leaves the student's Schoology
        if (away && (!/^https?:$/.test(el.protocol) || external.length >= 60
                     || el.closest('header, footer, nav, [role=banner], [role=contentinfo], #header, #footer'))) continue;
        var text = label(el);
        if (!text || /^(skip to content|privacy policy|terms of use|change language|support|english)$/i.test(text)) continue;
        var isLink = el.tagName === 'A' && href && href !== '#' && !/^javascript:/i.test(href);
        var key = text + '|' + (isLink ? el.href : '');
        if (seen[key]) continue;
        seen[key] = 1;
        el.setAttribute('data-sfm-id', String(++n));
        if (away) {
          external.push({id: n, text: text, href: el.href});
          continue;
        }
        var item = {id: n, text: text, kind: isLink ? 'link' : 'button'};
        if (isLink) item.href = el.href.replace(location.origin, '');
        var open = el.getAttribute('aria-expanded');
        if (open) item.expanded = open === 'true';
        links.push(item);
      }
      var events = [];
      (window.__sfCaptured || []).forEach(function(body){
        try { var d = JSON.parse(body); if (Array.isArray(d)) d.forEach(function(e){ if (e && e.start) events.push({
          title: String(e.title || ''), start: String(e.start), course: String(e.content_title || ''), type: String(e.e_type || '')}); });
        } catch(err){}
      });
      return JSON.stringify({url: location.href, title: document.title,
        text: cut(document.body ? document.body.innerText : '', 60000),
        rows: Array.from(document.querySelectorAll('tr')).slice(0, 3000)
              .map(function(tr){ return cut(tr.textContent.replace(/\\s+/g, ' ').trim(), 2000); })
              .filter(function(t){ return t; }),
        events: events, links: links, external: external, locked: locked, sent: window.__sfmSent || []});
    })()
    """

    /// Outlines the element the model picked (so the student sees what's being clicked), then clicks it, unless it's
    /// an action (BrowseGuard) or leaves Schoology: "ok", "gone" (not on the page any more), or "locked:<why>". With
    /// `opening`, it isn't clicked: its address comes back ("href:<url>") for `open`.
    private static func clickScript(_ id: Int, opening: Bool = false) -> String {
        "(function(){\n" + BrowseGuard.lockScript + """
          var el = document.querySelector('[data-sfm-id="\(id)"]');
          if (!el) return 'gone';
          var why = sfmLock(el);
          if (why) return 'locked:' + why;
          var away = el.tagName === 'A' && el.host && el.host !== location.host;
          if (away && !\(opening)) return 'locked:it goes to another site';
          if (!\(opening)) window.__sfmGuard = '\(BrowseGuard.requests)';
          el.scrollIntoView({block: 'center', behavior: 'smooth'});
          var outline = el.style.outline, offset = el.style.outlineOffset;
          el.style.outline = '3px solid #5556ce'; el.style.outlineOffset = '2px';
          window.sfmClick = setTimeout(function(){ el.style.outline = outline; el.style.outlineOffset = offset;
                                                   if (!\(opening)) el.click(); }, 800);
          return \(opening) ? 'href:' + (el.href || '') : 'ok';
        })()
        """
    }

    struct BrowserPage: Codable {
        struct Link: Codable { let id: Int; let text: String; let kind: String; let href: String?; let expanded: Bool? }
        struct Outside: Codable { let id: Int; let text: String; let href: String }
        let url: String
        let title: String
        let text: String
        let rows: [String]
        let events: [PageRead.Event]
        let links: [Link]
        var external: [Outside]? = nil    // links to other sites (an app that sends these can open files)
        var locked: [String]? = nil       // the action buttons left out: only the student can use them
        var file: LinkedFile.Read? = nil  // the file the model opened, read on this phone
        var refused: String? = nil        // a step the guard refused

        var shortTitle: String {
            let name = title.replacingOccurrences(of: " | Schoology", with: "").trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? "the page" : name
        }
    }

    /// Why there's no page to read, when `look` has none.
    var unavailable: String {
        switch state {
        case .off, .signingIn: "Connect your Schoology first: tap Connect Schoology above."
        case .needsSignIn: "Schoology signed you out. Tap Sign in again above, then ask again."
        default: "I couldn't open your Schoology just now. Try again in a bit."
        }
    }

    /// The Work tab's model has the browser until `endDriving` (the student watches; their taps wait).
    func beginDriving() {
        driving = true
        reading = nil; cameFrom = nil; refused = nil; filesOpened = 0
        webView.isUserInteractionEnabled = false
    }

    func endDriving() {
        driving = false
        activity = nil
        reading = nil; cameFrom = nil; refused = nil
        webView.isUserInteractionEnabled = true
        webView.evaluateJavaScript("window.__sfmGuard = null; true")   // the student's own taps send what they like
    }

    /// The Work tab's reload button.
    func reload() { webView.reload() }

    /// Every Work question ends back on Schoology's home page, so the next one starts there (on the To Do list). It
    /// doesn't wait for Home to load (the next question's `look` does), so the student can type again right away.
    func goHome() async {
        let onFile = reading != nil   // a file the model opened (or Google's sign-in, if it asked for one)
        reading = nil; cameFrom = nil
        guard connected, state != .signingIn, state != .needsSignIn, state != .reading,   // not in the app's own read
              let url = webView.url, onFile || (url.host == Self.base.host && !url.path.contains("login")) else { return }
        _ = try? await webView.evaluateJavaScript("clearTimeout(window.sfmClick); true")   // a click Stop cut short
        if onFile || url.path != "/home" { openHome() }
    }

    private func openHome() { webView.load(URLRequest(url: Self.base.appendingPathComponent("home"))) }

    /// The page on screen, read for the model. Opens Schoology's home page if nothing's open yet. Nil when Schoology
    /// isn't connected or signed the student out.
    func look() async -> BrowserPage? {
        guard connected, state != .signingIn, state != .needsSignIn else { return nil }
        while state == .reading && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }   // the app's own read
        guard !Task.isCancelled else { return nil }   // Stop (the caller sees it's cancelled)
        await restoreCookies()
        if let reading {   // the file the model opened: read in `open`, on screen now
            activity = "Reading “\(reading.name)”"
            return BrowserPage(url: webView.url?.absoluteString ?? reading.url, title: reading.name, text: reading.text,
                               rows: [], events: [], links: [], external: [], locked: [], file: reading, refused: takeRefused())
        }
        if webView.url?.host != Self.base.host {
            activity = "Opening Schoology"
            openHome()
            try? await Task.sleep(for: .milliseconds(300))
        }
        await waitWhileLoading()   // that, or the last question's trip back Home
        await settle()
        guard let url = webView.url, url.host == Self.base.host, !url.path.contains("login") else {
            state = .needsSignIn   // sent to Google or Schoology's sign-in page
            return nil
        }
        guard let json = try? await webView.evaluateJavaScript(Self.lookScript) as? String,
              var page = try? JSONDecoder().decode(BrowserPage.self, from: Data(json.utf8)) else { return nil }
        page.refused = takeRefused()
        if case .failed = state { state = .connected }   // the browser works, whatever the last read ran into
        #if DEBUG   // test builds: keep each page read, to try the model on real pages away from the app
        if let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("work-pages") {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "\(Int(Date().timeIntervalSince1970 * 1000))-" + url.path.replacingOccurrences(of: "/", with: "_") + ".json"
            try? Data(json.utf8).write(to: folder.appendingPathComponent(name))
        }
        #endif
        activity = "Reading “\(page.shortTitle)”"
        return page
    }

    /// Does the model's step: clicks the element it picked (outlined first, so it shows), opens a file, or goes back
    /// (from a file: to the Schoology page it was opened from), or Home. A click on an action, or on a link to another
    /// site, is refused (the model hears why with the next page).
    func perform(_ step: BrowseStep) async {
        let started = navigationsStarted
        if let id = step.open {
            return await open(id, label: step.label)
        } else if step.home == true {
            activity = "Going to Home"
            reading = nil
            openHome()
        } else if step.back == true {
            activity = "Going back"
            if reading != nil, let cameFrom {
                reading = nil
                webView.go(to: cameFrom)
            } else {
                guard webView.canGoBack else { return }
                webView.goBack()
            }
        } else if let id = step.click {
            let name = step.label ?? "a link"
            activity = "Clicking “\(name)”"
            let done = (try? await webView.evaluateJavaScript(Self.clickScript(id)) as? String) ?? "gone"
            if done.hasPrefix("locked:") {
                refused = "Clicking “\(name)” was refused: \(done.dropFirst(7)). You can only read."
                return
            }
        } else {
            return
        }
        // A link starts loading a page (the click lands 0.8 s after the outline); a menu button just opens a menu.
        for _ in 0..<20 where navigationsStarted == started && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await waitWhileLoading()
    }

    /// Opens a file linked from the Schoology page on screen (a PDF, or a Google Doc, Slides, Sheet, or Form) for the
    /// model: the browser shows it, so the student sees it, and its text is read here (LinkedFile) for `look` to send.
    /// Only from a Schoology page (links in a file are never followed), only a file the app can read, and at most
    /// two a question.
    private func open(_ id: Int, label: String?) async {
        var name = label ?? "the file"
        guard reading == nil, BrowseGuard.isSchoology(webView.url?.host), filesOpened < 2 else {
            refused = "Opening “\(name)” was refused: " + (filesOpened >= 2 ? "two files a question at most."
                                                                             : "only files linked from a Schoology page.")
            return
        }
        let found = (try? await webView.evaluateJavaScript(Self.clickScript(id, opening: true)) as? String) ?? "gone"
        guard found.hasPrefix("href:"), let link = URL(string: String(found.dropFirst(5))), let file = LinkedFile(link) else {
            refused = "Opening “\(name)” was refused: " + (found.hasPrefix("locked:") ? String(found.dropFirst(7))
                : "it isn't a file hsMate can read (only PDFs and Google Docs, Slides, Sheets, and Forms).")
            return
        }
        filesOpened += 1
        activity = "Opening “\(name)”"
        try? await Task.sleep(for: .milliseconds(800))   // the outline shows, as for a click
        cameFrom = webView.backForwardList.currentItem
        let started = navigationsStarted
        var read = LinkedFile.Read(name: name, kind: file.kind.rawValue, url: file.url.absoluteString)
        reading = read   // from now on `look` sends the file, and BACK goes to `cameFrom`
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies = await store.allCookies().filter { ["google.com", "schoology.com"].contains(where: $0.domain.hasSuffix) }
        let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String
        do {
            if file.kind == .pdf {   // its bytes first, then shown from them (a download link wouldn't show at all)
                let (data, type) = try await file.download(cookies: cookies, userAgent: agent)
                activity = "Reading “\(name)”"
                (read.text, read.pages) = try file.text(of: data, type: type)
                webView.load(data, mimeType: "application/pdf", characterEncodingName: "", baseURL: file.url)
            } else {
                webView.load(URLRequest(url: file.showURL))
                for _ in 0..<20 where navigationsStarted == started && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                await waitWhileLoading()
                activity = "Reading “\(name)”"
                if file.kind == .form {   // a Form's questions are on its page
                    await settle()
                    guard LinkedFile.isViewer(webView.url ?? file.url) else {
                        throw LinkedFile.Failure.why("it asked you to sign in, so it may not be shared with your school account")
                    }
                    let text = (try? await webView.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String) ?? ""
                    read.text = String(text.prefix(LinkedFile.maxText))
                } else {
                    let (data, type) = try await file.download(cookies: cookies, userAgent: agent)
                    (read.text, read.pages) = try file.text(of: data, type: type)
                }
            }
        } catch {
            read.error = (error as? LinkedFile.Failure)?.message ?? "it didn't load"
        }
        if let title = webView.title, LinkedFile.isViewer(webView.url ?? file.url) {   // "Unit 4 Project - Google Docs"
            let shown = title.replacingOccurrences(of: #" - Google (Docs|Slides|Sheets|Forms|Drive)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if !shown.isEmpty { name = shown; read.name = shown }
        }
        if read.error == nil, read.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            read.error = "it has no text that can be read (it may be scanned images)"
        }
        reading = Task.isCancelled ? nil : read
    }

    private func takeRefused() -> String? {
        defer { refused = nil }
        return refused
    }

    private func waitWhileLoading(upTo seconds: Double = 20) async {
        let end = Date().addingTimeInterval(seconds)
        while webView.isLoading && Date() < end && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
    }

    /// Schoology fills pages in with JavaScript after they load: waits until the page stops changing (6 s at most).
    private func settle() async {
        let probe = "document.readyState + ':' + (document.body ? document.body.innerText.length : 0) + ':' + document.querySelectorAll('a,button').length"
        var last = "", same = 0
        for _ in 0..<15 where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(400))
            let now = (try? await webView.evaluateJavaScript(probe) as? String) ?? ""
            same = now == last && now.hasPrefix("complete") ? same + 1 : 0
            if same >= 2 { return }
            last = now
        }
    }

    // ---------- keeping the login between launches ----------
    private func saveCookies() async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            .filter { $0.domain.hasSuffix("schoology.com") }
        CookieVault.save(cookies.map(CookieVault.Saved.init))
    }

    private func restoreCookies() async {
        guard !cookiesRestored else { return }
        cookiesRestored = true
        let store = webView.configuration.websiteDataStore.httpCookieStore
        for saved in CookieVault.load() {
            if let cookie = saved.cookie { await store.setCookie(cookie) }
        }
    }

    // ---------- the browser ----------
    /// While the model drives: GET only, no forms, and only Schoology and the files it opens (BrowseGuard). The
    /// student's own taps go anywhere.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard driving, !BrowseGuard.allows(navigationAction) else { return decisionHandler(.allow) }
        if navigationAction.targetFrame?.isMainFrame ?? true {   // not a frame inside the page (an embedded tool)
            let form = navigationAction.navigationType == .formSubmitted || navigationAction.navigationType == .formResubmitted
            refused = form || navigationAction.request.httpMethod?.uppercased() != "GET"
                ? "The browser was kept from sending a form. You can only read."
                : "The browser was kept from leaving Schoology for \(navigationAction.request.url?.host ?? "another site")."
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationsStarted += 1
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url {
            let title = (webView.title ?? "").replacingOccurrences(of: " | Schoology", with: "")
            currentPage = reading?.name ?? (!title.isEmpty && url.host == Self.base.host ? title : (url.host ?? "") + (url.path == "/" ? "" : url.path))
        }
        if state == .signingIn, let url = webView.url, url.host == Self.base.host, !url.path.contains("login") {
            signedIn()
        }
        finishLoad()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoad() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoad()
    }

    /// Sign-in pages that ask for a new window open in this same browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
}

extension Schoology: WorkBrowser {}

/// Schoology's login cookies, in the Keychain (they're as good as a password while they last).
enum CookieVault {
    struct Saved: Codable {
        let name: String, value: String, domain: String, path: String, secure: Bool
        let expires: Date?

        init(_ cookie: HTTPCookie) {
            name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
            secure = cookie.isSecure; expires = cookie.expiresDate
        }

        var cookie: HTTPCookie? {
            var props: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path]
            if secure { props[.secure] = "TRUE" }
            if let expires {
                guard expires > Date() else { return nil }
                props[.expires] = expires
            }
            return HTTPCookie(properties: props)
        }
    }

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.sfmate.app",
        kSecAttrAccount as String: "schoology-cookies",
    ]

    static func save(_ cookies: [Saved]?) {
        SecItemDelete(query as CFDictionary)
        guard let cookies, let data = try? JSONEncoder().encode(cookies) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> [Saved] {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([Saved].self, from: data)) ?? []
    }
}

/// The sign-in sheet: Schoology's own sign-in page (which hands off to Google), in the app's browser.
struct SchoologySignInView: View {
    private let schoology = Schoology.shared

    var body: some View {
        NavigationStack {
            BrowserView(webView: schoology.webView)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Sign in to Schoology")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { schoology.cancelSignIn() }
                    }
                }
        }
        .interactiveDismissDisabled()
    }
}

/// Shows the one Schoology browser. It can only be on screen in one place at a time, so it sits in a holder that takes
/// it back whenever this view is shown again (after the sign-in sheet borrowed it, say).
struct BrowserView: UIViewRepresentable {
    let webView: WKWebView
    var interactive = true   // false: tucked away behind the Work tab's strip, so touches go to what's on top

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        holder.clipsToBounds = true
        adopt(into: holder)
        return holder
    }

    func updateUIView(_ holder: UIView, context: Context) {
        if webView.superview !== holder { adopt(into: holder) }
        holder.isUserInteractionEnabled = interactive
    }

    private func adopt(into holder: UIView) {
        webView.removeFromSuperview()
        webView.frame = holder.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(webView)
    }
}
