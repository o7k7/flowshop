// Browser for UI tests and screenshots (flow-web). Finds Chromium on any OS (Playwright's cache, then a
// system Chrome) and saves screenshots to test-output/screenshots/<name>.png, which flow verify test lists.
//
//   import { launch, phone, screenshot } from './flow/browser.mjs';
//   const browser = await launch();
//   const page = await browser.newPage(phone);
//   await page.goto(url);
//   await screenshot(page, '12-home');
//   await browser.close();
//
// Needs the playwright-core package (npm i -D playwright-core). No browser yet:
// npx playwright install chromium-headless-shell (or set CHROMIUM_PATH).
import { existsSync, mkdirSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';

/** An upright phone: 393 x 852 CSS pixels at 3x, touch. */
export const phone = { viewport: { width: 393, height: 852 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true };

const EXECUTABLES = [
  'chrome-headless-shell', 'chrome-headless-shell.exe', 'chrome', 'chrome.exe',
  'Chromium.app/Contents/MacOS/Chromium',
  'Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
];

/** Path of a Chromium to drive, or null. */
export function findChromium() {
  if (process.env.CHROMIUM_PATH && existsSync(process.env.CHROMIUM_PATH)) return process.env.CHROMIUM_PATH;
  const caches = [
    process.env.PLAYWRIGHT_BROWSERS_PATH,
    join(homedir(), '.cache', 'ms-playwright'), // Linux
    join(homedir(), 'Library', 'Caches', 'ms-playwright'), // macOS
    process.env.LOCALAPPDATA && join(process.env.LOCALAPPDATA, 'ms-playwright'), // Windows
  ].filter(Boolean);
  for (const cache of caches) {
    if (!existsSync(cache)) continue;
    // newest first; the headless shell sorts before the full browser of the same build
    const builds = readdirSync(cache).filter((d) => /^chromium(_headless_shell)?-\d+$/.test(d)).sort().reverse();
    for (const build of builds) {
      for (const sub of readdirSync(join(cache, build))) {
        for (const exe of EXECUTABLES) {
          const path = join(cache, build, sub, exe);
          if (existsSync(path)) return path;
        }
      }
    }
  }
  for (const path of ['/usr/bin/chromium', '/usr/bin/chromium-browser', '/usr/bin/google-chrome',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe']) {
    if (existsSync(path)) return path;
  }
  return null;
}

/** Launches headless Chromium with playwright-core. */
export async function launch(options = {}) {
  const { chromium } = await import('playwright-core');
  const executablePath = findChromium();
  if (!executablePath) {
    throw new Error('No Chromium found: npx playwright install chromium-headless-shell, or set CHROMIUM_PATH');
  }
  return chromium.launch({ executablePath, ...options });
}

/** Saves the page as test-output/screenshots/<name>.png (FLOW_SCREENSHOTS overrides the folder). */
export async function screenshot(page, name, options = {}) {
  const dir = resolve(process.env.FLOW_SCREENSHOTS || 'test-output/screenshots');
  mkdirSync(dir, { recursive: true });
  const path = join(dir, `${name}.png`);
  await page.screenshot({ path, ...options });
  console.log(`SCREENSHOT ${path}`);
  return path;
}
