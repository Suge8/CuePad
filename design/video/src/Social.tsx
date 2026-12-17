// 竖版 9:16 的社交平台片，中英两版：15 秒（Short）讲灵动岛上等你回答的那句点一下就答，30 秒（Tall）是横版那条叙事的竖排。
import React from "react";
import { AbsoluteFill, Img, OffthreadVideo, Sequence, interpolate, spring, staticFile, useCurrentFrame, useVideoConfig } from "remotion";
import { FPS, Headline, Sky, T as FilmCopy, font, rise, type Lang } from "./Film";

/** 只有竖版用的句子，取自落地页的 copy.ts */
const T = {
	en: {
		...FilmCopy.en,
		ask: ["The exact question waiting for you,", "in the Dynamic Island and on the Lock Screen."],
		tap: "One tap to answer.",
		tapSub: "Read sessions, answer questions and approve actions right from your phone.",
		/** 会话页截图（make.sh 拍的 ask-<语言>.png，1206×2622）里第一个选项的中心，界面一改就要重量 */
		option: [407, 1860],
	},
	zh: {
		...FilmCopy.zh,
		ask: ["等你回答的那句原话，", "在灵动岛和锁屏上。"],
		tap: "点一下就能回答。",
		tapSub: "在手机上就能看会话、回答问题、放行操作。",
		option: [283, 2008],
	},
};

/* 竖版 1080×1920：上下各 12%（230px）留给平台自己的界面，字不小于宽的 1/18（60px）。 */
export const SHORT = 15 * FPS;
export const TALL = 30 * FPS;
const SAFE = { top: 230, bottom: 1690, side: 80 };
const SMALL = 60;
const fade = (f: number, from: number, to: number) => interpolate(f, [from, to], [1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });

/** 竖版的字块：大字一到两行，下面一段 60px 的说明，贴着上沿的安全线。 */
const Caption: React.FC<{ lines: string[]; sub?: string; at: number; subAt?: number; size: number; top?: number; dim?: boolean }> = ({ lines, sub, at, subAt = at + 12, size, top = SAFE.top + 20, dim }) => {
	const f = useCurrentFrame();
	return (
		<div style={{ position: "absolute", left: SAFE.side, right: SAFE.side, top }}>
			<Headline lines={lines} at={at} size={size} dim={dim} />
			{sub && <div style={{ fontFamily: font, fontSize: SMALL, lineHeight: 1.3, color: "rgba(255,255,255,.86)", marginTop: 24, opacity: rise(f, subAt), translate: `0 ${(1 - rise(f, subAt)) * 20}px` }}>{sub}</div>}
		</div>
	);
};

/** 手指点下去：先压一个实心点，再荡开一圈。 */
const Touch: React.FC<{ at: number; x: number; y: number }> = ({ at, x, y }) => {
	const f = useCurrentFrame();
	const press = interpolate(f, [at, at + 6, at + 12, at + 20], [0, 1, 1, 0], { extrapolateLeft: "clamp", extrapolateRight: "clamp" });
	const ring = rise(f, at + 8, 22);
	const dot: React.CSSProperties = { position: "absolute", left: x, top: y, borderRadius: "50%", translate: "-50% -50%" };
	return (
		<>
			<div style={{ ...dot, width: 96, height: 96, background: "rgba(255,255,255,.55)", boxShadow: "0 0 0 3px rgba(20,20,22,.25)", opacity: press, scale: `${1 - 0.15 * press}` }} />
			<div style={{ ...dot, width: 96 + ring * 160, height: 96 + ring * 160, border: "7px solid #fff", boxShadow: "0 0 24px rgba(0,0,0,.35)", opacity: f < at + 8 ? 0 : 1 - ring * ring }} />
		</>
	);
};

const PAD = 12;
/** 竖版里的手机：黑边框里装一段录屏或一张截图，高度按宽度与画面比例算。fade 给出时上沿那一段渐隐进天里（相对手机上沿的像素）。 */
const Phone: React.FC<{ top: number; width: number; aspect: [number, number]; fade?: [number, number]; style?: React.CSSProperties; children: React.ReactNode }> = ({ top, width, aspect: [w, h], fade: edge, style, children }) => {
	const mask = edge && `linear-gradient(to bottom, transparent ${edge[0]}px, #000 ${edge[1]}px)`;
	return (
		<div style={{ position: "absolute", left: (1080 - width) / 2, top, width, padding: PAD, borderRadius: 64, background: "#050507", boxShadow: "0 0 0 2px rgba(255,255,255,.16), 0 60px 120px -40px rgba(0,0,0,.7)", maskImage: mask, ...style }}>
			<div style={{ borderRadius: 54, overflow: "hidden", aspectRatio: `${w} / ${h}` }}>{children}</div>
		</div>
	);
};
const phoneHeight = (width: number, [w, h]: [number, number]) => ((width - 2 * PAD) * h) / w + 2 * PAD;
const phoneWidth = (height: number, [w, h]: [number, number]) => ((height - 2 * PAD) * w) / h + 2 * PAD;

const card: React.CSSProperties = { position: "absolute", filter: "drop-shadow(0 30px 50px rgba(0,0,0,.45))" };

/** 竖版字窄，长句要折行：网址不从连字符处断开。 */
const Unbroken: React.FC<{ text: string }> = ({ text }) => (
	<>{text.split(/(cue-pad\.com)/).map((part, i) => (part === "cue-pad.com" ? <span key={i} style={{ whiteSpace: "nowrap" }}>{part}</span> : part))}</>
);

/** 竖版收尾：夜空，Cue 落在那朵小云上（night-tall 里云在 35%–38.5% 高处、横向 49%）。 */
const TallEnd: React.FC<{ title: string[]; titleSize: number; action: string; actionSize: number; foot?: string; note?: Lang }> = ({ title, titleSize, action, actionSize, foot, note }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const land = spring({ frame: f - 8, fps, config: { damping: 11, stiffness: 120 } });
	const act = rise(f, 18);
	return (
		<AbsoluteFill style={{ opacity: rise(f, 0, 12) }}>
			<Img src={staticFile("night-tall.png")} style={{ position: "absolute", width: "100%", height: "100%", objectFit: "cover", imageRendering: "pixelated" }} />
			<Img src={staticFile("hello-400.webp")} style={{ position: "absolute", left: "49%", top: "36.5%", width: 230, translate: `-52% calc(-100% + ${(1 - land) * -300}px)` }} />
			<div style={{ position: "absolute", left: SAFE.side, right: SAFE.side, top: SAFE.top + 10, textAlign: "center" }}>
				<Headline lines={title} at={4} size={titleSize} dim={false} />
			</div>
			<div style={{ position: "absolute", left: 40, right: 40, top: 790, textAlign: "center", textWrap: "balance", opacity: act, translate: `0 ${(1 - act) * 20}px` }}>
				<div style={{ display: "inline-block", fontFamily: font, fontSize: actionSize, fontWeight: 650, lineHeight: 1.2, color: "#141416", background: "#fff", padding: "24px 52px", borderRadius: 60, boxShadow: "0 20px 60px -20px rgba(0,0,0,.6)" }}><Unbroken text={action} /></div>
				{foot && <div style={{ fontFamily: font, fontSize: SMALL, lineHeight: 1.3, color: "rgba(255,255,255,.88)", marginTop: 40 }}><Unbroken text={foot} /></div>}
				{note && <Note lang={note} />}
			</div>
		</AbsoluteFill>
	);
};

/** 收尾按钮下的两行小字；底下的云亮，垫一层夜空色的渐暗。横版那一行（Film.tsx 的 note）在竖屏按最小字号一行放不下，这里是它的短写。 */
const NOTE: Record<Lang, [string, string]> = {
	en: ["Free and open source", "macOS 26 · iPhone beta"],
	zh: ["免费开源", "macOS 26 · iPhone 公测"],
};
const Note: React.FC<{ lang: Lang }> = ({ lang }) => {
	const [first, second] = NOTE[lang];
	return (
		<div style={{ display: "inline-block", marginTop: 24, padding: "20px 40px 28px", borderRadius: 48, background: "radial-gradient(closest-side, rgba(16,18,62,.92), rgba(16,18,62,.78) 70%, rgba(16,18,62,0))", fontFamily: font, fontSize: SMALL, lineHeight: 1.3, color: "#fff", whiteSpace: "nowrap" }}>
			<div>{first}</div>
			<div>{second}</div>
		</div>
	);
};

/** 竖版 15 秒：灵动岛与锁屏上出现等你回答的那句话 → 点一下，会话页里就是那句和它的选项 → 名字与网址。 */
const Short: React.FC<{ lang: Lang }> = ({ lang }) => {
	const t = T[lang];
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const drop = spring({ frame: f, fps, config: { damping: 14, stiffness: 130 } });
	const up = spring({ frame: f - 30, fps, config: { damping: 16, stiffness: 110 } });
	const away = fade(f, 146, 162);
	const phoneIn = spring({ frame: f - 156, fps, config: { damping: 16, stiffness: 100 } });
	// 会话页截图上半截是空的：手机放大到接近画面宽、底边落在安全线上，只露出下半截那句提问与选项，上沿渐隐进天里
	const ask: [number, number] = [1206, 2622];
	const width = 960;
	const top = SAFE.bottom - phoneHeight(width, ask);
	const scale = (width - 2 * PAD) / ask[0];
	const [x, y] = t.option;
	return (
		<AbsoluteFill style={{ background: "#000", textShadow: "0 2px 28px rgba(24,12,70,.5)" }}>
			<Sky shape="tall" />
			<Sequence durationInFrames={162}>
				<AbsoluteFill style={{ opacity: away }}>
					<Caption lines={t.ask} at={0} size={80} />
					<Img src={staticFile(`island-${lang}.webp`)} style={{ ...card, left: SAFE.side, top: 780, width: 920, borderRadius: "13.8% / 31%", translate: `0 ${(drop - 1) * 500}px`, scale: `${(0.75 + 0.25 * drop) * (1 + 0.06 * (1 - away))}` }} />
					<Img src={staticFile(`lock-${lang}.webp`)} style={{ ...card, left: SAFE.side, top: 1235, width: 920, borderRadius: "6.5% / 15%", translate: `0 ${(1 - up) * 900}px` }} />
					<Touch at={124} x={540} y={985} />
				</AbsoluteFill>
			</Sequence>
			<Sequence from={162} durationInFrames={228}>
				<AbsoluteFill style={{ opacity: fade(f, 348, 362) }}>
					<Caption lines={[t.tap]} sub={t.tapSub} at={0} subAt={78} size={100} />
					<Phone top={top} width={width} aspect={ask} fade={[660 - top, 840 - top]} style={{ translate: `0 ${(1 - phoneIn) * 1200}px` }}>
						<Img src={staticFile(`ask-${lang}.png`)} style={{ width: "100%", display: "block" }} />
					</Phone>
					<Touch at={60} x={(1080 - width) / 2 + PAD + x * scale} y={top + PAD + y * scale} />
				</AbsoluteFill>
			</Sequence>
			<Sequence from={360}>
				<TallEnd title={["CuePad"]} titleSize={150} action="cue-pad.com" actionSize={96} foot={t.end.join(lang === "zh" ? "" : " ")} />
			</Sequence>
		</AbsoluteFill>
	);
};

/** 竖版 30 秒：横版的同一条叙事，手机录屏放大居中，字在上沿。 */
const Tall: React.FC<{ lang: Lang }> = ({ lang }) => {
	const t = T[lang];
	return (
		<AbsoluteFill style={{ background: "#000", textShadow: "0 2px 28px rgba(24,12,70,.5)" }}>
			<Sky shape="tall" nightAt={[525, 660]} />
			<Sequence durationInFrames={78}><TallHook t={t} /></Sequence>
			<Sequence from={66} durationInFrames={480}><TallFlow t={t} lang={lang} /></Sequence>
			<Sequence from={546} durationInFrames={189}><TallGlance t={t} lang={lang} /></Sequence>
			<Sequence from={725}>
				<TallEnd title={t.end} titleSize={96} action={t.cta} actionSize={SMALL} note={lang} />
			</Sequence>
		</AbsoluteFill>
	);
};

const TallHook: React.FC<{ t: (typeof T)["en"] }> = ({ t }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const pop = spring({ frame: f, fps, config: { damping: 12, stiffness: 140 } });
	return (
		<AbsoluteFill style={{ alignItems: "center", justifyContent: "center", opacity: fade(f, 62, 78), gap: 56 }}>
			<Img src={staticFile("welcome-400.webp")} style={{ width: 320, scale: `${pop}`, rotate: `${(1 - pop) * -12}deg` }} />
			<div style={{ textAlign: "center", padding: `0 ${SAFE.side}px` }}>
				<Headline lines={t.hook} at={0} size={120} dim={false} />
			</div>
		</AbsoluteFill>
	);
};

const TallFlow: React.FC<{ t: (typeof T)["en"]; lang: Lang }> = ({ t, lang }) => {
	const f = useCurrentFrame();
	const cuts = [0, 160, 340];
	const enter = rise(f, 0, 24);
	const zoom = interpolate(f, [0, 480], [1, 1.04]);
	const top = 580;
	return (
		<AbsoluteFill style={{ opacity: fade(f, 455, 480) }}>
			{t.steps.map(([title, sub], i) => {
				const gone = i < 2 ? fade(f, cuts[i + 1] - 8, cuts[i + 1]) : 1;
				return (
					<AbsoluteFill key={i} style={{ opacity: f < cuts[i] ? 0 : gone }}>
						<Caption lines={[title]} sub={sub} at={cuts[i] + 6} size={84} />
					</AbsoluteFill>
				);
			})}
			<Phone top={top} width={phoneWidth(SAFE.bottom - top, [600, 1304])} aspect={[600, 1304]} style={{ translate: `0 ${(1 - enter) * 160}px`, scale: `${zoom}`, transformOrigin: "50% 30%" }}>
				<OffthreadVideo src={staticFile(`ios-${lang}.mp4`)} muted style={{ width: "100%", display: "block" }} />
			</Phone>
		</AbsoluteFill>
	);
};

// 三张卡上下排开、同宽，宽度取刚好放进字下面到下沿安全线那一段的值。高宽比是 design/tools/landing-shots.py 裁岛、锁屏、小组件的尺寸，那边改了跟着改
const STACK = { top: 650, gap: 28, ratios: [484 / 1088, 468 / 1088, 510 / 1090] };
const stacked: React.CSSProperties = { width: Math.min(920, (SAFE.bottom - STACK.top - 2 * STACK.gap) / STACK.ratios.reduce((a, b) => a + b)), filter: card.filter };

const TallGlance: React.FC<{ t: (typeof T)["en"]; lang: Lang }> = ({ t, lang }) => {
	const f = useCurrentFrame();
	const { fps } = useVideoConfig();
	const drop = spring({ frame: f - 10, fps, config: { damping: 15, stiffness: 120 } });
	const up = spring({ frame: f - 30, fps, config: { damping: 16, stiffness: 110 } });
	const side = spring({ frame: f - 48, fps, config: { damping: 16, stiffness: 110 } });
	return (
		<AbsoluteFill style={{ opacity: fade(f, 171, 189) }}>
			<Caption lines={t.glance} sub={t.glanceSub} at={4} size={80} />
			<div style={{ position: "absolute", left: 0, right: 0, top: STACK.top, display: "flex", flexDirection: "column", alignItems: "center", gap: STACK.gap }}>
				<Img src={staticFile(`island-${lang}.webp`)} style={{ ...stacked, borderRadius: "13.8% / 31%", translate: `${(drop - 1) * 1000}px 0` }} />
				<Img src={staticFile(`lock-${lang}.webp`)} style={{ ...stacked, borderRadius: "6.5% / 15%", translate: `${(1 - up) * 1000}px 0` }} />
				<Img src={staticFile(`widget-${lang}.webp`)} style={{ ...stacked, borderRadius: "7% / 15%", translate: `${(side - 1) * 1000}px 0` }} />
			</div>
		</AbsoluteFill>
	);
};

export const Social: React.FC<{ lang: Lang; cut: 15 | 30 }> = ({ lang, cut }) => (cut === 15 ? <Short lang={lang} /> : <Tall lang={lang} />);
