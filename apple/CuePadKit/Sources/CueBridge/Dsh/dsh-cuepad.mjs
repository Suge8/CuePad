// CuePad 随包的 dsh 插件（`--patch` 叠在 `--profile acp` 上，不装进用户的 profile），把 dsh-acp 补成 CuePad 的 ACP 驱动用的标准样子。
//
// 标准输入输出归 ACP：插件接管 dsh-acp 的传输（它的 `config.stream`），进出的每一行都经过这里，出去的按产生的先后写出。
// dsh-acp 没有、这里补上的标准部分：
//   - 正在说的话：dsh-acp 只在一段话说完时发整段 `agent_message_chunk`；这里把模型的逐字增量发成同样的 `agent_message_chunk`，
//     随后那条整段的（与增量拼起来相同）不再发
//   - 斜杠命令：会话开好（`session/new`、`session/load` 的回应）后发 `available_commands_update`；`/` 开头、命令名认得的 `session/prompt`
//     是命令（`ctx.commands`）
//   - 说话（`session/prompt`）由这里办，不经 dsh-acp（`dsh-cuepad-work.mjs`）。它自己那一轮做完就回，自动一轮接一轮往下做的目标
//     （/goal，长活里模型自己也会建）它不管，在跑时不收下一句。这里到都歇下才回，没做成的回错误；在跑时来的一句当场接手，上一句回 `cancelled`
//   - `session/load`：dsh-acp 只有 `session/resume`（不重放历史），改名转给它
//   - 会话文件的位置：`session/new`、`session/load` 的回应里带 `_meta.cuepadFile`
//   - 模型选项的值：dsh-acp 的是 `["提供方","模型"]` 的 JSON 原文，进出都换成 CuePad 的写法 `提供方/模型`
// 标准没有的，CuePad 的扩展方法（`ACPDialect`）：
//   `_cuepad/steer`  {sessionId, text, images?[{mimeType, data}]} → {messageId}：插进在跑的这一轮，下一步就读到；歇着时回错误码 -32001，该走 session/prompt。
//     它被一轮收下（`agent/inbox/claimed`）时发通知 `_cuepad/claimed` {sessionId, messageId}：可能先于这个回应到
//   `_cuepad/stop`   {sessionId}：停下会话、它的目标与派出的子代理，回应时都停了。标准的 `session/cancel` 没有回执，dsh-acp 的还只停它自己那一轮
//   `_cuepad/rename` {sessionId, name}
// 插件发给 CuePad 的通知：
//   `_cuepad/turn` {sessionId, running, stopReason?, error?}：没有谁开口，它自己动起来（后台命令做完了，dsh 叫醒它）与这一段的结束（同 `session/prompt` 的回应）
// 插件发给 CuePad 的请求（CuePad 回了才接着做）：
//   `_cuepad/ask_user_question` {sessionId, questions}：`ask_user_question` 工具要你回答（dsh 的 `AskUserQuestionItem`，托管会话才插这个工具）；
//   回 {answers} 交给它，回 {cancelled: true}（这一轮停下、没答就作废）这次提问失败。dsh 自己收回（停下这一轮）时不再等回应
// CuePad 送进去的话带投送请求 id（`session/prompt` 的 `_meta.cuepadDelivery`）：记在这句话的来源上（`source.cuepadDelivery`，dsh 自己的网页也这样记
// 请求 id），会话文件里的 `user/message` 带着它（`DshHistory`）。
// config.prompt：给了就是 Cue 的大脑，整份替换系统提示（文件路径，原样不插值）。
// config.brief：托管会话的指引（`SessionBrief`），原样接在系统提示末尾（排在 dsh 自己的各段之后，它们止于 10200）。
// 环境 CUEPAD_MODEL（`提供方/模型`）：新会话用它；没给用 acp profile 的缺省模型（`agent-default-model`，dsh-acp 自己写死的那个不用）。
// dsh-acp 只在握手时按这个模型判定收不收图（`promptCapabilities.image`），之后换到能看图的模型也不改。
// 环境 CUEPAD_PROBE=1：不答 ACP，等模型清单就绪后写一行 {"cuepadProbe": {model, models}} 并退出（`DshRuntime.facts.probe`）。
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { StringDecoder } from "node:string_decoder";
import { failure, inProgress, internal } from "./dsh-cuepad-work.mjs";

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

  const streamed = new Map();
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

  /** 开会话的请求：请求 id → 拿到 dsh-acp 的回应接着办什么 */
  const opening = new Map();
  const fromAcp = (message) => {
    if (message.result?.configOptions) message = { ...message, result: { ...message.result, configOptions: rewriteModels(message.result.configOptions) } };
    const u = message.params?.update;
    if (u?.configOptions) message = { ...message, params: { ...message.params, update: { ...u, configOptions: rewriteModels(u.configOptions) } } };
    if (message.method === "session/update" && u?.sessionUpdate === "agent_message_chunk" && typeof u.content?.text === "string") {
      const pending = streamed.get(message.params.sessionId) ?? "";
      if (pending.startsWith(u.content.text)) return void streamed.set(message.params.sessionId, pending.slice(u.content.text.length));
      streamed.delete(message.params.sessionId);
    }
    const answered = "method" in message ? undefined : opening.get(message.id);
    if (!answered) return void send(message);
    opening.delete(message.id);
    answered(message);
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

  const work = inProgress(ctx, (agent) => {
    const turn = (params) => send({ jsonrpc: "2.0", method: `${prefix}turn`, params: { sessionId: agent.session.id, ...params } });
    turn({ running: true });
    return ({ stopReason, error }) => turn({ running: false, ...(error ? { error: error.message } : { stopReason }) });
  });
  /** `delivery`：以命令开头的开场话也是投送的一句，记在命令替他说给模型的那句上 */
  const execute = async (agent, line, delivery) => {
    const unmark = ctx.on("agent/inbox/inserted", ({ agent: to, message }) => {
      if (!delivery || to !== agent || message.source.kind !== "user") return;
      const source = { ...message.source, cuepadDelivery: delivery };
      delivery = undefined;
      agent.inbox.replace(message.id, Object.freeze({ ...message, source }));
    });
    try {
      // 命令要的取消信号用不上：停下会话（`agent.cancel`）时压缩也停，别的命令当场就办完
      const { result } = await ctx.commands.execute(agent, line, [], new AbortController().signal);
      if (result.kind === "error") throw failure(result.text, internal);
    } finally { unmark(); }
  };
  const compose = ({ prompt, _meta }) => {
    const text = prompt.filter((block) => block.type === "text").map((block) => block.text).join("");
    return userMessage(ctx, text, prompt.filter((block) => block.type === "image"), _meta?.cuepadDelivery);
  };

  const steered = new Set();
  const methods = extensions(ctx, work, steered);
  const toAgent = (message) => {
    const { method, id, params = {} } = message;
    if (typeof method === "string" && method.startsWith(prefix)) return answer(message, call(methods[method.slice(prefix.length)], message), send);
    // 插件自己发出的请求的回应不交给 dsh-acp（已收回的提问也是）
    if (method === undefined && String(id).startsWith(askPrefix)) {
      const asked = asking.get(id);
      asking.delete(id);
      if (message.result?.answers) asked?.resolve({ answers: message.result.answers });
      else asked?.reject(failure("the user did not answer"));
      return;
    }
    const agent = params.sessionId && ctx.agents.get(params.sessionId);
    switch (method) {
      case "session/new":
      case "session/load":
        opening.set(id, (reply) => {
          const sessionId = reply.result?.sessionId ?? params.sessionId, agent = !reply.error && ctx.agents.get(sessionId);
          if (!agent) return void send(reply);
          work.open(agent);
          const { path } = ctx.get("sessionPersistence").locate(agent.session.header);
          send({ ...reply, result: { ...reply.result, _meta: { cuepadFile: path } } });
          update(sessionId, { sessionUpdate: "available_commands_update", availableCommands: commands(ctx, agent) });
        });
        if (method === "session/load") message = { ...message, method: "session/resume" };
        break;
      case "session/set_config_option":
        if (params.configId === "model") message = { ...message, params: { ...params, value: modelValue(params.value) } };
        break;
      case "session/prompt": {
        if (!agent) break;
        const line = params.prompt?.length === 1 && params.prompt[0].type === "text" ? params.prompt[0].text : "";
        const name = line.startsWith("/") ? line.slice(1).split(/\s/, 1)[0] : undefined;
        const known = name && commands(ctx, agent).some((c) => c.name === name);
        const ended = ({ error, ...result }) => send({ jsonrpc: "2.0", id, ...(error ? { error: refusal(error) } : { result }) });
        if (known) work.command(() => execute(agent, line, params._meta?.cuepadDelivery), ended);
        else work.say(() => compose(params), ended);
        return;
      }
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

function extensions(ctx, work, steered) {
  const agent = (sessionId) => {
    const found = ctx.agents.get(sessionId);
    if (!found) throw failure(`unknown session ${sessionId}`);
    return found;
  };
  return {
    async steer({ sessionId, text, images = [] }) {
      const target = agent(sessionId);
      if (target.status !== "running") throw failure("the session is idle: send it as a prompt", idle);
      const message = await userMessage(ctx, text, images);
      steered.add(message.id);
      target.steer(message);
      return { messageId: message.id };
    },
    async stop() {
      await work.stop();
      return {};
    },
    async rename({ sessionId, name }) {
      await ctx.get("sessionTitle").rename(agent(sessionId).session, name);
      return {};
    },
  };
}

/** 他说的话，dsh 的消息；图先存进它的附件库。`delivery` 是投送请求 id */
async function userMessage(ctx, text, images, delivery) {
  const refs = images.length === 0 ? [] : await ctx.get("attachments").saveImages(
    images.map((image) => ({ mediaType: image.mimeType, data: Buffer.from(image.data, "base64") })));
  const content = [...(text ? [{ type: "text", text }] : []), ...refs.map((attachment) => ({ type: "image", attachment }))];
  return Object.freeze({ id: randomUUID(), role: "user", content, source: { kind: "user", ...(delivery ? { cuepadDelivery: delivery } : {}) } });
}

/** 插件自己答的请求（通知不回） */
function answer(message, result, send) {
  const reply = (body) => { if ("id" in message) send({ jsonrpc: "2.0", id: message.id, ...body }); };
  result.then((result) => reply({ result }), (error) => reply({ error: refusal(error) }));
}

/** 没做成的原因，照 JSON-RPC 的写法 */
function refusal(error) {
  return { code: error?.code ?? internal, message: String(error?.message ?? error) };
}

async function call(method, message) {
  if (!method) throw failure(`"Method not found": ${message.method}`, -32601);
  return method(message.params ?? {});
}

/** `_cuepad/steer` 遇上歇着的会话（`DshDialect.idle`） */
const idle = -32001;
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
