FROM node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb AS node
RUN npm install -g @openai/codex@0.167.0 && codex --version

FROM rust:1.90-bookworm@sha256:3914072ca0c3b8aad871db9169a651ccfce30cf58303e5d6f2db16d1d8a7e58f
ARG TARGETARCH
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    clang cmake gh jq libclang-dev libsqlite3-dev openssh-server python3 ripgrep sqlite3 \
    && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_* \
    && rustup component add rustfmt clippy
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/@openai/codex/ /opt/codex/
ARG AGENT_UID=501
RUN apt-get update && apt-get install -y --no-install-recommends python3-websockets && rm -rf /var/lib/apt/lists/*
RUN chmod +x /opt/codex/bin/codex.js && ln -s /opt/codex/bin/codex.js /usr/local/bin/codex \
    && case "$TARGETARCH" in \
       arm64) arch=aarch64; checksum=17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c ;; \
       amd64) arch=x86_64; checksum=14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d ;; \
       *) exit 1 ;; esac \
    && curl --fail --location --retry 3 "https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-$arch" -o /usr/local/bin/herdr \
    && echo "$checksum  /usr/local/bin/herdr" | sha256sum --check \
    && chmod 755 /usr/local/bin/herdr && herdr --version && codex --version \
    && useradd --uid "$AGENT_UID" --create-home --shell /bin/bash agent && usermod -p '*' agent \
    && install -d -m 755 /run/sshd /var/lib/copynest-sshd /opt/copynest
COPY entrypoint.sh /opt/copynest/
COPY manager.md manager-api.py /opt/copynest/
RUN chmod 755 /opt/copynest/entrypoint.sh
ENV CARGO_HOME=/home/agent/.cargo RUSTUP_HOME=/usr/local/rustup
WORKDIR /workspace/CopyNest/.copynest-sandbox
ENTRYPOINT ["/opt/copynest/entrypoint.sh"]
