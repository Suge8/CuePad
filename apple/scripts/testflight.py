#!/usr/bin/env python3
"""TestFlight：内部测试组「内部」、外部公测组「公测」（公开链接给陌生人装）、查构建状态。
用法：testflight.py group [邮箱]    建/取内部测试组「内部」（只拿得到加进组的构建），并把账号里该邮箱的用户加进去
                                    邮箱省略时取凭据文件里的 CUEPAD_TESTER_EMAIL，两者都没有则报错
      testflight.py internal <构建号>
                                    等这个构建处理完（最多 INTERNAL_WAIT 秒），加进「内部」：测试员这时才拿得到它；再 tidy。release-ios.sh 每次上传后跑
      testflight.py public [--limit 人数] [--dry-run]
                                    建/取外部测试组「公测」，开公开链接、人数上限（缺省 1000），打印链接
      testflight.py beta <构建号> [--zh <文字|@文件> --en <文字|@文件>] [--dry-run]
                                    把这个构建发给「公测」：写 Beta 审核要的测试信息（取自凭据文件）、这一版的 What to Test（中、英），
                                    加进组并送 Beta 审核（已送过的不重送）。组不存在就按 public 的缺省建。
                                    不带 --zh、--en 不发：列出它相对公测组里上一个构建的提交（按 ios/<构建号> 标签），供写 What to Test
      testflight.py builds          列出没过期的构建，每行：构建号 处理状态 对外部测试者的状态 是否在公测组（无公测组时写"无公测组"） 是否过期 上传时间
                                    release-beta.sh 的 check_ios_floor 按列读它
      testflight.py tidy [--dry-run]
                                    把旧构建设为过期（不可撤销；已装的照常用到它自己的 90 天）：只留最近上传的 3 个与公测组里最新的那个，
                                    测试员在 TestFlight 里能退回去装的就这几个。internal 加完新构建后跑：新构建处理完才列得出来，早跑会多留一个
--dry-run 只打印要发的写请求（方法、路径、请求体），读请求照发。
beta 读凭据文件（asc.py）里这几项，整个文件会被 bash source，含空格的值用双引号包起来；只在本机，不进云端的发布凭据。
每项只能写一行（按行读，测试描述与审核备注也不能换行）；值里的 $ 会被当成变量展开，要字面的 $ 就别写：
  CUEPAD_BETA_DESCRIPTION_ZH、CUEPAD_BETA_DESCRIPTION_EN  测试描述（测试员在 TestFlight 里看到的 App 介绍）
  CUEPAD_BETA_FEEDBACK_EMAIL                              测试员反馈发到的邮箱
  CUEPAD_REVIEW_FIRST_NAME、CUEPAD_REVIEW_LAST_NAME、CUEPAD_REVIEW_PHONE、CUEPAD_REVIEW_EMAIL  Beta 审核联系人
  CUEPAD_REVIEW_NOTES                                     给审核员的备注（怎么用、不需要登录等）
"""
import argparse, json, subprocess, sys, time
from pathlib import Path

sys.dont_write_bytecode = True
import asc

from app_env import BUNDLE_ID as APP_BUNDLE_ID  # noqa: E402
GROUP_NAME = "内部"
PUBLIC_GROUP = "公测"
PUBLIC_LIMIT = 1000
KEEP_RECENT = 3
INTERNAL_WAIT = 1800
LOCALES = {"zh-Hans": "ZH", "en-US": "EN"}
REVIEW = {"contactFirstName": "CUEPAD_REVIEW_FIRST_NAME", "contactLastName": "CUEPAD_REVIEW_LAST_NAME", "contactPhone": "CUEPAD_REVIEW_PHONE",
          "contactEmail": "CUEPAD_REVIEW_EMAIL", "notes": "CUEPAD_REVIEW_NOTES"}
dry_run = False


def api(method, path, body=None):
    if dry_run and method != "GET":
        print(f"[dry-run] {method} {path}" + (f"\n{json.dumps(body, ensure_ascii=False, indent=2)}" if body else ""))
        data = (body or {}).get("data")
        return {"data": {"id": "dry-run", "attributes": data.get("attributes", {}) if isinstance(data, dict) else {}}}
    status, text = asc.request(method, path, json.dumps(body) if body else None)
    data = json.loads(text) if text.strip() else {}
    if status >= 300:
        raise SystemExit(f"{method} {path} 失败（HTTP {status}）：{data.get('errors', [{}])[0].get('detail', text[:200])}")
    return data


def app_id():
    apps = api("GET", f"/v1/apps?filter[bundleId]={APP_BUNDLE_ID}")["data"]
    if not apps:
        raise SystemExit("App Store Connect 里没有这个 App 记录")
    return apps[0]["id"]


def find_group(app, name, internal):
    for group in api("GET", f"/v1/apps/{app}/betaGroups?limit=200")["data"]:
        if group["attributes"]["name"] == name and bool(group["attributes"].get("isInternalGroup")) == internal:
            return group
    return None


def ensure_group(app):
    """不给"能访问全部构建"（建组时定，之后改不了）。实测：给了的组，测试员对每条版本线都有权限，过期的也算，
    TestFlight 首页就一直显示曾按日期起的 2026.x 旧版本号，而不是最新的构建。构建由 internal 一个个加。"""
    if group := find_group(app, GROUP_NAME, True):
        return group["id"]
    body = {"data": {"type": "betaGroups", "attributes": {"name": GROUP_NAME, "isInternalGroup": True, "hasAccessToAllBuilds": False},
                     "relationships": {"app": {"data": {"type": "apps", "id": app}}}}}
    print(f"已创建内部测试组「{GROUP_NAME}」")
    return api("POST", "/v1/betaGroups", body)["data"]["id"]


def ensure_public_group(app, limit=None):
    """limit 为 None：组已在就不动它的链接设置（beta 用），不在就按缺省人数建。"""
    link = {"publicLinkEnabled": True, "publicLinkLimitEnabled": True, "publicLinkLimit": limit or PUBLIC_LIMIT}
    group = find_group(app, PUBLIC_GROUP, False)
    if not group:
        body = {"data": {"type": "betaGroups", "attributes": {"name": PUBLIC_GROUP, "isInternalGroup": False, "feedbackEnabled": True, **link},
                         "relationships": {"app": {"data": {"type": "apps", "id": app}}}}}
        group = api("POST", "/v1/betaGroups", body)["data"]
        print(f"已创建外部测试组「{PUBLIC_GROUP}」")
    elif limit is not None and any(group["attributes"].get(k) != v for k, v in link.items()):
        group = api("PATCH", f"/v1/betaGroups/{group['id']}", {"data": {"type": "betaGroups", "id": group["id"], "attributes": link}})["data"]
        print(f"已打开「{PUBLIC_GROUP}」的公开链接，上限 {link['publicLinkLimit']} 人")
    return group


def print_link(group):
    a = group["attributes"]
    print(f"「{PUBLIC_GROUP}」公开链接：{a.get('publicLink') or '（还没有）'}" + (f"，上限 {a['publicLinkLimit']} 人" if a.get("publicLinkLimitEnabled") else ""))


def ensure_tester(group, email):
    users = [u for u in api("GET", f"/v1/users?filter[username]={email}")["data"]]
    if not users:
        raise SystemExit(f"账号里没有用户 {email}（内部测试员必须是 App Store Connect 用户）")
    user = users[0]["attributes"]
    testers = api("GET", f"/v1/betaGroups/{group}/betaTesters?limit=200")["data"]
    if any(t["attributes"].get("email", "").lower() == email.lower() for t in testers):
        print(f"{email} 已在测试组里")
        return
    body = {"data": {"type": "betaTesters", "attributes": {"email": email, "firstName": user.get("firstName", ""), "lastName": user.get("lastName", "")},
                     "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": group}]}}}}
    api("POST", "/v1/betaTesters", body)
    print(f"已把 {email} 加入测试组")


def internal(version):
    app = app_id()
    group = ensure_group(app)
    deadline = time.monotonic() + INTERNAL_WAIT
    while True:
        answer = api("GET", f"/v1/builds?filter[app]={app}&filter[version]={version}&filter[preReleaseVersion.platform]=IOS&include=buildBetaDetail&limit=1")
        found = answer["data"]
        state = found[0]["attributes"]["processingState"] if found else "还没出现"
        # 处理完（VALID）之后还有一小段它的测试信息没建好：这时往组里加，App Store Connect 回 404 说没有这个构建（实测上传后约 5 分钟还这样）
        if state == "VALID" and not answer.get("included"):
            state = "测试信息还没建好"
        if state == "VALID":
            break
        if state in ("FAILED", "INVALID"):
            raise SystemExit(f"构建 {version} 处理失败（{state}）：看 App Store Connect 发来的邮件")
        if time.monotonic() > deadline:
            raise SystemExit(f"等了 {INTERNAL_WAIT // 60} 分钟构建 {version} 还没处理好（{state}）；处理完再跑 testflight.py internal {version}")
        time.sleep(30)
    members = api("GET", f"/v1/builds?filter[app]={app}&filter[betaGroups]={group}&filter[id]={found[0]['id']}&fields[builds]=version")["data"]
    if not members:
        api("POST", f"/v1/betaGroups/{group}/relationships/builds", {"data": [{"type": "builds", "id": found[0]["id"]}]})
    print(f"{version} 已在「{GROUP_NAME}」里，测试员拿得到了")
    tidy()


def with_beta_detail(data):
    details = {d["id"]: d["attributes"] for d in data.get("included", []) if d["type"] == "buildBetaDetails"}
    # 刚处理完的构建有一小段还没有测试信息（internal 等的就是它）：按没有状态算
    return [(b, details.get((b["relationships"]["buildBetaDetail"].get("data") or {}).get("id"), {})) for b in data["data"]]


def builds():
    app = app_id()
    group = find_group(app, PUBLIC_GROUP, False)
    public = {b["id"] for b in api("GET", f"/v1/builds?filter[app]={app}&filter[betaGroups]={group['id']}&sort=-uploadedDate&limit=200&fields[builds]=version")["data"]} if group else None
    data = api("GET", f"/v1/builds?filter[app]={app}&filter[expired]=false&sort=-uploadedDate&limit=10&include=buildBetaDetail")
    for build, detail in with_beta_detail(data):
        a = build["attributes"]
        member = "无公测组" if public is None else "在公测组" if build["id"] in public else "不在公测组"
        print(a["version"], a["processingState"], detail.get("externalBuildState", "-"), member, "已过期" if a.get("expired") else "有效", a["uploadedDate"])


def tidy():
    app = app_id()
    live = api("GET", f"/v1/builds?filter[app]={app}&filter[expired]=false&sort=-uploadedDate&limit=200&fields[builds]=version")["data"]
    group = find_group(app, PUBLIC_GROUP, False)
    public = api("GET", f"/v1/builds?filter[app]={app}&filter[betaGroups]={group['id']}&filter[expired]=false&sort=-uploadedDate&limit=1&fields[builds]=version")["data"] if group else []
    keep = {b["id"] for b in live[:KEEP_RECENT] + public}
    old = [b for b in live if b["id"] not in keep]
    for build in old:
        api("PATCH", f"/v1/builds/{build['id']}", {"data": {"type": "builds", "id": build["id"], "attributes": {"expired": True}}})
    print(f"TestFlight 留 {len(live) - len(old)} 个构建（{'、'.join(b['attributes']['version'] for b in live if b['id'] in keep)}），设为过期 {len(old)} 个")


def upsert(existing, key, create, attributes):
    """existing：按 key 对上的已有记录；内容一样不写，有就 PATCH，没有就用 create（类型、关系）POST。"""
    kind = create["type"]
    if existing is None:
        api("POST", f"/v1/{kind}", {"data": {**create, "attributes": {**key, **attributes}}})
    elif any(existing["attributes"].get(k) != v for k, v in attributes.items()):
        api("PATCH", f"/v1/{kind}/{existing['id']}", {"data": {"type": kind, "id": existing["id"], "attributes": attributes}})


def beta_env():
    env = asc.load_env()
    keys = [f"CUEPAD_BETA_DESCRIPTION_{suffix}" for suffix in LOCALES.values()] + ["CUEPAD_BETA_FEEDBACK_EMAIL", *REVIEW.values()]
    if missing := [k for k in keys if not env.get(k)]:
        raise SystemExit(f"Beta 审核要的测试信息不全，在凭据文件 {asc.ENV} 里补上（含空格的值用双引号包起来，各项含义见 testflight.py 头注释）：\n  " + "\n  ".join(missing))
    return env


def text(value):
    return open(value[1:]).read().strip() if value.startswith("@") else value


def brief(version):
    """What to Test 的材料：公测组里比这个构建早的最新那个到它之间的提交标题。范围按上传时打的 ios/<构建号> 标签，不另记账。"""
    app = app_id()
    group = find_group(app, PUBLIC_GROUP, False)
    earlier = [b["attributes"]["version"] for b in api("GET", f"/v1/builds?filter[app]={app}&filter[betaGroups]={group['id']}&limit=200&fields[builds]=version")["data"]
               if int(b["attributes"]["version"]) < int(version)] if group else []
    lines = [f"没给 {version} 的 What to Test（--zh、--en），没有送给「{PUBLIC_GROUP}」；构建已在 TestFlight 上，不用重传。"]
    if earlier:
        last = max(earlier, key=int)
        git = ["git", "-C", str(Path(__file__).parent)]
        subprocess.run([*git, "fetch", "--quiet", "origin", "refs/tags/ios/*:refs/tags/ios/*"], check=True)
        subjects = subprocess.run([*git, "log", "--no-merges", "--format=%s", f"ios/{last}..ios/{version}"], check=True, capture_output=True, text=True).stdout.splitlines()
        lines += [f"它相对公测组里上一个构建 {last} 的提交（{len(subjects)} 条；标题看不出手机上变没变的看提交：git log ios/{last}..ios/{version}）：",
                  *(f"  {subject}" for subject in subjects)]
    else:
        lines.append("公测组里没有比它早的构建：这是测试者拿到的第一版，写装上后先试哪几件事。")
    lines += [f"写中、英文各一份（同一个意思）再跑：python3 {Path(__file__).resolve()} beta {version} --zh <文字|@文件> --en <文字|@文件>",
              "读它的是凭公开链接装了手机版的陌生人，在 TestFlight 的更新页看到：写他在手机上感觉得到的变化，两三句，用界面上看得到的叫法；"
              "只动了 Mac、测试、脚本与内部结构的提交不写。一条感觉得到的都没有就只写一句修了一些问题。"]
    raise SystemExit("\n".join(lines))


def beta(version, notes):
    env = beta_env()  # 先查齐本地的：缺了不发任何 API 请求
    whats_new = {locale: text(notes[suffix]) for locale, suffix in LOCALES.items()}
    app = app_id()
    found = with_beta_detail(api("GET", f"/v1/builds?filter[app]={app}&filter[version]={version}&filter[preReleaseVersion.platform]=IOS&include=buildBetaDetail&limit=1"))
    if not found:
        raise SystemExit(f"App Store Connect 里没有构建 {version}（testflight.py builds 列出最近的）")
    build, detail = found[0]
    if build["attributes"]["processingState"] != "VALID":
        raise SystemExit(f"构建 {version} 还没处理好（{build['attributes']['processingState']}），处理完再发")

    # 测试信息：App 级，所有构建共用
    localizations = {x["attributes"]["locale"]: x for x in api("GET", f"/v1/apps/{app}/betaAppLocalizations")["data"]}
    for locale, suffix in LOCALES.items():
        upsert(localizations.get(locale), {"locale": locale},
               {"type": "betaAppLocalizations", "relationships": {"app": {"data": {"type": "apps", "id": app}}}},
               {"description": env[f"CUEPAD_BETA_DESCRIPTION_{suffix}"], "feedbackEmail": env["CUEPAD_BETA_FEEDBACK_EMAIL"]})
    review = api("GET", f"/v1/apps/{app}/betaAppReviewDetail")["data"]
    upsert(review, {}, {"type": "betaAppReviewDetails"}, {**{field: env[key] for field, key in REVIEW.items()}, "demoAccountRequired": False})

    # 这一版的 What to Test
    localizations = {x["attributes"]["locale"]: x for x in api("GET", f"/v1/builds/{build['id']}/betaBuildLocalizations")["data"]}
    for locale, note in whats_new.items():
        upsert(localizations.get(locale), {"locale": locale},
               {"type": "betaBuildLocalizations", "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}},
               {"whatsNew": note})

    group = ensure_public_group(app)
    members = api("GET", f"/v1/builds?filter[app]={app}&filter[betaGroups]={group['id']}&filter[id]={build['id']}&fields[builds]=version")["data"] if group["id"] != "dry-run" else []
    if not members:
        api("POST", f"/v1/betaGroups/{group['id']}/relationships/builds", {"data": [{"type": "builds", "id": build["id"]}]})
        print(f"已把 {version} 加进「{PUBLIC_GROUP}」")
    # 加进外部组会不会自动送审，文档没写：按构建查一次，没有送审记录才送
    if api("GET", f"/v1/builds/{build['id']}/betaAppReviewSubmission")["data"] is None:
        api("POST", "/v1/betaAppReviewSubmissions", {"data": {"type": "betaAppReviewSubmissions", "relationships": {"build": {"data": {"type": "builds", "id": build["id"]}}}}})
        print(f"已送 {version} 去 Beta 审核")
    print(f"{version} 对外部测试者：{detail.get('externalBuildState', '-')}（送审前的状态；过审后 testflight.py builds 里成 BETA_APPROVED，有外部测试者收到后成 IN_BETA_TESTING）")
    print_link(group)


def tester_email():
    if len(sys.argv) > 2:
        return sys.argv[2]
    email = asc.load_env().get("CUEPAD_TESTER_EMAIL")
    if not email:
        raise SystemExit("缺少测试员邮箱：在凭据文件（~/.appstoreconnect/cuepad.env）里设 CUEPAD_TESTER_EMAIL，或运行 testflight.py group <邮箱>")
    return email


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "group":
        email = tester_email()  # 先取邮箱：缺失时不发任何 API 请求
        app = app_id()
        group = ensure_group(app)
        ensure_tester(group, email)
        builds()
    elif command == "internal" and len(sys.argv) == 3:
        internal(sys.argv[2])
    elif command == "builds":
        builds()
    elif command in ("public", "beta", "tidy"):
        parser = argparse.ArgumentParser(prog=f"testflight.py {command}")
        parser.add_argument("--dry-run", action="store_true")
        if command == "public":
            parser.add_argument("--limit", type=int, default=PUBLIC_LIMIT)
        elif command == "beta":
            parser.add_argument("version")
            parser.add_argument("--zh")
            parser.add_argument("--en")
        args = parser.parse_args(sys.argv[2:])
        dry_run = args.dry_run
        if dry_run:
            print("dry-run：只打印写请求，不发；下面说\"已…\"的都没真做")
        if command == "public":
            print_link(ensure_public_group(app_id(), args.limit))
        elif command == "tidy":
            tidy()
        elif args.zh and args.en:
            beta(args.version, {"ZH": args.zh, "EN": args.en})
        else:
            brief(args.version)
    else:
        sys.exit(__doc__)
