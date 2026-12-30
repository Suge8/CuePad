#if os(iOS) && DEBUG
import CueStore
import SwiftUI

struct IconSheet: View {
    @Environment(\.palette) private var palette

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 10)
    private static let symbolSize: CGFloat = 22
    private static let projectSize: CGFloat = 18
    private static let perGroup = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                ForEach(InkSymbols.names, id: \.self) { name in
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            Image(decorative: name).symbolRenderingMode(.hierarchical)
                            Image(decorative: name).symbolRenderingMode(.monochrome)
                        }
                        .font(.system(size: Self.symbolSize))
                        Text(name.dropFirst(4)).font(.system(size: 8).monospaced()).foregroundStyle(palette.ink2).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(stride(from: 0, to: ProjectIcon.allCases.count, by: Self.perGroup)), id: \.self) { start in
                    Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(ProjectColor.allCases, id: \.self) { color in
                            GridRow {
                                ForEach(ProjectIcon.allCases[start ..< min(start + Self.perGroup, ProjectIcon.allCases.count)], id: \.self) {
                                    Image(.project($0)).foregroundStyle(palette.project(color.rawValue))
                                }
                            }
                        }
                    }
                    .font(.system(size: Self.projectSize))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.desk)
        .foregroundStyle(palette.ink)
    }
}
#endif
