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
//     开始办了才回；没写成、排着时被停下的抛错，在办的那一段照旧。回了就一定进对话：它没读到就出错（上下文快满、没压成）、停下或退出的，
//     歇下时由这里写进去，它下一轮看得到
//   `stop()`：连子代理一起停，还没看到的、还排着的都不办了；都停了才回
// 只用 dsh 核心的接口（名册、收件箱、取消、歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，不报错。

const cancelled = { stopReason: "cancelled" };
/** 排着时他按了停止，没有办（`DshDialect.dropped`） */
const dropped = -32002;

export function inProgress(ctx, report) {
  let main;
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

  /** 他说的（命令替他说的也算），开始办了、还没写进对话的。`handing`：正在当场办他的那句话、那条命令，放进收件箱的就是他说的 */
  const said = new Map();
  let handing = false;
  /** 歇下了，没有谁会再看：写进对话，同 dsh 每一步开头的写法 */
  const record = () => {
    for (const message of said.values()) {
      main.inbox.remove(message.id);
      main.session.append("user/message", message, { surfaceOp: "append" });
    }
  };
  /** 要它看、还没写进对话的（消息的 id）：他说的；它在跑时交到的，本来这一轮接着就会看；取走过的。歇着时放进来、随下一句捎上的（计划模式的说明）不算 */
  const owing = new Set();
  /** 这一步取走了、还没写进对话的 */
  const taken = new Map();
  /** 取走它们的那一步停下或出错了：歇下时放回去。dsh 0.3 起自己会放，0.2 丢掉 */
  const lost = [];
  const unread = () => [...main.inbox.nextStep, ...main.inbox.nextTurn];
  /** 出错的那一轮不自己重来，还没请求模型就出错的会一直转圈：子代理、后台命令交来的留到他再说话、再办命令时看 */
  const owed = () => last?.kind !== "error" && unread().some(({ id }) => owing.has(id));
  const putBack = (messages) => {
    const kept = new Set(unread().map(({ id }) => id));
    for (const message of messages.toReversed()) if (!kept.has(message.id)) main.inbox.prepend("next-step", message);
  };
  ctx.on("agent/inbox/inserted", ({ agent, message }) => {
    if (agent !== main) return;
    const his = handing && message.source.kind === "user";
    if (his) said.set(message.id, message);
    if (his || main.status === "running") owing.add(message.id);
  });
  ctx.on("agent/inbox/claimed", ({ agent, message }) => {
    if (agent !== main) return;
    owing.add(message.id);
    taken.set(message.id, message);
  });
  ctx.on("session/event", (session, event) => {
    if (session !== main?.session) return;
    if (event.type === "user/message") for (const kept of [said, owing, taken]) kept.delete(event.data.id);
    if (event.type !== "turn/end") return;
    last = event.data.reason;
    if (last.kind === "aborted" || last.kind === "error") lost.push(...taken.values());
    taken.clear();
  });
  ctx.on("goal/changed", ({ agent, change }) => {
    if (agent === main) blocked = change.operation === "block" ? change.goal.blockedReason : undefined;
  });

  // 不管被谁叫醒，不让迈步的都不迈。排在最前：别的钩子也不跑，上下文快满时有一个会先请求模型压缩
  ctx.on("agent/pre-step", async ({ agent, messages }, next) => {
    if ([...line].some(({ holds }) => holds(agent))) {
      if (agent === main) putBack(messages);
      return { kind: "reject" };
    }
    // 没有谁在办，自己醒来了；或在办的是条命令，模型这才开始干活：干的是它定下的目标，不然就不是它的活（它没做成照样报）
    if (!run || (!run.asks && agent === main)) {
      const { work, by } = run ?? {};
      start(() => work, pursuing(ctx, main) ? by : undefined);
    }
    return next();
  }, { prepend: true });

  /** 开始办新的一段，在办的那一段到此为止 */
  const start = (work, by) => {
    const mine = run = { by };
    last = blocked = undefined;
    handing = true;
    mine.work = (async () => work())();
    handing = false;
    // 要模型接着做的命令，当场就把话交给它、叫醒了它
    mine.asks = !by || main.status === "running";
    report(main, { running: true, by, asks: mine.asks });
    // 没料到的错也报出去：没接住的会让整个 dsh 进程退出
    rest(mine).catch((error) => end(mine, { error }));
  };
  const end = (mine, outcome) => {
    if (run !== mine) return;
    record();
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
    putBack(lost.splice(0));
    return act?.();
  };

  /** 等到都歇下，报这一段歇下了 */
  const rest = async (mine) => {
    const [worked] = await Promise.allSettled([mine.work]);
    const busy = () => run !== mine || line.size > 0 || main.status === "running";
    while (run === mine) {
      // 排着有要接手、要停下的，这一段就归它了结；它没办成，再接着等
      await (line.size > 0 ? tail : atRest());
      if (busy()) continue;
      if (owed()) {
        // 叫醒它看：最后一句重新交一次，它连别的一起取走
        const message = unread().at(-1);
        main.inbox.remove(message.id);
        main.steer(message);
        continue;
      }
      if (await handedBack(ctx, main) || busy() || owed()) continue;
      if (!pursuing(ctx, main)) return end(mine, worked.status === "rejected" ? { error: worked.reason } : outcome());
      // 两轮之间歇着，目标还在自动往下做：等下一轮开始
      await changed.promise;
    }
  };

  /** 停下会话手上的与目标，子代理接着干；还没看到的留着 */
  const halt = () => {
    ctx.get("goals")?.disarm(main);
    main.cancel({ kind: "user" }, { keepInbox: true });
  };

  const takeOver = async (prepare, hand, by) => {
    // 准备好了才拦，只拦主会话
    const place = inLine(() => false);
    try {
      const ready = await prepare();
      place.holds = (agent) => agent === main;
      halt();
      await place.turn;
      // 排在前面的命令可能刚开了头：定下目标、开始压缩
      halt();
      await atRest(() => {
        if (place.stopped) throw failure("stopped before it began", dropped);
        // 攒着的并到一起：排到下一轮的，dsh 一轮只取一句
        for (const message of main.inbox.nextTurn) {
          main.inbox.remove(message.id);
          main.inject(message);
        }
        place.leave();
        start(() => hand(ready), by);
      });
    } finally { place.leave(); }
  };

  return {
    open(agent) {
      for (const kept of [said, owing, taken]) kept.clear();
      lost.length = 0;
      if (run) end(run, cancelled);
      main = agent;
      // 上回进程是被杀掉的，没来得及写
      for (const message of unread()) if (message.source.kind === "user") said.set(message.id, message);
      record();
    },
    /** 插得进在跑的这一轮：没有谁排着要接手、要停下 */
    get steerable() { return main.status === "running" && line.size === 0; },
    say: (compose, by) => takeOver(compose, (message) => main.steer(message), by),
    command: (execute, by) => takeOver(async () => {}, execute, by),
    async stop() {
      if (!main) return;
      const place = inLine(() => true), cancel = () => { for (const each of ctx.agents.list()) each.cancel({ kind: "user" }); };
      for (const each of line) each.stopped = true;
      try {
        ctx.get("goals")?.disarm(main);
        cancel();
        await place.turn;
        await atRest(() => {
          // 不等子代理停完：退出时等不了那么久
          record();
          // 停下的各给派它的留一句“被停下了”，停的这会儿做完的后台命令也交来结果：占住它，清到没有谁再交来，不叫醒谁、也不混进他的下一句
          return main.runMaintenance(async () => {
            do cancel(); while (await handedBack(ctx, main));
          });
        });
      } finally { place.leave(); }
      if (run) end(run, cancelled);
    },
  };
}

/** 等它派出还在干的子代理都交回；等到了谁就回 true。dsh 0.3 改叫 `waitForTreeWork` */
async function handedBack(ctx, agent) {
  const subagents = ctx.get("subagents");
  return (subagents?.waitForTreeWork ?? subagents?.waitForChildren)?.call(subagents, agent);
}

/** 目标在自动一轮接一轮地做（`goal-round-driver`） */
function pursuing(ctx, agent) {
  const goal = ctx.get("goals")?.get(agent);
  return goal?.phase === "active" && goal.activation === "armed";
}

/** 没做成（JSON-RPC 的 internal error，同 dsh-acp） */
export const internal = -32603;

export function failure(message, code = -32000) {
  return Object.assign(new Error(message), { code });
}
