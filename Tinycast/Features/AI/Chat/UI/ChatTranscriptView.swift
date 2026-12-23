import AppKit
import SwiftUI

struct ChatFindHighlight: Equatable {
    let query: String
    let matches: Set<UUID>
    let current: ChatFindOccurrence?
}

/// Where a transcript is drawn: the palette's scroll grammar is measured against its own bars.
enum ChatSurface {
    case palette
    case window
}

struct ChatTranscriptView: View {

    @Environment(\.metrics) private var metrics
    let messages: [ChatMessage]
    let status: String?
    let usage: AIUsage?
    let surface: ChatSurface
    /// Offered on the last reply once it has finished; nil where a surface has no room for it.
    var onRegenerate: (() -> Void)?
    /// Answers with one of the last reply's choices; nil leaves them unshown.
    var onChoose: ((String) -> Void)?
    var find: ChatFindHighlight?
    /// A command the model is waiting to run, answered from a card under the reply.
    var pendingCommand: AgentCommandRequest?
    var onAnswerCommand: ((Bool) -> Void)?
    /// Cleared when the reader scrolls up, so a streaming reply stops dragging them back down.
    @State private var followsTail: Bool
    /// The question just sent, held at the top so its answer is read from its first line.
    @State private var heldQuestion: UUID?
    /// Set once: a chat's first question is already at the top, so the scroll opens there.
    @State private var opensAtTop: Bool
    @State private var isAtEnd = true
    /// Read from the view's size, which is reported at once; scroll geometry only reports changes.
    @State private var containerHeight: CGFloat = 0
    @State private var scrollInsets: CGFloat = 0
    @State private var heldTop: HeldTop?
    @State private var tailBottom: CGFloat = 0

    /// Below this a backward move is momentum settling, not the reader asking for the wheel.
    private static let deliberateScroll: CGFloat = 2
    private static let commandCardID = "ai-command-card"
    nonisolated private static let stackSpace = "ai-transcript-stack"

    /// Where the reader sits and whether that is the end; a growing reply moves the end on its own.
    private struct ScrollMark: Equatable {
        var offset: CGFloat
        var container: CGFloat
        var insets: CGFloat
        var atEnd: Bool
    }

    /// Where the held question starts in the stack, tagged so a stale question's is never used.
    private struct HeldTop: Equatable {
        var id: UUID
        var y: CGFloat
    }

    init(
        messages: [ChatMessage], status: String?, usage: AIUsage?, surface: ChatSurface,
        onRegenerate: (() -> Void)? = nil, onChoose: ((String) -> Void)? = nil,
        find: ChatFindHighlight? = nil, pendingCommand: AgentCommandRequest? = nil,
        onAnswerCommand: ((Bool) -> Void)? = nil
    ) {
        self.messages = messages
        self.status = status
        self.usage = usage
        self.surface = surface
        self.onRegenerate = onRegenerate
        self.onChoose = onChoose
        self.find = find
        self.pendingCommand = pendingCommand
        self.onAnswerCommand = onAnswerCommand
        // A chat's first send swaps the empty state for this view, so it is born holding.
        let sent = Self.sentQuestion(in: messages)
        _heldQuestion = State(initialValue: sent)
        _followsTail = State(initialValue: sent == nil)
        _opensAtTop = State(initialValue: sent != nil && sent == messages.first?.id)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: every anchored jump and the end test measure an estimated height
                VStack(spacing: metrics.spacing.xl) {
                    ForEach(messages) { message in
                        let isLast = message.id == messages.last?.id
                        ChatMessageView(
                            message: message,
                            surface: surface,
                            status: isLast ? status : nil,
                            onRegenerate: isLast && message.role == .assistant
                                ? onRegenerate : nil,
                            // Only the latest reply's choices still answer anything.
                            onChoose: isLast && message.state == .complete ? onChoose : nil
                        )
                        .equatable()
                        .environment(\.chatTextHighlight, highlight(for: message.id))
                        .onGeometryChange(for: CGFloat?.self) { [isHeld = message.id == heldQuestion] in
                            isHeld ? $0.frame(in: .named(Self.stackSpace)).minY : nil
                        } action: { top in
                            if let top { heldTop = HeldTop(id: message.id, y: top) }
                        }
                        .id(message.id)
                    }
                    if let pendingCommand, let onAnswerCommand {
                        CommandApprovalCard(request: pendingCommand, onAnswer: onAnswerCommand)
                            .id(Self.commandCardID)
                    }
                    if let total = usage?.totalTokens {
                        Text("\(total.formatted()) tokens")
                            .font(metrics.typography.rowTrailing)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Color.clear
                        .frame(height: metrics.spacing.xxs)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.frame(in: .named(Self.stackSpace)).maxY
                        } action: {
                            tailBottom = $0
                        }
                        .id("ai-transcript-tail")
                }
                .coordinateSpace(.named(Self.stackSpace))
                .padding(.top, metrics.spacing.xl)
                .padding(.bottom, bottomInset + heldRoom)
                .lineSpacing(metrics.spacing.chatLine)
                // The gutter sits outside the cap, as the composer's does, so both share a column.
                .frame(maxWidth: surface == .window ? Theme.Size.aiChatReadingWidth : nil)
                .padding(.horizontal, metrics.spacing.xxl)
                .frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                containerHeight = $0
            }
            .modifier(TranscriptScrollChrome(surface: surface))
            // Reopened chats start at the latest message; other anchor roles fight the reader.
            .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
            .onScrollGeometryChange(for: ScrollMark.self) { geometry in
                ScrollMark(
                    offset: geometry.contentOffset.y,
                    container: geometry.containerSize.height,
                    insets: geometry.contentInsets.top + geometry.contentInsets.bottom,
                    // The offset rests at `-insetTop`, so the end is that far past offset plus band
                    atEnd: geometry.contentOffset.y + geometry.containerSize.height
                        + geometry.contentInsets.top
                        >= geometry.contentSize.height - metrics.spacing.chatFollowTailSlack)
            } action: { old, new in
                isAtEnd = new.atEnd
                scrollInsets = new.insets
                guard heldQuestion == nil else { return }
                // The offset is the only signal every device gives; the end wins, tested first
                if new.atEnd {
                    followsTail = true
                } else if new.container != old.container || new.offset >= old.offset {
                    // A scroll asked inside this geometry pass is lost, so the re-pin waits a turn
                    if followsTail { Task { follow(proxy, always: false) } }
                } else if new.offset < old.offset - Self.deliberateScroll {
                    followsTail = false
                }
            }
            // Born holding a question further down, as a reopened Quick AI mid-reply is.
            .onAppear {
                if let heldQuestion, !opensAtTop { scrollSoon(proxy, to: heldQuestion, anchor: .top) }
            }
            // Not a count: Quick AI's ⇥ swaps a finished chat for a new one in this same view.
            .onChange(of: sentQuestion) { _, question in
                if let question { hold(question, proxy: proxy) }
            }
            .onChange(of: messages.count) { countChanged(proxy: proxy) }
            .onChange(of: find?.current) { _, current in
                guard current != nil else { return }
                followsTail = false
                // Next turn: the text holding the match takes its anchor in this same update.
                Task { @MainActor in
                    withAnimation(.easeOut(duration: Theme.Duration.chatFooter)) {
                        proxy.scrollTo(ChatTextHighlight.currentAnchor, anchor: .center)
                    }
                }
            }
            .onChange(of: pendingCommand?.id) { _, id in
                if id != nil { scrollSoon(proxy, to: Self.commandCardID, anchor: .bottom) }
            }
            .onChange(of: messages) { follow(proxy, always: false) }
            .onChange(of: usage) { follow(proxy, always: false) }
            .overlay(alignment: .bottom) {
                let hidden = followsTail || isAtEnd
                ResumeFollowingButton {
                    heldQuestion = nil
                    followsTail = true
                    follow(proxy, always: true)
                }
                .padding(.bottom, metrics.spacing.lg)
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .animation(.easeOut(duration: Theme.Duration.chatFooter), value: hidden)
            }
        }
    }

    private func highlight(for id: UUID) -> ChatTextHighlight? {
        guard let find, find.matches.contains(id) else { return nil }
        return ChatTextHighlight(
            query: find.query, current: find.current?.messageID == id ? find.current : nil)
    }

    /// A send is held by its question; anything else lands on the end, as a reopen does.
    private func countChanged(proxy: ScrollViewProxy) {
        guard sentQuestion == nil else { return }
        heldQuestion = nil
        followsTail = true
        follow(proxy, always: true)
    }

    private var bottomInset: CGFloat {
        surface == .palette ? metrics.spacing.chatTranscriptBottom : metrics.spacing.xl
    }

    /// Just enough under a short reply for its question to reach the top, and none under a long one.
    private var heldRoom: CGFloat {
        guard let heldQuestion else { return 0 }
        let visibleHeight = max(0, containerHeight - scrollInsets)
        guard let heldTop, heldTop.id == heldQuestion else { return visibleHeight }
        return max(0, visibleHeight - (tailBottom - heldTop.y) - bottomInset)
    }

    private func hold(_ question: UUID, proxy: ScrollViewProxy) {
        heldQuestion = question
        followsTail = false
        scrollSoon(proxy, to: question, anchor: .top)
    }

    /// Next turn: a row added in this update has no frame to scroll to yet.
    private func scrollSoon(_ proxy: ScrollViewProxy, to id: some Hashable & Sendable, anchor: UnitPoint) {
        Task { @MainActor in
            withAnimation(.easeOut(duration: Theme.Duration.chatFooter)) {
                proxy.scrollTo(id, anchor: anchor)
            }
        }
    }

    private var sentQuestion: UUID? { Self.sentQuestion(in: messages) }

    /// A send ends on a reply just started, whose question is the message before it.
    private static func sentQuestion(in messages: [ChatMessage]) -> UUID? {
        guard messages.count >= 2, let reply = messages.last, reply.role == .assistant,
            reply.state == .streaming
        else { return nil }
        let question = messages[messages.count - 2]
        return question.role == .user ? question.id : nil
    }

    /// A reopened chat lands on its end; a growing reply follows only while the reader is there.
    private func follow(_ proxy: ScrollViewProxy, always: Bool) {
        guard always || (followsTail && heldQuestion == nil) else { return }
        proxy.scrollTo("ai-transcript-tail", anchor: .bottom)
    }
}

/// The reader's say over a command: nothing runs until Run is clicked, and Stop counts as no.
private struct CommandApprovalCard: View {
    @Environment(\.metrics) private var metrics
    let request: AgentCommandRequest
    let onAnswer: (Bool) -> Void
    @State private var showsCommand = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.codeBlock, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.md) {
            Label("Run this command on your Mac?", systemImage: "terminal")
                .font(metrics.typography.rowTrailing.weight(.semibold))
            if !request.reason.isEmpty {
                Text(request.reason)
            }
            if let warning = request.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Colors.destructive)
            }
            // Without a reason the command is all there is to judge, so it cannot stay folded.
            if !request.reason.isEmpty { commandToggle }
            if showsCommand || request.reason.isEmpty { command }
            HStack(spacing: metrics.spacing.sm) {
                answer("Run", symbol: "play.fill", approved: true)
                answer("Don't Run", symbol: "xmark", approved: false)
            }
        }
        .padding(metrics.spacing.lg)
        .background(shape.strokeBorder(Theme.Colors.border))
        .accessibilityElement(children: .contain)
    }

    private var commandToggle: some View {
        Button {
            showsCommand.toggle()
        } label: {
            Label(
                showsCommand ? "Hide command" : "Show command",
                systemImage: showsCommand ? "chevron.down" : "chevron.right"
            )
            .font(metrics.typography.rowTrailing)
            .foregroundStyle(Theme.Colors.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var command: some View {
        Text(request.command)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(metrics.spacing.md)
            .background(shape.fill(Theme.Colors.controlSurface))
    }

    private func answer(_ title: LocalizedStringKey, symbol: String, approved: Bool) -> some View {
        Button {
            onAnswer(approved)
        } label: {
            Label(title, systemImage: symbol)
                .font(metrics.typography.rowTrailing)
                .chatChip()
        }
        .buttonStyle(.plain)
    }
}

/// The dissolve and thin bar are tuned to the palette's floating bars; a window scrolls natively.
private struct TranscriptScrollChrome: ViewModifier {
    let surface: ChatSurface

    func body(content: Content) -> some View {
        switch surface {
        case .palette: content.edgeDissolve().thinScrollbar()
        case .window: content
        }
    }
}

/// A fast reply outruns a reader scrolling toward it, so this asks for the tail, not chases it.
private struct ResumeFollowingButton: View {
    @Environment(\.metrics) private var metrics
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: metrics.size.chatJumpToLatest, height: metrics.size.chatJumpToLatest)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Theme.Colors.border))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Jump to Latest")
        .accessibilityLabel("Jump to Latest")
    }
}

/// Equatable, so a flush redraws only the changed reply; closures compare by presence alone.
private struct ChatMessageView: View, @MainActor Equatable {

    @Environment(\.metrics) private var metrics
    let message: ChatMessage
    let surface: ChatSurface
    let status: String?
    let onRegenerate: (() -> Void)?
    let onChoose: ((String) -> Void)?
    @Environment(\.chatTextHighlight) private var highlight

    @State private var hovered = false

    /// The fence is the choices' carrier, never prose: it is left out of the text and the copy.
    private var parts: (text: String, choices: [String]) {
        message.role == .assistant ? ChatChoices.split(message.text) : (message.text, [])
    }

    /// Read only once the reply is done: a link half-streamed is not a source yet.
    private var references: [ChatReference] {
        guard message.role == .assistant, message.state != .streaming else { return [] }
        return ChatReferences.extract(from: parts.text)
    }

    /// The palette aligns a reply with its header's chevron; the window, with the composer's edge.
    private var replyInset: CGFloat { surface == .palette ? metrics.spacing.sm : 0 }

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: metrics.spacing.xxl) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: metrics.spacing.xxs) {
                content
                if message.state != .streaming { footer }
            }
            .contentShape(Rectangle())
            .onHover { isHovered in
                if isHovered {
                    withAnimation(.easeOut(duration: Theme.Duration.chatFooter)) {
                        hovered = true
                    }
                } else {
                    hovered = false
                }
            }
            if message.role == .assistant { Spacer(minLength: surface == .palette ? metrics.spacing.xxl : 0) }
        }
    }

    /// Laid out at rest and only faded in, so a hover cannot reflow the transcript
    private var footer: some View {
        HStack(spacing: metrics.spacing.sm) {
            if message.role == .user { timestamp }
            ChatCopyButton(text: parts.text)
            if let onRegenerate { RegenerateButton(action: onRegenerate) }
            if message.role == .assistant { timestamp }
        }
        .opacity(hovered ? 1 : 0)
        // A reply's footer hugs the same edge as its text.
        .padding(.horizontal, message.role == .user ? metrics.spacing.md : replyInset)
    }

    private var timestamp: some View {
        Text(message.sentAt.formatted(date: .omitted, time: .shortened))
            .font(metrics.typography.keyCap)
            .foregroundStyle(Theme.Colors.textTertiary)
    }

    @ViewBuilder private var content: some View {
        if message.text.isEmpty, message.searches.isEmpty, message.toolUses.isEmpty,
            message.reasoning.isEmpty, message.state == .streaming
        {
            HStack(spacing: metrics.spacing.sm) {
                ProgressView().controlSize(.small)
                if let status { Text(status).foregroundStyle(.secondary) }
            }
            .padding(metrics.spacing.md)
        } else {
            bubbleContent
                .font(metrics.typography.rowTitle)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                // The user bubble is inset because it carries a fill.
                .padding(.horizontal, message.role == .user ? metrics.spacing.xl : replyInset)
                .padding(.vertical, metrics.spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous)
                        .fill(message.role == .user ? Theme.Colors.controlSurface : Color.clear)
                )
        }
    }

    private var bubbleContent: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: metrics.spacing.sm) {
            if !message.images.isEmpty {
                // Wider than the stack's own rhythm: two 96pt tiles at `sm` read as one blob.
                HStack(spacing: metrics.spacing.xl) {
                    ForEach(message.images, id: \.self) { image in
                        ChatImageThumbnail(image: image, edge: metrics.size.chatImageThumb)
                    }
                }
            }
            if !message.documents.isEmpty {
                HStack(spacing: metrics.spacing.md) {
                    ForEach(message.documents, id: \.self) { document in
                        ChatDocumentChip(document: document)
                    }
                }
            }
            if !message.text.isEmpty || !message.searches.isEmpty || !message.toolUses.isEmpty
                || !message.reasoning.isEmpty
            {
                rendered
            }
        }
    }

    /// Only a reply is markdown — what the user typed is shown back exactly as they typed it.
    @ViewBuilder private var rendered: some View {
        if message.role == .assistant {
            let references = references
            let segments = message.segments
            VStack(alignment: .leading, spacing: metrics.spacing.lg) {
                ForEach(Array(segments.enumerated()), id: \.offset) { offset, segment in
                    Group {
                        switch segment {
                        case .text(let text):
                            let blocks = MarkdownBlock.parse(
                                ChatChoices.split(text).text,
                                midStream: message.isArriving(segmentAt: offset, of: segments.count))
                            ChatMarkdownText(
                                blocks: blocks,
                                failedFrom: message.state == .failed && offset == segments.count - 1
                                    ? max(blocks.count - 1, 0) : nil)
                        case .search(let search):
                            ChatSearchRow(search: search)
                        case .tools(let uses):
                            ChatToolRun(uses: uses)
                        case .reasoning(let block):
                            ChatReasoningBlock(
                                block: block,
                                isThinking: message.state == .streaming && block.duration == nil)
                        }
                    }
                    .environment(\.chatFindPath, [offset])
                }
                if let onChoose, !parts.choices.isEmpty {
                    ChatSuggestionChips(choices: parts.choices, onChoose: onChoose)
                }
                if !references.isEmpty { ChatSourcesView(references: references) }
            }
            .environment(\.chatCitations, ChatReferences.numbers(for: references))
        } else {
            Text(highlight?.attributed(message.text, leaf: [0]) ?? AttributedString(message.text))
                .findAnchor(highlight, leaf: [0])
        }
    }
}

extension ChatMessageView {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.surface == rhs.surface && lhs.status == rhs.status
            && (lhs.onRegenerate == nil) == (rhs.onRegenerate == nil)
            && (lhs.onChoose == nil) == (rhs.onChoose == nil)
    }
}

private struct ChatSourcesView: View {
    @Environment(\.metrics) private var metrics
    let references: [ChatReference]

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            Text("Sources")
                .font(metrics.typography.rowTrailing.weight(.semibold))
                .foregroundStyle(Theme.Colors.textTertiary)
            ChatFlowLayout(spacing: metrics.spacing.sm) {
                ForEach(Array(references.enumerated()), id: \.element) { index, reference in
                    ChatSourceChip(index: index + 1, reference: reference)
                }
            }
        }
        .padding(.top, metrics.spacing.xs)
    }
}

private struct ChatSourceChip: View {
    @Environment(\.metrics) private var metrics
    let index: Int
    let reference: ChatReference

    var body: some View {
        Button {
            NSWorkspace.shared.open(reference.url)
        } label: {
            HStack(spacing: metrics.spacing.md) {
                Text(verbatim: "\(index)")
                    .font(metrics.typography.keyCap)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(minWidth: metrics.size.chatSourceBadge)
                    .frame(height: metrics.size.chatSourceBadge)
                    .background(Circle().fill(Theme.Colors.controlSurface))
                Text(reference.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: Theme.Size.chatSourceTitle, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                if reference.title != reference.host {
                    Text(reference.host)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
            }
            .font(metrics.typography.rowTrailing)
            .chatChip(leadsWithBadge: true)
        }
        .buttonStyle(.plain)
        .help(reference.url.absoluteString)
        .accessibilityLabel("Source \(index): \(reference.title), \(reference.host)")
    }
}

private struct RegenerateButton: View {
    @Environment(\.metrics) private var metrics
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(metrics.typography.keyCap)
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: metrics.size.chatMessageAction, height: metrics.size.chatMessageAction)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Regenerate Response")
        .accessibilityLabel("Regenerate Response")
    }
}

private struct ChatReasoningBlock: View {
    @Environment(\.metrics) private var metrics
    @Environment(\.chatTextHighlight) private var highlight
    @Environment(\.chatFindPath) private var path
    @Environment(\.chatExpandsReasoning) private var expandsByDefault
    let block: ChatReasoning
    let isThinking: Bool
    /// Nil until the reader clicks, so a flipped setting reaches every fold they left alone.
    @State private var expanded: Bool?

    private var title: String {
        if isThinking { return String(localized: "Thinking…") }
        guard let duration = block.duration else { return String(localized: "Thoughts") }
        let seconds = Duration.seconds(max(1, Int(duration.rounded())))
        return String(
            localized: "Thought for \(seconds.formatted(.units(allowed: [.seconds], width: .narrow)))")
    }

    /// A match inside a folded block would be found and then invisible, so find unfolds it.
    private var isOpen: Bool {
        (expanded ?? expandsByDefault)
            || highlight.map {
                block.text.range(of: $0.query, options: [.caseInsensitive, .diacriticInsensitive])
                    != nil
            } == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
            Button {
                withAnimation(.easeOut(duration: Theme.Duration.chatFooter)) { expanded = !isOpen }
            } label: {
                HStack(spacing: metrics.spacing.xs) {
                    if isThinking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "brain")
                            .symbolRenderingMode(.hierarchical)
                    }
                    Text(title)
                    Image(systemName: "chevron.right")
                        .font(metrics.typography.keyCap)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .font(metrics.typography.rowTrailing)
                .foregroundStyle(Theme.Colors.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Hide reasoning" : "Show reasoning")
            if isOpen {
                let text = block.displayText
                Text(highlight?.attributed(text, leaf: path) ?? AttributedString(text))
                    .findAnchor(highlight, leaf: path)
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, metrics.spacing.md)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(Theme.Colors.border)
                            .frame(width: metrics.size.markdownQuoteBar)
                    }
                    .transition(.opacity)
            }
        }
    }
}

/// A sent document names itself: its bytes went to the model, not into the transcript's prose.
private struct ChatDocumentChip: View {
    @Environment(\.metrics) private var metrics
    let document: AIDocument

    private var isPDF: Bool { document.mimeType == AIAttachmentPolicy.pdfMIMEType }

    var body: some View {
        HStack(spacing: metrics.spacing.xs) {
            Image(systemName: isPDF ? "doc.richtext" : "doc.plaintext")
                .font(metrics.typography.chip)
                .symbolRenderingMode(.hierarchical)
            Text(document.name)
                .font(metrics.typography.chip)
                .lineLimit(1)
        }
        .foregroundStyle(Theme.Colors.textSecondary)
        .padding(.horizontal, metrics.spacing.sm)
        .padding(.vertical, metrics.spacing.xxs)
        .background(Capsule().fill(Theme.Colors.controlSurface))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Attached file \(document.name)")
    }
}

/// Decoded once per image off the render path; a streaming transcript re-renders every flush.
struct ChatImageThumbnail: View {
    @Environment(\.metrics) private var metrics
    let image: AIImage
    let edge: CGFloat
    @State private var decoded: NSImage?

    var body: some View {
        Group {
            if let decoded {
                Image(nsImage: decoded)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.clear
            }
        }
        .frame(width: edge, height: edge)
        .clipShape(RoundedRectangle(cornerRadius: metrics.radius.row, style: .continuous))
        .task(id: image) { decoded = NSImage(data: image.data) }
    }
}

/// Calls with nothing between them: the one running while live, then a count that opens to each.
private struct ChatToolRun: View {
    @Environment(\.metrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let uses: [ChatToolUse]
    @State private var isExpanded = false

    var body: some View {
        if uses.count == 1, let use = uses.first {
            ChatToolRow(use: use)
        } else {
            VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                if let running = uses.runningCall {
                    ChatToolRow(use: running)
                } else {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        HStack(spacing: metrics.spacing.sm) {
                            Image(
                                systemName: uses.failedCount > 0
                                    ? "exclamationmark.triangle" : "wrench.and.screwdriver"
                            )
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(
                                uses.failedCount > 0
                                    ? Theme.Colors.destructive : Theme.Colors.textSecondary)
                            Text(uses.completedLabel)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(metrics.typography.disclosure)
                                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                                .animation(
                                    reduceMotion ? nil : Theme.MenuMotion.chevronAnimation,
                                    value: isExpanded)
                        }
                        .font(metrics.typography.rowTrailing)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(uses.completedLabel)
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                    if isExpanded {
                        VStack(alignment: .leading, spacing: metrics.spacing.sm) {
                            ForEach(uses, id: \.callID) { use in
                                ChatToolRow(use: use)
                            }
                        }
                        .padding(.leading, metrics.spacing.xxl)
                    }
                }
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.Duration.chatFooter), value: uses
            )
            .animation(
                reduceMotion ? nil : .easeOut(duration: Theme.Duration.chatFooter), value: isExpanded)
        }
    }
}

private struct ChatToolRow: View {
    @Environment(\.metrics) private var metrics
    let use: ChatToolUse

    var body: some View {
        HStack(spacing: metrics.spacing.sm) {
            switch use.state {
            case .running:
                ProgressView().controlSize(.small)
            case .completed:
                glyph("wrench.and.screwdriver")
            case .failed:
                glyph("exclamationmark.triangle")
                    .foregroundStyle(Theme.Colors.destructive)
            }
            Text(use.label)
                .font(metrics.typography.rowTrailing)
                .lineLimit(1)
        }
        .foregroundStyle(Theme.Colors.textSecondary)
        .animation(.easeOut(duration: Theme.Duration.chatFooter), value: use.state)
    }

    /// Sized by the row's own font, like the search row beside it, not by a symbol point size.
    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(metrics.typography.rowTrailing)
            .symbolRenderingMode(.hierarchical)
    }
}

private struct ChatSearchRow: View {
    @Environment(\.metrics) private var metrics
    let search: ChatSearch

    var body: some View {
        HStack(spacing: metrics.spacing.sm) {
            if search.isComplete {
                Image(systemName: "globe")
                    .font(metrics.typography.rowTrailing)
                    .symbolRenderingMode(.hierarchical)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(search.isComplete ? "Searched web" : "Searching web")
                .font(metrics.typography.rowTrailing)
            if let query = search.query, !query.isEmpty {
                Text(verbatim: "· \(query)")
                    .font(metrics.typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Theme.Colors.textSecondary)
        .animation(.easeOut(duration: Theme.Duration.chatFooter), value: search.isComplete)
    }
}
