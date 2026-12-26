#!/usr/bin/env python3
"""偶发的卡死与画错找法：起一份 iPhone 隔离实例（xc.sh run），在 Cue 页、看板、会话页之间按种子随机点、滑（axe，按 UDID 投递，不动前台），
App 里的看守（MainThreadWatch：主线程一轮事件循环超过 1 秒）在库目录的 Diagnostics 写下 freeze 那份时，停手、连取三次进程的样本与一张截图。
每 LOOK_EVERY 步停一下、等动效走完截一张，交给没看过过程的模型判画面坏没坏（critic.py 的 broken）：要滑一下、点进去再回来才露出来的画错，摆好的单张截图拍不到。
用法：xc.sh explore [种子=今天的日期] [秒=600] [-- 启动参数…]（默认 -CuePadDemo YES -CuePadLongChat YES）：每天不带种子跑，走的路都不一样
  种子写成一份记录（apple/.derived/explore/<种子>.log）的路径时照它回放：同样的起点与动作，间隔不短于当时，启动参数要给一样的。
  点在转场半途的那几步看时机，机器一忙就走岔；走岔了照记录的最后几步手动复现（xc.sh run 加 axe），多半不用整条。
  一个种子跑 SEED_SECONDS 秒，没卡住换下一个种子（种子 +1），直到总时长。每个种子都重起实例、用一份新建的空库（CUEPAD_SHOT_LIBRARY 给的照用）：
  接着上一个种子留下的画面走，单独回放就走不到同一处。坐标按 iPhone 17（402×874 点）取自截图：axe describe-ui 读不到 SwiftUI 的元素。
  CUEPAD_EXPLORE_WEIGHTS="scroll=40,edge back=0" 按动作名改权重（盯一页时调低离开它的动作，名字见 ACTIONS）。
产物在 apple/.derived/explore/：每步一行的记录（种子、步、时刻、动作）、看过的 look-<种子>-<步>.png、卡住时的 hang-<种子>-<步>-<n>.sample 与截图。
退出码：0 没卡住、没画错（看“看了几张”，机器忙时一个种子走不了几步）；1 卡住了（样本已取，实例留给你接着看，xc.sh stop 收）；2 实例没起来，或 axe 点不进去（一步没点到也照样往下走，会报成没毛病）；3 实例自己没了（崩溃报告见 xc.sh diag）；4 有画面看着坏了（列出图与种子、步数，走过的每一步在记录里）。
"""
import glob, json, os, random, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
import critic  # noqa: E402

APPLE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = f"{APPLE}/.derived/explore"
W, H = 402, 874
SEED_SECONDS = 150
LOOK_EVERY, SETTLED = 8, 1.2  # 每走几步看一眼；停手后等多少秒动效走完


def rx(rng, a, b):
    return round(rng.uniform(a, b))


# (权重, 名字, 生成 axe 参数)
ACTIONS = [
    (14, "tap rail", lambda r: ("tap", "-x", rx(r, 15, 50), "-y", rx(r, 130, 760))),
    (8, "tap sidebar button", lambda r: ("tap", "-x", 38, "-y", 90)),
    (8, "tap header center", lambda r: ("tap", "-x", rx(r, 120, 330), "-y", rx(r, 75, 105))),
    (4, "tap header right", lambda r: ("tap", "-x", rx(r, 350, 385), "-y", 90)),
    (18, "tap content", lambda r: ("tap", "-x", rx(r, 70, 390), "-y", rx(r, 120, 760))),
    (6, "tap composer", lambda r: ("tap", "-x", rx(r, 90, 360), "-y", rx(r, 745, 770))),
    (3, "tap plus", lambda r: ("tap", "-x", 39, "-y", 760)),
    (10, "tap tab bar", lambda r: ("tap", "-x", r.choice((78, 201, 324)), "-y", 825)),
    (16, "scroll", lambda r: (lambda y0, d: ("swipe", "--start-x", rx(r, 150, 350), "--start-y", y0, "--end-x", rx(r, 150, 350),
                                             "--end-y", max(60, min(840, y0 + d)), "--duration", r.choice([0.1, 0.2, 0.4])))(rx(r, 200, 700), r.choice([-1, 1]) * rx(r, 150, 500))),
    (4, "swipe sidebar", lambda r: (lambda open: ("swipe", "--start-x", 90 if open else 320, "--start-y", rx(r, 300, 600), "--end-x", 330 if open else 60,
                                                  "--end-y", rx(r, 300, 600), "--duration", 0.25))(r.random() < 0.5)),
    (7, "edge back", lambda r: ("swipe", "--start-x", 5, "--start-y", rx(r, 300, 600), "--end-x", rx(r, 250, 380), "--end-y", rx(r, 300, 600), "--duration", 0.4, "--delta", 5)),
    (4, "swipe row", lambda r: (lambda y: ("swipe", "--start-x", rx(r, 250, 380), "--start-y", y, "--end-x", rx(r, 40, 150), "--end-y", y, "--duration", 0.2))(rx(r, 150, 750))),
    (3, "pull down", lambda r: ("swipe", "--start-x", rx(r, 150, 300), "--start-y", rx(r, 150, 250), "--end-x", rx(r, 150, 300), "--end-y", rx(r, 500, 700), "--duration", 0.3)),
    (4, "type", lambda r: ("type", r.choice(["ok", "go on", "how is it going?"]))),  # axe 只打得出美式键盘上有的字
    (3, "escape", lambda r: ("key", 41)),
    (2, "tap status bar", lambda r: ("tap", "-x", rx(r, 100, 300), "-y", 15)),
]


def weights():
    actions = ACTIONS
    for item in filter(None, os.environ.get("CUEPAD_EXPLORE_WEIGHTS", "").split(",")):
        key, value = item.rsplit("=", 1)
        actions = [(float(value) if n == key else w, n, m) for w, n, m in actions]
    return actions


def act(udid, args):
    """做一步；两次都没进去时是 axe 说的原因。上一步的动画没停时它会拒收一次，什么都没发出去，重发是安全的。"""
    for _ in range(2):
        sent = subprocess.run(["axe", *map(str, args), "--udid", udid], capture_output=True, text=True, timeout=30)
        if not sent.returncode:
            return None
        time.sleep(0.5)
    return sent.stderr.strip()


def start(xc, launch, seed):
    """起这个种子的实例：PID、模拟器、库目录；没起来是 None。"""
    given = os.environ.get("CUEPAD_SHOT_LIBRARY")
    library = given or f"{OUT}/library-{seed}"
    if not given:
        shutil.rmtree(library, ignore_errors=True)
    env = dict(os.environ, CUEPAD_SHOT_LIBRARY=library, CUEPAD_RUN_SECONDS=str(SEED_SECONDS + 300))
    run = subprocess.run([xc, "run", "ios", "--", *launch], capture_output=True, text=True, env=env)
    lines = [line.split() for line in run.stdout.splitlines() if line.split() and line.split()[0].isdigit()]
    if run.returncode or not lines:
        sys.stderr.write(run.stdout + run.stderr)
        return None
    return *lines[-1][:2], library


def explore(pid, udid, library, seed, seconds, replay, eyes, looks):
    """跑一个种子：0 没卡住，1 卡住（已取样本），2 点不进去，3 实例没了。看过的画面记进 looks。"""
    rng, actions = random.Random(seed), weights()
    total = sum(w for w, _, _ in actions)
    freezes = f"{library}/Diagnostics/*freeze*"
    seen = set(glob.glob(freezes))
    with open(f"{OUT}/{seed}{'-replay' if replay else ''}.log", "w") as log:
        start = began = time.time()
        step = 0
        while time.time() - start < seconds and (replay is None or step < len(replay)):
            if subprocess.run(["kill", "-0", pid], capture_output=True).returncode != 0:
                print(json.dumps({"seed": seed, "step": step, "event": "app gone"}), file=log, flush=True)
                print(f"实例 {pid} 没了（种子 {seed} 第 {step} 步）")
                return 3
            if replay is not None:
                name, args = replay[step]["action"], replay[step]["args"]
                time.sleep(max(0, began + replay[step]["t"] - (replay[step - 1]["t"] if step else 0) - time.time()))
            else:
                r, name = rng.uniform(0, total), actions[-1][1]
                for w, n, make in actions:
                    r -= w
                    if r <= 0:
                        name, args = n, make(rng)
                        break
                time.sleep(rng.uniform(0.05, 0.6))
            began = time.time()
            print(json.dumps({"seed": seed, "step": step, "t": round(began - start, 2), "action": name, "args": args}, ensure_ascii=False), file=log, flush=True)
            if refused := act(udid, args):
                print(f"点不进去，停在种子 {seed} 第 {step} 步：{refused}")
                return 2
            step += 1
            if step % LOOK_EVERY == 0:
                time.sleep(SETTLED)
                shot = f"{OUT}/look-{seed}{'-replay' if replay else ''}-{step}.png"
                subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", shot], capture_output=True)
                looks.append((seed, step, shot, eyes.submit(critic.broken, shot)))
            fresh = sorted(set(glob.glob(freezes)) - seen)
            if fresh:
                for n in range(3):
                    subprocess.run(["sample", pid, "2", "-file", f"{OUT}/hang-{seed}-{step}-{n}.sample"], capture_output=True)
                subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", f"{OUT}/hang-{seed}-{step}.png"], capture_output=True)
                print(json.dumps({"seed": seed, "step": step, "event": "freeze", "files": fresh}), file=log, flush=True)
                print(f"卡住：种子 {seed} 第 {step} 步，记录 {fresh}；样本与截图在 {OUT}/hang-{seed}-{step}-*")
                return 1
    print(f"种子 {seed}：{step} 步没卡住")
    return 0


def main(argv):
    xc, rest = argv[0], argv[1:]
    launch = rest[rest.index("--") + 1:] if "--" in rest else ["-CuePadDemo", "YES", "-CuePadLongChat", "YES"]
    rest = rest[:rest.index("--")] if "--" in rest else rest
    seed_arg = rest[0] if rest else time.strftime("%y%m%d00")
    seconds = float(rest[1]) if len(rest) > 1 else 600
    os.makedirs(OUT, exist_ok=True)
    replay = [json.loads(line) for line in open(seed_arg) if '"action"' in line] if os.path.exists(seed_arg) else None
    if replay == []:
        sys.exit(f"{seed_arg} 里一步也没有")
    seed = int(replay[0]["seed"]) if replay else int(seed_arg)
    print(f"记录在 {OUT}")
    left, looks, status = seconds, [], 0  # 只算在点滑的秒数，编译与起实例不算
    with ThreadPoolExecutor() as eyes:
        while left > 0 and not status:
            instance = start(xc, launch, seed)
            lasts = replay[-1]["t"] + 60 if replay else min(SEED_SECONDS, left)
            status = explore(*instance, seed, lasts, replay, eyes, looks) if instance else 2
            left = 0 if replay else left - lasts
            seed += 1
        wrong = [f"{shot}（种子 {s} 第 {n} 步）：{said}" for s, n, shot, verdict in looks if (said := verdict.result())]
    print(f"看了 {len(looks)} 张画面，{len(wrong)} 张看着坏了", *wrong, sep="\n")
    if status:
        return status
    subprocess.run([xc, "stop"], capture_output=True)
    for library in glob.glob(f"{OUT}/library-*"):
        shutil.rmtree(library, ignore_errors=True)
    return 4 if wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
