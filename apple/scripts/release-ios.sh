#!/usr/bin/env bash
# iOS：testflight = 归档 → 导出并上传 App Store Connect；device = 开发构建并装到连接的真机。
# 手动签名：证书与描述文件由 provision.py 经 API 创建（Xcode 自动签名的 API 密钥管不了 App Group / iCloud 容器）。
# 描述文件全机一份：生成到最后一个签名步骤（归档导出、真机构建）持着签名锁（_lock.sh 规则 3），上传与安装不在锁里。
# testflight 打包前确认部署完成：apple/CloudKit/pending-production.txt 没有条目、CloudKit 生产结构不缺字段（ck-production.sh，Mac 发版也跑）；
# 门铃与实时活动中转打包前、归档后各核对一次（check_relay）。
# 上传后在这个提交上打 ios/<构建号> 标签并推到远端：release-mac.sh 据它核对发版顺序，也是这一版源码的唯一记号。
# 只发到内部测试组（等构建处理完、加进组才算发到：testflight.py internal）；给外部公测组要点名（testflight.py beta）：给陌生人的每一版都是一次选择，What to Test 每版照当次的提交写，送审要等处理完。
# testflight 只经 xc.sh release ios 运行：release-context.py 拿全机发布锁、给这次尝试一个新目录（CUEPAD_RELEASE_OUT），源码取自固定提交的快照。
# 前提：apple/App/Config/AGENTS.md 里的一次性前置。
set -euo pipefail
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPTS/../.." && pwd)"
APPLE_DIR="$REPO_DIR/apple"
DERIVED="$APPLE_DIR/.derived"
mode="${1:-}"
if [ "$mode" = testflight ]; then
  OUT="${CUEPAD_RELEASE_OUT:?只经 xc.sh release ios 运行}"
  source_commit="$(cat "$OUT/commit")"
  APPLE_DIR="$OUT/source/apple"
  DERIVED="$OUT/build"
fi
# shellcheck source=_signing.sh source-path=SCRIPTDIR
. "$SCRIPTS/_signing.sh"
# shellcheck source=_lock.sh source-path=SCRIPTDIR
. "$SCRIPTS/_lock.sh"
require_asc

provision="$APPLE_DIR/scripts/provision.py"

case "$mode" in
  testflight)
    pending="$(grep -Ev '^(#|[[:space:]]*$)' "$APPLE_DIR/CloudKit/pending-production.txt" || true)"
    [ -z "$pending" ] || { printf 'apple/CloudKit/pending-production.txt 里还有没部署到生产的，部署完删掉那几行再发 iOS 版：\n%s\n' "$pending" >&2; exit 1; }
    "$APPLE_DIR/scripts/ck-production.sh"
    check_relay
    signing_begin
    python3 "$provision" all
    # 版本由 release_versions 推出，命令行设置同时作用于 App 与扩展，两者一致
    read -ra versions <<<"$(release_versions)"
    archive="$(release_archive ios "${OUT##*/}" "${versions[@]}")"
    xcodebuild archive -project "$APPLE_DIR/CuePad.xcodeproj" -scheme CuePad -destination 'generic/platform=iOS' \
      -archivePath "$archive" -derivedDataPath "$DERIVED" "${versions[@]}" "${team_signing[@]}"
    check_relay "$archive/Products/Applications/CuePad.app/Info.plist"
    python3 "$provision" export-options ios "$OUT/export.plist"
    xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$OUT/export.plist" \
      -exportPath "$OUT/export"
    signing_end
    build_version="$(python3 "$SCRIPTS/release-context.py" seal "$OUT" "$archive" "${versions[@]}")"
    # 上传走 altool（xcodebuild 的 destination=upload 用 API 密钥时会报"账号凭据过期"）
    xcrun altool --upload-app -f "$OUT/export/CuePad.ipa" -t ios --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
    release_tag ios "$build_version" "$source_commit"
    echo "已上传 ${build_version}，等 App Store Connect 处理完加进内部测试组（处理到哪了：python3 apple/scripts/testflight.py builds）"
    python3 "$APPLE_DIR/scripts/testflight.py" group || {
      echo "IPA 已上传并标记来源；仅重试 python3 apple/scripts/testflight.py group，不要为分组重新上传 IPA" >&2
      exit 1
    }
    python3 "$APPLE_DIR/scripts/testflight.py" tidy || {
      echo "IPA 已上传并标记来源；旧构建没清成，仅重试 python3 apple/scripts/testflight.py tidy" >&2
      exit 1
    }
    python3 "$APPLE_DIR/scripts/testflight.py" internal "$build_version" || {
      echo "IPA 已上传并标记来源；内部测试组还拿不到它，仅重试 python3 apple/scripts/testflight.py internal ${build_version}" >&2
      exit 1
    }
    echo "要给公测组（外部测试者）：python3 apple/scripts/testflight.py beta ${build_version}（先列出它相对公测组上一版的提交，照着写 What to Test）；这一版抬了同步下界的，过审前主干的 Mac 发布拒发"
    ;;
  device)
    # 取第一台已连接的真机；未登记则登记，再刷新 Development 描述文件
    info="$(xcrun devicectl list devices --json-output /dev/stdout 2>/dev/null | python3 -c '
import json, sys
text = sys.stdin.read()
devices = json.loads(text[text.index("{"):])["result"]["devices"]
for d in devices:
    hw, conn = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("reality") == "physical" and conn.get("tunnelState") == "connected":
        print(d["identifier"], hw.get("udid", ""), d["deviceProperties"]["name"].replace(" ", "_")); break
')"
    [ -n "$info" ] || { echo "没有连接的 iPhone/iPad（数据线连接并信任这台 Mac；开发者模式需已开启）" >&2; exit 1; }
    read -r device_id udid name <<<"$info"
    signing_begin
    python3 "$provision" device "$udid" "${name//_/ }" # 已登记则跳过
    python3 "$provision" identity development
    python3 "$provision" profiles
    xcodebuild build -project "$APPLE_DIR/CuePad.xcodeproj" -scheme CuePad -configuration Debug \
      -destination "id=$udid" -derivedDataPath "$DERIVED" "${team_signing[@]}"
    signing_end
    app="$DERIVED/Build/Products/Debug-iphoneos/CuePad.app"
    xcrun devicectl device install app --device "$device_id" "$app"
    xcrun devicectl device process launch --device "$device_id" "$CUEPAD_APP_ID"
    ;;
  *) echo "用法：$0 <testflight|device>" >&2; exit 2 ;;
esac
