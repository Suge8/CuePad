#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Testing

struct ErrorSummaryTests {
    /// 外面那层状态码说的常常不是真正的缘故（中转把登录失效、额度用完包成 502、429、500）：归类先认原话。原文都是本机与各家真实报过的
    @Test(arguments: [
        (#"502: {"code":null,"message":"Claude Code: Claude Code could not authenticate this account; sign in again in magpie","param":null,"type":"api_error"}"#, .login,
         "Claude Code: Claude Code could not authenticate this account; sign in again in magpie"),
        ("Claude Code: Login reached its time limit · Please run /login · sign in to this account again in magpie (502: you can retry your request)", .login, nil),
        (#"401 {"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"},"request_id":"req_1"}"#, .login, "invalid x-api-key"),
        (#"403 {"type":"error","error":{"type":"permission_error","message":"OAuth authentication is currently not allowed for this organization."}}"#, .login,
         "OAuth authentication is currently not allowed for this organization."),
        ("Provided authentication token is expired.", .login, nil),
        ("No API key for provider: xai", .login, nil),
        (#"429: {"code":null,"message":"Claude Code: You've hit your weekly limit · resets Nov 9 at 6am (Asia/Singapore)","param":null,"type":"rate_limit_error"}"#, .quota,
         "Claude Code: You've hit your weekly limit · resets Nov 9 at 6am (Asia/Singapore)"),
        ("Claude Code: You've reached your Fable limit. Run /usage-credits to continue or switch models with /model. (429: you can retry your request)", .quota, nil),
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified API usage limits. You will regain access on 2026-11-01 at 00:00 UTC."}}"#, .quota,
         "You have reached your specified API usage limits. You will regain access on 2026-11-01 at 00:00 UTC."),
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#, .quota,
         "Your credit balance is too low to access the Anthropic API."),
        (#"402 {"error":{"message":"Insufficient credits. Add more using https://openrouter.ai/settings/credits","code":402}}"#, .quota, "Insufficient credits. Add more using https://openrouter.ai/settings/credits"),
        ("API Error: 402 Insufficient account balance", .quota, nil),
        (#"401 {"error":{"message":"额度不足","type":"authentication_error"},"type":"error"}"#, .quota, "额度不足"),
        (#"429 {"type":"error","error":{"type":"rate_limit_error","message":"This request would exceed your account's rate limit. Please try again later."}}"#, .busy,
         "This request would exceed your account's rate limit. Please try again later."),
        (#"529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, .busy, "Overloaded"),
        ("502 <html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body></body>\r\n</html>", .busy, "502 Bad Gateway"),
        ("500 暂无可用账号（模型：gpt-5.5）", .busy, nil),
        (#"503 {"type":"error","error":{"type":"overloaded_error","message":"Authentication token signing is temporarily unavailable. Please try again."}}"#, .busy,
         "Authentication token signing is temporarily unavailable. Please try again."),
        ("Connection error.", .offline, nil),
        ("getaddrinfo ENOTFOUND api.anthropic.com", .offline, nil),
        (#"413 {"error":{"type":"request_too_large","message":"Request exceeds the maximum size"}}"#, .full, "Request exceeds the maximum size"),
        ("Codex error: Your input exceeds the context window of this model. Please adjust your input and try again.", .full, nil),
        ("API Error: 400 Unsupported model claude-sonnet-5-5", .model, nil),
        ("This content was flagged for possible cybersecurity risk. If this seems wrong, try rephrasing your request.", .refused, nil),
        (#"418 {"type":"error","error":{"type":"teapot","message":"short and stout"}}"#, .other, "short and stout"),
        ("ENOSPC: no space left on device, write", .other, nil),
    ] as [(String, Fault.Kind, String?)])
    func sortsRealErrorsByWhatTheySay(raw: String, kind: Fault.Kind, message: String?) {
        let summary = ErrorSummary(raw)
        #expect(summary.kind == kind)
        #expect(summary.message == message ?? raw)
    }

    /// 停在 2026-11-08 12:00 UTC
    @Test(arguments: [
        ("You've hit your weekly limit · resets Nov 9 at 6am (Asia/Singapore)", "2026-11-08T22:00:00Z"),
        ("You've hit your 5-hour limit · resets 5:10am (Asia/Singapore)", "2026-11-08T21:10:00Z"),
        ("You have hit your ChatGPT usage limit (pro plan). Try again in ~90 min.", "2026-11-08T13:30:00Z"),
        (#"{"error":{"type":"usage_limit_reached","message":"The usage limit has been reached","resets_at":1794157200}}"#, "2026-11-08T17:00:00Z"),
        ("You've reached your Fable limit. (out of its allowance: not asked again before 21:00 UTC+8)", "2026-11-08T13:00:00Z"),
        ("You have reached your specified API usage limits. You will regain access on 2026-12-01 at 00:00 UTC.", "2026-12-01T00:00:00Z"),
        ("The usage limit has been reached", nil),
    ] as [(String, String?)])
    func readsWhenTheQuotaComesBack(raw: String, expected: String?) throws {
        let stopped = try Date("2026-11-08T12:00:00Z", strategy: .iso8601)
        #expect(ErrorSummary(raw).fault(agent: .pi, model: nil, at: stopped).until == (try expected.map { try Date($0, strategy: .iso8601) }))
    }

    /// 提供方的报错到 Cue 手里的几种样子：Pi、OpenCode 的 "<状态码> <JSON>"，Claude Code 的 "API Error: <状态码> <JSON>"，
    /// Codex 的 "unexpected status <状态码> …: <JSON>"，只有那句话的（OpenCode、dsh）
    private static func forms(_ status: Int, _ reason: String, _ body: String) -> [String] {
        ["\(status) \(body)", "API Error: \(status) \(body)", "unexpected status \(status) \(reason): \(body)", body]
    }

    private static func openAI(_ message: String, code: String) -> String {
        #"{"error":{"message":"\#(message)","type":"invalid_request_error","param":null,"code":"\#(code)"}}"#
    }

    /// 只有提供方或 Agent 说这个模型不存在、找不到、用不了，才改回他选的模型（原文出处在每行的注释）
    @Test(arguments: [
        // 点了模型名、其实是强度、参数、输出上限、上下文的错：不改模型
        // OpenAI 强度取值（CherryHQ/cherry-studio#10430）
        forms(400, "Bad Request", openAI("Unsupported value: 'minimal' is not supported with the 'gpt-5-codex' model. Supported values are: 'low', 'medium', and 'high'.", code: "unsupported_value"))
            .map { ($0, "openai/gpt-5-codex", false) },
        // xAI 参数（BerriAI/litellm#16204）
        forms(400, "Bad Request", #"{"code":"Client specified an invalid argument","error":"Model grok-4-fast-reasoning does not support parameter reasoningEffort."}"#)
            .map { ($0, "xai/grok-4-fast-reasoning", false) },
        // Anthropic 输出上限（anthropic-sdk-typescript#711）
        forms(400, "Bad Request", #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: 200000 > 8192, which is the maximum allowed number of output tokens for claude-3-5-sonnet-20241022"}}"#)
            .map { ($0, "anthropic/claude-3-5-sonnet-20241022", false) },
        // Claude Code 自己发超了输出上限（anthropics/claude-code#24455），设置是 opus
        [(#"API Error: 400 {"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: 250001 > 128000, which is the maximum allowed number of output tokens for claude-opus-4-6"}}"#, "opus", false)],
        // LiteLLM 上下文超长（BerriAI/litellm#31178）
        forms(400, "Bad Request", openAI("litellm.ContextWindowExceededError: litellm.BadRequestError: ContextWindowExceededError: Hosted_vllmException - This model's maximum context length is 28384 tokens. Received Model Group=qwen3-vl-embedding-8b", code: "400"))
            .map { ($0, "litellm/qwen3-vl-embedding-8b", false) },
        // 不点名、不是模型不存在（Roo-Code#6868）；点了名的限流与额度（codex 源码、Google 论坛）
        forms(400, "Bad Request", openAI("Your organization must be verified to stream this model.", code: "unsupported_value")).map { ($0, "openai/o3", false) },
        forms(429, "Too Many Requests", openAI("Rate limit reached for gpt-5.1 in organization org-AAA on tokens per min (TPM): Limit 30000.", code: "rate_limit_exceeded"))
            .map { ($0, "gpt-5.1", false) },
        forms(429, "Too Many Requests", #"{"error":{"code":429,"message":"You exceeded your current quota, please check your plan and billing details. Quota exceeded for metric: , limit: 0, model: gemini-2.0-flash","status":"RESOURCE_EXHAUSTED"}}"#)
            .map { ($0, "google/gemini-2.0-flash", false) },
        // 真不认的：改回
        // Claude Code 就地换（set_model 的两种原话）、回合里
        [("Model 'claude-opus-9' not found", "claude-opus-9", true), ("Model 'claude-opus-9' isn't available for your account", "claude-opus-9", true),
         ("There's an issue with the selected model (no-such-model). It may not exist or you may not have access to it. Run /model to pick a different model.", "no-such-model", true)],
        // Codex 用 ChatGPT 账号（实测）
        [("The 'gpt-5.5' model is not supported when using Codex with a ChatGPT account.", "gpt-5.5", true),
         (#"unexpected status 400 Bad Request: {"detail":"The 'gpt-5.5' model is not supported when using Codex with a ChatGPT account."}"#, "gpt-5.5", true)],
        // Pi 起不来（实测）、Anthropic 官方 404、DeepSeek 兼容网关 400
        [(#"退出码 1：Error: Model "nosuchprovider/x" not found. Use --list-models to see available models."#, "nosuchprovider/x", true),
         (#"API Error: 404 {"type":"error","error":{"type":"not_found_error","message":"model: claude-nope"}}"#, "claude-nope", true),
         (#"API Error: 400 {"error":{"message":"The supported API model names are deepseek-chat or deepseek-reasoner, but you passed deepseek-x.","type":"invalid_request_error"}}"#, "deepseek-x", true)],
        // DeepSeek 官方不点名的模型不存在（inferenceapis.com、pyvideotrans 论坛转述）
        forms(400, "Bad Request", openAI("Model Not Exist", code: "invalid_request_error")).map { ($0, "deepseek-official/deepseek-chat", true) },
        // OpenRouter 这个模型对这个账号没有可用通道（openclaw#61411、goose#13027）：只给原文的 OpenCode、dsh 也认
        forms(404, "Not Found", #"{"error":{"message":"No endpoints found for deepseek/deepseek-r1:free.","code":404}}"#)
            .map { ($0, "openrouter/deepseek/deepseek-r1:free", true) },
        // 按能力筛掉、不点名的（aider#2444）：不是这个模型的事
        forms(404, "Not Found", #"{"error":{"message":"No endpoints found for this model.","code":404}}"#).map { ($0, "openrouter/deepseek/deepseek-r1:free", false) },
        // 不点名的模型不在（Fireworks）；冒号后点的是别的模型（构造：网关上没有辅助模型）、点的正是他选的
        forms(404, "Not Found", #"{"error":{"message":"Model not found, inaccessible, and/or not deployed","code":404}}"#).map { ($0, "fireworks/llama-v3p1-8b", true) },
        forms(404, "Not Found", #"{"error":{"message":"Model not found: claude-3-5-haiku-20241022","code":404}}"#).map { ($0, "openai/gpt-5", false) },
        forms(404, "Not Found", #"{"error":{"message":"Model not found: gpt-5","code":404}}"#).map { ($0, "openai/gpt-5", true) },
        // OpenAI 式 404 模型不存在
        forms(404, "Not Found", openAI("The model `gpt-9` does not exist or you do not have access to it.", code: "model_not_found")).map { ($0, "openai/gpt-9", true) },
    ].flatMap { $0 } as [(String, String, Bool)])
    func refusesOnlyWhenTheModelItselfIsUnusable(raw: String, model: String, refused: Bool) {
        #expect(ErrorSummary(raw).refuses(model: model) == refused)
    }
}
#endif
