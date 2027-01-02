#!/usr/bin/env python3
"""xc.sh test 的结果，只读结果包，不从日志里认：每个产物目录里 run.xcresult 是这一遍，again.xcresult 是整套跑红了之后只重跑红的那一遍（_test.sh）。
用法：test_summary.py page <完整日志> <xcodebuild 的退出码> <平台> <产物目录…>   收尾的一页结论；xc.sh test 的退出码就是它的
      test_summary.py red <结果包>                                              红的用例，一行一个 -only-testing 参数

重跑过的按重跑的算，重跑才绿的是偶发，单列。点名的一条也没对上时 xcodebuild 照样报成功：这里改成失败（退出码 NO_MATCH）。
结论另写一份给程序读，在日志旁边、同名的 .json（gate.py 读它）：red 是只重跑红的那部分的 xc.sh 参数 run 与原因 why，没有红的为空；flaky 是偶发的用例与原因。
钉住的 Agent 没装时它的用例跳过、原因里带「未覆盖：」（CueTestSupport 的 PinnedAgent）：单列成「没跑、不算通过的」，不混进普通的跳过。"""
import json
import os
import re
import shlex
import subprocess
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass

SHOWN = 10
NO_MATCH = 5


@dataclass
class Case:
    only: str  # -only-testing 认的写法：测试目标/套件/函数；整个测试包没跑完的只有测试目标
    argument: str  # 带参数的用例是哪一个参数，没有为空
    result: str  # Passed、Failed、Skipped、Expected Failure
    why: list  # 红的原因（带文件与行），或跳过的原因
    seconds: float

    @property
    def name(self):
        return (self.only.partition("/")[2] or f"{self.only} 整个没跑完") + (f"（参数 {self.argument}）" if self.argument else "")

    def reran(self, other):
        """other 是重跑时的这一条（重跑整个测试包的，包里每条都是）"""
        return other.only == self.only and self.argument in ("", other.argument) or other.only.startswith(self.only + "/")


def inside(node, kind):
    """node 底下所有 kind 类的结点"""
    for child in node.get("children", []):
        if child["nodeType"] == kind:
            yield child
        yield from inside(child, kind)


def reason(message):
    at = message.get("sourceLocation")
    return message["name"] + (f"（{at['filePath'].rsplit('/', 1)[-1]}:{at['lineNumber']}）" if at else "")


def load(bundle):
    """一个结果包里的全部用例，带参数的一个参数一条"""
    if not os.path.exists(bundle):
        return []
    tests = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle], capture_output=True, text=True, check=True)
    cases = []
    for plan in json.loads(tests.stdout)["testNodes"]:
        for target in plan.get("children", []):
            # 测试包没跑起来、半路连不上时，Xcode 记成 System Failures 套件里的一条，名字是句话，点不了名
            broken = [test for suite in target.get("children", []) if suite["name"] == "System Failures" for test in inside(suite, "Test Case")]
            for test in inside(target, "Test Case"):
                only = target["name"] if test in broken else f"{target['name']}/{test['nodeIdentifier']}"
                for variant in list(inside(test, "Arguments")) or [test]:
                    argument, seconds = variant["name"] if variant is not test else "", test.get("durationInSeconds", 0)
                    why = [m["name"].split(": ", 1)[-1] for m in inside(variant, "Skip Message")] if variant["result"] == "Skipped" else \
                        list(dict.fromkeys(reason(m) for m in inside(variant, "Failure Message")))
                    case = Case(only, argument, variant["result"], why, seconds)
                    # 超过时限的，Xcode 连测试进程一起杀掉，这个包里没跑完的结果包一条也不记（带参数的少了几个参数照样记成通过）：算整个包没跑完，重跑就重跑整包
                    if any("exceeded execution time allowance" in line for line in why):
                        case = Case(target["name"], "", "Failed", [f"{case.name}：{line}" for line in why], seconds)
                    cases.append(case)
    return cases


def read(directories):
    """(每条用例最后的结果, 头一遍红、重跑没红的)"""
    cases, flaky = [], []
    for directory in directories:
        first, again = load(f"{directory}/run.xcresult"), load(f"{directory}/again.xcresult")
        for case in first:
            redone = [c for c in again if case.reran(c)]
            if not redone:
                cases.append(case)
            elif case.result == "Failed" and all(c.result != "Failed" for c in redone):
                flaky.append(case)
        cases += again
    return cases, flaky


def rerun(cases, platform):
    """只重跑这几条的 xc.sh 参数"""
    return ["test", platform, *(f"-only-testing:{only}" for only in dict.fromkeys(c.only for c in cases))]


def listing(cases):
    """按原因归到一起（测试宿主崩一次，它名下的用例全带同一条原因），每条原因列几个用例"""
    grouped = defaultdict(list)
    for case in cases:
        grouped["\n".join(case.why)].append(case.name)
    lines = []
    for why, names in list(grouped.items())[:SHOWN]:
        lines += [f"  ✘ {'、'.join(names[:3])}{f' 等 {len(names)} 条' if len(names) > 3 else ''}", *(f"      {line}" for line in why.splitlines()[:12])]
    return lines + ([f"  还有 {len(grouped) - SHOWN} 种原因，见完整日志"] if len(grouped) > SHOWN else [])


def page(path, status, platform, directories):
    log, (cases, flaky) = open(path, encoding="utf-8", errors="replace").read(), read(directories)
    counts, red = Counter(c.result for c in cases), [c for c in cases if c.result == "Failed"]
    with open(f"{os.path.splitext(path)[0]}.json", "w") as report:
        json.dump({"red": {"run": rerun(red, platform), "why": "\n".join(listing(red))} if red else None, "flaky": listing(flaky)}, report, ensure_ascii=False)
    missed = status == 0 and not cases
    print(f"\n── 测试结论：{'未通过' if status or missed else '通过'}（退出码 {status}）──")
    if missed:
        print("-only-testing 一条测试也没对上：Swift Testing 写 <测试目标>/<Suite 类型名>/<函数名>()，用例所在的类型以源码为准")
        return NO_MATCH
    if not cases:
        print("没有任何用例的结果：多半是编译失败或没跑起来，看上面的错误；完整日志：" + path)
        return status
    print(f"通过 {counts['Passed'] + counts['Expected Failure']}  失败 {len(red)}  跳过 {counts['Skipped']}（带参数的一个参数算一条）")
    if red:
        print("红的：", *listing(red), "只重跑这几条：apple/scripts/xc.sh " + shlex.join(rerun(red, platform)), sep="\n")
        if "GITHUB_ACTIONS" in os.environ:  # 记成这一段的错误标注，land.py 的 red_cases 读它
            print("::error::" + "\n".join(listing(red)).replace("%", "%25").replace("\n", "%0A"))
    elif status:
        crash = re.search(r"(?:\S+:\d+: )?Fatal error: .*", log)
        print(f"测试宿主崩了：{crash[0]}" if crash else "用例都过了但命令失败：看上面的错误输出（编译、超时、测试宿主崩溃）")
    if flaky:
        print("头一遍红、只重跑它就过的（偶发，不拦，但要修）：", *listing(flaky), sep="\n")
    skipped = defaultdict(list)
    for case in cases:
        if case.result == "Skipped":
            skipped["\n".join(case.why)].append(case.name)
    if uncovered := {why.split("未覆盖：", 1)[1]: len(names) for why, names in skipped.items() if "未覆盖：" in why}:
        print("没跑、不算通过的：", *(f"  {why}（{count} 条）" for why, count in sorted(uncovered.items())), sep="\n")
    for why, names in skipped.items():
        if "未覆盖：" not in why:
            suites = list(dict.fromkeys(n.split("/")[0] for n in names))
            print(f"跳过 {len(names)} 条：{why}（{'、'.join(suites[:3])}{f' 等 {len(suites)} 个套件' if len(suites) > 3 else ''}）")
    if warnings := Counter(re.findall(r"^(Thread Performance Checker|Main Thread Checker)", log, re.M)):
        print("运行时警告：" + "，".join(f"{k} {v} 条" for k, v in warnings.items()) + "（日志里搜这个名字）")
    slowest = sorted({c.only: c for c in cases}.values(), key=lambda c: -c.seconds)[:5]
    print("最慢 5 个：" + "；".join(f"{c.seconds:.1f}s {c.only.split('/', 1)[-1]}" for c in slowest))
    print("完整日志：" + path)
    return status or (1 if red else 0)


if __name__ == "__main__":
    command, *rest = sys.argv[1:]
    if command == "red":
        print("\n".join(rerun([c for c in load(rest[0]) if c.result == "Failed"], "")[2:]))
    else:
        sys.exit(page(rest[0], int(rest[1]), rest[2], rest[3:]))
