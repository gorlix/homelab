#!/usr/bin/env bash
# Comandi che Claude-140 può lanciare su pve-management (HOME-110), e nessun
# altro. Lo esegue sshd come ForceCommand per l'utente claude-ro, via sudo:
#
#   ~claude-ro/.ssh/authorized_keys:
#     restrict,from="100.108.39.57",command="sudo /usr/local/sbin/claude-ro-wrapper" ssh-ed25519 AAAA... claude-140
#   /etc/sudoers.d/claude-ro:
#     claude-ro ALL=(root) NOPASSWD: /usr/local/sbin/claude-ro-wrapper
#
# La riga di comando chiesta dal client arriva in SSH_ORIGINAL_COMMAND e non
# viene mai passata a una shell: si confronta con l'elenco qui sotto. Tutto è
# in sola lettura, tranne `pull`, che fa quello che fa già il timer di
# auto-deploy. `apply` e i deploy restano ad Ale (ADR-018).
set -euo pipefail

REPO=/opt
read -r -a ARGS <<<"${SSH_ORIGINAL_COMMAND:-}"
CMD="${ARGS[0]:-help}"
logger -t claude-ro "richiesta: ${SSH_ORIGINAL_COMMAND:-<vuota>}"

# Come run.sh/apply.sh nelle shell interattive: token dal .env di Connect e id
# del vault cercato per nome. Qui non c'è un terminale, quindi va fatto a mano.
op_env() {
  set -a
  # shellcheck source=/dev/null
  source /opt/docker-compose/1password-connect/.env
  set +a
  export OP_CONNECT_HOST="${OP_CONNECT_HOST:-http://localhost:8080}"
  ONEPASSWORD_VAULT_ID=$(curl -fsS -H "Authorization: Bearer $OP_CONNECT_TOKEN" "$OP_CONNECT_HOST/v1/vaults" \
    | python3 -c 'import sys,json; print(next(v["id"] for v in json.load(sys.stdin) if v["name"]=="PVE-Automation"))')
  export ONEPASSWORD_VAULT_ID
}

# Un host vale solo se è una chiave dell'inventario generato da OpenTofu.
valid_host() {
  [[ $1 =~ ^[A-Za-z0-9-]+$ ]] && grep -qE "^        $1:$" "$REPO/infrastructure/ansible/inventory.yml"
}

case "$CMD" in
  status)
    git -C "$REPO" status -sb
    git -C "$REPO" log --oneline -5
    ;;
  pull)
    git -C "$REPO" pull --ff-only
    ;;
  plan)
    op_env
    cd "$REPO/infrastructure/opentofu/nodes/dell-emc"
    bash apply.sh plan -no-color -input=false -lock-timeout=60s
    ;;
  check)
    host="${ARGS[1]:-}"
    valid_host "$host" || { echo "host non valido: $host" >&2; exit 2; }
    op_env
    cd "$REPO/infrastructure/ansible"
    # --check: nessuna modifica sugli host; i segreti restano no_log.
    ./run.sh --check --limit "$host:localhost"
    ;;
  *)
    echo "comandi: status | pull | plan | check <Host>" >&2
    exit 2
    ;;
esac
