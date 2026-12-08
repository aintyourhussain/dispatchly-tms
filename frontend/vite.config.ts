import { defineConfig } from 'vite'

const backend = process.env.DISPATCHLY_DEV_BACKEND || 'http://127.0.0.1:8000'

export default defineConfig({
  base: '/',
  build: { assetsDir: 'web-assets' },
  server: { proxy: { '/api': backend, '/static': backend } },
  preview: { proxy: { '/api': backend, '/static': backend } },
})
