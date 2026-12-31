"""sync-bench.py 的场景：每个场景拿一次运行（_sync_run.Run，两端已连通），按事件驱动两个实例，返回 {指标: [秒…]}，
另可在 extra 里放不是时延的数（开销）。指标名就是报告里的行名，按"场景·段"写，A/B 两边同名的行对比。
时刻都是同一台机器的墙钟：写下取记录的 createdAt，其余取实例读到那一刻（库的订阅送到主线程），上屏取画进页面后的那次提交。
"""
import json, mmap, os, re, sqlite3, struct, subprocess, threading, time
from collections import Counter

from _sync_run import PEER, Metrics, kind
from rusage import NS, usage

ROUND_LIMIT = 60  # 一轮里等一样东西最多这么久（与 Speech.receiptLimit 同）
# 按记录 id 等的打点不按时刻过滤（id 只出现一次）：同一毫秒打的两点、或回前台那一刻刚好到的，读到的先后与时刻不一定一致


def by_id(name, id):
    return lambda e: e["e"] == name and e.get("id") == id


def settled(inst, name, id):
    """这条记录早该有的那一段（后面的段已经到了）：两个实例、两个订阅的打点到这里的先后不定，同一毫秒的会晚一点读到，等一下再认没有。"""
    return inst.wait(by_id(name, id), 2)


def arrived(id):
    return lambda e: e["e"] in ("msg-arrived", "msg-present") and e.get("id") == id


def round_trip(run, tag, m):
    """一轮：手机对 Cue 说一句、对 A 的一个会话说一句；Cue 的替身大脑回一句到手机。"""
    a, b = run.a, run.b
    t0 = b.send(f"say {tag}"); b.send(f"send {tag} {PEER}")
    say = b.wait(kind("msg-write", "you"), 10, after=t0 - 0.5)
    req = b.wait(kind("req-write"), 10, after=t0 - 0.5)
    if say:
        id = say["id"]
        receipt = b.wait(by_id("msg-delivered", id), ROUND_LIMIT)
        accepted, got = settled(b, "msg-accepted", id), a.wait(arrived(id), 1)
        handed = settled(a, "msg-delivered", id)
        m.span("手机→Mac 对 Cue 说·写下→已发出", say, accepted)
        m.span("手机→Mac 对 Cue 说·已发出→Mac 入库", accepted, got)
        m.span("手机→Mac 对 Cue 说·Mac 入库→上屏", got, a.wait(by_id("msg-shown", id), 5))
        m.span("手机→Mac 对 Cue 说·Mac 入库→交给 Cue", got, handed)
        m.span("手机→Mac 对 Cue 说·交给 Cue→回执到手机", handed, receipt)
        m.span("手机→Mac 对 Cue 说·全程（写下→已送达）", say, receipt)
        reply = a.wait(kind("msg-write", "cue"), 30, after=handed["t"] if handed else t0)
        if reply:
            rid = reply["id"]
            shown = b.wait(by_id("msg-shown", rid), ROUND_LIMIT)
            rgot = b.wait(arrived(rid), 5)  # 页面与记录方各订阅一份，同一次提交先送到哪个不定
            m.span("Mac→手机 Cue 回话·写下→手机入库", reply, rgot)
            m.span("Mac→手机 Cue 回话·手机入库→上屏", rgot, shown)
            m.span("Mac→手机 Cue 回话·全程（写下→上屏）", reply, shown)
    if req:
        id = req["id"]
        done = b.wait(by_id("req-done", id), ROUND_LIMIT)
        accepted, got, ran = settled(b, "req-accepted", id), a.wait(by_id("req-arrived", id), 1), settled(a, "req-done", id)
        executed = {"t": ran["at"]} if ran else None
        m.span("手机→Mac 对会话说·写下→已发出", req, accepted)
        m.span("手机→Mac 对会话说·已发出→Mac 入库", accepted, got)
        m.span("手机→Mac 对会话说·Mac 入库→执行完", got, executed)
        m.span("手机→Mac 对会话说·执行完→结果回到手机", executed, done)
        m.span("手机→Mac 对会话说·全程（写下→已送达）", req, done)


def scene_send(run, args):
    """M3 发消息：send [轮数=10] [间隔秒=10]。"""
    rounds, gap = int(args[0]) if args else 10, float(args[1]) if len(args) > 1 else 10
    m = run.metrics
    for i in range(rounds):
        began = time.time()
        round_trip(run, i, m)
        time.sleep(max(0, began + gap - time.time()))
    return m, {}


def writes(inst, commands, count, author, sent=True):
    """给 inst 几条命令，等它写下 count 句（author 说的）；sent 时再等都被服务器收下。返回写下的打点。"""
    t = time.time() - 0.5
    for c in commands: inst.send(c)
    got = []
    for _ in range(count):
        seen = {w["id"] for w in got}
        w = inst.wait(lambda e: kind("msg-write", author)(e) and e["id"] not in seen, 10, after=t)
        if w: got.append(w)
    if sent:
        for w in got: inst.wait(by_id("msg-sent" if author == "cue" else "msg-accepted", w["id"]), ROUND_LIMIT)
    return got


def last(events):
    return max(events, key=lambda e: e["t"]) if events and all(events) else None


def cold_once(m, label, restarted, writer, writes):
    t0 = restarted.start()
    ready = restarted.wait(kind("ready"), 60, after=t0)
    got = [restarted.wait(arrived(w["id"]), ROUND_LIMIT) for w in writes]
    shown = [restarted.wait(by_id("msg-shown", w["id"]), 30) for w in writes]
    start = {"t": t0}
    m.span(f"{label}·启动→打点就绪", start, ready)
    m.span(f"{label}·启动→最后一条入库", start, max(got, key=lambda e: e["t"]) if all(got) else None)
    m.span(f"{label}·启动→最后一条上屏", start, max(shown, key=lambda e: e["t"]) if all(shown) else None)


def scene_cold(run, args):
    """M1 冷启动到内容最新：cold [条数=5] [次数=3]。手机（B）退出期间 Mac 的 Cue 说 N 句；Mac（A）退出期间手机对 Cue 说 N 句。"""
    count, times = int(args[0]) if args else 5, int(args[1]) if len(args) > 1 else 3
    m = run.metrics
    for _ in range(times):
        run.b.stop()
        cold_once(m, "手机冷启动", run.b, run.a, writes(run.a, [f"cue {count}"], count, "cue"))
        time.sleep(5)
        run.a.stop()
        cold_once(m, "Mac 冷启动", run.a, run.b, writes(run.b, [f"say cold{i}" for i in range(count)], count, "you"))
        time.sleep(10)
    return m, {}


def scene_fg(run, args):
    """M2 回前台到内容最新：fg [次数=5] [离开秒=15]。手机进后台（停拉、断门铃）期间 Mac 的 Cue 说一句；Mac 隐藏期间手机对 Cue 说一句。"""
    times, away = int(args[0]) if args else 5, float(args[1]) if len(args) > 1 else 15
    a, b = run.a, run.b
    m = run.metrics
    for _ in range(times):
        t = b.send("bg"); b.wait(kind("bg-done"), 30, after=t)
        w = writes(a, ["cue 1"], 1, "cue")
        time.sleep(away)
        if w:
            id = w[0]["id"]
            t0 = {"t": b.send("fg")}
            got = b.wait(arrived(id), ROUND_LIMIT)
            if got and got["t"] < t0["t"]: m["手机回前台·离开期间已到（次）"].append(1)
            else: m.span("手机回前台·回前台→入库", t0, got)
            m.span("手机回前台·回前台→上屏", t0, b.wait(by_id("msg-shown", id), ROUND_LIMIT))
        else:
            b.send("fg")
        time.sleep(5)
        a.send("hide")
        w = writes(b, ["say fg"], 1, "you")
        time.sleep(away)
        if w:
            id = w[0]["id"]
            m.span("Mac 隐藏·已发出→Mac 入库", settled(b, "msg-accepted", id), a.wait(arrived(id), 1))
            t0 = {"t": a.send("activate")}
            shown = a.wait(by_id("msg-shown", id), ROUND_LIMIT)
            if shown and shown["t"] < t0["t"]: m["Mac 隐藏期间已上屏（次）"].append(1)
            else: m.span("Mac 回前台·回前台→上屏", t0, shown)
        else:
            a.send("activate")
        time.sleep(5)
    return m, {}


def scene_idle(run, args):
    """M6 常驻开销：idle [分钟=10] [每轮秒=30]。窗口里 B 每轮做一次 send 场景的一轮再立即同步一次；记两端发给云的请求数与进程开销，
    连真 iCloud 时另记 CloudKit 的字节与各类操作。"""
    minutes, every = float(args[0]) if args else 10, float(args[1]) if len(args) > 1 else 30
    pids, insts = {"A": run.a.pid, "B": run.b.pid}, {"A": run.a, "B": run.b}
    window, stream = f"{run.out}/window.log", None
    if run.cloud == "real":  # 字节只在 CloudKit 的 debug 日志里；模拟云只数请求
        predicate = f"({' OR '.join(f'processID == {p}' for p in pids.values())}) AND subsystem BEGINSWITH \"com.apple.cloudkit\""
        stream = subprocess.Popen(["log", "stream", "--info", "--debug", "--style", "compact", "--predicate", predicate],
                                  stdout=open(window, "w"), stderr=subprocess.DEVNULL)
    m = run.metrics
    start, before = time.time(), {r: usage(p) for r, p in pids.items()}
    asked = {r: requests(i) for r, i in insts.items()}
    i = 0
    while time.time() < start + minutes * 60:
        began = time.time()
        round_trip(run, f"idle{i}", m)
        t = run.b.send("sync")
        synced = run.b.wait(kind("sync-now"), 30, after=t)
        if synced: m["立即同步·拉完"].append(round(synced["took"], 3))
        i += 1
        time.sleep(max(0, began + every - time.time()))
    after, end = {r: usage(p) for r, p in pids.items()}, time.time()
    asked = {r: requests(i) - asked[r] for r, i in insts.items()}
    if stream: stream.terminate(); stream.wait()
    hours = (end - start) / 3600
    extra = {}
    for role, pid in pids.items():
        d = lambda k: after[role][k] - before[role][k]
        extra[role] = {"请求/分钟": round(asked[role] / (end - start) * 60, 1), "指令 G/时": round(d("instructions") / hours / 1e9, 2),
                       "CPU 秒/时": round((d("user") + d("system")) * NS / 1e9 / hours, 1),
                       "唤醒/秒": round((d("idle_wkups") + d("interrupt_wkups")) / (end - start), 2),
                       "能耗 J/时": round(d("energy_nj") / 1e9 / hours, 1), "内存 MB": round(after[role]["footprint"] / 2**20)}
        if stream:
            ops, up, down = cloudkit_ops(window, pid)
            extra[role] |= {"上传 KB/时": round(sum(up.values()) / hours / 1e3), "下载 KB/时": round(sum(down.values()) / hours / 1e3),
                            "操作明细": {f"{k[0]} {k[1]}": round(n / hours) for k, n in ops.most_common()}}
    return m, extra


def requests(inst):
    """inst 这个进程到此刻发给云的请求数（`CloudOutage.requests`）。"""
    t = inst.send("stats")
    e = inst.wait(kind("stats"), 10, after=t)
    return e["requests"] if e else 0


def cloudkit_ops(window, pid):
    """窗口内 pid 的 CloudKit 操作次数与字节（debug 级的 CKOperationMetrics，不落盘，所以边跑边收）。"""
    ops, up, down = Counter(), Counter(), Counter()
    for l in open(window, errors="ignore"):
        hit = re.search(rf"\[{pid}:.*Operation was marked as finished: <(CK\w+): .*bytesUploaded=(\d+), bytesDownloaded=(\d+)", l)
        if not hit or hit.group(1) == "CKPlaceholderOperation": continue
        group = re.search(r"(?:full|shortened)-name=([^ ,}]+)", l)
        key = (hit.group(1), group.group(1) if group else "（无组）")
        ops[key] += 1; up[key] += int(hit.group(2)); down[key] += int(hit.group(3))
    return ops, up, down


def island(checkout, out, args):
    """M4 收消息到灵动岛（iPhone 模拟器，App 这一侧）：island [轮数=10]。实现与量不到的段见 SyncBench+Island.swift。
    不连 iCloud、不用 cloudd，所以不拿测量锁；模拟器经 xc.sh run ios 领（按它的模拟器锁排队）。"""
    rounds, m = int(args[0]) if args else 10, Metrics()
    library = f"{out}/ios-library"
    os.makedirs(out, exist_ok=True)
    env = dict(os.environ, CUEPAD_SHOT_LIBRARY=library, CUEPAD_RUN_SECONDS="600", CUEPAD_RUN_ROLE="island")
    started = subprocess.run([f"{checkout}/apple/scripts/xc.sh", "run", "ios", "--", "-CuePadSyncBench", "island", "-CuePadLiveActivity", "YES",
                              "-CuePadSyncBenchRounds", str(rounds)], env=env, capture_output=True, text=True)
    open(f"{out}/ios-run.log", "w").write(started.stdout + started.stderr)
    # App 跑完各轮才报就绪，run 返回时打点已写完：只收这个角色的模拟器实例（xc.sh stop 会连人正在用的 Mac 实例一起收），看守跟着放下模拟器
    subprocess.run(["python3", f"{checkout}/apple/scripts/app.py", "stop", "sim"], env=env, capture_output=True)
    marks = f"{library}/bench-marks.jsonl"
    events = [json.loads(l) for l in open(marks)] if os.path.exists(marks) else []
    if not any(e["e"] == "done" for e in events): m["手机收消息·没跑完（次）"].append(1)
    for r in range(1, rounds + 1):
        write = next((e for e in events if e["e"] == "write" and e.get("round") == r), None)
        done = next((e for e in events if e["e"] == "snapshots" and e.get("round") == r), None)
        upto = next((e["t"] for e in events if e["e"] == "write" and e.get("round") == r + 1), float("inf"))
        shown = next((e for e in events if write and e["e"] == "island" and write["t"] <= e["t"] < upto), None)
        m.span("手机收消息·入库→岛的内容换掉", write, shown)
        m.span("手机收消息·入库→快照写完（推送回调交还前）", write, done)
    return m, {}


class Written:
    """这个实例的库写进预写日志多少字节：每 10 毫秒看一眼写到第几帧（`-shm` 头里的 mxFrame，清空后从头数）。
    不用进程的写盘总数：里头混着模拟云自己那个库的。"""

    def __init__(self, inst):
        self.bytes, self.over = 0, threading.Event()
        shm = open(f"{inst.home}/library/cuepad.db-shm", "rb")
        self.header = mmap.mmap(shm.fileno(), 136, access=mmap.ACCESS_READ)
        self.thread = threading.Thread(target=self._watch, daemon=True); self.thread.start()

    def _watch(self):
        page, last = struct.unpack_from("=HI", self.header, 14)
        while not self.over.wait(0.01):
            now = struct.unpack_from("=I", self.header, 16)[0]
            self.bytes += (now - last if now >= last else now) * (page + 24)
            last = now

    def stop(self): self.over.set(); self.thread.join(); return self.bytes


def scene_steps(run, args):
    """M10 在跑的长任务：steps [先有几项=1400] [再走几步=40] [隔几秒=2] [open]。Mac 的一个会话跑着一轮，已经做了这么多项，隔几秒又走一步。
    量每一步从写下到手机入库；走这几步期间两端各收发多少字节（各字段的值，不算协议开销）、几个请求、写库多少、执行多少指令，都按一步算。open 是手机开着这条会话。"""
    numbers = [a for a in args if a != "open"]
    before, count, every = [type_(numbers[i]) if len(numbers) > i else default for i, (type_, default) in enumerate(((int, 1400), (int, 40), (float, 2)))]
    a, b, m = run.a, run.b, run.metrics
    b.send("steps-watch" + (" open" if "open" in args else ""))
    t = a.send(f"steps-begin {before}")
    if not b.wait(lambda e: e["e"] == "step-seen" and e["n"] >= before, ROUND_LIMIT, after=t): raise SystemExit("手机 60 秒没收到这一轮已有的过程")
    time.sleep(5)
    pids, written = {"Mac": a.pid, "手机": b.pid}, {"Mac": Written(a), "手机": Written(b)}
    start, was = time.time(), {role: usage(pid) for role, pid in pids.items()}
    a.send(f"steps-go {count} {every}")
    for n in range(before + 1, before + count + 1):
        wrote = a.wait(lambda e: e["e"] == "step-wrote" and e["n"] == n, every + 30, after=start)
        m.span("每一步·写下→手机入库", wrote, b.wait(lambda e: e["e"] == "step-seen" and e["n"] >= n, ROUND_LIMIT, after=start))
    end, now = time.time(), {role: usage(pid) for role, pid in pids.items()}
    db = sqlite3.connect(f"file:{run.out}/cloud/cloud.sqlite?mode=ro", uri=True)
    sent = {(pid, kind): (n, size or 0) for pid, kind, n, size in db.execute(
        "SELECT pid, kind, COUNT(*), SUM(bytes) FROM requests WHERE t BETWEEN ? AND ? AND result = 'ok' GROUP BY 1, 2", (start, end))}
    extra = {}
    for role, pid in pids.items():
        (ups, up), (downs, down) = sent.get((pid, "upload"), (0, 0)), sent.get((pid, "fetch"), (0, 0))
        d = lambda k: (now[role][k] - was[role][k]) / count
        extra[role] = {"上传 KB/步": round(up / count / 1e3, 2), "下载 KB/步": round(down / count / 1e3, 2), "请求/步": round((ups + downs) / count, 2),
                       "写库 KB/步": round(written[role].stop() / count / 1e3, 1), "指令 M/步": round(d("instructions") / 1e6, 1), "CPU 毫秒/步": round((d("user") + d("system")) * NS / 1e6, 1)}
    return m, extra


SCENES = {"send": scene_send, "cold": scene_cold, "fg": scene_fg, "idle": scene_idle, "steps": scene_steps}
