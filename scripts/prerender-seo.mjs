/**
 * prerender-seo.mjs : genere un index.html statique par route dans dist/.
 *
 * POURQUOI : le site est une SPA. Google execute le JS et voit les meta
 * injectees par useSEO(), mais PAS les crawlers sociaux :
 * Facebook, LinkedIn, WhatsApp, Slack, iMessage, Discord et Twitter lisent
 * le HTML brut sans executer une ligne de JavaScript.
 *
 * Sans ce script, partager https://mauditemachine.com/shows sur Facebook
 * affiche le titre et la description de la page d'accueil. Avec, chaque
 * URL partagee a son propre apercu.
 *
 * COMMENT : on clone dist/index.html vers dist/<route>/index.html en
 * remplacant title / description / canonical / OG / Twitter par les valeurs
 * de la route. Le bundle JS reste identique, donc React Router reprend la
 * main normalement cote client (aucun impact sur la navigation).
 *
 * GitHub Pages sert automatiquement dist/shows/index.html pour /shows.
 *
 * 2026-10-04 (referencement, Mika : "Je veux que tu augmentes le
 * referencement aussi, c'est important.") :
 * - le texte propre a chaque page de la machine reste dans le DOM apres le
 *   montage (hors de #root) : Google indexe la page rendue, et sans lui les
 *   37 pages de morceaux avaient le meme contenu rendu (toutes les sections) ;
 * - /radar/ a sa page statique (elle repondait 404, servie par 404.html) ;
 *   404.html passe en noindex ;
 * - pages de morceaux : pochette en apercu (JPEG tire de la pochette des
 *   goodies), titre avec l'album ou le label, MusicAlbum Limbos complet,
 *   EPs en MusicAlbum, plus de texte (tracklist, date exacte) ;
 * - texte reel sur GOODIES, MERCH et STUDIO (les memes donnees que la
 *   machine), mixtapes de la machine, profils officiels, ContactPage ;
 * - titre et description de /shows/ avec les prochaines dates.
 * Les donnees communes avec sitemap.xml : scripts/seo-shared.mjs.
 *
 * 2026-10-10 (brief de Mika, mise a jour complete) : un seul titre et une
 * seule description par langue pour toutes les pages (sauf les pages de
 * morceaux, qui gardent les leurs), le jeu Open Graph complet du brief sur
 * chaque page, un seul MusicGroup par page (le bloc id="ld-artist" de
 * seo-shared.mjs, les autres noeuds le citent par son @id), nouveau
 * positionnement (indie dance et dark disco), base Montpellier, bios du
 * brief mot pour mot.
 *
 * 2026-10-11 (referencement, Mika : "je veux que le site soit vraiment tres
 * utilise et remarque par des journaux de news sur la musique electronique,
 * ca doit etre affiche dans les recherches") :
 * - MM-STUDIO (la machine de l'accueil) a ses pages statiques : un hub et
 *   une page par machine (MM-RYTM, MM-ARP, MM-DECKS), en EN, FR et ES, sur
 *   le modele des pages FR / ES (scripts/mm-studio-content.mjs, le texte) ;
 *   un WebApplication en JSON-LD, relie a l'accueil ;
 * - maillage : NAV, l'accueil, /studio/ et les pages FR / ES y menent ;
 * - MusicEvent : le pays tire du dernier segment du lieu (jamais CA par
 *   defaut), le performer complet, les champs optionnels d'events.json ;
 * - favicon.svg et favicon.ico a la racine, sur les pages simples aussi.
 */

import { readFileSync, writeFileSync, mkdirSync, existsSync, rmSync } from 'node:fs';
import { join, basename } from 'node:path';
import { C, URL as KIT_URL } from '../docs/presskit-2027/content.mjs';
import {
  ROOT,
  SITE,
  readJson,
  readText,
  inPublic,
  norm,
  loadDisco,
  loadGoodies,
  coverOf,
  loadSocials,
  OG_IMAGE as OG_DEFAULT,
  OG_STUDIO_IMAGE,
  ogLocaleTags,
  twitterSite,
  POSITIONING,
  POSITIONING_SHORT,
  BIO_SHORT,
  BIO_LONG,
  ARTIST_ID,
  artistScript,
} from './seo-shared.mjs';
import { MM_STUDIO_PAGES, MM_STUDIO_APP_ID, MM_STUDIO_MACHINES, MM_STUDIO_SHOTS, MM_STUDIO_FEATURES, MM_STUDIO_OG_ALT, DECKS_GONE, clusterOf, englishOf } from './mm-studio-content.mjs';
import { PATTERNS, midiOf, midiPath, imagePath, patternSvg, patternCheck } from './mm-studio-patterns.mjs';

const DIST = join(ROOT, 'dist');
/** L'image d'apercu du site (1200 x 630, la photo booth-blue recadree, declaree dans index.html). */
const OG_IMAGE = OG_DEFAULT.url;

// Source unique partagee avec src/lib/seo.ts (pas de divergence possible)
const SEO_META = readJson('src/data/seo-meta.json', {});
// STUDIO (2026-12-26) : la page de Sonaa Studio (le meme fichier que src/pages/studio/StudioPage.tsx)
const SONAA_STUDIO = readJson('src/data/sonaaStudio.json');
/** L'image d'apercu de /studio/ : celle de la page Studio de sonaa.ca (1200 x 630). */
const OG_SONAA_STUDIO = {
  url: `${SITE}/images/sonaa-studio/share.jpg`,
  width: 1200,
  height: 630,
  type: 'image/jpeg',
  alt: 'Sonaa Studio: free beta on January 2 for Mac and Windows, and the names of its 46 plugins',
};

// Le HTML statique est genere en anglais : c'est la langue de fallback du
// site et celle des crawlers sociaux (qui n'envoient pas de Accept-Language
// exploitable). Le client bascule ensuite en FR/ES via useSEO() au mount.
const STATIC_LANG = 'en';

// '/' est deja gere par dist/index.html, on prerender les 6 autres routes
// bascule v2 : les URLs v1 redirigent cote client, plus de prerender.
// 2026-09-30 : /techrider/ (route React) recoit sa vraie page statique :
// GitHub Pages la sert en 200 au lieu du repli 404.html. Avec la barre
// finale, comme /press/ : /techrider repond 301 vers elle.
// 2026-10-01 : /presskit/ aussi (la machine et la visionneuse du press kit),
// meme principe : 200 et indexable, /presskit repond 301 vers elle.
// 2026-10-02 (referencement) : chaque section de la machine a son adresse
// (src/v4/state/sectionRoute.ts) et sa page statique, avec son contenu en
// HTML lisible sans JavaScript (moteurs, reseaux sociaux, assistants IA).
// 2026-10-04 : /radar/ (la page Radar de la v2), meme principe que /techrider/.
const ROUTES = ['/techrider/', '/presskit/', '/tracks/', '/mixtapes/', '/shows/', '/contact/', '/goodies/', '/merch/', '/studio/', '/radar/', '/plugins/', '/vst3/', '/mm-rytm/play/', '/mm-arp/play/'];

/**
 * Les pages React de la v2 (fiche technique, Radar) rendent leur propre
 * texte : leur contenu statique reste dans #root et React le remplace au
 * montage. Toutes les autres adresses sont la machine (v4), dont le DOM
 * rendu est le meme partout : leur texte reste a cote de #root.
 */
/** Les pages du site hors de la machine (2026-11-27, src/pages/site/SiteShell.tsx) : #seo-static garde, sans coquille. */
const SITE_PAGES = new Set(['/shows/', '/goodies/', '/tracks/', '/mixtapes/', '/presskit/', '/studio/']);
const REACT_PAGES = new Set(['/techrider/', '/radar/', '/plugins/', '/mm-rytm/play/', '/mm-arp/play/']);

const indexPath = join(DIST, 'index.html');
if (!existsSync(indexPath)) {
  console.error('ERREUR : dist/index.html introuvable, lancer vite build avant');
  process.exit(1);
}
/**
 * Le bloc JSON-LD de l'artiste (id="ld-artist") remplace par celui de
 * seo-shared.mjs : la copie d'index.html (ou de /press/) ne peut pas
 * diverger. Absent : il est ajoute, toujours un seul.
 */
const LD_ARTIST = /<script\s+type=["']application\/ld\+json["']\s+id=["']ld-artist["']\s*>[\s\S]*?<\/script>/i;
const withArtist = (html) => (LD_ARTIST.test(html) ? html.replace(LD_ARTIST, () => artistScript()) : html.replace('</head>', () => `    ${artistScript()}\n  </head>`));

const baseHtml = withArtist(readFileSync(indexPath, 'utf8'));

/* ---------- le demarrage de la machine (2026-10-21, audit SEO F1 et runtime RS-6) ---------- */

/*
 * L'accueil restait noir et vide environ 4,5 s au telephone en 4G lente : rien ne peignait avant 560 Ko de
 * JavaScript, et le chunk de la machine (et three) n'etait demande qu'une fois l'entree executee. Deux choses dans le
 * HTML des pages de la machine (l'accueil, ses sections, les morceaux ; jamais 404.html, qui sert les admins et les
 * archives, ni /radar/ et /techrider/, des pages React de la v2) :
 * - les modulepreload du chunk de la machine et de ses imports (three compris), lus dans le manifeste de vite
 *   (vite.config.ts build.manifest) : ils partent avec l'entree, plus apres elle ;
 * - une coquille (#mm-boot), en style en ligne (piege .page > * du depot) : le logo, le titre de la page, une ligne et
 *   une barre qui avance, sur le fond de la machine (le creme si l'apparence retenue est Light). Peinte avec le HTML,
 *   avant tout script ; la machine l'efface en fondu a sa premiere image (src/v4/state/boot.ts), l'intro et la scene
 *   restent telles quelles. aria-hidden : le texte de la page reste celui de #seo-static (un seul h1). Sans
 *   JavaScript, elle est cachee (index.html, noscript).
 */
const MANIFEST_PATH = join(DIST, '.vite', 'manifest.json');
const MANIFEST = readJson('dist/.vite/manifest.json', null);
/** Les fichiers du chunk de la machine et de ses imports (sans l'entree, deja chargee), et leurs feuilles de style. */
function machineAssets() {
  if (!MANIFEST || typeof MANIFEST !== 'object') return { js: [], css: [] };
  const entryKey = Object.keys(MANIFEST).find((k) => MANIFEST[k]?.isEntry && /\.html$/.test(MANIFEST[k].src ?? k));
  const entry = entryKey ? MANIFEST[entryKey] : null;
  // Le chunk de src/v4/index.tsx : sous son nom, ou fondu par rollup dans un chunk "index" (une cle _index-xxx.js)
  // qu'importe dynamiquement l'entree et qui tire three
  const startKey = MANIFEST['src/v4/index.tsx']
    ? 'src/v4/index.tsx'
    : (entry?.dynamicImports ?? []).find((k) => MANIFEST[k]?.name === 'index' && (MANIFEST[k].imports ?? []).some((i) => /three\.module/.test(i)));
  if (!startKey) return { js: [], css: [] };
  const js = [];
  const css = [];
  const seen = new Set();
  const walk = (key) => {
    const c = MANIFEST[key];
    // L'entree et ses imports sont deja dans le HTML (vite les y pose)
    if (!c || seen.has(key) || key === entryKey) return;
    seen.add(key);
    if (c.file && c.file !== entry?.file && /\.js$/.test(c.file)) js.push(c.file);
    for (const f of c.css ?? []) if (!(entry?.css ?? []).includes(f)) css.push(f);
    for (const k of c.imports ?? []) walk(k);
  };
  walk(startKey);
  return { js: [...new Set(js)], css: [...new Set(css)] };
}
const MACHINE_ASSETS = machineAssets();
/*
 * Seulement les scripts : un preload de la feuille du chunk (18 Ko) etait telecharge une seconde fois par le
 * <link rel="stylesheet"> que pose vite (mesure en 4G lente), et elle arrive de toute facon bien avant le montage.
 */
const PRELOAD_TAGS = MACHINE_ASSETS.js.map((f) => `<link rel="modulepreload" crossorigin href="/${f}" />`).join('\n    ');

/** Le style de la coquille qui ne tient pas en ligne : la barre qui avance, le mouvement reduit, l'apparence Light. */
const BOOT_CSS = `<style id="mm-boot-css">@keyframes mmboot{0%{transform:translateX(-100%)}100%{transform:translateX(260%)}}#mm-boot[data-light]{background:#F1EDE5!important;color:#191919!important}#mm-boot[data-light] svg{color:#434343!important}#mm-boot[data-light] .mm-boot-sub{color:#6B655B!important}@media (prefers-reduced-motion:reduce){#mm-boot i{animation:none!important;width:100%!important;opacity:.5}}</style>`;
/** Le logo (public/logo/mauditemachine-logo-gold.svg), en ligne : aucune requete avant la premiere peinture. */
const BOOT_LOGO = (() => {
  const svg = readText('public/logo/mauditemachine-logo-gold.svg').trim();
  if (!/^<svg[\s>]/.test(svg)) return '';
  return svg
    .replace(/<svg\b([^>]*)>/, (_, attrs) => `<svg${attrs.replace(/\s(width|height)="[^"]*"/g, '')} width="150" height="33" role="presentation" focusable="false" style="display:block;color:#FFA600">`)
    .replace(/fill="#FFA600"/gi, 'fill="currentColor"');
})();
/** La coquille d'une page : son titre et sa ligne (texte echappe). */
function bootShell(title, sub) {
  return `<div id="mm-boot" aria-hidden="true" style="position:fixed;top:0;right:0;bottom:0;left:0;z-index:2147483000;display:flex;flex-direction:column;justify-content:center;align-items:flex-start;padding:0 max(24px,8vw);background:#0C0B09;color:#F1EDE5;font-family:system-ui,-apple-system,'Segoe UI',Roboto,sans-serif;transition:opacity .35s ease;overflow:hidden">${BOOT_LOGO}<p style="margin:28px 0 14px;font-weight:800;font-size:clamp(36px,8.5vw,84px);line-height:.98;letter-spacing:-.01em;text-transform:uppercase;max-width:15ch;overflow-wrap:anywhere">${esc(title)}</p><p class="mm-boot-sub" style="margin:0;font-size:clamp(15px,2.1vw,20px);line-height:1.45;color:#C9C2B6;max-width:36ch">${esc(sub)}</p><span style="display:block;width:min(320px,70vw);height:2px;margin-top:34px;background:rgba(127,120,110,.28);overflow:hidden;border-radius:2px"><i style="display:block;height:100%;width:38%;background:#FF6A13;animation:mmboot 1.4s ease-in-out infinite"></i></span></div>
    <script>try{if(localStorage.getItem('mm.v4.appearance')==='light')document.getElementById('mm-boot').setAttribute('data-light','1')}catch(e){}</script>`;
}
/** Une page de la machine : la coquille apres #root, le preload et son style dans la tete. */
function withBoot(html, title, sub) {
  let out = inject(html, '<div id="root"></div>', `<div id="root"></div>\n    ${bootShell(title, sub)}`);
  out = toHead(out, BOOT_CSS);
  return PRELOAD_TAGS ? toHead(out, PRELOAD_TAGS) : out;
}

/** Echappe les caracteres qui casseraient un attribut HTML. */
function escapeAttr(s) {
  return String(s)
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

/** Insere avant un repere (fonction de remplacement : un "$" du texte reste un "$"). */
const inject = (html, marker, text) => html.replace(marker, () => text);
const toHead = (html, snippet) => (snippet ? inject(html, '</head>', `    ${snippet}\n  </head>`) : html);

/**
 * Remplace le contenu d'une meta existante, ou l'ajoute avant </head>
 * si elle n'existe pas encore dans le HTML de base.
 */
function upsertMeta(html, attr, key, value) {
  const safe = escapeAttr(value);
  const re = new RegExp(
    `(<meta\\s+[^>]*${attr}=["']${key}["'][^>]*content=["'])[^"']*(["'][^>]*>)`,
    'i',
  );
  if (re.test(html)) return html.replace(re, (_, p1, p2) => `${p1}${safe}${p2}`);

  // Variante ou content= precede attr= dans la balise
  const reAlt = new RegExp(
    `(<meta\\s+[^>]*content=["'])[^"']*(["'][^>]*${attr}=["']${key}["'][^>]*>)`,
    'i',
  );
  if (reAlt.test(html)) return html.replace(reAlt, (_, p1, p2) => `${p1}${safe}${p2}`);

  return toHead(html, `<meta ${attr}="${key}" content="${safe}" />`);
}

function setCanonical(html, href) {
  const re = /(<link\s+[^>]*rel=["']canonical["'][^>]*href=["'])[^"']*(["'][^>]*>)/i;
  if (re.test(html)) return html.replace(re, (_, p1, p2) => `${p1}${escapeAttr(href)}${p2}`);
  return toHead(html, `<link rel="canonical" href="${escapeAttr(href)}" />`);
}

/** L'image d'apercu d'une page : Open Graph et Twitter, dimensions et texte alternatif compris. */
function setImage(html, img) {
  let out = html;
  out = upsertMeta(out, 'property', 'og:image', img.url);
  out = upsertMeta(out, 'property', 'og:image:width', String(img.width));
  out = upsertMeta(out, 'property', 'og:image:height', String(img.height));
  out = upsertMeta(out, 'property', 'og:image:type', img.type);
  out = upsertMeta(out, 'property', 'og:image:alt', img.alt);
  out = upsertMeta(out, 'name', 'twitter:image', img.url);
  out = upsertMeta(out, 'name', 'twitter:image:alt', img.alt);
  return out;
}

/**
 * Titre, description, canonical, Open Graph et Twitter d'une page.
 * og:site_name, og:locale (en_GB, fr_FR et es_ES en alternatives : ces pages
 * sont en anglais, 2026-10-21), twitter:card et twitter:site viennent
 * d'index.html, les memes sur chaque page.
 */
function pageHead(html, { title, description, url, ogType, image = OG_DEFAULT, extra = [] }) {
  let out = html.replace(/<title>[\s\S]*?<\/title>/i, () => `<title>${escapeAttr(title)}</title>`);
  out = upsertMeta(out, 'name', 'description', description);
  out = setCanonical(out, url);
  out = upsertMeta(out, 'property', 'og:type', ogType);
  out = upsertMeta(out, 'property', 'og:url', url);
  out = upsertMeta(out, 'property', 'og:title', title);
  out = upsertMeta(out, 'property', 'og:description', description);
  out = upsertMeta(out, 'name', 'twitter:title', title);
  out = upsertMeta(out, 'name', 'twitter:description', description);
  out = setImage(out, image);
  for (const [prop, content] of extra) out = toHead(out, `<meta property="${prop}" content="${escapeAttr(content)}" />`);
  return out;
}

/* ---------- donnees (les memes que la machine) ---------- */

const asArray = (v) => (Array.isArray(v) ? v : []);
const ISO_DAY = /^\d{4}-\d{2}-\d{2}$/;
const EVENTS = asArray(readJson('public/events.json', []));
// La discographie de Mika (37 morceaux), la meme que la machine (src/v3/data/beads.ts)
const DISCO = loadDisco();
const PAST = readJson('public/past-events.json', { events: [] }).events ?? [];
const MIXES = asArray(readJson('public/mixes.json', []));
/** Les 5 mixtapes de la machine (SoundCloud), la plus recente d'abord. */
const MIXTAPES = asArray(readJson('src/v2/data/mixtapes.json', { mixtapes: [] }).mixtapes).slice().sort((x, y) => y.number - x.number);
/** Le Radar : les sorties publiees, la plus recente d'abord (public/releases.json). */
const RELEASES = asArray(readJson('public/releases.json', []))
  .filter((r) => r && r.publishedRadar !== false && r.artist && r.title)
  .sort((x, y) => String(y.releaseDate).localeCompare(String(x.releaseDate)));
const FOLLOWING = readJson('public/following.json', {});
const STORE = asArray(readJson('public/store.json', []));
const GOODIES = loadGoodies();
const COVERS = GOODIES.filter((g) => g.category === 'cover');
/** Les plugins VST3 gratuits (public/data/vst.json, docs/vst-download.md) : leurs pages /mm-rytm/ et /mm-arp/. */
const VST = readJson('public/data/vst.json', {});
const VST_LIVE = Boolean(VST.emailjsTemplateId) && asArray(VST.plugins).length > 0;
/** La page des plugins /vst3/ (2026-12-01, src/data/vstPages.json, les memes textes que PluginPage.tsx ; avant
 * /mm-rytm/ et /mm-arp/, redirigees). */
const VST_PAGES = asArray(readJson('src/data/vstPages.json', {}).plugins);
const vstOf = (id) => asArray(VST.plugins).find((v) => v.id === id) ?? {};
const SOCIALS = loadSocials();
/** Les profils officiels (src/v4/data/socials.ts), sinon les liens du press kit. */
const PROFILES = SOCIALS.length ? SOCIALS.map((s) => [s.label, s.href]) : C.links.filter(([n]) => n !== 'mauditemachine.com');
const TODAY = new Date().toISOString().slice(0, 10);
const UPCOMING = EVENTS.filter((e) => e && ISO_DAY.test(e.date) && e.date >= TODAY).sort((a, b) => a.date.localeCompare(b.date));

/** Les textes de la machine (src/v4/data.ts), lus tels quels ; absents : la page s'en passe. */
const V4_DATA = readText('src/v4/data.ts');
const tsString = (src, re) => src.match(re)?.[1] ?? null;
const MERCH_TEXT = tsString(V4_DATA, /export const MERCH_TEXT = '([^'\\]*)'/);
const MERCH_NOTE = tsString(V4_DATA, /export const MERCH_NOTE = '([^'\\]*)'/);

/*
 * 2026-10-10 (brief de Mika, A1 a A3) : le positionnement et la base des
 * pages statiques viennent de seo-shared.mjs, pas du press kit
 * (docs/presskit-2027/content.mjs, qui a son propre calendrier) ; les faits
 * du press kit gardent leurs valeurs, sauf un genre ou une base de l'ancien
 * positionnement.
 */
const LEAD = `${POSITIONING.en} · DJ and hybrid live · International`;
const FACTS = { Genre: POSITIONING_SHORT, Base: 'International' };
const STALE_FACT = /psy ?-?prog|Canada · France · Spain/i;
const factOf = (k, v) => (STALE_FACT.test(v) ? FACTS[k] ?? v : v);
/** Les en-tetes de format de la fiche technique (brief A3). */
const RIDER_FORMATS = {
  'DJ set': 'Indie dance and dark disco. 90 minutes to 4 hours.',
  'Hybrid live': 'Indie dance and dark disco. 60 to 75 minutes.',
};

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const a = (text, href) => `<a href="${escapeAttr(href)}">${esc(text)}</a>`;
const ul = (items) => `<ul>${items.map((i) => `<li>${i}</li>`).join('')}</ul>`;
const h1 = (t) => `<h1>${esc(t)}</h1>`;
const h2 = (t) => `<h2>${esc(t)}</h2>`;
const p = (t) => `<p>${esc(t)}</p>`;
const fmtDate = (iso) =>
  ISO_DAY.test(String(iso)) ? new Date(`${iso}T12:00:00Z`).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' }) : String(iso ?? '');
/** "a, b and c" */
const andList = (xs) => (xs.length < 2 ? xs.join('') : `${xs.slice(0, -1).join(', ')} and ${xs[xs.length - 1]}`);

const NAV_LINKS = [
  ['Home', '/'],
  // 2026-10-11 : les pages de MM-STUDIO (la machine de l'accueil)
  ['MM-STUDIO', '/mm-studio/'],
  // 2026-10-21 : les motifs par style (scripts/mm-studio-patterns.mjs)
  ['Drum patterns', '/mm-studio/drum-patterns/'],
  ['Tracks', '/tracks/'],
  ['Mixtapes', '/mixtapes/'],
  ['Shows', '/shows/'],
  ['Press kit', '/presskit/'],
  ['Press assets', '/press/'],
  ['Tech rider', '/techrider/'],
  ['Contact and booking', '/contact/'],
  ['Goodies', '/goodies/'],
  ['Merch', '/merch/'],
  ['Sonaa Studio', '/studio/'],
  ['Radar', '/radar/'],
  ['Français', '/fr/'],
  ['Español', '/es/'],
];
const NAV = `<nav aria-label="Site">${ul(NAV_LINKS.map(([t, path]) => a(t, `${SITE}${path}`)))}</nav>`;

/** Les pages de MM-STUDIO (2026-10-11), en anglais : le hub et ses trois machines. */
const STUDIO_LINKS = {
  en: [
    ['MM-STUDIO: drum machine and synth in your browser', '/mm-studio/'],
    ['MM-RYTM drum machine', '/mm-studio/drum-machine/'],
    ['MM-ARP synth and arpeggiator', '/mm-studio/synth/'],
    // 2026-10-21 (audit SEO IMP5) : les motifs par style
    ['Drum patterns for 10 electronic styles, with MIDI files', '/mm-studio/drum-patterns/'],
  ],
};

const upcomingList = () =>
  UPCOMING.length
    ? ul(UPCOMING.map((e) => `${esc(fmtDate(e.date))} · ${e.url ? a(e.title, e.url) : esc(e.title)} · ${esc(e.location)}`))
    : '<p>New dates are announced here first.</p>';

const pastList = () =>
  PAST.map((y) => `<h3>${esc(y.year)}</h3>${ul((y.shows ?? []).map((s) => `${esc(s.name)}${s.venue ? ` · ${esc(s.venue)}` : ''}${s.city ? `, ${esc(s.city)}` : ''}`))}`).join('');

const platforms = () => ul(C.platforms.map(([n, url]) => a(n, url)));
const profiles = () => ul(PROFILES.map(([n, url]) => a(n, url)));
const contacts = () =>
  ul(C.contacts.map(([role, who, ways]) => `${esc(role)}: ${esc(who)} · ${ways.map(([t, href]) => a(t, href)).join(' · ')}`));

/* ---------- pages des morceaux (2026-10-03, referencement) ---------- */

const trackUrl = (t) => `${SITE}/tracks/${t.id}/`;
const isLimbos = (t) => t.project === 'Limbos LP';
const isRemix = (t) => t.category === 'remixes';
/** Un EP : sortie "Single / EP" dont le titre dit EP et dont la page Bandcamp est un album. */
const isEp = (t) => !isRemix(t) && /\bep$/i.test(String(t.title).trim()) && /\/album\//.test(String(t.link));
/** Les morceaux de l'album Limbos, dans l'ordre du disque. */
const LIMBOS_TRACKS = DISCO.filter(isLimbos).sort((x, y) => (x.trackNo ?? 0) - (y.trackNo ?? 0));

/**
 * Les sorties VRSTL Records connues (le catalogue du press kit), pour ne
 * rien inventer : meme titre (ou titre contenu : "Sync Button") ET meme
 * mois de sortie que la discographie.
 */
const MONTHS = { Jan: '01', Feb: '02', Mar: '03', Apr: '04', May: '05', Jun: '06', Jul: '07', Aug: '08', Sep: '09', Oct: '10', Nov: '11', Dec: '12' };
const CATALOGUE = C.catalogue.map(([t, format, d]) => {
  const [mon, year] = String(d).split(' ');
  return { key: norm(t), format, ym: `${year}-${MONTHS[mon] ?? '00'}` };
});
const vrstlEntry = (t) => {
  if (t.dateApprox || !t.releaseDate) return null;
  const n = norm(t.title);
  const ym = String(t.releaseDate).slice(0, 7);
  return CATALOGUE.find((c) => (n === c.key || (c.key.length >= 6 && n.includes(c.key))) && c.ym === ym) ?? null;
};
const onVrstl = (t) => isLimbos(t) || (!isRemix(t) && vrstlEntry(t) !== null);

/** Les edits officieux du press kit (telechargement libre) : les autres remixes restent des remixes. */
const EDIT_KEYS = ['dangerous drive', 'confused oi', 'robots', 'eye in the sky'];
const isEdit = (t) => isRemix(t) && EDIT_KEYS.some((k) => String(t.title).toLowerCase().includes(k));
const trackKind = (t) => (isEdit(t) ? 'Unofficial edit' : isRemix(t) ? 'Remix' : isLimbos(t) ? 'Album track, Limbos' : isEp(t) ? 'EP' : 'Single');
const fmtMonth = (iso, locale = 'en-GB') =>
  new Date(`${iso}T12:00:00Z`).toLocaleDateString(locale, { month: 'long', year: 'numeric', timeZone: 'UTC' });
const exactDate = (t) => (t.releaseDate && !t.dateApprox && ISO_DAY.test(t.releaseDate) ? t.releaseDate : null);
const released = (t) => (exactDate(t) ? fmtMonth(t.releaseDate) : String(t.year));
const releasedFull = (t) => (exactDate(t) ? fmtDate(t.releaseDate) : String(t.year));

/**
 * Titre : le morceau, l'artiste, puis l'album ou le label quand ils tiennent sous 60 signes. 2026-10-21 (audit SEO
 * F19 : /tracks/alan-parsons-remix/ faisait 65 signes) : un titre de morceau trop long est coupe au dernier mot qui
 * tient, avec des points de suspension, l'artiste reste.
 */
const TITLE_MAX = 60;
/** Un texte coupe au dernier mot qui tient dans room signes, points de suspension compris. */
const cutWords = (text, room) => {
  if (text.length <= room) return text;
  const cut = text.slice(0, room);
  const sp = cut.lastIndexOf(' ');
  return `${(sp > room / 2 ? cut.slice(0, sp) : cut.slice(0, room - 1)).replace(/[\s,(\-]+$/, '')}…`;
};
function trackTitle(t) {
  const tail = ' | Maudite Machine';
  // Un titre qui nomme deja l'artiste et ne tient pas : sa parenthese "(Maudite Machine Remix)" cede la place au suffixe
  const long = String(t.title).length > TITLE_MAX;
  const own = /maudite machine/i.test(t.title) && !long;
  const bare = long ? String(t.title).replace(/\s*\([^)]*maudite machine[^)]*\)\s*/i, ' ').trim() : String(t.title);
  const name = cutWords(bare, own ? TITLE_MAX : TITLE_MAX - tail.length);
  const base = own ? name : `${name}${tail}`;
  const extra = isLimbos(t) && norm(t.title) !== 'limbos' ? ' · Limbos LP' : onVrstl(t) ? ' · VRSTL Records' : '';
  return `${base}${extra}`.length <= TITLE_MAX ? `${base}${extra}` : base;
}

const listenOn = (t) => {
  const where = [/bandcamp\.com/.test(String(t.link)) ? 'Bandcamp' : null, t.soundcloudUrl ? 'SoundCloud' : null].filter(Boolean);
  return where.length ? ` Listen on ${andList(where)}.` : '';
};

/** Sous 160 signes (ce que Google affiche) : on retire les dernieres phrases, jamais la premiere. */
function fit(desc, max = 160) {
  const parts = String(desc).split(/(?<=\.)\s+/);
  while (parts.length > 1 && parts.join(' ').length > max) parts.pop();
  return parts.join(' ');
}

// 2026-10-10 : le nouveau positionnement (brief A1), indie dance et dark disco
function trackDescription(t) {
  if (isEdit(t)) return fit(`${t.title}: an unofficial edit by Maudite Machine (${t.year}), free download on SoundCloud. Indie dance and dark disco DJ and producer.`);
  if (isRemix(t)) return fit(`${t.title}: a remix by Maudite Machine (${t.year}).${listenOn(t)} Indie dance and dark disco DJ and producer.`);
  if (isLimbos(t)) return fit(`${t.title}, track ${t.trackNo} of Limbos, the album by Maudite Machine on VRSTL Records (October 2025). Indie dance and dark disco.${listenOn(t)}`);
  const kind = isEp(t) ? 'an EP' : 'a single';
  if (onVrstl(t)) return fit(`${t.title}, ${kind} by Maudite Machine on VRSTL Records, ${released(t)}. Indie dance and dark disco.${listenOn(t)}`);
  return fit(`${t.title}, ${kind} by Maudite Machine, ${released(t)}. Indie dance and dark disco from the founder of VRSTL Records.${listenOn(t)}`);
}

/** Les morceaux voisins : meme projet d'abord, puis les plus proches dans le temps. */
function related(t, n = 6, skipProject = false) {
  const others = DISCO.filter((o) => o.id !== t.id);
  const same = skipProject ? [] : others.filter((o) => o.project === t.project);
  const rest = others.filter((o) => o.project !== t.project).sort((x, y) => Math.abs(x.year - t.year) - Math.abs(y.year - t.year));
  return [...same, ...rest].slice(0, n);
}

const byTitle = new Map(DISCO.map((t) => [norm(t.title), t]));
/** Les morceaux mis en avant par le press kit, lies a leur page puis a SoundCloud. */
const tracksList = () =>
  ul(
    C.tracks.map(([t, meta, url]) => {
      const d = byTitle.get(norm(t));
      return `${d ? a(t, trackUrl(d)) : esc(t)} · ${esc(meta)} · ${a('SoundCloud', url)}`;
    }),
  );
/**
 * Les dernieres sorties (hors remixes), liees a leur page ; l'album Limbos
 * compte pour une sortie (sa page : le morceau titre, avec la tracklist).
 */
function latestReleases(n = 6) {
  const out = [];
  for (const t of DISCO) {
    if (out.length >= n) break;
    if (isRemix(t)) continue;
    if (isLimbos(t)) {
      if (out.some((r) => r.album)) continue;
      const title = LIMBOS_TRACKS.find((x) => norm(x.title) === 'limbos') ?? t;
      out.push({ album: true, title: 'Limbos', url: trackUrl(title), kind: `Album, ${LIMBOS_TRACKS.length} tracks`, t });
    } else out.push({ album: false, title: t.title, url: trackUrl(t), kind: trackKind(t), t });
  }
  return out;
}
const latestList = (n = 6) => ul(latestReleases(n).map((r) => `${a(r.title, r.url)} · ${esc(r.kind)} · ${esc(released(r.t))}`));

function trackContent(t) {
  const album = isLimbos(t) ? LIMBOS_TRACKS : null;
  const facts = ul([
    `Artist: ${a('Maudite Machine', `${SITE}/`)}`,
    `Type: ${esc(trackKind(t))}`,
    `Released: ${esc(releasedFull(t))}`,
    ...(album ? [`Album: ${a('Limbos', KIT_URL.limbosAlbum)}, track ${esc(t.trackNo)} of ${album.length}`] : []),
    ...(onVrstl(t) ? [`Label: ${a('VRSTL Records', 'https://vrstlrecords.com/')}`] : []),
  ]);
  const listen = ul([...(t.link ? [a(/bandcamp/.test(t.link) ? 'Bandcamp' : 'Listen', t.link)] : []), ...(t.soundcloudUrl ? [a('SoundCloud', t.soundcloudUrl)] : [])]);
  return [
    h1(t.title),
    p(trackDescription(t)),
    facts,
    `<h2>Listen</h2>${listen}`,
    album
      ? `${h2(C.limbos.text)}${p(`${C.limbos.meta}. ${C.limbos.about}`)}<h3>Tracklist</h3><ol>${album.map((o) => `<li>${o.id === t.id ? esc(o.title) : a(o.title, trackUrl(o))}</li>`).join('')}</ol>`
      : '',
    `<h2>More tracks</h2>${ul(related(t, 6, Boolean(album)).map((o) => a(o.title, trackUrl(o))))}`,
    `${h2('About Maudite Machine')}<p>${esc(BIO_SHORT.en)} ${a('Biography and press kit', `${SITE}/presskit/`)}</p>`,
    // 2026-10-21 (audit SEO IMP9) : le pont de l'artiste vers l'outil, la machine de cette page
    `${h2('Make a beat in MM-STUDIO')}<p>${esc('Maudite Machine also built MM-STUDIO, the free drum machine and synth of this site.')} ${a('Play a dark disco drum pattern', `${SITE}/mm-studio/drum-patterns/dark-disco/`)} · ${a('All the drum patterns', `${SITE}/mm-studio/drum-patterns/`)}</p>`,
    `<p>${a('All tracks and releases', `${SITE}/tracks/`)}</p>`,
  ].join('');
}

const ld = (obj) => `<script type="application/ld+json">${JSON.stringify(obj).replace(/</g, '\\u003c')}</script>`;
/** L'artiste cite par son @id (2026-10-10) : le seul MusicGroup complet de la page est le bloc ld-artist. */
const ARTIST_REF = { '@id': ARTIST_ID };
const LABEL_REF = { '@type': 'Organization', '@id': 'https://vrstlrecords.com/#organization', name: 'VRSTL Records', url: 'https://vrstlrecords.com/' };
const coverImage = (t) => {
  const c = coverOf(t, COVERS);
  return c ? `${SITE}${c.downloadSrc}` : null;
};

function breadcrumb(items) {
  return {
    '@context': 'https://schema.org',
    '@type': 'BreadcrumbList',
    itemListElement: items.map(([name, url], i) => ({ '@type': 'ListItem', position: i + 1, name, item: url })),
  };
}

/** L'album Limbos (meme @id que dans index.html) ; avec ses 9 morceaux sur /tracks/. */
function limbosAlbum(withTracks = false) {
  const first = LIMBOS_TRACKS[0];
  const date = first && exactDate(first) ? first.releaseDate : '2025-10';
  const image = first ? coverImage(first) : null;
  return {
    '@type': 'MusicAlbum',
    '@id': `${SITE}/tracks/#limbos-album`,
    name: 'Limbos',
    url: KIT_URL.limbosAlbum,
    byArtist: ARTIST_REF,
    datePublished: date,
    numTracks: LIMBOS_TRACKS.length || C.tracklist.length,
    albumReleaseType: 'https://schema.org/AlbumRelease',
    albumRelease: { '@type': 'MusicRelease', name: 'Limbos', datePublished: date, recordLabel: LABEL_REF },
    ...(image ? { image } : {}),
    ...(withTracks
      ? {
          track: {
            '@type': 'ItemList',
            numberOfItems: LIMBOS_TRACKS.length,
            itemListElement: LIMBOS_TRACKS.map((t) => ({
              '@type': 'ListItem',
              position: t.trackNo,
              item: { '@type': 'MusicRecording', '@id': `${trackUrl(t)}#recording`, name: t.title, url: trackUrl(t), byArtist: ARTIST_REF },
            })),
          },
        }
      : {}),
  };
}

function trackJsonLd(t) {
  const url = trackUrl(t);
  const image = coverImage(t);
  // Les morceaux de Limbos renvoient a la page Bandcamp de l'album : elle va dans inAlbum, pas dans sameAs
  const same = [isLimbos(t) ? null : t.link, t.soundcloudUrl].filter(Boolean);
  const common = {
    name: t.title,
    url,
    byArtist: ARTIST_REF,
    ...(exactDate(t) ? { datePublished: t.releaseDate } : {}),
    ...(image ? { image } : {}),
    ...(onVrstl(t) ? { publisher: LABEL_REF } : {}),
    ...(same.length ? { sameAs: same } : {}),
  };
  const node = isEp(t)
    ? { '@context': 'https://schema.org', '@type': 'MusicAlbum', '@id': `${url}#album`, albumReleaseType: 'https://schema.org/EPRelease', ...common }
    : {
        '@context': 'https://schema.org',
        '@type': 'MusicRecording',
        '@id': `${url}#recording`,
        ...common,
        ...(isLimbos(t) ? { inAlbum: limbosAlbum(), position: t.trackNo } : {}),
      };
  return ld([node, breadcrumb([['Maudite Machine', `${SITE}/`], ['Tracks', `${SITE}/tracks/`], [t.title, url]])]);
}

/** /tracks/ : la liste des pages de morceaux, et l'album Limbos avec ses morceaux. */
function tracksJsonLd() {
  return ld([
    {
      '@context': 'https://schema.org',
      '@type': 'ItemList',
      name: 'Maudite Machine tracks and releases',
      numberOfItems: DISCO.length,
      itemListElement: DISCO.map((t, i) => ({ '@type': 'ListItem', position: i + 1, url: trackUrl(t), name: t.title })),
    },
    ...(LIMBOS_TRACKS.length ? [{ '@context': 'https://schema.org', ...limbosAlbum(true) }] : []),
  ]);
}

/* ---------- apercus des morceaux : la pochette (2026-10-04) ---------- */

// sharp convertit la pochette (WebP des goodies) en JPEG : certains apercus
// (LinkedIn notamment) lisent mal le WebP. Sans sharp, ou en cas d'echec :
// l'image du site, le build continue.
let sharp = null;
try {
  sharp = (await import('sharp')).default;
} catch {
  sharp = null;
}
const OG_DIR = join(DIST, 'images', 'og');
const ogCache = new Map();

/** L'apercu d'un morceau : sa pochette en JPEG (1200 px au plus), sinon l'image du site. */
async function trackImage(t) {
  const cover = coverOf(t, COVERS);
  if (!cover || !sharp) return OG_DEFAULT;
  if (!ogCache.has(cover.downloadSrc)) {
    let img = null;
    try {
      const name = basename(cover.downloadSrc).replace(/\.[a-z0-9]+$/i, '.jpg');
      mkdirSync(OG_DIR, { recursive: true });
      const info = await sharp(join(ROOT, 'public', cover.downloadSrc))
        .resize(1200, 1200, { fit: 'cover', withoutEnlargement: true })
        .jpeg({ quality: 82, progressive: true, mozjpeg: true })
        .toFile(join(OG_DIR, name));
      img = { url: `${SITE}/images/og/${name}`, width: info.width, height: info.height, type: 'image/jpeg' };
    } catch {
      img = null;
    }
    ogCache.set(cover.downloadSrc, img);
  }
  const img = ogCache.get(cover.downloadSrc);
  if (!img) return OG_DEFAULT;
  const alt = isLimbos(t) ? 'Cover of Limbos, the album by Maudite Machine' : `Cover of ${t.title} by Maudite Machine`;
  return { ...img, alt };
}

/* ---------- mixtapes, contact, radar, merch : leurs donnees structurees ---------- */

/** "1:29:33" -> "PT1H29M33S" (duree schema.org). */
function isoDuration(s) {
  const parts = String(s ?? '').split(':').map(Number);
  if (!parts.length || parts.length > 3 || parts.some((n) => !Number.isFinite(n))) return null;
  const [h, m, sec] = parts.length === 3 ? parts : [0, ...(parts.length === 2 ? parts : [0, parts[0]])];
  return `PT${h ? `${h}H` : ''}${m ? `${m}M` : ''}${sec ? `${sec}S` : ''}`;
}

function mixtapesJsonLd() {
  if (!MIXTAPES.length) return '';
  return ld({
    '@context': 'https://schema.org',
    '@type': 'ItemList',
    name: 'Maudite Machine mixtapes',
    numberOfItems: MIXTAPES.length,
    itemListElement: MIXTAPES.map((m, i) => ({
      '@type': 'ListItem',
      position: i + 1,
      item: {
        '@type': 'MusicRecording',
        name: m.title,
        url: m.soundcloudUrl,
        byArtist: ARTIST_REF,
        ...(isoDuration(m.duration) ? { duration: isoDuration(m.duration) } : {}),
        ...(inPublic(m.artwork) ? { image: `${SITE}${m.artwork}` } : {}),
      },
    })),
  });
}

const contactJsonLd = (url, title, description) =>
  ld({
    '@context': 'https://schema.org',
    '@type': 'ContactPage',
    '@id': `${url}#page`,
    url,
    name: title,
    description,
    about: { '@id': `${SITE}/#artist` },
    mainEntity: { '@id': `${SITE}/#artist` },
  });

function radarJsonLd(url, title, description) {
  if (!RELEASES.length) return '';
  const picks = RELEASES.slice(0, 30);
  return ld({
    '@context': 'https://schema.org',
    '@type': 'CollectionPage',
    '@id': `${url}#page`,
    url,
    name: title,
    description,
    author: { '@id': `${SITE}/#artist` },
    mainEntity: {
      '@type': 'ItemList',
      numberOfItems: picks.length,
      itemListElement: picks.map((r, i) => ({ '@type': 'ListItem', position: i + 1, name: `${r.artist}, ${r.title}`, ...(r.link ? { url: r.link } : {}) })),
    },
  });
}

/** Les produits du MERCH, regroupes comme la machine (src/v4/data.ts groupMerch) : vues actives par categorie. */
function merchProducts() {
  const byCat = new Map();
  for (const v of STORE) {
    if (!v || v.active === false || typeof v.caption !== 'string' || typeof v.category !== 'string' || typeof v.price !== 'string') continue;
    if (!byCat.has(v.category)) byCat.set(v.category, []);
    byCat.get(v.category).push(v);
  }
  const lastWord = (alt) => {
    const w = String(alt ?? '').trim().split(/\s+/);
    const l = w[w.length - 1] || '';
    return l.charAt(0).toUpperCase() + l.slice(1);
  };
  return [...byCat.values()].map((list) => {
    const first = list[0];
    const colours = !first.sizes;
    const options = colours
      ? list.map((v) => ({ name: lastWord(v.alt), inStock: !v.soldOut }))
      : ['S', 'M', 'L', 'XL'].filter((k) => k in first.sizes).map((k) => ({ name: k, inStock: !first.soldOut && first.sizes[k] === true }));
    return { name: first.caption, price: first.price, kind: colours ? 'Colours' : 'Sizes', options };
  });
}
const MERCH = merchProducts();

/* ---------- titre, description et noms des pages ---------- */

/*
 * 2026-10-10 (brief de Mika, B2 et B3) : le meme titre et la meme
 * description sur toutes les pages hors morceaux (src/data/seo-meta.json).
 * 2026-10-21 (audit SEO F2, Mika : "je veux vraiment que tu travailles sur un
 * referencement plus que complet !") : chaque page a son titre et sa
 * description (src/data/seo-meta.json, que la machine lit aussi pour le titre
 * de l'onglet, state/sectionRoute.ts) ; /shows/ dit sa prochaine date (les
 * dates passees sortent au rebuild du matin).
 */
const describe = (route, meta) => {
  if (route === '/shows/' && UPCOMING.length) {
    const e = UPCOMING[0];
    const city = place(e.location).address?.addressLocality;
    return fit(`Next Maudite Machine show: ${fmtDate(e.date)}, ${e.title}${city ? `, ${city}` : ''}. Indie dance and dark disco DJ sets and hybrid live, past shows and booking.`);
  }
  return meta.description;
};
const titleOf = (_route, meta) => meta.title;

/** Le nom de chaque page dans son fil d'Ariane (le titre ne le porte plus). */
const PAGE_NAMES = {
  '/techrider/': 'Tech rider',
  '/presskit/': 'Press kit',
  '/tracks/': 'Tracks',
  '/mixtapes/': 'Mixtapes',
  '/shows/': 'Shows',
  '/contact/': 'Contact and booking',
  '/goodies/': 'Goodies',
  '/merch/': 'Merch',
  '/studio/': 'Sonaa Studio',
  '/radar/': 'Radar',
  '/vst3/': 'MM-RYTM and MM-ARP plugins',
  '/mm-rytm/play/': 'Play MM-RYTM',
  '/mm-arp/play/': 'Play MM-ARP',
};

/** Le contenu lisible de chaque adresse : ce que la machine montre, en HTML simple. */
function contentFor(route) {
  switch (route) {
    case '/':
      return [
        h1('Maudite Machine'),
        p(LEAD),
        ...BIO_LONG.en.map(p),
        // 2026-10-11 : la machine de cette page, ses pages et ses machines
        h2('MM-STUDIO'),
        p(
          'This home page is MM-STUDIO by Maudite Machine, a 3D studio you play in the browser for free: the MM-RYTM drum machine and the MM-ARP synth, in time. Mika designed and built every machine, and MIDI controllers and the Roto-Control work with all of them. SHARE, in the header, turns your beat into a link that opens it for anyone.',
        ),
        ul(STUDIO_LINKS.en.map(([t, path]) => a(t, `${SITE}${path}`))),
        // 2026-12-26 : le logiciel de Mika et sa page
        h2(SONAA_STUDIO.name),
        p(`${SONAA_STUDIO.about[0]} ${SONAA_STUDIO.state} on ${SONAA_STUDIO.date}.`),
        `<p>${a('All about Sonaa Studio', `${SITE}/studio/`)}</p>`,
        h2('Upcoming shows'),
        upcomingList(),
        `<p>${a('All shows and tour dates', `${SITE}/shows/`)}</p>`,
        h2('Latest releases'),
        latestList(),
        h2('Listen'),
        tracksList(),
        `<p>${esc(C.mix.meta)}: ${a(C.mix.text, C.mix.url)}</p>`,
        platforms(),
        h2('Booking'),
        contacts(),
        h2('Profiles'),
        profiles(),
      ].join('');
    case '/shows/':
      return [
        h1('Maudite Machine shows and tour dates'),
        h2('Upcoming shows'),
        upcomingList(),
        h2(C.festivalsTitle),
        ul(C.festivals.map(([n, y]) => `${esc(n)} · ${esc(y)}`)),
        h2(C.venuesTitle),
        ul(C.venues.map(([n, y]) => `${esc(n)} · ${esc(y)}`)),
        p(C.rooms),
        h2(C.sharedTitle),
        p(`${C.shared.join(', ')}.`),
        h2('Past shows'),
        pastList(),
        `<p>${a('Booking', `${SITE}/contact/`)}</p>`,
      ].join('');
    case '/tracks/':
      return [
        h1('Maudite Machine tracks and releases'),
        p(LEAD),
        h2('Tracks'),
        tracksList(),
        h2(C.limbos.text),
        p(`${C.limbos.meta}. ${C.limbos.about}`),
        `<ol>${LIMBOS_TRACKS.map((t) => `<li>${a(t.title, trackUrl(t))}</li>`).join('')}</ol>`,
        h2(C.catalogueTitle),
        ul(C.catalogue.map(([t, f, d]) => `${esc(t)} · ${esc(f)} · ${esc(d)}`)),
        p(C.also),
        h2(C.editsTitle),
        p(`${C.edits.join(' · ')}. ${C.editsNote}`),
        h2('All tracks'),
        ul(DISCO.map((t) => `${a(t.title, trackUrl(t))} · ${esc(trackKind(t))} · ${esc(t.year)}`)),
        h2('Stream'),
        platforms(),
      ].join('');
    case '/mixtapes/':
      return [
        h1('Maudite Machine mixtapes and DJ sets'),
        `<p>${esc(C.mix.meta)}: ${a(C.mix.text, C.mix.url)}</p>`,
        h2('Mixtapes'),
        ul(MIXTAPES.map((m) => `${a(m.title, m.soundcloudUrl)} · Mixtape ${esc(m.number)} · ${esc(m.year)} · ${esc(m.duration)}`)),
        h2('Archive on Mixcloud'),
        ul(MIXES.slice(0, 40).map((m) => a(m.title, m.mixcloud_url))),
      ].join('');
    case '/contact/': {
      const formats = C.set.find(([t]) => /format/i.test(t))?.[1] ?? [];
      return [h1('Contact and booking'), p(BIO_SHORT.en), h2(C.contactTitle), contacts(), formats.length ? h2('Formats') + ul(formats.map(esc)) : '', h2('Profiles'), profiles()].join('');
    }
    case '/presskit/':
      return [
        h1('Maudite Machine press kit 2027'),
        p(LEAD),
        ...BIO_LONG.en.map(p),
        h2('Facts'),
        ul(C.facts.map(([k, v]) => `${esc(k)}: ${esc(factOf(k, v))}`)),
        h2(C.sharedTitle),
        p(`${C.shared.join(', ')}.`),
        `<p>${a('Download the press kit (PDF)', `${SITE}/Presskit_Maudite_Machine_2027_generic.pdf`)}</p>`,
        h2(C.contactTitle),
        contacts(),
      ].join('');
    case '/techrider/':
      return [
        h1('Maudite Machine tech rider'),
        p(C.techIntro),
        ...C.tech.map(([t, items]) => h2(t) + (RIDER_FORMATS[t] ? p(RIDER_FORMATS[t]) : '') + ul(items.filter((x) => x !== RIDER_FORMATS[t]).map(esc))),
      ].join('');
    case '/vst3/': {
      return [
        h1('MM-RYTM and MM-ARP, free VST3 plugins by Maudite Machine'),
        `<p>${a('Download the VST3 plugins (Mac and Windows, free)', `${SITE}/download/`)}</p>`,
        ...VST_PAGES.map((pg) => {
          const v = vstOf(pg.plugin);
          const os = asArray(v.platforms).length ? asArray(v.platforms) : ['macOS'];
          return [h2(`${pg.name}, free ${String(v.kind ?? 'plugin').toLowerCase()} VST3 plugin`), p(`Free VST3 plugin for ${os.join(' and ')}.`), p(pg.lead ?? ''), ul(asArray(pg.features).map(esc))].join('');
        }),
        h2('Get them'),
        p('Free. An installer for each system: a .pkg for macOS 11 or later (Apple Silicon and Intel), a .exe for Windows 10 or 11 (64-bit). Any VST3 host: Ableton Live, Bitwig, Reaper, Cubase, FL Studio.'),
      ].join('');
    }
    case '/mm-rytm/play/':
      return [h1('MM-RYTM, the plugin in your browser'), p('The full MM-RYTM drum machine plugin, with the face and the sound of the VST3. Desktop only.'), `<p>${a('Get the VST3, free', `${SITE}/vst3/`)}</p>`].join('');
    case '/mm-arp/play/':
      return [h1('MM-ARP, the plugin in your browser'), p('The full MM-ARP synth and arpeggiator plugin, with the face and the sound of the VST3. Desktop only.'), `<p>${a('Get the VST3, free', `${SITE}/vst3/`)}</p>`].join('');
    case '/goodies/': {
      const groups = [
        ['wallpaper-desktop', 'Desktop wallpapers'],
        ['wallpaper-phone', 'Phone wallpapers'],
        ['cover', 'Release covers'],
      ];
      return [
        h1('Maudite Machine goodies: free wallpapers and release covers'),
        p('Free downloads, full resolution.'),
        ...groups.map(([cat, title]) => {
          const items = GOODIES.filter((g) => g.category === cat);
          return items.length ? h2(title) + ul(items.map((g) => a(g.title, `${SITE}${g.downloadSrc}`))) : '';
        }),
      ].join('');
    }
    case '/merch/':
      return [
        h1('Maudite Machine merch'),
        MERCH_TEXT ? p(MERCH_TEXT) : '',
        MERCH.length
          ? ul(
              MERCH.map((m) => {
                const inStock = m.options.filter((o) => o.inStock).map((o) => o.name);
                return `${esc(m.name)} · ${esc(m.price)} · ${esc(inStock.length ? `${m.kind}: ${inStock.join(', ')}` : 'Sold out')}`;
              }),
            )
          : '',
        MERCH_NOTE ? p(MERCH_NOTE) : '',
        `<p>${a('Order through the contact form', `${SITE}/contact/`)}</p>`,
      ].join('');
    case '/studio/': {
      const S = SONAA_STUDIO;
      return [
        h1(`${S.name}, ${S.by.toLowerCase().replace('maudite machine', 'Maudite Machine')}`),
        p(`${S.date}. ${S.state}.`),
        p(S.lead),
        ...S.about.map(p),
        `<p>${a('More on sonaa.ca', S.links[0].href)}</p>`,
        ...S.views.map((v) => h2(v.name) + p(v.text)),
        ...S.chapters.map((c) => h2(c.name) + p(c.text)),
        h2('The line-up'),
        ...S.families.map((f) => `<h3>${esc(f.name)}</h3>${ul(f.plugins.map((x) => `${esc(x.name)}: ${esc(x.text)}`))}`),
        h2('In the box'),
        ul(S.box.map(([k, v]) => `${esc(k)}: ${esc(v)}`)),
        h2('Get the newsletter'),
        `<p>${a('Leave your email address on this page', `${SITE}/studio/#newsletter`)}</p>`,
        ul(S.links.slice(1).map((l) => `${a(l.label, `${SITE}${l.href}`)}: ${esc(l.text)}`)),
        p(S.legal),
      ].join('');
    }
    case '/radar/': {
      const nA = asArray(FOLLOWING.artists).length;
      const nL = asArray(FOLLOWING.labels).length;
      const top = asArray(FOLLOWING.topLabels).filter((x) => typeof x === 'string');
      return [
        h1('Radar: new releases picked by Maudite Machine'),
        p('Curated releases and discoveries, with 30 second previews.'),
        h2('Latest picks'),
        ul(
          RELEASES.slice(0, 30).map((r) => {
            const name = `${r.artist}, ${r.title}`;
            const meta = [r.label, r.genre, r.format].filter(Boolean).join(' · ');
            return `${r.link ? a(name, r.link) : esc(name)}${meta ? ` · ${esc(meta)}` : ''}${r.releaseDate ? ` · ${esc(fmtDate(r.releaseDate))}` : ''}`;
          }),
        ),
        nA || nL ? p(`Following ${nA} artists and ${nL} labels.`) : '',
        top.length ? h2('Labels to watch') + ul(top.map(esc)) : '',
      ].join('');
    }
    default: {
      const meta = SEO_META[STATIC_LANG][route.replace(/\/$/, '')];
      return [h1(meta?.title ?? 'Maudite Machine'), p(meta?.description ?? LEAD)].join('');
    }
  }
}

/**
 * Pose le contenu, lisible sans JavaScript et visuellement cache (comme un
 * texte pour lecteur d'ecran) : le meme texte que la machine affiche.
 * - Pages React de la v2 : dans #root, React le remplace au montage.
 * - Pages de la machine (2026-10-04) : juste apres #root, il reste apres le
 *   montage. Google indexe la page rendue : sans lui, chaque adresse de la
 *   machine rendait le meme DOM. Ses liens sortent de la tabulation
 *   (tabindex -1, rien d'invisible ne prend le focus) mais restent suivis
 *   par les moteurs et lus par les lecteurs d'ecran. src/App.tsx le retire
 *   quand on navigue vers une autre page du routeur.
 */
const HIDDEN = 'position:absolute;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap;border:0';
function withContent(html, route, body = contentFor(route)) {
  const inner = `${body}${NAV}`;
  if (REACT_PAGES.has(route)) return inject(html, '<div id="root"></div>', `<div id="root"><main class="seo-static" style="${HIDDEN}">${inner}</main></div>`);
  const kept = inner.replace(/<a href=/g, '<a tabindex="-1" href=');
  return inject(html, '<div id="root"></div>', `<div id="root"></div>\n    <main id="seo-static" class="seo-static" style="${HIDDEN}">${kept}</main>`);
}

/** Codes pays des lieux ecrits en toutes lettres ("St Cristaud (France)"). */
const COUNTRY = { france: 'FR', spain: 'ES', espagne: 'ES', espana: 'ES', canada: 'CA', belgium: 'BE', belgique: 'BE', germany: 'DE', netherlands: 'NL', italy: 'IT', portugal: 'PT', usa: 'US' };
/**
 * 2026-10-11 : les provinces canadiennes (code ou nom) et Montreal valent
 * le Canada ; un lieu sans pays reconnaissable n'en recoit aucun (avant :
 * CA par defaut, "Sainte Catherine Hall" ou une date en France passaient
 * au Canada).
 */
const PROVINCES = { qc: 'QC', quebec: 'QC', on: 'ON', ontario: 'ON', bc: 'BC', ab: 'AB', mb: 'MB', ns: 'NS', nb: 'NB', 'new brunswick': 'NB' };
const MONTREAL = new Set(['mtl', 'montreal']);
/** Un segment de lieu compare sans accents, casse ni points ("Québec" -> "quebec"). */
const placeKey = (s) =>
  String(s ?? '')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/\./g, '')
    .replace(/\s+/g, ' ')
    .trim();

/** Ce que dit le dernier segment d'un lieu : pays, province (et le Canada), ou Montreal. */
function placeTail(tail) {
  const k = placeKey(tail);
  if (MONTREAL.has(k)) return { addressLocality: 'Montréal', addressRegion: 'QC', addressCountry: 'CA' };
  if (PROVINCES[k]) return { addressRegion: PROVINCES[k], addressCountry: 'CA' };
  if (COUNTRY[k]) return { addressCountry: COUNTRY[k] };
  return null;
}

/**
 * Lieu schema.org d'une date ("Theatre - Mtl", "Ville, QC", "Ville (Pays)").
 * Le dernier segment (apres le tiret, la derniere virgule, ou entre
 * parentheses) donne le pays ; inconnu : pas de addressCountry, le lieu
 * garde son nom en adresse texte (rien d'invente).
 */
function place(location) {
  const loc = String(location || '').trim();
  const dash = loc.match(/^(.*?)\s+-\s+([^-]+)$/);
  const paren = loc.match(/^(.*?)\s*\(([^)]+)\)$/);
  const comma = loc.split(',').map((x) => x.trim()).filter(Boolean);
  let name = loc;
  let locality = null;
  let tail = null;
  if (dash) {
    name = dash[1].trim();
    tail = dash[2];
  } else if (paren) {
    name = paren[1].trim();
    locality = name;
    tail = paren[2];
  } else if (comma.length >= 2) {
    // "Ville, QC", "Salle, Ville, QC" : la ville est le segment avant le dernier
    locality = comma[comma.length - 2];
    tail = comma[comma.length - 1];
  } else tail = loc;
  const known = placeTail(tail);
  if (!known) return { '@type': 'Place', name, address: loc };
  // "Bryson, QC" : la ville du segment d'avant ; "Lieu - Mtl" ou "Salle, Montreal" : Montreal (la salle reste le nom)
  const address = { '@type': 'PostalAddress', ...(locality && !known.addressLocality ? { addressLocality: locality } : {}), ...known };
  return { '@type': 'Place', name, address };
}

/**
 * Les champs optionnels d'une date (2026-10-11), lus s'ils sont la, jamais
 * inventes : venue, city, country (nom ou code a deux lettres), endDate,
 * startTime avec son fuseau ("22:00-04:00", "21:30+02:00", ou une date ISO
 * complete), ticketUrl (offers.url), organizer (texte ou { name, url }).
 * 2026-10-21 (audit SEO F13, les resultats Evenements de Google) : street
 * (streetAddress), postalCode, region (addressRegion), et pour la billetterie
 * price (nombre ou texte "15"), currency (EUR, CAD...), availability
 * (InStock, SoldOut, PreOrder, LimitedAvailability) : ecrits s'ils sont la,
 * jamais inventes (events.json n'en a pas encore : c'est a Mika de les
 * donner, avec l'heure et le fuseau).
 */
const HAS_TZ = /^\d{2}:\d{2}(:\d{2})?(Z|[+-]\d{2}:\d{2})$/;
const ISO_FULL = /^\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2})?(Z|[+-]\d{2}:\d{2}))?$/;
const httpUrl = (u) => typeof u === 'string' && /^https?:\/\/\S+$/i.test(u.trim());
const textOf = (v) => (typeof v === 'string' && v.trim() ? v.trim() : null);
/** La rue, le code postal et la region d'une date (2026-10-21), ajoutes a son adresse s'ils sont la. */
const streetOf = (e) => ({
  ...(textOf(e.street) ? { streetAddress: textOf(e.street) } : {}),
  ...(textOf(e.postalCode) ? { postalCode: textOf(e.postalCode) } : {}),
  ...(textOf(e.region) ? { addressRegion: textOf(e.region) } : {}),
});
function eventPlace(e) {
  const venue = typeof e.venue === 'string' && e.venue.trim() ? e.venue.trim() : null;
  const city = typeof e.city === 'string' && e.city.trim() ? e.city.trim() : null;
  const country = typeof e.country === 'string' && e.country.trim() ? e.country.trim() : null;
  if (!venue && !city) {
    const p0 = place(e.location);
    const more = streetOf(e);
    if (!Object.keys(more).length) return p0;
    const base = typeof p0.address === 'object' ? p0.address : {};
    return { ...p0, address: { ...base, '@type': 'PostalAddress', ...more } };
  }
  const code = country ? (/^[A-Za-z]{2}$/.test(country) ? country.toUpperCase() : placeTail(country)?.addressCountry ?? null) : null;
  const fromCity = city ? placeTail(city) : null;
  const address = {
    '@type': 'PostalAddress',
    ...(city ? { addressLocality: city } : {}),
    ...(fromCity?.addressRegion ? { addressRegion: fromCity.addressRegion } : {}),
    ...(code ?? fromCity?.addressCountry ? { addressCountry: code ?? fromCity.addressCountry } : {}),
    ...streetOf(e),
  };
  return { '@type': 'Place', name: venue ?? city, address };
}
/** La billetterie d'une date (2026-10-21) : son adresse, et son prix, sa devise et sa disponibilite s'ils sont la. */
const AVAILABILITY = new Set(['InStock', 'SoldOut', 'PreOrder', 'LimitedAvailability', 'OnlineOnly']);
function offersOf(e) {
  if (!httpUrl(e.ticketUrl)) return null;
  const price = typeof e.price === 'number' && Number.isFinite(e.price) ? e.price : typeof e.price === 'string' && /^\d+([.,]\d{1,2})?$/.test(e.price.trim()) ? Number(e.price.trim().replace(',', '.')) : null;
  const currency = typeof e.currency === 'string' && /^[A-Za-z]{3}$/.test(e.currency.trim()) ? e.currency.trim().toUpperCase() : null;
  const avail = typeof e.availability === 'string' && AVAILABILITY.has(e.availability.trim()) ? `https://schema.org/${e.availability.trim()}` : null;
  return {
    '@type': 'Offer',
    url: e.ticketUrl.trim(),
    ...(price !== null && currency ? { price, priceCurrency: currency } : {}),
    ...(avail ? { availability: avail } : {}),
  };
}
function organizerOf(o) {
  if (typeof o === 'string' && o.trim()) return { '@type': 'Organization', name: o.trim() };
  if (o && typeof o === 'object' && typeof o.name === 'string' && o.name.trim()) return { '@type': 'Organization', name: o.name.trim(), ...(httpUrl(o.url) ? { url: o.url.trim() } : {}) };
  return null;
}

/** L'artiste en performer : le MusicGroup cite par son @id, avec son nom et son adresse (2026-10-11). */
const PERFORMER = { '@type': 'MusicGroup', '@id': ARTIST_ID, name: 'Maudite Machine', url: `${SITE}/` };

/** Les dates a venir en MusicEvent (resultats enrichis Google Events). */
function eventsJsonLd() {
  if (!UPCOMING.length) return '';
  const items = UPCOMING.map((e) => {
    const start = typeof e.startTime === 'string' && HAS_TZ.test(e.startTime.trim()) ? `${e.date}T${e.startTime.trim()}` : typeof e.startTime === 'string' && ISO_FULL.test(e.startTime.trim()) && e.startTime.includes('T') ? e.startTime.trim() : e.date;
    const end = typeof e.endDate === 'string' && ISO_FULL.test(e.endDate.trim()) ? e.endDate.trim() : null;
    const organizer = organizerOf(e.organizer);
    return {
      '@context': 'https://schema.org',
      '@type': 'MusicEvent',
      name: `${e.title} · Maudite Machine`,
      startDate: start,
      ...(end ? { endDate: end } : {}),
      eventStatus: 'https://schema.org/EventScheduled',
      eventAttendanceMode: 'https://schema.org/OfflineEventAttendanceMode',
      location: eventPlace(e),
      performer: PERFORMER,
      ...(organizer ? { organizer } : {}),
      ...(offersOf(e) ? { offers: offersOf(e) } : {}),
      image: [inPublic(e.image) ? `${SITE}/${String(e.image).replace(/^\/+/, '')}` : OG_IMAGE],
      url: e.url || `${SITE}/shows/`,
      description: `Maudite Machine plays ${e.title} (${e.location}). Indie dance and dark disco DJ set.`,
    };
  });
  return ld(items);
}

const withEvents = (html) => toHead(html, eventsJsonLd());

/* ---------- versions francaise et espagnole (2026-10-03, referencement) ---------- */

/**
 * Les marches vises (France, Espagne, Quebec) cherchent dans leur langue :
 * l'accueil a une version FR et une version ES, de vraies pages lisibles
 * (pas la machine 3D, qui est en anglais), traduites du press kit sans rien
 * ajouter. Liees entre elles par hreflang ; x-default : l'accueil anglais.
 */
const LANG_PAGES = {
  en: `${SITE}/`,
  fr: `${SITE}/fr/`,
  es: `${SITE}/es/`,
};

function alternatesTags() {
  return [
    ...Object.entries(LANG_PAGES).map(([l, href]) => `<link rel="alternate" hreflang="${l}" href="${href}" />`),
    `<link rel="alternate" hreflang="x-default" href="${LANG_PAGES.en}" />`,
  ].join('\n    ');
}

/**
 * L'accueil anglais : ses versions FR et ES. Les locales Open Graph
 * (fr_FR, en_GB et es_ES, brief B4) sont celles d'index.html, sur chaque page.
 */
const withAlternates = (html) => toHead(html, alternatesTags());

/** twitter:site (2026-10-21, audit SEO F19) : le compte X de socials.ts, s'il y en a un. */
const TWITTER_SITE = twitterSite();
const twitterSiteTag = TWITTER_SITE ? `<meta name="twitter:site" content="${TWITTER_SITE}" />` : '';

// Le nom avant le lieu ("Techno Parade, Paris, France" : "Techno Parade") ; la virgule d'un nombre (1,200) n'est pas un separateur
const FESTIVAL_NAMES = C.festivals.map(([n, y]) => `${n.split(', ')[0]} · ${y}`);

const T = {
  fr: {
    htmlLang: 'fr',
    dateLocale: 'fr-FR',
    lead: `${POSITIONING.fr} · DJ et live hybride · International`,
    bio: BIO_LONG.fr,
    soundTitle: 'Le son',
    sound: [
      `${POSITIONING.fr} : basses qui roulent, synthés sombres, tension qui monte sur la longueur du set.`,
      'DJ set sur CDJ, de 90 minutes à 4 heures, plus long sur demande.',
      'Live hybride avec synthés et grooveboxes, 60 à 75 minutes, séquences jouées en direct, suivi d\'un DJ set quand le créneau le permet.',
    ],
    showsTitle: 'Prochaines dates',
    noShows: 'Les nouvelles dates sont annoncées ici en premier.',
    stageTitle: 'Festivals et scènes',
    listenTitle: 'Écouter',
    latest: 'Dernières sorties',
    mix: 'Mixtape 39, en live à Groove & Bass 2026 (1 h 29)',
    bookingTitle: 'Booking',
    roles: { 'Booking · international': 'Booking · international', 'Booking · Canada and USA': 'Booking · Canada et États-Unis', Label: 'Label' },
    links: [['Press kit 2027 (PDF)', `${SITE}/Presskit_Maudite_Machine_2027_generic.pdf`], ['Fiche technique', `${SITE}/techrider/`], ['Éléments presse', `${SITE}/press/`], ['MM-STUDIO', `${SITE}/fr/mm-studio/`], ['Sonaa Studio', `${SITE}/studio/`]],
    cta: 'Entrer dans la machine',
    title: SEO_META.fr['/'].title,
    description: SEO_META.fr['/'].description,
  },
  es: {
    htmlLang: 'es',
    dateLocale: 'es-ES',
    lead: `${POSITIONING.es} · DJ y live híbrido · Internacional`,
    bio: BIO_LONG.es,
    soundTitle: 'El sonido',
    sound: [
      `${POSITIONING.es}: bajos que ruedan, sintes oscuros y una tensión que crece a lo largo del set.`,
      'DJ set en CDJ, de 90 minutos a 4 horas, más largo a pedido.',
      'Live híbrido con sintetizadores y grooveboxes, 60 a 75 minutos, secuencias tocadas en directo, seguido de un DJ set cuando el horario lo permite.',
    ],
    showsTitle: 'Próximas fechas',
    noShows: 'Las nuevas fechas se anuncian aquí primero.',
    stageTitle: 'Festivales y escenarios',
    listenTitle: 'Escuchar',
    latest: 'Últimos lanzamientos',
    mix: 'Mixtape 39, en directo en Groove & Bass 2026 (1 h 29)',
    bookingTitle: 'Booking',
    roles: { 'Booking · international': 'Booking · internacional', 'Booking · Canada and USA': 'Booking · Canadá y Estados Unidos', Label: 'Sello' },
    links: [['Press kit 2027 (PDF)', `${SITE}/Presskit_Maudite_Machine_2027_generic.pdf`], ['Rider técnico', `${SITE}/techrider/`], ['Material de prensa', `${SITE}/press/`], ['MM-STUDIO', `${SITE}/es/mm-studio/`], ['Sonaa Studio', `${SITE}/studio/`]],
    cta: 'Entrar en la máquina',
    title: SEO_META.es['/'].title,
    description: SEO_META.es['/'].description,
  },
};

/**
 * Le CSS des pages simples (FR, ES et MM-STUDIO, 2026-10-11 : sorti de
 * langPage pour etre partage tel quel, la meme DA creme).
 * Orange du texte assombri (#B04508, contraste 5 sur creme), CTA a l'encre sur orange (6.1).
 */
const STATIC_CSS = `@font-face{font-family:'SF Pro Display';src:url('/fonts/SF-Pro-Display-Regular.woff2') format('woff2');font-weight:400;font-display:swap}
@font-face{font-family:'SF Pro Display';src:url('/fonts/SF-Pro-Display-Semibold.woff2') format('woff2');font-weight:600;font-display:swap}
@font-face{font-family:'SF Pro Display';src:url('/fonts/SF-Pro-Display-Black.woff2') format('woff2');font-weight:900;font-display:swap}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;background:#F6F1E7;color:#191919;font:400 17px/1.6 'SF Pro Display',system-ui,-apple-system,'Segoe UI',sans-serif}
.top{display:flex;justify-content:space-between;align-items:center;max-width:780px;margin:0 auto;padding:20px 20px 0}
.top img{display:block;height:24px;width:auto}
.langs{font-size:13px;font-weight:600;letter-spacing:.12em}.langs a{margin-left:12px}.langs [aria-current]{color:#B04508;text-decoration:none}
main{max-width:780px;margin:0 auto;padding:12px 20px 72px}
h1{font-weight:900;font-size:clamp(40px,9vw,72px);line-height:1;letter-spacing:.01em;text-transform:uppercase;margin:40px 0 14px}
.lead{color:#B04508;font-weight:600;font-size:13px;letter-spacing:.14em;text-transform:uppercase;margin:0 0 28px}
h2{font-size:13px;font-weight:600;letter-spacing:.16em;text-transform:uppercase;margin:44px 0 12px;padding-top:18px;border-top:1px solid #DDD5C6}
a{color:#191919;text-decoration-color:#FF6A13;text-underline-offset:3px}
ul{padding-left:20px;margin:0}li{margin:6px 0}
.cta{display:inline-block;margin-top:36px;background:#FF6A13;color:#191919;padding:15px 24px;border-radius:12px;font-weight:900;letter-spacing:.16em;text-transform:uppercase;text-decoration:none}
footer{max-width:780px;margin:0 auto;padding:0 20px 48px;font-size:13px;color:#6B655B}`;

/** Les icones du site (2026-10-11) : favicon.svg (le A creme sur #0c0b09) et favicon.ico 16 et 32 px, a la racine. */
const FAVICON_TAGS = `<link rel="icon" href="/favicon.ico" sizes="32x32" />
    <link rel="icon" href="/favicon.svg" type="image/svg+xml" />
    <link rel="apple-touch-icon" href="/icons/apple-touch-icon.png" />`;

/**
 * Google Analytics 4 (G-HP92HGMNJT, le meme ID que index.html) des pages
 * simples : /fr/, /es/ et, depuis le 2026-10-11, les douze pages de
 * MM-STUDIO (les visiteurs venus de la recherche y arrivent). Pas de pixel
 * Facebook sur ces pages, comme avant.
 */
const GTAG_TAGS = `<script async src="https://www.googletagmanager.com/gtag/js?id=G-HP92HGMNJT"></script>
    <script>window.dataLayer=window.dataLayer||[];function gtag(){dataLayer.push(arguments);}gtag('js',new Date());gtag('config','G-HP92HGMNJT');</script>`;

/** Une page complete en francais ou en espagnol, visible, legere (aucun JS de la machine). */
function langPage(lang) {
  const L = T[lang];
  const url = LANG_PAGES[lang];
  const date = (iso) => new Date(`${iso}T12:00:00Z`).toLocaleDateString(L.dateLocale, { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' });
  const shows = UPCOMING.length
    ? ul(UPCOMING.map((e) => `${esc(date(e.date))} · ${e.url ? a(e.title, e.url) : esc(e.title)} · ${esc(e.location)}`))
    : `<p>${esc(L.noShows)}</p>`;
  const latest = latestReleases(6);
  const contactsHtml = ul(C.contacts.map(([role, who, ways]) => `<strong>${esc(L.roles[role] ?? role)}</strong> : ${esc(who)} · ${ways.map(([t, href]) => a(t, href)).join(' · ')}`));
  const ldPage = {
    '@context': 'https://schema.org',
    '@type': 'ProfilePage',
    '@id': `${url}#page`,
    url,
    name: L.title,
    description: L.description,
    inLanguage: L.htmlLang,
    mainEntity: ARTIST_REF,
  };
  const langLinks = Object.entries(LANG_PAGES)
    .map(([l, href]) => `<a href="${href}" hreflang="${l}"${l === lang ? ' aria-current="page"' : ''}>${l.toUpperCase()}</a>`)
    .join('');
  return `<!DOCTYPE html>
<html lang="${L.htmlLang}">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <title>${escapeAttr(L.title)}</title>
    <meta name="description" content="${escapeAttr(L.description)}" />
    <meta name="robots" content="index, follow" />
    <link rel="canonical" href="${url}" />
    ${alternatesTags()}
    <meta property="og:type" content="website" />
    <meta property="og:site_name" content="Maudite Machine" />
    <meta property="og:title" content="${escapeAttr(L.title)}" />
    <meta property="og:description" content="${escapeAttr(L.description)}" />
    <meta property="og:url" content="${url}" />
    <meta property="og:image" content="${OG_IMAGE}" />
    <meta property="og:image:width" content="${OG_DEFAULT.width}" />
    <meta property="og:image:height" content="${OG_DEFAULT.height}" />
    <meta property="og:image:type" content="${OG_DEFAULT.type}" />
    <meta property="og:image:alt" content="${escapeAttr(OG_DEFAULT.alt)}" />
    ${ogLocaleTags(lang).join('\n    ')}
    <meta name="twitter:card" content="summary_large_image" />
    ${twitterSiteTag}
    <meta name="twitter:title" content="${escapeAttr(L.title)}" />
    <meta name="twitter:description" content="${escapeAttr(L.description)}" />
    <meta name="twitter:image" content="${OG_IMAGE}" />
    <meta name="twitter:image:alt" content="${escapeAttr(OG_DEFAULT.alt)}" />
    <meta name="theme-color" content="#F6F1E7" />
    ${FAVICON_TAGS}
    <link rel="preload" href="/fonts/SF-Pro-Display-Black.woff2" as="font" type="font/woff2" crossorigin />
    <style>${STATIC_CSS}</style>
    ${artistScript()}
    ${ld(ldPage)}
    ${ld(breadcrumb([['Maudite Machine', `${SITE}/`], [lang.toUpperCase(), url]]))}
    ${GTAG_TAGS}
  </head>
  <body>
    <div class="top"><a href="${SITE}/"><img src="/logo/mauditemachine-logo-ink.svg" alt="Maudite Machine" width="140" height="24" /></a><nav class="langs" aria-label="Langue">${langLinks}</nav></div>
    <main>
      <h1>Maudite Machine</h1>
      <p class="lead">${esc(L.lead)}</p>
      ${L.bio.map((x) => `<p>${esc(x)}</p>`).join('\n      ')}
      <h2>${esc(L.soundTitle)}</h2>
      ${ul(L.sound.map(esc))}
      <h2>${esc(L.showsTitle)}</h2>
      ${shows}
      <h2>${esc(L.stageTitle)}</h2>
      ${ul(FESTIVAL_NAMES.map(esc))}
      <h2>${esc(L.listenTitle)}</h2>
      <p><strong>${esc(L.latest)}</strong></p>
      ${ul(latest.map((r) => `${a(r.title, r.url)} · ${esc(r.t.year)}`))}
      <p>${a(L.mix, C.mix.url)}</p>
      ${platforms()}
      <h2>${esc(L.bookingTitle)}</h2>
      ${contactsHtml}
      <p>${L.links.map(([t, href]) => a(t, href)).join(' · ')}</p>
      <a class="cta" href="${SITE}/">${esc(L.cta)}</a>
    </main>
    <footer>Maudite Machine · VRSTL Records</footer>
  </body>
</html>
`;
}

/* ---------- MM-STUDIO : le hub et ses trois machines (2026-10-11) ---------- */

/*
 * Les pages de MM-STUDIO, sur le modele de langPage() : visibles, legeres,
 * sans le JS de la machine ni pixel, avec le gtag de /fr/ et /es/ (GTAG_TAGS,
 * 2026-10-11 : sans lui, les visites venues de la recherche ne comptaient
 * pas). Le texte
 * vient de scripts/mm-studio-content.mjs (la meme liste que sitemap.xml).
 * Chaque famille (hub, rytm, arp, decks) a ses hreflang EN FR ES, x-default
 * l'anglais. JSON-LD : un WebPage par page ; le hub anglais porte le
 * WebApplication MM-STUDIO (@id #app), les hubs FR et ES le citent ; chaque
 * page de machine porte le WebApplication de sa machine (isPartOf #app).
 * Aucune note ni avis (aggregateRating, review) : rien a inventer.
 */

/** Les mots de l'interface, par langue. */
const STUDIO_UI = {
  en: { home: `${SITE}/`, langs: 'Language', crumbs: 'Breadcrumb', footer: 'MM-STUDIO by Maudite Machine · VRSTL Records' },
  fr: { home: `${SITE}/fr/`, langs: 'Langue', crumbs: "Fil d'Ariane", footer: 'MM-STUDIO by Maudite Machine · VRSTL Records' },
  es: { home: `${SITE}/es/`, langs: 'Idioma', crumbs: 'Ruta', footer: 'MM-STUDIO by Maudite Machine · VRSTL Records' },
};

/** Le complement du CSS partage (listes numerotees, fil d'Ariane, capture). */
const STUDIO_CSS = `ol{padding-left:22px;margin:0}
.crumbs{font-size:13px;font-weight:600;letter-spacing:.12em;text-transform:uppercase;margin:32px 0 0}.crumbs+h1{margin-top:12px}
figure{margin:28px 0 0}figure img{display:block;width:100%;height:auto;border-radius:12px}
h3{font-size:17px;font-weight:600;margin:22px 0 4px}h3+p{margin-top:0}
.grid-wrap{overflow-x:auto;margin:8px 0 6px;-webkit-overflow-scrolling:touch}
.grid{border-collapse:separate;border-spacing:2px;font-size:12px;font-variant-numeric:tabular-nums;min-width:520px}
.grid-note{font-size:14px;color:#6B655B;margin:0 0 6px}
.grid th{font-weight:600;font-size:11px;padding:2px 4px;white-space:nowrap;text-align:left;color:#6B655B}
.grid thead th{text-align:center}.grid td{width:24px;height:24px;text-align:center;border-radius:4px;background:#ECE5D8;color:#191919;font-weight:600}
.grid .b{box-shadow:inset 2px 0 0 #DDD5C6}
.grid td[data-v="1"],.grid td[data-v="2"],.grid td[data-v="3"]{background:#F3C9A9}
.grid td[data-v="4"],.grid td[data-v="5"],.grid td[data-v="6"]{background:#F79A5E}
.grid td[data-v="7"],.grid td[data-v="8"],.grid td[data-v="9"]{background:#FF6A13}`;

/*
 * 2026-10-21 (audit SEO IMP7) : la FAQ d'une page de machine, en HTML (h3 et reponse) et en FAQPage (JSON-LD) : le
 * meme texte, ses liens [texte](/chemin/) rendus en vrais liens dans la page et en texte simple dans le JSON-LD.
 */
const plain = (text) => String(text).replace(/\[([^\]]+)\]\([^)\s]+\)/g, '$1');
const faqLd = (page, faq) => ({
  '@context': 'https://schema.org',
  '@type': 'FAQPage',
  '@id': `${SITE}${page.path}#faq`,
  inLanguage: page.lang,
  mainEntity: faq.map(([q, ans]) => ({ '@type': 'Question', name: q, acceptedAnswer: { '@type': 'Answer', text: plain(ans) } })),
});

/** Les images des pages de motifs ecrites au build (leur chemin), pour savoir lesquelles existent (2026-10-21). */
const PATTERN_IMAGES = new Set();

/** Un chemin du site (/press/) en adresse absolue ; une adresse complete reste telle quelle. */
const siteHref = (href) => (href.startsWith('/') ? `${SITE}${href}` : href);

/** Le texte du module, ses liens [texte](/chemin/) rendus en vrais liens (le reste echappe). */
function inline(text) {
  const out = [];
  let last = 0;
  for (const m of String(text).matchAll(/\[([^\]]+)\]\(([^)\s]+)\)/g)) {
    out.push(esc(text.slice(last, m.index)), a(m[1], siteHref(m[2])));
    last = m.index + m[0].length;
  }
  out.push(esc(String(text).slice(last)));
  return out.join('');
}

/** Une capture de T9 si son fichier existe dans public/ (adresse absolue, dimensions). */
const studioShot = (key) => {
  const s = MM_STUDIO_SHOTS[key];
  return s && inPublic(s.path) ? { url: `${SITE}${s.path}`, path: s.path, width: s.width, height: s.height } : null;
};

/**
 * L'image d'apercu : la capture og 1200 x 630 si elle existe (les trois
 * machines, son alt MM_STUDIO_OG_ALT dans la langue de la page), sinon
 * l'image du site.
 */
function studioImage(page) {
  // 2026-10-21 (audit SEO F3 et F17) : la carte MM-STUDIO (la machine en grand et son titre lisible) d'abord
  if (STUDIO_CARD) return { ...STUDIO_CARD, alt: STUDIO_CARD_ALT[page.lang] ?? STUDIO_CARD.alt };
  const og = studioShot('og');
  return og ? { url: og.url, width: og.width, height: og.height, type: 'image/jpeg', alt: MM_STUDIO_OG_ALT[page.lang] ?? MM_STUDIO_OG_ALT.en } : OG_DEFAULT;
}

/** La carte de partage de MM-STUDIO (seo-shared.mjs OG_STUDIO_IMAGE), si son fichier est dans public/ ; sinon null. */
const STUDIO_CARD = inPublic(new URL(OG_STUDIO_IMAGE.url).pathname) ? OG_STUDIO_IMAGE : null;
const STUDIO_CARD_ALT = {
  en: OG_STUDIO_IMAGE.alt,
  fr: 'MM-STUDIO by Maudite Machine : une boîte à rythmes, un synthé et des platines DJ gratuits, à jouer dans le navigateur',
  es: 'MM-STUDIO by Maudite Machine: una caja de ritmos, un sintetizador y platos DJ gratis, para tocar en el navegador',
};

/** Ce que les WebApplication ont en commun (gratuit, dans le navigateur). */
const APP_COMMON = {
  applicationCategory: 'MultimediaApplication',
  operatingSystem: 'Web browser',
  browserRequirements: 'Requires WebGL 2 and the Web Audio API',
  isAccessibleForFree: true,
  offers: { '@type': 'Offer', price: 0, priceCurrency: 'EUR' },
  creator: ARTIST_REF,
  author: ARTIST_REF,
};
const machineAppId = (cluster) => `${SITE}${englishOf(cluster).path}#app`;
const shotsOf = (keys) => keys.map(studioShot).filter(Boolean).map((s) => ({ '@type': 'ImageObject', url: s.url, width: s.width, height: s.height }));

/** Le WebApplication MM-STUDIO, complet (sur le hub anglais). */
function studioApp(page) {
  const shots = shotsOf(['hub', 'rytm', 'arp']);
  return {
    '@type': 'WebApplication',
    '@id': MM_STUDIO_APP_ID,
    name: 'MM-STUDIO',
    alternateName: 'MM-STUDIO by Maudite Machine',
    url: MM_STUDIO_MACHINES.hub.start,
    description: page.description,
    ...APP_COMMON,
    featureList: MM_STUDIO_FEATURES.hub,
    hasPart: ['rytm', 'arp'].map((c) => ({ '@id': machineAppId(c) })),
    ...(shots.length ? { screenshot: shots } : {}),
  };
}

/** Le WebApplication d'une machine (MM-RYTM, MM-ARP, MM-DECKS), partie de MM-STUDIO. */
function machineApp(page) {
  const shots = shotsOf([page.cluster]);
  const en = englishOf(page.cluster);
  return {
    '@type': 'WebApplication',
    '@id': machineAppId(page.cluster),
    name: MM_STUDIO_MACHINES[page.cluster].name,
    url: MM_STUDIO_MACHINES[page.cluster].start,
    description: en.description,
    ...APP_COMMON,
    featureList: MM_STUDIO_FEATURES[page.cluster],
    isPartOf: { '@id': MM_STUDIO_APP_ID },
    ...(shots.length ? { screenshot: shots } : {}),
  };
}

/** Les hreflang d'une famille : ses trois langues, x-default l'anglais. */
function studioAlternates(cluster) {
  return [
    ...clusterOf(cluster).map((p) => `<link rel="alternate" hreflang="${p.lang}" href="${SITE}${p.path}" />`),
    `<link rel="alternate" hreflang="x-default" href="${SITE}${englishOf(cluster).path}" />`,
  ].join('\n    ');
}

/**
 * Ce dont parle une page de motifs (2026-10-21) : le hub, la liste de ses styles ; une page de style, le motif (une
 * CreativeWork de Maudite Machine, jouee sur MM-RYTM), son fichier MIDI et son lien jouable.
 */
function patternEntity(page) {
  if (!page.pattern) {
    const list = MM_STUDIO_PAGES.filter((p) => p.lang === page.lang && p.pattern);
    return { '@type': 'ItemList', numberOfItems: list.length, itemListElement: list.map((p, i) => ({ '@type': 'ListItem', position: i + 1, url: `${SITE}${p.path}`, name: p.h1 })) };
  }
  const g = page.pattern;
  return {
    '@type': 'CreativeWork',
    '@id': `${SITE}${page.path}#pattern`,
    name: page.h1,
    description: page.description,
    inLanguage: page.lang,
    author: ARTIST_REF,
    about: { '@id': machineAppId('rytm') },
    genre: g.name.en,
    associatedMedia: { '@type': 'MediaObject', name: `${g.name.en} drum pattern, MIDI`, contentUrl: `${SITE}${midiPath(g)}`, encodingFormat: 'audio/midi' },
    ...(page.cta?.href ? { url: page.cta.href } : {}),
  };
}

/** Une page de MM-STUDIO, complete. */
function studioPage(page) {
  const url = `${SITE}${page.path}`;
  const ui = STUDIO_UI[page.lang];
  const hub = clusterOf('hub').find((p) => p.lang === page.lang);
  const isHub = page.cluster === 'hub';
  const patternImage = page.image && PATTERN_IMAGES.has(page.image) ? { url: `${SITE}${page.image}`, width: 1200, height: 630, type: 'image/jpeg', alt: page.imageAlt } : null;
  const image = patternImage ?? studioImage(page);
  const shot = studioShot(page.cluster);
  // Les pages de motifs (2026-10-21) : elles parlent du MM-RYTM ; le hub de motifs est leur liste
  const isMachine = !!MM_STUDIO_MACHINES[page.cluster] && !isHub;
  const mainEntity = isHub ? (page.lang === 'en' ? studioApp(page) : { '@id': MM_STUDIO_APP_ID }) : isMachine ? machineApp(page) : patternEntity(page);
  const ldPage = {
    '@context': 'https://schema.org',
    '@type': 'WebPage',
    '@id': `${url}#page`,
    url,
    name: page.title,
    description: page.description,
    inLanguage: page.lang,
    isPartOf: { '@id': `${SITE}/#website` },
    author: ARTIST_REF,
    mainEntity,
    ...(shot ? { primaryImageOfPage: { '@type': 'ImageObject', url: shot.url } } : patternImage ? { primaryImageOfPage: { '@type': 'ImageObject', url: patternImage.url, width: 1200, height: 630 } } : {}),
  };
  const trail = page.crumbs ?? (isHub ? [] : [[page.h1, page.path]]);
  const crumbs = [['Maudite Machine', ui.home], ['MM-STUDIO', `${SITE}${hub.path}`], ...trail.map(([n, path]) => [n, `${SITE}${path}`])];
  const langLinks = clusterOf(page.cluster)
    .map((p) => `<a href="${SITE}${p.path}" hreflang="${p.lang}"${p.lang === page.lang ? ' aria-current="page"' : ''}>${p.lang.toUpperCase()}</a>`)
    .join('');
  const sections = page.sections
    .map((s, i) => {
      // Le HTML pret d'une page de motifs (sa grille) : apres l'introduction, sa premiere section
      const extra = i === 1 && page.html ? page.html : '';
      const list = s.items?.length ? `<${s.ordered ? 'ol' : 'ul'}>${s.items.map((i) => `<li>${inline(i)}</li>`).join('')}</${s.ordered ? 'ol' : 'ul'}>` : '';
      const faq = (s.faq ?? []).map(([q, ans]) => `<h3>${esc(q)}</h3><p>${inline(ans)}</p>`).join('\n      ');
      return [extra, s.h2 ? `<h2>${esc(s.h2)}</h2>` : '', ...(s.paragraphs ?? []).map((x) => `<p>${inline(x)}</p>`), list, faq].filter(Boolean).join('\n      ');
    })
    .join('\n      ');
  const faqs = page.sections.flatMap((s) => s.faq ?? []);
  return `<!DOCTYPE html>
<html lang="${page.lang}">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0" />
    <title>${escapeAttr(page.title)}</title>
    <meta name="description" content="${escapeAttr(page.description)}" />
    <meta name="robots" content="index, follow" />
    <link rel="canonical" href="${url}" />
    ${studioAlternates(page.cluster)}
    <meta property="og:type" content="website" />
    <meta property="og:site_name" content="Maudite Machine" />
    <meta property="og:title" content="${escapeAttr(page.title)}" />
    <meta property="og:description" content="${escapeAttr(page.description)}" />
    <meta property="og:url" content="${url}" />
    <meta property="og:image" content="${escapeAttr(image.url)}" />
    <meta property="og:image:width" content="${image.width}" />
    <meta property="og:image:height" content="${image.height}" />
    <meta property="og:image:type" content="${image.type}" />
    <meta property="og:image:alt" content="${escapeAttr(image.alt)}" />
    ${ogLocaleTags(page.lang).join('\n    ')}
    <meta name="twitter:card" content="summary_large_image" />
    ${twitterSiteTag}
    <meta name="twitter:title" content="${escapeAttr(page.title)}" />
    <meta name="twitter:description" content="${escapeAttr(page.description)}" />
    <meta name="twitter:image" content="${escapeAttr(image.url)}" />
    <meta name="twitter:image:alt" content="${escapeAttr(image.alt)}" />
    <meta name="theme-color" content="#F6F1E7" />
    ${FAVICON_TAGS}
    <link rel="preload" href="/fonts/SF-Pro-Display-Black.woff2" as="font" type="font/woff2" crossorigin />
    <style>${STATIC_CSS}
${STUDIO_CSS}</style>
    ${artistScript()}
    ${ld(ldPage)}
    ${ld(breadcrumb(crumbs))}
    ${faqs.length ? ld(faqLd(page, faqs)) : ''}
    ${GTAG_TAGS}
  </head>
  <body>
    <div class="top"><a href="${ui.home}"><img src="/logo/mauditemachine-logo-ink.svg" alt="Maudite Machine" width="140" height="24" /></a><nav class="langs" aria-label="${escapeAttr(ui.langs)}">${langLinks}</nav></div>
    <main>
      ${isHub ? '' : `<nav class="crumbs" aria-label="${escapeAttr(ui.crumbs)}"><a href="${SITE}${hub.path}">MM-STUDIO</a>${trail.map(([n, path], i) => (i < trail.length - 1 ? ` / <a href="${SITE}${path}">${esc(n)}</a>` : ` / ${esc(n)}`)).join('')}</nav>\n      `}<h1>${esc(page.h1)}</h1>
      <p class="lead">${esc(page.lead)}</p>
      ${sections}
      ${shot ? `<figure><img src="${shot.path}" alt="${escapeAttr(page.imageAlt)}" width="${shot.width}" height="${shot.height}" loading="lazy" /></figure>\n      ` : ''}<a class="cta" href="${escapeAttr(page.cta.href)}">${esc(page.cta.text)}</a>
    </main>
    <footer>${esc(ui.footer)}</footer>
  </body>
</html>
`;
}

/**
 * L'accueil (dist/index.html) : MM-STUDIO en WebApplication minimal, le
 * meme @id que le hub, qui le decrit en entier (2026-10-11).
 */
const HOME_APP = ld({
  '@context': 'https://schema.org',
  '@type': 'WebApplication',
  '@id': MM_STUDIO_APP_ID,
  name: 'MM-STUDIO',
  alternateName: 'MM-STUDIO by Maudite Machine',
  url: `${SITE}/`,
  ...APP_COMMON,
  subjectOf: { '@type': 'WebPage', '@id': `${SITE}/mm-studio/#page`, url: `${SITE}/mm-studio/` },
});

/* ---------- ecriture ---------- */

let count = 0;
const writePage = (dirRel, html) => {
  const dir = join(DIST, dirRel);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, 'index.html'), html, 'utf8');
  count += 1;
};

/** Les plugins (2026-11-25) : un SoftwareApplication gratuit (offre a 0), ses systemes, l'auteur. */
function vstJsonLd(url) {
  return VST_PAGES.map((pg) => {
    const v = vstOf(pg.plugin);
    const os = asArray(v.platforms).length ? asArray(v.platforms).map((x) => String(x).replace(/ \(beta\)$/, '')) : ['macOS'];
    return ld({
      '@context': 'https://schema.org',
      '@type': 'SoftwareApplication',
      name: v.name ?? pg.name,
      applicationCategory: 'MultimediaApplication',
      applicationSubCategory: 'VST3 plugin',
      operatingSystem: os.join(', '),
      description: pg.lead,
      url,
      image: `${SITE}${pg.image ?? ''}`,
      isAccessibleForFree: true,
      offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' },
      author: { '@type': 'MusicGroup', name: 'Maudite Machine', url: `${SITE}/` },
    });
  }).join('');
}

/** Sonaa Studio (2026-12-26) : un SoftwareApplication gratuit, disponible a sa date de sortie. */
const sonaaStudioJsonLd = (url) =>
  ld({
    '@context': 'https://schema.org',
    '@type': 'SoftwareApplication',
    name: SONAA_STUDIO.name,
    applicationCategory: 'MultimediaApplication',
    applicationSubCategory: 'Music production software',
    operatingSystem: 'macOS 11 or later, Windows',
    description: SONAA_STUDIO.lead,
    url,
    sameAs: SONAA_STUDIO.links[0].href,
    image: OG_SONAA_STUDIO.url,
    screenshot: `${SITE}/images/sonaa-studio/live.webp`,
    inLanguage: ['en', 'fr', 'es'],
    isAccessibleForFree: true,
    datePublished: SONAA_STUDIO.releaseDate,
    offers: { '@type': 'Offer', price: '0', priceCurrency: 'CAD', availabilityStarts: SONAA_STUDIO.releaseDate },
    creator: { '@id': ARTIST_ID },
  });

for (const route of ROUTES) {
  const meta = SEO_META[STATIC_LANG][route] ?? SEO_META[STATIC_LANG][route.replace(/\/$/, '')];
  if (!meta) {
    console.warn(`ATTENTION : pas de meta pour ${route}, ignoré`);
    continue;
  }
  const url = `${SITE}${route}`;
  const title = titleOf(route, meta);
  const description = describe(route, meta);

  // og:type website (2026-10-21, audit SEO F10 : music.musician n'est pas un type Open Graph) ; l'image : la photo de l'artiste
  let html = pageHead(baseHtml, { title, description, url, ogType: 'website', ...(route === '/studio/' ? { image: OG_SONAA_STUDIO } : {}) });
  // Page cachee (/plugins/) : servie en 200 mais non indexee par les moteurs ; le plugin dans le navigateur aussi (un outil)
  if (route === '/plugins/' || route === '/mm-rytm/play/' || route === '/mm-arp/play/') {
    html = upsertMeta(html, 'name', 'robots', 'noindex, nofollow');
    html = upsertMeta(html, 'name', 'googlebot', 'noindex, nofollow');
  }
  html = withContent(html, route);
  // La coquille de demarrage (2026-10-21) : les pages de la machine seulement (pas les pages React de la v2)
  // /shows/ et /goodies/ (2026-11-27) : des pages a part, pas la machine : ni coquille ni preload de la machine
  if (!REACT_PAGES.has(route) && !SITE_PAGES.has(route)) html = withBoot(html, String(meta.title).split(' | ')[0], 'Maudite Machine · MM-STUDIO');
  if (route === '/shows/') html = withEvents(html);
  html = toHead(html, ld(breadcrumb([['Maudite Machine', `${SITE}/`], [PAGE_NAMES[route] ?? 'Maudite Machine', url]])));
  if (route === '/tracks/') html = toHead(html, tracksJsonLd());
  if (route === '/mixtapes/') html = toHead(html, mixtapesJsonLd());
  if (route === '/contact/') html = toHead(html, contactJsonLd(url, title, description));
  if (route === '/radar/') html = toHead(html, radarJsonLd(url, title, description));
  if (route === '/vst3/') html = toHead(html, vstJsonLd(url));
  if (route === '/studio/') html = toHead(html, sonaaStudioJsonLd(url));

  writePage(route.replace(/^\//, ''), html);
}

// Une page par morceau : /tracks/<morceau>/ (la page Tracks & Mixtapes ouvre ce morceau)
for (const t of DISCO) {
  const url = trackUrl(t);
  const image = await trackImage(t);
  const extra = [
    ['music:musician', `${SITE}/`],
    ...(exactDate(t) ? [['music:release_date', t.releaseDate]] : []),
    ...(isLimbos(t) ? [['music:album', KIT_URL.limbosAlbum], ['music:album:track', String(t.trackNo)]] : []),
  ];
  let html = pageHead(baseHtml, { title: trackTitle(t), description: trackDescription(t), url, ogType: isEp(t) ? 'music.album' : 'music.song', image, extra });
  html = withContent(html, `/tracks/${t.id}/`, trackContent(t));
  // 2026-11-28 : /tracks/<morceau>/ est la page Tracks & Mixtapes a part (src/pages/music), pas la machine
  html = toHead(html, trackJsonLd(t));
  writePage(join('tracks', t.id), html);
}

// Les pages en francais et en espagnol (des pages simples, sans la machine)
for (const lang of ['fr', 'es']) writePage(lang, langPage(lang));

// Les motifs (2026-10-21) : un fichier MIDI par style, et son image de partage (sharp ; sans lui, la carte MM-STUDIO)
for (const g of PATTERNS) {
  try {
    mkdirSync(join(DIST, midiPath(g), '..'), { recursive: true });
    writeFileSync(join(DIST, midiPath(g)), midiOf(`${g.name.en} drum pattern, MM-RYTM by Maudite Machine`, g.bpm, g.swing, g.steps));
    if (sharp) {
      await sharp(Buffer.from(patternSvg(g))).jpeg({ quality: 84, progressive: true, mozjpeg: true }).toFile(join(DIST, imagePath(g)));
      PATTERN_IMAGES.add(imagePath(g));
    }
  } catch (e) {
    console.warn(`ATTENTION : motif ${g.slug} : ${e instanceof Error ? e.message : e}`);
  }
}
for (const w of patternCheck()) console.warn(`ATTENTION : texte de motif a relire : ${w}`);

// Les pages de MM-STUDIO (2026-10-11) : le hub et ses trois machines, en EN, FR et ES ; les motifs (2026-10-21)
for (const page of MM_STUDIO_PAGES) writePage(page.path.replace(/^\/|\/$/g, ''), studioPage(page));

// L'accueil : son contenu, les dates a venir, ses versions FR / ES et MM-STUDIO, dans dist/index.html meme ; son image
// de partage est la carte MM-STUDIO (index.html), la photo de l'artiste si la carte manque (2026-10-21)
const homeHtml = STUDIO_CARD ? baseHtml : setImage(baseHtml, OG_DEFAULT);
const homeBoot = (html) => withBoot(html, 'MM-STUDIO', 'Free drum machine and synth in your browser. By Maudite Machine.');
writeFileSync(indexPath, toHead(withAlternates(withEvents(homeBoot(withContent(homeHtml, '/')))), HOME_APP), 'utf8');

// 404.html (copie d'index.html, servie avec le statut 404 pour toute adresse
// inconnue, et pour /v1, /v2, /v3, /mm-admin) : noindex, pas de canonical
// vers l'accueil (2026-10-04)
const notFoundPath = join(DIST, '404.html');
if (existsSync(notFoundPath)) {
  let nf = readFileSync(notFoundPath, 'utf8');
  nf = upsertMeta(nf, 'name', 'robots', 'noindex, follow');
  nf = upsertMeta(nf, 'name', 'googlebot', 'noindex, follow');
  nf = nf.replace(/\n?\s*<link\s+rel=["']canonical["'][^>]*>/i, '');
  writeFileSync(notFoundPath, withArtist(nf), 'utf8');
}

/*
 * Les anciennes adresses (2026-10-21, audit SEO F15) : /about, /archives, /v4 et /v2/radar repondaient 404 en
 * production (la redirection n'etait faite que par le routeur, apres 404.html). Une petite page statique chacune :
 * canonical de la cible, meta refresh immediat (que Google lit comme une redirection permanente) et
 * location.replace qui garde ?m= et le reste ; un lien pour qui n'a ni l'un ni l'autre. Hors sitemap.
 */
const REDIRECTS = [
  ['about', '/'],
  ['archives', '/'],
  ['v4', '/'],
  ['v2/radar', '/radar/'],
  // MM-DECKS retire du site (2026-11-28) : ses pages renvoient a MM-STUDIO
  ...DECKS_GONE.map(([from, to]) => [from.replace(/^\/|\/$/g, ''), to]),
  // Une seule page pour les deux plugins (2026-12-01)
  ['mm-rytm', '/vst3/'],
  ['mm-arp', '/vst3/'],
];
for (const [from, to] of REDIRECTS) {
  if (existsSync(join(DIST, from, 'index.html'))) continue;
  writePage(
    from,
    `<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <title>Maudite Machine</title>
    <link rel="canonical" href="${SITE}${to}" />
    <meta http-equiv="refresh" content="0; url=${to}" />
    <script>location.replace(${JSON.stringify(to)} + location.search + location.hash);</script>
  </head>
  <body>
    <p><a href="${to}">Maudite Machine</a></p>
  </body>
</html>
`,
  );
}

// /press/ (public/press/index.html, servie telle quelle) : son bloc de
// l'artiste remplace par celui de seo-shared.mjs, comme partout (2026-10-10)
const pressPath = join(DIST, 'press', 'index.html');
if (existsSync(pressPath)) writeFileSync(pressPath, withArtist(readFileSync(pressPath, 'utf8')), 'utf8');

// Le manifeste de vite (2026-10-21) a servi au preload : il ne part pas en ligne
try {
  if (existsSync(MANIFEST_PATH)) rmSync(join(DIST, '.vite'), { recursive: true, force: true });
} catch {
  /* il reste, sans effet */
}

const covers = [...ogCache.values()].filter(Boolean).length;
console.log(
  `prerender SEO : ${MACHINE_ASSETS.js.length} modulepreload, ${count} pages statiques (dont ${DISCO.length} morceaux, FR, ES, ${MM_STUDIO_PAGES.length} MM-STUDIO) + accueil, ${UPCOMING.length} dates en MusicEvent, ${covers} pochettes en apercu${sharp ? '' : ' (sharp absent : image du site)'}${studioShot('og') ? ', captures MM-STUDIO' : ''} (meta ${STATIC_LANG})`,
);
