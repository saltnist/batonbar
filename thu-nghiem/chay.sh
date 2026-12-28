#!/bin/bash
# Build bản thử vào thư mục tạm rồi chạy mọi bộ thử song song, khoảng 1 đến 2 phút. Không đụng Notchy đang chạy, cài đặt thật hay clipboard thật.
set -u
cd "$(dirname "$0")/.."; G="$PWD"; T=$(mktemp -d /private/tmp/nt.XXXX); M="-swift-version 5 -target arm64-apple-macos14.0"
swiftc -D DEBUG -Onone $M Sources/App/*.swift -o "$T/Thu" 2>"$T/loi1" & swiftc -O $M Sources/Shared/*.swift Sources/Hook/*.swift -o "$T/claude-hook" 2>"$T/loi2" &
swiftc -O $M Sources/Shared/*.swift Sources/Ctl/*.swift -o "$T/notch-ctl" 2>"$T/loi3" & clang thu-nghiem/claude-gia.c -o "$T/claude" 2>"$T/loi4" & wait
for f in Thu claude-hook notch-ctl claude; do [ -x "$T/$f" ] || { grep -h error: "$T"/loi*; echo "Không biên dịch được $f"; exit 1; }; done
cp thu-nghiem/*.py sidecar/notchy-gui-phieu/gui-phieu.sh "$T"; cd "$T"
for x in A B C D E CX AG; do
  BID="local.notchy.t$$.$x"
  R=Thu$x.app/Contents; mkdir -p $R/MacOS $R/Resources; cp Thu $R/MacOS/; cp "$G"/Resources/*.py notch-ctl $R/Resources/; cp claude-hook $R/Resources/notchy-hook
  echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>'$BID'</string><key>CFBundleName</key><string>Thu</string><key>CFBundleExecutable</key><string>Thu</string><key>LSUIElement</key><true/></dict></plist>' > $R/Info.plist
  codesign --force -s - Thu$x.app 2>/dev/null; defaults delete "$BID" 2>/dev/null
  case $x in
    CX|AG) perl -e 'alarm 80; exec @ARGV' env NOTCHY_TEST_BID="$BID" python3 codex-va-ag.py $x > r$x.txt 2>&1 & ;;
    *) perl -e 'alarm 80; exec @ARGV' env NOTCHY_TEST_BID="$BID" python3 duong-di.py $x > r$x.txt 2>&1 & ;;
  esac
done
perl -e 'alarm 60; exec @ARGV' python3 tien-trinh-cho.py > rT.txt 2>&1 & wait
cat r*.txt | grep -v 'bộ nhớ\|câu nhận'; echo "ĐẠT $(cat r*.txt | grep -c '^ĐẠT') / 62, HỎNG $(cat r*.txt | grep -c '^HỎNG')"
pkill -f "$T/"; for x in A B C D E CX AG; do defaults delete "local.notchy.t$$.$x" 2>/dev/null; done; rm -rf "$T"
