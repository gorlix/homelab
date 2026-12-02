#!/usr/bin/env bash
# Backup notturno di ~/.claude di Claude-140 (ADR-015 §11), lanciato da
# claude140-backup.timer su pve-management.
#
# È pve-management a scaricarlo perché la VM, per firewall, non raggiunge né
# pve né Management. La chiave dedicata può solo produrre l'archivio: sulla VM
# ha command= forzato e restrict (ruolo claude_code_host), e l'archivio esclude
# .credentials.json (il login del Max non finisce nei backup).
# Destinazione su pve, fuori dalla VM come le altre unità (ADR-010): non 3-2-1.
set -euo pipefail

KEY=/root/.ssh/claude140-backup
DEST=/var/lib/pve-persistent/claude-backups
KEEP_DAYS=14
FILE="claude-$(date +%Y%m%d-%H%M).tar.gz"

ssh root@192.168.10.199 "mkdir -p $DEST"
# Il comando remoto lo decide authorized_keys sulla VM, non questa riga.
ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes claude@192.168.10.140 \
  | ssh root@192.168.10.199 "cat > $DEST/$FILE.part && gzip -t $DEST/$FILE.part && mv $DEST/$FILE.part $DEST/$FILE"
ssh root@192.168.10.199 "find $DEST -name 'claude-*.tar.gz' -mtime +$KEEP_DAYS -delete"
