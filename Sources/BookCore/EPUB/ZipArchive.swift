import Compression
import Foundation

/// EPUB(ZIP) 파일을 푸는 작은 해제기. 저장(0)과 deflate(8) 방식만 다룬다.
/// iOS에는 unzip 명령이 없어 맥·iOS가 함께 쓴다.
public enum ZipArchive {
    public enum Failure: LocalizedError {
        case notZip
        case unsupported(String)
        case corrupt(String)

        public var errorDescription: String? {
            switch self {
            case .notZip: return "EPUB(ZIP) 파일이 아닙니다."
            case .unsupported(let name): return "풀 수 없는 압축 방식입니다: \(name)"
            case .corrupt(let name): return "EPUB 파일이 손상되었습니다: \(name)"
            }
        }
    }

    public static func extract(_ data: Data, to destination: URL) throws {
        let bytes = [UInt8](data)
        let fm = FileManager.default
        let root = destination.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        // 중앙 디렉터리 끝 기록(EOCD)을 뒤에서부터 찾는다.
        guard bytes.count >= 22 else { throw Failure.notZip }
        var eocd = -1
        var i = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while i >= lowest {
            if u32(bytes, i) == 0x0605_4b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw Failure.notZip }
        let count = Int(u16(bytes, eocd + 10))
        var p = Int(u32(bytes, eocd + 16))

        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(bytes, p) == 0x0201_4b50 else { throw Failure.corrupt("목록") }
            let method = u16(bytes, p + 10)
            let compressedSize = Int(u32(bytes, p + 20))
            let size = Int(u32(bytes, p + 24))
            let nameLength = Int(u16(bytes, p + 28))
            let extraLength = Int(u16(bytes, p + 30))
            let commentLength = Int(u16(bytes, p + 32))
            let localOffset = Int(u32(bytes, p + 42))
            guard p + 46 + nameLength <= bytes.count else { throw Failure.corrupt("목록") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extraLength + commentLength

            // 폴더 밖으로 나가는 이름(../)은 건너뛴다.
            let target = root.appendingPathComponent(name).standardizedFileURL
            guard target.path.hasPrefix(root.path + "/") else { continue }
            if name.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }

            guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x0403_4b50 else {
                throw Failure.corrupt(name)
            }
            let start = localOffset + 30 + Int(u16(bytes, localOffset + 26)) + Int(u16(bytes, localOffset + 28))
            guard start + compressedSize <= bytes.count else { throw Failure.corrupt(name) }

            let content: Data
            switch method {
            case 0:
                content = Data(bytes[start..<(start + compressedSize)])
            case 8:
                content = try inflate(bytes, start: start, count: compressedSize, size: size, name: name)
            default:
                throw Failure.unsupported(name)
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: target)
        }
    }

    private static func inflate(_ bytes: [UInt8], start: Int, count: Int, size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        var output = [UInt8](repeating: 0, count: size)
        let written = bytes.withUnsafeBufferPointer { src in
            output.withUnsafeMutableBufferPointer { dst in
                // COMPRESSION_ZLIB는 머리말 없는 deflate(RFC 1951)를 푼다 — ZIP과 같은 형식.
                compression_decode_buffer(dst.baseAddress!, size, src.baseAddress! + start, count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.corrupt(name) }
        return Data(output)
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | UInt16(b[i + 1]) << 8
    }

    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
