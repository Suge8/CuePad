# shellcheck shell=bash
# 被 release-mac.sh（打出候选）、release-beta.sh（发到测试通道）与 release-promote.sh（转正）source：尝试目录、发布的固定地址、凭据，与共用的判定和回读。
# 都只经 xc.sh 运行（release-context.py 给这次尝试一个新目录 CUEPAD_RELEASE_OUT，日志第一行打印路径）。release-beta.sh 在 Linux 上跑：这里只放两边都有的命令。
# 更新源只有一处：SUFeedURL（releases/latest/download/appcast.xml），核对与回读都从 App 的 Info.plist 读这个地址。
# 没设通道的条目是正式版，人人收到；sparkle:channel 为 beta 的只给开了测试版的 Mac（appcast.py、SparkleUpdater 的 allowedChannels）。
# latest 在转正时换成新 Release，所以更新源总是传进"此刻的 latest"，条目里的下载地址写死各自所在的 Release（不经 latest，换了 latest 也不断）。
# 前提：apple/App/Config/AGENTS.md 里的一次性前置；gh 已登录且有仓库写权限。
set -euo pipefail
REPO_DIR="$(cd "$SCRIPTS/../.." && pwd)"
OUT="${CUEPAD_RELEASE_OUT:?只经 xc.sh release 运行}"
source_commit="$(cat "$OUT/commit")"
APPLE_DIR="$OUT/source/apple"
context() { python3 "$SCRIPTS/release-context.py" "$@"; }
appcast() { python3 "$APPLE_DIR/scripts/appcast.py" "$@"; }

REPO=Suge8/CuePad
BETA=beta
ASSET=CuePad-mac
DMG=CuePad.dmg
DOWNLOAD="https://github.com/$REPO/releases/download"
LATEST="https://github.com/$REPO/releases/latest/download"
FEED="$(python3 -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb"))["SUFeedURL"])' "$APPLE_DIR/App/Config/CuePad-macOS-Info.plist")"

# shellcheck source=_signing.sh source-path=SCRIPTDIR
. "$SCRIPTS/_signing.sh"
# shellcheck source=_lock.sh source-path=SCRIPTDIR
. "$SCRIPTS/_lock.sh"
require_asc
notary=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")

plist() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Contents/Info.plist"; }

# 回读校验：从公开地址取，与本地一致才算发好。
# GitHub 的 CDN 在上传后 1–2 分钟内仍可能返回旧内容（#124），所以每 10 秒轮询到一致，超过 READBACK_TIMEOUT 秒才失败
check="$OUT/check"
READBACK_TIMEOUT=300
wait_match() {
  local url="$1" want="$2" got deadline=$((SECONDS + READBACK_TIMEOUT))
  mkdir -p "$check"
  got="$check/${want##*/}"
  until curl -fsSL -o "$got" "$url" 2>/dev/null && cmp -s "$got" "$want"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "回读超时（${READBACK_TIMEOUT} 秒）：$url 一直读不到或不是本次上传的 ${want##*/}，多半是 CDN 缓存还没刷新；资产已上传，稍后再取一次核对" >&2; exit 1; }
    sleep 10
  done
}

# 线上更新源里最新的那一版（不分通道）：构建号 live、它的 mac/<构建号> 标签指向的提交 live_commit
live_release() {
  live="$(curl -fsSL --retry 3 "$FEED" | appcast newest /dev/stdin)" || { echo "读不到线上更新源 $FEED 里的版本" >&2; exit 1; }
  git -C "$REPO_DIR" fetch -q origin "refs/tags/mac/$live:refs/tags/mac/$live"
  live_commit="$(git -C "$REPO_DIR" rev-parse "mac/$live^{commit}")"
}

# 这个版本号转正过：远端有 v<版本号> 标签（只在转正发布时打）
promoted() {
  local found
  found="$(git -C "$REPO_DIR" ls-remote --tags origin "refs/tags/v$1")" || { echo "查不了远端标签 v$1，不发布" >&2; exit 1; }
  [ -n "$found" ]
}
