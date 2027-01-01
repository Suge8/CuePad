#!/usr/bin/env python3
"""经 App Store Connect API 开通标识、能力、证书与描述文件（Xcode 自动签名的 API 密钥管不了 App Group 与 iCloud 容器，
所以 iOS 走手动签名：证书与描述文件都由这里创建）。幂等，可重复运行。

用法：provision.py <ids|identity|profiles|device|devid-csr|devid-import|unlock|all> ...
  ids                           创建 App ID（主 App、分享扩展、小组件、通知服务扩展）并开启能力（App Groups、iCloud、推送；推送只有 iOS 用）
  identity <distribution|development>  本机没有该证书的私钥时创建证书，放进专用钥匙串
  profiles                      创建并安装描述文件：iOS（App Store；有已登记设备时再建 Development）与 macOS（Developer ID 复用有效的；
                                有已登记的 Mac 时再建 Development，CloudKit 开发环境只能用它）
  developer-id                  发 Mac 版用的 Developer ID 描述文件：本机装着的还有效就用它，不联网（xc.sh package 在合并前的门里用，断网不该算改动的错）；
                                没有才向服务端要，服务端也没有才建。profiles 对它也这样，不删了重装：别的检出可能正用它编、导出
  device <UDID> <名称> [MAC_OS] 登记一台真机（Mac 用 Provisioning UDID，不是 Hardware UUID）
  devid-csr                     为 Developer ID Application 证书生成私钥与 CSR（证书只有账号持有人能创建，见 apple/App/Config/AGENTS.md）
  devid-import <.cer 路径>      把网页上下载的 Developer ID 证书连同私钥导入专用钥匙串
  unlock                        解锁专用钥匙串并加入搜索列表，打印它的路径（发布脚本用）
  profiles-dir                  打印描述文件目录（建好）：签名锁锁的就是它（_lock.sh 规则 3）
  export-options <ios|mac> <文件>  写 xcodebuild -exportArchive 的导出选项（手动签名，描述文件名同 profiles 建的）
  resign <CuePad.app>           本机构建换成团队签名：包标识换回前缀（去掉 .dev）、嵌入 macOS Development 描述文件，
                                带 iCloud 的完整权限、iCloud 连开发环境，用专用钥匙串里的证书签主程序；内嵌的框架与命令行工具仍是 ad-hoc
  all                           ids → identity distribution → profiles
凭据见 asc.py；私钥只存在专用钥匙串（~/.appstoreconnect/cuepad-signing.keychain-db），不落盘明文。
"""
import base64, json, os, plistlib, secrets, subprocess, sys, tempfile
from datetime import datetime

sys.dont_write_bytecode = True

import asc

HOME = os.path.expanduser("~/.appstoreconnect")
KEYCHAIN = os.path.join(HOME, "cuepad-signing.keychain-db")
KEYCHAIN_PASS = os.path.join(HOME, "keychain.pass")
PROFILES_DIR = os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")

from app_env import BUNDLE_ID as APP_ID  # noqa: E402
# (标识, 名称, 平台, 描述文件名前缀, 能力)
BUNDLES = [
    (APP_ID, "CuePad", "UNIVERSAL", "CuePad", ["APP_GROUPS", "PUSH_NOTIFICATIONS", "ICLOUD"]),
    (APP_ID + ".share", "CuePad Share", "IOS", "CuePad Share", ["APP_GROUPS"]),
    (APP_ID + ".widget", "CuePad Widget", "IOS", "CuePad Widget", ["APP_GROUPS"]),
    # 通知服务扩展：取回 Pi 会话状态记录改写锁屏文案，要 iCloud（容器在网页上挂到这个 App ID）；读 App 的"音效"开关，要 App Group
    (APP_ID + ".notify", "CuePad Notify", "IOS", "CuePad Notify", ["ICLOUD", "APP_GROUPS"]),
]
CERTIFICATES = {  # 种类 → (证书类型, 钥匙串里的身份名前缀, 描述文件类型)
    "distribution": ("DISTRIBUTION", "Apple Distribution", "IOS_APP_STORE"),
    "development": ("DEVELOPMENT", "Apple Development", "IOS_APP_DEVELOPMENT"),
}
PROFILE_SUFFIX = {"distribution": "iOS AppStore", "development": "iOS Development"}
MAC_PROFILE = "CuePad macOS DeveloperID"
MAC_DEV_PROFILE = "CuePad macOS Development"


def api(method, path, body=None):
    status, text = asc.request(method, path, json.dumps(body) if body else None)
    data = json.loads(text) if text.strip() else {}
    if status >= 300:
        detail = data.get("errors", [{}])[0].get("detail", text[:200])
        raise SystemExit(f"{method} {path} 失败（HTTP {status}）：{detail}")
    return data


def run(*args, **kwargs):
    """失败只报命令名与它自己的报错：参数里有钥匙串的口令，而合并检查的日志会贴进公开的 issue"""
    done = subprocess.run(args, capture_output=True, text=True, **kwargs)
    if done.returncode:
        raise SystemExit(f"{' '.join(args[:2])} 失败（{done.returncode}）：{done.stderr.strip()}")
    return done.stdout


# ---- 钥匙串 ----

def keychain_password():
    if not os.path.exists(KEYCHAIN_PASS):
        os.makedirs(HOME, exist_ok=True)
        with open(os.open(KEYCHAIN_PASS, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            f.write(secrets.token_hex(24))
    return open(KEYCHAIN_PASS).read().strip()


def unlock_keychain():
    password = keychain_password()
    if not os.path.exists(KEYCHAIN):
        run("security", "create-keychain", "-p", password, KEYCHAIN)
        run("security", "set-keychain-settings", KEYCHAIN)  # 不自动上锁
    run("security", "unlock-keychain", "-p", password, KEYCHAIN)
    current = [line.strip().strip('"') for line in run("security", "list-keychains", "-d", "user").splitlines()]
    if KEYCHAIN not in current:
        run("security", "list-keychains", "-d", "user", "-s", KEYCHAIN, *current)
    return password


def local_identity(prefix):
    unlock_keychain()
    out = run("security", "find-identity", "-v", "-p", "codesigning", KEYCHAIN)
    for line in out.splitlines():
        if f'"{prefix}:' in line:
            return line.split('"')[1]
    return None


def import_identity(cert_der, key_pem):
    password = unlock_keychain()
    with tempfile.TemporaryDirectory() as tmp:
        key_path, cert_path = os.path.join(tmp, "k.pem"), os.path.join(tmp, "c.cer")
        with open(os.open(key_path, os.O_WRONLY | os.O_CREAT, 0o600), "wb") as f:
            f.write(key_pem)
        open(cert_path, "wb").write(cert_der)
        run("security", "import", key_path, "-k", KEYCHAIN, "-T", "/usr/bin/codesign", "-T", "/usr/bin/security")
        run("security", "import", cert_path, "-k", KEYCHAIN)
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, KEYCHAIN)


# ---- 命令 ----

def install_profile(profile, extension):
    """安装描述文件，并清掉本机上同名的旧文件（服务端的旧版本创建新版本前已删除）。"""
    for name in os.listdir(PROFILES_DIR):
        path = os.path.join(PROFILES_DIR, name)
        if name.endswith((".mobileprovision", ".provisionprofile")):
            decoded = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True).stdout
            if decoded and plistlib.loads(decoded).get("Name") == profile["name"]:
                os.remove(path)
    with open(os.path.join(PROFILES_DIR, profile["uuid"] + extension), "wb") as f:
        f.write(base64.b64decode(profile["profileContent"]))
    print(f"已安装描述文件「{profile['name']}」")


def ensure_ids():
    existing = {x["attributes"]["identifier"]: x["id"] for x in api("GET", "/v1/bundleIds?limit=200")["data"]}
    ids = {}
    for identifier, name, platform, _, capabilities in BUNDLES:
        if identifier not in existing:
            body = {"data": {"type": "bundleIds", "attributes": {"identifier": identifier, "name": name, "platform": platform}}}
            existing[identifier] = api("POST", "/v1/bundleIds", body)["data"]["id"]
            print(f"已创建 App ID {identifier}")
        ids[identifier] = existing[identifier]
        enabled = {x["attributes"]["capabilityType"] for x in api("GET", f"/v1/bundleIds/{ids[identifier]}/bundleIdCapabilities")["data"]}
        for capability in capabilities:
            if capability in enabled:
                continue
            attributes = {"capabilityType": capability}
            if capability == "ICLOUD":
                attributes["settings"] = [{"key": "ICLOUD_VERSION", "options": [{"key": "XCODE_6", "enabled": True}]}]
            body = {"data": {"type": "bundleIdCapabilities", "attributes": attributes,
                             "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": ids[identifier]}}}}}
            api("POST", "/v1/bundleIdCapabilities", body)
            print(f"已开启 {identifier} 的 {capability}")
    print("App ID 与能力就绪：" + "、".join(ids))
    return ids


def ensure_identity(kind):
    cert_type, prefix, _ = CERTIFICATES[kind]
    if local_identity(prefix):
        print(f"本机已有 {prefix} 证书")
        return
    with tempfile.TemporaryDirectory() as tmp:
        key, csr = os.path.join(tmp, "k.pem"), os.path.join(tmp, "r.csr")
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", csr, "-subj", f"/CN=CuePad {kind}/O=CuePad")
        body = {"data": {"type": "certificates", "attributes": {"certificateType": cert_type, "csrContent": open(csr).read()}}}
        data = api("POST", "/v1/certificates", body)["data"]
        import_identity(base64.b64decode(data["attributes"]["certificateContent"]), open(key, "rb").read())
    print(f"已创建并导入 {data['attributes']['name']}")


def local_certs(prefix):
    """专用钥匙串里这一类证书的内容（DER）"""
    pem = run("security", "find-certificate", "-a", "-c", prefix, "-p", KEYCHAIN)
    return {ssl_der(block) for block in pem.split("-----END CERTIFICATE-----") if "BEGIN" in block}


def local_cert_ids(prefix, cert_type):
    """API 里属于本机私钥的证书 id：按证书内容与钥匙串里的证书比对。"""
    local = local_certs(prefix)
    remote = api("GET", f"/v1/certificates?filter[certificateType]={cert_type}&limit=200")["data"]
    return [x["id"] for x in remote if base64.b64decode(x["attributes"]["certificateContent"]) in local]


def ssl_der(block):
    b64 = block.split("-----BEGIN CERTIFICATE-----")[1]
    return base64.b64decode("".join(b64.split()))


def ensure_profiles():
    ids = ensure_ids()
    os.makedirs(PROFILES_DIR, exist_ok=True)
    devices = [x["id"] for x in api("GET", "/v1/devices?filter[platform]=IOS&filter[status]=ENABLED&limit=200")["data"]]
    for kind, (cert_type, prefix, profile_type) in CERTIFICATES.items():
        if kind == "development" and not devices:
            print("没有已登记的 iOS 设备：跳过 Development 描述文件（provision.py device <UDID> <名称> 登记后再运行）")
            continue
        certs = local_cert_ids(prefix, cert_type)
        if not certs:
            print(f"本机没有 {prefix} 证书的私钥：先运行 provision.py identity {kind}")
            continue
        for identifier, _, _, base, _ in BUNDLES:
            name = f"{base} {PROFILE_SUFFIX[kind]}"
            for old in api("GET", f"/v1/profiles?filter[name]={name.replace(' ', '%20')}&limit=50")["data"]:
                api("DELETE", f"/v1/profiles/{old['id']}")
            relationships = {"bundleId": {"data": {"type": "bundleIds", "id": ids[identifier]}},
                             "certificates": {"data": [{"type": "certificates", "id": c} for c in certs]}}
            if kind == "development":
                relationships["devices"] = {"data": [{"type": "devices", "id": d} for d in devices]}
            body = {"data": {"type": "profiles", "attributes": {"name": name, "profileType": profile_type}, "relationships": relationships}}
            profile = api("POST", "/v1/profiles", body)["data"]["attributes"]
            install_profile(profile, ".mobileprovision")
    ensure_mac_profile(ids)


DEVID_KEY = os.path.join(HOME, "developer-id.key")
DEVID_CSR = os.path.join(HOME, "developer-id.csr")


def devid_csr():
    if not os.path.exists(DEVID_KEY):
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", DEVID_KEY, "-out", DEVID_CSR,
            "-subj", "/CN=CuePad Developer ID/O=CuePad")
        os.chmod(DEVID_KEY, 0o600)
    print(DEVID_CSR)


def devid_import(cer_path):
    if not os.path.exists(DEVID_KEY):
        raise SystemExit("没有待配对的私钥：先运行 provision.py devid-csr，并用它生成的 CSR 在网页上创建证书")
    raw = open(cer_path, "rb").read()
    der = raw if not raw.startswith(b"-----") else ssl_der(raw.decode())
    import_identity(der, open(DEVID_KEY, "rb").read())
    os.remove(DEVID_KEY)
    os.remove(DEVID_CSR)
    print("已导入：" + (local_identity("Developer ID Application") or "（没有识别到 Developer ID Application 身份，检查证书类型）"))


def ensure_mac_profile(ids):
    if local_cert_ids("Developer ID Application", "DEVELOPER_ID_APPLICATION,DEVELOPER_ID_APPLICATION_G2"):
        developer_id_profile(ids)
    else:
        print("本机没有 Developer ID Application 证书：跳过 macOS 描述文件（见 apple/App/Config/AGENTS.md）")
    macs = [x["id"] for x in api("GET", "/v1/devices?filter[platform]=MAC_OS&filter[status]=ENABLED&limit=200")["data"]]
    certs = local_cert_ids("Apple Development", "DEVELOPMENT")
    if macs and certs:
        create_mac_profile(ids, MAC_DEV_PROFILE, "MAC_APP_DEVELOPMENT", certs, macs)
    else:
        print("没有已登记的 Mac 或 Apple Development 证书：跳过 macOS Development 描述文件")


def developer_id_profile(ids=None):
    """装着的还有效：没过期，里面有本机私钥对得上的证书（换过证书的就对不上）。"""
    _, installed = installed_profile(MAC_PROFILE) or (None, None)
    if installed and installed["ExpirationDate"] > datetime.now() and {*installed["DeveloperCertificates"]} & local_certs("Developer ID Application"):
        return
    found = api("GET", f"/v1/profiles?filter[name]={MAC_PROFILE.replace(' ', '%20')}&filter[profileState]=ACTIVE&limit=1")["data"]
    if found:
        return install_profile(found[0]["attributes"], ".provisionprofile")
    certs = local_cert_ids("Developer ID Application", "DEVELOPER_ID_APPLICATION,DEVELOPER_ID_APPLICATION_G2")
    if not certs:
        raise SystemExit("专用钥匙串里没有 Developer ID Application 证书（见 apple/App/Config/AGENTS.md）")
    create_mac_profile(ids or ensure_ids(), MAC_PROFILE, "MAC_APP_DIRECT", certs)


def create_mac_profile(ids, name, profile_type, certs, devices=()):
    for old in api("GET", f"/v1/profiles?filter[name]={name.replace(' ', '%20')}&limit=50")["data"]:
        api("DELETE", f"/v1/profiles/{old['id']}")
    relationships = {"bundleId": {"data": {"type": "bundleIds", "id": ids[APP_ID]}},
                     "certificates": {"data": [{"type": "certificates", "id": c} for c in certs]}}
    if devices:
        relationships["devices"] = {"data": [{"type": "devices", "id": d} for d in devices]}
    body = {"data": {"type": "profiles", "attributes": {"name": name, "profileType": profile_type}, "relationships": relationships}}
    install_profile(api("POST", "/v1/profiles", body)["data"]["attributes"], ".provisionprofile")


def team_id():
    return asc.load_env()["CUEPAD_TEAM_ID"]


def export_options(platform, path):
    if platform == "ios":
        method, certificate = "app-store-connect", "Apple Distribution"
        profiles = {identifier: f"{base} {PROFILE_SUFFIX['distribution']}" for identifier, _, _, base, _ in BUNDLES}
    else:
        method, certificate, profiles = "developer-id", "Developer ID Application", {APP_ID: MAC_PROFILE}
    options = {"method": method, "teamID": team_id(), "signingStyle": "manual", "signingCertificate": certificate, "provisioningProfiles": profiles}
    if platform == "ios":
        options["destination"] = "export"
    with open(path, "wb") as f:
        plistlib.dump(options, f)


def installed_profile(name):
    """本机装着的同名 macOS 描述文件：(路径, 解出的内容)；没装为 None。"""
    for entry in os.listdir(PROFILES_DIR):
        path = os.path.join(PROFILES_DIR, entry)
        if entry.endswith(".provisionprofile"):
            decoded = plistlib.loads(run_bytes("security", "cms", "-D", "-i", path))
            if decoded.get("Name") == name:
                return path, decoded
    return None


def run_bytes(*args):
    return subprocess.run(args, check=True, capture_output=True).stdout


def resign(app):
    path, profile = installed_profile(MAC_DEV_PROFILE) or sys.exit(f"没有「{MAC_DEV_PROFILE}」描述文件：先 provision.py profiles")
    identity = local_identity("Apple Development") or sys.exit("专用钥匙串里没有 Apple Development 证书（见 apple/App/Config/AGENTS.md）")
    team = profile["TeamIdentifier"][0]
    # 权限以工程的完整权限文件为准（同发布），只补上描述文件里的身份与这次要连的 iCloud 环境
    template = open(os.path.join(os.path.dirname(os.path.dirname(__file__)), "App/Config/CuePad-macOS.entitlements"), "rb").read()
    entitlements = plistlib.loads(template.replace(b"$(CUEPAD_APP_ID)", APP_ID.encode()))
    entitlements |= {"com.apple.application-identifier": f"{team}.{APP_ID}", "com.apple.developer.team-identifier": team,
                     "com.apple.developer.icloud-container-environment": "Development"}
    with tempfile.NamedTemporaryFile(suffix=".entitlements") as f:
        plistlib.dump(entitlements, f)
        f.flush()
        subprocess.run(["cp", path, os.path.join(app, "Contents/embedded.provisionprofile")], check=True)
        # 本机构建的包标识带 .dev（Signing.xcconfig）；描述文件与 iCloud 容器绑在前缀上，对不上系统不让它起
        subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", APP_ID, os.path.join(app, "Contents/Info.plist")], check=True)
        # 证书只认专用钥匙串里那份（描述文件按它建）；登录钥匙串里可能有同名的另一张
        subprocess.run(["codesign", "--force", "--keychain", KEYCHAIN, "--sign", identity, "--entitlements", f.name, app], check=True)


def register_device(udid, name, platform="IOS"):
    for device in api("GET", f"/v1/devices?filter[udid]={udid}")["data"]:
        if device["attributes"]["status"] != "ENABLED":
            body = {"data": {"type": "devices", "id": device["id"], "attributes": {"status": "ENABLED"}}}
            api("PATCH", f"/v1/devices/{device['id']}", body)
            print(f"已重新启用设备 {device['attributes']['name']}")
        else:
            print(f"设备 {device['attributes']['name']} 已登记")
        return
    body = {"data": {"type": "devices", "attributes": {"name": name, "udid": udid, "platform": platform}}}
    api("POST", "/v1/devices", body)
    print(f"已登记设备 {name}")


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "ids":
        ensure_ids()
    elif command == "identity":
        ensure_identity(sys.argv[2])
    elif command == "profiles":
        ensure_profiles()
    elif command == "developer-id":
        os.makedirs(PROFILES_DIR, exist_ok=True)
        developer_id_profile()
    elif command == "device":
        register_device(*sys.argv[2:5])
    elif command == "devid-csr":
        devid_csr()
    elif command == "devid-import":
        devid_import(sys.argv[2])
    elif command == "unlock":
        unlock_keychain()
        print(KEYCHAIN)
    elif command == "profiles-dir":
        os.makedirs(PROFILES_DIR, exist_ok=True)
        print(PROFILES_DIR)
    elif command == "export-options":
        export_options(*sys.argv[2:4])
    elif command == "resign":
        resign(sys.argv[2])
    elif command == "all":
        ensure_ids(); ensure_identity("distribution"); ensure_profiles()
    else:
        sys.exit(__doc__)
