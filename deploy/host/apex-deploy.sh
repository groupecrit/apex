#!/usr/bin/env bash
# /usr/local/bin/apex-deploy <tag> : deploie une version d'Apex sur l'instance.
#
# Installe par le user-data de l'instance (infra/ec2.tf) et appele par le workflow
# .github/workflows/deploy.yml via SSM Run Command (aucun acces SSH). Il :
#   1. tire l'image <ECR>:<tag> ;
#   2. en extrait le dossier deploy/ (compose, Caddyfile, systemd, scripts) ;
#   3. lance deploy/install.sh de cette version.
# Les fichiers de deploiement suivent donc toujours la version de l'application.
set -euo pipefail

TAG="${1:?usage: apex-deploy <tag de l image>}"
if ! [[ "$TAG" =~ ^[A-Za-z0-9._-]{1,128}$ ]]; then
  echo "Tag invalide : $TAG" >&2
  exit 2
fi

# shellcheck disable=SC1091
source /etc/apex/instance.env   # AWS_REGION, ECR_REPOSITORY_URL, ...
IMAGE="${ECR_REPOSITORY_URL}:${TAG}"

exec 9>/run/apex-deploy.lock
flock 9   # pas deux deploiements en meme temps, et pas d'arret automatique pendant un deploiement

echo "==> Connexion a ECR"
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "${ECR_REPOSITORY_URL%%/*}"

echo "==> Telechargement de $IMAGE"
docker pull "$IMAGE"

echo "==> Extraction des fichiers de deploiement"
cid="$(docker create "$IMAGE")"
trap 'docker rm -f "$cid" >/dev/null 2>&1 || true' EXIT
rm -rf /opt/apex/deploy.new
docker cp "$cid:/app/deploy" /opt/apex/deploy.new
rm -rf /opt/apex/deploy.old
[ -d /opt/apex/deploy ] && mv /opt/apex/deploy /opt/apex/deploy.old
mv /opt/apex/deploy.new /opt/apex/deploy
chmod +x /opt/apex/deploy/*.sh

echo "$TAG" > /opt/apex/IMAGE_TAG
APEX_LOCK_HELD=1 /opt/apex/deploy/install.sh
