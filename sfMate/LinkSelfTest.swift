#if DEBUG
import UIKit
import WebKit

/// Test builds only. With SFMATE_LINKS_SELFTEST=1 and SFMATE_SCHOOLOGY=http://127.0.0.1:<port> (stand-in Schoology
/// pages and a PDF, served on this Mac), checks the Work tab's guard and file reading on launch, the way the model's
/// steps run them, and prints "SFMATE_LINKS_TEST: PASS|FAIL <check>" lines, then "SFMATE_LINKS_TEST_DONE: <passed>/<total>".
/// Never against the real Schoology: a guard that failed there could submit something.
@MainActor
enum LinkSelfTest {
    private static var passed = 0, total = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        total += 1
        if ok { passed += 1 }
        let more = ok ? "" : detail()
        print("SFMATE_LINKS_TEST: \(ok ? "PASS" : "FAIL") \(name)\(more.isEmpty ? "" : " -- \(more)")")
        fflush(stdout)
    }

    static func runIfAsked() async {
        guard ProcessInfo.processInfo.environment["SFMATE_LINKS_SELFTEST"] != nil,
              ProcessInfo.processInfo.environment["SFMATE_SCHOOLOGY"] != nil else { return }
        let s = Schoology.shared, web = s.webView, base = Schoology.base
        try? await Task.sleep(for: .seconds(1))
        if let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            web.frame = window.bounds   // on screen, so pages lay out (links are read from what's shown)
            window.addSubview(web)
        }
        s.connectForSelfTest()

        // 1. the app's rules against the cases the server's are checked against
        if let (data, _) = try? await URLSession.shared.data(from: base.appendingPathComponent("locked_controls.json")),
           let cases = String(data: data, encoding: .utf8) {
            await load(web, base.appendingPathComponent("blank"))
            var wrong: String?
            do { wrong = try await web.callAsyncJavaScript(BrowseGuard.lockScript + """
                var out = [], box = document.createElement('div');
                document.body.appendChild(box);
                JSON.parse(cases).cases.forEach(function(c){
                  var el = document.createElement(c.tag), holder = box;
                  if (c.type) el.setAttribute('type', c.type);
                  if (c.tag === 'input') el.value = c.text; else el.textContent = c.text;
                  if (c.href) el.setAttribute('href', c.href);
                  if (c.in_form) { holder = document.createElement('form'); box.appendChild(holder); }
                  holder.appendChild(el);
                  if (!!sfmLock(el) !== c.locked) out.push(c.text);
                });
                return out.length + ' wrong of ' + JSON.parse(cases).cases.length + (out.length ? ': ' + out.join(' | ') : '');
                """, arguments: ["cases": cases], in: nil, contentWorld: .page) as? String } catch { wrong = "\(error)" }
            check("lock rules match tests/fixtures/locked_controls.json", wrong?.hasPrefix("0 wrong") == true, wrong ?? "no result")
        } else {
            check("lock rules match tests/fixtures/locked_controls.json", false, "couldn't fetch the cases")
        }

        // 2. which links are files, and where the browser may go
        let doc = URL(string: "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/edit?usp=sharing")!
        check("a Doc link is a doc, exported as text", LinkedFile(doc)?.kind == .doc
              && LinkedFile(doc)?.textURL?.absoluteString == "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/export?format=txt")
        check("a Slides link through Schoology's redirect", LinkedFile(URL(string: base.absoluteString
              + "/link?a=&path=https%3A%2F%2Fdocs.google.com%2Fpresentation%2Fd%2F1AbCdEfGhIjKlMnOp%2Fedit&nid=9")!)?.kind == .slides)
        check("a Form, a Drive file, a PDF attachment", LinkedFile(URL(string: "https://forms.gle/AbCdEf123")!)?.kind == .form
              && LinkedFile(URL(string: "https://drive.google.com/file/d/1AbCdEfGhIjKlMnOp/view")!)?.kind == .drive
              && LinkedFile(base.appendingPathComponent("attachment/5001/source/abc123.pdf"))?.kind == .pdf)
        check("Canva, a Drive folder, and a Schoology page aren't files",
              LinkedFile(URL(string: "https://www.canva.com/design/DAF/view")!) == nil
              && LinkedFile(URL(string: "https://drive.google.com/drive/folders/1AbCdEfGhIjKlMnOp")!) == nil
              && LinkedFile(base.appendingPathComponent("assignment/1001")) == nil)
        check("the model may go to Schoology and Google's file pages, not elsewhere",
              BrowseGuard.allows(base.appendingPathComponent("home")) && BrowseGuard.allows(doc)
              && BrowseGuard.allows(URL(string: "https://files-cdn.schoology.com/x")!)
              && !BrowseGuard.allows(URL(string: "https://www.canva.com/design/DAF/view")!)
              && !BrowseGuard.allows(URL(string: "https://docs.google.com/")!)
              && !BrowseGuard.allows(URL(string: "http://docs.google.com/document/d/1AbCdEfGhIjKlMnOp/edit")!))

        // 3. the model's steps, on a stand-in assignment page
        await load(web, base.appendingPathComponent("home"))
        s.beginDriving()
        let home = await s.look()
        guard let project = home?.links.first(where: { $0.text.contains("Unit 4 Project") }) else {
            check("Home has the assignment", false, home.map { "links: \($0.links.map(\.text))" } ?? "no page")
            return finish(s)
        }
        await s.perform(step(click: project.id, label: "Unit 4 Project"))
        guard let page = await s.look() else { check("the assignment opens", false); return finish(s) }
        let shown = Set(page.links.map(\.text)), locked = Set(page.locked ?? []), outside = page.external ?? []
        check("action buttons aren't numbered", shown.isDisjoint(with: ["Submit Assignment", "Post", "Start New Attempt",
              "Mark as Complete", "Like", "Go", "Submit", "Delete"]), "numbered: \(shown.sorted())")
        check("they're listed as locked", locked.isSuperset(of: ["Submit Assignment", "Post", "Start New Attempt",
              "Mark as Complete", "Like", "Go", "Submit"]), "locked: \(locked.sorted())")
        check("reading controls named like actions are numbered", shown.isSuperset(of: ["Join AP Classroomassignment",
              "Submit your reflection", "Unit 4 Instructions.pdf", "Check-in Form", "Home"]), "numbered: \(shown.sorted())")
        check("links to other sites come apart", Set(outside.map(\.text)) == ["Project Doc", "Canva instructions"]
              && !shown.contains("Project Doc"), "external: \(outside.map(\.text))")
        let start = web.url

        // a locked element clicked anyway (a number that went stale): refused, nothing sent
        _ = try? await web.evaluateJavaScript("""
            document.querySelector('a[href$="dropbox/submit"]').setAttribute('data-sfm-id', '901');
            document.querySelector('#essay input[type=submit]').setAttribute('data-sfm-id', '902'); true
            """)
        await s.perform(step(click: 901, label: "Submit Assignment"))
        await s.perform(step(click: 902, label: "Submit"))
        try? await Task.sleep(for: .seconds(1.5))
        var after = await s.look()
        check("a click on Submit Assignment or a submit button is refused", web.url == start
              && after?.refused?.contains("refused") == true, "url \(web.url?.path ?? "-"), refused \(after?.refused ?? "-")")

        // what a "Like" sends without leaving the page (a POST from the page's own script), once the model has clicked
        // something on it (here a button that does nothing): refused in "block" mode, noted either way
        if let join = page.links.first(where: { $0.text.hasPrefix("Join AP") }) {
            await s.perform(step(click: join.id, label: "Join AP Classroom"))
        }
        try? await Task.sleep(for: .seconds(1.2))
        let sent = try? await web.callAsyncJavaScript("""
            var f = 'sent', x = new XMLHttpRequest(), r = 'sent';
            try { await fetch('/like/1', {method: 'POST', body: 'a=1'}); } catch (e) { f = 'refused'; }
            x.open('POST', '/like/2');
            try { x.send('a=1'); } catch (e) { r = 'refused'; }
            return f + ',' + r + ',' + window.__sfmSent.join(' ');
            """, contentWorld: .page) as? String
        let blocking = BrowseGuard.requests == "block"
        check("a page's own POST after the model's click is \(blocking ? "refused" : "let through") (\(BrowseGuard.requests)), and noted",
              sent == (blocking ? "refused,refused,blocked POST /like/1 blocked POST /like/2" : "sent,sent,POST /like/1 POST /like/2"),
              sent ?? "-")

        // the page itself submitting a form, or leaving for another site, while the model drives
        _ = try? await web.evaluateJavaScript("document.getElementById('essay').submit(); true")
        try? await Task.sleep(for: .seconds(1.5))
        after = await s.look()
        check("a form submitted by script is blocked", web.url == start && after?.refused?.contains("form") == true,
              "url \(web.url?.path ?? "-"), refused \(after?.refused ?? "-")")
        _ = try? await web.evaluateJavaScript("location.href = 'https://example.com/'; true")
        try? await Task.sleep(for: .seconds(1.5))
        after = await s.look()
        check("leaving for another site is blocked", web.url == start && after?.refused?.contains("example.com") == true,
              "url \(web.url?.absoluteString ?? "-"), refused \(after?.refused ?? "-")")

        // a PDF: shown in the browser, its text read here
        guard let current = after, let pdf = current.links.first(where: { $0.text == "Unit 4 Instructions.pdf" }) else {
            check("the PDF link is there", false); return finish(s)
        }
        await s.perform(step(open: pdf.id, label: pdf.text))
        let file = await s.look()
        check("the PDF's text is read", file?.file?.text.contains("Requirements: at least 800 words") == true
              && file?.file?.pages == 1 && file?.links.isEmpty == true,
              "file \(String(describing: file?.file?.error)) \(file?.file?.text.prefix(80) ?? "-")")
        check("the PDF is on screen", web.url?.path.hasSuffix(".pdf") == true, web.url?.absoluteString ?? "-")
        await s.perform(step(back: true))
        let back = await s.look()
        check("BACK goes to the assignment", web.url == start && back?.file == nil, web.url?.absoluteString ?? "-")

        // not a file: Canva can't be opened or clicked
        if let canva = back?.external?.first(where: { $0.text == "Canva instructions" }) {
            await s.perform(step(open: canva.id, label: canva.text))
            let one = await s.look()
            await s.perform(step(click: canva.id, label: canva.text))
            let two = await s.look()
            check("Canva is refused, opened or clicked", web.url == start && one?.refused?.contains("isn't a file") == true
                  && two?.refused?.contains("another site") == true, "\(one?.refused ?? "-") / \(two?.refused ?? "-")")
        } else {
            check("Canva is refused, opened or clicked", false, "no Canva link")
        }

        // a Google Doc without a Google sign-in (there's none here): it says why it couldn't read it
        if let docLink = back?.external?.first(where: { $0.text == "Project Doc" }) {
            await s.perform(step(open: docLink.id, label: docLink.text))
            let read = await s.look()
            check("a Doc it can't get at says why", read?.file?.error?.isEmpty == false && read?.file?.text.isEmpty == true,
                  "error \(read?.file?.error ?? "-")")
            await s.perform(step(back: true))
            _ = await s.look()
        }

        // a third file in one question
        await s.perform(step(open: pdf.id, label: pdf.text))
        let third = await s.look()
        check("two files a question at most", third?.file == nil && third?.refused?.contains("two files") == true,
              third?.refused ?? "-")

        // the student's own taps aren't limited
        s.endDriving()
        _ = try? await web.evaluateJavaScript("document.getElementById('essay').submit(); true")
        try? await Task.sleep(for: .seconds(2))
        check("the student can still submit a form themselves", web.url?.path == "/assignment/1001/dropbox/submit",
              web.url?.absoluteString ?? "-")
        finish(s)
    }

    private static func step(click: Int? = nil, open: Int? = nil, back: Bool? = nil, label: String? = nil) -> BrowseStep {
        BrowseStep(click: click, back: back, home: nil, open: open, label: label)
    }

    private static func load(_ web: WKWebView, _ url: URL) async {
        web.load(URLRequest(url: url))
        try? await Task.sleep(for: .milliseconds(300))
        while web.isLoading { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private static func finish(_ s: Schoology) {
        s.endDriving()
        print("SFMATE_LINKS_TEST_DONE: \(passed)/\(total)")
        fflush(stdout)
    }
}
#endif
