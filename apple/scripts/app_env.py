"""调试实例的路径、时限与隔离环境（app.py 的规则 1：isolated_env 是唯一一份）。"""
import contextlib
import hashlib
import os
import re
import sys
import tempfile

APPLE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKOUT = os.path.dirname(APPLE)
# App 身份前缀：唯一定义在 Signing.xcconfig 的 CUEPAD_APP_ID
BUNDLE_ID = re.search(r"^CUEPAD_APP_ID *= *(\S+)", open(f"{APPLE}/App/Config/Signing.xcconfig").read(), re.M)[1]
RUNTIME = f"/tmp/cuepad-xc-{os.getuid()}"  # xc.sh 的入口锁与持有者登记（_lock.py），模拟器的就绪文件（按设备分）
READY = f"{APPLE}/.derived/mac-ready"


def mac_slot(checkout=CHECKOUT):
    """那个检出的 Mac 实例位：锁文件与登记里的锁名（_lock.holding 按它找占着的人）。"""
    return f"{checkout}/apple/.derived/mac-app.lock", f"Mac 实例 {checkout}"


SLOT, SLOT_NAME = mac_slot()
# exec 成 CuePad 的那一刻（app_mac.exec_mac 写 {"pid", "execAt"}）：rusage.py 的"启动到就绪"与 perf.py launch 的时刻从这里算
EXEC_AT = f"{APPLE}/.derived/mac-exec-at"
# run 留在模拟器里的实例按角色分（app_sim.keep 的看守登记带着它）：没给 CUEPAD_RUN_ROLE 的是单个 run，
# 再 run 先收掉它；xc.sh fleet 给 iphone、ipad 各一个角色，同一个检出里两台模拟器同时留着实例，互不收掉
RUN_ROLE = os.environ.get("CUEPAD_RUN_ROLE", "")
# 实例借着前台却没到前台时写它（DebugForeground），看守替它拉到前台：别的应用在前台时 App 自己 activate 会被系统忽略
FRONT = f"{APPLE}/.derived/mac-front"
FRONT_RETRY = 0.3  # 拉了还没到前台时隔多久再拉
# 连接目录放 /tmp 下按检出分：socket 路径受 sun_path 104 字节限制，检出路径太长
SOCKETS = f"/tmp/cuepad-app-{os.getuid()}-{hashlib.sha1(CHECKOUT.encode()).hexdigest()[:8]}"
BUILD = re.compile(r".*/apple/\.derived[^/]*/Build/Products/[^/]+/CuePad\.app")
WINDOW = "1440x900"
READY_TIMEOUT = 60
HOLD = 300  # 截图类的看守上限（另加录屏、测量的秒数）：卡在哪一步都不留实例
# 一轮交互验收用不完；不够就再 run 一次（换掉旧的），要等长任务（在 App 里装 Agent）时用 CUEPAD_RUN_SECONDS 放长。忘了收的实例曾活过 14 小时
RUN_TTL = int(os.environ.get("CUEPAD_RUN_SECONDS", 5 * 60))
REC_SECONDS = float(os.environ.get("CUEPAD_REC_SECONDS", 12))


class Failed(SystemExit):
    """一张图失败：批量里记下继续（app_shots.batch），其余地方照常以 1 退出。"""


def die(message):
    print(message, file=sys.stderr, flush=True)
    raise Failed(1)


REAL_LIBRARY = os.path.expanduser("~/Library/Application Support/CuePad")


def disclaimed(argv):
    """起 Mac 实例的命令行：经 disclaim.py 让实例成为自己的 TCC 责任进程（不然麦克风等权限记在起它的那个 App 头上，见 disclaim.py）。"""
    return [sys.executable, "-I", f"{APPLE}/scripts/disclaim.py", *argv]


def run_library(platform):
    """xc.sh run 的库目录：CUEPAD_SHOT_LIBRARY 给的（如 xc.sh real copy 拷的真实库副本），没给用本检出这个平台的默认库。"""
    return os.environ.get("CUEPAD_SHOT_LIBRARY") or default_library(platform)


@contextlib.contextmanager
def shot_library():
    """xc.sh shot、rec 每张的库目录：CUEPAD_SHOT_LIBRARY 给的照用；没给就新建一份空库，拍完删掉。
    沿用同一份时，改过的演示数据进不了图、演示里的时刻越放越旧（“正在压缩上下文 5:49:12”），上一张点过写过的也留到下一张；
    新建只多一两秒。每张一个新目录：App 退出后它起的 Agent 命令还会活片刻、接着往原来的路径写。"""
    given = os.environ.get("CUEPAD_SHOT_LIBRARY")
    if given:
        yield given
        return
    with tempfile.TemporaryDirectory(prefix="library-shot-", dir=f"{APPLE}/.derived", ignore_cleanup_errors=True) as library:
        yield library


def default_library(platform):
    return f"{APPLE}/.derived/library" + ("" if platform == "mac" else f"-{platform}")


def library_env(library):
    """App 认的库目录变量。本检出的默认库是一次性的、跨次沿用：结构早于 App 能开的最老版本时 App 丢掉重建（DebugHooks.discardOlderLibrary）；
    别的库（CUEPAD_SHOT_LIBRARY 给的、脚本自带的）太旧照常报错，不动。"""
    library = os.path.realpath(library)
    disposable = library in {os.path.realpath(default_library(p)) for p in ("mac", "ios", "ipad")}
    return {"CUEPAD_LIBRARY_DIR": library, **({"CUEPAD_LIBRARY_DISPOSABLE": "1"} if disposable else {})}


def isolated_env(library, sockets=SOCKETS):
    library = os.path.realpath(library)
    if library == REAL_LIBRARY or library.startswith(REAL_LIBRARY + "/"):
        die(f"{library} 是真实资料库：本机构建一打开就升级结构、改写并同步出去。用它的副本（xc.sh real）")
    agents = f"{library}/agents"
    # 锁的内部变量不带进实例：实例里的 Agent 再调 xc.sh 要照常进锁
    # 一次性库的标记也不带：实例里的 Agent 起的实例用别的库时，只按那个库自己算（library_env）
    inherited = {k: v for k, v in os.environ.items()
                 if k not in ("CUEPAD_SIM", "CUEPAD_LEASE", "CUEPAD_FAKE_HOME", "CUEPAD_INSERT_LIBRARIES", "CUEPAD_LIBRARY_DISPOSABLE")}
    # agy 问额度时在后台升级自己：新的隔离目录里没有上次检查的记录，每次都会换掉真实的 ~/.local/bin/agy。只认小写的 true（1.5.22 实测；1.6.1 上 1 不认）
    env = dict(inherited, **library_env(library), CUEPAD_PI_SOCKET_DIR=sockets, AGY_CLI_DISABLE_AUTO_UPDATE="true")
    fake_home = os.environ.get("CUEPAD_FAKE_HOME")
    if fake_home:
        # 各家配置、~/.local/bin、~/CuePad 落在假家目录的缺省位置；连接目录照样另起，不抢正式版的
        home = os.path.realpath(fake_home)
        if home == os.path.realpath(os.path.expanduser("~")):
            die("CUEPAD_FAKE_HOME 不能是真的家目录")
        for key in ("CUEPAD_BIN_DIR", "CUEPAD_WORKSPACE_DIR", "CUEPAD_DEVICE_LOGS_DIR", *AGENT_HOMES, "XDG_CONFIG_HOME"):
            env.pop(key, None)
        # Foundation 的家目录看 CFFIXED_USER_HOME；没给 CLAUDE_CONFIG_DIR 的 Claude Code 从钥匙串读真实的登录
        return dict(env, HOME=home, CFFIXED_USER_HOME=home, CLAUDE_CONFIG_DIR=f"{home}/.claude")
    # 各台设备经 iCloud 送来的诊断（LibraryLocation.deviceLogs），xc.sh diag 用 CUEPAD_DIAG_DIR 指过来读
    return dict(env, CUEPAD_BIN_DIR=f"{library}/bin", CUEPAD_WORKSPACE_DIR=f"{library}/CuePad", CUEPAD_DEVICE_LOGS_DIR=f"{library}/Logs",
                **{key: f"{agents}/{name}" for key, name in AGENT_HOMES.items()})


# 各家配置目录的变量 → 隔离库里的目录名；XDG 两项是 OpenCode 的服务登记（XDG_STATE_HOME）与会话数据（XDG_DATA_HOME），
# 不换的话隔离实例会连上用户在跑的 OpenCode 服务、或把拉起的服务落在真实目录；CUEPAD_AGENTS_DIR 是几家共读的 ~/.agents（技能），
# CUEPAD_GEMINI_DIR 是 Antigravity 的 ~/.gemini（它不认环境变量，CuePad 起它时转成参数），
# CUEPAD_AGENTS_CONFIG_DIR 是全局规则共享那份所在的 ~/.config/agents（不换 XDG_CONFIG_HOME：实例里起的 git、gh 还要读真实的配置）
AGENT_HOMES = {"PI_CODING_AGENT_DIR": "pi", "CLAUDE_CONFIG_DIR": "claude", "CODEX_HOME": "codex", "OPENCODE_CONFIG_DIR": "opencode",
               "GROK_HOME": "grok", "DSH_HOME": "dsh", "CUEPAD_GEMINI_DIR": "gemini", "XDG_STATE_HOME": "state", "XDG_DATA_HOME": "data", "CUEPAD_AGENTS_DIR": "shared",
               "CUEPAD_AGENTS_CONFIG_DIR": "agents-config"}
