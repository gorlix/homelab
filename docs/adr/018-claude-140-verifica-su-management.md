---
aliases:
  - ADR-018
  - Claude-140 in sola verifica su Management
tags:
  - adr
  - security
  - region/ditta
status: proposto
date: 2026-12-15
related:
  - "[[015-claude-code-server]]"
  - "[[017-netbird-su-vm]]"
  - "[[006-1password-connect]]"
---

# ADR-018: `Claude-140` può lanciare comandi di verifica su `pve-management`, e niente altro

| | |
|---|---|
| **Stato** | Proposto: script e policy NetBird pronti, utente `claude-ro` e client NetBird su Management da creare |
| **Data** | 2026-12-15 |
| **Nodi coinvolti** | `dell-emc` (LXC 200 `Management`, VM `Claude-140`) |
| **Task** | HOME-110 (epic HOME-101) |

## Contesto

[ADR-015](015-claude-code-server.md) tiene `Claude-140` lontana da `pve-management`: niente SSH, niente deploy. Il motivo resta valido. Management ha lo state di OpenTofu (con le chiavi SSH di tutte le unità), il token di 1Password Connect e l'accesso root a ogni host. Le sessioni Claude leggono contenuti non fidati (pagine web, issue, documenti) e una sessione manipolata non deve poter arrivare lì.

Il costo si è visto nella migrazione a NetBird (ADR-017): ogni `git pull`, `plan` e controllo passava da me, copiato e incollato da una chat a una shell. Quasi tutti erano comandi di sola lettura.

## Decisione

1. **Management diventa un peer NetBird suo** (`Gorla-Management-200`, gruppi `mgmt` e `gorla`). Non dipende più dal routing peer `Gorla-Netbird-141` per essere raggiunto. Dai miei dispositivi (`Ale`) ci arrivo come prima.
2. **Un utente `claude-ro` su Management**, con una sola chiave SSH, quella di `Claude-140` (`~/.ssh/id_mgmt_ro`, generata sulla VM, mai uscita da lì). In `authorized_keys`:
   - `restrict`: niente pty, niente port forwarding né agent forwarding;
   - `from="100.108.39.57"`: solo dall'IP NetBird di `Claude-140`;
   - `command="sudo /usr/local/sbin/claude-ro-wrapper"`: qualunque comando venga chiesto, gira solo lo script.
3. **`scripts/claude-ro-wrapper.sh`** confronta la richiesta con un elenco chiuso e non la passa mai a una shell:
   - `status`: `git status` e `git log` di `/opt`;
   - `pull`: `git pull --ff-only` su `/opt` (lo fa già il timer di auto-deploy);
   - `plan`: `apply.sh plan`;
   - `check <Host>`: `run.sh --check` su un host presente nell'inventario.
   Ogni richiesta finisce nel journal (`logger -t claude-ro`).
4. **Policy NetBird `claude -> Management SSH`**: dal gruppo `claude` al gruppo `mgmt`, solo tcp 22.
5. **`apply`, deploy e qualunque comando che modifica restano miei.**

## Alternative considerate

- **Nessun accesso** (ADR-015 com'è). Sicuro, ma tutto il lavoro di verifica passa da me a mano.
- **Accesso SSH pieno a Management.** Comodo, ma una sessione manipolata avrebbe tutta l'infrastruttura: scartato.
- **Un runner CI o Semaphore che espone i comandi via API.** Più pulito sulla carta, ma è un servizio in più da tenere esposto e aggiornato per quattro comandi.

## Conseguenze

- Posso far verificare a Claude lo stato di `/opt`, il plan di Tofu e il check di Ansible senza fare da tramite.
- L'elenco dei comandi è codice nel repo: per aggiungerne uno serve un commit che passo io, poi `git pull` e la copia in `/usr/local/sbin`.

## Da tenere presente

- **`plan` e `check` girano come root** e usano il token di Connect e le chiavi degli host. Lo script non restituisce segreti (i task Ansible che li toccano sono `no_log`, Tofu nasconde i valori `sensitive`), ma l'output di un plan mostra la struttura dell'infrastruttura: IP, nomi, risorse.
- **`pull` porta su Management il codice di `main`.** Lo fa già il timer; il rischio vero è a monte, in cosa entra su `main`.
- **`run.sh --check` non è un controllo perfetto.** Alcuni task leggono comunque (chiavi nell'ssh-agent, dnf), e un check può fallire su dati che in check mode mancano (per esempio i segreti di Infisical) senza che il deploy vero fallisca.
- **Se lo script ha un bug**, l'esposizione è quella di root su Management. Per questo è corto, senza `eval` e senza argomenti liberi oltre al nome dell'host, che viene validato.
- **Revoca:** togliere la riga da `~claude-ro/.ssh/authorized_keys`, oppure spegnere la policy NetBird.

## Riferimenti

- `scripts/claude-ro-wrapper.sh`
- [ADR-015](015-claude-code-server.md), [ADR-017](017-netbird-su-vm.md)
