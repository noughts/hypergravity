import AppKit
import CoreGraphics
import Foundation
import PaperKit
import PencilKit
import Testing
@testable import HypergravityKit

@Suite("ImageMarkupTests")
struct ImageMarkupTests {
    @Test func markupCanvasSizePreservesAspectRatioAndClampsLargeImages() {
        #expect(markupCanvasSize(forPixelSize: CGSize(width: 640, height: 480)) == CGSize(width: 640, height: 480))
        #expect(markupCanvasSize(forPixelSize: CGSize(width: 2400, height: 1600)) == CGSize(width: 1200, height: 800))
        #expect(markupCanvasSize(forPixelSize: CGSize(width: 1200, height: 2400)) == CGSize(width: 600, height: 1200))
        #expect(markupCanvasSize(forPixelSize: CGSize(width: 0, height: 100)) == CGSize(width: 800, height: 600))
    }

    @Test func annotatedImageContentClearsOriginalURIAndNormalizesExtension() {
        let pngData = Data([0x89, 0x50, 0x4E, 0x47])

        let jpegOriginal = ACPImageContent(
            id: "img-1",
            data: Data([1, 2, 3]),
            mimeType: "image/jpeg",
            uri: "file:///tmp/photo.jpg",
            filename: "photo.jpg"
        )
        let jpegUpdated = annotatedImageContent(replacing: jpegOriginal, withPNGData: pngData)
        #expect(jpegUpdated.id == "img-1")
        #expect(jpegUpdated.data == pngData)
        #expect(jpegUpdated.mimeType == "image/png")
        #expect(jpegUpdated.uri == nil)
        #expect(jpegUpdated.filename == "photo.png")

        let noExtOriginal = ACPImageContent(
            id: "img-2",
            data: Data([1]),
            mimeType: "image/png",
            uri: nil,
            filename: "clipboard"
        )
        #expect(annotatedImageContent(replacing: noExtOriginal, withPNGData: pngData).filename == "clipboard.png")

        let unnamedOriginal = ACPImageContent(
            id: "img-3",
            data: Data([1]),
            mimeType: "image/png",
            uri: nil,
            filename: nil
        )
        #expect(annotatedImageContent(replacing: unnamedOriginal, withPNGData: pngData).filename == nil)
    }

    @Test func renderAnnotatedImagePNGCompositesScaledTopLeftMarkupAtFullResolution() async throws {
        let basePNG = try makeSolidPNG(width: 200, height: 100, red: 0, green: 0, blue: 1)
        var markup = PaperMarkup(bounds: CGRect(x: 0, y: 0, width: 100, height: 50))
        let shape = ShapeConfiguration(
            type: .rectangle,
            fillColor: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
            strokeColor: nil,
            lineWidth: 0
        )
        markup.insertNewShape(configuration: shape, frame: CGRect(x: 10, y: 10, width: 20, height: 20))

        let outputData = try #require(
            await renderAnnotatedImagePNG(baseImageData: basePNG, markup: markup)
        )
        let outputRep = try #require(NSBitmapImageRep(data: outputData))
        #expect(outputRep.pixelsWide == 200)
        #expect(outputRep.pixelsHigh == 100)

        // 論理座標 (10..30, 10..30) が 2x スケールされてピクセル座標 (20..60, 20..60) の左上に描かれる。
        let topLeftAnnotated = try #require(outputRep.colorAt(x: 40, y: 40)?.usingColorSpace(.sRGB))
        #expect(topLeftAnnotated.redComponent > 0.8)
        #expect(topLeftAnnotated.blueComponent < 0.2)

        // 反対側の右下は元画像の青が残る。
        let bottomRightUntouched = try #require(outputRep.colorAt(x: 170, y: 80)?.usingColorSpace(.sRGB))
        #expect(bottomRightUntouched.blueComponent > 0.8)
        #expect(bottomRightUntouched.redComponent < 0.2)
    }

    @MainActor
    @Test func replaceComposerImageUpdatesMatchingImageInPlace() {
        let defaults = UserDefaults(suiteName: "HypergravityImageMarkupTest.\(UUID().uuidString)")!
        let store = HypergravityStore(userDefaults: defaults)
        store.connectionState = .ready(
            serverName: "Test ACP",
            serverVersion: "1.0.0",
            promptCapabilities: ACPPromptCapabilities(image: true)
        )

        let first = ACPImageContent(id: "img-a", data: Data([1, 2]), mimeType: "image/png", filename: "a.png")
        let second = ACPImageContent(id: "img-b", data: Data([3, 4]), mimeType: "image/jpeg", uri: "file:///tmp/b.jpg", filename: "b.jpg")
        store.addComposerImages([first, second])

        let replacement = annotatedImageContent(replacing: second, withPNGData: Data([9, 8, 7]))
        store.replaceComposerImage(replacement)

        #expect(store.composerImages.count == 2)
        #expect(store.composerImages[0] == first)
        #expect(store.composerImages[1] == replacement)
        #expect(store.composerImages[1].uri == nil)

        let unknown = ACPImageContent(id: "missing", data: Data([5]), mimeType: "image/png")
        store.replaceComposerImage(unknown)
        #expect(store.composerImages.count == 2)
    }

    @MainActor
    @Test func editorStartsInNeonPurplePenDrawingModeAndSupportsClearAndStrokeRendering() async throws {
        let basePNG = try makeSolidPNG(width: 400, height: 300, red: 0.1, green: 0.1, blue: 0.1)
        let controller = ImageMarkupEditorViewController(imageData: basePNG)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        controller.viewDidAppear()

        #expect(controller.paperViewController.isEditable)
        #expect(controller.paperViewController.indirectPointerTouchMode == .drawing)

        let penTool = try #require(controller.paperViewController.drawingTool as? PKInkingTool)
        #expect(penTool.inkType == .pen)
        let penColor = try #require(penTool.color.usingColorSpace(.sRGB))
        #expect(penColor.redComponent > 0.75)
        #expect(penColor.greenComponent < 0.1)
        #expect(penColor.blueComponent > 0.9)

        // 蛍光紫ペンでストロークを追加して合成 PNG へ正しく焼き込まれることを確認する。
        let strokePoints = [
            PKStrokePoint(location: CGPoint(x: 40, y: 60), timeOffset: 0, size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 200, y: 60), timeOffset: 0.1, size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let stroke = PKStroke(
            ink: penTool.ink,
            path: PKStrokePath(controlPoints: strokePoints, creationDate: Date())
        )
        var markup = try #require(controller.paperViewController.markup)
        markup.append(contentsOf: PKDrawing(strokes: [stroke]))
        controller.paperViewController.markup = markup

        let renderedPNG = try #require(
            await renderAnnotatedImagePNG(baseImageData: basePNG, markup: markup)
        )
        let rep = try #require(NSBitmapImageRep(data: renderedPNG))
        #expect(rep.pixelsWide == 400)
        #expect(rep.pixelsHigh == 300)

        let drawnPixel = try #require(rep.colorAt(x: 120, y: 60)?.usingColorSpace(.sRGB))
        #expect(drawnPixel.redComponent > 0.75)
        #expect(drawnPixel.greenComponent < 0.35)
        #expect(drawnPixel.blueComponent > 0.9)

        // 消去でマークアップが空になり、描画モードとペンが維持される。
        controller.clearMarkup()
        let clearedMarkup = try #require(controller.paperViewController.markup)
        #expect(clearedMarkup.subelements.isEmpty)
        #expect(controller.paperViewController.indirectPointerTouchMode == .drawing)
    }

    private func makeSolidPNG(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
