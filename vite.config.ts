import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import RubyPlugin from 'vite-plugin-ruby'

export default defineConfig({
  plugins: [
    RubyPlugin(),
    react({
      jsxRuntime: 'classic',
      jsxImportSource: undefined
    })
  ],
  server: {
    // Bind on all interfaces but DON'T pin the HMR host: the Vite client then
    // derives the HMR WebSocket host from the page's own hostname. Pinning it to
    // 'localhost' while the page is opened on 127.0.0.1 (or a LAN IP) makes Vite
    // 5's WebSocket origin check reject the upgrade ("bad response from the
    // server"); the client's "polling for restart" then reloads the page in an
    // infinite loop. Letting it follow the page host keeps Origin == host.
    host: true,
    port: 3036,
  }
}) 