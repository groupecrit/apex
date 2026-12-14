# syntax=docker/dockerfile:1.7
# Image de production d'Apex : serveur Next.js "standalone" + CLI Prisma pour les migrations.
# Construite et poussee dans ECR par .github/workflows/deploy.yml, lancee sur l'instance EC2 par
# deploy/docker-compose.yml. Aucun secret n'est present dans l'image : ils sont fournis au
# lancement du conteneur (voir docs/deploiement-aws.md).

ARG NODE_IMAGE=public.ecr.aws/docker/library/node:24-alpine

# --- Dependances ---------------------------------------------------------------------------
FROM ${NODE_IMAGE} AS deps
RUN apk add --no-cache openssl libc6-compat
WORKDIR /app
COPY package.json package-lock.json ./
# Le schema est necessaire au "prisma generate" lance par l'installation de @prisma/client.
COPY prisma ./prisma
RUN npm ci --no-audit --no-fund

# --- Build ---------------------------------------------------------------------------------
FROM deps AS build
ENV NEXT_TELEMETRY_DISABLED=1
COPY . .
RUN npx prisma generate && npm run build

# --- Execution -----------------------------------------------------------------------------
FROM ${NODE_IMAGE} AS runner
RUN apk add --no-cache openssl tini \
  && addgroup -S -g 1001 apex \
  && adduser -S -u 1001 -G apex apex
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0

COPY --from=build --chown=apex:apex /app/.next/standalone ./
COPY --from=build --chown=apex:apex /app/.next/static ./.next/static
COPY --from=build --chown=apex:apex /app/public ./public
# Migrations au demarrage : schema, migrations et CLI Prisma (avec ses moteurs).
COPY --from=build /app/prisma ./prisma
COPY --from=build /app/node_modules/prisma ./node_modules/prisma
COPY --from=build /app/node_modules/@prisma ./node_modules/@prisma
COPY --from=build /app/node_modules/.prisma ./node_modules/.prisma
# Fichiers de deploiement de l'instance (compose, Caddy, systemd) : livres avec l'image pour
# que l'instance tourne toujours avec la version qui correspond au code deploye.
COPY deploy ./deploy
COPY docker/entrypoint.sh /usr/local/bin/apex-entrypoint

USER apex
EXPOSE 3000
ENTRYPOINT ["/sbin/tini", "--", "apex-entrypoint"]
CMD ["node", "server.js"]
