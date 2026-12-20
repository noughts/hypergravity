import AppKit
import SwiftUI

struct MarkdownPreviewFile: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }
}

nonisolated enum MarkdownPreviewLoadError: Error, Equatable, Sendable {
    case unreadable(String)
    case invalidUTF8
}

/// Markdown ファイル内のリンク URL を、現在表示中のドキュメント URL を基準に解決する。
/// スキーム付き URL（`https://`, `file://`, `conversation://` 等）はそのまま返し、
/// 相対パスやページ内アンカー（`#section`）は `documentURL` 基準のファイル URL へ正規化する。
nonisolated func resolveMarkdownLinkURL(_ url: URL, relativeTo documentURL: URL) -> URL {
    if url.scheme != nil {
        return url
    }
    let raw = url.absoluteString
    guard !raw.isEmpty else { return url }
    return URL(string: raw, relativeTo: documentURL)?.standardizedFileURL ?? url
}

/// ローカルの Markdown ファイルを UTF-8 テキストとして読み込む（副作用: ファイル I/O）。
nonisolated func loadMarkdownFileContent(at url: URL) -> Result<String, MarkdownPreviewLoadError> {
    let data: Data
    do {
        data = try Data(contentsOf: url)
    } catch {
        return .failure(.unreadable(error.localizedDescription))
    }
    guard let text = String(data: data, encoding: .utf8) else {
        return .failure(.invalidUTF8)
    }
    return .success(text)
}

struct MarkdownPreviewSheetView: View {
    private enum DisplayMode: Hashable {
        case preview
        case source
    }

    private struct LoadTarget: Equatable {
        let url: URL
        let token: Int
    }

    private enum LoadState: Equatable {
        case loading
        case loaded(url: URL, text: String)
        case failed(MarkdownPreviewLoadError)
    }

    var previewContent: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSession) private var openSession
    @State private var currentURL: URL
    @State private var history: [URL] = []
    @State private var displayMode: DisplayMode = .preview
    @State private var loadState: LoadState
    @State private var reloadToken = 0
    @State private var didCopy = false
    @State private var pendingLinkURL: URL?

    init(
        url: URL,
        previewContent: String? = nil
    ) {
        self.previewContent = previewContent
        self._currentURL = State(initialValue: url)
        self._loadState = State(initialValue: previewContent.map { .loaded(url: url, text: $0) } ?? .loading)
    }

    private var loadedText: String? {
        if case .loaded(_, let text) = loadState {
            return text
        }
        return nil
    }

    private var loadTarget: LoadTarget {
        LoadTarget(url: currentURL, token: reloadToken)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, idealWidth: 900, maxWidth: .infinity, minHeight: 480, idealHeight: 720, maxHeight: .infinity)
        .presentationSizing(.fitted)
        .task(id: loadTarget) {
            guard previewContent == nil else { return }
            let targetURL = currentURL
            if case .loaded(let loadedURL, _) = loadState, loadedURL == targetURL {
                // 同一ファイルの再読み込み時は既存表示を保ったまま更新する
            } else {
                loadState = .loading
            }
            let result = await Task.detached(priority: .userInitiated) {
                loadMarkdownFileContent(at: targetURL)
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let text):
                loadState = .loaded(url: targetURL, text: text)
            case .failure(let error):
                loadState = .failed(error)
            }
        }
        .task(id: didCopy) {
            guard didCopy else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            didCopy = false
        }
        .environment(\.openURL, OpenURLAction { url in
            let resolved = resolveMarkdownLinkURL(url, relativeTo: currentURL)
            switch timelineLinkAction(for: resolved) {
            case .system:
                return .systemAction
            case .markdownPreview(let nextURL):
                if nextURL != currentURL {
                    history.append(currentURL)
                    currentURL = nextURL
                }
                return .handled
            case .browser(let fileURL):
                openLocalHTMLInBrowser(fileURL)
                return .handled
            case .quickLook(let fileURL):
                QuickLookPreviewController.shared.show(url: fileURL)
                return .handled
            case .session(let sessionId):
                if let openSession {
                    dismiss()
                    openSession(sessionId)
                } else {
                    pendingLinkURL = resolved
                }
                return .handled
            case .confirm(let targetURL):
                pendingLinkURL = targetURL
                return .handled
            }
        })
        .confirmationDialog(
            "Open this link?",
            item: $pendingLinkURL
        ) { url in
            Button("Open") { NSWorkspace.shared.open(url) }
        } message: { url in
            Text(displayLocation(of: url))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if !history.isEmpty {
                Button {
                    if let previous = history.popLast() {
                        currentURL = previous
                    }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .help(LocalizedStringKey("Back"))
                .accessibilityLabel(Text("Back"))
            }

            Image(systemName: "doc.richtext")
                .font(.title3)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(currentURL.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(abbreviateHomePath(currentURL.path(percentEncoded: false)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .help(currentURL.path(percentEncoded: false))

            Spacer(minLength: 12)

            Picker("", selection: $displayMode) {
                Text("Preview").tag(DisplayMode.preview)
                Text("Source").tag(DisplayMode.source)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Button {
                guard let text = loadedText else { return }
                copyToPasteboard(text)
                didCopy = true
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.body)
                    .foregroundStyle(didCopy ? .green : .secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(loadedText == nil)
            .help(LocalizedStringKey(didCopy ? "Copied" : "Copy"))
            .accessibilityLabel(Text(didCopy ? "Copied" : "Copy"))

            Button {
                reloadToken += 1
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(previewContent != nil)
            .help(LocalizedStringKey("Reload"))
            .accessibilityLabel(Text("Reload"))

            Menu {
                Button {
                    NSWorkspace.shared.selectFile(
                        currentURL.path(percentEncoded: false),
                        inFileViewerRootedAtPath: ""
                    )
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }

                Button {
                    NSWorkspace.shared.open(currentURL)
                } label: {
                    Label("Open in Default App", systemImage: "arrow.up.forward.app")
                }

                Divider()

                Button {
                    copyToPasteboard(currentURL.path(percentEncoded: false))
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(LocalizedStringKey("More Actions"))
            .accessibilityLabel(Text("More Actions"))

            Button("Done") {
                dismiss()
            }
            .font(.body)
            .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch loadState {
        case .loading:
            ProgressView("Loading...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(_, let text):
            switch displayMode {
            case .preview:
                ScrollView {
                    MarkdownSegmentsView(segments: MarkdownRenderCache.shared.segments(for: text))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(24)
                }
            case .source:
                ScrollView {
                    Text(cachedHighlightedCodeBlock(text, language: .markdown))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(24)
                }
            }
        case .failed(let error):
            ContentUnavailableView {
                Label("Could Not Load Markdown File", systemImage: "exclamationmark.triangle")
            } description: {
                switch error {
                case .unreadable(let message):
                    Text(message)
                case .invalidUTF8:
                    Text("The file is not valid UTF-8 text.")
                }
            } actions: {
                Button("Retry") {
                    reloadToken += 1
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#if DEBUG
#Preview("Markdown Preview Sheet") {
    let sampleMarkdown = """
    # スタンプラリー・ツアー機能 汎用設計書

    ## 1. 背景と目的

    現在の **スタンプラリー機能** と **ツアー機能 (Beta)** を汎用化し、データ駆動で横展開できる設計にします。

    | 領域 | 現状の課題 | 目指す姿 |
    | --- | --- | --- |
    | **スタンプラリー定義** | `stampRallyCatalog.ts` にハードコード | DB 管理 + 管理画面で追加・編集 |
    | **複数ラリー同時開催** | `.first` のみ表示 | 複数コラボが自然に共存 |

    > この設計書はアプリ内の Markdown プレビューシートでフォーマット表示されます。

    ### 2. データモデル例

    ```swift
    struct StampRally: Identifiable, Sendable {
        let id: String
        let title: String
        let themePreset: String
    }
    ```

    - 項目 1: **データモデルと連携** — `stamp_rally_tours` で疎結合に紐づけ
    - 項目 2: **ブランドカスタマイズ** — `themePreset` と `accentColor` で横展開
    """

    MarkdownPreviewSheetView(
        url: URL(filePath: "/Users/koichi.yamamoto/workspace/docs/stamp_rally_and_tour_design.md"),
        previewContent: sampleMarkdown
    )
    .font(.title2)
    .frame(width: 820, height: 680)
}
#endif
