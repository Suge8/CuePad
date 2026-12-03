"""sync-bench.py 的随机长跑（soak，只在模拟云）：两个实例随机地建卡、改卡、扔卡、删卡、建带文件的卡、立即同步，
其间随机断网、让云对上传逐条失败（区忙或连接断开，SharedCloud 的 fail-items）、杀掉其中一台再起；到点全部恢复，
同步到两端的卡片与附件都不再变，按库比对：两端一致、与云上的一致（没有卡在本机的待发送、没有本机没有而云上有的）、
没有只有一台写过的卡却留了它自己旧字的冲突副本、每个留下的附件两端都有文件。

走的是 App 里真的发送队列（RecordSender 的通道、攒批、加塞、重试与退避）、文件上传（FileSender）与拉取的节奏，
产品代码不为它改：实例只多认几条测量命令（SyncBench+Soak.swift）。代价是不能按种子重放：两个进程、真实时间、延迟模型随机，
同一个种子只定动作的先后，不定它们与发送队列的交错。红了看 out 目录里的 a.log、b.log 与 soak.json（每个动作与打点）。

什么时候跑：改了发送队列、重试与退避、文件上传、拉取的节奏之后（这些只在真实时间与并发下出事，CueSyncTests 的乱序检验走不到）。
不进 check、signoff：一遍几分钟，结果看运气，适合改了这几处时专门跑几遍。

用法：sync-bench.py soak [分钟=5] [种子]
SharedCloud 不模拟改记录冲突：两端同时改一张卡时后到云的盖掉先到的、不留冲突副本，这里不查"不丢改"。
"""
import json, os, random, sqlite3, time
from collections import defaultdict

from _sync_files import make_file
from _sync_run import OUT_ROOT, kind

SETTLE_LIMIT = 300  # 收尾等两端静止最多这么久
CHECKED = ("cards", "attachments")  # 只比这两张表：会话状态、Cue 的回话等由假扩展与 Cue 的替身一直在写，不会静止


def scene_soak(run, args):
    if run.cloud != "sim": raise SystemExit("soak 只在模拟云")
    minutes = float(args[0]) if args else 5
    seed = int(args[1]) if len(args) > 1 else random.randrange(1 << 30)
    rng, m = random.Random(seed), run.metrics
    print(f"  种子 {seed}（只定动作的先后，不能逐字重放）", flush=True)
    insts = {"a": run.a, "b": run.b}
    writers, keys, offline, actions = defaultdict(set), set(), set(), []
    fail_file = f"{run.out}/cloud/fail-items"

    def act(role, line, done):
        inst = insts[role]
        t = inst.send(line)
        e = inst.wait(lambda e: e["e"] in (done, "bench-error", "skipped"), 60, after=t) if done else None
        actions.append({"t": t, "role": role, "line": line, "event": e})
        if e and "id" in e: writers[e["id"]].add(role)
        if e and "key" in e: keys.add(e["key"])

    end, n = time.time() + minutes * 60, 0
    while time.time() < end:
        n += 1
        role = rng.choice("ab")
        tag, roll = f"{role}{n}", rng.random()
        if roll < 0.30: act(role, f"write {tag}", "wrote")
        elif roll < 0.48: act(role, f"edit {tag}", "edited")
        elif roll < 0.54: act(role, "trash", "trashed")
        elif roll < 0.60: act(role, "purge", "purged")
        elif roll < 0.65:
            path = make_file(f"{OUT_ROOT}/files/{os.getpid()}-{tag}.tiff", 1)
            act(role, f"attach {tag} {path}", "wrote")
            os.remove(path)
        elif roll < 0.73: act(role, "sync", "sync-now")
        elif roll < 0.81:
            line = "online path" if role in offline else "offline"
            offline.symmetric_difference_update({role})
            act(role, line, line.split()[0])
        elif roll < 0.88:
            if os.path.exists(fail_file): os.remove(fail_file)
            else: open(fail_file, "w").write("0.3")
            actions.append({"t": time.time(), "line": f"fail-items {'on' if os.path.exists(fail_file) else 'off'}"})
        elif roll < 0.91:
            restart(insts[role], m)
            offline.discard(role)
            actions.append({"t": time.time(), "role": role, "line": "restart"})
        time.sleep(rng.uniform(0.05, 1.0))

    if os.path.exists(fail_file): os.remove(fail_file)
    for role in sorted(offline): act(role, "online path", "online")
    m["动作（次）"].append(n)
    problems = settle(run, insts, writers, keys, m)
    injected = read(f"{run.out}/cloud/cloud.sqlite", {"n": "SELECT names FROM requests WHERE names LIKE '%!:%'"})["n"]
    m["云按比例拒的单条（条）"].append(sum(r[0].count("!:") for r in injected))
    json.dump({"seed": seed, "actions": actions, "writers": {k: sorted(v) for k, v in writers.items()}, "problems": problems},
              open(f"{run.out}/soak.json", "w"), ensure_ascii=False, indent=1)
    for p in problems: print(f"  ✘ {p}", flush=True)
    m["问题（个）"].append(len(problems))
    if problems: raise SystemExit(f"soak 有 {len(problems)} 个问题，见 {run.out}/soak.json")
    return m, {"随机长跑": {"种子": seed, "动作": n}}


def restart(inst, m):
    """杀掉再起：在路上的上传、拉取随进程没了，库与云上的照旧。"""
    inst.proc.kill(); inst.proc.wait()
    t = inst.start()
    if not inst.wait(kind("ready"), 60, after=t): raise SystemExit(f"{inst.role} 重启后 60 秒没就绪（{inst.out}/{inst.role}.log）")
    m["重启（次）"].append(1)


def settle(run, insts, writers, keys, m):
    """反复立即同步两端，直到连着两轮两端的库与云都一样且不再变；到点还不行就把最后一轮的差别当问题交回。"""
    began, last, problems = time.time(), None, ["没开始比"]
    while time.time() - began < SETTLE_LIMIT:
        for inst in insts.values():
            t = inst.send("sync")
            inst.wait(kind("sync-now"), 60, after=t)
        state = snapshot(run)
        problems = compare(run, state, writers, keys)
        if not problems and state == last:
            m["收尾到静止（秒）"].append(round(time.time() - began, 1))
            return []
        last = state if not problems else None
        time.sleep(3)
    return problems


def snapshot(run):
    rows = {role: read(f"{inst.home}/library/cuepad.db",
                       {t: f"SELECT id, modifiedAt, {'body, conflictOf, deletedAt' if t == 'cards' else 'hash, format'} FROM {t}" for t in CHECKED})
            for role, inst in (("a", run.a), ("b", run.b))}
    cloud = read(f"{run.out}/cloud/cloud.sqlite", {"names": f"SELECT name FROM records WHERE data IS NOT NULL AND type IN ({', '.join(repr(t) for t in CHECKED)})"})
    return {"local": rows, "cloud": sorted(r[0] for r in cloud["names"])}


def read(path, queries):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=10)
    try: return {name: sorted(db.execute(sql).fetchall(), key=repr) for name, sql in queries.items()}
    finally: db.close()


def compare(run, state, writers, keys):
    a, b = state["local"]["a"], state["local"]["b"]
    problems = []
    for table in CHECKED:
        if a[table] != b[table]:
            only_a, only_b = set(a[table]) - set(b[table]), set(b[table]) - set(a[table])
            problems.append(f"{table} 两端不一致：只在 a {sorted(only_a)[:5]}，只在 b {sorted(only_b)[:5]}")
    local = sorted(r[0] for t in CHECKED for r in a[t])
    if local != state["cloud"]:
        problems.append(f"本机与云上的记录不一样：本机多 {sorted(set(local) - set(state['cloud']))[:5]}，云上多 {sorted(set(state['cloud']) - set(local))[:5]}")
    for id, modified, body, original, deleted in a["cards"]:
        if original and len(writers.get(original, ())) == 1:
            problems.append(f"多余冲突副本：卡片 {original[:8]} 只有 {next(iter(writers[original]))} 写过，却留了副本 {id[:8]}「{body}」")
    for role, inst in (("a", run.a), ("b", run.b)):
        hashes = {r[2] for r in state["local"][role]["attachments"]}
        for key in keys:
            if key.split(".")[0] in hashes and not any(os.path.exists(f"{inst.home}/library/{d}/{key}") for d in ("Caches/CuePadAttachments", "Attachments")):
                problems.append(f"{role} 缺附件文件 {key[:12]}")
    return problems


SCENES = {"soak": scene_soak}
