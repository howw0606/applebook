// swift-tools-version:5.10
import PackageDescription

// applebook: EPUB·PDF 리더.
// - 맥 앱과 iOS 앱은 applebook.xcodeproj에서 서명해 빌드한다(iCloud 동기화 권한 필요).
// - 이 패키지는 BookCore 라이브러리, `swift test`, 서명 없는 개발용 맥 빌드(`swift run applebook`)에 쓴다.
//   서명이 없으면 iCloud를 못 쓰므로 PDF 서재는 이 맥 안에 저장된다.
let package = Package(
    name: "applebook",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BookCore", targets: ["BookCore"]),
    ],
    targets: [
        .target(name: "BookCore"),
        .executableTarget(name: "applebook", dependencies: ["BookCore"], path: "Sources/applebook"),
        .testTarget(name: "BookCoreTests", dependencies: ["BookCore"]),
    ]
)
