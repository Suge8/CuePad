// 会话在办的活（`dsh-cuepad.mjs` 用）。CuePad 开的会话一个进程里只有一个在用（`main`）；它派出的子代理也是 Agent，在的都是它的。
// 一段活从他的一句话、一条命令，或谁自己醒来（后台命令做完了，dsh 叫醒开它的那个：主会话或子代理）起，到都歇下为止：它自己、派出的子代理、
// 自动一轮接一轮往下做的目标，要它看的也都看过了。命令办完了、没让模型干活的，之后模型再干的不是它的活，另起一段。
// 同一时刻只有一段，每一段的开始与歇下都由这里报（`report(agent, …)`），CuePad 照着显示：
//   `{running: true, by?, asks}`：开始办新的一段；在办的那一段到此为止，中间不歇下。`by`：哪句话、哪条命令开的，交来时带着的原样报回，
//     谁自己醒来的没有；`asks`：让模型干活了，不然是条命令，模型还没为它干活（切计划模式、压缩，或定下的目标还没开始做：开始做时再报一段）
//   `{running: false, stopReason | error}`：都歇下了（`cancelled` 是被停下的）
// 说的话、命令、停止按到的先后排成一队，一件一件办：
//   `say(compose, by)`：他的一句话，`compose()` 写成 dsh 的消息（图先存好）
//   `command(execute, by)`：一条命令；它没做成是那一段没做成
//     两样都是接手：停下会话手上的与目标，子代理接着干；会话歇下了就开始新的一段，还没看到的（子代理交回的结果、上一句）和这句一起看。
//     开始办了、落了盘才回；没写成、排着时被停下的抛错，在办的那一段照旧。回了它就一定会看，还没看到就断了的照 `unread` 的账接着看
//   `stop()`：连子代理一起停，还没看到的、还排着的都不办了；都停了、落了盘才回
//   `leave()`：进程要退出了，排着的不办了
// 只用 dsh 核心的接口（名册、收件箱、命令、会话记录、取消、醒来与歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，
// 不报错。会话记录只读不写：往对话里插一条不是 dsh 写的，它会认定整份记录坏了，再也打不开这个会话（系统提示没写下时就插进一句，实测如此）。

/** 排着时他按了停止，没有办（`DshDialect.dropped`）；开始办了，会话记录却写不进去（`DshDialect.unsaved`） */
const dropped = -32002;
export const unsaved = -32003;
/** 停止是一条 dsh 命令（不列给他）：办过哪条命令 dsh 都记着，重开后也认得他停过。`DshHistory` 也认它 */
export const stopping = "cuepad-stop";

/** 他说的，或命令替他说的（来源上记着投送 id，没有的记着 null）。插进在跑那一轮的（`cuepadNote`）不算 */
const his = ({ source }) => source.cuepadDelivery !== undefined;
/** 旧版 CuePad 交来的话没有记号 */
const marked = (message) => his(message) || message.source.cuepadNote === true;
const sameDelivery = (one, other) => Boolean(one.source.cuepadDelivery) && one.source.cuepadDelivery === other.source.cuepadDelivery;
/** CuePad 交来的：他的话，插进在跑那一轮的（任务改了的提醒）。别的是 dsh 自己放进来的：子代理交回的结果、后台命令做完的通知、各种说明 */
const spoken = ({ source }) => source.kind === "user";
/** 目标的一轮：定下目标、让目标接着做，dsh 就一轮接一轮排进来 */
const goalRound = ({ source }) => source.kind === "goal" && source.round > 0;

/** 还没看到的账。停下、出错、退出、被杀掉时，它取走了还没看的 dsh 可能就丢了；会话记录里都有，照着一条条记。活着时听着记，重开时从头过一遍，
    走到的一样：会改变这本账的，记录里都得有（dsh 的计划模式也这样从记录里认自己的命令）。
      出错了的：他再办命令时就看，歇久了睡过一觉也一样
      他按了停止：CuePad 交来的等他再让它干活时一起看，别的不要了；没停好就退出、被杀掉的也是
      看到一半退出、被杀掉的：都等他再让它干活
    他让它干活，是说了话、定下目标或让目标接着做；模型自己定的目标不算 */
function unread() {
  /** 收件箱的两条队列里排着的（消息的 id） */
  const queues = { "next-step": [], "next-turn": [] };
  /** 没看到的每一句只有一份，按先来后到；排着时被换过内容的，是最新的。
        due：`now` 该它接着看，歇下了还没看到就再叫醒它；`later` 不为它叫醒：他的话等他再让它干活，别人交来的醒来就看；`never` 停止时不要了的
        at：`taken` 这一轮取走了，还没写进对话；`withdrawn` 从收件箱拿掉了：交来的收回了就此作罢（它自己看过后台命令的结果，dsh 就收回那条通知），
          挪个位子的随即又放进来。CuePad 交来的谁都收不回，拿掉了也还没看 */
  const pending = new Map();
  /** 按下了、还没停好的停止（命令的 id） */
  const stops = new Set();
  let ours = true, turning = false, failed = false, hisGoal = false;
  const follow = ({ type, data }) => {
    switch (type) {
      case "turn/start":
        turning = true;
        break;
      case "agent/inbox/spliced": {
        const gone = queues[data.target].splice(data.start, data.removedCount ?? 0, ...data.inserted.map(({ id }) => id));
        for (const id of gone) {
          const each = pending.get(id);
          if (!each) continue;
          if (data.outcome !== "canceled") Object.assign(each, { at: "taken", due: "now" });
          else if (!spoken(each.message)) each.at = "withdrawn";
        }
        for (const message of data.inserted) {
          const known = pending.get(message.id), asks = !known && (his(message) || hisGoal && goalRound(message));
          // 旧版 CuePad 开的那次进程里丢下的不记：都了结了，不翻出来
          if (spoken(message)) ours = marked(message);
          if (!ours) continue;
          // 同一个投送编号又交来，换下没看到的那份
          for (const [id, each] of pending) if (id !== message.id && sameDelivery(each.message, message)) pending.delete(id);
          if (asks) for (const each of pending.values()) if (each.due === "later") each.due = "now";
          pending.set(message.id, { message, due: asks || turning ? "now" : known?.due ?? "later" });
        }
        break;
      }
      case "user/message":
        pending.delete(data.id);
        break;
      case "turn/end":
        turning = false;
        failed = data.reason.kind === "error";
        for (const [id, each] of pending) {
          if (each.at !== "taken") continue;
          // 好好收了尾，取走的却没写进对话：别的插件拦下、收走了，不再给它看
          if (["aborted", "error", "interrupted"].includes(data.reason.kind)) each.at = undefined;
          else pending.delete(id);
        }
        break;
      // 模型在一轮里也能自己定目标；他定的都在歇着时
      case "goal/change":
        hisGoal = !turning;
        break;
      // 重开了：上回做到一半的那一轮，dsh 先补一条 `turn/end`；办到一半的命令不补
      case "session/end-seed":
        if (!failed) for (const each of pending.values()) if (each.due === "now") each.due = "later";
        ours = true;
        stops.clear();
        break;
      case "command/run":
        if (data.name === stopping) stops.add(data.commandId);
        break;
      case "command/done":
        stops.delete(data.commandId);
    }
    // 从按下停止到停好，没看到的、又交来的都一样
    if (stops.size > 0) for (const each of pending.values()) each.due = spoken(each.message) ? "later" : "never";
  };
  return {
    follow,
    /** 没看到的，按先来后到 */
    left: () => [...pending.values()].filter(({ at }) => at !== "withdrawn"),
  };
}

export function inProgress(ctx, report) {
  let main, book;
  /** 在办的这一段，歇着就没有。`work`：开头的那句话或那条命令办得怎样；`by`、`asks` 见上 */
  let run;
  /** 最近一轮怎么收的尾；目标为什么做不下去 */
  let last, blocked;
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }

  /** 排着的。`holds(agent)`：等着的这会儿不让谁迈步。`leave` 之后才轮到下一件，提前走的也不让后面的越过前面的 */
  const line = new Set();
  let tail = Promise.resolve();
  const inLine = (holds) => {
    const turn = tail, done = Promise.withResolvers();
    const place = { turn, holds, stopped: false, leave: () => { line.delete(place); done.resolve(turn); } };
    line.add(place);
    tail = done.promise;
    return place;
  };

  ctx.on("session/event", (session, event) => {
    if (session !== main?.session) return;
    book.follow(event);
    if (event.type === "turn/end") last = event.data.reason;
  });
  // 不管谁叫醒它，醒来当场就取信。取之前让收件箱和账对上，之前收件箱里是什么都不要紧
  ctx.on("agent/status", ({ agent, status }) => {
    if (agent !== main || status !== "running") return;
    const { inbox } = main, goal = pursuing(ctx, main), next = [];
    // 目标停了、改了、又接着做，之前排着的那一轮作废。留着会先取到它，dsh 不认，又把新排的那一轮当成取消了
    for (const { id, source } of inbox.nextTurn.filter(goalRound)) if (source.goalId !== goal?.id || source.revision !== goal.revision) inbox.remove(id);
    const round = inbox.nextTurn.filter(goalRound);
    for (const { message, due } of book.left()) {
      if (goalRound(message)) continue;
      // 停止时不要了的；他的话还没轮到，或定下了目标、它那一轮还没排进来，等它来了一起看
      if (due === "never" || spoken(message) && (due === "later" || goal && round.length === 0)) inbox.remove(message.id);
      else next.push(message);
    }
    // 该看的一次看完，按先来后到，目标的那一轮在最后。dsh 取 next-step 的全部、next-turn 的头一句：正好是这些就不动，不是就都放进 next-step
    const takes = [...inbox.nextStep, ...inbox.nextTurn.slice(0, 1)], wants = [...next, ...round];
    if (takes.length === wants.length && wants.every(({ id }, at) => takes[at].id === id)) return;
    for (const { id } of next) inbox.remove(id);
    inbox.splice("next-step", 0, 0, next);
  });
  /** 要叫醒它接着看的一句。出错了不自己重来：等他再说话、再办命令。目标还在往下做，等它那一轮一起看；那一轮自己不算，dsh 会再排 */
  const owed = () => (last?.kind === "error" || pursuing(ctx, main) ? undefined : book.left().findLast(({ message, due }) => due === "now" && !goalRound(message))?.message);
  ctx.on("goal/changed", ({ agent, change }) => {
    if (agent === main) blocked = change.operation === "block" ? change.goal.blockedReason : undefined;
  });

  // 不管被谁叫醒，不让迈步的都不迈。排在最前：别的钩子也不跑，上下文快满时有一个会先请求模型压缩
  ctx.on("agent/pre-step", async ({ agent, messages }, next) => {
    if ([...line].some(({ holds }) => holds(agent))) {
      // 当成又停了一次，取走的还留着；只拦不停，是不许它看，dsh 就丢掉了
      halt(agent);
      return { kind: "reject" };
    }
    if (!run) start(() => {}); // 没有谁在办，自己醒来了
    else if (!run.asks && agent === main) {
      // 在办的是条命令，模型这才开始干活：干的是它定下的目标；目标还等着开始，就先干别人的，命令照旧在办；都不是，它已经办完了（没做成照样报）
      const { work, by } = run;
      if (messages.some(goalRound)) start(() => work, by);
      else if (!pursuing(ctx, main)) start(() => work);
    }
    return next();
  }, { prepend: true });

  /** 开始办新的一段，在办的那一段到此为止 */
  const start = (work, by) => {
    const mine = run = { by };
    last = blocked = undefined;
    mine.work = (async () => work())();
    // 要模型接着做的命令，当场就把话交给它、叫醒了它
    mine.asks = !by || main.status === "running";
    report(main, { running: true, by, asks: mine.asks });
    // 没料到的错也报出去：没接住的会让整个 dsh 进程退出
    rest(mine).catch((error) => { if (run === mine) end({ error }); });
  };
  const end = (outcome) => {
    run = undefined;
    report(main, { running: false, ...outcome });
  };
  const outcome = () => {
    if (last?.kind === "error") return { error: failure(`turn failed: ${last.error.message}`, internal) };
    if (blocked) return { error: failure(blocked.message, internal) };
    return { stopReason: "end_turn" };
  };

  /** 会话歇下的那一刻当场 `act`，中间没有谁插得进来：隔一下再动手，交回结果的子代理可能刚好又把它叫醒 */
  const atRest = async (act) => {
    do {
      await main.whenIdle();
      // dsh-acp 报的步骤经它自己的队列写出，晚几个微任务：等它写完，上一段的不会落进下一段
      await new Promise(setImmediate);
    } while (main.status === "running");
    return act?.();
  };

  /** 等到都歇下，报这一段歇下了 */
  const rest = async (mine) => {
    const [worked] = await Promise.allSettled([mine.work]);
    const busy = () => run !== mine || line.size > 0 || main.status === "running";
    let woken;
    while (run === mine) {
      // 排着有要接手、要停下的，这一段就归它了结；它没办成，再接着等
      await (line.size > 0 ? tail : atRest());
      if (busy()) continue;
      const message = owed();
      if (message && message.id !== woken) {
        // 叫醒它看：重新交一次，它连别的一起取走。又原样退回来的不再交，不然一直空转
        woken = message.id;
        main.inbox.remove(message.id);
        main.steer(message);
        continue;
      }
      if (await handedBack(ctx, main) || busy() || owed()?.id !== message?.id) continue;
      if (!pursuing(ctx, main)) return end(worked.status === "rejected" ? { error: worked.reason } : outcome());
      // 两轮之间歇着，目标还在自动往下做：等下一轮开始
      await changed.promise;
    }
  };

  /** 停下它手上的与目标，它派出的子代理接着干；还没看到的留着，他按的停止才清 */
  const halt = (agent, options = { keepInbox: true }) => {
    ctx.get("goals")?.disarm(agent);
    agent.cancel({ kind: "user" }, options);
  };

  const takeOver = async (prepare, hand, by) => {
    // 准备好了才拦，只拦主会话
    const place = inLine(() => false);
    try {
      const ready = await prepare();
      place.holds = (agent) => agent === main;
      await place.turn;
      // 轮到了才停：排在前面的命令可能刚开了头（定下目标、开始压缩）
      halt(main);
      await atRest(() => {
        if (place.stopped) throw new Error("stopped");
        place.leave();
        start(() => hand(ready), by);
      });
    } catch (error) {
      // 停下了、退出了：卡在哪一步都是没轮到
      throw place.stopped ? failure("stopped before it began", dropped) : error;
    } finally { place.leave(); }
    // dsh 攒一会儿才写盘：写好了再回，进程这时被杀掉也找得回来
    await ctx.sessions.flush(main.session).catch((error) => { throw failure(error.message, unsaved); });
  };

  ctx.commands.register({
    name: stopping,
    description: "Stop this session, its goal and its subagents.",
    async handler() {
      const place = inLine(() => true);
      for (const each of line) each.stopped = true;
      try {
        // 停下的各给派它的留一句“被停下了”，停的这会儿做完的后台命令也交来结果：叫醒了它也迈不了步，清到没有谁再交来，不混进他的下一句。
        // 不占着它（`runMaintenance`）：dsh 的目标驱动器要等它醒过、又歇下，才当这些都看过了，不然再定目标一直不开始
        do {
          for (const each of ctx.agents.list()) halt(each, { stopping });
          await place.turn;
          await atRest();
        } while (await handedBack(ctx, main) || main.inbox.hasPending);
      } finally { place.leave(); }
      if (run) end({ stopReason: "cancelled" });
      return { kind: "success" };
    },
  });

  return {
    open(agent) {
      main = agent;
      // 它的收件箱只在他按停止时清空。dsh 断开连接、收场时也取消它、一并清空，没看的就没了：留着，重开后还排着，和进程被杀掉一个样
      const { cancel } = agent;
      agent.cancel = (cause, options) => cancel.call(agent, cause, { keepInbox: !options?.stopping });
      book = unread();
      for (const event of agent.session.snapshotEvents()) book.follow(event);
    },
    /** 插得进在跑的这一轮：没有谁排着要接手、要停下 */
    get steerable() { return main.status === "running" && line.size === 0; },
    /** 在办的这一段收得下一句话：它歇着等子代理交回时也叫醒它来看，还是这一段 */
    get joinable() { return run?.asks === true && line.size === 0; },
    say: (compose, by) => takeOver(compose, (message) => {
      // 上一个进程收下、没看就断了的同一句还排着
      for (const queued of [...main.inbox.nextStep, ...main.inbox.nextTurn]) if (sameDelivery(queued, message)) main.inbox.remove(queued.id);
      main.steer(message);
    }, by),
    command: (execute, by) => takeOver(async () => {}, execute, by),
    async stop() {
      // 歇着、也没有排着的，没什么可停；不往记录里添（进程歇久了退出前也会来一次）
      if (!run && line.size === 0) return;
      await ctx.commands.execute(main, `/${stopping}`, [], new AbortController().signal);
      await ctx.sessions.flush(main.session);
    },
    leave() { for (const each of line) each.stopped = true; },
  };
}

/** 等它派出还在干的子代理都交回；等到了谁就回 true。dsh 0.3 改叫 `waitForTreeWork` */
async function handedBack(ctx, agent) {
  const subagents = ctx.get("subagents");
  return (subagents?.waitForTreeWork ?? subagents?.waitForChildren)?.call(subagents, agent);
}

/** 在自动一轮接一轮做的目标（`goal-round-driver`） */
function pursuing(ctx, agent) {
  const goal = ctx.get("goals")?.get(agent);
  return goal?.phase === "active" && goal.activation === "armed" ? goal : undefined;
}

/** 没做成（JSON-RPC 的 internal error，同 dsh-acp） */
export const internal = -32603;

export function failure(message, code = -32000) {
  return Object.assign(new Error(message), { code });
}
