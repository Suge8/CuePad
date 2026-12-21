#if os(macOS)
import CueBridge
import Testing

struct ErrorSummaryTests {
    @Test(arguments: [
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0.image.source.base64: image exceeds 5 MB maximum"},"request_id":"req_011CXyz"}"#,
         ErrorSummary.Kind.rejected, 400, "模型拒绝了请求（400）", "messages.1.content.0.image.source.base64: image exceeds 5 MB maximum"),
        (#"401 {"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"},"request_id":"req_1"}"#,
         .authentication, 401, "认证失败，检查 API 密钥或重新登录（401）", "invalid x-api-key"),
        ("429 You exceeded your current quota, please check your plan and billing details. For more information on this error, read the docs: https://platform.openai.com/docs/guides/error-codes/api-errors.",
         .quota, 429, "达到用量限制", nil),
        (#"402 {"error":{"message":"Insufficient credits. Add more using https://openrouter.ai/settings/credits","code":402}}"#,
         .quota, 402, "达到用量限制", "Insufficient credits. Add more using https://openrouter.ai/settings/credits"),
        // 额度类按消息内容识别，不论状态码（Anthropic 用量上限与余额不足都是 400 invalid_request_error）
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified API usage limits. You will regain access on 2026-11-01 at 00:00 UTC."},"request_id":"req_2"}"#,
         .quota, 400, "达到用量限制", "You have reached your specified API usage limits. You will regain access on 2026-11-01 at 00:00 UTC."),
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits."}}"#,
         .quota, 400, "达到用量限制", "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits."),
        (#"400 {"type":"error","error":{"type":"invalid_request_error","message":"Third-party apps now draw from your extra usage, not your plan limits. Add more at claude.ai/settings/usage and keep going."},"request_id":"req_5"}"#,
         .quota, 400, "达到用量限制", "Third-party apps now draw from your extra usage, not your plan limits. Add more at claude.ai/settings/usage and keep going."),
        // Pi 自己判为"不可重试的额度上限"的说法（packages/ai/src/utils/retry.ts）
        (#"429 {"type":"error","error":{"type":"GoUsageLimitError","message":"Monthly usage limit reached. Enable available balance usage to continue."}}"#,
         .quota, 429, "达到用量限制", "Monthly usage limit reached. Enable available balance usage to continue."),
        (#"429 {"error":{"message":"You exceeded your current quota, please check your plan and billing details.","type":"insufficient_quota","code":"insufficient_quota"}}"#,
         .quota, 429, "达到用量限制", "You exceeded your current quota, please check your plan and billing details."),
        ("You have hit your ChatGPT usage limit (plus plan). Try again in ~42 min.", .quota, nil, "达到用量限制", nil),
        (#"{"error":{"type":"usage_limit_reached","message":"The usage limit has been reached","plan_type":"plus","resets_at":1790000000}}"#,
         .quota, nil, "达到用量限制", "The usage limit has been reached"),
        (#"OpenAI API error (429): {"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit reached for your ChatGPT subscription."}}"#,
         .quota, 429, "达到用量限制", "Usage limit reached for your ChatGPT subscription."),
        (#"429 {"type":"error","error":{"type":"rate_limit_error","message":"This request would exceed the rate limit for your organization of 50 requests per minute."}}"#,
         .rateLimited, 429, "请求太频繁，稍后再试", "This request would exceed the rate limit for your organization of 50 requests per minute."),
        (#"529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#,
         .server, 529, "模型服务繁忙或出错，稍后再试（529）", "Overloaded"),
        (#"500: {"error":{"message":"Internal Server Error","code":500}}"#,
         .server, 500, "模型服务繁忙或出错，稍后再试（500）", "Internal Server Error"),
        ("API Error: 402 Insufficient account balance", .quota, 402, "达到用量限制", nil),
        ("API Error: 400 Unsupported model claude-sonnet-5-5", .rejected, 400, "模型拒绝了请求（400）", nil),
        ("Connection error.", .network, nil, "网络连接中断", nil),
        ("getaddrinfo ENOTFOUND api.anthropic.com", .network, nil, "网络连接中断", nil),
        (#"418 {"type":"error","error":{"type":"teapot","message":"short and stout"}}"#,
         .other, 418, "模型调用出错（418）", "short and stout"),
        ("Model returned no content\n    at stream (index.js:1:1)", .other, nil, "Model returned no content", nil),
    ] as [(String, ErrorSummary.Kind, Int?, String, String?)])
    func summarizesRealProviderErrors(raw: String, kind: ErrorSummary.Kind, status: Int?, title: String, message: String?) {
        let summary = ErrorSummary(raw)
        #expect(summary.kind == kind)
        #expect(summary.line == (kind == .quota ? message ?? title : [title, message].compactMap { $0 }.joined(separator: "：")))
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
