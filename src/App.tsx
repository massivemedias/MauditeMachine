import React, { Suspense, useEffect, useRef } from 'react';
import { BrowserRouter as Router, Routes, Route, Navigate, useLocation } from 'react-router-dom';
import { AppProvider } from './context/AppContext';
import NotFoundPage from './pages/NotFoundPage';
// 2026-10-11 (poids du chunk d'entree) : le Layout et l'accueil de la v1 et la barriere admin en lazy ;
// AdminGate tirait adminApi, donc le client Sanity, dans le chunk d'entree de toutes les pages
const Layout = React.lazy(() => import('./components/Layout'));
const HomePage = React.lazy(() => import('./pages/HomePage'));
const AdminGate = React.lazy(() => import('./components/ui/AdminGate'));

// Pages v1 (archivees sous /v1) : lazy load pour code-splitting
const AboutPage = React.lazy(() => import('./pages/AboutPage'));
const ShowsPage = React.lazy(() => import('./pages/ShowsPage'));
const MerchPage = React.lazy(() => import('./pages/MerchPage'));
const GoodiesPage = React.lazy(() => import('./pages/GoodiesPage'));
const TechRiderPage = React.lazy(() => import('./pages/TechRiderPage'));
const ContactPage = React.lazy(() => import('./pages/ContactPage'));
const AdminRadarPage = React.lazy(() => import('./pages/AdminRadarPage'));
// La v2 (site principal de 2026-08 a 2026-09) : archivee sous /v2
const V2App = React.lazy(() => import('./v2/V2App'));
const V2RadarPage = React.lazy(() => import('./v2/pages/RadarPage'));
const V2TechRiderPage = React.lazy(() => import('./v2/pages/TechRiderPage'));
// Experiment v3 : Acid Line, hors sitemap (chunk lazy, v1 et v2 n'en chargent rien)
const V3App = React.lazy(() => import('./v3/V3App'));
// Le site principal depuis 2026-09-30 : la machine MM-808 (chunk lazy)
const V4App = React.lazy(() => import('./v4/index'));
// Panneau admin local (shell sidebar : dashboard, contenu, medias, publier)
const AdminApp = React.lazy(() => import('./admin/AdminApp'));
// 2026-12-10 : le panneau /admin (connexion obligatoire, un seul compte, ecriture par la fonction Supabase mm-admin)
const AdminPanel = React.lazy(() => import('./admin/panel/Panel'));
const isLocalHost = () => typeof window !== 'undefined' && /^(localhost|127\.0\.0\.1)$/.test(window.location.hostname);
// Page cachee : inventaire complet des plugins et synthes studio de Mika (chunk lazy)
const PluginsPage = React.lazy(() => import('./pages/PluginsPage'));
// Le plugin MM-RYTM en entier dans le navigateur (2026-11-25, /mm-rytm/play/, desktop) : la face du VST3, le moteur du VST3 en WebAssembly
const WebRytmPlugin = React.lazy(() => import('./v4/plugin/WebRytmPlugin'));
// Le plugin MM-ARP en entier dans le navigateur (2026-11-25, /mm-arp/play/, desktop) : la face du VST3, le moteur du VST3 en WebAssembly
const WebArpPlugin = React.lazy(() => import('./v4/plugin/WebArpPlugin'));

// La page des dates (2026-11-27, Mika : une page a part, hors de la machine) : chunk lazy, sans three
const ShowsStandalone = React.lazy(() => import('./pages/shows/ShowsPage'));
// GOODIES aussi (2026-11-27, Mika : "je veux tout separer des machines")
const GoodiesStandalone = React.lazy(() => import('./pages/goodies/GoodiesPage'));
// Tracks et Mixtapes (2026-11-28, Mika : "une page dedie pour les track et mixtape") : page a part, sans three
const MusicStandalone = React.lazy(() => import('./pages/music/MusicPage'));
// PRESS (2026-12-02, Mika : "une page pleine page pour la presse") : page a part, sans three
const PressStandalone = React.lazy(() => import('./pages/press/PressPage'));
// /studio/ (2026-12-26) : Sonaa Studio, une page a part hors de la machine
const StudioStandalone = React.lazy(() => import('./pages/studio/StudioPage'));

// Admin panels : lazy load (panels internes, ~1750 lignes hors du chunk principal)
const Admin = React.lazy(() => import('./components/Admin'));

const lazyEl = (node: React.ReactNode) => <Suspense fallback={null}>{node}</Suspense>;

/**
 * 2026-10-04 (referencement, Mika : "Je veux que tu augmentes le referencement
 * aussi, c'est important.") : le texte statique de la page d'arrivee
 * (#seo-static, pose a cote de #root par scripts/prerender-seo.mjs) reste
 * apres le montage, pour Google qui indexe la page rendue. Une navigation
 * du routeur vers une autre page le retire : un lecteur d'ecran ne lit pas
 * le texte d'une page quittee. Les sections de la machine (pushState hors
 * routeur) ne le touchent pas.
 */
function StaticContentGuard() {
  const { pathname } = useLocation();
  const landing = useRef(pathname);
  useEffect(() => {
    if (pathname === '/plugins') {
      document.getElementById('seo-static')?.remove();
      document.getElementById('mm-boot')?.remove();
      return;
    }
    if (pathname === landing.current) return;
    document.getElementById('seo-static')?.remove();
    // 2026-10-21 (src/v4/state/boot.ts) : la coquille de demarrage de la machine ne reste pas sur une autre page
    document.getElementById('mm-boot')?.remove();
  }, [pathname]);
  return null;
}

export default function App() {
  return (
    <Router>
      <AppProvider>
        <StaticContentGuard />
        <Routes>
          {/* ============ Site principal : la machine MM-808 (v4) ============ */}
          <Route path="/" element={lazyEl(<V4App />)} />
          <Route path="/radar" element={lazyEl(<V2RadarPage />)} />
          <Route path="/techrider" element={lazyEl(<V2TechRiderPage />)} />
          {/* 2026-10-01 : la machine, et le press kit par-dessus (src/v4) */}
          <Route path="/presskit" element={lazyEl(<PressStandalone />)} />
          <Route path="/v3" element={lazyEl(<V3App />)} />
          {/* Compat : les liens /v4 deja partages menent a l'accueil */}
          <Route path="/v4" element={<Navigate to="/" replace />} />
          {/* La v2 archivee, navigable sous /v2 */}
          <Route path="/v2" element={lazyEl(<V2App />)} />
          {/* La page Archives (musee du site) a ete retiree : on ne laisse
              pas une page blanche aux liens deja partages ou indexes. */}
          <Route path="/archives" element={<Navigate to="/" replace />} />
          <Route path="/v2/radar" element={<Navigate to="/radar" replace />} />

          {/* 2026-10-02 (referencement) : chaque section de la machine a son
              adresse ; la machine s'ouvre sur elle (src/v4/state/sectionRoute.ts) */}
          <Route path="/tracks" element={lazyEl(<MusicStandalone />)} />
          {/* 2026-10-03 : une page par morceau (scripts/prerender-seo.mjs) ; la machine ouvre TRACKS */}
          <Route path="/tracks/:track" element={lazyEl(<MusicStandalone />)} />
          <Route path="/mixtapes" element={lazyEl(<MusicStandalone />)} />
          {/* 2026-11-27 : SHOWS est une page a part (src/pages/shows/ShowsPage.tsx), plus un panneau de la machine */}
          <Route path="/shows" element={lazyEl(<ShowsStandalone />)} />
          <Route path="/contact" element={lazyEl(<V4App />)} />
          <Route path="/goodies" element={lazyEl(<GoodiesStandalone />)} />
          <Route path="/merch" element={lazyEl(<V4App />)} />
          <Route path="/studio" element={lazyEl(<StudioStandalone />)} />
          {/* 2026-11-25 : les pages des plugins (sections de la machine) et les plugins MM-RYTM et MM-ARP en entier dans le navigateur */}
          <Route path="/vst3" element={lazyEl(<V4App />)} />
          <Route path="/mm-rytm" element={lazyEl(<V4App />)} />
          <Route path="/mm-arp" element={lazyEl(<V4App />)} />
          <Route path="/mm-rytm/play" element={lazyEl(<WebRytmPlugin />)} />
          <Route path="/mm-arp/play" element={lazyEl(<WebArpPlugin />)} />
          {/* Page studio cachee : inventaire et interfaces des plugins de Mika */}
          <Route path="/plugins" element={lazyEl(<PluginsPage />)} />
          <Route path="/plugins/*" element={lazyEl(<PluginsPage />)} />

          {/* ============ Redirections des anciennes URLs v1 ============ */}
          <Route path="/about" element={<Navigate to="/" replace />} />

          {/* ============ v1 archivee, navigable sous /v1 (noindex) ============ */}
          <Route path="/v1" element={lazyEl(<Layout />)}>
            <Route index element={lazyEl(<HomePage />)} />
            <Route path="about" element={lazyEl(<AboutPage />)} />
            <Route path="shows" element={lazyEl(<ShowsPage />)} />
            <Route path="merch" element={lazyEl(<MerchPage />)} />
            <Route path="goodies" element={lazyEl(<GoodiesPage />)} />
            <Route path="techrider" element={lazyEl(<TechRiderPage />)} />
            <Route path="contact" element={lazyEl(<ContactPage />)} />
          </Route>

          {/* ============ Admin (inchange) ============ */}
          {/* Le radar admin garde le Layout v1 : son lecteur global
              (PlayerProvider) y vit. */}
          <Route path="/mm-admin/radar" element={lazyEl(<Layout />)}>
            <Route index element={lazyEl(<AdminRadarPage />)} />
          </Route>
          <Route
            path="/ms-admin/"
            element={lazyEl(
              <AdminGate>
                <Admin />
              </AdminGate>
            )}
          />
          <Route path="/admin/*" element={lazyEl(<AdminPanel />)} />
          <Route path="/mm-admin/stats" element={<Navigate to="/admin/stats" replace />} />
          {/* L'ancien panneau ne sert plus que sur le Mac (npm run admin : samples du MM-RYTM, SEO) ; en ligne, /admin */}
          <Route path="/mm-admin/*" element={isLocalHost() ? lazyEl(<AdminApp />) : <Navigate to="/admin" replace />} />

          {/* 2026-10-11 (referencement) : toute autre adresse, la page 404 (src/pages/NotFoundPage.tsx) ;
              404.html reste en noindex (scripts/prerender-seo.mjs) */}
          <Route path="*" element={<NotFoundPage />} />
        </Routes>
      </AppProvider>
    </Router>
  );
}
