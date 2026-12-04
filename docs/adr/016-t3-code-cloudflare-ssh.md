---
aliases:
  - ADR-016
  - T3 Code su Claude-140
tags:
  - adr
  - security
  - networking
  - region/ditta
status: proposto
date: 2026-12-04
related:
  - "[[002-cloudflare-tunnel]]"
  - "[[015-claude-code-server]]"
---

# ADR-016: Accesso a `Claude-140` da T3 Code via SSH su Cloudflare Tunnel + Access

| | |
|---|---|
| **Stato** | Proposto: ruolo Ansible scritto, tunnel e Access da creare, deploy non ancora eseguito |
| **Data** | 2026-12-04 |
| **Nodi coinvolti** | `dell-emc` (VM `Claude-140`) |
| **Task** | HOME-85 |

## Contesto

`Claude-140` ([ADR-015](015-claude-code-server.md)) si usa oggi da claude.ai/code (Remote Control) e da CloudCLI UI, raggiungibile solo dentro il tailnet. Sui PC di casa e del lavoro uso anche [T3 Code](https://github.com/pingdotgg/t3code), un'interfaccia desktop per agenti come Claude Code, e voglio che le sue sessioni girino sulla VM e non sul PC.

Come funziona T3 su un host remoto (verificato sulla documentazione e sul codice di T3 il 04/12/2026):

- il desktop usa il client `ssh` di sistema, quindi legge `~/.ssh/config` (alias, `ProxyCommand`, `ControlMaster`);
- al primo collegamento scarica sull'host un runtime autonomo in `~/.t3/runtime` (niente Node), avvia un server in ascolto su `127.0.0.1` (porta da 3773 in su) e ci parla con un forwarding locale (`-L`);
- avvia il server in una shell non interattiva: il `claude` installato in `~/.local/bin` non è nel PATH ([pingdotgg/t3code#4761](https://github.com/pingdotgg/t3code/issues/4761)).

Serve quindi solo un SSH verso la VM come utente `claude`. Vincolo aggiunto: dal PC del lavoro **senza Tailscale**, che su quella rete potrebbe interferire.

## Decisione

### 1. SSH su un Cloudflare Tunnel dedicato

`cloudflared` gira sulla VM come servizio systemd (`cloudflared-ssh.service`) con un tunnel solo suo, non il tunnel `Gorla` della Region B. Il motivo è pratico oltre che di isolamento: il firewall Proxmox impedisce alla VM di raggiungere le reti private, quindi non può passare da Traefik-110. Il public hostname del tunnel punta a `ssh://localhost:22`.

Il tunnel lavora in uscita come gli altri ([ADR-002](002-cloudflare-tunnel.md)): nessuna porta nuova in ingresso, `firewall.tf` non cambia. Il token sta su Infisical (`prod/Claude-140`, `CLOUDFLARE_TUNNEL_TOKEN`); senza token il ruolo non installa il servizio.

Il servizio usa `DynamicUser=yes`, nessuna capability, filesystem in sola lettura: a `cloudflared` serve solo traffico in uscita e una connessione a localhost.

### 2. Cloudflare Access davanti all'hostname

Access application self-hosted sull'hostname SSH, con una sola policy: la mia email. Senza un token di Access valido Cloudflare non inoltra niente alla VM, quindi sshd non è raggiungibile da Internet nemmeno per tentare un login. Sul client `cloudflared access ssh` fa da `ProxyCommand` e allega il token.

### 3. Chiave SSH come secondo fattore, e sshd ristretto

Superato Access serve comunque una chiave autorizzata. Le chiavi dei PC stanno nel 1Password SSH agent: la privata non finisce su disco, coerente con "niente chiavi sul PC del lavoro" di ADR-015.

`/etc/ssh/sshd_config.d/10-claude140.conf`:

- solo chiave pubblica, root mai;
- `AllowUsers`: da localhost (cioè dal tunnel) entra solo `claude`; `debian`, che ha sudo, solo da `pve-management`, come già consente il firewall;
- forwarding di agent, X11, socket e `-R` spenti per tutti.

In `authorized_keys` le chiavi di T3 hanno `restrict,pty,port-forwarding` più `permitopen` limitato a `127.0.0.1` e `localhost`: shell e forwarding verso il server T3, ma la VM non diventa un proxy verso Internet. Provato il 04/12/2026 con uno sshd temporaneo: il `-L` verso `127.0.0.1` passa, quello verso un IP esterno e il `-R` vengono negati.

Il file resta generato da Ansible e riscritto a ogni run, con la chiave del backup notturno accanto.

### 4. `claude` nel PATH di sistema

Symlink `/usr/local/bin/claude` → `~claude/.local/bin/claude`, per la shell non interattiva di T3.

### 5. Lato client

```
# ~/.ssh/config
Host claude-140
  HostName <hostname del tunnel>
  User claude
  ProxyCommand cloudflared access ssh --hostname %h
```

Il primo `ssh claude-140` da terminale apre il login di Access nel browser e salva il token. T3 lancia `ssh` senza terminale e non può aprirlo da sé: a token scaduto va rifatto il login da terminale prima di aprire T3.

## Alternative considerate

| Alternativa | Perché scartata |
|---|---|
| Tailscale SSH (già attivo, ADR-015 §2) | Zero lavoro, ma vuole Tailscale sul PC del lavoro, che lì potrebbe interferire con la rete. Resta come accesso di riserva da casa. |
| Esporre il server T3 o CloudCLI via HTTP dietro Access | Una UI con shell dietro, esposta su Internet. CloudCLI ha già avuto RCE non autenticate (ADR-015 §3); un solo strato (Access) tra Internet e una shell. |
| Tunnel `Gorla` + Traefik-110 | La VM non raggiunge Traefik-110 per firewall, e aprire quel passaggio collegherebbe la VM più esposta al reverse proxy di tutta la Region B. |
| Certificati SSH a breve scadenza di Access al posto delle chiavi | Elimina le chiavi, ma richiede di configurare la CA di Cloudflare in sshd e il mapping utente/email. Da rivalutare se le chiavi diventano scomode. |
| T3 Connect / pairing via relay | Passa da un servizio di terzi, contro il vincolo "tutto sull'homelab" di ADR-015. |

## Conseguenze

- Prima unità con SSH raggiungibile da Internet, anche se solo attraverso Access. La sicurezza dell'accesso dipende dal mio account Cloudflare e dalla mail con cui faccio il login di Access: vanno protetti come la VM stessa.
- Il runtime di T3 lo scarica il client in `~/.t3/runtime`, alla versione del desktop. Rompe la regola "versione fissata + Renovate" di ADR-015: gira come `claude`, con gli stessi permessi delle sessioni, ma è software che non ho fissato io.
- `cloudflared` arriva dal repository di Cloudflare, aggiornato da `unattended-upgrades` solo se il repository è nelle origini consentite: da verificare, altrimenti si aggiorna solo a ogni run di Ansible con `apt`.

## Da tenere presente

- **Una shell completa come `claude`.** Chi ha la chiave e passa Access ha le stesse cose di una sessione: login del Max, token GitHub, repo. Il limite è quello già descritto in ADR-015, non uno nuovo, ma ora c'è una strada in più per arrivarci.
- **Il login di Access scade.** Durata della sessione impostata nella policy; a scadenza T3 non si collega e l'errore che mostra potrebbe non essere chiaro. Rimedio: `ssh claude-140` da terminale.
- **Termini d'uso.** T3 usa la CLI ufficiale con il mio abbonamento, come CloudCLI: stessa zona grigia già scritta in ADR-015.
- **Revoca.** Disattivare l'Access application chiude subito tutto; togliere una chiave da `claude_t3_pubkeys` e rilanciare Ansible chiude un solo PC.

## Riferimenti

- [ADR-002](002-cloudflare-tunnel.md), [ADR-015](015-claude-code-server.md)
- T3 Code: `docs/user/remote-access.md` e `packages/ssh/src/tunnel.ts` nel [repo](https://github.com/pingdotgg/t3code); [issue #4761](https://github.com/pingdotgg/t3code/issues/4761)
- Cloudflare: [SSH con cloudflared e Access](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/use-cases/ssh/)
- Ruolo: `infrastructure/ansible/roles/claude_code_host/tasks/t3.yml`
