import BookCore
import XCTest

final class BookDataMergeTests: XCTestCase {
    func testDeletedHighlightStaysDeleted() {
        var phone = BookData()
        let highlight = Highlight(page: 3, rects: [CGRect(x: 0, y: 0, width: 10, height: 10)], text: "가")
        phone.addHighlight(highlight)
        let mac = phone
        phone.removeHighlight(highlight.id)
        XCTAssertTrue(phone.merged(with: mac).highlights.isEmpty)
        XCTAssertTrue(mac.merged(with: phone).highlights.isEmpty)
    }

    func testHighlightsFromBothDevicesAreKept() {
        var phone = BookData(), mac = BookData()
        phone.addHighlight(Highlight(page: 1, rects: [], text: "폰"))
        mac.addHighlight(Highlight(page: 2, rects: [], text: "맥"))
        XCTAssertEqual(phone.merged(with: mac).highlights.map(\.text), ["폰", "맥"])
    }

    func testSameTocSlotKeepsNewest() throws {
        var phone = BookData(), mac = BookData()
        phone.upsert(TocEntry(major: 1, minor: nil, title: "옛", page: 3))
        Thread.sleep(forTimeInterval: 0.01)
        mac.upsert(TocEntry(major: 1, minor: nil, title: "새", page: 4))
        let merged = phone.merged(with: mac)
        XCTAssertEqual(merged.toc.map(\.title), ["새"])
        XCTAssertEqual(merged.merged(with: phone).toc.map(\.title), ["새"])
    }

    func testOldFormatDecodes() throws {
        let json = #"{"toc":[{"id":"7C0F5B5E-0000-4000-8000-000000000000","major":1,"title":"a","page":2}],"highlights":[],"lastPage":5}"#
        let book = try JSONDecoder().decode(BookData.self, from: Data(json.utf8))
        XCTAssertEqual(book.lastPage, 5)
        XCTAssertEqual(book.toc.first?.title, "a")
    }

    func testStoreMergesOnSave() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BookStore(directory: folder)
        var a = BookData(), b = BookData()
        a.addHighlight(Highlight(page: 1, rects: [], text: "a"))
        b.addHighlight(Highlight(page: 2, rects: [], text: "b"))
        try store.save(a, key: "k")
        let merged = try store.save(b, key: "k")
        XCTAssertEqual(merged.highlights.count, 2)
        XCTAssertEqual(store.load(key: "k").highlights.count, 2)
    }
}
