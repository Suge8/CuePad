# shellcheck shell=bash
# 被 xc.sh source：怎么调 xcodebuild（xcb、xcd），与构建前判断这份源码是不是已经编过（built），编过就跳过 xcodebuild。
# 用到 xc.sh 的 APPLE_DIR、DERIVED、platform、configuration、destination、app、build_settings（调用时才读）。
#
# 源码没变就跳过：代码没动时空编也要 3–133 秒（随负载）。指纹 = HEAD + 相对 HEAD 的改动内容 + 未跟踪文件的内容 + 平台、配置、构建设置、
# CUEPAD_SIGN + Xcode 的版本号（换 Xcode 即换 SDK）。工程文件、Package.resolved、xcconfig、CuePadKit 都在 apple/ 里，一并算；
# apple/ 之外没有构建的输入，scripts/ 里没有（工程里没有脚本阶段，xc.sh 给的设置已算进去）。
# 指纹文件第一行是指纹，其后每行是这份源码已编过的范围：all（整套测试目标）或一组收窄参数（-only-testing 只编那几个）。
# 要的范围编过、或已编过 all 就跳过；shot、run 只要 App，编过任何范围都行。换了源码从头记。
# 指纹在构建成功后才记、构建前先删（被打断的构建留不下旧指纹），产物不在也不跳。构建中途改了源码不会误跳：指纹取在构建前。
build_key() {
  {
    git -C "$APPLE_DIR" rev-parse HEAD
    git -C "$APPLE_DIR" diff HEAD --binary -- . ':(exclude)scripts'
    (cd "$APPLE_DIR" && git ls-files -o --exclude-standard -z -- . ':(exclude)scripts' | xargs -0 shasum -a 1)
    plutil -extract ProductBuildVersion raw "${DEVELOPER_DIR:-$(xcode-select -p)}/../version.plist"
    printf '%s\n' "$platform" "$configuration" "${CUEPAD_SIGN:-}" ${build_settings[@]+"${build_settings[@]}"}
  } | shasum -a 1
}
# built <指纹文件> <产物> <范围：app|all|收窄参数> <构建命令…>：这份源码编过所要的范围且产物在就跳过，否则构建并记下
built() {
  local keyfile="$1" product="$2" need="$3" key covered=""; shift 3
  key="$(build_key)"
  [ "$(head -1 "$keyfile" 2>/dev/null)" != "$key" ] || covered="$(tail -n +2 "$keyfile")"
  if [ -e "$product" ] && [ -n "$covered" ] && { [ "$need" = app ] || grep -qxF -e all -e "$need" <<<"$covered"; }; then return 0; fi
  rm -f "$keyfile"
  warned=0
  phase 编译 "$@" || return
  # 编出了自己源文件的警告（xcb 置 warned）：不记"编过"，下一次照编，check 才看得到它（`own_warnings`）
  [ "$warned" = 0 ] || return 0
  [ "$need" != app ] || need=all
  { printf '%s\n' "$key"; [ -z "$covered" ] || printf '%s\n' "$covered"; printf '%s\n' "$need"; } >"$keyfile"
}

# 系统 SDK 的预编译模块（约 166 个，冷编前 10 秒都在生成它们）所有检出共用一份：Xcode 默认就放在各工程共用的 DerivedData 根下，
# 这里的产物目录按检出分开，不指定就每个新检出从头编一遍。实测换检出路径照样命中，冷编约快 17%。删 .derived 不会清掉它
shared_cache="$HOME/Library/Caches/cuepad-xc"
shared_modules=(SDK_EXPLICIT_MODULES_OUTPUT_PATH="$shared_cache/SDKExplicitPrecompiledModules" MODULE_CACHE_DIR="$shared_cache/ModuleCache.noindex" SDK_STAT_CACHE_DIR="$shared_cache")
# 包产品被 App 与测试目标共用而改编成动态框架时（见 xcd 的注释），Xcode 按改编前的静态目标对账依赖，
# 每次都报 "'CueStore' is missing a dependency on 'CueText'"：动态的 CueStore 实际链着 CueText.framework，是误报。
# 目标之间的依赖都写在工程与包的声明里，真缺依赖会在编译时报"找不到模块"，所以整个关掉这项诊断。
quiet_diagnostics=(DIAGNOSE_MISSING_TARGET_DEPENDENCIES=NO)

# own_warnings <记录文件> < 编译输出：从中挑出本检出自己的 Swift 源文件（App 与 CuePadKit 下；Kit 的 .build、第三方包与生成的代码都不在这两处）的警告，
# 写进记录文件（xc.sh check 见到非空就失败），并碰一下这些文件：增量编译不重编没改的文件，没改的文件上的警告就不再打出来，
# 碰过之后下一次构建（不论 check、test 还是 shot）照样重编它、警告照样再报。没有警告时返回 0。
own_warnings() {
  local record="$1"
  { grep -aE "^$APPLE_DIR/(App|CuePadKit)/[^:]+\.swift:[0-9]+:[0-9]+: warning: " || true; } | { grep -av "^$APPLE_DIR/CuePadKit/\.build/" || true; } | sort -u >"$record"
  cut -d: -f1 "$record" | sort -u | while IFS= read -r file; do touch "$file"; done
  [ ! -s "$record" ]
}

# check 的 Kit 构建，连测试目标一起编：真 Agent 的用例按家逐个列举（switch AgentKind），不编它们的话加一家要到签核才红。
# swift build 的增量同样不重报没改的文件，同 xcb 记进 .build/warnings、碰那些文件
kit_build() {
  local log status=0
  log="$(mktemp)"
  echo "原始输出：$log" >&2
  (cd "$APPLE_DIR/CuePadKit" && swift build --build-tests --quiet) 2>&1 | tee "$log" || status=$?
  own_warnings "$APPLE_DIR/CuePadKit/.build/warnings" <"$log" || true
  # --quiet 下编译错误只剩一句 "Build failed"，诊断不打：失败时不带它再编一遍（增量，几秒）把诊断打出来
  if [ "$status" != 0 ]; then (cd "$APPLE_DIR/CuePadKit" && swift build --build-tests 2>&1 | grep -v '^\[') >&2 || true; else rm -f "$log"; fi
  return $status
}

# check 的 Mac 整模块编译：归档是整模块编译，有些诊断（如 nonisolated 类型里静态存非 Sendable 值）只有整模块才报、与优化档位无关，所以用 Debug 加整模块编一遍（不签名）。
# Mac 独有的代码也只在这里编到，连测试目标（iOS 那份编不到 #if os(macOS) 的测试，它们的警告只在这里报）。产物与 Debug 增量构建分开，免得交替时互相作废
wmo_build() {
  platform=mac; DERIVED="$APPLE_DIR/.derived-wmo"; destination='platform=macOS,arch=arm64'; app="$DERIVED/Build/Products/Debug/CuePad.app"
  build_settings=(SWIFT_COMPILATION_MODE=wholemodule CODE_SIGNING_ALLOWED=NO)
  mkdir -p "$DERIVED"; built "$DERIVED/build-key" "$app" all xcb -quiet build-for-testing
}

# check 的 App 不带 DEBUG 的编译（release_build mac|ios，iOS 编模拟器）：别处（check、test、带 DEBUG 的 perf）都编 DEBUG 那边，#if DEBUG 的另一边只有正式版编，不在这里编就到发版才红。
# 只编 App：测试用的造数据（Kit 的 Seed.swift）只在 DEBUG 里。按文件增量、不签名，产物目录各平台一份（并行跑，共用一份会抢构建库）。
# 本机用 Debug 配置去掉 DEBUG（改一个文件快约半分钟）；云端设 CUEPAD_RELEASE_CONFIGURATION=Release（swift.yml）让 Mac 那遍编正式版那一档（整模块、-O），只开优化才报的合并后就露出。
# iOS 那遍两边都用 Debug 配置：它只为编到 #if DEBUG 的另一边，云端再加一遍整模块 -O 的编译，check 就从 33 分钟涨过 40 分钟的任务时限（#546 合并后那一遍红在这里）
release_build() {
  platform="$1"; build_settings=(SWIFT_ACTIVE_COMPILATION_CONDITIONS= CODE_SIGNING_ALLOWED=NO)
  case "$platform" in
    mac) configuration="${CUEPAD_RELEASE_CONFIGURATION:-Debug}"; DERIVED="$APPLE_DIR/.derived-release"; destination='platform=macOS,arch=arm64'; app="$DERIVED/Build/Products/$configuration/CuePad.app" ;;
    ios) configuration=Debug; DERIVED="$APPLE_DIR/.derived-release-ios"; destination='generic/platform=iOS Simulator'; app="$DERIVED/Build/Products/$configuration-iphonesimulator/CuePad.app"
      build_settings+=(ARCHS=arm64) ;;
  esac
  mkdir -p "$DERIVED"; built "$DERIVED/build-key" "$app" app xcb -quiet build
}

# no_warnings <iOS 那份记录>：check 的最后一道，Kit、Mac 整模块、两端不带 DEBUG 与 iOS 五处构建记下的自己源文件的警告，有一条就列出来、失败。
# 跳过了编译的那一处读的是上一次的记录：有警告的构建不记编过（`built`），跳得过的一定是没警告的那次
no_warnings() {
  local warnings
  warnings="$(cat "$APPLE_DIR/CuePadKit/.build/warnings" "$APPLE_DIR/.derived-wmo/warnings-mac" "$APPLE_DIR/.derived-release/warnings-mac" "$APPLE_DIR/.derived-release-ios/warnings-ios" "$1" 2>/dev/null | sort -u || true)"
  [ -n "$warnings" ] || return 0
  printf '%s\n' "$warnings"
  echo "check 不过：上面 $(grep -c . <<<"$warnings") 条编译警告在本检出自己的源文件里，修掉再提交" >&2
  return 1
}

# 退出码即 xcodebuild 的退出码（pipefail）。-quiet 下只有警告的编译步骤会被打成
# "error: the following command failed with exit code 0 but produced no further output"——不是失败，滤掉这一行免得误读。
# 自己源文件的警告记进 $DERIVED/warnings-<平台>（`own_warnings`），有就置 warned（`built` 据此不记编过）。
xcb() {
  local log status=0
  log="$(mktemp)"
  echo "原始输出：$log" >&2
  xcodebuild -project "$APPLE_DIR/CuePad.xcodeproj" -scheme CuePad -configuration "$configuration" \
    -destination "$destination" -derivedDataPath "$DERIVED" "$@" \
    "${shared_modules[@]}" "${quiet_diagnostics[@]}" ${build_settings[@]+"${build_settings[@]}"} 2>&1 \
    | tee "$log" | { grep --line-buffered -v 'failed with exit code 0 but produced no further output' || true; } || status=$?
  own_warnings "$DERIVED/warnings-$platform" <"$log" || warned=1
  [ "$status" != 0 ] || rm -f "$log"
  return $status
}

# Debug 一律连测试目标一起编（build-for-testing），与 test 同一张构建图：测试目标也链接 CuePadKit 时，Xcode 把被几个目标共用的
# 包产品改编成动态框架，只编 App 时却静态链接。两种编法交替时，一边留下的旧模块会被另一边的 App 编译读到（报"没有这个成员"、
# 改了存储属性后一启动就崩在 Kit 的释放里），每次切换还要重新链接、签名。测量用的 Release（build-perf）不编测试，不受影响
# 第一个参数是范围（见 _build.sh 的 built），其余收窄参数原样给 xcodebuild
xcd() { local need="$1"; shift; built "$DERIVED/build-key-$platform" "$app" "$need" xcb -quiet build-for-testing "$@"; }
