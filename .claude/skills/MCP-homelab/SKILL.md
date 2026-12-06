---
name: MCP-homelab
description: Server MCP dell'homelab disponibili solo dentro questo repo (proxmox-casa, proxmox-gorla, authentik, cloudflare, paperless), più il server onepassword (scope user, 1Password Environments) — come sono configurati, dove stanno i segreti, come aggiungerne uno, come diagnosticarli.
when_to_use: Usala quando serve interrogare o modificare l'infrastruttura reale tramite MCP (Proxmox di Casa o della Ditta/Gorla, Authentik, Cloudflare), quando un server MCP del repo non parte o non autentica, quando il server MCP onepassword dà "desktop app is not running" / "IPC request failed" o si chiede cosa vede 1Password via MCP, quando bisogna ruotare un token in .env.mcp, o quando l'utente chiede di aggiungere un nuovo server MCP "solo per il repo homelab".
---

# MCP-homelab

Stato: **solo locale, non pubblicato**. I file sotto non vanno committati né
pushati finché l'utente non lo decide esplicitamente (la parte versionabile
sarebbe `.mcp.json`, `scripts/mcp/launch.sh` e questa skill; `.env.mcp` e
`.env.mcp.example` mai: contengono host e URL, che restano privati).

## Perché esiste

Prima i server MCP dell'homelab erano configurati a livello utente
(`~/.claude.json`, clone di proxmox-mcp-server in `~/Documents/proxmox/`):
disponibili in ogni progetto, con un solo Proxmox (Casa) e i segreti in un
`.env` fuori dal repo. Obiettivo: averli **solo quando si lavora in questo
repo**, uno per ogni dominio di guasto (le due region di ADR-005 hanno
Proxmox separati), con i segreti in un unico file locale.

## Architettura

| File | Ruolo | Versionabile |
|---|---|---|
| `.mcp.json` | Dichiarazione dei server, scope *project*: Claude Code li carica solo con cwd in questo repo | sì, nessun segreto |
| `scripts/mcp/launch.sh` | Legge `.env.mcp`, esporta a ogni server solo le sue variabili, avvia il server con versione pinnata | sì |
| `.env.mcp` | Segreti reali, permessi `600` | **no** (escluso da `.env.*` in `.gitignore`) |
| `.env.mcp.example` | Template con chiavi, host e utenti | **no**: host e URL restano privati (escluso da `.env.*`) |

Perché il wrapper: `.mcp.json` espande `${VAR}` solo dall'ambiente del
processo Claude Code, non da un file. Senza wrapper i segreti dovrebbero
stare in `.mcp.json` (versionato) o nell'ambiente della shell (globale,
contrario all'obiettivo).

Perché `source` senza `set -a`: le variabili lette restano locali alla
shell del launcher, e ogni `case` esporta solo le proprie. Il processo
Authentik non vede i token Proxmox e viceversa.

## I server

### proxmox-casa / proxmox-gorla

- Upstream: [ry-ops/proxmox-mcp-server](https://github.com/ry-ops/proxmox-mcp-server), Python, avviato con `uvx --from git+...@v2.4.0` (niente clone locale da mantenere). ~340 tool.
- Stesso codice, due istanze: il prefisso in `.env.mcp` (`PVE_CASA_*`, `PVE_GORLA_*`) viene rimappato sulle `PROXMOX_*` attese dal server.

| Istanza | Host | Utente/token | Ruolo |
|---|---|---|---|
| `proxmox-casa` | `PVE_CASA_HOST` (cluster `hp-laptop` + `thinkcentre`) | `Claude@pam!claude-mcp` (privsep) | `PVEAdmin` su `/` |
| `proxmox-gorla` | `PVE_GORLA_HOST` (`pve`, `dell-emc`) | `claude@pam!homelab-mcp` | creato a mano dall'autore (16/10/2026) |

Token e permessi sono creati a mano dall'autore: è un grant di permessi e
il classificatore di Claude Code blocca l'agente se prova a farlo. Con
`privsep 1` il token ha solo i permessi dati esplicitamente al token
(intersecati con quelli dell'utente), quindi servono ACL sia sull'utente sia
sul token. `PVEAdmin` non include gestione utenti/permessi
(`Permissions.Modify`, `Realm.*`): l'MCP non può darsi privilegi in più.
Verifica: `pveum acl list` sul nodo.

### authentik

- Upstream: [Samik081/mcp-authentik](https://github.com/Samik081/mcp-authentik), `npx @samik081/mcp-authentik@0.8.1`.
- `AUTHENTIK_URL` (in `.env.mcp`), `AUTHENTIK_ACCESS_TIER` = `full` (297 tool) o `read-only` (144).
- `AUTHENTIK_CATEGORIES` (opzionale) riduce i tool caricati, es. `core,flows,providers,policies`: ~300 tool costano contesto, conviene restringere.
- Token: Admin → Directory → Utenti → crea un service account `claude-mcp` (non usare il proprio utente: revoca e audit separati), aggiungerlo a un gruppo con i permessi necessari; poi Directory → Token e password app → *Crea*, intent **API**, utente `claude-mcp`, scadenza a scelta. Il valore va in `AUTHENTIK_TOKEN`.

### cloudflare

- Server remoto gestito da Cloudflare: `https://mcp.cloudflare.com/mcp` (Code Mode: `search` + `execute` su tutta l'API, più la documentazione).
- Esposto come server stdio da [mcp-remote](https://www.npmjs.com/package/mcp-remote) (`npx mcp-remote@0.14.3 ... --transport http-only`), che aggiunge `Authorization: Bearer <token>` letto da variabile d'ambiente: il token non compare né in `.mcp.json` né negli argomenti del processo.
- Prima versione con `"type": "http"` + `headersHelper` in `.mcp.json`: da terminale ok, ma nell'estensione VS Code il server risultava "needs authentication" (l'helper non veniva eseguito, o non dalla root del repo). Passando da `launch.sh` usa lo stesso percorso, già verificato, dei server stdio.
- Rispetto al plugin globale `cloudflare` (OAuth): stesso server (`mcp.cloudflare.com`, Code Mode `search`/`execute` su tutta l'API + `docs`), quindi copre anche quello che fanno `cloudflare-bindings` (Workers, KV, R2, D1, Hyperdrive), `-builds` e `-observability`, ma **solo entro lo scope del token**: solo account *Alessandro Gorla* e zona `alessandrogorla.it`. Permessi aggiunti il 16/10/2026 per coprire il plugin: Workers Scripts, KV, R2, D1, Hyperdrive, Pages, Workers Builds, Workers Observability, Account Analytics, Zero Trust read; a livello zona Workers Routes, Analytics e Logs. Verificati con un GET su ogni area (zone, DNS, tunnel, Access apps, Workers, KV, R2, D1, Hyperdrive, Pages, builds, Gateway, dispositivi, route, observability). Il plugin globale `cloudflare@cloudflare` è disattivato da allora (`claude plugin enable cloudflare@cloudflare --scope user` per riattivarlo): gli account Rotaract e Trimind non sono raggiungibili da questo server.
- R2 contiene i backup di Home Assistant (ADR, strategia 3-2-1): con R2 in Edit l'MCP può cancellarli. Mai operazioni di scrittura su R2 senza conferma esplicita dell'utente.
- Token: dashboard → My Profile → API Tokens → Custom token, account *Alessandro Gorla* e zona `alessandrogorla.it`. Permessi minimi utili: Account › Cloudflare Tunnel: Edit, Account › Access: Apps and Policies: Edit, Account › Account Settings: Read, User › User Details: Read, Zone › DNS: Edit, Zone › Zone: Read. Senza `Account Settings: Read` / `User Details: Read` il server risponde 403 `insufficient_scope` ("Token lacks required user:read or account:read scope") già all'`initialize`, anche se il token risulta `active` su `/user/tokens/verify`. Il plugin OAuth globale invece non ha "API Tokens: Edit", quindi non può creare questo token: va creato dalla dashboard. Il server può fare tutto ciò che il token permette, niente di più: lo scope del token *è* il controllo.
- Convive con il plugin globale `cloudflare` (OAuth, account multipli): questo è quello vincolato al token dell'homelab.

### paperless

- Server MCP di Paperless-ngx (HOME-52): `paperless-mcp` di tb1337 (MIT), nello stack paperless su Paperless-119, pubblico come `https://mcp-paperless.alessandrogorla.it/mcp`. Stesso server usato da Rakazo (voce `Paperless`, bot Andrea · Drive). Dettagli e limiti in `docker-compose/paperless/README.md`.
- Remoto con Bearer: `launch.sh` usa `mcp-remote` come per cloudflare. `.env.mcp`: `PAPERLESS_MCP_URL` e `PAPERLESS_MCP_TOKEN`, dove il token è la chiave A (`PAPERLESS_MCP_AUTH_TOKEN` su Infisical `prod/paperless`), non il token API di Paperless, che resta sul server.
- Poteri: il server agisce come l'utente `gorlix` (stesso token, vede e modifica tutti i documenti), con scrittura attiva e cancellazione spenta (`PAPERLESS_MCP_ENABLE_DELETE`, `PAPERLESS_MCP_READONLY` su Infisical, poi deploy di paperless).
- Diagnosi: `https://mcp-paperless.alessandrogorla.it/healthz` risponde 200 senza auth; `/mcp` senza Bearer risponde 401; 404 pubblico = route Traefik non deployata (`run.sh --limit "Traefik-110:localhost" -e '{"services":["traefik"]}'`, l'auto-deploy dei nodi remoti non gira). Log: `ssh pve-gorla 'pct exec 119 -- docker compose -f /opt/paperless/docker-compose.yml logs mcp'`.
- Ruotare il Bearer: nuovo valore su Infisical, deploy di paperless, poi aggiornare `.env.mcp` e la voce in Rakazo (un solo Bearer per tutti i client).

### onepassword (scope *user*, non del repo)

Unico server di questa pagina **non** dichiarato in `.mcp.json`: sta in
`~/.claude.json` (scope user), perché dipende dall'app desktop 1Password di
questa macchina e non da segreti del repo. Documentato qui perché è il punto
in cui si cerca quando un MCP non parte. Verificato funzionante il 16/10/2026.

**Cosa espone, e cosa no.** Solo i **1Password Environments** (gruppi di
variabili d'ambiente gestiti dall'app, funzione Labs). **Niente vault, niente
item, niente riferimenti `op://vault/item/field`**: i segreti infrastrutturali
di ADR-006 (vault `PVE-Automation`, letti via Connect su `pve-management`) e
quelli applicativi di ADR-007 (Infisical) non sono raggiungibili da qui. Per i
vault restano `op` CLI (desktop integration) o Connect.

| Tool | Tipo | Approvazione |
|---|---|---|
| `authenticate` | sessione, restituisce l'`account_id` richiesto da tutti gli altri | popup nell'app per la connessione |
| `list_environments` | lettura | — |
| `create_environment`, `rename_environment` | scrittura | — |
| `list_variables` | lettura, solo **nomi** delle variabili | popup per singolo Environment |
| `append_variables` | scrittura, aggiunge/aggiorna **valori** | popup per singolo Environment |
| `create_local_env_file`, `list_local_env_files` | `.env` montato su disco dall'app (Linux/macOS) | popup per singolo Environment |

Il server espone anche due resource (`1password://docs/getting-started`,
`1password://docs/environments-guide`) con la documentazione ufficiale.

Non confondere con il server `1password` (HTTP, `https://www.1password.dev/mcp`):
quello cerca solo nella documentazione pubblica per sviluppatori, non accede
all'account.

**Catena di connessione** (serve per capire gli errori):

```
Claude Code ──stdio──> /opt/1Password/1password-mcp
                         │  (setgid, gruppo onepassword-mcp)
                         └──abstract unix socket @1PASSWORD_MCP──> relay nell'app 1Password
                                                                     ├─ controllo GID effettivo del processo
                                                                     └─ popup di approvazione
```

L'app accetta il client solo se gira con GID effettivo `onepassword-mcp`:
è il modo in cui verifica che dall'altra parte del socket ci sia il binario
ufficiale e non un processo qualsiasi dell'utente. Stesso schema di `op`
(`onepassword-cli`) e `1Password-BrowserSupport` (`onepassword`).

**Setup (come fatto il 16/10/2026)**

1. App 1Password → `onepassword://settings/labs` → *MCP Server* → *Enable local MCP server*. Serve il flag `ai-local-mcp-server` sull'account: se l'esperimento non compare in Labs, non è abilitato. Nei log dell'app deve comparire `MCP integration is enabled, starting IPC server`.
2. Permessi del binario, che lo script `/opt/1Password/after-install.sh` (righe 145-173) dovrebbe impostare ma sul pacchetto di CachyOS non ha impostato:
   ```bash
   sudo groupadd -f onepassword-mcp
   sudo chgrp onepassword-mcp /opt/1Password/1password-mcp
   sudo chmod g+s /opt/1Password/1password-mcp
   sudo ln -sf /opt/1Password/1password-mcp /usr/bin/1password-mcp   # alias su PATH, facoltativo
   ```
   Atteso: `stat -c '%A %U:%G' /opt/1Password/1password-mcp` → `-rwxr-sr-x root:onepassword-mcp`.
3. Registrazione in Claude Code:
   ```bash
   claude mcp remove onepassword -s user   # se c'era la voce col vecchio path
   claude mcp add -s user onepassword -- /opt/1Password/1password-mcp
   ```
4. `/mcp` → `onepassword` → *reconnect* (vedi sotto: il processo va riavviato dopo il punto 2), poi `authenticate` e approvare il popup.

**Diagnosi.** Il messaggio d'errore lato MCP è spesso fuorviante: la causa
vera è nei log dell'app, `~/.config/1Password/logs/1Password_r*.log`
(relay) e `~/.config/1Password/logs/MCP/` (binario).

| Sintomo | Causa | Rimedio |
|---|---|---|
| Server *failed to connect*, `ENOENT ... onepassword-mcp` | Config col nome vecchio del binario (`onepassword-mcp`, rinominato `1password-mcp`). Lo script di installazione crea un symlink di compatibilità, qui assente | Punto 3 |
| `1Password desktop app is not running` con app aperta, log app senza righe MCP | Esperimento Labs spento | Punto 1 |
| `1Password desktop app is not running` con app aperta, log app: `Rejecting MCP connection: Linux peer effective GID check failed` | Binario senza setgid/gruppo `onepassword-mcp` | Punto 2 |
| `IPC request failed` dopo aver sistemato i permessi | Il processo MCP di Claude Code è partito **prima** del `chmod g+s`: il setgid si applica all'`exec`, il processo vecchio ha ancora il GID dell'utente | Reconnect da `/mcp` o riavvio di Claude Code. `pgrep -a 1password-mcp` mostra i processi da chiudere |

Smoke test senza Claude Code (processo nuovo, quindi col setgid; può far comparire il popup):

```bash
( printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"authenticate","arguments":{}}}'
  sleep 60 ) | timeout 65 /opt/1Password/1password-mcp | grep '"id":2'
```

Risposta attesa: `{"account_id":"..."}` con `isError:false`.

**Stato verificato il 16/10/2026**

- `authenticate`: ok, un solo account.
- `list_environments`: 3 Environments — `Grok Bot`, `Project-Trimind`, `PVE-management`. Il legame tra l'Environment `PVE-management` e la VM `pve-management` (ADR-006) non è verificato: non dedurlo dal nome.
- **Non verificato**: `list_variables` e i tool per singolo Environment. Il tentativo di leggere i nomi delle variabili di `PVE-management` è stato bloccato dal classificatore di auto mode di Claude Code (*Credential Exploration*): serve un'esplicita autorizzazione dell'utente, ed è giusto così. Nessun tool di scrittura provato.

**Da tenere presente**

- **Il setgid si perde probabilmente a ogni aggiornamento di 1Password**: il pacchetto sostituisce il binario e sul sistema attuale non ha rieseguito la parte MCP dello script. Dopo ogni update ricontrollare con `stat` e, se serve, rifare il punto 2. Non ancora osservato su un update reale.
- `append_variables` vuole i **valori** in chiaro come argomento: il segreto finisce nella conversazione e nel transcript. Stessa lezione dell'incidente Infisical di ADR-002: non usarlo per segreti veri; inserirli dall'app.
- `create_local_env_file` crea un `.env` montato su disco: mai dentro questo repo (gitleaks è una rete di sicurezza, non la difesa primaria).
- `account_id` ed `environmentId` sono identificativi di risorse reali: niente nei file versionati (regola di ADR-006). Si ottengono a runtime da `authenticate` / `list_environments`.
- È un esperimento Labs: tool, nomi e comportamento possono cambiare senza preavviso. Il rename `onepassword-mcp` → `1password-mcp` è già successo una volta.
- Funziona solo su questa macchina, con app aperta e sbloccata: non è un canale utilizzabile da `pve-management` o da automazioni.

## Prima attivazione

1. `.env.mcp` compilato (vedi sopra). Proxmox Casa è già pronto.
2. Riavviare Claude Code nel repo: alla prima apertura chiede di approvare i server di `.mcp.json` (scope project).
3. `/mcp` o `claude mcp list` dalla root del repo: i quattro server devono risultare connessi.

Smoke test manuale di un server stdio, senza Claude Code:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"0"}}}' \
  | timeout 60 bash scripts/mcp/launch.sh proxmox-casa
```

## Da tenere presente

- **Le modifiche via MCP scavalcano l'IaC.** Una LXC creata o modificata con `proxmox-gorla` non è in OpenTofu: al prossimo `plan` risulta drift, e su una LXC con dati il drift può diventare `forces replacement` (ADR-010). Su `dell-emc` usare l'MCP per leggere e diagnosticare; le modifiche strutturali passano da `infrastructure/opentofu`. Se serve una modifica al volo, riportarla poi nel `.tf` e verificare il plan.
- Stessa cosa per Authentik e Cloudflare: oggi non sono in IaC, quindi l'MCP è l'unica traccia della modifica. Annotarla.
- `PVEAdmin` può fermare, distruggere e ripristinare VM/LXC. Per sessioni di sola esplorazione mettere `PVE_*_READ_ONLY=true` (il server rifiuta ogni scrittura prima della rete). Difesa in profondità vera = token con ruolo `PVEAuditor`.
- `PROXMOX_VERIFY_SSL=false`: i nodi usano certificati self-signed in LAN. Accettabile solo perché il traffico resta in LAN/Tailscale.
- Versioni pinnate in `launch.sh` (`PROXMOX_MCP_REF`, `AUTHENTIK_MCP_VERSION`), non gestite da Renovate: aggiornare a mano dopo aver letto il changelog.
- `uvx`/`npx` scaricano dalla rete al primo avvio (poi cache): senza rete il primo avvio fallisce.
- Se l'agente modifica `.env.mcp` mentre il file è aperto nell'IDE, un salvataggio dal buffer vecchio annulla la modifica (successo il 16/10/2026: Gorla tornato a un utente inesistente → 401). Ricaricare dal disco prima di salvare.
- Tutti i token di `.env.mcp` sono segreti di livello infrastrutturale. Se il file finisce fuori dalla macchina, ruotarli tutti (Proxmox: `pveum user token remove`, Authentik/Cloudflare dalla UI).
- Il vecchio server `proxmox` a livello utente è stato rimosso il 16/10/2026 (`claude mcp remove proxmox -s user`). Il clone in `~/Documents/proxmox/proxmox-mcp-server` e il suo `.env` (con il token Casa) restano su disco: non servono più, cancellarli o almeno svuotare il `.env`.

## Aggiungere un nuovo server

1. Nuovo `case` in `scripts/mcp/launch.sh`: validare le variabili richieste, esportare solo quelle, `exec` del server con versione pinnata.
2. Chiavi in `.env.mcp.example` (vuote per i segreti) e valori in `.env.mcp`; entrambi restano fuori da git.
3. Voce in `.mcp.json` che chiama `bash scripts/mcp/launch.sh <nome>`.
4. Sezione in questa skill: upstream, token e permessi minimi, limiti.
5. `git check-ignore -v .env.mcp` prima di qualunque commit.
