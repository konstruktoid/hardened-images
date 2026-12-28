#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
export HISTSIZE=0
export HISTFILESIZE=0

if command -v cloud-init > /dev/null 2>&1; then
  cloud-init status --wait || cloud-init status --long
fi

apt-get --assume-yes --update -o DPkg::Lock::Timeout=300 full-upgrade

# scripts/cleanup.sh keeps only the running kernel, so the upgraded one has to be booted first.
# Packer hangs on a session that is still open when the network stops, so close them all before rebooting.
systemd-run --collect --unit=packer-reboot \
  bash -c 'systemctl stop ssh.socket ssh.service; pkill -KILL -x sshd-session; systemctl reboot'

# Hold the session open so that Packer sees the disconnect instead of starting the next provisioner.
sleep 300

printf 'error: the machine did not reboot\n' >&2
exit 1
