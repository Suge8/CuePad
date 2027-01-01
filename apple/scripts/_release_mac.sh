# shellcheck shell=bash
# 被 release-beta.sh（发到测试通道）与 release-promote.sh（转正）source：发布的固定地址、凭据、公证与换更新源。都由 release.py 从停在要发的提交上的干净检出里跑，$OUT 是这次发布自己的目录。
# 更新源只有一处：SUFeedURL（releases/latest/download/appcast.xml），从 App 的 Info.plist 读。
# 没设通道的条目是正式版，人人收到；sparkle:channel 为 beta 的只给开了测试版的 Mac（appcast.py、SparkleUpdater 的 allowedChannels）。
# latest 在转正时换成新 Release，所以更新源总是传进"此刻的 latest"，条目里的下载地址写死各自所在的 Release（不经 latest，换了 latest 也不断）。
# 几次发布可以同时签名、公证、传包；从读更新源到写回去全机一次一个（feed_begin … feed_end），不然后写的会盖掉先写的。
# 前提：apple/App/Config/AGENTS.md 里的一次性前置；gh 已登录且有仓库写权限。
set -euo pipefail
APPLE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO_DIR="$(dirname "$APPLE_DIR")"
OUT="${CUEPAD_RELEASE_OUT:?只经 xc.sh release 运行}"

REPO=Suge8/CuePad
BETA=beta
ASSET=CuePad-mac
DMG=CuePad.dmg
DOWNLOAD="https://github.com/$REPO/releases/download"
LATEST="https://github.com/$REPO/releases/latest/download"
FEED="$(plutil -extract SUFeedURL raw "$APPLE_DIR/App/Config/CuePad-macOS-Info.plist")"
# 测试通道的包与调试符号各留最近这么多版，转正可以挑其中任何一版（一个 Release 最多放 1000 个资产）
KEEP=500
LOCKS="/tmp/cuepad-release-$(id -u)"

# shellcheck source=_signing.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_signing.sh"
require_asc

# 代理连着却没有回音时它们会一直等，还占着更新源的锁：两分钟没完就断开，当没成。传包的另给时限（NET_LIMIT）
gh() { timeout "${NET_LIMIT:-120}" gh "$@"; }
git() { timeout "${NET_LIMIT:-120}" git "$@"; }
appcast() { python3 "$APPLE_DIR/scripts/appcast.py" "$@"; }
plist() { plutil -extract "$1" raw "$app/Contents/Info.plist"; }

# 公证 $1（zip 或 dmg）
notarize() {
  local key=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID") submission
  submission="$(xcrun notarytool submit "$1" --wait --timeout 30m "${key[@]}")"
  echo "$submission"
  # --wait 在公证被拒时退出码也是 0，必须看状态
  grep -q "status: Accepted" <<<"$submission" && return
  xcrun notarytool log "$(sed -n 's/^ *id: //p' <<<"$submission" | head -1)" "${key[@]}" >&2
  echo "公证未通过" >&2
  exit 1
}

# 这个版本号转正过：远端有 v<版本号> 标签（只在转正发布时打）
promoted() {
  local found
  found="$(git -C "$REPO_DIR" ls-remote --tags origin "refs/tags/v$1")" || { echo "查不了远端标签 v$1，不发布" >&2; exit 1; }
  [ -n "$found" ]
}

# 更新源只在拿着锁时读、换（feed_begin … feed_end）。feed_begin 把线上的写进 $OUT/live.xml：gh 按资产号取，
# 公开地址在换过之后的一两分钟里可能还是旧的（#124），拿它当底稿会把别人刚发的盖掉
feed_begin() {
  local assets
  exec 8>"$LOCKS-feed"
  lockf -s -t 600 8 || { echo "别的发布占着更新源十分钟没放" >&2; exit 1; }
  latest="$(gh release view -R "$REPO" --json tagName --jq .tagName)"
  assets="$(feed_assets)"
  # 换到一半被杀（断电、强制结束）会停在旧的删了、新的还没改名：接着改完
  grep -q '^appcast\.xml ' <<<"$assets" || name_feed "$(tail -1 <<<"$assets" | cut -d' ' -f2)" ""
  gh release download "$latest" -R "$REPO" -p appcast.xml -O "$OUT/live.xml" --clobber
}

feed_end() { exec 8>&-; }

# latest 里的更新源与传好还没改名的，一行一个「名字 资产地址」，新的在后
feed_assets() { gh release view "$latest" -R "$REPO" --json assets --jq '[.assets[] | select(.name | startswith("appcast"))] | sort_by(.name)[] | "\(.name) \(.apiUrl)"'; }

# 把 latest 里的更新源换成 $1。已有的资产改不了，只能删旧换新：新的先以另一个名字传好，再删旧的、改名，
# 线上没有更新源的只有这两个请求之间，传得慢、断了重试都不在里面
switch_feed() {
  local fresh="appcast-$build.xml" assets
  cp "$1" "$OUT/$fresh"
  gh release upload "$latest" "$OUT/$fresh" -R "$REPO" --clobber
  assets="$(feed_assets)"
  name_feed "$(awk -v name="$fresh" '$1 == name { print $2 }' <<<"$assets")" "$(awk '$1 == "appcast.xml" { print $2 }' <<<"$assets")"
}

# name_feed <新的资产地址> <占着名字的旧的，没有就空>：新的改名成 appcast.xml。回应会断在路上，所以只看它现在叫什么，不看命令成没成；旧的按地址删，删不到新的
name_feed() {
  local tries=0
  [ -n "$1" ] || { echo "Release $latest 里没有更新源，也没有传好待换的，所有 Mac 查不到更新" >&2; exit 1; }
  until [ "$(gh api "$1" --jq .name 2>/dev/null)" = appcast.xml ]; do
    [ $((tries += 1)) -le 60 ] || { echo "更新源没换成，线上可能已经没有它、所有 Mac 查不到更新：网好了马上再发一次（xc.sh release beta），它会接着换完" >&2; exit 1; }
    [ "$tries" = 1 ] || sleep 5
    [ -z "$2" ] || gh api -X DELETE "$2" --silent 2>/dev/null || true
    gh api -X PATCH "$1" -f name=appcast.xml --silent 2>/dev/null || true
  done
}

# alone <名字> <等几秒> <等不到说什么>：叫这个名字的事全机一次一个，拿到了就拿到脚本结束
alone() {
  exec 7>"$LOCKS-$1"
  lockf -s -t "$2" 7 || { echo "$3" >&2; exit 1; }
}

# 公开地址上的更新源里，最新的那条（newest）或正式的那条（official）到了这一版：GitHub 的 CDN 换过之后要一两分钟，等五分钟
wait_feed() {
  local deadline=$((SECONDS + 300))
  until [ "$(curl -fsSL --max-time 30 "$FEED" 2>/dev/null | appcast "$1" /dev/stdin 2>/dev/null || echo 0)" -ge "$build" ]; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "更新源已经换成 ${build}，但五分钟了公开地址还是旧的，多半是 GitHub 的 CDN 没刷新：过会儿看一眼 $FEED"; return 1; }
    sleep 3
  done
}
