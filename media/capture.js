'use strict';
// Step the scene's clock by hand and save one PNG per frame, so the output does
// not depend on how fast the machine renders.

const puppeteer = require('puppeteer-core');
const path = require('path');
const fs = require('fs');

const FPS = 60;
const WORKERS = 4;
const OUT = path.join(__dirname, 'frames');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

(async () => {
  fs.rmSync(OUT, { recursive: true, force: true });
  fs.mkdirSync(OUT, { recursive: true });

  const browser = await puppeteer.launch({
    executablePath: CHROME,
    headless: 'shell',
    args: ['--force-device-scale-factor=1', '--hide-scrollbars', '--font-render-hinting=none'],
  });
  const pages = [];
  for (let w = 0; w < WORKERS; w++) {
    const page = await browser.newPage();
    await page.setViewport({ width: 1920, height: 1080, deviceScaleFactor: 1 });
    await page.goto('file://' + path.join(__dirname, 'scene.html'), { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);
    pages.push(page);
  }

  const duration = await pages[0].evaluate(() => window.DURATION);
  const total = Math.round(duration * FPS);
  console.log(`rendering ${total} frames (${duration}s @ ${FPS}fps, ${WORKERS} workers)`);

  let next = 0, done = 0;
  const worker = async page => {
    while (true) {
      const i = next++;
      if (i >= total) break;
      await page.evaluate(t => window.render(t), i / FPS);
      await page.screenshot({
        path: path.join(OUT, String(i).padStart(5, '0') + '.png'),
        optimizeForSpeed: true,
      });
      done++;
      if (done % 150 === 0) console.log(`  ${done}/${total}`);
    }
  };
  await Promise.all(pages.map(worker));

  await browser.close();
  console.log('frames done');
})().catch(err => { console.error(err); process.exit(1); });
