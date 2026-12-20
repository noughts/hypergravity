import AppKit
import Foundation
import QuickLookUI
import UniformTypeIdentifiers

// MARK: - Pure Normalization

nonisolated func directImageMIMEType(for type: UTType) -> String? {
    if type.conforms(to: .png) { return "image/png" }
    if type.conforms(to: .jpeg) { return "image/jpeg" }
    if type.conforms(to: .gif) { return "image/gif" }
    if type.conforms(to: .webP) { return "image/webp" }
    return nil
}

nonisolated func normalizeImagePayload(
    _ data: Data,
    contentType: UTType?,
    uri: String? = nil,
    filename: String? = nil,
    id: String = UUID().uuidString
) -> ACPImageContent? {
    guard !data.isEmpty else { return nil }

    if let contentType, let mimeType = directImageMIMEType(for: contentType) {
        guard NSImage(data: data) != nil else { return nil }
        return ACPImageContent(
            id: id,
            data: data,
            mimeType: mimeType,
            uri: uri,
            filename: filename
        )
    }

    guard let pngData = convertImageDataToPNG(data) else {
        return nil
    }
    return ACPImageContent(
        id: id,
        data: pngData,
        mimeType: "image/png",
        uri: uri,
        filename: filename
    )
}

/// マークアップ適用後の PNG データで既存の添付画像を差し替える `ACPImageContent` を生成する。
/// 元のローカルファイル (`uri`) への参照は切り離し、編集済みデータとして扱う。
nonisolated func annotatedImageContent(
    replacing original: ACPImageContent,
    withPNGData pngData: Data
) -> ACPImageContent {
    let updatedFilename: String? = original.filename.map { name in
        let url = URL(filePath: name)
        let ext = url.pathExtension
        if ext.isEmpty {
            return "\(name).png"
        }
        if ext.caseInsensitiveCompare("png") == .orderedSame {
            return name
        }
        return url.deletingPathExtension().appendingPathExtension("png").lastPathComponent
    }
    return ACPImageContent(
        id: original.id,
        data: pngData,
        mimeType: "image/png",
        uri: nil,
        filename: updatedFilename
    )
}

private nonisolated func convertImageDataToPNG(_ data: Data) -> Data? {
    if let bitmap = NSBitmapImageRep(data: data),
       let png = bitmap.representation(using: .png, properties: [:]) {
        return png
    }
    if let image = NSImage(data: data),
       let tiff = image.tiffRepresentation,
       let bitmap = NSBitmapImageRep(data: tiff),
       let png = bitmap.representation(using: .png, properties: [:]) {
        return png
    }
    return nil
}

// MARK: - Quick Look Preview Resolution

nonisolated func quickLookPreviewFileName(for image: ACPImageContent) -> String {
    let rawName = image.filename?
        .split(whereSeparator: { $0 == "/" || $0 == "\\" })
        .last
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }

    if let rawName, !rawName.isEmpty, rawName != ".", rawName != ".." {
        if !URL(filePath: rawName).pathExtension.isEmpty {
            return rawName
        }
        let ext = UTType(mimeType: image.mimeType)?.preferredFilenameExtension ?? "png"
        return "\(rawName).\(ext)"
    }
    let ext = UTType(mimeType: image.mimeType)?.preferredFilenameExtension ?? "png"
    return "image.\(ext)"
}

nonisolated func quickLookPreviewDirectoryName(for image: ACPImageContent) -> String {
    let sanitized = String(image.id.map { character in
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
            ? character
            : "_"
    })
    let trimmed = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    return trimmed.isEmpty ? "image" : sanitized
}

/// 副作用: 画像を Quick Look で開くためのローカルファイル URL を解決する。
/// 読み取り可能な元ファイルが存在すればそれを返し、インライン画像の場合は一時ディレクトリへ書き出す。
nonisolated func quickLookPreviewURL(
    for image: ACPImageContent,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
) -> URL? {
    if let uri = image.uri,
       let url = URL(string: uri),
       let fileURL = normalizedLocalFileURL(for: url),
       isReadableLocalFile(fileURL) {
        return fileURL
    }

    guard !image.data.isEmpty else { return nil }

    let directory = temporaryDirectory
        .appending(path: "HypergravityQuickLook", directoryHint: .isDirectory)
        .appending(path: quickLookPreviewDirectoryName(for: image), directoryHint: .isDirectory)
    let fileURL = directory.appending(path: quickLookPreviewFileName(for: image))

    if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
       values.isRegularFile == true,
       values.fileSize == image.data.count,
       FileManager.default.isReadableFile(atPath: fileURL.path) {
        return fileURL
    }

    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try image.data.write(to: fileURL, options: .atomic)
        return fileURL
    } catch {
        return nil
    }
}

private nonisolated func resolveQuickLookPreviewURLs<Item: Identifiable>(
    for items: [Item],
    selecting selectedId: String,
    resolve: (Item) -> URL?
) -> (urls: [URL], selectedURL: URL?) where Item.ID == String {
    var urls: [URL] = []
    var selectedURL: URL?
    for item in items {
        guard !Task.isCancelled else { return ([], nil) }
        guard let url = resolve(item) else {
            continue
        }
        urls.append(url)
        if item.id == selectedId {
            selectedURL = url
        }
    }
    return (urls, selectedURL)
}

/// 副作用: 複数の画像に対する Quick Look プレビュー用 URL と、選択対象に対応する URL を解決する。
nonisolated func quickLookPreviewURLs(
    for images: [ACPImageContent],
    selecting selectedId: String,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
) -> (urls: [URL], selectedURL: URL?) {
    resolveQuickLookPreviewURLs(for: images, selecting: selectedId) {
        quickLookPreviewURL(for: $0, temporaryDirectory: temporaryDirectory)
    }
}

/// 副作用: サムネイルを Quick Look で開くためのローカルファイル URL を解決する。
/// インライン画像の場合は読み取り可能な元ファイルがあればそれを返し、なければ一時ディレクトリへ書き出す。
/// ファイル参照のみの場合は読み取り可能なローカルファイルだけを有効とする。
nonisolated func quickLookPreviewURL(
    for thumbnail: ToolCallThumbnail,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
) -> URL? {
    switch thumbnail {
    case .inline(let image):
        return quickLookPreviewURL(for: image, temporaryDirectory: temporaryDirectory)
    case .file(let url):
        guard let fileURL = normalizedLocalFileURL(for: url),
              isReadableLocalFile(fileURL) else {
            return nil
        }
        return fileURL
    }
}

/// 副作用: 複数のサムネイルに対する Quick Look プレビュー用 URL と、選択対象に対応する URL を解決する。
nonisolated func quickLookPreviewURLs(
    for thumbnails: [ToolCallThumbnail],
    selecting selectedId: String,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory
) -> (urls: [URL], selectedURL: URL?) {
    resolveQuickLookPreviewURLs(for: thumbnails, selecting: selectedId) {
        quickLookPreviewURL(for: $0, temporaryDirectory: temporaryDirectory)
    }
}

nonisolated func resolveQuickLookSelection(url: URL, in items: [URL]) -> (urls: [URL], selectedIndex: Int) {
    if let index = items.firstIndex(of: url) {
        return (items, index)
    }
    return ([url], 0)
}

@MainActor
final class QuickLookPreviewController: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookPreviewController()

    private var previewURLs: [URL] = []
    private var previewTask: Task<Void, Never>?

    /// 副作用: 進行中の画像解決タスクをキャンセルし、共有の `QLPreviewPanel` を前面に表示する。
    /// SwiftUI の `.quickLookPreview` は、複数ビュー間での競合や背面化・同一 URL 再クリック時に
    /// パネルを前面化しないため、単一のコントローラで `dataSource` と表示順序を一元管理する。
    func show(url: URL, in items: [URL] = []) {
        previewTask?.cancel()
        previewTask = nil
        present(url: url, in: items)
    }

    /// 副作用: 画像配列のローカル URL をバックグラウンドで解決し、共有の `QLPreviewPanel` を前面に表示する。
    func show(images: [ACPImageContent], selecting selectedId: String) {
        presentResolved(
            resolve: {
                let resolved = quickLookPreviewURLs(for: images, selecting: selectedId)
                return (resolved.urls, resolved.selectedURL, nil)
            },
            onMissing: nil
        )
    }

    /// 副作用: サムネイル配列のローカル URL をバックグラウンドで解決し、共有の `QLPreviewPanel` を前面に表示する。
    /// 選択対象が読み取り不可でインラインデータもない場合は兄弟の I/O や壊れたパス表示を避けて `onMissing` を呼ぶ。
    func show(
        thumbnails: [ToolCallThumbnail],
        selecting selectedId: String,
        onMissing: ((URL?) -> Void)? = nil
    ) {
        presentResolved(
            resolve: {
                guard let selectedIndex = thumbnails.firstIndex(where: { $0.id == selectedId }) else {
                    return ([], nil, nil)
                }
                let selected = thumbnails[selectedIndex]
                guard let selectedURL = quickLookPreviewURL(for: selected) else {
                    return ([], nil, selected.fileURL)
                }
                guard !Task.isCancelled else { return ([], nil, nil) }
                var urls: [URL] = []
                for (index, thumbnail) in thumbnails.enumerated() {
                    guard !Task.isCancelled else { return ([], nil, nil) }
                    if index == selectedIndex {
                        urls.append(selectedURL)
                    } else if let url = quickLookPreviewURL(for: thumbnail) {
                        urls.append(url)
                    }
                }
                return (urls, selectedURL, nil)
            },
            onMissing: onMissing
        )
    }

    private func presentResolved(
        resolve: @escaping @Sendable () -> (urls: [URL], selectedURL: URL?, missingURL: URL?),
        onMissing: ((URL?) -> Void)?
    ) {
        previewTask?.cancel()
        previewTask = Task {
            let worker = Task.detached(priority: .userInitiated, operation: resolve)
            let resolved = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            previewTask = nil
            guard let selectedURL = resolved.selectedURL else {
                onMissing?(resolved.missingURL)
                return
            }
            present(url: selectedURL, in: resolved.urls)
        }
    }

    private func present(url: URL, in items: [URL]) {
        guard let panel = QLPreviewPanel.shared() else { return }
        let selection = resolveQuickLookSelection(url: url, in: items)
        let needsReload = previewURLs != selection.urls
            || panel.dataSource !== self
            || !panel.isVisible
        previewURLs = selection.urls
        panel.dataSource = self
        if needsReload {
            panel.reloadData()
        }
        if panel.currentPreviewItemIndex != selection.selectedIndex {
            panel.currentPreviewItemIndex = selection.selectedIndex
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewURLs[index] as NSURL
    }
}

// MARK: - I/O Boundaries (File, Pasteboard, Drag & Drop)

nonisolated func loadImageAttachment(fromFileURL url: URL) -> ACPImageContent? {
    guard url.isFileURL else { return nil }
    let resourceValues = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
    if resourceValues?.isDirectory == true { return nil }

    let contentType = resourceValues?.contentType ?? UTType(filenameExtension: url.pathExtension)
    if let contentType, !contentType.conforms(to: .image) {
        return nil
    }

    guard let data = try? Data(contentsOf: url) else { return nil }
    return normalizeImagePayload(
        data,
        contentType: contentType,
        uri: url.absoluteString,
        filename: url.lastPathComponent
    )
}

private let directPasteboardImageTypes: [(type: NSPasteboard.PasteboardType, utType: UTType, filename: String)] = [
    (.png, .png, "Pasted Image.png"),
    (NSPasteboard.PasteboardType(UTType.jpeg.identifier), .jpeg, "Pasted Image.jpg"),
    (NSPasteboard.PasteboardType(UTType.gif.identifier), .gif, "Pasted Image.gif"),
    (NSPasteboard.PasteboardType(UTType.webP.identifier), .webP, "Pasted Image.webp")
]

func pasteboardMayContainImage(_ pasteboard: NSPasteboard) -> Bool {
    let availableTypes = Set(pasteboard.types ?? [])
    if directPasteboardImageTypes.contains(where: { availableTypes.contains($0.type) }) {
        return true
    }
    if availableTypes.contains(.tiff), !availableTypes.contains(.rtf) {
        return true
    }
    guard availableTypes.contains(.fileURL) else {
        return false
    }
    return pasteboard.canReadObject(
        forClasses: [NSURL.self],
        options: [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
    )
}

func extractImagesFromPasteboard(_ pasteboard: NSPasteboard) -> [ACPImageContent] {
    if let urls = pasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], !urls.isEmpty {
        let fileImages = urls.compactMap { loadImageAttachment(fromFileURL: $0) }
        if !fileImages.isEmpty {
            return fileImages
        }
    }

    for entry in directPasteboardImageTypes {
        if let data = pasteboard.data(forType: entry.type),
           let image = normalizeImagePayload(data, contentType: entry.utType, filename: entry.filename) {
            return [image]
        }
    }

    let availableTypes = Set(pasteboard.types ?? [])
    if availableTypes.contains(.tiff), !availableTypes.contains(.rtf),
       let data = pasteboard.data(forType: .tiff),
       let image = normalizeImagePayload(data, contentType: .tiff, filename: "Pasted Image.png") {
        return [image]
    }

    return []
}

func loadImagesFromItemProviders(_ providers: [NSItemProvider]) async -> [ACPImageContent] {
    var images: [ACPImageContent] = []
    for provider in providers {
        if let image = await loadImageFromItemProvider(provider) {
            images.append(image)
        }
    }
    return images
}

private func loadImageFromItemProvider(_ provider: NSItemProvider) async -> ACPImageContent? {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
       let url = await loadFileURL(from: provider),
       let fileImage = loadImageAttachment(fromFileURL: url) {
        return fileImage
    }

    let candidateTypes: [UTType] = [.png, .jpeg, .gif, .webP, .tiff, .image]
    for type in candidateTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
        if let data = await loadDataRepresentation(from: provider, type: type) {
            let suggestedName = provider.suggestedName
            if let image = normalizeImagePayload(data, contentType: type, filename: suggestedName) {
                return image
            }
        }
    }

    return nil
}

private func loadFileURL(from provider: NSItemProvider) async -> URL? {
    await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            continuation.resume(returning: url)
        }
    }
}

private func loadDataRepresentation(from provider: NSItemProvider, type: UTType) async -> Data? {
    await withCheckedContinuation { continuation in
        provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            continuation.resume(returning: data)
        }
    }
}
