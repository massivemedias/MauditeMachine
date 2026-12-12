/**
 * Le niveau de sortie des plugins du site (/mm-rytm/play/, /mm-arp/play/), 30 nov 2026, Mika : "rytm et arp doivent
 * sortir tous deux a -3db sur le site, actuellement arp sort moins fort que rytm".
 *
 * Les deux moteurs sont ceux des VST3 (master a 0 dB) : leur son ne change pas, un gain fixe s'ajoute seulement entre le
 * moteur et les enceintes du navigateur. Les VST3 ne sont pas touches.
 *
 * Mesure (scripts/plugin-level.mjs, .github/workflows/plugin-level.yml : Chromium muet, etat d'un nouveau visiteur, RUN,
 * 16 s ; MM-ARP avec quatre pads, le patch par defaut) avant ce gain :
 *   MM-RYTM : crete -4.72 dBFS, -17.0 LUFS
 *   MM-ARP  : crete -8.46 dBFS, -20.8 LUFS
 * Cible : -3 dBFS en crete pour les deux (la sonie tombe alors a ~-15.3 LUFS pour les deux).
 */
// Apres (meme banc, plusieurs prises) : MM-RYTM -3.00 dBFS / -15.0 LUFS a chaque prise. MM-ARP : la crete bouge de
// -2.7 a -4.3 dBFS d'une prise a l'autre (DRIFT, graine du hasard, arpege), la sonie reste a -15.7 LUFS ; 5.7 dB met
// sa crete moyenne vers -3 et sa sonie a ~-15.3 LUFS, au niveau du RYTM.
// 2026-12-11 (Mika : "Oui baisse le VST3") : le moteur du MM-ARP suit le site a VOLUME_K 0.56 (synth.ts, -1.43 dB) ;
// 5.7 + 1.43 = 7.13 garde /mm-arp/play/ au meme niveau qu'avant (crete vers -3 dBFS).
export const WEB_LEVEL_DB = { rytm: 1.72, arp: 7.13 } as const;

/** Le moteur vers la sortie, par son gain de niveau. */
export function connectAtLevel(c: BaseAudioContext, node: AudioNode, kind: keyof typeof WEB_LEVEL_DB): GainNode {
  const g = c.createGain();
  g.gain.value = Math.pow(10, WEB_LEVEL_DB[kind] / 20);
  node.connect(g);
  g.connect(c.destination);
  return g;
}
