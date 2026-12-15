# bookmac

EPUB·PDF 리더 (Swift · SwiftUI · WebKit · PDFKit). 맥 앱 하나로 두 형식을 모두 읽고, PDF 서재는 iPhone·iPad 앱과 iCloud로 동기화됩니다.
(예전 PDF 뷰어 PORtia를 합친 프로젝트입니다.)

## 빌드

```bash
./scripts/build_app.sh            # build/bookmac.app 생성 (Xcode 서명 빌드)
./scripts/build_app.sh --install  # /Applications 에 복사
swift test                        # BookCore 테스트
swift run bookmac                 # 서명 없는 개발용 실행 (iCloud 없이 이 맥에만 저장)
```

- iCloud 권한 때문에 조직 팀(`S49PHC8P8R`)으로 서명합니다. 프로비저닝 프로파일과 iCloud 컨테이너는 `-allowProvisioningUpdates`로 Xcode가 만들고 갱신합니다(Xcode에 개발자 계정 로그인 필요).
- iOS 앱은 Xcode에서 `bookmac iOS` 스킴으로 빌드합니다. 새 기기는 Xcode에 연결해 한 번 실행하면 팀에 등록됩니다.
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

## iPhone·iPad 앱 (PDF)

서재(표지 목록, 가져오기), 넘기기/스크롤/두 쪽 보기, 형광펜, 목차·밑줄·검색 패널, OCR.

## iCloud 동기화 (PDF)

- 앱 전용 컨테이너 `iCloud.com.taekyung.bookmac`. PDF는 `Documents`(Finder·파일 앱의 "bookmac" 폴더), 밑줄·목차는 `Data/<PDF 해시>.json`.
- 저장할 때 디스크 내용과 합치고, 지운 항목은 `removed`에 남겨 되살아나지 않게 합니다.
- 예전 PORtia 컨테이너(`iCloud.com.taekyung.portia`)에 책이 있으면 처음 실행 때 한 번 복사해 옵니다(원본은 그대로).
- iCloud를 못 쓰면 이 맥(`~/Library/Application Support/PDFBookViewer`)에 저장합니다.

## 구조

| 경로 | 역할 |
|---|---|
| `Sources/BookCore` | PDF 책 데이터·서재·iCloud·OCR (맥·iOS 공용) |
| `Sources/bookmac/EPUB` | container.xml → OPF → spine/목차/표지 해석 |
| `Sources/bookmac/Library` | EPUB 서재와 주석 (`~/Library/Application Support/bookmac`) |
| `Sources/bookmac/Reader` | WKWebView EPUB 리더, 주입 스크립트, 검색 색인 |
| `Sources/bookmac/Views` | 서재·EPUB 화면 |
| `Sources/bookmac/PDF` | PDF 창(탭, 나란히 보기, 패널) |
| `iOS/` | iOS 앱 |
| `Config/` | Info.plist, entitlements |

EPUB 위치·형광펜은 장 본문의 문자 오프셋으로 저장되어 글꼴이나 창 크기를 바꿔도 유지됩니다.
