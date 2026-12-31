// CuePad 随包的 dsh 插件（`--patch` 叠在 `--profile acp` 上，不装进用户的 profile），把 dsh-acp 补成 CuePad 的 ACP 驱动用的标准样子。
//
// 标准输入输出归 ACP：插件接管 dsh-acp 的传输（它的 `config.stream`），进出的每一行都经过这里，出去的按产生的先后写出。
// dsh-acp 没有、这里补上的标准部分：
//   - 正在说的话：dsh-acp 只在一段话说完时发整段 `agent_message_chunk`；这里把模型的逐字增量发成同样的 `agent_message_chunk`，
//     随后那条整段的（与增量拼起来相同）不再发
//   - 斜杠命令的清单：会话开好（`session/new`、`session/load` 的回应）后发 `available_commands_update`
//   - `session/load`：dsh-acp 只有 `session/resume`（不重放历史），改名转给它
//   - 会话文件的位置：`session/new`、`session/load` 的回应里带 `_meta.cuepadFile`
//   - 模型选项的值：dsh-acp 的是 `["提供方","模型"]` 的 JSON 原文，进出都换成 CuePad 的写法 `提供方/模型`
// 说话与停止不用标准的 `session/prompt`、`session/cancel`：dsh-acp 自己那一轮做完就回，自动一轮接一轮往下做的目标（/goal，长活里模型自己也会建）、
// 后台命令叫醒它做的活它都不管，在跑时不收下一句，停止只停它那一轮、没有回执。都由这里办（`dsh-cuepad-work.mjs`）。
// CuePad 的扩展方法（`DshDialect`）：
//   `_cuepad/say`    {sessionId, prompt, delivery?, by?}：`prompt` 同 `session/prompt` 的；`/` 开头、命令名认得的是命令（`ctx.commands`）。在跑时
//     当场接手。开始办了、落了盘才回，那时已经报了 `_cuepad/turn`，`by` 原样带在里面；没收下（图存不进去）回错误，排着时被停下回错误码 -32002，
//     在办的都照旧；开始办了却写不进会话记录的回错误码 -32003
//   `_cuepad/stop`   {sessionId}：停下会话、它的目标与派出的子代理，都停了、落了盘才回
//   `_cuepad/steer`  {sessionId, text, images?[{mimeType, data}], delivery?} → {messageId}：插进在跑的这一轮，下一步就读到，落了盘才回；插不进（歇着、正要换轮或
//     停下）回错误码 -32001，该当一句话说。它被一轮收下（`agent/inbox/claimed`）时发通知 `_cuepad/claimed` {sessionId, messageId}：可能先于这个回应到
//   `_cuepad/rename` {sessionId, name}
// 插件发给 CuePad 的通知：
//   `_cuepad/turn` {sessionId, running, by?, asks?, stopReason?, error?}：它开始办新的一段（在办的那一段到此为止，中间不歇）、都歇下了。
//   哪一段在办、谁开的以这个为准（`dsh-cuepad-work.mjs`）
// 插件发给 CuePad 的请求（CuePad 回了才接着做）：
//   `_cuepad/ask_user_question` {sessionId, questions}：`ask_user_question` 工具要你回答（dsh 的 `AskUserQuestionItem`，托管会话才插这个工具）；
//   回 {answers} 交给它，回 {cancelled: true}（这一轮停下、没答就作废）这次提问失败。dsh 自己收回（停下这一轮）时不再等回应
// CuePad 送进去的话都带投送请求 id（`delivery`，没有的是 null）：记在这句话的来源上（`source.cuepadDelivery`，dsh 自己的网页也这样记请求 id），
// 会话文件里的 `user/message` 带着它（`DshHistory`）；插进在跑那一轮、不是谁说的（没有 `delivery`）记 `source.cuepadNote`。
// config.prompt：给了就是 Cue 的大脑，整份替换系统提示（文件路径，原样不插值）。
// config.brief：托管会话的指引（`SessionBrief`），原样接在系统提示末尾（排在 dsh 自己的各段之后，它们止于 10200）。
// 环境 CUEPAD_MODEL（`提供方/模型`）：新会话用它；没给用 acp profile 的缺省模型（`agent-default-model`，dsh-acp 自己写死的那个不用）。
// dsh-acp 只在握手时按这个模型判定收不收图（`promptCapabilities.image`），之后换到能看图的模型也不改。
// 环境 CUEPAD_PROBE=1：不答 ACP，等模型清单就绪后写一行 {"cuepadProbe": {model, models}} 并退出（`DshRuntime.facts.probe`）。
import { readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { StringDecoder } from "node:string_decoder";
import { failure, inProgress, internal, stopping, unsaved } from "./dsh-cuepad-work.mjs";

export const name = "cuepad";
// credentials 插件自己不用，提供方也不等它：没就绪就问有哪些模型，存在它文件里的登录还没读到，答的是一个都没有
export const inject = ["agents", "sessions", "commands", "credentials", "llm", "systemPrompt", "agentDefaultModel", "acpAppStartup"];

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

  const work = inProgress(ctx, (agent, { error, ...turn }) => {
    send({ jsonrpc: "2.0", method: `${prefix}turn`, params: { sessionId: agent.session.id, ...turn, ...(error ? { error: String(error.message ?? error) } : {}) } });
  });
  const steered = new Set();
  const methods = extensions(ctx, work, steered);
  const toAgent = (message) => {
    const { method, id, params = {} } = message;
    if (method?.startsWith(prefix)) return answer(id, methods[method.slice(prefix.length)](params), send);
    // 插件自己发出的请求的回应不交给 dsh-acp（已收回的提问也是）
    if (method === undefined && String(id).startsWith(askPrefix)) {
      const asked = asking.get(id);
      asking.delete(id);
      if (message.result?.answers) asked?.resolve({ answers: message.result.answers });
      else asked?.reject(failure("the user did not answer"));
      return;
    }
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
      toAgent(JSON.parse(line));
    }
  });
  process.stdin.on("end", () => {
    work.leave();
    toAcp.close();
  });
}

function route(ctx) {
  const chosen = process.env.CUEPAD_MODEL;
  if (!chosen) return ctx.agentDefaultModel.currentSelection();
  const slash = chosen.indexOf("/");
  return { provider: chosen.slice(0, slash), model: chosen.slice(slash + 1) };
}

function commands(ctx, agent) {
  return ctx.commands.list(agent).filter((c) => c.name !== stopping).map((c) => ({ name: c.name, description: c.description ?? "", ...(c.input?.hint ? { input: { hint: c.input.hint } } : {}) }));
}

function extensions(ctx, work, steered) {
  const agent = (sessionId) => {
    const found = ctx.agents.get(sessionId);
    if (!found) throw failure(`unknown session ${sessionId}`);
    return found;
  };
  /** 交来过的几句，按投送编号：同一句又交来（CuePad 没等到回应），等的还是原来那次，不多出一句。没办成的不算交过 */
  const taken = new Map();
  const once = (delivery, hand) => {
    if (!delivery) return hand();
    if (!taken.has(delivery)) {
      const handing = hand();
      taken.set(delivery, handing);
      handing.catch((error) => { if (error?.code !== unsaved) taken.delete(delivery); });
    }
    return taken.get(delivery);
  };
  const handlers = {
    async say({ sessionId, prompt, delivery = null, by }) {
      const target = agent(sessionId), line = prompt.length === 1 && prompt[0].type === "text" ? prompt[0].text : "";
      const name = line.startsWith("/") ? line.slice(1).split(/\s/, 1)[0] : undefined;
      if (name && commands(ctx, target).some((c) => c.name === name)) {
        await work.command(() => execute(ctx, target, line, delivery), by);
      } else {
        const text = prompt.filter((block) => block.type === "text").map((block) => block.text).join("");
        await work.say(() => userMessage(ctx, text, prompt.filter((block) => block.type === "image"), { cuepadDelivery: delivery }), by);
      }
      return {};
    },
    async steer({ sessionId, text, images = [], delivery }) {
      const target = agent(sessionId), message = await userMessage(ctx, text, images, delivery ? { cuepadDelivery: delivery } : { cuepadNote: true });
      if (!(delivery ? work.joinable : work.steerable)) throw failure("nothing to steer: say it instead", idle);
      steered.add(message.id);
      target.steer(message);
      await ctx.sessions.flush(target.session);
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
  return {
    ...handlers,
    say: (params) => once(params.delivery, () => handlers.say(params)),
    steer: (params) => once(params.delivery, () => handlers.steer(params)),
  };
}

/** 办一条命令。投送 id 记在命令替他说给模型的那句上（`/plan 做某事`）：办着的这会儿放进收件箱、还没有记号的就是 */
async function execute(ctx, agent, line, delivery) {
  const unmark = ctx.on("agent/inbox/inserted", ({ agent: to, message }) => {
    const { kind, cuepadDelivery, cuepadNote } = message.source;
    if (to !== agent || kind !== "user" || cuepadDelivery !== undefined || cuepadNote) return;
    const source = { ...message.source, cuepadDelivery: delivery };
    delivery = null;
    agent.inbox.replace(message.id, Object.freeze({ ...message, source }));
  });
  // 取消信号用不上：停下会话（`agent.cancel`）时压缩也停，别的命令当场就办完
  const { result } = await ctx.commands.execute(agent, line, [], new AbortController().signal).finally(unmark);
  if (result.kind === "error") throw failure(result.text, internal);
}

/** 交进去的话，dsh 的消息；图先存进它的附件库。`mark` 记在来源上 */
async function userMessage(ctx, text, images, mark) {
  const refs = images.length === 0 ? [] : await ctx.get("attachments").saveImages(
    images.map((image) => ({ mediaType: image.mimeType, data: Buffer.from(image.data, "base64") })));
  const content = [...(text ? [{ type: "text", text }] : []), ...refs.map((attachment) => ({ type: "image", attachment }))];
  return Object.freeze({ id: randomUUID(), role: "user", content, source: { kind: "user", ...mark } });
}

/** 插件自己答的请求 */
function answer(id, result, send) {
  const reply = (body) => send({ jsonrpc: "2.0", id, ...body });
  result.then((result) => reply({ result }), (error) => reply({ error: { code: error?.code ?? internal, message: String(error?.message ?? error) } }));
}

/** `_cuepad/steer` 插不进（`DshDialect.idle`） */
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
