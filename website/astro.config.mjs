import { defineConfig } from 'astro/config';

export default defineConfig({
  base: process.env.PRISM_SITE_BASE || '/',
  output: 'static',
  build: { format: 'file' },
  trailingSlash: 'ignore',
});
