import AppKit
import Foundation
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
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            if let url = item as? URL {
                continuation.resume(returning: url)
            } else if let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) {
                continuation.resume(returning: url)
            } else {
                continuation.resume(returning: nil)
            }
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
