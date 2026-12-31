#if os(macOS)
import CueStore
import CueText
import Foundation

/// 同一个仓库另开的几处工作目录（git worktree）：Agent 常在那里干活。只送从分出来起改过、还没合进项目文件夹的几份。
extension FolderKeeper {
    struct Worktrees {
        struct Place: Equatable {
            let root: URL
            /// 从项目文件夹怎么走过去
            let path: String
            let name: String
        }

        var places: [Place] = []
        /// 照这几个提交算从哪儿分出来的：项目文件夹的，和它在远端的那一头（本地的主干常常落后，别人早合进去的不算在这几处头上）
        var trunk: [String] = []
    }

    /// 一处此刻的样子
    struct Branch {
        let place: Worktrees.Place
        fileprivate let trunk: [String]
        fileprivate let seen: Seen
        /// 改过、删掉的几份
        let found: [String: Found]

        fileprivate var touched: Int { found.values.lazy.compactMap(\.stamp?.modified).max() ?? 0 }

        func same(as other: Self) -> Bool { place == other.place && found == other.found }
    }

    // MARK: 有哪几处

    /// 要挂着分支的，或者有会话就开在里面的（Codex 开的不挂分支）；别的是核对用的临时副本，用完就扔。变基到一半的也不挂分支，还叫上次的名字。
    static func worktrees(of root: URL, _ last: [String: String], session: (String) async throws -> String?) async throws -> Worktrees {
        var worktrees = Worktrees()
        for other in try await checkouts(of: root) {
            let path = way(from: root, to: other.root)
            guard let name = if let branch = other.branch { branch } else { try await session(other.root.path) ?? last[path] } else { continue }
            worktrees.places.append(.init(root: other.root, path: path, name: name))
        }
        // 没有对着远端哪一支的，只答得出前一个
        if !worktrees.places.isEmpty { worktrees.trunk = try await git(["rev-parse", "HEAD", "@{upstream}"], in: root, answers: 0...128).split(separator: "\n").map(String.init) }
        return worktrees
    }

    /// 同一个仓库的别处几份。绑的是仓库里的一层时，别处也看那一层。
    static func checkouts(of root: URL) async throws -> [(root: URL, branch: String?)] {
        guard isRepository(root) else { return [] }
        let all = try await git(["worktree", "list", "--porcelain", "-z"], in: root).components(separatedBy: "\0\0").map { entry in
            Dictionary(entry.split(separator: "\0").map { line in (String(line.prefix { $0 != " " }), String(line.drop { $0 != " " }.dropFirst())) }) { $1 }
        }
        guard let mine = all.compactMap({ $0["worktree"] }).filter({ (root.path + "/").hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return [] }
        return all.compactMap { entry in
            guard let top = entry["worktree"], top != mine, entry["bare"] == nil, entry["prunable"] == nil else { return nil }
            let place = URL(filePath: top + root.path.dropFirst(mine.count), directoryHint: .isDirectory)
            return FileManager.default.fileExists(atPath: place.path) ? (place, entry["branch"].map { String($0.trimmingPrefix("refs/heads/")) }) : nil
        }
    }

    private static func way(from root: URL, to place: URL) -> String {
        let here = root.pathComponents, there = place.pathComponents, shared = zip(here, there).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: here.count - shared) + there.dropFirst(shared)).joined(separator: "/")
    }

    // MARK: 各改了什么

    /// 没动过的照旧；动过的才问 git 改了什么，那要起几个进程，比逐份看时刻贵十倍。没看成的这一遍当它还是上次那样。
    /// `turn`：手机上一直开着的，一遍只看两处，另开了几处都一样费力：动得最近的那处（多半正有 Agent 在写），和轮到的那处。没有就全看。
    @concurrent static func look(at worktrees: Worktrees, _ last: [Branch], beside folder: URL, turn: Int?) async -> [Branch] {
        let places = worktrees.places, busiest = last.max { $0.touched < $1.touched }?.place
        let due = places.isEmpty ? nil : turn.map { [busiest, places[$0 % places.count]] }
        return await withTaskGroup(of: Branch?.self) { group in
            for place in places {
                let last = last.first { $0.place == place }
                group.addTask {
                    if let due, !due.contains(place), let last, last.trunk == worktrees.trunk { return last }
                    return (try? await look(at: place, since: worktrees.trunk, last, beside: folder)) ?? last
                }
            }
            return await group.reduce(into: []) { branches, branch in if let branch { branches.append(branch) } }.sorted { $0.place.path < $1.place.path }
        }
    }

    private static func look(at place: Worktrees.Place, since trunk: [String], _ last: Branch?, beside folder: URL) async throws -> Branch {
        let seen = try await see(place.root, last?.seen)
        if let last, seen.same(as: last.seen), trunk == last.trunk { return Branch(place: place, trunk: trunk, seen: seen, found: last.found) }
        async let fork = git(["merge-base", "HEAD"] + trunk, in: place.root, answers: 0...1), added = git(["ls-files", "-z", "-o", "--exclude-standard"], in: place.root)
        var changed: [String: [TextChange]?] = [:]
        // 没有共同历史的（比如只放网页的那一支）没什么可比
        if let fork = try await fork.split(separator: "\n").first {
            changed = try await changes(since: String(fork), in: place.root)
            for path in try await added.split(separator: "\0").map(String.init) { changed[path] = .some(whole(place.root.appending(path: path))) }
        }
        let all = seen.found
        return Branch(place: place, trunk: trunk, seen: seen, found: changed.reduce(into: [:]) { found, file in
            let (path, changes) = file, here = folder.appending(path: path).path
            if let changes {
                // 和项目文件夹里那份一样了的，就是合进来了：压成一个提交合的，git 认不出
                guard let stamp = all[path]?.stamp, !FileManager.default.contentsEqual(atPath: here, andPath: place.root.appending(path: path).path) else { return }
                found["\(place.path)//\(path)"] = Found(stamp: stamp, changes: changes)
            } else if FileManager.default.fileExists(atPath: here) {
                found["\(place.path)//\(path)"] = Found(stamp: nil)
            }
        })
    }

    /// 从那个提交起改了哪几份、各是哪几处；删掉的是 nil，原文不带，项目文件夹里还有。大到正文不进包的，也不叫 git 逐行比。
    /// 答的先是名单（`-z`，名字照原样，一份占状态与名字两格），空一格，再是补丁。
    private static func changes(since fork: String, in root: URL) async throws -> [String: [TextChange]?] {
        let answer = try await git(
            [
                "-c", "core.quotePath=false", "-c", "core.bigFileThreshold=\(textLimit)", "diff", "--raw", "-z", "-p", "-U0", "--inter-hunk-context=0", "--relative",
                "--src-prefix=a/", "--dst-prefix=b/", "--irreversible-delete", "--no-renames", "--no-color", "--no-ext-diff", "--no-textconv", fork,
            ], in: root)
        let parts = answer.split(separator: "\0", omittingEmptySubsequences: false), list = parts.prefix { !$0.isEmpty }
        let patch = UnifiedDiff(parts.dropFirst(list.count + 1).joined(separator: "\0")).changes
        return Dictionary(stride(from: 0, to: list.count - 1, by: 2).map { at in
            let path = String(list[at + 1])
            return (path, list[at].last == "D" ? nil : sealed(patch[path] ?? []))
        }) { $1 }
    }

    /// 原来就是私钥的，换掉的那几行也不送，只说是第几行。
    private static func sealed(_ changes: [TextChange]) -> [TextChange] {
        guard let first = changes.first?.before.first, isPrivateKey(Data(first.utf8)) else { return changes }
        return changes.map { TextChange(line: $0.line, count: $0.count) }
    }

    /// 还没入库的，整份都是新的
    private static func whole(_ file: URL) -> [TextChange] {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= textLimit, let text = try? Data(contentsOf: file), !text.isEmpty else { return [] }
        return [TextChange(line: 1, count: text.count { $0 == UInt8(ascii: "\n") } + (text.last == UInt8(ascii: "\n") ? 0 : 1))]
    }
}
#endif
