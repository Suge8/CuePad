#!/usr/bin/env bash
# 发到测试通道（xc.sh release beta；每次合并后 land.py 自己发）：把门里编好的包（$OUT 里的归档，release.py 备的）换上正式签名、公证、装订，
#     打 mac/<构建号> 标签 → 传进预发布 Release $BETA → 更新源里换掉测试版那一条，正式那条原样不动
#   只有开了测试版的 Mac 收到（SparkleUpdater 的 allowedChannels）。包只打一次：转正（release-promote.sh）还是这个文件。
# 标签指向打包的那个提交，是这一版源码的唯一记号，转正的 Release 也指向它。
# 更新说明是线上那一版以来合进主干的 PR（release-notes.py prs），更新窗里嵌的与 Release 正文同一份；没有用户感得到的 PR 时两处都不放。
# 现在发不得的（版本号转正过、iOS 版没跟上、中转没就绪、生产环境的 CloudKit 缺字段）拦下，说怎么解决。要联网的都和签名、公证并着跑，公开之前等齐。
# shellcheck source=_release_mac.sh source-path=SCRIPTDIR
. "$(dirname "$0")/_release_mac.sh"
archive="$OUT/CuePad.xcarchive"
app="$archive/Products/Applications/CuePad.app"
version="$(plist CFBundleShortVersionString)" build="$(plist CFBundleVersion)"
source_commit="$(git -C "$REPO_DIR" rev-parse HEAD)"
BETA_NOTES="Test builds of CuePad for Mac. Every merge to main lands here within minutes; a chosen build is then promoted, unchanged, to the [latest release](https://github.com/$REPO/releases/latest) for everyone. Only Macs that turned on beta updates receive these automatically."

# 某个提交里的同步下界（Schema.peerFloor）。
schema_floor() {
  git -C "$REPO_DIR" show "$1:apple/CuePadKit/Sources/CueStore/Schema.swift" | sed -n 's/^ *static let peerFloor = \([0-9][0-9]*\)$/\1/p'
}

# iOS 的标签（release-ios.sh 打的 ios/<构建号>）里处理好（VALID）、下界不低于这一版的，要有一个现有测试组里的人都装得到：
# 没有公测组时只有内部测试者，处理好就算；有公测组时还要它在公测组里、对外部测试者在测（过了 Beta 审核）。
# 下界只升不降，从新往旧找，遇到第一个处理好而下界不够的就停
check_ios_floor() {
  local here builds tag line state member blocked=""
  here="$(schema_floor "$source_commit")"
  builds="$(python3 "$APPLE_DIR/scripts/testflight.py" builds)"
  for tag in $(git -C "$REPO_DIR" tag -l 'ios/*' --sort=-version:refname); do
    line="$(awk -v v="${tag#ios/}" '$1 == v && $2 == "VALID"' <<<"$builds")"
    [ -n "$line" ] || continue
    [ "$(schema_floor "$tag")" -ge "$here" ] || break
    read -r _ _ state member _ <<<"$line"
    # 过审即装得到：BETA_APPROVED 时公开链接已是"Join the beta"（2026-12-04 实测，组里还没有人、自动通知开着），
    # 有外部测试者收到通知后才成 IN_BETA_TESTING，组里没人就一直停在 BETA_APPROVED
    case "$member:$state" in 无公测组:* | 在公测组:IN_BETA_TESTING | 在公测组:BETA_APPROVED) return 0 ;; esac
    [ -n "$blocked" ] || blocked="${tag#ios/} $member $state"
  done
  [ -n "$blocked" ] || { echo "这一版的同步下界是 ${here}，TestFlight 上处理好的 iOS 版还没到：先 xc.sh release ios，等 testflight.py builds 显示 VALID 再发 Mac" >&2; exit 1; }
  read -r tag member state <<<"$blocked"
  case "$member:$state" in
    不在公测组:*) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 够了但还没发给公测组，外部测试者装不到：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，过审后再发 Mac" >&2 ;;
    *:WAITING_FOR_BETA_REVIEW | *:IN_BETA_REVIEW) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 卡在 Beta 审核（${state}），外部测试者还装不到：过审后再发 Mac，过没过看 testflight.py builds 里它是不是 IN_BETA_TESTING" >&2 ;;
    *:BETA_REJECTED) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 的 Beta 审核被拒：按 App Store Connect 里的拒审理由改，重新 xc.sh release ios 再 testflight.py beta 新构建号，过审后再发 Mac" >&2 ;;
    *:READY_FOR_BETA_SUBMISSION) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 在公测组里但还没送 Beta 审核：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，过审后再发 Mac" >&2 ;;
    *) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 对外部测试者是 ${state}，还装不到：看 testflight.py builds，到 BETA_APPROVED 后再发 Mac" >&2 ;;
  esac
  exit 1
}

# 一个 Release 里的包（或调试符号）只留最近 KEEP 版；线上正式版的那份一直留着
prune() {
  gh release view "$1" -R "$REPO" --json assets --jq "[.assets[].name | select(startswith(\"$ASSET-\"))] | sort | .[:-$KEEP][] | select(startswith(\"$ASSET-$official\") | not)" \
    | while IFS= read -r name; do gh release delete-asset "$1" "$name" -R "$REPO" -y; done
}

# 同一版同时只有一个在发（领头的会话被停了，它起的发布还在后台跑，这时又手动发一遍）：两份包签名不同，互相盖掉就对不上更新源里的签名。后来的等它完，下面看到已经在线上就停
alone "$build" 3600 "$build 已经有一个在发，等了一小时还没完"
# 线上的那版之后没动过装进包里的（它就是这一版、比这一版新，或之间只动了脚本、测试、文档），就到此为止：换个号再发一遍，用户白更新一次。
# 看主干走过的每一步、不比两头的内容：改了又撤的，两头一样，可坏的那一版也许正在发出去，撤回的这一版得跟着发
stop_if_live() {
  local changed
  live="$(appcast newest "$OUT/live.xml")"
  git -C "$REPO_DIR" rev-parse -q --verify "refs/tags/mac/$live" >/dev/null || git -C "$REPO_DIR" fetch -q origin "refs/tags/mac/$live:refs/tags/mac/$live"
  changed="$(git -C "$REPO_DIR" log --first-parent --format=%h -1 "mac/$live..$source_commit" -- apple THIRD-PARTY-NOTICES.md ':(exclude)apple/scripts' ':(exclude)apple/App/Tests' ':(exclude)apple/CuePadKit/Tests')"
  [ -z "$changed" ] || return 0
  echo "线上的 mac/$live 已含 ${source_commit:0:9} 里的 App 改动，没有要发的"
  exit 0
}
feed_begin; feed_end
stop_if_live
allowed() {
  if promoted "$version"; then
    echo "$version 已经转正（https://github.com/$REPO/releases/tag/v${version}），这一版不能再用这个版本号：开一个改动请求，把 apple/CuePad.xcodeproj/project.pbxproj 里的 MARKETING_VERSION（各处同值）抬到下一个正式版的版本号，在 CHANGELOG.md 给它开一节，合进主干；那次合并会把这次的改动一起发到测试通道" >&2
    exit 1
  fi
  check_ios_floor
  check_relay "$archive/Products/Applications/CuePad.app/Contents/Info.plist"
  "$APPLE_DIR/scripts/ck-production.sh"
}
allowed >"$OUT/allowed.log" 2>&1 &
allowing=$!

# WebRTC 与 Sparkle 的二进制带着 Intel 那半，去掉，更新包小两成；导出时它们跟着重新签名
find "$app/Contents/Frameworks" -type f -perm +111 | while IFS= read -r binary; do
  ! lipo "$binary" -verify_arch x86_64 2>/dev/null || { lipo "$binary" -thin arm64 -output "$binary.thin" && mv "$binary.thin" "$binary"; }
done
# 导出换上带时间戳的 Developer ID 签名（公证要它），iCloud 连正式环境的权限也在这时写进去
python3 "$APPLE_DIR/scripts/provision.py" export-options mac "$OUT/export.plist"
xcodebuild -exportArchive -quiet -archivePath "$archive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export"
app="$OUT/export/CuePad.app"
codesign --verify --deep --strict "$app"

# dSYM 传进草稿发布 dsyms（只有仓库成员看得到），真机崩溃的栈靠它还原（diag_report.py 的 dsyms）
symbols="$OUT/$ASSET-$build-dSYMs.zip"
{ ditto -c -k --keepParent "$archive/dSYMs" "$symbols" && NET_LIMIT=1800 gh release upload dsyms "$symbols" -R "$REPO" --clobber; } &
uploading=$!
ditto -c -k --keepParent "$app" "$OUT/notarize.zip"
notarize "$OUT/notarize.zip"
xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"

update="$OUT/$ASSET-$build.zip"
ditto -c -k --keepParent "$app" "$update"
notes="$OUT/notes.md"
(cd "$REPO_DIR" && python3 "$APPLE_DIR/scripts/release-notes.py" prs "mac/$live" "$source_commit") >"$notes"
embed=(); [ ! -s "$notes" ] || embed=("$notes")
item="$("$APPLE_DIR/scripts/sparkle.sh" appcast beta "$update" "$DOWNLOAD/$BETA/" ${embed[@]+"${embed[@]}"})"
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$item"

wait "$allowing" || { cat "$OUT/allowed.log" >&2; exit 1; }
wait "$uploading" || { echo "调试符号没传进草稿发布 dsyms，这一版先不发：崩溃的栈要靠它还原" >&2; exit 1; }

# 先有标签与包，再有指向它的更新源：没有下不到的窗口
release_tag mac "$build" "$source_commit"
NET_LIMIT=1800 gh release upload "$BETA" "$update" -R "$REPO" --clobber
[ "$(gh release view "$BETA" -R "$REPO" --json assets --jq ".assets[] | select(.name == \"${update##*/}\") | .digest")" = "sha256:$(shasum -a 256 "$update" | cut -d' ' -f1)" ] \
  || { echo "传上去的 ${update##*/} 和本地的不一样，不换更新源" >&2; exit 1; }

# 签名、公证、传包的这一两分钟里，别的合并可能已经发了更新的
feed_begin
stop_if_live
official="$(appcast official "$OUT/live.xml")"
body="$BETA_NOTES"
[ ! -s "$notes" ] || body+="

## What's new in [$version ($build)]($DOWNLOAD/$BETA/${update##*/})

$(cat "$notes")"
gh release edit "$BETA" -R "$REPO" --notes "$body" >/dev/null
prune "$BETA"
prune dsyms
# 换更新源放在最后：它一换就是发出去了，前面哪一步没成都还没发
appcast merge "$OUT/live.xml" "$item" >"$OUT/feed.xml"
switch_feed "$OUT/feed.xml"
feed_end

! wait_feed newest || echo "内测版 ${version}（${build}）已发出，开了测试版的 Mac 现在就能更新"
