import { getCurrentSystemMessage } from "@earendil-works/pi-ai";
import type { Session } from "./session.ts";

/** 提示词缓存一般留不过这么久（Claude 最长 1 小时） */
const CACHE_LIFETIME = 60 * 60_000;

/** 这一轮系统提示里放哪份 CuePad 的说明。CuePad 更新后手上的比对话里的新，但系统提示在整段对话的最前面，换了后面的缓存全作废，
 * 所以先用对话里那份，等缓存凉了或刚压缩过再换。模型收得下中途的系统消息时 Pi 只把改动接在后面（1.12.0 的 `resolveTranscript`），当场就换。 */
export function briefSection({ ctx, brief }: Session): string {
	const { messages } = ctx.sessionManager.buildSessionProjection();
	const last = (role: string) => messages.findLast((message) => message.role === role)?.timestamp ?? 0;
	const cached = last("assistant") > last("compactionSummary") && Date.now() - last("assistant") < CACHE_LIFETIME;
	const appends = (ctx.model?.compat as { supportsMidConvoSystemMessages?: boolean } | undefined)?.supportsMidConvoSystemMessages;
	// 记在对话里的带着 Pi 套上的标签
	const told = getCurrentSystemMessage(messages)?.sections?.cuepad?.replace(/^<cuepad>\n|\n<\/cuepad>$/g, "");
	return told && cached && !appends ? told : brief;
}
