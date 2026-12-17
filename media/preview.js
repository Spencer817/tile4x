'use strict';
// Grab a few moments of the scene for review: node preview.js 1.2 9.5 24
const puppeteer = require('puppeteer-core');
const path = require('path');
const fs = require('fs');

const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const times = process.argv.slice(2).map(Number).filter(n => !Number.isNaN(n));

(async () => {
  fs.mkdirSync('/tmp/t4ref', { recursive: true });
  const browser = await puppeteer.launch({
    executablePath: CHROME,
    headless: 'shell',
    args: ['--force-device-scale-factor=1', '--hide-scrollbars', '--font-render-hinting=none'],
  });
  const page = await browser.newPage();
  await page.setViewport({ width: 1920, height: 1080, deviceScaleFactor: 1 });
  const errors = [];
  page.on('pageerror', e => errors.push(String(e)));
  page.on('console', m => { if (m.type() === 'error') errors.push(m.text()); });
  await page.goto('file://' + path.join(__dirname, 'scene.html'), { waitUntil: 'load' });
  await page.evaluate(() => document.fonts.ready);
  if (errors.length) console.log('PAGE ERRORS:', errors);
  const duration = await page.evaluate(() => window.DURATION);
  console.log('duration', duration, 'errors', errors.length);
  for (const t of times) {
    await page.evaluate(tt => window.render(tt), t);
    await page.screenshot({ path: `/tmp/t4ref/preview_${t}.png` });
    console.log('shot', t);
  }
  await browser.close();
})().catch(err => { console.error(err); process.exit(1); });
