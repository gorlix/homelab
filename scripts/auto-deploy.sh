#!/usr/bin/env bash
# Gira su pve-management (systemd timer, vedi scripts/setup-auto-deploy.sh).
# Sincronizza /opt con origin/main e ridispiega solo se c'è qualcosa di nuovo:
# docker compose stesso è idempotente (up -d non ricrea un servizio la cui
# configurazione non è cambiata), quindi non serve calcolare a mano quale
# servizio è stato toccato — si rilanciano sempre tutti, il costo di un
# "docker compose up -d" su un servizio invariato è nullo.
#
# Non sostituisce la revisione umana delle PR di Renovate: si limita a
# dispiegare quello che è già stato mergiato su main. Il freno per gli
# aggiornamenti rischiosi (major bump di immagini stateful) vive in
# renovate.json (dependencyDashboardApproval), non qui.
set -euo pipefail

# Ultimo commit dispiegato con successo. Il confronto si fa con questo, non con
# HEAD: prima lo script faceva `git reset --hard` e solo dopo il deploy, quindi
# se il deploy falliva HEAD era già avanti, il run successivo vedeva "niente di
# nuovo" e il commit non veniva più dispiegato da nessuno (HOME-90: l'upgrade di
# OpenMausBot del 07/12/2026 è rimasto solo su main). Ora un deploy fallito
# viene ritentato al giro successivo del timer, finché non riesce.
STATE_DIR=/var/lib/auto-deploy
STATE_FILE="$STATE_DIR/deployed"

cd /opt

git fetch origin --quiet
AFTER=$(git rev-parse origin/main)

# Primo giro dopo l'introduzione del file di stato: si prende come base quello
# che c'è già in /opt, senza dispiegare. Altrimenti il primo giro porterebbe in
# produzione in un colpo solo tutto quello che il timer rotto (HOME-57) ha
# lasciato indietro da metà novembre, senza che nessuno l'abbia deciso.
if [ ! -f "$STATE_FILE" ]; then
  mkdir -p "$STATE_DIR"
  git rev-parse HEAD > "$STATE_FILE"
  echo "[auto-deploy] file di stato creato, base $(cat "$STATE_FILE"): nessun deploy in questo giro"
fi
DEPLOYED=$(cat "$STATE_FILE")

if [ "$DEPLOYED" = "$AFTER" ]; then
  exit 0
fi

# run.sh vuole ONEPASSWORD_VAULT_ID e il service unit non lo passa (HOME-57,
# HOME-55): da metà novembre ogni giro del timer si fermava su run.sh e i
# servizi delle LXC non si aggiornavano più da soli. Ordine di ricerca:
# 1. già in ambiente (drop-in systemd o lancio a mano);
# 2. /etc/default/auto-deploy, fuori dal repo (repo pubblico, vedi ADR-006);
# 3. ricerca per nome del vault PVE-Automation sull'API di 1Password Connect,
#    con lo stesso token che run.sh legge già. Nessun id nel repo.
if [ -z "${ONEPASSWORD_VAULT_ID:-}" ] && [ -f /etc/default/auto-deploy ]; then
  set -a
  # shellcheck source=/dev/null
  source /etc/default/auto-deploy
  set +a
fi
if [ -z "${ONEPASSWORD_VAULT_ID:-}" ]; then
  OP_CONNECT_ENV_FILE="${OP_CONNECT_ENV_FILE:-/opt/docker-compose/1password-connect/.env}"
  if [ -z "${OP_CONNECT_TOKEN:-}" ] && [ -f "$OP_CONNECT_ENV_FILE" ]; then
    set -a
    # shellcheck source=/dev/null
    source "$OP_CONNECT_ENV_FILE"
    set +a
  fi
  if [ -n "${OP_CONNECT_TOKEN:-}" ]; then
    # Header da process substitution: il token non finisce negli argomenti di
    # curl, quindi nemmeno in ps.
    ONEPASSWORD_VAULT_ID=$(curl -fsS -G \
      -H @<(printf 'Authorization: Bearer %s\n' "$OP_CONNECT_TOKEN") \
      --data-urlencode 'filter=name eq "PVE-Automation"' \
      "${OP_CONNECT_HOST:-http://localhost:8080}/v1/vaults" 2>/dev/null \
      | grep -oE '"id" *: *"[a-z0-9]+"' | head -n 1 | grep -oE '[a-z0-9]{20,}' || true)
    export ONEPASSWORD_VAULT_ID
  fi
fi

# Controllo prima di toccare qualsiasi cosa: senza vault id run.sh fallirebbe
# dopo aver già ridispiegato i servizi locali, cioè a metà lavoro.
if [ -z "${ONEPASSWORD_VAULT_ID:-}" ]; then
  echo "[auto-deploy] ONEPASSWORD_VAULT_ID non trovato (né in ambiente, né in /etc/default/auto-deploy, né da 1Password Connect). Deploy di $AFTER rimandato al prossimo giro." >&2
  exit 1
fi

echo "[auto-deploy] $DEPLOYED -> $AFTER"
git reset --hard origin/main --quiet

# Servizi che girano direttamente su questo host, fuori dalla pipeline
# Ansible (stessa lista usata a mano finora: 1password-connect e infisical
# per dipendenza circolare, Semaphore/hawser/renovate perché pve-management
# non è nel gruppo docker_nodes — vedi commenti nei rispettivi
# docker-compose.yml).
for svc in 1password-connect infisical Semaphore hawser renovate; do
  echo "[auto-deploy] $svc"
  (cd "/opt/docker-compose/$svc" && docker compose pull --quiet && docker compose up -d --quiet-pull)
done

# Servizi sui nodi remoti (Docker-100, Traefik-110): run.sh è già idempotente
# e include hawser (girato sempre) + tutti i servizi elencati per host in
# infrastructure/opentofu/nodes/dell-emc/variables.tf.
(cd /opt/infrastructure/ansible && ./run.sh)

# Segnato come dispiegato solo qui, dopo che tutti i comandi di deploy sono
# andati a buon fine (set -e esce prima a ogni errore). Il controllo di salute
# qui sotto resta fuori di proposito: un container unhealthy per motivi suoi
# non deve far ripartire l'intero playbook ogni 5 minuti.
mkdir -p "$STATE_DIR"
echo "$AFTER" > "$STATE_FILE"

# Controllo finale, non un vero rollback automatico: se qualcosa è rimasto
# unhealthy dopo il redeploy lo si vede chiaramente nel journal invece che
# scoprirlo per caso (vedi incidente infisical-db dell'11/08/2026, scoperto
# solo perché qualcuno ha guardato i log a mano).
UNHEALTHY=$(docker ps --filter "health=unhealthy" --format "{{.Names}}" 2>/dev/null || true)
if [ -n "$UNHEALTHY" ]; then
  echo "[auto-deploy] ATTENZIONE, container unhealthy dopo il deploy: $UNHEALTHY" >&2
  exit 1
fi

echo "[auto-deploy] completato, tutto healthy"
