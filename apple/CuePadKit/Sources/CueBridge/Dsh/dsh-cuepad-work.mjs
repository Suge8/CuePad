// 会话在办的活（`dsh-cuepad.mjs` 用）。CuePad 开的会话一个进程里只有一个在用（`main`）；它派出的子代理也是 Agent，在的都是它的。
// 一段活从他的一句话、一条命令，或它自己醒来（后台命令做完了，dsh 叫醒它）起，到都歇下为止：它自己、派出的子代理、自动一轮接一轮往下做的目标，
// 要它看的也都看过了。同一时刻只有一段，结束那一刻当场调它的 `ended`（`{stopReason}`，没做成是 `{error}`），所以报出去的先后就是发生的先后。
//   `say(compose, ended)`：`compose()` 写好他的这句话（dsh 的消息），交给它
//   `command(execute, ended)`：办一条命令
//     两样都是接手：在办的那一段当场结束（`cancelled`），停下会话手上的与目标，子代理接着干；它还没看到的（子代理交回的结果、上一句）和这句一起看，
//     还没轮到的命令照样办
//   `stop()`：连子代理一起停，还没看到的、还没轮到的都不办了；回来时都停了
//   `woke(agent)`：它自己醒来了，回这一段的 `ended`
// 只用 dsh 核心的接口（名册、收件箱、取消、歇下、每步之前的钩子）；子代理模块的接口跟着版本改名、删减，等子代理交回那一处认不出就不等，不报错。

const cancelled = { stopReason: "cancelled" };

export function inProgress(ctx, woke) {
  let main, run;
  /** 最近一轮怎么收的尾；目标为什么做不下去 */
  let last, blocked;
  let changed = Promise.withResolvers();
  for (const event of ["agent/status", "goal/changed", "goal/activation-changed"]) {
    ctx.on(event, () => { changed.resolve(); changed = Promise.withResolvers(); });
  }

  /** 接手与停止一件一件办。还有没办到的，门就关着：会话不管被谁叫醒都不迈步，取走的放回去 */
  let line = Promise.resolve(), waiting = 0, stops = 0;
  const inLine = () => {
    const turn = line, done = Promise.withResolvers();
    line = done.promise;
    waiting += 1;
    return { turn, leave: () => { waiting -= 1; done.resolve(); } };
  };

  /** 收件箱里有要它看的，还没进到一步里。dsh 的模块放进来、随下一句捎上的（计划模式的说明）不算 */
  let owed = false;
  /** 取走了、还没写进对话的：这一步被停下，谁也没见过它们 */
  const taken = new Map();
  const unread = () => [...main.inbox.nextStep, ...main.inbox.nextTurn];
  const putBack = (messages) => {
    const kept = new Set(unread().map(({ id }) => id));
    for (const message of messages.toReversed()) if (!kept.has(message.id)) main.inbox.prepend("next-step", message);
    if (messages.length > 0) owed = true;
  };
  // 排在最前：关着门时别的钩子也不跑，上下文快满时有一个会先请求模型压缩
  ctx.on("agent/pre-step", async (step, next) => {
    if (step.agent !== main) return next();
    if (waiting > 0) {
      putBack(step.messages);
      return { kind: "reject" };
    }
    // 没有谁在办，它自己醒来了
    if (!run) {
      last = blocked = undefined;
      start(woke(main), rest);
    }
    owed = false;
    const decision = await next();
    // 停了的目标留下的那句，目标驱动器自己拒掉，一起取走的它放了回来却不再叫醒
    if (decision.kind === "reject" && unread().some(({ id }) => taken.has(id))) owed = true;
    return decision;
  }, { prepend: true });
  ctx.on("agent/inbox/claimed", ({ agent, message }) => { if (agent === main) taken.set(message.id, message); });
  ctx.on("session/event", (session, event) => {
    if (session !== main?.session) return;
    if (event.type === "user/message") taken.delete(event.data.id);
    if (event.type !== "turn/end") return;
    taken.clear();
    last = event.data.reason;
    // 出错的那一轮不自己重来：还没到门口就出错的，再叫醒它会一直转圈
    if (last.kind === "error" && waiting === 0) owed = false;
  });
  ctx.on("goal/changed", ({ agent, change }) => {
    if (agent === main) blocked = change.operation === "block" ? change.goal.blockedReason : undefined;
  });

  /** 开一段活，在办的那一段到此为止。没料到的错也当没做成报出去：没接住的会让整个 dsh 进程退出 */
  const start = (ended, work) => {
    if (run) end(run, cancelled);
    const mine = run = { ended };
    work(mine).catch((error) => { if (run === mine) end(mine, { error }); });
  };
  const end = (mine, outcome) => {
    if (run === mine) run = undefined;
    mine.ended(outcome);
  };
  const outcome = () => {
    if (last?.kind === "error") return { error: failure(`turn failed: ${last.error.message}`, internal) };
    if (blocked) return { error: failure(blocked.message, internal) };
    return { stopReason: "end_turn" };
  };
  /** 会话歇下的那一刻当场 `act`，中间没有谁插得进来：隔一下再动手，交回结果的子代理可能刚好又把它叫醒 */
  const atRest = async (act) => {
    do { await main.whenIdle(); } while (main.status === "running");
    return act?.();
  };

  /** 等到都歇下，那一刻当场结束这一段；被接手或停下的就不等了 */
  const rest = async (mine, result = outcome) => {
    while (run === mine) {
      await atRest();
      if (run !== mine) return;
      if (owed && unread().length > 0) {
        const message = unread().at(-1);
        main.inbox.remove(message.id);
        main.steer(message);
        continue;
      }
      if (await handedBack(ctx, main) || run !== mine || main.status === "running" || (owed && unread().length > 0)) continue;
      if (!pursuing(ctx, main)) return end(mine, result());
      // 两轮之间歇着，目标还在自动往下做：等下一轮开始
      await changed.promise;
    }
  };

  /** 停下会话手上的与目标，子代理接着干；它还没看到的留着 */
  const halt = () => {
    ctx.get("goals")?.disarm(main);
    if (main.status === "running" && unread().length > 0) owed = true;
    main.cancel({ kind: "user" }, { keepInbox: true });
    putBack([...taken.values()]);
  };

  /** 接手。轮到这一件、会话也歇下时，开门并 `hand` */
  const takeOver = async (mine, prepare, hand) => {
    const { turn, leave } = inLine(), before = stops;
    halt();
    const [ready] = await Promise.allSettled([prepare()]);
    await turn;
    // 排在前面的命令可能刚开了头：定下目标、开始压缩
    halt();
    const [done] = await Promise.allSettled([atRest(() => {
      // 攒着的并到一起：排到下一轮的，dsh 一轮只取一句
      for (const message of main.inbox.nextTurn) {
        main.inbox.remove(message.id);
        main.inject(message);
      }
      last = blocked = undefined;
      leave();
      if (ready.status === "rejected") throw ready.reason;
      // 他后来按了停止：不办了
      if (before === stops) return hand(ready.value);
    })]);
    await rest(mine, () => (done.status === "rejected" ? { error: done.reason } : outcome()));
  };

  return {
    open(agent) {
      if (run) end(run, cancelled);
      [main, owed] = [agent, false];
      taken.clear();
    },
    say: (compose, ended) => start(ended, (mine) => takeOver(mine, compose, (message) => {
      main.inject(message);
      owed = true;
    })),
    command: (execute, ended) => start(ended, (mine) => takeOver(mine, async () => {}, execute)),
    async stop() {
      const stopped = run, { turn, leave } = inLine();
      run = undefined;
      stops += 1;
      ctx.get("goals")?.disarm(main);
      for (const each of ctx.agents.list()) each.cancel({ kind: "user" });
      await turn;
      // 子代理停下时各给它留一句“被停下了”：占住它等它们交回，再清空收件箱，不叫醒它、也不混进他的下一句
      await atRest(() => main.runMaintenance(async () => {
        await handedBack(ctx, main);
        main.cancel({ kind: "user" });
      }));
      owed = false;
      leave();
      if (stopped) end(stopped, cancelled);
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
