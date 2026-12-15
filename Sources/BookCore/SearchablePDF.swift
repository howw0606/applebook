import CoreText
import Foundation
import PDFKit
import Vision

public enum OCRError: LocalizedError {
    case unreadable, locked, cannotWrite

    public var errorDescription: String? {
        switch self {
        case .unreadable: "PDF를 읽을 수 없습니다."
        case .locked: "암호가 걸린 PDF는 OCR할 수 없습니다."
        case .cannotWrite: "OCR 결과를 저장할 수 없습니다."
        }
    }
}

public struct OCRResult: Sendable {
    public var recognizedPages: Int
    public var output: URL?
}

/// 원본 쪽 위에 보이지 않는 텍스트 층을 입혀 검색 가능한 PDF를 만든다.
public enum SearchablePDF {
    /// 남는 텍스트가 이 글자 수보다 적은 쪽은 무조건 OCR 결과를 입힌다.
    static let minimumTextLength = 20
    /// OCR 글자 수가 기존 텍스트의 이 배수를 넘으면 기존 텍스트 층이 부실하다고 본다.
    /// (다른 프로그램이 남긴 엉터리 OCR 층이 있는 스캔본이 흔하다.)
    static let poorTextRatio = 1.5
    /// 작은 글씨도 충분히 크게 보이도록 높은 해상도로 그린다.
    static let maximumRenderSide: CGFloat = 4400
    static let maximumRenderScale: CGFloat = 5
    /// Vision은 큰 그림을 줄여서 읽으므로 쪽을 가로 띠로 나눠 각각 인식한다.
    static let bandCount = 3
    /// OCR을 마친 PDF의 키워드에 넣어, 파일을 옮겨도 완료 여부를 알 수 있게 한다.
    private static let completionKeyword = "PDFBookViewerOCR"

    public static func isComplete(_ document: PDFDocument) -> Bool {
        let keywords = document.documentAttributes?[PDFDocumentAttribute.keywordsAttribute]
        return (keywords as? [String])?.contains(completionKeyword) == true
            || (keywords as? String)?.contains(completionKeyword) == true
    }

    /// 텍스트가 없는 쪽이 하나도 없으면 파일을 만들지 않고 `output`이 nil인 결과를 돌려준다.
    public static func create(
        from source: URL,
        to destination: URL,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> OCRResult {
        try await Task.detached(priority: .userInitiated) {
            try build(source: source, destination: destination, progress: progress)
        }.value
    }

    /// `책.pdf` 옆에 놓을 겹치지 않는 `책 (OCR).pdf` 경로를 고른다.
    public static func outputURL(for source: URL) -> URL {
        let folder = source.deletingLastPathComponent()
        let name = source.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent("\(name) (OCR).pdf")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(name) (OCR \(index)).pdf")
            index += 1
        }
        return candidate
    }

    private static func build(
        source: URL,
        destination: URL,
        progress: @Sendable (Int, Int) -> Void
    ) throws -> OCRResult {
        guard let document = PDFDocument(url: source) else { throw OCRError.unreadable }
        guard !document.isLocked else { throw OCRError.locked }
        guard !isComplete(document) else { return OCRResult(recognizedPages: 0, output: nil) }

        // 강제 종료돼도 책 폴더에 남지 않도록 시스템 임시 폴더에서 만든 뒤 옮긴다.
        let workspace = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true
        )
        let textLayer = workspace.appendingPathComponent("text-layer.pdf")
        let finished = workspace.appendingPathComponent("finished.pdf")
        defer { try? FileManager.default.removeItem(at: workspace) }

        var firstBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(textLayer as CFURL, mediaBox: &firstBox, nil) else {
            throw OCRError.cannotWrite
        }
        var recognizedPages = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            autoreleasepool {
                guard let page = document.page(at: index) else { return }
                let (lines, needed) = linesToAdd(for: page)
                if needed { recognizedPages += 1 }
                drawPage(page, lines: lines, into: context)
            }
            progress(index + 1, document.pageCount)
        }
        context.closePDF()
        guard recognizedPages > 0 else { return OCRResult(recognizedPages: 0, output: nil) }

        guard let output = PDFDocument(url: textLayer) else { throw OCRError.cannotWrite }
        copyDocumentFeatures(from: document, to: output)
        guard output.write(to: finished) else { throw OCRError.cannotWrite }
        try FileManager.default.moveItem(at: finished, to: destination)
        return OCRResult(recognizedPages: recognizedPages, output: destination)
    }

    // MARK: - 인식

    private struct Line {
        var text: String
        /// 쪽 좌표계의 글줄 왼쪽 아래, 오른쪽 아래, 왼쪽 위.
        var bottomLeft, bottomRight, topLeft: CGPoint
        /// 화면에 보이는 방향 기준의 테두리(위가 0). 읽는 순서를 정할 때 쓴다.
        var displayBox: CGRect

        var height: CGFloat { hypot(topLeft.x - bottomLeft.x, topLeft.y - bottomLeft.y) }
    }

    /// 쪽에 입힐 OCR 글줄과, 이 쪽에 OCR이 필요했는지 여부.
    /// 기존 텍스트가 충분히 좋으면 글줄은 비어 있고 `needed`는 false다.
    private static func linesToAdd(for page: PDFPage) -> (lines: [Line], needed: Bool) {
        let kept = survivingTextLength(of: page)
        let lines = recognizeLines(on: page)
        let recognized = lines.reduce(0) { $0 + $1.text.filter { !$0.isWhitespace }.count }
        if kept < minimumTextLength { return (lines, true) }
        let poor = Double(recognized) > Double(kept) * poorTextRatio
        return poor ? (lines, true) : ([], false)
    }

    /// 쪽을 새 PDF로 옮겨 그렸을 때 남는 글자 수. 보이지 않는 텍스트 층은 옮겨 그리면
    /// 사라지기도 하므로 원본의 글자 수만 보고 판단하면 안 된다.
    private static func survivingTextLength(of page: PDFPage) -> Int {
        let existing = (page.string ?? "").filter { !$0.isWhitespace }.count
        guard existing >= minimumTextLength, let original = page.pageRef else { return existing }
        let data = NSMutableData()
        var media = page.bounds(for: .mediaBox)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { return existing }
        context.beginPDFPage(nil)
        context.drawPDFPage(original)
        context.endPDFPage()
        context.closePDF()
        guard let copy = PDFDocument(data: data as Data)?.page(at: 0) else { return existing }
        return (copy.string ?? "").filter { !$0.isWhitespace }.count
    }

    private static func recognizeLines(on page: PDFPage) -> [Line] {
        let size = displaySize(of: page)
        guard let image = render(page, displaySize: size) else { return [] }
        let imageHeight = CGFloat(image.height), imageWidth = CGFloat(image.width)
        let toPage = page.transform(for: .cropBox).inverted()

        // 띠마다 위아래로 겹치게 잘라 경계에 걸린 줄도 온전히 읽고,
        // 줄 가운데가 그 띠의 몫(겹치지 않는 부분)에 있을 때만 받아 중복을 없앤다.
        let bandHeight = imageHeight / CGFloat(bandCount)
        let overlap = bandHeight / 5
        var lines: [Line] = []
        for band in 0..<bandCount {
            let coreTop = CGFloat(band) * bandHeight, coreBottom = coreTop + bandHeight
            let top = max(0, coreTop - overlap), bottom = min(imageHeight, coreBottom + overlap)
            let cropRect = CGRect(x: 0, y: top, width: imageWidth, height: bottom - top).integral
            guard let crop = image.cropping(to: cropRect) else { continue }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = true
            request.minimumTextHeight = 0
            try? VNImageRequestHandler(cgImage: crop).perform([request])

            // Vision 좌표(띠 안에서 0...1, 아래가 0)를 쪽 좌표로 바꾼다.
            func pagePoint(_ normalized: CGPoint) -> CGPoint {
                let x = cropRect.minX + normalized.x * cropRect.width
                let yFromTop = cropRect.minY + (1 - normalized.y) * cropRect.height
                let display = CGPoint(x: x / imageWidth * size.width,
                                      y: (1 - yFromTop / imageHeight) * size.height)
                return display.applying(toPage)
            }
            for observation in request.results ?? [] {
                let centerFromTop = cropRect.minY + (1 - observation.boundingBox.midY) * cropRect.height
                let isLastBand = band == bandCount - 1
                guard centerFromTop >= coreTop, centerFromTop < coreBottom || isLastBand,
                      let text = observation.topCandidates(1).first?.string else { continue }
                let box = observation.boundingBox
                let displayBox = CGRect(
                    x: (cropRect.minX + box.minX * cropRect.width) / imageWidth * size.width,
                    y: (cropRect.minY + (1 - box.maxY) * cropRect.height) / imageHeight * size.height,
                    width: box.width * cropRect.width / imageWidth * size.width,
                    height: box.height * cropRect.height / imageHeight * size.height
                )
                // 스캔이 살짝 기울면 Vision이 줄마다 1°쯤 기운 상자를 준다. 기운 글줄은 PDFKit이
                // 따로 묶어 단 구분이 깨지므로, 거의 수평인 줄은 수평 상자로 맞춘다.
                let (bl, br, tl) = (observation.bottomLeft, observation.bottomRight, observation.topLeft)
                let angle = atan2((br.y - bl.y) * cropRect.height, (br.x - bl.x) * cropRect.width)
                let line: Line
                if abs(angle) < .pi / 18 {
                    let lineHeight = hypot((tl.x - bl.x) * cropRect.width, (tl.y - bl.y) * cropRect.height)
                        / cropRect.height
                    let bottom = box.midY - lineHeight / 2, top = box.midY + lineHeight / 2
                    line = Line(
                        text: text,
                        bottomLeft: pagePoint(CGPoint(x: box.minX, y: bottom)),
                        bottomRight: pagePoint(CGPoint(x: box.maxX, y: bottom)),
                        topLeft: pagePoint(CGPoint(x: box.minX, y: top)),
                        displayBox: displayBox
                    )
                } else {
                    line = Line(text: text, bottomLeft: pagePoint(bl), bottomRight: pagePoint(br),
                                topLeft: pagePoint(tl), displayBox: displayBox)
                }
                lines.append(line)
            }
        }
        return ReadingOrder.sorted(lines, box: \.displayBox)
    }

    private static func displaySize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private static func render(_ page: PDFPage, displaySize size: CGSize) -> CGImage? {
        let scale = min(maximumRenderScale, maximumRenderSide / max(size.width, size.height))
        guard let context = CGContext(
            data: nil,
            width: Int(size.width * scale),
            height: Int(size.height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

    // MARK: - 쓰기

    private static func drawPage(_ page: PDFPage, lines: [Line], into context: CGContext) {
        var media = page.bounds(for: .mediaBox)
        var crop = page.bounds(for: .cropBox)
        context.beginPDFPage([
            kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size),
            kCGPDFContextCropBox: Data(bytes: &crop, count: MemoryLayout<CGRect>.size),
        ] as CFDictionary)
        if let original = page.pageRef {
            // 새 OCR 층을 입히는 쪽에 원본 텍스트(검색에 안 잡히는 것 포함)가 남아 있으면 드래그
            // 선택을 망치므로, 그림만으로 된 쪽이면 그림만 옮겨 그린다. 아니면 원본을 그대로 그린다.
            if !lines.isEmpty, let commands = ScannedPageImages.commands(in: original) {
                ScannedPageImages.draw(commands, into: context)
            } else {
                context.drawPDFPage(original)
            }
        }
        // Vision의 글줄 상자는 수식이나 위아래 첨자 때문에 들쭉날쭉 높아진다. 높은 상자를 그대로 쓰면
        // 이웃 줄과 겹쳐 PDFKit이 줄과 단을 잘못 묶으므로, 쪽의 보통 줄 높이로 줄여 가운데에 놓는다.
        let heights = lines.map(\.height).sorted()
        let maximumHeight = heights.isEmpty ? 0 : heights[heights.count / 2] * 0.9
        for line in lines {
            draw(line, maximumHeight: maximumHeight, into: context)
        }
        context.endPDFPage()
    }

    private static func draw(_ line: Line, maximumHeight: CGFloat, into context: CGContext) {
        let width = hypot(line.bottomRight.x - line.bottomLeft.x, line.bottomRight.y - line.bottomLeft.y)
        let boxHeight = line.height
        guard width > 0, boxHeight > 0 else { return }
        let height = min(boxHeight, maximumHeight)
        let lift = (boxHeight - height) / 2

        // AppleSDGothicNeo로 그리면 PDFKit이 글자 위치를 엉뚱하게 읽어 드래그할 때 덩어리가
        // 통째로 선택되고, "ll" 같은 겹글자도 하나로 줄어든다. 한글은 CoreText가 대체 폰트로 그린다.
        let base = CTFontCreateWithName("Helvetica" as CFString, 1, nil)
        let font = CTFontCreateCopyWithAttributes(
            base, height / (CTFontGetAscent(base) + CTFontGetDescent(base)), nil, nil
        )
        let text = NSAttributedString(string: line.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
        ])
        let ctLine = CTLineCreateWithAttributedString(text)
        let textWidth = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        guard textWidth > 0 else { return }

        let unitX = (line.bottomRight.x - line.bottomLeft.x) / width
        let unitY = (line.bottomRight.y - line.bottomLeft.y) / width
        context.saveGState()
        context.concatenate(CGAffineTransform(
            a: unitX, b: unitY, c: -unitY, d: unitX,
            tx: line.bottomLeft.x - unitY * lift, ty: line.bottomLeft.y + unitX * lift
        ))
        context.scaleBy(x: width / textWidth, y: 1)
        context.setTextDrawingMode(.invisible)
        context.textPosition = CGPoint(x: 0, y: CTFontGetDescent(font))
        CTLineDraw(ctLine, context)
        context.restoreGState()
    }

    /// 새로 그린 쪽에서 빠지는 회전, 주석, 링크, 책갈피, 문서 정보를 되살린다.
    private static func copyDocumentFeatures(from source: PDFDocument, to output: PDFDocument) {
        var attributes = source.documentAttributes ?? [:]
        let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] ?? []
        attributes[PDFDocumentAttribute.keywordsAttribute] = keywords + [completionKeyword]
        output.documentAttributes = attributes
        for index in 0..<min(source.pageCount, output.pageCount) {
            guard let from = source.page(at: index), let to = output.page(at: index) else { continue }
            to.rotation = from.rotation
            for annotation in from.annotations {
                guard let copy = annotation.copy() as? PDFAnnotation else { continue }
                if let destination = annotation.destination {
                    copy.destination = mapped(destination, from: source, to: output)
                }
                if let goTo = annotation.action as? PDFActionGoTo,
                   let destination = mapped(goTo.destination, from: source, to: output) {
                    copy.action = PDFActionGoTo(destination: destination)
                }
                to.addAnnotation(copy)
            }
        }
        if let root = source.outlineRoot {
            output.outlineRoot = mapped(root, from: source, to: output)
        }
    }

    private static func mapped(
        _ destination: PDFDestination, from source: PDFDocument, to output: PDFDocument
    ) -> PDFDestination? {
        guard let page = destination.page,
              let target = output.page(at: source.index(for: page)) else { return nil }
        return PDFDestination(page: target, at: destination.point)
    }

    private static func mapped(
        _ outline: PDFOutline, from source: PDFDocument, to output: PDFDocument
    ) -> PDFOutline {
        let copy = PDFOutline()
        copy.label = outline.label
        copy.isOpen = outline.isOpen
        copy.destination = outline.destination.flatMap { mapped($0, from: source, to: output) }
        for index in 0..<outline.numberOfChildren {
            guard let child = outline.child(at: index) else { continue }
            copy.insertChild(mapped(child, from: source, to: output), at: index)
        }
        return copy
    }
}

/// 글줄을 사람이 읽는 순서(위에서 아래, 단은 왼쪽 단 먼저)로 늘어놓는다.
///
/// PDFKit은 드래그한 두 지점 사이에 있는 글자를 PDF에 그려진 순서대로 고른다.
/// 그래서 2단 쪽에서 글줄이 뒤섞여 그려져 있으면 한 줄만 끌어도 다른 단의 덩어리가
/// 통째로 선택된다. 재귀 XY 자르기로 단과 문단을 나눠 순서를 정한다.
enum ReadingOrder {
    static func sorted<T>(_ items: [T], box: (T) -> CGRect) -> [T] {
        let boxes = items.map(box)
        let heights = boxes.map(\.height).sorted()
        guard let median = heights.isEmpty ? nil : heights[heights.count / 2], median > 0 else { return items }
        let context = Context(boxes: boxes, rowGap: median * 0.6, columnGap: max(median * 1.5, 8))
        return context.order(Array(items.indices)).map { items[$0] }
    }

    private struct Context {
        let boxes: [CGRect]
        let rowGap: CGFloat
        let columnGap: CGFloat

        func order(_ indices: [Int]) -> [Int] {
            guard indices.count > 1 else { return indices }
            let rows = split(indices, gap: rowGap, start: \.minY, end: \.maxY)
            if rows.count == 1 {
                let columns = split(indices, gap: columnGap, start: \.minX, end: \.maxX)
                return columns.count > 1 ? columns.flatMap(order) : byLines(indices)
            }
            // 위아래로 나뉜 덩어리라도 같은 단 경계를 공유하면 하나로 묶어야
            // 왼쪽 단을 끝까지 읽은 뒤 오른쪽 단으로 넘어간다.
            var groups: [[Int]] = []
            for row in rows {
                if let last = groups.last, hasColumns(last), hasColumns(last + row) {
                    groups[groups.count - 1] = last + row
                } else {
                    groups.append(row)
                }
            }
            if groups.count == 1 {
                let columns = split(indices, gap: columnGap, start: \.minX, end: \.maxX)
                return columns.count > 1 ? columns.flatMap(order) : byLines(indices)
            }
            return groups.flatMap(order)
        }

        private func hasColumns(_ indices: [Int]) -> Bool {
            split(indices, gap: columnGap, start: \.minX, end: \.maxX).count > 1
        }

        /// 한 축으로 투영했을 때 `gap` 이상 비어 있는 곳마다 나눈다.
        private func split(
            _ indices: [Int], gap: CGFloat,
            start: KeyPath<CGRect, CGFloat>, end: KeyPath<CGRect, CGFloat>
        ) -> [[Int]] {
            let sorted = indices.sorted { boxes[$0][keyPath: start] < boxes[$1][keyPath: start] }
            var groups: [[Int]] = []
            var reach = -CGFloat.infinity
            for index in sorted {
                let box = boxes[index]
                if groups.isEmpty || box[keyPath: start] - reach >= gap {
                    groups.append([index])
                } else {
                    groups[groups.count - 1].append(index)
                }
                reach = max(reach, box[keyPath: end])
            }
            return groups
        }

        /// 더 나눌 수 없는 덩어리는 같은 높이의 글줄끼리 묶어 왼쪽부터 읽는다.
        private func byLines(_ indices: [Int]) -> [Int] {
            let sorted = indices.sorted { boxes[$0].midY < boxes[$1].midY }
            var rows: [[Int]] = []
            var rowBottom = -CGFloat.infinity
            for index in sorted {
                let box = boxes[index]
                if rows.isEmpty || box.midY > rowBottom {
                    rows.append([index])
                    rowBottom = box.maxY
                } else {
                    rows[rows.count - 1].append(index)
                }
            }
            return rows.flatMap { $0.sorted { boxes[$0].minX < boxes[$1].minX } }
        }
    }
}
