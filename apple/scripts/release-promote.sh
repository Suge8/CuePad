#!/usr/bin/env bash
# 转正（xc.sh release promote <构建号>，维护者手动；云端 release.yml 以 promote 输入跑它，在发布环境里）：线上测试通道里的那一版原样
# （同一个包、同一个签名；不重新打包，应用本体不重新公证）成为正式版：新建 Release v<版本号>，指向这一版的 mac/<构建号>，成为 latest。
# 里面是更新包、官网 zip（同一个包）、官网 dmg（dmg.sh 做，另签名、公证、装订）、更新源（只剩这条正式条目，分批推送，sparkle.sh appcast release）。
# 更新说明是 CHANGELOG.md 里这个版本号那一节（release-notes.py changelog），更新窗与 Release 正文同一份。
# 共用的地址、凭据、判定与回读在 _release_mac.sh。
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=_release_mac.sh source-path=SCRIPTDIR
. "$SCRIPTS/_release_mac.sh"
build="${1:?用法：release-promote.sh <构建号>}"

live="$OUT/live.xml"
curl -fsSL -o "$live" "$FEED"
beta="$(appcast promotable "$live" "$build")"
read -r version url <<<"$beta"
! promoted "$version" || { echo "$version 已经转正过（v${version}），一个版本号只转正一次" >&2; exit 1; }
notes="$OUT/notes.md"
(cd "$OUT/source" && python3 "$APPLE_DIR/scripts/release-notes.py" changelog "$version") >"$notes"
update="$OUT/${url##*/}"
curl -fsSL -o "$update" "$url"
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$live"
ditto -x -k "$update" "$OUT/promote"
app="$OUT/promote/CuePad.app"
[ "$(plist CFBundleVersion)" = "$build" ] && [ "$(plist CFBundleShortVersionString)" = "$version" ] \
  || { echo "下载到的包不是 ${version}（${build}）" >&2; exit 1; }
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
git -C "$REPO_DIR" fetch -q origin "refs/tags/mac/$build:refs/tags/mac/$build"
commit="$(git -C "$REPO_DIR" rev-parse "mac/$build^{commit}")"

dmg="$OUT/$DMG"
"$APPLE_DIR/scripts/dmg.sh" "$app" "$dmg"
codesign --sign "Developer ID Application" --keychain "$(python3 "$APPLE_DIR/scripts/provision.py" unlock)" --timestamp "$dmg"
submission="$(xcrun notarytool submit "$dmg" --wait "${notary[@]}")"
echo "$submission"
grep -q "status: Accepted" <<<"$submission" || { echo "dmg 的公证未通过" >&2; exit 1; }
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

site="$OUT/$ASSET.zip"
cp "$update" "$site"
"$APPLE_DIR/scripts/sparkle.sh" appcast release "$update" "$DOWNLOAD/v$version/" "$notes" >/dev/null
appcast="$OUT/appcast.xml"
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$appcast"
body="CuePad for Mac, signed with Developer ID and notarized by Apple. Requires macOS $(plist LSMinimumSystemVersion) or later on Apple silicon.

Download **[$DMG]($DOWNLOAD/v$version/$DMG)**, open it, and drag CuePad into Applications. The app keeps itself up to date.

Site: https://cue-pad.com

## What's new in $version

$(cat "$notes")"
# gh 带资产建 Release 时先建草稿、传完再发布（传失败就删掉草稿）：发布那一下 latest 才换过来，更新源与它指向的包同时出现
gh release create "v$version" "$update" "$site" "$dmg" "$appcast" -R "$REPO" --target "$commit" --latest --title "CuePad $version" --notes "$body"
wait_match "$FEED" "$appcast"
wait_match "$(appcast enclosure "$check/appcast.xml" "$build")" "$update"
wait_match "$LATEST/$DMG" "$dmg"
wait_match "$LATEST/$ASSET.zip" "$site"
"$APPLE_DIR/scripts/sparkle.sh" verify "$check/${update##*/}" "$check/appcast.xml"
echo "已转正：${version}（${build}），https://github.com/$REPO/releases/tag/v${version}；按天分批推给所有人。下一个合并前先抬版本号（project.pbxproj 的 MARKETING_VERSION）"
