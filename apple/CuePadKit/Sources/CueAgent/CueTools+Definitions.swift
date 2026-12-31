import CueStore
import CueText
import Foundation

extension CueTools {
  static var definitions: [[String: Any]] {
    catalog.map { tool in tool.definition().merging(["name": tool.name]) { $1 } }
  }

  static var taskDefinition: [String: Any] {
    [
      "description": """
        任务与会话。task 写任务的 id 前缀或标题，session 写会话的 id 前缀或会话名；写任务的也认，指它在做的会话（done 除外）。body、text 里原样写的 cuepad://file 引用作为图片与文件交给会话。
        add{title,project?,steps?,from?,said?,body?,session?,start?}：建任务。他这一轮说了话就要带 said：从原话里一字不改地摘出说这件活本身的几段（连同要用的 cuepad://file 引用），CuePad 放在正文最前面；说给你的不摘（交给哪家、用什么模型、开不开会话、先别开工、快慢、做完告诉他），一段都没有写 ["\(cleared)"]。body 是你补的，CuePad 接在原话后面并替你标明是你补的，body 里不再写这一句；正文开工时连同标题作为会话的第一句（子任务开新会话时先带上顶层任务的标题与正文；子任务自己的话用 edit 写在子任务上）。同一项目里已有同名没做完的任务时返回那件、不另建。from 写一个还没开工的子任务的 id：这件就是那一步，把它拿出来单独成一件（要和别的步骤同时做时用）。带 session 是把那个会话绑到新任务上：不写 body（话用 say 说），project 缺省是会话所在的项目。start:true 建好就开工，同 start（可带 agent、model、effort）；
        edit{task,title?,append?,body?,steps?,project?,reopen?}：改标题、append 在正文后面接一段（补要求用它，直接写要做成什么；他那句里夹着怎么派的，如「换成 Codex 重做」「删了重发」，就不整句引，只留要求）、body 换掉整段正文（写 \(cleared) 清掉；先 peek 看过原文）、追加子任务、连同子任务挪到项目；追加子任务与 reopen:true 都让已完成的任务回到没做完；
        start{task,agent?,model?,effort?,fresh?}：开工叶子（有子任务时是第一个没做完的子任务）；这件任务还有会话没停下时开不了，带 fresh 也一样（他要换掉它，先 stop 再开）。同一任务的上一步有会话就接着用（已结束的先恢复），否则在项目文件夹开新会话：agent 缺省是那台 Mac 的默认，model 写 provider/id（claude、codex 只写 id），model、effort 缺省都是那个 Agent 自己的；接着用上一步的会话时，带了就先给它换上。叶子已有会话用 say；fresh:true 开新会话（上一步的会话随之结束）。会话只收到正文，他这一轮补的要求先用 edit append 写进去再 start；
        bind{task,session}：把已有叶子任务关联到已有会话；unbind{task}：解除关联，会话还在用就另起一件没起名的事接着它，闲着就随之休眠（不重开它早先做完的事）。都不发送正文；task 写叶子任务，session 写会话 id 或会话名。会话正在做别的有名字的任务时绑不上；在做的是没起名的任务就并进这件；
        say{task|session,text,question?,model?,effort?,note?}：对会话说话（给 task 是它在做的叶子的会话；结束了的先恢复）。会话在等回答时 text 就是答案（选项原文、从 1 起的序号或 是/否，能选几项的用「、」隔开；允许自己写的题才收别的话），question 照抄你看到的那一问前面 [问题 …] 里的标识：没带、或会话问的已经换了就不答，结果里给你现在的这一问；会话在跑时不打断它：它做完手上这一步就读到，读了接着做；歇着的由这句开新一轮。带 model、effort 先给会话换上；
        say 与接着用上一步会话的 start 至多等 \(Int(Speech.cueWait)) 秒，结果写明送没送到；
        peek{task?|session?}：只读。都不带：所有没做完的事和最近完成的几件（各带会话）。带 task：叶子、正文、近况、最近几轮问答（"他"是用户，"你"是你）与最新回答（正文与回答超 \(latestReplyLimit) 字截掉中间、写明截了多少）、这一轮没答完时最后说的、最近 \(filesListed) 份作品（会话在回答里摆给他看的文件，带本机路径）。带 session：那个会话；
        stop{task|session}：停下会话这一轮，至多等 \(Int(Speech.cueWait)) 秒，结果写明停没停；
        wait{task|session,on,note}：歇下的会话要等 on 那条（会话或任务）做出东西才能往下做，就让它等着：不算等他，on 那条再停下时带着结果叫醒你；不用另对它说（一说它又开一轮，也就不等了）；交回里还有要他定的再 leave，照样等着；
        leave{task|session,note}：把停着的那一轮（歇下、等回答、出错或被打断）留给他回：进等你，空闲、出错、被打断的显示"新回复"；他或你再对它说话就作废；
        note 是给他在 Cue 页看的一句：这件此刻到了哪、有什么要他定。只写事实、说人话；任务名、是不是在等他，页上已经有了，PR 号、提交号他用不上，都不写。say 只在这件有了他会关心的进展时带，传话、催、让它接着做的不带；
        take{task|session}：收回留给他回的，出了等你；要推进直接 say，不用先收回；
        tier{task|session,tier}：换会话的档位：yours 他自己来，push 你推进，full 你全权；
        done{task|session,evidence?,show?,quote?}：做完。顶层任务要 evidence：1–\(evidenceCount) 条结论，每条宽不过 \(evidenceLimit)（约 20 个汉字，如"\(evidenceExample)"），CuePad 把标题与证据拼成结果告诉他。show 是结果上挂的作品，\(showPicks)，至多 \(CueShot.limit) 份，按要他看的先后，能打开的（网页、文稿、视频）挂它本身、不拿截图代替：file 写 peek 里那份作品的 id，look 写这份看什么（一行、≤\(CueShot.lookLimit) 字）；不带就不挂。这件自己没有会话时带 session 说清是在哪做成的：在别的会话里顺手做成的写那条，quote 从它说到做成了的那段回答里一字不改地摘一句（他点这件任务就停在那句后面）；不是在会话里做成的写 \(cleared)。下一步还用它的会话就留着，否则结束会话（结束的照样能 say）；已完成的再 done 只结束没人再用的会话，不要 evidence、show，没记过在哪做成的可以带 session、quote 补记。只给 session 是收掉那个会话：没做完的事在用、或有话正送进去的不收。
        """,
      "inputSchema": schema(
        [
          "action": ["type": "string", "enum": TaskAction.allCases.map(\.rawValue)],
          "task": string, "session": string, "title": name, "project": string, "steps": ["type": "array", "items": name], "from": string, "body": string, "append": string,
          "said": ["type": "array", "items": string],
          "agent": ["type": "string", "enum": AgentKind.allCases.map(\.rawValue)], "model": ["type": "string", "description": "provider/id"],
          "effort": ["type": "string", "enum": ThinkingLevel.allCases.map(\.rawValue)], "text": string, "question": string, "on": string, "note": ["type": "string", "description": "约 20 个汉字，如\"\(noteExample)\""],
          "evidence": ["type": "array", "items": ["type": "string", "description": "宽不过 \(evidenceLimit)"], "maxItems": evidenceCount],
          "show": show, "quote": string, "fresh": ["type": "boolean"], "reopen": ["type": "boolean"], "start": ["type": "boolean"],
          "tier": ["type": "string", "enum": CueTier.allCases.map(\.rawValue)],
        ], required: ["action"]),
      "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": false],
    ]
  }

  static var tellDefinition: [String: Any] {
    [
      "description": "对他说一句（Cue 页里你的一行）。tell{text,urgent?,task?}，没有 action。urgent 推送到手机；task 关联一个任务。",
      "inputSchema": schema(["text": string, "urgent": ["type": "boolean"], "task": string], required: ["text"]),
      "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
    ]
  }

  static var string: [String: Any] { ["type": "string"] }
  static var show: [String: Any] {
    ["type": "array", "maxItems": CueShot.limit, "items": ["type": "object", "properties": ["file": string, "look": string], "required": ["file", "look"]]]
  }
  static var name: [String: Any] { ["type": "string", "description": "宽不过 \(CueName.limit)（汉字算 2）"] }

  static let showPicks = "只挑证明结论的最终版与关键的改前改后"
  static let evidenceCount = 3
  static let evidenceLimit = 40
  static let evidenceExample = "登录后进到首页"
  static let noteExample = "登录修好了，旧账号要不要清"


  static func schema(_ properties: [String: Any], required: [String]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
  }
}
