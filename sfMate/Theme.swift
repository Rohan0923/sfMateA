import SwiftUI

// The colors, from the hsMate "Campus Aurora" palette: navy #242643, indigo #5556CE, lavender #A49AEE, mint #91DFC2,
// off-white #F3F6FF. The same as the website (app/static/*.html in the sfmate repo). The names are from the old
// Saint Francis brown and gold: sfGold is the accent, sfBrown the dark color.
extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }

    static let sfGold = Color(hex: 0x5556ce)           // indigo: buttons, accents, focus
    static let sfGoldDark = Color(hex: 0x4344b5)       // deeper indigo for text-sized things and pressed buttons
    static let sfBrown = Color(hex: 0x242643)          // navy: headings, the student's chat bubbles
    static let sfBackground = Color(hex: 0xf3f6ff)     // cool off-white
    static let sfText = Color(hex: 0x242643)
    static let sfMuted = Color(hex: 0x676a8c)
    static let sfFaint = Color(hex: 0xa2a5c2)          // finished reminders, the tab bar's other tabs
    static let sfBorder = Color(hex: 0xdde1f2)
    static let sfCream = Color(hex: 0xeceafd)          // a lavender tint: pills and soft fills
    static let sfLavender = Color(hex: 0xa49aee)
    static let sfMint = Color(hex: 0x91dfc2)
    static let sfSuccess = Color(hex: 0x23845f)        // a deeper mint, readable as text: connected, done
    static let sfErrorText = Color(hex: 0xa12c46)
    static let sfErrorBackground = Color(hex: 0xfdf0f3)
    static let sfErrorBorder = Color(hex: 0xf3c6d0)
    static let sfOverdue = Color(hex: 0xc0354f)        // a rose red, for what's past due

    // Saint Francis's own brown and gold, kept for its Brown day and Gold day badges, whose names are those colors
    static let schoolBrown = Color(hex: 0x3e251b)
    static let schoolGold = Color(hex: 0xb27a3f)
}

struct GoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(configuration.isPressed ? Color.sfGoldDark : Color.sfGold, in: RoundedRectangle(cornerRadius: 10))
            .opacity(isEnabled ? 1 : 0.6)
    }
}

struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Color.sfBrown : Color.sfMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(configuration.isPressed ? Color.sfCream : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A text field with the website's look: white, thin warm border, gold when focused.
struct SFField: ViewModifier {
    var focused: Bool
    func body(content: Content) -> some View {
        content
            .font(.system(size: 15))
            .foregroundStyle(Color.sfText)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(.white, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Color.sfGold : Color.sfBorder, lineWidth: 1))
    }
}

extension View {
    func sfField(focused: Bool = false) -> some View { modifier(SFField(focused: focused)) }

    /// The white card with a soft shadow the login and setup pages sit in.
    func sfCard() -> some View {
        padding(.horizontal, 24).padding(.vertical, 28)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: Color.sfBrown.opacity(0.08), radius: 16, y: 8)
    }
}

// ---------- the cards on the Today and My tabs ----------
extension View {
    /// A white card with a thin warm border.
    func tabCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.sfBorder, lineWidth: 1))
    }
}

/// A card's heading: the title, a quiet note beside it, and something to tap on the right.
struct CardHead<Trailing: View>: View {
    let title: String
    var note = ""
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(Color.sfBrown)
            if !note.isEmpty { Text(note).font(.system(size: 13)).foregroundStyle(Color.sfMuted).lineLimit(1) }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 7)
    }
}

extension CardHead where Trailing == EmptyView {
    init(title: String, note: String = "") {
        self.init(title: title, note: note) { EmptyView() }
    }
}

/// "Full menu ›": gold text with a chevron.
struct LinkLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 3) {
            Text(text)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
        }
        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
    }
}

/// "+ Add": gold text in a cream pill.
struct PillLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.sfGoldDark)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.sfCream, in: Capsule())
    }
}

/// The thin line between two rows of a card.
struct RowLine: View {
    var inset: CGFloat = 16
    var body: some View {
        Rectangle().fill(Color.sfCream).frame(height: 1).padding(.leading, inset).padding(.trailing, 16)
    }
}

/// Beside a message box while typing: puts the keyboard away, and the tab bar comes back with it.
struct HideKeyboardButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: 17, weight: .medium)).foregroundStyle(Color.sfMuted)
                .frame(width: 34, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hide keyboard")
        .transition(.move(edge: .leading).combined(with: .opacity))
    }
}

extension View {
    /// Typing, a tap anywhere in the conversation puts the keyboard away (buttons in it still work).
    func tapToHideKeyboard(_ typing: FocusState<Bool>.Binding) -> some View {
        simultaneousGesture(TapGesture().onEnded { if typing.wrappedValue { typing.wrappedValue = false } })
    }
}

/// The site's form error / notice box.
struct NoticeText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.sfErrorText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.sfErrorBackground, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.sfErrorBorder, lineWidth: 1))
    }
}

/// The hsMate mascot in a ring (the chat avatar and the welcome screen).
struct MascotAvatar: View {
    var size: CGFloat = 30
    var body: some View {
        Image("Mascot")   // already cut to a circle, so it fills the ring edge to edge
            .resizable().scaledToFit()
            .frame(width: size, height: size)
            .background(.white, in: Circle())
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.sfGold, lineWidth: size > 60 ? 2 : 1.5))
            .accessibilityLabel("sfMate")
    }
}

/// Three blinking gold dots while sfMate is thinking.
struct TypingDots: View {
    @State private var phase = 0.0
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle().fill(Color.sfGold).frame(width: 7, height: 7)
                    .opacity(dotOpacity(i))
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = 1 } }
        .accessibilityLabel("sfMate is typing")
    }

    private func dotOpacity(_ i: Int) -> Double {
        let t = (phase - Double(i) * 0.17).truncatingRemainder(dividingBy: 1)
        return t < 0.4 ? 0.25 + 1.9 * t : max(0.25, 1 - (t - 0.4) * 1.9)
    }
}
