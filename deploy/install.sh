#!/usr/bin/env bash
# Lance (ou relance) Apex sur l'instance.
#
#   APEX_TARGET_TAG=<tag> install.sh   deploie cette version (appele par apex-deploy <tag>) ;
#   install.sh                         relance la version en service, inscrite dans
#                                      /opt/apex/IMAGE_TAG (demarrage de l'instance).
#
# Ordre d'un deploiement, pour ne jamais casser la version en service :
#   1. migrations Prisma dans un conteneur jetable, AVANT de toucher a l'application en
#      service : si elles echouent, l'ancienne version continue de tourner ;
#   2. remplacement de l'application, puis sonde de sante ;
#   3. si la nouvelle version ne repond pas, retour automatique a la version precedente
#      (IMAGE_TAG n'est mis a jour qu'apres un succes).
#
# Appele par apex-deploy (deploiement, et demarrage de l'instance via apex.service) : les
# secrets sont relus a chaque fois, un secret change dans SSM est donc pris en compte au
# demarrage suivant. Idempotent. Ce fichier est publie dans le bucket de configuration de
# l'hote par l'apply OpenTofu (infra/host_config.tf), jamais par l'image Docker.
set -euo pipefail

DIR=/opt/apex/deploy
# shellcheck disable=SC1091
source /etc/apex/instance.env   # AWS_REGION, ECR_REPOSITORY_URL, SSM_PREFIX, APEX_PUBLIC_URL, ...

if [ "${APEX_LOCK_HELD:-0}" != "1" ]; then
  exec 9>/run/apex-deploy.lock
  flock 9
fi

PREV_TAG=""
[ -s /opt/apex/IMAGE_TAG ] && PREV_TAG="$(cat /opt/apex/IMAGE_TAG)"
TAG="${APEX_TARGET_TAG:-$PREV_TAG}"
if [ -z "$TAG" ]; then
  echo "Aucune version deployee pour l'instant (/opt/apex/IMAGE_TAG absent) : rien a lancer."
  exit 0
fi

# Le volume EBS de donnees doit etre monte : sinon PostgreSQL initialiserait une base vide
# sur le disque systeme. Le fichier temoin est cree sur le volume a son formatage (user-data).
if ! mountpoint -q /opt/apex/data || [ ! -f /opt/apex/data/.apex-data-volume ]; then
  echo "Volume de donnees non monte sur /opt/apex/data : Apex n'est pas demarre." >&2
  exit 1
fi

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
umask 022
use_version() { echo "APEX_IMAGE=${ECR_REPOSITORY_URL}:$1" > /opt/apex/env/compose.env; }

echo "==> Installation des services systemd"
install -m 0644 "$DIR"/systemd/*.service "$DIR"/systemd/*.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable apex.service apex-idle-stop.timer >/dev/null
systemctl start apex-idle-stop.timer

if ! docker image inspect "${ECR_REPOSITORY_URL}:${TAG}" >/dev/null 2>&1; then
  aws ecr get-login-password --region "$AWS_REGION" \
    | docker login --username AWS --password-stdin "${ECR_REPOSITORY_URL%%/*}"
fi
compose() {
  docker compose --project-directory "$DIR" -f "$DIR/docker-compose.yml" \
    --env-file /opt/apex/env/compose.env "$@"
}
healthy() {
  for _ in $(seq 1 60); do
    curl -fsS --max-time 3 http://127.0.0.1:3000/api/health >/dev/null && return 0
    sleep 5
  done
  return 1
}
restore_previous() {
  if [ -n "$PREV_TAG" ] && [ "$PREV_TAG" != "$TAG" ]; then
    echo "==> Retour a la version precedente ($PREV_TAG)" >&2
    use_version "$PREV_TAG"
    compose up -d --no-deps app
    if healthy; then echo "La version $PREV_TAG est de nouveau en service." >&2
    else echo "La version $PREV_TAG ne repond pas non plus : voir les journaux." >&2; fi
  else
    use_version "${PREV_TAG:-$TAG}"
  fi
}

echo "==> Base de donnees"
use_version "$TAG"
compose up -d --wait db

echo "==> Migrations Prisma (version $TAG), avant de remplacer l'application en service"
# L'entrypoint de l'image applique "migrate deploy" puis lance la commande ("true").
if ! compose run --rm --no-deps -T app true; then
  echo "Migrations en echec : la version en service n'a pas ete touchee." >&2
  use_version "${PREV_TAG:-$TAG}"
  exit 1
fi

echo "==> Demarrage des conteneurs (version $TAG)"
compose up -d --remove-orphans
# Le Caddyfile est monte comme fichier : apres le remplacement du dossier deploy/, le conteneur
# garderait l'ancien. On le recree pour appliquer la configuration de cette version.
compose up -d --no-deps --force-recreate caddy

echo "==> Attente de la sonde de sante"
if healthy; then
  echo "$TAG" > /opt/apex/IMAGE_TAG
  echo "Apex repond (version $TAG)."
  # Un deploiement compte comme une activite : le compteur d'inactivite repart de zero.
  touch /opt/apex/logs/activity
  docker image prune -af --filter "until=168h" >/dev/null || true
  exit 0
fi

echo "La version $TAG ne repond pas apres 5 minutes. Derniers journaux :" >&2
compose logs --tail 80 app >&2 || true
restore_previous
exit 1
