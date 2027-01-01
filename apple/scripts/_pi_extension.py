"""Pi 桥扩展在 Python 里的唯一一份：版本声明的读法，与冒充扩展的脚本（假扩展）发的消息。路径相对 apple/。
入口里 `const EXTENSION_VERSION = <数>;` 的精确排版是跨语言接口（CueBridge/README.md「协议」：在跑的扩展、Swift 也按它读）。
消息照扩展的 session.ts 写，CuePad 怎么读看 PiWire.swift：那边加了必读的字段，这里跟着加。"""
import json, os, re, sys, time, uuid
from datetime import datetime, timezone

EXTENSION = "CuePadKit/Sources/CueBridge/Extension/cuepad-bridge"
ENTRY = f"{EXTENSION}/index.ts"
_DECLARATION = re.compile(r"const EXTENSION_VERSION = (\d+);")


def extension_version(source):
    found = _DECLARATION.search(source)
    if not found: sys.exit(f"{ENTRY}：没有 const EXTENSION_VERSION = <数>;")
    return int(found[1])


def version_in(apple):
    """apple/ 目录 apple 那份检出的扩展版本：假扩展报它，CuePad 才当作读得懂的随包扩展。"""
    return extension_version(open(f"{apple}/{ENTRY}", encoding="utf-8").read())


def hello(version, session, cwd, state, **info):
    """socket 文件名得是 `<会话编号>.<本进程 pid>.sock`（CuePad 核对）。info 是可选的会话信息（name、firstMessage…，格式见 PiWire.Info）。"""
    return {"t": "hello", "extensionVersion": version, "sessionId": session.id, "sessionFile": session.path, "pid": os.getpid(),
            "cwd": cwd, "state": state, **info}


class SessionFile:
    """冒充的会话在磁盘上的那份。你说的一句带着投送编号落进来，才算送到（CueBridge/README.md「协议」）；没有这份的会话一结束就从库里清掉。
    放在 agent_dir（`PI_CODING_AGENT_DIR`）的 sessions 下，名字照 Pi 以会话编号收尾。"""

    def __init__(self, agent_dir, cwd):
        self.id, self.last, self.landed = str(uuid.uuid4()), None, set()
        directory = f"{agent_dir}/sessions/--{cwd.strip('/').replace('/', '-')}--"
        os.makedirs(directory, exist_ok=True)
        self.path = f"{directory}/{datetime.now(timezone.utc):%Y-%m-%dT%H-%M-%S-%fZ}_{self.id}.jsonl"
        self._add({"type": "session", "version": 3, "id": self.id, "cwd": cwd})

    def said(self, text, delivery):
        if delivery in self.landed: return  # 同一个编号再交一次不重写
        self.landed.add(delivery)
        entry = {"type": "message", "id": uuid.uuid4().hex[:8], "parentId": self.last,
                 "message": {"role": "user", "content": [{"type": "text", "text": text}], "timestamp": int(time.time() * 1000), "cuepadDelivery": delivery}}
        self._add(entry)
        self.last = entry["id"]

    def _add(self, entry):
        with open(self.path, "a", encoding="utf-8") as f:
            f.write(json.dumps({**entry, "timestamp": f"{datetime.now(timezone.utc):%Y-%m-%dT%H:%M:%S.%f}"[:-3] + "Z"}, ensure_ascii=False) + "\n")


def state(value): return {"t": "state", "state": value}
def bye(reason): return {"t": "bye", "reason": reason}
def ack(request_id): return {"t": "ack", "id": request_id, "ok": True}
def line(message): return (json.dumps(message) + "\n").encode()
