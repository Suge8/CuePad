"""xc.sh diag 读各台设备经 iCloud 送到这台 Mac 的诊断（DiagnosticInbox.swift 落的文件），用法与目录约定见 device_diag.py 头注释。"""
import json
import os
import re
import subprocess
import sys

from app_env import CHECKOUT
from diag_report import ARCHIVES, dsyms, shown, summarize

INBOX = os.environ.get("CUEPAD_DIAG_DIR") or os.path.expanduser("~/Library/Logs/CuePad")
ACTIVITY = "activity.json"  # 同 DiagnosticArchive.activity：手机实时活动的取证
SUMMARY = ".summary.json"  # 同 DiagnosticInbox.summary(of:)
USAGE = "-usage.json"  # 同 DiagnosticArchive.usageSuffix：MetricKit 每天一份的用量


def folders():
    """收件目录下每台设备一个目录（以点开头的是收件进度）。"""
    if not os.path.isdir(INBOX):
        sys.exit(f"{shown(INBOX)} 还没有：这台 Mac 上的 CuePad 还没收到过别的设备的诊断（要登着同一个 iCloud、开着同步）。"
                 "读隔离实例的给 CUEPAD_DIAG_DIR=<库目录>/Logs")
    return sorted(d for d in os.listdir(INBOX) if not d.startswith(".") and os.path.isdir(f"{INBOX}/{d}"))


def overview():
    names = folders()
    print(f"{shown(INBOX)}：{len(names)} 台设备" + ("" if names else "（还没收到过）"))
    for name in names:
        files = sorted((f for f in os.listdir(f"{INBOX}/{name}") if f != ACTIVITY and not f.endswith(SUMMARY)), reverse=True)
        logs = [f for f in files if f.endswith(".log")]
        days = [f for f in files if f.endswith(USAGE)]
        print(f"  {name}：诊断 {len(files) - len(logs) - len(days)} 份、日志 {len(logs)} 份、用量 {len(days)} 天；最新 {files[0] if files else '无'}")


def device_dir(wanted):
    names = folders()
    hits = [n for n in names if n == wanted] or [n for n in names if n.startswith(wanted)]
    if len(hits) != 1:
        sys.exit(f"{shown(INBOX)} 里对上「{wanted}」的设备有 {len(hits)} 台；有这些：{'、'.join(names) or '无'}")
    return f"{INBOX}/{hits[0]}"


def inbox(wanted, full):
    folder = device_dir(wanted)
    files = sorted((f for f in os.listdir(folder) if f != ACTIVITY and not f.endswith(SUMMARY)), reverse=True)
    reports = [r for f in files if f.endswith(".json") and not f.endswith(USAGE) for r in metrickit(f"{folder}/{f}")]
    print(f"{shown(folder)}：诊断 {len(reports)} 份")
    # iOS 上本机的调试与测试实例和正式版同一个 bundle id（Mac 的本机构建在换成 <前缀>.dev 之前也是），系统把它们的崩溃一并送给正式版：没发布过的构建号（没有 mac/、ios/ 标签）只报个数
    released = {t.split("/", 1)[1] for t in subprocess.run(["git", "tag", "-l", "mac/*", "ios/*"], capture_output=True, text=True, cwd=CHECKOUT).stdout.split()}
    build = lambda r: (re.search(r"（(.+?)）", r["app"] or "") or [None, None])[1]
    unreleased = [r for r in reports if build(r) not in released | {None}]
    if unreleased:
        print(f'其中 {len(unreleased)} 份来自没发布过的构建（构建号 {"、".join(sorted({build(r) for r in unreleased}))}，本机的调试与测试实例），不列')
    summarize([r for r in reports if r not in unreleased])
    logs = [f for f in files if f.endswith(".log")]
    print(f"\n日志 {len(logs)} 份" + ("" if logs else "：设置里点\"把最近日志发到 Mac\"送一份；主线程卡住后恢复的，卡住前后那段自动附上"))
    for name in logs:
        text = open(f"{folder}/{name}", encoding="utf-8", errors="replace").read()
        lines = text.splitlines()
        levels = {}
        for line in lines[1:]:
            parts = line.split(" ", 3)
            if len(parts) > 2:
                levels[parts[2]] = levels.get(parts[2], 0) + 1
        print(f"  {shown(folder + '/' + name)}\n    {lines[0] if lines else '（空）'}\n    " + "、".join(f"{k} {v}" for k, v in sorted(levels.items())))
        if full:
            print("\n".join(lines[1:]))
    usage([f"{folder}/{f}" for f in files if f.endswith(USAGE)], full)
    if os.path.exists(f"{folder}/{ACTIVITY}"):
        events = json.load(open(f"{folder}/{ACTIVITY}"))["events"]
        print(f"\n实时活动取证 {len(events)} 条（最近 7 天、至多 96 条）：{shown(folder + '/' + ACTIVITY)}")
        keys = ("action", "activity", "reason", "sourceAt", "contentTag", "tokenTag", "foreground", "errorDomain", "errorCode")
        for event in events if full else events[-10:]:
            print(f'  {event["at"]} ' + " ".join(f"{k}={event[k]}" for k in keys if event.get(k) is not None))


def usage(paths, full):
    """MetricKit 的日用量原样列（值带着系统写的单位）：前后台时长、CPU、GPU、网络、屏幕；all 连其余各节一起列。
    cuepadDownloads 是 App 并进去的（CueStore+Downloads.swift）：那天从 iCloud 下载的条数与内容字节，按记录类型，attachments.file 是附件原件。
    一天一份、不分页面：只看趋势，哪一版变贵了再用 xc.sh perf ab 找是哪里。"""
    print(f"\n用量 {len(paths)} 天" + ("" if paths else "：系统每天交一份，装上带它的版本隔天才有"))
    shown_sections = ("applicationTimeMetrics", "cpuMetrics", "gpuMetrics", "networkTransferMetrics", "cuepadDownloads", "displayMetrics")
    for path in paths:
        day = json.load(open(path))
        print(f"  {os.path.basename(path)}  " + " ".join(f"{k}={v}" for k, v in day.items() if not isinstance(v, (dict, list))) + f'  构建 {day.get("metaData", {}).get("appBuildVersion", "?")}')
        for section, values in day.items():
            if isinstance(values, dict) and section != "metaData" and (full or section in shown_sections):
                print(f"    {section}：" + "、".join(f"{k} {json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else v}" for k, v in values.items()))


def metrickit(path):
    """App 收下时在旁边落的要点（DiagnosticInbox.swift 的 <文件>.summary.json，同 CrashReport.Summary），这里只符号化。"""
    summary = path + SUMMARY
    if not os.path.exists(summary):
        print(f"  {shown(path)} 没有要点（更新 Mac 上的 CuePad 前收的；删掉收件目录里的 .inbox.json 让它从头收一遍）")
        return []
    found = []
    for r in json.load(open(summary)):
        frame = lambda f: {"offset": None, "address": None, "uuid": "", **f, "symbol": None, "base": None}  # Swift 不写空值
        frames = [frame(f) for f in r["frames"]]
        samples = [{"after": x["after"], "frames": [frame(f) for f in x["frames"]]} for x in r.get("samples", [])]  # 更新 CuePad 之前收的要点里没有
        symbols = symbolicate_metrickit(frames + [f for x in samples for f in x["frames"]], r.get("build") or "")
        found.append({"file": path, "date": r["date"], "who": "CuePad", "app": r.get("app") or "", "title": r["title"],
                      "reasons": r["reasons"], "explanation": r.get("explanation"), "frames": frames, "samples": samples, "frames_title": r["framesTitle"],
                      "symbols": symbols, "trail": r["trail"], "id": os.path.basename(path)})
    return found


def symbolicate_metrickit(frames, build):
    """帧的 UUID 对上归档里的 dSYM 就是 CuePad 自己的，用 atos 还原。offsetIntoBinaryTextSegment 按文档是二进制内的偏移，
    但有报告说早期系统在这里放的是二进制的载入地址：大到像地址时当载入地址用，否则载入地址是 address − 偏移。"""
    found = dsyms(build)
    used, batches = set(), {}
    for f in frames:
        dwarf = found.get(f["uuid"])
        if not dwarf or f["offset"] is None:
            continue
        f["own"] = True
        address = f["address"] if f["address"] is not None else 0x100000000 + f["offset"]
        base = f["offset"] if f["offset"] >= 0x100000000 else address - f["offset"]
        batches.setdefault((dwarf, base), []).append((f, address))
        if f["offset"] >= 0x100000000:
            f["offset"] = address - base
        used.add((f["binary"], dwarf, f["uuid"]))
    for (dwarf, base), group in batches.items():  # 一份 dSYM 一次 atos：卡住的取样一份就有上百帧
        lines = subprocess.run(["xcrun", "atos", "-arch", "arm64", "-o", dwarf, "-l", hex(base), *(hex(a) for _, a in group)],
                               capture_output=True, text=True, check=True).stdout.splitlines()
        for (f, _), line in zip(group, lines):
            f["symbol"] = re.sub(r" \(in [^)]+\)", "", line)
    notes = []
    for binary, dwarf, uuid in sorted(used):
        notes.append(f"{binary} 按 {shown(dwarf.split('/dSYMs/')[0])} 还原（UUID {uuid}）")
    if any(f["own"] and not f["symbol"] for f in frames):
        notes.append(f"CuePad 的帧没有对上的 dSYM（找的是 {shown(ARCHIVES)}/*/CuePad * {build}*.xcarchive）")
    return notes
