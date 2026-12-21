#!/usr/bin/env bash
# Turns a Raspberry Pi (Raspberry Pi OS Bookworm 64-bit, or any Debian/Ubuntu box) at home
# into a Tailscale exit node, so your phone/laptop abroad browse the internet from your home IP.
#
# Works behind CGNAT (common on Brazilian ISPs): no port forwarding, no public IP needed.
#
# Usage on the Pi:
#   sudo ./setup-pi.sh                       # prints a login link to open in your browser
#   sudo TS_AUTHKEY=tskey-auth-... ./setup-pi.sh   # unattended, using an auth key
#
# Optional environment variables:
#   TS_HOSTNAME   name shown in Tailscale (default: casa-br)
#   TS_AUTHKEY    auth key from https://login.tailscale.com/admin/settings/keys
#   TS_SSH        "yes" to enable Tailscale SSH into the Pi from your devices (default yes)
set -euo pipefail

TS_HOSTNAME="${TS_HOSTNAME:-casa-br}"
TS_SSH="${TS_SSH:-yes}"

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "Run as root (sudo $0)."

# ---------------------------------------------------------------- base system
log "Updating system and enabling automatic security updates"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get upgrade -y -qq
apt-get install -y -qq curl unattended-upgrades ethtool
dpkg-reconfigure -f noninteractive unattended-upgrades

# ---------------------------------------------------------------- tailscale
if ! command -v tailscale >/dev/null; then
  log "Installing Tailscale"
  curl -fsSL https://tailscale.com/install.sh | sh
fi
systemctl enable --now tailscaled

# ---------------------------------------------------------------- forwarding
log "Enabling IP forwarding"
cat >/etc/sysctl.d/99-tailscale.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
EOF
sysctl -p /etc/sysctl.d/99-tailscale.conf >/dev/null

# Throughput tweak Tailscale recommends for exit nodes on Linux (kernel 6.2+).
WAN_IF="$(ip -4 route show default | awk '{print $5; exit}')"
if [[ -n "$WAN_IF" ]]; then
  log "Enabling UDP GRO forwarding on $WAN_IF (persistent)"
  cat >/etc/systemd/system/tailscale-gro.service <<EOF
[Unit]
Description=UDP GRO forwarding for Tailscale exit node
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=-/usr/sbin/ethtool -K $WAN_IF rx-udp-gro-forwarding on rx-gro-list off

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now tailscale-gro.service
fi

# ---------------------------------------------------------------- join tailnet
log "Bringing Tailscale up as an exit node"
args=(--advertise-exit-node --hostname="$TS_HOSTNAME" --accept-dns=false)
[[ "$TS_SSH" == "yes" ]] && args+=(--ssh)
[[ -n "${TS_AUTHKEY:-}" ]] && args+=(--auth-key="$TS_AUTHKEY")
tailscale up "${args[@]}"
tailscale set --auto-update=true || true

log "Done. Tailscale IP: $(tailscale ip -4 2>/dev/null || echo '?')"
cat <<EOF

Finish in the admin console (https://login.tailscale.com/admin/machines):
  1. Machine "$TS_HOSTNAME" -> "..." -> Edit route settings -> tick "Use as exit node".
  2. Machine "$TS_HOSTNAME" -> "..." -> Disable key expiry   (so it never logs itself out).

Then on your phone/laptop: install Tailscale, log in with the same account,
choose Exit node -> $TS_HOSTNAME. Check https://ipleak.net shows your Brazilian home IP.
EOF
