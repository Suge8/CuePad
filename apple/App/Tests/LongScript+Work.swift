#if os(macOS)
import Foundation

extension LongScript {
    static func backendDone(redis: Bool) -> String {
        """
        后端部分做完了，前端还没动。

        ## 改了什么

        - `POST /api/password/reset-request`：收邮箱，不管存不存在都返回 202 和同一句提示；存在时生成 32 字节随机令牌，\(redis ? "Redis 里只存 SHA-256 哈希（key `pwreset:<哈希>`，值是 user_id，TTL 1800 秒）" : "库里只存 SHA-256 哈希（password_resets 表：user_id、token_hash、expires_at、used_at）")，发重置邮件。邮箱先做 trim 和小写，再查用户。
        - `POST /api/password/reset`：收令牌和新密码，\(redis ? "用 GETDEL 按哈希原子地取出并删掉（取不到就是过期或用过，返回 410），改密码，同一用户其余未用的令牌一并删掉（`pwreset:user:<id>` 集合里记着）" : "按哈希查、校验没过期没用过，改密码、把 used_at 填上，同一用户其余未用的令牌一并作废")，并让该用户已登录的会话全部下线（sessions 表按 user_id 删，refresh token 一起吊销）。
        - 限流：同一邮箱 60 秒内只发一次（第二次返回 429，前端照样显示同一句提示），按邮箱的哈希计数，\(redis ? "用 Redis 的 `SET pwthrottle:<邮箱哈希> 1 NX EX 60`" : "存在 password_reset_throttle 表里")；另外同一 IP 每小时最多 20 次，防止拿一堆邮箱轮着刷。
        - 邮件：新建 templates/mail/reset.mjml，用 mj-include 引进注册验证邮件（templates/mail/verify.mjml）那套页眉、按钮与页脚，只写自己的标题、正文和按钮文案，链接是 https://demo.dev/reset?token=…，30 分钟有效。邮件走现有的 `createTransport()`。
        \(redis ? "- 不用迁移、不用清理：没有新表，令牌和限流都在 Redis 里，到期自动消失。" : "- 迁移：\(day(-1, "yyyyMMdd"))_add_password_resets.sql，建两张表与索引；本地与 CI 的测试库都跑过。回滚脚本也写了（down 里删两张表）。\n- 清理：加了一个每天 12:30 跑的定时任务，删掉过期超过 7 天的令牌记录和限流记录，免得表一直涨。")

        ## 对照你的四条要求

        | 要求 | 怎么做的 | 对应的测试 |
        | --- | --- | --- |
        | 链接 30 分钟有效、只能用一次 | \(redis ? "TTL 1800 秒；GETDEL 取一次就删，再用返回 410" : "expires_at = 签发时间 + 30 分钟；用过填 used_at，再用返回 410") | reset.test.ts 第 2、3 条 |
        | 沿用注册验证邮件的模板 | reset.mjml 引进 verify.mjml 的页眉、按钮与页脚，只写自己的文案 | 手动看了 MailHog 里的样子 |
        | 同一邮箱一分钟最多一次 | \(redis ? "Redis SET NX EX 60" : "password_reset_throttle") 按邮箱哈希计数 | reset-request.test.ts 第 3、4、5 条 |
        | 不泄露用户是否存在 | 两种情况同一状态码、同一句提示、响应时间补齐到 300 ms | reset-request.test.ts 第 1、2 条 |

        响应时间补齐是额外加的：不补的话，存在的邮箱因为要发邮件会慢 200 ms 左右，能被用来猜用户是否存在。

        ## 验证

        ```
        $ npm test -- auth
         PASS  tests/auth/reset-request.test.ts
          ✓ 邮箱存在：202，发一封邮件，库里存的是哈希 (41 ms)
          ✓ 邮箱不存在：202，同一句提示，不发邮件 (12 ms)
          ✓ 60 秒内第二次：429，不发邮件 (18 ms)
          ✓ 61 秒后再请求：202，发第二封 (15 ms)
          ✓ 大小写不同的同一邮箱共用限流 (14 ms)
          ✓ 同一 IP 一小时第 21 次：429 (22 ms)
         PASS  tests/auth/reset.test.ts
          ✓ 令牌正确：改密码成功，旧密码失效 (63 ms)
          ✓ 令牌用过一次后再用：410 (22 ms)
          ✓ 令牌过期（31 分钟）：410 (19 ms)
          ✓ 同一用户签发新令牌后旧令牌作废 (27 ms)
          ✓ 改密码后该用户其余会话下线 (34 ms)
          ✓ 新密码不合规：422，令牌不作废 (16 ms)
         PASS  tests/auth/login.test.ts (9 tests)
        Test Suites: 3 passed, 3 total
        Tests:       21 passed, 21 total
        $ npm run lint
        ✔ No problems
        $ npm run typecheck
        ✔ tsc --noEmit: 0 errors
        ```

        手动用 curl 走了一遍：注册过的邮箱请求后 MailHog 收到邮件，标题「重置你的密码」，样式和注册验证邮件一致；没注册的邮箱返回同一句提示、MailHog 里没有邮件。

        后端好了，要接着做登录页的前端部分（入口、填邮箱的页面、设新密码的页面和提示文案）吗？
        """
    }

    static let standup = """
        这是今天站会的纪要，跟咱们相关的你心里有个数就行，不用为它建任务。

        【\(day(0, "M/d")) 站会纪要】
        1. 发布节奏：演示项目这个月照常每周四发版，下次是 \(day((11 - Calendar.current.component(.weekday, from: .now)) % 7 + 1, "M/d"))；官网的发版跟着市场部的活动走，下一次是 \(day(9, "M/d")) 的活动页上线。
        2. 设计：设计组下周开始统一图标风格，线性图标换成 1.5px 描边，会出一份新的图标库，届时各项目自己替换，不急。
        3. 客服反馈：这两周客服收到最多的三类问题是忘记密码（每周 40 来单，现在只能人工改）、设置改了不生效、首页在手机上打开慢。产品那边说这三件优先级最高。
        4. 运维：数据库下周六凌晨 2 点到 4 点做小版本升级，期间演示项目只读；官网不受影响。各项目这段时间别安排数据迁移。
        5. 安全：公司要求本季度内把所有项目的高危依赖清零，季度末（\(quarterEnd)）安全组会统一扫一遍。
        6. 招聘：前端岗位下周二、周四各有一场面试，需要的人自己报名当面试官。
        7. 杂项：办公室周五下午消防演练，3 点到 3 点半所有人下楼。
        8. 下周站会改到周二上午 10 点，周一大家调休。

        待办（都已经有人认领，咱们不用管）：
        - 市场部：活动页的文案与配图，\(day(5, "M/d")) 前给到官网。
        - 运维：数据库升级的通知邮件，\(day(4, "M/d")) 前发给全体用户。
        - 设计：图标库 v2，\(day(11, "M/d")) 前出。
        - 产品：忘记密码、设置页、首页性能三件的验收标准，今天之内写进各自的需求文档。

        另外，产品经理小林提了一句：忘记密码上线后，客服那边的人工改密码流程就可以停掉了，到时候要通知客服组。

        补充（会后小林单独发的）：
        - 忘记密码的验收她会亲自走一遍：注册过的邮箱、没注册的邮箱、过期链接、用过的链接、一分钟内连点，五种情况都要能复现。
        - 设置页这次改完，客服的"改了不生效"类工单预计能少一半，她会在上线两周后拉数据看。
        - 首页性能这件，市场部很在意，因为 \(day(9, "M/d")) 的活动页会从首页导流，首页慢的话活动页的转化也会受影响。
        - 依赖升级那件，安全组的扫描结果她转给了我，高危的就是 jsonwebtoken、axios、semver 这几个，和之前的判断一致。
        - 下个月计划：演示项目要做"团队空间"，官网要改版导航；这两件月底开评审会，到时候再说。
        """

    static let feedback = """
        【设置页用户反馈汇总，客服组 \(day(-14, "M/d"))–\(day(-1, "M/d"))，共 64 条，按主题归类】

        一、改了不生效（23 条）
        - "我把通知关了，第二天还是收到邮件。"（后查：改完没点最底下的保存）
        - "字号调大以后一刷新又变回去了。"
        - "两步验证开了好几次，每次回来都是关的。"
        - "改头像要点两次保存？第一次点的那个是什么？"
        - "手机上根本找不到保存按钮，滑到底才看到。"
        - "以为改了自动保存，结果没有，白改了二十分钟。"
        - 另有 17 条内容类似，都指向"有的项立刻生效、有的项要点保存"。

        二、找不到某一项（19 条）
        - "免打扰时段在哪？我翻了三遍。"（在第 33 项，夹在编辑器设置中间）
        - "已登录设备在哪里看？想把旧手机踢掉。"
        - "搜'邮件'出来一堆，不知道哪个是关通知的。"
        - "导出数据和导出到邮箱有什么区别？"
        - "主题和强调色为什么不在一起？"
        - "实验功能是什么？点开了会怎样？"
        - 另有 13 条：找 API 令牌、Webhook、屏蔽列表、存储用量的，都说"不知道在哪个位置"。

        三、太长、太乱（12 条）
        - "设置页像一张没排版的表格。"
        - "什么都堆在一起，看着就累。"
        - "希望分个类，比如账号的放一起、通知的放一起。"
        - "能不能把不常用的收起来？"
        - "高级选项和普通选项混在一起，怕误点。"
        - 另有 7 条类似。

        四、误操作（6 条）
        - "不小心点了重置所有设置，没有任何确认，全没了。"
        - "注销账号按钮就在改昵称旁边，差点点到。"
        - "清除缓存以后草稿没了。"（后查：清除缓存会清掉本地未同步的草稿，界面没有说明）
        - 另有 3 条类似。

        五、其他（4 条）
        - "深色模式下有几个开关看不清是开还是关。"
        - "字号最大只到 18，看着还是小。"
        - "希望手机和电脑的设置能分开。"
        - "设置页打开要转两秒圈。"

        客服组的建议：先解决"改了不生效"和"找不到"，这两类占了六成多；误操作虽然少，但每一条都是用户真丢了东西，也要一起处理。
        """

    static let depsReport = """
        升级清单出好了，没有动任何依赖。演示项目 package.json 里直接依赖 38 个，有 21 个落后；按风险分三档，建议先做第一档。

        ## 第一档：有安全公告，建议尽快升（4 个）

        | 包 | 现在 | 建议 | 原因 | 风险 |
        | --- | --- | --- | --- | --- |
        | jsonwebtoken | 8.5.1 | 9.0.2 | 有两条公告（算法混淆、弱密钥），我们签 refresh token 用到它 | 9.x 默认拒绝不带 algorithms 的 verify，代码里有 2 处要补参数 |
        | express | 4.18.2 | 4.21.1 | 路径解析与 open redirect 的公告 | 小版本内升级，没有破坏性改动 |
        | axios | 1.6.0 | 1.7.7 | SSRF 相关公告，服务端调第三方时用到 | 小版本，没有破坏性改动 |
        | semver | 5.7.1 | 7.6.3 | ReDoS 公告，是 3 个包间接带进来的 | 只要升直接依赖它的那 3 个包就行 |

        ## 第二档：落后一个大版本、有维护价值（9 个）

        - React 18.2 → 19.0：新编译器与 Actions，项目里有 6 处用到了 `forwardRef`、2 处 `defaultProps` 写在函数组件上，19 里要改写；预计半天到一天。
        - Vite 5.4 → 6.0：配置里的 `resolve.conditions` 默认值变了，我们的别名配置要跟着改一行；开发服务器更快一点。
        - TypeScript 5.4 → 5.6：更严格的空值检查会报出 14 处新错误，都是真问题（可能为 undefined 的地方没判断）。
        - ESLint 8 → 9：要从 .eslintrc 迁到 flat config，规则本身不变；8 已经停止维护。
        - Vitest 1.6 → 2.1、Prisma 5.10 → 5.20、date-fns 2 → 4、zod 3.22 → 3.23、mjml 4.14 → 4.15：都是常规升级，改动都在一两处以内。

        ## 第三档：可以不急（8 个）

        - Tailwind 3 → 4：配置方式整体改了（CSS 里写配置），收益是构建更快，但改动面大，牵涉 120 多个组件里的类名写法，建议单独排期，不和别的升级混在一起做。
        - 其余 7 个是补丁版本（lodash、clsx、nanoid 等），一起升就行，几乎没有风险。

        ## 现在的状况

        ```
        $ npm outdated --long | wc -l
              22
        $ npm audit --omit=dev
        4 vulnerabilities (1 moderate, 3 high)
          jsonwebtoken  <9.0.0   high      Improper restriction of security token assignment
          express       <4.19.2  moderate  Open Redirect in malformed URLs
          axios         <1.7.4   high      Server-Side Request Forgery
          semver        <5.7.2   high      Regular Expression Denial of Service
        $ node -v
        v20.11.1
        ```

        Node 20 到 2026-04 已经结束维护，第二档升完后建议顺带把 CI 与部署的 Node 升到 22（.nvmrc 和 deploy/Dockerfile 各改一行）。

        ## 建议的顺序

        1. 第一档 4 个一起升，跑单元测试和 lint，单独一个提交，半天以内。
        2. 第二档按 TypeScript → ESLint → Vite/Vitest → React 的顺序，每个一个提交，React 放最后，因为它最可能牵出界面上的问题。
        3. Tailwind 4 单独立项。

        都只是建议，等你看过再定先做哪一档。
        """

    static let depsTier1 = """
        第一档的 4 个依赖升完了，单独一个提交（本地，没有推送）。

        ## 升了什么

        | 包 | 从 | 到 | 改了哪些代码 |
        | --- | --- | --- | --- |
        | jsonwebtoken | 8.5.1 | 9.0.2 | src/auth/tokens.ts 里 2 处 `jwt.verify` 补上 `algorithms: ["HS256"]`；签发时的密钥长度本来就是 64 字节，满足 9.x 的检查 |
        | express | 4.18.2 | 4.21.1 | 没改代码 |
        | axios | 1.6.0 | 1.7.7 | 没改代码；顺手把调第三方的 3 处加上了 `maxRedirects: 0`，和这次的公告是同一类问题 |
        | semver | 5.7.1 | 7.6.3 | 它是间接依赖：升了 node-gyp、nodemon、@prisma/internals 三个直接依赖，semver 跟着到了 7.x |

        ## 验证

        ```
        $ npm audit --omit=dev
        found 0 vulnerabilities
        $ npm test
        Test Suites: 42 passed, 42 total
        Tests:       318 passed, 318 total
        Time:        41.8 s
        $ npm run lint
        ✔ No problems
        $ npm run typecheck
        ✔ tsc --noEmit: 0 errors
        $ git log -1 --stat --format='%h %s'
        5d2c8e1 升级有安全公告的依赖：jsonwebtoken 9、express 4.21、axios 1.7、semver 7
         package.json                |  8 ++++----
         package-lock.json           | 214 +++++++++++++++++++++++++---------------------
         src/auth/tokens.ts          |  4 ++--
         src/integrations/http.ts    |  6 ++++--
         4 files changed, 128 insertions(+), 104 deletions(-)
        ```

        手动验证：本地登录、刷新 token、退出登录都正常；用 8.x 签发的旧 refresh token 刷新也能通过（算法一样是 HS256），所以线上用户不会因为这次升级被踢下线。

        第二档和第三档没动，等你定。提交还在本地，推不推送你说了算。
        """
}
#endif
