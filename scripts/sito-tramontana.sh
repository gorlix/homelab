#!/usr/bin/env bash
# Pubblica tramontana.alessandrogorla.it su Cloudflare Pages (ADR-021).
#   sito-tramontana.sh publish <pacchetto.tar.gz>   richiede <pacchetto>.sha256 accanto
#   sito-tramontana.sh rollback                     torna alla pubblicazione precedente
#   sito-tramontana.sh prepare <pacchetto> <dir>    solo controlli ed estrazione (prova locale)
set -euo pipefail
shopt -s inherit_errexit

PROJECT=tramontana
ZONE=alessandrogorla.it
WRANGLER=wrangler@4.177.0
HERE=$(cd "$(dirname "$0")" && pwd)
HEADERS="$HERE/../sites/$PROJECT/_headers"

die() { echo "errore: $*" >&2; exit 1; }

prepare() { # <pacchetto> <dir vuota> -> stampa la radice del sito
  local pkg=$1 out=$2 root sum
  sum=${pkg%.tar.gz}.sha256
  [ -f "$sum" ] || sum=$pkg.sha256
  [ -f "$pkg" ] && [ -f "$sum" ] || die "servono $pkg e il suo .sha256"
  [ "$(awk '{print $1; exit}' "$sum")" = "$(sha256sum "$pkg" | awk '{print $1}')" ] || die "sha256 non corrisponde"
  # Solo file e cartelle: niente link che portino fuori dall'estrazione.
  [ -z "$(tar -tvzf "$pkg" | grep -v '^[-d]' || true)" ] || die "il pacchetto contiene link o file speciali"
  tar -xzf "$pkg" -C "$out" --no-same-owner --no-same-permissions
  root=$out
  [ -f "$root/index.html" ] || root=$(dirname "$(find "$out" -mindepth 2 -maxdepth 2 -name index.html | head -n 1)")
  [ -f "$root/index.html" ] && [ -f "$root/404.html" ] || die "mancano index.html o 404.html"
  # Il sito e' solo statico: niente codice eseguito da Cloudflare.
  [ -z "$(find "$root" -name functions -o -name _worker.js -o -name _routes.json)" ] || die "il pacchetto contiene codice Pages Functions"
  cp "$HEADERS" "$root/_headers"
  echo "$root"
}

credentials() {
  if [ -z "${CLOUDFLARE_API_TOKEN:-}" ]; then
    # .env.mcp sta solo nel checkout principale, non nelle worktree.
    local env
    env="$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")/.env.mcp"
    CLOUDFLARE_API_TOKEN=$(sed -n 's/^CLOUDFLARE_API_TOKEN=//p' "$env" | tr -d "\"'")
  fi
  [ -n "$CLOUDFLARE_API_TOKEN" ] || die "CLOUDFLARE_API_TOKEN mancante"
  export CLOUDFLARE_API_TOKEN WRANGLER_SEND_METRICS=false
  CLOUDFLARE_ACCOUNT_ID=$(api GET "/zones?name=$ZONE" | jq -er '.result[0].account.id')
  export CLOUDFLARE_ACCOUNT_ID
}

api() { # metodo percorso; il token passa da un file descriptor, non compare in ps
  curl -fsS -m 30 -X "$1" -H @<(printf 'Authorization: Bearer %s\n' "$CLOUDFLARE_API_TOKEN") \
    "https://api.cloudflare.com/client/v4$2"
}

case "${1:-}" in
  prepare)
    [ $# -eq 3 ] || die "uso: prepare <pacchetto> <dir>"
    prepare "$2" "$3" ;;
  publish)
    [ $# -eq 2 ] || die "uso: publish <pacchetto.tar.gz>"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    root=$(prepare "$2" "$tmp")
    credentials
    cd "$HERE" # mai eseguire npx da dentro il pacchetto estratto
    npx --yes "$WRANGLER" pages deploy "$root" --project-name "$PROJECT" --branch main ;;
  rollback)
    credentials
    p="/accounts/$CLOUDFLARE_ACCOUNT_ID/pages/projects/$PROJECT"
    now=$(api GET "$p" | jq -er '.result.canonical_deployment.id')
    # L'elenco e' dal piu' recente: la precedente e' la prima riuscita dopo quella attiva.
    prev=$(api GET "$p/deployments?env=production" | jq -r --arg now "$now" '
      .result | .[([.[].id] | index($now)) + 1:]
      | map(select(.latest_stage.status == "success"))[0].id // empty')
    [ -n "$prev" ] || die "nessuna pubblicazione precedente"
    api POST "$p/deployments/$prev/rollback" | jq -er '"attiva ora: " + .result.id' ;;
  *)
    die "uso: $0 publish <pacchetto.tar.gz> | rollback" ;;
esac
