#!/usr/bin/env python3
"""偶发的卡死与画错找法：起一份 iPhone 隔离实例（xc.sh run），像没看过说明书的人那样随机点、滑（axe，按 UDID 投递，不动前台）。
点之前问系统那一点上是什么（axe describe-ui --point）：多半挑有东西的点，点中的记下名字。位置只按屏幕大小随机，界面改了不用跟着改。
App 里的看守（MainThreadWatch）在主线程一轮事件循环超过 1 秒时往库目录的 Diagnostics 写一份 freeze，缓过来再补上时长。没缓过来就停手、连取三次进程的样本与一张截图，
还是没缓过来才算卡死；缓过来的只记几次、最长多久：机器忙时一轮拖上两三秒是常态。
每 LOOK_EVERY 步停一下、等动效走完截一张，交给没看过过程的模型判画面坏没坏（critic.py 的 broken）：要滑一下、点进去再回来才露出来的画错，摆好的单张截图拍不到。
用法：xc.sh explore [种子=今天的日期] [秒=600] [-- 启动参数…]（默认 -CuePadDemo YES -CuePadLongChat YES）：每天不带种子跑，走的路都不一样。
  盯一页就用启动参数直接开到那一页（如 -CuePadDemo YES -CuePadScene session）。
  一个种子跑 SEED_SECONDS 秒，没卡死换下一个种子（种子 +1），直到总时长。每个种子都重起实例、用一份新建的空库（CUEPAD_SHOT_LIBRARY 给的照用）：
  同一个种子、同样的启动参数，从同一处起、走同样的每一步。点在转场半途的那几步看时机，机器一忙就走岔，照列出的最后几步手动复现（xc.sh run 加 ui.py）。
产物在 apple/.derived/explore/（每次跑先清空）：每步一行的记录（第几步、时刻、做了什么、axe 参数）、看过的 look-<种子>-<步>.png、卡死时的 hang-<种子>-<步>-<n>.sample 与截图。
退出码：0 没卡死、没画错（看“看了几张”，机器忙时一个种子走不了几步）；1 卡死了（样本已取，实例留给你接着看，xc.sh stop 收）；2 没跑成：实例没起来、axe 点不进去，或有画面没看成（没有 pi、没回音）；3 实例自己没了（崩溃报告见 xc.sh diag）；4 有画面看着坏了（列出图与走到那里的最后几步）。
"""
import glob, json, os, random, re, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
import critic  # noqa: E402

APPLE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = f"{APPLE}/.derived/explore"
SEED_SECONDS = 150
LOOK_EVERY, SETTLED = 8, 1.2  # 每走几步看一眼；停手后等多少秒动效走完
GESTURES = {"点": 12, "竖滑": 5, "横滑": 2, "从左沿返回": 1}  # 多久来一次，按比例


class Refused(Exception):
    """axe 三次都没成：多半是模拟器不在了。"""


def axe(udid, *args):
    """上一步的动画没停时它会拒收，什么都没发出去，重发是安全的。
    机器忙时它没把握上一下的抬手送到了没有，就锁住这台的输入、在报错里写明删掉哪个文件解锁：这台模拟器只有我们在用，照它说的删掉重发。"""
    for _ in range(3):
        done = subprocess.run(["axe", *map(str, args), "--udid", udid], capture_output=True, text=True, timeout=60)
        if not done.returncode:
            return done.stdout
        if lock := re.search(r"delete (/\S+\.quarantine\.json)", done.stderr):
            os.remove(lock[1])
        time.sleep(0.5)
    raise Refused(done.stderr.strip())


def named(udid, pid, x, y):
    """那一点上这个 App 的东西叫什么；空白是 None：只有没名字的垫底容器、是系统的（状态栏），或什么都没有（那时 axe 报错，不给空结果）。"""
    found = subprocess.run(["axe", "describe-ui", "--point", f"{x},{y}", "--udid", udid], capture_output=True, text=True, timeout=60)
    if found.returncode or (there := json.loads(found.stdout))["pid"] != int(pid):
        return None
    name = there["AXLabel"] or there["AXValue"] or there["type"]
    return None if name == "Group" else str(name).replace("\n", " ")[:24]


def gesture(rng, udid, pid, width, height):
    """随机一步：给人看的说法与 axe 参数。滑动不从屏幕上下两沿起：那是系统的手势（回桌面、通知中心）。"""
    kind = rng.choices(list(GESTURES), list(GESTURES.values()))[0]
    if kind == "点":
        for _ in range(3):  # 三处都空白就点下去：收菜单、收侧栏靠的就是点空白
            x, y = rng.randrange(width), rng.randrange(height)
            if name := named(udid, pid, x, y):
                break
        return f"点「{name}」" if name else "点空白处", ("tap", "-x", x, "-y", y)
    (x0, y0), (x1, y1) = ((rng.randint(width // 10, width * 9 // 10), rng.randint(height // 10, height * 9 // 10)) for _ in range(2))
    if kind == "竖滑":
        said, x1, pace = "上滑" if y1 < y0 else "下滑", x0, (rng.choice((0.1, 0.2, 0.4)),)
    elif kind == "横滑":
        said, y1, pace = "左滑" if x1 < x0 else "右滑", y0, (rng.choice((0.1, 0.2, 0.4)),)
    else:
        said, x0, x1, y1, pace = kind, 5, width * 4 // 5, y0, (0.4, "--delta", 5)
    return said, ("swipe", "--start-x", x0, "--start-y", y0, "--end-x", x1, "--end-y", y1, "--duration", *pace)


def start(xc, launch, seed):
    """起这个种子的实例：PID、模拟器、库目录；没起来是 None。"""
    library = os.environ.get("CUEPAD_SHOT_LIBRARY") or f"{OUT}/library-{seed}"
    env = dict(os.environ, CUEPAD_SHOT_LIBRARY=library, CUEPAD_RUN_SECONDS=str(SEED_SECONDS + 300))
    run = subprocess.run([xc, "run", "ios", "--", *launch], capture_output=True, text=True, env=env)
    lines = [line.split() for line in run.stdout.splitlines() if line.split() and line.split()[0].isdigit()]
    if run.returncode or not lines:
        sys.stderr.write(run.stdout + run.stderr)
        return None
    return *lines[-1][:2], library


def explore(pid, udid, library, seed, seconds, eyes, looks):
    """跑一个种子：0 没卡死，1 卡死（已取样本），2 点不进去，3 实例没了。看过的画面记进 looks。"""
    rng, walked, old = random.Random(seed), [], set(glob.glob(f"{library}/Diagnostics/*freeze*"))

    def freezes():
        """这一趟主线程慢过的每一次多少秒，还没缓过来的是 None。"""
        notes = set(glob.glob(f"{library}/Diagnostics/*freeze*")) - old
        return [json.load(open(note))["cuepadFreeze"].get("seconds") for note in notes]

    trail = lambda: f"种子 {seed} 第 {len(walked)} 步，最后几步：" + " → ".join(walked[-LOOK_EVERY:])
    with open(f"{OUT}/{seed}.log", "w") as log:
        try:
            screen = json.loads(axe(udid, "describe-ui", "--minimal-keys"))[0]["frame"]
            began = time.time()
            while time.time() - began < seconds:
                if subprocess.run(["kill", "-0", pid], capture_output=True).returncode:
                    print(f"实例 {pid} 没了（{trail()}）")
                    return 3
                time.sleep(rng.uniform(0.05, 0.6))
                said, args = gesture(rng, udid, pid, int(screen["width"]), int(screen["height"]))
                axe(udid, *args)
                walked.append(said)
                print(json.dumps({"step": len(walked), "t": round(time.time() - began, 2), "did": said, "args": args}, ensure_ascii=False), file=log, flush=True)
                if len(walked) % LOOK_EVERY == 0:
                    time.sleep(SETTLED)
                    shot = f"{OUT}/look-{seed}-{len(walked)}.png"
                    subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", shot], capture_output=True)
                    looks.append((shot, trail(), eyes.submit(critic.broken, shot)))
                if None in freezes():
                    hang = f"{OUT}/hang-{seed}-{len(walked)}"
                    for n in range(3):
                        subprocess.run(["sample", pid, "2", "-file", f"{hang}-{n}.sample"], capture_output=True)
                    subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", f"{hang}.png"], capture_output=True)
                    if None in freezes():
                        print(f"卡死（{trail()}）：样本与截图在 {hang}*，记录在 {library}/Diagnostics")
                        return 1
        except Refused as why:
            print(f"点不进去（{trail()}）：{why}")
            return 1 if None in freezes() else 2
    slow = [seconds for seconds in freezes() if seconds]
    print(f"种子 {seed}：{len(walked)} 步没卡死" + (f"，主线程慢过 {len(slow)} 次、最长 {max(slow):.1f} 秒（记录在 {library}/Diagnostics）" if slow else ""))
    return 0


def main(argv):
    xc, rest = argv[0], argv[1:]
    launch = rest[rest.index("--") + 1:] if "--" in rest else ["-CuePadDemo", "YES", "-CuePadLongChat", "YES"]
    rest = rest[:rest.index("--")] if "--" in rest else rest
    seed = int(rest[0] if rest else time.strftime("%y%m%d00"))
    left = float(rest[1]) if len(rest) > 1 else 600  # 只算在点滑的秒数，编译与起实例不算
    shutil.rmtree(OUT, ignore_errors=True)
    os.makedirs(OUT)
    print(f"记录在 {OUT}")
    looks, status = [], 0
    with ThreadPoolExecutor() as eyes:
        while left > 0 and not status:
            instance = start(xc, launch, seed)
            status = explore(*instance, seed, min(SEED_SECONDS, left), eyes, looks) if instance else 2
            left -= SEED_SECONDS
            seed += 1
    unseen = [why for *_, verdict in looks if (why := verdict.exception())]
    wrong = [f"{shot}：{said}\n  {trail}" for shot, trail, verdict in looks if not verdict.exception() and (said := verdict.result())]
    print(f"看了 {len(looks) - len(unseen)} 张画面，{len(wrong)} 张看着坏了", *wrong, sep="\n")
    if unseen:
        print(f"{len(unseen)} 张没看成：{unseen[0]}")
    if status:
        return status
    subprocess.run([xc, "stop"], capture_output=True)
    return 4 if wrong else 2 if unseen else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
