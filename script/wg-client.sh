#!/usr/bin/env bash
# Manage WireGuard client devices. Installed by setup-wireguard.sh as /usr/local/sbin/wg-client.
#   wg-client add <name>     create keys, add peer, print QR code
#   wg-client qr <name>      print QR code for an existing client
#   wg-client remove <name>  revoke a client
#   wg-client list           list clients and their VPN IPs
set -euo pipefail

WG_DIR=/etc/wireguard
CONF="$WG_DIR/wg0.conf"
CLIENTS="$WG_DIR/clients"

die() { echo "error: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run as root"
[[ -f "$WG_DIR/server.env" ]] || die "$WG_DIR/server.env missing - run setup-wireguard.sh first"
# shellcheck source=/dev/null
source "$WG_DIR/server.env"

apply() { wg syncconf wg0 <(wg-quick strip wg0); }

valid_name() { [[ "$1" =~ ^[A-Za-z0-9_-]{1,32}$ ]] || die "name must be 1-32 chars: letters, digits, - or _"; }

next_ip() {
  local used n
  used="$(grep -oE "AllowedIPs *= *${WG_SUBNET//./\\.}\.[0-9]+" "$CONF" | grep -oE '[0-9]+$' || true)"
  for n in $(seq 2 254); do
    grep -qx "$n" <<<"$used" || { echo "${WG_SUBNET}.$n"; return; }
  done
  die "subnet full"
}

cmd_add() {
  local name="$1"; valid_name "$name"
  grep -q "^### client: $name\$" "$CONF" && die "client '$name' already exists"
  umask 077
  local priv pub psk ip
  priv="$(wg genkey)"; pub="$(wg pubkey <<<"$priv")"; psk="$(wg genpsk)"; ip="$(next_ip)"

  cat >>"$CONF" <<EOF

### client: $name
[Peer]
PublicKey = $pub
PresharedKey = $psk
AllowedIPs = $ip/32
### end: $name
EOF

  cat >"$CLIENTS/$name.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = $ip/32
DNS = $WG_DNS

[Peer]
PublicKey = $(cat "$WG_DIR/server.pub")
PresharedKey = $psk
Endpoint = $WG_ENDPOINT:$WG_PORT
# Route ALL traffic (IPv4 + IPv6) through the VPN; IPv6 is included to prevent leaks.
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF

  apply
  echo "Added '$name' with VPN IP $ip. Config: $CLIENTS/$name.conf"
  cmd_qr "$name"
}

cmd_qr() {
  local name="$1"; valid_name "$name"
  [[ -f "$CLIENTS/$name.conf" ]] || die "no client '$name'"
  qrencode -t ansiutf8 <"$CLIENTS/$name.conf"
}

cmd_remove() {
  local name="$1"; valid_name "$name"
  grep -q "^### client: $name\$" "$CONF" || die "no client '$name'"
  local tmp; tmp="$(mktemp)"
  awk -v n="$name" '
    $0 == "### client: " n {skip=1; next}
    $0 == "### end: " n    {skip=0; next}
    !skip' "$CONF" | cat -s >"$tmp"
  install -m 600 "$tmp" "$CONF"; rm -f "$tmp"
  rm -f "$CLIENTS/$name.conf"
  apply
  echo "Removed '$name'."
}

cmd_list() {
  awk '/^### client: /{n=$3} /^AllowedIPs/ && n {print n "\t" $3; n=""}' "$CONF" | column -t
}

case "${1:-}" in
  add)    [[ $# -eq 2 ]] || die "usage: wg-client add <name>";    cmd_add "$2" ;;
  qr)     [[ $# -eq 2 ]] || die "usage: wg-client qr <name>";     cmd_qr "$2" ;;
  remove) [[ $# -eq 2 ]] || die "usage: wg-client remove <name>"; cmd_remove "$2" ;;
  list)   cmd_list ;;
  *) sed -n '2,6p' "$0"; exit 1 ;;
esac
