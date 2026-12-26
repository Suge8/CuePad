#!/usr/bin/env bash
# 发到测试通道（xc.sh release beta <run>，只由云端 release.yml 在主干上 swift.yml 那一遍全绿后跑）：把那一遍留下的候选（release-mac.sh）原样发出去，不编译、不签名，Linux 上一两分钟。
#     打 mac/<构建号> 标签 → 包传进预发布 Release $BETA → 更新源（候选的条目 + 线上正式条目的原文）传进此刻的 latest Release → 从公开地址回读
#   只有开了测试版的 Mac 收到（appcast.py、SparkleUpdater 的 allowedChannels）。
# 标签指向打包的那个提交，是这一版源码的唯一记号，转正的 Release 也指向它。
# 现在发不得的（iOS 版没跟上、版本号转正过、中转没就绪）在这里拦，不算那一遍测试红；解决后重跑这一次就行，候选还在，不重打。
# 不在本机发：读线上更新源到写回去之间隔着几分钟的上传，只有云端那个并发组挡得住别的发布与转正插进来。
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=_release_mac.sh source-path=SCRIPTDIR
. "$SCRIPTS/_release_mac.sh"
again="gh run rerun ${GITHUB_RUN_ID:?只在云端的发布队列里跑（release.yml）。要再发一次：gh run rerun <那次 Release 的 run 号>}"
BETA_NOTES="Test builds of CuePad for Mac. Every merge to main lands here first; one build at a time is then promoted, unchanged, to the [latest release](https://github.com/$REPO/releases/latest) for everyone. Only Macs that turned on beta updates receive these automatically."
item="$OUT/candidate/item.xml"
notes="$OUT/candidate/notes.md"
shown="$(appcast candidate "$item")"
read -r version build <<<"$shown"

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
  local rerun="过审后重跑这次发布：$again"
  case "$member:$state" in
    不在公测组:*) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 够了但还没发给公测组，外部测试者装不到：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，${rerun}" >&2 ;;
    *:WAITING_FOR_BETA_REVIEW | *:IN_BETA_REVIEW) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 卡在 Beta 审核（${state}），外部测试者还装不到：${rerun}，过没过看 testflight.py builds 里它是不是 IN_BETA_TESTING" >&2 ;;
    *:BETA_REJECTED) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 的 Beta 审核被拒：按 App Store Connect 里的拒审理由改，重新 xc.sh release ios 再 testflight.py beta 新构建号，${rerun}" >&2 ;;
    *:READY_FOR_BETA_SUBMISSION) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 在公测组里但还没送 Beta 审核：python3 apple/scripts/testflight.py beta ${tag} --zh … --en …，${rerun}" >&2 ;;
    *) echo "这一版的同步下界是 ${here}，iOS 构建 ${tag} 对外部测试者是 ${state}，还装不到：看 testflight.py builds，到 BETA_APPROVED 后${rerun#过审后}" >&2 ;;
  esac
  exit 1
}

live_release
if git -C "$REPO_DIR" merge-base --is-ancestor "$source_commit" "$live_commit" || git -C "$REPO_DIR" diff --quiet "$live_commit" "$source_commit" -- apple; then
  echo "线上的 mac/$live 已含 ${source_commit:0:9} 里的 App 改动，没有要发的"
  exit 0
fi
# 号跟着提交走，晚合的本来就更大；合并那台机器的时钟往回拨过才会到这里。照发也是白发：装着线上那版的 Mac 看不到它
[ "$build" -gt "$live" ] || { echo "构建号 ${build} 不比线上的 ${live} 新，装着它的 Mac 收不到，不发：再合一次进主干，新的提交会有更大的号" >&2; exit 1; }
if promoted "$version"; then
  echo "$version 已经转正（https://github.com/$REPO/releases/tag/v${version}），这一版不能再用这个版本号：开一个改动请求，把 apple/CuePad.xcodeproj/project.pbxproj 里的 MARKETING_VERSION（各处同值）抬到下一个正式版的版本号，在 CHANGELOG.md 给它开一节，合进主干；那次合并会把这次的改动一起发到测试通道，这次不用再发" >&2
  exit 1
fi
check_ios_floor
check_relay

appcast="$OUT/appcast.xml"
curl -fsSL -o "$OUT/live.xml" "$FEED"
appcast beta "$OUT/live.xml" "$item" >"$appcast"
appcast carried "$OUT/live.xml" "$appcast"

release_tag mac "$build" "$source_commit"
gh release view "$BETA" -R "$REPO" --json tagName >/dev/null 2>&1 \
  || gh release create "$BETA" -R "$REPO" --prerelease --latest=false --target "$source_commit" --title "CuePad for Mac (beta)" --notes "$BETA_NOTES"
stale="$(gh release view "$BETA" -R "$REPO" --json assets --jq ".assets[].name | select(startswith(\"$ASSET-\") and . != \"$ASSET-$build.zip\")")"
# dSYM 传进草稿发布 dsyms（只有仓库成员看得到）
gh release upload dsyms "$OUT/candidate/$ASSET-$build-dSYMs.zip" -R "$REPO" --clobber
# 顺序：新包 → 更新源 → 删上一版的包。GitHub 不能一次换多个资产，先有包再有指向它的更新源，才没有落后的客户端下不到的窗口
gh release upload "$BETA" "$OUT/candidate/$ASSET-$build.zip" -R "$REPO" --clobber
latest="$(gh release view -R "$REPO" --json tagName --jq .tagName)"
# --clobber 是先删再传：删了没传上时所有 Mac 都查不到更新。先印一份在日志里，断在哪都能照着传回去；传不上多试几次
echo "—— 要传的更新源 ——"; cat "$appcast"; echo; echo "—— 到这里 ——"
tries=0
until gh release upload "$latest" "$appcast" -R "$REPO" --clobber; do
  if [ $((tries += 1)) -ge 5 ]; then
    echo "更新源没传上，线上可能已经没有它、所有 Mac 查不到更新：把上面印的那份存成 appcast.xml，马上 gh release upload $latest appcast.xml -R $REPO --clobber" >&2
    exit 1
  fi
  sleep 10
done
for old in $stale; do gh release delete-asset "$BETA" "$old" -R "$REPO" -y; done
body="$BETA_NOTES"
[ ! -s "$notes" ] || body+="

## What's new in $version ($build)

$(cat "$notes")"
gh release edit "$BETA" -R "$REPO" --notes "$body"

# 回读：公开地址上的更新源与它指向的包都与本地逐字节一致
wait_match "$FEED" "$appcast"
wait_match "$(appcast enclosure "$appcast" "$build")" "$OUT/candidate/$ASSET-$build.zip"
echo "已发到测试通道：${version}（${build}）；转正：xc.sh release promote $build"
