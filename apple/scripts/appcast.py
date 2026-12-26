#!/usr/bin/env python3
"""更新源（appcast.xml）里的条目：没设通道的一条是正式版，人人收到；sparkle:channel 为 beta 的一条只给开了测试版的 Mac（SparkleUpdater 的 allowedChannels）。
条目由 sparkle.sh appcast 生成；这里只挑、拼、比，不改条目里的字。发布脚本用（_release_mac.sh）。
用法：appcast.py newest <appcast>                打印里面最新的构建号（sparkle:version）：发过的最新一版，不分通道
      appcast.py candidate <appcast>               打印里面唯一那条测试版的"版本号 构建号"
      appcast.py beta <线上 appcast> <新 appcast>  打印新的更新源：新 appcast 里那条测试版，加线上那条正式版的原文（一个字节不动）
      appcast.py carried <旧 appcast> <新 appcast> 两份的正式条目逐字节相同才退出 0
      appcast.py promotable <appcast> <构建号>      打印测试版那条的"版本号 下载地址"：要转正的必须正是线上测试通道里的那一版
      appcast.py enclosure <appcast> <构建号>       打印这个构建号那条的下载地址
      appcast.py signature <appcast> <包文件名>     打印下载地址以这个文件名结尾的那条的 EdDSA 签名"""
import re, sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
BETA = "beta"
ITEM = re.compile(r"[ \t]*<item>.*?</item>\n", re.S)


def fail(message):
    sys.exit(f"appcast：{message}")


def items(text):
    found = []
    for raw in ITEM.findall(text):
        node = ET.fromstring(f'<wrap xmlns:sparkle="{SPARKLE}">{raw}</wrap>')[0]
        field = lambda name: node.findtext(f"{{{SPARKLE}}}{name}")
        enclosure = node.find("enclosure")
        found.append({"raw": raw, "channel": field("channel"), "build": field("version"), "short": field("shortVersionString"),
                      "url": enclosure.get("url"), "signature": enclosure.get(f"{{{SPARKLE}}}edSignature")})
    return found


def only(text, channel, what):
    matched = [item for item in items(text) if item["channel"] == channel]
    if len(matched) != 1:
        fail(f"{what}应恰有一条{'正式' if channel is None else '测试版'}条目，有 {len(matched)} 条")
    return matched[0]


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read()


def main():
    command, *args = sys.argv[1:] or [""]
    if command == "newest" and len(args) == 1:
        print(max(int(item["build"]) for item in items(read(args[0]))))
    elif command == "candidate" and len(args) == 1:
        found = only(read(args[0]), BETA, "候选")
        print(found["short"], found["build"])
    elif command == "beta" and len(args) == 2:
        live, new = map(read, args)
        only(new, BETA, "新 appcast ")
        if len(items(new)) != 1:
            fail("新 appcast 应只有测试版这一条")
        official = only(live, None, "线上更新源")["raw"]
        closing = new.rindex("</channel>")
        closing = new.rindex("\n", 0, closing) + 1
        sys.stdout.write(new[:closing] + official + new[closing:])
    elif command == "carried" and len(args) == 2:
        if only(read(args[0]), None, "旧 appcast ")["raw"] != only(read(args[1]), None, "新 appcast ")["raw"]:
            fail("正式条目变了")
    elif command == "promotable" and len(args) == 2:
        text, build = read(args[0]), args[1]
        if only(text, None, "线上更新源")["build"] == build:
            fail(f"{build} 已经是正式版")
        beta = [item for item in items(text) if item["channel"] == BETA]
        if not beta or beta[0]["build"] != build:
            fail(f"只转正线上测试通道里的那一版，现在是 {beta[0]['build'] if beta else '空的（上次转正以来还没合并过）'}，不是 {build}")
        print(beta[0]["short"], beta[0]["url"])
    elif command == "enclosure" and len(args) == 2:
        matched = [item["url"] for item in items(read(args[0])) if item["build"] == args[1]]
        if len(matched) != 1:
            fail(f"构建号 {args[1]} 的条目应恰有一条，有 {len(matched)} 条")
        print(matched[0])
    elif command == "signature" and len(args) == 2:
        matched = [item["signature"] for item in items(read(args[0])) if item["url"].endswith("/" + args[1])]
        if len(matched) != 1:
            fail(f"下载地址以 {args[1]} 结尾的条目应恰有一条，有 {len(matched)} 条")
        print(matched[0])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
