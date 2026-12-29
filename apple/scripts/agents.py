#!/usr/bin/env python3
"""测试用的真 Agent 与起中转的 bun：按 CuePadKit/Tests/agents.json 钉住的版本从 npm 装进专用缓存，不碰用户 PATH 上的版本与登录。

  xc.sh agents status [家…]     列出每家钉住的版本、装没装、装在哪
  xc.sh agents install [家…]    装缺的（不给家就全装）
  xc.sh agents latest           清单换成各家此刻的最新版，打印换了哪些；每周由 .github/workflows/agents.yml 做一次，测过才进主干

清单一家一条，家名就是它的命令：
  npm、version   这一家的包与钉住的版本
  with           用户和它一起用的包，装在同一目录
  tools          我们拿它的类型声明做类型检查用的包，装在同一目录，不跟最新
  held           这一家不跟最新，写着为什么

缓存根是 CUEPAD_AGENTS_CACHE（默认 ~/Library/Caches/cuepad-agents），每家的每一套版本一个目录（target），可执行文件在其中的 bin/<家>，旁边是装它用的 node。
先装进同级的临时目录、跑通 --version 再改名过去：目录在就是装完整了（测试只认这个，CueTestSupport 的 PinnedAgent）。
几个检出共用缓存、钉的版本可以不同，各用各的目录；装新版时删掉 UNUSED 秒里没有哪个检出装过或查过的。
装的时候 HOME 是临时的：不读用户的 ~/.npmrc（那里有令牌），各家的装后脚本也碰不到用户目录；代理照环境变量。
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MANIFEST = Path(__file__).resolve().parent.parent / "CuePadKit/Tests/agents.json"
ROOT = Path(os.environ.get("CUEPAD_AGENTS_CACHE") or Path.home() / "Library/Caches/cuepad-agents")
UNUSED = 14 * 86400


def extras(spec):
    return {**spec.get("with", {}), **spec.get("tools", {})}


def target(name, spec):
    """以装了哪些版本取名：这一家的，接着同一目录里别的包的（按包名排）。PinnedAgent 照这个写法找"""
    return ROOT / name / "_".join([spec["version"], *(version for _, version in sorted(extras(spec).items()))])


def install(name, spec):
    final = target(name, spec)
    if final.exists():
        return os.utime(final)
    final.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".", dir=final.parent))
    try:
        print(f"装 {name} {spec['version']} → {final}", file=sys.stderr)
        with tempfile.TemporaryDirectory() as home:
            env = {**os.environ, "HOME": home, "npm_config_update_notifier": "false", "GROK_DISABLE_AUTOUPDATER": "1", "DISABLE_AUTOUPDATER": "1"}
            subprocess.run(["npm", "install", "--prefix", str(staging), "--no-save", "--no-fund", "--no-audit", "--loglevel=error",
                            *(f"{package}@{version}" for package, version in {spec["npm"]: spec["version"], **extras(spec)}.items())], env=env, check=True)
            (staging / "bin").mkdir()
            (staging / "bin" / name).symlink_to(Path("../node_modules/.bin") / name)
            # 装它的那个 Node 一起放进 bin：测试只把 bin 放进 PATH（不用跑测试的环境里的 PATH）
            (staging / "bin/node").symlink_to(shutil.which("node"))
            subprocess.run([str(staging / "bin" / name), "--version"], check=True, stdout=subprocess.DEVNULL, timeout=120, env=env)
        if not final.exists():  # 别的检出同时在装，先到的算
            staging.rename(final)
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    for old in final.parent.iterdir():
        if time.time() - old.stat().st_mtime > UNUSED:
            shutil.rmtree(old)


def follow(package, version):
    """npm 上 latest 标的那一版：用户此刻装到的就是它"""
    newest = subprocess.run(["npm", "view", package, "version"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
    if newest != version:
        print(f"{package} {version} → {newest}")
    return newest


def latest(manifest):
    for spec in manifest.values():
        if "held" not in spec:
            spec["version"] = follow(spec["npm"], spec["version"])
            for package, version in spec.get("with", {}).items():
                spec["with"][package] = follow(package, version)
    entries = (f"  {json.dumps(name)}: {json.dumps(spec, ensure_ascii=False)}" for name, spec in manifest.items())
    MANIFEST.write_text("{\n" + ",\n".join(entries) + "\n}\n")


def main():
    command, *names = sys.argv[1:] or ["status"]
    manifest = json.loads(MANIFEST.read_text())
    unknown = set(names) - manifest.keys()
    if command == "latest" and not names:
        return latest(manifest)
    if command not in ("status", "install") or unknown:
        sys.exit(f"用法：xc.sh agents <status|install> [{'|'.join(manifest)}…] 或 xc.sh agents latest" + (f"（没有这家：{', '.join(unknown)}）" if unknown else ""))
    failed = []
    for name in names or manifest:
        spec = manifest[name]
        if command == "install":
            try:
                install(name, spec)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError) as error:
                failed.append(name)
                print(f"{name} {spec['version']} 没装上：{error}", file=sys.stderr)
        where = target(name, spec)
        print(f"{name:9} {spec['version']:12} {f'已装 {where}' if where.exists() else '没装'}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
