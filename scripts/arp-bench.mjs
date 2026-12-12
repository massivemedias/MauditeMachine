#!/usr/bin/env node
/**
 * Le banc de reference du MM-ARP (2026-10-22, audit VST3, Mika : "le MM-ARP en
 * VST3 pour Ableton", la base des tests du futur plugin). Fait tourner le
 * moteur du site (src/v4/audio/moog.worklet.js, tel quel, sans navigateur ni
 * son) sur des patchs fixes et une graine : les presets d'usine, le son de
 * depart (INIT), des cas extremes (STACK, WIDE, GLUE, 12 voix tenues). Chaque
 * rendu donne un WAV (32 bits flottants, 48 kHz, stereo) et ses mesures
 * (crete, valeur efficace, centroide, largeur, continu, empreinte SHA-256 des
 * echantillons, calcul par bloc), dans scripts/output/arp-bench/ (hors git).
 *
 *   node scripts/arp-bench.mjs                 tous les patchs, ordinateur (x4, 12 voix, STACK 3, WIDE 8 voix)
 *   node scripts/arp-bench.mjs --phone         le chemin du telephone (x2, 8 voix, STACK 2, WIDE 4 voix)
 *   node scripts/arp-bench.mjs --only ACID,INIT
 *   node scripts/arp-bench.mjs --check         compare a scripts/arp-bench.golden.json (non-regression)
 *   node scripts/arp-bench.mjs --update        reecrit scripts/arp-bench.golden.json
 *   node scripts/arp-bench.mjs --against <moog.worklet.js d'une autre version>
 *        les patchs "legacy" (les reglages ajoutes depuis a leur valeur d'heritage) rendus par les deux moteurs, avec
 *        le meme hasard : identiques au bit pres, ou l'ecart (2026-10-23 : la sonie ponderee K, les bandes de tiers
 *        d'octave de 40 Hz a 16 kHz, l'ecart le plus grand en dBFS, et le contrat F du controle qualite : 0.2 LU,
 *        0.3 dB de 40 Hz a 8 kHz, 0.5 dB de 8 a 14 kHz) ; --all-patches : tous les patchs, pas seulement les legacy
 *   node scripts/arp-bench.mjs --browser       le meme rendu dans un OfflineAudioContext de Chromium (Playwright,
 *        PLAYWRIGHT_MODULE et CHROMIUM_PATH comme scripts/midi-reference.mjs) : la parite Node / navigateur
 *   node scripts/arp-bench.mjs --cpu           le calcul par bloc de 1 a 12 voix tenues (temps CPU, JIT chaud)
 *   node scripts/arp-bench.mjs --worklet <f>   un autre moteur que celui du depot (2026-10-23)
 *   node scripts/arp-bench.mjs --set '{"glue":0}'  des reglages du moteur imposes a tous les patchs (diagnostic,
 *        jamais avec --update)
 *   node scripts/arp-bench.mjs --proposals     les propositions pour Mika (2026-10-23, S22 : presets avec LOAD, INIT a
 *        LOAD 0 / 0.15 / 0.25 / 0.35, cinq presets nouveaux), calees en sonie, dans scripts/output/arp-bench/proposals/
 *
 * Le hasard du moteur suit processorOptions.seed (mulberry32) ; un moteur qui ne
 * la connait pas (--against une version d'avant le 2026-10-22) recoit la meme
 * suite par Math.random. Les potards, les presets et l'arpegiateur sont ceux du
 * vrai code (voyager/params.ts, state/factory.ts, voyager/seq.ts et chords.ts,
 * lus par Vite) ; les notes suivent voyager/arp.ts (suite AUTO, accents, swing
 * du style MM-RYTM du meme nom, DRIFT sur la force des notes). Rien ne sort des
 * enceintes : aucun AudioContext n'est ouvert hors de --browser, et celui-la
 * est un OfflineAudioContext dans un Chromium lance avec --mute-audio.
 */

import { createHash } from 'node:crypto';
import { createServer as httpServer } from 'node:http';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { loudness, thirdBands, THIRDS } from './arp-quality/ana.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
// VOLUME_K de audio/synth.ts, lu dans son texte (0.66, puis 0.56 le 2026-12-11)
const VOLUME_K = Number(/^const VOLUME_K = ([0-9.]+);$/m.exec(await readFile(path.join(ROOT, 'src/v4/audio/synth.ts'), 'utf8'))?.[1]);
if (!(VOLUME_K > 0)) throw new Error('synth.ts : VOLUME_K introuvable');
const OUT = path.join(ROOT, 'scripts/output/arp-bench');
const GOLDEN = path.join(ROOT, 'scripts/arp-bench.golden.json');
// 2026-10-23 : --worklet <fichier> rend un autre moteur (une version d'avant), WAV compris
const WORKLET_ARG = process.argv.indexOf('--worklet');
const WORKLET = WORKLET_ARG > 0 ? path.resolve(process.argv[WORKLET_ARG + 1]) : path.join(ROOT, 'src/v4/audio/moog.worklet.js');
const SR = 48000;
const BLOCK = 128;

/* ---------------- les options ---------------- */

const argv = process.argv.slice(2);
const flag = (f) => argv.includes(f);
const opt = (f, d) => {
  const i = argv.indexOf(f);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : d;
};
const PHONE = flag('--phone');
const OS = Number(opt('--os', PHONE ? 2 : 4));
const VOICES = Number(opt('--voices', PHONE ? 8 : 12));
const STACK_MAX = Number(opt('--stack', PHONE ? 2 : 3));
const WIDE_VOICES = Number(opt('--wide-voices', PHONE ? 4 : 8));
const SEED = Number(opt('--seed', 808));
const BARS = Number(opt('--bars', 4));
const ONLY = opt('--only', '')
  .split(',')
  .map((s) => s.trim().toUpperCase())
  .filter(Boolean);
const AGAINST = opt('--against', '');
const NO_WAV = flag('--no-wav');
// 2026-10-23 : des reglages du moteur imposes (diagnostic : sans GLUE, sous l'ecreteur de sortie...)
const SET = JSON.parse(opt('--set', '{}'));
if (Object.keys(SET).length && flag('--update')) throw new Error('--set ne va pas avec --update');

/* ---------------- le hasard ---------------- */

/** mulberry32, le meme que celui du moteur (audio/moog.worklet.js) */
function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/* ---------------- le vrai code du site (Vite le lit, TypeScript compris) ---------------- */

async function siteModules() {
  const { createServer } = await import('vite');
  const server = await createServer({
    root: ROOT,
    configFile: path.join(ROOT, 'vite.config.ts'),
    logLevel: 'error',
    appType: 'custom',
    // 2026-10-23 : le cache de Vite dans scripts/output (hors git), pas dans node_modules/.vite (un worktree dont
    // node_modules est un lien ecrivait dans celui du depot principal)
    cacheDir: path.join(OUT, '.vite'),
    server: { middlewareMode: true, hmr: false, watch: null },
    optimizeDeps: { noDiscovery: true, include: [] },
  });
  try {
    const params = await server.ssrLoadModule('/src/v4/voyager/params.ts');
    const factory = await server.ssrLoadModule('/src/v4/state/factory.ts');
    const chords = await server.ssrLoadModule('/src/v4/voyager/chords.ts');
    const seq = await server.ssrLoadModule('/src/v4/voyager/seq.ts');
    return { params, factory, chords, seq };
  } finally {
    await server.close();
  }
}

/* ---------------- le moteur, hors navigateur ---------------- */

/**
 * Le moteur d'un fichier (le worklet tel quel) : sampleRate, currentFrame et registerProcessor fournis, le port de
 * messages muet. Le meme objet global que le moteur lit : currentFrame avance bloc par bloc.
 */
async function engineOf(file) {
  const src = await readFile(file, 'utf8');
  const reg = {};
  globalThis.sampleRate = SR;
  globalThis.currentFrame = 0;
  globalThis.currentTime = 0;
  const Base = class {
    constructor() {
      this.port = { postMessage() {}, onmessage: null };
    }
  };
  new Function('AudioWorkletProcessor', 'registerProcessor', `${src}\n//# sourceURL=${file}`)(Base, (n, c) => {
    reg[n] = c;
  });
  if (!reg['mm-voyager']) throw new Error(`${file} : pas de processeur mm-voyager`);
  return reg['mm-voyager'];
}

/** Un rendu bloc par bloc ; Math.random suit la meme graine (un moteur qui ne connait pas processorOptions.seed). */
function render(Proc, opts, seconds, onBlock) {
  const real = Math.random;
  Math.random = mulberry32(opts.seed);
  try {
    globalThis.currentFrame = 0;
    const proc = new Proc({ processorOptions: opts });
    const n = Math.ceil((seconds * SR) / BLOCK) * BLOCK;
    const L = new Float32Array(n);
    const R = new Float32Array(n);
    const bl = new Float32Array(BLOCK);
    const br = new Float32Array(BLOCK);
    let maxVoices = 0;
    const c0 = process.cpuUsage();
    for (let f = 0; f < n; f += BLOCK) {
      globalThis.currentFrame = f;
      globalThis.currentTime = f / SR;
      proc.process([], [[bl, br]]);
      L.set(bl, f);
      R.set(br, f);
      let a = 0;
      for (const v of proc.voices) if (v.on) a += 1;
      if (a > maxVoices) maxVoices = a;
      if (onBlock) onBlock(f, proc);
    }
    const cu = process.cpuUsage(c0);
    return { L, R, maxVoices, cpuUsPerBlock: (cu.user + cu.system) / (n / BLOCK) };
  } finally {
    Math.random = real;
  }
}

/* ---------------- l'arpegiateur (voyager/arp.ts, sans horloge) ---------------- */

const ACCENT = [1, 0.8, 0.92, 1.12];
/** Le tempo et le swing du style MM-RYTM du meme nom (state/factory.ts) ; INIT : le tempo de depart. */
const STYLE = {
  INIT: [130, 0],
  ACID: [130, 0.12],
  'DARK DISCO': [118, 0.18],
  'INDIE DANCE': [122, 0.08],
  MINIMAL: [125, 0.45],
  ROLLING: [138, 0],
  TECHNO: [132, 0.06],
  HOUSE: [124, 0.5],
  ELECTRO: [128, 0.1],
  EBM: [124, 0],
  ITALO: [120, 0],
  'NIGHT DRIVE': [118, 0.18],
  'HYPNO LOOP': [124, 0.3],
  'INDIE PULSE': [122, 0.08],
  'ACID NIGHT': [128, 0.12],
  // Les cinq du 2026-10-26 (factory-arp-14 a 18) : le tempo et le swing de leur ecoute (scripts/arp-quality/proposals.mjs)
  'MS SCREAM': [120, 0.1],
  'MONARK DRIVE': [118, 0.18],
  'SPACE INDIE': [122, 0.08],
  'MS HYPNO': [125, 0.3],
  'RES PING': [125, 0.45],
};

function arpNotes(M, knobs, prog, bars, bpm, swingV, seed) {
  const { params: P, chords: C, seq: Q } = M;
  const rnd = mulberry32(seed ^ 0x5eed);
  const t0 = 0.05;
  const stepDur = 60 / bpm / 4;
  const spn = P.stepsPerNote(knobs.rate);
  const interval = spn * stepDur;
  const per = spn < 1 ? 2 : 1;
  const shift = 12 * P.octaveShift(knobs.octave);
  const mode = P.stepIndex('mode', knobs.mode);
  const notes = [];
  const beats = [];
  let chord = null;
  let noteIdx = 0;
  let last = null;
  for (let bar = 0; bar < bars; bar += 1) {
    const c = prog[bar % prog.length];
    if (c !== chord) noteIdx = 0;
    chord = c;
    const pool = Q.poolSteps(chord, knobs, mode === 3 ? 0 : mode);
    for (let step = 0; step < 16; step += 1) {
      const time = t0 + (bar * 16 + step) * stepDur;
      beats.push({ time, beat: (bar * 16 + step) / 4, bpm, run: bar === 0 && step === 0 });
      if (spn > 1 && step % spn !== 0) continue;
      if (pool.length === 0) continue;
      const swing = (step & 1) === 1 ? swingV * (1 / 3) * stepDur : 0;
      for (let k = 0; k < per; k += 1) {
        const when = time + swing + k * interval;
        const pos = noteIdx % pool.length;
        noteIdx += 1;
        let d = pool[pos];
        if (mode === 3) {
          let pick = Math.floor(rnd() * pool.length);
          if (pool.length > 1 && C.degreeMidi(chord, pool[pick]) + shift === last) pick = (pick + 1) % pool.length;
          d = pool[pick];
        }
        const midi = C.degreeMidi(chord, d) + shift;
        const human = 1 + (rnd() - 0.5) * 0.16 * knobs.drift;
        const accent = Math.max(0.3, (1 + (ACCENT[step % 4] * (k === 1 ? 0.85 : 1) - 1) * 2 * knobs.accent) * human);
        const gate = Math.max(0.005, P.gateFrac(knobs.gate) * interval);
        notes.push({ midi, time: when, gate, accent, from: last });
        last = midi;
      }
    }
  }
  return { notes, beats, seconds: t0 + (bars * 16 * stepDur) + 1.5 };
}

/* ---------------- les patchs ---------------- */

/** Les reglages ajoutes depuis le debut du banc (2026-10-22) ramenes a leur valeur d'heritage : le son d'un patch garde avant eux. */
function legacyOf(M, knobs) {
  const out = { ...knobs };
  for (const k of M.params.VOY_KNOBS) if (k.legacy !== undefined) out[k.id] = k.legacy;
  return out;
}

function patches(M) {
  const P = M.params;
  const defaults = Object.fromEntries(P.VOY_KNOBS.map((k) => [k.id, k.def]));
  const list = [{ name: 'INIT', knobs: defaults, prog: [0, 1, 2, 0] }];
  for (const f of M.factory.arpFactory(16)) list.push({ name: f.name, knobs: f.data.knobs, prog: f.data.prog });
  const has = (id) => P.VOY_KNOB_IDS.includes(id);
  // Les cas extremes des reglages du 2026-10-22 (absents d'un moteur d'avant : ils n'y entrent pas)
  if (has('stack')) list.push({ name: 'X STACK FULL', knobs: { ...defaults, stack: 1, wide: 0, glue: 0 }, prog: [0, 1, 2, 0] });
  if (has('wide')) list.push({ name: 'X WIDE FULL', knobs: { ...defaults, stack: 0, wide: 1, glue: 0 }, prog: [0, 1, 2, 0] });
  if (has('stack') && has('wide') && has('glue')) list.push({ name: 'X ALL FULL', knobs: { ...defaults, stack: 1, wide: 1, glue: 1, sync: 1, fm: 0.4 }, prog: [0, 1, 2, 0] });
  // Le vrai relachement (message noteOff, 2026-10-22) : un accord tenu sans fin, relache note a note (a une heure dite,
  // tout de suite), et une note dont le relachement arrive avant son depart
  if (has('stack')) list.push({ name: 'X HELD NOTE OFF', knobs: { ...defaults }, prog: [0], held: true });
  // Les cas du controle qualite (2026-10-23, Mika : "Pourrais-tu controler ARP pour que le son soit d'extreme bonne
  // qualite ?!") : la SYNC sur les rapports justes (OSC 2 a 0, +12, +19, +24, une mesure chacun, le FINE de depart), le
  // triangle en C8, la resonance a fond coupure au maximum sur des notes tenues (le sifflement du telephone), OVERDRIVE
  // 0.6 en C7
  const sem = (range, semi) => ({ range2: range / 5, semi2: (semi + 7) / 14 });
  if (has('stack')) {
    list.push({ name: 'X SYNC GRID', knobs: { ...defaults, sync: 1, ...sem(3, 0) }, prog: [0, 1, 2, 0], knobTimeline: [[1, sem(4, 0)], [2, sem(4, 7)], [3, sem(5, 0)]] });
    list.push({ name: 'X TRI C8', knobs: { ...defaults, wave1: 0.2, wave2: 0.25, octave: 1, range1: 1, range2: 1, cutoff: 1, envAmt: 0, res: 0 }, prog: [0, 1, 2, 0] });
    list.push({ name: 'X HIGH RES', knobs: { ...defaults, res: 1, cutoff: 1, envAmt: 0 }, prog: [0], heldChord: true });
    list.push({ name: 'X OD06 C7', knobs: { ...defaults, dist: 0.6, octave: 0.75, range1: 1, range2: 0.8, cutoff: 1, envAmt: 0 }, prog: [0, 1, 2, 0] });
  }
  // MODE MS-10 (2026-10-23, S15 : au milieu des cinq crans) : l'arpege de depart, la resonance qui crie
  // SPACE (2026-10-23, S17) : les deux passe-bas du Voyager, une resonance qui chante a deux hauteurs ; et en MS-10
  if (has('space')) list.push({ name: 'X SPACE', knobs: { ...defaults, space: 0.6, res: 0.7 }, prog: [0, 1, 2, 0] });
  if (has('space')) list.push({ name: 'X SPACE MS10', knobs: { ...defaults, space: 1, res: 0.8, fmode: 0.5, wide: 0.4 }, prog: [0, 1, 2, 0] });
  // POLARITY NEG (2026-10-23, S18) : le contour qui ferme le filtre
  if (has('fpol')) list.push({ name: 'X NEG', knobs: { ...defaults, fpol: 1, cutoff: 0.62, envAmt: 0.7, res: 0.55 }, prog: [0, 1, 2, 0] });
  if (P.FMODES.includes('MS-10')) list.push({ name: 'X MS10', knobs: { ...defaults, fmode: P.FMODES.indexOf('MS-10') / (P.FMODES.length - 1), cutoff: 0.3, res: 0.85, envAmt: 0.6 }, prog: [0, 1, 2, 0] });
  // Les memes patchs avec les reglages ajoutes a leur valeur d'heritage : le son d'avant (--against)
  const legacy = list.filter((p) => !p.name.startsWith('X ')).map((p) => ({ name: `LEGACY ${p.name}`, knobs: legacyOf(M, p.knobs), prog: p.prog, legacy: true }));
  return [...list, ...legacy];
}

/* ---------------- les mesures ---------------- */

function fft(re, im) {
  const n = re.length;
  for (let i = 1, j = 0; i < n; i += 1) {
    let bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) {
      [re[i], re[j]] = [re[j], re[i]];
      [im[i], im[j]] = [im[j], im[i]];
    }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const ang = (-2 * Math.PI) / len;
    const wr = Math.cos(ang);
    const wi = Math.sin(ang);
    for (let i = 0; i < n; i += len) {
      let cr = 1;
      let ci = 0;
      for (let k = 0; k < len / 2; k += 1) {
        const a = i + k;
        const b = a + len / 2;
        const br = re[b] * cr - im[b] * ci;
        const bi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - br;
        im[b] = im[a] - bi;
        re[a] += br;
        im[a] += bi;
        const t = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = t;
      }
    }
  }
}

const db = (x) => 20 * Math.log10(Math.max(1e-12, x));
const r2 = (x) => Math.round(x * 100) / 100;

function metrics(L, R) {
  const n = L.length;
  const a = Math.round(0.05 * SR);
  let peak = 0;
  let sm = 0;
  let ss = 0;
  let mean = 0;
  let bad = 0;
  for (let i = 0; i < n; i += 1) {
    const l = L[i];
    const r = R[i];
    if (!Number.isFinite(l) || !Number.isFinite(r)) bad += 1;
    const al = Math.abs(l);
    const ar = Math.abs(r);
    if (al > peak) peak = al;
    if (ar > peak) peak = ar;
    if (i < a) continue;
    const m = 0.5 * (l + r);
    const s = 0.5 * (l - r);
    sm += m * m;
    ss += s * s;
    mean += m;
  }
  const cnt = Math.max(1, n - a);
  // Le centroide du milieu : spectres de 32768 points mis bout a bout (fenetre de Hann)
  const N = 32768;
  const acc = new Float64Array(N / 2);
  for (let s = a; s + N <= n; s += N / 2) {
    const re = new Float64Array(N);
    const im = new Float64Array(N);
    for (let i = 0; i < N; i += 1) re[i] = 0.5 * (L[s + i] + R[s + i]) * (0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (N - 1)));
    fft(re, im);
    for (let i = 0; i < N / 2; i += 1) acc[i] += re[i] * re[i] + im[i] * im[i];
  }
  let tot = 0;
  let cen = 0;
  for (let i = 1; i < N / 2; i += 1) {
    const f = (i * SR) / N;
    if (f < 20 || f > 20000) continue;
    tot += acc[i];
    cen += acc[i] * f;
  }
  const rms = Math.sqrt(sm / cnt);
  const hash = createHash('sha256');
  hash.update(Buffer.from(L.buffer, L.byteOffset, L.byteLength));
  hash.update(Buffer.from(R.buffer, R.byteOffset, R.byteLength));
  return {
    peakDb: r2(db(peak)),
    rmsDb: r2(db(rms)),
    crestDb: r2(db(peak) - db(rms)),
    centroidHz: tot > 0 ? Math.round(cen / tot) : 0,
    sideDb: r2(db(Math.sqrt(ss / cnt)) - db(rms)),
    dc: Number((mean / cnt).toExponential(2)),
    nonFinite: bad,
    sha256: hash.digest('hex').slice(0, 32),
  };
}

async function writeWav(file, L, R) {
  const n = L.length;
  const buf = Buffer.alloc(44 + n * 8);
  buf.write('RIFF', 0);
  buf.writeUInt32LE(36 + n * 8, 4);
  buf.write('WAVE', 8);
  buf.write('fmt ', 12);
  buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(3, 20);
  buf.writeUInt16LE(2, 22);
  buf.writeUInt32LE(SR, 24);
  buf.writeUInt32LE(SR * 8, 28);
  buf.writeUInt16LE(8, 32);
  buf.writeUInt16LE(32, 34);
  buf.write('data', 36);
  buf.writeUInt32LE(n * 8, 40);
  for (let i = 0; i < n; i += 1) {
    buf.writeFloatLE(L[i], 44 + i * 8);
    buf.writeFloatLE(R[i], 48 + i * 8);
  }
  await writeFile(file, buf);
}

const fileName = (name) => name.replace(/[^A-Z0-9]+/gi, '_').replace(/^_|_$/g, '');

/** Les options du moteur pour un patch : ses reglages en unites physiques (voyager/params.ts engineParams), le tempo, les notes. */
/** X HELD NOTE OFF : les notes sans fin et leurs relachements (des messages a leur instant, comme ceux du port). */
function heldNotes() {
  const n = (midi, time) => ({ midi, time, gate: Infinity, accent: 1, from: null });
  const off = (at, midi, time) => ({ at, msg: time === undefined ? { type: 'noteOff', midi } : { type: 'noteOff', midi, time } });
  return {
    notes: [n(54, 0.05), n(57, 0.05), n(61, 0.05), n(66, 1.6)],
    timeline: [off(0.6, 54, 0.62), off(0.9, 57), off(1.0, 66, 2.0), off(1.2, 61, 1.25)],
    beats: [],
    seconds: 3.5,
  };
}

/** X HIGH RES (2026-10-23) : un accord tenu 3 s (la resonance a fond, coupure au maximum). */
function heldChord() {
  const n = (midi) => ({ midi, time: 0.05, gate: 3, accent: 1, from: null });
  return { notes: [n(54), n(61), n(66)], timeline: [], beats: [], seconds: 3.6 };
}

function engineOpts(M, p, extra = {}) {
  const [bpm, swing] = STYLE[p.name.replace(/^LEGACY /, '')] ?? STYLE.INIT;
  const held = p.held ? heldNotes() : p.heldChord ? heldChord() : null;
  const { notes, beats, seconds } = held ?? arpNotes(M, p.knobs, p.prog, BARS, bpm, swing, SEED);
  // Des potards changes en cours de rendu (X SYNC GRID) : [mesure, potards], au debut de la mesure
  const kt = (p.knobTimeline ?? []).map(([bar, k]) => ({ at: 0.05 + (bar * 16 * 60) / bpm / 4 - 0.001, msg: { type: 'params', params: M.params.engineParams({ ...p.knobs, ...k }) } }));
  if (kt.length) Object.assign(extra, { timeline: kt });
  // outLevel : le gain de VOLUME apres le moteur, pour son ecreteur de sortie (audio/synth.ts volGain : VOLUME au carre x
  // VOLUME_K, DELAY et REVERB repris)
  const k = p.knobs;
  const outLevel = (k.volume * k.volume * VOLUME_K) / (1 + 0.35 * k.delay + 0.5 * k.reverb);
  const params = { ...M.params.engineParams(p.knobs), bpm, outLevel, ...SET };
  return { opts: { params, notes, beats, ...(held ? { timeline: held.timeline } : {}), os: OS, maxVoices: VOICES, maxStack: STACK_MAX, wideVoices: WIDE_VOICES, seed: SEED, ...extra }, seconds };
}

/* ---------------- la parite avec le navigateur (--browser) ---------------- */

function playwright() {
  const require = createRequire(import.meta.url);
  for (const id of [process.env.PLAYWRIGHT_MODULE, 'playwright', 'playwright-core'].filter(Boolean)) {
    try {
      return require(id);
    } catch {
      /* le suivant */
    }
  }
  return null;
}

async function browserRender(page, src, opts, seconds) {
  const b64 = await page.evaluate(
    async ({ src, opts, seconds, sr }) => {
      const oc = new OfflineAudioContext(2, Math.ceil((seconds * sr) / 128) * 128, sr);
      const url = URL.createObjectURL(new Blob([src], { type: 'application/javascript' }));
      await oc.audioWorklet.addModule(url);
      const node = new AudioWorkletNode(oc, 'mm-voyager', { numberOfInputs: 0, numberOfOutputs: 1, outputChannelCount: [2], processorOptions: opts });
      node.connect(oc.destination);
      const buf = await oc.startRendering();
      const n = buf.length;
      const f = new Float32Array(2 * n);
      f.set(buf.getChannelData(0), 0);
      f.set(buf.getChannelData(1), n);
      const u8 = new Uint8Array(f.buffer);
      let s = '';
      for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
      return btoa(s);
    },
    { src, opts, seconds, sr: SR }
  );
  const buf = Buffer.from(b64, 'base64');
  const f = new Float32Array(buf.buffer, buf.byteOffset, buf.length / 4);
  const n = f.length / 2;
  return { L: f.slice(0, n), R: f.slice(n) };
}

/**
 * L'ecart entre deux rendus : la part d'echantillons identiques, le plus grand ecart (et en dB) ; 2026-10-23 : la sonie
 * ponderee K (sans porte) et les bandes de tiers d'octave (40 Hz a 16 kHz, celles a moins de 80 dB sous la plus forte),
 * le contrat F du controle qualite (0.2 LU ; 0.3 dB de 40 Hz a 8 kHz ; 0.5 dB de 8 a 14 kHz).
 */
function diff(a, b, spectral = false) {
  const base = diffSamples(a, b);
  if (!spectral || base.maxAbsDiff === 0) return { ...base, sameSha: base.maxAbsDiff === 0 };
  const st = Math.round(0.05 * SR);
  const lu = loudness(a.L, a.R, st) - loudness(b.L, b.R, st);
  const ba = thirdBands(a.L, a.R, st);
  const bb = thirdBands(b.L, b.R, st);
  const top = Math.max(...bb);
  let low = 0;
  let mid = 0;
  let high = 0;
  let worstF = 0;
  let worstD = 0;
  for (let i = 0; i < THIRDS.length; i += 1) {
    if (bb[i] < top - 80) continue;
    const d = ba[i] - bb[i];
    const f = THIRDS[i];
    if (f <= 8000 && Math.abs(d) > Math.abs(low)) low = d;
    else if (f > 8000 && f <= 14000 && Math.abs(d) > Math.abs(mid)) mid = d;
    else if (f > 14000 && Math.abs(d) > Math.abs(high)) high = d;
    if (Math.abs(d) > Math.abs(worstD)) {
      worstD = d;
      worstF = f;
    }
  }
  const okF = Math.abs(lu) <= 0.2 && Math.abs(low) <= 0.3 && Math.abs(mid) <= 0.5;
  return { ...base, sameSha: false, lu: r2(lu), band40to8k: r2(low), band8to14k: r2(mid), band14to16k: r2(high), worstBandHz: worstF, worstBandDb: r2(worstD), contractF: okF };
}

/** L'ecart echantillon par echantillon (2026-10-23 : et apres les 20 premieres ms, le fondu de MODE au depart d'avant). */
function diffSamples(a, b) {
  const n = Math.min(a.L.length, b.L.length);
  const i20 = Math.round(0.02 * SR);
  let same = 0;
  let max = 0;
  let after = 0;
  for (let i = 0; i < n; i += 1) {
    for (const [x, y] of [
      [a.L[i], b.L[i]],
      [a.R[i], b.R[i]],
    ]) {
      const d = Math.abs(x - y);
      if (d === 0) same += 1;
      if (d > max) max = d;
      if (i >= i20 && d > after) after = d;
    }
  }
  return { identicalPct: Math.round((1e6 * same) / (2 * n)) / 1e4, maxAbsDiff: max, maxDiffDb: max > 0 ? r2(db(max)) : null, maxDiffDbAfter20ms: after > 0 ? r2(db(after)) : null };
}

/* ---------------- le calcul (--cpu) ---------------- */

function cpuTable(M, Proc) {
  const D = Object.fromEntries(M.params.VOY_KNOBS.map((k) => [k.id, k.def]));
  const cases = [
    ['plain', {}],
    ['STACK', { stack: 0.5 }],
    ['WIDE', { wide: 0.6 }],
    ['GLUE', { glue: 0.5 }],
    ['STACK+WIDE+GLUE', { stack: 0.5, wide: 0.6, glue: 0.5 }],
  ].filter(([, x]) => Object.keys(x).every((id) => M.params.VOY_KNOB_IDS.includes(id)));
  const run = (knobs, nv) => {
    const params = { ...M.params.engineParams(knobs), bpm: 130, aS: 1 };
    const notes = Array.from({ length: nv }, (_, i) => ({ midi: 54 + i * 3, time: 0, gate: 100, accent: 1, from: null }));
    let best = Infinity;
    for (let k = 0; k < 3; k += 1) best = Math.min(best, render(Proc, { params, notes, os: OS, maxVoices: VOICES, maxStack: STACK_MAX, wideVoices: WIDE_VOICES, seed: SEED }, 1.5).cpuUsPerBlock);
    return best;
  };
  run(D, 4);
  console.log(`calcul par bloc de 128 (us, temps CPU, le meilleur de 3), x${OS}, ${VOICES} voix, STACK ${STACK_MAX}, WIDE ${WIDE_VOICES} voix ; le temps reel : ${Math.round((BLOCK / SR) * 1e6)} us`);
  for (const [name, x] of cases) {
    const row = [1, 4, 8, 12].filter((nv) => nv <= VOICES).map((nv) => `${nv}v ${run({ ...D, ...x }, nv).toFixed(0)}`);
    console.log(`  ${name.padEnd(16)} ${row.join(' | ')}`);
  }
}

/* ---------------- le banc ---------------- */

/**
 * --proposals (2026-10-23, S22) : ce que S23 changerait, a ecouter par Mika (rien n'est applique au site) ; le moteur
 * seul, la meme graine et les memes notes que le banc : chaque preset d'usine aujourd'hui et propose (LOAD, ACID NIGHT et
 * NIGHT DRIVE revus), INIT a LOAD 0 / 0.15 / 0.25 / 0.35, les cinq presets nouveaux (scripts/arp-quality/proposals.mjs).
 * Chaque proposition calee en sonie sur sa reference (le gain, la retouche de VOLUME qu'il faudrait, est donne) ; WAV
 * dans scripts/output/arp-bench/proposals/. La chaine complete (chorus, DELAY, REVERB) : scripts/arp-quality/ab.mjs.
 */
async function proposals(M, Proc) {
  const { FACTORY_LOAD, FACTORY_UPDATES, INIT_LOADS, NEW_PRESETS, proposedKnobs } = await import('./arp-quality/proposals.mjs');
  const dir = path.join(OUT, 'proposals');
  await mkdir(dir, { recursive: true });
  const defaults = Object.fromEntries(M.params.VOY_KNOBS.map((k) => [k.id, k.def]));
  const one = (name, knobs, prog, bpmSwing) => {
    const p = { name, knobs, prog };
    const [bpm, swing] = bpmSwing ?? STYLE[name] ?? STYLE.INIT;
    const { notes, beats, seconds } = arpNotes(M, knobs, prog, BARS, bpm, swing, SEED);
    const k = knobs;
    const outLevel = (k.volume * k.volume * VOLUME_K) / (1 + 0.35 * k.delay + 0.5 * k.reverb);
    const opts = { params: { ...M.params.engineParams(knobs), bpm, outLevel }, notes, beats, os: OS, maxVoices: VOICES, maxStack: STACK_MAX, wideVoices: WIDE_VOICES, seed: SEED };
    void p;
    return render(Proc, opts, seconds);
  };
  const rows = [];
  const save = async (file, r, ref, what) => {
    const lu = loudness(r.L, r.R);
    let gain = 1;
    if (ref) {
      gain = Math.pow(10, (ref.lu - lu) / 20);
      for (let i = 0; i < r.L.length; i += 1) {
        r.L[i] *= gain;
        r.R[i] *= gain;
      }
    }
    await writeWav(path.join(dir, `${file}.wav`), r.L, r.R);
    const m = metrics(r.L, r.R);
    rows.push({ file, what, lufs: Math.round(loudness(r.L, r.R) * 100) / 100, peakDb: m.peakDb, centroidHz: m.centroidHz, gainDb: Math.round(20 * Math.log10(gain) * 100) / 100 });
    return { lu };
  };
  const init = await save('P00-init-today', one('INIT', defaults, [0, 1, 2, 0]), null, 'INIT aujourd hui');
  for (const l of INIT_LOADS) await save(`P00-init-load-${Math.round(l * 100)}`, one('INIT', { ...defaults, load: l }, [0, 1, 2, 0]), init, `INIT a LOAD ${l}`);
  for (const f of M.factory.arpFactory(16)) {
    // 2026-10-26 : les cinq nouveaux sont devenus des presets d'usine ; leur LOAD est le leur (les N- plus bas)
    if (NEW_PRESETS.some((n) => n.name === f.name)) continue;
    const knobs = { ...defaults, ...f.data.knobs };
    const slugN = f.name.toLowerCase().replace(/[^a-z0-9]+/g, '-');
    const ref = await save(`P-${slugN}-today`, one(f.name, knobs, f.data.prog), null, `${f.name} aujourd hui`);
    const ch = { load: FACTORY_LOAD[f.name] ?? 0.25, ...(FACTORY_UPDATES[f.name] ?? {}) };
    await save(`P-${slugN}-proposed`, one(f.name, proposedKnobs(f.name, knobs), f.data.prog), ref, `${f.name} propose ${JSON.stringify(ch)}`);
  }
  for (const n of NEW_PRESETS) await save(`N-${n.name.toLowerCase().replace(/[^a-z0-9]+/g, '-')}`, one(n.name, { ...defaults, volume: 0.75, ...n.knobs }, n.prog, [n.bpm, n.swing]), init, `${n.name} (nouveau, ${n.style}, ${n.bpm} BPM ; cale sur INIT)`);
  for (const r of rows) console.log(`  ${r.file.padEnd(34)} ${String(r.lufs).padStart(7)} LUFS  crete ${String(r.peakDb).padStart(6)} dBFS  centroide ${String(r.centroidHz).padStart(5)} Hz  gain ${String(r.gainDb).padStart(6)} dB  ${r.what}`);
  await writeFile(path.join(dir, 'proposals.json'), `${JSON.stringify(rows, null, 1)}\n`);
  console.log(`${rows.length} rendus dans ${path.relative(ROOT, dir)}/`);
}

async function main() {
  const M = await siteModules();
  const Proc = await engineOf(WORKLET);
  if (flag('--cpu')) {
    cpuTable(M, Proc);
    return;
  }
  if (flag('--proposals')) {
    await proposals(M, Proc);
    return;
  }
  const Other = AGAINST ? await engineOf(path.resolve(AGAINST)) : null;
  const tag = PHONE ? 'phone' : `os${OS}`;
  const dir = path.join(OUT, tag);
  await mkdir(dir, { recursive: true });
  let list = patches(M);
  if (ONLY.length) list = list.filter((p) => ONLY.includes(p.name) || ONLY.includes(p.name.replace(/^LEGACY /, '')));
  if (Other && !flag('--all-patches')) list = list.filter((p) => p.legacy);
  const res = {};
  let pw = null;
  let browser = null;
  let page = null;
  let blank = null;
  if (flag('--browser')) {
    pw = playwright();
    if (!pw) console.log('--browser : Playwright absent (npm i --no-save playwright), la parite est sautee');
    else {
      const linux = process.platform === 'linux';
      browser = await pw.chromium.launch({ executablePath: process.env.CHROMIUM_PATH || undefined, args: ['--mute-audio', ...(linux ? ['--use-gl=swiftshader', '--enable-unsafe-swiftshader'] : [])] });
      // Une page servie par 127.0.0.1 (un contexte sur : l'AudioWorklet n'existe pas sur about:blank)
      blank = httpServer((_q, r) => {
        r.setHeader('content-type', 'text/html');
        r.end('<!doctype html><title>arp-bench</title>');
      });
      await new Promise((ok) => blank.listen(0, '127.0.0.1', ok));
      page = await browser.newPage();
      await page.goto(`http://127.0.0.1:${blank.address().port}/`);
    }
  }
  const src = page ? await readFile(WORKLET, 'utf8') : '';
  try {
    for (const p of list) {
      const { opts, seconds } = engineOpts(M, p);
      const r = render(Proc, opts, seconds);
      const m = { ...metrics(r.L, r.R), maxVoices: r.maxVoices, cpuUsPerBlock: Math.round(r.cpuUsPerBlock) };
      if (Other) m.against = diff(r, render(Other, opts, seconds), true);
      if (page) m.browser = diff(r, await browserRender(page, src, opts, seconds));
      res[p.name] = m;
      if (!NO_WAV) await writeWav(path.join(dir, `${fileName(p.name)}.wav`), r.L, r.R);
      const ag = m.against;
      const agTxt = !ag ? '' : ag.sameSha ? 'against identique au bit pres' : `against ${ag.identicalPct}% identiques, ecart max ${ag.maxDiffDb} dBFS (apres 20 ms ${ag.maxDiffDbAfter20ms}), sonie ${ag.lu} LU, bandes ${ag.band40to8k} / ${ag.band8to14k} / ${ag.band14to16k} dB (pire ${ag.worstBandDb} a ${ag.worstBandHz} Hz), contrat F ${ag.contractF ? 'tenu' : 'NON TENU'}`;
      const extra = [agTxt, m.browser ? `navigateur ${m.browser.identicalPct}% identiques, ecart max ${m.browser.maxAbsDiff}${m.browser.maxDiffDb !== null ? ` (${m.browser.maxDiffDb} dB)` : ''}` : ''].filter(Boolean).join(' ; ');
      console.log(`${p.name.padEnd(22)} crete ${String(m.peakDb).padStart(6)} dB  efficace ${String(m.rmsDb).padStart(6)} dB  centroide ${String(m.centroidHz).padStart(5)} Hz  cote ${String(m.sideDb).padStart(6)} dB  ${m.cpuUsPerBlock} us${extra ? '  ' + extra : ''}`);
    }
  } finally {
    if (browser) await browser.close();
    if (blank) blank.close();
  }
  const meta = { date: new Date().toISOString(), seed: SEED, bars: BARS, os: OS, voices: VOICES, maxStack: STACK_MAX, wideVoices: WIDE_VOICES, node: process.version };
  await writeFile(path.join(dir, 'metrics.json'), `${JSON.stringify({ meta, res }, null, 1)}\n`);
  console.log(`\n${list.length} rendus dans ${path.relative(ROOT, dir)}/`);
  // Non-regression : les empreintes et les mesures gardees
  if (flag('--update')) {
    let golden = {};
    try {
      golden = JSON.parse(await readFile(GOLDEN, 'utf8'));
    } catch {
      /* un premier fichier */
    }
    golden[tag] = { meta: { seed: SEED, bars: BARS, os: OS, voices: VOICES, maxStack: STACK_MAX, wideVoices: WIDE_VOICES }, res: Object.fromEntries(Object.entries(res).map(([k, v]) => [k, { sha256: v.sha256, peakDb: v.peakDb, rmsDb: v.rmsDb, centroidHz: v.centroidHz, sideDb: v.sideDb }])) };
    await writeFile(GOLDEN, `${JSON.stringify(golden, null, 1)}\n`);
    console.log(`${path.relative(ROOT, GOLDEN)} mis a jour (${tag})`);
  }
  if (flag('--check')) {
    const golden = JSON.parse(await readFile(GOLDEN, 'utf8'))[tag];
    if (!golden) throw new Error(`pas de reference ${tag} dans ${GOLDEN} (--update)`);
    let changed = 0;
    for (const [name, m] of Object.entries(res)) {
      const g = golden.res[name];
      if (!g) {
        console.log(`  ${name} : nouveau (pas de reference)`);
        continue;
      }
      if (g.sha256 === m.sha256) continue;
      // Une empreinte qui differe : un autre Node arrondit peut-etre autrement ; les mesures disent si le son a bouge
      const moved = Math.abs(g.peakDb - m.peakDb) > 0.05 || Math.abs(g.rmsDb - m.rmsDb) > 0.05 || Math.abs(g.centroidHz - m.centroidHz) > 5 || Math.abs(g.sideDb - m.sideDb) > 0.1;
      if (moved) changed += 1;
      console.log(`  ${name} : ${moved ? 'LE SON A CHANGE' : 'empreinte differente, mesures identiques (arrondi)'} (crete ${g.peakDb} -> ${m.peakDb}, efficace ${g.rmsDb} -> ${m.rmsDb}, centroide ${g.centroidHz} -> ${m.centroidHz})`);
    }
    console.log(changed ? `\n${changed} patch(s) sonnent autrement que la reference` : '\naucun changement de son');
    if (changed) process.exitCode = 1;
  }
  if (Other) {
    const off = Object.entries(res).filter(([, m]) => m.against.maxAbsDiff !== 0);
    const broke = off.filter(([, m]) => !m.against.contractF);
    console.log(off.length ? `\n${off.length} patch(s) different de ${AGAINST} ; contrat F tenu par ${off.length - broke.length}${broke.length ? `, PAS par ${broke.map(([n]) => n).join(', ')}` : ''}` : `\nidentiques au bit pres a ${AGAINST}`);
    if (off.length) process.exitCode = 1;
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
