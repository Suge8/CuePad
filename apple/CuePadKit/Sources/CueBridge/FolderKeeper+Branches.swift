#if os(macOS)
import CueStore
import Foundation

/// 同一个仓库另开的几处工作目录（git worktree）：Agent 常在那里干活。只送从分出来起改过、还没合进项目文件夹的几份。
extension FolderKeeper {
    struct Worktrees {
        struct Place: Equatable {
            let root: URL
            /// 从项目文件夹怎么走过去：它里面的几份，路径接在这后面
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
        /// 改过的几份，路径从项目文件夹走过去
        let found: [String: Stamp]

        fileprivate var touched: Int { found.values.lazy.map(\.modified).max() ?? 0 }

        func same(as other: Self) -> Bool { place == other.place && found == other.found }
    }

    // MARK: 有哪几处

    /// 要挂着分支的，或者有会话就开在里面的（Codex 开的不挂分支）；别的是核对用的临时副本，用完就扔。变基到一半的也不挂分支，还叫上次的名字。
    static func worktrees(of root: URL, _ last: FolderView, session: (String) async throws -> String?) async throws -> Worktrees {
        var worktrees = Worktrees()
        for other in try await checkouts(of: root) {
            let path = way(from: root, to: other.root)
            guard let name = if let branch = other.branch { branch } else { try await session(other.root.path) ?? last.branches.first(where: { $0.path == path })?.name } else { continue }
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
        var changed: [String: [ClosedRange<Int>]] = [:]
        // 没有共同历史的（比如只放网页的那一支）没什么可比
        if let fork = try await fork.split(separator: "\n").first {
            changed = try await changes(since: String(fork), in: place.root)
            for path in try await added.split(separator: "\0") { changed[String(path)] = [] }
        }
        let stamps = seen.found
        return Branch(place: place, trunk: trunk, seen: seen, found: changed.reduce(into: [:]) { found, file in
            // 和项目文件夹里那份一样了的，就是合进来了：压成一个提交合的，git 认不出
            guard var stamp = stamps[file.key], !FileManager.default.contentsEqual(atPath: folder.appending(path: file.key).path, andPath: place.root.appending(path: file.key).path) else { return }
            stamp.lines = Array(file.value.prefix(markLimit))
            found["\(place.path)/\(file.key)"] = stamp
        })
    }

    /// 从那个提交起改了哪几份、各是哪几行。答的先是名单（`-z`，名字照原样），空一格，再是补丁。
    /// 补丁里只取行号，正文照它说的行数跳过：加进去的字可能长得像下一份的开头。大到正文不进包的，也不叫 git 逐行比。
    private static func changes(since fork: String, in root: URL) async throws -> [String: [ClosedRange<Int>]] {
        let answer = try await git(
            [
                "-c", "core.quotePath=false", "-c", "core.bigFileThreshold=\(textLimit)", "diff", "--raw", "-z", "-p", "-U0", "--inter-hunk-context=0", "--relative", "--dst-prefix=",
                "--no-renames", "--no-color", "--no-ext-diff", "--no-textconv", fork,
            ], in: root)
        let parts = answer.split(separator: "\0", omittingEmptySubsequences: false), names = parts.prefix { !$0.isEmpty }
        var changed = Dictionary(names.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map { (String($0.element), [ClosedRange<Int>]()) }) { $1 }
        var file = "", body = 0
        for line in parts.dropFirst(names.count + 1).first?.split(separator: "\n") ?? [] {
            if body > 0 {
                if !line.hasPrefix("\\") { body -= 1 }
            } else if line.hasPrefix("+++ ") {
                // 名字里有空格的，git 在后面添一个制表符
                file = String(line.dropFirst(4).prefix { $0 != "\t" })
            } else if let hunk = line.prefixMatch(of: /@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/), let first = Int(hunk.2) {
                let removed = hunk.1.flatMap { Int($0) } ?? 1, added = hunk.3.flatMap { Int($0) } ?? 1
                body = removed + added
                if added > 0 { changed[file]?.append(first...first + added - 1) }
            }
        }
        return changed
    }
}
#endif
