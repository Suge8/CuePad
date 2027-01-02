#!/usr/bin/env python3
"""合并前的整套检查（xc.sh gate）：几段同时跑，全绿才过。land.py 在专用检出里对「最新主干加排着的 PR」跑它；平时改代码只跑自己碰到的测试，不用跑它。
带一段（xc.sh gate test mac -only-testing:…）就在同样的环境里只跑这一段：land.py 确认是不是偶发、找是谁弄红的时用。
gate.py touched 只问相对主干动到程序没有，没动到以 1 退出：贡献者的云端检查用（pr.yml）。

每段是一条能单独重跑的 xc.sh 命令，产物目录各一份（xc.sh 的 DERIVED）。整段没过的（编译、lint、没跑起来）当场叫停其余的；用例红了让其余的跑完，一次看全。
主干上的每一版都过了这道门，所以相对 origin/main 没动到的那几段不跑，结果和主干那一遍一样（LANES）。钉住的真 Agent 缺一家就红。
package 编出来的就是合并后发到测试通道的那个包（release.py）。
跑到头才写 apple/.derived/gate.json，land.py 只认它。red 与 unrun 里的 run 都是 xc.sh 的参数，全部重跑到绿，这个提交就整套过了：
  red    红的每段一条：run（只重跑它红的那部分）、why（用例与原因，或输出的末尾）
  unrun  不红也不绿的：被叫停的（why 为空），与点名的用例一条也没对上的
  flaky  头一遍红、只重跑它就过的用例与原因"""
import json
import os
import shlex
import signal
import subprocess
import sys
import time
from glob import glob

sys.dont_write_bytecode = True
from _lock import clock, processes  # noqa: E402
from app_env import APPLE, CHECKOUT  # noqa: E402
from app_proc import descendants  # noqa: E402
from test_summary import NO_MATCH  # noqa: E402

XC = f"{APPLE}/scripts/xc.sh"
OUT = f"{APPLE}/.derived/gate.json"

def besides(*paths):
    """仓库里除了这些都算（git 的路径写法）"""
    return [".", *(f":(exclude){path}" for path in paths)]


# 每段与它编的、读的。写成「除了它看不到的都算」：新加的文件缺省会跑
ASIDE = ("docs", "landing", "design", ".github", ".pi", "README*.md", "CHANGELOG.md", "AGENTS.md")
# 编正式包要的，与其中装进用户手里那份的：动了后一种才有新版要发（release.py）
PACKAGE = besides(*ASIDE, "relay", "apple/App/Tests", "apple/CuePadKit/Tests")
SHIPPED = [*PACKAGE, ":(exclude)apple/scripts"]
LANES = [
    (["lint"], besides()),
    (["package"], PACKAGE),
    (["test", "kit"], besides(*ASIDE, "relay", "apple/App", "apple/CuePad.xcodeproj", "apple/Vendor")),
    (["test", "mac"], besides(*ASIDE)),
    (["test", "ios", "-only-testing:CuePadTests"], besides(*ASIDE)),
]
# 真 Agent 用例（CueBridgeTests/RealAgents.swift）跑全量的：Kit 里除了不和 Agent 打交道的这几个模块都算。没动到时只跑每家的冒烟
AGENTS = ["apple/CuePadKit", "apple/scripts/agents.py", *(f":(exclude)apple/CuePadKit/{kind}/{module}*" for kind in ("Sources", "Tests") for module in ("CueText", "CueStore", "CueSync", "CueEditor", "CueScreen"))]

# 对话停在哪的那一组（ChatPlaceTests）：对话里画的都在这一个目录，动了才跑
PLACE = ["apple/App/Sources/UI/Shared/Components", "apple/App/Tests/ChatPlace"]


def touched(paths):
    """相对主干动到这些路径没有"""
    return subprocess.run(["git", "-C", CHECKOUT, "diff", "--quiet", "origin/main", "--", *paths]).returncode != 0


def finished(lane, code, output):
    """这一段的 (没过的那条或 None, 偶发)。测试的向它的结论页要（test_summary.py）；没有红的用例却没过的，整段重跑才重现得了"""
    report = {"red": None, "flaky": []}
    if lane[0] == "test" and os.path.exists(page := f"{APPLE}/.derived/test-{lane[1]}.json"):
        with open(page) as f:
            report = json.load(f)
    return report["red"] or ({"run": lane, "why": "\n".join(output.strip().splitlines()[-25:])} if code else None), report["flaky"]


def stop(jobs):
    """叫停，等它们起的进程都走了才返回：留下的会和接着跑的抢构建数据库。十秒还不走的强制结束"""
    began = processes([pid for job in jobs for pid in [*descendants(job.pid), job.pid]])
    for tick in range(100):
        left = [pid for pid, (state, start) in processes(list(began)).items() if start == began[pid][1] and not state.startswith("Z")]
        if not left:
            return
        for pid in left if tick in (0, 50) else []:
            try:
                os.kill(pid, signal.SIGKILL if tick else signal.SIGTERM)
            except ProcessLookupError:
                pass
        time.sleep(0.2)


def main(asked):
    if asked == ["touched"]:
        return 0 if touched(besides(*ASIDE)) else 1
    lanes = [asked] if asked else [lane for lane, paths in LANES if touched(paths)]
    if spared := [shlex.join(lane) for lane, _ in LANES if not asked and lane not in lanes]:
        print(f"相对主干没动到、不跑的：{'、'.join(spared)}", flush=True)
    agents = "all" if asked or touched(AGENTS) else "smoke"
    place = "on" if asked or touched(PLACE) else "off"
    for old in [*glob(OUT), *glob(f"{APPLE}/.derived/test-*.json")]:
        os.remove(old)
    subprocess.run([XC, "agents", "install"], check=True, stdout=sys.stderr)
    env = dict(os.environ, TEST_RUNNER_CUEPAD_AGENT_MATRIX="full", TEST_RUNNER_CUEPAD_AGENT_TESTS=agents, TEST_RUNNER_CUEPAD_PLACE_TESTS=place)
    began, running, red, unrun, flaky = time.monotonic(), [], [], [], []
    for lane in lanes:
        path = f"{APPLE}/.derived/gate-{'-'.join(lane[:2])}.log"
        with open(path, "w") as log:
            running.append((lane, path, subprocess.Popen([XC, *lane], stdout=log, stderr=subprocess.STDOUT, env=env)))
    try:
        # 一次收一段，靠前的先收：同一个编译错几段一起报时，只留最便宜的那段去找是谁
        while running and not (red and red[-1]["run"] in lanes):
            item = next((item for item in running if item[2].poll() is not None), None)
            if not item:
                time.sleep(0.5)
                continue
            running.remove(item)
            lane, path, job = item
            failure, shaky = finished(lane, job.returncode, open(path, errors="replace").read())
            if failure:
                (unrun if job.returncode == NO_MATCH else red).append(failure)
            flaky += shaky
            print(f"{'红' if failure else '绿'} {shlex.join(lane)} {clock(time.monotonic() - began)}（{path}）", flush=True)
    finally:
        stop([job for _, _, job in running])
    unrun += [{"run": lane, "why": ""} for lane, _, _ in running]
    with open(OUT, "w") as f:
        json.dump({"red": red, "unrun": unrun, "flaky": flaky}, f, ensure_ascii=False)
    for failure in red + unrun:
        print(failure["why"] or "别的段先没过，它被叫停", f"重跑：apple/scripts/xc.sh {shlex.join(failure['run'])}", sep="\n")
    return 1 if red or unrun else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
