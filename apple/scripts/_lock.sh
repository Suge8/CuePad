# shellcheck shell=bash
# xc.sh 的入口锁，三条规则：
# 1. 同一检出一次一个任务（<检出>/apple/.derived/xc.lock）：同一产物目录上的两个 xcodebuild 会抢构建数据库、互相覆盖产物。
#    不同检出之间不设上限：实测同时 9 个增量编译测试，不排队比限 3 个快（链接、签名、起测试宿主时 CPU 空着，并发正好填上）。
#    代价是十来个检出一起编时把 CPU 占满，所以编译都让路（下面的 xcodebuild、swift）。
#    前台的 Mac 测量（perf mac … -CuePadForeground YES）也照普通任务跑：整机独占要先关闸门排空在跑的任务（实测每次 10–18 分钟），挡住所有检出的新任务，得不偿失。
#    机器忙时帧与回合时长不可比，perf 结束的用时行带着 1 分钟负载（高于核数就只比指令数）。
# 2. iOS 的测试、截图、录屏、测量从全机共 SIM_SLOTS 个槽位里领一个（每个槽位一把锁，见 _sim.sh），全占着就等空出一个。
#    每个槽位同一时刻最多开着一台"CuePad <机型> #<槽位号>"：换机型时先关掉这个槽位上别的机型的；领槽位时先挑已开着这一机型的，少重开机。
#    机型再多，全机开着的 CuePad 模拟器也不超过 SIM_SLOTS 台（按机型各开一池、不关时，实测同时开了 16 台、交换区满）。
# 3. 描述文件全机一份（provision.py 的 PROFILES_DIR）：provision 重建时先删同名的旧文件，别的检出正在归档、导出或给构建嵌描述文件就读不到（#63）。
#    所以从生成描述文件到最后一个用它的签名步骤，全机一次一个，锁就是这个目录：signing_begin 让脚本打开它、在上面排队拿锁，signing_end 关掉。
#    这把锁跟着脚本的描述符传给它起的进程：脚本失败退出时放，脚本被 kill 而 xcodebuild 还在归档时等它也结束才放。
#    它不受 HOLD_LIMIT 管，排队照样有 LOCK_WAIT 与持有者列表。
#    用它的：发版与真机（release-*.sh）、独立的 xc.sh provision、读描述文件的 CUEPAD_SIGN=development 构建。公证、上传不用描述文件，不在锁里。
# 锁都是 flock，规则 1、2 只由这里的入口进程持有（Python 打开的文件不传给子进程），它退出时内核释放，崩了也不留死锁。持有者把 CUEPAD_SIM=<槽位号，没领为空> 传给子进程，
# 脚本再调脚本不重复进锁。任务最多跑 HOLD_LIMIT 秒，超了连同它起的全部进程结束，防止卡死的任务一直占着；模拟器准备另受 SIM_PREP_LIMIT 管（它在任务开始前，HOLD_LIMIT 管不到）。
# 谁拿着锁记在运行目录（app_env.py 的 RUNTIME）的 holders/<PID>.json（同一份登记也记 Mac 实例位、同步测量与发布的锁，_lock.py 头注释）（PID、检出、完整命令行、持有的每把锁与真正拿到它的时刻、在等的锁），入口退出时删掉；
# 被 KILL 留下的、PID 已不是那个进程的，读的人当场清掉。排队时开头与每 LOCK_REPORT 秒列一次持有者：每把锁持有了多久（不含排队），命令截成一行，
# 停住的进程标出来（它不受时限管）；命令太长被截断时给出登记文件（完整命令在那里）；
# 没有登记的持有者不等于锁空着（刚拿到还没登记、被结束的发版留下的子进程仍开着锁文件）：这时报告改列锁文件路径、只读排查（lsof）与下一步，不说"马上空出"；
# 等满 LOCK_WAIT 秒还没轮到就列出持有者、以 75 退出，不静默挂着；等待与用时都按单调钟算，调系统时间不改期限。
# 任务结束时入口往 stderr 打一行用时：排队、命令自己量的段、其余（测试、实例、没单列的开机），加 1 分钟负载。命令量段用 phase <名> <命令…>：
# 跑命令、把用时记给入口（环境变量 CUEPAD_PHASES 指的文件），退出码照传。
# 用法：xc_enter <机型，不要模拟器给空串> <命令…>，在锁里 exec 这条命令（通常是 "$0" "$@"）。
# 拿锁、登记、守时限、打用时的是 _lock.py，这里只放常量与入口。

SIM_SLOTS=4
# 任务时限从测试时限推出：一个测试最长跑 TEST_TIME_LIMIT 秒（正常的几秒内跑完，最慢的也不到一分钟；挂住的曾让测试宿主停了 34 分钟没人发现），
# 任务要装得下它加编译与起宿主的余量；评测给 CUEPAD_TEST_TIME_LIMIT=3600 时，任务时限跟着变大，不会在测试时限之前被锁杀掉
TEST_TIME_LIMIT=${CUEPAD_TEST_TIME_LIMIT:-120}
# 云端的 runner 冷编 check 要 25–30 分钟（本机约 4 分钟），贴着 1800 秒，慢一点就被掐成红的：那边给 CUEPAD_HOLD_LIMIT（swift.yml）
HOLD_LIMIT=${CUEPAD_HOLD_LIMIT:-$((TEST_TIME_LIMIT + 600 > 1800 ? TEST_TIME_LIMIT + 600 : 1800))}
LOCK_REPORT=30
# 拿到锁之后、起命令之前的模拟器准备（列出开着的、关旧的）：simctl 挂住时不占着检出锁与槽位等到任务时限，超了结束自己起的 simctl、报错退出。机器很忙时给 CUEPAD_SIM_PREP_LIMIT=<秒>
SIM_PREP_LIMIT=${CUEPAD_SIM_PREP_LIMIT:-120}
# 前面的任务都受 HOLD_LIMIT 管，正常排队等不过一个任务的时限（另留收尾的余量）；超过它，是前面有停住的进程、
# 或排着不止一件长任务，报出来让人处理。等得起更久的给 CUEPAD_LOCK_WAIT=<秒>
LOCK_WAIT=${CUEPAD_LOCK_WAIT:-$((HOLD_LIMIT + 300))}

# 编译让路：降到 utility 档，编译器是它的子进程、一起降，用户在用的程序、测试与模拟器先拿 CPU，剩下的全给编译。
# 不降的话，14 核上多 40 个编译进程，别的程序里普通线程的活六七成要晚到，慢的 0.35 秒（主线程系统本来就护着）；nice 没有用，和不降一样。
# 盖住命令名，新写的调用不会漏。跑测试的那一步不降：它有时限，和编译抢输了会等到超时。
xcodebuild() {
  case " $* " in *" test-without-building "*) command xcodebuild "$@" ;; *) taskpolicy -c utility xcodebuild "$@" ;; esac
}
swift() { taskpolicy -c utility swift "$@"; }

# 不用 || 接退出码：那会让函数体里的 set -e 失效（sim_boot 这类靠它半路停下）。失败又没人接着时脚本照 set -e 退出，这一段不记，进"其余"
phase() {
  local name="$1" began=$SECONDS; shift
  "$@"
  local status=$?
  echo "$name $((SECONDS - began))" >>"${CUEPAD_PHASES:-/dev/null}"
  return $status
}

xc_enter() {
  [ -z "${CUEPAD_SIM+set}" ] || return 0
  local model="$1"; shift
  exec python3 "$APPLE_DIR/scripts/_lock.py" task "$HOLD_LIMIT" "$LOCK_WAIT" "$LOCK_REPORT" "$SIM_PREP_LIMIT" "$SIM_SLOTS" "$model" "$@"
}

# 规则 3。描述符固定 9（macOS 自带的 bash 3.2 没有 {变量} 分配）；登记挂在本脚本（$$）名下。
# 不嵌套：持着锁的脚本再 begin（含调 xc.sh provision）会等自己
signing_begin() {
  exec 9<"$(python3 "$APPLE_DIR/scripts/provision.py" profiles-dir)"
  SIGNING_RECORD="$(python3 "$APPLE_DIR/scripts/_lock.py" signing "$LOCK_WAIT" "$LOCK_REPORT" $$ 9)"
}

signing_end() {
  exec 9<&-
  rm -f "$SIGNING_RECORD"
}
