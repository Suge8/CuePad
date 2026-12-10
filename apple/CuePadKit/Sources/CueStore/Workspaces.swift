import Foundation

/// 项目的工作区（Mac 本机）：项目在这台 Mac 上没绑文件夹时，第一次在这里开工就建 `root/<项目名>` 并绑定（`MacExecutor`），
/// 之后与自己选的文件夹一样（换文件夹照常换）。放在家目录下：访达里看得见，也不在"文稿"里，不被 iCloud 的桌面与文稿同步卷走；
/// 多台 Mac 各有一份，代码靠 git 远端在机器之间走。
/// 根目录默认 `~/CuePad`；环境变量 `CUEPAD_WORKSPACE_DIR`（绝对路径）换掉它，不碰真实世界的进程（装着正式版的 Mac 上的本机构建、截图、测试）
/// 没给时放进隔离库目录，不在真实的家目录下建东西。
public struct Workspaces: Equatable, Sendable {
  public static let environmentKey = "CUEPAD_WORKSPACE_DIR"
  private static let rootName = "CuePad"

  public let root: URL

  public init(root: URL) { self.root = root }

  public static func resolve(environment: [String: String] = ProcessInfo.processInfo.environment, isolatedLibrary: URL?) throws -> Workspaces {
    if let override = try LibraryLocation.overrideDirectory(environmentKey, in: environment) { return Workspaces(root: override) }
    return Workspaces(root: (isolatedLibrary ?? UserHome.directory).appending(path: rootName, directoryHint: .isDirectory))
  }

  public func directory(for project: Project) -> URL {
    root.appending(path: Self.folderName(for: project), directoryHint: .isDirectory)
  }

  /// 工作区的文件夹名：默认项目没改过名时叫 `Default`，不随界面语言（库里存的名字是中文的哨兵值 `Project.defaultName`）；
  /// 其余用项目名，文件系统不认的字符（`/`、`:`）换成 `-`，开头的点换掉（不然在访达里是隐藏的）。
  public static func folderName(for project: Project) -> String {
    if project.isDefault && project.name == Project.defaultName { return "Default" }
    var name = project.name.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/[\/:]/, with: "-")
    while name.hasPrefix(".") { name = "-" + name.dropFirst() }
    return name.isEmpty ? Project.untitled : name
  }
}
