---
aliases:
  - ADR-019
  - Claude-140 gestore dell'homelab
tags:
  - adr
  - security
status: accettato
date: 2026-12-15
related:
  - "[[015-claude-code-server]]"
  - "[[017-netbird-su-vm]]"
  - "[[018-claude-140-verifica-su-management]]"
---

# ADR-019: `Claude-140` è il gestore principale dell'homelab, non più isolato

| | |
|---|---|
| **Stato** | Accettato (decisione di Ale, 15/12/2026). Supera l'isolamento di rete di ADR-015 e la versione limitata di ADR-018 |
| **Data** | 2026-12-15 |
| **Nodi coinvolti** | tutti |
| **Task** | HOME-110 (epic HOME-101) |

## Contesto

ADR-015 ha messo le sessioni Claude Code su una VM isolata: niente reti private, niente SSH verso `pve-management` o i nodi. ADR-018 ha aperto un varco minimo, cioè comandi di verifica in un elenco chiuso. Nella migrazione a NetBird (ADR-017) quasi ogni passo è dovuto passare da me, copiato e incollato da una chat a una shell, e la cosa non scala.

Prima di decidere mi sono state messe davanti le conseguenze:
- il service account 1Password della VM legge il vault `SSH-Key`, con le chiavi degli host Proxmox: con la rete aperta, la VM è root su tutta l'infrastruttura;
- il token NetBird della VM è admin, e può cambiare anche le proprie policy;
- le sessioni leggono contenuti non fidati (web, issue, documenti), quindi una sessione manipolata avrebbe quello stesso potere.

Tra accesso a tempo e accesso permanente ho scelto il permanente.

## Decisione

- **Casa:** su NetBird il gruppo `claude` raggiunge tutta `192.168.1.0/24` tramite la network "Casa LAN per Claude" (router `Casa-Netbird-141`).
- **Ditta:** il firewall Proxmox di `Claude-140` (`vm.tf`) accetta in uscita `192.168.10.0/24`, prima della regola che blocca le altre reti private. NetBird non serve qui, perché non installa route sovrapposte alla rete locale della VM.
- **Resta chiuso:** la rete aziendale dietro il Cisco e le altre reti private, con la stessa regola di prima.
- **Accesso agli host:** con le chiavi già presenti in 1Password (vault `SSH-Key` e `PVE-Automation`).

## Regole che restano

- `tofu apply` sempre dopo un `plan` letto, mai `-auto-approve`; per le LXC con dati vale ADR-010.
- Le azioni distruttive o irreversibili (destroy, cancellazione di dati, rotazione di segreti in uso) si confermano con me prima.
- I segreti non si stampano mai in chiaro, né in chat né nei log.

## Da tenere presente

- **Il rischio è quello descritto sopra, ed è accettato.** La difesa principale diventa il comportamento delle sessioni (sandbox di Claude Code, permessi, conferme), non la rete.
- **Revoca rapida:** spegnere le policy `claude -> *` su NetBird e ripristinare la regola in `vm.tf` (o spegnere la VM).
- **ADR-018** resta valido come meccanismo, ma non è più l'unica via per Management.

## Riferimenti

- [ADR-015](015-claude-code-server.md), [ADR-017](017-netbird-su-vm.md), [ADR-018](018-claude-140-verifica-su-management.md)
- `infrastructure/opentofu/nodes/dell-emc/vm.tf` (firewall di Claude-140)
