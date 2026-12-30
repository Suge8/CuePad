/// 项目能选的几种颜色，按给他选的次序；原值就是库里存的字。每种怎么画在 App 的色板里（`Palette+Projects`）。
public enum ProjectColor: String, CaseIterable, Sendable {
  case orange = "#D9774B"
  case mustard = "#C9A227"
  case green = "#5E9E5A"
  case blue = "#3F8FB8"
  case teal = "#3AA088"
  case purple = "#A260C4"
  case pink = "#D0607D"
  case gray = "#8A8A84"

  /// 新项目先给的：用得最少的，一样少时取排在前面的
  public static func fresh(beside used: [String]) -> ProjectColor {
    let counts = Dictionary(used.map { ($0, 1) }, uniquingKeysWith: +)
    return allCases.min { counts[$0.rawValue, default: 0] < counts[$1.rawValue, default: 0] }!
  }
}
