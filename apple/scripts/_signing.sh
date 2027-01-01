# shellcheck shell=bash
# 被 xc.sh 与发布脚本 source：App 身份前缀与中转主机；发布与真机构建用 require_asc 读凭据，产出给 xcodebuild 的签名设置 team_signing。
# 凭据文件（路径见 asc.py）字段：ASC_KEY_ID、ASC_ISSUER_ID、ASC_KEY_PATH、CUEPAD_TEAM_ID。
# 本机 ad-hoc 构建与测试不读它；绝不回显凭据内容。
# 工程默认是本机 ad-hoc（Signing.xcconfig）；team_signing 换上团队与带 iCloud 的 macOS 权限文件，证书与描述文件名在工程的各 target 里，
# 导出选项与描述文件的名字在 provision.py（export-options）。
# App 身份前缀（bundle id 与由它派生的 App Group、iCloud 容器）：唯一定义在 Signing.xcconfig 的 CUEPAD_APP_ID
CUEPAD_APP_ID="$(sed -n 's/^CUEPAD_APP_ID *= *//p' "$APPLE_DIR/App/Config/Signing.xcconfig")"
# 门铃中转的主机：唯一定义在 Signing.xcconfig 的 CUEPAD_RELAY_HOST
CUEPAD_RELAY_HOST="$(sed -n 's/^CUEPAD_RELAY_HOST *= *//p' "$APPLE_DIR/App/Config/Signing.xcconfig")"
team_signing=()

# 构建号：年月日时分，TestFlight 与 Sparkle 按它比新旧。给了提交就取它合进主干的那一刻（Mac）：晚合的永远更大，先合的后来重打也盖不过它；
# 不给就取此刻（iOS：同一个构建号传过一次就不能再传）。按北京时间：本机与云端（runner 是 UTC）同一把尺，接得上历来的构建号。
# 对外的版本号只在工程里（project.pbxproj 的 MARKETING_VERSION），这里不设：TestFlight 的 Beta 审核按它算，
# 每换一个版本号第一个构建要完整审一次，同一版本号下后续构建很快放行，所以它只在愿意等一次审核时手改。
release_versions() {
  local number
  if [ -n "${1:-}" ]; then
    number="$(TZ=Asia/Shanghai git -C "${REPO_DIR:-$APPLE_DIR}" show -s --format=%cd --date=format-local:%y%m%d%H%M "$1")"
  else
    number="$(TZ=Asia/Shanghai date +%y%m%d%H%M)"
  fi
  echo "CURRENT_PROJECT_VERSION=$number"
}

# iOS 的发布归档按构建号与尝试名存进 Xcode 的归档目录，不随检出或尝试目录的清理删除：
# 真机崩溃（MetricKit、TestFlight）的栈只能靠归档里的 dSYM 还原；Xcode 的 Organizer 列得出它，Spotlight 按 UUID 找得到 dSYM。Mac 的 dSYM 随候选走（release-mac.sh）。
# 用法：release_archive <尝试目录名> <release_versions 的输出…>；同分钟重试也不覆盖旧归档
release_archive() {
  echo "$HOME/Library/Developer/Xcode/Archives/$(date +%F)/CuePad ios ${2#CURRENT_PROJECT_VERSION=}-${1}.xcarchive"
}

# 在归档来源提交上打 <ios|mac>/<构建号> 标签并推到 origin（这一版源码的唯一记号）：release_tag <平台> <构建号> <提交>。
# 已有同名标签只认同一提交（恢复时重入）；远端同名标签指向别的提交时推送被拒，发布停下。
# 云端的令牌推不了流程文件和主干不一样的提交，打标签也算（GitHub 拒收）：主干在它之后改过 .github/workflows。那次合并会连它一起发，这次就不发
release_tag() {
  local tag="$1/$2" found refused
  found="$(git -C "$REPO_DIR" rev-parse -q --verify "refs/tags/$tag^{commit}" || true)"
  [ -n "$found" ] || { git -C "$REPO_DIR" tag "$tag" "$3"; found="$3"; }
  [ "$found" = "$3" ] || { echo "标签 $tag 已指向另一提交 $found" >&2; exit 1; }
  refused="$(git -C "$REPO_DIR" push -q origin "refs/tags/$tag" 2>&1)" && return
  echo "$refused" >&2
  case "$refused" in *"create or update workflow"*) echo "主干在 ${3:0:9} 之后改过云端流程文件，它的标签推不上去，不发：随主干更新的那次一起发"; exit 0 ;; esac
  exit 1
}

# 发布前核对中转：check_relay [打出来的 Info.plist]。门铃 /health 回 ok，实时活动 /v1/activity/health 回 204（连不上隔 10 秒再试，共 4 次：中转偶尔几十秒不应）；
# 给了 Info.plist 就再核对包里的 CuePadRelayHost 就是 CUEPAD_RELAY_HOST（App 读不到会当场停下）。
check_relay() {
  [ "$(curl -fsS --max-time 10 --retry 3 --retry-delay 10 --retry-all-errors "https://$CUEPAD_RELAY_HOST/health" 2>/dev/null)" = ok ] \
    || { echo "门铃中转 https://$CUEPAD_RELAY_HOST/health 没回 ok（部署见 relay/README.md）" >&2; exit 1; }
  [ "$(curl -sS --max-time 10 --retry 3 --retry-delay 10 --retry-all-errors -o /dev/null -w '%{http_code}' "https://$CUEPAD_RELAY_HOST/v1/activity/health" 2>/dev/null)" = 204 ] \
    || { echo "实时活动中转尚未就绪（APNs 配置与部署见 relay/README.md）" >&2; exit 1; }
  [ -z "${1:-}" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CuePadRelayHost' "$1" 2>/dev/null)" = "$CUEPAD_RELAY_HOST" ] \
    || { echo "$1 里的 CuePadRelayHost 不是 $CUEPAD_RELAY_HOST" >&2; exit 1; }
}

require_asc() {
  local env
  env="$(python3 "$APPLE_DIR/scripts/asc.py" env)"
  [ -f "$env" ] || { echo "缺少 App Store Connect 凭据文件：${env}（字段见 apple/scripts/_signing.sh 头注释）" >&2; exit 1; }
  set -a
  # shellcheck source=/dev/null
  . "$env"
  set +a
  [ -f "$ASC_KEY_PATH" ] || { echo "ASC_KEY_PATH 指向的密钥文件不存在" >&2; exit 1; }
  team_signing=(DEVELOPMENT_TEAM="$CUEPAD_TEAM_ID" CUEPAD_MAC_ENTITLEMENTS=App/Config/CuePad-macOS.entitlements)
}
