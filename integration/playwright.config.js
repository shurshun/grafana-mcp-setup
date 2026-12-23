const { defineConfig } = require('@playwright/test');

function integrationPort(name) {
  const port = process.env[name];
  if (!/^[1-9][0-9]{0,4}$/.test(port || '') || Number(port) > 65535) {
    throw new Error(`Missing or invalid ${name}; source integration/gateway-ports.sh first`);
  }
  return port;
}

const httpPort = integrationPort('INTEGRATION_HTTP_PORT');
const httpsPort = integrationPort('INTEGRATION_HTTPS_PORT');
if (httpPort === httpsPort) throw new Error('Integration gateway ports must be distinct');

module.exports = defineConfig({
  testDir: './tests',
  timeout: 90_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  workers: 1,
  reporter: [['line']],
  use: {
    browserName: 'chromium',
    headless: true,
    ignoreHTTPSErrors: true,
    trace: 'off',
    screenshot: 'off',
    video: 'off',
    launchOptions: {
      args: [
        `--host-resolver-rules=MAP app.integration 127.0.0.1:${httpsPort},MAP keycloak.integration 127.0.0.1:${httpPort},MAP grafana.integration 127.0.0.1:${httpPort}`,
      ],
    },
  },
});
