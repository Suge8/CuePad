# 签名

只能在网页上做的一次性前置：创建 App Group `group.<前缀>` 挂到主 App、`<前缀>.share`、`<前缀>.widget`、`<前缀>.notify` 的 App ID；创建 iCloud 容器 `iCloud.<前缀>` 挂到主 App 与 `<前缀>.notify` 的 App ID；Developer ID Application 证书（只有账号持有人能建，CSR 由 `provision.py devid-csr` 生成）；App Store Connect 里的 App 记录；CloudKit 管理令牌（CloudKit 控制台建，存进发布用的专用钥匙串 `provision.py unlock` 的 `-a cuepad -s cuepad-cloudkit-management-token`，不入库、不打印）。

## Mac 版的两个通道

更新源只有一个（`SUFeedURL`），里面没设通道的那条是正式版，人人收到；`sparkle:channel` 为 beta 的那条只有开了测试版的 Mac 收到。

- **合并 = 发测试版。** 合并后主干云端全绿，`.github/workflows/release.yml` 自己把这一版发到测试通道：包在预发布 Release `beta`，更新源里只换测试版那一条，正式那一条原样不动。
- **转正 = 维护者挑一版给所有人。** `xc.sh release promote <构建号>`：只能是此刻测试通道里的那一版。它叫云端发布流程把这个包原样（不重新打包、不重新公证）变成正式版：新建 Release `v<版本号>` 并成为 latest，带官网的 dmg，更新说明取 `CHANGELOG.md` 里这个版本号那一节（没有就拒绝转正），按天分批推给所有人。
- **版本号是正在做的下一个正式版**（`project.pbxproj` 的 `MARKETING_VERSION`，iOS 共用）。转正后先合一个改动请求把它抬到下一个版本号、在 `CHANGELOG.md` 开它的一节；没抬就合别的，那次测试版发布会失败并说怎么抬。
- **合并发布与转正排同一个队，后来的顶掉还在排队的那个。** 转正被顶掉就重跑 `xc.sh release promote <构建号>`；合并发布被顶掉而之后没有新的合并，它的改动到不了测试通道，手动重跑主干最新的那次：`gh workflow run release.yml --ref main`。
- **开测试版**（只给维护者与测试者，没有界面），偏好写在 App 的包标识（`Signing.xcconfig` 的 `CUEPAD_APP_ID`）下；下一次检查起生效，不用重启。关掉后停在手上的测试版，直到正式版比它新：

```bash
id=$(sed -n 's/^CUEPAD_APP_ID *= *//p' apple/App/Config/Signing.xcconfig)
defaults write "$id" betaUpdates -bool true   # 关掉：defaults delete "$id" betaUpdates
```

凭据取自 GitHub 仓库设置里发布环境 `release` 的机密 `RELEASE_HOME`。这个环境只放行 `main`：分支与复刻提的改动请求拿不到它。凭据、证书或钥匙串里的任一样换了，跑 `xc.sh release secrets` 重存一份。

## 换成自己的身份（fork）

改 `App/Config/Signing.xcconfig` 的 `CUEPAD_APP_ID`（即上面的 `<前缀>`，别沿用 `com.sugeh.cuepad`），团队写凭据文件的 `CUEPAD_TEAM_ID`；然后 `xc.sh provision ids` → 上面的网页前置 → `xc.sh provision` → 把 CloudKit 结构导入自己的容器（`apple/CloudKit/AGENTS.md`）。自己发 Mac 版前必须把 `CuePad-macOS-Info.plist` 的 `SUFeedURL`、`SUPublicEDKey` 换成自己的（`sparkle.sh`），否则更新指向本仓库的发布。
