import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import WebSnapshot

@MainActor
final class PDFContentServiceTests: XCTestCase {
    func testExtractsEmbeddedTextFromEveryPage() async throws {
        let fixture = try ContentSearchFixture(["First page text", "Second page text"])
        defer { fixture.remove() }

        let text = try await PDFContentService({ _ in
            throw AppError.error("Embedded text should not trigger OCR")
        }).text(fixture.url)

        XCTAssertTrue(text.contains("First page text"))
        XCTAssertTrue(text.contains("Second page text"))
        XCTAssertLessThan(try XCTUnwrap(text.range(of: "First")).lowerBound,
                          try XCTUnwrap(text.range(of: "Second")).lowerBound)
    }

    func testMixedPDFUsesOCRForImagePageAndKeepsEmbeddedText() async throws {
        let fixture = try ContentSearchFixture(
            ["Embedded page text", "Searchable scanned content"], imagePages: [1]
        )
        defer { fixture.remove() }
        let document = try XCTUnwrap(PDFDocument(url: fixture.url))
        XCTAssertTrue(document.page(at: 1)?.string?.isEmpty ?? true)

        let text = try await PDFContentService().text(fixture.url)

        XCTAssertTrue(text.contains("Embedded page text"))
        XCTAssertTrue(text.localizedCaseInsensitiveContains("scanned content"), text)
    }

    func testOCRFallbackIsOnlyUsedForPagesWithoutText() async throws {
        let fixture = try ContentSearchFixture(["Embedded page text", "Scanned content"], imagePages: [1])
        defer { fixture.remove() }
        let service = PDFContentService({ _ in "Recognized image text" })

        let text = try await service.text(fixture.url)

        XCTAssertTrue(text.contains("Embedded page text"))
        XCTAssertTrue(text.contains("Recognized image text"))
        XCTAssertFalse(text.contains("Scanned content"))
    }

    func testBlankPDFProducesAnEmptyCacheableResult() async throws {
        let fixture = try ContentSearchFixture([""])
        defer { fixture.remove() }
        let text = try await PDFContentService().text(fixture.url)
        XCTAssertEqual(text, "")
    }

    func testPageExtractionReadsOnlyTheRequestedPage() async throws {
        let fixture = try ContentSearchFixture(["First page", "Second page"])
        defer { fixture.remove() }
        let service = PDFContentService({ _ in
            throw AppError.error("Embedded text should not trigger OCR")
        })

        let text = try await service.text(fixture.url, pageIndex: 1)

        XCTAssertEqual(text, "Second page")
    }

    func testPageExtractionUsesTheDisplayedSnapshotAfterFileReplacement() async throws {
        let fixture = try ContentSearchFixture(["Displayed page"])
        defer { fixture.remove() }
        let displayedData = try Data(contentsOf: fixture.url)
        try ContentSearchFixture.data(["Replacement page"]).write(to: fixture.url, options: .atomic)
        let service = PDFContentService({ _ in
            throw AppError.error("Embedded text should not trigger OCR")
        })

        let displayedText = try await service.text(displayedData, pageIndex: 0)
        let currentText = try await service.text(fixture.url, pageIndex: 0)

        XCTAssertEqual(displayedText, "Displayed page")
        XCTAssertEqual(currentText, "Replacement page")
    }

    func testPageExtractionUsesTheSameOCRFallbackAsContentSearch() async throws {
        let fixture = try ContentSearchFixture(["Scanned page"], imagePages: [0])
        defer { fixture.remove() }
        let service = PDFContentService({ _ in "  Recognized text\n" })

        let page = try await service.text(fixture.url, pageIndex: 0)
        let fullText = try await service.text(fixture.url)

        XCTAssertEqual(page, "Recognized text")
        XCTAssertEqual(page, fullText)
    }

    func testMissingPageIsReportedWithoutReturningOtherPages() async throws {
        let fixture = try ContentSearchFixture(["First page"])
        defer { fixture.remove() }

        do {
            _ = try await PDFContentService().text(fixture.url, pageIndex: 1)
            XCTFail("A missing page must be reported")
        } catch let error as AppError {
            XCTAssertEqual(error.kind, .notFound)
        }
    }

    func testInvalidPDFIsRejected() async throws {
        let fixture = try ContentSearchFixture(["Original"])
        defer { fixture.remove() }
        try Data("Not a PDF".utf8).write(to: fixture.url)

        let thumbnail = try await PDFThumbnailStore.shared.thumbnail(fixture.url, nil)
        XCTAssertNil(thumbnail)

        do {
            _ = try await PDFContentService().text(fixture.url)
            XCTFail("Invalid PDF should be rejected")
        } catch let error as AppError {
            XCTAssertEqual(error.kind, .invalidFileType)
        }
    }

    func testCancelledExtractionDoesNotProduceText() async throws {
        let fixture = try ContentSearchFixture(["Original"])
        defer { fixture.remove() }
        let task = Task { try await PDFContentService().text(fixture.url) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled extraction should not produce text")
        } catch is CancellationError {}
    }

    func testFingerprintDetectsAtomicReplacementWithSameSizeAndDate() async throws {
        let fixture = try ContentSearchFixture(["Original"])
        defer { fixture.remove() }
        let original = try PDFContentService.fingerprint(fixture.url)
        let store = PDFThumbnailStore.shared
        let first = try await store.thumbnail(fixture.url, nil)
        let thumbnail = try XCTUnwrap(first)
        XCTAssertEqual(thumbnail.width, 144)
        XCTAssertEqual(thumbnail.height, 47)

        let cached = try await store.thumbnail(fixture.url, nil)
        XCTAssertTrue(cached === thumbnail)

        let attributes = try FileManager.default.attributesOfItem(atPath: fixture.url.path)
        let data = try Data(contentsOf: fixture.url)
        try data.write(to: fixture.url, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: try XCTUnwrap(attributes[.modificationDate])],
            ofItemAtPath: fixture.url.path
        )
        XCTAssertNotEqual(try PDFContentService.fingerprint(fixture.url), original)
        let updated = try await store.thumbnail(fixture.url, nil)
        XCTAssertFalse(try XCTUnwrap(updated) === thumbnail)
    }
}

struct ContentSearchFixture {
    let directory: URL
    let url: URL

    init(_ pages: [String], imagePages: Set<Int> = []) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = directory.appendingPathComponent("Report.pdf")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.data(pages, imagePages: imagePages).write(to: url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    nonisolated static func data(_ pages: [String], imagePages: Set<Int> = []) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 200)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for (index, text) in pages.enumerated() {
            context.beginPDFPage(nil)
            if imagePages.contains(index) {
                let imageContext = try XCTUnwrap(CGContext(
                    data: nil, width: 1224, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ))
                imageContext.setFillColor(CGColor(gray: 1, alpha: 1))
                imageContext.fill(CGRect(x: 0, y: 0, width: 1224, height: 400))
                draw(text, imageContext, 60, 220, 72)
                context.draw(try XCTUnwrap(imageContext.makeImage()), in: box)
            } else if text.isEmpty == false {
                draw(text, context, 30, 110, 30)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    nonisolated private static func draw(_ text: String, _ context: CGContext,
                                         _ x: CGFloat, _ y: CGFloat, _ fontSize: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, fontSize, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
    }
}
