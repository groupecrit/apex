#!/bin/sh
# Demarrage du conteneur Apex : applique les migrations Prisma en attente (jamais
# "migrate dev" en production), puis lance le serveur. Si une migration echoue, le conteneur
# s'arrete et l'ancienne version n'est pas remplacee par une version a moitie migree.
set -eu
echo "[apex] Application des migrations Prisma..."
node node_modules/prisma/build/index.js migrate deploy
echo "[apex] Demarrage du serveur."
exec "$@"
