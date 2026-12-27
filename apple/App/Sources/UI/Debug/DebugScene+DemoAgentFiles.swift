#if DEBUG && os(macOS)
import CueBridge
import CueStore
import Foundation

extension DebugScene {
    /// 只写进 `xc.sh` 给隔离实例换到库里的各家目录（`CUEPAD_AGENTS_DIR`、`CUEPAD_AGENTS_CONFIG_DIR` 等，`app_env.py`）与演示项目绑的文件夹（`DemoLibrary.demoHome`）；没换走（真实位置）就什么都不写。目录里已有东西就不再写（重开、整理过的样子留着）。
    static func seedAgentFiles() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let sharedPath = environment["CUEPAD_AGENTS_DIR"], let rulesPath = environment["CUEPAD_AGENTS_CONFIG_DIR"], let claudePath = environment[AgentKind.claudeCode.facts.homeVariable],
              let piPath = environment[AgentKind.pi.facts.homeVariable], let codexPath = environment[AgentKind.codex.facts.homeVariable],
              let library = environment[LibraryLocation.environmentKey], sharedPath.hasPrefix(library + "/"), rulesPath.hasPrefix(library + "/"),
              DemoLibrary.demoHome.hasPrefix(library + "/")
        else { return }
        let shared = URL(filePath: sharedPath, directoryHint: .isDirectory)
        let rules = URL(filePath: rulesPath, directoryHint: .isDirectory).appending(path: "AGENTS.md")
        guard !FileManager.default.fileExists(atPath: shared.appending(path: "skills").path) else { return }
        let claude = URL(filePath: claudePath, directoryHint: .isDirectory)
        let pi = URL(filePath: piPath, directoryHint: .isDirectory)
        let codex = URL(filePath: codexPath, directoryHint: .isDirectory)
        let look = args.agentLibrary, solo = look == "solo", blank = look == "blank" || solo, clean = look == "clean" || blank
        let skills = shared.appending(path: "skills")

        func write(_ text: String, _ file: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        func link(_ file: URL, to target: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: relative(target, from: file.deletingLastPathComponent()))
        }
        func skill(_ name: String, _ description: String, in directory: URL) throws {
            try write(DemoAgentLibrary.skillText(name, description), directory.appending(path: "\(name)/SKILL.md"))
        }

        for item in DemoAgentLibrary.global {
            let directory = item.group.isEmpty ? skills : skills.appending(path: item.group)
            try skill(item.name, item.description, in: directory)
            if clean || item.name != "write-swift" { try link(claude.appending(path: "skills/\(item.name)"), to: directory.appending(path: item.name)) }
        }
        if args.agentLibrary == "agents-map" {
            try write(DemoAgentLibrary.agentsMap, shared.appending(path: "AGENTS.md"))
            try write(DemoAgentLibrary.claudeRules, pi.appending(path: "AGENTS.md"))
            try write("", codex.appending(path: "AGENTS.md"))
            try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
            return
        }
        let projects = URL(filePath: DemoLibrary.demoHome, directoryHint: .isDirectory).appending(path: "Project")
        let cuepad = projects.appending(path: "cuepad"), atlas = projects.appending(path: "atlas"), homepage = projects.appending(path: "homepage")
        try write(DemoAgentLibrary.cuepadRules, cuepad.appending(path: "AGENTS.md"))
        try link(cuepad.appending(path: "CLAUDE.md"), to: cuepad.appending(path: "AGENTS.md"))
        for (name, description) in DemoAgentLibrary.cuepadSkills where clean || name != "release" {
            try skill(name, description, in: cuepad.appending(path: ".agents/skills"))
            try link(cuepad.appending(path: ".claude/skills/\(name)"), to: cuepad.appending(path: ".agents/skills/\(name)"))
        }
        try skill("load-test", DemoAgentLibrary.loadTest, in: atlas.appending(path: ".agents/skills"))
        if clean { try link(atlas.appending(path: ".claude/skills/load-test"), to: atlas.appending(path: ".agents/skills/load-test")) }
        try write(DemoAgentLibrary.homepageRules, homepage.appending(path: "AGENTS.md"))
        if !blank { try write(DemoAgentLibrary.sharedRules, rules) }
        if solo { try write(DemoAgentLibrary.claudeRules, claude.appending(path: "CLAUDE.md")) }
        else { for file in [pi.appending(path: "AGENTS.md"), codex.appending(path: "AGENTS.md")] { try link(file, to: rules) } }
        try write(DemoAgentLibrary.piSystem, pi.appending(path: "SYSTEM.md"))
        if clean {
            if !solo { try link(claude.appending(path: "rules/AGENTS.md"), to: rules) }
            try link(homepage.appending(path: "CLAUDE.md"), to: homepage.appending(path: "AGENTS.md"))
            return
        }
        try write(DemoAgentLibrary.homepageClaude, homepage.appending(path: "CLAUDE.md"))
        try write(DemoAgentLibrary.cuepadRelease, cuepad.appending(path: ".agents/skills/release/SKILL.md"))
        try link(cuepad.appending(path: ".claude/skills/release"), to: cuepad.appending(path: ".agents/skills/release"))
        try write(DemoAgentLibrary.globalRelease, skills.appending(path: "release/SKILL.md"))
        try link(claude.appending(path: "skills/release"), to: skills.appending(path: "release"))
        try write(DemoAgentLibrary.claudeRules, claude.appending(path: "CLAUDE.md"))
        try skill("notion-export", String(localized: "把 Notion 页面导出成 Markdown", table: "Demo"), in: claude.appending(path: "skills"))
        try skill("pdf", String(localized: "读写与合并 PDF", table: "Demo"), in: claude.appending(path: "skills"))
        try write(DemoAgentLibrary.uilane, skills.appending(path: "operations/uilane/SKILL.md"))
        try FileManager.default.createDirectory(at: codex.appending(path: "skills/codex-primary-runtime"), withIntermediateDirectories: true)
    }

    private static func relative(_ target: URL, from directory: URL) -> String {
        let from = directory.standardizedFileURL.pathComponents, to = target.standardizedFileURL.pathComponents
        let common = zip(from, to).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: from.count - common) + to.dropFirst(common)).joined(separator: "/")
    }
}
#endif
