#!/bin/bash
# 用法：Scripts/build.sh           编译到 dist/
#       Scripts/build.sh --install 编译后安装到 /Applications 并打开
# 有签名证书时可设置 SIGN_IDENTITY，默认用本机临时签名。
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(uname)" = Darwin ] || { echo "只能在 Mac 上编译 app 和小组件"; exit 1; }

# 同时支持 Apple 芯片和 Intel；不带调试信息，也不把本机路径写进成品。
flags=(-c release --arch arm64 --arch x86_64 -Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
swift build "${flags[@]}" --product TokenMonitor
swift build "${flags[@]}" --product TokenMonitorWidget
bin="$(swift build "${flags[@]}" --show-bin-path)"
app="dist/Token Monitor.app"
appex="$app/Contents/PlugIns/TokenMonitorWidget.appex"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$appex/Contents/MacOS"
cp "$bin/TokenMonitor" "$app/Contents/MacOS/"
cp Resources/App-Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# 小组件在沙盒里，用自己包里的一份图标。
for target in "$app" "$appex"; do
  mkdir -p "$target/Contents/Resources/Icons"
  cp Resources/Icons/*.svg Resources/Icons/LICENSE.txt "$target/Contents/Resources/Icons/"
done
cp "$bin/TokenMonitorWidget" "$appex/Contents/MacOS/"
cp Resources/Widget-Info.plist "$appex/Contents/Info.plist"

strip -S -x "$app/Contents/MacOS/TokenMonitor" "$appex/Contents/MacOS/TokenMonitorWidget"
for file in "$app/Contents/MacOS/TokenMonitor" "$appex/Contents/MacOS/TokenMonitorWidget"; do
  # 成品会公开，里面不能有用户名或主目录。
  if strings -a - "$file" | grep -qE "/Users/|/home/" || strings -a - "$file" | grep -qF "$HOME"; then echo "成品里有本机路径：$file"; exit 1; fi
done

sign="${SIGN_IDENTITY:--}"
# 先签小组件再签 app；小组件必须带沙盒权限，否则系统不加载。
codesign --force --sign "$sign" --entitlements Resources/Widget.entitlements "$appex"
codesign --force --sign "$sign" "$app"
codesign --verify --deep --strict "$app"
echo "已生成 $app"

if [ "${1:-}" = "--install" ]; then
  target="/Applications/Token Monitor.app"
  widget="$target/Contents/PlugIns/TokenMonitorWidget.appex/Contents/MacOS/TokenMonitorWidget"
  # 只列出完整路径一字不差的进程，不会碰到别的 app 或别处的副本。
  pids_of() { ps -axww -o pid=,comm= | WANTED="$1" awk '{ pid = $1; sub(/^ *[0-9]+ +/, ""); if ($0 == ENVIRON["WANTED"]) print pid }'; }
  exe="$target/Contents/MacOS/TokenMonitor"
  # 旧版没退出时 open 只会切到旧进程，所以要等它真正结束。
  pkill -f "^$exe\$" 2>/dev/null || true
  for _ in $(seq 20); do pgrep -f "^$exe\$" >/dev/null || break; sleep 0.25; done
  # 旧版小组件也要在换文件之前退出。装好新版后系统会马上来登记小组件，
  # 如果回答它的还是旧进程，登记的内容就和新版对不上，桌面上会一片空白。
  stop_widget() {
    for pid in $(pids_of "$widget"); do kill -TERM "$pid" 2>/dev/null || true; done
    for _ in $(seq 20); do [ -z "$(pids_of "$widget")" ] && return; sleep 0.25; done
    echo "旧版小组件没有退出，请注销再登录后重新安装。"; exit 1
  }
  stop_widget
  rm -rf "$target"
  (stop_widget) || true # 删除旧文件前的一瞬间，系统可能又启动过它
  ditto "$app" "$target"
  # dist 里的副本会让系统把同一个小组件登记两次，安装后去掉。
  lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$lsregister" -u "$PWD/$app" 2>/dev/null || true
  rm -rf "$app"
  "$lsregister" -f "$target"
  open "$target"
  echo "已安装并打开。右键桌面，选「编辑小组件」，搜索 Token Monitor。"
fi
