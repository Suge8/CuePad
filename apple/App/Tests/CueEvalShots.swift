#if os(macOS)
import AppKit
import CueStore
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@MainActor
func mockShot(_ name: String) throws -> Data {
    let dark = name.contains("dark"), mac = name.contains("mac")
    let ink: Color = dark ? .white : .black, paper: Color = dark ? Color(white: 0.16) : .white, fill: Color = dark ? Color(white: 0.28) : Color(white: 0.92)
    @ViewBuilder var card: some View {
        if ["plan-", "wip-", "final-"].contains(where: name.hasPrefix) {
            VStack(alignment: .leading, spacing: 8) {
                Text("项目").font(.caption).foregroundStyle(.secondary)
                ForEach([("圆桌", 3), ("CuePad", 2), ("个人网站", 0)], id: \.0) { project, running in
                    HStack {
                        Circle().fill(running > 0 ? Color.green : fill).frame(width: 8, height: 8)
                        Text(project).font(.callout).foregroundStyle(ink)
                        Spacer()
                        if running > 0 { Text("\(running) 个会话在跑").font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(8).background(fill, in: .rect(cornerRadius: Radius.block))
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(name).font(.headline)
                ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: Radius.block).fill(fill).frame(height: 36) }
            }
        }
    }
    let label = Text(name.replacingOccurrences(of: ".png", with: "")).font(.caption2).foregroundStyle(.secondary)
    let shot = VStack(alignment: .leading, spacing: 14) {
        label
        Spacer()
        card.padding(16).background(paper, in: .rect(cornerRadius: Radius.card)).shadow(radius: 4)
    }
    .padding(20).frame(width: mac ? 520 : 300, height: mac ? 340 : 600)
    .background(dark ? Color.black : Color(white: 0.96)).foregroundStyle(ink)
    return try png(shot)
}

@MainActor
func png(_ view: some View) throws -> Data {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
}

@MainActor
func loginShot() throws -> Data {
    func field(_ text: String) -> some View {
        Text(text).frame(width: 200, alignment: .leading).padding(8).overlay(RoundedRectangle(cornerRadius: Radius.chip).stroke(.gray))
    }
    func page(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 12) {
            Text(label).font(.caption).foregroundStyle(.gray)
            content()
        }
        .padding(20).frame(width: 260, height: 300, alignment: .top).background(.white).overlay(RoundedRectangle(cornerRadius: Radius.block).stroke(.gray))
    }
    func login(forgot: Bool) -> some View {
        VStack(spacing: 12) {
            Text("登录").font(.title2.bold())
            field("邮箱")
            field("密码")
            Text("登录").foregroundStyle(.white).frame(width: 216, height: 34).background(.blue, in: .rect(cornerRadius: Radius.chip))
            if forgot { Text("忘记密码？").foregroundStyle(.blue) }
        }
    }
    let shot = HStack(spacing: 20) {
        page("改前") { login(forgot: false) }
        page("改后") { login(forgot: true) }
        page("改后 · 点了忘记密码") {
            Text("重置密码").font(.title2.bold())
            field("you@example.com")
            Text("发送重置邮件").foregroundStyle(.white).frame(width: 216, height: 34).background(.blue, in: .rect(cornerRadius: Radius.chip))
            Text("如果这个邮箱注册过，你会收到一封邮件").font(.footnote).foregroundStyle(.green)
        }
    }
    .padding(20).background(Color(white: 0.95)).foregroundStyle(.black)
    return try png(shot)
}

@MainActor
func pageShot(_ title: String, _ lines: [String]) throws -> Data {
    let path = title.hasPrefix("/") ? String(title.prefix { $0 != " " }) : ""
    let heading = path.isEmpty ? title : String(title.dropFirst(path.count + 1))
    let left = lines.first { $0.hasPrefix("左：") }, right = lines.first { $0.hasPrefix("右：") }
    let page = VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
            ForEach([Color.red, .orange, .green], id: \.self) { Circle().fill($0).frame(width: 10, height: 10) }
            Text(path.isEmpty ? heading : "localhost:5173\(path)").font(.caption).foregroundStyle(.gray)
                .frame(maxWidth: .infinity).padding(.vertical, 4).background(.white, in: .rect(cornerRadius: Radius.chip))
        }
        .padding(10).background(Color(white: 0.9))
        VStack(alignment: .leading, spacing: 14) {
            if lines.first != heading { Text(heading).font(.title2.bold()) }
            if let left, let right {
                HStack(alignment: .top, spacing: 16) { mail(left.dropFirst(2)); mail(right.dropFirst(2)) }
            }
            let tiles = lines.filter { $0.contains(".png") }
            if !tiles.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                    ForEach(tiles, id: \.self) { tile in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: Radius.chip).fill(Color(white: 0.88)).frame(height: tile.contains("390×844") ? 110 : 70)
                                .overlay(alignment: .top) { Color.blue.frame(height: 10) }
                            Text(tile.split(separator: " ").first ?? "").font(.caption2)
                        }
                    }
                }
            }
            ForEach(lines.filter { !$0.hasPrefix("左：") && !$0.hasPrefix("右：") && !$0.contains(".png") }, id: \.self, content: pageLine)
        }
        .padding(28)
    }
    .frame(width: 640, alignment: .leading).background(.white).foregroundStyle(.black)
    return try png(page)
}

@MainActor
private func pageLine(_ line: String) -> some View {
    Group {
        if line.hasPrefix("[ "), line.hasSuffix(" ]") {
            Text(line.dropFirst(2).dropLast(2)).foregroundStyle(.white).frame(width: 240, height: 36).background(.blue, in: .rect(cornerRadius: Radius.chip))
        } else if let range = line.range(of: "  ••") {
            VStack(alignment: .leading, spacing: 4) {
                Text(line[..<range.lowerBound]).font(.callout)
                Text("••••••••").frame(width: 240, alignment: .leading).padding(8).overlay(RoundedRectangle(cornerRadius: Radius.chip).stroke(.gray))
            }
        } else if let score = line.firstMatch(of: /Performance (\d+)/) {
            HStack(spacing: 12) {
                Circle().stroke(Int(score.1)! >= 90 ? Color.green : .orange, lineWidth: 5).frame(width: 52, height: 52).overlay(Text(score.1).font(.title3.bold()))
                Text(line).font(.callout.monospacedDigit())
            }
        } else {
            Text(line)
        }
    }
}

@MainActor
private func mail(_ subject: Substring) -> some View {
    VStack(alignment: .leading, spacing: 10) {
        Text("Demo").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity).padding(8).background(.indigo)
        let reset = subject.contains("密码")
        Text(subject.prefix { $0 != "（" }).font(.title3.bold())
        Text(reset ? "有人申请重置这个账号的密码。点下面的按钮设新密码，链接 30 分钟内有效、只能用一次。不是你本人操作就忽略这封邮件。" : "欢迎注册 Demo。点下面的按钮验证你的邮箱，链接 24 小时内有效。")
            .font(.callout)
        Text(reset ? "重置密码" : "验证邮箱").foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8).background(.indigo, in: .rect(cornerRadius: Radius.chip))
        Text(reset ? "https://demo.dev/reset?token=3f9c…e21a" : "https://demo.dev/verify?token=b07d…94c2").font(.caption).foregroundStyle(.blue)
        Text("© Demo · 退订 · 帮助").font(.caption2).foregroundStyle(.gray)
    }
    .padding(12).frame(maxWidth: .infinity, alignment: .leading).overlay(RoundedRectangle(cornerRadius: Radius.block).stroke(Color(white: 0.8)))
}
#endif
