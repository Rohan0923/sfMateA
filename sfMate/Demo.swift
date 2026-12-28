import SwiftUI
import UIKit

/// The walkthrough, played over the app: connecting Schoology, your grades (Graded today and the GPA), Upcoming Work,
/// liturgy and activity day alerts, and things to ask on the Work tab. Each scene is a copy of the real card filled with
/// made-up classes, and a finger does the tapping, so it looks the same whether or not this student has connected
/// Schoology. Nothing in it touches their real tracking, alerts, or Schoology.
enum Demo {
    /// While true the demo plays every time the app opens. False for the App Store release: it plays once per version
    /// instead (below), and the account menu in Chat keeps "Watch the demo".
    static let playsOnLaunch = false

    /// The version (CFBundleShortVersionString) the demo last played for on its own. It plays once on the first open
    /// of each version: a new install, or an update such as 1.0 to 1.1.
    private static let playedForKey = "demo.playedForVersion"

    /// How fast the tour plays: 1 is the first cut's speed, 0.75 is three-quarters of it (every pause and animation a
    /// third longer).
    fileprivate static let pace = 0.75

    static var startsOnLaunch: Bool {
        #if DEBUG
        // Test builds only: SFMATE_DEMO=off skips it (the scripted tests), SFMATE_DEMO=3 plays it from the fourth scene
        let demo = ProcessInfo.processInfo.environment["SFMATE_DEMO"]
        if demo == "off" { return false }
        if Int(demo ?? "") != nil { return true }
        #endif
        if playsOnLaunch { return true }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if UserDefaults.standard.string(forKey: playedForKey) == version { return false }
        UserDefaults.standard.set(version, forKey: playedForKey)   // read once, when the app starts (AppModel)
        return true
    }

    fileprivate static var firstScene: Int {
        #if DEBUG
        if let scene = Int(ProcessInfo.processInfo.environment["SFMATE_DEMO"] ?? "") { return scene }
        #endif
        return 0
    }
}

// ---------- the player: the scene, what it's showing, Back and Next, and Skip ----------
struct DemoView: View {
    let close: () -> Void
    @State private var scene = min(max(Demo.firstScene, 0), DemoView.captions.count - 1)
    @State private var forward = true
    @Environment(\.verticalSizeClass) private var verticalSize

    private static let captions: [(title: String, text: String)] = [
        ("First, connect Schoology", "On the Today tab, tap Connect Schoology and sign in on Schoology's own page. The tour plays on its own, or tap Next to go faster."),
        ("Your grades", "At the top of Today: new scores in Graded today, and your GPA, worked out from your current grades with +1 for Honors and AP. Tap Evaluate now to read again."),
        ("Upcoming Work", "Your Schoology To Do list, on the Today tab. Tap Don't track to take something off it, and Track again to bring it back."),
        ("Liturgy and activity days", "Turn on alerts in Chat's account menu, under Profile, topics & reminders. You get one at 6 PM the night before, and Today shows the day's schedule."),
        ("Things to ask", "On the Work tab, tap a question or type your own. hsMate clicks through your Schoology while you watch. Replay this any time from the account menu in Chat."),
    ]

    private var last: Bool { scene == Self.captions.count - 1 }

    var body: some View {
        let sideways = verticalSize == .compact   // an iPhone on its side: the words go beside the picture, not under it
        let layout = sideways ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        VStack(spacing: 0) {
            topBar
            layout {
                ZStack {
                    stage
                        .id(scene)
                        .transition(.asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                                removal: .opacity))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .allowsHitTesting(false)     // it's a picture of the app: nothing in it can be tapped
                .accessibilityHidden(true)   // the caption says what it shows
                caption.frame(width: sideways ? 330 : nil)
            }
        }
        .background(Color.sfBackground.ignoresSafeArea())
        .ignoresSafeArea(.keyboard)
        .accessibilityAddTraits(.isModal)
        .onAppear {   // opened from Chat while typing: put the keyboard away, nothing in here types
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    @ViewBuilder
    private var stage: some View {
        switch scene {
        case 0: ConnectScene { advance(from: 0) }
        case 1: GradesScene { advance(from: 1) }
        case 2: UpcomingScene { advance(from: 2) }
        case 3: DaysScene { advance(from: 3) }
        default: AskScene { advance(from: 4) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                ForEach(0..<Self.captions.count, id: \.self) { index in
                    Capsule().fill(index <= scene ? Color.sfGold : Color.sfBorder).frame(height: 4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(scene + 1) of \(Self.captions.count)")
            Button("Skip", action: close)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfMuted)
                .opacity(last ? 0 : 1).disabled(last)
        }
        .padding(.horizontal, 20).frame(height: 44)
    }

    private var caption: some View {
        let page = Self.captions[scene]
        return VStack(alignment: .leading, spacing: 8) {
            Text(page.title).font(.system(size: 24, weight: .bold)).foregroundStyle(Color.sfBrown)
            Text(page.text).font(.system(size: 16)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 66, alignment: .top)   // three lines, so the picture above doesn't jump between scenes
            HStack(spacing: 10) {
                if scene > 0 {
                    Button("Back", action: back).buttonStyle(GhostButtonStyle()).frame(width: 96)
                }
                Button(last ? "Get started" : "Next") {
                    if last { close() } else { advance(from: scene) }
                }
                .buttonStyle(GoldButtonStyle())
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 12)
    }

    /// `current`: the scene asking. A scene that's on its way out can't move the tour on twice.
    private func advance(from current: Int) {
        guard scene == current, !last else { return }
        forward = true
        animate(.easeInOut(duration: 0.35)) { scene += 1 }
    }

    private func back() {
        guard scene > 0 else { return }
        forward = false
        animate(.easeInOut(duration: 0.35)) { scene -= 1 }
    }
}

/// Waits, at the tour's pace: `seconds` at the first cut's speed.
private func pause(_ seconds: Double) async throws {
    try await Task.sleep(for: .seconds(seconds / Demo.pace))
}

/// withAnimation, at the tour's pace.
private func animate(_ animation: Animation, _ body: () -> Void) {
    withAnimation(animation.speed(Demo.pace), body)
}

// ---------- the finger ----------
/// The views the finger can go to, marked with .demoTarget("name").
private struct DemoTargets: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Where the finger is, and whether it's pressing. Off to the side (out of sight) while `target` is nil.
@Observable
private final class DemoHand {
    var target: String?
    var pressing = false
    var taps = 0   // a ring spreads out from under the finger on each tap

    func move(to target: String?) async throws {
        animate(.easeInOut(duration: 0.6)) { self.target = target }
        try await pause(0.7)
    }

    func tap(_ target: String) async throws {
        try await move(to: target)
        animate(.easeOut(duration: 0.1)) { pressing = true }
        taps += 1
        try await pause(0.16)
        animate(.easeOut(duration: 0.2)) { pressing = false }
        try await pause(0.14)
    }
}

private extension View {
    func demoTarget(_ name: String) -> some View {
        anchorPreference(key: DemoTargets.self, value: .bounds) { [name: $0] }
    }

    /// Read here, in the scene's body, so the scene redraws whenever the finger moves.
    func demoHand(_ hand: DemoHand) -> some View {
        modifier(HandLayer(target: hand.target, pressing: hand.pressing, taps: hand.taps))
    }

    /// Shrinks the scene to fit on a small iPhone, instead of cutting it off.
    func fitToStage() -> some View { modifier(FitToStage()) }
}

/// The finger over the scene. When what it tapped goes away (Don't track takes the row with it), it stays where it was.
private struct HandLayer: ViewModifier {
    let target: String?
    let pressing: Bool
    let taps: Int
    @State private var last: CGPoint?

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(DemoTargets.self) { targets in
            GeometryReader { proxy in
                let spot = target.flatMap { targets[$0] }.map { proxy[$0] }
                let held = target == nil ? nil : spot.map { CGPoint(x: $0.midX, y: $0.midY) } ?? last
                let point = held ?? CGPoint(x: proxy.size.width * 0.65, y: proxy.size.height + 40)   // put away, out of sight
                ZStack {
                    TapRing(taps: taps).position(point)
                    Finger(pressing: pressing)
                        .position(x: point.x + 11, y: point.y + 17)   // the fingertip, not the hand's middle, on the spot
                        .opacity(held == nil ? 0 : 1)
                }
                .onChange(of: spot, initial: true) { _, spot in
                    if let spot { last = CGPoint(x: spot.midX, y: spot.midY) }
                }
            }
            .allowsHitTesting(false)
        }
        .onChange(of: target) { _, target in
            if target == nil { last = nil }
        }
    }
}

private struct Finger: View {
    let pressing: Bool

    var body: some View {
        ZStack {
            Image(systemName: "hand.point.up.left.fill").foregroundStyle(.white)
            Image(systemName: "hand.point.up.left").foregroundStyle(Color.sfBrown)
        }
        .font(.system(size: 34))
        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
        .scaleEffect(pressing ? 0.86 : 1, anchor: .topLeading)
    }
}

private struct TapRing: View {
    let taps: Int

    var body: some View {
        Circle().stroke(Color.sfGold, lineWidth: 3).frame(width: 40, height: 40)
            .keyframeAnimator(initialValue: Ring(), trigger: taps) { ring, value in
                ring.scaleEffect(value.scale).opacity(value.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0.5, duration: 0)
                    LinearKeyframe(1.5, duration: 0.45 / Demo.pace)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0.9, duration: 0)
                    LinearKeyframe(0, duration: 0.45 / Demo.pace)
                }
            }
    }

    fileprivate struct Ring {
        var scale = 1.0
        var opacity = 0.0
    }
}

private struct FitToStage: ViewModifier {
    @State private var natural: CGFloat = 0

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                .scaleEffect(natural > proxy.size.height && natural > 0 ? proxy.size.height / natural : 1)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

// ---------- the made-up week, counted from today so the days read right ----------
private enum Sample {
    struct Item {
        let title: String
        let course: String
        let time: String
        let days: Int
    }

    static let quiz = Item(title: "Chem Unit 5 Quiz", course: "HONORS CHEMISTRY", time: "8:05 AM", days: 2)
    static let test = Item(title: "Algebra 2 Unit 6 Test", course: "ALGEBRA 2/TRIG HONORS", time: "8:05 AM", days: 5)
    static let extra = Item(title: "Optional: extra credit reading", course: "WORLD HISTORY", time: "11:59 PM", days: 6)

    static func day(_ offset: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: .now)
        let day = calendar.date(byAdding: .day, value: offset, to: start) ?? start
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    /// "2026-12-22", the way DateTile reads a date.
    static func ymd(_ offset: Int) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: day(offset))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func weekday(_ offset: Int) -> String { day(offset).formatted(.dateTime.weekday(.wide)) }
}

// ---------- 1. connecting Schoology: Connect Schoology near the bottom of Today, then Schoology's own sign-in page ----------
private struct ConnectScene: View {
    let next: () -> Void
    @State private var hand = DemoHand()
    @State private var step = Step.off
    @State private var sheet = false
    @State private var signing = false   // Sign in tapped: Schoology's page is working on it

    enum Step { case off, reading }

    private static let schoologyBlue = Color(hex: 0x2f5f8a)
    private static let line = Color(hex: 0xdde1e6)

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 14) {   // near the bottom of the Today tab, where Connect Schoology is
                lunch
                schoologyCard
            }
            .padding(.horizontal, 16)
            .fitToStage()
            if sheet {
                Color.black.opacity(0.18).transition(.opacity).zIndex(1)
                signInSheet.transition(.move(edge: .bottom)).zIndex(2)
            }
        }
        .demoHand(hand)
        .task { await play() }
    }

    /// Today's Lunch card, the one above it, as TodayView draws it with a made-up menu.
    private var lunch: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "Lunch today") { LinkLabel("Full menu") }
            dish("Chicken teriyaki bowl", "", "$7.50")
            RowLine()
            dish("Margherita flatbread", "Vegetarian", "$6.75")
            Color.clear.frame(height: 6)
        }
        .tabCard()
    }

    private func dish(_ name: String, _ note: String, _ price: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            (Text(name).foregroundStyle(Color.sfText)
             + Text(note.isEmpty ? "" : "  \(note)").font(.system(size: 13)).foregroundStyle(Color.sfMuted))
                .font(.system(size: 16))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(price).font(.system(size: 13)).foregroundStyle(Color.sfMuted)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    /// The card near the bottom of Today while Schoology isn't connected, then while it's first read (TodayView's
    /// connectSchoologyCard).
    private var schoologyCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "Schoology", note: step == .off ? "not connected" : "")
            VStack(alignment: .leading, spacing: 12) {
                Text(step == .off
                     ? "Connect your Schoology to see your upcoming work, what was graded today, and your GPA right here. You sign in on Schoology's own page, and your password never reaches hsMate."
                     : "Reading your classes, calendar, and grades…")
                    .font(.system(size: 15)).foregroundStyle(Color.sfMuted).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if step == .off {
                    PillLabel("Connect Schoology").demoTarget("connect")
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
        }
        .tabCard()
    }

    /// The sign-in sheet: sfMate's "Sign in to Schoology" bar over Schoology's own page (a sketch of one here).
    private var signInSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Cancel").foregroundStyle(Color.sfGoldDark)
                Spacer()
                Text("Sign in to Schoology").fontWeight(.semibold).foregroundStyle(Color.sfText)
                Spacer()
                Text("Cancel").hidden()   // keeps the title in the middle
            }
            .font(.system(size: 16))
            .padding(.horizontal, 18).padding(.vertical, 14)
            VStack(spacing: 0) {
                Self.schoologyBlue.frame(height: 22)
                VStack(alignment: .leading, spacing: 8) {
                    field(label: 64)
                    field(label: 52)
                    ZStack {
                        if signing { ProgressView().tint(.white) } else { Text("Sign in") }
                    }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(Self.schoologyBlue, in: RoundedRectangle(cornerRadius: 6))
                    .padding(.top, 6)
                    .demoTarget("signIn")
                }
                .padding(16)
            }
            .background(Color(hex: 0xf4f5f7))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Self.line, lineWidth: 1))
            .padding(.horizontal, 14)
            Text("Your password goes to Schoology, never to hsMate.")
                .font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                .padding(.top, 10).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .background(Color.sfBackground, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 2)
        .padding(.horizontal, 10).padding(.bottom, 12)
    }

    private func field(label width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(Self.line).frame(width: width, height: 6)
            RoundedRectangle(cornerRadius: 5).fill(.white)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Self.line, lineWidth: 1))
                .frame(height: 30)
        }
    }

    private func play() async {
        do {
            try await pause(1.4)
            try await hand.tap("connect")
            animate(.spring(duration: 0.35)) { sheet = true }
            try await pause(0.8)
            try await hand.tap("signIn")
            animate(.easeOut(duration: 0.2)) { signing = true }
            try await pause(1.2)
            animate(.easeOut(duration: 0.3)) {   // signed in: the sheet closes and sfMate reads their Schoology
                sheet = false
                step = .reading
            }
            try await hand.move(to: nil)
            try await pause(2.6)   // what it reads shows up at the top of Today: the next scene
            next()
        } catch {}
    }
}

// ---------- 2. your grades: the top of Today, with Graded today and the GPA (Upcoming Work sits between them) ----------
private struct GradesScene: View {
    let next: () -> Void
    @State private var hand = DemoHand()
    @State private var reading = false
    @State private var updated = false   // Evaluate now read the gradebook: a new Chem test score, and Chem went up to an A-

    struct Graded {
        let title: String
        let course: String
        let score: String
    }

    private static let earlier = Graded(title: "Spanish 3 Vocab Quiz 7", course: "SPANISH 3", score: "19/20")
    private static let new = Graded(title: "Chem Unit 4 Test", course: "HONORS CHEMISTRY", score: "47/50")

    private var asOf: String {
        "as of " + (updated ? Date.now.formatted(date: .omitted, time: .shortened)
                    : Sample.day(-1).formatted(.dateTime.month(.abbreviated).day()))
    }

    var body: some View {
        VStack(spacing: 12) {
            gradedToday
            upcomingWork
            gpa
        }
        .padding(.horizontal, 16)
        .fitToStage()
        .demoHand(hand)
        .task { await play() }
    }

    /// Graded today, as TodayView draws it.
    private var gradedToday: some View {
        let graded = (updated ? [Self.new] : []) + [Self.earlier]
        return VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "Graded today")
            ForEach(Array(graded.enumerated()), id: \.element.title) { index, item in
                if index > 0 { RowLine() }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfText).lineLimit(2)
                        Text(item.course).font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.score).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfBrown)
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Color.clear.frame(height: 6)
        }
        .tabCard()
    }

    /// Upcoming Work, where it sits on Today (the next scene is about it).
    private var upcomingWork: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "Upcoming Work", note: "from your Schoology To Do")
            AssignmentRow(item: Sample.quiz)
            RowLine()
            AssignmentRow(item: Sample.test)
            RowLine()
            AssignmentRow(item: Sample.extra)
            Color.clear.frame(height: 6)
        }
        .tabCard()
    }

    /// The GPA card, as TodayView draws it.
    private var gpa: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "GPA", note: asOf) {
                if reading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Reading…").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.sfMuted)
                    }
                } else {
                    PillLabel("Evaluate now").demoTarget("evaluate")
                }
            }
            HStack(spacing: 0) {
                number(updated ? 4.28 : 4.22, "Weighted")
                number(updated ? 3.78 : 3.72, "Unweighted")
            }
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
            RowLine()
            HStack {
                Text("From 6 classes' current letter grades").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.sfGoldDark)
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
        }
        .tabCard()
    }

    private func number(_ value: Double, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(format: "%.2f", value)).font(.system(size: 30, weight: .bold)).foregroundStyle(Color.sfBrown)
                .contentTransition(.numericText(value: value))
            Text(label).textCase(.uppercase)
                .font(.system(size: 11, weight: .bold)).tracking(0.5).foregroundStyle(Color.sfGoldDark)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func play() async {
        do {
            try await pause(1.4)
            try await hand.tap("evaluate")
            animate(.easeOut(duration: 0.2)) { reading = true }
            try await hand.move(to: nil)
            try await pause(1.4)
            animate(.easeOut(duration: 0.5)) {
                reading = false
                updated = true
            }
            try await pause(3.4)
            next()
        } catch {}
    }
}

// ---------- 3. Don't track on Upcoming Work ----------
private struct UpcomingScene: View {
    let next: () -> Void
    @State private var hand = DemoHand()
    @State private var evicted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: "Upcoming Work", note: "from your Schoology To Do")
            AssignmentRow(item: Sample.quiz)
            RowLine()
            AssignmentRow(item: Sample.test)
            RowLine()
            if evicted {
                HStack {
                    Text("1 not tracked").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                    Spacer()
                    Text("Track again").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                        .demoTarget("trackAgain")
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                .transition(.opacity)
            } else {
                AssignmentRow(item: Sample.extra, target: "dontTrack")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                Color.clear.frame(height: 6)
            }
        }
        .tabCard()
        .padding(.horizontal, 16)
        .fitToStage()
        .demoHand(hand)
        .task { await play() }
    }

    private func play() async {
        do {
            try await pause(1.2)
            try await hand.tap("dontTrack")
            animate(.easeOut(duration: 0.3)) { evicted = true }
            try await pause(1.1)
            try await hand.move(to: "trackAgain")
            try await pause(1.6)
            try await hand.move(to: nil)
            try await pause(1.8)
            next()
        } catch {}
    }
}

/// A row of Upcoming Work, as TodayView draws it.
private struct AssignmentRow: View {
    let item: Sample.Item
    var target = ""

    var body: some View {
        HStack(spacing: 12) {
            DateTile(date: Sample.ymd(item.days), near: item.days < 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.sfText).lineLimit(2)
                Text("\(item.course) · \(item.time)").font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 7) {
                DaysAway(days: item.days)
                Text("Don't track").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.sfMuted)
                    .padding(.vertical, 2)
                    .demoTarget(target)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }
}

// ---------- 4. liturgy and activity days: the alerts, the night-before notification, then the day on Today ----------
private struct DaysScene: View {
    let next: () -> Void
    @State private var hand = DemoHand()
    @State private var liturgy = false
    @State private var activity = false
    @State private var banner = false
    @State private var dayOf = false   // the next morning: Today's card for the day

    /// The next weekday, so the made-up liturgy isn't on a Saturday.
    private static let offset = (1...3).first { ![1, 7].contains(Calendar.current.component(.weekday, from: Sample.day($0))) } ?? 1
    private static let day = TodayPage.Day(label: "", badge: "L1", kind: "special", title: "Liturgy day",
                                           detail: "8:05 AM – 2:30 PM", note: "All-School Mass")

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                if dayOf {
                    dayCard.transition(.opacity)
                } else {
                    switches.transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .fitToStage()
            if banner {
                notification.transition(.move(edge: .top).combined(with: .opacity)).zIndex(1)
            }
        }
        .demoHand(hand)
        .task { await play() }
    }

    /// The switches in Profile, topics & reminders, as SetupView draws them.
    private var switches: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Remind me the night before").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.sfBrown)
            VStack(spacing: 0) {
                row("Liturgy days", "L1 and L2", on: liturgy, target: "liturgy")
                Divider().overlay(Color.sfBorder)
                row("Activity days", "A1 – A4 schedules", on: activity, target: "activity")
            }
            .background(.white, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.sfBorder, lineWidth: 1))
            Text("hsMate sends a notification at 6 PM the day before, with what's happening and when school starts.")
                .font(.system(size: 12.5)).foregroundStyle(Color.sfMuted).lineSpacing(2)
        }
    }

    private func row(_ label: String, _ detail: String, on: Bool, target: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 15)).foregroundStyle(Color.sfText)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(Color.sfMuted)
            }
            Spacer()
            Toggle("", isOn: .constant(on)).labelsHidden().tint(.sfGold).demoTarget(target)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    /// The notification at 6 PM the night before, worded the way the server writes it (sfmate/app/reminders.py).
    private var notification: some View {
        let date = Sample.day(Self.offset).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return HStack(alignment: .top, spacing: 10) {
            MascotAvatar(size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Liturgy tomorrow").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfText)
                    Spacer()
                    Text("6:00 PM").font(.system(size: 13)).foregroundStyle(Color.sfMuted)
                }
                Text("\(date) is an L1 day: \(Self.day.note). School starts at 8:05 AM.")
                    .font(.system(size: 15)).foregroundStyle(Color.sfText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.white, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 2)
        .padding(.horizontal, 10).padding(.top, 8)
    }

    /// Today's card for the day, as TodayView draws it.
    private var dayCard: some View {
        HStack(spacing: 14) {
            DayBadge(day: Self.day)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.day.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Color.sfBrown)
                Text(Self.day.detail).font(.system(size: 15)).foregroundStyle(Color.sfMuted)
                Text(Self.day.note).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .tabCard()
    }

    private func play() async {
        do {
            try await pause(1.0)
            try await hand.tap("liturgy")
            animate(.easeOut(duration: 0.25)) { liturgy = true }
            try await pause(0.4)
            try await hand.tap("activity")
            animate(.easeOut(duration: 0.25)) { activity = true }
            try await pause(0.4)
            try await hand.move(to: nil)
            animate(.spring(duration: 0.4)) { banner = true }   // 6 PM the night before
            try await pause(3.2)
            animate(.easeOut(duration: 0.3)) { banner = false }
            try await pause(0.3)
            animate(.easeInOut(duration: 0.35)) { dayOf = true }   // and on the day, it's on Today
            try await pause(2.8)
            next()
        } catch {}
    }
}

/// The chat's bubbles, as MessageRow draws them.
private struct UserBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .font(.system(size: 15)).foregroundStyle(.white).lineSpacing(3)
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background(Color.sfBrown, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                                                       bottomTrailingRadius: 4, topTrailingRadius: 14))
        }
    }
}

private struct MateBubble<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            MascotAvatar(size: 30)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background(.white, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4,
                                                               bottomTrailingRadius: 14, topTrailingRadius: 14))
                .overlay(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14,
                                                topTrailingRadius: 14).stroke(Color.sfBorder, lineWidth: 1))
            Spacer(minLength: 24)
        }
    }
}

// ---------- 5. things to ask on the Work tab: a suggestion, then a question of their own ----------
private struct AskScene: View {
    let next: () -> Void
    @State private var hand = DemoHand()
    @State private var question: String?
    @State private var answer: String?
    @State private var status: String?        // what sfMate is doing in their Schoology right now
    @State private var page = SchoologySketch.Page.home
    @State private var highlight: String?     // the part of the page it's reading
    @State private var draft = ""

    private static let chip = "What's due this week?"   // one of WorkView.suggestions
    private static let typedQuestion = "What's my grade in Chem?"
    private var firstAnswer: String {
        "Three things in your To Do list this week:\n"
            + [Sample.quiz, Sample.test, Sample.extra].map { "• **\($0.title)**, \(Sample.weekday($0.days)) at \($0.time)" }
                .joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 12) {
            browser
            ZStack(alignment: .top) {
                if let question {
                    VStack(alignment: .leading, spacing: 12) {
                        UserBubble(text: question)
                        MateBubble {
                            if let answer {
                                Text(LocalizedStringKey(answer)).font(.system(size: 15)).foregroundStyle(Color.sfText).lineSpacing(3)
                            } else {
                                HStack(spacing: 10) {
                                    TypingDots().padding(.vertical, 4)
                                    if let status { Text("\(status)…").font(.system(size: 14)).foregroundStyle(Color.sfMuted) }
                                }
                            }
                        }
                    }
                    .id(question)
                    .transition(.opacity)
                } else {
                    suggestions.transition(.opacity)
                }
            }
            .frame(minHeight: 176, alignment: .top)
            composer
        }
        .padding(.horizontal, 16)
        .fitToStage()
        .demoHand(hand)
        .task { await play() }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                let live = status != nil ? Color.sfGold : Color.sfSuccess
                Circle().fill(live).frame(width: 8, height: 8)
                Text("LIVE").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(live)
                Text(status != nil ? "hsMate is using your Schoology" : page == .home ? "Home" : "Grades")
                    .font(.system(size: 12)).foregroundStyle(Color.sfMuted).lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12).frame(height: 34)
            Rectangle().fill(Color.sfBorder).frame(height: 1)
            SchoologySketch(page: page, highlight: highlight)
                .overlay(alignment: .bottom) {
                    if let status {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(status + "…").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        }
                        .foregroundStyle(Color.sfBrown)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.white, in: Capsule())
                        .overlay(Capsule().stroke(Color.sfGold, lineWidth: 1))
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
        }
        .frame(height: 200, alignment: .top)
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.sfBorder, lineWidth: 1))
    }

    private var suggestions: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(WorkView.suggestions, id: \.self) { suggestion in
                Text(suggestion)
                    .font(.system(size: 14)).foregroundStyle(Color.sfText).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.sfBorder, lineWidth: 1))
                    .demoTarget(suggestion == Self.chip ? "chip" : "")
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HStack(spacing: 1) {
                Text(draft.isEmpty ? "Question" : draft).foregroundStyle(draft.isEmpty ? Color.sfFaint : Color.sfText)
                if !draft.isEmpty { Rectangle().fill(Color.sfGold).frame(width: 2, height: 18) }
                Spacer(minLength: 0)
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(draft.isEmpty ? Color.sfBorder : Color.sfGold, lineWidth: 1))
            Image(systemName: "paperplane.fill")
                .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(draft.isEmpty ? Color.sfGold.opacity(0.45) : Color.sfGold, in: RoundedRectangle(cornerRadius: 12))
                .demoTarget("send")
        }
    }

    private func play() async {
        do {
            // a suggestion: it's on Home already (sfMate goes back there after every question), so it reads the To Do list
            try await pause(1.0)
            try await hand.tap("chip")
            animate(.easeOut(duration: 0.25)) { question = Self.chip }
            try await hand.move(to: nil)
            animate(.easeOut(duration: 0.2)) { status = "Reading “Home”"; highlight = "todo" }
            try await pause(2.0)
            animate(.easeOut(duration: 0.25)) { answer = firstAnswer; status = nil; highlight = nil }
            try await pause(3.2)
            // one of their own: it clicks through to Grades, then goes back to Home
            for end in Self.typedQuestion.indices {
                draft = String(Self.typedQuestion[...end])
                try await pause(0.05)
            }
            try await pause(0.3)
            try await hand.tap("send")
            animate(.easeOut(duration: 0.25)) {
                question = Self.typedQuestion
                answer = nil
                draft = ""
                status = "Clicking “Grades”"
            }
            try await hand.move(to: nil)
            try await pause(0.5)
            animate(.easeInOut(duration: 0.3)) { page = .grades; status = "Reading “Grades”"; highlight = "chem" }
            try await pause(1.8)
            animate(.easeOut(duration: 0.25)) {
                answer = "You have an **A-** in Honors Chemistry (90.1%)."
                status = "Going to Home"
                highlight = nil
            }
            try await pause(1.0)
            animate(.easeInOut(duration: 0.3)) { page = .home; status = nil }
            try await pause(2.4)
            next()
        } catch {}
    }
}

/// A sketch of a Schoology page in the live browser: Home with its To Do list, or the gradebook.
private struct SchoologySketch: View {
    enum Page { case home, grades }
    let page: Page
    let highlight: String?

    private static let line = Color(hex: 0xdde1e6)
    private static let grades = [("Honors Chemistry", "A-  90.1%"), ("English 2 Honors", "A  94.3%"),
                                 ("Algebra 2/Trig Honors", "B+  88.6%"), ("Spanish 3", "A  95.2%"),
                                 ("World History", "A-  91.0%"), ("Hebrew 2", "A  96.4%")]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.85)).frame(width: 52, height: 7)
                Spacer()
                ForEach(0..<3, id: \.self) { _ in Circle().fill(.white.opacity(0.55)).frame(width: 8, height: 8) }
            }
            .padding(.horizontal, 10).frame(height: 22)
            .background(Color(hex: 0x2f5f8a))
            Group {
                if page == .home { home } else { gradebook }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.opacity)
        }
        .background(Color(hex: 0xf4f5f7))
    }

    private var home: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                label("Recent Activity")
                ForEach(0..<3, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        bar(width: index == 1 ? 90 : 120)
                        bar(width: index == 1 ? 120 : 70)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                label("To Do")
                ForEach([Sample.quiz, Sample.test, Sample.extra], id: \.title) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color(hex: 0x2f5f8a)).lineLimit(1)
                        Text("\(Sample.weekday(item.days)), \(item.time)").font(.system(size: 8)).foregroundStyle(Color.sfMuted)
                    }
                }
            }
            .padding(8)
            .frame(width: 136, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(highlight == "todo" ? Color.sfGold : Self.line,
                                                              lineWidth: highlight == "todo" ? 2 : 1))
        }
    }

    private var gradebook: some View {
        VStack(alignment: .leading, spacing: 3) {
            label("Grades")
            ForEach(Self.grades, id: \.0) { course, grade in
                HStack {
                    Text(course).font(.system(size: 9.5)).foregroundStyle(Color.sfText)
                    Spacer()
                    Text(grade).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Color.sfText)
                }
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.white, in: RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(highlight == "chem" && course == "Honors Chemistry"
                                                                  ? Color.sfGold : .clear, lineWidth: 2))
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .bold)).foregroundStyle(Color(hex: 0x333a42))
    }

    private func bar(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(Self.line).frame(width: width, height: 5)
    }
}
