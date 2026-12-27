#!/usr/bin/env python3
"""界面文字的目录：App/Strings/Localizable.xcstrings（源语言简体中文，译文英文；App、小组件、分享与通知扩展共用，
CuePadKit 的字查主程序这份，String(localized:) 默认就是 main bundle）、App/Strings/Menu.xcstrings（菜单项，表名 Menu，英文标题式；
同一句话当按钮又当菜单项时两边各一条键）与 App/Sources/UI/Debug/Demo.xcstrings（演示库的内容，
表名 Demo，只进 Debug 构建）。键是编译器从字面量抽出的中文原文，不手写键。
  strings.py sync    用 mac 与 ios 构建留下的 .stringsdata 更新目录（xc.sh strings 先编两端再调它）：新字进来等翻译，代码里没了的删掉；
                     缺英文的写进 apple/.derived/strings-todo.json（键 → 出处）
  strings.py set     从标准输入读 {"中文键": "English" | {"one": "…", "other": "…"}} 写进英文（复数按第一个数字参数分）；占位符要与键一致
  strings.py find <词>  列出键里含这个词的界面字与它们的英文：给新字定名词的英文前先查，同一个词只有一种译法
  strings.py merge <祖先> <我们> <他们> <我们的名> <他们的名>
                     git 合并这三份目录时调（合并驱动，设置见 apple/scripts/gitconfig）：按键、语言、复数变体三方合并，
                     两边把同一处写成不同的才算冲突（一边删、一边改的也算），冲突的键两边各一份夹在冲突标记里、以 1 退出
  strings.py check   手机编完后调（xc.sh check 与整套 xc.sh test ios）：这次构建抽到的字都在目录里，每条都有英文且占位符对得上；
                     界面上直接交给文字控件的翻译字面量中间不带全角标点（squeezed）；Menu 表的英文是标题式（lowercased）；
                     三份目录都挂着合并驱动
"""
import json, os, re, subprocess, sys
from glob import glob

APPLE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOGS = {"Localizable": f"{APPLE}/App/Strings/Localizable.xcstrings", "Menu": f"{APPLE}/App/Strings/Menu.xcstrings",
            "Demo": f"{APPLE}/App/Sources/UI/Debug/Demo.xcstrings"}
# 构建配置 → 它的产物目录（xc.sh 的 DERIVED）
BUILDS = {"Debug": f"{APPLE}/.derived", "Debug-iphonesimulator": f"{APPLE}/.derived/ios"}
TODO = f"{APPLE}/.derived/strings-todo.json"
APP_TARGETS = ("CuePad", "CuePadWidget", "CuePadShare", "CuePadNotify")  # 测试目标与命令行工具的字不上界面
# 界面上不用的词 → 改成什么
BANNED = {"可不填": "占位字不写这三个字，能不能空着由提交钮亮不亮说", "在跑": "正在干活写“工作中”，没休眠的会话写“开着”",
          "推进中": "看板的列与任务的状态写“进行中”，“推进”只是交给 Cue 的一档", "结束会话": "让会话歇下写“休眠”", "活预览": "写“预览”",
          "没能": "结果写“…失败：原因”，做不到写“无法…”", "这会儿": "写“暂时”", "开工": "写“开始”", "歇着": "写“空闲”",
          "大脑": "写“模型”", "派发": "写“发送”", "观测": "写“更新”，没有数时写“暂无数据”", "用量": "写“额度”", "打电话": "写“通话”",
          "会话条": "写“侧栏”", "取回": "写“恢复”", "撤不回": "写“无法撤回”", "连不上": "写“无法连接”", "叫醒": "写“唤醒”"}
HAN = re.compile(r"[\u3000-\u303f\u4e00-\u9fff\uff00-\uffef]")
SPEC = re.compile(r"%(?:\d+\$)?[-+ 0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfeEgGcCsSpaA%])")
def intermediates(config):
    return f"{BUILDS[config]}/Build/Intermediates.noindex"


def stringsdata(configs):
    """各构建配置下 App 各目标与 Kit 各模块的 .stringsdata；源文件已删的（旧产物）不算。"""
    files = []
    for config in configs:
        for target in APP_TARGETS:
            files += glob(f"{intermediates(config)}/CuePad.build/{config}/{target}.build/**/*.stringsdata", recursive=True)
        files += [f for f in glob(f"{intermediates(config)}/CuePadKit.build/{config}/*-t.build/**/*.stringsdata", recursive=True) if "/CueTestSupport-t.build/" not in f]
    keep = []
    for f in files:
        data = json.load(open(f))
        if data.get("tables") and os.path.exists(data["source"]):
            keep.append((f, data))
    return keep


def load(table):
    return json.load(open(CATALOGS[table]))


def save(table, catalog):
    open(CATALOGS[table], "w").write(dump(catalog))


def dump(catalog):
    """与 Xcode 写的格式逐字相同（键按码位排序、空对象占三行、末尾无换行），免得 Xcode 打开一次就改动整个文件。"""
    text = json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True)
    return re.sub(r"^( *)(.*)\{\}", lambda m: f"{m.group(1)}{m.group(2)}{{\n\n{m.group(1)}}}", text, flags=re.M)


def specs(text):
    return sorted(c for c in SPEC.findall(text) if c != "%")


def english(entry):
    """英文译文的各个变体；没有译文返回空表。"""
    en = entry.get("localizations", {}).get("en", {})
    if "stringUnit" in en:
        return [en["stringUnit"]["value"]] if en["stringUnit"]["state"] == "translated" else []
    return [v["stringUnit"]["value"] for v in en.get("variations", {}).get("plural", {}).values()]


def retired(entry):
    """代码里已经没有、但旧版写进库里的句子（ShownText 存的是键）：留着译文，各端才显示得出。xcstringstool 只清 stale 的，标 manual 的不动。
    改 ShownText 的原文时，旧键在目录里标 extractionState manual，中文值写新的说法；直接删掉，英文界面的旧消息就露出中文。"""
    return entry.get("extractionState") == "manual"


def problems(key, entry):
    if entry.get("shouldTranslate") is False or not HAN.search(key):
        return None
    variants = english(entry)
    if not variants:
        return "缺英文"
    for v in variants:
        if HAN.search(v):
            return f"英文里有中文：{v}"
    want = specs(key)
    if specs(variants[-1]) != want or any(not set(specs(v)) <= set(want) for v in variants):
        return f"占位符与键不一致：{variants}"
    return None


# 标题式里句中小写的词（Apple 的写法：冠词、并列连词、四个字母以内的介词、不定式的 to）。
# 它们当动词短语的一部分时大写（Hand Off、Turn On），从字面认不出，所以大写了的不拦
MINOR = set("a an the and but or nor for so yet as at by from in into of off on onto out over to up with".split())


def lowercased(text):
    """英文菜单项里该大写却全小写的词：句首、句尾的，和句中不在 MINOR 里的。带大写字母的（iCloud、macOS）是专有名词，不算；占位符填进来的是名字，当一个词。"""
    words = re.findall(r"[A-Za-z][A-Za-z'’-]*", SPEC.sub("X", text))
    return [w for i, w in enumerate(words) if w.islower() and (w not in MINOR or i in (0, len(words) - 1))]


def keep_source(key, entry):
    """每条都写上中文那一份、且是已译：开发语言是英文，中文那边缺了整张表（演示内容、复数），或只有 xcstringstool 补的待译那份
    （多个占位符的键它按位置补一份 state new），编出来都没有中文，中文界面显示英文。待译那份的值就是带位置的原文，照用。"""
    locs = entry.setdefault("localizations", {})
    if not HAN.search(key):
        return
    unit = locs.get("zh-Hans", {}).get("stringUnit")
    if unit is None:
        locs["zh-Hans"] = {"stringUnit": {"state": "translated", "value": key}}
    elif unit["state"] != "translated":
        unit["state"] = "translated"


# 两端构建里各自要有抽取结果的目标（CueBridge 只在 Mac 上编）
EXPECTED = {"Debug": ("CuePad", "CueStore", "CueSync", "CueBridge", "CueEditor"), "Debug-iphonesimulator": ("CuePad", "CueStore", "CueSync", "CueEditor")}


def sync():
    configs = list(EXPECTED)
    # 少了哪一份抽取，那一份里的字就会被当成代码里没了、连同英文一起删掉
    lacking = [f"{c} 的 {t}" for c, targets in EXPECTED.items() for t in targets
               if not glob(f"{intermediates(c)}/{'CuePad.build' if t == 'CuePad' else 'CuePadKit.build'}/{c}/{t if t == 'CuePad' else t + '-t'}.build/**/*.stringsdata", recursive=True)]
    if lacking:
        sys.exit("这些目标没有抽取结果，不收（先 xc.sh build mac 与 ios）：" + "、".join(lacking))
    files = stringsdata(configs)
    subprocess.run(["xcrun", "xcstringstool", "sync", *CATALOGS.values(), "--stringsdata", *[f for f, _ in files]], check=True)
    where = {(t, s["key"]): f"{os.path.relpath(d['source'], APPLE)}:{s['location']['startingLine']}"
             for _, d in files for t, strings in d["tables"].items() for s in strings}
    todo = {}
    for table in CATALOGS:
        catalog = load(table)
        strings = catalog["strings"]
        for key in [k for k, e in strings.items() if e.get("extractionState") == "stale"]:
            del strings[key]
        for key, entry in strings.items():
            keep_source(key, entry)
            if not HAN.search(key) and not english(entry):
                entry["shouldTranslate"] = False
            elif problems(key, entry):
                todo[key] = where.get((table, key), table)
        save(table, catalog)
    json.dump(todo, open(TODO, "w"), ensure_ascii=False, indent=1)
    print(f"缺英文 {len(todo)} 条，见 {os.path.relpath(TODO, os.getcwd())}" if todo else "每条都有英文")


def put():
    """同一个键可能两份目录里都有（界面与演示内容共用一句）：有它的每一份都写。"""
    catalogs = {t: load(t) for t in CATALOGS}
    unit = lambda v: {"stringUnit": {"state": "translated", "value": v}}
    bad = []
    for key, value in json.load(sys.stdin).items():
        holders = [c["strings"] for c in catalogs.values() if key in c["strings"]]
        if not holders:
            bad.append(f"目录里没有：{key}")
            continue
        en = unit(value) if isinstance(value, str) else {"variations": {"plural": {k: unit(v) for k, v in value.items()}}}
        for strings in holders:
            trial = {**strings[key], "localizations": {**strings[key].get("localizations", {}), "en": en}}
            if why := problems(key, trial):
                bad.append(f"{key}：{why}")
                break
            keep_source(key, trial)
            strings[key] = trial
    for table, catalog in catalogs.items():
        save(table, catalog)
    if bad:
        sys.exit("没写进去的：\n" + "\n".join(bad))


def find():
    word = sys.argv[2]
    for key, entry in sorted(load("Localizable")["strings"].items(), key=lambda item: len(item[0])):
        if word in key:
            print(f"{key} → {' | '.join(english(entry))}")


# 换掉圆体-简（Typography+Rounded.swift）或系统修好这个行为后，连同 check 里的调用一起删
SQUEEZE_CALL = re.compile(r'\b(?:Text|Button|Toggle|Label|Link|Menu|Picker|Section|LabeledContent)\(\s*"((?:[^"\\\n]|\\.)*)"')
SQUEEZE_PUNCT = re.compile(r"[，。：、；！？](?=.)")
UNDRAWN = re.compile(r"\.(?:help|accessibility\w*)$")  # 悬停提示由系统用系统字体画，读屏标签只读不画


def enclosing(text, i):
    """i 处往外各层未闭合的调用名，到所在的块为止。"""
    names, depth = [], 0
    while i > 0:
        i -= 1
        if text[i] == ")":
            depth += 1
        elif text[i] == "(":
            if depth:
                depth -= 1
            else:
                names.append(re.search(r"[\w.]*$", text[:i]).group())
        elif text[i] in "{}" and not depth:
            return names
    return names


def squeezed():
    """翻译字面量带着简体中文排版语言进 SwiftUI Text，圆体-简没有半宽标点字形，句中的全角标点后会多出半个字宽；原样显示的不带排版语言。"""
    hits = []
    for path in sorted(glob(f"{APPLE}/App/**/*.swift", recursive=True)):
        if "/Tests/" in path or "/UI/Debug/" in path:
            continue
        text = open(path).read()
        hits += [f"{os.path.relpath(path, APPLE)}:{text.count(chr(10), 0, m.start()) + 1} 「{m.group(1)}」" for m in SQUEEZE_CALL.finditer(text)
                 if SQUEEZE_PUNCT.search(m.group(1)) and not any(UNDRAWN.search(n) for n in enclosing(text, m.start()))]
    if hits:
        hits.append("句中带全角标点的翻译字面量直接交给文字控件，圆体-简下标点后多出半个字宽：改成 Text(verbatim: String(localized: …))，按钮等控件的标题传 String(localized: …)")
    return hits


def check():
    catalogs = {t: load(t)["strings"] for t in CATALOGS}
    bad = [f"{os.path.relpath(d['source'], APPLE)}:{s['location']['startingLine']} 「{s['key']}」不在目录里"
           for _, d in stringsdata(["Debug-iphonesimulator"]) for t, strings in d["tables"].items() for s in strings
           if s["key"] not in catalogs.get(t, {})]
    bad += [f"「{k}」{why}" for c in catalogs.values() for k, e in c.items() if (why := problems(k, e))]
    bad += [f"「{k}」写了{word}：{fix}" for t in ("Localizable", "Menu") for k, e in catalogs[t].items() if not retired(e)
            for word, fix in BANNED.items() if word in k]
    bad += [f"「{k}」的英文菜单项“{v}”里 {'、'.join(low)} 要大写：菜单项用标题式（系统插进同一张菜单的项是标题式），句中只有冠词、连词、短介词小写"
            for k, e in catalogs["Menu"].items() for v in english(e) if (low := lowercased(v))]
    bad = sorted(set(bad))
    if bad:
        bad.append("界面文字没对齐：xc.sh strings 收进目录，strings.py set 补英文（见头注释）")
    if bad := bad + squeezed() + unmerged_catalogs():
        sys.exit("\n".join(bad))


def unmerged_catalogs():
    """没在 .gitattributes 挂上合并驱动的目录：漏挂的那份合并时退回按行冲突，没有任何报错。"""
    attrs = subprocess.run(["git", "check-attr", "merge", "--", *CATALOGS.values()], capture_output=True, text=True, check=True).stdout
    return [f"{os.path.relpath(path, os.path.dirname(APPLE))} 没挂合并驱动：在 .gitattributes 加一行 merge=xcstrings"
            for path, value in (line.split(": merge: ") for line in attrs.splitlines()) if value != "xcstrings"]


GONE = object()


class Clash(Exception):
    pass


def merged(base, ours, theirs):
    """三方合并一个值：对象按键逐个合（键、语言、复数变体……），stringUnit 的状态与译文一起算一处；两边把同一处写成不同的才是冲突，
    一边删、另一边改的也是（多半是一边改了中文原文、键换了，另一边重写了它的英文：要人把新译法带到新键上）。"""
    if ours == theirs or theirs == base:
        return ours
    if ours == base:
        return theirs
    if GONE in (ours, theirs):
        raise Clash
    base = {} if base is GONE else base
    if not all(isinstance(v, dict) for v in (base, ours, theirs)) or "state" in ours or "state" in theirs:
        raise Clash
    keys = sorted(set(base) | set(ours) | set(theirs))
    out = {k: merged(base.get(k, GONE), ours.get(k, GONE), theirs.get(k, GONE)) for k in keys}
    return {k: v for k, v in out.items() if v is not GONE}


def merge():
    """git 的合并驱动（apple/scripts/gitconfig 的 merge.xcstrings，.gitattributes 点名）：strings.py merge <祖先> <我们> <他们> <我们的名> <他们的名>。
    结果写回 <我们>。冲突的键两边各写一份、夹在冲突标记里（文件这时不是合法 JSON，解决完删掉标记与不要的那份），以 1 退出。"""
    base, ours, theirs = (json.load(open(f)) for f in sys.argv[2:5])
    labels = sys.argv[5:7]
    strings = {"base": base.pop("strings"), "ours": ours.pop("strings"), "theirs": theirs.pop("strings")}
    catalog = merged(base, ours, theirs)
    catalog["strings"], clashes = {}, []
    for key in sorted(set().union(*strings.values())):
        sides = [s.get(key, GONE) for s in strings.values()]
        try:
            entry = merged(*sides)
        except Clash:
            entry = f"strings.py merge 冲突 {len(clashes)}"
            clashes.append(sides[1:])
        if entry is not GONE:
            catalog["strings"][key] = entry

    def unmerged(m):
        key, comma = m.group(1), m.group(3)
        side = lambda e: [] if e is GONE else [f"    {key} : " + dump(e).replace("\n", "\n    ").replace("\n    \n", "\n\n") + comma]
        ours, theirs = clashes[int(m.group(2))]
        return "\n".join([f"<<<<<<< {labels[0]}", *side(ours), "=======", *side(theirs), f">>>>>>> {labels[1]}"])

    text = re.sub(r'^    (".*") : "strings.py merge 冲突 (\d+)"(,?)$', unmerged, dump(catalog), flags=re.M)
    open(sys.argv[3], "w").write(text)
    sys.exit(1 if clashes else 0)


if __name__ == "__main__":
    {"sync": sync, "set": put, "find": find, "check": check, "merge": merge}.get(sys.argv[1] if len(sys.argv) > 1 else "", lambda: sys.exit(__doc__))()
