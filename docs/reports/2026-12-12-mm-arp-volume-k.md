# 2026-12-12 : MM-ARP, le VST3 suit le -1.43 dB du site

Demande de Mika : "Oui baisse le VST3" (pour debloquer la publication de la v56).

## 1. Ce qui a ete fait

- plugin/mm-arp/dsp/ArpFx.cpp (+ ArpFx.h) : VOLUME_K 0.66 -> 0.56, comme src/v4/audio/synth.ts depuis 1d48f4df.
- plugin/mm-arp/tests/voyager-ref.mjs, scripts/arp-bench.mjs : VOLUME_K lu dans synth.ts.
- plugin/mm-arp/tests/echo_test.cpp : empreintes de l'ancienne chaine reprises a 0.56.
- src/v4/plugin/webLevel.ts : ARP +7.13 dB (au lieu de +5.7) pour garder /mm-arp/play/ au meme niveau.
- contexte.md (sections 1 et 6), journal du plugin, src/v4/firmware.json (stamp).

## 2. Decisions prises et pourquoi

- Le VST3 suit le site : regle du projet (moteur CLASSIC au bit pres du site), et seul moyen de remettre le banc au
  vert sans toucher au choix de l'autre session pour le site.
- Les bancs lisent VOLUME_K dans synth.ts au lieu d'une recopie : le prochain changement casse un seul endroit
  (ArpFx.cpp), visible tout de suite.
- Empreintes figees : reprises seulement apres avoir verifie qu'a 0.66 le code redonne les anciennes au bit pres.

## 3. Ce qui reste a faire / points en suspens

- Mika : reinstaller MM-ARP une fois le BUILD.txt de mm-arp-latest verifie (commit de main), puis essayer la v56 dans
  Ableton (double clic, attente de 300 ms, navigateur) ; dans Ableton l'ARP sort 1.43 dB moins fort.
- Plugin public a relancer pour donner la v56 au public.

## 4. Commandes utiles ajoutees

- Aucune.
