---
aliases:
  - ADR-017
  - NetBird su VM Rocky
tags:
  - adr
  - networking
  - region/ditta
  - region/casa
status: accettato
date: 2026-12-14
related:
  - "[[005-topologia-multi-sito]]"
  - "[[002-cloudflare-tunnel]]"
  - "[[010-persistenza-dati-fuori-dalla-lxc]]"
---

# ADR-017: NetBird su VM Rocky 10 nelle due region, control plane su NetBird Cloud

| | |
|---|---|
| **Stato** | Accettato: VM create e collegate a NetBird Cloud, route tra le LAN verificate nei due sensi (14/12/2026), `Netbird-113` dismessa |
| **Data** | 2026-12-14 |
| **Nodi coinvolti** | `dell-emc` (VM `Netbird-141`), `portatile` (VM 141 `Netbird-casa`) |
| **Task** | epic HOME-94 (HOME-95…99) |

## Contesto

Tra le due region ([ADR-005](005-topologia-multi-sito.md)) l'overlay oggi è Tailscale. Voglio provare NetBird in parallelo, non al posto di Tailscale: un client per region che faccia anche da routing peer, così che la LAN della Ditta (`192.168.10.0/24`) e quella di casa (`192.168.1.0/24`) si raggiungano dal tunnel. Le due subnet non si sovrappongono.

C'era già un primo tentativo: la LXC `Netbird-113`, con il client su NetBird Cloud. Funzionava, ma una LXC unprivileged per creare un'interfaccia WireGuard ha bisogno del passthrough di `/dev/net/tun`, fatto a mano con `pct set` e righe aggiunte al file di configurazione (`tun_device` in `variables.tf`). Da qui la seconda decisione: questo è il primo servizio che sposto da LXC a VM.

## Decisione

### 1. VM Rocky Linux 10 invece di LXC

- **Ditta:** `Netbird-141` in OpenTofu, nella nuova mappa `var.vms` (`vms.tf`). Immagine cloud Rocky 10.3 a checksum fissato, cloud-init con l'utente `rocky`, firewall Proxmox con ipfilter e solo SSH da `pve-management` in ingresso. Le VM della mappa entrano nell'inventario Ansible come le LXC (`docker_nodes`), con le chiavi su 1Password dallo stesso ruolo. `var.vms` è pensata per le prossime migrazioni da LXC a VM: basta una voce nuova.
- **Casa:** VM 141 su `portatile`, creata a mano (via MCP) da ISO Rocky 10.3 minimal, IP fisso `192.168.1.141`. Fuori da IaC finché la Region A non ha OpenTofu (epic HOME-5).

Una VM ha il suo kernel: niente passthrough di device a mano, e un problema nel client NetBird non tocca il kernel del nodo Proxmox.

### 2. Control plane su NetBird Cloud

Il client si registra su NetBird Cloud con una setup key (Infisical `prod/netbird`). Il self-hosted è stato provato e scartato, vedi sotto.

### 3. Rocky 10 ha chiesto tre modifiche al ruolo `common`

- Il repository Docker si scarica con `curl` e non con `get_url`: l'`ansible-core` 2.14 di `pve-management` passa a `HTTPSConnection` un argomento `cert_file` che Python 3.12 non accetta più.
- Docker usa il backend firewall nftables (`/etc/docker/daemon.json`), con `net.ipv4.ip_forward` messo esplicitamente: il kernel di Rocky 10 non ha `xt_addrtype`, che il backend iptables usa per la sua regola NAT, e Docker non partiva. Il modulo esiste solo nel kernel di debug.
- Una tabella nft `filter` con una chain vuota (policy accept), caricata da una unit systemd prima di Docker. Il client NetBird in Docker, se `iptables` funziona, lo preferisce a nftables, e le sue regole chiedono `xt_conntrack`, che su Rocky 10 manca come `xt_addrtype`: il motore non partiva. NetBird sceglie nftables se trova una chain in una tabella `filter` (`client/firewall/create_linux.go`). Non uso il servizio `nftables` di sistema perché allo stop svuota tutto il ruleset, regole di Docker comprese.

Le tre modifiche valgono solo dove `rpm -E %rhel` è `10`: le LXC Rocky 9 non cambiano.

## Alternative considerate

- **Restare su LXC (`Netbird-113`).** Funziona, ma con il passthrough di `/dev/net/tun` gestito fuori dal provider e il kernel condiviso con `pve`. Scartata per la direzione generale verso le VM.
- **Control plane self-hosted dietro il Cloudflare Tunnel Gorla.** Provato il 14/12/2026 con `netbird-server` 0.85.1 e dashboard su `Netbird-141`, pubblicati da Traefik-110 (entrypoint TLS dedicato, gRPC in h2c verso il server), STUN pubblico e relay in WebSocket, quindi nessuna porta aperta. Dashboard e login OAuth2 funzionavano. Il gRPC di management e signal no: prima un `403` di Cloudflare, sparito attivando gRPC nella zona, poi `server closed the stream without sending trailers`. La stessa chiamata fatta direttamente su Traefik restituiva i trailer (`grpc-status`), quindi è Cloudflare a perderli sugli hostname pubblici del Tunnel, come dice la sua FAQ ("Public hostname deployments are not currently supported" per gRPC). Scartato: tutto rimosso (commit `ce693d0`), hostname e record DNS tolti, segreti cancellati.
- **Control plane self-hosted a casa con port forward** (443/tcp, 443/udp, 3478/udp sul router). Funzionerebbe secondo la documentazione, ma apre porte in ingresso sulla rete di casa, contro il principio di [ADR-002](002-cloudflare-tunnel.md), e mette il control plane su un portatile. Non provato.
- **Alta disponibilità del control plane tra le due region.** L'attivo-attivo di management e signal è nella licenza Enterprise; si poteva fare solo una riserva a freddo con ripristino a mano. Irrilevante dopo la scelta del Cloud.

## Conseguenze

- Due peer NetBird, uno per region, sullo stesso account Cloud. Tailscale resta com'è.
- `var.vms` esiste e funziona: una prossima migrazione da LXC a VM è una voce in `variables.tf` più i servizi.
- Il ruolo `common` ora gestisce sia Rocky 9 (LXC) sia Rocky 10 (VM).
- `Netbird-113` è stata dismessa (HOME-98): route `192.168.10.0/24`, exit node e la policy `Region Internal` su NetBird Cloud sono passati a `Netbird-141` prima del destroy della LXC.

## Da tenere presente

- **Dipendenza da un SaaS.** Se NetBird Cloud non risponde, i tunnel già aperti restano su, ma un peer non ne apre di nuovi. Gli account e le policy stanno fuori dal repo.
- **La VM di casa è fuori IaC**, ed è stata configurata a mano: IP statico, NetBird da repository dnf, `ip_forward`. Per entrarci durante il setup è servito abilitare il login di root con password via SSH, togliere il filtro su `guest-exec` del guest agent e attivare un booleano SELinux che poi non è servito. Ho scelto di lasciarli così: la VM sta solo sulla LAN di casa, ma chi è sulla LAN può provare la password di root via SSH, e chi ha l'API Proxmox di casa può lanciare comandi nella VM dal guest agent.
- **Il guest agent non sostituisce `pct enter`.** Su Rocky 10 i comandi lanciati via `guest-exec` girano nel dominio SELinux `virt_qemu_ga_t`, che non può scrivere in `/etc` né parlare con il demone NetBird. Per entrare in `Netbird-141` c'è `scripts/vmssh.sh` su `pve-management` (chiave da 1Password). `Netbird-141` ha il guest agent spento in `vms.tf`.
- **Ditta → casa non funziona per tutta la LAN.** Il gateway della Ditta è il Cisco gestito da terzi, quindi niente route statica verso `192.168.1.0/24`: raggiungono casa solo la VM e gli altri peer NetBird. Casa → Ditta funziona per tutta la LAN solo con una route statica sul router di casa verso `192.168.1.141`.
- **Firewall e masquerade.** `Netbird-141` ha ipfilter: il traffico che arriva da casa e va verso la LAN della Ditta passa solo se la route su NetBird ha il masquerade attivo, perché altrimenti esce con un IP di origine che la VM non può usare.
- **La tabella `filter` vuota è un trucco** che dipende da come NetBird sceglie il firewall oggi: se una versione futura cambia la logica, il client potrebbe tornare a iptables e fermarsi di nuovo. Il sintomo nei log è `Extension conntrack revision 0 not supported`.
- **Docker su nftables** è meno collaudato del backend iptables. Se un aggiornamento di Docker cambia comportamento, si vede prima sulle VM.
- **La chiave SSH della VM è nello state di OpenTofu**, come per le LXC ([ADR-006](006-1password-connect.md)), e cambiarla ricrea la VM ([ADR-010](010-persistenza-dati-fuori-dalla-lxc.md)). Oggi `Netbird-141` non ha dati.

## Riferimenti

- `infrastructure/opentofu/nodes/dell-emc/vms.tf`, `variables.tf` (`var.vms`)
- `infrastructure/ansible/roles/common/tasks/main.yml`
- `docker-compose/netbird/`
- `scripts/vmssh.sh`
- NetBird self-hosted, reverse proxy e Cloudflare: https://docs.netbird.io/selfhosted/reverse-proxy
- Cloudflare Tunnel FAQ (gRPC): https://developers.cloudflare.com/cloudflare-one/faq/tunnel/
- Commit: `1d19c09` (PR #132), `c6f46c1`, `f05d87d`, `ce693d0`
