#!/usr/bin/env bash
# Lance (ou relance) Apex sur l'instance avec la version inscrite dans /opt/apex/IMAGE_TAG.
#
# Appele par apex-deploy apres un deploiement, et par apex.service a chaque demarrage de
# l'instance (les secrets sont relus a chaque fois : un secret change dans SSM est pris en
# compte au demarrage suivant). Idempotent.
set -euo pipefail

DIR=/opt/apex/deploy
# shellcheck disable=SC1091
source /etc/apex/instance.env   # AWS_REGION, ECR_REPOSITORY_URL, SSM_PREFIX, APEX_PUBLIC_URL, ...

if [ "${APEX_LOCK_HELD:-0}" != "1" ]; then
  exec 9>/run/apex-deploy.lock
  flock 9
fi

if [ ! -s /opt/apex/IMAGE_TAG ]; then
  echo "Aucune version deployee pour l'instant (/opt/apex/IMAGE_TAG absent) : rien a lancer."
  exit 0
fi
TAG="$(cat /opt/apex/IMAGE_TAG)"

echo "==> Lecture des secrets dans SSM ($SSM_PREFIX)"
umask 077
mkdir -p /opt/apex/env /opt/apex/data/postgres /opt/apex/logs
params_json="$(aws ssm get-parameters-by-path --region "$AWS_REGION" --path "$SSM_PREFIX" \
  --with-decryption --recursive --output json)"
param() {
  local v
  v="$(jq -r --arg n "$SSM_PREFIX/$1" '.Parameters[] | select(.Name == $n) | .Value' <<<"$params_json")"
  if [ -z "$v" ] && [ "${2:-required}" = "required" ]; then
    echo "Parametre SSM manquant : $SSM_PREFIX/$1 (voir docs/deploiement-aws.md)" >&2
    exit 1
  fi
  # Une valeur sur une seule ligne : les fichiers env_file de Docker ne gerent pas les
  # retours a la ligne.
  if [[ "$v" == *$'\n'* ]]; then
    echo "Le parametre $SSM_PREFIX/$1 contient un retour a la ligne." >&2
    exit 1
  fi
  printf '%s' "$v"
}

POSTGRES_PASSWORD="$(param POSTGRES_PASSWORD)"
if ! [[ "$POSTGRES_PASSWORD" =~ ^[A-Za-z0-9]{24,}$ ]]; then
  echo "POSTGRES_PASSWORD doit contenir au moins 24 lettres ou chiffres (il entre dans une URL)." >&2
  exit 1
fi

cat > /opt/apex/env/db.env <<ENV
POSTGRES_USER=apex
POSTGRES_DB=apex
POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
ENV

# Lecture de chaque secret dans une variable d'abord : un secret obligatoire manquant arrete
# le script (set -e), au lieu d'ecrire une valeur vide.
NEXTAUTH_SECRET="$(param NEXTAUTH_SECRET)"
JIRA_ENCRYPTION_KEY="$(param JIRA_ENCRYPTION_KEY)"
JIRA_ENCRYPTION_KEY_PREVIOUS="$(param JIRA_ENCRYPTION_KEY_PREVIOUS optional)"
ANTHROPIC_API_KEY="$(param ANTHROPIC_API_KEY optional)"
APEX_AI_DAILY_LIMIT="$(param APEX_AI_DAILY_LIMIT optional)"
ORIGIN_VERIFY_SECRET="$(param ORIGIN_VERIFY_SECRET)"

{
  echo "DATABASE_URL=postgresql://apex:${POSTGRES_PASSWORD}@db:5432/apex?schema=public"
  echo "NEXTAUTH_URL=${APEX_PUBLIC_URL}"
  echo "NEXTAUTH_SECRET=${NEXTAUTH_SECRET}"
  echo "JIRA_ENCRYPTION_KEY=${JIRA_ENCRYPTION_KEY}"
  [ -n "$JIRA_ENCRYPTION_KEY_PREVIOUS" ] && echo "JIRA_ENCRYPTION_KEY_PREVIOUS=${JIRA_ENCRYPTION_KEY_PREVIOUS}"
  [ -n "$ANTHROPIC_API_KEY" ] && echo "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}"
  [ -n "$APEX_AI_DAILY_LIMIT" ] && echo "APEX_AI_DAILY_LIMIT=${APEX_AI_DAILY_LIMIT}"
  true
} > /opt/apex/env/app.env

echo "ORIGIN_VERIFY_SECRET=${ORIGIN_VERIFY_SECRET}" > /opt/apex/env/caddy.env
echo "APEX_IMAGE=${ECR_REPOSITORY_URL}:${TAG}" > /opt/apex/env/compose.env
umask 022

echo "==> Installation des services systemd"
install -m 0644 "$DIR"/systemd/*.service "$DIR"/systemd/*.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable apex.service apex-idle-stop.timer >/dev/null
systemctl start apex-idle-stop.timer

echo "==> Demarrage des conteneurs (version $TAG)"
if ! docker image inspect "${ECR_REPOSITORY_URL}:${TAG}" >/dev/null 2>&1; then
  aws ecr get-login-password --region "$AWS_REGION" \
    | docker login --username AWS --password-stdin "${ECR_REPOSITORY_URL%%/*}"
fi
docker compose --project-directory "$DIR" -f "$DIR/docker-compose.yml" \
  --env-file /opt/apex/env/compose.env up -d --remove-orphans

echo "==> Attente de la sonde de sante"
for _ in $(seq 1 60); do
  if curl -fsS --max-time 3 http://127.0.0.1:3000/api/health >/dev/null; then
    echo "Apex repond (version $TAG)."
    # Un deploiement compte comme une activite : le compteur d'inactivite repart de zero.
    touch /opt/apex/logs/activity
    docker image prune -af --filter "until=168h" >/dev/null || true
    exit 0
  fi
  sleep 5
done

echo "Apex ne repond pas apres 5 minutes. Derniers journaux :" >&2
docker compose --project-directory "$DIR" -f "$DIR/docker-compose.yml" \
  --env-file /opt/apex/env/compose.env logs --tail 80 app >&2 || true
exit 1
