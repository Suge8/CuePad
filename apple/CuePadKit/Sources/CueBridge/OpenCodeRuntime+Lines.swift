#if os(macOS)
import CueStore
import Foundation

/// 写一行字（`OneLiner`）：服务自带的无状态生成，不开会话、什么都不存。它按服务的全局配置找模型，只写在项目配置里的提供方用不了，那次照没写成算。
/// 没点名模型时在会话此刻用的那个提供方里挑最便宜的收费模型；会话用的本来就没有价，就用它。
extension OpenCodeRuntime {
    public func writesLines(_ id: Session.ID) -> Bool { connection?.ready == true }

    public func write(_ line: OneLiner, from text: String, by writer: LineWriter, in id: Session.ID) async throws -> String {
        let (connection, tracked, _) = try await live(id)
        let client = connection.client
        // 它生成时按自己的配置目录找模型，表也是问到这个目录才加载：没加载完就请它写，会答没有这个模型（2.4.1、2.6.7 实测）
        let models = try await client.loadedModels(directory: paths.home(of: .opencode).path, timing: timing)
        let using = try await self.model(tracked.info.model.map { ModelKey(provider: $0.providerID, id: $0.id) }, in: tracked.directory, client)
        let current = models.first { $0.key == using?.key }
        guard let model = models.first(where: { $0.key == writer.model }) ?? current.map({ Self.cheapest(like: $0, in: models) }) else {
            throw BridgeError.unknownModel(.opencode)
        }
        let request = Generate(prompt: line.prompt(text), model: model.ref(model.variant(for: writer.thinking)))
        return try await withDeadline(line.budget, timing: timing, orThrow: BridgeError.rejected("failed: timeout")) {
            let data = try await client.call("POST", "/api/experimental/generate/text", body: request)
            return try JSONDecoder().decode(OpenCodeData<Generated>.self, from: data).data.text
        }
    }

    private static func cheapest(like current: OpenCodeModel, in models: [OpenCodeModel]) -> OpenCodeModel {
        guard current.price > 0 else { return current }
        let paid = models.filter { $0.providerID == current.providerID && $0.price > 0 }
        return paid.min { $0.price < $1.price } ?? current
    }

    private struct Generate: Encodable { var prompt: String; var model: OpenCodeModelRef }
    private struct Generated: Decodable { var text: String }
}
#endif
