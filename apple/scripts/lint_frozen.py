#!/usr/bin/env python3
"""lint.sh 的一条规则（在 apple/ 下跑，要 git）：两份 README、落地页与 README 的截图现在是占位，这条分支相对主干不改它们。
大更新落地时它们整套重写：现在改的到时都要重做，截图重拍一张也和别的对不上。
放行的只有别的 lint 逼着改的：与 App 色板同值的落地页色令牌（lint_palette.py）、图标生成器出的品牌图（verify-symbols.py）、落地页的部署备忘。
用户说大更新落地了，就删掉这个文件与 lint.sh 里调它的那一行。"""
import fnmatch, subprocess, sys

from lint_git import fail, git

FROZEN = ("README.md", "README.zh-CN.md", "landing/*", "design/readme/*")
ALLOWED = ("landing/src/styles/base.css", "landing/static/assets/mark.svg", "landing/AGENTS.md")

try:
    base = git("merge-base", "origin/main", "HEAD").strip()
    changed = git("diff", "--name-only", base, "--", "..").split("\n")
except subprocess.CalledProcessError as error:
    fail("查不了冻结的路径", error)
hits = [p for p in changed if p not in ALLOWED and any(fnmatch.fnmatch(p, f) for f in FROZEN)]
if hits:
    print("\n".join(hits))
    print("  → README、落地页（landing/）与 design/readme/ 的截图冻结到大更新落地，现在不改：把这几处改动撤掉（规则与放行的路径在 lint_frozen.py 头注释）\n")
    sys.exit(1)
