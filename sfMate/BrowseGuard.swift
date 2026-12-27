import Foundation
import WebKit

/// What the Work tab's model may do in the browser: read, never act for the student. While it drives:
/// - the browser only goes to Schoology (and its file CDN) and to the files the model opens (Google Docs, Slides, Sheets,
///   Forms, Drive), and only by GET: form submissions and every other method are refused (`allows`),
/// - a click on a submit control or an action button ("Submit", "Post", "Start New Attempt", "Mark as Complete", "Like",
///   "Sign Out") is refused, and those aren't even numbered for the model (`lockScript`),
/// - there's no typing at all.
/// The student's own taps are never limited: the guard is only on while the model drives. The server checks every step
/// with the same rules before it gets here (sfmate/app/browse_safety.py; both are checked against
/// sfmate/tests/fixtures/locked_controls.json).
enum BrowseGuard {
    /// Requests a page sends that aren't GETs, after the model clicks something on it (what "Like" or "Mark as
    /// Complete" sends without leaving the page): "block" refuses them, "watch" only notes them. Reading needs none:
    /// opening pages, menus, and files is GET, and the Grade Report has every class's rows in the page. Either way a
    /// test build keeps the ones it saw with each page read (Documents/work-pages), "blocked" when refused, so one that
    /// reading turns out to need shows up there.
    static let requests = "block"

    /// A navigation while the model drives: GET only, never a form, and the page itself only to an allowed place. A
    /// page's own frames (an embedded viewer, a video) may load anything by GET.
    static func allows(_ action: WKNavigationAction) -> Bool {
        if action.navigationType == .formSubmitted || action.navigationType == .formResubmitted { return false }
        let method = (action.request.httpMethod ?? "GET").uppercased()
        guard method == "GET" || method == "HEAD" else { return false }
        guard action.targetFrame?.isMainFrame ?? true else { return true }
        return allows(action.request.url)
    }

    /// Schoology, the files the model can read, and Google's sign-in (where a lapsed login is sent: `look` stops there,
    /// so nothing on it is read or clicked).
    static func allows(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "about" { return true }   // about:blank
        let host = url.host?.lowercased() ?? ""
        if host == Schoology.base.host { return true }
        guard scheme == "https" else { return false }
        return isSchoology(host) || host == "accounts.google.com" || LinkedFile.isViewer(url)
    }

    static func isSchoology(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == Schoology.base.host || host == "schoology.com" || host.hasSuffix(".schoology.com")
    }

    /// `sfmLock(el)`: why the model may not click this element ('' when it may). Mirrors locked() in
    /// sfmate/app/browse_safety.py, plus what only the page shows: an element's type and its form.
    /// - a submit control (a form's button, input type=submit/image/reset/file): always,
    /// - a link to a Schoology page or a file: only if its address does something (/dropbox/submit, /logout),
    /// - a button: when its label is an action and nothing more ("Submit Assignment", "Join Group"), not an assignment's
    ///   own name that starts with one ("Join AP Classroom": gradebook rows and calendar items are buttons too).
    static let lockScript = """
    var SFM_VERBS = "(re)?submit|turn\\\\s+in|hand\\\\s+in|post|reply|comment|send|share|publish|message|e-?mail|compose|save|delete|" +
      "remove|discard|clear|upload|attach|record|start|begin|take|resume|retake|re-?attempt|launch|mark|unmark|" +
      "rsvp|attend|join|leave|enroll|unenroll|register|sign\\\\s+up|follow|unfollow|subscribe|unsubscribe|accept|" +
      "decline|like|unlike|choose|sign\\\\s*-?\\\\s*out|log\\\\s*-?\\\\s*out|logout|sign\\\\s*-?\\\\s*off|edit|change|update|enable|disable|" +
      "reset|pay|purchase|buy|checkout|donate|add|request|confirm|finish|complete";
    var SFM_OBJECTS = "a|an|the|my|your|this|that|it|all|new|as|to|for|now|here|assignment|assignments|submission|submissions|" +
      "work|answers?|responses?|attempts?|test|quiz|exam|assessment|comments?|reply|replies|post|message|" +
      "messages|files?|attachments?|documents?|group|course|class|section|event|changes|draft|complete|completed|" +
      "done|read|unread|teacher|instructor|password|settings|profile|notifications?|preferences|picture|photo|" +
      "video|audio|link|media|discussion|calendar|extension|grade|out|in|up|off";
    var SFM_ACTION = new RegExp("^(please\\\\s+)?(" + SFM_VERBS + ")(\\\\s+(" + SFM_OBJECTS + ")){0,3}$" +
      "|^(start|begin|take|resume|retake|launch|continue)\\\\b.{0,40}\\\\b(attempts?|test|quiz|exam|assessment)$" +
      "|^(done|complete|attending|not\\\\s+attending|maybe|going|not\\\\s+going|settings|account\\\\s+settings|" +
      "notification\\\\s+settings|preferences)$", "i");
    var SFM_PATH_WORDS = ["submit", "logout", "signout", "delete", "remove", "edit", "like", "unlike", "rsvp", "join",
      "leave", "enroll", "unenroll", "upload", "settings", "compose", "reply", "import", "follow", "unfollow", "subscribe",
      "unsubscribe", "archive", "unarchive", "complete", "start", "take", "resume", "launch", "send", "comment"];
    function sfmLabel(t){
      t = String(t || '').replace(/\\(\\d+\\)|\\b\\d+\\b/g, ' ').replace(/[^\\p{L}\\p{N}_\\s'-]/gu, ' ');
      return t.replace(/\\s+/g, ' ').trim().replace(/^[ '-]+|[ '-]+$/g, '');
    }
    function sfmSchoology(u){ return u.host === location.host || /(^|\\.)schoology\\.com$/i.test(u.hostname); }
    function sfmActionHref(u){
      var words = u.pathname.toLowerCase().split(/[\\/_.\\-]+/);
      u.searchParams.forEach(function(v, k){ words = words.concat((k + '/' + v).toLowerCase().split(/[\\/_.\\-\\s]+/)); });
      return words.some(function(w){ return SFM_PATH_WORDS.indexOf(w) >= 0; }) || /\\/messages\\/(new|send|compose)/i.test(u.pathname);
    }
    function sfmLock(el){
      var tag = el.tagName, type = (el.getAttribute('type') || '').toLowerCase();
      if (tag === 'INPUT' && /^(submit|image|reset|file)$/i.test(el.type)) return 'it submits a form';
      if (tag === 'BUTTON' && (type === 'submit' || (el.type === 'submit' && el.form))) return 'it submits a form';
      var href = tag === 'A' ? (el.getAttribute('href') || '') : '';
      if (href && href !== '#' && !/^javascript:/i.test(href)) {
        var u; try { u = new URL(el.href); } catch (e) { return ''; }
        if (!sfmSchoology(u) || u.pathname.replace(/\\/$/, '') === '/link' || /\\.pdf$/i.test(u.pathname)) return '';
        return sfmActionHref(u) ? 'it would act in their Schoology' : '';
      }
      var names = [el.innerText || el.textContent || el.value, el.getAttribute('aria-label'), el.getAttribute('title')];
      for (var i = 0; i < names.length; i++) if (names[i] && SFM_ACTION.test(sfmLabel(names[i]))) return "it's an action only the student can take";
      return '';
    }
    """
}
