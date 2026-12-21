import CueStore
import SwiftUI

extension Text {
    /// 一行写下的名字（`TaskName`）：步骤接在标题后面，用次一档字、淡一档墨；行放不下时先截掉的是步骤。
    init(name title: String, step: String?, font: Font, ink: Color) {
        self.init(name: Text(verbatim: title), step: step, font: font, ink: ink)
    }

    init(name title: Text, step: String?, font: Font, ink: Color) {
        guard let step else {
            self = title
            return
        }
        self.init("\(title)\(Text(verbatim: "  " + step).font(font).foregroundStyle(ink))")
    }
}
