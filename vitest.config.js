import { defineConfig } from 'vitest/config'
import path from 'path'

export default defineConfig({
  test: {
    globals: true,
    environment: 'happy-dom',
    setupFiles: ['./test/setup.js']
  },
  resolve: {
    alias: {
      '@isometriks/live_cable/dom': path.resolve(__dirname, './app/assets/javascript/dom.js'),
      '@isometriks/live_cable/loading': path.resolve(__dirname, './app/assets/javascript/loading.js'),
      '@isometriks/live_cable/visible': path.resolve(__dirname, './app/assets/javascript/visible.js'),
      '@isometriks/live_cable/tree': path.resolve(__dirname, './app/assets/javascript/tree.js'),
      '@isometriks/live_cable/rows': path.resolve(__dirname, './app/assets/javascript/rows.js'),
    },
  }
})
