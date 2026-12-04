// 设了 git config cuepad.mainMergeOnly true 的仓库，主检出只收合并：别的 Agent 没提交的改动常在那里，在里面改会和它们混在一起。
// 提交钩子（apple/scripts/hooks/pre-commit）到提交那一步才拦，这里在 Agent 要改主检出里的文件时就拦下，不等改完才发现提交不了。
// 只管 edit、write 两个工具；bash 里改的由提交钩子兜住。被 git 忽略的路径（apple/.derived 的产物）与解决合并冲突（MERGE_HEAD 在）放行。
import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");

function git(...args: string[]): string | undefined {
	try {
		return execFileSync("git", ["-C", root, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
	} catch {
		return undefined;
	}
}

const gitDir = git("rev-parse", "--absolute-git-dir");
const mainMergeOnly =
	gitDir !== undefined && gitDir === git("rev-parse", "--path-format=absolute", "--git-common-dir") && git("config", "--bool", "cuepad.mainMergeOnly") === "true";

export default function (pi: ExtensionAPI) {
	if (!mainMergeOnly) return;
	pi.on("tool_call", async (event, ctx) => {
		if (event.toolName !== "edit" && event.toolName !== "write") return undefined;
		const given = String(event.input.path ?? "");
		const path = relative(root, given.startsWith("~/") ? join(homedir(), given.slice(2)) : resolve(ctx.cwd, given));
		if (path.startsWith("..") || existsSync(join(gitDir!, "MERGE_HEAD")) || git("check-ignore", "-q", "--", path) !== undefined) return undefined;
		return {
			block: true,
			reason:
				"主检出只收合并，不在这里改文件（这里常有别人没提交的改动）。先开自己的检出，在那里改同一个路径、提交、经 PR 合进主干：\n" +
				`  git -C ${root} worktree add ../CuePad-wt/<名> -b feat/<名>`,
		};
	});
}
