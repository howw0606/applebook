// Support/AppIcon-source.png 으로 앱 아이콘(1024px PNG)을 만든다.
// 사용법: swift scripts/make_icon.swift <source.png> <out.png> [--ios]
//   기본: macOS 스타일 둥근 사각형(그림자 포함)
//   --ios: 꽉 찬 흰 정사각형(모서리는 iOS가 깎는다). 알파 채널은 따로 없애야 한다(jpeg로 한 번 바꿨다가 png로).
import AppKit

let args = CommandLine.arguments
guard args.count > 2, let source = NSImage(contentsOfFile: args[1]) else {
    fatalError("usage: make_icon.swift <source.png> <out.png> [--ios]")
}
let ios = args.contains("--ios")
let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

if ios {
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    source.draw(in: NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: 150, dy: 150),
                from: .zero, operation: .sourceOver, fraction: 1)
} else {
    // macOS 아이콘 격자: 1024 캔버스 안에 824 크기의 둥근 사각형
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let path = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 24
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.white.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    let art = tile.insetBy(dx: 70, dy: 70)
    source.draw(in: art, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
