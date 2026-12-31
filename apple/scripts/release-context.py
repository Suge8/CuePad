#!/usr/bin/env python3
"""发布入口（xc.sh release 经它进 release-<名字>.sh）：每次尝试一个新目录，源码取自固定提交。
用法：release-context.py run mac [提交]          打出 Mac 版的候选，不发（release-mac.sh）；不给提交就是本检出的 HEAD。主干上由云端 swift.yml 与测试同时跑
      release-context.py run beta <run>          把主干上那一遍（swift.yml 的 run 号）留下的候选发到测试通道（release-beta.sh）；只由云端 release.yml 在那一遍全绿后跑
      release-context.py run promote <构建号>    把测试通道里的这一版转正（xc.sh release promote）：本机只是叫云端发布流程去转正并跟到结束，
                                                 转正在云端的发布环境里跑（release-promote.sh），本机不碰发布钥匙串
      release-context.py run ios [提交]          打包并上传到 TestFlight 内部组（release-ios.sh）：全机一把发布锁持有到发布结束，占着就列出持有者、以 75 退出，不排队
      release-context.py seal <尝试目录> <归档> <release_versions 的输出…>  归档与导出产物都要符合快照的 bundle id 与本次构建号，打印构建号
      release-context.py run secrets             把发布凭据打成一包，存成 GitHub 发布环境 release 的机密 RELEASE_HOME（xc.sh release secrets；凭据或钥匙串换了就重跑）
      release-context.py unpack                  云端（swift.yml 的 package、release.yml）把 RELEASE_HOME 还原成本机同样的凭据目录
用户拿到的构建只从主干云端全绿的提交出：Mac 版的候选与结论出自同一遍（beta），iOS 在本机打包前核对（verified）。
"""
import base64, io, json, os, plistlib, re, shutil, subprocess, sys, tarfile, tempfile, time, zipfile
from pathlib import Path

sys.dont_write_bytecode = True
import _lock as lock  # noqa: E402
from app_env import APPLE, CHECKOUT, RUNTIME  # noqa: E402
import asc  # noqa: E402
import provision  # noqa: E402

RELEASES = Path(APPLE) / ".derived/release"
SUITES = "query($owner: String!, $repo: String!, $commit: GitObjectID!) { repository(owner: $owner, name: $repo) { object(oid: $commit) { ... on Commit { checkSuites(first: 100) { nodes { app { slug } branch { name } } } } } } }"
MISSES = 10
USAGE = "用法：xc.sh release mac [提交] | xc.sh release promote <构建号> | xc.sh release ios [提交] | xc.sh release secrets"


def fail(message):
    sys.exit(f"发布：{message}")


def gh(*args):
    return subprocess.run(["gh", *args], cwd=CHECKOUT, check=True, stdout=subprocess.PIPE, text=True).stdout


def main_runs(commit):
    """主干云端给这个提交跑过的几遍；确实没跑过是空的，没查到（查询失败，或跑过却没列出来）是 None。
    GitHub 按提交列运行时偶尔漏掉正在跑的，所以列出来是空的不算没跑过：这个提交名下一套主干的 Actions 检查都没有才是。"""
    try:
        runs = json.loads(gh("run", "list", "--workflow", "swift.yml", "--branch", "main", "--commit", commit, "--json", "status,conclusion,url,event"))
        runs = [run for run in runs if run["event"] != "pull_request"]  # 别的仓库名叫 main 的分支提的 PR 也记成 main
        if runs:
            return runs
        suites = gh("api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-f", f"commit={commit}", "-f", f"query={SUITES}", "--jq",
                    '[.data.repository.object.checkSuites.nodes[]? | select(.app.slug == "github-actions" and .branch.name == "main")] | length')
        return None if int(suites) else []
    except subprocess.CalledProcessError:
        return None


def verified(commit):
    """合并前的门在这台 Mac 上跑（gate.py）；用户拿到的构建只从合并进主干后云端那一遍（swift.yml，干净的机器、正式版的优化）全绿的提交出。
    只认主干上的运行：分支上手动触发的那一遍用的是分支自己的工作流定义。还在跑就在这里等到它出结果；没查到的隔一会儿再查，一直查不到也不发。"""
    said, missed = None, 0
    while True:
        runs = main_runs(commit)
        missed = missed + 1 if runs is None else 0
        if missed == MISSES:
            fail(f"连着 {MISSES} 次没从 GitHub 查到 {commit[:9]} 的主干检查，不知道绿没绿，不发布：看 https://www.githubstatus.com，好了再发")
        if any(run["conclusion"] == "success" for run in runs or []):
            return
        running = [run for run in runs or [] if run["status"] != "completed"]
        if runs is not None and not running:
            break
        now = f"{commit[:9]} 的主干检查还在跑，等它出结果：{running[0]['url']}" if running else f"没从 GitHub 查到 {commit[:9]} 的主干检查，隔一会儿再查"
        if now != said:
            print(now, file=sys.stderr, flush=True)
        said = now
        time.sleep(60)
    seen = "；".join(f"{run['conclusion']} {run['url']}" for run in runs) or "这个提交在主干上没有跑过（不在主干上，或和别的提交一起推上去、只跑了最后一个）"
    fail(f"{commit[:9]} 的主干检查没有全绿，不发布：{seen}。红了先修主干（runner 自己崩的就 gh run rerun <id> --failed）；"
         "被顶掉的、没跑过的就从主干最新的提交发，或 gh workflow run swift.yml --ref main 补跑")


def folder(kind, commit):
    """这次尝试的目录：里面的 commit 是要发的提交。上一次的这时才清（一份一两 GB）：没发成的还翻得到，发成了的要留的都另存着（归档、调试符号、标签、传上去的包）。"""
    attempts = RELEASES / f"{kind}-attempts"
    if attempts.exists():
        shutil.rmtree(attempts)
    attempts.mkdir(parents=True)
    out = Path(tempfile.mkdtemp(prefix=time.strftime("%y%m%d-%H%M%S-"), dir=attempts))
    (out / "commit").write_text(commit + "\n")
    print(f"发布尝试：{out}（提交 {commit[:9]}）", file=sys.stderr, flush=True)
    return out


def snapshot(kind, commit):
    """要编译的：源码取自提交，不取工作区。"""
    out = folder(kind, commit)
    # 只取提交里的文件：未跟踪与被忽略的本地源码进不了产物
    with subprocess.Popen(["git", "-C", CHECKOUT, "archive", commit], stdout=subprocess.PIPE) as source:
        with tarfile.open(fileobj=source.stdout, mode="r|") as archive:
            archive.extractall(out / "source", filter="data")
    if source.returncode:
        fail("git archive 失败")
    return out


def resolve(name):
    found = subprocess.run(["git", "-C", CHECKOUT, "rev-parse", "--verify", "--quiet", f"{name}^{{commit}}"], capture_output=True, text=True)
    if found.returncode:
        fail(f"不认得提交 {name}：先 git fetch origin main")
    return found.stdout.strip()


def launch(name, out, *args):
    script = f"{APPLE}/scripts/release-{name}.sh"
    os.execve(script, [script, *args], dict(os.environ, CUEPAD_RELEASE_OUT=str(out)))


def package(platform, args):
    if len(args) > 1 or args[:1] and args[0].startswith("-"):
        fail(USAGE)
    if subprocess.run(["git", "-C", CHECKOUT, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True, check=True).stdout:
        fail("工作区有没提交的改动，不发布；在干净的检出里发")
    commit = resolve(args[0] if args else "HEAD")
    if platform == "mac":
        launch("mac", snapshot("mac", commit))
    lock.hold(f"{RUNTIME}/release-ios.lock", "ios 发布（全机）", "这台 Mac 已有 ios 发布在运行，等它结束再发", 0)
    verified(commit)
    launch("ios", snapshot("ios", commit), "testflight")


def beta(args):
    """候选与测试结论出自同一遍：那一遍全绿才发。没留候选就是没有要发的（release-mac.sh 判过）。"""
    if len(args) != 1 or not args[0].isdigit():
        fail(USAGE)
    run = json.loads(gh("run", "view", args[0], "--json", "workflowName,headBranch,headSha,conclusion,url"))
    if (run["workflowName"], run["headBranch"], run["conclusion"]) != ("Swift", "main", "success"):
        fail(f"只发主干上全绿的那一遍，{run['url']} 是 {run['workflowName']}、{run['headBranch']}、{run['conclusion'] or '还没跑完'}")
    if "mac" not in gh("api", f"repos/{{owner}}/{{repo}}/actions/runs/{args[0]}/artifacts", "--jq", ".artifacts[].name").split():
        sys.exit(print(f"{run['url']} 没留候选，没有要发的"))
    out = folder("beta", run["headSha"])
    (out / "source").symlink_to(CHECKOUT)  # 没有要编译的：脚本与配置用本检出的
    gh("run", "download", args[0], "-n", "mac", "-D", str(out / "candidate"))
    launch("beta", out, args[0])


def promote(args):
    if len(args) != 1 or not args[0].isdigit():
        fail(USAGE)
    build = args[0]
    if os.environ.get("GITHUB_ACTIONS") == "true":
        launch("promote", snapshot("promote", resolve("HEAD")), build)
    # 发布环境只放行 main：从主干跑
    started = subprocess.run(["gh", "workflow", "run", "release.yml", "--ref", "main", "-f", f"promote={build}"],
                             cwd=CHECKOUT, capture_output=True, text=True)
    said = (started.stdout + started.stderr).strip()
    if started.returncode:
        fail(f"叫云端转正失败：{said}")
    found = re.search(r"https://\S+/actions/runs/(\d+)", said)
    if not found:
        fail(f"已叫云端转正，但 gh 没给出运行地址（{said}）：gh run list --workflow release.yml 找到它，gh run watch 跟到结束")
    print(f"云端转正：{found[0]}", file=sys.stderr, flush=True)
    sys.exit(subprocess.run(["gh", "run", "watch", found[1], "--exit-status"], cwd=CHECKOUT).returncode)


def info(path):
    if path.suffix == ".ipa":
        with zipfile.ZipFile(path) as package:
            return plistlib.loads(package.read("Payload/CuePad.app/Info.plist"))
    return plistlib.loads((path / "Contents/Info.plist").read_bytes())


def seal(out, archive, versions):
    settings = dict(value.split("=", 1) for value in versions)
    config = (out / "source/apple/App/Config/Signing.xcconfig").read_text()
    expected = {"CFBundleIdentifier": re.search(r"^CUEPAD_APP_ID *= *(\S+)", config, re.M)[1],
                "CFBundleVersion": settings["CURRENT_PROJECT_VERSION"]}
    app = archive / "Products/Applications/CuePad.app"
    mac = out.parent.name == "mac-attempts"
    archived = plistlib.loads((app / ("Contents/Info.plist" if mac else "Info.plist")).read_bytes())
    exported = info(out / ("export/CuePad.app" if mac else "export/CuePad.ipa"))
    for key, value in expected.items():
        if archived.get(key) != value or exported.get(key) != value:
            fail(f"归档或导出产物的 {key} 与快照身份或本次构建号不一致")
    print(expected["CFBundleVersion"])


# 发布凭据：asc.py 的凭据文件里发布用的几项（不带别的，如测试员邮箱）、它指向的 API 密钥、provision.py 的专用钥匙串
# （Developer ID 与 Apple Distribution 证书、Sparkle 的私钥、CloudKit 管理令牌）与口令。路径都相对凭据目录，云端还原到同一处，脚本不分本机云端
CREDENTIALS = ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH", "CUEPAD_TEAM_ID")
HOME = Path(asc.ENV).parent


def private(member):
    member.mode = 0o600 if member.isfile() else 0o700
    return member


def secrets():
    key = Path(asc.load_env()["ASC_KEY_PATH"]).relative_to(HOME)
    # 密钥路径写成相对家目录的：云端的家目录不是这台的
    lines = [f"ASC_KEY_PATH=$HOME/{HOME.name}/{key}" if line.startswith("ASC_KEY_PATH=") else line
             for line in Path(asc.ENV).read_text().splitlines() if line.split("=", 1)[0] in CREDENTIALS]
    packed = io.BytesIO()
    with tarfile.open(fileobj=packed, mode="w:gz") as tar:
        env = tarfile.TarInfo(Path(asc.ENV).name)
        env.size, env.mode = len(body := ("\n".join(lines) + "\n").encode()), 0o600
        tar.addfile(env, io.BytesIO(body))
        for path in (HOME / key, Path(provision.KEYCHAIN), Path(provision.KEYCHAIN_PASS)):
            tar.add(path, arcname=str(path.relative_to(HOME)), filter=private)
    subprocess.run(["gh", "secret", "set", "RELEASE_HOME", "--env", "release"], input=base64.b64encode(packed.getvalue()), cwd=CHECKOUT, check=True)


def unpack():
    HOME.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(base64.b64decode(os.environ["RELEASE_HOME"]))) as tar:
        tar.extractall(HOME, filter="data")


def main():
    command, *args = sys.argv[1:] or [""]
    if command == "run" and args and args[0] in ("mac", "ios"):
        package(args[0], args[1:])
    elif command == "run" and args and args[0] == "beta":
        beta(args[1:])
    elif command == "run" and args and args[0] == "promote":
        promote(args[1:])
    elif command == "run" and args == ["secrets"]:  # xc.sh release secrets
        secrets()
    elif command == "seal":
        seal(Path(args[0]), Path(args[1]), args[2:])
    elif command == "unpack":
        unpack()
    else:
        fail(USAGE)


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        fail(error)
