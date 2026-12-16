import SwiftUI

enum IslandMode: String, CaseIterable {
    case claude, codex, antigravity, copilot, usage

    var label: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .copilot: return "Copilot"
        case .usage: return "Usage"
        }
    }
    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "atom"
        case .copilot: return "airplane"
        case .usage: return "chart.pie.fill"
        }
    }
    var tint: Color {
        switch self {
        case .claude: return Palette.claude
        case .codex: return Palette.codex
        case .antigravity: return Palette.antigravity
        case .copilot: return Palette.copilot
        case .usage: return .white
        }
    }
    var agent: SessionSender.Agent? {
        switch self {
        case .claude: return .claude
        case .codex: return .codex
        case .antigravity: return .antigravity
        case .copilot: return .copilot
        case .usage: return nil
        }
    }
}

enum Palette {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let claudeSoft = Color(red: 0.95, green: 0.72, blue: 0.60)
    static let claudeDeep = Color(red: 0.55, green: 0.27, blue: 0.19)
    static let codex = Color(red: 0.42, green: 0.66, blue: 1.0)
    static let codexSoft = Color(red: 0.70, green: 0.84, blue: 1.0)
    static let codexDeep = Color(red: 0.20, green: 0.35, blue: 0.66)
    static let antigravity = Color(red: 0.36, green: 0.86, blue: 0.62)
    static let copilot = Color(red: 0.74, green: 0.58, blue: 1.0)
}

/// Black shape that hugs the top edge: square top corners, rounded bottom
/// corners, with small inward flares at the top so it melts into the bezel.
struct IslandShape: Shape {
    var bottomRadius: CGFloat
    var topFlare: CGFloat = 6

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let br = min(bottomRadius, r.height / 2, r.width / 2)
        let f = topFlare
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + f, y: r.minY + f), control: CGPoint(x: r.minX + f, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + f, y: r.maxY - br))
        p.addQuadCurve(to: CGPoint(x: r.minX + f + br, y: r.maxY), control: CGPoint(x: r.minX + f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f - br, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - f, y: r.maxY - br), control: CGPoint(x: r.maxX - f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - f, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var claude: ClaudeFeed
    @ObservedObject var codex: CodexFeed
    @ObservedObject var antigravity: AntigravityFeed
    @ObservedObject var copilot: CopilotFeed
    @ObservedObject var usage: UsageTracker
    @ObservedObject var ui: IslandUIState
    @ObservedObject var voice: VoiceInput

    @State private var pulse = false

    private var collapsedSize: CGSize { CGSize(width: ui.notchWidth + 96, height: ui.notchHeight) }
    private var size: CGSize { ui.expanded ? IslandUIState.expandedSize : collapsedSize }
    private var feed: Feed? {
        switch ui.mode {
        case .claude: return claude
        case .codex: return codex
        case .antigravity: return antigravity
        case .copilot: return copilot
        case .usage: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandShape(bottomRadius: ui.expanded ? 26 : 12)
                    .fill(Color.black)
                    .shadow(color: .black.opacity(ui.expanded ? 0.35 : 0), radius: 12, y: 4)

                VStack(alignment: .leading, spacing: 0) {
                    header
                    if ui.expanded {
                        Group {
                            switch ui.mode {
                            case .claude: FeedContent(feed: claude, tint: Palette.claude)
                            case .codex: FeedContent(feed: codex, tint: Palette.codex)
                            case .antigravity: FeedContent(feed: antigravity, tint: Palette.antigravity)
                            case .copilot: FeedContent(feed: copilot, tint: Palette.copilot)
                            case .usage: UsageContent(usage: usage)
                            }
                        }
                        .id(ui.mode)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .padding(.horizontal, 6 + (ui.expanded ? 16 : 10))

                if ui.expanded, let feed {
                    VoiceBar(voice: voice, feed: feed, tint: ui.mode.tint,
                             onMic: { micTapped(feed) }, onMore: { explainMore(feed) })
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) { ui.expanded.toggle() }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: ui.expanded)
        .animation(.easeInOut(duration: 0.25), value: ui.mode)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    // Left ear: mode switcher (or current mode icon when collapsed).
    // Right ear: status of the current feed.
    private var header: some View {
        HStack(spacing: 6) {
            if ui.expanded {
                HStack(spacing: 2) {
                    ForEach(IslandMode.allCases, id: \.self) { m in
                        Button { ui.mode = m } label: {
                            Image(systemName: m.symbol)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(ui.mode == m ? m.tint : .white.opacity(0.4))
                                .frame(width: 24, height: 20)
                                .background(
                                    Capsule().fill(Color.white.opacity(ui.mode == m ? 0.14 : 0))
                                )
                        }
                        .buttonStyle(.plain)
                        .help(m.label)
                    }
                }
            } else {
                Image(systemName: ui.mode.symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(ui.mode.tint)
                    .rotationEffect(.degrees(isBusy && ui.mode == .claude ? (pulse ? 20 : -20) : 0))
            }
            Spacer(minLength: ui.notchWidth)
            if ui.expanded {
                Text(ui.mode.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            if let feed {
                if ui.expanded {
                    Text("· " + phaseLabel(feed.phase))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                }
                Circle()
                    .fill(phaseColor(feed.phase))
                    .frame(width: 7, height: 7)
                    .opacity(isBusy ? (pulse ? 1 : 0.35) : 1)
            } else {
                // Usage mode: tiny two-tone indicator of today's split.
                HStack(spacing: 3) {
                    Circle().fill(Palette.claude).frame(width: 6, height: 6)
                    Circle().fill(Palette.codex).frame(width: 6, height: 6)
                    Circle().fill(Palette.antigravity).frame(width: 6, height: 6)
                    Circle().fill(Palette.copilot).frame(width: 6, height: 6)
                }
            }
        }
        .frame(height: ui.notchHeight)
    }

    private func micTapped(_ feed: Feed) {
        switch voice.state {
        case .idle, .failed:
            if feed.isBusy { flash("Wait for the current reply to finish"); return }
            if feed.sessionId.isEmpty { flash("No \(ui.mode.label) session found yet"); return }
            voice.start()
        case .recording:
            let text = voice.stop()
            guard !text.isEmpty else { voice.state = .idle; return }
            voice.lastQuestion = text
            voice.lastSessionId = feed.sessionId
            send(text, to: feed)
        case .sending:
            break
        }
    }

    /// "+" button: sends just "more" to the session the last voice question went to.
    private func explainMore(_ feed: Feed) {
        guard voice.state == .idle || { if case .failed = voice.state { return true }; return false }(),
              !voice.lastQuestion.isEmpty else { return }
        if feed.isBusy { flash("Wait for the current reply to finish"); return }
        send("more", to: feed)
    }

    private func send(_ text: String, to feed: Feed, shownAs: String? = nil) {
        voice.state = .sending
        // Show the prompt right away; the session log catches up shortly.
        feed.prompt = shownAs ?? text
        feed.text = ""
        feed.phase = .thinking
        feed.status = "Sending…"
        feed.lastActivity = Date()
        guard let agent = ui.mode.agent else { return }
        SessionSender.send(text, agent: agent,
                           sessionId: feed.sessionId, cwd: feed.cwd) { err in
            if let err { flash(err) } else { voice.state = .idle }
        }
    }

    private func flash(_ message: String) {
        voice.state = .failed(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if case .failed(let m) = voice.state, m == message { voice.state = .idle }
        }
    }

    private var isBusy: Bool {
        guard let p = feed?.phase else { return false }
        return p == .thinking || p == .tool || p == .writing
    }

    private func phaseColor(_ p: Feed.Phase) -> Color {
        switch p {
        case .idle: return .gray
        case .thinking: return .orange
        case .tool: return .yellow
        case .writing: return .blue
        case .done: return .green
        }
    }

    private func phaseLabel(_ p: Feed.Phase) -> String {
        switch p {
        case .idle: return "idle"
        case .thinking: return "thinking"
        case .tool: return "working"
        case .writing: return "writing"
        case .done: return "done"
        }
    }
}

// MARK: - Live output of one agent

struct FeedContent: View {
    @ObservedObject var feed: Feed
    let tint: Color

    @State private var shown = ""
    @State private var typer: Timer?
    @State private var picking = false
    @State private var typedURL: URL?

    var body: some View {
        Group {
            if picking {
                SessionPicker(feed: feed, tint: tint) { picking = false }
                    .transition(.opacity)
            } else {
                output.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: picking)
        .onAppear { shown = feed.text; typedURL = feed.currentURL }
        .onChange(of: feed.text) { startTyping(to: $0) }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button { picking = true } label: {
                    HStack(spacing: 3) {
                        if feed.pinned != nil {
                            Image(systemName: "pin.fill").font(.system(size: 8))
                        }
                        Text(feed.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundColor(tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(tint.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Switch chat")
                .layoutPriority(1)
                if !feed.prompt.isEmpty {
                    Text("› " + feed.prompt.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    MarkdownView(text: displayText)
                    Color.clear.frame(height: 24).id("bottom")   // keep last line clear of the mic
                }
                .onChange(of: shown) { _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            if feed.phase == .tool || feed.phase == .thinking {
                Text(feed.status)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.trailing, 40)   // room for the mic button
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 14)
    }

    private var displayText: String {
        shown.isEmpty ? (feed.phase == .idle ? feed.status : "…") : shown
    }

    /// Reveal new text a few characters at a time so chunks feel streamed.
    private func startTyping(to target: String) {
        typer?.invalidate()
        // Switched to another chat: show its text at once instead of retyping it.
        if feed.currentURL != typedURL {
            typedURL = feed.currentURL
            shown = target
            return
        }
        if !target.hasPrefix(shown) { shown = "" }
        let total = target.count
        typer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { t in
            let remaining = total - shown.count
            if remaining <= 0 { t.invalidate(); return }
            let step = max(2, remaining / 40)
            shown = String(target.prefix(shown.count + step))
        }
    }
}

// MARK: - Usage: one column per agent

struct UsageContent: View {
    @ObservedObject var usage: UsageTracker

    var body: some View {
        let all = [usage.claude, usage.codex, usage.antigravity, usage.copilot].map(\.total).reduce(0, +)
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(columns.enumerated()), id: \.offset) { i, c in
                if i > 0 { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 6) }
                UsageSide(name: c.name, totals: c.totals, color: c.color, limits: c.limits,
                          share: all == 0 ? 0 : Double(c.totals.total) / Double(all), note: c.note)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var columns: [(name: String, totals: TokenTotals, color: Color, limits: [RateLimit], note: String)] {
        [("Claude", usage.claude, Palette.claude, usage.claudeLimits, ""),
         ("Codex", usage.codex, Palette.codex, usage.codexLimits, ""),
         ("Antigravity", usage.antigravity, Palette.antigravity, [], ""),
         ("Copilot", usage.copilot, Palette.copilot, [],
          usage.copilot.requests == 1 ? "1 request" : "\(usage.copilot.requests) requests")]
    }
}

struct UsageSide: View {
    let name: String
    let totals: TokenTotals
    let color: Color
    let limits: [RateLimit]
    let share: Double
    let note: String

    /// Output brightest, cached darkest.
    private var shades: [Color] { [color.opacity(0.35), color.opacity(0.65), color] }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(name).font(.system(size: 11, weight: .bold)).foregroundColor(color).lineLimit(1)
                Spacer(minLength: 2)
                Text("\(Int((share * 100).rounded()))%")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.5))
            }
            HStack(spacing: 8) {
                Donut(values: [Double(totals.cached), Double(totals.input), Double(totals.output)],
                      colors: shades, lineWidth: 7) {
                    Text(compact(totals.total))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .minimumScaleFactor(0.7)
                }
                .frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 2) {
                    legend("Out", totals.output, shades[2])
                    legend("In", totals.input, shades[1])
                    legend("Cache", totals.cached, shades[0])
                }
            }
            if limits.isEmpty {
                Text(footer)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.4))
                    .lineLimit(1)
            } else {
                ForEach(Array(limits.enumerated()), id: \.offset) { _, l in limitBar(l) }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var footer: String {
        if totals.total == 0 { return "Nothing today" }
        if !note.isEmpty { return note }
        return "\(totals.responses) responses"
    }

    private func legend(_ label: String, _ value: Int, _ c: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5).fill(c).frame(width: 6, height: 6)
            Text(label).font(.system(size: 9)).foregroundColor(.white.opacity(0.55)).fixedSize()
            Spacer(minLength: 3)
            Text(compact(value)).font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundColor(.white)
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    private func limitBar(_ l: RateLimit) -> some View {
        // A window that has already reset means the saved number is stale.
        let stale = l.resetsAt < Date()
        let used = stale ? 0 : l.usedPercent
        let label = l.windowMinutes >= 1440 ? "Wk" : "\(l.windowMinutes / 60)h"
        let barColor: Color = used > 85 ? .red : used > 60 ? .orange : color
        return HStack(spacing: 4) {
            Text(label).font(.system(size: 9, weight: .medium)).foregroundColor(.white.opacity(0.55))
                .frame(width: 16, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(barColor).frame(width: g.size.width * min(1, used / 100))
                }
            }
            .frame(height: 4)
            Text(stale ? "–" : "\(Int(used))%").font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundColor(.white.opacity(stale ? 0.4 : 1))
                .frame(width: 26, alignment: .trailing)
        }
        .help(stale ? "Not updated since this window reset" + (name == "Claude" ? ". Run claude in a terminal to refresh." : "")
                    : "Resets \(l.resetsAt.formatted(date: .abbreviated, time: .shortened))")
    }
}

/// Ring chart whose segments sweep in when values change.
struct Donut<Center: View>: View {
    let values: [Double]
    let colors: [Color]
    var lineWidth: CGFloat = 10
    @ViewBuilder let center: () -> Center

    @State private var progress: CGFloat = 0

    var body: some View {
        let total = max(values.reduce(0, +), 1)
        let fractions = values.map { CGFloat($0 / total) }
        ZStack {
            Circle().stroke(Color.white.opacity(0.08), lineWidth: lineWidth)
            ForEach(fractions.indices, id: \.self) { i in
                let start = fractions[..<i].reduce(0, +)
                Circle()
                    .trim(from: start * progress, to: (start + fractions[i]) * progress)
                    .stroke(colors[i], style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            center()
        }
        .padding(lineWidth / 2)
        .onAppear { withAnimation(.easeOut(duration: 0.9)) { progress = 1 } }
    }
}

func compact(_ n: Int) -> String {
    let d = Double(n)
    switch d {
    case 1_000_000_000...: return String(format: "%.1fB", d / 1_000_000_000)
    case 1_000_000...: return String(format: d >= 10_000_000 ? "%.0fM" : "%.1fM", d / 1_000_000)
    case 1_000...: return String(format: d >= 10_000 ? "%.0fK" : "%.1fK", d / 1_000)
    default: return "\(n)"
    }
}

// MARK: - Voice input bar (bottom-right mic)

struct VoiceBar: View {
    @ObservedObject var voice: VoiceInput
    @ObservedObject var feed: Feed
    let tint: Color
    let onMic: () -> Void
    let onMore: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            switch voice.state {
            case .recording:
                HStack(spacing: 8) {
                    Levels(level: voice.level, color: .red)
                    Text(voice.transcript.isEmpty ? "Listening…" : voice.transcript)
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Button { voice.cancel() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.white.opacity(0.6))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }
                .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
                .background(Capsule().fill(Color(white: 0.13)))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            case .failed(let msg):
                Text(msg)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color(white: 0.13)))
            default:
                EmptyView()
            }
            if showMore { moreButton.transition(.scale.combined(with: .opacity)) }
            micButton
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: voice.state)
    }

    /// Only for the session the last voice question went to, once it has answered.
    private var showMore: Bool {
        voice.state == .idle && !voice.lastQuestion.isEmpty
            && voice.lastSessionId == feed.sessionId && !feed.isBusy
    }

    private var moreButton: some View {
        Button(action: onMore) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color(white: 0.16)))
        }
        .buttonStyle(.plain)
        .help("Send \"more\"")
    }

    private var micButton: some View {
        let recording = voice.state == .recording
        let sending = voice.state == .sending
        let disabled = sending || (feed.isBusy && !recording)
        return Button(action: onMic) {
            ZStack {
                Circle()
                    .fill(recording ? Color.red : Color(white: 0.16))
                    .scaleEffect(recording ? 1 + CGFloat(voice.level) * 0.25 : 1)
                if sending {
                    ProgressView().controlSize(.small).scaleEffect(0.6)
                } else {
                    Image(systemName: recording ? "arrow.up" : "mic.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(recording ? .white : tint)
                }
            }
            .frame(width: 26, height: 26)
            .opacity(disabled ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .help(recording ? "Send" : sending ? "Sending…" : "Talk to this session")
    }
}

/// Three little bars that bounce with the input level.
struct Levels: View {
    let level: Float
    let color: Color
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: 4 + CGFloat(level) * [10, 14, 8][i])
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

// MARK: - Chat switcher

struct SessionPicker: View {
    @ObservedObject var feed: Feed
    let tint: Color
    let close: () -> Void

    @State private var sessions: [SessionInfo]?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Switch chat").font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    row(icon: "dot.radiowaves.left.and.right", title: "Follow latest automatically",
                        detail: "Switches to whichever chat is active", selected: feed.pinned == nil) {
                        feed.pinned = nil
                        close()
                    }
                    if let sessions {
                        ForEach(sessions) { s in
                            row(icon: "bubble.left", title: s.title,
                                detail: [s.project, relative(s.modified)].filter { !$0.isEmpty }.joined(separator: " · "),
                                selected: feed.pinned == s.url) {
                                feed.pinned = s.url
                                close()
                            }
                        }
                        if sessions.isEmpty {
                            Text("No recent chats found").font(.system(size: 11)).foregroundColor(.white.opacity(0.4))
                                .padding(.top, 6)
                        }
                    } else {
                        ProgressView().controlSize(.small).padding(.top, 8)
                    }
                    Color.clear.frame(height: 26)   // clear of the mic
                }
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 8)
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let list = feed.recentSessions()
                DispatchQueue.main.async { sessions = list }
            }
        }
    }

    private func row(icon: String, title: String, detail: String, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 10)).foregroundColor(tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 12, weight: .medium)).foregroundColor(.white).lineLimit(1)
                    Text(detail).font(.system(size: 9)).foregroundColor(.white.opacity(0.45)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(tint) }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(selected ? 0.1 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func relative(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
}
