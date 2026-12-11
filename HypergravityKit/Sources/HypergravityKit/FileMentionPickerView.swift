import AppKit
import SwiftUI

nonisolated enum FileMentionPickerKeyAction: Equatable, Sendable {
    case moveDown
    case moveUp
    case confirm
    case dismiss
}

/// キーイベントからファイルメンションピッカーの操作を判定する純粋関数。
/// 矢印キーやテンキー Enter では `.numericPad` / `.function` が自動的に付与されるため、
/// ユーザー修飾キー（Shift / Control / Option / Command）のみを評価する。
nonisolated func fileMentionPickerKeyAction(
    keyCode: UInt16,
    charactersIgnoringModifiers: String?,
    modifierFlags: NSEvent.ModifierFlags
) -> FileMentionPickerKeyAction? {
    let modifiers = modifierFlags.intersection([.shift, .control, .option, .command])
    let keyChar = charactersIgnoringModifiers?.lowercased()
    if modifiers.isEmpty && keyCode == 53 {
        return .dismiss
    }
    if (modifiers.isEmpty && keyCode == 125) || (modifiers == .control && keyChar == "n") {
        return .moveDown
    }
    if (modifiers.isEmpty && keyCode == 126) || (modifiers == .control && keyChar == "p") {
        return .moveUp
    }
    if modifiers.isEmpty && (keyCode == 36 || keyCode == 76 || keyCode == 48) {
        return .confirm
    }
    return nil
}

/// 入力欄の `@` メンション候補を表示するフローティングピッカー。
struct FileMentionPickerView: View {
    let candidates: [FileMentionCandidate]
    let selectedIndex: Int
    let isLoading: Bool
    let onSelect: (FileMentionCandidate) -> Void
    let onHover: (Int) -> Void

    @State private var contentHeight: CGFloat = 0
    private let maxListHeight: CGFloat = 316

    var body: some View {
        let containerShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        Group {
            if candidates.isEmpty {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching files...")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                                FileMentionRowView(
                                    candidate: candidate,
                                    isSelected: index == selectedIndex,
                                    onTap: { onSelect(candidate) },
                                    onHover: { isHovering in
                                        if isHovering {
                                            onHover(index)
                                        }
                                    }
                                )
                                .id(candidate.id)
                            }
                        }
                        .padding(6)
                        .onGeometryChange(for: CGFloat.self) { geo in
                            geo.size.height
                        } action: { newHeight in
                            if abs(contentHeight - newHeight) > 0.5 {
                                contentHeight = newHeight
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: contentHeight > 0 ? min(contentHeight, maxListHeight) : min(CGFloat(candidates.count) * 32 + 12, maxListHeight))
                    .onChange(of: selectedIndex) { _, newIndex in
                        guard candidates.indices.contains(newIndex) else { return }
                        proxy.scrollTo(candidates[newIndex].id)
                    }
                }
            }
        }
        .background(.regularMaterial, in: containerShape)
        .overlay(
            containerShape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 4)
    }
}

private struct FileMentionRowView: View {
    let candidate: FileMentionCandidate
    let isSelected: Bool
    let onTap: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 8) {
                FileMentionTypeIcon(fileName: candidate.fileName)
                    .frame(width: 20, alignment: .center)

                Text(highlightedMentionText(
                    candidate.fileName,
                    matchedIndices: candidate.fileNameMatchedIndices,
                    baseColor: .primary,
                    highlightColor: .accentColor
                ))
                .font(.body)
                .lineLimit(1)
                .layoutPriority(1)

                if !candidate.directoryPath.isEmpty {
                    Text(highlightedMentionText(
                        candidate.directoryPath,
                        matchedIndices: candidate.directoryMatchedIndices,
                        baseColor: .secondary,
                        highlightColor: .accentColor
                    ))
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.primary.opacity(0.09) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }
}

private struct FileMentionTypeIcon: View {
    let fileName: String

    private var fileExtension: String {
        URL(fileURLWithPath: fileName).pathExtension.lowercased()
    }

    var body: some View {
        switch fileExtension {
        case "md", "markdown":
            Text("M↓")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        case "swift":
            Image(systemName: "swift")
                .font(.body)
                .foregroundStyle(.orange)
        case "kt", "kts":
            Image(systemName: "k.square.fill")
                .font(.body)
                .foregroundStyle(.purple)
        default:
            let (symbol, color, weight) = fileIconStyle(for: fileExtension)
            Image(systemName: symbol)
                .font(.callout.weight(weight))
                .foregroundStyle(color)
        }
    }

    private func fileIconStyle(for ext: String) -> (symbol: String, color: Color, weight: Font.Weight) {
        switch ext {
        case "ts", "tsx", "py":
            ("chevron.left.forwardslash.chevron.right", .blue, .medium)
        case "js", "jsx", "mjs", "cjs":
            ("chevron.left.forwardslash.chevron.right", .yellow, .medium)
        case "rs":
            ("chevron.left.forwardslash.chevron.right", .orange, .medium)
        case "go":
            ("chevron.left.forwardslash.chevron.right", .cyan, .medium)
        case "rb":
            ("chevron.left.forwardslash.chevron.right", .red, .medium)
        case "java", "c", "h", "cpp", "cc", "hpp", "m", "mm":
            ("chevron.left.forwardslash.chevron.right", .secondary, .medium)
        case "json", "yaml", "yml", "toml", "plist", "xcstrings", "xml":
            ("curlybraces", .secondary, .regular)
        case "sh", "zsh", "bash":
            ("terminal", .green, .regular)
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "pdf":
            ("photo", .teal, .regular)
        case "html", "htm", "css", "scss":
            ("globe", .orange, .regular)
        default:
            ("doc.text", .secondary, .regular)
        }
    }
}

/// 一致した文字インデックスを強調色にした `AttributedString` を生成する純粋関数。
func highlightedMentionText(
    _ text: String,
    matchedIndices: [Int],
    baseColor: Color,
    highlightColor: Color
) -> AttributedString {
    var attributed = AttributedString(text)
    attributed.foregroundColor = baseColor
    guard !matchedIndices.isEmpty else { return attributed }

    let matchedSet = Set(matchedIndices)
    var charOffset = 0
    var cursor = attributed.startIndex
    while cursor < attributed.endIndex {
        let next = attributed.index(afterCharacter: cursor)
        if matchedSet.contains(charOffset) {
            attributed[cursor..<next].foregroundColor = highlightColor
        }
        cursor = next
        charOffset += 1
    }
    return attributed
}

#Preview("File Mention Picker - Dark") {
    let samplePaths = [
        "ios/UGCMap/Views/Spots/AreaDetailView.swift",
        "ios/UGCMap/Views/Spots/AreaDetailNavigation.swift",
        "ios/UGCMap/Views/Spots/AreaDetailLocationMap.swift",
        "ios/UGCMap/Views/Spots/AreaDetailFootprintBreakdown.swift",
        "ios/Packages/UGCMapCore/Sources/UGCMapCore/Functions/XP/AreaDetailLoadState.swift",
        "android/app/src/main/java/com/smartnews/wander/feature/media/AreaDetailSections.kt",
        "ios/Packages/UGCMapCore/Tests/UGCMapCoreTests/Functions/XP/AreaDetailLoadStateTests.swift",
        "android/spec/features/spot-detail-content/state-compare.md",
        "android/spec/features/spot-detail-event/architecture.md",
        "android/spec/features/spot-detail-content/architecture.md",
    ]
    let candidates = matchFileMentionCandidates(query: "areadetai", paths: samplePaths)
    return VStack(alignment: .leading, spacing: 10) {
        FileMentionPickerView(
            candidates: candidates,
            selectedIndex: 0,
            isLoading: false,
            onSelect: { _ in },
            onHover: { _ in }
        )
        HStack {
            Text("@areadetai")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
    }
    .padding(16)
    .frame(width: 640)
    .preferredColorScheme(.dark)
}
