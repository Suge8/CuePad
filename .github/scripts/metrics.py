#!/usr/bin/env python3
"""每天把仓库对外的数存进 metrics 分支的几张 CSV（.github/workflows/metrics.yml 每天跑一次）。
GitHub 的访问与克隆数据只留 14 天，不存就没了；CuePad 自己不收任何使用数据，能看的只有这些。
用法：metrics.py <输出目录>；经 gh 调接口（GH_TOKEN）。同一天重跑只改写当天那几行。

repo.csv       每天一行：星、fork、关注、未关的 issue 与 PR
downloads.csv  每天每个安装包一行，累计下载数。CuePad-mac.zip 与 CuePad.dmg 是官网与 README 的下载（新装）；
               CuePad-mac-<构建号>.zip 是自动更新下的那一版（每台 Mac 每版只下一次：还在用并升到这一版的台数）
traffic.csv    每天一行：仓库页的浏览与访客、克隆与克隆者（接口给最近 14 天，逐日改写）
referrers.csv  每天十行以内：最近 14 天把人带到仓库页的来源

后两张要读仓库的管理数据，工作流自带的令牌读不了：云端要有密钥 METRICS_TOKEN
（只读、Administration 权限、只限本仓库的细粒度令牌）。没有时前两张照存，后两张跳过并在运行页上警告。"""
import csv, datetime, json, os, pathlib, subprocess, sys

REPO = os.environ.get("GITHUB_REPOSITORY", "Suge8/CuePad")
out = pathlib.Path(sys.argv[1])
today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()


def api(path):
    return json.loads(subprocess.run(["gh", "api", path], check=True, capture_output=True, text=True).stdout)


def upsert(name, header, rows, key):
    """key 列相同的旧行换成新的，其余保留，按 key 排序写回。"""
    path = out / name
    kept = {}
    if path.exists():
        with path.open(newline="") as file:
            kept = {tuple(row[column] for column in key): row for row in csv.DictReader(file)}
    for row in rows:
        row = dict(zip(header, map(str, row)))
        kept[tuple(row[column] for column in key)] = row
    with path.open("w", newline="") as file:
        writer = csv.DictWriter(file, header, lineterminator="\n")
        writer.writeheader()
        writer.writerows(kept[k] for k in sorted(kept))


repo = api(f"repos/{REPO}")
pulls = api(f"search/issues?q=repo:{REPO}+is:pr+is:open&per_page=1")["total_count"]
upsert("repo.csv", ["date", "stars", "forks", "watchers", "open_issues", "open_prs"],
       [[today, repo["stargazers_count"], repo["forks_count"], repo["subscribers_count"], repo["open_issues_count"] - pulls, pulls]], ["date"])

assets = [[today, release["tag_name"], asset["name"], asset["download_count"]]
          for release in api(f"repos/{REPO}/releases?per_page=100") if not release["draft"]
          for asset in release["assets"]]
upsert("downloads.csv", ["date", "release", "asset", "downloads"], assets, ["date", "release", "asset"])

if os.environ.get("TRAFFIC") == "skip":
    print("::warning::没有 METRICS_TOKEN：仓库的访问、克隆与来源这次没存（GitHub 只留 14 天）。见 .github/scripts/metrics.py 头注释")
    sys.exit(0)
views = {day["timestamp"][:10]: day for day in api(f"repos/{REPO}/traffic/views")["views"]}
clones = {day["timestamp"][:10]: day for day in api(f"repos/{REPO}/traffic/clones")["clones"]}
zero = {"count": 0, "uniques": 0}
upsert("traffic.csv", ["date", "views", "visitors", "clones", "cloners"],
       [[day, views.get(day, zero)["count"], views.get(day, zero)["uniques"], clones.get(day, zero)["count"], clones.get(day, zero)["uniques"]]
        for day in sorted(views.keys() | clones.keys())], ["date"])
upsert("referrers.csv", ["date", "referrer", "views", "visitors"],
       [[today, source["referrer"], source["count"], source["uniques"]] for source in api(f"repos/{REPO}/traffic/popular/referrers")], ["date", "referrer"])
