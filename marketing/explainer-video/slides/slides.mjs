// Renders the in-app explainer as slides: each is a still of ../draft/film.html at one moment,
// with the slide's words beneath it. Run from anywhere: node slides.mjs
// Dependencies live in /tmp/fennec-video-build (npm install puppeteer-core there).
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readFileSync } from 'node:fs';

const BUILD = '/tmp/fennec-video-build';
const HERE = dirname(fileURLToPath(import.meta.url));
const FILM = join(HERE, '..', 'draft');
const puppeteer = createRequire(join(BUILD, 'package.json'))('puppeteer-core');
const CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

// t is seconds into the film; cam is an optional world rectangle to frame instead of the film's camera;
// prep runs in the film page after seek, with PICKS as its argument; whatever it adds is marked
// .slide-extra and removed before the next slide. The words follow ../script.md (in-app version).
// The slides show a broader, recognisable selection than the owner's own voice test picked.
const PICKS = [
  { name: 'MAI-Transcribe 2', tag: 'Microsoft · cloud' },
  { name: 'Scribe v2', tag: 'ElevenLabs · cloud' },
  { name: 'Voxtral Small', tag: 'Mistral · cloud' },
  { name: 'GPT-4o Transcribe', tag: 'OpenAI · cloud' },
];
const hideWindow = () => show(win, 0);

// The whole app on one page: you speak, several models listen, an AI combines, you correct, and corrections train your model.
const diagram = picks => {
  hideAll();
  const x = el('div', 'slide-extra', '', world);
  const chipY = [160, 260, 360, 460, 580], mid = 410;
  const title = (text, cx) => `<div class="semibold" style="position:absolute;left:${cx - 230}px;top:60px;width:460px;text-align:center;font-size:40px">${text}</div>`;
  const line = (x1, y1, x2, y2, dashed) => `<line x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}" stroke="${ACCENT}" stroke-width="3" ${dashed ? 'stroke-dasharray="12 9"' : ''} stroke-linecap="round"/>`;
  const fixed = DATA.take.guess.replace(DATA.take.wrong, `<span style="text-decoration:line-through;color:var(--secondary)">${DATA.take.wrong}</span> <span class="replaced">${DATA.take.fix}</span>`);
  x.innerHTML = title('You speak', 200) + title('Several models listen', 750) + title('An AI combines', 1270) + title('You correct', 1710)
    + `<svg style="position:absolute;left:100px;top:200px" width="200" height="200" viewBox="0 0 100 100"><circle cx="40" cy="30" r="16" fill="#8E8E93"/><path d="M12 92c0-20 12-34 28-34s28 14 28 34z" fill="#8E8E93"/><path d="M68 20a15 15 0 0 1 0 24M77 12a27 27 0 0 1 0 40" fill="none" stroke="${ACCENT}" stroke-width="4" stroke-linecap="round"/></svg>`
    + `<div class="tile" style="left:80px;top:430px"><canvas id="dgWave"></canvas></div>`
    + picks.map((p, i) => `<div style="position:absolute;left:520px;top:${chipY[i]}px">${namedChip(p.name, p.tag, { width: 460 })}</div>`).join('')
    + `<div style="position:absolute;left:520px;top:${chipY[4]}px">${namedChip('Your model', 'fine-tuned on your voice', { dashed: true, check: false, width: 460 })}</div>`
    + `<div class="field" style="position:absolute;left:1100px;top:330px;width:340px">${DATA.take.guess}</div>`
    + `<div class="message" style="position:absolute;left:1100px;top:530px">${DATA.take.caption}</div>`
    + `<div class="field" style="position:absolute;left:1540px;top:330px;width:340px">${fixed}</div>`
    + `<svg style="position:absolute;left:0;top:0;overflow:visible" width="1920" height="900">`
    + chipY.map((y, i) => line(325, 470, 515, y + 40, i === 4) + line(985, y + 40, 1095, mid, i === 4)).join('')
    + line(1445, mid, 1530, mid) + `<path d="M1518 ${mid - 10}l14 10-14 10" fill="none" stroke="${ACCENT}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>`
    + `<div class="pill" style="left:960px;top:704px">Every correction trains your model</div>`;
  drawWave(x.querySelector('#dgWave'), ENV.patel, 192, { frozen: true, width: 210, height: 60 });
  show(paths); drawDashedPath(pathCanvas.getContext('2d'), [{ x: 1710, y: 520 }, { x: 1710, y: 740 }, { x: 750, y: 740 }, { x: 750, y: 668 }], 1, { arrow: true });
};

// The voice test beside its result: the few models it picked, above the rest of the catalog.
const voiceTestPicks = picks => {
  hideAll();
  show(vcard, 1, 'translate(-70px, 38px) scale(0.55)'); vcard.style.transformOrigin = '0 0';
  const x = el('div', 'slide-extra', '', world);
  let grid = '';
  for (let i = 0; i < 28 - picks.length; i++) grid += `<div class="chip" style="position:absolute;left:${1000 + (i % 6) * 150}px;top:${500 + Math.floor(i / 6) * 70}px;width:130px;height:50px;border-radius:14px;opacity:0.4"><span class="glyph" style="width:28px;height:28px">${ICON.circle}</span></div>`;
  x.innerHTML = picks.map((p, i) => `<div style="position:absolute;left:1000px;top:${60 + i * 100}px">${namedChip(p.name, p.tag, { mark: true, width: 880 })}</div>`).join('') + grid
    + `<svg style="position:absolute;left:0;top:0;overflow:visible" width="1920" height="900"><line x1="895" y1="250" x2="975" y2="250" stroke="${ACCENT}" stroke-width="3" stroke-linecap="round"/><path d="M963 240l14 10-14 10" fill="none" stroke="${ACCENT}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
};

const SLIDES = [
  { t: 3.70, cam: [20, 20, 1880, 800], prep: diagram, title: 'Fennec is a dictation app that is deliberately overkill.' },
  { t: 8.50, title: 'For people who have given up on dictation',
    body: 'If you have a disability that affects your speech, a speech impairment or a strong accent, or if dictation gets so much wrong that it’s easier to type: Fennec has already helped people like you.',
    prep: () => {
      doc.innerHTML = 'Doing what a crab, Dinah, on thirsty days. I can’t brook it able for heaven.' + CARET;
      const x = el('div', 'slide-extra', 'You said: “Do you want to grab dinner on Thursday? I can book a table for seven.”', world);
      x.style.cssText = 'position:absolute;left:200px;top:40px;font-size:37.5px;color:var(--secondary)';
    } },
  { t: 23.6, cam: [20, 20, 1880, 790], prep: voiceTestPicks, title: 'Fennec finds the models that understand you best.',
    body: 'You read some phrases aloud, and Fennec tests them on dozens of speech-to-text models. Not the most popular ones. Yours.' },
  { t: 45.9, cam: [-100, 120, 2120, 1240], prep: hideWindow, title: 'Several models listen every time you dictate.',
    body: 'Each makes different mistakes, so a small, fast, cheap AI compares their answers and writes the best version. You fix anything it got wrong, and the text lands wherever you’re typing.' },
  { t: 61.5, cam: [80, 460, 2020, 960], prep: () => { document.querySelector('.history').style.height = '820px'; }, title: 'Every recording and correction stays on your Mac.',
    body: 'Your voice, and what you meant to say. Over time, that can train a speech model of your own, one that learned from you.' },
  { t: 70.9, title: 'The time you put in pays off.',
    body: 'The better Fennec knows your voice, the better it gets, and it keeps learning. Next, a few quick questions, then your voice test.' },
];

const esc = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
const slideHtml = (png, { title, body }) => `<!doctype html><meta charset="utf-8"><style>
  html, body { margin: 0; width: 1920px; height: 1080px; overflow: hidden; }
  body { background: linear-gradient(180deg, #F2F2F7 0%, #EDE9E4 100%); color: #1C1C1E; -webkit-font-smoothing: antialiased;
         font-family: -apple-system, "SF Pro Text", system-ui, sans-serif; }
  img { position: absolute; left: 211px; top: 24px; width: 1498px; height: 674px; }
  .words { position: absolute; left: 260px; right: 260px; top: 740px; text-align: center; }
  h1 { margin: 0; font-family: "SF Pro Display", -apple-system, system-ui; font-size: 64px; font-weight: 600; line-height: 1.15; letter-spacing: -0.01em; }
  p { margin: 24px 0 0; font-size: 38px; line-height: 1.35; color: rgba(60,60,67,0.75); text-wrap: balance; }
</style><img src="data:image/png;base64,${png}"><div class="words"><h1>${esc(title)}</h1>${body ? `<p>${esc(body)}</p>` : ''}</div>`;

const browser = await puppeteer.launch({ executablePath: CHROME, headless: true, args: ['--hide-scrollbars', '--force-device-scale-factor=1', '--font-render-hinting=none'] });
const film = await browser.newPage();
await film.setViewport({ width: 1920, height: 1080, deviceScaleFactor: 1 });
await film.goto('file://' + join(FILM, 'film.html'), { waitUntil: 'load' });
await film.evaluate(c => window.setCues(c), JSON.parse(readFileSync(join(FILM, 'cues.json'), 'utf8')));
// Stills show what's behind a translucent panel too plainly, so the panel is opaque here.
await film.addStyleTag({ content: '.panel { background: #FAFAFC; } .chip .mark { margin-left: auto; }' });
await film.evaluate(() => { for (const e of [document.documentElement, document.body, document.getElementById('frame')]) e.style.background = 'transparent'; return document.fonts.ready; });
const slide = await browser.newPage();
await slide.setViewport({ width: 1920, height: 1080, deviceScaleFactor: 1 });

for (const [i, s] of SLIDES.entries()) {
  await film.evaluate(() => document.querySelectorAll('.slide-extra').forEach(e => e.remove()));
  await film.evaluate(t => window.seek(t), s.t);
  if (s.prep) await film.evaluate(s.prep, PICKS);
  if (s.cam) await film.evaluate(([x, y, w, h]) => setCamera(fitRect(x, y, w, h)), s.cam);
  const png = await film.screenshot({ type: 'png', encoding: 'base64', omitBackground: true, clip: { x: 0, y: 0, width: 1920, height: 864 } });
  await slide.setContent(slideHtml(png, s), { waitUntil: 'load' });
  await slide.evaluate(() => document.fonts.ready);
  await slide.screenshot({ path: join(HERE, `slide-${i + 1}.png`), type: 'png' });
}
console.log(`wrote ${SLIDES.length} slides to ${HERE}`);
await browser.close();
