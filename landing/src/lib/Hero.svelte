<script lang="ts">
	import type { Copy } from './copy';
	import { macDownload, testflight } from './links';
	import { shots } from './shots';
	import Cue from './Cue.svelte';

	let { t }: { t: Copy } = $props();

	const wide = '(min-width: 760px)';
	const dark = '(prefers-color-scheme: dark)';
	const set = (name: 'mac' | 'phone', theme: string) =>
		shots[name].widths.map((w) => `/shots/${name}-${t.lang}-${theme}-${w}.webp ${w}w`).join(', ');
	const macSizes = 'min(1180px, 90vw)';
	const phoneSizes = 'min(300px, 66vw)';
</script>

<section class="hero" aria-labelledby="hero-title">
	<picture class="sky" aria-hidden="true">
		<source media="{dark} and {wide}" srcset="/sky/night-hero-wide.png" />
		<source media={dark} srcset="/sky/night-hero-tall.png" />
		<source media={wide} srcset="/sky/dusk-hero-wide.png" />
		<img src="/sky/dusk-hero-tall.png" alt="" width="360" height="945" fetchpriority="high" />
	</picture>

	<div class="intro">
		<h1 id="hero-title">
			<span>{t.hero.title[0]}</span>
			<span>{t.hero.title[1]}</span>
		</h1>
		<p class="sub">{t.hero.sub}</p>
		<div class="cta">
			<a class="primary" href={macDownload}>
				<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true" fill="currentColor">
					<path
						d="M16.4 12.6c0-2.4 2-3.6 2.1-3.6-1.1-1.7-2.9-1.9-3.5-1.9-1.5-.2-2.9.9-3.7.9-.8 0-1.9-.9-3.2-.8-1.6 0-3.1 1-4 2.4-1.7 3-.4 7.3 1.2 9.7.8 1.2 1.8 2.5 3 2.4 1.2 0 1.7-.8 3.1-.8 1.5 0 1.9.8 3.2.8 1.3 0 2.2-1.2 3-2.4.9-1.4 1.3-2.7 1.3-2.8 0 0-2.5-1-2.5-3.9ZM14 5.5c.7-.8 1.1-1.9 1-3-1 0-2.1.7-2.8 1.5-.6.7-1.2 1.8-1 2.9 1.1.1 2.1-.6 2.8-1.4Z"
					/>
				</svg>
				{t.hero.mac}
			</a>
			{#if testflight}
				<a class="secondary" href={testflight}>{t.hero.iphone}</a>
			{/if}
		</div>
		<p class="req">{t.hero.requires}</p>
	</div>

	<div class="product">
		<div class="perch"><Cue size={116} pose="welcome" eager /></div>
		<picture class="device">
			<source media="{dark} and {wide}" srcset={set('mac', 'dark')} sizes={macSizes} width={shots.mac.width} height={shots.mac.height} />
			<source media={wide} srcset={set('mac', 'light')} sizes={macSizes} width={shots.mac.width} height={shots.mac.height} />
			<source media={dark} srcset={set('phone', 'dark')} sizes={phoneSizes} width={shots.phone.width} height={shots.phone.height} />
			<img
				src="/shots/phone-{t.lang}-light-800.webp"
				srcset={set('phone', 'light')}
				sizes={phoneSizes}
				alt={t.hero.shot}
				width={shots.phone.width}
				height={shots.phone.height}
				fetchpriority="high"
			/>
		</picture>
	</div>

	<picture class="sea" aria-hidden="true">
		<source media={dark} srcset="/sky/night-sea.png" />
		<img src="/sky/dusk-sea.png" alt="" width="960" height="227" />
	</picture>
</section>

<style>
	.hero {
		position: relative;
		isolation: isolate;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		justify-items: center;
		padding: clamp(6.5rem, 12vh, 9rem) var(--gutter) 0;
		color: #fff;
		background: #1a1a52;
		overflow: clip;
	}
	.sky {
		position: absolute;
		inset: 0;
		z-index: -2;
	}
	.sky img {
		width: 100%;
		height: 100%;
		object-fit: cover;
		object-position: 50% 0;
		image-rendering: pixelated;
	}

	.intro {
		display: grid;
		justify-items: center;
		width: 100%;
		max-width: 66rem;
		text-align: center;
	}
	h1 {
		margin: 0;
		font-size: var(--h1);
		line-height: 1.06;
		letter-spacing: var(--tight);
		font-weight: 700;
		text-wrap: balance;
	}
	h1 span {
		display: block;
	}
	h1 span + span {
		color: oklch(1 0 0 / 0.72);
	}
	.sub,
	.req {
		/* 网点天上细字会闪：一层贴字的暗影把字从网点里托出来 */
		text-shadow: 0 1px 10px oklch(0.2 0.1 285 / 0.55);
	}
	.sub {
		margin: 1.5rem 0 0;
		max-width: 40rem;
		font-size: clamp(1rem, 1.4vw, 1.25rem);
		font-weight: 500;
		line-height: 1.6;
		color: oklch(1 0 0 / 0.9);
		text-wrap: pretty;
	}
	/* 中文副标题同标题一样只在空格与标点处断行，免得"说一/句"拆开；句子按逗号切得够短，手机宽也放得下。
	   不加 text-wrap: balance：Safari 27 在这种多行段落上一均衡就不认 keep-all，把"卡住"从中间断开（标题那种一两行的不受影响） */
	:global(:lang(zh-CN)) .sub {
		word-break: keep-all;
	}
	.cta {
		margin-top: 2rem;
	}
	.req {
		margin: 1rem 0 0;
		font-size: 0.875rem;
		font-weight: 500;
		color: oklch(1 0 0 / 0.8);
		text-wrap: balance;
	}

	.product {
		position: relative;
		/* 窄屏上 Cue 站在手机顶上、冒出约 90px：留够，不压到上面那行要求 */
		margin-top: 6.5rem;
		width: min(300px, 66vw);
		/* 下半截沉进云海：云海盖住它，这一截不占首屏的高 */
		margin-bottom: calc(-0.5 * var(--sink));
		--sink: 230px;
		animation: surface 900ms var(--ease-enter) both;
	}
	.device {
		display: block;
	}
	.device img {
		display: block;
		width: 100%;
		height: auto;
		border-radius: 2.4rem;
		box-shadow:
			0 0 0 1px oklch(1 0 0 / 0.18),
			0 30px 80px -20px oklch(0.15 0.08 280 / 0.6);
	}
	.perch {
		position: absolute;
		right: 6%;
		bottom: calc(100% - 14px);
		width: clamp(84px, 9vw, 116px);
		--w: 100%;
		animation: perch 520ms 520ms var(--ease-enter) both;
		transform-origin: 50% 100%;
	}
	@media (min-width: 760px) {
		.product {
			margin-top: clamp(3rem, 7vh, 4.5rem);
			width: min(1180px, 90vw);
			--sink: 360px;
		}
		.device img {
			border-radius: 14px;
			aspect-ratio: 2880 / 1800;
		}
		.perch {
			right: 11%;
		}
	}

	.sea {
		position: relative;
		z-index: 1;
		width: 100vw;
		margin-top: calc(-1 * var(--sea));
		--sea: calc(100vw * 227 / 960);
		pointer-events: none;
	}
	.sea img {
		display: block;
		width: 100%;
		height: auto;
		image-rendering: pixelated;
	}

	@keyframes surface {
		from {
			translate: 0 48px;
		}
	}
	@keyframes perch {
		from {
			opacity: 0;
			translate: 0 10px;
			scale: 0.94;
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.product,
		.perch {
			animation: none;
		}
	}
</style>
