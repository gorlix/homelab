# Api Endpoint
variable "proxmox_api_url" {
  type        = string
  description = "L'endpoint API del server Proxmox principale"
  default     = "https://192.168.10.199:8006/api2/json"
}

# Token Id
variable "proxmox_token_id" {
  type        = string
  description = "Il Token ID per l'autenticazione su Proxmox VE"
  default     = "opentofu@pve!tofu-token"
}

variable "proxmox_token_secret" {
  type        = string
  description = <<-EOT
    Il segreto del token API per Proxmox VE. Override manuale opzionale, utile per test
    senza dipendere da Connect. Se lasciato a null (caso normale), il segreto viene letto
    dall'item 1Password indicato in onepassword_proxmox_token_item_title tramite Connect.
  EOT
  sensitive   = true
  default     = null
}

# 1Password Connect
variable "onepassword_connect_url" {
  type        = string
  description = "URL del bridge locale di 1Password Connect (equivalente a OP_CONNECT_HOST)"
  default     = "http://localhost:8080"
}

variable "onepassword_connect_token" {
  type        = string
  description = "Access token per 1Password Connect Server (equivalente a OP_CONNECT_TOKEN). Deve essere un token di accesso valido per il server Connect, non il file di credenziali del server stesso. Se il valore è null, OpenTofu userà il token esportato in ambiente come OP_CONNECT_TOKEN."
  sensitive   = true
  default     = null
}

variable "onepassword_vault_id" {
  type        = string
  description = <<-EOT
    UUID del vault 1Password in cui salvare le chiavi SSH generate per i container e
    da cui leggere il token API di Proxmox. Nessun default apposta: se manca, l'apply
    deve fallire subito invece di scrivere silenziosamente nel vault sbagliato.
    Si ottiene con: curl -s -H "Authorization: Bearer $OP_CONNECT_TOKEN" \
      http://localhost:8080/v1/vaults
  EOT
}

variable "onepassword_proxmox_token_item_title" {
  type        = string
  description = "Titolo dell'item 1Password (categoria API_CREDENTIAL) che contiene il token API Proxmox nel campo 'credential'. Deve corrispondere esattamente all'item già esistente nel vault."
  default     = "Proxmox API Token"
}

# Mappa Nodi / Container Target
variable "containers" {
  type = map(object({
    vmid      = number
    ip        = string
    gateway   = string
    cores     = number
    memory    = number
    disk_size = number
    # Nomi delle cartelle sotto /opt/docker-compose/ che il ruolo Ansible
    # docker_service deve copiare e avviare SU QUESTO host specifico (Fase 2 di
    # site.yml, letto per-host da inventory.yml — non più una lista unica valida
    # per tutto il gruppo docker_nodes, dato che ora i nodi fanno cose diverse).
    services = list(string)
    # Path opzionale su `pve` (il nodo Proxmox, non la LXC) da montare come bind
    # mount dentro il container. Vive fuori dal disco della LXC: sopravvive a un
    # destroy+recreate del container (es. la sostituzione forzata quando cambia
    # initialization.user_account.keys — vedi incidente 14/09/2026, dati PACA in
    # produzione persi perché il backup locale era sullo stesso disco della LXC
    # ricreata). null per i container che non ne hanno bisogno.
    backup_host_path = optional(string, null)
    # Come backup_host_path, ma per i dati veri del servizio e non per i suoi
    # backup: montato come mp1 in /mnt/persistent-data. Sul nodo il path deve
    # essere il mountpoint di un LV dedicato già creato (vedi ADR-014), con la
    # directory sottostante chattr +i: se l'LV non è montato il servizio fallisce
    # in scrittura invece di riempire la root di pve. null per tutti gli altri.
    data_host_path = optional(string, null)
    # true per i container che devono creare un'interfaccia WireGuard (es. client
    # Netbird): serve passthrough di /dev/net/tun, che un container LXC unprivileged
    # con solo `features.nesting` non ha di default. Gestito con un local-exec
    # dedicato in main.tf (stesso schema del blocco backup_host_path sopra).
    tun_device = optional(bool, false)
    # true per i container che vanno chiusi dal firewall Proxmox (regole in
    # firewall.tf): attiva `firewall=1` sull'interfaccia net0. Default false:
    # le LXC esistenti restano come sono, nessun diff nel plan.
    firewall = optional(bool, false)
    # Storage Proxmox del disco root. Default local-lvm (thin pool) per non
    # cambiare le LXC esistenti: cambiarlo su una LXC già creata la ricrea.
    datastore = optional(string, "local-lvm")
  }))
  description = "Mappa dei container LXC da creare su Proxmox"
  default = {
    "Docker-100" = {
      vmid      = 100
      ip        = "192.168.10.100/24"
      gateway   = "192.168.10.254"
      cores     = 4
      memory    = 8192
      disk_size = 50
      services  = ["linkwarden", "monitoring", "karakeep", "google-workspace-mcp", "carlo-vault", "kokoro-tts"]
      # Backup di Karakeep (servizio `backup` nel suo compose). Docker-100
      # esisteva già: il mount è stato aggiunto a mano con `pct set` il
      # 09/10/2026, il local-exec in main.tf gira solo alla creazione.
      backup_host_path = "/var/lib/pve-persistent/karakeep-backups"
    }

    "Traefik-110" = {
      vmid      = 110
      ip        = "192.168.10.110/24"
      gateway   = "192.168.10.254"
      cores     = 2
      memory    = 2048
      disk_size = 20
      services  = ["traefik"]
    }

    # LXC dedicata (non su Docker-100): agent-runner monta /var/run/docker.sock
    # dell'host per creare le sandbox dell'agente AI (e un sidecar docker:dind
    # per conversazione) — chi ha quell'accesso controlla l'intero daemon
    # Docker, non solo la propria rete. Isolata qui per non condividere il
    # blast radius con Nextcloud/Authentik/bot su Docker-100.
    "Paca-120" = {
      vmid              = 120
      ip                = "192.168.10.120/24"
      gateway           = "192.168.10.254"
      cores             = 4
      memory            = 8192
      disk_size         = 60
      services          = ["paca"]
      backup_host_path  = "/var/lib/pve-persistent/paca-backups"
    }

    # LXC dedicata (non su Docker-100/Paca-120): ospiterà un runner GitHub
    # Actions self-hosted per il deploy di staging di project_minder — un
    # runner con accesso Docker (build/gestione container) è equivalente a
    # root sull'host che lo ospita, stessa classe di rischio già isolata per
    # Paca-120/agent-runner. services vuoto: la registrazione del runner e il
    # docker-compose.yml di minder-server/Caddy arrivano dopo a mano
    # (nessun compose ancora versionato in docker-compose/minder-server/) —
    # aggiungere "minder-server" qui solo una volta che quella cartella esiste,
    # altrimenti il ruolo Ansible docker_service fallisce al copy.
    "Minder-130" = {
      vmid      = 130
      ip        = "192.168.10.130/24"
      gateway   = "192.168.10.254"
      cores     = 1
      memory    = 2048
      disk_size = 10
      services  = []
    }

    # LXC dedicata per il client Netbird (netbird.io), mesh VPN WireGuard-based
    # in affiancamento a Tailscale — test, non sostituzione. Backend Netbird Cloud
    # (SaaS), non self-hosted. Isolata in una LXC propria come Paca-120/Minder-130
    # invece che dentro Traefik-110: nessuna relazione con Traefik/cloudflared.
    # tun_device = true perché il client deve creare un'interfaccia WireGuard
    # (richiede /dev/net/tun + NET_ADMIN, non garantiti di default in un container
    # unprivileged con solo nesting).
    #
    # vmid 113, non 101 né 102: la migrazione a Terraform di dell-emc è graduale,
    # questo file NON è l'inventario completo delle VM/container reali su pve.
    # Due tentativi falliti il 30/09/2026 prima di questo: vmid 101 era un LXC
    # Twingate esistente (mai dichiarato qui), vmid 102 una VM QEMU
    # "Nextcloud-Ale" da 200G (ID condivisi tra VM e container in Proxmox, non
    # solo tra container — pct list da solo non basta). Entrambe verificate
    # intatte dopo l'incidente, rimosse a mano dallo state (tofu state rm).
    # 113 verificato libero con `pvesh get /cluster/resources --type vm`
    # (unione VM+container in un colpo solo), non con liste separate. Prima di
    # aggiungere un nuovo container qui, ripetere quella query sul nodo reale.
    "Netbird-113" = {
      vmid    = 113
      ip      = "192.168.10.113/24"
      gateway = "192.168.10.254"
      cores   = 1
      # 512 (valore iniziale) era insufficiente: il ruolo comune fa un `dnf
      # update -y "*"` completo su ogni nodo (non solo Netbird), e su un Rocky
      # Linux 9 fresco senza swap questo ha saturato la cgroup memory al 99%
      # (533M/536M, verificato dal vivo) fino a bloccare pct exec/sshd — non un
      # problema di rete, di lock o di configurazione. 2048, come
      # Traefik-110/Minder-130 (stesso schema: nodo leggero ma comunque deve
      # reggere l'update completo + Docker).
      memory     = 2048
      disk_size  = 8
      # Vuota dal 14/12/2026 (HOME-94): lo stack netbird ora punta al control
      # plane self-hosted, e un giro di Ansible sposterebbe questo peer, ancora
      # su NetBird Cloud, fuori dal Cloud. Il container già avviato resta com'è
      # finché la LXC non viene dismessa (HOME-98). Cambiare services non
      # tocca la LXC: finisce solo nell'inventario Ansible.
      services   = []
      tun_device = true
    }

    # LXC dedicata al runner GitLab CI: monta docker.sock per l'executor
    # docker, quindi ogni job è di fatto root su questa LXC. Isolata per lo
    # stesso motivo di Paca-120/Minder-130: niente dati né altri servizi qui.
    # Nessuna esposizione pubblica: il runner si collega lui verso GitLab.
    "GitlabRunner-114" = {
      vmid      = 114
      ip        = "192.168.10.114/24"
      gateway   = "192.168.10.254"
      # 8/8192 per reggere concurrent = 6 (circa 1 core a job, picco 1,4 GB con
      # 2 slot, swap 0): applicati con pct set il 02/11/2026. Disco fermo a 30:
      # picco 18,5 GB, e il thin pool è al 75%.
      cores     = 8
      memory    = 8192
      disk_size = 30
      services  = ["gitlab-runner"]
    }

    # LXC dedicata a OpenMausBot (ADR-012): i bot hanno una shell reale con i
    # privilegi dell'utente del server, quindi niente dati né altri servizi qui,
    # come Paca-120/Minder-130. In più il firewall Proxmox (firewall.tf) la
    # chiude verso la LAN: entra solo Traefik-110 sulla 8080 e Ansible da
    # pve-management, esce solo verso Internet. 117 è il primo vmid libero,
    # verificato con `pvesh get /cluster/resources --type vm` il 15/10/2026
    # (115 è la VM Kasm, 116 un'altra unità, entrambe fuori da questo file).
    "Maus-117" = {
      vmid             = 117
      ip               = "192.168.10.117/24"
      gateway          = "192.168.10.254"
      # 4/12288 dal 22/11/2026 (HOME-61): l'LXC fa anche da host Docker per i
      # desktop dei bot di OpenMausBot, 4 GB e 2 CPU ciascuno (limiti decisi
      # upstream), più omb (mem_limit 3g). Prima 2/4096. Disco fermo a 30: il
      # thin pool local-lvm era all'89%, l'immagine base dei desktop è circa
      # 2 GB e la build cache Docker si può svuotare (ADR-012).
      cores            = 4
      memory           = 12288
      disk_size        = 30
      services         = ["openmausbot"]
      backup_host_path = "/var/lib/pve-persistent/openmausbot-backups"
      firewall         = true
    }

    # LXC dedicata a Rakazo (ADR-013): il supervisor ha docker.sock e avvia per
    # ogni bot un "computer" (desktop + Chromium) guidato da un agente, quindi
    # stesso isolamento di Maus-117, firewall compreso. Disco su `Storage`
    # (LVM thick su sdb1) e non su local-lvm: il thin pool era all'80% il
    # 10/11/2026 e le immagini e le home dei bot crescono. vmid 118 libero,
    # verificato via API Proxmox lo stesso giorno.
    "Rakazo-118" = {
      vmid             = 118
      ip               = "192.168.10.118/24"
      gateway          = "192.168.10.254"
      cores            = 4
      memory           = 8192
      disk_size        = 40
      datastore        = "Storage"
      services         = ["rakazo"]
      backup_host_path = "/var/lib/pve-persistent/rakazo-backups"
      firewall         = true
    }

    # LXC dedicata a Paperless-ngx (ADR-014): documenti personali in
    # produzione. A differenza di PACA non solo i backup ma tutti i dati
    # (Postgres, media, consume, export) stanno fuori dalla LXC, su un LV
    # dedicato del VG Storage montato su pve: un destroy+recreate non li tocca.
    # Root su Storage per lo stesso motivo di Rakazo-118 (thin pool all'81% il
    # 13/11/2026). Firewall attivo dal 14/11/2026 (HOME-53), solo in
    # ingresso: il webdav della cartella consume non ha autenticazione e deve
    # essere raggiungibile solo da Traefik-110 (regole in firewall.tf).
    # vmid 119 libero, verificato via API Proxmox il 13/11/2026.
    "Paperless-119" = {
      vmid           = 119
      ip             = "192.168.10.119/24"
      gateway        = "192.168.10.254"
      cores          = 4
      memory         = 4096
      disk_size      = 20
      datastore      = "Storage"
      services       = ["paperless"]
      data_host_path = "/var/lib/pve-persistent/paperless"
      firewall       = true
    }

    # Per aggiungere macchine future basterà inserire qui nuovi blocchi, ad esempio:
    # "rocky-target-101" = {
    #   vmid      = 101
    #   ip        = "192.168.10.101/24"
    #   gateway   = "192.168.10.1"
    #   cores     = 2
    #   memory    = 4096
    #   disk_size = 30
    #   services  = []
    # }
  }
}

# VM Rocky Linux 10 (QEMU), gestite in vms.tf. Primo passo della migrazione da
# LXC a VM (HOME-94): kernel proprio invece di quello di pve, e niente
# passthrough di device a mano come tun_device sopra. Come var.containers ogni
# voce entra nell'inventario Ansible in docker_nodes (ruoli common, hawser e
# i servizi elencati), ma con l'utente "rocky" dell'immagine cloud e sudo.
# Claude-140 resta fuori (vm.tf): è Debian e ha il suo ruolo.
variable "vms" {
  type = map(object({
    vmid      = number
    ip        = string # senza /24: serve anche all'ipset di ipfilter
    cores     = number
    memory    = number
    disk_size = number # GB, non meno dei 10 dell'immagine cloud
    services  = list(string)
    # Porte TCP della VM aperte nel firewall Proxmox solo per Traefik-110
    # (192.168.10.110), per i servizi pubblicati dal Cloudflare Tunnel.
    traefik_ports = optional(list(number), [])
    # Come containers[*].datastore. Cambiarlo su una VM già creata la ricrea.
    datastore = optional(string, "local-lvm")
  }))
  description = "Mappa delle VM Rocky da creare su Proxmox"
  default = {
    # Client NetBird e routing peer della LAN 192.168.10.0/24 verso casa
    # (HOME-95), più il control plane NetBird self-hosted in prova dietro il
    # Cloudflare Tunnel (se il signal gRPC non regge si resta su NetBird
    # Cloud). Sostituisce la LXC Netbird-113, da dismettere quando questa è
    # collegata (HOME-98). 2/4096/20 per reggere anche il control plane. vmid e IP liberi su pve il
    # 14/12/2026 (cluster resources via API); l'IP va comunque verificato con
    # un ping da pve-management prima dell'apply.
    "Netbird-141" = {
      vmid      = 141
      ip        = "192.168.10.141"
      cores     = 2
      memory    = 4096
      disk_size = 20
      services  = ["netbird", "netbird-server"]
      # 8080 dashboard, 8081 netbird-server (docker-compose/netbird-server).
      traefik_ports = [8080, 8081]
    }
  }
}

# LXC ospiti (guest.tf, ADR-014). Default vuoto apposta: i valori reali (nome
# utente e chiave pubblica di una persona esterna) non vanno nel repo pubblico,
# li passa guest.auto.tfvars su pve-management (vedi guest.auto.tfvars.example).
variable "guest_containers" {
  description = "LXC concesse a persone esterne, chiave = hostname"
  type = map(object({
    vmid          = number
    ip            = string # CIDR, es. 192.168.10.121/24
    cores         = number
    memory        = number # MB
    disk_size     = number # GB
    username      = string
    ssh_keys      = list(string) # chiavi pubbliche dell'ospite (utente con sudo)
    root_ssh_keys = list(string) # chiavi pubbliche di root: solo pve-management
  }))
  default = {}
}
