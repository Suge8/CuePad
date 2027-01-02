#!/usr/bin/env python3
"""发布入口（xc.sh release …），都在维护者的这台 Mac 上发。用户拿到的构建只从主干出：主干上的每一版都过了合并前的门（land.py）。
用法：release.py beta                       把主干最新的提交发到测试通道（release-beta.sh），在哪个检出里跑都一样：排进合并队列，轮到了走合并后自动发的同一段（land.py 的 beta）。
                                            每次合并后都自己发；没发成的，解决后跑它，或等下一次合并连它一起发
      release.py promote <构建号> [旧提交]  把测试通道发过的一版原样给所有人（release-promote.sh）。旧提交是长跑和谁比，不给就是线上的正式版
      release.py ios                        主干最新的提交打包上传，发到 TestFlight 内部组（release-ios.sh）；全机一次一个，占着就列出持有者、以 75 退出，不排队
      release.py stage ； beta <它>         land.py 用，拿着队列锁在它的专用检出里跑：stage 备好要发的那一份、印出在哪（没有要发的不备），之后检出换去编别的也不影响发；接着在那一份里 beta <它>
      release.py unsent <构建号>            release-beta.sh 用：线上是这一版时，还有哪个动了 App 的提交没发，印出它；没有就不印
每次发布用自己的一个目录（$OUT）：source 是停在要发的提交上的干净检出，脚本、配置、源码都从它来；发完就删，成没成都不留。"""
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

sys.dont_write_bytecode = True
import appcast  # noqa: E402
from _lock import hold  # noqa: E402
from app_env import APPLE, CHECKOUT, RUNTIME  # noqa: E402
from gate import PACKAGE, SHIPPED  # noqa: E402

USAGE = "用法：xc.sh release beta | xc.sh release promote <构建号> [旧提交] | xc.sh release ios"


def git(*args, at=CHECKOUT):
    return subprocess.run(["git", "-C", at, *args], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def checkout(commit):
    """这次发布的目录，source 停在 commit"""
    out = Path(tempfile.mkdtemp(prefix="cuepad-release-"))
    git("worktree", "add", "--quiet", "--detach", str(out / "source"), commit)
    return out


def launch(name, out, *args):
    """跑这次发布的脚本，跑完把它的目录删掉。脚本就在那个目录里，所以先记下仓库在哪"""
    repository = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    try:
        code = subprocess.run([out / f"source/apple/scripts/release-{name}.sh", *args], env={**os.environ, "CUEPAD_RELEASE_OUT": str(out)}, close_fds=False).returncode
    finally:
        shutil.rmtree(out)
        git("worktree", "prune", at=repository)
    sys.exit(code)


def stage():
    """beta 要的那一份：停在这个提交的检出，加上用编好的包拼的归档（xcodebuild archive 每次从头编四分钟，编好的包里该有的都有）"""
    # 只认主干的最顶端：过门的是它，合进去的分支提交、同一车里中间那几个合并提交都没单独过过。没提交、没跟踪的源码会编进包里，一样都不能有
    if git("rev-parse", "HEAD") != git("rev-parse", "origin/main") or git("status", "--porcelain", "--", *PACKAGE):
        sys.exit("发布：只发主干最新的提交，这个检出没停在它上面，或有改动、多余的文件")
    # 没有要发的就不备。公开地址上的更新源可能刚换过还是旧的，也可能读不到（换到一半被停，release-beta.sh 会接着换完）：都照备，由它拿着锁再看
    feed = plistlib.loads(Path(APPLE, "App/Config/CuePad-macOS-Info.plist").read_bytes())["SUFeedURL"]
    online = subprocess.run(["curl", "-fsSL", "--max-time", "10", feed], stdout=subprocess.PIPE, text=True)
    if online.returncode == 0 and not unsent(appcast.newest(online.stdout)):
        return ""
    # 合并队列的锁跟着传下去：领头的被停了、包还在编时，检出不让给下一车
    built = subprocess.run([f"{APPLE}/scripts/xc.sh", "package"], stdout=subprocess.PIPE, text=True, close_fds=False)
    if built.returncode:
        sys.exit(built.stdout)
    app, out = Path(built.stdout.splitlines()[-1]), checkout("HEAD")
    archive = out / "CuePad.xcarchive"
    for place, found in (("Products/Applications", [app]), ("dSYMs", app.parent.glob("*.dSYM"))):
        (archive / place).mkdir(parents=True)
        subprocess.run(["cp", "-cR", *found, archive / place], check=True)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    identity = {key: info[key] for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion")}
    (archive / "Info.plist").write_bytes(plistlib.dumps({
        "ArchiveVersion": 2, "CreationDate": datetime.now(), "Name": "CuePad", "SchemeName": "CuePad",
        "ApplicationProperties": {"ApplicationPath": "Applications/CuePad.app", **identity}}))
    return out


def unsent(live):
    """线上是 live 时，还有哪个动了 App 的提交没发。线上的就是这一版、比这一版新，或之间只动了脚本、测试、文档的，没有：换个号再发一遍，用户白更新一次。
    看主干走过的每一步、不比两头的内容：改了又撤的，两头一样，可坏的那一版也许正在发出去，撤回的这一版得跟着发"""
    tag = f"refs/tags/mac/{live}"
    if subprocess.run(["git", "-C", CHECKOUT, "show-ref", "--verify", "--quiet", tag]).returncode:
        git("fetch", "-q", "origin", f"{tag}:{tag}")
    found = git("log", "--first-parent", "-1", "--format=%h", f"{tag}..HEAD", "--", *SHIPPED)
    if not found:
        print(f"线上的 mac/{live} 已含 {git('rev-parse', '--short=9', 'HEAD')} 里的 App 改动，没有要发的", file=sys.stderr)
    return found


def main(command="", *args):
    if command == "stage" and not args:
        print(stage())
    elif command == "unsent" and len(args) == 1:
        print(unsent(*args))
    elif command == "beta" and not args:
        import land
        sys.exit(0 if land.beta() else 1)
    elif command == "beta" and len(args) == 1:
        launch("beta", Path(args[0]))
    elif command == "promote" and len(args) in (1, 2) and args[0].isdigit():
        git("fetch", "-q", "origin", "main", "refs/tags/mac/*:refs/tags/mac/*")
        launch("promote", checkout("origin/main"), *args)
    elif command == "ios" and not args:
        hold(f"{RUNTIME}/release-ios.lock", "ios 发布（全机）", "这台 Mac 已有 ios 发布在运行，等它结束再发", 0)
        git("fetch", "-q", "origin", "main")
        launch("ios", checkout("origin/main"), "testflight")
    else:
        sys.exit(USAGE)


if __name__ == "__main__":
    main(*sys.argv[1:])
