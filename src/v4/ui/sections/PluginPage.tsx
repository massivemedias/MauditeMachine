/**
 * La page des plugins, /vst3/ (2026-12-01, Mika : "une seule page details pour les deux plugins" ; avant, /mm-rytm/ et
 * /mm-arp/ depuis le 2026-11-25, devenues des redirections vers celle-ci) : MM-RYTM et MM-ARP sur la meme page.
 *
 * En haut, un seul DOWNLOAD VST3 orange (/download/, les deux plugins, Ko-fi facultatif), qui reste visible
 * au defilement ; puis chaque plugin : son image, ce qu'il fait ; enfin le formulaire courriel (VstDownload).
 * Plus de "Play the full plugin" (2026-12-01, Mika : "par defaut en desktop ca doit jouer le full plugin donc on doit
 * meme pas voir le bouton!") : sur ordi, la machine du site est deja le full plugin (state/fullPlugins.ts).
 * Le texte lisible sans JavaScript (et par Google) : scripts/prerender-seo.mjs, les memes listes (src/data/vstPages.json).
 */

import React, { useEffect, useState } from 'react';
import type { MachineId } from '../../state/focus';
import { track } from '../../state/analytics';
import { DownloadMark, SectionFrame, tabOf, type SectionProps } from './common';
import { VstDownload, loadConfig, type VstPlugin } from './VstDownload';
import PAGES from '../../../data/vstPages.json';

export interface VstPage {
  plugin: string;
  name: string;
  machine: MachineId;
  image: string;
  alt: string;
  lead: string;
  features: readonly string[];
}

/** Les deux plugins, dans l'ordre de la page ; scripts/prerender-seo.mjs les lit aussi. */
export const VST_PAGES = (PAGES as unknown as { plugins: readonly VstPage[] }).plugins;

export const PluginPage: React.FC<SectionProps> = ({ active, focusable }) => {
  const [seen, setSeen] = useState(active);
  if (active && !seen) setSeen(true);
  const tab = tabOf(focusable);
  const [info, setInfo] = useState<readonly VstPlugin[]>([]);

  useEffect(() => {
    if (!seen) return;
    let alive = true;
    void loadConfig().then((c) => {
      if (alive) setInfo(c?.plugins ?? []);
    });
    return () => {
      alive = false;
    };
  }, [seen]);

  return (
    <SectionFrame id="vst3" active={active}>
      <div className="v4-plug-actions v4-studio-top">
        <a className="v4-plug-btn v4-plug-btn--main" href={PAGES.download} tabIndex={tab} onClick={() => track('vst_studio_download', { plugin: 'all', place: 'details' })}>
          <DownloadMark />
          <span>&nbsp;Download VST3</span>
        </a>
      </div>
      {VST_PAGES.map((page) => {
        const platforms = info.find((p) => p.id === page.plugin)?.platforms ?? ['macOS', 'Windows'];
        return (
          <div key={page.plugin} className="v4-plug-one">
            <p className="v4-plug-kicker">Free VST3 plugin · {platforms.join(' · ')}</p>
            <h3 className="v4-studio-name">{page.name}</h3>
            <span className="v4-plug-shot">{seen && <img src={page.image} alt={page.alt} width={1200} height={750} loading="lazy" decoding="async" />}</span>
            <p className="v4-sec-text v4-plug-lead">{page.lead}</p>
            <ul className="v4-plug-features">
              {page.features.map((f) => (
                <li key={f}>{f}</li>
              ))}
            </ul>
          </div>
        );
      })}
      <h3 className="v4-sec-sub">Get them by email</h3>
      <VstDownload seen={seen} tab={tab} only="both" />
    </SectionFrame>
  );
};

export default PluginPage;
