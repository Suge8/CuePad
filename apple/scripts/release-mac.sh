#!/usr/bin/env bash
# macOS 分发：归档（带正式版标记）→ Developer ID 导出 → 核对身份、标记与资料库位置 → 公证 → 装订 → zip → 生成并签名 appcast → 核对线上版本 → 替换固定 GitHub Release 的资产 → 从公开地址回读校验。
# 只经 xc.sh release mac [--dry-run] [--resume <公证 id>] 运行：release-context.py 拿全机发布锁、给这次尝试一个新目录（CUEPAD_RELEASE_OUT，日志第一行打印路径）。
#   --dry-run  停在尝试目录里的 zip 与 appcast.xml（已用 EdDSA 签名校验），不上传；照样提交公证
#   --resume   找回 submission.json 记着这个公证 ID 的那次尝试，沿用它的提交与产物，接着等公证并发布
# 下载位置只有一处：Release $TAG 的资产（官网包、带构建号的更新包、appcast），不新建 Release，每次发布原地替换；替换资产前在归档来源提交上打 mac/<构建号> 标签并推到远端（这一版源码的唯一记号）。
# 回读按上限轮询 CDN；失败后 --resume 沿用已生成的 appcast 与更新包，线上已一致的资产不重传。
# 线上的构建号（更新源声明的 sparkle:version 与 Release 里带构建号的包）比这一版新就不发：迟到的恢复不覆盖新版；同号是同一版的重入，标签已指向别的提交时推送被拒。
# 更新源 SUFeedURL 直接是这里的 appcast.xml（releases/latest/download/appcast.xml），核对与回读都从 App 的 Info.plist 读这个地址。
# 打包前先核对生产环境的 CloudKit 结构（ck-production.sh），缺字段就不发；待部署清单只拦 iOS（release-ios.sh）。
# 也核对发版顺序（check_ios_floor）：现有测试组里的人都装得到一个下界够的 iOS 版。门铃中转打包前、导出后各核对一次（check_relay）。
# 更新说明（release-notes.py：线上那一版以来合进主干的 PR）嵌进 appcast、写进 Release 正文，两处同一份。
# 前提：apple/App/Config/AGENTS.md 里的一次性前置；gh 已登录且有仓库写权限。
set -euo pipefail
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPTS/../.." && pwd)"
OUT="${CUEPAD_RELEASE_OUT:?只经 xc.sh release mac 运行}"
source_commit="$(cat "$OUT/commit")"
APPLE_DIR="$OUT/source/apple"
DERIVED="$OUT/build"
context() { python3 "$SCRIPTS/release-context.py" "$@"; }

REPO=Suge8/CuePad
TAG=v0.1.0
TITLE="CuePad for Mac"
ASSET=CuePad-mac.zip
NOTES="CuePad for Mac, signed with Developer ID and notarized by Apple. Requires macOS 26 or later.

Download **[$ASSET](https://github.com/$REPO/releases/latest/download/$ASSET)**, unzip, and drag \`CuePad.app\` to Applications. The app keeps itself up to date from this page.

Site: https://cue-pad.com"
DOWNLOAD="https://github.com/$REPO/releases/latest/download"

dry_run=false
[ "${1:-}" != --dry-run ] || dry_run=true
# shellcheck source=_signing.sh source-path=SCRIPTDIR
. "$SCRIPTS/_signing.sh"
# shellcheck source=_lock.sh source-path=SCRIPTDIR
. "$SCRIPTS/_lock.sh"
require_asc
notary=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")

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
  local rerun="过审后重跑这次 Mac 发布（gh workflow run release.yml）"
  case "$member:$state" in
    不在公测组:*) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 够了但还没发给公测组，外部测试者装不到：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，${rerun}" >&2 ;;
    *:WAITING_FOR_BETA_REVIEW | *:IN_BETA_REVIEW) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 卡在 Beta 审核（${state}），外部测试者还装不到：${rerun}，过没过看 testflight.py builds 里它是不是 IN_BETA_TESTING" >&2 ;;
    *:BETA_REJECTED) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 的 Beta 审核被拒：按 App Store Connect 里的拒审理由改，重新 xc.sh release ios 再 testflight.py beta 新构建号，${rerun}" >&2 ;;
    *:READY_FOR_BETA_SUBMISSION) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 在公测组里但还没送 Beta 审核：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，${rerun}" >&2 ;;
    *) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 对外部测试者是 ${state}，还装不到：看 testflight.py builds，到 BETA_APPROVED 后${rerun#过审后}" >&2 ;;
  esac
  exit 1
}
# 上传要 gh 能写这个 Release：打包要几分钟，先确认
$dry_run || gh release view "$TAG" -R "$REPO" --json tagName >/dev/null
# 线上更新源实际声明的那一版：构建号 live、它的 mac/<构建号> 标签指向的提交 live_commit
live_release() {
  local feed_url
  feed_url="$(/usr/libexec/PlistBuddy -c "Print SUFeedURL" "$APPLE_DIR/App/Config/CuePad-macOS-Info.plist")"
  live="$(curl -fsSL "$feed_url" | sed -nE 's/.*<sparkle:version>([0-9]+)<\/sparkle:version>.*/\1/p')"
  [ -n "$live" ] || { echo "读不到线上更新源 $feed_url 声明的版本，不发布" >&2; exit 1; }
  git -C "$REPO_DIR" fetch -q origin "refs/tags/mac/$live:refs/tags/mac/$live"
  live_commit="$(git -C "$REPO_DIR" rev-parse "mac/$live^{commit}")"
}
# 要不要发，按线上更新源实际声明的那一版（它的 mac/<构建号> 标签指向的提交）定，不按本地最新的标签：标签推了、上传没成的那次不算发过。
# 这个提交已在线上那一版里（重跑旧的全绿流程、迟到的那一遍），或从它以来没动 apple/（文档、落地页），就没有要发的。恢复的尝试不在这里判
if ! $dry_run && [ ! -e "$OUT/submission.json" ]; then
  live_release
  if git -C "$REPO_DIR" merge-base --is-ancestor "$source_commit" "$live_commit"; then
    echo "线上的 mac/$live 已含 ${source_commit:0:9}，不发"
    exit 0
  fi
  if git -C "$REPO_DIR" diff --quiet "$live_commit" "$source_commit" -- apple; then
    echo "线上的 mac/$live 以来没动 apple/，不发"
    exit 0
  fi
fi
$dry_run || check_ios_floor
"$APPLE_DIR/scripts/ck-production.sh"
check_relay

app="$OUT/export/CuePad.app"
# 有了公证响应就是恢复：产物沿用，不重新归档
if [ ! -e "$OUT/submission.json" ]; then
# Developer ID 证书在专用钥匙串里；描述文件（含 iCloud）由 API 创建并安装。
# 手动签名：Xcode 的自动签名用 API 密钥时管不了 iCloud 容器，工程的 Release 配置已指定证书与描述文件名。
# 描述文件全机一份，生成到导出完持着签名锁（_lock.sh 规则 3），公证不在锁里
signing_begin
python3 "$APPLE_DIR/scripts/provision.py" unlock
python3 "$APPLE_DIR/scripts/provision.py" developer-id

read -ra versions <<<"$(release_versions)"
archive="$(release_archive mac "${OUT##*/}" "${versions[@]}")"
echo "$archive" >"$OUT/archive"
xcodebuild archive -project "$APPLE_DIR/CuePad.xcodeproj" -scheme CuePad -destination 'generic/platform=macOS' \
  -archivePath "$archive" -derivedDataPath "$DERIVED" "${versions[@]}" "${team_signing[@]}" CUEPAD_RELEASE=YES

python3 "$APPLE_DIR/scripts/provision.py" export-options mac "$OUT/export.plist"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$OUT/export.plist" -exportPath "$OUT/export"
signing_end
context seal "$OUT" "$archive" "${versions[@]}" >/dev/null
fi

plist() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Contents/Info.plist"; }
build_version="$(plist CFBundleVersion)"
check_relay "$app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$app"
# 正式版标记（Signing.xcconfig 的 CUEPAD_RELEASE）：包里是 YES，包里的命令行在空家目录下找的是正式资料库 CuePad/Library、不是开发库 CuePad Dev。
# 少了它，装上的正式版会去开开发库，用户看到的是空库
[ "$(plist CuePadRelease)" = YES ] || { echo "包里的 CuePadRelease 不是 YES" >&2; exit 1; }
probe_home="$(mktemp -d)"
probe="$(HOME="$probe_home" CFFIXED_USER_HOME="$probe_home" "$app/Contents/Helpers/cuepad" project list 2>&1 || true)"
rm -rf "$probe_home"
grep -qF "/Library/Application Support/CuePad/Library/cuepad.db" <<<"$probe" || { echo "包里的命令行没去找正式资料库：$probe" >&2; exit 1; }

# 公证：提交 zip，等待结果，通过后把票据装订进 app。响应先完整落盘再读 ID：之后进程被杀也能按 ID 恢复
if [ ! -e "$OUT/submission.json" ]; then
  ditto -c -k --keepParent "$app" "$OUT/notarize.zip"
  xcrun notarytool submit "$OUT/notarize.zip" --output-format json "${notary[@]}" >"$OUT/submission.json"
fi
notary_id="$(context id "$OUT")"
echo "恢复此产物：xc.sh release mac --resume $notary_id"
submission="$(xcrun notarytool wait "$notary_id" "${notary[@]}")"
echo "$submission"
# --wait 在公证被拒时退出码也是 0，必须看状态
if ! grep -q "status: Accepted" <<<"$submission"; then
  xcrun notarytool log "$notary_id" "${notary[@]}" >&2
  echo "公证未通过" >&2
  exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

zip="$OUT/$ASSET"
update="$OUT/${ASSET%.zip}-${build_version}.zip"
appcast="$OUT/appcast.xml"
notes="$OUT/notes.md"
# 更新说明与 appcast 一样一次尝试只生成一次，恢复时沿用；没有用户感得到的 PR 时是空文件，appcast 不嵌、Release 正文不加
if [ ! -e "$notes" ]; then
  live_release
  (cd "$REPO_DIR" && python3 "$APPLE_DIR/scripts/release-notes.py" "$live_commit" "$source_commit") >"$notes.part"
  mv "$notes.part" "$notes"
fi
# appcast 最后生成：它在，zip 与更新包就是它签过名的那份。恢复时沿用，重新生成会换 pubDate 与签名，线上已有的资产就不再一致
if [ ! -e "$appcast" ]; then
  ditto -c -k --keepParent "$app" "$zip"
  cp "$zip" "$update"
  embed=(); [ ! -s "$notes" ] || embed=("$notes")
  "$APPLE_DIR/scripts/sparkle.sh" appcast "$update" "$DOWNLOAD/" "${embed[@]}" >/dev/null
fi
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$appcast"
echo "$(plist CFBundleShortVersionString)（${build_version}）：$zip $update $appcast"
if $dry_run; then exit 0; fi

assets="$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[] | "\(.name) \(.digest)"')"
names="$(cut -d' ' -f1 <<<"$assets")"
feed="$(curl -fsSL "$(plist SUFeedURL)")" || { echo "读不到线上的更新源 $(plist SUFeedURL)，不发布" >&2; exit 1; }
declared="$(sed -nE 's/.*<sparkle:version>([0-9]+)<\/sparkle:version>.*/\1/p' <<<"$feed")"
[ -n "$declared" ] || { echo "线上的更新源没有 sparkle:version，不发布" >&2; exit 1; }
online="$( { echo "$declared"; sed -nE "s/^${ASSET%.zip}-([0-9]+)\.zip$/\1/p" <<<"$names"; } | sort -n | tail -1)"
[ "${online:-0}" -le "$build_version" ] || { echo "拒绝发布旧版 ${build_version}：线上已是 ${online}" >&2; exit 1; }
release_tag mac "$build_version" "$source_commit"
# 这一版的 dSYM 传进草稿发布 dsyms（只有仓库成员看得到）：在云端发的归档随 runner 消失，真机崩溃的栈靠它还原（diag_report.py 的 dsyms）
dsyms="$OUT/${ASSET%.zip}-${build_version}-dSYMs.zip"
[ -e "$dsyms" ] || ditto -c -k --keepParent "$(cat "$OUT/archive")/dSYMs" "$dsyms"
gh release upload dsyms "$dsyms" -R "$REPO" --clobber
# 顺序：带构建号的新包 → appcast → 官网包 → 删上一版带构建号的包。GitHub 不能一次换多个资产，appcast 指向带构建号的包，
# 才没有旧 appcast 配新包、落后的客户端验签失败的窗口
# 线上摘要（GitHub 算的 sha256）已与本地一致的不重传
for path in "$update" "$appcast" "$zip"; do
  grep -qxF "${path##*/} sha256:$(shasum -a 256 "$path" | cut -d' ' -f1)" <<<"$assets" || gh release upload "$TAG" "$path" -R "$REPO" --clobber
done
# 改名前的官网包 CuePad-mac-arm64.zip 不再更新、原样留着（直链旧地址的人装上后由 Sparkle 更新），到期删掉见 #534；改名前带构建号的更新包照删
for old in $names; do
  case "$old" in
    "${update##*/}") ;;
    "${ASSET%.zip}-"[0-9]*.zip | CuePad-mac-arm64-[0-9]*.zip) gh release delete-asset "$TAG" "$old" -R "$REPO" -y ;;
  esac
done
body="$NOTES"
[ ! -s "$notes" ] || body+="

## What's new in $(plist CFBundleShortVersionString) (${build_version})

$(cat "$notes")"
gh release edit "$TAG" -R "$REPO" --title "$TITLE" --notes "$body"

# 回读校验：从 App 实际使用的更新源取 appcast，再按它的 enclosure 与官网地址取包，都与本地一致且签名通过。
# GitHub 的 CDN 在上传后 1–2 分钟内仍可能返回旧内容（#124），所以每 10 秒轮询到一致，超过 READBACK_TIMEOUT 秒才失败
check="$OUT/check"; mkdir -p "$check"
READBACK_TIMEOUT=300
wait_match() {
  local url="$1" want="$2" got deadline=$((SECONDS + READBACK_TIMEOUT))
  got="$check/${want##*/}"
  until curl -fsSL -o "$got" "$url" 2>/dev/null && cmp -s "$got" "$want"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "回读超时（${READBACK_TIMEOUT} 秒）：$url 一直读不到或不是本次上传的 ${want##*/}，多半是 CDN 缓存还没刷新；资产已上传，稍后用 --resume $notary_id 只回读" >&2; exit 1; }
    sleep 10
  done
}
wait_match "$(plist SUFeedURL)" "$appcast"
wait_match "$(sed -n 's/.*enclosure url="\([^"]*\)".*/\1/p' "$appcast")" "$update"
wait_match "$DOWNLOAD/$ASSET" "$zip"
"$APPLE_DIR/scripts/sparkle.sh" verify "$check/${update##*/}" "$check/appcast.xml"
echo "已发布：$DOWNLOAD/${ASSET}（mac/${build_version}）"
# 叫这台 Mac 上装着的正式版现在查一次，不等每小时一次的定期检查（云端发的没有这一步）：下好后侧栏出现更新钮，装与重启由它自己（UpdateService），脚本不替它退出、不替换它
notifyutil -p "$(plist CFBundleIdentifier).check-update"
