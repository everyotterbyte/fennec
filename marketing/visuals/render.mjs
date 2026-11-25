// Exports fennec-home.html as MP4 video frames. Usage:
// NODE_PATH=<dir with puppeteer-core> node render.mjs <light|dark> <out-dir>
import { createRequire } from 'node:module';
import path from 'node:path';
const puppeteer = createRequire(process.env.NODE_PATH + '/')('puppeteer-core');
const [theme, out] = process.argv.slice(2), fps = 30, seconds = 32;
const browser = await puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' });
const page = await browser.newPage();
await page.setViewport({ width: 1600, height: 900, deviceScaleFactor: 1.2 });
await page.goto(`file://${path.resolve('fennec-home.html')}?t=0&theme=${theme}`);
for (let f = 0; f < fps * seconds; f++) {
  await page.evaluate(t => seek(t), f / fps);
  await page.screenshot({ path: `${out}/${String(f).padStart(4, '0')}.png` });
}
await browser.close();
