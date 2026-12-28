#!/bin/bash
# Tạo build/Notchy.app. Chỉ cần Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/moi/Notchy.app   # làm xong mới thay bản cũ, để app đang chạy không bị tắt lâu
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/App/*.swift -o "$APP/Contents/MacOS/Notchy"
for tool in Hook:notchy-hook Ctl:notch-ctl; do
  swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Shared/*.swift Sources/${tool%%:*}/*.swift -o "$APP/Contents/Resources/${tool##*:}" &
done
wait
cp Resources/*.py Resources/Notchy.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<!-- Đừng đổi mã này: macOS sẽ đòi cấp lại quyền và mất cài đặt. -->
<key>CFBundleIdentifier</key><string>local.notchy</string>
<key>CFBundleName</key><string>Notchy</string>
<key>CFBundleIconFile</key><string>Notchy</string>
<key>CFBundleExecutable</key><string>Notchy</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.9</string>
<key>CFBundleVersion</key><string>10</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleDevelopmentRegion</key><string>vi</string>
<key>CFBundleLocalizations</key><array><string>vi</string></array>
<key>LSUIElement</key><true/>
</dict></plist>
P
# Chữ ký cố định giúp macOS giữ quyền đã cấp sau mỗi lần build. Không có chứng chỉ thì ký tạm như cũ.
SIGN=$(security find-identity -p codesigning | awk '/"Notchy Local Signing"/{print $2; exit}')
[ -n "$SIGN" ] || { SIGN=-; echo "Không thấy chứng chỉ Notchy Local Signing, ký tạm: phải cấp lại quyền."; }
codesign --force -s "$SIGN" "$APP/Contents/Resources/notchy-hook" "$APP/Contents/Resources/notch-ctl"
codesign --force -s "$SIGN" "$APP"
rm -rf build/Notchy.app && mv "$APP" build/Notchy.app && rmdir build/moi
echo "Xong: $PWD/build/Notchy.app"
