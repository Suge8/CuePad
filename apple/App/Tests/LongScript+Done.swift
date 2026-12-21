#if os(macOS)
import Foundation

extension LongScript {
    /// 照 Cue 写进正文、追问里常要的交：每个域名各一份 openssl 原文、证书链、CDN 接口原文、采购来路、四项。
    static var sslReport: String {
        func probe(_ host: String) -> String {
            """
            $ echo | openssl s_client -connect \(host):443 -servername \(host) 2>/dev/null | openssl x509 -noout -subject -issuer -serial -dates
            subject=CN=*.demo-site.com
            issuer=C=GB, O=Sectigo Limited, CN=Sectigo RSA Domain Validation Secure Server CA
            serial=7A3F09C1E25B44D08E6A1F2C93B7D405
            notBefore=\(listed(86 - 365)) 00:00:00 \(day(86 - 365, "yyyy")) GMT
            notAfter=\(listed(86)) 23:59:59 \(day(86, "yyyy")) GMT
            """
        }
        return """
            查清楚了，只查没改。

            ## 结果

            | 域名 | 签发方 | 到期（北京时间） | 还剩 | 续期 |
            | --- | --- | --- | --- | --- |
            | demo-site.com、www、blog、status | Sectigo Limited（中间证书 Sectigo RSA Domain Validation Secure Server CA），四个域名是同一张通配符证书 | \(day(87)) 07:59 | 86 天 | CDN 到期前 30 天自动续 |
            | staging.demo-site.com | Let's Encrypt（中间证书 R11） | \(day(43)) 07:59 | 43 天 | CDN 到期前 30 天自动续 |

            - 采购来路：正式域名那张是 CDN「高级证书」套餐由平台代向 Sectigo 申请的，费用在 CDN 的月账单里（账单项 Advanced Certificate Manager，每月 $10），没有单独向 Sectigo 或经销商买过证书；对账看 CDN 账单即可。staging 那张是平台免费签的 Let's Encrypt，不花钱。
            - 官网 \(day(9, "M/d")) 的活动页上线时两张证书都在有效期内。

            ## 证据

            每个域名各连一次线上站点：

            ```
            \(["demo-site.com", "www.demo-site.com", "blog.demo-site.com", "status.demo-site.com"].map(probe).joined(separator: "\n"))
            $ echo | openssl s_client -connect staging.demo-site.com:443 -servername staging.demo-site.com 2>/dev/null | openssl x509 -noout -subject -issuer -serial -dates
            subject=CN=staging.demo-site.com
            issuer=C=US, O=Let's Encrypt, CN=R11
            serial=04E1B7C2D93A58F06B11C4A2E7D9F3B8C0A5
            notBefore=\(listed(43 - 90)) 00:12:40 \(day(43 - 90, "yyyy")) GMT
            notAfter=\(listed(43)) 23:12:39 \(day(43, "yyyy")) GMT
            $ echo | openssl s_client -showcerts -connect www.demo-site.com:443 -servername www.demo-site.com 2>/dev/null | grep -E '^ *[0-9] s:|^ *i:'
             0 s:CN = *.demo-site.com
               i:C = GB, O = Sectigo Limited, CN = Sectigo RSA Domain Validation Secure Server CA
             1 s:C = GB, O = Sectigo Limited, CN = Sectigo RSA Domain Validation Secure Server CA
               i:C = US, ST = New Jersey, L = Jersey City, O = The USERTRUST Network, CN = USERTrust RSA Certification Authority
            $ curl -s -H "Authorization: Bearer $CDN_TOKEN" "https://api.cdn.example/v4/zones/$ZONE/ssl/certificate_packs" | jq '.result[] | {hosts, type, certificate_authority, status, expires_on, auto_renew, last_renewed}'
            {"hosts":["demo-site.com","*.demo-site.com"],"type":"advanced","certificate_authority":"sectigo","status":"active","expires_on":"\(day(86))","auto_renew":true,"last_renewed":"\(day(86 - 365))"}
            {"hosts":["staging.demo-site.com"],"type":"universal","certificate_authority":"lets_encrypt","status":"active","expires_on":"\(day(43))","auto_renew":true,"last_renewed":"\(day(43 - 90))"}
            ```

            CDN 控制台「SSL/TLS → 边缘证书」那页的截图发到手机了，能看到两张证书、自动续期开着、续期记录没有失败。

            ## 没做完或没验到的

            - 续期本身没法现在验：要等到期前 30 天平台才会去续。

            ## 卡在哪

            没有。
            """
    }

    static func loginDone(redis: Bool, bumped: Bool) -> String {
        """
        忘记密码做完了，前后端都好了\(bumped ? "，按你说的版本号升到了 2.3.1、CHANGELOG 记了一笔" : "")，没有提交、没有推送。

        ## 对照要求

        | 要求 | 结果 |
        | --- | --- |
        | 登录页有入口，填邮箱发重置邮件 | 登录页「忘记密码？」→ /forgot → 发信，/reset?token=… 设新密码 |
        | 链接 30 分钟有效、只能用一次 | 过期或用过的链接打开 /reset 显示「链接已失效」，带「重新发送重置邮件」入口 |
        | 沿用注册验证邮件的模板 | 新的 reset.mjml 用 mj-include 引进 verify.mjml 那套页眉、按钮与页脚，只写自己的文案；MailHog 里两封并排对比图已发到手机 |
        | 同一邮箱一分钟最多一次 | 后端 60 秒限一次；前端提交后按钮 60 秒倒计时，被限流时也照样显示同一句提示，不显示「请稍后再试」 |
        | 不泄露邮箱是否存在 | 注册过、没注册、被限流三种情况都显示「如果这个邮箱注册过，你会收到一封邮件」，状态码都是 202，响应时间补齐到 300 ms |

        ## 五种情况手动走了一遍（本地 + MailHog）

        1. 注册过的邮箱：收到邮件，点链接设新密码后能用新密码登录、旧密码失效。
        2. 没注册的邮箱：同一句提示，MailHog 里没有邮件。
        3. 过期链接：\(redis ? "把那个 key 的 TTL 改成 1 秒等它过期" : "把 expires_at 改到 31 分钟前")，打开显示「链接已失效」。
        4. 用过的链接：设完新密码再点一次，显示「链接已失效」。
        5. 一分钟内连点：按钮在倒计时，强行用 curl 再请求一次，后端返回 202 和同一句提示、不发第二封。

        ```
        $ curl -s -w ' %{http_code} %{time_total}s\\n' -X POST localhost:3000/api/password/reset-request -H 'content-type: application/json' -d '{"email":"lin@demo.dev"}'
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202 0.302s
        $ curl -s localhost:8025/api/v2/messages | jq '.total, .items[0].Content.Headers.Subject[0]'
        1
        "重置你的密码"
        $ curl -s -w ' %{http_code} %{time_total}s\\n' -X POST localhost:3000/api/password/reset-request -H 'content-type: application/json' -d '{"email":"nobody@demo.dev"}'
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202 0.301s
        $ curl -s localhost:8025/api/v2/messages | jq .total
        1
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset -H 'content-type: application/json' -d '{"token":"<邮件里的令牌>","password":"N3w-pass-2026"}'
        {"ok":true} 200
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/login -H 'content-type: application/json' -d '{"email":"lin@demo.dev","password":"N3w-pass-2026"}'
        {"ok":true,"user":"lin@demo.dev"} 200
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/login -H 'content-type: application/json' -d '{"email":"lin@demo.dev","password":"<旧密码>"}'
        {"error":"邮箱或密码不对"} 401
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset -H 'content-type: application/json' -d '{"token":"<同一个令牌>","password":"An0ther-pass"}'
        {"error":"链接已失效"} 410
        $ \(redis ? "redis-cli EXPIRE pwreset:<新令牌的哈希> 1 && sleep 2" : "psql demo -c \"UPDATE password_resets SET expires_at = now() - interval '31 minutes' WHERE token_hash = '<新令牌的哈希>'\"")
        \(redis ? "(integer) 1" : "UPDATE 1")
        $ curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset -H 'content-type: application/json' -d '{"token":"<新令牌>","password":"An0ther-pass"}'
        {"error":"链接已失效"} 410
        $ for i in 1 2; do curl -s -w ' %{http_code}\\n' -X POST localhost:3000/api/password/reset-request -H 'content-type: application/json' -d '{"email":"lin@demo.dev"}'; done
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202
        {"message":"如果这个邮箱注册过，你会收到一封邮件"} 202
        $ curl -s localhost:8025/api/v2/messages | jq '[.items[] | select(.Content.Headers.Subject[0] == "重置你的密码")] | length'
        3
        ```

        最后一条是 3：第一种情况一封、过期那种重新申请一封、连点两次只多一封（第二次被限流，仍是 202 和同一句提示）。
        \(bumped ? bumpSection : "")

        ## 验证

        ```
        $ npm test
         PASS  tests/auth/reset-request.test.ts (6 tests)
         PASS  tests/auth/reset.test.ts (6 tests)
         PASS  tests/auth/login.test.ts (9 tests)
         PASS  tests/pages/ForgotPage.test.tsx (6 tests)
         PASS  tests/pages/ResetPage.test.tsx (8 tests)
         PASS  tests/pages/LoginPage.test.tsx (11 tests)
        Test Suites: 6 passed, 6 total
        Tests:       46 passed, 46 total
        $ npm run lint
        ✔ No problems
        $ npm run typecheck
        ✔ tsc --noEmit: 0 errors
        $ git status --short
        \(bumped ? " M CHANGELOG.md\n M package.json\n" : "") M src/pages/LoginPage.tsx
         M src/server/routes/auth.ts\(redis ? "" : "\n?? migrations/\(day(-1, "yyyyMMdd"))_add_password_resets.sql")
        ?? src/pages/ForgotPage.tsx
        ?? src/pages/ResetPage.tsx
        ?? src/server/auth/reset.ts
        ?? templates/mail/reset.mjml
        ?? tests/auth/reset-request.test.ts
        ?? tests/auth/reset.test.ts
        ?? tests/pages/ForgotPage.test.tsx
        ?? tests/pages/ResetPage.test.tsx
        ```

        截图发到手机了：登录页改前改后与填邮箱页、/reset 设新密码页、链接失效页、MailHog 里重置邮件与注册验证邮件并排。e2e 按你说的这周没跑。
        """
    }

    static let readmeShots = [
        "01-首页.png  1280×800  现在的首页（新导航）", "03-看板.png  1280×800  三栏看板",
        "04-编辑器.png  1280×800  Markdown 编辑与预览", "06-通知.png  1280×800  通知中心",
        "07-手机首页.png  390×844", "08-手机看板.png  390×844", "09-深色.png  1280×800  深色模式",
    ]

    static let readmeDone = """
        README 的截图换好了。

        - 9 张里重截了 7 张（Mac 1280×800、手机 390×844 各按原来的尺寸），放在 docs/images/，文件名沿用原来的，README 里的引用不用改。
        - 02 登录、05 设置两张照你说的没换，等那两件改完再补。
        - 对照表：01 首页、03 看板、04 编辑器、06 通知、07 手机首页、08 手机看板、09 深色模式。
        - assets/readme/ 里没人引用的旧副本没动，删不删等你定。

        ```
        $ ls -la docs/images/
        -rw-r--r--  1 dev  staff  412330 \(listed(0)) 16:02 01-首页.png
        -rw-r--r--  1 dev  staff  301877 \(listed(-47)) 11:20 02-登录.png
        -rw-r--r--  1 dev  staff  455902 \(listed(0)) 16:03 03-看板.png
        -rw-r--r--  1 dev  staff  377451 \(listed(0)) 16:03 04-编辑器.png
        -rw-r--r--  1 dev  staff  336512 \(listed(-47)) 11:21 05-设置.png
        -rw-r--r--  1 dev  staff  289760 \(listed(0)) 16:04 06-通知.png
        -rw-r--r--  1 dev  staff  201377 \(listed(0)) 16:05 07-手机首页.png
        -rw-r--r--  1 dev  staff  219044 \(listed(0)) 16:05 08-手机看板.png
        -rw-r--r--  1 dev  staff  433615 \(listed(0)) 16:06 09-深色.png
        $ npx markdown-link-check README.md
        FILE: README.md
          [✓] docs/images/01-首页.png
          …（9 张都是 ✓）
          11 links checked.
        ```

        新截图的总览图发到手机了。
        """

    static let lighthouseShot = [
        "改前  Performance 63   LCP 5.8 s   TBT 620 ms   CLS 0.21", "改后  Performance 92   LCP 1.9 s   TBT 140 ms   CLS 0.02",
        "hero-2026.avif  640/1280/1920  共 312 KB", "inter-var  400/600  swap + preload", "chat widget  点了才加载",
    ]

    static let lighthouseDone = """
        官网首页的性能分修回来了：移动端 63 → 92。

        改动（都在官网仓库，没有推送）：
        1. Hero 图转 AVIF，640 / 1280 / 1920 三档写 srcset，加了 preload 与 fetchpriority="high"，2.3 MB → 三档合计 312 KB。
        2. 字体改成 preload + font-display: swap，只留 400 与 600 两个字重，用 size-adjust 对齐了回退字体。
        3. 客服挂件改成点了「联系我们」才加载，按钮位置先放同尺寸占位。

        验证：
        ```
        $ npx lighthouse http://localhost:4173 --preset=perf --form-factor=mobile（3 次取中位）
        Performance 92 | FCP 1.1 s | LCP 1.9 s | TBT 140 ms | CLS 0.02 | Speed Index 1.8 s
        $ npm test
        Tests: 31 passed, 31 total
        $ npm run lint
        ✔ No problems
        ```
        改动的文件（都没提交、没推送）：
        - index.html：首图加 preload 与 fetchpriority="high"，客服挂件的脚本从 <head> 里拿掉
        - src/styles/fonts.css：字体改成 preload + font-display: swap，只留 400 与 600，加 size-adjust
        - src/components/Hero.tsx：首图改成 <picture>，640 / 1280 / 1920 三档 srcset
        - src/components/ChatWidget.tsx：点了「联系我们」才加载挂件，先放同尺寸占位
        - public/images/hero-2026-640.avif、hero-2026-1280.avif、hero-2026-1920.avif：新增的三档首图（原来的 PNG 留着没删）
        ```
        $ git status --short
         M index.html
         M src/components/ChatWidget.tsx
         M src/components/Hero.tsx
         M src/styles/fonts.css
        ?? public/images/hero-2026-1280.avif
        ?? public/images/hero-2026-1920.avif
        ?? public/images/hero-2026-640.avif
        $ git diff --stat
         index.html                    |  9 ++++++---
         src/components/ChatWidget.tsx | 41 +++++++++++++++++++++++++++++------------
         src/components/Hero.tsx       | 18 ++++++++++++------
         src/styles/fonts.css          | 22 ++++++++++++----------
         4 files changed, 58 insertions(+), 32 deletions(-)
        ```
        改前改后的 Lighthouse 对比截图发到手机了。
        """
}
#endif
