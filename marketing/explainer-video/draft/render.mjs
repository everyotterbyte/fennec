// Renders film.html frame by frame with headless Chrome (puppeteer-core) and muxes with ffmpeg.
//   node render.mjs stills 0,1.2,3.4 [outDir]     PNG stills at the given seconds (for checking)
//   node render.mjs movie [out.mp4]               the full 1920×1080 60 fps render
// Dependencies live in /tmp/fennec-video-build (npm install puppeteer-core there).
import { createRequire } from 'node:module';
import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { existsSync, readFileSync, mkdirSync, writeFileSync } from 'node:fs';

const BUILD = '/tmp/fennec-video-build';
const HERE = dirname(fileURLToPath(import.meta.url));
const puppeteer = createRequire(join(BUILD, 'package.json'))('puppeteer-core');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const FPS = 60;

const cues = JSON.parse(readFileSync(join(HERE, 'cues.json'), 'utf8'));
const browser = await puppeteer.launch({ executablePath: CHROME, headless: true, args: ['--hide-scrollbars', '--force-device-scale-factor=1', '--disable-gpu-vsync', '--font-render-hinting=none'] });
const page = await browser.newPage();
await page.setViewport({ width: 1920, height: 1080, deviceScaleFactor: 1 });
await page.goto('file://' + join(HERE, 'film.html'), { waitUntil: 'load' });
await page.evaluate(c => window.setCues(c), cues);
await page.evaluate(() => document.fonts.ready);

const [mode, arg, arg2] = process.argv.slice(2);
if (mode === 'stills') {
  const out = arg2 || join(BUILD, 'stills'); mkdirSync(out, { recursive: true });
  for (const s of arg.split(',').map(Number)) {
    await page.evaluate(t => window.seek(t), s);
    await page.screenshot({ path: join(out, `t${s.toFixed(2).padStart(6, '0')}.png`), type: 'png' });
  }
  console.log('stills in', out);
} else {
  const outFile = arg || join(HERE, 'fennec-explainer-draft.mp4');
  const total = cues.total, frames = Math.ceil(total * FPS);
  const vo = join(HERE, 'vo.mp3'), sfx = join(BUILD, 'sfx.wav'), vtt = join(HERE, 'captions.vtt');
  const audioInputs = [], filters = [];
  if (existsSync(vo)) audioInputs.push(vo);
  if (existsSync(sfx)) audioInputs.push(sfx);
  const args = ['-y', '-f', 'image2pipe', '-framerate', String(FPS), '-i', '-'];
  for (const a of audioInputs) args.push('-i', a);
  args.push('-i', vtt);
  const n = audioInputs.length;
  if (n === 0) args.push('-f', 'lavfi', '-t', String(total), '-i', 'anullsrc=r=48000:cl=stereo');
  if (n >= 2) args.push('-filter_complex', `[1:a][2:a]amix=inputs=2:duration=longest:normalize=0,apad,loudnorm=I=-16:TP=-1:LRA=11[a]`, '-map', '0:v', '-map', '[a]', '-map', `${n + 1}:s`);
  else args.push('-map', '0:v', '-map', n === 1 ? '1:a' : `${n + 2}:a`, '-map', `${n + 1}:s`);
  args.push('-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-r', String(FPS),
    '-c:a', 'aac', '-b:a', '192k', '-ar', '48000', '-c:s', 'mov_text', '-metadata:s:s:0', 'language=eng', '-metadata:s:s:0', 'title=English captions',
    '-t', String(total), '-movflags', '+faststart', outFile);
  const ff = spawn('ffmpeg', args, { stdio: ['pipe', 'inherit', 'inherit'] });
  const started = Date.now();
  for (let f = 0; f < frames; f++) {
    await page.evaluate(t => window.seek(t), f / FPS);
    const png = await page.screenshot({ type: 'png', encoding: 'binary' });
    if (!ff.stdin.write(png)) await new Promise(r => ff.stdin.once('drain', r));
    if (f % 600 === 0) console.log(`frame ${f}/${frames} (${((Date.now() - started) / 1000).toFixed(0)} s)`);
  }
  ff.stdin.end();
  await new Promise((resolve, reject) => ff.on('close', code => code === 0 ? resolve() : reject(new Error('ffmpeg exited ' + code))));
  console.log('wrote', outFile);
}
await browser.close();
