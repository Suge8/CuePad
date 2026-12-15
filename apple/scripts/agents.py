#!/usr/bin/env python3
"""测试用的真 Agent 与起中转的 bun：按 CuePadKit/Tests/agents.json 钉住的版本装进专用缓存，不碰用户 PATH 上的版本与登录。

  xc.sh agents status [家…]     列出每家钉住的版本、装没装、装在哪
  xc.sh agents install [家…]    装缺的（不给家就全装）；装好的不重装，清单里那一条改过的（如只抬了 with 里的包）重装

缓存根是 CUEPAD_AGENTS_CACHE（默认 ~/Library/Caches/cuepad-agents），每家一个 <家>/<版本>/ 目录，可执行文件在其中的 bin/<命令>
（npm 装的旁边还有装它用的 node）。
直链（url）按 sha256 核对；是 .zip 的取包里名为 bin 的那个文件。直链那一条也可以有 with：这些 npm 包装进同一目录的 node_modules
（bun 那条带 TypeScript 与 bun 的类型声明，测试拿它们对中转做类型检查）。
先装进同级的临时目录、跑通 --version 再改名过去：目录在就是装完整了（测试只认这个，CueTestSupport 的 PinnedAgent）。
目录里的 spec.json 是装它时清单里的那一条：目录按版本取名，with 里的包换了版本目录名不变，靠它认出来。
npm 用缓存里自己的配置与下载缓存（不读用户的 ~/.npmrc，免得带上那里的令牌）；代理照环境变量。
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from io import BytesIO
from pathlib import Path

MANIFEST = Path(__file__).resolve().parent.parent / "CuePadKit/Tests/agents.json"
ROOT = Path(os.environ.get("CUEPAD_AGENTS_CACHE") or Path.home() / "Library/Caches/cuepad-agents")


def target(name, spec):
    return ROOT / name / spec["version"]


def npm(packages, into):
    npm_home = ROOT / ".npm"
    npm_home.mkdir(parents=True, exist_ok=True)
    (npm_home / "npmrc").touch()
    env = {**os.environ, "npm_config_userconfig": str(npm_home / "npmrc"), "npm_config_cache": str(npm_home / "cache"),
           "npm_config_update_notifier": "false", "npm_config_fund": "false", "npm_config_audit": "false"}
    subprocess.run(["npm", "install", "--prefix", str(into), "--no-save", "--loglevel=error", *packages], env=env, check=True)


def npm_install(spec, into):
    npm([f"{spec['npm']}@{spec['version']}"] + spec.get("with", []), into)
    (into / "bin").mkdir()
    (into / "bin" / spec["bin"]).symlink_to(Path("../node_modules/.bin") / spec["bin"])
    # 装它的那个 Node 一起放进 bin：测试只把 bin 放进 PATH（不用跑测试的环境里的 PATH）
    (into / "bin/node").symlink_to(shutil.which("node"))


def url_install(spec, into):
    with urllib.request.urlopen(spec["url"]) as response:
        data = response.read()
    digest = hashlib.sha256(data).hexdigest()
    if digest != spec["sha256"]:
        sys.exit(f"{spec['url']} 的 sha256 是 {digest}，清单里是 {spec['sha256']}")
    if spec["url"].endswith(".zip"):
        with zipfile.ZipFile(BytesIO(data)) as archive:
            data = archive.read(next(name for name in archive.namelist() if Path(name).name == spec["bin"]))
    (into / "bin").mkdir(parents=True)
    binary = into / "bin" / spec["bin"]
    binary.write_bytes(data)
    binary.chmod(0o755)
    if "with" in spec:
        npm(spec["with"], into)


def current(name, spec):
    stamp = target(name, spec) / "spec.json"
    return stamp.exists() and json.loads(stamp.read_text()) == spec


def install(name, spec):
    final = target(name, spec)
    if current(name, spec):
        return
    final.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{spec['version']}-", dir=final.parent))
    try:
        print(f"装 {name} {spec['version']} → {final}", file=sys.stderr)
        (npm_install if "npm" in spec else url_install)(spec, staging)
        with tempfile.TemporaryDirectory() as home:
            subprocess.run([str(staging / "bin" / spec["bin"]), "--version"], check=True, stdout=subprocess.DEVNULL, timeout=120,
                           env={**os.environ, "HOME": home, "GROK_DISABLE_AUTOUPDATER": "1", "DISABLE_AUTOUPDATER": "1"})
        (staging / "spec.json").write_text(json.dumps(spec))
        shutil.rmtree(final, ignore_errors=True)
        staging.rename(final)
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def main():
    command, *names = sys.argv[1:] or ["status"]
    manifest = json.loads(MANIFEST.read_text())
    unknown = set(names) - manifest.keys()
    if command not in ("status", "install") or unknown:
        sys.exit(f"用法：xc.sh agents <status|install> [{'|'.join(manifest)}…]" + (f"（没有这家：{', '.join(unknown)}）" if unknown else ""))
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
        state = f"已装 {where}" if current(name, spec) else "装的不是清单里这一条，agents install 重装" if where.exists() else "没装"
        print(f"{name:9} {spec['version']:12} {state}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
