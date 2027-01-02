#!/usr/bin/env python3
"""合并（xc.sh land [PR 号或分支…]）：把 PR 排进这台 Mac 的合并队列，等到每条都进了主干或被退回才返回。不带就是当前分支的 PR，一次可以给几条。

排着的一起检查：拿到锁的那个进程领头，把此刻排着的依次合到最新主干上，整套检查（xc.sh gate）只跑一遍，绿了一次推进主干；
这期间新来的等下一车，锁一放由它们中的一个接着领头。没有常驻进程，也没有要收拾的状态：一条排队只在它的进程活着时算数，领头的死了锁跟着放。
推进主干的就是检查过的那棵树，主干不会出现"各自都绿、合起来才坏"，合并后不再查第二遍。检查里打好的包就是这一版，领头的接着把它发到测试通道（publish）。
不用先把主干合进自己的分支，这里会合。排的是当时那个提交，之后又推的要再 land。
红了只重跑没过的那部分：都过了算偶发，照合；还红就从主干起二分，找第一条合上去就红的，退回它，其余的留着下一趟接着合。主干自己就红的谁也不怪，照实说。
在专用检出 WORK 里跑：它一直留着编译产物，每趟只编变了的；删了会重建，头一趟从零编。

GitHub 自带的合并队列只给组织的仓库用。主干的规则（ruleset「保护 main」）要的 signoff 状态拦的是绕开这里的合并，这里以管理员推送、不经它。"""
import fcntl
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time
from itertools import count
from pathlib import Path

sys.dont_write_bytecode = True
from _lock import clock, processes, say, take  # noqa: E402
from app_env import CHECKOUT, RUNTIME  # noqa: E402

QUEUE = Path(RUNTIME) / "land"
WORK = Path.home() / "Library/Caches/cuepad-xc/land"
FLAKY_LEDGER = "187"
LOG = WORK / "apple/.derived/land.log"
REPORT = WORK / "apple/.derived/gate.json"
NO_ANSWER, RETRY, PATIENCE = 120, 15, 900
# 在专用检出里跑的都用它：各会话给自己设的 CUEPAD_*、TEST_RUNNER_* 不带进去
ENV = {k: v for k, v in os.environ.items() if not k.startswith(("CUEPAD_", "TEST_RUNNER_"))}
# 等一会儿再来就好的：断线，或别的会话正好也在拉主干
TRANSIENT = re.compile(r"Could not resolve|unable to access|onnection (?:reset|refused|closed|timed out)|SSL_|error connecting|Operation timed out|TLS handshake|EOF|i/o timeout|nreachable|o route to host|HTTP 5\d\d|没有回音|cannot lock ref")


def git(*args, cwd=WORK, check=True):
    done = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if check and done.returncode:
        raise SystemExit(f"git {shlex.join(args)} 失败：{done.stderr.strip()}")
    return done


def remote(*command, cwd=CHECKOUT, patience=PATIENCE):
    """要联网的命令：断线、连着却没有回音，隔一会儿再来，过了 patience 秒才算失败（代理一断常是几分钟，别让检查白跑）；别的失败原样交回"""
    until = time.monotonic() + patience
    for attempt in count():
        try:
            done = subprocess.run(command, cwd=cwd, capture_output=True, text=True, timeout=NO_ANSWER)
        except subprocess.TimeoutExpired:
            done = subprocess.CompletedProcess(command, 1, "", f"{NO_ANSWER} 秒没有回音")
        if done.returncode == 0 or not TRANSIENT.search(done.stderr) or time.monotonic() >= until:
            return done
        if not attempt:
            say(f"{shlex.join(command[:3])} 没成，隔一会儿再试：{done.stderr.strip()[-300:]}")
        time.sleep(RETRY)


def enqueue(ref):
    """排一条：PR 号或分支名，空的是当前分支"""
    found = remote("gh", "pr", "view", *([ref] if ref else []), "--json", "number,title,state,isDraft,baseRefName,headRefName,headRefOid,headRepositoryOwner,isCrossRepository")
    if found.returncode:
        raise SystemExit(f"找不到 {ref or '当前分支'} 的 PR（先推送、gh pr create）：{found.stderr.strip()}")
    pr = json.loads(found.stdout)
    if refused := {"MERGED": "已经合了", "CLOSED": "关着"}.get(pr["state"]) or pr["isDraft"] and f"还是草稿，先 gh pr ready {pr['number']}" or pr["baseRefName"] != "main" and "的目标不是 main":
        raise SystemExit(f"#{pr['number']} {refused}")
    head = pr["headRefOid"]
    if not pr["isCrossRepository"]:  # 刚推完的几秒里 PR 资料还是旧提交，向分支本身要；复刻来的分支不在这个仓库，只能认资料
        branch = remote("git", "ls-remote", "--exit-code", "origin", f"refs/heads/{pr['headRefName']}")
        if branch.returncode:
            raise SystemExit(f"问不到 #{pr['number']} 的分支 {pr['headRefName']} 现在在哪个提交，没排进去：{branch.stderr.strip() or '仓库里没有这个分支'}")
        head = branch.stdout[:40]
    if not ref and (git("status", "--porcelain", cwd=CHECKOUT).stdout or git("rev-parse", "HEAD", cwd=CHECKOUT).stdout.strip() != head):
        raise SystemExit("当前分支有没提交或没推送的改动：先提交、推送")
    QUEUE.mkdir(parents=True, exist_ok=True)
    result(pr["number"]).unlink(missing_ok=True)
    ticket = {"pr": pr["number"], "head": head, "title": pr["title"], "from": f"{pr['headRepositoryOwner']['login']}/{pr['headRefName']}",
              "pid": os.getpid(), "start": processes([os.getpid()])[os.getpid()][1], "at": time.time()}
    write(result(pr["number"]).with_suffix(".json"), ticket)
    return pr["number"]


def queue_lock():
    """合并队列的锁。检查与备包也拿着它（描述符传下去）：领头的被杀、它们还在跑时，下一个等它们停了才接手，不会在它们底下换源码、读到它们的结果"""
    QUEUE.mkdir(parents=True, exist_ok=True)
    lock = open(QUEUE / "lock", "w")
    os.set_inheritable(lock.fileno(), True)
    return lock


def result(pr):
    """这个进程等的那条的结果。排队条与它同名（.json）：几个进程可以各排各的同一条，结果各得一份"""
    return QUEUE / f"{pr}-{os.getpid()}.done"


def write(path, value):
    draft = path.with_suffix(".tmp")
    draft.write_text(json.dumps(value, ensure_ascii=False))
    draft.replace(path)


def queued():
    """此刻排着的 PR，先来的在前，同一条排了几次的按最后一次的提交；进程没了的当场去掉"""
    tickets = {path: json.loads(path.read_text()) for path in QUEUE.glob("*.json")}
    alive, prs = processes([t["pid"] for t in tickets.values()]), {}
    for path, ticket in sorted(tickets.items(), key=lambda item: item[1]["at"]):
        if alive.get(ticket["pid"], (None, None))[1] == ticket["start"]:
            prs[ticket["pr"]] = ticket
        else:
            path.unlink()
    return list(prs.values())


def settle(ticket, landed, text):
    """这一条有结果了。它上车之后又排的（多半推了新提交）不算在内，等下一车"""
    for path in QUEUE.glob(f"{ticket['pr']}-*.json"):
        if json.loads(path.read_text())["at"] <= ticket["at"]:
            write(path.with_suffix(".done"), {"landed": landed, "text": f"#{ticket['pr']} {text}"})
            path.unlink()


def names(tickets):
    return " ".join(f"#{t['pr']}" for t in tickets)


def stack(batch):
    """把排着的依次合到最新主干上：(主干, [(这一条, 合上它之后的提交)])。和主干冲突的当场退回；只和前面几条冲突的留在队里，等它们进了主干再看"""
    if not (WORK / ".git").exists():
        git("worktree", "prune", cwd=CHECKOUT)
        git("worktree", "add", "--detach", str(WORK), "origin/main", cwd=CHECKOUT)
    # 上一个领头的动检出时被杀，git 会留下锁文件；用这个检出的只有领头的，拿着队列锁时它们都是残留
    for left in Path(git("rev-parse", "--absolute-git-dir").stdout.strip()).glob("*.lock"):
        left.unlink()
    fetched = remote("git", "fetch", "-q", "origin", "+main:refs/remotes/origin/main", *[t["head"] for t in batch], cwd=WORK)
    if fetched.returncode:
        raise SystemExit(f"拉不到主干与 PR：{fetched.stderr.strip()}")
    base = git("rev-parse", "origin/main").stdout.strip()
    git("checkout", "-q", "--force", "--detach", base)
    git("clean", "-fdq")
    car = []
    for ticket in batch:
        message = f"Merge pull request #{ticket['pr']} from {ticket['from']}\n\n{ticket['title']}"
        if git("merge", "-q", "--no-ff", "-m", message, ticket["head"], check=False).returncode == 0:
            car.append((ticket, git("rev-parse", "HEAD").stdout.strip()))
            continue
        files = "、".join(git("diff", "--name-only", "--diff-filter=U").stdout.split())
        git("merge", "--abort")
        if git("merge-tree", "--write-tree", base, ticket["head"], check=False).returncode:
            settle(ticket, False, f"和主干冲突：{files}。把主干合进来、解掉、推上去，再 land")
    return base, car


def check(*lane):
    """在专用检出里跑整套检查，给了 lane 就只跑这一段：它的结论（gate.py 的 gate.json）；没有结论就是没跑到头，算红。
    输出进日志；领头的被叫停时它跟着停。队列锁带进去（main）"""
    REPORT.unlink(missing_ok=True)
    with open(LOG, "a") as log:
        job = subprocess.Popen([WORK / "apple/scripts/xc.sh", "gate", *lane], cwd=WORK, env=ENV | {"CUEPAD_LANDING": "1"}, stdout=log, stderr=log, close_fds=False)
        try:
            job.wait()
        finally:
            job.terminate()
    if REPORT.exists():
        return json.loads(REPORT.read_text())
    return {"red": [{"run": lane, "why": "\n".join(LOG.read_text(errors="replace").splitlines()[-15:])}], "unrun": [], "flaky": []}


def still(failures, flaky):
    """在停着的这个提交上再跑一遍：还没过的；过了的记进 flaky。整段重跑才露出来的用例是头一回红，也再跑一遍才算"""
    left = []
    for failure in failures:
        report = check(*failure["run"])
        bad = report["red"] or report["unrun"]
        flaky += report["flaky"] if bad else [*report["flaky"], *failure["why"].splitlines()]
        for found in bad:
            left += [found] if set(found["run"]) <= set(failure["run"]) else still([found], flaky)
    return left


def culprit(base, car, red):
    """全合上是红的，从主干起二分出第一处就红的：(那一条，主干自己就红为 None；它那里红的)"""
    stops = [(None, base), *car]
    green, bad = -1, len(stops) - 1
    while bad - green > 1:
        middle = (green + bad) // 2
        git("checkout", "-q", "--force", "--detach", stops[middle][1])
        # 只认红的：一条用例也没对上（unrun）的，那时还没有这条用例
        if here := [failure for known in red for failure in check(*known["run"])["red"]]:
            bad, red = middle, here
        else:
            green = middle
    return stops[bad][0], red


def turn_back(base, car, red):
    """退回弄红的那一条；主干自己就红的，整车都告诉"""
    guilty, red = culprit(base, car, red)
    details = [line for failure in red for line in (failure["why"], f"重跑：apple/scripts/xc.sh {shlex.join(failure['run'] or ['gate'])}")]
    riders = [ticket for ticket, _ in car]
    if not guilty:
        for ticket in riders:
            settle(ticket, False, "\n".join(["没合，不怪它：主干自己就是红的，或这台 Mac 的环境坏了（一条 PR 都没合上时同样红）。", *details, "先修这个，再 land"]))
        return
    ahead = names(riders[: riders.index(guilty)])
    settle(guilty, False, "\n".join([f"退回：合到最新主干{f'与先排的 {ahead} ' if ahead else ''}上就红了，合它之前是绿的。", *details, "先把主干合进来再重跑。修好推上去，再 land"]))


def red_cases(run):
    """GitHub 上的一遍为什么红：红了的各段的错误标注。测试的是红的用例与原因（test_summary.py 写的），别的是那一步自己报的（如断网）"""
    def ask(path, pick):
        return remote("gh", "api", f"repos/{{owner}}/{{repo}}/{path}", "--jq", pick, patience=0).stdout
    jobs = ask(f"actions/runs/{run}/jobs", '.jobs[] | select(.conclusion == "failure") | .id').split()
    return "".join(ask(f"check-runs/{job}/annotations", '.[] | select(.annotation_level == "failure" and (.message | startswith("Process completed with exit code") | not)) | .message[:2000]') for job in jobs).strip()


def aftermath():
    """进了主干之后要让人知道的：主检出快进没有，每周换新的真 Agent（agents.yml）是不是红着（都不挡合并）"""
    news, main = [], git("worktree", "list", "--porcelain", cwd=CHECKOUT).stdout.split("\n", 1)[0].removeprefix("worktree ")
    if git("merge", "-q", "--ff-only", "@{upstream}", cwd=main, check=False).returncode:
        news.append("主检出没快进（多半被本地改动挡住）：留着，在交回里说")
    runs = remote("gh", "run", "list", "--branch", "main", "--workflow", "agents.yml", "--status", "completed", "--limit", "10", "--json", "databaseId,conclusion,displayTitle", patience=0)
    latest = next((r for r in json.loads(runs.stdout or "[]") if r["conclusion"] != "cancelled"), None)
    if latest and latest["conclusion"] != "success":
        news.append(f"各家 Agent 的最新版没过测试，用户手上的可能已经坏了：{latest['displayTitle']}（run {latest['databaseId']}）\n{red_cases(latest['databaseId'])}\n"
                    f"要修：xc.sh agents latest 换成最新版重现，修好连清单一起合进来；偶发的重跑：gh run rerun {latest['databaseId']} --failed")
    return news


def publish(lock):
    """专用检出停着的主干最新这一版发到测试通道（release.py；没有要发的它不备），交回成没成。先把编好的包拷成一份（编和拷的时候同 check 一样拿着队列锁），
    就放下队列让下一车用这个检出，发布的一两分钟不占队。发布另起一个会话：等它的人半路被停，它照样发完，不会停在换更新源的中间"""
    copied = subprocess.run([WORK / "apple/scripts/xc.sh", "release", "stage"], cwd=WORK, env=ENV, capture_output=True, text=True, close_fds=False)
    fcntl.flock(lock, fcntl.LOCK_UN)
    said, code, out = copied.stderr, copied.returncode, copied.stdout.strip()
    if out:
        with open(f"{out}/log", "w+") as log:
            code = subprocess.Popen([f"{out}/source/apple/scripts/xc.sh", "release", "beta", out], env=ENV, stdout=log, stderr=log, start_new_session=True).wait()
            log.seek(0)
            said = log.read()
    said = said.strip().splitlines()
    print("\n".join(said[-1:] if code == 0 else ["内测版没发成（已经进了主干的不受影响）：", *said[-25:], "解决后跑 apple/scripts/xc.sh release beta；不急就不用管，下一次合并会连它一起发"]), flush=True)
    return code == 0


def beta():
    """不合什么，只把主干最新的发一遍（xc.sh release beta）：轮到了就走合并后的那一段"""
    with queue_lock() as lock:
        if not take(lock):
            say("等这一车合完")
            fcntl.flock(lock, fcntl.LOCK_EX)
        stack([])
        return publish(lock)


def ride():
    """一趟：绿了整车进主干，红了退回一条。交回主干往前了没有"""
    base, car = stack(queued())
    if not car:
        return False
    began, riders, commit = time.monotonic(), [t for t, _ in car], car[-1][1]
    say(f"{time.strftime('%H:%M')} 检查 {names(riders)}（日志 {LOG}）")
    LOG.parent.mkdir(exist_ok=True)
    LOG.write_text("")
    report = check()
    flaky = report["flaky"]
    if red := still(report["red"], flaky) or still(report["unrun"], flaky):
        turn_back(base, car, red)
        return False
    took = clock(time.monotonic() - began)
    pushed = remote("git", "push", "-q", "origin", f"{commit}:refs/heads/main", cwd=WORK)
    if "[rejected]" in pushed.stderr:
        say("主干刚被别处推前了，合到新主干上重新检查")
        return False
    if pushed.returncode:
        raise SystemExit(f"检查过了，推不进主干：{pushed.stderr.strip()}")
    news = aftermath()
    for ticket, merged in car:
        settle(ticket, True, "\n".join([f"进了主干：{merged[:9]}（{f'同一车 {len(car)} 条，' if len(car) > 1 else ''}检查 {took}）", *news]))
    if flaky:
        told = remote("gh", "issue", "comment", FLAKY_LEDGER, "--body", "\n".join([f"合并检查里头一遍红、重跑就过（{names(riders)}）：", "```", *flaky, "```"]))
        say("偶发红记进了 #" + FLAKY_LEDGER if told.returncode == 0 else f"偶发红没记上 #{FLAKY_LEDGER}（{told.stderr.strip()}）：\n" + "\n".join(flaky))
    return True


def collect(mine):
    """等着的里有了结果的：说出来、从 mine 去掉；有没合上的交回真"""
    settled = [result(pr) for pr in mine if result(pr).exists()]
    found = [json.loads(path.read_text()) for path in settled]
    for path, outcome in zip(settled, found):
        path.unlink()
        mine.remove(int(path.name.split("-")[0]))
        print(outcome["text"], flush=True)
    return not all(outcome["landed"] for outcome in found)


def main(refs):
    # 被叫停（会话的命令超时、用户打断）时正常退出：检查跟着停，锁与排队随进程没了
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    mine, failed = list(dict.fromkeys(enqueue(ref) for ref in refs or [None])), False
    say(f"{time.strftime('%H:%M')} 排进合并队列：{' '.join(f'#{pr}' for pr in mine)}")
    with queue_lock() as lock:
        while mine:
            leading = take(lock)  # 先拿锁再看结果：上一个领头的放锁前已经写好
            failed = collect(mine) or failed
            if leading:
                if mine and ride():
                    failed = collect(mine) or failed
                    publish(lock)
                fcntl.flock(lock, fcntl.LOCK_UN)
            elif mine:
                time.sleep(2)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
