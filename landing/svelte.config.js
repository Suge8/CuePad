import adapter from '@sveltejs/adapter-vercel';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';

/** @type {import('@sveltejs/kit').Config} */
const config = {
	preprocess: vitePreprocess(),
	kit: {
		adapter: adapter({ runtime: 'nodejs22.x' }),
		inlineStyleThreshold: Infinity,
		// 脚本也并进页面：托管的免费档按请求数计（每月 100 万次），拆成十几个小文件时一次访问要多发十几次请求
		output: { bundleStrategy: 'inline' }
	}
};

export default config;
