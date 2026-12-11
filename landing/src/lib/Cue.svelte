<script lang="ts">
	let {
		size,
		pose = null,
		muted = false,
		eager = false
	}: { size: number; pose?: 'hello' | 'welcome' | null; muted?: boolean; eager?: boolean } = $props();
</script>

{#if pose}
	<img
		class="art"
		src="/cue/{pose}-{size > 100 ? 400 : 200}.webp"
		srcset="/cue/{pose}-200.webp 200w, /cue/{pose}-400.webp 400w"
		sizes="{size}px"
		width={size}
		height={size}
		alt=""
		loading={eager ? 'eager' : 'lazy'}
	/>
{:else}
	<span class="mark" class:muted style="--s: {size}px" aria-hidden="true"></span>
{/if}

<style>
	.art {
		display: block;
		width: var(--w, auto);
		height: auto;
		object-fit: contain;
	}
	.mark {
		display: inline-block;
		flex: none;
		width: var(--s);
		height: var(--s);
		background: currentColor;
		mask: url('/assets/mark.svg') center / contain no-repeat;
	}
	.muted {
		opacity: 0.55;
	}
</style>
