#!/bin/bash
#
# build_macos.command — 清理 → flutter build macos --release → 清理
#
# 用法：
#   双击运行（Finder 里直接打开这个文件），或在终端执行 ./build_macos.command
#
# 做的事：
#   1) flutter clean          把上一轮的 build/、.dart_tool/、macOS ephemeral 全部清掉
#   2) flutter pub get        重新拉依赖
#   3) flutter build macos --release
#   4) 把 release 产物拷到 dist/server_hub.app（再清理会把 build/ 删掉，所以先搬走）
#   5) flutter clean          清掉中间产物，只留 dist/
#
# 产物：dist/server_hub.app     （dist/ 已在 .gitignore 里，不会进版本库）
# 日志：build_macos.log         （失败时脚本会把最后 40 行打出来）

set -euo pipefail

cd "$(dirname "$0")"
ROOT="$PWD"
APP_NAME="server_hub"
DIST="$ROOT/dist"
LOG="$ROOT/build_macos.log"

# ---- Flutter 环境 -----------------------------------------------------------
# 本机固定用这个 SDK；换机器时 export FLUTTER_ROOT=... 覆盖，或让 PATH 里已有 flutter
FLUTTER_ROOT="${FLUTTER_ROOT:-/Users/mir002/liuyang/flutter_3.38.6}"
if [[ -x "$FLUTTER_ROOT/bin/flutter" ]]; then
  export PATH="$FLUTTER_ROOT/bin:$PATH"
fi
if ! command -v flutter >/dev/null 2>&1; then
  echo "找不到 flutter。请把 FLUTTER_ROOT 指向 Flutter SDK 目录，或把 flutter 放进 PATH。" >&2
  exit 1
fi

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() {
  echo >&2
  echo "构建失败，日志尾部（完整日志：$LOG）：" >&2
  tail -n 40 "$LOG" >&2 || true
  exit 1
}

: >"$LOG"
START=$(date +%s)
{
  echo "flutter: $(command -v flutter)"
  flutter --version | head -n 1
} | tee -a "$LOG"

# ---- 1. 清理 ----------------------------------------------------------------
step "1/5 flutter clean（清掉上一轮产物）"
flutter clean 2>&1 | tee -a "$LOG" || fail

# ---- 2. 依赖 ----------------------------------------------------------------
step "2/5 flutter pub get"
flutter pub get 2>&1 | tee -a "$LOG" || fail

# ---- 3. release 构建 --------------------------------------------------------
step "3/5 flutter build macos --release"
flutter build macos --release 2>&1 | tee -a "$LOG" || fail

BUILT="$ROOT/build/macos/Build/Products/Release/$APP_NAME.app"
if [[ ! -d "$BUILT" ]]; then
  echo "构建结束但没找到产物：$BUILT" >&2
  fail
fi

# ---- 4. 搬产物到 dist/ ------------------------------------------------------
step "4/5 拷贝产物到 dist/"
rm -rf "$DIST/$APP_NAME.app"
mkdir -p "$DIST"
# ditto 保留符号链接、权限和签名附属信息，比 cp -R 更适合 .app
ditto "$BUILT" "$DIST/$APP_NAME.app"
codesign --verify --deep --strict "$DIST/$APP_NAME.app" 2>/dev/null \
  && echo "签名校验：通过（ad-hoc）" | tee -a "$LOG" \
  || echo "签名校验：跳过/失败（本地 ad-hoc 包属正常）" | tee -a "$LOG"

# ---- 5. 再清理 --------------------------------------------------------------
step "5/5 flutter clean（清掉中间产物，只留 dist/）"
flutter clean 2>&1 | tee -a "$LOG" || fail

# ---- 汇总 -------------------------------------------------------------------
ELAPSED=$(( $(date +%s) - START ))
VER=$(grep -m1 '^version:' pubspec.yaml | awk '{print $2}')
SIZE=$(du -sh "$DIST/$APP_NAME.app" | awk '{print $1}')
BUILD_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' \
  "$DIST/$APP_NAME.app/Contents/Info.plist" 2>/dev/null || echo '?')

printf '\n\033[1;32m构建完成\033[0m\n'
printf '  版本      %s (CFBundleVersion %s)\n' "$VER" "$BUILD_VER"
printf '  产物      %s\n' "$DIST/$APP_NAME.app"
printf '  体积      %s\n' "$SIZE"
printf '  耗时      %ss\n' "$ELAPSED"
printf '  日志      %s\n' "$LOG"
printf '\n运行：open "%s"\n\n' "$DIST/$APP_NAME.app"

# 双击运行时窗口不要一闪而过；脚本化调用时设 NO_PAUSE=1 跳过
if [[ -t 0 && "${NO_PAUSE:-}" != "1" ]]; then
  read -n 1 -s -r -p "按任意键关闭窗口…"
  echo
fi
