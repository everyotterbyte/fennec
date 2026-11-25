// Fennec explainer draft. `seek(t)` draws the frame at t seconds, deterministically,
// from the scene cues in cues.json (injected by render.mjs via setCues) and DATA.
'use strict';

let CUES = { s1_panel: 1.2, s1_overkill: 3.4, s2: 5, s2_given: 7.6, s3: 11, s4: 18, s4_type: 21.8, s5: 22.5, s6: 26, s7: 29, s7_dozens: 30.5, s7_few: 33.3,
  s8: 35.5, s8_popular: 36.5, s8_yours: 37.8, s9: 39, s9_words: 41.5, s10: 45, s10_compares: 48.3, s10_best: 50.5, s11: 52, s11_lands: 55.5,
  s12: 58, s12_voice: 61, s12_meant: 63, s13: 65, s13_own: 68, s14: 71, s14_test: 73.6, s15: 75, s15_learning: 80, s15_pays: 82.8, vo_end: 83.5, end: 84, total: 88 };
function setCues(c) { CUES = c; }

const clamp = (v, a = 0, b = 1) => Math.max(a, Math.min(b, v));
const easeInOut = x => x < 0.5 ? 4 * x * x * x : 1 - Math.pow(-2 * x + 2, 3) / 2;
const easeOut = x => 1 - Math.pow(1 - x, 3);
const linear = x => x;
const prog = (t, t0, d, fn = easeInOut) => fn(clamp((t - t0) / d));
const lerp = (a, b, k) => a + (b - a) * k;
const PT = 2.5, ACCENT = '#9A5B25';

// ---------- DOM helpers ----------
const world = document.getElementById('world');
function el(tag, cls, html, parent = world) { const e = document.createElement(tag); if (cls) e.className = cls; if (html != null) e.innerHTML = html; parent.appendChild(e); return e; }
function layer(id, cls = '') { const e = el('div', 'layer ' + cls); e.id = id; return e; }
const layers = [];
function show(e, opacity = 1, transform = '') { e.style.visibility = opacity > 0.001 ? 'visible' : 'hidden'; e.style.opacity = opacity; e.style.transform = transform; }
function hideAll() { for (const l of layers) show(l, 0); }
const ICON = {
  mic: '<svg viewBox="0 0 24 32"><rect x="7" y="0" width="10" height="19" rx="5"/><path d="M3 13a9 9 0 0 0 18 0h-2.5a6.5 6.5 0 0 1-13 0z"/><rect x="10.8" y="22" width="2.4" height="6"/><rect x="6" y="28" width="12" height="2.4" rx="1.2"/></svg>',
  wave: '<svg viewBox="0 0 24 24"><rect x="2" y="9" width="2.5" height="6" rx="1.2"/><rect x="6.5" y="5" width="2.5" height="14" rx="1.2"/><rect x="11" y="2" width="2.5" height="20" rx="1.2"/><rect x="15.5" y="6" width="2.5" height="12" rx="1.2"/><rect x="20" y="9" width="2.5" height="6" rx="1.2"/></svg>',
  cursor: '<svg viewBox="0 0 24 24"><path d="M7 2h4v2h-1v16h1v2H7v-2h1V4H7zM13 2h4v2h-1v16h1v2h-4v-2h1V4h-1z" transform="translate(0 0)"/></svg>',
  check: '<svg viewBox="0 0 40 40"><circle cx="20" cy="20" r="18" fill="#248A3D"/><path d="M11 21l6 6 12-13" fill="none" stroke="#fff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  circle: '<svg viewBox="0 0 40 40"><circle cx="20" cy="20" r="16" fill="none" stroke="rgba(60,60,67,0.5)" stroke-width="3"/></svg>',
  chevron: '<svg viewBox="0 0 24 24"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  star: '★',
};
const key = (k, cls = '') => `<span class="key ${cls}">${k}</span>`;
const btn = (title, k, primary = false, cls = '') => `<span class="btn ${primary ? 'primary' : ''} ${cls}">${title}${k ? key(k) : ''}</span>`;

// ---------- Waveform (the app's own geometry: 3 pt bars, 2 pt gaps, 20 bars/s, 4 pt dot in silence, 56 pt tall) ----------
function drawWave(canvas, levels, elapsed, { frozen = false, width, height = 56 * PT, dim = 1, flat = false } = {}) {
  const w = width || canvas.clientWidth, h = height;
  if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
  const ctx = canvas.getContext('2d'); ctx.clearRect(0, 0, w, h);
  const pitch = 5 * PT, barW = 3 * PT, capacity = Math.floor(w / pitch);
  const count = Math.max(0, Math.floor(elapsed * 20));
  const shown = Math.min(count, levels.length);
  const start = Math.max(0, shown - capacity);
  const full = shown >= capacity;
  const frac = full && !frozen ? (elapsed * 20) % 1 : 0;
  ctx.fillStyle = ACCENT; ctx.globalAlpha = dim;
  for (let i = start; i < shown; i++) {
    const level = flat ? -60 : levels[i];
    const bh = 4 * PT + 52 * PT * clamp((level + 60) / 60);
    const x = (i - start) * pitch - frac * pitch + (full ? pitch : 0) - (full ? pitch : 0);
    const r = Math.min(1.5 * PT, bh / 2);
    ctx.beginPath(); ctx.roundRect(x, (h - bh) / 2, barW, bh, r); ctx.fill();
  }
  ctx.globalAlpha = 1;
}
const SIL = n => Array(n).fill(-60);
const ENV = DATA.envelopes;
const env1 = ENV.patel;                                              // scene 1
const env5 = [...ENV.dinner.slice(14, 26), ...SIL(40), ...ENV.dinner.slice(44, 64), ...SIL(20)]; // speech, a 2 s pause, speech
const env6 = ENV.dinner;                                             // the voice-test take
const env9 = ENV.patel;                                              // the dictation take
const hero = [...SIL(30), ...ENV.patel.slice(0, 70), ...SIL(45), ...ENV.dinner.slice(10, 70), ...SIL(60), ...ENV.patel.slice(70, 150), ...SIL(40), ...ENV.dinner.slice(90), ...SIL(80), ...ENV.patel.slice(30, 100), ...SIL(100)];

// ---------- Build layers ----------
// Plain text window
const win = layer('win'); layers.push(win);
win.innerHTML = `<div class="window" style="left:200px;top:120px;width:1520px;height:600px">
  <div class="titlebar"><div class="dots"><i></i><i></i><i></i></div><div class="mic" id="genericMic">${ICON.mic}</div></div>
  <div class="doc" id="doc"></div></div>`;
const doc = win.querySelector('#doc'), genericMic = win.querySelector('#genericMic');

// Dictation panel: Listening
const pListen = layer('pListen'); layers.push(pListen);
pListen.innerHTML = `<div class="panel"><div class="head">${ICON.mic}<span>Listening</span><span class="clock mono" id="clock">0:00</span></div>
  <canvas class="wave" id="waveL"></canvas>
  <div class="hint">${DATA.mic}</div>
  <div class="hint">⌃R when done · Esc to cancel</div>
  <div class="footer"><span class="spacer"></span>${btn('Cancel', 'Esc')}${btn('Done', '⌃R', true, 'doneBtn')}</div></div>`;
const waveL = pListen.querySelector('#waveL'), clockEl = pListen.querySelector('#clock'), doneKey = pListen.querySelector('.doneBtn .key');

// Dictation panel: Transcribing
const pTrans = layer('pTrans'); layers.push(pTrans);
pTrans.innerHTML = `<div class="panel"><div class="head">${ICON.wave}<span>Transcribing…</span></div>
  <div class="chips2">${DATA.picks.map((p, i) => `<div class="chip" id="tchip${i}"><span class="glyph"><span class="spinner"></span></span><span class="name"><span>${p.name}</span><span class="tag">cloud</span></span><span class="status mono">Running</span></div>`).join('')}</div>
  <div class="footer"><span class="spacer"></span>${btn('Cancel', 'Esc')}${btn('Don’t wait', '')}</div></div>`;
const tchips = DATA.picks.map((_, i) => pTrans.querySelector('#tchip' + i));

// Dictation panel: Review (with the film's tall "What each model heard")
const pReview = layer('pReview'); layers.push(pReview);
function diffWords(text, other) {
  const a = text.split(' '), b = other.split(' ');
  return a.map((w, i) => (b[i] || '').replace(/[.,?]/g, '').toLowerCase() === w.replace(/[.,?]/g, '').toLowerCase() ? w : `<span class="diff">${w}</span>`).join(' ');
}
pReview.innerHTML = `<div class="panel"><div class="head">${ICON.cursor}<span>Review your dictation</span></div>
  <div class="editor" id="editor"></div>
  <div class="choices" id="choices" style="display:none"></div>
  <div class="message" id="message"></div>
  <div class="heard" id="heard"><div class="title">${ICON.chevron.replace('viewBox', 'style="transform:rotate(90deg)" viewBox')}<span>What each model heard</span></div>
    ${DATA.picks.map((p, i) => `<div><div class="model">${p.name}</div><div class="text">${diffWords(DATA.take.transcripts[i], DATA.take.transcripts[1 - i])}</div></div>`).join('')}
    <div class="sweep" id="sweep" style="display:none"></div></div>
  <div class="footer">${btn('Guess again', '⇥', false, 'guessBtn')}${btn('Say it again', '⌃R')}<span class="spacer"></span>${btn('Cancel', 'Esc')}${btn('Paste', '↩', true, 'pasteBtn')}</div></div>`;
const editor = pReview.querySelector('#editor'), choicesEl = pReview.querySelector('#choices'), messageEl = pReview.querySelector('#message'), heardEl = pReview.querySelector('#heard'), sweepEl = pReview.querySelector('#sweep');
const guessKey = pReview.querySelector('.guessBtn .key'), pasteKey = pReview.querySelector('.pasteBtn .key');

// 28 waiting chips (one per cloud model in the catalog; textless)
const chips28 = layer('chips28'); layers.push(chips28);
for (let i = 0; i < 28; i++) el('div', 'chip waiting', `<span class="glyph">${ICON.circle}</span>`, chips28);
const gridChips = [...chips28.children];
const PICK_SLOTS = [17, 24];  // where the two recommended models sit in the grid (row 3 col 4, row 4 col 4)
const threads = layer('threads'); layers.push(threads);
threads.innerHTML = `<svg width="1920" height="1300" style="position:absolute;left:0;top:0;overflow:visible" id="threadSvg"></svg>`;
const threadSvg = threads.querySelector('#threadSvg');

// Hero waveform
const heroL = layer('hero'); layers.push(heroL); heroL.innerHTML = '<canvas id="heroWave" style="width:1920px;height:140px"></canvas>';
const heroWave = heroL.querySelector('#heroWave');

// Voice-test crop (recording state, and the reset state for scene 14)
function voiceCard(idx, cat, kept, phrase, recording) {
  return `<div class="setup" style="left:200px;top:40px;width:1520px;height:1200px"><div class="body">
    <div class="vhead"><span class="n mono">Phrase ${idx} of ${DATA.voiceTest.count}</span><span class="secondary">${cat}</span><span class="kept mono">${kept} kept</span></div>
    <div class="progress"><i style="width:${kept / DATA.voiceTest.count * 100}%"></i></div>
    <div class="card">${phrase}</div>
    <div class="vstatus">${recording ? `<canvas class="wave vwave"></canvas><div class="recrow"><span class="dot"></span><span class="semibold">Recording</span><span class="mono vclock">0:00</span><span class="secondary">${DATA.mic}</span></div>` : `<div class="hint" style="font-size:37.5px">Press Return or ⌃R to start recording. Take your time.</div>`}</div>
    <div class="controls">${recording ? `${btn('Cancel', 'Esc')}<span class="spacer" style="flex:1"></span>${btn('Done', '↩', true, 'vdone')}` : `${btn('Previous phrase', 'B')}${btn('Skip', 'S')}<span class="spacer" style="flex:1"></span>${btn('Record', '↩', true)}`}</div>
  </div></div>`;
}
const vcard = layer('vcard'); layers.push(vcard); vcard.innerHTML = voiceCard(DATA.voiceTest.index, DATA.voiceTest.category, DATA.voiceTest.kept, DATA.voiceTest.phrase, true);
const vwave = vcard.querySelector('.vwave'), vclock = vcard.querySelector('.vclock'), vdoneKey = vcard.querySelector('.vdone .key');
const vcard2 = layer('vcard2'); layers.push(vcard2); vcard2.innerHTML = voiceCard(1, DATA.voiceTest.firstCategory, 0, DATA.voiceTest.first, false);

// Setup question 1 (redesign wireframe)
const setupq = layer('setupq'); layers.push(setupq);
setupq.innerHTML = `<div class="setup" style="left:200px;top:40px;width:1520px;height:1100px"><div class="body">
  <div class="secondary">Five questions. Your answers make your to-do list; the defaults are already chosen.</div>
  <div class="q"><h4>1 · How should Fennec reach cloud speech models?</h4>
    <div class="row"><span class="radio on"></span><span class="semibold">Your own OpenRouter key</span><span class="adds">adds Add your key · about 2 min</span></div>
    <div class="row off"><span class="radio"></span><span class="semibold">Fennec Cloud</span><span class="adds">a subscription or pay-as-you-go credits, no keys. Not available yet.</span></div>
    <div class="row"><span class="radio"></span><span class="semibold">No cloud</span><span class="adds">speech is transcribed on this Mac</span></div></div>
  <div class="q" style="opacity:0.55"><h4>2 · Which cloud models?</h4>
    <div class="row"><span class="radio on"></span><span class="semibold">Test them on my voice</span><span class="adds">adds Record the voice test · 50 phrases, 15–20 min</span></div></div>
  </div></div>`;

// Waveform tile (96 × 32 pt) and the named chips
const tile = layer('tile'); layers.push(tile); tile.innerHTML = `<div class="tile" style="left:840px;top:700px"><canvas id="tileWave"></canvas></div>`;
const tileWave = tile.querySelector('#tileWave');
function namedChip(name, tag, { mark = false, dashed = false, check = true, width = 560 } = {}) {
  return `<div class="chip ${dashed ? 'waiting' : ''}" style="width:${width}px"><span class="glyph">${check ? ICON.check : ICON.circle}</span><span class="name"><span style="white-space:nowrap">${name}</span><span class="tag">${tag}</span></span>${mark ? `<span class="mark">★ Recommended</span>` : ''}</div>`;
}
const named = layer('named'); layers.push(named);
named.innerHTML = DATA.picks.map((p, i) => `<div class="named" id="named${i}">${namedChip(p.name, 'cloud', { mark: true })}</div>`).join('')
  + `<div class="named" id="yourModel">${namedChip('Your model', 'fine-tuned', { dashed: true, check: false })}</div>`;
const namedEls = DATA.picks.map((_, i) => named.querySelector('#named' + i)), yourModel = named.querySelector('#yourModel');

// History window, the kept tile, the dashed-path canvas
const history = layer('history'); layers.push(history);
history.innerHTML = `<div class="setup history" style="left:120px;top:520px;width:1250px;height:1100px">
  <div class="sidebar">${['Home', 'Hear', 'Transcribe', 'Combine', 'History', 'Accuracy', 'General'].map(s => `<div class="${s === 'History' ? 'on' : ''}">${s}</div>`).join('')}</div>
  <div class="list" id="hlist"></div></div>`;
const hlist = history.querySelector('#hlist');
function historyRow(app, time, text, status, dur) {
  return `<div class="hrow"><div class="top"><span>${app}</span><span class="time">${time}</span></div><div class="txt">${text}</div><div class="meta"><span>${status}</span><span class="dur mono">${dur}</span></div></div>`;
}
const clock = s => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;
const topRow = el('div', '', historyRow('TextEdit', '6 Nov 2026 at 19:41', DATA.take.reference, 'Pasted', clock(DATA.take.duration)), hlist); topRow.className = 'rowwrap';
const olderRows = DATA.history.map((h, i) => { const d = el('div', '', historyRow('Setup', `27 Oct 2026 at ${11 + Math.floor(i / 4)}:${String(58 - i * 7 % 60).padStart(2, '0')}`, h.text, 'Kept', clock(h.dur)), hlist); d.className = 'rowwrap'; return d; });
const keep = layer('keep'); layers.push(keep);
keep.innerHTML = `<div class="keep" id="keepTile"><canvas id="keepWave"></canvas><span class="txt">${DATA.take.reference}</span></div>`;
const keepTile = keep.querySelector('#keepTile'), keepWave = keep.querySelector('#keepWave');
const paths = layer('paths'); layers.push(paths); paths.innerHTML = '<canvas class="overlay" id="pathCanvas" width="1920" height="1400"></canvas>';
const pathCanvas = paths.querySelector('#pathCanvas');

// Scene 15 stage: one row of the parts the viewer watched, with Home's card titles above
const stage = layer('stage'); layers.push(stage);
const COLX = [60, 540, 1020, 1480], COLY = 420;
stage.innerHTML = `<div class="stage">
  <div class="col" style="left:${COLX[0]}px;top:${COLY}px"><div class="title" style="top:-120px">Speak</div><div class="tile" style="position:relative;width:440px;height:140px;padding:15px 20px"><canvas id="stageWave"></canvas></div></div>
  <div class="col" style="left:${COLX[1]}px;top:${COLY}px"><div class="title" style="top:-120px">Several models listen</div>
    <div style="display:flex;flex-direction:column;gap:20px">${DATA.picks.map(p => namedChip(p.name, 'cloud', { width: 440 })).join('')}<div id="stageYour">${namedChip('Your model', 'fine-tuned', { dashed: true, check: false, width: 440 })}</div></div></div>
  <div class="col" style="left:${COLX[2]}px;top:${COLY}px"><div class="title" style="top:-120px">One best guess</div><div class="field">${DATA.take.guess.replace(DATA.take.wrong, `<span class="replaced">${DATA.take.fix}</span>`)}</div></div>
  <div class="col" style="left:${COLX[3]}px;top:${COLY}px"><div class="title" style="top:-120px">Check, then paste</div><div class="window" style="position:relative;width:380px;height:200px;border-radius:16px;box-shadow:0 10px 30px rgba(0,0,0,0.12),0 0 0 1px rgba(0,0,0,0.08)"><div class="titlebar" style="height:34px;padding:0 14px"><div class="dots" style="gap:8px"><i style="width:12px;height:12px"></i><i style="width:12px;height:12px"></i><i style="width:12px;height:12px"></i></div></div><div class="doc" style="padding:20px 24px;font-size:28px;line-height:1.3">${DATA.take.reference}<span class="caret" style="height:30px;vertical-align:-5px"></span></div></div></div>
  <div class="pill" id="loopLabel" style="left:620px;top:840px">Every fix teaches Fennec your voice</div>
  <div class="field" id="traveller" style="position:absolute;width:260px;padding:12px 16px;font-size:22px;white-space:nowrap;overflow:hidden">${DATA.take.reference}</div>
</div>`;
const stageWave = stage.querySelector('#stageWave'), stageYour = stage.querySelector('#stageYour'), loopLabel = stage.querySelector('#loopLabel'), traveller = stage.querySelector('#traveller');
const stageTitles = [...stage.querySelectorAll('.col .title')];

const endcard = layer('endcard'); layers.push(endcard); endcard.innerHTML = '<span>Fennec</span>';

// ---------- Camera ----------
// A world rectangle fitted into the frame's safe area (the top 80 %), centred horizontally.
const SAFE_H = 864;
function fitRect(x, y, w, h) { const s = Math.min(1920 / w, SAFE_H / h); return { s, tx: (1920 - w * s) / 2 - x * s, ty: (SAFE_H - h * s) / 2 - y * s }; }
const DEFAULT = { s: 1, tx: 0, ty: 0 };
const camLerp = (a, b, k) => ({ s: lerp(a.s, b.s, k), tx: lerp(a.tx, b.tx, k), ty: lerp(a.ty, b.ty, k) });
function setCamera(c) { world.style.transform = `translate(${c.tx}px, ${c.ty}px) scale(${c.s})`; }
function pushIn(amount) { return { s: 1 + amount, tx: -960 * amount, ty: -432 * amount }; }

// ---------- Geometry helpers for lines/paths ----------
function chipCenterTop(i) { const col = i % 7, row = Math.floor(i / 7); return { x: 200 + col * 220 + 100, y: 900 + row * 100 }; }
function chipPos(i) { const col = i % 7, row = Math.floor(i / 7); return { x: 200 + col * 220, y: 900 + row * 100 }; }
function polyLength(pts) { let L = 0; for (let i = 1; i < pts.length; i++) L += Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y); return L; }
function polyPoint(pts, d) {
  for (let i = 1; i < pts.length; i++) { const seg = Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y); if (d <= seg) { const k = seg ? d / seg : 0; return { x: lerp(pts[i - 1].x, pts[i].x, k), y: lerp(pts[i - 1].y, pts[i].y, k) }; } d -= seg; }
  return pts[pts.length - 1];
}
// Draws a dashed polyline up to `k` of its length; dashes are anchored at the start, so they never march.
function drawDashedPath(ctx, pts, k, { width = 2 * PT, dash = [8 * PT, 6 * PT], arrow = false } = {}) {
  const L = polyLength(pts), target = L * k; if (target <= 0) return;
  ctx.save(); ctx.strokeStyle = ACCENT; ctx.lineWidth = width; ctx.setLineDash(dash); ctx.lineCap = 'round'; ctx.lineJoin = 'round';
  ctx.beginPath(); ctx.moveTo(pts[0].x, pts[0].y);
  let acc = 0;
  for (let i = 1; i < pts.length; i++) { const seg = Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y); if (acc + seg >= target) { const p = polyPoint(pts, target); ctx.lineTo(p.x, p.y); break; } ctx.lineTo(pts[i].x, pts[i].y); acc += seg; }
  ctx.stroke();
  if (arrow && k >= 0.999) { const e = pts[pts.length - 1], p = pts[pts.length - 2]; const a = Math.atan2(e.y - p.y, e.x - p.x); ctx.setLineDash([]); ctx.beginPath();
    ctx.moveTo(e.x - 20 * Math.cos(a - 0.6), e.y - 20 * Math.sin(a - 0.6)); ctx.lineTo(e.x, e.y); ctx.lineTo(e.x - 20 * Math.cos(a + 0.6), e.y - 20 * Math.sin(a + 0.6)); ctx.stroke(); }
  ctx.restore();
}
function clearPaths() { pathCanvas.getContext('2d').clearRect(0, 0, pathCanvas.width, pathCanvas.height); }

// ---------- Text helpers ----------
const S2_TEXT = 'Do you want to crab dinner on thirsty', LINE1 = 'Do you want to grab dinner on Thursday?';
const CARET = '<span class="caret"></span>';
function typed(target, n) { return target.slice(0, Math.max(0, Math.min(target.length, n))); }
function pressed(keyEl, t, t0, d = 0.15) { keyEl.classList.toggle('pressed', t >= t0 && t < t0 + d); }
function selectWord(text, word) { return text.replace(word, `<span class="sel">${word}</span>`); }

// ---------- Scenes ----------
function seek(t) {
  const C = CUES;
  hideAll(); clearPaths(); threadSvg.innerHTML = '';
  let cam = DEFAULT;
  genericMic.classList.remove('pressed');

  // ---- Scene 1: text window, panel opens in Listening, 28 chips below ----
  if (t < C.s2) {
    doc.innerHTML = CARET; show(win);
    if (t >= C.s1_panel) {
      const k = prog(t, C.s1_panel, 0.18, easeOut);
      show(pListen, k, `scale(${lerp(0.98, 1, k)})`); pListen.style.transformOrigin = '960px 238px';
      drawWave(waveL, env1, t - C.s1_panel); clockEl.textContent = clock(t - C.s1_panel);
    }
    if (t >= C.s1_overkill) {
      show(chips28); gridChips.forEach((c, i) => { const row = Math.floor(i / 7); c.style.opacity = prog(t, C.s1_overkill + row * 0.15, 0.3, easeOut); c.style.transform = ''; c.style.borderStyle = 'dashed'; });
      cam = camLerp(DEFAULT, fitRect(0, 100, 1920, 1220), prog(t, C.s1_overkill, Math.max(0.8, C.s2 - C.s1_overkill - 0.1)));
    }
  }
  // ---- Scene 2: ordinary dictation, a dull click, the sentence arrives whole ----
  else if (t < C.s3 + 0.3) {
    const fade = t < C.s3 ? 1 : 1 - prog(t, C.s3, 0.3, linear);
    const clicked = t >= C.s2 + 0.5;
    genericMic.classList.toggle('pressed', t >= C.s2 + 0.5 && t < C.s2 + 0.65);
    const arrived = t >= C.s2 + 1.1;
    doc.innerHTML = (arrived ? (t >= C.s2_given ? selectWord(S2_TEXT, 'crab') : S2_TEXT) : '') + CARET;
    show(win, fade);
    cam = pushIn(0.02 * prog(t, C.s2, C.s3 - C.s2, linear));
    void clicked;
  }
  // ---- Scene 3: the hero waveform alone on the backdrop ----
  if (t >= C.s3 && t < C.s4 + 0.5) {
    const fadeIn = prog(t, C.s3, 0.3, linear);
    const slide = t >= C.s4 ? prog(t, C.s4, 0.5) : 0;
    show(heroL, fadeIn * (1 - slide), `translateX(${-1920 * slide}px)`);
    drawWave(heroWave, hero, t - C.s3 + 3.0, { width: 1920 });
  }
  // ---- Scene 4: "grab" and "Thursday?" typed over the mistakes ----
  if (t >= C.s4 && t < C.s5) {
    show(win, prog(t, C.s4, 0.5));
    const t1 = C.s4 + 0.5, rate = 4.5;                    // "grab" typed over the selected "crab"
    const n1 = Math.floor((t - t1) * rate);
    const t2 = C.s4_type - 9 / rate, dbl = t2 - 0.4;      // "thirsty" double-clicked, "Thursday?" typed, finishing on "type"
    let text;
    if (t < t1) text = selectWord(S2_TEXT, 'crab');
    else { const head = 'Do you want to ' + typed('grab', n1) + (n1 < 4 ? '' : '') ; const rest = ' dinner on ';
      if (n1 < 4) text = head + (n1 >= 0 ? '' : '') + rest + 'thirsty';
      else if (t < dbl) text = 'Do you want to grab dinner on thirsty';
      else if (t < t2) text = 'Do you want to grab dinner on <span class="sel">thirsty</span>';
      else text = 'Do you want to grab dinner on ' + typed('Thursday?', Math.floor((t - t2) * rate) + 1); }
    doc.innerHTML = text + CARET;
  }
  // ---- Scene 5: Fennec listens through a pause; ⌃R stops it ----
  if (t >= C.s5 && t < C.s6) {
    doc.innerHTML = LINE1 + CARET; show(win);
    const k = prog(t, C.s5, 0.18, easeOut);
    show(pListen, k, `scale(${lerp(0.98, 1, k)})`);
    const stopAt = C.s6 - 0.45, elapsed = Math.min(t, stopAt) - C.s5;
    drawWave(waveL, env5, elapsed, { frozen: t >= stopAt }); clockEl.textContent = clock(elapsed);
    pressed(doneKey, t, stopAt);
  }
  // ---- Scene 6: the voice test, close crop ----
  if (t >= C.s6 && t < C.s7 + 0.6) {
    const stopAt = C.s7 - 0.45, start = C.s6 - 5.6, elapsed = Math.min(t, stopAt) - start;
    const shrink = t >= C.s7 ? prog(t, C.s7, 0.6) : 0;
    const tx = lerp(0, 960 - 960, shrink);
    show(vcard, 1 - shrink, `translate(${tx}px, ${lerp(0, 330, shrink)}px) scale(${lerp(1, 0.16, shrink)})`);
    vcard.style.transformOrigin = '960px 520px';
    drawWave(vwave, env6, elapsed, { frozen: t >= stopAt, width: 1360 }); vclock.textContent = clock(elapsed);
    pressed(vdoneKey, t, stopAt);
    cam = camLerp(fitRect(200, 40, 1520, 1000), fitRect(0, 100, 1920, 1220), t >= C.s7 ? prog(t, C.s7, 1.5) : 0);
  }
  // ---- Scenes 7–8: the tile above the 28 chips, threads, the few, the re-sort ----
  if (t >= C.s7 && t < C.s9) {
    show(tile, prog(t, C.s7 + 0.2, 0.4)); drawWave(tileWave, env6, 160, { frozen: true, width: 210, height: 60 });
    if (t < C.s7 + 1.5) cam = camLerp(fitRect(200, 40, 1520, 1000), fitRect(0, 100, 1920, 1220), prog(t, C.s7, 1.5)); else cam = fitRect(0, 100, 1920, 1220);
    show(chips28);
    const dimK = prog(t, C.s7_few, 0.4), frontDim = prog(t, C.s8_popular, 0.4), sortK = prog(t, C.s8_yours, 0.6);
    gridChips.forEach((c, i) => {
      const row = Math.floor(i / 7), arrive = C.s7_dozens + i * 0.04 + 0.3;
      let o = prog(t, C.s7 + 0.3 + row * 0.15, 0.3, easeOut);
      const isPick = PICK_SLOTS.includes(i), front = i < 7;
      if (!isPick && !front) o *= lerp(1, 0.4, dimK);
      if (front) o *= lerp(1, 0.4, frontDim);
      c.style.borderStyle = t >= arrive ? 'solid' : 'dashed';
      c.innerHTML = `<span class="glyph">${isPick && t >= C.s7_few ? ICON.check : ICON.circle}</span>` + (isPick && t >= C.s7_few ? '<span class="bar"></span>' : '');
      if (isPick) o *= 1 - sortK;
      c.style.opacity = o;
      c.style.transform = sortK > 0 && !isPick ? `translateY(${40 * sortK}px) scale(${lerp(1, 0.92, sortK)})` : '';
    });
    // 1 pt amber threads from the tile to all 28 chips, 40 ms stagger, fading after "the few"
    if (t >= C.s7_dozens && t < C.s7_few + 0.5) {
      show(threads, 1 - prog(t, C.s7_few, 0.5, linear));
      let svg = '';
      gridChips.forEach((_, i) => { const k = prog(t, C.s7_dozens + i * 0.04, 0.3, linear); if (k <= 0) return; const a = { x: 960, y: 780 }, b = chipCenterTop(i);
        svg += `<line x1="${a.x}" y1="${a.y}" x2="${lerp(a.x, b.x, k)}" y2="${lerp(a.y, b.y, k)}" stroke="${ACCENT}" stroke-width="${PT}" stroke-linecap="round"/>`; });
      threadSvg.innerHTML = svg;
    }
    // Re-sort: the two chips lift to the front as real chips with names and ★ Recommended
    if (sortK > 0) {
      show(named);
      namedEls.forEach((n, i) => { const from = chipPos(PICK_SLOTS[i]), to = { x: 960 - 640 - 10 + i * 660, y: 790 };
        n.style.left = lerp(from.x, to.x, sortK) + 'px'; n.style.top = lerp(from.y, to.y, sortK) + 'px'; n.style.opacity = 1;
        const chip = n.firstElementChild; chip.style.width = lerp(200, 640, sortK) + 'px';
        chip.querySelector('.name').style.opacity = prog(t, C.s8_yours + 0.3, 0.3, linear); chip.querySelector('.mark').style.opacity = prog(t, C.s8_yours + 0.4, 0.3, linear); });
      yourModel.style.opacity = 0;
      tile.style.transform = `translateY(${-110 * sortK}px)`;
    }
  }
  // ---- Scene 9: a dictation goes to the chosen models at once ----
  if (t >= C.s9 && t < C.s10 + 0.15) {
    doc.innerHTML = LINE1 + '\n' + CARET; show(win);
    const open = C.s9 + 0.1, stopAt = C.s9_words;
    if (t < stopAt + 0.15) {
      const k = prog(t, open, 0.18, easeOut); show(pListen, k * (t >= stopAt ? 1 - prog(t, stopAt, 0.15, linear) : 1), `scale(${lerp(0.98, 1, k)})`);
      const elapsed = Math.min(t, stopAt) - open; drawWave(waveL, env9, elapsed, { frozen: t >= stopAt }); clockEl.textContent = clock(Math.max(0, elapsed));
      pressed(doneKey, t, stopAt - 0.1);
    }
    if (t >= stopAt) {
      const fade = t < C.s10 ? prog(t, stopAt, 0.15, linear) : 1 - prog(t, C.s10, 0.15, linear);
      show(pTrans, fade);
      tchips.forEach((c, i) => { const done = t >= stopAt + 1.0 + i * 0.15; c.querySelector('.glyph').innerHTML = done ? ICON.check : '<span class="spinner"></span>';
        c.querySelector('.status').textContent = done ? `Done · ${DATA.picks[i].latency.toFixed(1)} s` : 'Running'; });
      if (t < stopAt + 1.3) {  // threads from the waveform's last bars into both chips together, 300 ms
        show(threads, 1 - prog(t, stopAt + 0.9, 0.3, linear));
        const k = prog(t, stopAt + 0.15, 0.3, linear), a = { x: 760, y: 296 };
        threadSvg.innerHTML = [0, 1].map(i => { const b = { x: 150 + 400 + i * 830, y: 356 }; return `<line x1="${a.x}" y1="${a.y}" x2="${lerp(a.x, b.x, k)}" y2="${lerp(a.y, b.y, k)}" stroke="${ACCENT}" stroke-width="${PT}" stroke-linecap="round"/>`; }).join('');
      }
    }
  }
  // ---- Scenes 10–11: what each model heard, the guess writes itself, the fix, the paste ----
  if (t >= C.s10 && t < C.s12) {
    doc.innerHTML = LINE1 + '\n' + (t >= C.s11_lands ? DATA.take.reference : '') + CARET; show(win);
    const closeAt = C.s11_lands - 0.3;
    const open = prog(t, C.s10, 0.15, linear), close = t >= closeAt ? 1 - prog(t, closeAt, 0.12, linear) : 1;
    show(pReview, open * close);
    // What each model heard: the two transcripts, then a sweep, then the guess writes itself
    heardEl.style.opacity = prog(t, C.s10 + 0.1, 0.4, linear); heardEl.style.display = t >= C.s11_lands - 0.7 - (C.s11_lands - 0.7 - C.s11) * 0.6 ? 'none' : 'flex';
    const sweepK = prog(t, C.s10_compares, 1.5, linear);
    sweepEl.style.display = sweepK > 0 && sweepK < 1 ? 'block' : 'none'; sweepEl.style.top = lerp(70, 300, sweepK) + 'px';
    const writeK = prog(t, C.s10_best, 0.4, linear);
    // Scene 11 steps are fractions of the time before the Paste press, so they fit the recorded sentence.
    const D = C.s11_lands - 0.7 - C.s11, T = f => C.s11 + D * f;
    const picked = t >= T(0.8), previewing = t >= T(0.55) && !picked, selected = t >= T(0.15) && !picked;
    const g = DATA.take.guess, w = DATA.take.wrong, f = DATA.take.fix;
    let html;
    if (picked) html = g.replace(w, `<span class="replaced">${f}</span>`);
    else if (previewing) html = g.replace(w, `<span class="strike">${w}</span> <span class="soft">${f}</span>`);
    else if (selected) html = g.replace(w, `<span class="sel">${w}</span>`);
    else html = g;
    editor.innerHTML = writeK > 0 ? `<div style="clip-path:inset(0 ${(1 - writeK) * 100}% 0 0)">${html}</div>` : '';
    messageEl.textContent = t >= C.s10_best + 0.5 ? DATA.take.caption : '';
    messageEl.style.opacity = prog(t, C.s10_best + 0.5, 0.3, linear);
    // Scene 11: the choice list
    const choicesOpen = t >= T(0.4) && !picked;
    choicesEl.style.display = choicesOpen ? 'block' : 'none';
    if (choicesOpen) { const hi = t >= T(0.55); choicesEl.style.height = lerp(0, 125, prog(t, T(0.4), 0.2)) + 'px';
      choicesEl.innerHTML = `<div class="choice ${hi ? 'hi' : ''}">${hi ? '<span class="bar"></span>' : ''}<span class="k ${t >= T(0.8) - 0.15 && t < T(0.8) ? 'key pressed' : 'key'}" style="font-size:25px">⌘1</span><span><div class="t">${f}</div><div class="s">${DATA.take.fixSource}</div></span></div>`; }
    pressed(guessKey, t, T(0.3)); pressed(pasteKey, t, C.s11_lands - 0.5);
    // Camera: push in on the transcripts, then crop to the review field and choices, then back
    const push = fitRect(110, 238, 1700, 900), crop = fitRect(110, 238, 1700, 830);
    if (t < C.s11) cam = camLerp(DEFAULT, push, prog(t, C.s10, 2.0));
    else if (t < closeAt) cam = camLerp(push, crop, prog(t, C.s11, 1.0));
    else cam = camLerp(crop, DEFAULT, prog(t, closeAt, 0.4));
  }
  // ---- Scene 12: the pasted line lifts into a tile and glides into History ----
  if (t >= C.s12 && t < C.s14 + 0.7) {
    const liftStart = C.s12 + 0.3, lift = prog(t, liftStart, 1.4);
    const glideStart = C.s12_meant + 0.6, glide = prog(t, glideStart, 0.8);
    const fade14 = t >= C.s14 + 0.3 ? 1 - prog(t, C.s14 + 0.3, 0.4, linear) : 1;
    show(win, (1 - prog(t, liftStart, 1.0, linear)) * fade14); doc.innerHTML = LINE1 + '\n' + (lift > 0 ? '' : DATA.take.reference) + CARET;
    const wide = fitRect(0, 160, 1920, 1200);
    cam = camLerp(DEFAULT, wide, prog(t, C.s12, 4.0));
    // The tile: from the line in the window to a hero position, then into the History top row
    if (lift > 0 && glide < 1) {
      show(keep, fade14);
      const from = { x: 272, y: 253, s: 1 }, mid = { x: 560, y: 300, s: 1 }, into = { x: 120 + 500 + 30, y: 520 + 110 + 20, s: 0.55 };
      const p = glide > 0 ? { x: lerp(mid.x, into.x, glide), y: lerp(mid.y, into.y, glide), s: lerp(mid.s, into.s, glide) } : { x: lerp(from.x, mid.x, lift), y: lerp(from.y, mid.y, lift), s: 1 };
      keepTile.style.left = p.x + 'px'; keepTile.style.top = p.y + 'px'; keepTile.style.transform = `scale(${p.s})`;
      keepTile.style.opacity = 1 - prog(t, glideStart + 0.5, 0.3, linear);
      const brightWave = lerp(0.55, 1, prog(t, C.s12_voice, 0.4)) * lerp(1, 0.5, glide);
      drawWave(keepWave, env9, 192, { frozen: true, width: 240, height: 80, dim: brightWave });
      keepWave.style.transform = `scale(${lerp(1, 1.06, prog(t, C.s12_voice, 0.3) * (1 - prog(t, C.s12_voice + 0.3, 0.4)))})`;
      keepTile.querySelector('.txt').style.color = `rgba(28,28,30,${lerp(0.55, 1, prog(t, C.s12_meant, 0.4))})`;
      keepTile.querySelector('.txt').style.opacity = lift;
      keepWave.style.opacity = lift;
    }
    // History: fades in under the tile; the top row appears as the tile lands; older rows arrive one by one in scene 13
    show(history, prog(t, C.s12 + 1.6, 0.8, linear) * fade14);
    topRow.style.opacity = prog(t, glideStart + 0.5, 0.3, linear);
    const gaps = [0.3, 0.3, 0.33, 0.38, 0.45, 0.55, 0.7, 0.9, 1.2, 1.6, 2.2, 3];
    let at = C.s13 + 0.1; olderRows.forEach((r, i) => { r.style.opacity = prog(t, at, 0.25, linear); at += gaps[i]; });
    // Named chips to the right, and the dashed "Your model" chip
    if (t >= C.s12 + 1.6) {
      show(named, prog(t, C.s12 + 1.6, 0.8, linear) * fade14);
      namedEls.forEach((n, i) => { n.style.left = '1420px'; n.style.top = (640 + i * 100) + 'px'; n.style.opacity = 1; const chip = n.firstElementChild; chip.style.width = '640px'; chip.querySelector('.name').style.opacity = 1; chip.querySelector('.mark').style.opacity = 1; });
      yourModel.style.left = '1420px'; yourModel.style.top = '840px'; yourModel.style.opacity = prog(t, C.s13_own - 0.3, 0.4, linear);
      tile.style.transform = '';
    }
    // The dashed amber path from the list to "Your model", 1.2 s stroke reveal
    const pathK = prog(t, C.s13_own - 1.5, 1.2, linear);
    if (pathK > 0) { show(paths, fade14); drawDashedPath(pathCanvas.getContext('2d'), [{ x: 1370, y: 770 }, { x: 1395, y: 770 }, { x: 1395, y: 880 }, { x: 1420, y: 880 }], pathK); }
  }
  // ---- Scene 14: the first Setup question, then the voice test waiting ----
  if (t >= C.s14 + 0.3 && t < C.s15 + 0.4) {
    const inQ = prog(t, C.s14 + 0.3, 0.4, linear), toTest = prog(t, C.s14_test, 0.4, linear), out = t >= C.s15 ? 1 - prog(t, C.s15, 0.4, linear) : 1;
    show(setupq, inQ * (1 - toTest));
    show(vcard2, toTest * out);
    cam = fitRect(200, 40, 1520, 1000);
  }
  // ---- Scene 15: the whole stage in one row; Home's card titles; the loop ----
  if (t >= C.s15 && t < C.end + 0.6) {
    const fadeOut = t >= C.end ? 1 - prog(t, C.end, 0.6, linear) : 1;
    show(stage, prog(t, C.s15, 0.4, linear) * fadeOut);
    cam = camLerp(fitRect(COLX[0] - 40, COLY - 160, 520, 360), fitRect(0, 230, 1920, 700), prog(t, C.s15, 5.0));
    stageTitles.forEach((e, i) => e.style.opacity = prog(t, C.s15 + 1.8 + i * 0.15, 0.4, linear));
    const settle = prog(t, C.s15_pays, 0.8, linear);
    const liveLevels = [...ENV.dinner, ...ENV.patel, ...ENV.dinner];
    drawWave(stageWave, liveLevels.map((l, i) => lerp(l, -60, settle)), t - C.s15 + 8, { width: 400, height: 110, frozen: settle >= 1 });
    // Home's dashed loop arrow from card 4 back to "Your model" in card 2, labelled, and one tile travelling it once
    const loopK = prog(t, C.s15_learning, 1.2, linear);
    const pts = [{ x: COLX[3] + 190, y: COLY + 210 }, { x: COLX[3] + 190, y: 880 }, { x: 1180, y: 880 }, { x: COLX[1] + 220, y: 880 }, { x: COLX[1] + 220, y: COLY + 310 }];
    loopLabel.style.opacity = prog(t, C.s15_learning + 0.5, 0.4, linear);
    stageYour.style.opacity = 1;
    if (loopK > 0) {
      show(paths, fadeOut);
      drawDashedPath(pathCanvas.getContext('2d'), pts, loopK, { arrow: true });
      const travelK = prog(t, C.s15_learning + 1.3, 1.6, easeInOut);
      if (travelK > 0 && travelK < 1) { const p = polyPoint(pts, polyLength(pts) * travelK); traveller.style.left = (p.x - 130) + 'px'; traveller.style.top = (p.y - 30) + 'px'; traveller.style.opacity = 1; }
      else traveller.style.opacity = 0;
    } else { traveller.style.opacity = 0; }
  }
  // ---- Scene 16: end card ----
  if (t >= C.end) show(endcard, prog(t, C.end, 0.6, linear));

  setCamera(cam);
}
window.seek = seek; window.setCues = setCues;
seek(0);
