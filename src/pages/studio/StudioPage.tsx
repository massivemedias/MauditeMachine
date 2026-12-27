/**
 * /studio/ : Sonaa Studio (2026-12-26, Mika : "dans mon site a la place du contenu qu'il y a dans Studio je voudrais que
 * tu mettes toute les infos de Sonaa Studio, que c'est moi qui l'ai cree et que c'est disponible le 2 Janvier 2027 ...
 * faire une belle page pour montrer mais rester dans le design Maudite Machine avec des liens biensur pour les infos et
 * aussi pour s'abonne a l'infolettre"). Page a part, coquille SiteShell, sans three, sur toutes les tailles.
 *
 * Textes et listes : src/data/sonaaStudio.json, lus aussi par scripts/prerender-seo.mjs. Images : les captures du
 * logiciel publiees sur sonaa.ca, public/images/sonaa-studio/. MM-RYTM et MM-ARP gardent /vst3/ et /download/.
 */

import React, { useEffect, useId, useRef, useState } from 'react';
import DATA from '../../data/sonaaStudio.json';
import { track } from '../../v4/state/analytics';
import { SiteShell } from '../site/SiteShell';
import { CONSENT, PRIVACY_URL, subscribe, type Answer } from './newsletter';
import './studio.css';

const IMG = '/images/sonaa-studio';
const NEWS = 'newsletter';

/** Les jours avant la sortie, comptes a Montreal comme sur sonaa.ca ; zero ou moins une fois le jour venu. */
const daysLeft = (): number => {
  const today = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Toronto', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date());
  return Math.round((Date.parse(DATA.releaseDate) - Date.parse(today)) / 86_400_000);
};

/** Un lien : nouvel onglet s'il sort du site. */
const Go: React.FC<{ href: string; className?: string; children: React.ReactNode }> = ({ href, className, children }) =>
  href.startsWith('http') ? (
    <a href={href} className={className} target="_blank" rel="noopener">
      {children}
    </a>
  ) : (
    <a href={href} className={className}>
      {children}
    </a>
  );

/** Les trois vues du logiciel : un nom, une capture. */
const Views: React.FC = () => {
  const [at, setAt] = useState(0);
  const v = DATA.views[at];
  return (
    <section className="mst-views" aria-label="The three main views">
      <picture>
        <source media="(max-width: 640px)" srcSet={`${IMG}/${v.id}-phone.webp`} width={1080} height={1200} />
        <img src={`${IMG}/${v.id}.webp`} alt={v.alt} width={2160} height={1350} decoding="async" />
      </picture>
      <ul>
        {DATA.views.map((x, i) => (
          <li key={x.id}>
            <button type="button" aria-pressed={i === at} onClick={() => setAt(i)}>
              <span className="mst-view-name">{x.name}</span>
              <span className="mst-view-text">{x.text}</span>
            </button>
          </li>
        ))}
      </ul>
    </section>
  );
};

/** L'affiche : les 46 noms, et la face de celui qu'on montre. */
const LineUp: React.FC = () => {
  const all = DATA.families.flatMap((f) => f.plugins);
  const [slug, setSlug] = useState(all[0].slug);
  const p = all.find((x) => x.slug === slug) ?? all[0];
  const box = useRef<HTMLElement>(null);
  // Sur ordi, les faces se chargent quand l'affiche approche : passer d'un nom a l'autre ne montre jamais de vide
  useEffect(() => {
    const el = box.current;
    if (!el || !window.matchMedia('(hover: hover) and (min-width: 900px)').matches) return undefined;
    const watch = new IntersectionObserver(
      ([e]) => {
        if (!e?.isIntersecting) return;
        watch.disconnect();
        for (const x of all) new Image().src = `${IMG}/plugins/${x.slug}.webp`;
      },
      { rootMargin: '600px 0px' },
    );
    watch.observe(el);
    return () => watch.disconnect();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  return (
    <section className="mst-line" aria-labelledby="mst-line-t" ref={box}>
      <h2 className="mst-h2" id="mst-line-t">
        The line-up
      </h2>
      <p className="mst-line-lead">All {all.length} instruments and effects. Pick a name to see it.</p>
      <div className="mst-face" aria-live="polite">
        <p>
          <strong>{p.name}</strong> {p.text}
        </p>
        <img key={p.slug} src={`${IMG}/plugins/${p.slug}.webp`} alt={`${p.name}, in Sonaa Studio`} width={p.w} height={281} loading="lazy" decoding="async" />
      </div>
      <dl className="mst-names">
        {DATA.families.map((f) => (
          <div key={f.name}>
            <dt>{f.name}</dt>
            <dd>
              <ul>
                {f.plugins.map((x) => (
                  <li key={x.slug}>
                    <button
                      type="button"
                      aria-pressed={x.slug === slug}
                      onClick={() => setSlug(x.slug)}
                      onPointerEnter={(e) => {
                        if (e.pointerType === 'mouse') setSlug(x.slug);
                      }}
                    >
                      {x.name}
                    </button>
                  </li>
                ))}
              </ul>
            </dd>
          </div>
        ))}
      </dl>
    </section>
  );
};

type Step = 'typing' | 'sending' | Answer;

const Newsletter: React.FC<{ before: boolean }> = ({ before }) => {
  const id = useId();
  const [address, setAddress] = useState('');
  const [trap, setTrap] = useState('');
  const [step, setStep] = useState<Step>('typing');
  const send = async (e: React.FormEvent): Promise<void> => {
    e.preventDefault();
    if (step === 'sending') return;
    // Un champ que personne ne voit : seul un robot le remplit
    if (trap) {
      setStep('done');
      return;
    }
    setStep('sending');
    const answer = await subscribe(address);
    setStep(answer);
    if (answer === 'done') track('newsletter_subscribe', { list: 'sonaa_studio' });
  };
  const wrong = step === 'address' ? 'This address looks incomplete.' : step === 'failed' ? 'Your address was not saved. Try again in a moment, or write to bonjour@sonaa.ca.' : null;
  return (
    <section className="mst-news" id={NEWS} aria-labelledby="mst-news-t">
      <h2 className="mst-h2" id="mst-news-t">
        {step === 'done' ? 'Subscribed' : 'Get the newsletter'}
      </h2>
      {step === 'done' ? (
        <p className="mst-news-text" role="status">
          {before ? `On January 2, an email goes out to ${address.trim()}.` : `The next email goes out to ${address.trim()}.`}
        </p>
      ) : (
        <div>
          <p className="mst-news-text">
            {before ? 'The link to the free beta lands in your inbox on January 2, 2027. After that, you get news about Sonaa Studio.' : 'You get news about Sonaa Studio and the link to the free beta.'}
          </p>
          <form onSubmit={(e) => void send(e)} noValidate>
            <label htmlFor={`${id}-a`}>Your email address</label>
            <div className="mst-field">
              <input
                id={`${id}-a`}
                type="email"
                name="email"
                autoComplete="email"
                inputMode="email"
                maxLength={254}
                value={address}
                aria-invalid={step === 'address' || undefined}
                aria-describedby={`${id}-w ${id}-c`}
                onChange={(e) => {
                  setAddress(e.target.value);
                  if (wrong) setStep('typing');
                }}
              />
              <button type="submit" disabled={step === 'sending'}>
                {step === 'sending' ? 'One moment' : 'Subscribe'}
              </button>
            </div>
            <input className="mst-trap" name="site" tabIndex={-1} autoComplete="off" aria-hidden="true" value={trap} onChange={(e) => setTrap(e.target.value)} />
            <p id={`${id}-w`} className="mst-wrong" role="alert">
              {wrong}
            </p>
            <p id={`${id}-c`} className="mst-consent">
              {CONSENT}{' '}
              <a href={PRIVACY_URL} target="_blank" rel="noopener">
                Privacy
              </a>
            </p>
          </form>
        </div>
      )}
    </section>
  );
};

/** Du bouton du haut au champ : on arrive dedans, pret a ecrire. */
const toNews = (e: React.MouseEvent): void => {
  const el = document.getElementById(NEWS);
  if (!el) return;
  e.preventDefault();
  const calm = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  el.scrollIntoView({ behavior: calm ? 'auto' : 'smooth', block: 'center' });
  el.querySelector<HTMLInputElement>('input[type="email"]')?.focus({ preventScroll: true });
};

const StudioPage: React.FC = () => {
  const days = daysLeft();
  // /studio/#newsletter : la page arrive apres l'adresse, le navigateur n'a rien trouve
  useEffect(() => {
    if (window.location.hash === `#${NEWS}`) document.getElementById(NEWS)?.scrollIntoView({ block: 'center' });
  }, []);
  return (
    <SiteShell current="/studio/">
      <div className="mst-top">
        <h1>
          <span className="mst-logo" role="img" aria-label={DATA.name} />
          <span className="mst-by">
            Created by <img src="/logo/mauditemachine-logo-gold.svg" alt="Maudite Machine" width={196} height={43} />
          </span>
        </h1>
        <div className="mst-when">
          <p className="mst-date">
            <time dateTime={DATA.releaseDate}>{DATA.date}</time>
          </p>
          <p className="mst-state">
            {DATA.state}
            {days > 0 && <span>{days === 1 ? 'Tomorrow' : `In ${days} days`}</span>}
          </p>
          <p className="mst-lead">{DATA.lead}</p>
          <div className="mst-go">
            <a className="mms-btn" href={`#${NEWS}`} onClick={toNews}>
              Get the newsletter
            </a>
            <Go href={DATA.links[0].href} className="mst-more">
              More on sonaa.ca
            </Go>
          </div>
        </div>
      </div>

      <Views />

      <div className="mst-about">
        <p>{DATA.about[0]}</p>
        <p>{DATA.about[1]}</p>
      </div>

      {DATA.chapters.map((c) => (
        <section key={c.id} className="mst-chap" aria-labelledby={`mst-${c.id}`}>
          <div>
            <h2 className="mst-h2" id={`mst-${c.id}`}>
              {c.name}
            </h2>
            <p>{c.text}</p>
          </div>
          <span className="mst-shot">
            <img src={`${IMG}/${c.image}.webp`} alt={c.alt} width={c.w} height={c.h} loading="lazy" decoding="async" />
          </span>
        </section>
      ))}

      <LineUp />

      <section className="mst-box" aria-labelledby="mst-box-t">
        <h2 className="mst-h2" id="mst-box-t">
          In the box
        </h2>
        <dl>
          {DATA.box.map(([k, v]) => (
            <div key={k}>
              <dt>{k}</dt>
              <dd>{v}</dd>
            </div>
          ))}
        </dl>
      </section>

      <Newsletter before={days > 0} />

      <nav className="mst-links" aria-label="More">
        <ul>
          {DATA.links.map((l) => (
            <li key={l.href}>
              <Go href={l.href}>
                <strong>{l.label}</strong>
                <span>{l.text}</span>
              </Go>
            </li>
          ))}
        </ul>
        <p>{DATA.legal}</p>
      </nav>
    </SiteShell>
  );
};

export default StudioPage;
