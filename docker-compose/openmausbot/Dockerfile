# Immagine locale di OpenMausBot (ADR-012). L'immagine pubblicata upstream
# (target `server`) non contiene nessun engine: senza le CLI qui sotto il
# server parte ma nessun bot può lavorare. Stesso schema di
# deploy/local/Dockerfile upstream, con queste differenze:
# - versioni fissate invece di "l'ultima di npm a ogni build", così Renovate
#   propone i bump (customManagers in renovate.json, commenti qui sotto);
# - niente Grok: non usato, una CLI in meno con accesso alla shell dei bot;
# - in più opencode, engine supportato upstream ma non nell'immagine.
# Cursor tolto il 07/12/2026 (HOME-90): da v0.1.194 non è più un engine a sé
# (confluito in Grok Build) e nessun bot lo usava.
#
# Il tag di FROM lo aggiorna Renovate (manager dockerfile, regola senza
# automerge in renovate.json: pre-1.0, rilasci quotidiani).
FROM ghcr.io/milind-soni/openmausbot:v0.1.198

USER root

# renovate: datasource=npm depName=@anthropic-ai/claude-code
ARG CLAUDE_CODE_VERSION=2.1.330
# renovate: datasource=npm depName=@openai/codex
ARG CODEX_VERSION=0.171.0
# renovate: datasource=npm depName=opencode-ai
ARG OPENCODE_VERSION=1.19.6

# HOME temporanea: le cache npm della build non devono finire nell'immagine
# né, soprattutto, nel volume /data (che è la HOME di maus a runtime).
RUN HOME=/tmp/omb-build-home npm install -g \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
      "@openai/codex@${CODEX_VERSION}" \
      "opencode-ai@${OPENCODE_VERSION}" \
  && rm -rf /tmp/omb-build-home /tmp/node-compile-cache

# Client Docker e SSH per i "Self-hosted VPS computers" (desktop dei bot,
# HOME-61, ADR-012): OpenMausBot lancia `docker -H ssh://<alias> ...` e un
# tunnel `ssh -L` verso il noVNC del desktop. Il daemon NON è qui: è quello
# dell'LXC, raggiunto via SSH come utente omb-docker (ruolo Ansible
# omb_vps_host). Solo la CLI, niente engine né docker.sock nel container.
# Versione fissata a mano: Renovate non legge il repo apt di Docker, si
# aggiorna guardando
# https://download.docker.com/linux/debian/dists/bookworm/stable/binary-amd64/Packages
ARG DOCKER_CLI_VERSION=5:29.10.0-1~debian.12~bookworm
RUN install -d -m 0755 /etc/apt/keyrings \
  && curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc \
  && echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian bookworm stable" \
     > /etc/apt/sources.list.d/docker.list \
  && apt-get update \
  && apt-get install -y --no-install-recommends \
       "docker-ce-cli=${DOCKER_CLI_VERSION}" openssh-client \
  && rm -rf /var/lib/apt/lists/* \
  && docker --version && ssh -V

# Antigravity non si installa qui: OpenMausBot scarica da solo il runtime
# ufficiale Google (circa 1.9 GB, SHA-256 verificato) dalla UI, in
# /data/.openmausbot/tools/. Escluso dal backup (docker-compose.yml).

USER maus
