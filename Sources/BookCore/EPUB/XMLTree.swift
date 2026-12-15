import Foundation

/// 아주 단순한 XML DOM. OPF / NCX / nav 문서를 읽는 데만 쓴다.
public final class XNode {
    public let name: String            // 접두사를 뗀 로컬 이름 ("#text"는 텍스트 노드)
    public let attributes: [String: String]
    public var value: String = ""
    public var children: [XNode] = []
    public weak var parent: XNode?

    init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    public var isText: Bool { name == "#text" }

    public func attr(_ local: String) -> String? {
        if let v = attributes[local] { return v }
        for (k, v) in attributes where k.hasSuffix(":" + local) { return v }
        return nil
    }

    private func matches(_ n: String) -> Bool { name.caseInsensitiveCompare(n) == .orderedSame }

    public func childElements(_ n: String) -> [XNode] { children.filter { $0.matches(n) } }

    public func first(_ n: String) -> XNode? {
        for c in children where !c.isText {
            if c.matches(n) { return c }
            if let f = c.first(n) { return f }
        }
        return nil
    }

    public func all(_ n: String) -> [XNode] {
        var out: [XNode] = []
        for c in children where !c.isText {
            if c.matches(n) { out.append(c) }
            out.append(contentsOf: c.all(n))
        }
        return out
    }

    public var text: String {
        if isText { return value }
        return children.map(\.text).joined()
    }

    public var collapsedText: String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Parsing

    public static func parse(_ data: Data) -> XNode? {
        let builder = Builder()
        let parser = XMLParser(data: fixEntities(data) ?? data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        _ = parser.parse()
        return builder.root.children.first { !$0.isText }
    }

    public static func parse(url: URL) -> XNode? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    private static let namedEntities: [String: String] = [
        "nbsp": "&#160;", "mdash": "&#8212;", "ndash": "&#8211;", "hellip": "&#8230;",
        "lsquo": "&#8216;", "rsquo": "&#8217;", "ldquo": "&#8220;", "rdquo": "&#8221;",
        "copy": "&#169;", "reg": "&#174;", "middot": "&#183;", "bull": "&#8226;",
        "laquo": "&#171;", "raquo": "&#187;", "times": "&#215;", "shy": "&#173;",
        "ensp": "&#8194;", "emsp": "&#8195;", "thinsp": "&#8201;", "zwj": "&#8205;", "zwnj": "&#8204;",
        "sbquo": "&#8218;", "bdquo": "&#8222;", "prime": "&#8242;", "Prime": "&#8243;", "trade": "&#8482;",
        "deg": "&#176;", "plusmn": "&#177;", "para": "&#182;", "sect": "&#167;", "dagger": "&#8224;",
        "Dagger": "&#8225;", "larr": "&#8592;", "rarr": "&#8594;", "uarr": "&#8593;", "darr": "&#8595;",
        "frac12": "&#189;", "frac14": "&#188;", "frac34": "&#190;", "iexcl": "&#161;", "iquest": "&#191;",
        "eacute": "&#233;", "egrave": "&#232;", "aacute": "&#225;", "agrave": "&#224;", "ouml": "&#246;",
        "uuml": "&#252;", "auml": "&#228;", "ccedil": "&#231;", "ntilde": "&#241;", "szlig": "&#223;",
        "euro": "&#8364;", "pound": "&#163;", "yen": "&#165;", "cent": "&#162;", "hearts": "&#9829;",
    ]

    /// XHTML 문서의 HTML 전용 엔티티(&nbsp; 등) 때문에 XMLParser가 실패하지 않도록 치환한다.
    /// 바뀐 것이 없으면 nil.
    public static func fixEntities(_ data: Data) -> Data? {
        guard var s = String(data: data, encoding: .utf8), s.contains("&") else { return nil }
        let regex = try! NSRegularExpression(pattern: "&(?!(?:amp|lt|gt|quot|apos|#[0-9]+|#x[0-9a-fA-F]+);)([A-Za-z][A-Za-z0-9]*);")
        let ns = s as NSString
        var result = ""
        var last = 0
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        for m in matches {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            result += namedEntities[name] ?? namedEntities[name.lowercased()] ?? "&#160;"
            last = NSMaxRange(m.range)
        }
        result += ns.substring(from: last)
        s = result
        return Data(s.utf8)
    }

    private final class Builder: NSObject, XMLParserDelegate {
        let root = XNode(name: "#document")
        lazy var current: XNode = root

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            let node = XNode(name: local, attributes: attributeDict)
            node.parent = current
            current.children.append(node)
            current = node
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            current = current.parent ?? root
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if let last = current.children.last, last.isText {
                last.value += string
            } else {
                let t = XNode(name: "#text")
                t.value = string
                t.parent = current
                current.children.append(t)
            }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let s = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: s) }
        }
    }
}
