# VM Rocky Linux 10 di var.vms (HOME-94/HOME-95). Stesso schema di Claude-140
# in vm.tf (immagine cloud scaricata su pve, import via API, cloud-init,
# firewall Proxmox con ipfilter), ma per una mappa di VM che Ansible tratta
# come le LXC di var.containers: inventario docker_nodes, chiavi su 1Password
# e servizi Docker da terraform_data.run_ansible in main.tf.

locals {
  # Immagine cloud Rocky 10 a versione fissata, come debian13_image in vm.tf.
  # Checksum dal file .CHECKSUM accanto all'immagine su dl.rockylinux.org.
  # Rocky 10 richiede una CPU x86-64-v3: per questo cpu.type = "host" sotto
  # (lo Xeon Silver 4110 di pve ha AVX2), il default kvm64 non basterebbe.
  rocky10_image = {
    url    = "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base-10.3-20261112.0.x86_64.qcow2"
    sha256 = "68eae06d402c8b19e7dca06e85bdc43a3476089afa3ee20d93d0d43cf9871e9e"
    file   = "Rocky-10-GenericCloud-Base-10.3-20261112.0.x86_64.qcow2"
  }
}

# Download su pve via SSH come root: stesso motivo e stesso prerequisito
# manuale (storage `local` con contenuto "import") di debian13_image in vm.tf.
resource "terraform_data" "rocky10_image" {
  triggers_replace = [local.rocky10_image.file]

  provisioner "local-exec" {
    command = <<-EOT
      set -e
      ssh -o StrictHostKeyChecking=no root@192.168.10.199 '
        set -e
        mkdir -p /var/lib/vz/import
        F=/var/lib/vz/import/${local.rocky10_image.file}
        if [ ! -f "$F" ]; then
          curl -fsSL -o "$F.part" "${local.rocky10_image.url}"
          echo "${local.rocky10_image.sha256}  $F.part" | sha256sum -c --quiet
          mv "$F.part" "$F"
        fi
      '
    EOT
  }
}

# Una chiave per VM, come tls_private_key.container_ssh_keys in main.tf:
# privata solo nello state e in 1Password come "<nome>-ssh".
resource "tls_private_key" "vm_ssh_keys" {
  for_each  = var.vms
  algorithm = "ED25519"
}

resource "proxmox_virtual_environment_vm" "rocky" {
  for_each   = var.vms
  provider   = proxmox.secure
  depends_on = [terraform_data.rocky10_image]

  node_name   = "pve"
  vm_id       = each.value.vmid
  name        = each.key
  description = "VM ${each.key} gestita via OpenTofu (var.vms, HOME-94)"
  tags        = ["rocky"]

  on_boot = true
  started = true

  # shortcut: agent spento come su Claude-140, finché il ruolo common non
  # installa qemu-guest-agent anche sulle VM (oggi lo salta perché pensato per
  # le LXC). Con agent = true senza agent il provider aspetta 15 minuti.
  agent {
    enabled = false
  }
  stop_on_destroy = true

  scsi_hardware = "virtio-scsi-single"

  cpu {
    cores = each.value.cores
    # host: pve è standalone, nessuna migrazione da garantire.
    type = "host"
  }

  memory {
    dedicated = each.value.memory
  }

  disk {
    datastore_id = each.value.datastore
    import_from  = "local:import/${local.rocky10_image.file}"
    interface    = "scsi0"
    # raw: su LVM (thin o thick) il volume è un blocco, non un file qcow2.
    file_format = "raw"
    size        = each.value.disk_size
    discard     = "on"
    iothread    = true
  }

  initialization {
    datastore_id = each.value.datastore

    ip_config {
      ipv4 {
        address = "${each.value.ip}/24"
        gateway = "192.168.10.254"
      }
    }

    # Stessi resolver di Claude-140 e delle LXC Rocky.
    dns {
      servers = ["1.1.1.1", "8.8.8.8", "192.168.10.254"]
    }

    # "rocky" è l'utente predefinito dell'immagine cloud, con sudo senza
    # password: è quello che usa Ansible (become: true in site.yml).
    # ATTENZIONE (ADR-010): cambiare le chiavi qui ricrea la VM. Oggi non ha
    # dati, ma una VM futura con dati va trattata come le LXC.
    user_account {
      username = "rocky"
      keys     = concat([trimspace(tls_private_key.vm_ssh_keys[each.key].public_key_openssh)], each.value.ssh_keys)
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
    # Aggiornare l'immagine fissata sopra deve valere solo per le VM nuove:
    # su quelle esistenti un import_from diverso le ricreerebbe.
    ignore_changes = [disk[0].import_from]
  }
}

# Firewall: come Claude-140, ma l'uscita resta libera anche verso le reti
# private, salvo private_egress = false. Netbird-141 fa da routing peer per 192.168.10.0/24, quindi deve
# poter parlare con la LAN. Il traffico che arriva da casa esce con l'IP della
# VM solo se la route su NetBird Cloud ha masquerade attivo: senza, ipfilter
# qui sotto scarterebbe i pacchetti con l'IP di origine di casa.
resource "proxmox_virtual_environment_firewall_ipset" "vms" {
  for_each  = var.vms
  provider  = proxmox.secure
  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.rocky[each.key].vm_id

  name    = "ipfilter-net0"
  comment = "Unico IP ammesso su net0 di ${each.key}"

  cidr {
    name = each.value.ip
  }
}

resource "proxmox_virtual_environment_firewall_options" "vms" {
  for_each = var.vms
  provider = proxmox.secure
  # Prima regole e ipset, poi policy DROP e ipfilter (come in vm.tf).
  depends_on = [
    proxmox_virtual_environment_firewall_rules.vms,
    proxmox_virtual_environment_firewall_ipset.vms,
  ]

  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.rocky[each.key].vm_id

  enabled       = true
  input_policy  = "DROP"
  output_policy = "ACCEPT"
  ipfilter      = true
  macfilter     = true
  dhcp          = false
  radv          = false
  ndp           = false
}

resource "proxmox_virtual_environment_firewall_rules" "vms" {
  for_each  = var.vms
  provider  = proxmox.secure
  node_name = "pve"
  vm_id     = proxmox_virtual_environment_vm.rocky[each.key].vm_id

  # Unico ingresso comune: SSH da pve-management per Ansible. NetBird non ascolta
  # porte pubbliche: il collegamento diretto nasce in uscita (hole punching)
  # e le risposte passano come ESTABLISHED; il fallback è il relay in TCP.
  rule {
    type    = "in"
    action  = "ACCEPT"
    comment = "SSH da pve-management (Ansible)"
    source  = "192.168.10.200"
    proto   = "tcp"
    dport   = "22"
  }

  dynamic "rule" {
    for_each = each.value.ingress
    content {
      type    = "in"
      action  = "ACCEPT"
      comment = rule.value.comment
      source  = rule.value.source
      proto   = "tcp"
      dport   = rule.value.port
    }
  }

  # Stesse reti di firewall.tf. Blocca anche il DNS del gateway, terzo in
  # elenco: i primi due sono pubblici.
  dynamic "rule" {
    for_each = each.value.private_egress ? [] : [1]
    content {
      type    = "out"
      action  = "DROP"
      comment = "Nessun accesso a reti private da ${each.key}"
      dest    = "10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,169.254.0.0/16"
      log     = "info"
    }
  }
}
