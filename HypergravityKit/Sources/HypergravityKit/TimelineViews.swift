import SwiftUI

struct TimelineItemView: View {
    let item: TimelineItem

    var body: some View {
        switch item {
        case .userMessage(_, let text, let images, let timestamp):
            UserMessageBubble(text: text, images: images, timestamp: timestamp)
        case .agentMessage(_, let text, let timestamp):
            AgentMessageView(text: text, timestamp: timestamp)
        case .agentThought(_, let text, let timestamp):
            ThoughtDisclosureView(text: text, timestamp: timestamp)
        case .toolCall(let state, let timestamp):
            ToolCallCardView(toolCall: state, timestamp: timestamp)
        case .plan(_, let entries, let timestamp):
            PlanCardView(entries: entries, timestamp: timestamp)
        case .error(_, let text, let timestamp):
            ErrorBannerView(text: text, timestamp: timestamp)
        }
    }
}

private struct TimelineTimestampText: View {
    let timestamp: Date?

    var body: some View {
        if let timestamp {
            Text(formatTimelineTimestamp(timestamp))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
    }
}

private struct UserMessageBubble: View {
    let text: String
    let images: [ACPImageContent]
    let timestamp: Date?

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            Spacer(minLength: 60)
            TimelineTimestampText(timestamp: timestamp)
            VStack(alignment: .leading, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(images) { image in
                            if let nsImage = NSImage(data: image.data) {
                                Image(nsImage: nsImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 220, maxHeight: 160)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                    )
                                    .help(image.filename ?? String(localized: "Image"))
                            }
                        }
                    }
                }

                if !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
            )
        }
    }
}

private struct AgentMessageView: View {
    let text: String
    let timestamp: Date?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(splitMarkdownBlocks(text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let level, let headingText):
                        inlineMarkdownText(headingText)
                            .font(headingFont(for: level))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, level <= 2 ? 4 : 2)
                    case .thematicBreak:
                        Divider()
                            .padding(.vertical, 4)
                    case .prose(let prose):
                        inlineMarkdownText(prose)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .code(let language, let code):
                        VStack(alignment: .leading, spacing: 0) {
                            if !language.isEmpty {
                                Text(language)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.05))
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(code)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(10)
                            }
                        }
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                    }
                }
            }
            Spacer(minLength: 16)
            TimelineTimestampText(timestamp: timestamp)
                .padding(.top, 2)
        }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(source)
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .title.bold()
        case 2: return .title2.bold()
        case 3: return .title3.weight(.semibold)
        default: return .body.bold()
        }
    }
}

private struct ThoughtDisclosureView: View {
    let text: String
    let timestamp: Date?
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(text)
                .font(.body)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                Label(thoughtHeadline(text) ?? String(localized: "Thinking"), systemImage: "brain")
                    .font(.callout.weight(.regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                TimelineTimestampText(timestamp: timestamp)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct ToolCallGroupView: View {
    let toolCalls: [ToolCallState]
    @Environment(\.locale) private var locale
    @State private var isExpanded = false

    private var segments: [ToolCallSummarySegment] {
        summarizeToolCallGroup(toolCalls, locale: locale)
    }

    private var hasActiveTool: Bool {
        toolCalls.contains { $0.status == .inProgress || $0.status == .pending }
    }

    private var hasFailedTool: Bool {
        toolCalls.contains { $0.status == .failed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    if hasActiveTool {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 12, height: 12)
                    } else if hasFailedTool {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 0) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            if index > 0 {
                                Text(", ")
                                    .foregroundStyle(.secondary)
                            }
                            if segment.category == .other {
                                Image(systemName: "wrench.and.screwdriver")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 4)
                            }
                            Text(segment.text)
                                .foregroundStyle(segment.isActive ? Color.primary.opacity(0.85) : Color.secondary)
                        }
                    }
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.tail)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(toolCalls) { toolCall in
                        ToolCallCardView(toolCall: toolCall, timestamp: nil)
                    }
                }
                .padding(.leading, 8)
            }
        }
    }
}

private struct ToolCallCardView: View {
    let toolCall: ToolCallState
    let timestamp: Date?
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(toolCall.name.isEmpty ? String(localized: "Tool") : toolCall.name)
                                .font(.callout.monospaced().weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(toolCall.status.label)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(statusColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(statusColor)
                        }
                        Text(toolCall.displayTitle)
                            .font(.body.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    TimelineTimestampText(timestamp: timestamp)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                if let inputText = toolCall.inputText, !inputText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Input")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(inputText)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                if let outputText = toolCall.outputText, !outputText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Output")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView([.horizontal, .vertical], showsIndicators: true) {
                            Text(outputText)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch toolCall.status {
        case .inProgress:
            ProgressView()
                .controlSize(.small)
                .frame(width: 14, height: 14)
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.orange)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .other:
            Image(systemName: "wrench")
                .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch toolCall.status {
        case .pending: return .orange
        case .inProgress: return .blue
        case .completed: return .green
        case .failed: return .red
        case .other: return .secondary
        }
    }
}

private struct PlanCardView: View {
    let entries: [PlanEntry]
    let timestamp: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("Plan", systemImage: "list.bullet.clipboard")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                TimelineTimestampText(timestamp: timestamp)
            }
            ForEach(entries) { entry in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: planIcon(for: entry.status))
                        .foregroundStyle(planColor(for: entry.status))
                        .font(.callout)
                        .padding(.top, 2)
                    Text(entry.content)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    private func planIcon(for status: String) -> String {
        switch status {
        case "completed": return "checkmark.circle.fill"
        case "in_progress": return "arrow.trianglehead.2.clockwise.rotate.90"
        default: return "circle"
        }
    }

    private func planColor(for status: String) -> Color {
        switch status {
        case "completed": return .green
        case "in_progress": return .blue
        default: return .secondary
        }
    }
}

private struct ErrorBannerView: View {
    let text: String
    let timestamp: Date?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            TimelineTimestampText(timestamp: timestamp)
                .padding(.top, 2)
        }
        .padding(10)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.red.opacity(0.25), lineWidth: 1)
        )
    }
}

struct PermissionRequestCardView: View {
    let request: ACPPermissionRequest
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("Permission Required: \(request.toolName)")
                    .font(.title3.weight(.semibold))
                Spacer()
            }

            if !request.argsText.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(request.argsText)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            HStack(spacing: 8) {
                Spacer()
                ForEach(request.options) { option in
                    if option.isAllow {
                        Button(option.name) {
                            onSelect(option.optionId)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button(option.name) {
                            onSelect(option.optionId)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }
}

// MARK: - Lightweight Markdown Block Splitter

nonisolated enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case thematicBreak
    case prose(String)
    case code(language: String, content: String)
}

nonisolated func splitMarkdownBlocks(_ markdown: String) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var proseLines: [String] = []
    var codeLines: [String] = []
    var inCodeBlock = false
    var codeLanguage = ""

    func flushProse() {
        let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !joined.isEmpty {
            blocks.append(.prose(joined))
        }
        proseLines.removeAll()
    }

    for line in markdown.components(separatedBy: "\n") {
        if line.hasPrefix("```") {
            if inCodeBlock {
                blocks.append(.code(language: codeLanguage, content: codeLines.joined(separator: "\n")))
                codeLines.removeAll()
                codeLanguage = ""
                inCodeBlock = false
            } else {
                flushProse()
                codeLanguage = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                inCodeBlock = true
            }
        } else if inCodeBlock {
            codeLines.append(line)
        } else if let heading = parseMarkdownHeading(line) {
            flushProse()
            blocks.append(.heading(level: heading.level, text: heading.text))
        } else if isThematicBreak(line) {
            flushProse()
            blocks.append(.thematicBreak)
        } else {
            proseLines.append(line)
        }
    }

    if inCodeBlock {
        blocks.append(.code(language: codeLanguage, content: codeLines.joined(separator: "\n")))
    } else {
        flushProse()
    }

    return blocks
}

private nonisolated func parseMarkdownHeading(_ line: String) -> (level: Int, text: String)? {
    let hashes = line.prefix(while: { $0 == "#" })
    let level = hashes.count
    guard (1...6).contains(level) else { return nil }
    let rest = line.dropFirst(level)
    guard rest.first == " " else { return nil }
    let text = rest.dropFirst().trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    return (level, text)
}

private nonisolated func isThematicBreak(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 3 else { return false }
    return trimmed.allSatisfy({ $0 == "-" })
        || trimmed.allSatisfy({ $0 == "*" })
        || trimmed.allSatisfy({ $0 == "_" })
}
