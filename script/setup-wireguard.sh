#!/usr/bin/env bash
# Sets up a WireGuard VPN server on a fresh Ubuntu 22.04/24.04 (or Debian 12) machine.
#
# Usage (as root on the server):
#   ./setup-wireguard.sh                 # interactive defaults
#   WG_PORT=51820 WG_DNS=1.1.1.1 ./setup-wireguard.sh
#
# Optional environment variables:
#   WG_PORT       UDP port to listen on           (default 51820)
#   WG_SUBNET     first three octets of VPN /24   (default 10.8.0)
#   WG_DNS        DNS servers pushed to clients   (default 1.1.1.1, 1.0.0.1)
#   WG_ENDPOINT   public IP or hostname clients connect to (default: auto-detected)
#   HARDEN_SSH    "yes" to disable SSH password + root login (default yes; skipped if no SSH key found)
#   FIRST_CLIENT  name of a client to create right away (default "laptop"; "" to skip)
set -euo pipefail

WG_PORT="${WG_PORT:-51820}"
WG_SUBNET="${WG_SUBNET:-10.8.0}"
WG_DNS="${WG_DNS:-1.1.1.1, 1.0.0.1}"
HARDEN_SSH="${HARDEN_SSH:-yes}"
FIRST_CLIENT="${FIRST_CLIENT-laptop}"
WG_DIR=/etc/wireguard
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root (sudo $0)."
[[ -f "$SCRIPT_DIR/wg-client.sh" ]] || die "wg-client.sh must be next to this script."
command -v apt-get >/dev/null || die "This script supports Debian/Ubuntu only."

# ---------------------------------------------------------------- packages
log "Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get upgrade -y -qq
apt-get install -y -qq wireguard wireguard-tools qrencode ufw unattended-upgrades iptables curl
dpkg-reconfigure -f noninteractive unattended-upgrades

# ---------------------------------------------------------------- network facts
WAN_IF="$(ip -4 route show default | awk '{print $5; exit}')"
[[ -n "$WAN_IF" ]] || die "Could not detect the default network interface."
if [[ -z "${WG_ENDPOINT:-}" ]]; then
  WG_ENDPOINT="$(curl -4 -fsS --max-time 10 https://api.ipify.org || true)"
  [[ -n "$WG_ENDPOINT" ]] || die "Could not detect public IP; set WG_ENDPOINT."
fi
log "Interface: $WAN_IF   Endpoint: $WG_ENDPOINT:$WG_PORT"

# ---------------------------------------------------------------- kernel forwarding
log "Enabling IP forwarding"
cat >/etc/sysctl.d/99-wireguard.conf <<EOF
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
EOF
sysctl --system >/dev/null

# ---------------------------------------------------------------- server keys + config
umask 077
mkdir -p "$WG_DIR/clients"
if [[ ! -f "$WG_DIR/server.key" ]]; then
  log "Generating server keys"
  wg genkey | tee "$WG_DIR/server.key" | wg pubkey >"$WG_DIR/server.pub"
fi

if [[ ! -f "$WG_DIR/wg0.conf" ]]; then
  log "Writing $WG_DIR/wg0.conf"
  cat >"$WG_DIR/wg0.conf" <<EOF
[Interface]
Address = ${WG_SUBNET}.1/24
ListenPort = ${WG_PORT}
PrivateKey = $(cat "$WG_DIR/server.key")
PostUp   = iptables -t nat -A POSTROUTING -s ${WG_SUBNET}.0/24 -o ${WAN_IF} -j MASQUERADE; iptables -I FORWARD -i wg0 -j ACCEPT; iptables -I FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
PostDown = iptables -t nat -D POSTROUTING -s ${WG_SUBNET}.0/24 -o ${WAN_IF} -j MASQUERADE; iptables -D FORWARD -i wg0 -j ACCEPT; iptables -D FORWARD -o wg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
EOF
else
  warn "$WG_DIR/wg0.conf already exists - leaving it untouched."
fi

# Settings the client helper reads
cat >"$WG_DIR/server.env" <<EOF
WG_ENDPOINT="${WG_ENDPOINT}"
WG_PORT="${WG_PORT}"
WG_SUBNET="${WG_SUBNET}"
WG_DNS="${WG_DNS}"
EOF

install -m 0755 "$SCRIPT_DIR/wg-client.sh" /usr/local/sbin/wg-client

# ---------------------------------------------------------------- firewall
log "Configuring firewall (ufw)"
ufw --force default deny incoming
ufw --force default allow outgoing
ufw allow OpenSSH
ufw allow "${WG_PORT}/udp"
ufw route allow in on wg0 out on "$WAN_IF"
ufw --force enable

# ---------------------------------------------------------------- start
log "Starting WireGuard"
systemctl enable --now wg-quick@wg0
systemctl restart wg-quick@wg0

# ---------------------------------------------------------------- ssh hardening
if [[ "$HARDEN_SSH" == "yes" ]]; then
  if compgen -G "/root/.ssh/authorized_keys" >/dev/null || compgen -G "/home/*/.ssh/authorized_keys" >/dev/null; then
    log "Hardening SSH (key-only login)"
    cat >/etc/ssh/sshd_config.d/99-hardening.conf <<EOF
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
    systemctl reload ssh 2>/dev/null || systemctl reload sshd
  else
    warn "No SSH authorized_keys found - NOT disabling password login (you would be locked out)."
  fi
fi

# ---------------------------------------------------------------- first client
if [[ -n "$FIRST_CLIENT" ]]; then
  /usr/local/sbin/wg-client add "$FIRST_CLIENT" || true
fi

log "Done."
cat <<EOF
Manage devices with:
  wg-client add <name>       create a device + show QR code
  wg-client qr <name>        show QR code again
  wg-client remove <name>    revoke a device
  wg-client list             list devices
  wg show                    live connection status

Client configs live in $WG_DIR/clients/. Copy one to your laptop with:
  scp root@${WG_ENDPOINT}:$WG_DIR/clients/<name>.conf .
EOF
