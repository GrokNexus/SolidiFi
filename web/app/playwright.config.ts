import { defineConfig } from '@playwright/test';
// The gateway serves the built app on one port; api/dev_server.py makes a fresh database for it (M1.5).
export default defineConfig({
  testDir: 'tests', testMatch: /.*\.spec\.ts/, timeout: 60_000, retries: 0,
  use: { baseURL: 'http://127.0.0.1:8766' },
  webServer: { command: 'python3 ../../api/dev_server.py 8766', url: 'http://127.0.0.1:8766/v1/health', timeout: 240_000, reuseExistingServer: false },
});
