#!/usr/bin/env bash
# SSH in una VM di var.vms (es. Netbird-141) da pve-management, al posto di
# `pct enter` che esiste solo per le LXC. Le VM Rocky non hanno password: la
# chiave è quella generata da OpenTofu e salvata in 1Password come
# "<Nome>-ssh" (ruolo onepassword_ssh_keys). Qui viene letta via Connect e
# caricata in un ssh-agent temporaneo, chiuso all'uscita: non finisce su disco.
#
# Uso (su pve-management, con ONEPASSWORD_VAULT_ID esportato come per run.sh):
#   scripts/vmssh.sh Netbird-141 192.168.10.141 [comando]
set -euo pipefail

[ $# -ge 2 ] || { echo "uso: $0 <Nome> <ip> [comando]" >&2; exit 2; }
NAME=$1 IP=$2; shift 2

OP_CONNECT_ENV_FILE="${OP_CONNECT_ENV_FILE:-/opt/docker-compose/1password-connect/.env}"
if [ -z "${OP_CONNECT_TOKEN:-}" ] && [ -f "$OP_CONNECT_ENV_FILE" ]; then
  set -a
  # shellcheck source=/dev/null
  source "$OP_CONNECT_ENV_FILE"
  set +a
fi
OP_CONNECT_HOST="${OP_CONNECT_HOST:-http://localhost:8080}"
: "${OP_CONNECT_TOKEN:?OP_CONNECT_TOKEN non impostato}"
: "${ONEPASSWORD_VAULT_ID:?ONEPASSWORD_VAULT_ID non impostato (vedi run.sh)}"

api() { curl -fsS -H "Authorization: Bearer $OP_CONNECT_TOKEN" "$OP_CONNECT_HOST/v1/vaults/$ONEPASSWORD_VAULT_ID/$1"; }

ITEM_ID=$(api "items?filter=title%20eq%20%22$NAME-ssh%22" \
  | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r[0]["id"] if r else "")')
[ -n "$ITEM_ID" ] || { echo "item $NAME-ssh non trovato nel vault" >&2; exit 1; }

eval "$(ssh-agent -s)" >/dev/null
trap 'ssh-agent -k >/dev/null 2>&1' EXIT
# Campo "private_key", come lo scrive onepassword_ssh_keys.
api "items/$ITEM_ID" \
  | python3 -c 'import sys,json; print(next(f["value"] for f in json.load(sys.stdin)["fields"] if f.get("label")=="private_key"))' \
  | ssh-add - 2>/dev/null

# Utente "rocky": è quello di cloud-init in vms.tf.
ssh -o StrictHostKeyChecking=accept-new "rocky@$IP" "$@"
