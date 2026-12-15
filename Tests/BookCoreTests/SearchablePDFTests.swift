import AppKit
import BookCore
import PDFKit
import XCTest

final class SearchablePDFTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// 글자를 이미지로만 담은 스캔본 같은 PDF를 만든다.
    private func makeScannedPDF(lines: [String], rotation: Int = 0, name: String = "scan.pdf") throws -> URL {
        let size = CGSize(width: 1224, height: 1584)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 120, y: 1350 - CGFloat(index) * 130),
                    withAttributes: [.font: NSFont(name: "AppleMyungjo", size: 56)!, .foregroundColor: NSColor.black]
                )
            }
            return true
        }
        let page = try XCTUnwrap(PDFPage(image: image))
        page.rotation = rotation
        let document = PDFDocument()
        document.insert(page, at: 0)
        let url = folder.appendingPathComponent(name)
        XCTAssertTrue(document.write(to: url))
        return url
    }

    private func pixels(of page: PDFPage) throws -> Data {
        let image = page.thumbnail(of: CGSize(width: 400, height: 520), for: .cropBox)
        return try XCTUnwrap(image.tiffRepresentation)
    }

    func testScannedPageBecomesSearchableWithoutChangingItsLook() async throws {
        let source = try makeScannedPDF(lines: ["도서관에서 고양이를 만났다", "Searchable library book"])
        let scan = try XCTUnwrap(PDFDocument(url: source))
        XCTAssertTrue(scan.findString("고양이", withOptions: []).isEmpty)

        let destination = SearchablePDF.outputURL(for: source)
        XCTAssertEqual(destination.lastPathComponent, "scan (OCR).pdf")
        let result = try await SearchablePDF.create(from: source, to: destination) { _, _ in }
        XCTAssertEqual(result.recognizedPages, 1)

        let output = try XCTUnwrap(PDFDocument(url: destination))
        let match = try XCTUnwrap(output.findString("고양이", withOptions: []).first)
        XCTAssertFalse(output.findString("searchable", withOptions: .caseInsensitive).isEmpty)

        // 찾은 글자의 위치도 그림 속 글자 위치와 맞아야 형광펜이 제자리에 칠해진다.
        let bounds = match.bounds(for: try XCTUnwrap(output.page(at: 0)))
        XCTAssertEqual(bounds.midY, 1350 + 28, accuracy: 30)
        XCTAssertGreaterThan(bounds.minX, 300)
        XCTAssertLessThan(bounds.maxX, 700)

        XCTAssertEqual(try pixels(of: try XCTUnwrap(output.page(at: 0))),
                       try pixels(of: try XCTUnwrap(scan.page(at: 0))))
    }

    /// 텍스트 층 폰트에 따라 PDFKit이 "ll" 같은 겹글자를 하나로 읽어 검색이 안 되던 문제.
    func testDoubleLettersSurviveInTextLayer() async throws {
        let source = try makeScannedPDF(lines: ["the following billion", "College tally"], name: "double.pdf")
        let destination = folder.appendingPathComponent("double-out.pdf")
        _ = try await SearchablePDF.create(from: source, to: destination) { _, _ in }
        let output = try XCTUnwrap(PDFDocument(url: destination))
        XCTAssertFalse(output.findString("following", withOptions: .caseInsensitive).isEmpty)
        XCTAssertFalse(output.findString("billion", withOptions: .caseInsensitive).isEmpty)
    }

    func testBookFolderStaysCleanDuringAndAfterOCR() async throws {
        let source = try makeScannedPDF(lines: ["임시 파일이 남지 않아야 한다"])
        let destination = SearchablePDF.outputURL(for: source)
        let folder = self.folder!
        @Sendable func contents() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        }

        _ = try await SearchablePDF.create(from: source, to: destination) { _, _ in
            XCTAssertEqual(try? contents(), ["scan.pdf"])
        }
        XCTAssertEqual(try contents(), ["scan.pdf", "scan (OCR).pdf"])
    }

    func testFinishedBookWithBlankPageIsNotRecognizedAgain() async throws {
        let source = try makeScannedPDF(lines: [])
        XCTAssertFalse(SearchablePDF.isComplete(try XCTUnwrap(PDFDocument(url: source))))

        let finished = SearchablePDF.outputURL(for: source)
        _ = try await SearchablePDF.create(from: source, to: finished) { _, _ in }
        XCTAssertTrue(SearchablePDF.isComplete(try XCTUnwrap(PDFDocument(url: finished))))

        let again = SearchablePDF.outputURL(for: finished)
        let result = try await SearchablePDF.create(from: finished, to: again) { _, _ in }
        XCTAssertNil(result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }

    func testRotatedPageKeepsRotationAndTextPosition() async throws {
        let source = try makeScannedPDF(lines: ["회전된 페이지의 문장입니다"], rotation: 90)
        let destination = folder.appendingPathComponent("rotated.pdf")
        _ = try await SearchablePDF.create(from: source, to: destination) { _, _ in }

        let output = try XCTUnwrap(PDFDocument(url: destination))
        let page = try XCTUnwrap(output.page(at: 0))
        XCTAssertEqual(page.rotation, 90)
        let match = try XCTUnwrap(output.findString("페이지", withOptions: []).first)
        XCTAssertEqual(match.bounds(for: page).midY, 1350 + 28, accuracy: 40)
    }

    func testDocumentThatAlreadyHasTextProducesNoFile() async throws {
        let text = String(repeating: "already has text ", count: 5)
        let url = folder.appendingPathComponent("text.pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (text as NSString).draw(at: CGPoint(x: 40, y: 400), withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
        NSGraphicsContext.current = nil
        context.endPDFPage()
        context.closePDF()

        let destination = folder.appendingPathComponent("never.pdf")
        let result = try await SearchablePDF.create(from: url, to: destination) { _, _ in }
        XCTAssertNil(result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testBookDataSurvivesStoreAndSortsToc() throws {
        let store = BookStore(directory: folder.appendingPathComponent("store"))
        var book = BookData()
        book.upsert(TocEntry(major: 2, minor: nil, title: "둘째", page: 30))
        book.upsert(TocEntry(major: 1, minor: 2, title: "소목차", page: 12))
        book.upsert(TocEntry(major: 1, minor: nil, title: "첫째", page: 3))
        book.upsert(TocEntry(major: 1, minor: nil, title: "고친 첫째", page: 4))
        book.addHighlight(Highlight(page: 3, rects: [CGRect(x: 1, y: 2, width: 3, height: 4)], text: "밑줄"))
        book.lastPage = 7

        try store.save(book, key: "book")
        let loaded = store.load(key: "book")
        XCTAssertEqual(loaded, book)
        XCTAssertEqual(loaded.toc.map(\.label), ["1", "1.2", "2"])
        XCTAssertEqual(loaded.toc[0].title, "고친 첫째")
    }
}
