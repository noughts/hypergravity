import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PaperKit
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Pure Helpers

/// 元画像のピクセルサイズから、PaperKit の編集キャンバスに適した論理サイズを計算する。
/// Retina スクリーンショットのような高解像度画像でも、ペン幅が極端に細くならないよう
/// 長辺が `maxDimension` を超える場合はアスペクト比を保って縮小する。
nonisolated func markupCanvasSize(
    forPixelSize pixelSize: CGSize,
    maxDimension: CGFloat = 1200
) -> CGSize {
    guard pixelSize.width > 0, pixelSize.height > 0, maxDimension > 0 else {
        return CGSize(width: 800, height: 600)
    }
    let longestSide = max(pixelSize.width, pixelSize.height)
    guard longestSide > maxDimension else {
        return pixelSize
    }
    let scale = maxDimension / longestSide
    return CGSize(
        width: max(1, (pixelSize.width * scale).rounded()),
        height: max(1, (pixelSize.height * scale).rounded())
    )
}

/// 画像データから EXIF の向きを反映した正立 `CGImage` をデコードする。
nonisolated func decodeOrientedCGImage(from data: Data) -> CGImage? {
    if let source = CGImageSourceCreateWithData(data as CFData, nil),
       let image = CGImageSourceCreateThumbnailAtIndex(
           source,
           0,
           [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceShouldCacheImmediately: true
           ] as CFDictionary
       ) {
        return image
    }
    guard let nsImage = NSImage(data: data) else { return nil }
    var rect = CGRect(origin: .zero, size: nsImage.size)
    return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
}

/// デコード済み元画像と `PaperMarkup` をフル解像度で合成し、PNG データとして書き出す。
nonisolated func renderAnnotatedImagePNG(
    baseImage: CGImage,
    markup: PaperMarkup
) async -> Data? {
    let pixelWidth = baseImage.width
    let pixelHeight = baseImage.height
    guard pixelWidth > 0, pixelHeight > 0 else { return nil }

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
        data: nil,
        width: pixelWidth,
        height: pixelHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    let pixelRect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
    context.interpolationQuality = .high
    context.draw(baseImage, in: pixelRect)

    let markupBounds = markup.bounds
    if markupBounds.width > 0, markupBounds.height > 0 {
        let scaleX = CGFloat(pixelWidth) / markupBounds.width
        let scaleY = CGFloat(pixelHeight) / markupBounds.height
        context.saveGState()
        // PaperMarkup は左上原点（flipped）座標系で描画されるため、上下反転とスケール変換を適用する。
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scaleX, y: -scaleY)
        await markup.draw(in: context, frame: markupBounds)
        context.restoreGState()
    }

    guard let compositedImage = context.makeImage() else { return nil }
    let outputData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        outputData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        return nil
    }
    CGImageDestinationAddImage(destination, compositedImage, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return outputData as Data
}

/// 元画像データと `PaperMarkup` をフル解像度で合成し、PNG データとして書き出す。
nonisolated func renderAnnotatedImagePNG(
    baseImageData: Data,
    markup: PaperMarkup
) async -> Data? {
    guard let baseCGImage = decodeOrientedCGImage(from: baseImageData) else {
        return nil
    }
    return await renderAnnotatedImagePNG(baseImage: baseCGImage, markup: markup)
}

/// 画像マークアップ用の固定ペン（蛍光紫）。
private nonisolated func imageMarkupPenTool() -> PKInkingTool {
    let neonPurple = NSColor(srgbRed: 0.85, green: 0.0, blue: 1.0, alpha: 1.0)
    return PKInkingTool(.pen, color: neonPurple, width: 5)
}

// MARK: - SwiftUI Sheet

struct ImageMarkupSheetView: View {
    let image: ACPImageContent
    let onSave: (ACPImageContent) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editorBridge = ImageMarkupEditorBridge()
    @State private var isSaving = false

    private var title: String {
        image.filename ?? String(localized: "Markup Image")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button("Clear") {
                    editorBridge.clearMarkup()
                }
                .disabled(isSaving)

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)

                Button("Done") {
                    saveMarkup()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ImageMarkupEditorRepresentable(
                imageData: image.data,
                bridge: editorBridge
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, idealWidth: 940, minHeight: 560, idealHeight: 700)
    }

    private func saveMarkup() {
        guard !isSaving else { return }
        guard let currentMarkup = editorBridge.currentMarkup() else {
            dismiss()
            return
        }
        isSaving = true
        let original = image
        let decodedBaseImage = editorBridge.baseCGImage()
        Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                if let decodedBaseImage {
                    return await renderAnnotatedImagePNG(
                        baseImage: decodedBaseImage,
                        markup: currentMarkup
                    )
                }
                return await renderAnnotatedImagePNG(
                    baseImageData: original.data,
                    markup: currentMarkup
                )
            }.value
            isSaving = false
            if let rendered {
                onSave(annotatedImageContent(replacing: original, withPNGData: rendered))
            }
            dismiss()
        }
    }
}

// MARK: - PaperKit AppKit Bridge

@MainActor
private final class ImageMarkupEditorBridge {
    weak var controller: ImageMarkupEditorViewController?

    func currentMarkup() -> PaperMarkup? {
        controller?.paperViewController.markup
    }

    func baseCGImage() -> CGImage? {
        controller?.baseCGImage
    }

    func clearMarkup() {
        controller?.clearMarkup()
    }
}

private struct ImageMarkupEditorRepresentable: NSViewControllerRepresentable {
    let imageData: Data
    let bridge: ImageMarkupEditorBridge

    func makeNSViewController(context: Context) -> ImageMarkupEditorViewController {
        let controller = ImageMarkupEditorViewController(imageData: imageData)
        bridge.controller = controller
        return controller
    }

    func updateNSViewController(_ nsViewController: ImageMarkupEditorViewController, context: Context) {}
}

@MainActor
final class ImageMarkupEditorViewController: NSViewController {
    let paperViewController: PaperMarkupViewController
    let baseCGImage: CGImage?
    private let canvasBounds: CGRect
    private var didApplyInitialFit = false

    init(imageData: Data) {
        let orientedCGImage = decodeOrientedCGImage(from: imageData)
        let pixelSize = orientedCGImage.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        let canvasSize = markupCanvasSize(forPixelSize: pixelSize)
        let bounds = CGRect(origin: .zero, size: canvasSize)
        self.baseCGImage = orientedCGImage
        self.canvasBounds = bounds

        var featureSet = FeatureSet.empty
        featureSet.insert(.drawing)
        featureSet.inks = [.pen]

        let markup = PaperMarkup(bounds: bounds)
        let paperVC = PaperMarkupViewController(
            markup: markup,
            supportedFeatureSet: featureSet
        )
        paperVC.isEditable = true
        paperVC.zoomRange = 0.25...4.0

        if let orientedCGImage {
            let backgroundImageView = NSImageView(frame: bounds)
            backgroundImageView.image = NSImage(cgImage: orientedCGImage, size: canvasSize)
            backgroundImageView.imageScaling = .scaleAxesIndependently
            backgroundImageView.imageAlignment = .alignCenter
            paperVC.contentView = backgroundImageView
        }

        self.paperViewController = paperVC
        super.init(nibName: nil, bundle: nil)
        applyDrawingToolAndMode()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func clearMarkup() {
        paperViewController.markup = PaperMarkup(bounds: canvasBounds)
        applyDrawingToolAndMode()
    }

    override func loadView() {
        let container = NSView()
        container.wantsLayer = true

        addChild(paperViewController)

        let canvasView = paperViewController.view
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(canvasView)

        NSLayoutConstraint.activate([
            canvasView.topAnchor.constraint(equalTo: container.topAnchor),
            canvasView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvasView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        self.view = container
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyDrawingToolAndMode()
        view.window?.makeFirstResponder(paperViewController)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didApplyInitialFit, paperViewController.view.bounds.width > 0, paperViewController.view.bounds.height > 0 else {
            return
        }
        didApplyInitialFit = true
        paperViewController.setContentVisibleFrame(canvasBounds, animated: false)
    }

    private func applyDrawingToolAndMode() {
        paperViewController.drawingTool = imageMarkupPenTool()
        paperViewController.indirectPointerTouchMode = .drawing
    }
}

#Preview("Image Markup Sheet") {
    let size = CGSize(width: 640, height: 400)
    let image = NSImage(size: size, flipped: false) { rect in
        NSColor.systemIndigo.withAlphaComponent(0.18).setFill()
        rect.fill()
        NSColor.systemIndigo.setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 24, dy: 24), xRadius: 12, yRadius: 12)
        border.lineWidth = 3
        border.stroke()
        let card = NSBezierPath(roundedRect: NSRect(x: 60, y: 120, width: 220, height: 140), xRadius: 10, yRadius: 10)
        NSColor.white.setFill()
        card.fill()
        return true
    }
    let pngData = image.tiffRepresentation
        .flatMap(NSBitmapImageRep.init(data:))
        .flatMap { $0.representation(using: .png, properties: [:]) } ?? Data()
    ImageMarkupSheetView(
        image: ACPImageContent(id: "preview-markup", data: pngData, mimeType: "image/png", filename: "screenshot.png"),
        onSave: { _ in }
    )
}
