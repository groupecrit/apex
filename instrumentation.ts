// Execute une fois au demarrage du serveur Next.js (dev, "next start" et serveur standalone
// de l'image Docker). Le serveur standalone ne relit pas next.config.mjs : c'est donc ici que
// le controle des secrets (audit I4) est garanti en production.
export async function register() {
  if (process.env.NEXT_RUNTIME !== "nodejs") return;
  const { assertSecrets } = await import("./lib/secret-check.mjs");
  assertSecrets();
}
