"""换一双没看过过程的眼睛，只看图。
critique：改前改后放在一起，挑这次改动碰到的地方；xc.sh shot ab 出对照图时每个画面挑一次（shot-ab.py）。
broken：这一刻画面坏没坏；xc.sh explore 随机点滑时隔几步看一眼。

模型用这台机器上 Pi 的默认模型，不点名：点了名，那个模型下架就坏。主人的口味现读 App/AGENTS.md，不抄一份。
"""
import shutil
import subprocess
import sys

from app_env import APPLE

TIMEOUT = 90
TASTE = f"{APPLE}/App/AGENTS.md"
CRITIQUE = """你是界面设计总监，标准是 Apple Design Award 与 Awwwards 获奖作品。给你两张截图时是同一个画面：第一张改前，第二张改后；只给一张时整个画面都是新做的。
先比出这次改了哪里，再只挑改后这张里新加的、动过的、被它带得不协调的地方，说出会让挑剔的产品主人不满意的。两张上一样的东西不管多难看都不写。
每条写清：在哪个元素、看到什么毛病（对齐、间距、截断遮挡、层级字号、同类组件不一致、图标语义、多余的字、留白失衡、质感廉价、状态看不清）、怎么改。
按他最可能先开口嫌的排序，最多 5 条，一行一条，每条 45 字以内，不写序号和别的话。只写图上真看得到的；截图里文字写了什么、数据真不真、时间数字变了都不算。看不出改了什么，或挑不出，就只写“没有”。
"""
BROKEN = """这是在一个 App 里随机点滑一阵、停住后的一刻。只判断画面坏没坏：黑块或白块盖住内容、整片该有内容的地方是空的、一行字被拦腰切断、两层内容叠在一起、控件跑出屏外、同一样东西出现两份。
键盘、弹层、菜单、侧栏开着都正常；内容滚到屏边、玻璃底下被遮住也正常；好不好看不管。
没坏只写“没有”，拿不准也写“没有”。坏了写一行，45 字以内：在哪、什么样。
"""
TASTE_NOTE = "下面是主人定过的口味和否决过的做法：照它们做的不算毛病，也不建议改回被否的样子。\n\n"


class Unseen(Exception):
    """没看成：没有 pi、没登录、没回音。"""


def critique(*shots):
    """改前改后两张（新画面只有改后一张）里这次改动的毛病，一行一条；没看成时是原因。"""
    try:
        return look(CRITIQUE, *shots)
    except Unseen as why:
        return [f"没看：{why}"]


def broken(shot):
    """这一刻坏在哪；没坏是 None。"""
    said = look(BROKEN, shot)[0]
    return None if said.startswith("没有") else said


def look(question, *shots):
    if not shutil.which("pi"):
        raise Unseen("PATH 里没有 pi")
    with open(TASTE) as taste:
        prompt = question + TASTE_NOTE + taste.read()
    command = ["pi", "-p", "--no-session", "--offline", "-ne", "-nt", "-ns", "-nc", "-np", "--no-themes", "--system-prompt", prompt, "--thinking", "low", *(f"@{shot}" for shot in shots), "看图。"]
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Unseen(f"{TIMEOUT} 秒没有回音") from None
    said = [line.strip() for line in done.stdout.splitlines() if line.strip()]
    if done.returncode or not said:
        raise Unseen(done.stderr.strip()[-200:] or "没有回答")
    return said


def report(critiques):
    """critiques：[(画面的名字, 毛病)]。走标准错误：标准输出只有图的路径，给脚本读。"""
    print("挑刺（只看过这几张图的另一双眼睛，只挑这次改动）：站得住的改掉再拍，站不住的不用理。", file=sys.stderr)
    for name, lines in critiques:
        print(name, *(f"  - {line}" for line in lines), sep="\n", file=sys.stderr)
