"""换一双没看过过程的眼睛，只看图。critique：界面最该先改的几处，xc.sh shot 每拍一张就挑（app_shots.py 的 batch），shot ab 只挑改后那边；
broken：这一刻画面坏没坏，xc.sh explore 随机点滑时隔几步看一眼。

写成规矩让人记得派是没有用的：那句话在技能里，2026-12-21 到 26 日 54 个会话改了界面，一次也没派。
有没有用是盲测过的，只给图、不给维护者当时的话：他 10 到 12 月发来挑毛病的 66 张截图，嫌的 124 处 critique 说中 55%，72% 的图至少说中一处；
其中他说画坏了的 13 张 broken 认出 10 张，只嫌设计的 53 张里另报 12 张，看图核对 7 张真画坏了，误报的是裁过的、滑到一半的图和它不认识的标志；
随机点滑停稳后的 22 张只报 1 张，是真的（演示数据写重了）。
模型用这台机器上 Pi 的默认模型，不点名：点了名，那个模型下架就坏。没有 pi、没登录、没回音时说一声没看，截图照常算成功。
挑刺的结论走标准错误：标准输出只有图的路径，给脚本读。
"""
import shutil
import subprocess
import sys

from app_env import APPLE

TIMEOUT = 90
TASTE = f"{APPLE}/App/AGENTS.md"
CRITIQUE = """你是界面设计总监，标准是 Apple Design Award 与 Awwwards 获奖作品。只看这张 App 截图，挑出会让挑剔的产品主人不满意的地方。
每条写清：在哪个元素、看到什么毛病（对齐、间距、截断遮挡、层级字号、同类组件不一致、图标语义、多余的字、留白失衡、质感廉价、状态看不清）、怎么改。
按他最可能先开口嫌的排序，最多 5 条，一行一条，每条 45 字以内，不写序号和别的话。只写图上真看得到的；截图里文字写了什么、数据真不真不算。挑不出就只写“没有”。
"""
BROKEN = """这是在一个 App 里随机点滑一阵、停住后的一刻。只判断画面坏没坏：黑块或白块盖住内容、整片该有内容的地方是空的、一行字被拦腰切断、两层内容叠在一起、控件跑出屏外、同一样东西出现两份。
键盘、弹层、菜单、侧栏开着都正常；内容滚到屏边、玻璃底下被遮住也正常；好不好看不管。
没坏只写“没有”，拿不准也写“没有”。坏了写一行，45 字以内：在哪、什么样。
"""
TASTE_NOTE = "下面是主人定过的口味和否决过的做法：照它们做的不算毛病，也不建议改回被否的样子。\n\n"


class Unseen(Exception):
    """没看成：没有 pi、没登录、没回音。"""


def critique(shot):
    """一张图的毛病，一行一条；没看成时是原因。"""
    try:
        return look(CRITIQUE, shot)
    except Unseen as why:
        return [f"没看：{why}"]


def broken(shot):
    """这一刻坏在哪；没坏是 None。"""
    said = look(BROKEN, shot)[0]
    return None if said.startswith("没有") else said


def look(question, shot):
    if not shutil.which("pi"):
        raise Unseen("这台机器没有 pi")
    with open(TASTE) as taste:
        prompt = question + TASTE_NOTE + taste.read()
    command = ["pi", "-p", "--no-session", "--offline", "-ne", "-nt", "-ns", "-nc", "-np", "--no-themes", "--system-prompt", prompt, "--thinking", "low", f"@{shot}", "看图。"]
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Unseen(f"{TIMEOUT} 秒没有回音") from None
    said = [line.strip() for line in done.stdout.splitlines() if line.strip()]
    if done.returncode or not said:
        raise Unseen(done.stderr.strip()[-200:] or "没有回答")
    return said


def report(critiques):
    """critiques：[(图的路径, 毛病)]。"""
    if not critiques:
        return
    print("挑刺（只看图、没看过过程的另一双眼睛；和这次改动有关的改掉再拍，无关的不管）：", file=sys.stderr)
    for shot, lines in critiques:
        print(shot, *(f"  - {line}" for line in lines), sep="\n", file=sys.stderr)
