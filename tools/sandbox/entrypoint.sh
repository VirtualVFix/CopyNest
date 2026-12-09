#!/bin/sh
set -eu
umask 077
key=/var/lib/copynest-sshd/host
if [ ! -f "$key" ]; then ssh-keygen -q -t ed25519 -N '' -f "$key"; fi
install -d -m 700 -o agent -g agent /home/agent/.codex
if [ ! -e /home/agent/.codex/config.toml ]; then
    install -o agent -g agent -m 600 /run/copynest-config /home/agent/.codex/config.toml
fi
# OpenSSH resets the environment when starting a session.
printf '%s\n' 'export PATH="/usr/local/cargo/bin:/usr/local/bin:$PATH"' \
    'export RUSTUP_HOME=/usr/local/rustup CARGO_HOME="$HOME/.cargo"' > /etc/profile.d/copynest.sh
exec /usr/sbin/sshd -D -e -p 2222 -h "$key" \
    -o 'SetEnv=RUSTUP_HOME=/usr/local/rustup CARGO_HOME=/home/agent/.cargo PATH=/usr/local/cargo/bin:/usr/local/bin:/usr/bin:/bin' \
    -o AllowUsers=agent -o PermitRootLogin=no -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no -o AuthenticationMethods=publickey \
    -o AuthorizedKeysFile=/run/copynest-authorized-key -o AllowAgentForwarding=no \
    -o AllowTcpForwarding=no -o X11Forwarding=no -o PermitTunnel=no
