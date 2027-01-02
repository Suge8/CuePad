import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 对话停在哪。每条都是真抓到过的毛病：在真窗口里照他的样子动手，只看屏上他正读着的那句。
/// 合并检查只在动到对话里画的时跑它（`gate.py` 的 PLACE）。重写滚动的，合并前三端各多跑几遍：
/// `xc.sh test <ios|ipad|mac> -only-testing:CuePadTests/ChatPlaceTests -test-iterations 20`
@Suite(.releasesLibraries, .serialized, .enabled(if: ProcessInfo.processInfo.environment["CUEPAD_PLACE_TESTS"] != "off", "没动到对话里画的"))
struct ChatPlaceTests {
    // MARK: 打开

    @Test func 接着说了一句它还没读到_再打开停在最底() async throws {
        var talk = Talk(rounds: 5)
        talk.ask(6, passages: 40)
        let stage = try await ChatStage(talk.messages, waiting: "再补一句")
        #expect(stage.shows("第6轮说完了"), "停回了早回过的那条回答")
    }

    // MARK: 右下角的两步

    @Test func 看着还在跑的一轮点上箭头_画面往上走_停在自己说的那句() async throws {
        // 它才说了一屏多，上面几条回答都长：点 ↑ 的那一刻又排开几条，眼前的上面一下多出好几屏
        var talk = Talk(rounds: 5)
        for (round, passages) in [(6, 40), (7, 14), (8, 14)] { talk.ask(round, passages: passages) }
        var round = Round(talk.you("第9问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        let track = try await stage.track("第14拍") { try await stage.tap(.previous) }
        #expect(track.turnedBack < 44, "↑ 走着走着倒回去了")
        #expect(stage.shows("第9问"), "↑ 没停在自己说的那句上")
    }

    /// 末尾一轮轮都只有一行，一屏里排着好几段：从很远处回来时它们先是空白，再一段段换成真的。`starts`：哪几轮新起一段
    @Test(arguments: [Set(16...30), [16, 20, 24, 29, 30]]) func 连着点上箭头_一句一句往回走_从很远处回来再点也一样(starts: Set<Int>) async throws {
        var talk = Talk(rounds: 15)
        for round in 16...30 { talk.ask(round, passages: 0, begins: (starts.contains(round), false)) }
        let stage = try await ChatStage(talk.messages)
        func back() async throws -> (round: Int, top: CGFloat) {
            try await stage.tap(.previous)
            try await stage.rest()
            return try stage.asked()
        }
        let first = try await back()
        for step in 1...4 {
            let asked = try await back()
            #expect(asked.round == first.round - step && abs(asked.top - first.top) < 1.5, "没停在第\(first.round - step)问")
        }
        for _ in 1...4 { await stage.fling(300) }
        try await stage.rest()
        try await stage.tap(.latest)
        try await stage.rest()
        let again = try await back()
        #expect(again.round == first.round && abs(again.top - first.top) < 1.5, "↑ 去错了")
    }

    // MARK: 翻着读时来了别的

    @Test func 翻着读它刚做完的一轮_马上又起一轮_读着的那段不动() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 24)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        try await stage.turn(to: "第6拍。")
        var next = Round(talk.you("第12问"), beats: 1)
        let track = try await stage.track("第6拍。") {
            // 会话那一行先到：又起了一轮。前面那轮的回答还在路上
            try await stage.arrive(next.takeOver(), running: next)
            try await stage.arrive([round.answer, talk.messages.last!], running: next)
        }
        #expect(track.strayed < 1.5, "正读着的那段挪了")
    }

    @Test func 翻着读它说到一半的_插一句打断它_读着的那段不动() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 16, length: 12)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        try await stage.turn(to: "第3拍。")
        // 插的这句新起一段，正读着的归它那一段。它先排在这一轮上面，答完挪到下面去，正读着的就划进了别的段，离末尾还隔着一段
        let cut = talk.you("先停一下", begins: true)
        let track = try await stage.track("第3拍。") {
            try await stage.arrive([cut], running: round)
            try await stage.arrive([round.answer], running: nil)
        }
        #expect(track.strayed < 1.5, "正读着的那段挪了")
    }

    @Test func 翻着读时它又说一段_自己插的那句同时落进来_读着的不跳() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 24)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        try await stage.turn(to: "第6拍。")
        let track = try await stage.track("第6拍。") {
            round.says(25)
            try await stage.arrive([talk.you("插一句")] + round.takeOver(), running: round)
        }
        #expect(track.strayed < 1.5, "正读着的那段跳开过")
    }

    // MARK: 跟着最新

    @Test func 贴着最新时过程先撤_回答后到_眼前的不动() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        let track = try await stage.track("第12拍") {
            try await stage.arrive(running: nil, replied: round.answer.text)
            try await stage.arrive([round.answer], running: nil, replied: round.answer.text)
        }
        #expect(track.strayed < 1.5, "眼前的跳了")
    }

    @Test func 补一句发出去_它接着分几段说_末尾的角色只往下走() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        // 多敲了几个回车，框高；发出去框收矮，空出来的留着，新来的先填它：对话不动，末尾的角色自己让下去
        try await stage.say("先这样" + String(repeating: "\n", count: 6))
        let track = try await stage.trackFigure {
            round.says((15...18).map { "第\($0)拍。" }.joined(separator: "\n\n"))
            try await stage.arrive(round.takeOver(), running: round)
        }
        #expect(track.turnedBack < 4, "先往上跳开了一下")
        #expect(track.moved > 20, "框收矮的那一截没留住，整段对话沉了下去")
    }

    /// `held`：到了底手还搭着，或是甩过去、松手后惯性还没完
    @Test(arguments: [true, false]) func 翻回最底_还没停稳它又说一段_照样跟着最新(held: Bool) async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 24)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        try await stage.drag(300)
        try await stage.rest()
        round.says(25, length: 30)
        if held {
            try await stage.drag(-400) { try await stage.write(round.takeOver(), running: round) }
        } else {
            await stage.fling(-500)
            try await Task.sleep(for: .milliseconds(120))
            try await stage.write(round.takeOver(), running: round)
        }
        try await stage.rest()
        #expect(stage.shows("第25拍"), "停在半路")
        round.says(26)
        try await stage.arrive(round.takeOver(), running: round)
        #expect(stage.shows("第26拍"), "不再跟着最新")
    }
}

#if os(iOS)
extension ChatPlaceTests {
    @Test func 贴着最新时窗口变矮又变高_末尾都露在回复框上面() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 24)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        let window = stage.window.window, full = window.frame.height
        for height in [full - 200, full, full - 300, full] {
            window.frame.size.height = height
            try await stage.rest()
            #expect(stage.shows("第24拍"), "高 \(height) 时末尾被回复框盖住了")
        }
    }
}
#endif

#if os(macOS)
/// 只在 Mac 上抓到过的
extension ChatPlaceTests {
    @Test func 点下箭头滑到半路按住_停在那里_再点上箭头从眼前往上走() async throws {
        let stage = try await ChatStage(Talk(rounds: 30).messages)
        try await stage.tap(.previous)
        try await stage.rest()
        let line = try stage.asked().top
        for _ in 1...4 { await stage.fling(300) }
        try await stage.rest()
        try await stage.tap(.latest)
        try await Task.sleep(for: .milliseconds(150))
        await stage.window.touch()
        try await stage.rest()
        #expect(stage.window.step(.latest) != nil, "松手又接着滑走了")
        let track = try await stage.track(try stage.reading((1...30).flatMap { round in (1...10).map { "第\(round)轮第\($0)段。" } })) { try await stage.tap(.previous) }
        #expect(track.turnedBack < 44 && track.moved > 0, "↑ 往下走了")
        #expect(abs(try stage.asked().top - line) < 1.5, "↑ 没停在自己说的那句上")
    }
}
#else
/// 只在手机上抓到过的
extension ChatPlaceTests {
    @Test func 一条回答带很多图_滑到最底_末尾全露在回复框上面() async throws {
        // 这六张在 iPhone 的一栏里恰好挤成两行，窄一点点就要分成三行
        let pictures = try Pictures([(160, 240), (140, 220), (220, 160), (240, 220), (80, 100), (120, 200)])
        var talk = Talk(rounds: 3)
        talk.you("六张都发来")
        talk.reply("都在这：\n\n" + pictures.written)
        talk.you("六张都看到了")
        let stage = try await ChatStage(talk.messages), window = stage.window

        for _ in 1...3 { await stage.fling(-500) }
        try await stage.rest()
        let drawn = (1...6).compactMap { window.drawn("图\($0)") }, mine = try #require(window.drawn("六张都看到了"))
        #expect(drawn.count == 6 && drawn.allSatisfy { $0.maxY <= mine.minY }, "图盖在后面那句上")
        #expect(stage.shows("六张都看到了"), "末尾被回复框挡着")
    }

    @Test(arguments: [0.05, 0.15, 0.3]) func 甩着翻时点箭头_每点一下都到(wait: Double) async throws {
        let stage = try await ChatStage(Talk(rounds: 30).messages)
        try await stage.tap(.previous)
        try await stage.rest()
        let line = try stage.asked().top

        for _ in 1...2 { await stage.fling(300) }
        try await Task.sleep(for: .seconds(wait))
        try await stage.tap(.previous)
        try await stage.rest()
        #expect(abs(try stage.asked().top - line) < 1.5, "↑ 没停在自己说的那句上")

        for _ in 1...2 { await stage.fling(300) }
        try await Task.sleep(for: .seconds(wait))
        try await stage.tap(.latest)
        try await stage.rest()
        #expect(stage.window.step(.latest) == nil && stage.shows("第30轮说完了"), "↓ 没到最新")
    }

    @Test func 往回拨了一点点按着_它又说了几段_松手滑到最新_不是一下跳过去() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        let track = try await stage.track("第14拍") {
            try await stage.drag(20) {
                for beat in 15...18 { round.says(beat) }
                try await stage.arrive(round.takeOver(), running: round)
            }
        }
        #expect(stage.shows("第18拍"), "没跟到最新")
        #expect(track.leapt < abs(track.moved) / 3, "一帧里跳过去了")
    }

    @Test func 按着时它又说了几段_松手滑过去的路上再按一下_照样跟到最新() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        try await stage.drag(-20) {
            for beat in 15...18 { round.says(beat) }
            try await stage.arrive(round.takeOver(), running: round)
        }
        try await Task.sleep(for: .milliseconds(120))
        await stage.window.touch()
        try await stage.rest()
        #expect(stage.shows("第18拍"), "停在半路")
        round.says(19)
        try await stage.arrive(round.takeOver(), running: round)
        #expect(stage.shows("第19拍"), "不再跟着最新")
    }

    @Test func 它刚答完_字还在一行行出_从作品点回那张图_停在图上() async throws {
        let picture = try Pictures([(200, 200)])
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("画一张"), beats: 3)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        // 图在一条长回答的后半截：只认得那一条的话，停在它开头、正中都看不到图
        round.says([Talk.passages("前面", 20), picture.written, Talk.passages("后面", 6)].joined(separator: "\n\n"))
        try await stage.write([round.answer], running: nil)
        try await stage.tap("作品")
        try await stage.tap("回到对话里那一处")
        try await eventually("回到了对话") { stage.window.step(.previous) != nil }
        for _ in 1...2 {
            try await stage.rest()
            #expect(stage.shows("图1") && stage.window.drawn("图1").map { $0.minY > 0 } == true, "图不在眼前")
            try await Task.sleep(for: .seconds(1))
        }
    }

    @Test func 停在回答的第一句往下读_松手留在原处() async throws {
        var talk = Talk(rounds: 10)
        talk.ask(11, passages: 30)
        let stage = try await ChatStage(talk.messages)
        let track = try await stage.track("第11轮第4段。") { try await stage.drag(-160) }
        #expect(abs(track.moved + 160) < 8, "没留在松手的地方")
    }

    @Test func 没来新的_一点点往回拨_停在松手的地方_拨得走() async throws {
        let stage = try await ChatStage(Talk(rounds: 10).messages)
        for _ in 1...2 {
            let track = try await stage.track("第10轮说完了") { try await stage.drag(15) }
            #expect(track.leapt < 8, "一松手弹回去了")
        }
        #expect(stage.window.step(.latest) != nil, "拨了 30 点还算在最新处")
    }

    @Test func 刚点进在跑的会话_头一下往回拨_停在松手的地方() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        // 慢慢拨，拨着时上面正好又排开更早的几条
        let track = try await stage.track("第14拍") { await stage.window.swipe(35, over: .milliseconds(400)) {} }
        #expect(abs(track.moved - 35) < 8, "没来新的，松手又滑回去了")
    }

    @Test func 它正说着_一点点往回拨_松手滑下去不是跳下去_拨得走() async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 14)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        let track = try await stage.track("第14拍") {
            // 上一段还没滑到，又拨又来
            for beat in 15...18 {
                round.says(beat)
                try await stage.write(round.takeOver(), running: round)
                try await stage.drag(20)
            }
        }
        #expect(track.leapt < 40, "一帧里跳过去了")
        #expect(!stage.shows("第18拍"), "拨了又被拉回最新")
    }

    /// 点开末尾那一步的长输出：贴着最新，一边长一边跟着。`wait`：点开以后隔多久动手
    @Test(arguments: [0.0, 0.05]) func 末尾一块正展开时往回拖_跟着手走_松手留在原处(wait: Double) async throws {
        var talk = Talk(rounds: 10)
        var round = Round(talk.you("第11问"), beats: 3)
        round.does("长输出", lines: 39)
        let stage = try await ChatStage(talk.messages + round.takeOver(), running: round)
        for name in ["共 7 步", "长输出、1 秒"] {
            try await stage.tap(name)
            try await stage.rest()
            try await stage.tap(.latest)
            try await stage.rest()
        }
        let track = try await stage.track("第3拍。") {
            try await stage.tap("输出第1行")
            try await Task.sleep(for: .seconds(wait))
            // 赶在展开走完（0.28 秒）之前就停住、松手
            await stage.window.swipe(200, over: .milliseconds(80)) {}
        }
        #expect(abs(track.climbed - 200) < 10, "没跟着手走 200 点")
    }
}

/// 它说的话里写到的几张图，放在临时目录里
private final class Pictures {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let written: String

    init(_ sizes: [(width: Int, height: Int)]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = sizes.indices.map { [directory] in directory.appending(path: "\($0).png") }
        for (size, file) in zip(sizes, files) { try pngData(width: size.width, height: size.height).write(to: file) }
        written = files.enumerated().map { "![图\($0 + 1)](\($1.path))" }.joined(separator: "\n")
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
#endif
