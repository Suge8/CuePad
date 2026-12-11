#!/usr/bin/env bash
# Sparkle 自动更新的发布侧：EdDSA 密钥（专用钥匙串，不入库）、appcast 生成与签名校验。
# 用法：sparkle.sh key                          确保密钥存在，打印公钥（SUPublicEDKey）
#       sparkle.sh appcast <beta|release> <zip> <下载地址前缀> [更新说明.md]
#                                                在 zip 旁生成只含这一版的 appcast.xml（enclosure = 前缀 + zip 文件名），打印其路径；给了更新说明就嵌进去（Markdown，Sparkle 的更新窗显示）。
#                                                beta 是测试通道的条目（sparkle:channel，只给开了测试版的 Mac）；release 是正式条目，分批推送（phased rollout）
#       sparkle.sh verify <zip> <appcast.xml>    用 appcast 里下载这个 zip 的那条的 EdDSA 签名校验 zip
# 只发完整包，不做增量。
set -euo pipefail
APPLE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
KEY_SERVICE=cuepad-sparkle-ed25519
TOOLS="$HOME/.appstoreconnect/sparkle"

# 命令行工具随 Sparkle 的二进制发布包分发；版本与校验和只在 Vendor/Sparkle/Package.swift 里写一份
tools() {
  local package="$APPLE_DIR/Vendor/Sparkle/Package.swift"
  local url checksum dir
  url="$(sed -n 's/.*url: "\([^"]*\)".*/\1/p' "$package")"
  checksum="$(sed -n 's/.*checksum: "\([^"]*\)".*/\1/p' "$package")"
  dir="$TOOLS/$checksum"
  if [ ! -x "$dir/bin/generate_appcast" ]; then
    mkdir -p "$dir"
    curl -fsSL -o "$dir/sparkle.zip" "$url"
    [ "$(shasum -a 256 "$dir/sparkle.zip" | cut -d' ' -f1)" = "$checksum" ] || { echo "Sparkle 发布包校验和不符" >&2; rm -f "$dir/sparkle.zip"; exit 1; }
    unzip -q -o "$dir/sparkle.zip" -d "$dir"
  fi
  echo "$dir/bin"
}

unlock() { KEYCHAIN="$(python3 "$APPLE_DIR/scripts/provision.py" unlock)"; }

private_key() { security find-generic-password -s "$KEY_SERVICE" -a sparkle -w "$KEYCHAIN" 2>/dev/null; }

ensure_key() {
  unlock
  if ! private_key >/dev/null; then
    local generated seed
    generated="$(swift "$APPLE_DIR/scripts/sparkle-key.swift" generate)"
    seed="$(head -1 <<<"$generated")"
    security add-generic-password -s "$KEY_SERVICE" -a sparkle -w "$seed" -T /usr/bin/security "$KEYCHAIN"
    echo "已生成 EdDSA 密钥并存入专用钥匙串" >&2
  fi
  private_key | swift "$APPLE_DIR/scripts/sparkle-key.swift" public
}

case "${1:-}" in
  key) ensure_key ;;
  appcast)
    usage="用法：sparkle.sh appcast <beta|release> <zip> <下载地址前缀> [更新说明.md]"
    # 测试通道的名字 beta 与 App 的 allowedChannels（SparkleUpdater.swift）是同一个。
    # 正式版分批推送：Sparkle 给每台 Mac 一个固定批次（共 7 批），第 n 批在 pubDate 后 n 天才看得到，6 天后全部。
    # 只有后台检查分批，App 里点"检查更新"也是后台检查（UpdateService.check）；只有 Sparkle 自己的更新窗不等
    case "${2:-}" in
      beta) kind=(--channel beta) ;;
      release) kind=(--phased-rollout-interval 86400) ;;
      *) echo "$usage" >&2; exit 2 ;;
    esac
    zip="${3:?$usage}"
    prefix="${4:?$usage}"
    ensure_key >/dev/null
    bin="$(tools)"
    # generate_appcast 收录目录里的全部安装包并沿用已有的 appcast.xml：给它一个只有这个 zip 的新目录。
    # 更新说明按它的约定放在旁边、与 zip 同名（.md）；--embed-release-notes 让 Markdown 也嵌进 appcast，不另传一个文件
    feed="$(mktemp -d)"
    cp "$zip" "$feed/"
    [ -z "${5:-}" ] || cp "$5" "$feed/$(basename "${zip%.zip}").md"
    private_key | "$bin/generate_appcast" --ed-key-file - "${kind[@]}" --download-url-prefix "$prefix" --embed-release-notes --link "https://cue-pad.com" "$feed" >&2
    appcast="$(dirname "$zip")/appcast.xml"
    mv "$feed/appcast.xml" "$appcast"
    rm -rf "$feed"
    echo "$appcast"
    ;;
  verify)
    zip="${2:?用法：sparkle.sh verify <zip> <appcast.xml>}"
    appcast="${3:?用法：sparkle.sh verify <zip> <appcast.xml>}"
    signature="$(python3 "$APPLE_DIR/scripts/appcast.py" signature "$appcast" "$(basename "$zip")")"
    unlock
    bin="$(tools)"
    private_key | "$bin/sign_update" --verify --ed-key-file - "$zip" "$signature"
    ;;
  *) echo "用法：$0 <key | appcast <beta|release> <zip> <下载地址前缀> [更新说明.md] | verify <zip> <appcast.xml>>" >&2; exit 2 ;;
esac
