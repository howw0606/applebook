# applebook

EPUB·PDF 리더 (Swift · SwiftUI · WebKit · PDFKit). 맥 앱과 iPhone·iPad 앱 모두 두 형식을 읽고, 서재(책 파일·형광펜·책갈피·읽던 위치)는 iCloud로 자동 동기화됩니다.
(예전 PDF 뷰어 PORtia를 합친 프로젝트이고, 이전 이름은 bookmac입니다. 번들 ID와 iCloud 컨테이너 `iCloud.com.taekyung.bookmac`은 동기화된 서재를 지키려고 예전 이름 그대로 둡니다.)

## 빌드

```bash
./scripts/build_app.sh            # build/applebook.app 생성 (Xcode 서명 빌드)
./scripts/build_app.sh --install  # /Applications 에 복사
swift test                        # BookCore 테스트
swift run applebook                 # 서명 없는 개발용 실행 (iCloud 없이 이 맥에만 저장)
```

- iCloud 권한 때문에 조직 팀(`S49PHC8P8R`)으로 서명합니다. 프로비저닝 프로파일과 iCloud 컨테이너는 `-allowProvisioningUpdates`로 Xcode가 만들고 갱신합니다(Xcode에 개발자 계정 로그인 필요).
- iOS 앱은 Xcode에서 `applebook iOS` 스킴으로 빌드합니다. 새 기기는 Xcode에 연결해 한 번 실행하면 팀에 등록됩니다.
- 요구 사항: macOS 14+ / iOS 17+, Xcode.

## 맥 앱

**서재** (⇧⌘L): EPUB와 PDF를 최근에 읽은 순서로 한 목록에 보여 줍니다(전체/EPUB/PDF로 거르기). 열어 본 PDF는 파일을 옮기지 않고 서재에 기록되고, 끌어다 놓은 PDF는 서재 폴더로 복사됩니다. 읽기 창에서 ⇧⌘L을 누르면 창을 바꾸지 않고 그 안에 서재가 뜹니다.

**읽기 창**: EPUB와 PDF 모두 한 창의 탭으로 열립니다. 창 맨 위로 마우스를 올리면 브라우저처럼 탭 줄이 내려옴, ⌘T 새 탭, ⌘W 닫기, ⇧⌘[ ⇧⌘] 탭 이동, ⌘\ 두 권 나란히 보기(EPUB와 PDF를 함께 볼 수도 있음).

**EPUB**
- 사전 찾기: 세 손가락 탭 / 강한 클릭 / ⌃⌘D
- 목차(⌥⌘1, EPUB3 nav·EPUB2 NCX), 책 전체 검색(⌘F)
- 형광펜 5색과 메모, Markdown으로 복사(⇧⌘H, 우클릭), 책갈피(⌘D), 읽던 위치 자동 저장
- 페이지: ← → / Space / 스와이프 / 가장자리 클릭, 장 이동 ⌘[ ⌘]
- 보기: 글자 크기(⌘= ⌘-), 글꼴, 줄 간격, 여백, 한 쪽/두 쪽, 밝게/세피아/어둡게

**PDF**
- OCR로 스캔본에 텍스트 층을 넣어 검색 가능한 PDF로 저장
- 직접 정하는 2단 목차(⌥⌘T 또는 T), 오른쪽 위에 마우스를 올리면 목차·밑줄·검색 패널
- 형광펜(H로 켜고 드래그), 밑줄 모아 보기, 메뉴를 숨기는 전체화면

## iPhone·iPad 앱

서재(표지 목록, 파일 앱에서 PDF·EPUB 가져오기).

- **PDF**: 넘기기/스크롤/두 쪽 보기, 형광펜, 목차·밑줄·검색 패널, OCR.
- **EPUB**: 옆으로 쓸거나 가장자리를 탭해 넘기기, 가운데 탭으로 위·아래 막대, 글자를 길게 눌러 고른 뒤 형광펜 5색, 형광펜을 탭해 색·메모·지우기, 책갈피, 목차·형광펜·책갈피 목록, 글자 크기·글꼴·테마(밝게/세피아/어둡게). 맥과 같은 주입 스크립트로 쪽을 나눕니다.

## iCloud 동기화

- 앱 전용 컨테이너 `iCloud.com.taekyung.bookmac`. 책 파일(PDF·EPUB)은 `Documents`(Finder·파일 앱의 "applebook" 폴더), PDF 밑줄·목차는 `Data/<PDF 해시>.json`, EPUB 형광펜·책갈피·읽던 위치는 `Data/epub-<책 ID>.json`(책 ID = EPUB 파일 SHA-256 앞 20자).
- 맥에서 연 PDF·EPUB는 자동으로 `Documents`에 복사되어 다른 기기 서재에 나타납니다. 원본 파일은 그대로 두고, 이름과 내용이 같은 파일이 이미 있으면 다시 복사하지 않습니다.
- 예전 버전에서 서재에 있던 책(맥에만 풀어 둔 EPUB, 경로만 기억하던 PDF)과 주석은 맥 앱을 처음 실행할 때 iCloud로 옮깁니다. EPUB 원본이 다운로드·데스크탑·문서 폴더에 없으면 풀어 둔 폴더를 다시 묶습니다.
- EPUB는 기기마다 처음 열 때 풉니다(맥 `~/Library/Application Support/bookmac/Books/<ID>`, iOS 앱 Application Support의 `EPUB/<ID>`).
- 저장할 때 디스크 내용과 합치고, 지운 항목은 `removed`에 남겨 되살아나지 않게 합니다. 같은 형광펜을 두 기기에서 고치면 나중 것을, 읽던 위치도 나중 것을 남깁니다. 열어 둔 책은 다른 기기가 바꾼 내용을 곧바로 받아 반영합니다.
- 예전 PORtia 컨테이너(`iCloud.com.taekyung.portia`)에 책이 있으면 처음 실행 때 한 번 복사해 옵니다(원본은 그대로).
- iCloud를 못 쓰면 이 맥(`~/Library/Application Support/PDFBookViewer`)에 저장합니다.

## 구조

| 경로 | 역할 |
|---|---|
| `Sources/BookCore` | PDF 책 데이터·서재·iCloud·OCR (맥·iOS 공용) |
| `Sources/BookCore/EPUB` | EPUB 해석(container.xml → OPF → spine/목차/표지), ZIP 풀기, 주석 모델과 합치기, 주입 스크립트, 검색 색인 (맥·iOS 공용) |
| `Sources/applebook/Library` | 맥 서재 목록 (`~/Library/Application Support/bookmac`), iCloud로 옮기기 |
| `Sources/applebook/Reader` | 맥 WKWebView EPUB 리더 |
| `Sources/applebook/Views` | 서재·EPUB 화면 |
| `Sources/applebook/PDF` | PDF 창(탭, 나란히 보기, 패널) |
| `iOS/` | iOS 앱 |
| `Config/` | Info.plist, entitlements |

EPUB 위치·형광펜은 장 본문의 문자 오프셋으로 저장되어 글꼴이나 창 크기를 바꿔도 유지됩니다.
