// waitForServiceWorker's error is what a WebKit run that never got a
// service worker leaves to go on (#1331), so check that it is built and
// says what it saw. With service workers blocked, none ever comes.
import { expect, test } from '@playwright/test';
import { waitForServiceWorker, watchServiceWorker } from './helpers';

test.use({ serviceWorkers: 'block' });

test('a service worker that never comes fails the wait with what was seen', async ({ page }) => {
  await watchServiceWorker(page);
  await page.goto('/');
  const error = await waitForServiceWorker(page, { timeout: 2_000 }).then(
    () => undefined,
    (e: unknown) => (e instanceof Error ? e.message : String(e)),
  );
  expect(error).toMatch(/^The service worker didn't control the page in 2000ms: \{/);
  const seen = JSON.parse(error!.slice(error!.indexOf('{'))) as {
    supported: boolean;
    registrations?: unknown[];
    log: string[];
    requests: string[];
  };
  expect(Array.isArray(seen.log)).toBe(true);
  expect(Array.isArray(seen.requests)).toBe(true);
  if (seen.supported) expect(seen.registrations).toEqual([]);
});
