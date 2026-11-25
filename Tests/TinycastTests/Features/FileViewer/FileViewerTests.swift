import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import Tinycast

@Suite("File Viewer")
struct FileViewerTests {
    static let screen = CGSize(width: 1512, height: 944)
    static let bounds = CGSize(
        width: screen.width * ImageViewerFitPolicy.screenShare,
        height: screen.height * ImageViewerFitPolicy.screenShare)
    static let small = CGSize(width: 600, height: 400)

    // MARK: Window fit

    @Test func aWindowTakesThePhotosShape() {
        let portrait = ImageViewerFitPolicy.windowSize(
            image: CGSize(width: 3024, height: 4032), visible: Self.screen)
        #expect(portrait.height == Self.bounds.height.rounded())
        #expect(portrait.width < portrait.height)
        #expect(abs(portrait.width / portrait.height - 3024 / 4032) < 0.01)

        let landscape = ImageViewerFitPolicy.windowSize(
            image: CGSize(width: 4032, height: 3024), visible: Self.screen)
        #expect(landscape.width > landscape.height)
        #expect(landscape.width <= Self.bounds.width, "a large photo never outgrows the screen share")
    }

    @Test func aPhotoThatFitsShowsAtActualSize() {
        #expect(ImageViewerFitPolicy.windowSize(image: Self.small, visible: Self.screen) == Self.small)
        #expect(ImageViewerFitPolicy.fitMagnification(image: Self.small, in: Self.bounds) == 1)
    }

    @Test func tinyAndThinImagesKeepAFindableWindow() {
        let tiny = ImageViewerFitPolicy.windowSize(image: CGSize(width: 16, height: 16), visible: Self.screen)
        #expect(tiny == ImageViewerFitPolicy.minimumWindow)
        let banner = ImageViewerFitPolicy.windowSize(
            image: CGSize(width: 1200, height: 40), visible: Self.screen)
        #expect(banner.height == 220)
        #expect(banner.width == 1200)
    }

    @Test func actualSizeFollowsTheImagesDPI() {
        #expect(
            ImageViewerFitPolicy.pointSize(
                pixels: CGSize(width: 2880, height: 1800), dpi: CGSize(width: 144, height: 144))
                == CGSize(width: 1440, height: 900))
        #expect(ImageViewerFitPolicy.pointSize(pixels: Self.small, dpi: nil) == Self.small)
        #expect(ImageViewerFitPolicy.pointSize(pixels: Self.small, dpi: .zero) == Self.small)
        #expect(ImageViewerFitPolicy.fitMagnification(image: .zero, in: Self.bounds) == 1)
    }

    // MARK: Zoom

    @Test func zoomStaysBetweenTheFitAndTheCeiling() {
        let fit: CGFloat = 0.25
        #expect(ImageViewerFitPolicy.zoomedOut(fit, fit: fit) == fit)
        #expect(ImageViewerFitPolicy.zoomedIn(fit, fit: fit) > fit)
        let ceiling = ImageViewerFitPolicy.maximumMagnification
        #expect(ImageViewerFitPolicy.zoomedIn(ceiling, fit: fit) == ceiling)
        let roundTrip = ImageViewerFitPolicy.zoomedOut(ImageViewerFitPolicy.zoomedIn(0.5, fit: fit), fit: fit)
        #expect(abs(roundTrip - 0.5) < 0.0001)
    }

    @Test func aDoubleClickTogglesBetweenFitAndActualSize() {
        let fit: CGFloat = 0.25
        #expect(ImageViewerFitPolicy.toggled(fit, fit: fit) == 1)
        #expect(ImageViewerFitPolicy.toggled(3, fit: fit) == fit)
        #expect(ImageViewerFitPolicy.toggled(1, fit: 1) == 2)
    }

    @Test func aPhotoDecodesAtMostAtTwiceTheDisplay() {
        let display = CGSize(width: 3024, height: 1964)
        let phone = CGSize(width: 4032, height: 3024)
        let huge = CGSize(width: 12000, height: 9000)
        #expect(ImageViewerFitPolicy.decodeLongEdge(pixels: phone, screenPixels: display) == 4032)
        #expect(ImageViewerFitPolicy.decodeLongEdge(pixels: huge, screenPixels: display) == 6048)
    }

    // MARK: Kinds

    static func kind(_ pathExtension: String, _ bytes: Data? = nil) -> FileViewerKind {
        FileViewerKind(type: UTType(filenameExtension: pathExtension), bytes: bytes)
    }

    static let source = Data("let x = 1\n".utf8)

    @Test func aFileGoesToTheViewerThatDrawsIt() {
        let zipped = Data([0x50, 0x4B, 0x03, 0x04, 0x00])
        #expect(Self.kind("heic") == .photo)
        #expect(Self.kind("svg", Self.source) == .document, "ImageIO reads no SVG")
        #expect(Self.kind("txt", Self.source) == .text)
        #expect(Self.kind("txt", Data()) == .text)
        #expect(Self.kind("swift", Self.source) == .text)
        #expect(Self.kind("ipynb", Self.source) == .text)
        #expect(FileViewerKind(type: nil, bytes: Self.source) == .text)
        #expect(Self.kind("log") == .document, "text too large to hold")
        #expect(Self.kind("docx", zipped) == .document)
        #expect(Self.kind("txt", Data([0xFF, 0xFE, 0x61, 0x00])) == .document, "UTF-16")
        #expect(Self.kind("pdf", Self.source) == .pdf)
    }

    @Test(arguments: ["rtf", "html", "csv", "vcf", "ics"])
    func aRichFormatIsDrawnNotShownAsSource(_ pathExtension: String) {
        #expect(Self.kind(pathExtension, Self.source) == .document)
    }

    // MARK: Document shapes

    @Test func aDocumentTakesItsShape() {
        func shape(_ pathExtension: String) -> FileViewerDocumentShape {
            FileViewerDocumentShape(type: UTType(filenameExtension: pathExtension))
        }
        #expect(shape("docx") == .page)
        #expect(shape("xlsx") == .sheet)
        #expect(shape("csv") == .sheet)
        #expect(shape("pptx") == .slides)
        #expect(FileViewerDocumentShape(firstPage: CGSize(width: 595, height: 842)) == .page)
        #expect(FileViewerDocumentShape(firstPage: CGSize(width: 960, height: 540)) == .slides)
        let slides = FileViewerDocumentShape.slides.windowSize(visible: Self.screen)
        #expect(abs(slides.width / slides.height - 16 / 9) < 0.01)
    }

    @Test(arguments: [FileViewerDocumentShape.page, .sheet, .slides])
    func aDocumentWindowStaysOnScreen(_ shape: FileViewerDocumentShape) {
        for visible in [Self.screen, CGSize(width: 640, height: 400), CGSize(width: 900, height: 1600)] {
            let size = shape.windowSize(visible: visible)
            #expect(size.width <= (visible.width * ImageViewerFitPolicy.screenShare).rounded())
            #expect(size.height <= (visible.height * ImageViewerFitPolicy.screenShare).rounded())
        }
    }

    // MARK: Claimed types

    /// Claiming a type an archive or app conforms to would offer Tinycast for every file.
    @Test func theAppClaimsDocumentsButNoArchives() {
        let claims = Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let claimed = claims.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }.compactMap { UTType($0) }
        #expect(claimed.count > 1)
        #expect(!claimed.contains { UTType.zip.conforms(to: $0) })
        let extensions = ["pdf", "docx", "doc", "rtf", "odt", "xlsx", "xls", "csv", "pptx", "ppt", "txt", "md"]
        for pathExtension in extensions {
            let type = UTType(filenameExtension: pathExtension) ?? .data
            #expect(claimed.contains { type.conforms(to: $0) }, "claims .\(pathExtension)")
        }
    }
}
