/**
 * Les plugins en entier dans le navigateur (2026-11-25, Mika : "pourquoi tu mettrais pas les plugins en version web aussi
 * ... le plugin en entier, et uniquement en desktop" ; "des dernieres versions des VST") : /mm-rytm/play/
 * (WebRytmPlugin.tsx) et /mm-arp/play/ (WebArpPlugin.tsx), la face du VST3 et le son du VST3 (son moteur C++ en
 * WebAssembly). Desktop seulement : au telephone (ou sans souris), un mot et les liens vers la page du plugin.
 *
 * En haut, l'en-tete du site (Bar) : depuis le 2026-11-28, ce sont les machines du site sur ordi (state/fullPlugins.ts). On y arrive
 * par un chargement complet (theme/base.ts PLUGIN_WEB lit l'adresse a l'evaluation des modules).
 *
 * WebPluginShell : la page commune aux deux. Avant le moteur (2026-11-25), /mm-rytm/play/ montait ici la face sans le
 * pont, avec le son du site.
 */

import React, { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { COARSE_QUERY, MOBILE_QUERY } from '../theme';
import './webplugin.css';

export type WebPluginKind = 'rytm' | 'arp';

const INFO: Record<WebPluginKind, { name: string; title: string; vst: string; phone: string; play: string; download: string }> = {
  rytm: { name: 'MM-RYTM', title: 'MM-RYTM, play the plugin in your browser | Maudite Machine', vst: '/vst3/', phone: '/?m=mm-rytm', play: '/mm-rytm/play/', download: '/download/?p=rytm' },
  arp: { name: 'MM-ARP', title: 'MM-ARP, play the plugin in your browser | Maudite Machine', vst: '/vst3/', phone: '/?m=mm-arp', play: '/mm-arp/play/', download: '/download/?p=arp' },
};

const desktop = (): boolean => {
  try {
    return !window.matchMedia(MOBILE_QUERY).matches && !window.matchMedia(COARSE_QUERY).matches;
  } catch {
    return true;
  }
};

/** Les pages du site (le meme menu que pages/site/SiteShell.tsx SITE_NAV). */
const NAV: readonly [string, string][] = [
  ['Tracks', '/tracks/'],
  ['Mixtapes', '/mixtapes/'],
  ['Studio', '/studio/'],
  ['Goodies', '/goodies/'],
  ['Shows', '/shows/'],
  ['Press', '/presskit/'],
  ['Contact', '/contact/'],
];

/**
 * L'en-tete du site au-dessus du plugin (2026-11-28, Mika : "par defaut sur le site en desktop mettre de toute facon
 * les full plugins et mettre dans le header pour le telecharger je ne veux pas de popup par dessus") : le logo, RYTM /
 * ARP (l'autre plugin), l'etat du son (dans l'en-tete, plus de bulle sur la face), DOWNLOAD VST3 (droit a /download/)
 * et le MENU du site. Rien ne se pose sur la face.
 * 2026-12-03 (Mika : "je ne veux plus le popup a droite ... le contenu du popup genre Download VST3 ca doit etre aussi en
 * haut") : le contenu du panneau STUDIO monte ici, DOWNLOAD VST3 en orange (comme STUDIO) et DETAILS (/vst3/).
 */
const Bar: React.FC<{ kind: WebPluginKind; notice?: React.ReactNode }> = ({ kind, notice }) => {
  const p = INFO[kind];
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!open) return undefined;
    const onKey = (e: KeyboardEvent): void => {
      if (e.key === 'Escape') setOpen(false);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [open]);
  return (
    <>
      <header className="mm-webplugin-bar" data-menu={open ? '1' : '0'}>
        <a className="mm-webplugin-home" href="/" aria-label="Maudite Machine, home">
          <img src="/logo/mauditemachine-logo-gold.svg" alt="Maudite Machine" width={104} height={23} />
        </a>
        <nav className="mm-webplugin-switch" aria-label="Plugins">
          {(['rytm', 'arp'] as const).map((k) => (
            <a key={k} href={INFO[k].play} aria-current={k === kind ? 'page' : undefined}>
              {k === 'rytm' ? 'RYTM' : 'ARP'}
            </a>
          ))}
        </nav>
        <div className="mm-webplugin-status">{notice}</div>
        <a className="mm-webplugin-get" href={p.download} aria-label={`Download the ${p.name} VST3, free`}>
          <svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true">
            <path d="M12 3.5v12M6.5 10l5.5 5.5 5.5-5.5M4 20.5h16" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" />
          </svg>
          Download VST3
        </a>
        <a className="mm-webplugin-details" href={p.vst}>
          Details
        </a>
        <button
          type="button"
          className="mm-webplugin-burger"
          data-open={open ? '1' : '0'}
          aria-expanded={open}
          aria-controls="mm-webplugin-menu"
          aria-label={open ? 'Close the menu' : 'Open the menu'}
          onClick={() => setOpen((o) => !o)}
        >
          <span aria-hidden="true">{open ? 'Close' : 'Menu'}</span>
          <span className="mm-webplugin-bars" aria-hidden="true">
            <i />
            <i />
            <i />
          </span>
        </button>
      </header>
      <nav id="mm-webplugin-menu" className="mm-webplugin-menu" aria-label="Site" hidden={!open}>
        <ol>
          {NAV.map(([label, href], i) => (
            <li key={href}>
              <a href={href}>
                <span aria-hidden="true">{String(i + 1).padStart(2, '0')}</span>
                {label}
              </a>
            </li>
          ))}
        </ol>
      </nav>
    </>
  );
};

/** La page d'un plugin dans le navigateur : le titre, la bande du haut, la face (children) au desktop, un mot au telephone. */
/** La face dans son cadre (?frame=1) : la page du plugin la monte dans une iframe aux proportions de la fenetre du VST3. */
const FRAME: boolean = (() => {
  try {
    return new URLSearchParams(window.location.search).get('frame') === '1';
  } catch {
    return false;
  }
})();

/** Les proportions de la fenetre du VST3 (PluginEditor.cpp de plugin/mm-rytm et plugin/mm-arp, kW x kH). */
const ASPECT: Record<WebPluginKind, number> = { rytm: 1600 / 1069, arp: 1100 / 704 };
const BAR_H = 48;

/** La place de la face sous l'en-tete : la plus grande possible aux proportions du VST3, centree, jamais coupee. */
const fitFrame = (kind: WebPluginKind): { w: number; h: number } => {
  const W = window.innerWidth;
  const H = Math.max(200, window.innerHeight - BAR_H);
  const w = Math.min(W, H * ASPECT[kind]);
  return { w: Math.floor(w), h: Math.floor(w / ASPECT[kind]) };
};

/** Dans le cadre : l'etat du son (notice) part vers l'en-tete de la page (meme origine), rien ne se pose sur la face. */
const Relay: React.FC<{ notice?: React.ReactNode }> = ({ notice }) => {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = ref.current;
    if (!el || window.parent === window) return undefined;
    const send = (): void => window.parent.postMessage({ mmWebNotice: el.innerHTML }, window.location.origin);
    send();
    const mo = new MutationObserver(send);
    mo.observe(el, { childList: true, subtree: true, characterData: true, attributes: true });
    return () => mo.disconnect();
  }, []);
  return (
    <div ref={ref} hidden>
      {notice}
    </div>
  );
};

/**
 * 2026-11-28 (Mika : "le plugin est un peu coupe en haut et en bas") : la face se cale sur la largeur de sa fenetre,
 * comme dans le VST3. La page la met donc dans une iframe aux proportions exactes du VST3, sous l'en-tete : elle tient
 * entiere, quelle que soit la fenetre du navigateur.
 */
const Framed: React.FC<{ kind: WebPluginKind }> = ({ kind }) => {
  const [box, setBox] = useState(() => fitFrame(kind));
  const [notice, setNotice] = useState('');
  const frame = useRef<HTMLIFrameElement>(null);
  useEffect(() => {
    const onResize = (): void => setBox(fitFrame(kind));
    const onMsg = (e: MessageEvent): void => {
      if (e.origin !== window.location.origin || e.source !== frame.current?.contentWindow) return;
      const d = e.data as { mmWebNotice?: unknown };
      if (typeof d?.mmWebNotice === 'string') setNotice(d.mmWebNotice);
    };
    window.addEventListener('resize', onResize);
    window.addEventListener('message', onMsg);
    return () => {
      window.removeEventListener('resize', onResize);
      window.removeEventListener('message', onMsg);
    };
  }, [kind]);
  return (
    <>
      <Bar kind={kind} notice={notice ? <span dangerouslySetInnerHTML={{ __html: notice }} /> : null} />
      <div className="mm-webplugin-stage">
        <iframe
          ref={frame}
          className="mm-webplugin-frame"
          title={`${INFO[kind].name}, the VST3 plugin`}
          src={`${INFO[kind].play}?frame=1`}
          allow="midi; autoplay; clipboard-write"
          style={{ width: box.w, height: box.h }}
          onLoad={() => frame.current?.focus()}
        />
      </div>
    </>
  );
};

export const WebPluginShell: React.FC<{ kind: WebPluginKind; children: React.ReactNode; notice?: React.ReactNode }> = ({ kind, children, notice }) => {
  const [ok] = useState(() => FRAME || desktop());
  const p = INFO[kind];

  useLayoutEffect(() => {
    const prev = document.title;
    document.title = p.title;
    const root = document.documentElement.classList;
    root.add('mm-webplugin-page', `mm-webplugin-${kind}`);
    if (FRAME) root.add('mm-webplugin-inframe');
    return () => {
      document.title = prev;
      root.remove('mm-webplugin-page', `mm-webplugin-${kind}`, 'mm-webplugin-inframe');
    };
  }, [kind, p.title]);

  if (!ok) {
    return (
      <main className="mm-webplugin-phone">
        <p className="mm-webplugin-kicker">Maudite Machine · {p.name}</p>
        <h1>Desktop only</h1>
        <p>The full plugin runs on a computer, with a mouse. Open this page on your Mac or PC.</p>
        <p>
          <a className="mm-webplugin-get" href={p.vst}>
            Get the VST3, free
          </a>
        </p>
        <p>
          <a href={p.phone}>Play {p.name} on this phone</a>
        </p>
      </main>
    );
  }

  if (!FRAME) return <Framed kind={kind} />;

  return (
    <>
      {children}
      <Relay notice={notice} />
    </>
  );
};
