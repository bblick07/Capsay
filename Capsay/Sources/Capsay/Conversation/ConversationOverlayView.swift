import SwiftUI

/// One glass sheet behind the conversation, as strong as the Settings slider says, and
/// separate glass controls below it. Everything on the sheet is a plain fill, so glass
/// never sits on glass.
struct ConversationOverlayView: View {
    @ObservedObject var model: ConversationModel
    @ObservedObject private var settings = Settings.shared
    let onClose: () -> Void

    var body: some View {
        // Only the controls share a container. It draws glass above clipping, so scrolling
        // bubbles inside it would slide over the header.
        VStack(spacing: 8) {
            conversation
            GlassGroup(spacing: 4) { ControlBar(model: model, onClose: onClose) }
        }
        .padding(14) // room for the glass shadow
    }

    private var hint: String {
        if model.handsFree, let heard = model.unclearAnswer { return "I heard \"\(ActionPolicy.brief(heard))\". Say yes or no." }
        return model.handsFree ? "Say yes or no, press Return, or say what to do instead." : "Hold \(TalkKey.name) and say yes or no, press Return, or say what to do instead."
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            header
            if model.messages.isEmpty { emptyState } else { transcript }
            if let confirmation = model.confirmation {
                ConfirmationCard(question: confirmation.question, spokenHint: hint) { model.resolveConfirmation($0) }
                    .id(confirmation.id)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 11)
        .padding(.top, 5)
        .padding(.bottom, 6)
        .background(PanelBacking(strength: settings.panelBacking))
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Text("Ask AI").font(.system(size: 13, weight: .semibold))
                if !model.modelName.isEmpty {
                    Text(model.modelName).font(.system(size: 11)).opacity(0.7).lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .piece(Capsule())
            .allowsHitTesting(false) // drag through to the window handle behind
            Spacer()
            Toggle(isOn: $settings.macControl) {
                Label("Mac Control", systemImage: "cursorarrow.click.2")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .piece(Capsule(), on: settings.macControl)
            }
            .toggleStyle(.button)
            .buttonStyle(.plain)
            .help(settings.macControl ? "On: commands act on this Mac automatically" : "Off: Capsay only answers questions")
            Toggle(isOn: $model.speakReplies) {
                Label("Speak replies", systemImage: model.speakReplies ? "speaker.wave.2.fill" : "speaker.slash")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28, height: 28)
                    .piece(Circle(), on: model.speakReplies)
            }
            .toggleStyle(.button)
            .buttonStyle(.plain)
            .help(model.speakReplies ? "Replies are read aloud" : "Replies are silent")
        }
        .padding(.vertical, 6)
        .background(WindowDragArea())
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(settings.macControl ? "Ask, or tell your Mac what to do" : "Ask anything").font(.title3.weight(.medium))
            Text(settings.macControl
                ? "Try \"open Spotify\", \"search YouTube for jazz\" or \"click Sign in\"."
                : "Hold \(TalkKey.name) while you talk\(TapKey.current == .off ? "" : ", or tap \(TapKey.current.title) twice to go hands-free"). Shift + \(TalkKey.name) or Esc closes this panel.")
                .font(.callout).opacity(0.8)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .piece(RoundedRectangle(cornerRadius: 18))
        .allowsHitTesting(false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.messages) { message in
                        if message.role == .action { ActionPill(message: message) } else { MessageBubble(message: message) }
                    }
                    if !model.liveWords.isEmpty {
                        MessageBubble(message: ChatMessage(role: .user, text: model.liveWords)).opacity(0.65)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 3) // room for the glass rim
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .clipped()
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.liveWords) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.confirmation) { // the card takes space from the transcript
                DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
}

private struct ActionPill: View {
    let message: ChatMessage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let good = dark ? Color(red: 0.45, green: 0.85, blue: 0.55) : Color(red: 0.06, green: 0.45, blue: 0.2)
        let bad = dark ? Color(red: 1, green: 0.72, blue: 0.4) : Color(red: 0.62, green: 0.32, blue: 0)
        HStack(spacing: 7) {
            Image(systemName: message.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(message.isError ? bad : good)
            Text(message.text).foregroundStyle(dark ? Color(white: 0.95) : Color(white: 0.08))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .piece(RoundedRectangle(cornerRadius: 15))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct ConfirmationCard: View {
    let question: String
    let spokenHint: String
    let answer: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 10) {
            Text(question)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(dark ? Color.white : Color.black)
                .fixedSize(horizontal: false, vertical: true)
            Text(spokenHint)
                .font(.system(size: 12)).foregroundStyle(dark ? Color(white: 0.75) : Color(white: 0.35))
            HStack(spacing: 8) {
                button("Cancel", fill: dark ? Color(white: 0.3) : Color(white: 0.86), text: dark ? .white : .black) { answer(false) }
                button("Confirm ↩", fill: Color(red: 0.78, green: 0.22, blue: 0.12), text: .white) { answer(true) }
            }
        }
        .padding(13)
        .background(dark ? Color(white: 0.16).opacity(0.94) : Color.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 16))
    }

    private func button(_ title: String, fill: Color, text: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(text)
                .frame(maxWidth: .infinity).frame(height: 32)
                .background(fill, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    @Environment(\.colorScheme) private var scheme
    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack(spacing: 0) {
            if isUser { Spacer(minLength: 44) }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(MessageText.blocks(message.text).enumerated()), id: \.offset) { _, block in
                    if block.isCode {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(block.text).font(.system(size: 12, design: .monospaced)).fixedSize()
                        }
                        .padding(10)
                        .background((dark ? Color.black : Color.gray).opacity(dark ? 0.35 : 0.14), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text(MessageText.styled(block.text)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(foreground) // set inside the piece, so it wins over the piece's own color
            .lineSpacing(2)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .piece(RoundedRectangle(cornerRadius: 16), on: isUser, solid: message.isError)
            .contextMenu {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
            }
            if !isUser { Spacer(minLength: 28) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isUser ? "You" : "Capsay"): \(message.text)")
    }

    // Text and fill come from the same value and are fixed colors. Semantic ones are
    // re-tinted by the glass behind them and can end up dark on dark.
    private var dark: Bool { scheme == .dark }
    private var foreground: Color {
        if isUser { return .white }
        if message.isError { return dark ? Color(red: 1, green: 0.55, blue: 0.5) : Color(red: 0.72, green: 0.1, blue: 0.08) }
        return dark ? Color(white: 0.95) : Color(white: 0.08)
    }
}

enum MessageText {
    struct Block { let text: String; let isCode: Bool }

    static func blocks(_ text: String) -> [Block] {
        text.components(separatedBy: "```").enumerated().compactMap { i, part in
            var body = part
            if i % 2 == 1, let newline = body.firstIndex(where: \.isNewline) { // drop the language tag
                body = String(body[body.index(after: newline)...])
            }
            body = body.trimmingCharacters(in: .newlines)
            return body.trimmingCharacters(in: .whitespaces).isEmpty ? nil : Block(text: body, isCode: i % 2 == 1)
        }
    }

    static func styled(_ text: String) -> AttributedString {
        // Headings and list marks are not inline Markdown; turn them into plain equivalents.
        let simple = text
            .replacingOccurrences(of: #"(?m)^#{1,6}\s+(.+)$"#, with: "**$1**", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^(\s*)[*\-+]\s+"#, with: "$1• ", options: .regularExpression)
        guard var styled = try? AttributedString(
            markdown: simple, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
        styled.link = nil // a reply may quote a page; nothing in it should open on a stray click
        return styled
    }
}

// MARK: - Controls

private struct ControlBar: View {
    @ObservedObject var model: ConversationModel
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            StatusPill(model: model)
                .frame(maxWidth: .infinity)
            GlassIconButton(
                title: model.speakReplies ? "Mute replies" : "Unmute replies",
                symbol: model.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill") { model.speakReplies.toggle() }
            GlassIconButton(title: "Clear conversation", symbol: "trash") { model.clear() }
                .disabled(model.messages.isEmpty)
            GlassIconButton(title: "Close", symbol: "xmark", action: onClose)
        }
    }
}

private struct StatusPill: View {
    @ObservedObject var model: ConversationModel

    private var label: String {
        switch model.status {
        case .listening where model.handsFree: return model.confirmation == nil ? "Listening, just talk" : "Say yes or no"
        case .ready where model.handsFree: return "Hands-free"
        default: return model.status.label
        }
    }

    var body: some View {
        HStack(spacing: 9) {
            indicator.frame(width: 20, height: 18)
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .piece(Capsule(), glass: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private var indicator: some View {
        switch model.status {
        case .ready:
            Image(systemName: "capslock").opacity(0.7)
        case .listening:
            TimelineView(.periodic(from: .now, by: 1 / 20)) { _ in LevelBars(level: model.level()) }
        case .replying:
            Image(systemName: "text.bubble").foregroundStyle(.tint)
        case .confirming:
            Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        case .thinking, .acting, .preparing:
            ProgressView().controlSize(.small)
        }
    }
}

private struct LevelBars: View {
    let level: Float

    var body: some View {
        let value = CGFloat(max(0, min(1, (20 * log10(max(level, 0.00001)) + 50) / 42)))
        HStack(spacing: 2.5) {
            ForEach([0.55, 1, 0.75, 0.4], id: \.self) { weight in
                Capsule().fill(.red).frame(width: 2.5, height: max(3, 18 * value * weight))
            }
        }
        .frame(height: 18)
    }
}

private struct GlassIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .opacity(isEnabled ? 1 : 0.5)
                .frame(width: 40, height: 40)
                .piece(Circle(), glass: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Liquid Glass, with a material fallback before macOS 26

private struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A glass sheet that can be partly faded, leaving the desktop sharp through it.
private struct PanelBacking: View {
    let strength: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        let tint = scheme == .dark ? Color.black : Color.white
        Group {
            if #available(macOS 26.0, *) {
                shape.fill(tint.opacity(0.28)).glassEffect(.clear, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .opacity(strength)
        .overlay(shape.strokeBorder(Color.white.opacity(0.22 * min(1, strength * 2)), lineWidth: 1))
    }
}

/// Thin fill with a fixed text color to match, at about 5:1 or better for normal text
/// over plain white or plain black.
private struct Piece<S: InsettableShape>: ViewModifier {
    let shape: S
    let on: Bool
    let glass: Bool
    let solid: Bool // colored text needs more behind it
    @Environment(\.colorScheme) private var scheme

    private var fill: Color {
        if on { return Color(red: 0.07, green: 0.32, blue: 0.78).opacity(0.88) }
        return scheme == .dark ? Color.black.opacity(solid ? 0.9 : 0.68) : Color.white.opacity(solid ? 0.94 : 0.66)
    }

    func body(content: Content) -> some View {
        let filled = content
            .foregroundStyle(on || scheme == .dark ? Color.white : Color.black)
            .background(fill, in: shape)
            .contentShape(shape)
        if !glass {
            filled
        } else if #available(macOS 26.0, *) {
            filled.glassEffect(.clear.interactive(), in: shape)
        } else {
            filled.background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.18)))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
    }
}

private extension View {
    func piece(_ shape: some InsettableShape, on: Bool = false, glass: Bool = false, solid: Bool = false) -> some View {
        modifier(Piece(shape: shape, on: on, glass: glass, solid: solid))
    }
}
