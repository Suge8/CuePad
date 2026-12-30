#!/usr/bin/env bash
# CuePad 的构建、测试、截图、测量、发布只走这里；命令表与各命令的规矩在同目录的 xc-help.txt（xc.sh help 打印它）。
set -euo pipefail
case "${1:-help}" in help|-h|--help) exec cat "$(dirname "$0")/xc-help.txt" ;; esac

APPLE_DIR="$(cd "$(dirname "$0")/.." && pwd)"
[ "${1:-}" != release ] || exec python3 "$APPLE_DIR/scripts/release-context.py" run "${@:2}"
# shellcheck source=_signing.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_signing.sh"
# shellcheck source=_sim.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_sim.sh"
# shellcheck source=_lock.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_lock.sh"
# shellcheck source=_build.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_build.sh"
# shellcheck source=_test.sh source-path=SCRIPTDIR
. "$APPLE_DIR/scripts/_test.sh"
# 测试里条件等待的上限从这个时限推出（CueTestSupport 的 conditionBudget）：测试不另写短的墙钟上限
export TEST_RUNNER_CUEPAD_TEST_TIME_LIMIT=$TEST_TIME_LIMIT
# 测试里起的 Pi（连同 CuePad 托管起的，它们继承测试进程的环境）不联网查更新：Pi 只认这个环境变量，没有设置项
export TEST_RUNNER_PI_OFFLINE=1
USAGE="用法：$0 <lint|check|gate|land|build|strings|test|agents|shot|rec|sheet|run|stop|real|fleet|explore|perf|release|device|provision|diag> [mac|ios|ipad|kit] …（xc.sh help 看全部）"

cmd="${1:-}"; platform="${2:-}"
[ "$cmd $platform" != "shot ab" ] || exec python3 "$APPLE_DIR/scripts/shot-ab.py" "${@:3}"
case "$cmd" in
  device) exec "$APPLE_DIR/scripts/release-ios.sh" device ;;
  strings) "$0" build mac; "$0" build ios; exec python3 "$APPLE_DIR/scripts/strings.py" sync ;;
  provision) signing_begin; exec python3 "$APPLE_DIR/scripts/provision.py" "${2:-all}" "${@:3}" ;;  # 签名锁见 _lock.sh 规则 3
  stop) exec python3 "$APPLE_DIR/scripts/app.py" stop ;;
  land) exec python3 "$APPLE_DIR/scripts/land.py" "${@:2}" ;;
  # 门里要跑手机的测试：连同检出锁一起先领好模拟器槽位，里面各段（xc.sh 调 xc.sh）不再进锁，同时跑
  gate) [ -z "${CUEPAD_LANDING:-}" ] || SIM_SLOTS=$GATE_SLOT; xc_enter "$CUEPAD_IOS_DEVICE" "$0" "$@"; exec python3 "$APPLE_DIR/scripts/gate.py" "${@:2}" ;;
  lint)
    "$APPLE_DIR/scripts/lint.sh"
    shaders="$APPLE_DIR/.derived/shaders" shader_sources=()
    if [ ! -x "$shaders" ] || [ "$APPLE_DIR/scripts/shaders.swift" -nt "$shaders" ]; then mkdir -p "$APPLE_DIR/.derived"; xcrun swiftc -O "$APPLE_DIR/scripts/shaders.swift" -o "$shaders"; fi
    while IFS= read -r source; do shader_sources+=("$source"); done < <(rg -l --type swift '^kernel |metal_stdlib' "$APPLE_DIR/App")
    exec "$shaders" "${shader_sources[@]}" ;;
  sheet)
    sheet="$APPLE_DIR/.derived/sheet"
    if [ ! -x "$sheet" ] || [ "$APPLE_DIR/scripts/sheet.swift" -nt "$sheet" ]; then mkdir -p "$APPLE_DIR/.derived"; xcrun swiftc -O "$APPLE_DIR/scripts/sheet.swift" -o "$sheet"; fi
    exec "$sheet" "${@:2}" ;;
  agents) exec python3 "$APPLE_DIR/scripts/agents.py" "${@:2}" ;;
  diag) exec python3 "$APPLE_DIR/scripts/device_diag.py" "${@:2}" ;;
  explore) exec python3 "$APPLE_DIR/scripts/explore.py" "$0" "${@:2}" ;;
  fleet) exec python3 "$APPLE_DIR/scripts/fleet.py" "$0" "${@:2}" ;;
  real) exec python3 "$APPLE_DIR/scripts/real.py" "$0" "${@:2}" ;;
  perf) case "$platform" in ab|soak) exec python3 "$APPLE_DIR/scripts/perf-ab.py" "${@:2}" ;; esac ;;  # 其余先构建、再测量，两段各自进锁（见下）
  perf-measure) cmd=perf; measuring=1 ;;  # perf 的测量段，在锁里，内部用
  test|shot|rec|run)
    # 本检出上一个 run 的实例租着一台模拟器：先收掉再排队，免得槽位被自己占满
    if [ "$cmd" = run ] && [ "$platform" != mac ]; then python3 "$APPLE_DIR/scripts/app.py" stop sim >/dev/null; fi
    case "$platform" in ios) xc_enter "$CUEPAD_IOS_DEVICE" "$0" "$@" ;; ipad) xc_enter "$CUEPAD_IPAD_DEVICE" "$0" "$@" ;; *) xc_enter "" "$0" "$@" ;; esac ;;
  check|build|build-perf) xc_enter "" "$0" "$@" ;;  # build-perf：perf 的构建段，内部用
  *) echo "$USAGE" >&2; exit 2 ;;
esac
[ "$cmd" != check ] || platform=ios
if [ "$cmd" = perf ]; then
  perf_kind=interact perf_args=("${@:3}")
  case "$platform" in idle|launch|scroll) perf_kind=$platform platform="${3:-}" perf_args=("${@:4}") ;; esac
  case "$platform" in mac|ios) ;; *) echo "用法：$0 perf [idle|launch|scroll] <mac|ios> [参数…]" >&2; exit 2 ;; esac
fi

# perf 量的是 Release（带 DEBUG 条件，只为留下测量代码与调试场景）：数要和用户拿到的构建同一档优化
if [ "$cmd" = perf ] || [ "$cmd" = build-perf ]; then
  DERIVED="$APPLE_DIR/.derived-perf"; configuration=Release
  # Release 配置在工程里指定了发布证书，换回 ad-hoc；关掉 hardened runtime：ad-hoc 签名的进程加载不了别家团队签名的 Sparkle
  # shellcheck disable=SC2016 # $(inherited) 由 xcodebuild 展开
  build_settings=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG' CODE_SIGN_IDENTITY=- ENABLE_HARDENED_RUNTIME=NO)
elif [ "$cmd $platform" = "build release" ]; then
  # Mac App 不带 DEBUG 的编译：别处（test、shot、带 DEBUG 的 perf）都编 DEBUG 那边，#if DEBUG 的另一边只有正式版编，不在这里编就到发版才红。
  # 只编 App：测试用的造数据（Kit 的 Seed.swift）只在 DEBUG 里。按整模块编：与归档同一种编法，有些诊断只有整模块才报；从零编也比按文件省一半左右的 CPU。
  # 本机用 Debug 配置去掉 DEBUG（不做优化）；云端设 CUEPAD_RELEASE_CONFIGURATION=Release（swift.yml）编正式版那一档（-O），只开优化才报的合并后就露出。
  # iOS 不另编一遍：调试入口的两边这里编到，只在 iOS 的声明只有一份（DebugHooks+Values.swift）。剩下漏得过的是 iOS 独有的界面
  # 直接用了只在 DEBUG 里的东西：发 iOS 时归档会红，发不出去。
  DERIVED="$APPLE_DIR/.derived-release"; configuration="${CUEPAD_RELEASE_CONFIGURATION:-Debug}"
  build_settings=(SWIFT_ACTIVE_COMPILATION_CONDITIONS= CODE_SIGNING_ALLOWED=NO SWIFT_COMPILATION_MODE=wholemodule)
else
  # 手机与 Mac 各一份产物目录：门里两边同时编，共用一份会抢构建数据库
  case "$platform" in ios|ipad) DERIVED="$APPLE_DIR/.derived/ios" ;; *) DERIVED="$APPLE_DIR/.derived" ;; esac
  configuration=Debug; build_settings=()
fi
mkdir -p "$DERIVED"
case "$platform" in
  mac) destination='platform=macOS,arch=arm64'; app="$DERIVED/Build/Products/$configuration/CuePad.app" ;;
  release) [ "$cmd" = build ] || { echo "$USAGE" >&2; exit 2; }; destination='platform=macOS,arch=arm64'; app="$DERIVED/Build/Products/$configuration/CuePad.app" ;;
  kit) case "$cmd" in test|build) ;; *) echo "$USAGE" >&2; exit 2 ;; esac; destination='platform=macOS,arch=arm64' ;;
  ios|ipad)
    if [ "$platform" = ios ]; then model="$CUEPAD_IOS_DEVICE"; else model="$CUEPAD_IPAD_DEVICE"; fi
    device="$(sim_udid "$model")"
    destination="platform=iOS Simulator,id=$device"; app="$DERIVED/Build/Products/$configuration-iphonesimulator/CuePad.app" ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac

# 这里的 Mac 构建在包里声明成 UIElement：谁起的（测试宿主、截图、测量、会话自己写的脚本）、怎么结束的，都不进程序坞、不占菜单栏。
# 写在包里而不按启动时的环境切换：脚本直接起的实例不带那些环境变量，进了程序坞的图标退出后又可能撤不掉。
# （程序坞里成堆的 CuePad 图标另有来源：挂在正式版底下的 Agent 跑的工具，见 CuePadKit 的 ChildProcess 头注释）
# 人用 Xcode ⌘R 起的不经这里，照常进程序坞；正式版由 release-mac.sh 构建
if [ "$platform" = mac ]; then build_settings+=(INFOPLIST_KEY_LSUIElement=YES); fi
# CUEPAD_SIGN=development：ad-hoc 构建完只给主程序换签名（provision.py resign）。不在 xcodebuild 里换：
# 签名设置覆盖到每个 target，框架与命令行工具会要团队、bundle id；内嵌的仍是 ad-hoc，没开 Hardened Runtime 就照常加载。
sign_development() {
  [ "${CUEPAD_SIGN:-}" = development ] || return 0
  [ "$platform" = mac ] || { echo "CUEPAD_SIGN=development 只用于 mac" >&2; exit 2; }
  signing_begin
  python3 "$APPLE_DIR/scripts/provision.py" resign "$app"
  signing_end
}

case "$cmd" in
  check)
    "$0" lint
    "$0" build release & release=$!
    status=0
    if xcd all; then python3 "$APPLE_DIR/scripts/strings.py" check || status=$?; else status=$?; fi
    wait "$release" || status=$?
    no_warnings "$DERIVED/warnings-$platform" || status=1
    exit $status ;;
  build)
    case "$platform" in
      release) built "$DERIVED/build-key" "$app" app xcb -quiet build; no_warnings "$DERIVED/warnings-$platform" ;;
      kit) kit xcd all ;;
      *) xcd all; sign_development ;;
    esac ;;
  build-perf) built "$DERIVED/build-key-$platform" "$app" all xcb -quiet build ;;
  test) xc_test "$@" ;;
  shot|rec|run)
    # 截图前先查台前调度：开着就拍不对，不白等一次构建
    if [ "$platform" = mac ]; then python3 "$APPLE_DIR/scripts/app.py" preflight; fi
    xcd app
    target=()
    if [ "$platform" != mac ]; then phase 开机 sim_boot "$device"; target=(--device "$device"); fi
    exec python3 "$APPLE_DIR/scripts/app.py" "$cmd" "$platform" "$app" ${target[@]+"${target[@]}"} "${@:3}" ;;
  perf)
    # 构建与测量各自按普通任务进锁；帧与回合时长随机器忙闲变，看结束时的负载，前后对比以指令数为准
    # xcodebuild 的标准输出与错误已在 xcb 里并成一路写进 build.log；排队、用时、入口的报错走终端的标准错误，不进日志
    # CUEPAD_PERF_APP：不构建，用本检出的测量脚本量别的检出构建好的 App（perf-ab.py：两边同一份测量口径）
    app="${CUEPAD_PERF_APP:-$app}"
    if [ -z "${measuring:-}" ] && [ -z "${CUEPAD_PERF_APP:-}" ]; then
      status=0
      "$0" build-perf "$platform" >"$DERIVED/build.log" || status=$?
      if [ "$status" != 0 ]; then
        {
          echo "perf 的构建失败（退出码 ${status}；75 是排队超时，124 是任务超时，其余多半是 xcodebuild 的）。完整输出在 $DERIVED/build.log；排队与入口的报错在上面的终端输出里，不在日志里。"
          echo "日志里的 error 行（最多 10 条，早先的错误常在末尾之前）："; grep -a 'error:' "$DERIVED/build.log" | head -10 || true
          echo "日志末尾 30 行（只是末尾，不是全部）："; tail -30 "$DERIVED/build.log"
        } >&2
        exit "$status"
      fi
    fi
    if [ -z "${measuring:-}" ]; then
      xc_enter "$([ "$platform" = ios ] && echo "$CUEPAD_IOS_DEVICE")" "$0" perf-measure "${@:2}"  # 已在锁里（脚本调脚本）时直接返回，往下量
    fi
    # iOS 每次从刚开机的模拟器量（perf.py 头注释），量完开着留给别的任务
    if [ "$platform" = ios ]; then xcrun simctl shutdown "$device" 2>/dev/null || true; phase 开机 sim_boot "$device"; fi
    CUEPAD_PERF_DEVICE="${device:-}" exec python3 "$APPLE_DIR/scripts/perf.py" "$perf_kind" "$platform" "$app" ${perf_args[@]+"${perf_args[@]}"} ;;
esac
