// 30 秒横版演示片，中英两版（竖版在 Social.tsx，都登记在 Root.tsx）。字、天、标题这些两边共用的从这里导出。素材与渲染、压缩都在 design/video/make.sh。
import React from "react";
import { AbsoluteFill, Img, OffthreadVideo, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig, Easing } from "remotion";

export type Lang = "en" | "zh";
export const FPS = 30;
export const DURATION = 32 * FPS;

export const T = {
	en: {
		hook: ["Stop babysitting", "your agents."],
		steps: [
			["Say it.", "Tell Cue what you want, on your Mac or your phone."],
			["Cue hands it off.", "A task, a session, the agent you already use."],
			["Cue sees it through.", "It checks the evidence and tells you how it went."],
		],
		glance: ["Know who’s waiting", "without opening the app."],
		glanceSub: "Dynamic Island, Lock Screen, widgets.",
		end: ["Say it once.", "Cue sees it through."],
		cta: "Download for Mac at cue-pad.com",
		note: "Free and open source · macOS 26 · iPhone beta on TestFlight",
	},
	zh: {
		hook: ["别再盯着", "Agent。"],
		steps: [
			["说一句。", "在 Mac 或手机上，对 Cue 说要做什么。"],
			["Cue 派活。", "建任务、开会话，交给你已经在用的 Agent。"],
			["盯到做完。", "查一遍证据，用一两句话告诉你结果。"],
		],
		glance: ["不开 App，", "也知道谁在等你。"],
		glanceSub: "灵动岛、锁屏实时活动、小组件。",
		end: ["说一句，", "Cue 替你盯到做完。"],
		cta: "在 cue-pad.com 下载 Mac 版",
		note: "免费开源 · macOS 26 · iPhone 公测在 TestFlight",
	},
};

export const font = '-apple-system, "SF Pro Display", "PingFang SC", system-ui, sans-serif';
const ease = Easing.bezier(0.16, 1, 0.3, 1);
export const rise = (f: number, start: number, len = 18) => interpolate(f, [start, start + len], [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp", easing: ease });

/** 全片一直铺着的天：黄昏慢慢入夜，像这一晚过去了。 */
export const Sky: React.FC<{ shape: "wide" | "tall"; nightAt?: [number, number] }> = ({ shape, nightAt }) => {
	const f = useCurrentFrame();
	const { durationInFrames } = useVideoConfig();
	const drift = interpolate(f, [0, durationInFrames], [0, -60]);
	const style: React.CSSProperties = { position: "absolute", width: "100%", height: "100%", objectFit: "cover", objectPosition: "50% 70%", imageRendering: "pixelated", translate: `0 ${drift}px`, scale: "1.08" };
	return (
		<AbsoluteFill style={{ background: "#14143a" }}>
			<Img src={staticFile(`dusk-hero-${shape}.png`)} style={style} />
			{nightAt && <Img src={staticFile(`night-hero-${shape}.png`)} style={{ ...style, opacity: interpolate(f, nightAt, [0, 1], { extrapolateLeft: "clamp", extrapolateRight: "clamp" }) }} />}
		</AbsoluteFill>
	);
};

export const Headline: React.FC<{ lines: string[]; at: number; size?: number; dim?: boolean }> = ({ lines, at, size = 112, dim = true }) => {
	const f = useCurrentFrame();
	return (
		<div style={{ fontFamily: font, fontWeight: 700, fontSize: size, lineHeight: 1.05, letterSpacing: "-0.02em", color: "#fff" }}>
			{lines.map((line, i) => (
				<div key={i} style={{ opacity: rise(f, at + i * 8), translate: `0 ${(1 - rise(f, at + i * 8)) * 28}px`, color: i > 0 && dim ? "rgba(255,255,255,.72)" : "#fff" }}>
					{line}
				</div>
			))}
		</div>
	);
};

const Hook: React.FC<{ t: (typeof T)["en"] }> = ({ t }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const pop = spring({ frame: f - 14, fps, config: { damping: 12, stiffness: 140 } });
	const out = interpolate(f, [70, 88], [1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
	return (
		<AbsoluteFill style={{ alignItems: "center", justifyContent: "center", opacity: out }}>
			<div style={{ display: "flex", alignItems: "center", gap: 64 }}>
				<Img src={staticFile("welcome-400.webp")} style={{ width: 260, scale: `${pop}`, rotate: `${(1 - pop) * -12}deg` }} />
				<Headline lines={t.hook} at={0} size={128} dim={false} />
			</div>
		</AbsoluteFill>
	);
};

/** 真机录屏：一句话发给 Cue → 建任务、开会话 → 回话、带证据交卷。三句字幕跟着录屏里的那一刻换。 */
const Flow: React.FC<{ t: (typeof T)["en"]; lang: Lang }> = ({ t, lang }) => {
	const f = useCurrentFrame();
	const cuts = [0, 160, 340];
		const enter = rise(f, 0, 24);
	const out = interpolate(f, [455, 480], [1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
	const zoom = interpolate(f, [0, 480], [1, 1.05]);
	return (
		<AbsoluteFill style={{ opacity: out }}>
			<div style={{ position: "absolute", left: 180, top: 330, width: 820 }}>
				{t.steps.map(([title, sub], i) => {
					const a = rise(f, cuts[i] + 6, 16);
					const gone = i < 2 ? interpolate(f, [cuts[i + 1] - 8, cuts[i + 1]], [1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" }) : 1;
					return (
						<div key={i} style={{ position: "absolute", top: 0, opacity: Math.min(a, gone), translate: `0 ${(1 - a) * 24}px` }}>
							<div style={{ fontFamily: font, fontSize: 30, fontWeight: 600, color: "rgba(255,255,255,.6)", marginBottom: 18 }}>{`${i + 1} / 3`}</div>
							<div style={{ fontFamily: font, fontSize: 104, fontWeight: 700, letterSpacing: "-0.02em", color: "#fff", lineHeight: 1.05 }}>{title}</div>
							<div style={{ fontFamily: font, fontSize: 40, lineHeight: 1.4, color: "rgba(255,255,255,.86)", marginTop: 28, maxWidth: 760 }}>{sub}</div>
						</div>
					);
				})}
			</div>
			<div
				style={{
					position: "absolute", right: 230, top: 36, width: 462, padding: 12, borderRadius: 64, background: "#050507",
					boxShadow: "0 0 0 2px rgba(255,255,255,.16), 0 60px 120px -40px rgba(0,0,0,.7)",
					translate: `0 ${(1 - enter) * 120}px`, scale: `${zoom}`, transformOrigin: "50% 30%",
				}}
			>
				<div style={{ borderRadius: 54, overflow: "hidden", aspectRatio: "600 / 1304" }}>
					<OffthreadVideo src={staticFile(`ios-${lang}.mp4`)} muted style={{ width: "100%", display: "block" }} />
				</div>
			</div>
		</AbsoluteFill>
	);
};

const Glance: React.FC<{ t: (typeof T)["en"]; lang: Lang }> = ({ t, lang }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const drop = spring({ frame: f - 10, fps, config: { damping: 15, stiffness: 120 } });
	const up = spring({ frame: f - 34, fps, config: { damping: 16, stiffness: 110 } });
	const side = spring({ frame: f - 52, fps, config: { damping: 16, stiffness: 110 } });
	const out = interpolate(f, [195, 215], [1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
	const card: React.CSSProperties = { position: "absolute", filter: "drop-shadow(0 30px 50px rgba(0,0,0,.45))" };
	return (
		<AbsoluteFill style={{ opacity: out }}>
			<div style={{ position: "absolute", left: 180, top: 150, maxWidth: 800 }}>
				<Headline lines={t.glance} at={4} size={84} />
				<div style={{ fontFamily: font, fontSize: 38, color: "rgba(255,255,255,.82)", marginTop: 30, opacity: rise(f, 30) }}>{t.glanceSub}</div>
			</div>
			<Img src={staticFile(`island-${lang}.webp`)} style={{ ...card, right: 150, top: 90, width: 620, borderRadius: "13.8% / 31%", translate: `0 ${(drop - 1) * 380}px`, scale: `${0.7 + 0.3 * drop}`, transformOrigin: "50% 0" }} />
			<Img src={staticFile(`lock-${lang}.webp`)} style={{ ...card, right: 150, top: 440, width: 620, borderRadius: "6.5% / 15%", translate: `0 ${(1 - up) * 700}px` }} />
			<Img src={staticFile(`widget-${lang}.webp`)} style={{ ...card, left: 180, top: 640, width: 560, borderRadius: "7% / 15%", translate: `${(side - 1) * 900}px 0` }} />
		</AbsoluteFill>
	);
};

const End: React.FC<{ t: (typeof T)["en"] }> = ({ t }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const land = spring({ frame: f - 12, fps, config: { damping: 11, stiffness: 120 } });
	return (
		<AbsoluteFill style={{ opacity: rise(f, 0, 20) }}>
			<Img src={staticFile("night-wide.png")} style={{ position: "absolute", width: "100%", height: "100%", objectFit: "cover", imageRendering: "pixelated" }} />
			{/* 夜空原图里那朵小云在 38.5% 高处，Cue 落在它上面 */}
			<Img src={staticFile("hello-400.webp")} style={{ position: "absolute", left: "50%", top: "38.5%", width: 190, translate: `-52% calc(-100% + ${(1 - land) * -260}px)` }} />
			<div style={{ position: "absolute", top: 70, width: "100%", textAlign: "center" }}>
				<div style={{ display: "inline-block", textAlign: "center" }}>
					<Headline lines={t.end} at={20} size={88} />
				</div>
			</div>
			<div style={{ position: "absolute", top: "50%", width: "100%", textAlign: "center", opacity: rise(f, 44), translate: `0 ${(1 - rise(f, 44)) * 20}px` }}>
				<div style={{ display: "inline-block", fontFamily: font, fontSize: 52, fontWeight: 650, color: "#141416", background: "#fff", padding: "26px 56px", borderRadius: 999, boxShadow: "0 20px 60px -20px rgba(0,0,0,.6)" }}>{t.cta}</div>
				<div style={{ fontFamily: font, fontSize: 32, color: "rgba(255,255,255,.85)", marginTop: 34 }}>{t.note}</div>
			</div>
		</AbsoluteFill>
	);
};

export const Film: React.FC<{ lang: Lang }> = ({ lang }) => {
	const t = T[lang];
	return (
		<AbsoluteFill style={{ background: "#000", textShadow: "0 2px 28px rgba(24,12,70,.5)" }}>
			<Sky shape="wide" nightAt={[16 * FPS, 21 * FPS]} />
			<Sequence durationInFrames={90}><Hook t={t} /></Sequence>
			<Sequence from={78} durationInFrames={480}><Flow t={t} lang={lang} /></Sequence>
			<Sequence from={545} durationInFrames={215}><Glance t={t} lang={lang} /></Sequence>
			<Sequence from={750}><End t={t} /></Sequence>
		</AbsoluteFill>
	);
};

