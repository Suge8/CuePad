# shellcheck shell=bash
# 被 xc.sh source：`xc.sh test <mac|ios|ipad|kit> [xcodebuild 参数…]` 的全部（编译、跑、过滤输出、收尾结论）。
# 用到 xc.sh 的 APPLE_DIR、DERIVED、platform、destination、device、TEST_TIME_LIMIT（调用时才读）；参数原样是 xc.sh 的 "$@"。
# 退出码由结论页给（test_summary.py；exec，不返回）。
# kit <命令…>：换成 CuePadKit 包的方案与产物目录跑它；xcodebuild 只在包目录里认得这个方案
kit() (
  cd "$APPLE_DIR/CuePadKit"
  project=(-scheme CuePadKit-Package) build_settings=() DERIVED="$DERIVED/kit-$platform" app="$DERIVED/Build/Products"
  "$@"
)

xc_test() {
  # 用例断言的是中文界面：不随跑测试那台机器的系统语言变。
  # 红了不收系统诊断：Xcode 默认给模拟器做一次 sysdiagnose，红一条就多等十几分钟（实测 11 分 26 秒），原因看结果包就够
  limits=(-test-timeouts-enabled YES -default-test-execution-time-allowance "$TEST_TIME_LIMIT" -maximum-test-execution-time-allowance "$TEST_TIME_LIMIT" -testLanguage zh-Hans -testRegion CN -collect-test-diagnostics never)
  # 整套跑：没收窄到套件或用例（-only-testing 只给到测试目标也算整套）
  whole=1
  for argument in "${@:3}"; do case "$argument" in -only-testing:*/*|-skip-testing:*) whole="" ;; esac; done
  # 一个测试进程里同时跑几条（Swift Testing 的并行宽度；不限时它把用例全数同时起）。Mac 与 Kit 按核数给：用例起真 Agent 进程，3 核的 CI 机器上
  # 同时起几十个，不少等到超时（实测 76 条）。手机三核一条：用例都在一个主线程上画界面，14 核上 4 条同时跑 1 分 08 秒，14 条反而 1 分 25 秒、还偶发红。
  # CUEPAD_TEST_WIDTH 覆盖
  cores="$(sysctl -n hw.ncpu)"
  export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${CUEPAD_TEST_WIDTH:-$((${device:+1}0 ? cores / 3 : cores))}"
  # Kit 的五个测试包各起一个进程同时跑，也是三核一个（实测 2 分 22 秒 → 1 分 18 秒）。App 只有一个测试包，开了没用，在模拟器上还会克隆出一台新的
  if [ -n "$whole" ] && [ "$platform" = kit ]; then limits+=(-parallel-testing-enabled YES -maximum-parallel-testing-workers "$((cores / 3))"); fi
  # 先开好领到的模拟器（并瘦身，见 _sim.sh），xcodebuild 就用开着的这台。
  # 再卸掉上一次装的 App：它开着的实时活动在重装时被系统结束，系统随即把 App 叫到后台（不带测试的环境），
  # 正撞上测试宿主的启动，测试进程就连不上（"The test runner hung before establishing connection"）。卸掉时活动一起没了，没有这一下
  if [ -n "${device:-}" ]; then phase 开机 sim_boot "$device"; xcrun simctl uninstall "$device" "$CUEPAD_APP_ID"; fi
  # 屏幕上只留编译的警告与错误、失败的用例（带原因）与汇总：编译的每一步、App 与测试宿主的日志、每条用例的开始与通过一次就是几千行，
  # 会把失败挤出 Agent 的输出上限。所以先 -quiet 编（只出警告与错误），再不带 -quiet 跑（-quiet 连失败的原因也吞掉），跑的输出滤掉上面那些；
  # 完整输出写进 log
  log="$APPLE_DIR/.derived/test-$platform.log"; : >"$log"; echo "完整输出（含 App 日志）：$log" >&2
  # 这一次的结果包放在各自的产物目录（build_and_run 写，结论页读）；先清掉上一次的，编不过时不会读到旧的
  case "$platform" in kit) results=("$DERIVED/kit-kit") ;; mac) results=("$DERIVED") ;; *) results=("$DERIVED" "$DERIVED/kit-$platform") ;; esac
  rm -rf "${results[@]/%//run.xcresult}" "${results[@]/%//again.xcresult}"
  zwsp="$(printf '\342\200\213')"  # Swift Testing 在部分行首加零宽空格
  # 噪音：开始与通过的逐条记录（留着「✔ Test run with」汇总与失败）、跳过（汇总里按原因列）、XCTest 的空汇总（Executed 0 tests 只数 XCTest，Swift Testing 的在汇总里）、Xcode 与系统的杂讯
  noise="^($zwsp)*(➜ |↳ (Testing Library Version|Target Platform)|✔ Suite .* passed after|✔ Test ([^ (]+\\(|\").* passed after)|^Test ([Cc]ase|[Ss]uite) .* (started|passed|skipped|recorded an expected failure)|^[[:space:]]+Executed [0-9]+ tests?, with 0 failures"
  noise+='|DVTAssertions|IDETestOperationsObserverDebug|IDERunDestination|^(Details|Object|Method|Thread): |^Please file a bug|^\{ platform:|^--- xcodebuild: WARNING: Using the first|^CoreGraphics PDF has logged'
  noise+='|^Testing started$|^(Command line invocation|Build settings from command line|Resolve Package Graph|Resolved source packages)|^    (/Applications/|[A-Z_]+ = )|^  (CuePadKit|SparkleBinary): '
  # 多行的记录：日志记录以时间戳起头（SQLite 报错带多行语句、WebKit 的 XPC 沙箱报错），Swift Testing 的「◇ Test case passing … started」带着多行的参数值
  # （XCTestOutputBarrier 还会把它们的行首切碎，所以「◇ Test」不限行首）。后续行没有记号，跟着记录头一起丢，丢到下一条别的输出起头
  head="^($zwsp)*[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+[+-][0-9]{4} [^ ]+\\[[0-9]+:[0-9a-f]+\\] |◇ (Test|Suite) "
  start="^($zwsp)*(◇|✔|✘|↳|➜|Test |Testing |/|\\*\\*|Failing tests|[0-9]{4}-)"
  shown() {
    # 正则走环境变量：awk -v 会再解一遍反斜杠。按字节比（LC_ALL=C）：几个测试进程同时往外写，会把一个字切成两半，按字比的 awk 碰到就报错退出
    tee -a "$log" | NOISE="$noise" HEAD="$head" START="$start" LC_ALL=C awk '
      BEGIN { noise = ENVIRON["NOISE"]; head = ENVIRON["HEAD"]; start = ENVIRON["START"] }
      NF == 0 { next }
      $0 ~ start { dropping = 0 }
      $0 ~ head { dropping = 1; next }
      $0 ~ noise || dropping { next }
      { print; fflush() }'
  }
  # 编译只认收窄参数（只编要跑的测试目标）；-test-iterations 这类只给跑的那一步。
  # 整套跑红了，只把红的那几条换个新进程再跑一遍，过了算偶发（结论页单列）：不用整套重来，测试宿主崩了也接得上。点名跑的不重试，红就是红。
  # 不用 xcodebuild 的 -retry-tests-on-failure：带上换新进程的 -test-repetition-relaunch-enabled 时，它把 Swift Testing 整套再跑一遍（Xcode 27.0 实测）
  build_and_run() {
    local a narrow=() red=(); for a in "$@"; do case "$a" in -only-testing:*|-skip-testing:*) narrow+=("$a") ;; esac; done
    xcd "${narrow[*]:-all}" ${narrow[@]+"${narrow[@]}"} || return
    # 整套跑（合并前的门与云端）时编译警告与没对齐的界面字也不放过，不等跑完用例
    if [ -n "$whole" ]; then
      no_warnings "$DERIVED/warnings-$platform" || return
      if [ "$platform" = ios ]; then python3 "$APPLE_DIR/scripts/strings.py" check || return; fi
    fi
    if xcb test-without-building -resultBundlePath "$DERIVED/run.xcresult" "${limits[@]}" "$@"; then return 0; fi
    [ -n "$whole" ] || return 1
    while IFS= read -r a; do red+=("$a"); done < <(python3 -I "$APPLE_DIR/scripts/test_summary.py" red "$DERIVED/run.xcresult")
    [ "${#red[@]}" -gt 0 ] || return 1
    xcb test-without-building -resultBundlePath "$DERIVED/again.xcresult" "${limits[@]}" "${red[@]}"
  }
  # iOS/iPad：同一个入口也在模拟器上跑 CuePadKit 的测试（iOS 编辑器等只在这里跑；macOS 上的 Kit 测试是 test kit）。
  # 带了收窄参数（-only-testing 等）时只跑 App 那部分；两部分都跑完再按其一失败退出。
  # 点名真 Agent 的套件或用例时跑全量档：冒烟档会把点名的跳过（RealAgents.swift）
  if [[ " ${*:3}" == *" -only-testing:CueBridgeTests/Real"* ]]; then export TEST_RUNNER_CUEPAD_AGENT_TESTS="${TEST_RUNNER_CUEPAD_AGENT_TESTS:-all}"; fi
  status=0
  if [ "$platform" = kit ]; then
    kit build_and_run "${@:3}" | shown || status=$?
  else
    build_and_run "${@:3}" | shown || status=$?
    if [ "$platform" != mac ] && [ "$#" -le 2 ]; then kit build_and_run | shown || status=$?; fi
  fi
  exec python3 -I "$APPLE_DIR/scripts/test_summary.py" page "$log" "$status" "$platform" "${results[@]}"
}
