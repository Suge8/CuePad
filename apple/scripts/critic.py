"""截图后自动挑刺：换一双没看过过程的眼睛，只看图，说出界面最该先改的几处。所有截图都经过 app_shots.py 的 batch，由它调；shot-ab.py 只挑改后那边。

写成规矩让人记得派是没有用的：那句话在技能里，2026-12-21 到 26 日 54 个会话改了界面，一次也没派。
有没有用是盲测过的：维护者 10 到 12 月发来挑毛病的 66 张截图，只给图、不给他的话，他嫌的 124 处说中 55%，72% 的图至少说中一处。
模型用这台机器上 Pi 的默认模型，不点名：点了名，那个模型下架就坏。没有 pi、没登录、没回音时说一声没挑，截图照常算成功。
结论走标准错误：标准输出只有图的路径，给脚本读。
"""
import shutil
import subprocess
import sys

from app_env import APPLE

TIMEOUT = 90
TASTE = f"{APPLE}/App/AGENTS.md"
PROMPT = """你是界面设计总监，标准是 Apple Design Award 与 Awwwards 获奖作品。只看这张 App 截图，挑出会让挑剔的产品主人不满意的地方。
每条写清：在哪个元素、看到什么毛病（对齐、间距、截断遮挡、层级字号、同类组件不一致、图标语义、多余的字、留白失衡、质感廉价、状态看不清）、怎么改。
按他最可能先开口嫌的排序，最多 5 条，一行一条，每条 45 字以内，不写序号和别的话。只写图上真看得到的；截图里文字写了什么、数据真不真不算。挑不出就只写“没有”。
下面是主人定过的口味和否决过的做法：照它们做的不当毛病提，也不建议改回被否的样子。

"""


def critique(shot):
    """一张图的毛病，一行一条；没挑成时是原因。"""
    if not shutil.which("pi"):
        return ["没挑：这台机器没有 pi"]
    with open(TASTE) as taste:
        prompt = PROMPT + taste.read()
    command = ["pi", "-p", "--no-session", "--offline", "-ne", "-nt", "-ns", "-nc", "-np", "--no-themes", "--system-prompt", prompt, "--thinking", "low", f"@{shot}", "挑刺。"]
    try:
        done = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return [f"没挑：{TIMEOUT} 秒没有回音"]
    said = [line.strip() for line in done.stdout.splitlines() if line.strip()]
    return said if said and not done.returncode else [f"没挑：{done.stderr.strip()[-200:] or '没有回答'}"]


def report(critiques):
    """critiques：[(图的路径, 毛病)]。"""
    if not critiques:
        return
    print("挑刺（只看图、没看过过程的另一双眼睛；和这次改动有关的改掉再拍，无关的不管）：", file=sys.stderr)
    for shot, lines in critiques:
        print(shot, *(f"  - {line}" for line in lines), sep="\n", file=sys.stderr)
