# shellcheck shell=bash
# 被 xc.sh 与 perf 脚本 source：全机共 SIM_SLOTS 个模拟器槽位（_lock.sh），槽位 n 上的模拟器名为"CuePad <机型> #n"，
# 任务从 _lock.sh 领到槽位号（CUEPAD_SIM）；只编译不运行的用 0 号做目标（不开机、不占）。
# 第一次用时新建，开机后一直开着给后来的同机型任务复用：冷启动一次要 15–30 秒。换机型时 _lock.py 先关掉这个槽位上别的机型的，这里只开不关。
#
# 瘦身：开机后停用 SIM_SLIM 里的系统后台服务（Siri、Spotlight、健康、照片分析、遥测等），每台模拟器的进程与内存降到一半以下（iOS 27.0 实测进程 212→103、内存 2.2→0.9 GB），
# 一台 Mac 才开得下多个会话并行的模拟器。清单取自 simslim（github.com/MobAI-App/simslim，MIT）的 profiles.go，去掉了 CuePad 要用的：
# iCloud 与 Apple 账户、推送与商店（同步、通知），小组件与实时活动（chronod、liveactivitiesd，连带 chronod 里地图小组件要的 navd），
# App Intents（linkd，实时活动的按钮）、自然语言与它的资源（naturallanguaged、mobileassetd）、照片库（assetsd，「+」里的相册：停了选图只见"无法载入照片"）。
# PosterBoard（壁纸与锁屏海报）也停：iOS 27.0 模拟器里它的海报库会坏，之后每次开机反复崩溃，每崩一次 Mac 上弹一个"意外退出"。
# 停用记在宿主的 /private/var/tmp/com.apple.CoreSimulator.SimDevice.<UDID>/ 里，下次开机起效、以后一直有效，simctl erase 也不清。
# 清单是唯一来源：从清单删掉的，下一次开机时重新启用（sim_drift）。

SIM_SLIM=(
  com.apple.PosterBoard
  # Siri 与智能
  com.apple.assistant_cdmd com.apple.assistant_service com.apple.siriactionsd com.apple.siriinferenced com.apple.siriknowledged
  com.apple.sirittsd com.apple.siri.context.service com.apple.siri.acousticsignature com.apple.corespeechd com.apple.voiced
  com.apple.voicebankingd com.apple.speechmodeltrainingd com.apple.intelligenceplatformd com.apple.intelligencecontextd
  com.apple.intelligenceflowd com.apple.intelligencetasksd com.apple.generativeexperiencesd com.apple.knowledgeconstructiond
  com.apple.textunderstandingd com.apple.modelcatalogd com.apple.modelmanagerd com.apple.mlhostd com.apple.mlruntimed
  com.apple.suggestd com.apple.parsecd com.apple.parsec-fbf com.apple.proactiveeventtrackerd
  # Spotlight
  com.apple.searchd com.apple.searchtoold com.apple.spotlightknowledged com.apple.spotlightknowledged.updater com.apple.corespotlightservice
  # 邮件、日历、通讯录
  com.apple.email.maild com.apple.exchangesyncd com.apple.dataaccess.dataaccessd com.apple.calaccessd com.apple.remindd
  com.apple.contactsd com.apple.contacts.postersyncd com.apple.peopled
  # Safari 同步与网页服务
  com.apple.SafariBookmarksSyncAgent com.apple.Safari.History com.apple.Safari.passwordbreachd com.apple.Safari.SafeBrowsing.Service
  com.apple.safarifetcherd com.apple.WebBookmarks.webbookmarksd com.apple.webkit.adattributiond com.apple.webkit.webpushd
  com.apple.webprivacyd com.apple.swcd
  # 家人共享与屏幕使用时间
  com.apple.familycircled com.apple.FamilyControlsAgent com.apple.familynotification com.apple.askpermissiond com.apple.asktod
  com.apple.ScreenTimeAgent com.apple.ScreenTimeSettingsAgent com.apple.UsageTrackingAgent
  # 健康、家庭、健身
  com.apple.healthd com.apple.healthappd com.apple.healthcontentd com.apple.healtheventsd com.apple.healthrecordsd
  com.apple.finhealthd com.apple.homed com.apple.homeeventsd com.apple.fitcore com.apple.fitcore.session
  com.apple.fitnesscoachingd com.apple.fitnessintelligenced com.apple.activityawardsd com.apple.activitysharingd
  # 照片与媒体分析
  com.apple.photoanalysisd com.apple.photosface com.apple.mediaanalysisd com.apple.mediaanalysisd.service
  com.apple.mediastream.mstreamd com.apple.medialibraryd com.apple.assetsd.nebulad
  # 新闻、天气、地图、游戏（gamed 不停：XCUITest 起 App 要它）
  com.apple.newsd com.apple.weatherd com.apple.Maps.mapssyncd com.apple.Maps.mapspushd com.apple.Maps.geocorrectiond
  com.apple.maps.destinationd com.apple.MapKit.SnapshotService com.apple.jetpackassetd com.apple.tipsd com.apple.gamesaved
  com.apple.GameController.gamecontrollerd
  # 信息与 FaceTime
  com.apple.identityservicesd com.apple.ids_simd com.apple.imautomatichistorydeletionagent com.apple.imcore.imtransferagent
  com.apple.imdpersistence.IMDPersistenceAgent com.apple.facetimemessagestored com.apple.telephonyutilities.callservicesd
  # 互联（sharingd 不停：系统分享面板要它）
  com.apple.rapportd com.apple.companiond com.apple.carkitd com.apple.wcd com.apple.tvremoted com.apple.avatarsd
  com.apple.stickersd com.apple.sociallayerd com.apple.announced com.apple.findmy.findmylocated
  # 广告、诊断与遥测
  com.apple.ap.adprivacyd com.apple.ap.promotedcontentd com.apple.diagnosticextensionsd com.apple.feedbackd com.apple.rtcreportingd
  com.apple.securityuploadd com.apple.geoanalyticsd com.apple.triald com.apple.followupd com.apple.purplebuddy.budd com.apple.devicecheckd
  # 其他
  com.apple.merchantd com.apple.coreidvd com.apple.businessservicesd com.apple.deviceaccessd com.apple.replicatord com.apple.ind
  com.apple.storagedatad com.apple.StatusKitAgent com.apple.countryd com.apple.managedconfiguration.passcodenagd
)

# 模拟器机型的缺省只在这里：xc.sh 起的脚本（fleet.py 的专用模拟器）读这两个环境变量
export CUEPAD_IOS_DEVICE="${CUEPAD_IOS_DEVICE:-iPhone 17}" CUEPAD_IPAD_DEVICE="${CUEPAD_IPAD_DEVICE:-iPad Pro 11-inch (M5)}"
# CUEPAD_SIM_OS=26.5：模拟器用这一版的运行时（要先装），不给是装着的最新一版。版本记进机型名（"iPhone 17 iOS 26.5"），
# 槽位按机型名分（_lock.py），两版的模拟器各是各的、换版本像换机型；建的时候由 sim_udid 拆回机型与运行时。
# 进锁后 xc.sh 会带着已导出的机型名再跑一遍（xc_enter），已带上的不再加
if [ -n "${CUEPAD_SIM_OS:-}" ]; then
  CUEPAD_IOS_DEVICE="${CUEPAD_IOS_DEVICE% iOS "$CUEPAD_SIM_OS"} iOS $CUEPAD_SIM_OS" CUEPAD_IPAD_DEVICE="${CUEPAD_IPAD_DEVICE% iOS "$CUEPAD_SIM_OS"} iOS $CUEPAD_SIM_OS"
fi

# sim_udid <机型>：输出领到的槽位（没领就 0 号）上这个机型那台的 UDID，没有就建（只建不开机）。
# 机型带 " iOS <版本>" 的（xc.sh 的 CUEPAD_SIM_OS）建在那一版的运行时上，不带的用装着的最新一版。
# CUEPAD_PIN_SIM=<UDID> 钉死这一台（xc.sh fleet up --real：模拟器里登着测试账号，换一台就没了；这台不在槽位池里，别的检出不会碰）。
sim_udid() {
  [ -z "${CUEPAD_PIN_SIM:-}" ] || { echo "$CUEPAD_PIN_SIM"; return; }
  local name="CuePad $1 #${CUEPAD_SIM:-0}" type="${1% iOS *}" udid runtime=()
  [ "$type" = "$1" ] || runtime=("com.apple.CoreSimulator.SimRuntime.iOS-$(tr . - <<<"${1##* iOS }")")
  udid="$(xcrun simctl list devices -j | jq -r --arg n "$name" 'first(.devices[][] | select(.name == $n and .isAvailable) | .udid) // empty')"
  [ -n "$udid" ] || udid="$(xcrun simctl create "$name" "$type" ${runtime[@]+"${runtime[@]}"})" || return
  echo "$udid"
}

# sim_drift <UDID>：这台开着的模拟器与清单的出入，一行一个"disable <标签>"（清单里还没停的）或"enable <标签>"（停着、清单里已经没有的）。
# 停着的都是这里停的：系统自带的记录只有 enabled（配对手表那些，iOS 27.0 实测）。
sim_drift() {
  local slim disabled
  slim="$(printf '%s\n' "${SIM_SLIM[@]}" | sort)"
  disabled="$(xcrun simctl spawn "$1" launchctl print-disabled system | sed -En 's/^[[:space:]]*"(.*)" => (true|disabled)$/\1/p' | sort)"
  comm -23 <(echo "$slim") <(echo "$disabled") | sed '/^$/d; s/^/disable /'
  comm -13 <(echo "$slim") <(echo "$disabled") | sed '/^$/d; s/^/enable /'
}

# sim_boot <UDID>：开机（已开着就只等系统起好）并对齐清单：有出入就逐条停用或启用、重开一次机让它生效。
# 新设备与改了清单后的第一次多花一次重开机（约 20 秒），之后每次只多一次 print-disabled。
# 对齐最多做两遍：云端 runner 刚开机负载几百时，spawn 成片失败、连 print-disabled 都读不出（整张清单都报成没停，2026-12-02 主干两次因此红），再来一遍就过。
sim_boot() {
  xcrun simctl bootstatus "$1" -b >/dev/null
  local drift pass
  for pass in 1 2; do
    drift="$(sim_drift "$1")"
    [ -n "$drift" ] || return 0
    # 停用 agent 时 launchctl 总在 stderr 提一句改用 user/foreground 域，停用照样生效；是否生效以重开机后再查为准。
    # 这里不中断：stderr 已丢掉，中断就是一声不响地退出，没生效的由下一遍与最后那次核对报出来
    xargs -P 8 -L 1 sh -c 'xcrun simctl spawn "$0" launchctl "$1" "system/$2"' "$1" <<<"$drift" 2>/dev/null || true
    # 已经关着会报错（云端负载几百时模拟器自己掉了，2026-12-02、12-03 主干各因此红一次）：要的就是关着，开没开好由下一行等
    xcrun simctl shutdown "$1" 2>/dev/null || true
    xcrun simctl bootstatus "$1" -b >/dev/null
  done
  drift="$(sim_drift "$1")"
  [ -z "$drift" ] || { echo "模拟器 $1 与瘦身清单对不上：$drift" >&2; return 1; }
}
