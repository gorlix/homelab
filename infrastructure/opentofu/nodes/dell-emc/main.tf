# Genero una chiave SSH dinamica in memoria per CIASCUN container. La chiave privata
# non viene mai scritta su disco qui: vive nello state (vedi ADR-006 per i limiti di
# questo approccio) e, solo per la durata dell'apply, in un file temporaneo su tmpfs
# (/run) che l'automazione Ansible usa per registrarla su 1Password prima di essere
# distrutta (vedi terraform_data.run_ansible più sotto).
resource "tls_private_key" "container_ssh_keys" {
  for_each  = var.containers
  algorithm = "ED25519"
}

# Definizione dei Container LXC
resource "proxmox_virtual_environment_container" "rocky_targets" {
  for_each = var.containers
  provider = proxmox.secure

  node_name   = "pve"
  vm_id       = each.value.vmid
  description = "Container Target ${each.key} gestito via OpenTofu"

  unprivileged = true

  initialization {
    hostname = each.key

    ip_config {
      ipv4 {
        address = each.value.ip
        gateway = each.value.gateway
      }
    }

    user_account {
      keys = [
        trimspace(tls_private_key.container_ssh_keys[each.key].public_key_openssh)
      ]
    }
  }

  cpu {
    cores = each.value.cores
  }

  memory {
    dedicated = each.value.memory
  }

  disk {
    datastore_id = each.value.datastore
    size         = each.value.disk_size
  }

  operating_system {
    template_file_id = "local:vztmpl/rockylinux-9-default_20240912_amd64.tar.xz"
    type             = "centos"
  }

  features {
    nesting = true
  }

  network_interface {
    name     = "eth0"
    bridge   = "vmbr0"
    firewall = each.value.firewall
  }

  # I bind mount (mp0 di backup_host_path) li crea `pct set` via SSH, non
  # questa resource (l'API rifiuta i bind mount ai token, vedi sotto). Senza
  # ignore_changes il provider li legge come drift da rimuovere e, siccome
  # mount_point "forces replacement", un apply distruggerebbe la LXC: il
  # 09/10/2026 `plan` voleva ricreare Paca-120 proprio per il suo mp0.
  lifecycle {
    ignore_changes = [mount_point]
  }

  # AUTO-SETUP SSH: Installa openssh-server, genera le chiavi host ed avvia il servizio
  provisioner "local-exec" {
    command = "ssh -o StrictHostKeyChecking=no root@192.168.10.199 'pct exec ${each.value.vmid} -- bash -c \"dnf install -y openssh-server && ssh-keygen -A && systemctl enable --now sshd\"'"
  }

  # Bind mount opzionale verso una directory sul nodo Proxmox stesso (`pve`),
  # non sul disco della LXC: sopravvive a un destroy+recreate del container
  # (vedi backup_host_path in variables.tf). NON un blocco nativo mount_point:
  # tentato in un primo momento, ma l'API Proxmox rifiuta i mount point di
  # tipo bind per QUALUNQUE token API, anche root@pve!tofu-token — "mount
  # point type bind is only allowed for root@pam", una restrizione hardcoded
  # di Proxmox indipendente dai privilegi del token (scoperto il 16/09/2026
  # con un create fallito su Paca-120, container temporaneamente sparita).
  # `pct set` via SSH diretto come root reale bypassa la restrizione, stesso
  # meccanismo già usato sopra per il bootstrap SSH. Idempotente: riscrive la
  # riga mp0 ad ogni apply, non serve un controllo "già presente".
  #
  # Tre dettagli non ovvi, tutti necessari:
  # - chown 100000:100000: la LXC è unprivileged, il suo root è uid 100000
  #   sull'host; senza questo la directory (root:root) non sarebbe scrivibile
  #   dal container e db-backup fallirebbe con "permission denied".
  # - pct reboot: un mp aggiunto a un container già avviato si attiva solo al
  #   riavvio. Senza, Ansible farebbe partire db-backup PRIMA che il mount
  #   esista e Docker creerebbe /mnt/persistent-backups sul disco della LXC,
  #   in silenzio: backup di nuovo effimeri, il problema che questo blocco
  #   deve evitare.
  # - il ciclo di attesa: Ansible parte subito dopo questo provisioner e
  #   ha bisogno di sshd già di nuovo raggiungibile.
  provisioner "local-exec" {
    command = <<-EOT
      : # no-op quando backup_host_path è null — mai lasciare il comando vuoto:
      : # OpenTofu rifiuta un local-exec con command="" ("must be a non-empty
      : # string"), scoperto il 30/09/2026 creando Netbird-113 (primo container
      : # con backup_host_path=null creato sotto questa versione di Tofu).
      %{if each.value.backup_host_path != null~}
      set -e
      ssh -o StrictHostKeyChecking=no root@192.168.10.199 'chown 100000:100000 ${each.value.backup_host_path} && pct set ${each.value.vmid} -mp0 ${each.value.backup_host_path},mp=/mnt/persistent-backups && pct reboot ${each.value.vmid}'
      for i in $(seq 1 40); do
        if ssh -o StrictHostKeyChecking=no root@192.168.10.199 'pct exec ${each.value.vmid} -- systemctl is-active sshd' >/dev/null 2>&1; then
          break
        fi
        sleep 3
      done
      %{endif~}
    EOT
  }

  # Bind mount dei dati (data_host_path in variables.tf) come mp1: stesso
  # meccanismo e stessi tre dettagli del blocco mp0 qui sopra. Niente chown:
  # il path è il mountpoint di un LV preparato a mano (ADR-014), già di
  # 100000:100000; un chown qui toccherebbe la directory immutabile sotto, se
  # l'LV non fosse montato.
  provisioner "local-exec" {
    command = <<-EOT
      : # no-op quando data_host_path è null (vedi commento sul blocco mp0)
      %{if each.value.data_host_path != null~}
      set -e
      ssh -o StrictHostKeyChecking=no root@192.168.10.199 'mountpoint -q ${each.value.data_host_path} && pct set ${each.value.vmid} -mp1 ${each.value.data_host_path},mp=/mnt/persistent-data && pct reboot ${each.value.vmid}'
      for i in $(seq 1 40); do
        if ssh -o StrictHostKeyChecking=no root@192.168.10.199 'pct exec ${each.value.vmid} -- systemctl is-active sshd' >/dev/null 2>&1; then
          break
        fi
        sleep 3
      done
      %{endif~}
    EOT
  }

  # Passthrough di /dev/net/tun per i container che devono creare interfacce
  # WireGuard (vedi tun_device in variables.tf, es. il client Netbird). Un
  # container unprivileged con solo `features.nesting = true` non ha questo
  # device di default: serve abilitarlo esplicitamente nel file di config LXC
  # sull'host Proxmox, non c'è un attributo dedicato nel provider bpg/proxmox
  # per farlo dichiarativamente. Stesso approccio già in uso sopra per il bind
  # mount di backup_host_path: `pct set`/edit diretto via SSH come root reale
  # sull'host, perché l'API Proxmox è più restrittiva del CLI su alcune
  # operazioni. grep -qxF prima di appendere: idempotente, non duplica le righe
  # a ogni apply. pct reboot: il device passthrough si attiva solo al riavvio,
  # stesso motivo del reboot già usato per mp0 sopra.
  provisioner "local-exec" {
    command = <<-EOT
      : # no-op quando tun_device è false — stesso motivo del commento sopra
      : # sul blocco backup_host_path: mai lasciare il comando vuoto.
      %{if each.value.tun_device~}
      set -e
      ssh -o StrictHostKeyChecking=no root@192.168.10.199 '
        CONF=/etc/pve/lxc/${each.value.vmid}.conf
        grep -qxF "lxc.cgroup2.devices.allow: c 10:200 rwm" "$CONF" || echo "lxc.cgroup2.devices.allow: c 10:200 rwm" >> "$CONF"
        grep -qxF "lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file" "$CONF" || echo "lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file" >> "$CONF"
        pct reboot ${each.value.vmid}
      '
      for i in $(seq 1 40); do
        if ssh -o StrictHostKeyChecking=no root@192.168.10.199 'pct exec ${each.value.vmid} -- systemctl is-active sshd' >/dev/null 2>&1; then
          break
        fi
        sleep 3
      done
      %{endif~}
    EOT
  }
}

# Generazione dell'inventory.yml per Ansible. op_item_title è il titolo con cui il
# ruolo onepassword_ssh_keys (ansible/roles/onepassword_ssh_keys) salverà la chiave
# del rispettivo host su 1Password: la convenzione va tenuta in sync manualmente,
# tls_private_key non espone il nome del container come attributo utilizzabile qui.
resource "local_file" "ansible_inventory" {
  filename = "${path.module}/../../../ansible/inventory.yml"
  content  = <<EOT
all:
  children:
    docker_nodes:
      hosts:
%{for name, config in var.containers~}
        ${name}:
          ansible_host: ${split("/", config.ip)[0]}
          ansible_user: root
          op_item_title: "${name}-ssh"
          services: ${jsonencode(config.services)}
%{endfor~}
%{for name, config in var.vms~}
        ${name}:
          ansible_host: ${config.ip}
          ansible_user: rocky
          op_item_title: "${name}-ssh"
          services: ${jsonencode(config.services)}
%{endfor~}
EOT
}

# AUTOMAZIONE FINALE: trigger automatico di Ansible in sequenza, non appena i
# container sono su e l'inventory è stato rigenerato.
# Chiavi di LXC e VM insieme: Ansible le usa tutte dallo stesso ssh-agent e
# le registra su 1Password con lo stesso ruolo. I nomi non si sovrappongono
# perché vmid e nomi sono unici su pve.
locals {
  all_ssh_keys = merge(tls_private_key.container_ssh_keys, tls_private_key.vm_ssh_keys)
}

resource "terraform_data" "run_ansible" {
  # Le regole firewall prima di Ansible: con il firewall di Maus-117/Rakazo-118 attivo e
  # le regole non ancora scritte, l'SSH da pve-management cadrebbe nel DROP.
  depends_on = [
    proxmox_virtual_environment_container.rocky_targets,
    proxmox_virtual_environment_vm.rocky,
    proxmox_virtual_environment_firewall_options.vms,
    proxmox_virtual_environment_firewall_rules.vms,
    local_file.ansible_inventory,
    proxmox_virtual_environment_firewall_options.isolated,
    proxmox_virtual_environment_firewall_rules.isolated,
    proxmox_virtual_environment_firewall_options.paperless,
    proxmox_virtual_environment_firewall_rules.paperless
  ]

  triggers_replace = [
    local_file.ansible_inventory.id
  ]

  provisioner "local-exec" {
    working_dir = "${path.module}/../../../ansible"
    command     = <<EOT
      set -euo pipefail

      # Deve girare prima di ansible-playbook: Ansible risolve staticamente tutti i
      # moduli usati nel playbook (anche di play che non matchano host) prima di
      # eseguire il primo task, quindi la collection non può auto-installarsi da un
      # task interno a site.yml (verificato: fallisce con "couldn't resolve module").
      ansible-galaxy collection install -r requirements.yml

      # SECRETS_FILE porta le chiavi SSH appena generate ad Ansible (ruolo
      # onepassword_ssh_keys) perché le scriva su 1Password. Vive solo su tmpfs
      # (/run) per la durata di questo provisioner e viene distrutto (shred, non
      # semplice rm) qualunque sia l'esito del playbook: non deve mai finire su
      # disco persistente né tantomeno nel repo git.
      SECRETS_FILE=""
      trap 'ssh-agent -k >/dev/null 2>&1; [ -n "$SECRETS_FILE" ] && shred -u "$SECRETS_FILE" 2>/dev/null' EXIT

      eval $(ssh-agent -s) > /dev/null
%{for name, key in local.all_ssh_keys ~}
      ssh-add - <<'EOF'
${key.private_key_openssh}
EOF
%{endfor ~}

      SECRETS_FILE=$(mktemp /run/tofu-op-secrets.XXXXXX)
      chmod 600 "$SECRETS_FILE"
      cat > "$SECRETS_FILE" <<'JSONEOF'
${jsonencode({
  container_ssh_keys = {
    for name, key in local.all_ssh_keys : name => {
      op_item_title = "${name}-ssh"
      public_key    = trimspace(key.public_key_openssh)
      private_key   = key.private_key_openssh
    }
  }
})}
JSONEOF

      # OP_CONNECT_HOST ha un default sensato, va sempre esportato. OP_CONNECT_TOKEN
      # invece va esportato SOLO se passato esplicitamente come -var: altrimenti,
      # sovrascriverlo con una stringa vuota cancellerebbe un token già valido
      # ereditato dall'ambiente di chi lancia `tofu apply` (es. da
      # /opt/docker-compose/1password-connect/.env, la fonte canonica, vedi ADR-006
      # e run.sh) — bug reale trovato mentre si testava questo stesso file.
      export OP_CONNECT_HOST="${var.onepassword_connect_url}"
      %{if var.onepassword_connect_token != null~}
      export OP_CONNECT_TOKEN="${var.onepassword_connect_token}"
      %{endif~}

      ANSIBLE_HOST_KEY_CHECKING=False ansible-playbook -i inventory.yml site.yml \
        -e @"$SECRETS_FILE" \
        -e onepassword_vault_id="${var.onepassword_vault_id}"
    EOT
  }
}
