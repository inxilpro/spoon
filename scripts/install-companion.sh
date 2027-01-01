#!/bin/sh
# Sets up a Linux machine as Spoon's companion, so Spoon.app can archive drives plugged into it.
# Spoon.app shows the command to run, with its public key:
#
#   curl -fsSL https://github.com/inxilpro/spoon/releases/download/vX.Y.Z/install-companion.sh \
#     | sudo sh -s -- 'ssh-ed25519 AAAA... spoon'
#
# It installs spoon-agent (checked against the release's checksum) as /usr/local/bin/spoon-agent
# and the tools Debian needs to read RAID, LVM, XFS, Btrfs, JFS, ReiserFS, NTFS and exFAT drives.
# It makes a `spoon` user that can log in over SSH only with that key, only to run
# `sudo spoon-agent --stdio`: no shell, no port forwarding. The agent only reads; it mounts
# drives read-only under /run/spoon. Running it again replaces the key and the agent.
# From 0.0.34 on, Spoon.app updates the agent itself (the agent's update request downloads
# the newer release's spoon-agent and spoon-rescue, checks their checksums and renames them
# into place), so run this again only for an older agent, a new key, or new tools.
#
#   --agent FILE   install this spoon-agent instead of downloading one
#   --no-packages  skip apt-get
set -eu

VERSION="0.0.56"
REPO="https://github.com/inxilpro/spoon/releases/download/v$VERSION"
PACKAGES="mdadm lvm2 xfsprogs btrfs-progs jfsutils reiserfsprogs ntfs-3g exfatprogs cryptsetup ldmtool smartmontools gddrescue python3"

AGENT=""
INSTALL_PACKAGES=1
KEY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --agent) AGENT="$2"; shift 2 ;;
    --no-packages) INSTALL_PACKAGES=0; shift ;;
    ssh-*|ecdsa-*) KEY="$1"; shift ;;
    *) echo "install-companion: unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$KEY" ]; then
  echo "install-companion: pass Spoon's public key, as Spoon.app shows it" >&2
  exit 2
fi
case "$KEY" in
  *'
'*|*'"'*) echo "install-companion: that does not look like one public key" >&2; exit 2 ;;
esac
if [ "$(id -u)" -ne 0 ]; then
  echo "install-companion: run it with sudo" >&2
  exit 1
fi
if [ "$(uname -m)" != "x86_64" ]; then
  echo "install-companion: spoon-agent is built for x86_64; this machine is $(uname -m)" >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if [ -n "$AGENT" ]; then
  cp "$AGENT" "$TMP/spoon-agent"
else
  echo "Downloading spoon-agent $VERSION"
  for FILE in spoon-agent-linux-x86_64 spoon-rescue; do
    curl -fsSL -o "$TMP/$FILE" "$REPO/$FILE"
    curl -fsSL -o "$TMP/$FILE.sha256" "$REPO/$FILE.sha256"
    WANT=$(cut -d' ' -f1 "$TMP/$FILE.sha256")
    GOT=$(sha256sum "$TMP/$FILE" | cut -d' ' -f1)
    if [ "$WANT" != "$GOT" ]; then
      echo "install-companion: $FILE does not match its checksum" >&2
      exit 1
    fi
  done
  mv "$TMP/spoon-agent-linux-x86_64" "$TMP/spoon-agent"
  # Only a local admin may image a drive. Do not grant the SSH account this command.
  install -m 755 -o root -g root "$TMP/spoon-rescue" /usr/local/bin/spoon-rescue
fi
chmod 755 "$TMP/spoon-agent"
"$TMP/spoon-agent" --version
install -m 755 -o root -g root "$TMP/spoon-agent" /usr/local/bin/spoon-agent

if [ "$INSTALL_PACKAGES" -eq 1 ] && command -v apt-get >/dev/null; then
  echo "Installing file system tools: $PACKAGES"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends $PACKAGES
fi

if ! id spoon >/dev/null 2>&1; then
  useradd --system --create-home --shell /bin/sh --comment "Spoon companion" spoon
fi
passwd -l spoon >/dev/null 2>&1 || true
HOME_DIR=$(getent passwd spoon | cut -d: -f6)
install -d -m 700 -o spoon -g spoon "$HOME_DIR/.ssh"
printf 'command="sudo -n /usr/local/bin/spoon-agent --stdio",restrict %s\n' "$KEY" > "$TMP/authorized_keys"
install -m 600 -o spoon -g spoon "$TMP/authorized_keys" "$HOME_DIR/.ssh/authorized_keys"

echo 'spoon ALL=(root) NOPASSWD: /usr/local/bin/spoon-agent --stdio' > "$TMP/sudoers"
visudo -cqf "$TMP/sudoers"
install -m 440 -o root -g root "$TMP/sudoers" /etc/sudoers.d/spoon-agent

if command -v sshd >/dev/null && sshd -T 2>/dev/null | grep -qi '^allowusers '; then
  if ! sshd -T 2>/dev/null | grep -i '^allowusers ' | grep -qw spoon; then
    echo "Note: sshd's AllowUsers does not include spoon; add it, or Spoon cannot connect." >&2
  fi
fi

echo
if [ -f /etc/ssh/ssh_host_ed25519_key.pub ]; then
  echo "Spoon's companion is set up. In Spoon, press Trust this key only if it shows this fingerprint:"
  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
else
  echo "Spoon's companion is set up, but this machine has no Ed25519 host key, which Spoon needs." >&2
  echo "Make one with: sudo ssh-keygen -A && sudo systemctl reload ssh" >&2
fi
