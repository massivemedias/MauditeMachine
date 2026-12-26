/**
 * L'infolettre de Sonaa Studio (2026-12-26, Mika : "et aussi pour s'abonne a l'infolettre") : la meme liste que la page
 * Studio de sonaa.ca. L'adresse part a la fonction prevenir_studio du projet Supabase de sonaa.ca (depot
 * massivemedias/sonaa, supabase/migrations/20261226060000_prevenir_studio.sql) ; personne ne peut lire la liste d'ici.
 * Mika la voit dans l'admin de sonaa.ca, onglet Liste du Studio, et chaque envoi porte son lien de desabonnement.
 */

const URL = 'https://pqgapyfqkjzvwkulxnhv.supabase.co/rest/v1/rpc/prevenir_studio';
/** La cle publique du projet, faite pour etre dans une page (elle est deja dans celle de sonaa.ca). */
const PUBLIC_KEY = 'sb_publishable_y7NY3g6pZgJYRnX5fPbNXA_VlzRJpVn';

/**
 * La version de la phrase d'accord (CONSENT), gardee avec chaque adresse : la loi demande de savoir a quoi chacun a dit
 * oui. Changer la phrase, c'est changer cette version (40 caracteres au plus).
 */
const CONSENT_VERSION = '2026-12-26-mauditemachine';
export const CONSENT =
  'By subscribing, you agree to receive the release announcement and Sonaa Studio news by email, sent by SONAA (bonjour@sonaa.ca). Every email has its own unsubscribe link.';
export const PRIVACY_URL = 'https://sonaa.ca/confidentialite/';

export type Answer = 'done' | 'address' | 'failed';

const ADDRESS = /^[^@\s]+@[^@\s]+\.[^@\s.]{2,}$/;

export async function subscribe(raw: string): Promise<Answer> {
  const adresse = raw.trim();
  if (!ADDRESS.test(adresse) || adresse.length > 254) return 'address';
  try {
    const res = await fetch(URL, {
      method: 'POST',
      headers: { apikey: PUBLIC_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ adresse, la_langue: 'en', l_accord: CONSENT_VERSION }),
    });
    if (res.ok) return 'done';
    // 23514 : la base refuse la forme de l'adresse
    const err = (await res.json().catch(() => null)) as { code?: string } | null;
    return err?.code === '23514' ? 'address' : 'failed';
  } catch {
    return 'failed';
  }
}
