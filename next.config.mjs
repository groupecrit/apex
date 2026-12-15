import { PHASE_PRODUCTION_BUILD } from "next/constants.js";
import { assertSecrets } from "./lib/secret-check.mjs";

// --- Verification des secrets au demarrage (audit I4) ---------------------------------------
// Voir lib/secret-check.mjs. Ce fichier est lu par "npm run dev", "npm run build" et
// "npm run start". Le controle est saute pendant "next build" : l'image Docker se construit
// sans secrets (ils ne sont fournis qu'au lancement du conteneur). Il reste fait au demarrage
// du serveur, ici et dans instrumentation.ts (serveur standalone de l'image Docker).

// En-tetes de securite HTTP (audit M4), envoyes sur toutes les reponses de l'application.
//
// Content-Security-Policy : liste des sources autorisees pour chaque type de ressource.
// - Tout est limite a l'origine de l'app ('self') : aucun script, style, police ou appel
//   reseau vers un site tiers n'est possible depuis le navigateur (les appels Anthropic et
//   Jira sont faits cote serveur, ils ne sont pas concernes).
// - 'unsafe-inline' reste necessaire pour les scripts : Next.js 14 injecte des petits scripts
//   en ligne dans chaque page. Le supprimer demanderait un systeme de "nonce" par requete,
//   a reconsiderer lors de la montee de version Next.js (bloc 9).
// - 'unsafe-eval' et les websockets ne sont autorises qu'en developpement (rechargement a
//   chaud de Next.js), jamais en production.
// - data: et blob: pour les images : logos de roadmap stockes en base64, export Excel.
const isDev = process.env.NODE_ENV === "development";

const contentSecurityPolicy = [
  "default-src 'self'",
  `script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ""}`,
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "font-src 'self' data:",
  `connect-src 'self'${isDev ? " ws: wss:" : ""}`,
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join("; ");

const securityHeaders = [
  { key: "Content-Security-Policy", value: contentSecurityPolicy },
  // Force le HTTPS pendant 2 ans une fois le site servi en HTTPS (ignore par les
  // navigateurs sur http://localhost, donc sans effet en local).
  { key: "Strict-Transport-Security", value: "max-age=63072000; includeSubDomains" },
  // Interdit d'afficher Apex dans une iframe d'un autre site (clickjacking). Doublon de
  // frame-ancestors pour les anciens navigateurs.
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=(), browsing-topics=()" },
];

const nextConfig = {
  reactStrictMode: true,
  // Sortie "standalone" : un serveur Node autonome (.next/standalone/server.js) avec le strict
  // minimum de node_modules, utilise par l'image Docker de production (Dockerfile).
  output: "standalone",
  // Ne revele plus "X-Powered-By: Next.js" (et donc la version du framework) aux visiteurs.
  poweredByHeader: false,
  // Desactive l'optimiseur d'images integre (route /_next/image, audit H3) : Next.js repond
  // alors 404 sur cette route, qui est traitee AVANT le middleware et ne peut donc pas etre
  // bloquee par lui. L'application n'utilise pas next/image, aucun effet visible.
  images: { unoptimized: true },
  async headers() {
    return [{ source: "/:path*", headers: securityHeaders }];
  },
};

// Next.js appelle cette fonction avec la phase en cours ("phase-production-build" pendant
// "next build", "phase-development-server" pour "npm run dev", etc.).
export default function config(phase) {
  if (phase !== PHASE_PRODUCTION_BUILD) assertSecrets();
  return nextConfig;
}
