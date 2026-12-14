#!/usr/bin/env bash
# Human admin account on the pilot host: user lu, SSH key login,
# passwordless sudo. Idempotent. Run as root.
# The public key is not a secret; the private key stays with Lu.
set -euo pipefail

ADMIN_USER="${ADMIN_USER:-lu}"
ADMIN_PUBKEY="${ADMIN_PUBKEY:-ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIaX2RKrZ1BdgLUDuqCgex/fZPyJJq5XuTP1QzBXRL43 rasekl@localhost.localdomain}"

id "${ADMIN_USER}" >/dev/null 2>&1 || useradd -m -s /bin/bash "${ADMIN_USER}"
install -d -m 700 -o "${ADMIN_USER}" -g "${ADMIN_USER}" "/home/${ADMIN_USER}/.ssh"
touch "/home/${ADMIN_USER}/.ssh/authorized_keys"
grep -qxF "${ADMIN_PUBKEY}" "/home/${ADMIN_USER}/.ssh/authorized_keys" \
  || echo "${ADMIN_PUBKEY}" >> "/home/${ADMIN_USER}/.ssh/authorized_keys"
chmod 600 "/home/${ADMIN_USER}/.ssh/authorized_keys"
chown -R "${ADMIN_USER}:${ADMIN_USER}" "/home/${ADMIN_USER}/.ssh"

echo "${ADMIN_USER} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${ADMIN_USER}"
chmod 440 "/etc/sudoers.d/${ADMIN_USER}"
visudo -cf "/etc/sudoers.d/${ADMIN_USER}"

su - "${ADMIN_USER}" -c 'sudo -n true && echo "sudo ok for $(whoami)"'
