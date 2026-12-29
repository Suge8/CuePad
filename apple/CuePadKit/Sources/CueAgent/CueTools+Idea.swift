import CueStore
import Foundation

extension CueTools {
  static var ideaDefinition: [String: Any] {
    [
      "description": """
        记一条灵感到项目里。idea{text,project?,folder?}，没有 action。text 是他要保存的内容，保留原意与细节；project 写项目名或 id 前缀，不给进默认项目；folder 写装灵感的文件夹名，他点名了才写，别替他归类。保存的是用户能在项目里看到的灵感，不建任务、不开工，也不写你的长期记忆。工具成功才告诉他已保存；失败说明原因，不改存记忆冒充成功。
        """,
      "inputSchema": schema(["text": string, "project": string, "folder": string], required: ["text"]),
      "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
    ]
  }

  func idea(_ args: Args) async throws -> Result {
    let text = try args.required("text")
    let project = try await args.string("project").asyncMap(references.project)
    let folder = try await args.string("folder").asyncMap { try await references.folder($0, in: project) }
    let projectID = folder?.projectID ?? project?.id ?? Project.defaultID
    let projectName = try await store.project(projectID)?.name ?? ""
    let card = try await store.createCard(in: projectID, folder: folder?.id, body: text)
    return .ok("已保存灵感（\(card.id.shortID)），在项目「\(projectName)」\(folder.map { "的文件夹「\($0.name)」" } ?? "")里。")
  }
}
