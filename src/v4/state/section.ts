/**
 * Section ouverte (spec 7.1 et 20.6.1) : null, l'une des sept pages (pads
 * TRACKS a SONAA), LIVE ou STUDIO (puces de la vue eclatee). Les pads (page
 * active en yellowHi), le panneau desktop, la feuille mobile, la trace, le
 * cadrage de la camera et l'ecran la lisent. Une seule a la fois : ouvrir
 * une section remplace la precedente ; retaper le pad actif (ou la puce
 * LIVE) ferme.
 */

import type { SectionId } from '../theme';

/** Les sections devenues des pages a part, hors de la machine : leur adresse. */
// STUDIO (2026-12-26, Mika : "a la place du contenu qu'il y a dans Studio ... toute les infos de Sonaa Studio", src/pages/studio/StudioPage.tsx)
// PRESS aussi (2026-12-02, Mika : "faudrait avoir une page pleine page pour la presse", src/pages/press/PressPage.tsx)
const STANDALONE: Partial<Record<SectionId, string>> = { shows: '/shows/', goodies: '/goodies/', tracks: '/tracks/', mixtapes: '/mixtapes/', press: '/presskit/', studio: '/studio/' };

let current: SectionId | null = null;
/** changements depuis le chargement (revue) */
let changes = 0;
const listeners = new Set<() => void>();

export const section = {
  get: (): SectionId | null => current,
  set(s: SectionId | null): void {
    // SHOWS est une page a part depuis le 2026-11-27 (Mika : "je trouve ca pas cool d'ouvrir cette page directement
    // dans la page des machines") : le menu, le pad 3 et la puce y menent (src/pages/shows/ShowsPage.tsx)
    // GOODIES aussi (2026-11-27, Mika : "je veux tout separer des machines", src/pages/goodies/GoodiesPage.tsx)
    const page = s ? STANDALONE[s] : undefined;
    if (page) {
      if (typeof window !== 'undefined') window.location.assign(page);
      return;
    }
    if (s === current) return;
    current = s;
    changes += 1;
    listeners.forEach((fn) => fn());
  },
  /** Pad de page, puce LIVE : la section, ou la fermeture si c'est deja elle. */
  toggle(s: SectionId): void {
    section.set(current === s ? null : s);
  },
  subscribe(fn: () => void): () => void {
    listeners.add(fn);
    return () => {
      listeners.delete(fn);
    };
  },
  get changes(): number {
    return changes;
  },
};
