---
aliases:
  - ADR-015
  - Claude-140
  - Claude Code server
tags:
  - adr
  - security
  - networking
  - region/ditta
  - service/claude-code
status: proposto
date: 2026-12-01
related:
  - "[[005-topologia-multi-sito]]"
  - "[[006-1password-connect]]"
  - "[[007-infisical-env-management]]"
  - "[[009-paca]]"
  - "[[010-persistenza-dati-fuori-dalla-lxc]]"
  - "[[012-openmausbot]]"
  - "[[014-lxc-ospite]]"
---

# ADR-015: Server Claude Code self-hosted su VM dedicata `Claude-140`

| | |
|---|---|
| **Stato** | Proposto: bozza di progetto, niente ancora creato (nessuna VM, nessun token, nessuna regola firewall) |
| **Data** | 2026-12-01 |
| **Nodi coinvolti** | `dell-emc` (nuova VM `Claude-140`, vmid e IP da confermare su `pve`) |
| **Task** | HOME-75 |

## Contesto

Voglio l'equivalente self-hosted delle sessioni cloud di Claude Code: una macchina sempre accesa dove sessioni Claude Code lavorano sui miei progetti (repo su GitHub e su GitLab) anche di notte, e che posso pilotare dal computer del lavoro.

I requisiti che guidano tutte le scelte sotto:

- **Vedere tutto, non un terminale.** Dal PC del lavoro devo vedere tutte le sessioni aperte su tutti i progetti, aprirne di nuove e rispondere alle richieste di permesso. Una singola finestra SSH non basta.
- **Niente lavoro sul PC del lavoro.** Lì non devono finire clone, segreti o chiavi. Sul PC ho pieno controllo e posso installare client (Tailscale, app Claude), ma i dati restano sul server.
- **Account: il mio abbonamento Max personale.** Nessuna spesa aggiuntiva: vanno bene i piani gratuiti di Tailscale e Cloudflare e software open source self-hosted, non servizi o relay a pagamento.
- **Autonomia mista per progetto.** Alcuni repo li lascio lavorare da soli, altri devono chiedermi conferma.

Il problema vero non è "dove gira Claude", ma che una sessione autonoma con shell, credenziali git e accesso a Internet è il bersaglio ideale per una prompt injection: basta un README, una issue o una pagina web scritti per farle eseguire comandi. Il progetto deve partire da qui, come per OpenMausBot ([ADR-012](012-openmausbot.md)).

### Cosa offre oggi Claude Code (verificato sulla documentazione il 01/12/2026)

- **Remote Control.** `claude remote-control` in modalità server registra la macchina su claude.ai: le sessioni compaiono nella lista di claude.ai/code e nell'app (desktop e mobile), con stato online, e se ne possono avviare di nuove dal browser. `--capacity` limita le sessioni concorrenti (default 32), `--spawn worktree` dà a ogni sessione un git worktree. Solo HTTPS in uscita, nessuna porta in ingresso. Richiede un piano Pro/Max/Team/Enterprise, non funziona con una API key. Il server lavora nella cartella in cui parte, quindi serve un processo per repo. Se la rete cade per circa 10 minuti il processo esce; rilanciato nella stessa cartella riprende le sessioni entro circa 4 ore. I transcript sono salvati sui server Anthropic, l'esecuzione e i file restano sulla macchina.
- **Login.** `claude setup-token` (token di un anno) **non** abilita Remote Control: serve il login interattivo. Le credenziali stanno in `~/.claude/.credentials.json` (permessi 0600), la scadenza si legge con `claude auth status`.
- **Sessioni in background.** `claude --bg`, `claude agents`, `claude attach` gestiscono più sessioni sullo stesso host tramite un supervisor locale. Non è documentato che compaiano su claude.ai/code: valgono solo via terminale.
- **Ambienti self-hosted per claude.ai/code.** Esistono, ma solo per i piani Team ed Enterprise: con un Max personale no.
- **Permessi.** `bypassPermissions` è indicato solo per ambienti isolati senza Internet e rifiuta di partire come root. L'**auto mode** fa decidere un classificatore separato (che "non garantisce sicurezza"). Il **sandbox** Bash su Linux usa bubblewrap e un proxy di rete con lista di domini consentiti, ma copre solo i comandi Bash, non i tool sui file, gli MCP o gli hook. Le managed settings in `/etc/claude-code/managed-settings.json` hanno la precedenza su tutto.
- **Notifiche.** Hook `Notification` (`permission_prompt`, `idle_prompt`) e `Stop`; Remote Control ha anche notifiche push native nell'app.

## Decisione

### 1. Accesso principale: Remote Control in modalità server

Un'unità systemd per progetto, `claude-rc@<progetto>.service`, che lancia `claude remote-control --spawn worktree --capacity <N>` nella cartella del repo, con `Restart=always` per coprire l'uscita dopo un'interruzione di rete.

Dal PC del lavoro apro claude.ai/code nel browser (o l'app Claude): vedo tutte le sessioni di tutti i progetti in una lista sola, ne apro di nuove, rispondo ai permessi. Sul PC resta solo la sessione di claude.ai. Attivo "Trusted Devices" sull'account, così ogni browser va iscritto con passkey.

È la scelta principale perché è l'unica che soddisfa "tutte le sessioni" senza che io esponga niente: nessuna porta, nessun tunnel, nessun software di terzi con una shell dietro. Il costo è che la lista e i transcript passano da Anthropic, che comunque vede già ogni prompt e risposta.

### 2. Accesso di riserva: Tailscale SSH

La VM entra nel tailnet con `tag:claude`. ACL: solo i miei dispositivi verso `tag:claude`, e `tag:claude` verso nessuno. Tailscale SSH evita chiavi SSH sul PC del lavoro: l'identità è quella del tailnet. Serve per il terminale completo, per l'agent view (`claude agents`, `attach`), per il login iniziale e le emergenze. Sessioni terminale in tmux.

### 3. Interfaccia open affiancata: CloudCLI UI, solo dentro il tailnet

[CloudCLI UI](https://github.com/siteboon/claudecodeui) (AGPL-3.0, gratuita, nessun relay o cloud obbligatorio) mostra in una vista sola progetti e sessioni letti da `~/.claude`, gestisce le richieste di permesso nella UI, apre nuove sessioni e ha editor, git e terminale. Usa la `claude` già loggata tramite l'Agent SDK.

La uso accanto a Remote Control, non solo come ripiego: dà editor, git e terminale nella stessa vista, regge anche se Remote Control ha un problema lato Anthropic, ed è una strada in cui tutto resta sull'homelab. Vincoli:

- in ascolto **solo** sull'interfaccia Tailscale, niente tunnel Cloudflare né Traefik;
- servizio con l'utente `claude`, non root, cartelle limitate a quelle dei progetti;
- versione fissata (almeno 1.37.x) e niente automerge di Renovate: a marzo 2026 ha avuto tre advisory critici (RCE non autenticata via WebSocket, iniezione di comandi nelle route git), corretti dalla 1.25.0.

### 4. VM e non LXC: `Claude-140`

Debian 13 da cloud-init, 6 vCPU, 16 GB di RAM, 100 GB su `Storage` (LVM thick, come `Rakazo-118`, non sul thin pool). Su `pve` sono in uso circa 25 GB di RAM su 50: resta margine.

Tutte le altre unità sono LXC; qui no, per due motivi. Le sessioni eseguono codice deciso da un modello che legge contenuti non fidati: con una LXC un exploit del kernel esce su `pve` (il rischio accettato in [ADR-014](014-lxc-ospite.md) per un ospite umano, che qui non voglio accettare per un agente). E i progetti useranno Docker per test e build: dentro una VM il daemon Docker è della VM, senza il problema di `docker.sock` di [ADR-009](009-paca.md).

### 5. Separata da `Maus-117`

OpenMausBot fa girare anch'esso la CLI `claude`, ma ha un livello di fiducia diverso: è pre-1.0, ha un gap documentato nel permission broker e dal 22/11 un suo bot può arrivare a root sull'LXC ([ADR-012](012-openmausbot.md)). Mettere lì le credenziali dei miei repo allargherebbe il danno di una compromissione a tutti e due i sistemi. Del lavoro su `Maus-117` riuso il **modello**: firewall Proxmox, backup su `pve`.

### 6. Rete: firewall Proxmox come `Maus-117`

Stesse regole del gruppo `isolated` in `firewall.tf`, estese alla VM:

- **Ingresso** (policy `DROP`): solo SSH da `pve-management` per Ansible. Tailscale non ha bisogno di porte in ingresso.
- **Uscita**: DNS verso il gateway, poi `DROP` su tutte le reti private (`10/8`, `172.16/12`, `192.168/16`, `100.64/10`, link-local), il resto verso Internet. Il blocco di `192.168/16` copre anche la rete aziendale dietro il Cisco ([ADR-005](005-topologia-multi-sito.md)).
- `ipfilter` attivo.

Il filtro fine dell'uscita (solo GitHub, GitLab, registri npm/pip, API Anthropic) non lo faccio sul bridge, dove servirebbero IP che cambiano, ma con il sandbox di Claude Code (`allowedDomains`) per i progetti autonomi.

### 7. Autonomia per progetto

Ansible genera la configurazione da una mappa `progetti` (nome, URL, piattaforma, `trusted`):

- managed settings globali con `disableBypassPermissionsMode: "disable"`: nessuna sessione può passare a `bypassPermissions`;
- progetti `trusted: true`: `defaultMode: auto`, sandbox attivo con `failIfUnavailable: true` e domini consentiti;
- gli altri: modalità `default`, ogni azione rischiosa chiede conferma e mi arriva come notifica.

### 8. Credenziali Claude

Login con `/login` una volta, a mano, come utente `claude` (mai root), via Tailscale SSH. `~/.claude/.credentials.json` resta 0600 ed è escluso dai backup. Un timer systemd legge `claude auth status` ogni giorno e avvisa su Gotify quando la scadenza si avvicina, perché a login scaduto Remote Control si disconnette e le sessioni si fermano in silenzio.

### 9. Accesso ai repo

- **GitHub**: un token fine-grained limitato ai repo della mappa, con permessi `contents` e `pull requests` in scrittura, niente amministrazione. In alternativa una deploy key per repo, se un progetto non ha bisogno di aprire PR.
- **GitLab**: un project access token per progetto, `write_repository`, più `api` solo dove servono le merge request.
- Ruleset o branch protection su `main` di ogni repo: le sessioni lavorano su branch e aprono PR/MR, il merge resta mio.
- Token in 1Password ([ADR-006](006-1password-connect.md)), portati sulla VM da Ansible per `gh`/`glab` e il credential helper di git, mai in chiaro nel repo.

**Progetti iniziali** (01/12/2026), tre in tutto:

- questo repo, su GitHub;
- il sito di un'associazione, su GitHub ma dentro un'organizzazione: un token fine-grained con l'organizzazione come proprietaria richiede l'approvazione di un amministratore dell'organizzazione, altrimenti si ripiega su una deploy key con scrittura;
- un progetto di lavoro multi-repo su GitLab: cinque repo in un gruppo, che in locale stanno in una cartella di lavoro comune. Qui conviene un solo server Remote Control nella cartella comune (`--spawn same-dir`, perché la cartella non è un repo git) invece di cinque, così una sessione vede tutti i repo come succede sul portatile. Sulla VM si clonano solo i repo, non i file sciolti della cartella di lavoro locale (note, script, `.env`).

L'elenco concreto (nomi, URL, `trusted`) non sta nel repo pubblico: vive in un file di variabili su `pve-management` ignorato da git, come `guest.auto.tfvars` per [ADR-014](014-lxc-ospite.md).

Da verificare prima dei token GitLab: su gitlab.com i project e group access token potrebbero richiedere un piano a pagamento, contro il vincolo di costo zero. Alternative gratuite: deploy key con scrittura per ogni repo (basta per push dei branch) più, solo se servono le merge request via API, un token personale di un utente dedicato limitato al gruppo.
- gitleaks come hook pre-commit globale (`core.hooksPath`) per tutti i repo della VM.

### 10. Notifiche e tracking

Notifiche push native di Remote Control nell'app, più hook `Notification` e `Stop` che chiamano Gotify (`gotify.alessandrogorla.it`, token dell'app su Infisical, [ADR-007](007-infisical-env-management.md)). Per i progetti tracciati su PACA, server MCP PACA a scope local per repo, come fa la skill `paca-onboarding`.

### 11. Backup e compromissione

Il lavoro vive su git: le sessioni fanno push frequenti sui branch. Backup notturno di `~/.claude` (transcript, impostazioni, memoria; esclusa `.credentials.json`) verso `/var/lib/pve-persistent/claude-backups` su `pve`, come le altre unità ([ADR-010](010-persistenza-dati-fuori-dalla-lxc.md)): non 3-2-1.

Se la VM è compromessa, nell'ordine: revoca dei token GitHub e GitLab, logout dei dispositivi da claude.ai, rimozione del nodo dal tailnet, `tofu destroy` e ricreazione da IaC. Nessun segreto della VM serve ad altre unità, quindi il danno resta nei repo della mappa.

## Alternative considerate

### Accesso dal PC del lavoro

| Alternativa | Perché scartata o ridimensionata |
|---|---|
| Solo Tailscale SSH + tmux | Funziona, ma è un terminale: niente vista d'insieme delle sessioni. Resta come riserva. |
| Terminale web (ttyd, Zellij web) dietro Cloudflare Access | Una shell esposta su Internet; ttyd è fermo dal 2024; Zellij web non ha una vista di tutte le sessioni. |
| code-server / openvscode-server | IDE completo, ma una finestra per cartella e nessun supporto verificato per l'estensione Claude Code. |
| VS Code tunnels | Richiede un account Microsoft o GitHub su entrambi i lati e la licenza del server ne vieta l'uso come servizio ospitato. |
| Happy (app con relay self-hostable) | App native e cifratura end-to-end, ma la CLI è in maintenance mode, le app inviano analytics PostHog e il relay è in riscrittura. Seconda scelta se servirà un'app mobile dedicata. |
| Sidus | Interessante (tmux, SSO Authentik), ma ha sei settimane, un solo autore, sudo senza password di default e i permessi si gestiscono solo nel terminale. |
| Ambienti self-hosted di claude.ai/code | Solo Team ed Enterprise. |

### Dove far girare le sessioni

| Alternativa | Perché scartata |
|---|---|
| LXC `Claude-1xx` come le altre unità | Kernel condiviso con `pve`, e Docker annidato in LXC unprivileged. Accettabile per un ospite umano (ADR-014), non per un agente esposto a prompt injection. |
| Riuso di `Maus-117` | Unisce due livelli di fiducia diversi e due insiemi di credenziali (sezione 5). |
| Il portatile personale sempre acceso | Non è sempre acceso, e in caso di compromissione espone tutto il resto della mia macchina. |
| API key al posto del Max | Spesa extra, e Remote Control non funziona con le API key. |

## Conseguenze

- Prima VM nel repo: serve una nuova risorsa `proxmox_virtual_environment_vm` con cloud-init, oggi ci sono solo container. Le regole di ADR-010 su `forces replacement` vanno verificate anche per la VM, nel `plan`, prima dell'`apply`.
- Prima unità raggiungibile da me via Tailscale invece che dal tunnel Cloudflare: il tailnet entra nel modello di accesso della Region B.
- La quota del Max è condivisa tra il server e l'uso dal portatile: dieci sessioni in parallelo consumano circa dieci volte più in fretta. `--capacity` va tenuto basso.
- Il firewall Proxmox va attivato a livello datacenter, come già richiesto da ADR-012.

## Da tenere presente

- **La prompt injection resta possibile.** Firewall, sandbox, token limitati e branch protection riducono il danno, non lo azzerano: una sessione `trusted` può comunque spingere codice malevolo su un branch, o esfiltrare il contenuto dei repo a cui ha accesso verso un dominio consentito. Il merge su `main` lo faccio io, e la revisione delle PR è la vera difesa.
- **Il sandbox copre solo Bash.** I tool sui file, gli MCP e gli hook non passano dal proxy di rete del sandbox.
- **Le credenziali del Max sono sulla VM.** Chi diventa `claude` sulla VM può usare il mio abbonamento fino al logout. Il danno è limitato alla quota, ma è la mia quota personale.
- **Transcript su Anthropic.** Con Remote Control il contenuto delle sessioni sta sui server Anthropic. Non è diverso dall'uso normale di Claude Code, ma vuol dire che il codice dei repo passa da lì.
- **Termini d'uso.** I termini consentono l'uso personale della CLI ufficiale con il proprio abbonamento, anche su una macchina propria; non trovo un permesso esplicito per sessioni 24/7, né per strumenti di terzi basati sull'Agent SDK come CloudCLI. Uso personale e un solo utente sono la zona più difendibile, non una garanzia.
- **Remote Control è giovane.** Diverse funzioni richiedono versioni recenti della CLI (Fork da v2.1.277, ripresa dopo crash da v2.1.238). L'unità systemd non è un pattern ufficiale: la documentazione suggerisce tmux.
- **Login a scadenza.** Il rinnovo è manuale. Se lo dimentico, le sessioni notturne si fermano senza errori visibili, da qui il timer di controllo.
- **Backup non 3-2-1**, come le altre unità su `pve`.

## Piano di implementazione

Da approvare a parte; diventa un'epic PACA con un sottotask per passo.

1. Verifiche su `pve`: vmid e IP liberi, RAM e spazio su `Storage`, stato del firewall datacenter.
2. OpenTofu: nuovo `vm.tf` con la VM e cloud-init, firewall `isolated` esteso alla VM. `plan` letto prima dell'`apply`.
3. Ansible, ruolo `claude_code_host`: utente `claude`, Node e `claude` a versione fissata, tmux, bubblewrap e socat, `gh` e `glab`, gitleaks, managed settings, unità `claude-rc@.service`, hook Gotify, timer di controllo del login, backup notturno.
4. Tailscale sulla VM e ACL `tag:claude`; CloudCLI UI come servizio systemd in ascolto solo sull'interfaccia Tailscale.
5. Token GitHub e GitLab in 1Password, clone dei repo della mappa, ruleset su `main`.
6. Login Claude a mano, avvio delle unità Remote Control, prova dal PC del lavoro e dal telefono: lista sessioni, nuova sessione, permesso, notifica.
7. Prove di sicurezza: dalla VM nessuna rete privata raggiungibile, nessun push su `main` possibile, il sandbox blocca un dominio fuori lista.
8. Runbook di compromissione, aggiornamento di `CLAUDE.md` e README, stato di questo ADR ad Accettato.

### Domande aperte

- Quali progetti diventeranno `trusted`. Deciso il 01/12/2026: per ora nessuno, tutti e tre in modalità `default` con conferme. Lo rivaluto dopo le prove di sicurezza.
- Valore di `--capacity` per progetto, in base alla quota del Max.

## Riferimenti

- Remote Control: https://code.claude.com/docs/en/remote-control
- Agent view e sessioni in background: https://code.claude.com/docs/en/agent-view
- Ambienti self-hosted (Team/Enterprise): https://code.claude.com/docs/en/self-hosted-environments
- Modalità di permesso: https://code.claude.com/docs/en/permission-modes
- Sandbox: https://code.claude.com/docs/en/sandboxing
- Devcontainer e firewall di riferimento: https://code.claude.com/docs/en/devcontainer
- Autenticazione e credenziali: https://code.claude.com/docs/en/authentication
- Hook: https://code.claude.com/docs/en/hooks-guide
- Termini d'uso: https://code.claude.com/docs/en/legal-and-compliance
- Limiti del piano Max: https://support.claude.com/en/articles/11145838-using-claude-code-with-your-pro-or-max-plan
- CloudCLI UI: https://github.com/siteboon/claudecodeui
- Happy: https://github.com/slopus/happy
- Sidus: https://github.com/PresWiFi/sidus
- [ADR-005](005-topologia-multi-sito.md), [ADR-009](009-paca.md), [ADR-010](010-persistenza-dati-fuori-dalla-lxc.md), [ADR-012](012-openmausbot.md), [ADR-014](014-lxc-ospite.md)
