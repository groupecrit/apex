#!/usr/bin/env bash
# Arrete l'instance apres APEX_IDLE_MINUTES minutes sans requete (30 par defaut).
#
# Lance toutes les 5 minutes par apex-idle-stop.timer. "Activite" = la plus recente de ces
# dates : demarrage de l'instance, derniere requete recue par Caddy (journal d'acces),
# dernier deploiement. L'instance est configuree pour s'ARRETER (pas etre supprimee) quand
# elle s'eteint : le volume EBS et les donnees sont conserves. Elle redemarre toute seule a la
# prochaine visite de https://apex.crit-atlas.com (page "Apex demarre...").
set -euo pipefail

# shellcheck disable=SC1091
source /etc/apex/instance.env
IDLE_MINUTES="${APEX_IDLE_MINUTES:-30}"

# Un deploiement en cours tient ce verrou : on ne coupe pas au milieu.
exec 9>/run/apex-deploy.lock
if ! flock -n 9; then
  echo "Deploiement en cours, pas d'arret."
  exit 0
fi

now="$(date +%s)"
uptime_s="$(cut -d. -f1 /proc/uptime)"
last=$(( now - uptime_s ))
for f in /opt/apex/logs/access.log /opt/apex/logs/activity; do
  if [ -f "$f" ]; then
    m="$(stat -c %Y "$f")"
    [ "$m" -gt "$last" ] && last="$m"
  fi
done

idle=$(( now - last ))
if [ "$idle" -ge $(( IDLE_MINUTES * 60 )) ]; then
  echo "Aucune activite depuis $(( idle / 60 )) min (seuil : ${IDLE_MINUTES} min) : arret de l'instance."
  systemctl poweroff
else
  echo "Derniere activite il y a $(( idle / 60 )) min (seuil : ${IDLE_MINUTES} min)."
fi
