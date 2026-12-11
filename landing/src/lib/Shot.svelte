<script lang="ts">
	import { shots, type ShotName } from './shots';
	import type { Lang } from './copy';

	let {
		name,
		lang,
		alt,
		sizes,
		eager = false,
		class: className = ''
	}: { name: ShotName; lang: Lang; alt: string; sizes: string; eager?: boolean; class?: string } = $props();

	const shot = $derived(shots[name]);
	const file = (theme: string, w: number) => `/shots/${name}-${shot.lang ? lang + '-' : ''}${theme}-${w}.webp`;
	const set = (theme: string) => shot.widths.map((w) => `${file(theme, w)} ${w}w`).join(', ');
	const last = $derived(shot.widths[shot.widths.length - 1]);
</script>

<picture class={className}>
	{#if shot.dark}
		<source media="(prefers-color-scheme: dark)" srcset={set('dark')} {sizes} width={shot.width} height={shot.height} />
	{/if}
	<img
		src={file('light', last)}
		srcset={set('light')}
		{sizes}
		{alt}
		width={shot.width}
		height={shot.height}
		loading={eager ? 'eager' : 'lazy'}
		fetchpriority={eager ? 'high' : 'low'}
		decoding={eager ? 'sync' : 'async'}
	/>
</picture>

<style>
	picture {
		display: block;
	}
	img {
		display: block;
		width: 100%;
		height: auto;
	}
</style>
