// 会话在办的活（`dsh-cuepad.mjs` 用）。CuePad 开的会话一个进程里只有一个在用（`main`）；它派出的子代理也是 Agent，在的都是它的。
// 一段活从他的一句话、一条命令，或它自己醒来（后台命令做完了，dsh 叫醒它）起，到都歇下为止：它自己、派出的子代理、自动一轮接一轮往下做的目标，
// 要它看的也都看过了。同一时刻只有一段，每一段的开始与歇下都由这里报（`report(agent, …)`），CuePad 照着显示：
//   `{running: true}`：开始办新的一段；在办的那一段到此为止，中间不歇下
//   `{running: false, stopReason | error}`：都歇下了（`cancelled` 是被停下的）
// 说的话、命令、停止按到的先后排成一队，一件一件办：
//   `say(compose)`：他的一句话，`compose()` 写成 dsh 的消息（图先存好）
//   `command(execute)`：一条命令；它没做成是那一段没做成
//     两样都是接手：停下会话手上的与目标，子代理接着干；会话歇下了就开始新的一段，还没看到的（子代理交回的结果、上一句）和这句一起看。
//     开始办了才回；没写成、排着时被停下的抛错，在办的那一段照旧
//   `stop()`：连子代理一起停，还没看到的、还排着的都不办了；都停了才回
// 只用 dsh 核心的接口（名册、收件箱、取消、歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，不报错。

const cancelled = { stopReason: "cancelled" };
/** 排着时他按了停止，没有办（`DshDialect.dropped`） */
const dropped = -32002;

export function inProgress(ctx, report) {
  let main;
  /** 在办的这一段；歇着就没有 */
  let run;
  /** 最近一轮怎么收的尾；目标为什么做不下去 */
  let last, blocked;
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }

  /** 排着的。`ready`：准备好了，只等会话歇下。`leave` 之后才轮到下一件，提前走的也不让后面的越过前面的 */
  const line = new Set();
  let tail = Promise.resolve();
  const inLine = () => {
    const turn = tail, done = Promise.withResolvers();
    const place = { turn, ready: false, stopped: false, leave: () => { line.delete(place); done.resolve(turn); } };
    line.add(place);
    tail = done.promise;
    return place;
  };

  /** 要它看、还没写进对话的（消息的 id）：他说的；它在跑时交到的，本来这一轮接着就会看；取走过的。歇着时放进来、随下一句捎上的（计划模式的说明）不算 */
  const owing = new Set();
  /** 这一步取走了、还没写进对话的 */
  const taken = new Map();
  /** 取走它们的那一步停下或出错了：歇下时放回去。dsh 0.3 起自己会放，0.2 丢掉 */
  const lost = [];
  const unread = () => [...main.inbox.nextStep, ...main.inbox.nextTurn];
  /** 出错的那一轮不自己重来，还没请求模型就出错的会一直转圈：留到他再说话、再办命令时看 */
  const owed = () => last?.kind !== "error" && unread().some(({ id }) => owing.has(id));
  const putBack = (messages) => {
    const kept = new Set(unread().map(({ id }) => id));
    for (const message of messages.toReversed()) if (!kept.has(message.id)) main.inbox.prepend("next-step", message);
  };
  ctx.on("agent/inbox/inserted", ({ agent, message }) => { if (agent === main && main.status === "running") owing.add(message.id); });
  ctx.on("agent/inbox/claimed", ({ agent, message }) => {
    if (agent !== main) return;
    owing.add(message.id);
    taken.set(message.id, message);
  });
  ctx.on("session/event", (session, event) => {
    if (session !== main?.session) return;
    if (event.type === "user/message") {
      owing.delete(event.data.id);
      taken.delete(event.data.id);
    }
    if (event.type !== "turn/end") return;
    last = event.data.reason;
    if (last.kind === "aborted" || last.kind === "error") lost.push(...taken.values());
    taken.clear();
  });
  ctx.on("goal/changed", ({ agent, change }) => {
    if (agent === main) blocked = change.operation === "block" ? change.goal.blockedReason : undefined;
  });

  // 有谁准备好了在等，会话不管被谁叫醒都不迈步。排在最前：别的钩子也不跑，上下文快满时有一个会先请求模型压缩
  ctx.on("agent/pre-step", async (step, next) => {
    if (step.agent !== main) return next();
    if ([...line].some(({ ready }) => ready)) {
      putBack(step.messages);
      return { kind: "reject" };
    }
    // 没有谁在办，它自己醒来了
    if (!run) start(() => {});
    return next();
  }, { prepend: true });

  /** 开始办新的一段，在办的那一段到此为止 */
  const start = (work) => {
    const mine = run = {};
    last = blocked = undefined;
    report(main, { running: true });
    // 没料到的错也报出去：没接住的会让整个 dsh 进程退出
    rest(mine, (async () => work())()).catch((error) => end(mine, { error }));
  };
  const end = (mine, outcome) => {
    if (run !== mine) return;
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

  /** 等到都歇下，报这一段歇下了。`work` 没做成是这一段没做成 */
  const rest = async (mine, work) => {
    const [worked] = await Promise.allSettled([work]);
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

  const takeOver = async (prepare, hand) => {
    const place = inLine();
    try {
      const ready = await prepare();
      place.ready = true;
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
        start(() => hand(ready));
      });
    } finally { place.leave(); }
  };

  return {
    open(agent) {
      if (run) end(run, cancelled);
      main = agent;
      owing.clear();
      taken.clear();
      lost.length = 0;
    },
    /** 插得进在跑的这一轮：没有谁排着要接手、要停下 */
    get steerable() { return main.status === "running" && line.size === 0; },
    say: (compose) => takeOver(compose, (message) => {
      owing.add(message.id);
      main.steer(message);
    }),
    command: (execute) => takeOver(async () => {}, execute),
    async stop() {
      const place = inLine();
      place.ready = true;
      for (const each of line) each.stopped = true;
      try {
        ctx.get("goals")?.disarm(main);
        for (const each of ctx.agents.list()) each.cancel({ kind: "user" });
        await place.turn;
        // 子代理停下时各给它留一句“被停下了”：占住它等它们交回，再清空收件箱，不叫醒它、也不混进他的下一句
        await atRest(() => main.runMaintenance(async () => {
          await handedBack(ctx, main);
          main.cancel({ kind: "user" });
        }));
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
