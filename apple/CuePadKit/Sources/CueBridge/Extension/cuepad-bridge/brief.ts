// CuePad 给会话的说明（`SessionBrief`，`brief` 命令交来）：怎么把文件给他看、怎么找别的会话。
// 作为一条消息接在对话后面，不写进系统提示：系统提示在整段对话的最前面，改一个字，后面全部的缓存都作废。
// Pi 自己只对声明了 `supportsMidConvoSystemMessages` 的模型改成追加（1.12.0 的 extensions.md），走网关的模型多半没有声明。
// 对话里最后一份就是现在这份时什么都不做；新对话、CuePad 更新过、被压缩掉了才补一份。只看对话本身，不另记说过没有。

import type { ContextEvent, SessionBoundaryDraft, TurnEndEvent } from "@earendil-works/pi-coding-agent";
import type { Session } from "./session.ts";

const BRIEF_TYPE = "cuepad-brief";

function missing({ brief }: Session, conversation: ContextEvent["messages"]) {
	const content = `<cuepad>\n${brief}\n</cuepad>`;
	const told = conversation.flatMap((message) => (message.role === "custom" && message.customType === BRIEF_TYPE ? [message.content] : []));
	return !brief || told.at(-1) === content ? undefined : { customType: BRIEF_TYPE, content, display: false };
}

/** 一轮开始时：Pi 把它排在他的话前面，发给模型的最后一句还是他说的。 */
export function briefAtStart(session: Session) {
	const message = missing(session, session.ctx.sessionManager.buildSessionProjection().messages);
	if (message) session.pi.sendMessage(message, { triggerTurn: false });
}

/** 一轮跑到中间：只在后面还要请求模型时补，不为它多问一次。 */
export function briefMidRun(session: Session, event: TurnEndEvent): { entries: SessionBoundaryDraft[] } | undefined {
	const message = event.toolResults.length > 0 ? missing(session, event.context.contextMessages) : undefined;
	return message && { entries: [...event.entries, { type: "custom_message", ...message }] };
}
