/**
 * En-tete fin (2026-10-01, desktop seulement) : le logo Maudite Machine a
 * gauche (retour a la vue d'arrivee : sections et capot fermes, vue
 * recentree), le bouton MENU a droite (2026-10-04, Mika : "le menu desktop
 * aussi plus beau comme le mobile") : il ouvre le menu plein ecran,
 * ui/MenuSheet.tsx, le meme qu'au telephone, a l'echelle d'un ecran. Chaque
 * page actionne le bouton de la machine (actions.page, comme le pad, avec
 * la trace) ; GOODIES, MERCH et STUDIO ouvrent leur section (le capot,
 * avant le 2026-10-04). 52 px, transparent sur un degrade : la machine
 * reste le sujet. UNDO (2026-10-11, Mika : "un bouton UNDO juste a gauche de
 * MIDI") : la derniere etape de toutes les machines (state/undo.ts), Maj+clic
 * la refait ; au telephone, a cote du menu (ui/MobileHeader.tsx).
 */

import { FULL_DESKTOP, fullPluginUrl } from '../state/fullPlugins';
import React, { useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { closeSection, focusMachine, openSection, openToggle, resetView } from '../actions';
import type { Stage } from '../scene/renderer';
import { appearance } from '../state/appearance';
import { bassExplode, explode, voyExplode } from '../state/explode';
import { MACHINES, focus, VOYAGER, type Focus, type MachineId } from '../state/focus';
import { section } from '../state/section';
import { sectionFromPath } from '../state/sectionRoute';
import { UNDO_MACHINE_NAME, undo } from '../state/undo';
import { shareBeat } from '../state/share';
import { COARSE_QUERY, MOBILE_QUERY, PRESSKIT_ROUTE, type PageId } from '../theme';
import { MenuSheet } from './MenuSheet';
import { arrival, homeReturn } from '../state/arrival';
import { FaIcon } from './uiIcons';

export type HoodId = 'goodies' | 'merch' | 'studio';
export type PageLinkId = PageId | 'studio' | 'goodies';

/**
 * Les liens du menu (ui/MenuSheet.tsx). 2026-11-09, Mika : "au lieu de studio yé marqué MM-RYTM et MM-ARP dans le
 * menu ! avec des liens directs.. je veux pas voir studio" : l'entree Studio (la vue d'ensemble) laisse la place aux
 * deux machines. 2026-11-25 (Mika : "Goodies est trop petit dans le menu on le voit pas" ; "laisse MM-RYTM et MM-ARP
 * dans le menu mais cette fois pour les telechargements et les presentations") : MM-RYTM et MM-ARP ouvrent la page de
 * leur plugin (PluginPage.tsx) ; GOODIES (tout ce qui est gratuit, les machines a jouer comprises) passe en grand
 * titre, avec son badge FREE. Les machines a jouer : les pastilles RYTM / ARP / DECKS de l'en-tete et GOODIES.
 * 2026-11-28 (Mika : "faut reunir rytm arp et deckmix dans Studio !") : MM-RYTM et MM-ARP laissent la place a STUDIO
 * (Studio.tsx : les trois machines et les VST3 a telecharger) ; /vst3/ (les deux plugins) s'ouvre depuis STUDIO.
 */
/** Les liens du menu qui ouvrent une section (et pas une page de la machine, actions.page). */
export const isSectionLink = (id: PageLinkId): boolean => id === 'studio' || id === 'goodies';
export const PAGE_LINKS: readonly { id: PageLinkId; label: string; badge?: string }[] = [
  { id: 'tracks', label: 'Tracks' },
  { id: 'mixtapes', label: 'Mixtapes' },
  { id: 'studio', label: 'Studio' },
  { id: 'goodies', label: 'Goodies', badge: 'Free' },
  { id: 'shows', label: 'Shows' },
  { id: 'press', label: 'Press' },
  { id: 'contact', label: 'Contact' },
];

/** Une machine du menu : les sections fermees, la machine cadree. */
export function goMachine(m: MachineId): void {
  closeSection();
  focusMachine(m);
}

/**
 * Menu ouvert a l'arrivee sur le site (2026-11-02, Mika : "Quand on arrive sur le site je veux qu'on arrive avec le
 * menu deploye et la nous pouvons cliquer ensuite dans STUDIO apres mixtapes") : actif sur l'accueil sans section ni
 * parametre de machine/debug (?m=, ?face=, ?rytmv=, ?b=, ?beat=, ?open=, ?s=, ?debug=).
 */
export function initialMenuOpen(): boolean {
  if (typeof window === 'undefined') return false;
  // Retour a l'accueil apres l'arrivee (2026-12-14) : la machine directement, comme a la fin de l'arrivee
  if (homeReturn) return false;
  if (sectionFromPath(window.location.pathname) !== null) return false;
  if (PRESSKIT_ROUTE.re.test(window.location.pathname)) return false;
  const q = new URLSearchParams(window.location.search);
  for (const k of ['m', 'face', 'rytmv', 'b', 'beat', 'open', 's', 'debug']) {
    if (q.has(k)) return false;
  }
  return true;
}

/** Under the hood. Plus de Studio (2026-11-09, Mika : "enlève aussi les autres studio") : la section reste sur /studio. */
/**
 * Le menu et l'arrivee du site (2026-11-11, state/arrival.ts) : l'arrivee l'ouvre a son deuxieme tableau et le referme
 * quand le MM-RYTM arrive ; un geste de la personne sur le menu pendant ce tableau (une page choisie, MENU, CLOSE, le
 * logo) finit l'arrivee. Rend le setMenu a utiliser a la place du brut : il previent l'arrivee.
 */
export function useArrivalMenu(setMenuRaw: React.Dispatch<React.SetStateAction<boolean>>): (v: boolean | ((m: boolean) => boolean)) => void {
  const phase = useSyncExternalStore(arrival.subscribe, arrival.get, arrival.get);
  useEffect(() => {
    if (phase === 'menu') setMenuRaw(true);
    else if (phase === 'machine' || phase === 'logo') setMenuRaw(false);
  }, [phase, setMenuRaw]);
  return useCallback(
    (v) => {
      // Un geste sur le menu pendant l'arrivee : elle s'arrete la, le site reprend la main
      if (arrival.active()) arrival.set('done');
      setMenuRaw(v);
    },
    [setMenuRaw]
  );
}

// GOODIES a quitte les pastilles (2026-11-25) : c'est un grand titre du menu et un bouton de l'en-tete
export const HOOD_LINKS: readonly { id: HoodId; label: string }[] = [
  { id: 'merch', label: 'Merch' },
];

/**
 * Le logo : retour a la vue d'arrivee (sections et capots fermes, vue
 * recentree) ; deux machines : la vue d'ensemble sur desktop, la 808 au
 * telephone.
 */
export function goHome(stage: Stage | null): void {
  closeSection();
  if (explode.get() === 'open') openToggle(stage, 'mm808');
  if (voyExplode.get() === 'open') openToggle(stage, 'voy');
  if (bassExplode.get() === 'open') openToggle(stage, 'bass');
  resetView(stage);
  if (VOYAGER) focus.set(window.matchMedia(MOBILE_QUERY).matches ? 'mm808' : 'all');
}

/**
 * GOODIES, MERCH, STUDIO : leur section, comme les autres pages. Leurs puces
 * ont quitte les cartes le 2026-10-04 (Mika : "a la place des liens de
 * mauditemachine qui sont deja dans le header, un systeme de Tweaks") :
 * plus de capot a ouvrir d'abord.
 */
export function openHood(id: HoodId, _stage: Stage | null): void {
  if (section.get() === id) closeSection();
  else openSection(id);
}

interface Props {
  getStage: () => Stage | null;
}

/**
 * GOODIES dans l'en-tete (2026-11-25, Mika : "que ce bouton soit quand meme un peu plus voyant") : jaune, le cadeau et
 * le badge FREE ; au telephone (compact), le cadeau seul dans une pastille jaune. Ferme le menu, ouvre GOODIES.
 */
export const GoodiesButton: React.FC<{ compact?: boolean; onPick?: () => void }> = ({ compact = false, onPick }) => {
  const opened = useSyncExternalStore(section.subscribe, section.get, section.get);
  return (
    <button
      type="button"
      className={compact ? 'v4-goodies-btn v4-goodies-btn--compact' : 'v4-goodies-btn'}
      data-active={opened === 'goodies' ? '1' : '0'}
      aria-controls="v4-section-goodies"
      aria-expanded={opened === 'goodies'}
      aria-label="Goodies: machines to play online, wallpapers and covers"
      data-press-button=""
      onClick={() => {
        onPick?.();
        openSection('goodies');
      }}
    >
      <FaIcon name="fa-solid fa-gift" className="v4-goodies-ico" />
      {!compact && (
        <>
          <span className="v4-goodies-word">Goodies</span>
          <span className="v4-goodies-badge">Free</span>
        </>
      )}
    </button>
  );
};

/**
 * VST3 dans l'en-tete (2026-11-28, Mika : "mettre dans le header pour le telecharger" ; "en mobile ... la possibilite
 * d'avoir la page pour voir c'est quoi les full plugin a telecharger en vst3") : ouvre /vst3/, les deux full plugins et
 * leur DOWNLOAD VST3 (STUDIO jusqu'au 2026-12-26, devenu la page de Sonaa Studio). Au telephone (compact) : le mot VST3 seul.
 */
export const VstButton: React.FC<{ compact?: boolean; onPick?: () => void }> = ({ compact = false, onPick }) => {
  const opened = useSyncExternalStore(section.subscribe, section.get, section.get);
  return (
    <button
      type="button"
      className={compact ? 'v4-vst-btn v4-vst-btn--compact' : 'v4-vst-btn'}
      data-active={opened === 'vst3' ? '1' : '0'}
      aria-label="The full plugins MM-RYTM and MM-ARP: download the VST3, free"
      data-press-button=""
      onClick={() => {
        onPick?.();
        openSection('vst3');
      }}
    >
      {!compact && <FaIcon name="fa-solid fa-download" className="v4-vst-ico" />}
      <span className="v4-vst-word">{compact ? 'VST3' : 'Download VST3'}</span>
    </button>
  );
};

/** Cmd sur un Mac (et l'iPad au clavier), Ctrl ailleurs : le titre du bouton UNDO. */
const MOD = typeof navigator !== 'undefined' && /Mac|iPhone|iPad|iPod/i.test(navigator.platform || navigator.userAgent) ? 'Cmd' : 'Ctrl';

/**
 * UNDO (2026-10-11) : la fleche qui revient et le mot (seule la fleche au telephone, compact). Rien a defaire : le
 * bouton s'eteint (aria-disabled, il reste au clavier) ; Maj+clic : REDO.
 */
export const UndoButton: React.FC<{ compact?: boolean }> = ({ compact = false }) => {
  const v = useSyncExternalStore(undo.subscribe, undo.get, undo.get);
  const can = v.undo > 0;
  const who = v.next ? UNDO_MACHINE_NAME[v.next] : null;
  return (
    <button
      type="button"
      className="v4-undo-btn"
      data-compact={compact ? '1' : '0'}
      data-can={can ? '1' : '0'}
      aria-disabled={!can}
      aria-label={who ? `Undo the last change on the ${who}` : 'Undo: nothing to undo yet'}
      title={`Undo (${MOD}+Z)\nRedo: Shift+${MOD}+Z`}
      onClick={(e) => {
        // Un clic de souris ne garde pas le focus : Espace reste RUN
        if (e.detail > 0) e.currentTarget.blur();
        if (e.shiftKey) undo.redo();
        else if (can) undo.undo();
      }}
    >
      <svg className="v4-undo-icon" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false">
        <path d="M5.5 3.5L2.5 6.5l3 3" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" />
        <path d="M2.8 6.5H10a3.5 3.5 0 0 1 0 7H7" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" />
      </svg>
      {!compact && <span aria-hidden="true">UNDO</span>}
    </button>
  );
};

/**
 * SHARE (2026-10-21, audit SEO IMP2, state/share.ts) : le beat du MM-RYTM en lien. Dans l'en-tete, a cote de UNDO, la
 * meme pastille : une action de tout le studio (le beat joue quelle que soit la machine cadree), a portee de pouce au
 * telephone (la fleche seule, comme UNDO). Au telephone, la feuille de partage du systeme ; ailleurs, le lien copie.
 * L'ecran du MM-RYTM le dit (LINK COPIED) et le bouton aussi, un instant (COPIED, SHARED), pour qui regarde une autre
 * machine.
 */
export const ShareButton: React.FC<{ compact?: boolean }> = ({ compact = false }) => {
  const [done, setDone] = useState<'' | 'copied' | 'shared'>('');
  const timer = useRef(0);
  useEffect(() => () => window.clearTimeout(timer.current), []);
  const word = done === 'copied' ? 'COPIED' : done === 'shared' ? 'SHARED' : 'SHARE';
  return (
    <button
      type="button"
      className="v4-undo-btn v4-share-btn"
      data-compact={compact ? '1' : '0'}
      data-can="1"
      data-done={done || undefined}
      aria-label={done === 'copied' ? 'Link of your beat copied' : done === 'shared' ? 'Beat shared' : 'Share your MM-RYTM beat as a link'}
      title="Share your beat: a link that opens it on MM-RYTM"
      onClick={(e) => {
        if (e.detail > 0) e.currentTarget.blur();
        void shareBeat(window.matchMedia(COARSE_QUERY).matches).then((r) => {
          if (r !== 'copied' && r !== 'shared') return;
          setDone(r);
          window.clearTimeout(timer.current);
          timer.current = window.setTimeout(() => setDone(''), 2200);
        });
      }}
    >
      <svg className="v4-undo-icon" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true" focusable="false">
        <path d="M8 10.2V2.6M5 5.4L8 2.4l3 3" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" />
        <path d="M5.2 7.6H4.1a1.3 1.3 0 0 0-1.3 1.3v4.2a1.3 1.3 0 0 0 1.3 1.3h7.8a1.3 1.3 0 0 0 1.3-1.3V8.9a1.3 1.3 0 0 0-1.3-1.3h-1.1" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" />
      </svg>
      {!compact && <span aria-hidden="true">{word}</span>}
    </button>
  );
};

/**
 * Les machines en haut a droite (2026-10-05, Mika : "voir les machines en
 * haut a droite pour les selectionner rapidement") : ALL (la vue d'ensemble)
 * puis chaque machine, dans l'ordre de la scene ; celle qu'on utilise est
 * allumee. Un clic y va (le voyage dure 450 ms).
 */
const SHORT: Record<MachineId, { label: string; aria: string }> = {
  mm808: { label: 'RYTM', aria: 'MM-RYTM drum machine' },
  voy: { label: 'ARP', aria: 'MM-ARP synthesizer' },
  bass: { label: 'BASS', aria: 'MM-BASS bassline generator' },
  dj: { label: 'DECKS', aria: 'MM-DECKS DJ decks and mixer' },
};

const HeaderMachines: React.FC<{ onPick?: () => void }> = ({ onPick }) => {
  const f = useSyncExternalStore(focus.subscribe, focus.get, focus.get);
  // Plus de bouton STUDIO (2026-11-09, Mika) : la vue d'ensemble reste au logo et aux fleches
  const items: readonly { id: Focus; label: string; aria: string }[] = MACHINES.map((id) => ({ id, ...SHORT[id] }));
  return (
    <nav className="v4-hmachines" aria-label="Machines">
      {items.map((it) => (
        <button
          key={it.id}
          type="button"
          className="v4-hmachines-btn"
          data-all={it.id === 'all' ? '1' : '0'}
          aria-pressed={f === it.id}
          aria-label={it.aria}
          onClick={() => {
            onPick?.();
            // Sur ordi, la machine est le full plugin (2026-11-28, state/fullPlugins.ts)
            if (FULL_DESKTOP && it.id !== 'all') window.location.assign(fullPluginUrl(it.id));
            else focusMachine(it.id);
          }}
        >
          {it.label}
        </button>
      ))}
    </nav>
  );
};

export const Header: React.FC<Props> = ({ getStage }) => {
  const [menu, setMenuRaw] = useState(() => initialMenuOpen() && !arrival.active());
  const setMenu = useArrivalMenu(setMenuRaw);
  const look = useSyncExternalStore(appearance.subscribe, appearance.get, appearance.get);
  const btnRef = useRef<HTMLButtonElement>(null);

  const close = useCallback(
    (refocus: boolean): void => {
      setMenu(false);
      if (refocus) btnRef.current?.focus({ preventScroll: true });
    },
    [setMenu]
  );

  const onHome = (e: React.MouseEvent): void => {
    e.preventDefault();
    setMenu(false);
    goHome(getStage());
  };

  return (
    <>
      <header className="v4-header" data-menu={menu ? '1' : '0'}>
        <a className="v4-logo" href="/" aria-label="Maudite Machine, back to the machine" onClick={onHome}>
          <span className="v4-logotype" aria-hidden="true" />
          <img src={look === 'light' ? '/logo/mauditemachine-logo-ink.svg' : '/logo/mauditemachine-logo-gold.svg'} alt="Maudite Machine" width={118} height={26} />
        </a>
        <div className="v4-header-end">
        <ShareButton />
        <UndoButton />
        {VOYAGER && <HeaderMachines onPick={() => setMenu(false)} />}
        <VstButton onPick={() => setMenu(false)} />
        <GoodiesButton onPick={() => setMenu(false)} />
        <button
          ref={btnRef}
          type="button"
          className="v4-menu-btn"
          data-open={menu ? '1' : '0'}
          aria-expanded={menu}
          aria-controls="v4-mmenu"
          aria-label={menu ? 'Close the menu' : 'Open the menu'}
          data-press-button=""
          onClick={() => setMenu((m) => !m)}
        >
          <span className="v4-menu-word" aria-hidden="true">
            {menu ? 'Close' : 'Menu'}
          </span>
          <span className="v4-burger-bars" aria-hidden="true">
            <i />
            <i />
            <i />
          </span>
        </button>
        </div>
      </header>
      <MenuSheet getStage={getStage} open={menu} onClose={close} variant="desk" />
    </>
  );
};

export default Header;
