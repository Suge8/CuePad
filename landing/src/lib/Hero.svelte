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
	/* 中文句号后不空格 */
	const gap = $derived(t.lang === 'en' ? ' ' : '');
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
		<p class="sub">
			{#each t.hero.sub as sentence}<span>{sentence}</span>{gap}{/each}
		</p>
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
		<p class="req">
			{#each t.hero.requires as sentence}<span>{sentence}</span>{gap}{/each}
		</p>
	</div>

	<div
		class="product"
		style="--phone-frame: {phoneSizes}; --phone: {shots.phone.height / shots.phone.width}; --mac-frame: {macSizes}; --mac: {shots.mac.height / shots.mac.width}"
	>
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
		--top: clamp(6.5rem, 12vh, 9rem);
		padding: var(--top) var(--gutter) 0;
		color: #fff;
		background: #1a1a52;
		overflow: clip;
		/* 云海那张图 960×227 格：窄屏上一格一像素、只取中间一段，不往小里缩（缩了网点会丢格、花掉） */
		--sea: max(227px, 100vw * 227 / 960);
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
		position: relative;
		display: grid;
		justify-items: center;
		width: 100%;
		max-width: 66rem;
		text-align: center;
	}
	/* 字排在网点天上会发毛：字后面这一片把网点糊回它本来的颜色，往下到截图前渐渐还回网点。
	   分两层各糊一次（下面那层先糊掉最细的格子，上面那层再糊开）：一次大半径的模糊在 Chrome 里先降采样，和网点打出色斑；
	   写成一层里串两个 blur()，Safari 27 只糊上面一截 */
	.intro::before,
	.intro::after {
		content: '';
		position: absolute;
		z-index: -1;
		top: calc(-1 * var(--top));
		bottom: -5rem;
		left: 50%;
		width: 100vw;
		translate: -50%;
		mask-image: linear-gradient(#000 calc(100% - 7rem), transparent);
	}
	.intro::before {
		backdrop-filter: blur(2px);
	}
	.intro::after {
		backdrop-filter: blur(12px);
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
	/* 字色都是实色：半透明的白会把底下的天色透上来，字就不干净 */
	h1 span + span {
		color: oklch(0.87 0.045 285);
	}
	.sub {
		margin: 1.5rem 0 0;
		max-width: 52rem;
		font-size: clamp(1rem, 1.4vw, 1.25rem);
		font-weight: 500;
		line-height: 1.6;
		color: oklch(0.96 0.012 285);
		text-wrap: balance;
	}
	/* 中文副标题同标题一样只在空格与标点处断行，免得"说一/句"拆开；句子按逗号切得够短，手机宽也放得下。
	   不用 balance：Safari 27 在多行段落上一均衡就不认 keep-all，把词从中间断开（标题那种一两行的不受影响） */
	:global(:lang(zh-CN)) .sub {
		word-break: keep-all;
		text-wrap: pretty;
	}
	.cta {
		margin-top: 2rem;
	}
	.req {
		margin: 1rem 0 0;
		font-size: 0.875rem;
		font-weight: 500;
		color: oklch(0.93 0.02 285);
	}
	/* 窄屏上那行要求一句一行，两边留得出空 */
	.req span {
		display: block;
	}

	.product {
		position: relative;
		/* 窄屏上 Cue 站在手机顶上、冒出约 90px：留够，不压到上面那行要求 */
		margin-top: 6.5rem;
		--frame: var(--phone-frame);
		--h: calc(var(--frame) * var(--phone));
		/* 截图露在云海上面的那一截占它高的几成；剩下的沉进云海，不占首屏的高 */
		--show: 0.6;
		width: var(--frame);
		margin-bottom: calc(var(--sea) - (1 - var(--show)) * var(--h));
		animation: surface 900ms var(--ease-enter) both;
	}
	/* 截图在云海上沿之前就淡进天里，云海的网点落在天上：网点直接洒在白底的界面上像花屏。no-clip：遮罩不裁掉图外面那圈描边与影子 */
	.device {
		display: block;
		--sea-top: calc(var(--show) * 100%);
		mask-image: linear-gradient(#000 calc(var(--sea-top) - max(0.3 * var(--sea), 4rem)), transparent calc(var(--sea-top) + 0.08 * var(--sea)));
		mask-clip: no-clip;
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
		/* 脚踩在截图上沿，不压进去（图底下留着一点空）；手机的圆角上站不住，往里站 */
		right: 17%;
		bottom: calc(100% - 0.04 * clamp(84px, 9vw, 116px));
		width: clamp(84px, 9vw, 116px);
		--w: 100%;
		animation: perch 520ms 520ms var(--ease-enter) both;
		transform-origin: 50% 100%;
	}
	@media (min-width: 760px) {
		.product {
			margin-top: clamp(3rem, 7vh, 4.5rem);
			--frame: var(--mac-frame);
			--h: calc(var(--frame) * var(--mac));
			--show: 0.46;
		}
		.device img {
			border-radius: 14px;
			aspect-ratio: 1 / var(--mac);
		}
		.perch {
			right: 11%;
		}
		.sub span {
			display: block;
		}
		.req span {
			display: inline;
		}
	}

	.sea {
		position: relative;
		z-index: 1;
		width: 100vw;
		margin-top: calc(-1 * var(--sea));
		pointer-events: none;
	}
	.sea img {
		display: block;
		width: 100%;
		height: var(--sea);
		object-fit: cover;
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
