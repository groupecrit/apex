// --- Verification des secrets (audit I4) ------------------------------------------------------
// Avec un NEXTAUTH_SECRET faible ou laisse a sa valeur d'exemple, n'importe qui pourrait
// fabriquer un jeton de session valide et se faire passer pour un autre utilisateur. L'app
// refuse donc de demarrer dans ce cas, plutot que de tourner silencieusement sans protection.
//
// Appelee a deux endroits :
// - next.config.mjs, pour "npm run dev" et "npm run start" (pas pendant "next build" : une image
//   Docker se construit sans secrets, ils ne sont fournis qu'au lancement du conteneur) ;
// - instrumentation.ts, au demarrage du serveur de production, y compris le serveur
//   "standalone" de l'image Docker, qui ne relit pas next.config.mjs.
// Fichier .mjs sans dependance : il doit pouvoir etre importe par next.config.mjs.

export const MIN_SECRET_LENGTH = 32;

/** Liste les problemes de configuration de securite (tableau vide si tout va bien). */
export function findSecretProblems(env = process.env) {
  const problems = [];
  const nextAuthSecret = env.NEXTAUTH_SECRET ?? "";
  if (!nextAuthSecret) {
    problems.push("NEXTAUTH_SECRET est absent.");
  } else if (/change-me/i.test(nextAuthSecret)) {
    problems.push("NEXTAUTH_SECRET a encore sa valeur d'exemple.");
  } else if (nextAuthSecret.length < MIN_SECRET_LENGTH) {
    problems.push(`NEXTAUTH_SECRET est trop court (${MIN_SECRET_LENGTH} caracteres minimum).`);
  }

  // Facultatif (sert uniquement a l'integration Jira), mais robuste s'il est defini.
  const jiraKey = env.JIRA_ENCRYPTION_KEY;
  if (jiraKey && (/change-me/i.test(jiraKey) || jiraKey.length < MIN_SECRET_LENGTH)) {
    problems.push(`JIRA_ENCRYPTION_KEY est trop faible (${MIN_SECRET_LENGTH} caracteres aleatoires minimum).`);
  }
  return problems;
}

/** Leve une erreur explicite si la configuration de securite est insuffisante. */
export function assertSecrets(env = process.env) {
  const problems = findSecretProblems(env);
  if (problems.length > 0) {
    throw new Error(
      "\n\n[Apex] Demarrage refuse, configuration de securite insuffisante :\n  - " +
        problems.join("\n  - ") +
        "\nCorrige le fichier .env (voir .env.example), puis relance.\n"
    );
  }
}
