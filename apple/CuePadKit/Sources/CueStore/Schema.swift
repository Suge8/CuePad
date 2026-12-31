/// 表分两类。
///
/// 同步表（`Table.synced`，由 CueSync 映射为 CKRecord，record type = 表名，recordName = id）。约束：
/// - 主键是 TEXT UUID（小写），由 Swift 侧生成；
/// - 每条记录有 `modifiedAt`（毫秒，取写入那台的钟）。合并按整条比它，后写的整条胜出（`CueStore.applyVersion`），不逐字段合：
///   两台差不多同时改同一条、或一台的钟快，另一台的改动整条被盖掉。例外：cards 正文分叉时按行合成一份（`TextMerge`）、改到同一处的落败那份留成冲突副本、会话绑定另合
///   （`mergingSessionBinding`）、一边删掉的空卡对另一边有正文的，有正文的赢（`keepingContent`），deliveryRequests 的进度另合（`DeliveryRequest.mergingProgress`），piSessionStates 的
///   createdForTaskID、calledBy、restoredAt 哪边有留哪边（restoredAt 只有旧版本还读写）；
/// - 软删除只有 `deletedAt`；
/// - 没有 FOREIGN KEY、UNIQUE：同步乱序送达记录，引用可能先于目标到达，
///   引用完整性由写入逻辑维护（同一事务内清理），同哈希附件的并发重复可容忍；
/// - 列只用 TEXT / INTEGER / BLOB，能直接映射 CKRecord 字段。
///
/// 每张表的列与去向（明文、加密、只留本机）在它的记录类型上声明一次（`Record.columns`，`RecordColumn`），建表、读写与同步都从那里推出。
///
/// 本机表（不同步）：`Table.synced` 之外的表，另有 piProcesses、syncRecords、syncState、tokenFiles、tokenUse，以及 searchIndex（FTS5，由触发器随同步表维护，可随时重建）。
///
/// 同步表只加表或可空列，不改已有列：其他版本的设备仍按旧字段读写同一批记录。下线的字段与表删掉本地列、不再读写，
/// CloudKit 里照原样声明为已下线（`CloudKitSchema.retiredFields` / `retiredTypes`，生产环境删不掉）。
enum Schema {
  /// 能打开的最老结构版本：更老的库拒绝打开（`schemaTooOld`）。只挪到还在公开分发的构建里最低的那一版——最新的 Mac 发布（mac/ 标签）、
  /// TestFlight 上最新的 iOS 构建（ios/ 标签）与每个正式版（v* 标签）那时的 `version`，lint_schema.py 按这些标签核对；作者自己的设备不算数。
  /// 挪的时候删掉起点之前的升级步骤，`version` 不变。
  static let baseVersion = 107

  /// 最低对端版本（CueSync 的 `PeerFloor`）：更早的设备停下收发、提示更新。只在旧版照新写法读写会做错事时抬到那一版——把新写法误读成别的意思、
  /// 写回时盖掉新字段、读不出就卡住同步、不认新字段就照旧做而旧做法正是新规矩要拦的、还在写新版已下线的字段；新加的表、字段与句式旧版只是不认
  /// （照旧字段显示、跳过读不出的）、照旧做也没错的，不抬：一抬，旧设备在更新前什么都发不出去。
  /// 抬的那一版先发 iOS、TestFlight 处理完再发 Mac：Mac 经 Sparkle 几分钟就装上，反过来发，苹果处理 iOS 的那段时间里手机停下收发。与 `baseVersion` 各定各的。
  /// 93：旧端会把晚到投送重新关联，也会误结束纯关联的托管会话；自动结束请求须由新端复核创建来源。
  /// 104：旧端的 Cue 不认会话的档位，他选了自己来照样替他答；旧端在拍板卡上点的答案新端收不到。
  static let peerFloor = 104

  static let upgrades: [String] = [
    // 108：别的设备写来的投送请求与对 Cue 说的话记下来处（`arrived`），Mac 关了手机遥控时据此不执行（`RemoteControl`）
    """
    ALTER TABLE deliveryRequests ADD COLUMN arrived INTEGER;
    ALTER TABLE cueMessages ADD COLUMN arrived INTEGER;
    """,
    // 109：同步区全区扫描时还没扫到的记录（`unseen`，`CueStore.beginZoneScan`），只在本机
    "ALTER TABLE syncRecords ADD COLUMN unseen INTEGER;",
    // 110：Mac 上这一轮里点开过的步骤详情只留在本机（`openedSteps`），不再随在跑的那条会话记录每步重传；会话停下时清掉（`openedStepsCleared`）。
    // 在跑的经过里已有的详情不搬：升级步骤分不出这台是 Mac 还是手机，手机上抄的那份永远没人清；不搬只少了升级那一刻正在跑的一轮里
    // 点开过的几份（那一轮的回答上不带，再点会重取）
    "ALTER TABLE piSessionStates ADD COLUMN openedSteps TEXT;\n" + openedStepsCleared,
    // 111：卡在服务器上那一版的内容（`syncedBody`、`syncedPinned`），认"真的改过内容"（`CueStore.contentChangedHere`），只在本机。
    // 推出去之后本机没再改过的卡，服务器上那一版就是本机现在的，当场填上；升级那一刻有没推出去的改动的留空，按整条记录认
    """
    ALTER TABLE syncRecords ADD COLUMN syncedBody TEXT;
    ALTER TABLE syncRecords ADD COLUMN syncedPinned INTEGER;
    UPDATE syncRecords SET (syncedBody, syncedPinned) = (SELECT body, isPinned FROM cards WHERE cards.id = syncRecords.recordName)
      WHERE recordType = 'cards' AND pushedModifiedAt >= (SELECT modifiedAt FROM cards WHERE cards.id = syncRecords.recordName);
    """,
    // 112：这条会话是哪条会话叫来的（`calledBy`，`CueStore.call`）
    "ALTER TABLE piSessionStates ADD COLUMN calledBy TEXT;\n" + calledByIndex,
    // 113：会话读到它那件任务的哪一版，只在本机
    taskReadings,
    // 114：他在会话睡着时选的模型、思考强度与加速，醒来换上（`CueStore.configureAsleep`），只在本机
    "ALTER TABLE piSessionStates ADD COLUMN wakeConfig TEXT;",
    // 115：库里这个会话的对话是不是整段（`transcribed`），删过一句就不是了（`transcriptBroken`），只在本机。升级前写的是不是整段没人记过，当不是：再读到它时从头读一遍
    "ALTER TABLE piSessions ADD COLUMN transcribed INTEGER;\n" + transcriptBroken,
    // 116：Cue 的记忆不再并成摘要（`CueMemoryView`），这张缓存没人读了；原文一条不少都在 cueLines
    "DROP TABLE cueSummaries;",
    // 117：记忆带上他说这条时的原话（`CueMemoryLine.said`）
    "ALTER TABLE cueLines ADD COLUMN said TEXT;",
    // 118：会话对 Cue 说的、它还没接过去的（`CueStore.unheard`）。会话归谁每次都要读它
    unheardIndex,
    // 119：在跑的这一轮做到哪了（`progress`，`CueStore.writeProgress`）
    "ALTER TABLE piSessionStates ADD COLUMN progress TEXT;",
    // 120：图与视频的小图（`Thumb`），跟着消息同步。之前登记的附件由 `CueStore.fillThumbs` 在后台补
    """
    CREATE TABLE thumbs (
      id TEXT PRIMARY KEY NOT NULL, width INTEGER NOT NULL, height INTEGER NOT NULL, milliseconds INTEGER, image BLOB NOT NULL, modifiedAt INTEGER NOT NULL
    ) STRICT;
    CREATE INDEX thumbs_modified ON thumbs(id, modifiedAt);
    """ + thumbsFollowAttachments,
    // 121：装灵感的文件夹（`folderAt`）与灵感放在哪个文件夹里（`folderID`，`CueStore.filed`）
    """
    ALTER TABLE cards ADD COLUMN folderAt INTEGER;
    ALTER TABLE cards ADD COLUMN folderID TEXT;
    """,
    // 122：灵感的正文最后改动的时刻（`editedAt`，`CueStore.editedAt`），项目的先后照它
    "ALTER TABLE cards ADD COLUMN editedAt INTEGER; DROP INDEX cards_projectID_progress;\n" + cardProgressIndex,
    // 123：项目文件夹在手机上的那份（`FolderCopy`），与手机上开着哪个文件夹（`Viewer.folder`）
    """
    CREATE TABLE folderCopies (
      id TEXT PRIMARY KEY NOT NULL, projectID TEXT NOT NULL, hostID TEXT NOT NULL, packs TEXT, top BLOB NOT NULL, originals TEXT,
      failure TEXT, modifiedAt INTEGER NOT NULL
    ) STRICT;
    CREATE INDEX folderCopies_modified ON folderCopies(id, modifiedAt);
    ALTER TABLE sessionViewers ADD COLUMN folder TEXT;
    """,
    // 124：每天用掉多少 token（`tokenDays`，`CueStore.recordTokens`），与 Mac 本机的账
    """
    CREATE TABLE tokenDays (
      id TEXT PRIMARY KEY NOT NULL, hostID TEXT NOT NULL, agent TEXT NOT NULL, day INTEGER NOT NULL,
      fresh INTEGER NOT NULL, cached INTEGER NOT NULL, output INTEGER NOT NULL, modifiedAt INTEGER NOT NULL
    ) STRICT;
    CREATE INDEX tokenDays_modified ON tokenDays(id, modifiedAt);

    """ + tokenLedger,
    // 125：会话断在哪（`fault`，`Fault`）代替只有种类的 `failure`。Cue 自己断在哪也记（`cueState`）。升级前就停着的没有它，写成「出错」与原话
    "ALTER TABLE piSessionStates ADD COLUMN fault TEXT; ALTER TABLE piSessionStates DROP COLUMN failure; ALTER TABLE cueState ADD COLUMN fault TEXT;",
    // 126：做完一件事时交的结果（`CueStore.reports`）。看板与每一次进会话都要读它
    reportsIndex,
    // 127：在跑的这一轮说完了的各拍自成一条，收进回答时删掉它们，对话还是整段（`transcriptBroken`）
    "DROP TRIGGER piSessions_transcribed_broken;\n" + transcriptBroken,
  ]

  static let syncRecordsTable = """
    CREATE TABLE syncRecords (
      recordName TEXT PRIMARY KEY NOT NULL, recordType TEXT NOT NULL, systemFields BLOB,
      pushedModifiedAt INTEGER, sentDigests TEXT, unseen INTEGER, syncedBody TEXT, syncedPinned INTEGER
    ) STRICT;
    """
  static let syncRecordsIndexes = """
    CREATE INDEX syncRecords_recordType ON syncRecords(recordType, pushedModifiedAt, recordName);
    CREATE INDEX syncRecords_pushed ON syncRecords(recordName, pushedModifiedAt);
    """

  static let version = baseVersion + upgrades.count
}
