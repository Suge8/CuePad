<script lang="ts">
	import type { Copy } from './copy';
	import { macDownload, testflight, repo, contributing, discussions } from './links';
	import { agents } from './agents';
	import Shot from './Shot.svelte';
	import Nav from './Nav.svelte';
	import Hero from './Hero.svelte';
	import Cue from './Cue.svelte';

	let { t }: { t: Copy } = $props();

	let step = $state(0);
	let playing = $state(false);
	let tier = $state(1);
	let steps: HTMLElement[] = $state([]);

	$effect(() => {
		const seen = new IntersectionObserver(
			(entries) => {
				for (const entry of entries) if (entry.isIntersecting) step = steps.indexOf(entry.target as HTMLElement);
			},
			{ rootMargin: '-45% 0px -45% 0px' }
		);
		for (const el of steps) seen.observe(el);
		return () => seen.disconnect();
	});

	const stepShots = ['say', 'session', 'cue'] as const;

	function keys(event: KeyboardEvent) {
		const move = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
		if (!move) return;
		event.preventDefault();
		tier = (tier + move + 3) % 3;
		(event.currentTarget as HTMLElement).querySelectorAll('button')[tier]?.focus();
	}
</script>

<svelte:head>
	<title>{t.meta.title}</title>
	<meta name="description" content={t.meta.description} />
	<meta property="og:title" content={t.meta.title} />
	<meta property="og:description" content={t.meta.description} />
	<link rel="alternate" hreflang="en" href="https://cue-pad.com/" />
	<link rel="alternate" hreflang="zh-CN" href="https://cue-pad.com/zh" />
	<link rel="preload" as="image" href="/sky/dusk-hero-wide.png" media="(prefers-color-scheme: light) and (min-width: 760px)" />
	<link rel="preload" as="image" href="/sky/night-hero-wide.png" media="(prefers-color-scheme: dark) and (min-width: 760px)" />
</svelte:head>

<Nav {t} />

<main>
	<Hero {t} />

	<section class="how" aria-labelledby="how-title">
		<h2 id="how-title">{t.how.title}</h2>
		<figure class="film">
			{#if playing}
				<!-- svelte-ignore a11y_media_has_caption -->
				<video src="/video/cuepad-demo-{t.lang}.mp4" poster="/video/poster-{t.lang}-1280.webp" autoplay muted controls playsinline aria-label={t.film.label}></video>
			{:else}
				<button onclick={() => (playing = true)}>
					<img
						src="/video/poster-{t.lang}-1280.webp"
						srcset="/video/poster-{t.lang}-640.webp 640w, /video/poster-{t.lang}-960.webp 960w, /video/poster-{t.lang}-1280.webp 1280w"
						sizes="(min-width: 1200px) 1120px, 92vw"
						alt=""
						width="1280"
						height="720"
						loading="lazy"
						fetchpriority="low"
					/>
					<span class="play">
						<svg viewBox="0 0 24 24" width="20" height="20" fill="currentColor" aria-hidden="true"><path d="M8 5.5v13l11-6.5z" /></svg>
						{t.film.play}
					</span>
				</button>
			{/if}
		</figure>
		<div class="how-grid">
			<ol>
				{#each t.how.steps as s, i}
					<li bind:this={steps[i]} class:on={step === i}>
						<span class="num" aria-hidden="true">{i + 1}</span>
						<h3>{s.title}</h3>
						<p>{s.body}</p>
						<figure class="inline">
							<Shot name={stepShots[i]} lang={t.lang} alt={s.shot} sizes={stepShots[i] === 'session' ? '(min-width: 960px) 1px, 92vw' : '(min-width: 960px) 1px, 300px'} class="frame {stepShots[i]}" />
						</figure>
					</li>
				{/each}
			</ol>
			<div class="stage" aria-hidden="true">
				{#each t.how.steps as s, i}
					<figure class:on={step === i} class={stepShots[i]}>
						<Shot name={stepShots[i]} lang={t.lang} alt="" sizes="(min-width: 960px) 520px, 1px" class="frame" />
					</figure>
				{/each}
			</div>
		</div>
	</section>

	<section class="tiers" aria-labelledby="tiers-title">
		<h2 id="tiers-title">{t.tiers.title}</h2>
		<p class="lead">{t.tiers.lead}</p>
		<!-- svelte-ignore a11y_interactive_supports_focus -->
		<div class="switch" role="tablist" aria-label={t.tiers.label} tabindex="-1" onkeydown={keys} style="--at: {tier}">
			<span class="thumb" aria-hidden="true"></span>
			{#each t.tiers.items as item, i}
				<button
					role="tab"
					id="tier-{i}"
					aria-selected={tier === i}
					aria-controls="tier-panel"
					tabindex={tier === i ? 0 : -1}
					onclick={() => (tier = i)}
				>
					<Cue size={22} muted={i === 0} />
					{item.name}
				</button>
			{/each}
		</div>
		<div class="tier-panel" id="tier-panel" role="tabpanel" aria-labelledby="tier-{tier}">
			{#key tier}
				<p class="gist">{t.tiers.items[tier].gist}</p>
				<p class="body">{t.tiers.items[tier].body}</p>
			{/key}
		</div>
		<div class="always">
			<h3>{t.tiers.alwaysTitle}</h3>
			<p>{t.tiers.always}</p>
		</div>
	</section>

	<section class="phone" aria-labelledby="phone-title">
		<picture class="night" aria-hidden="true">
			<source media="(min-width: 760px)" srcset="/sky/night-wide.png" />
			<img src="/sky/night-tall.png" alt="" width="360" height="540" loading="lazy" />
		</picture>
		<div class="phone-copy">
			<h2 id="phone-title">{t.phone.title}</h2>
			<p>{t.phone.body}</p>
		</div>
		<div class="phone-stage">
			<figure class="handset">
				<Shot name="phone" lang={t.lang} alt={t.phone.cue} sizes="(min-width: 960px) 300px, 62vw" />
				<Shot name="island" lang={t.lang} alt={t.phone.island} sizes="(min-width: 960px) 440px, 84vw" class="island" />
			</figure>
			<figure class="activity">
				<Shot name="activity" lang={t.lang} alt="" sizes="(min-width: 960px) 380px, 86vw" />
				<figcaption>{t.phone.activity}</figcaption>
			</figure>
			<figure class="widget">
				<Shot name="widget" lang={t.lang} alt="" sizes="(min-width: 960px) 380px, 86vw" />
				<figcaption>{t.phone.widgets}</figcaption>
			</figure>
		</div>
	</section>

	<section class="agents" aria-labelledby="agents-title">
		<h2 id="agents-title">{t.agents.title}</h2>
		<p class="lead">{t.agents.body}</p>
		<ul>
			{#each agents as agent}
				<li>
					<svg viewBox="0 0 24 24" aria-hidden="true" fill="currentColor" fill-rule="evenodd">
						{#each agent.paths as d}<path {d} />{/each}
					</svg>
					{agent.name}
				</li>
			{/each}
		</ul>
		<p class="git">{t.agents.git}</p>
	</section>

	<section class="ipad" aria-label={t.native.title}>
		<figure>
			<Shot name="ipad" lang={t.lang} alt="" sizes="(min-width: 1200px) 1100px, 92vw" class="frame" />
		</figure>
		<h2>{t.native.title}</h2>
		<ul class="native">
			{#each t.native.points as point}
				<li><strong>{point.big}</strong><span>{point.body}</span></li>
			{/each}
		</ul>
	</section>

	<section class="faq" aria-labelledby="faq-title">
		<h2 id="faq-title">{t.faq.title}</h2>
		{#each t.faq.items as item}
			<article>
				<h3>{item.q}</h3>
				<div>
					{#each item.a as para}<p>{@html para}</p>{/each}
				</div>
			</article>
		{/each}
		<a class="more" href={t.privacyPath}>{t.faq.privacy}</a>
	</section>

	<section class="end" aria-labelledby="end-title">
		<picture class="night" aria-hidden="true">
			<source media="(min-width: 760px)" srcset="/sky/night-wide.png" />
			<img src="/sky/night-tall.png" alt="" width="360" height="540" loading="lazy" />
		</picture>
		<div class="end-copy">
			<h2 id="end-title">{t.end.title}</h2>
			<p>{t.end.sub}</p>
		</div>
		<div class="end-cue"><Cue size={120} pose="hello" /></div>
		<div class="cta end-cta">
			<a class="primary" href={macDownload}>{t.hero.mac}</a>
			{#if testflight}<a class="secondary" href={testflight}>{t.hero.iphone}</a>{/if}
		</div>
	</section>
</main>

<footer>
	<a href={repo}>{t.footer.source}</a>
	<a href={contributing}>{t.footer.build}</a>
	<a href="{repo}/releases">{t.footer.releases}</a>
	<a href={discussions}>{t.footer.discussions}</a>
	<a href={t.privacyPath}>{t.footer.privacy}</a>
	<span>{t.footer.license}</span>
</footer>

<style>
	main {
		overflow-x: clip;
	}
	section {
		padding: clamp(5rem, 12vw, 9rem) var(--gutter);
	}
	h2 {
		margin: 0 auto;
		max-width: 22ch;
		font-size: var(--h2);
		line-height: 1.12;
		letter-spacing: var(--tight);
		font-weight: 700;
		text-align: center;
		text-wrap: balance;
	}
	.lead {
		margin: 1.25rem auto 0;
		max-width: 40rem;
		text-align: center;
		color: var(--ink2);
		font-size: 1.125rem;
		line-height: 1.6;
		text-wrap: pretty;
	}
	:global(.frame) {
		border-radius: var(--radius);
		overflow: hidden;
		box-shadow:
			0 0 0 1px var(--hair),
			0 24px 60px -24px oklch(0 0 0 / 0.28);
	}

	.film {
		margin: clamp(2.5rem, 5vw, 4rem) auto 0;
		max-width: 1120px;
		aspect-ratio: 16 / 9;
		border-radius: var(--radius);
		overflow: hidden;
		background: #1a1a52;
		box-shadow:
			0 0 0 1px var(--hair),
			0 30px 80px -30px oklch(0 0 0 / 0.35);
	}
	.film video,
	.film img {
		display: block;
		width: 100%;
		height: 100%;
		object-fit: cover;
	}
	.film button {
		position: relative;
		display: block;
		width: 100%;
		height: 100%;
		padding: 0;
		border: 0;
		background: none;
		cursor: pointer;
	}
	/* 静帧左半是片里的字、右边是手机：播放钮放左下角，跟片里的字同一条左边线，不压字 */
	.play {
		position: absolute;
		left: 5.3%;
		bottom: 7%;
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
		height: 3rem;
		padding: 0 1.4rem 0 1.1rem;
		border-radius: 999px;
		font: 600 1rem/1 var(--font-sans);
		white-space: nowrap;
		color: #141416;
		background: #fff;
		box-shadow: 0 12px 40px -10px oklch(0.15 0.08 280 / 0.6);
		transition: scale 180ms var(--ease-state);
	}
	.film button:hover .play {
		scale: 1.04;
	}
	@media (max-width: 600px) {
		.play {
			left: 50%;
			top: 50%;
			bottom: auto;
			translate: -50% -50%;
		}
	}
	.film button:focus-visible {
		outline: 3px solid var(--signature);
		outline-offset: -3px;
	}

	/* 怎么工作：宽屏左边三步、右边钉住一块画面跟着换；窄屏每步下面跟自己的图 */
	.how-grid {
		margin: clamp(3rem, 6vw, 5rem) auto 0;
		max-width: 1120px;
		display: grid;
		gap: 4rem;
	}
	.how ol {
		list-style: none;
		margin: 0;
		padding: 0;
		display: grid;
		gap: 3.5rem;
	}
	.how li {
		display: grid;
		grid-template-columns: 2.5rem 1fr;
		column-gap: 1rem;
	}
	.num {
		grid-row: span 2;
		width: 2.25rem;
		height: 2.25rem;
		border-radius: 50%;
		display: grid;
		place-items: center;
		font-weight: 650;
		font-variant-numeric: tabular-nums;
		background: var(--fill);
		color: var(--ink2);
		transition:
			background 240ms var(--ease-state),
			color 240ms var(--ease-state);
	}
	.how h3 {
		margin: 0.2rem 0 0.5rem;
		font-size: 1.5rem;
		letter-spacing: var(--tight);
	}
	.how li p {
		margin: 0;
		color: var(--ink2);
		font-size: 1.0625rem;
		line-height: 1.65;
	}
	.inline {
		grid-column: 1 / -1;
		margin: 1.5rem 0 0;
	}
	.inline :global(.say),
	.inline :global(.cue) {
		max-width: 300px;
		margin-inline: auto;
	}
	.stage {
		display: none;
	}
	@media (min-width: 960px) {
		.how-grid {
			grid-template-columns: minmax(0, 1fr) 520px;
			align-items: start;
		}
		.how ol {
			padding-block: 18vh;
			gap: 38vh;
		}
		.how li h3 {
			color: var(--ink3);
			transition: color 240ms var(--ease-state);
		}
		.how li p {
			color: var(--ink3);
		}
		.how li.on h3 {
			color: var(--ink);
		}
		.how li.on p {
			color: var(--ink2);
		}
		.how li.on .num {
			background: var(--signature);
			color: var(--paper);
		}
		.inline {
			display: none;
		}
		.stage {
			display: grid;
			position: sticky;
			top: calc(50vh - 330px);
			height: 660px;
			place-items: center;
		}
		.stage figure {
			grid-area: 1 / 1;
			margin: 0;
			opacity: 0;
			translate: 0 12px;
			scale: 0.98;
			transition:
				opacity 320ms var(--ease-enter),
				translate 420ms var(--ease-enter),
				scale 420ms var(--ease-enter);
		}
		.stage figure.on {
			opacity: 1;
			translate: 0;
			scale: 1;
		}
		.stage .say {
			width: 300px;
		}
		.stage .session {
			width: 520px;
		}
		.stage .cue {
			width: 280px;
		}
	}

	/* 三档 */
	.tiers {
		display: grid;
		justify-items: center;
		text-align: center;
	}
	.switch {
		--w: min(11rem, 30vw);
		position: relative;
		margin-top: 2.5rem;
		display: grid;
		grid-template-columns: repeat(3, var(--w));
		padding: 4px;
		border-radius: 999px;
		background: var(--fill);
	}
	.thumb {
		position: absolute;
		top: 4px;
		left: 4px;
		width: var(--w);
		height: calc(100% - 8px);
		border-radius: 999px;
		background: var(--paper);
		box-shadow:
			0 0 0 1px var(--hair),
			0 4px 12px -2px oklch(0 0 0 / 0.1);
		translate: calc(var(--at) * 100%) 0;
		transition: translate 260ms var(--ease-move);
	}
	.switch button {
		position: relative;
		display: inline-flex;
		align-items: center;
		justify-content: center;
		gap: 0.5rem;
		height: 2.75rem;
		padding: 0 0.75rem;
		border: 0;
		border-radius: 999px;
		background: none;
		color: var(--ink2);
		font: inherit;
		font-weight: 600;
		font-size: 0.9375rem;
		white-space: nowrap;
		cursor: pointer;
		transition: color 160ms ease;
	}
	.switch button[aria-selected='true'] {
		color: var(--signature);
	}
	/* 窄屏三格放不下图标加英文名：格子铺满一行，图标收起 */
	@media (max-width: 480px) {
		.switch {
			--w: calc((100vw - 2 * var(--gutter) - 8px) / 3);
		}
		.switch button {
			padding: 0 0.25rem;
			font-size: 0.875rem;
		}
		.switch button :global(*) {
			display: none;
		}
	}
	.switch button:focus-visible {
		outline: 2px solid var(--signature);
		outline-offset: 2px;
	}
	.tier-panel {
		margin-top: 2rem;
		max-width: 36rem;
		min-height: 9.5rem;
	}
	.tier-panel p {
		animation: rise 260ms var(--ease-enter);
	}
	.gist {
		margin: 0;
		font-size: 1.375rem;
		font-weight: 650;
		letter-spacing: var(--tight);
	}
	.body {
		margin: 0.75rem 0 0;
		color: var(--ink2);
		font-size: 1.0625rem;
		line-height: 1.65;
		text-wrap: pretty;
	}
	.always {
		margin-top: 2rem;
		max-width: 40rem;
		padding: 1.5rem 1.75rem;
		border-radius: var(--radius);
		background: color-mix(in srgb, var(--waiting) 12%, var(--paper));
		text-align: left;
	}
	.always h3 {
		margin: 0 0 0.5rem;
		font-size: 1rem;
		color: var(--waiting);
	}
	.always p {
		margin: 0;
		line-height: 1.65;
		color: var(--ink2);
	}

	/* 手机：夜空里一台 iPhone，灵动岛、锁屏卡、小组件围着它 */
	.phone {
		position: relative;
		color: #fff;
		isolation: isolate;
		background: #0b1030;
	}
	.night {
		position: absolute;
		inset: 0;
		z-index: -1;
	}
	.night img {
		width: 100%;
		height: 100%;
		object-fit: cover;
		image-rendering: pixelated;
	}
	.phone-copy {
		text-align: center;
	}
	.phone h2 {
		color: #fff;
	}
	.phone-copy p {
		margin: 1.25rem auto 0;
		max-width: 40rem;
		color: oklch(1 0 0 / 0.82);
		font-size: 1.125rem;
		line-height: 1.6;
		text-wrap: pretty;
	}
	.phone-stage {
		margin: clamp(4rem, 8vw, 6rem) auto 0;
		max-width: 1120px;
		display: grid;
		gap: 3rem;
		justify-items: center;
	}
	.phone-stage figure {
		margin: 0;
	}
	.handset {
		position: relative;
		width: min(300px, 62vw);
		padding: 9px;
		border-radius: 3.1rem;
		background: #050507;
		box-shadow:
			0 0 0 1px oklch(1 0 0 / 0.16),
			0 40px 80px -30px oklch(0 0 0 / 0.7);
	}
	.handset :global(img) {
		border-radius: 2.55rem;
	}
	/* 展开的灵动岛从机身顶上长出来，比机身宽，同真机 */
	.handset :global(.island) {
		position: absolute;
		top: -2.25rem;
		left: 50%;
		width: min(440px, 84vw);
		translate: -50% 0;
		filter: drop-shadow(0 18px 30px oklch(0 0 0 / 0.5));
	}
	.handset :global(.island img) {
		border-radius: 13.8% / 31%;
	}
	.activity,
	.widget {
		width: min(380px, 86vw);
	}
	.activity :global(img) {
		border-radius: 6.5% / 15%;
	}
	.widget :global(img) {
		border-radius: 7% / 15%;
	}
	figcaption {
		margin-top: 0.9rem;
		text-align: center;
		font-size: 0.9375rem;
		color: oklch(1 0 0 / 0.78);
	}
	@media (min-width: 960px) {
		.phone-stage {
			grid-template-columns: 1fr 300px 1fr;
			align-items: center;
			column-gap: 4rem;
		}
		.handset {
			grid-column: 2;
			grid-row: 1;
		}
		.activity {
			grid-column: 1;
			grid-row: 1;
			justify-self: end;
		}
		.widget {
			grid-column: 3;
			grid-row: 1;
			justify-self: start;
		}
		.activity,
		.widget {
			width: 100%;
			max-width: 380px;
		}
	}

	/* Agent */
	.agents {
		text-align: center;
	}
	.agents ul {
		list-style: none;
		margin: 3rem auto 0;
		padding: 0;
		max-width: 60rem;
		display: flex;
		flex-wrap: wrap;
		justify-content: center;
		gap: 1rem 2.25rem;
	}
	.agents li {
		display: inline-flex;
		align-items: center;
		gap: 0.6rem;
		font-size: 1.125rem;
		font-weight: 600;
	}
	.agents svg {
		width: 1.5rem;
		height: 1.5rem;
		flex: none;
	}
	.git {
		margin: 2.5rem auto 0;
		max-width: 36rem;
		color: var(--ink3);
		line-height: 1.6;
	}

	/* iPad 与原生 */
	.ipad {
		padding-top: 0;
	}
	.ipad figure {
		margin: 0 auto 4rem;
		max-width: 1100px;
	}
	.native {
		list-style: none;
		margin: 3rem auto 0;
		padding: 0;
		max-width: 1000px;
		display: grid;
		gap: 2.5rem;
	}
	.native li {
		display: grid;
		gap: 0.5rem;
	}
	.native strong {
		font-size: 2rem;
		letter-spacing: var(--tight);
		font-weight: 700;
	}
	.native span {
		color: var(--ink2);
		line-height: 1.6;
	}
	@media (min-width: 760px) {
		.native {
			grid-template-columns: repeat(3, 1fr);
		}
	}

	/* 三个顾虑 */
	.faq {
		max-width: 1000px;
		margin: 0 auto;
	}
	.faq article {
		margin-top: 3.5rem;
		display: grid;
		gap: 1rem 3rem;
	}
	.faq h3 {
		margin: 0;
		font-size: 1.375rem;
		line-height: 1.35;
		letter-spacing: var(--tight);
	}
	.faq p {
		margin: 0 0 0.9rem;
		color: var(--ink2);
		line-height: 1.7;
	}
	.faq :global(a),
	.more {
		color: var(--signature);
		text-underline-offset: 3px;
	}
	.more {
		display: inline-block;
		margin-top: 2rem;
		font-weight: 600;
	}
	@media (min-width: 760px) {
		.faq article {
			grid-template-columns: 18rem 1fr;
		}
	}

	/* 结尾：夜里，Cue 站在那朵小云上（原图里云的位置：宽图约 38%、竖图约 36% 处） */
	.end {
		position: relative;
		isolation: isolate;
		aspect-ratio: 2 / 3;
		padding: 0;
		color: #fff;
		text-align: center;
		--cloud: 36%;
	}
	@media (min-width: 760px) {
		.end {
			aspect-ratio: 16 / 9;
			--cloud: 38.5%;
		}
	}
	.end-copy {
		position: absolute;
		inset: 7% var(--gutter) auto;
		display: grid;
		justify-items: center;
		gap: 0.9rem;
	}
	.end h2 {
		color: #fff;
	}
	.end p {
		margin: 0;
		font-size: 1.125rem;
		color: oklch(1 0 0 / 0.85);
	}
	.end-cue {
		position: absolute;
		left: 50%;
		bottom: calc(100% - var(--cloud));
		width: clamp(84px, 9vw, 128px);
		translate: -52% 0;
		--w: 100%;
	}
	.end-cta {
		position: absolute;
		inset: calc(var(--cloud) + 6%) 0 auto;
	}

	.cta {
		margin-top: 0.5rem;
	}

	footer {
		display: flex;
		flex-wrap: wrap;
		justify-content: center;
		gap: 0.75rem 1.75rem;
		padding: 2.5rem var(--gutter) 3rem;
		font-size: 0.875rem;
		color: var(--ink3);
	}
	footer a {
		color: var(--ink2);
		text-decoration: none;
	}
	footer a:hover {
		color: var(--ink);
	}

	@keyframes rise {
		from {
			opacity: 0;
			translate: 0 6px;
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.stage figure {
			translate: 0;
			scale: 1;
		}
		.tier-panel p {
			animation: none;
		}
	}
</style>
