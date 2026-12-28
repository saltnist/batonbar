#!/bin/bash
# Build bản thử vào thư mục tạm rồi chạy mọi bộ thử song song, khoảng 1 đến 2 phút. Không đụng BatonBar đang chạy, cài đặt thật hay clipboard thật.
set -u
cd "$(dirname "$0")/.."; G="$PWD"; T=$(mktemp -d /private/tmp/nt.XXXX); M="-swift-version 5 -target arm64-apple-macos14.0"
swiftc -D DEBUG -Onone $M Sources/App/*.swift -o "$T/Thu" 2>"$T/loi1" & swiftc -O $M Sources/Shared/*.swift Sources/Hook/*.swift -o "$T/claude-hook" 2>"$T/loi2" &
swiftc -O $M Sources/Shared/*.swift Sources/Ctl/*.swift -o "$T/batonbar-ctl" 2>"$T/loi3" & clang thu-nghiem/claude-gia.c -o "$T/claude" 2>"$T/loi4" & wait
for f in Thu claude-hook batonbar-ctl claude; do [ -x "$T/$f" ] || { grep -h error: "$T"/loi*; echo "Không biên dịch được $f"; exit 1; }; done
cp thu-nghiem/*.py sidecar/batonbar-gui-phieu/gui-phieu.sh "$T"; cd "$T"
for x in A B C D E CX AG; do
  BID="io.github.saltnist.batonbar.t$$.$x"
  R=Thu$x.app/Contents; mkdir -p $R/MacOS $R/Resources; cp Thu $R/MacOS/; cp "$G"/Resources/*.py batonbar-ctl $R/Resources/; cp claude-hook $R/Resources/batonbar-hook
  echo '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>'$BID'</string><key>CFBundleName</key><string>Thu</string><key>CFBundleExecutable</key><string>Thu</string><key>LSUIElement</key><true/></dict></plist>' > $R/Info.plist
  codesign --force -s - Thu$x.app 2>/dev/null; defaults delete "$BID" 2>/dev/null
  case $x in
    CX|AG) perl -e 'alarm 80; exec @ARGV' env BATONBAR_TEST_BID="$BID" python3 codex-va-ag.py $x > r$x.txt 2>&1 & ;;
    *) perl -e 'alarm 80; exec @ARGV' env BATONBAR_TEST_BID="$BID" python3 duong-di.py $x > r$x.txt 2>&1 & ;;
  esac
done
perl -e 'alarm 60; exec @ARGV' python3 tien-trinh-cho.py > rT.txt 2>&1 &
python3 - "$G" "$T" > rS.txt 2>&1 <<'PY' &
import os, re, subprocess, sys, time
G, T = sys.argv[1], sys.argv[2]
files = ["Sources/App/Helpers.swift", "Sources/Hook/Wait.swift", "Sources/Shared/Client.swift"]
names = [re.findall(r'/Library/Application Support/([^/"\\]+)', open(os.path.join(G, f)).read()) for f in files]
ok = all(len(n) == 1 for n in names) and len({n[0] for n in names}) == 1
print(("ĐẠT " if ok else "HỎNG") + " thư mục dữ liệu đồng nhất ở app, hook và ctl", "" if ok else str(names))

# Kiểm tra bản Release: không chứa hay chạy BATONBAR_RENDER_CMD, và ký được Hardened Runtime
rel_bin = os.path.join(T, "RelBin")
r_build = subprocess.run(["swiftc", "-O", "-swift-version", "5", "-target", "arm64-apple-macos14.0",
                          *[os.path.join(G, "Sources/App", f) for f in sorted(os.listdir(os.path.join(G, "Sources/App"))) if f.endswith(".swift")],
                          "-o", rel_bin], capture_output=True, text=True)
ok_rel = r_build.returncode == 0 and b"BATONBAR_RENDER_CMD" not in open(rel_bin, "rb").read()
# Kiểm tra thực thi: bản Release bỏ qua BATONBAR_RENDER_CMD, còn bản DEBUG vẫn chạy được
probe_py = os.path.join(T, "render-probe.py")
open(probe_py, "w").write("import os\nopen(os.environ['PROBE_OUT'], 'w').write('ran')\n")
rel_app = os.path.join(T, "Rel.app")
os.makedirs(rel_app + "/Contents/MacOS"); os.makedirs(rel_app + "/Contents/Resources")
subprocess.run(["cp", rel_bin, rel_app + "/Contents/MacOS/Rel"], check=True)
subprocess.run(["cp", os.path.join(T, "claude-hook"), rel_app + "/Contents/Resources/batonbar-hook"], check=True)
subprocess.run(["cp", os.path.join(T, "batonbar-ctl"), rel_app + "/Contents/Resources/batonbar-ctl"], check=True)
open(rel_app + "/Contents/Info.plist", "w").write('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.saltnist.batonbar.trel</string><key>CFBundleName</key><string>Rel</string><key>CFBundleExecutable</key><string>Rel</string><key>LSUIElement</key><true/></dict></plist>')
subprocess.run(["codesign", "--force", "--options", "runtime", "-s", "-", rel_app + "/Contents/Resources/batonbar-hook", rel_app + "/Contents/Resources/batonbar-ctl"], check=True, capture_output=True)
subprocess.run(["codesign", "--force", "--options", "runtime", "-s", "-", rel_app], check=True, capture_output=True)
cs_out = [subprocess.run(["codesign", "-dv", p], capture_output=True, text=True).stderr for p in (rel_app, rel_app + "/Contents/Resources/batonbar-hook", rel_app + "/Contents/Resources/batonbar-ctl")]
ok_rt = all("runtime" in s for s in cs_out)
print(("ĐẠT " if ok_rt else "HỎNG") + " Hardened Runtime được bật cho app, hook và ctl", "" if ok_rt else str(cs_out))

rh = os.path.join(T, "RH"); os.makedirs(rh)
rel_mark = os.path.join(T, "rel-ran")
p_rel = subprocess.Popen([rel_app + "/Contents/MacOS/Rel"], env={
    "CFFIXED_USER_HOME": rh, "HOME": rh, "BATONBAR_SOCKET": rh + "/h.sock",
    "BATONBAR_NOTES": rh + "/n.md", "BATONBAR_DOWNLOADS": rh,
    "BATONBAR_RENDER_CMD": probe_py, "PROBE_OUT": rel_mark, "PATH": "/usr/bin:/bin",
}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(2.5); p_rel.kill(); p_rel.wait()
print(("ĐẠT " if (ok_rel and not os.path.exists(rel_mark)) else "HỎNG") + " bản Release bỏ qua BATONBAR_RENDER_CMD", "" if ok_rel else r_build.stderr[:200])

dh = os.path.join(T, "DH"); os.makedirs(dh)
dbg_mark = os.path.join(T, "dbg-ran")
p_dbg = subprocess.Popen([os.path.join(T, "ThuA.app/Contents/MacOS/Thu")], env={
    "CFFIXED_USER_HOME": dh, "HOME": dh, "BATONBAR_SOCKET": dh + "/h.sock",
    "BATONBAR_NOTES": dh + "/n.md", "BATONBAR_DOWNLOADS": dh,
    "BATONBAR_RENDER_CMD": probe_py, "PROBE_OUT": dbg_mark, "PATH": "/usr/bin:/bin",
}, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
t0 = time.time()
while time.time() - t0 < 5 and not os.path.exists(dbg_mark): time.sleep(0.1)
p_dbg.kill(); p_dbg.wait()
print(("ĐẠT " if os.path.exists(dbg_mark) else "HỎNG") + " bản DEBUG vẫn chạy được BATONBAR_RENDER_CMD")
PY
wait
cat r*.txt | grep -v 'bộ nhớ\|câu nhận'; echo "ĐẠT $(cat r*.txt | grep -c '^ĐẠT') / 78, HỎNG $(cat r*.txt | grep -c '^HỎNG')"
pkill -f "$T/"; for x in A B C D E CX AG; do defaults delete "io.github.saltnist.batonbar.t$$.$x" 2>/dev/null; done; defaults delete io.github.saltnist.batonbar.trel 2>/dev/null; rm -rf "$T"
