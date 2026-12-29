import CueStore
import CueText
import Foundation

nonisolated struct CardText: Equatable, Sendable {
    static let previewLines = 3

    var title: String
    var preview: String
    var attachments: [String]
    var images: [String]
    var files: Int
    var linkHost: String?

    init(_ body: String) {
        let summary = CueSummary(body, inline: MarkdownBlock.plainText)
        title = summary.title
        preview = summary.preview
        attachments = CueFormat.attachmentKeys(in: body)
        images = attachments.filter(AttachmentKey.isImage)
        files = attachments.count - images.count
        linkHost = summary.linkHost
    }

    var label: String { title.nonEmpty ?? Self.untitled(attachments) }

    static func label(of body: String) -> String {
        MarkdownBlock.plainText(CueSummary.title(of: body)).nonEmpty ?? untitled(CueFormat.attachmentKeys(in: body))
    }

    private static func untitled(_ attachments: [String]) -> String {
        if attachments.isEmpty { return String(localized: "空白灵感") }
        return attachments.allSatisfy(AttachmentKey.isImage) ? String(localized: "\(attachments.count) 张图") : String(localized: "\(attachments.count) 个附件")
    }
}

nonisolated extension Card {
    var title: String { isTask && body.allSatisfy(\.isWhitespace) ? String(localized: "未命名任务") : CardText.label(of: body) }

    /// 任务卡的名字（`TaskName`）；任务与会话都没有名字（只有图、附件，还没交给会话）时，按正文说它是什么。
    func name(step: Card? = nil, session: String?, launch: DeliveryRequest? = nil) -> TaskName {
        var name = TaskName(task: self, step: step, session: session, launch: launch)
        if name.title.isEmpty { name.title = title }
        return name
    }
}

nonisolated extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
