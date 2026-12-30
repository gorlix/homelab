---
aliases:
  - ADR-021
tags:
  - adr
  - networking
  - service/tramontana
status: accettato
date: 2026-12-28
related:
  - "[[002-cloudflare-tunnel]]"
---

# ADR-021: sito di Tramontana su Cloudflare Pages

| | |
|---|---|
| **Stato** | Accettato: online dal 28/12/2026; aggiornamento e ritorno indietro provati |
| **Data** | 2026-12-28 |
| **Nodi coinvolti** | nessuno |

## Contesto

Serve pubblicare il sito di presentazione di Tramontana su `tramontana.alessandrogorla.it`: pagine statiche in italiano e inglese, pochi MB, niente database, login o cookie. Gli host dell'homelab hanno memoria e swap quasi piene.

## Decisione

Cloudflare Pages, progetto `tramontana`, piano gratuito, caricamento diretto del pacchetto (nessun collegamento a un repository). È la stessa strada del portfolio. I sorgenti del sito restano nel loro progetto: qui ci sono solo le intestazioni ([`_headers`](../../sites/tramontana/_headers)) e lo script di pubblicazione.

## Alternative considerate

| Alternativa | Perché scartata |
|---|---|
| nginx in sola lettura su `Docker-100`, dietro Tunnel e Traefik | Consuma memoria su un host pieno, il sito cade con il server, e i registri con gli IP sarebbero da gestire noi |
| Macchina dedicata | Sproporzionata per file statici |

## Aggiornare e tornare indietro

Il pacchetto `.tar.gz` deve avere accanto il suo `.sha256`.

```bash
scripts/sito-tramontana.sh publish /percorso/tramontana-sito.tar.gz
scripts/sito-tramontana.sh rollback
```

`publish` verifica l'impronta, rifiuta link e codice eseguibile lato Cloudflare, aggiunge `_headers` e carica. `rollback` riattiva la pubblicazione riuscita precedente a quella attiva; ripetuto, va ancora più indietro; per tornare avanti si ripubblica il pacchetto. Serve `CLOUDFLARE_API_TOKEN` (ambiente, oppure `.env.mcp` del checkout principale).

## Prima accensione (una volta sola)

1. `publish` del pacchetto definitivo.
2. Dominio `tramontana.alessandrogorla.it` sul progetto Pages (API `pages/projects/tramontana/domains`) e record CNAME proxato verso il sottodominio `pages.dev` del progetto.
3. Controllo sulla risposta vera: intestazioni, nessun `Set-Cookie`, nessuno script aggiunto, `mailto:` non riscritto, `http` che porta a `https`.

## Da tenere presente

- **Indirizzi senza `.html`**: Pages reindirizza `/pagina.html` a `/pagina`.
- **`*.pages.dev` è pubblico** come il dominio: ha `noindex`, non è nascosto.
- **Impostazioni di zona**: l'offuscamento delle email resta acceso per gli altri siti; qui lo blocca `Cache-Control: no-transform`. Anche Network Error Logging è di zona: Cloudflare aggiunge le intestazioni `nel` e `report-to`, con cui il browser gli segnala le richieste fallite.
- **Registri**: noi non ne conserviamo. Cloudflare tratta gli IP dei visitatori per servire le pagine e mostra statistiche aggregate di traffico; la durata la decide Cloudflare, non questo repository.
- **Cache breve su tutto**: i file non hanno un nome versionato. La zona ha Browser Cache TTL a 4 ore e lo applica ai file statici anche con `no-cache`: per questo CSS, JS, immagini e carattere rispondono `private, no-cache` (il browser ricontrolla con l'ETag, il bordo Cloudflare non conserva copie).
- **L'HTML non è compresso**: serve `no-transform`. Tolto il 28/12/2026 (i `mailto:` erano già protetti con `<!--email_off-->`), Cloudflare ha iniettato nelle pagine lo script antibot `/cdn-cgi/challenge-platform`: rimesso subito. Per riavere la compressione va spento quello script per questo solo nome, con una regola di configurazione che il token API usato non può creare.
- **`rollback` non sa se una pubblicazione è buona**: riattiva la precedente, qualunque sia. Dopo una pubblicazione sbagliata e corretta, ripubblicare una volta in più.
- **`nel` e `report-to` restano**: per toglierli per questo solo nome serve una regola di trasformazione, che il token API usato non può creare.

## Riferimenti

- [`sito-tramontana.sh`](../../scripts/sito-tramontana.sh), [`_headers`](../../sites/tramontana/_headers)
