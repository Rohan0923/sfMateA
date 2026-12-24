import SwiftUI

/// The Work tab: questions about the student's own Schoology (what's due, grades, what a score would do, GPA),
/// answered by sfMate's model from their Schoology alone (sfmate/app/work.py). For each question the model drives the
/// browser on screen, page by page, to find what it needs, and the student watches it click.
struct WorkView: View {
    @Environment(AppModel.self) private var app
    @State private var work = ChatModel(path: "work", browser: Schoology.shared)
    @State private var draft = ""
    @FocusState private var typing: Bool
    @AppStorage("work.browserHidden") private var browserHidden = false   // the X on the browser: just its strip
    private let schoology = Schoology.shared

    static let suggestions = ["What's due this week?", "What are my grades?",   // the demo shows these too
                               "What are my upcoming quizzes and tests?", "What's my GPA?"]

    var body: some View {
        VStack(spacing: 0) {
            Color.sfBackground.frame(height: 1)
            header
            browserCard
                .padding(.horizontal, 16)
                .animation(.easeOut(duration: 0.2), value: typing)
            conversation
            composer
        }
        .background(Color.sfBackground)
        .animation(.easeOut(duration: 0.2), value: collapsed)   // the answers move up and down with the browser
        #if DEBUG
        .task {   // test builds only: SFMATE_WORK_ASK asks questions on launch, one after another ("first || second")
            guard let questions = ProcessInfo.processInfo.environment["SFMATE_WORK_ASK"] else { return }
            try? await Task.sleep(for: .seconds(3))
            for question in questions.components(separatedBy: "||") {
                while work.busy || schoology.state == .reading { try? await Task.sleep(for: .milliseconds(500)) }
                work.send(question.trimmingCharacters(in: .whitespaces), app: app)
                try? await Task.sleep(for: .milliseconds(500))
                while work.busy { try? await Task.sleep(for: .milliseconds(500)) }
                print("SFMATE_WORK_ANSWER: \(work.messages.last?.text ?? "")")
            }
        }
        #endif
    }

    // ---------- title ----------
    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Work").font(.system(size: 30, weight: .bold)).foregroundStyle(Color.sfBrown)
                Rectangle().fill(Color.sfGold).frame(width: 58, height: 3)
            }
            Spacer()
            if !work.messages.isEmpty {
                Button { work.newChat() } label: {
                    Label("New", systemImage: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.sfBorder, lineWidth: 1))
                }
                .foregroundStyle(Color.sfText)
                .disabled(work.busy)
            }
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 12)
    }

    // ---------- the live browser ----------
    /// The live browser is up (not a connect or sign-in note), so its X can put it away.
    private var liveBrowser: Bool {
        switch schoology.state {
        case .off, .signingIn, .needsSignIn: false
        default: true
        }
    }

    /// Put away with the X: only the strip shows, and it says what sfMate is doing. The browser itself stays in place
    /// underneath, the same size, so the model drives it exactly as before.
    private var collapsed: Bool { browserHidden && liveBrowser }

    private var browserHeight: CGFloat { typing ? 150 : work.messages.isEmpty ? 340 : 250 }

    /// What sfMate is doing in the browser right now, if anything ("Clicking “Grades”").
    private var activity: String? {
        schoology.driving ? (schoology.activity ?? "Thinking") : schoology.state == .reading ? "Reading your Schoology" : nil
    }

    @ViewBuilder
    private var browserCard: some View {
        let corner: CGFloat = collapsed ? 17 : 18
        VStack(spacing: 0) {
            browserStrip
            Rectangle().fill(Color.sfBorder).frame(height: 1)
            Group {
                switch schoology.state {
                case .off:
                    browserNote("Connect your Schoology and watch sfMate read it, live, right here.",
                                button: "Connect Schoology") { schoology.connect() }
                case .signingIn:
                    browserNote("Signing in to Schoology…")
                case .needsSignIn:
                    browserNote("Schoology signed you out. Sign in again so sfMate can keep reading it.",
                                button: "Sign in again") { schoology.connect() }
                default:
                    BrowserView(webView: schoology.webView, interactive: !collapsed)
                        .overlay(alignment: .bottom) {
                            if let doing = activity {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text(doing + "…").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                }
                                .foregroundStyle(Color.sfBrown)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.white, in: Capsule())
                                .overlay(Capsule().stroke(schoology.driving ? Color.sfGold : Color.sfBorder, lineWidth: 1))
                                .padding(.horizontal, 12).padding(.bottom, 10)
                                .animation(.easeOut(duration: 0.15), value: doing)
                            }
                        }
                }
            }
            .frame(height: browserHeight - 35)
            .allowsHitTesting(!collapsed)
            .accessibilityHidden(collapsed)
        }
        .frame(height: collapsed ? 34 : browserHeight, alignment: .top)   // collapsed: the rest is clipped away
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).stroke(Color.sfBorder, lineWidth: 1))
    }

    private var browserStrip: some View {
        HStack(spacing: 8) {
            Circle().fill(liveColor).frame(width: 8, height: 8)
            Text("LIVE").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(liveColor)
            Text(stripText).font(.system(size: 12)).foregroundStyle(Color.sfMuted).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if !collapsed && schoology.isConnected && schoology.state != .reading && schoology.state != .signingIn
                && !schoology.driving {
                Button { schoology.reload() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.sfGoldDark).frame(width: 28, height: 24)
                }
                .accessibilityLabel("Reload the page")
            }
            if liveBrowser {
                Button { withAnimation(.easeOut(duration: 0.2)) { browserHidden.toggle() } } label: {
                    Group {
                        if collapsed {
                            Text("Show").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
                        } else {
                            Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.sfMuted)
                        }
                    }
                    .frame(minWidth: 30, minHeight: 34).contentShape(Rectangle())
                }
                .accessibilityLabel(collapsed ? "Show the browser" : "Hide the browser")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 34)
    }

    private var liveColor: Color {
        if schoology.driving { return .sfGold }
        switch schoology.state {
        case .reading: return .sfGold
        case .connected, .failed: return Color(hex: 0x3f8f4f)
        default: return .sfFaint
        }
    }

    private var stripText: String {
        guard liveBrowser else { return "sfhs.schoology.com" }
        if collapsed, let doing = activity { return doing + "…" }   // the browser's put away: say what it's doing here
        return schoology.driving ? "sfMate is using your Schoology" : schoology.currentPage
    }

    private func browserNote(_ text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "sum").font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.sfGold)
            Text(text).font(.system(size: 15)).foregroundStyle(Color.sfMuted).multilineTextAlignment(.center)
            if let button {
                Button(action: action) { PillLabel(button) }.buttonStyle(.plain)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // ---------- the answers ----------
    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if work.messages.isEmpty { examples }
                    ForEach(work.messages) { message in
                        MessageRow(message: message, chat: work).id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .tapToHideKeyboard($typing)
            .onChange(of: work.messages.last?.text) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: work.messages.last?.status) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: work.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private var examples: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(Self.suggestions, id: \.self) { suggestion in
                Button { work.send(suggestion, app: app) } label: {
                    Text(suggestion)
                        .font(.system(size: 14)).foregroundStyle(Color.sfText).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.sfBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(work.busy)
            }
        }
    }

    // ---------- the question box ----------
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                if typing { HideKeyboardButton { typing = false } }
                TextField("Question", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($typing)
                    .font(.system(size: 15))
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(typing ? Color.sfGold : Color.sfBorder, lineWidth: 1))
                    .onSubmit(send)
                Button(action: work.busy ? work.stop : send) {
                    Image(systemName: work.busy ? "stop.fill" : "paperplane.fill")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(canSend || work.busy ? Color.sfGold : Color.sfGold.opacity(0.45),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(!canSend && !work.busy)
                .accessibilityLabel(work.busy ? "Stop" : "Send")
            }
            .animation(.easeOut(duration: 0.15), value: typing)
            Text("*Note: Complex grade calculations take extra time to evaluate.")
                .font(.system(size: 12)).foregroundStyle(Color.sfMuted)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
        .background(Color.sfBackground)
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard canSend, !work.busy else { return }
        work.send(draft, app: app)
        draft = ""
    }
}
