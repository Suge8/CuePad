<script lang="ts">
	import type { Copy } from './copy';
	import { privacy } from './privacy';
	import Nav from './Nav.svelte';

	let { t }: { t: Copy } = $props();
	const p = $derived(privacy[t.lang]);
</script>

<svelte:head>
	<title>{p.title} · CuePad</title>
	<meta name="description" content={p.intro} />
	<link rel="alternate" hreflang="en" href="https://cue-pad.com/privacy" />
	<link rel="alternate" hreflang="zh-CN" href="https://cue-pad.com/zh/privacy" />
</svelte:head>

<Nav {t} privacy />

<main>
	<h1>{p.title}</h1>
	<p class="updated">{p.updated}</p>
	<p class="intro">{p.intro}</p>
	{#each p.sections as section}
		<section>
			<h2>{section.title}</h2>
			{#each section.body as para}<p>{@html para}</p>{/each}
		</section>
	{/each}
	<a class="back" href={t.home}>{p.back}</a>
</main>

<style>
	main {
		max-width: 44rem;
		margin: 0 auto;
		padding: 3rem var(--gutter) 6rem;
	}
	h1 {
		margin: 0;
		font-size: clamp(2.25rem, 5vw, 3.25rem);
		letter-spacing: var(--tight);
	}
	.updated {
		margin: 0.75rem 0 0;
		color: var(--ink3);
		font-size: 0.9375rem;
	}
	.intro {
		margin: 2rem 0 0;
		font-size: 1.1875rem;
		line-height: 1.65;
	}
	section {
		margin-top: 2.75rem;
	}
	h2 {
		margin: 0 0 0.75rem;
		font-size: 1.25rem;
		letter-spacing: var(--tight);
	}
	p {
		margin: 0 0 0.9rem;
		line-height: 1.7;
		color: var(--ink2);
	}
	main :global(a) {
		color: var(--signature);
		text-underline-offset: 3px;
	}
	.back {
		display: inline-block;
		margin-top: 2.5rem;
		font-weight: 600;
	}
</style>
