// 测试用：别的扩展在会话歇着时用自定义消息开一轮，同 FireCode 交回子代理结果、定时提醒一类，不经 CuePad。
// 测试写 <agent 目录>/wake 时开一轮（文件随即删掉）。
import { join } from "node:path";
import { onAppear } from "./gate.ts";

export default function (pi: any) {
	const path = join(process.env.PI_CODING_AGENT_DIR!, "wake");
	pi.on("session_start", () => {
		onAppear(path, () => pi.sendMessage({ customType: "test-wake", content: "WAKE: the background job finished", display: true }, { triggerTurn: true }));
	});
}
