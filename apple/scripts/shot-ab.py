#!/usr/bin/env python3
"""界面改动的改前改后对照：同一批画面在旧检出与本检出各拍一遍，每个画面拼成一张对照图，发到 CuePad 的当前会话。

用法：xc.sh shot ab <旧检出> <mac|ios|ipad> [-- 启动参数…] [, [-- 启动参数…]]…
  后面就是 `xc.sh shot` 的图清单，不带图路径，如：
    xc.sh shot ab ../../CuePad ios -- -CuePadScene shelf , -- -CuePadScene cue -theme dark
  两个检出各用自己的 xc.sh 构建、拍（各进各的锁）；旧检出一般就是主检出，它的增量构建是现成的。
  两边各拿一份新建的空库起（给了 CUEPAD_SHOT_LIBRARY 就各拷一份它，原件不动），拍完删掉：各检出的默认库跨次沿用、攒下的内容不一样，
  拿默认库拍，同一份代码两边都拍得出差别。要演示数据就带 -CuePadDemo YES。
  对照图在本检出的 apple/.derived/shot-ab/<画面名>.png：手机左改前、右改后，Mac 与 iPad 上改前、下改后（并排太宽，手机上看不清）。
  发送经 PATH 里的 cuepad（cuepad show，发到哪个会话由它按环境认）；没有 cuepad 的机器只出对照图、说明没发。
  改后那边每张挑一遍刺（critic.py），印在最后。
  哪一边拍不出的画面（旧检出还没有这个画面、构建失败）列出来、以 1 退出，其余照发；各自的完整输出在 apple/.derived/shot-ab/<改前|改后>.log。
"""
import os
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import critic  # noqa: E402
from app_env import APPLE, die  # noqa: E402
from app_shots import parse  # noqa: E402

OUT = f"{APPLE}/.derived/shot-ab"
TITLE_WIDTH = 40  # cuepad show 的标题上限（汉字算 2）


def fitted(text):
    """截到 cuepad show 的标题宽度以内。"""
    width, kept = 0, ""
    for ch in text:
        width += 2 if unicodedata.east_asian_width(ch) in "WF" else 1
        if width > TITLE_WIDTH:
            break
        kept += ch
    return kept


def main(argv):
    if len(argv) < 2 or argv[1] not in ("mac", "ios", "ipad"):
        die(__doc__)
    old, platform, tokens = os.path.abspath(argv[0]), argv[1], argv[2:]
    if not os.access(f"{old}/apple/scripts/xc.sh", os.X_OK):
        die(f"{old} 不是 CuePad 检出（没有 apple/scripts/xc.sh）")
    new = os.path.dirname(APPLE)
    if os.path.samefile(old, new):
        die("旧检出就是本检出：改前要另一个检出（一般是主检出）")
    shots = parse("shot", platform, OUT, tokens)
    if any(os.path.dirname(shot.out) != f"{OUT}/shot-{platform}" for shot in shots):
        die("shot ab 不带图路径：两边按启动参数取同一个名字才对得上")
    names = [os.path.splitext(os.path.basename(shot.out))[0] for shot in shots]
    shutil.rmtree(OUT, ignore_errors=True)
    given = os.environ.get("CUEPAD_SHOT_LIBRARY")
    for side, checkout in (("改前", old), ("改后", new)):
        os.makedirs(f"{OUT}/{side}")
        placed = [token for name, shot in zip(names, shots) for token in (",", f"{OUT}/{side}/{name}.png", "--", *shot.args)][1:]
        print(f"{side}：{checkout}", file=sys.stderr, flush=True)
        # App 退出后，它起的 Agent 命令还会活片刻、接着往库里写：库各用各的目录，这次删不净的由下一次开头清
        with tempfile.TemporaryDirectory(dir=OUT, ignore_cleanup_errors=True) as library, open(f"{OUT}/{side}.log", "w") as log:
            if given:
                shutil.copytree(given, library, dirs_exist_ok=True)
            subprocess.run([f"{checkout}/apple/scripts/xc.sh", "shot", platform, *placed], stdout=log, stderr=subprocess.STDOUT,
                           env=os.environ | {"CUEPAD_SHOT_LIBRARY": library, "CUEPAD_CRITIC": "off"})
    sheets, missing = [], []
    for name in names:
        pair = {side: f"{OUT}/{side}/{name}.png" for side in ("改前", "改后")}
        absent = [side for side, shot in pair.items() if not os.path.exists(shot)]
        if absent:
            missing.append(f"{name}（{'、'.join(absent)}没拍出，见 {OUT}/{absent[0]}.log）")
            continue
        sheet = f"{OUT}/{name}.png"
        subprocess.run([f"{APPLE}/scripts/xc.sh", "sheet", sheet, "-cols", "2" if platform == "ios" else "1", *pair.values()], check=True)
        sheets.append((sheet, fitted(f"{'左改前右改后' if platform == 'ios' else '上改前下改后'} {name}")))
    if sheets:
        if shutil.which("cuepad"):
            sent = subprocess.run(["cuepad", "show", *[s for s, _ in sheets], *[a for _, title in sheets for a in ("--title", title)]])
            if sent.returncode:
                die(f"对照图拼好了，没发出去（cuepad show 退出码 {sent.returncode}，原因在上面）")
            print(f"已发到 CuePad：{len(sheets)} 张对照图", file=sys.stderr)
        else:
            print("没发到 CuePad：PATH 里没有 cuepad。对照图在上面列的路径", file=sys.stderr)
    after = [shot for name in names if os.path.exists(shot := f"{OUT}/改后/{name}.png")]
    with ThreadPoolExecutor() as eyes:
        critic.report(list(zip(after, eyes.map(critic.critique, after))))
    if missing:
        die(f"{len(missing)}/{len(names)} 个画面没有对照：" + "；".join(missing))


main(sys.argv[1:])
