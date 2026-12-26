# Claude-140: VM per le sessioni Claude Code 24/7 (ADR-015, HOME-78).
#
# Prima VM del repo: tutte le altre unità sono LXC in main.tf. VM e non LXC
# perché le sessioni eseguono codice deciso da un modello che legge contenuti
# non fidati: un exploit del kernel da una LXC esce su pve (ADR-015 §4).
#
# Fuori da var.containers apposta: ogni voce di quella mappa entra
# nell'inventario Ansible come nodo Rocky con Docker (ruoli common e hawser),
# mentre questa è Debian e avrà il suo ruolo (claude_code_host, HOME-79).

locals {
  claude_vm = {
    name   = "Claude-140"
    vmid   = 140 # libero, verificato via API il 01/12/2026 (HOME-77)
    ip     = "192.168.10.140"
    # 10/20480 dal 26/12/2026 (prima 6/16384): carico medio a 22 con più chat in
    # parallelo. Non oltre: pve ha 47 GB in tutto e lo swap pieno.
    cores  = 10
    memory = 20480
    disk   = 100
  }

  # Immagine cloud Debian 13 a versione fissata: "latest" cambierebbe sotto i
  # piedi. Checksum da SHA512SUMS della stessa cartella su cloud.debian.org.
  debian13_image = {
    url    = "https://cloud.debian.org/images/cloud/trixie/20261130-2678/debian-13-genericcloud-amd64-20261130-2678.qcow2"
    sha512 = "f5bb8e84eb2b99de53f38b2cfaad68364bdcebace3007235c367678f03b628d18b09fc20ee214c25c85a6f3e6eb4cdb68fce9978337e8939ca1f35d76ecf8407"
    file   = "debian-13-genericcloud-amd64-20261130-2678.qcow2"
  }
}

# Download dell'immagine su pve via SSH come root, non con la resource
# proxmox_virtual_environment_download_file: quella passa dall'API e il token
# di Tofu non ha Sys.Modify né Datastore.AllocateTemplate (verificato il
# 01/12/2026). Stesso schema dei `pct set` in main.tf. Idempotente: se il file
# c'è già non riscarica. Il checksum si controlla prima di rinominare il file,
# quindi un download corrotto non diventa mai l'immagine usata.
#
# PREREQUISITO MANUALE, fuori da Tofu (come il firewall datacenter): lo
# storage `local` deve accettare il contenuto "import" (Proxmox >= 8.3):
#   pvesm set local --content backup,vztmpl,iso,import
# Serve a import_from qui sotto, che importa il disco via API. Il primo
# tentativo con file_id (01/12/2026) è fallito: con file_id il provider
# importa via SSH, e con un token API non ha né utente né chiave per farlo.
resource "terraform_data" "debian13_image" {
  triggers_replace = [local.debian13_image.file]

  provisioner "local-exec" {
    command = <<-EOT
      set -e
      ssh -o StrictHostKeyChecking=no root@192.168.10.199 '
        set -e
        mkdir -p /var/lib/vz/import
        F=/var/lib/vz/import/${local.debian13_image.file}
        if [ ! -f "$F" ]; then
          curl -fsSL -o "$F.part" "${local.debian13_image.url}"
          echo "${local.debian13_image.sha512}  $F.part" | sha512sum -c --quiet
          mv "$F.part" "$F"
        fi
      '
    EOT
  }
}

# Stessa convenzione delle LXC (main.tf): chiave generata qui, privata solo
# nello state e in 1Password come "Claude-140-ssh".
resource "tls_private_key" "claude_vm" {
  algorithm = "ED25519"
}

resource "proxmox_virtual_environment_vm" "claude" {
  provider   = proxmox.secure
  depends_on = [terraform_data.debian13_image]

  node_name   = "pve"
  vm_id       = local.claude_vm.vmid
  name        = local.claude_vm.name
  description = "Sessioni Claude Code 24/7, gestita via OpenTofu (ADR-015)"
  tags        = ["claude"]

  on_boot = true
  started = true

  # shortcut: niente qemu-guest-agent nell'immagine genericcloud, quindi agent
  # spento e spegnimento via ACPI. Con agent = true senza l'agent installato il
  # provider aspetterebbe 15 minuti a ogni apply. Da accendere se il ruolo
  # Ansible (HOME-79) lo installa.
  agent {
    enabled = false
  }
  stop_on_destroy = true

  # Un controller per disco: serve a iothread, che con il default
  # virtio-scsi-pci Proxmox ignora.
  scsi_hardware = "virtio-scsi-single"

  cpu {
    cores = local.claude_vm.cores
    # host: pve è standalone, nessuna migrazione da garantire.
    type = "host"
  }

  memory {
    dedicated = local.claude_vm.memory
  }

  # Disco su Storage (LVM thick) come Rakazo-118 e Paperless-119, non sul
  # thin pool: build, node_modules e immagini Docker delle sessioni crescono.
  disk {
    datastore_id = "Storage"
    import_from  = "local:import/${local.debian13_image.file}"
    interface    = "scsi0"
    # raw: su LVM non esistono file qcow2, il volume è un blocco.
    file_format = "raw"
    size        = local.claude_vm.disk
    discard     = "on"
    iothread    = true
  }

  initialization {
    datastore_id = "Storage"

    ip_config {
      ipv4 {
        address = "${local.claude_vm.ip}/24"
        gateway = "192.168.10.254"
      }
    }

    # Come resolv.conf delle LXC Rocky: due resolver pubblici e il gateway,
    # aperto a parte nel firewall qui sotto.
    dns {
      servers = ["1.1.1.1", "8.8.8.8", "192.168.10.254"]
    }

    # "debian" è l'utente predefinito dell'immagine cloud, con sudo senza
    # password: è quello che usa Ansible. L'utente claude, senza sudo, lo crea
    # il ruolo claude_code_host (HOME-79).
    user_account {
      username = "debian"
      keys     = [trimspace(tls_private_key.claude_vm.public_key_openssh)]
    }
  }

  network_device {
    bridge   = "vmbr0"
    firewall = true
  }

  operating_system {
    type = "l26"
  }

  serial_device {}

  lifecycle {
    # Cambiare l'immagine fissata in locals deve servire solo alle VM future:
    # su questa il disco esiste già, e un file_id diverso nel plan
    # significherebbe ricrearla da zero (ADR-010).
    ignore_changes = [disk[0].import_from]
  }
}

# Registra la chiave su 1Password con il ruolo onepassword_ssh_keys, come per
# le LXC, ma solo i play taggati onepassword: girano su localhost
# (pve-management) e non toccano nessun host. Non passa da
# terraform_data.run_ansible perché quello rilancia site.yml su tutte le LXC.
# Il file con la privata vive solo su tmpfs e viene distrutto a fine comando.
resource "terraform_data" "claude_vm_key" {
  triggers_replace = [tls_private_key.claude_vm.id]

  provisioner "local-exec" {
    working_dir = "${path.module}/../../../ansible"
    command = <<EOT
      set -euo pipefail
      SECRETS_FILE=$(mktemp /run/tofu-op-secrets.XXXXXX)
      trap 'shred -u "$SECRETS_FILE" 2>/dev/null' EXIT
      chmod 600 "$SECRETS_FILE"
      cat > "$SECRETS_FILE" <<'JSONEOF'
${jsonencode({
    container_ssh_keys = {
      (local.claude_vm.name) = {
        op_item_title = "${local.claude_vm.name}-ssh"
        public_key    = trimspace(tls_private_key.claude_vm.public_key_openssh)
        private_key   = tls_private_key.claude_vm.private_key_openssh
      }
    }
})}
JSONEOF
      export OP_CONNECT_HOST="${var.onepassword_connect_url}"
      ansible-galaxy collection install -r requirements.yml
      ansible-playbook -i inventory.yml site.yml --tags onepassword \
        -e @"$SECRETS_FILE" \
        -e onepassword_vault_id="${var.onepassword_vault_id}"
    EOT
}
}

# Firewall: stesso modello delle LXC isolate in firewall.tf (Maus-117,
# Rakazo-118), senza l'ingresso da Traefik-110 perché qui non entra nessun
# servizio web: Remote Control e Tailscale escono, non ascoltano.
#
# A differenza delle LXC, per una VM Proxmox non ricava da solo l'IP da
# ammettere con ipfilter: va dichiarato nell'ipset ipfilter-net0. Senza
# l'ipset, con ipfilter attivo, la VM non potrebbe mandare traffico IP.
resource "proxmox_virtual_environment_firewall_ipset" "claude" {
  provider  = proxmox.secure
  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.claude.vm_id

  name    = "ipfilter-net0"
  comment = "Unico IP ammesso su net0 di ${local.claude_vm.name}"

  cidr {
    name = local.claude_vm.ip
  }
}

resource "proxmox_virtual_environment_firewall_options" "claude" {
  provider = proxmox.secure
  # Prima regole e ipset, poi policy DROP e ipfilter: al contrario ci sarebbe
  # un momento in cui Ansible non entra o la VM non ha rete.
  depends_on = [
    proxmox_virtual_environment_firewall_rules.claude,
    proxmox_virtual_environment_firewall_ipset.claude,
  ]

  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.claude.vm_id

  enabled       = true
  input_policy  = "DROP"
  output_policy = "ACCEPT"
  # La VM può usare solo il proprio IP: senza, root nella VM potrebbe
  # prendersi 192.168.10.200 e passare la regola SSH qui sotto.
  ipfilter  = true
  macfilter = true
  dhcp      = false
  radv      = false
  ndp       = false
}

resource "proxmox_virtual_environment_firewall_rules" "claude" {
  provider  = proxmox.secure
  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.claude.vm_id

  # Unico ingresso: SSH da pve-management per Ansible. Io entro da Tailscale
  # SSH, che è traffico in uscita: le risposte passano come ESTABLISHED.
  rule {
    type    = "in"
    action  = "ACCEPT"
    comment = "SSH da pve-management (Ansible)"
    source  = "192.168.10.200"
    proto   = "tcp"
    dport   = "22"
  }

  rule {
    type    = "out"
    action  = "ACCEPT"
    comment = "DNS verso il gateway"
    dest    = "192.168.10.254"
    proto   = "udp"
    dport   = "53"
  }

  rule {
    type    = "out"
    action  = "ACCEPT"
    comment = "DNS verso il gateway (tcp)"
    dest    = "192.168.10.254"
    proto   = "tcp"
    dport   = "53"
  }

  # Eccezione voluta da Ale il 03/12/2026: l'API di pve per il server MCP
  # proxmox-gorla delle sessioni (HOME-81). Solo la 8006, non SSH. Il token
  # usato dalla VM è in sola lettura lato MCP (PVE_GORLA_READ_ONLY=true nel
  # suo .env.mcp); un comando bash con quel token potrebbe comunque chiamare
  # l'API direttamente: la protezione vera sarebbe un token PVEAuditor.
  rule {
    type    = "out"
    action  = "ACCEPT"
    comment = "API di pve per il server MCP proxmox-gorla (HOME-81)"
    dest    = "192.168.10.199"
    proto   = "tcp"
    dport   = "8006"
  }

  # Dal 15/12/2026 Claude-140 gestisce l'homelab (decisione di Ale, ADR-019,
  # supera l'isolamento di ADR-015): raggiunge tutta la VLAN della Ditta.
  # Prima della DROP qui sotto, che resta per il resto delle reti private
  # (rete aziendale dietro il Cisco, CGNAT, link-local). Casa passa da NetBird
  # (network "Casa LAN per Claude"); la VLAN della Ditta no, perché NetBird non
  # installa route sovrapposte alla rete locale della VM.
  rule {
    type    = "out"
    action  = "ACCEPT"
    comment = "Claude-140 gestore dell'homelab: VLAN della Ditta (ADR-019)"
    dest    = "192.168.10.0/24"
  }

  # Come Maus-117: nessuna rete privata (LAN, rete aziendale dietro il Cisco,
  # CGNAT di Tailscale/Netbird, link-local), Internet libero. Il filtro per
  # dominio lo fa il sandbox di Claude Code, non il bridge (ADR-015 §6).
  # LIMITE: il traffico dentro il tunnel Tailscale è cifrato e qui non si
  # vede; lì valgono le ACL con tag:claude (HOME-80).
  rule {
    type    = "out"
    action  = "DROP"
    comment = "Nessun accesso a reti private da Claude-140"
    dest    = "10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,169.254.0.0/16"
    log     = "info"
  }
}
