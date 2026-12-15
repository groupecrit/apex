#!/usr/bin/env bash
# /usr/local/bin/apex-deploy : lance une version d'Apex sur l'instance.
#
#   apex-deploy <tag>   deploie l'image <ECR>:<tag> (appele par .github/workflows/deploy.yml
#                       via le document SSM apex-deploy, sans SSH) ;
#   apex-deploy --boot  relance la version deja deployee (appele par apex.service au
#                       demarrage de l'instance).
#
# Installe par le user-data de l'instance (infra/ec2.tf). Les fichiers de deploiement
# (compose, Caddyfile, install.sh, systemd) viennent du bucket S3 HOST_CONFIG_BUCKET, ecrit
# UNIQUEMENT par l'apply OpenTofu (infra/host_config.tf), jamais de l'image Docker : le role
# qui pousse les images ne peut donc pas faire executer de commande en root sur l'hote.
set -euo pipefail

# shellcheck disable=SC1091
source /etc/apex/instance.env   # AWS_REGION, ECR_REPOSITORY_URL, HOST_CONFIG_BUCKET, ...

if [ "${1:-}" = "--boot" ]; then
  if [ ! -s /opt/apex/IMAGE_TAG ]; then
    echo "Aucune version deployee pour l'instant : rien a lancer."
    exit 0
  fi
  TAG="$(cat /opt/apex/IMAGE_TAG)"
else
  TAG="${1:?usage: apex-deploy <tag de l image> | --boot}"
fi
if ! [[ "$TAG" =~ ^[A-Za-z0-9._-]{1,128}$ ]]; then
  echo "Tag invalide : $TAG" >&2
  exit 2
fi
IMAGE="${ECR_REPOSITORY_URL}:${TAG}"

exec 9>/run/apex-deploy.lock
flock 9   # pas deux deploiements en meme temps, et pas d'arret automatique pendant un deploiement

echo "==> Fichiers de deploiement (s3://${HOST_CONFIG_BUCKET}/deploy/)"
rm -rf /opt/apex/deploy.new
aws s3 cp --recursive --only-show-errors "s3://${HOST_CONFIG_BUCKET}/deploy/" /opt/apex/deploy.new/
[ -f /opt/apex/deploy.new/install.sh ] || { echo "install.sh absent du bucket : lancer l'apply OpenTofu." >&2; exit 1; }
rm -rf /opt/apex/deploy.old
[ -d /opt/apex/deploy ] && mv /opt/apex/deploy /opt/apex/deploy.old
mv /opt/apex/deploy.new /opt/apex/deploy
chmod 0755 /opt/apex/deploy/*.sh

echo "==> Connexion a ECR"
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "${ECR_REPOSITORY_URL%%/*}"

echo "==> Telechargement de $IMAGE"
docker pull "$IMAGE"

# IMAGE_TAG (version en service) n'est mis a jour par install.sh qu'apres un deploiement reussi.
APEX_LOCK_HELD=1 APEX_TARGET_TAG="$TAG" /opt/apex/deploy/install.sh
