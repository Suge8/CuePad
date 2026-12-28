import CueStore
import Foundation

extension CueTools {
  static var memoryDefinition: [String: Any] {
    [
        "description": """
          你的记忆与定时。记忆只在他跟你说话时记、换、忘；定时你随时能定、能撤。
          save{text,said,replaces?}：记住一条。text 是那句话本身（一句，≤\(CueMemoryLine.maxLength) 字；不写日期时刻与"他说"这类前缀）；said 从他的原话里一字不改摘出说这条的那几个字，对不上就不记；replaces 写被它换掉的那几条，每条 {id,text}，照 <memory> 里的编号与原文；
          forget{id,text}：忘掉一条记忆，或撤掉一条定时，照 <memory> 或 schedules 里的编号与原文，两样对不上就什么都不动；
          recall{query} 只读：全文找对话、任务，与你管过的会话里 Agent 的回复原话（带会话名与短 id，可接着 peek）；词之间空格隔开，命中任一个就算，词越少见、命中越多越靠前（太常见的词不算），列不下的报条数；
          remind{text,at,repeat?,task?}：定时，到点叫醒你。text（≤\(CueMemoryLine.maxLength) 字）里的日子写日期与星期（11-11 周三），不写今天、明天这类到点前后意思不同的词。at 是第一次（ISO 8601 或 yyyy-MM-dd HH:mm）；repeat 照 RRULE 写（FREQ=DAILY、FREQ=WEEKLY;BYDAY=MO,TH、FREQ=MONTHLY;BYMONTHDAY=1，时刻取 at 的），不带只这一次；task 写没完成的任务，到点你开工它。不再定时就 forget 那一条；任务完成、归档或进回收站时它上面的定时自动不再定时；
          schedules{} 只读：全部定时（id、下一次、怎么重复、挂的任务）。
          """,
        "inputSchema": schema(
          [
            "action": ["type": "string", "enum": ["save", "forget", "recall", "remind", "schedules"]],
            "id": string, "text": string, "said": string, "replaces": ["type": "array", "items": schema(["id": string, "text": string], required: ["id", "text"])],
            "query": string, "at": string, "repeat": string, "task": string,
          ], required: ["action"]),
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
    ]
  }
}
