import CoreGraphics
import Foundation

/// 스캔본 쪽에서 그림만 골라낸다.
///
/// 다른 프로그램이 OCR해 둔 스캔본에는 보이지 않는 텍스트 층이 남아 있다. 이 층은 쪽을
/// 옮겨 그려도 지워지지 않고, 검색 문자열에는 안 나오지만 PDFKit이 줄과 단을 나눌 때 섞여
/// 들어간다. 그러면 드래그할 때 엉뚱한 덩어리가 통째로 선택된다. 그래서 새 OCR 층을 입힐
/// 쪽은 원본을 통째로 그리지 않고 그림만 원래 자리에 다시 그린다.
///
/// JPEG 그림은 압축된 바이트를 그대로 옮겨 화질이 바뀌지 않는다. 그림 말고 다른 것(선, 도형,
/// 클리핑, 다른 형식의 그림 등)이 있으면 모양이 달라질 수 있으므로 nil을 돌려준다.
enum ScannedPageImages {
    /// 쪽을 다시 그리는 명령. 원본 내용 흐름의 순서를 그대로 따른다.
    enum Command {
        case save, restore
        case concat(CGAffineTransform)
        /// 사각형들로 자르기(내용 흐름의 `re W n`).
        case clip([CGRect], evenOdd: Bool)
        /// 그림의 단위 정사각형에 그린다.
        case image(CGImage)
    }

    static func draw(_ commands: [Command], into context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        for command in commands {
            switch command {
            case .save: context.saveGState()
            case .restore: context.restoreGState()
            case .concat(let matrix): context.concatenate(matrix)
            case .clip(let rects, let evenOdd):
                context.beginPath()
                context.addRects(rects)
                context.clip(using: evenOdd ? .evenOdd : .winding)
            case .image(let image): context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
        }
        context.restoreGState()
    }

    static func commands(in page: CGPDFPage) -> [Command]? {
        guard let pageDictionary = page.dictionary else { return nil }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(pageDictionary, "Resources", &resources),
              let resources else { return nil }
        var xObjects: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(resources, "XObject", &xObjects)

        let state = ScanState(xObjects: xObjects)
        let table = CGPDFOperatorTableCreate()!
        func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) {
            CGPDFOperatorTableSetCallback(table, name, callback)
        }
        on("q") { _, info in ScanState.from(info).commands.append(.save) }
        on("Q") { _, info in ScanState.from(info).commands.append(.restore) }
        on("cm") { scanner, info in ScanState.from(info).concat(scanner) }
        on("Do") { scanner, info in ScanState.from(info).drawObject(scanner) }
        on("re") { scanner, info in ScanState.from(info).addRect(scanner) }
        on("W") { _, info in ScanState.from(info).pendingClip = .winding }
        on("W*") { _, info in ScanState.from(info).pendingClip = .evenOdd }
        on("n") { _, info in ScanState.from(info).endPath() }
        // 그림 말고 쪽 모양에 영향을 주는 연산은 지원하지 않는다.
        for name in ["f", "F", "f*", "S", "s", "B", "B*", "b", "b*", "sh", "BI", "d0", "d1",
                     "m", "l", "c", "v", "y", "h"] {
            on(name) { _, info in ScanState.from(info).unsupported = true }
        }

        let content = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(state).toOpaque())
        let scanned = CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(content)
        CGPDFOperatorTableRelease(table)

        guard scanned, !state.unsupported, state.hasImage else { return nil }
        return state.commands
    }

    private final class ScanState {
        let xObjects: CGPDFDictionaryRef?
        var commands: [Command] = []
        var path: [CGRect] = []
        var pendingClip: CGPathFillRule?
        var hasImage = false
        var unsupported = false

        init(xObjects: CGPDFDictionaryRef?) { self.xObjects = xObjects }

        static func from(_ info: UnsafeMutableRawPointer?) -> ScanState {
            Unmanaged<ScanState>.fromOpaque(info!).takeUnretainedValue()
        }

        private func pop(_ count: Int, from scanner: CGPDFScannerRef) -> [CGFloat]? {
            var values = [CGPDFReal](repeating: 0, count: count)
            for index in (0..<count).reversed() {
                guard CGPDFScannerPopNumber(scanner, &values[index]) else { unsupported = true; return nil }
            }
            return values
        }

        func concat(_ scanner: CGPDFScannerRef) {
            guard let v = pop(6, from: scanner) else { return }
            commands.append(.concat(CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])))
        }

        func addRect(_ scanner: CGPDFScannerRef) {
            guard let v = pop(4, from: scanner) else { return }
            path.append(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]))
        }

        func endPath() {
            if let rule = pendingClip {
                if path.isEmpty { unsupported = true } else {
                    commands.append(.clip(path, evenOdd: rule == .evenOdd))
                }
            }
            path = []
            pendingClip = nil
        }

        func drawObject(_ scanner: CGPDFScannerRef) {
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            guard CGPDFScannerPopName(scanner, &name), let name, let xObjects,
                  CGPDFDictionaryGetStream(xObjects, name, &stream), let stream,
                  let image = jpegImage(from: stream) else {
                unsupported = true
                return
            }
            commands.append(.image(image))
            hasImage = true
        }

        /// RGB나 회색(ICC 프로필 포함)이면 JPEG 자체의 색 해석과 같다. CMYK는 반전 문제가 있어 뺀다.
        private func hasSimpleColorSpace(_ dictionary: CGPDFDictionaryRef) -> Bool {
            var name: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(dictionary, "ColorSpace", &name), let name {
                return ["DeviceRGB", "DeviceGray"].contains(String(cString: name))
            }
            var array: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "ColorSpace", &array), let array,
                  CGPDFArrayGetName(array, 0, &name), let name, String(cString: name) == "ICCBased" else { return false }
            var profile: CGPDFStreamRef?
            var components: CGPDFInteger = 0
            guard CGPDFArrayGetStream(array, 1, &profile), let profile,
                  let profileDictionary = CGPDFStreamGetDictionary(profile),
                  CGPDFDictionaryGetInteger(profileDictionary, "N", &components) else { return false }
            return components == 1 || components == 3
        }

        /// 마스크나 색 변환이 없는 RGB·회색 JPEG만 그대로 옮긴다.
        private func jpegImage(from stream: CGPDFStreamRef) -> CGImage? {
            guard let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
                  String(cString: subtype) == "Image" else { return nil }
            guard hasSimpleColorSpace(dictionary) else { return nil }
            var object: CGPDFObjectRef?
            for key in ["SMask", "Mask", "Decode", "ImageMask"] where CGPDFDictionaryGetObject(dictionary, key, &object) {
                return nil
            }
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(stream, &format), format == .jpegEncoded,
                  let provider = CGDataProvider(data: data) else { return nil }
            return CGImage(jpegDataProviderSource: provider, decode: nil,
                           shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
