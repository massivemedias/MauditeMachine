/**
 * Les full plugins par defaut sur ordi (2026-11-28, Mika : "par defaut sur le site en desktop mettre de toute facon les
 * full plugins et mettre dans le header pour le telecharger je ne veux pas de popup par dessus. en mobile mettre par
 * defaut les version light").
 *
 * Sur ordi (souris, 768 px et plus), la machine 3D (les versions light) ne se montre plus seule : des que le site
 * montrerait la table (la fin de l'arrivee, ?m=, une section fermee), on part vers le plugin entier dans le navigateur,
 * /mm-rytm/play/ ou /mm-arp/play/ (plugin/WebPlugin.tsx), selon la machine visee. Les sections (Studio, Press, Contact...)
 * restent ouvertes par-dessus la table comme avant. Au telephone, rien ne change : les versions light.
 * ?light=1 garde la table sur ordi (retenu pour l'onglet) ; ?debug=1 aussi (les sondes).
 *
 * 2026-12-26 : STUDIO est la page de Sonaa Studio (src/pages/studio/StudioPage.tsx), sur toutes les tailles ; il ne part
 * plus vers le plugin entier (du 2026-12-03 au 2026-12-26).
 */

import { arrival } from './arrival';
import { focus } from './focus';
import { presskit } from './presskit';
import { section } from './section';
import { sectionFromPath } from './sectionRoute';
import { COARSE_QUERY, MOBILE_QUERY, PLUGIN, PRESSKIT_ROUTE } from '../theme';
import { PLUGIN_WEB } from '../theme/base';

const LIGHT_KEY = 'mm.v4.light';

/** L'ordi : une souris et 768 px ou plus (la meme regle que plugin/WebPlugin.tsx). */
export const isDesktop = (): boolean => {
  try {
    return !window.matchMedia(MOBILE_QUERY).matches && !window.matchMedia(COARSE_QUERY).matches;
  } catch {
    return false;
  }
};

/** Le plugin entier d'une machine (le MM-ARP pour le voy, le MM-RYTM sinon). */
export const fullPluginUrl = (m: string | null): string => (m === 'voy' ? '/mm-arp/play/' : '/mm-rytm/play/');

function lightKept(): boolean {
  try {
    const q = new URLSearchParams(window.location.search);
    const l = q.get('light');
    if (l === '1' || l === '0') window.sessionStorage.setItem(LIGHT_KEY, l);
    if (q.has('debug')) return true;
    return window.sessionStorage.getItem(LIGHT_KEY) === '1';
  } catch {
    return false;
  }
}

/** Les full plugins remplacent la table sur cet ecran. */
export const FULL_DESKTOP: boolean = (() => {
  if (typeof window === 'undefined' || PLUGIN || PLUGIN_WEB) return false;
  return isDesktop() && !lightKept();
})();

/** La table serait-elle a l'ecran, seule ? (ni l'arrivee avant la machine, ni une section, ni le press kit) */
function tableAlone(): boolean {
  const p = arrival.get();
  if (p === 'logo' || p === 'menu') return false;
  if (section.get() !== null || presskit.get()) return false;
  const path = window.location.pathname;
  if (sectionFromPath(path) !== null || PRESSKIT_ROUTE.re.test(path)) return false;
  return true;
}

let installed = false;

/** Branche le depart vers le plugin entier (index.tsx, une fois). Rend la fonction qui le debranche. */
export function installFullPlugins(): () => void {
  if (!FULL_DESKTOP || installed) return () => {};
  installed = true;
  let timer = 0;
  let gone = false;
  // Un temps de grace : un choix du menu ferme l'arrivee puis ouvre sa section (pas de depart entre les deux)
  const check = (): void => {
    window.clearTimeout(timer);
    timer = window.setTimeout(() => {
      if (gone || !tableAlone()) return;
      gone = true;
      const q = new URLSearchParams(window.location.search).get('m');
      const m = q === 'arp' || q === 'mm-arp' || q === 'voy' ? 'voy' : q ? 'mm808' : focus.machine();
      window.location.replace(fullPluginUrl(m));
    }, 160);
  };
  const offs = [arrival.subscribe(check), section.subscribe(check), presskit.subscribe(check), focus.subscribe(check)];
  check();
  return () => {
    window.clearTimeout(timer);
    offs.forEach((off) => off());
    installed = false;
  };
}
