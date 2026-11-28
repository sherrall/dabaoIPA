#!/usr/bin/env bash
#
#  build_ipa.sh —— 伪签名 IPA 构建（TrollStore 分发，架构 §6 / 规格第 10 章）
#
#  流程：xcodegen → xcodebuild archive（CODE_SIGNING_ALLOWED=NO）
#        → 逐层对 .app / 每个 .appex 二进制做 ldid -S
#        → 打 IPA
#
#  前置：
#    - macOS + Xcode 15+
#    - brew install xcodegen ldid
#
#  用法：
#    ./build_ipa.sh                 # 默认 Release
#    CONFIG=Debug ./build_ipa.sh
#
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

PROJECT="Helpe.xcodeproj"
SCHEME="Helpe"
CONFIG="${CONFIG:-Release}"
BUILD_DIR="$ROOT_DIR/build"
ARCHIVE_PATH="$BUILD_DIR/Helpe.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
IPA_NAME="${IPA_NAME:-Helpe.ipa}"

echo "==> [1/6] 生成工程（xcodegen）"
command -v xcodegen >/dev/null 2>&1 || { echo "缺少 xcodegen：brew install xcodegen"; exit 1; }
xcodegen generate --spec project.yml

echo "==> [2/6] 归档（CODE_SIGNING_ALLOWED=NO）"
rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR"
mkdir -p "$BUILD_DIR"
xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  | tee "$BUILD_DIR/xcodebuild-archive.log"

APP_PATH="$ARCHIVE_PATH/Products/Applications/Helpe.app"
[ -d "$APP_PATH" ] || { echo "归档里找不到 Helpe.app：$APP_PATH"; exit 1; }

echo "==> [3/6] 检查扩展是否被嵌入"
PLUGINS_DIR="$APP_PATH/PlugIns"
if [ -d "$PLUGINS_DIR" ]; then
  ls -1 "$PLUGINS_DIR"
else
  echo "⚠️ PlugIns 目录不存在 —— 扩展没被 Embed，屏蔽功能一定失效，请检查 project.yml"
  exit 1
fi

echo "==> [4/6] 伪签名（ldid -S，逐层）"
command -v ldid >/dev/null 2>&1 || { echo "缺少 ldid：brew install ldid"; exit 1; }

# ldid 会保留已有的 entitlements；这里显式再挂一次，避免 archive 阶段被清空
ldid -S"$ROOT_DIR/Helpe/Resources/Helpe.entitlements" "$APP_PATH/Helpe"

if [ -d "$PLUGINS_DIR" ]; then
  for appex in "$PLUGINS_DIR"/*.appex; do
    [ -d "$appex" ] || continue
    BIN_NAME="$(basename "$appex" .appex)"
    ENTITLEMENTS=""
    case "$BIN_NAME" in
      MonitorExtension)      ENTITLEMENTS="$ROOT_DIR/MonitorExtension/MonitorExtension.entitlements" ;;
      ShieldConfigExtension) ENTITLEMENTS="$ROOT_DIR/ShieldConfigExtension/ShieldConfigExtension.entitlements" ;;
      ShieldActionExtension) ENTITLEMENTS="$ROOT_DIR/ShieldActionExtension/ShieldActionExtension.entitlements" ;;
    esac
    if [ -n "$ENTITLEMENTS" ] && [ -f "$ENTITLEMENTS" ]; then
      ldid -S"$ENTITLEMENTS" "$appex/$BIN_NAME"
    else
      ldid -S "$appex/$BIN_NAME"
    fi
    echo "    signed: $BIN_NAME"
  done
fi

echo "==> [5/6] 组装 IPA"
rm -rf "$EXPORT_DIR"
mkdir -p "$EXPORT_DIR/Payload"
cp -R "$APP_PATH" "$EXPORT_DIR/Payload/"
( cd "$EXPORT_DIR" && zip -qry "$ROOT_DIR/$IPA_NAME" Payload )

echo "==> [6/6] 完成"
echo "产物：$ROOT_DIR/$IPA_NAME"
echo "大小：$(du -h "$ROOT_DIR/$IPA_NAME" | cut -f1)"
echo
echo "⚠️ Phase 0 真机验证（不通就得改方案）："
echo "   V1 family-controls 伪签名后是否被保留、AuthorizationCenter 能否返回 approved"
echo "   V2 containerURL(forSecurityApplicationGroupIdentifier:) 是否非 nil"
echo "   V3 ShieldConfig/ShieldAction 扩展能否读到 App Group 文件"
echo "   V4 intervalStart 落在过去时系统是拒绝还是立即回调"
echo "   V5 App 被杀后扩展是否仍被唤醒"
