import BookCore
import XCTest

final class EPUBAnnotationsMergeTests: XCTestCase {
    private func highlight(_ text: String, spine: Int = 0, start: Int = 0) -> EPUBHighlight {
        EPUBHighlight(spine: spine, start: start, end: start + text.count, text: text, color: .yellow)
    }

    func testDeletedHighlightStaysDeleted() {
        var phone = EPUBAnnotations()
        let h = highlight("가")
        phone.upsert(h)
        let mac = phone
        phone.removeHighlight(h.id)
        XCTAssertTrue(phone.merged(with: mac).highlights.isEmpty)
        XCTAssertTrue(mac.merged(with: phone).highlights.isEmpty)
    }

    func testHighlightsAndBookmarksFromBothDevicesAreKept() {
        var phone = EPUBAnnotations(), mac = EPUBAnnotations()
        phone.upsert(highlight("폰", spine: 1))
        mac.upsert(highlight("맥", spine: 2))
        mac.addBookmark(EPUBBookmark(spine: 3, offset: 10, chapter: "3장", snippet: ""))
        let merged = phone.merged(with: mac)
        XCTAssertEqual(merged.highlights.map(\.text), ["폰", "맥"])
        XCTAssertEqual(merged.bookmarks.count, 1)
    }

    func testNewerEditWins() {
        var phone = EPUBAnnotations()
        var h = highlight("글")
        phone.upsert(h)
        var mac = phone
        Thread.sleep(forTimeInterval: 0.01)
        h.color = .blue
        h.note = "메모"
        mac.upsert(h)
        XCTAssertEqual(phone.merged(with: mac).highlights.first?.color, .blue)
        XCTAssertEqual(mac.merged(with: phone).highlights.first?.note, "메모")
    }

    func testNewerPositionWins() {
        var phone = EPUBAnnotations(), mac = EPUBAnnotations()
        mac.setPosition(ReadingPosition(spine: 1, offset: 5), progress: 0.1)
        Thread.sleep(forTimeInterval: 0.01)
        phone.setPosition(ReadingPosition(spine: 4, offset: 9), progress: 0.5)
        XCTAssertEqual(mac.merged(with: phone).position, ReadingPosition(spine: 4, offset: 9))
        XCTAssertEqual(phone.merged(with: mac).progress, 0.5)
    }

    func testLegacyDataReadsWithoutNewFields() throws {
        let json = #"{"highlights":[{"id":"a","spine":1,"start":2,"end":5,"text":"abc","color":"pink","note":"","createdAt":0}],"bookmarks":[]}"#
        let decoded = try JSONDecoder().decode(EPUBAnnotations.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.highlights.first?.color, .pink)
        XCTAssertNil(decoded.position)
    }
}

final class ZipArchiveTests: XCTestCase {
    func testExtractsStoredAndDeflatedEntries() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = work.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: source.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        try Data("application/epub+zip".utf8).write(to: source.appendingPathComponent("mimetype"))
        let chapter = String(repeating: "본문 텍스트 text ", count: 2000)
        try Data(chapter.utf8).write(to: source.appendingPathComponent("OEBPS/ch1.xhtml"))
        try Data().write(to: source.appendingPathComponent("OEBPS/empty.css"))

        let archive = work.appendingPathComponent("book.epub")
        try zip(in: source, ["-X0q", archive.path, "mimetype"])
        try zip(in: source, ["-Xr9q", archive.path, "OEBPS"])

        let out = work.appendingPathComponent("out", isDirectory: true)
        try ZipArchive.extract(try Data(contentsOf: archive), to: out)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("mimetype"), encoding: .utf8), "application/epub+zip")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("OEBPS/ch1.xhtml"), encoding: .utf8), chapter)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("OEBPS/empty.css")).count, 0)
    }

    func testRejectsNonZip() {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try ZipArchive.extract(Data("not a zip file at all, really not".utf8), to: out))
        try? FileManager.default.removeItem(at: out)
    }

    private func zip(in directory: URL, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = directory
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }
}
