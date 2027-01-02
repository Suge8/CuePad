#!/usr/bin/env python3
"""更新源（appcast.xml）里的条目：没设通道的一条是正式版，人人收到；sparkle:channel 为 beta 的一条只给开了测试版的 Mac（SparkleUpdater 的 allowedChannels）。
条目由 sparkle.sh appcast 生成；这里只挑、拼、比，不改条目里的字。发布脚本用（_release_mac.sh、release.py）。
用法：appcast.py newest <appcast>               打印里面最新的构建号（sparkle:version），不分通道
      appcast.py official <appcast>             打印正式版那条的构建号
      appcast.py merge <线上 appcast> <新 appcast>  打印新的更新源：新 appcast 里那一条换掉同通道的旧的，另一条原文照留（一个字节不动）；不比正式版新的测试版去掉
      appcast.py signature <appcast> <包文件名>  打印下载地址以这个文件名结尾的那条的 EdDSA 签名"""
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
        found.append({"raw": raw, "channel": field("channel"), "build": int(field("version")),
                      "url": enclosure.get("url"), "signature": enclosure.get(f"{{{SPARKLE}}}edSignature")})
    return found


def by_channel(text):
    """通道 → 条目，正式版是 None：正式版恰有一条，测试版至多一条"""
    found = items(text)
    channels = {item["channel"]: item for item in found}
    if None not in channels or len(channels) != len(found) or not channels.keys() <= {None, BETA}:
        fail(f"更新源应是一条正式版加至多一条测试版，现在是 {[(item['channel'], item['build']) for item in found]}")
    return channels


def merge(live, new):
    added = items(new)
    channels = by_channel(live) | {item["channel"]: item for item in added}
    if len(added) != 1:
        fail(f"新的应只有一条，有 {len(added)} 条")
    official, beta = channels[None], channels.get(BETA)
    shown = ([beta] if beta and beta["build"] > official["build"] else []) + [official]
    return new.replace(added[0]["raw"], "".join(item["raw"] for item in shown))


def newest(text):
    return max(item["build"] for item in by_channel(text).values())


def read(path):
    with open(path, encoding="utf-8") as file:
        return file.read()


def main():
    command, *args = sys.argv[1:] or [""]
    if command == "newest" and len(args) == 1:
        print(newest(read(args[0])))
    elif command == "official" and len(args) == 1:
        print(by_channel(read(args[0]))[None]["build"])
    elif command == "merge" and len(args) == 2:
        sys.stdout.write(merge(*map(read, args)))
    elif command == "signature" and len(args) == 2:
        matched = [item["signature"] for item in items(read(args[0])) if item["url"].endswith("/" + args[1])]
        if len(matched) != 1:
            fail(f"下载地址以 {args[1]} 结尾的条目应恰有一条，有 {len(matched)} 条")
        print(matched[0])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
