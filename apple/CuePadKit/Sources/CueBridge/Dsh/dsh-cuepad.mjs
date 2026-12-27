// CuePad 随包的 dsh 插件（`--patch` 叠在 `--profile acp` 上，不装进用户的 profile），把 dsh-acp 补成 CuePad 的 ACP 驱动用的标准样子。
//
// 标准输入输出归 ACP：插件接管 dsh-acp 的传输（它的 `config.stream`），进出的每一行都经过这里，出去的按产生的先后写出。
// dsh-acp 没有、这里补上的标准部分：
//   - 正在说的话：dsh-acp 只在一段话说完时发整段 `agent_message_chunk`；这里把模型的逐字增量发成同样的 `agent_message_chunk`，
//     随后那条整段的（与增量拼起来相同）不再发
//   - 斜杠命令：会话开好（`session/new`、`session/load` 的回应）后发 `available_commands_update`；`/` 开头、命令名认得的 `session/prompt`
//     由这里执行（`ctx.commands`）并回它，不交给 dsh-acp。命令叫起来的活（/plan 带的话、/goal 一轮接一轮地做、派出的子代理）都歇下了才回，
//     没做成的（命令回错误、模型出错、目标做不下去）回错误；`session/cancel` 连命令带那些活一起停
//   - `session/load`：dsh-acp 只有 `session/resume`（不重放历史），改名转给它
//   - 模型选项的值：dsh-acp 的是 `["提供方","模型"]` 的 JSON 原文，进出都换成 CuePad 的写法 `提供方/模型`
// 标准没有的，CuePad 的扩展方法（`ACPDialect`）：
//   `_cuepad/steer`  {sessionId, text, images?[{mimeType, data}]} → {messageId}：插进在跑的这一轮，下一步就读到；歇着时回错误码 -32001，该走 session/prompt。
//     它被一轮收下（`agent/inbox/claimed`）时发通知 `_cuepad/claimed` {sessionId, messageId}：可能先于这个回应到
//   `_cuepad/rename` {sessionId, name}
// 插件发给 CuePad 的请求（CuePad 回了才接着做）：
//   `_cuepad/ask_user_question` {sessionId, questions}：`ask_user_question` 工具要你回答（dsh 的 `AskUserQuestionItem`，托管会话才插这个工具）；
//   回 {answers} 交给它，回 {cancelled: true}（这一轮停下、没答就作废）这次提问失败。dsh 自己收回（停下这一轮）时不再等回应
// CuePad 送进去的话带投送请求 id（`session/prompt` 的 `_meta.cuepadDelivery`）：这句话进收件箱时往会话记录里先记一条
// `plugin:cuepad/delivery` {message, delivery}，随后的 `user/message` 按 message id 认（`DshHistory`）。
// config.prompt：给了就是 Cue 的大脑，整份替换系统提示（文件路径，原样不插值）。
// config.brief：托管会话的指引（`SessionBrief`），原样接在系统提示末尾（排在 dsh 自己的各段之后，它们止于 10200）。
// 环境 CUEPAD_MODEL（`提供方/模型`）：新会话用它；没给用 acp profile 的缺省模型（`agent-default-model`，dsh-acp 自己写死的那个不用）。
// dsh-acp 只在握手时按这个模型判定收不收图（`promptCapabilities.image`），之后换到能看图的模型也不改。
// 环境 CUEPAD_PROBE=1：不答 ACP，等模型清单就绪后写一行 {"cuepadProbe": {model, models}} 并退出（`DshRuntime.facts.probe`）。
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { StringDecoder } from "node:string_decoder";

export const name = "cuepad";
export const inject = ["agents", "commands", "llm", "systemPrompt", "agentDefaultModel", "acpAppStartup"];

const prefix = "_cuepad/";
const askPrefix = "cuepad-ask-";
const efforts = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

export async function apply(ctx, config = {}) {
  if (config.prompt) {
    const text = readFileSync(config.prompt, "utf8");
    ctx.effect(() => ctx.systemPrompt.section({ name: "cuepad:cue", order: 0, text, interpolate: false, complete: true }));
  }
  if (config.brief) {
    ctx.effect(() => ctx.systemPrompt.section({ name: "cuepad:brief", order: 10300, text: config.brief, interpolate: false }));
  }
  const send = (message) => process.stdout.write(JSON.stringify(message) + "\n");
  const update = (sessionId, update) => send({ jsonrpc: "2.0", method: "session/update", params: { sessionId, update } });
  let toAcp;
  const readable = new ReadableStream({ start: (controller) => { toAcp = controller; } });
  if (process.env.CUEPAD_PROBE === "1") {
    // dsh-acp 等着这个服务：不给它就算启动失败。探测时它收不到任何消息
    ctx.provide("cuepadAcp", { stream: { readable, writable: new WritableStream({ write: send }) }, ...route(ctx) });
    return void probe(ctx);
  }

  const { appendPluginRecord } = await ctx.loader.internal.import("@deepseek-ai/dsh-session", ctx.baseUrl, {});
  const record = (session, message, delivery) => appendPluginRecord(session, "plugin:cuepad/delivery", { message, delivery });
  const streamed = new Map(), deliveries = new Map();
  /** 发出去的请求里认会话开好的回应：请求 id → 会话 id（`session/load` 的请求里就有） */
  const opening = new Map();
  const asking = new Map();
  ctx.on("user-questions/request", (request, next) => {
    if (request.agent === undefined) return next();
    const id = askPrefix + randomUUID();
    return new Promise((resolve, reject) => {
      asking.set(id, { resolve, reject });
      request.signal?.addEventListener("abort", () => { asking.delete(id); reject(request.signal.reason); }, { once: true });
      send({ jsonrpc: "2.0", id, method: `${prefix}ask_user_question`, params: { sessionId: request.agent.session.id, questions: request.questions } });
    });
  });

  const fromAcp = (message) => {
    if (message.result?.configOptions) message = { ...message, result: { ...message.result, configOptions: rewriteModels(message.result.configOptions) } };
    const u = message.params?.update;
    if (u?.configOptions) message = { ...message, params: { ...message.params, update: { ...u, configOptions: rewriteModels(u.configOptions) } } };
    if (message.method === "session/update" && u?.sessionUpdate === "agent_message_chunk" && typeof u.content?.text === "string") {
      const pending = streamed.get(message.params.sessionId) ?? "";
      if (pending.startsWith(u.content.text)) return void streamed.set(message.params.sessionId, pending.slice(u.content.text.length));
      streamed.delete(message.params.sessionId);
    }
    send(message);
    if (!("method" in message) && opening.has(message.id)) {
      const sessionId = message.result?.sessionId ?? opening.get(message.id);
      opening.delete(message.id);
      const agent = sessionId && ctx.agents.get(sessionId);
      if (agent) update(sessionId, { sessionUpdate: "available_commands_update", availableCommands: commands(ctx, agent) });
    }
  };
  ctx.provide("cuepadAcp", { stream: { readable, writable: new WritableStream({ write: fromAcp }) }, ...route(ctx) });

  ctx.on("agent/assistant-stream", ({ agent, frame }) => {
    if (frame.type !== "chunk" || frame.chunk.type !== "text-delta") return;
    const sessionId = agent.session.id;
    streamed.set(sessionId, (streamed.get(sessionId) ?? "") + frame.chunk.text);
    update(sessionId, { sessionUpdate: "agent_message_chunk", content: { type: "text", text: frame.chunk.text } });
  });
  ctx.on("agent/inbox/claimed", ({ agent, message }) => {
    if (!steered.delete(message.id)) return;
    send({ jsonrpc: "2.0", method: `${prefix}claimed`, params: { sessionId: agent.session.id, messageId: message.id } });
  });
  ctx.on("agent/inbox/inserted", ({ agent, message }) => {
    const delivery = deliveries.get(agent.session.id);
    if (delivery === undefined || message.source?.kind !== "user") return;
    deliveries.delete(agent.session.id);
    record(agent.session, message.id, delivery);
  });

  /** 在办的命令：会话 id → 停下它 */
  const executing = new Map();
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }
  /** 收到命令当场登记怎么停它，再交回执行它的：停止可能和命令一起读进来。 */
  const execute = (agent, line) => {
    const { session } = agent, stop = new AbortController(), stopped = Promise.withResolvers(), children = [];
    let end;
    const watching = [
      ctx.on("session/event", (from, event) => { if (from === session && event.type === "turn/end") end = event.data.reason; }),
      agent.ctx.on("subagent/start", ({ id }) => { children.push(id); }),
      // 停下以后一步都不再迈，不管谁叫醒它：收子代理时，它们各会给它留一句“被停下了”
      ctx.on("agent/pre-step", (step, next) => (step.agent === agent && stop.signal.aborted ? { kind: "reject" } : next())),
    ];
    executing.set(session.id, () => {
      stop.abort();
      ctx.get("goals")?.disarm(agent);
      agent.cancel({ kind: "user" });
      stopped.resolve();
    });
    const carryOut = async () => {
      const { result } = await ctx.commands.execute(agent, line, [], stop.signal);
      if (result.kind === "error") throw failure(result.text, internal);
      const pursued = pursuing(ctx, agent);
      do {
        await agent.whenIdle();
        const joined = await Promise.race([ctx.get("subagents")?.waitForChildren(agent), stopped.promise]);
        // 两轮之间歇着，目标还在自动往下做：等下一轮开始
        if (!joined && agent.status === "idle" && pursuing(ctx, agent)) await Promise.race([changed.promise, stopped.promise]);
      } while (!stop.signal.aborted && (agent.status === "running" || pursuing(ctx, agent)));
      if (end?.kind === "error") throw failure(`turn failed: ${end.error.message}`, internal);
      const blocked = pursued && ctx.get("goals").get(agent)?.blockedReason;
      if (blocked) throw failure(blocked.message, internal);
    };
    return async () => {
      try {
        await carryOut().catch((error) => { if (!stop.signal.aborted) throw error; });
        if (!stop.signal.aborted) return { stopReason: "end_turn" };
        await agent.whenIdle();
        // 只收这次派出的。`drainDescendants` 收完，这个会话直到关掉都不能再派
        await ctx.get("subagents")?.drainChildren(agent, children);
        await agent.whenIdle();
        return { stopReason: "cancelled" };
      } finally {
        for (const unwatch of watching) unwatch();
        executing.delete(session.id);
      }
    };
  };

  const steered = new Set();
  const methods = extensions(ctx, steered);
  const toAgent = (message) => {
    if (typeof message.method === "string" && message.method.startsWith(prefix)) return answer(message, () => methods[message.method.slice(prefix.length)], send);
    // 插件自己发出的请求的回应不交给 dsh-acp（已收回的提问也是）
    if (message.method === undefined && String(message.id).startsWith(askPrefix)) {
      const asked = asking.get(message.id);
      asking.delete(message.id);
      if (message.result?.answers) asked?.resolve({ answers: message.result.answers });
      else asked?.reject(failure("the user did not answer"));
      return;
    }
    const params = message.params ?? {};
    switch (message.method) {
      case "session/new":
        opening.set(message.id, undefined);
        break;
      case "session/set_config_option":
        if (params.configId === "model") message = { ...message, params: { ...params, value: modelValue(params.value) } };
        break;
      case "session/load":
        opening.set(message.id, params.sessionId);
        message = { ...message, method: "session/resume" };
        break;
      case "session/prompt": {
        const agent = ctx.agents.get(params.sessionId);
        const line = params.prompt?.length === 1 && params.prompt[0].type === "text" ? params.prompt[0].text : "";
        const name = line.startsWith("/") ? line.slice(1).split(/\s/, 1)[0] : undefined;
        if (agent && name && commands(ctx, agent).some((c) => c.name === name)) return answer(message, () => execute(agent, line), send);
        if (params._meta?.cuepadDelivery) deliveries.set(params.sessionId, params._meta.cuepadDelivery);
        break;
      }
      case "session/cancel":
        executing.get(params.sessionId)?.();
        break;
    }
    toAcp.enqueue(message);
  };
  const decoder = new StringDecoder("utf8");
  let buffer = "";
  process.stdin.on("data", (chunk) => {
    buffer += decoder.write(chunk);
    let end;
    while ((end = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, end);
      buffer = buffer.slice(end + 1);
      if (line.trim() === "") continue;
      let message;
      try { message = JSON.parse(line); } catch { continue; }
      toAgent(message);
    }
  });
  process.stdin.on("end", () => toAcp.close());
}

function route(ctx) {
  const chosen = process.env.CUEPAD_MODEL;
  if (!chosen) return ctx.agentDefaultModel.currentSelection();
  const slash = chosen.indexOf("/");
  return { provider: chosen.slice(0, slash), model: chosen.slice(slash + 1) };
}

function commands(ctx, agent) {
  return ctx.commands.list(agent).map((c) => ({ name: c.name, description: c.description ?? "", ...(c.input?.hint ? { input: { hint: c.input.hint } } : {}) }));
}

/** 目标在自动一轮接一轮地做（`goal-round-driver`） */
function pursuing(ctx, agent) {
  const goal = ctx.get("goals")?.get(agent);
  return goal?.phase === "active" && goal.activation === "armed";
}

function extensions(ctx, steered) {
  const agent = (sessionId) => {
    const found = ctx.agents.get(sessionId);
    if (!found) throw failure(`unknown session ${sessionId}`);
    return found;
  };
  return {
    async steer({ sessionId, text, images = [] }) {
      const target = agent(sessionId);
      if (target.status !== "running") throw failure("the session is idle: send it as a prompt", idle);
      const refs = images.length === 0 ? [] : await ctx.get("attachments").saveImages(
        images.map((image) => ({ mediaType: image.mimeType, data: Buffer.from(image.data, "base64") })));
      const content = [...(text ? [{ type: "text", text }] : []), ...refs.map((attachment) => ({ type: "image", attachment }))];
      const message = Object.freeze({ id: randomUUID(), role: "user", content, source: { kind: "user" } });
      steered.add(message.id);
      target.steer(message);
      return { messageId: message.id };
    },
    async rename({ sessionId, name }) {
      await ctx.get("sessionTitle").rename(agent(sessionId).session, name);
      return {};
    },
  };
}

/** 插件自己答的请求（通知不回）：`handler()` 给出处理函数，没有就是"没有这个方法"。 */
function answer(message, handler, send) {
  const reply = (body) => { if ("id" in message) send({ jsonrpc: "2.0", id: message.id, ...body }); };
  const method = handler();
  if (!method) return reply({ error: { code: -32601, message: `"Method not found": ${message.method}` } });
  Promise.resolve().then(() => method(message.params ?? {})).then(
    (result) => reply({ result }),
    (error) => reply({ error: { code: error?.code ?? -32603, message: String(error?.message ?? error) } }));
}

/** `_cuepad/steer` 遇上歇着的会话（`DshDialect.idle`） */
const idle = -32001;
/** 没做成（JSON-RPC 的 internal error，同 dsh-acp） */
const internal = -32603;

function failure(message, code = -32000) {
  return Object.assign(new Error(message), { code });
}

/** dsh-acp 的模型选项值是 `["提供方","模型"]` 的 JSON 原文；对 CuePad 写成 `提供方/模型`（`AgentKind.modelRef`）。 */
const modelRef = (value) => {
  try { const [provider, model] = JSON.parse(value); return `${provider}/${model}`; } catch { return value; }
};
const modelValue = (ref) => {
  const slash = ref.indexOf("/");
  return slash < 0 ? ref : JSON.stringify([ref.slice(0, slash), ref.slice(slash + 1)]);
};

function rewriteModels(options) {
  const values = (list) => list?.map((o) => (o.options ? { ...o, options: values(o.options) } : { ...o, value: modelRef(o.value) }));
  return options.map((o) => (o.category === "model" ? { ...o, currentValue: modelRef(o.currentValue), options: values(o.options) } : o));
}

/** 和会话的模型菜单同一份（`llm` 的提供方与各自的模型清单）；一个模型都没有是没登录。缺省模型是新会话用的那个（用户在 dsh 里设的）。 */
async function probe(ctx) {
  // 先取下服务：标准输入一关 dsh 就开始收场，之后的 ctx 拿不到它们
  const { llm, agentDefaultModel } = ctx;
  const models = [];
  for (const provider of llm.listProviders()) {
    let listed = [];
    try { listed = await llm.listModels(provider.id); } catch {}
    for (const model of listed) {
      const info = await llm.resolveModelInfo(provider.id, model.id, new AbortController().signal).catch(() => undefined);
      models.push({
        provider: provider.id, id: model.id, name: model.name,
        thinking: (info?.reasoning?.efforts ?? []).map((effort) => String(effort.id)).filter((id) => efforts.includes(id)),
        ...(model.inputModalities ? { images: model.inputModalities.includes("image") } : {}),
      });
    }
  }
  const chosen = agentDefaultModel.currentSelection();
  const model = models.find((m) => m.provider === chosen.provider && m.id === chosen.model) ?? null;
  process.stdout.write(JSON.stringify({ cuepadProbe: { model, models } }) + "\n", () => process.exit(0));
}
