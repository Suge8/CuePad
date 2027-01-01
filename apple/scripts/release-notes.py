#!/usr/bin/env python3
"""更新说明，Markdown。Sparkle 的更新窗（appcast 里嵌的 description）与 GitHub Release 的正文用同一份（release-beta.sh、release-promote.sh）。
用法：release-notes.py prs <旧提交> <新提交>   测试版的：两个提交之间合进主干的 PR，一条一行（标题，下面跟正文第一段）；旧提交不含、新提交含；没有能列的 PR 时什么也不打印
      release-notes.py changelog <版本号>        正式版的：CHANGELOG.md 里这个版本号那一节（标题以版本号结尾的 ## 那一节，如 "## January 2027 — 1.0"），不含标题；没有或是空的就失败
PR 认主干第一父链上的合并提交（Merge pull request #N）与压缩合并（标题结尾的 (#N)）；标题与正文向 GitHub 要（gh）。
标题带 Conventional Commits 前缀的，chore、docs、test、ci、build、refactor、style 用户感不到，不列；其余去掉前缀列出。
正文第一段是第一个空行或小标题之前的那段（HTML 注释不算），写给用户看（PR 模板的约定）；没写就只列标题，整段加粗的当小标题。"""
import json, re, subprocess, sys

HIDDEN = {"chore", "docs", "test", "ci", "build", "refactor", "style"}
PREFIX = re.compile(r"^(\w+)(?:\([^)]*\))?!?:\s*")
NUMBER = re.compile(r"^Merge pull request #(\d+) |\(#(\d+)\)$")


def merged(old, new):
    subjects = subprocess.run(["git", "log", "--first-parent", "--reverse", "--format=%s", f"{old}..{new}"],
                              capture_output=True, text=True, check=True).stdout.splitlines()
    return [int(m[1] or m[2]) for m in map(NUMBER.search, subjects) if m]


def lead(body):
    text = re.sub(r"<!--.*?-->", "", body or "", flags=re.S).strip()
    first = re.split(r"\n\s*\n|\n#", text, maxsplit=1)[0].strip()
    return "" if first.startswith(("#", "```", "|", "<")) or re.fullmatch(r"\*\*[^*]+\*\*", first) else " ".join(first.split())


def entry(number):
    pr = json.loads(subprocess.run(["gh", "pr", "view", str(number), "--json", "title,body"],
                                   capture_output=True, text=True, check=True, timeout=120).stdout)
    kind = PREFIX.match(pr["title"])
    if kind and kind[1].lower() in HIDDEN:
        return None
    line = f"- {PREFIX.sub('', pr['title'])} (#{number})"
    more = lead(pr["body"])
    return f"{line}\n  {more}" if more else line


def changelog(version):
    with open("CHANGELOG.md", encoding="utf-8") as file:
        sections = re.split(r"^## ", file.read(), flags=re.M)[1:]
    for section in sections:
        heading, _, body = section.partition("\n")
        if heading.split()[-1:] == [version]:
            return body.strip()
    return ""


def main():
    command, *args = sys.argv[1:] or [""]
    if command == "prs" and len(args) == 2:
        lines = [line for line in map(entry, merged(*args)) if line]
        if lines:
            print("\n".join(lines))
    elif command == "changelog" and len(args) == 1:
        print(changelog(args[0]) or sys.exit(f"CHANGELOG.md 里没有 {args[0]} 这一节（标题以版本号结尾的 ## 那一节），正式版的更新说明从它来：先写好、合进主干再转正"))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
