# Runner GitHub Actions con ciò che i workflow di gorlix/Calendar si aspettano di
# trovare già installato: l'elenco è in docs/prove-e-release.md di quel repo.
FROM node:24-bookworm-slim AS node

FROM ghcr.io/actions/actions-runner:2.339.1
USER root
# PostgreSQL 17 (la versione del Calendario) dal repo ufficiale: Ubuntu 24.04 ha la 16.
# Le prove usano psql e initdb, il cluster di default non viene avviato.
RUN apt-get update && apt-get install -y --no-install-recommends postgresql-common ca-certificates \
 && /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y \
 && apt-get install -y --no-install-recommends postgresql-17 postgresql-client-17 \
 && rm -rf /var/lib/apt/lists/*
# libwebkit2gtk, libxdo, libayatana, librsvg: servono a compilare l'app Tauri.
# openjdk-21: Android; versioni più nuove non vanno col Kotlin del progetto.
# google-chrome dal .deb ufficiale: su Ubuntu il pacchetto chromium è uno snap.
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential binutils cmake pkg-config libssl-dev \
      openssl python3 file xz-utils gh fonts-noto-color-emoji openjdk-21-jdk-headless \
      libwebkit2gtk-4.1-dev libxdo-dev libayatana-appindicator3-dev librsvg2-dev \
 && curl -fsSL --retry 3 -o /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
 && apt-get install -y --no-install-recommends /tmp/chrome.deb \
 && rm -rf /tmp/chrome.deb /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# Rust fuori da /home/runner, che è un disco montato: così si aggiorna con l'immagine.
# CARGO_HOME resta ~/.cargo, il percorso che i workflow mettono in cache.
ENV RUSTUP_HOME=/opt/rustup
RUN curl -fsSL --retry 3 https://sh.rustup.rs \
      | CARGO_HOME=/opt/cargo sh -s -- -y --no-modify-path --profile minimal -c rustfmt -c clippy -t aarch64-linux-android \
 && chown -R runner:runner /opt/rustup /opt/cargo
ENV PATH=/opt/cargo/bin:$PATH
# L'SDK sta nel disco, non nell'immagine: le licenze le accetta il proprietario
# con `sdkmanager --licenses`, non una build.
ENV JAVA_HOME_21_X64=/usr/lib/jvm/java-21-openjdk-amd64 ANDROID_HOME=/home/runner/android-sdk
USER runner
