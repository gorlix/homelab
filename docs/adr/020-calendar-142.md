---
aliases:
  - ADR-020
  - Calendar-142
tags:
  - adr
  - docker
  - networking
  - region/ditta
  - service/calendario
status: proposto
date: 2026-12-24
related:
  - "[[002-cloudflare-tunnel]]"
  - "[[010-persistenza-dati-fuori-dalla-lxc]]"
  - "[[019-claude-140-gestore-homelab]]"
---

# ADR-020: `Calendar-142`, VM dedicata alla beta di Calendario

| | |
|---|---|
| **Stato** | Proposto: VM da creare |
| **Data** | 2026-12-24 |
| **Nodi coinvolti** | `dell-emc` (nuova VM `Calendar-142`, `192.168.10.142`) |
| **Task** | HOME-112 |

## Contesto

Calendario è un'app personale in Rust con PostgreSQL, sviluppata su `Claude-140` in un repository suo. Serve un posto dove pubblicarne una beta, su `betacalendar.alessandrogorla.it`, e un modo per farlo dal progetto senza passare da questo repo a ogni versione.

## Decisione

- **VM Rocky 10** in `var.vms`, 2 vCPU, 4 GB di RAM, 30 GB su `Storage`: `local-lvm` era al 97%.
- **Il codice lo pubblica il progetto**, con `pubblica.sh` via SSH da `Claude-140`. `services` è vuoto: Ansible prepara solo Docker e la base.
- **SSH** con l'utente `rocky` e una chiave dedicata, generata su `Claude-140`.
- **Esposizione** via Cloudflare Tunnel `Gorla` e Traefik-110, senza Authentik davanti: l'app ha il proprio accesso, e il forward-auth bloccherebbe app e widget.
- **Firewall Proxmox:** entrano solo Traefik-110 sulla 8080 e l'SSH da `pve-management` e `Claude-140`. In uscita, nessuna rete privata.

## Alternative considerate

| Alternativa | Perché scartata |
|---|---|
| Stack su `Docker-100`, gestito da Ansible | Ogni versione passerebbe da questo repo, e chi pubblica avrebbe Docker, cioè root, accanto ad altri servizi |
| LXC come `Minder-130` | Le macchine nuove nascono come VM, con un kernel proprio (HOME-94) |

## Conseguenze

- Pubblicare una versione è un comando nel progetto, senza toccare l'homelab.
- `var.vms` ora accetta chiavi SSH, ingressi e blocco dell'uscita per singola VM.

## Da tenere presente

- **I backup non sono attivi.** PostgreSQL vive sul disco della VM. Prima di metterci dati veri vanno accese le copie cifrate del progetto (`copie/copie.sh`) e portate fuori dalla VM ([ADR-010](010-persistenza-dati-fuori-dalla-lxc.md)).
- **Cambiare `ssh_keys` o `datastore` ricrea la VM**, dati compresi.
- **Chi ha la chiave di pubblicazione è root sulla VM**: `rocky` ha sudo senza password.
- **La build gira sulla stessa VM che serve l'app**, che durante una pubblicazione può rallentare.

## Riferimenti

- [`variables.tf`](../../infrastructure/opentofu/nodes/dell-emc/variables.tf), [`vms.tf`](../../infrastructure/opentofu/nodes/dell-emc/vms.tf), [`dynamic.yml`](../../docker-compose/traefik/dynamic/dynamic.yml)
- [ADR-002](002-cloudflare-tunnel.md), [ADR-010](010-persistenza-dati-fuori-dalla-lxc.md), [ADR-019](019-claude-140-gestore-homelab.md)
