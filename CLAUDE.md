# Contesto progetto: Homelab Portfolio

Questo file fornisce contesto persistente per Claude Code su questo repository. Leggerlo interamente prima di proporre modifiche a struttura, documentazione o configurazioni.

## Obiettivo del progetto

Repository GitHub pubblico che documenta e — progressivamente — definisce come codice (GitOps) l'homelab personale dell'autore. Ha esplicitamente uno **scopo di portfolio tecnico** da mostrare in CV/colloqui: la qualità e l'onestà della documentazione contano quanto il codice stesso.

## Hardware (fisso, non modificare senza conferma esplicita)

| Nodo | CPU | Ruolo |
|---|---|---|
| `dell-emc` | 16 × Intel Xeon Silver 4110 @ 2.10GHz | Produzione + sperimentazione + k8s (WIP) |
| `hp-laptop` | 4 × Intel Core i5-6200U @ 2.30GHz | Hub domotico, Traefik, Tailscale, AdGuard primario |
| `thinkcentre` | 4 × Intel Core i3-4130 @ 3.40GHz | Frigate NVR, AdGuard backup |

Tutti e 3 su **Proxmox VE**.

**Topologia multi-sito (2 region) — vedi ADR-005:**
- **Region A — Casa:** `hp-laptop` + `thinkcentre` in **cluster Proxmox** sulla stessa LAN. Cloudflare Tunnel proprio + Traefik su `hp-laptop`. Tailscale **solo** su `hp-laptop`.
- **Region B — Ditta:** `dell-emc` Proxmox **standalone**, VLAN dedicata dietro firewall Cisco **gestito da terzi** (rete non controllata dall'autore). Cloudflare Tunnel ad-hoc + Traefik propri. Nodo Tailscale proprio.
- **Interconnessione:** overlay Tailscale `hp-laptop` ↔ `dell-emc`. `thinkcentre` niente Tailscale (raggiungibile solo dentro LAN casa).
- Ogni region ha esposizione indipendente (tunnel + Traefik propri): domini di guasto separati, nessuna porta in ingresso, solo traffico in uscita. Vincolo chiave: la rete della Region B non è modificabile dall'autore.

## Servizi attuali per nodo

**hp-laptop**
- Home Assistant (hub domotica — componente di punta, da documentare con cura). Backup 3-2-1 multi-destinazione: Cloudflare R2 (2 copie: milestone + daily), Google Drive (4 copie: milestone, daily, parziali solo-Zigbee), copia locale sul dispositivo
- Traefik (reverse proxy)
- Tailscale
- AdGuard Home (istanza primaria/origin)
- Cloudflare Tunnel

**thinkcentre**
- Frigate (videosorveglianza)
- AdGuard Home (istanza backup/replica)

**dell-emc**
- Bot pubblici (hosting)
- Nextcloud (backup su S3 Cubbit)
- Authentik (SSO centralizzato)
- Monitoring infrastruttura
- Karakeep (bookmark manager, successore di Hoarder) — su `Docker-100`, pubblico come `karakeep.alessandrogorla.it` via Cloudflare Tunnel `Gorla` → Traefik-110 → `192.168.10.100:3020`; segreti su Infisical `prod/karakeep`, signup chiuso di default, tagging AI via OpenRouter, backup notturno su `pve` fuori dalla LXC (stessi limiti di PACA: non 3-2-1)
- Vault di Carlo (CRM dei contatti personali per il bot Rakazo Carlo, HOME-56) — su `Docker-100`, stack `carlo-vault`: note markdown in formato Obsidian servite da `@bitbonsai/mcpvault` dietro mcp-proxy (`192.168.10.100:3034`, pubblico come `mcp-carlo.alessandrogorla.it`, token Bearer); un sidecar git committa ogni 5 minuti e fa push su un repo GitHub privato (storico + copia fuori sede, niente backup su `pve`); segreti su Infisical `prod/carlo-vault`
- PACA (project management AI-native) — su LXC dedicata `Paca-120`, isolata da `Docker-100` per il rischio `docker.sock` di `agent-runner` (vedi ADR-009)
- Runner CI su LXC dedicata `GitlabRunner-114` (`192.168.10.114`): GitLab (`gitlab-runner`) e, dal 27/12/2026, GitHub Actions per il solo repo privato `gorlix/Calendar` (`github-runner`, un job alla volta, registrazione a mano: vedi i commenti nel compose; cartella di lavoro e SDK Android su un disco a parte da 100 GB, mp0 su `NextcloudAle`). I job hanno `docker.sock`, quindi sono root sulla LXC e i due runner si vedono a vicenda; nessun firewall Proxmox verso la LAN. Mai collegarlo a un repo pubblico (HOME-114)
- Runner GitHub Actions self-hosted + staging di `project_minder` — su LXC dedicata `Minder-130`, stesso schema di isolamento di `Paca-120`; unità creata ma runner e stack non ancora installati (vedi ADR-011)
- OpenMausBot (harness self-hosted che fa girare agenti AI come bot in una chat, con shell reale) — su LXC dedicata `Maus-117` (`192.168.10.117`), pubblico come `maus.alessandrogorla.it` via Cloudflare Tunnel `Gorla` → Traefik-110 → `192.168.10.117:8080` (Caddy), auth = pairing del server (niente Authentik forward-auth); prima unità chiusa dal firewall Proxmox (`firewall.tf`: ingresso solo da Traefik-110 e SSH da `pve-management`, niente reti private in uscita, richiede firewall datacenter attivo), backup notturno best-effort su `pve` fuori dalla LXC (stessi limiti di PACA/Karakeep: non 3-2-1, contiene token degli engine), niente automerge Renovate (pre-1.0); dal 22/11/2026 anche host Docker dei desktop dei bot ("Self-hosted VPS computers") via SSH come `omb-docker` con sshd vincolato (ruolo `omb_vps_host`), quindi un bot può arrivare a root sull'LXC, scelta accettata (vedi ADR-012)
- Rakazo (bot in chat con un "computer" Docker per bot: desktop + Chromium guidati dall'agente) — su LXC dedicata `Rakazo-118` (`192.168.10.118`), disco su `Storage` (LVM thick) e non sul thin pool, pubblico come `rakazo.alessandrogorla.it` via Cloudflare Tunnel `Gorla` → Traefik-110 → `192.168.10.118:5173`, stesso firewall Proxmox di `Maus-117`, egress dei computer `restricted`, signup chiuso (account con `bootstrap-owner`), segreti su Infisical `prod/rakazo` (`ENCRYPTION_KEY` anche su 1Password), backup notturno su `pve` (non 3-2-1), niente automerge Renovate (pre-1.0) (vedi ADR-013)
- LXC ospite (vmid 121, `192.168.10.121`, `guest.tf`, fuori da `var.containers` e da Ansible) concessa a una persona esterna con sudo, Docker, Tailscale e Cloudflare Tunnel suoi: unprivileged, kernel condiviso con `pve` come rischio accettato; firewall Proxmox (in ingresso solo SSH da `pve-management`, in uscita nessuna rete privata); nome utente e chiavi in `guest.auto.tfvars` su `pve-management`, fuori da git; niente backup, a carico dell'ospite; revoca con `pct stop`, oppure togliendo la voce e facendo `apply` (vedi ADR-014)
- Calendario, beta (app calendario personale, repo separato) — su VM Rocky 10 dedicata `Calendar-142` (`192.168.10.142`), pubblica come `betacalendar.alessandrogorla.it` via Cloudflare Tunnel `Gorla` → Traefik-110 → `192.168.10.142:8080`; il codice lo pubblica il progetto con `pubblica.sh` via SSH da `Claude-140`, non Ansible; firewall Proxmox senza uscita verso reti private; backup non ancora attivo (vedi ADR-020)
- Nodi Kubernetes (work in progress)
- Traefik (reverse proxy della Region B)
- Cloudflare Tunnel (ad-hoc per la Region B)
- Tailscale (nodo di interconnessione con la Region A)

## Stack tecnologico deciso

| Area | Strumento | Stato |
|---|---|---|
| Provisioning | OpenTofu (`bpg/proxmox` provider) | Implementato per `dell-emc` (`Docker-100`, `Traefik-110`) — `hp-laptop`/`thinkcentre` non ancora |
| Config management | Ansible | Implementato per `dell-emc` — stessa estensione mancante di sopra |
| Servizi | Docker Compose, tracciato direttamente in `docker-compose/` (ADR-008) | Versionato e sanitizzato per gli 11 servizi di `dell-emc` — Region A (Home Assistant, AdGuard, Frigate) non ancora |
| Aggiornamenti automatici | Renovate self-hosted (minor/patch in automerge, major e immagini stateful dietro approvazione manuale) + timer systemd per il deploy | Implementato per `dell-emc` (ADR-008) |
| Orchestrazione | Kubernetes + Flux CD | WIP, non ancora iniziato per davvero |
| DNS HA | AdGuard Home + **Keepalived/VRRP** (failover IP) + **adguardhome-sync** (bakito/adguardhome-sync, sync config origin→replica) | Documentato in ADR-001 |
| Esposizione pubblica | Cloudflare Tunnel + Traefik | Implementato (ADR-002) |
| Secret management | **1Password** (Connect self-hosted su `dell-emc`/`pve-management`, non su hp-laptop come originariamente ipotizzato) per i segreti infrastrutturali; **Infisical** self-hosted per gli `.env` applicativi dei servizi Docker Compose | Implementato (ADR-006, ADR-007) |
| Documentazione | MkDocs Material + GitHub Pages | Da impostare |
| CI | GitHub Actions (lint, validate, gitleaks) | Da impostare — gitleaks già attivo come pre-commit hook locale (repo + `pve-management`), non ancora in CI su GitHub |

## Struttura repository

```
homelab/
├── README.md
├── renovate.json               # config Renovate (ADR-008)
├── docs/
│   └── adr/                   # Architecture Decision Records
├── infrastructure/              # ansible/+opentofu/, tracciata direttamente come
│   │                            # docker-compose/ (ADR-008) — stesso path usato
│   │                            # per l'esecuzione reale su pve-management.
│   ├── opentofu/
│   │   └── nodes/{dell-emc,hp-laptop,thinkcentre}/
│   └── ansible/
├── scripts/                    # gitleaks hook, timer auto-deploy (ADR-008)
├── .claude/skills/              # skill per scaffoldare nuovi servizi già sanitizzati
├── docker-compose/              # stessa cartella, stesso nome, dei nodi reali (es. /opt/docker-compose
│   │                            # su pve-management) — tracciata direttamente, non una copia separata
│   │                            # (ADR-008). Servizi reali oggi: 1password-connect, infisical,
│   │                            # linkwarden, monitoring, traefik, hawser, Semaphore, renovate, paca, karakeep, openmausbot, rakazo, carlo-vault.
│   ├── traefik/
│   ├── adguard/                # non ancora versionato (Region A)
│   │   ├── keepalived/
│   │   └── sync/              # config adguardhome-sync
│   ├── frigate/                # non ancora versionato (Region A)
│   ├── nextcloud/               # non ancora versionato
│   ├── authentik/               # non ancora versionato
│   └── monitoring/
├── kubernetes/
├── home-assistant/
└── .github/workflows/
```

## ADR scritti finora

- **ADR-000** — Metodologia di lavoro e uso di strumenti AI (meta-ADR, leggere per capire come trattare l'assistenza AI in questo repo)
- **ADR-001** — DNS HA con Keepalived/VRRP + adguardhome-sync
- **ADR-002** — Esposizione pubblica con Cloudflare Tunnel
- **ADR-005** — Topologia multi-sito (2 region) e separazione dei ruoli tra i nodi
- **ADR-006** — Secret management infrastrutturale con 1Password Connect
- **ADR-007** — Gestione delle variabili d'ambiente applicative con Infisical
- **ADR-008** — Versionamento docker-compose, aggiornamenti automatici (Renovate), deploy automatico
- **ADR-009** — PACA su LXC dedicata (`Paca-120`), per isolare il rischio `docker.sock` di `agent-runner`
- **ADR-010** — Persistenza dei dati fuori dalla LXC, dopo la perdita dei dati di produzione di PACA (14-17/09/2026): leggere prima di toccare `variables.tf`/`main.tf` di una LXC con dati
- **ADR-011** — `Minder-130`, LXC dedicata per il runner di staging di project_minder, esposta via Cloudflare Tunnel
- **ADR-012** — OpenMausBot su LXC dedicata `Maus-117` chiusa dal firewall Proxmox
- **ADR-013** — Rakazo su LXC dedicata `Rakazo-118`, disco fuori dal thin pool, firewall condiviso con `Maus-117`
- **ADR-014** — LXC ospite isolata (vmid 121) concessa a una persona esterna: firewall Proxmox, kernel condiviso come rischio accettato, dati dell'ospite fuori dal repo
- **ADR-020** — `Calendar-142`, VM dedicata alla beta di Calendario, pubblicata dal progetto via SSH
- **ADR-021** — sito di Tramontana (`tramontana.alessandrogorla.it`) su Cloudflare Pages, pubblicato con `scripts/sito-tramontana.sh`

## ADR ancora da scrivere (menzionati nel README come placeholder)

- ADR-003 — Authentik come SSO centralizzato
- ADR-004 — Strategia di backup 3-2-1 Nextcloud su S3 Cubbit

## Convenzioni stabilite

**Formato ADR:** Contesto → Decisione → Alternative considerate → Conseguenze → Riferimenti. Includere sempre una sezione "Da tenere presente" onesta sui limiti reali della soluzione, non solo i pregi.

**Commit:** Conventional Commits (`feat(traefik): ...`, `docs(adr): ...`). Dove l'assistenza AI è stata sostanziale nella stesura di un documento, segnalarlo nel messaggio, es: `docs(adr): draft AI-assisted, reviewed and edited by author` (vedi ADR-000).

**Regola d'oro per ogni file pubblicato (config, non solo doc):** prima di ogni commit, l'autore deve poter spiegare il file riga per riga senza guardarlo. Claude Code non deve generare configurazioni che l'utente non ha revisionato e compreso — se propone una configurazione complessa, deve accompagnarla con una spiegazione chiara del *perché*, non solo del *cosa*.

**Tracking del lavoro:** bug, decisioni, fix e piani approvati si tracciano sul progetto PACA "Homelab" (prefisso `HOME`) seguendo la skill di repo `.claude/skills/paca-workflow/SKILL.md`, che contiene ID di stati, tipi ed epic, priorità e regole per i subagent. Server MCP da usare: `paca-homelab` (scope local, fuori dal repo), non `paca`.

**Segreti:** nessun valore in chiaro nel repo. Solo riferimenti `op://vault/item/field` risolti a runtime con 1Password CLI/Connect, o segreti applicativi su Infisical (ADR-007). Gitleaks come pre-commit hook (repo locale e checkout su `pve-management`) è rete di sicurezza aggiuntiva, non la difesa primaria — CI su GitHub ancora da impostare. Attenzione anche a segreti "impliciti": IP pubblici, MAC address, coordinate GPS in config Home Assistant, serial number nei log — vanno sanitizzati a mano. Anche identificativi non tecnicamente segreti ma specifici di una risorsa reale (es. un id di vault) vanno evitati come default hardcoded in script versionati — vedi ADR-006.

**Modifiche a OpenTofu che toccano una LXC con dati (ADR-010):** con il provider `bpg/proxmox`, cambiare `initialization.user_account.keys` o aggiungere un blocco `mount_point` marca `# forces replacement`: la LXC viene distrutta e ricreata con disco nuovo, non aggiornata sul posto. Prima di ogni `apply`: `plan`, cercare `forces replacement` per ogni container, e se c'è, un dump verificato copiato fuori dalla LXC. Non dichiarare mai "in-place" senza averlo visto nel plan. I mount (`pct set`) sono gestiti fuori banda e il container resource ha `lifecycle { ignore_changes = [mount_point] }`: senza, il mount aggiunto a mano risulterebbe drift e il plan sostituirebbe la LXC (visto il 09/10/2026 su `Paca-120`). Non rimuovere mai l'`ignore_changes` senza aver riletto il plan. Per deployare un solo servizio con Ansible: `run.sh --limit "<Host>:localhost" -e '{"services":["<nome>"]}'` (con `--limit <Host>` da solo i play su localhost, cioè chiavi 1Password e Infisical, vengono saltati). Un host per volta: `-e services` sostituisce la lista di ogni host del limit, e con due host insieme entrambi ricevono tutti i servizi (HOME-59, il 17/11/2026 traefik è finito su Docker-100); `site.yml` ora lo blocca. Se un `apply` con provisioner Ansible fallisce, Tofu stampa le chiavi private SSH di tutti i container: chiedere all'utente solo le ultime righe dell'output (PLAY RECAP / task fallito) e rieseguire il deploy con `infrastructure/ansible/run.sh`, non con un nuovo `tofu apply`.

**Niente emoji nella documentazione.** README, ADR, note del vault e diagrammi non usano emoji decorative (né nei titoli né nelle tabelle di stato): testo semplice, più professionale e stabile per anchor e rendering. Le frecce tipografiche (`→`, `↔`) e i simboli tecnici non sono emoji e restano ammessi.

## Domande aperte / decisioni non ancora prese

- `adguardhome-sync`: modalità cron o webhook? (da decidere — per un caso analogo, il deploy automatico dei docker-compose, si è scelto polling via timer systemd invece di webhook, vedi ADR-008: stesso ragionamento probabilmente applicabile anche qui)
- Autenticazione VRRP tra i nodi Keepalived (consigliata, da verificare se già impostata)

## Roadmap (fasi)

1. **Fatto** — Documentazione architetturale e ADR (000, 001, 002, 005, 006, 007, 008 — 003/004 ancora in programmazione)
2. **Fatto per `dell-emc`** — OpenTofu per provisioning Proxmox (`Docker-100`, `Traefik-110`) — `hp-laptop`/`thinkcentre` ancora da fare
3. **Fatto per `dell-emc`** — Ansible playbook — stessa estensione mancante
4. **Fatto per `dell-emc`** — Migrazione secret management su 1Password Connect + Infisical, in produzione
5. **Fatto per `dell-emc`** — Docker Compose versionato e sanitizzato (`docker-compose/`), aggiornamenti automatici con Renovate, deploy automatico via timer systemd — Region A ancora da versionare
6. **Da fare** — MkDocs Material + GitHub Pages
7. **Da fare** — CI reale su GitHub Actions (gitleaks già attivo solo come pre-commit hook locale)
8. **Da fare** — Cluster k8s gestito in GitOps con Flux

## Tono e stile richiesti nella documentazione

Italiano, tono professionale ma personale (non aziendalese). Onestà sui trade-off e sui limiti reali di ogni soluzione — è parte del valore da portfolio, non un difetto da nascondere. Evitare di far sembrare tutto già completo o perfetto: la roadmap con item ancora da fare è un punto di forza, non di debolezza.
