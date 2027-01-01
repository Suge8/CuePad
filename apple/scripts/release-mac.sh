#!/usr/bin/env bash
# Mac 版的候选（xc.sh release mac [提交]，主干上 swift.yml 的 package 与测试同时跑）：
#     归档（带正式版标记，只编 Apple 芯片的：generate_appcast 照包里的架构给条目写 hardwareRequirements，Intel 的 Mac 看不到这一版）→ Developer ID 导出 → 核对身份、标记与资料库位置 → 公证 → 装订 → zip → 测试版条目与更新说明，放进 apple/.derived/release/mac
#   要 Mac、要钥匙串的活都在这一步做完，什么都不发、不打标签。那一遍全绿后 release-beta.sh 把它原样发到测试通道，转正（release-promote.sh）还是这个文件：包只打一次。
#   线上那一版以来没动过 apple/（文档、落地页）的不留候选。
# 打包前先核对生产环境的 CloudKit 结构（ck-production.sh），缺字段就不打；待部署清单只拦 iOS（release-ios.sh）。
# 更新说明是线上那一版以来合进主干的 PR（release-notes.py prs），appcast 里嵌的与 Release 正文同一份；没有用户感得到的 PR 时是空文件，appcast 不嵌、正文不加。
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=_release_mac.sh source-path=SCRIPTDIR
. "$SCRIPTS/_release_mac.sh"
candidate="$REPO_DIR/apple/.derived/release/mac"
rm -rf "$candidate"

live_release
# 看历史里动没动过，不比内容：合了又撤的，内容与线上一样，可坏的那一版也许正在发出去，撤回的这一版得跟着发
if [ -z "$(git -C "$REPO_DIR" log --full-history --format=%h -1 "$live_commit..$source_commit" -- apple)" ]; then
  echo "线上的 mac/$live 以来没动过 apple/，没有要打包的"
  exit 0
fi
"$APPLE_DIR/scripts/ck-production.sh"

# Developer ID 证书在专用钥匙串里；描述文件（含 iCloud）由 API 创建并安装。
# 手动签名：Xcode 的自动签名用 API 密钥时管不了 iCloud 容器，工程的 Release 配置已指定证书与描述文件名。
# 描述文件全机一份，生成到导出完持着签名锁（_lock.sh 规则 3），公证不在锁里
signing_begin
python3 "$APPLE_DIR/scripts/provision.py" unlock
python3 "$APPLE_DIR/scripts/provision.py" developer-id
read -ra versions <<<"$(release_versions "$source_commit")"
archive="$OUT/CuePad.xcarchive"
xcodebuild archive -project "$APPLE_DIR/CuePad.xcodeproj" -scheme CuePad -destination 'generic/platform=macOS' \
  -archivePath "$archive" -derivedDataPath "$OUT/build" "${versions[@]}" "${team_signing[@]}" CUEPAD_RELEASE=YES ARCHS=arm64
python3 "$APPLE_DIR/scripts/provision.py" export-options mac "$OUT/export.plist"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export"
signing_end
build="$(python3 "$SCRIPTS/release-context.py" seal "$OUT" "$archive" "${versions[@]}")"

app="$OUT/export/CuePad.app"
check_relay "$app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$app"
# 正式版标记（Signing.xcconfig 的 CUEPAD_RELEASE）：包里是 YES，包里的命令行在空家目录下找的是正式资料库 CuePad/Library、不是开发库 CuePad Dev。
# 少了它，装上的正式版会去开开发库，用户看到的是空库
[ "$(plist CuePadRelease)" = YES ] || { echo "包里的 CuePadRelease 不是 YES" >&2; exit 1; }
probe_home="$(mktemp -d)"
probe="$(HOME="$probe_home" CFFIXED_USER_HOME="$probe_home" "$app/Contents/Helpers/cuepad" project list 2>&1 || true)"
rm -rf "$probe_home"
grep -qF "/Library/Application Support/CuePad/Library/cuepad.db" <<<"$probe" || { echo "包里的命令行没去找正式资料库：$probe" >&2; exit 1; }

ditto -c -k --keepParent "$app" "$OUT/notarize.zip"
submission="$(xcrun notarytool submit "$OUT/notarize.zip" --wait "${notary[@]}")"
echo "$submission"
# --wait 在公证被拒时退出码也是 0，必须看状态
if ! grep -q "status: Accepted" <<<"$submission"; then
  xcrun notarytool log "$(sed -n 's/^ *id: //p' <<<"$submission" | head -1)" "${notary[@]}" >&2
  echo "公证未通过" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

mkdir -p "$candidate"
update="$candidate/$ASSET-$build.zip"
ditto -c -k --keepParent "$app" "$update"
# 在云端打的归档随 runner 消失，真机崩溃的栈靠这份还原（diag_report.py 的 dsyms）
ditto -c -k --keepParent "$archive/dSYMs" "$candidate/$ASSET-$build-dSYMs.zip"
live_release # 打包这段时间里，前一遍多半已经发出去了：说明从它之后写起
(cd "$REPO_DIR" && python3 "$APPLE_DIR/scripts/release-notes.py" prs "$live_commit" "$source_commit") >"$candidate/notes.md"
embed=(); [ ! -s "$candidate/notes.md" ] || embed=("$candidate/notes.md")
"$APPLE_DIR/scripts/sparkle.sh" appcast beta "$update" "$DOWNLOAD/$BETA/" ${embed[@]+"${embed[@]}"} >/dev/null
mv "$candidate/appcast.xml" "$candidate/item.xml"
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$candidate/item.xml"
echo "候选：$(plist CFBundleShortVersionString)（${build}），在 $candidate"
