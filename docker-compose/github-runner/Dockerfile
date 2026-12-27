# Runner GitHub Actions con ciò che le prove di gorlix/Calendar si aspettano di
# trovare già installato, come nell'immagine ubuntu-latest di GitHub.
FROM node:22-bookworm-slim AS node

FROM ghcr.io/actions/actions-runner:2.339.1
USER root
# postgresql: le prove usano psql e initdb; il cluster di default non viene avviato.
# google-chrome dal .deb ufficiale: su Ubuntu il pacchetto chromium è uno snap.
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential pkg-config libssl-dev \
      openssl python3 file xz-utils gh postgresql postgresql-client \
 && curl -fsSL --retry 3 -o /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
 && apt-get install -y --no-install-recommends /tmp/chrome.deb \
 && rm -rf /tmp/chrome.deb /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# Rust fuori da /home/runner, che è un volume: così si aggiorna con l'immagine.
# CARGO_HOME resta ~/.cargo, il percorso che i workflow mettono in cache.
ENV RUSTUP_HOME=/opt/rustup
RUN curl -fsSL --retry 3 https://sh.rustup.rs \
      | CARGO_HOME=/opt/cargo sh -s -- -y --no-modify-path --profile minimal -c rustfmt -c clippy \
 && chown -R runner:runner /opt/rustup /opt/cargo
ENV PATH=/opt/cargo/bin:$PATH
USER runner
