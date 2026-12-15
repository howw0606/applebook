#!/bin/zsh
# bookmac.app 을 build/ 에 만든다.  사용법: ./scripts/build_app.sh [--install]
# bookmac.xcodeproj 를 팀(S49PHC8P8R)으로 서명해 빌드하므로 iCloud 동기화가 켜진다.
# 프로비저닝 프로파일은 Xcode가 알아서 만들고 갱신한다(Xcode에 개발자 계정이 로그인돼 있어야 함).
set -euo pipefail
cd "${0:A:h}/.."
INSTALL=0
[[ "${1:-}" == "--install" ]] && INSTALL=1

# 아이콘: Support/AppIcon-source.png 이 바뀌었으면 Resources/AppIcon.icns 를 다시 만든다.
if [[ ! -f Resources/AppIcon.icns || Support/AppIcon-source.png -nt Resources/AppIcon.icns || scripts/make_icon.swift -nt Resources/AppIcon.icns ]]; then
  TMP=$(mktemp -d)
  swift scripts/make_icon.swift Support/AppIcon-source.png "$TMP/icon.png"
  mkdir -p "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -rf "$TMP"
fi

xcodebuild -project bookmac.xcodeproj -scheme "bookmac macOS" -configuration Release -destination "generic/platform=macOS" \
  -derivedDataPath build/DerivedData -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  -quiet build

APP=build/bookmac.app
rm -rf "$APP"
ditto build/DerivedData/Build/Products/Release/bookmac.app "$APP"
codesign --verify --strict "$APP"
echo "✅ $APP"

if (( INSTALL )); then
  rm -rf /Applications/bookmac.app
  ditto "$APP" /Applications/bookmac.app
  echo "✅ /Applications/bookmac.app"
fi
