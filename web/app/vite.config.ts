import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
// In development the gateway runs on 8765 and Vite proxies /v1 to it; a build is served by the gateway itself.
export default defineConfig({ plugins: [react()], server: { proxy: { '/v1': 'http://127.0.0.1:8765' } } });
