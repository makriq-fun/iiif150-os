#!/usr/bin/env bash
# Idempotent NetworkManager + IPv4 NAT setup for a Linux host PC attached to IIIF150 R2022 via USB RNDIS.
# For NixOS hosts, prefer importing `nixosModules.host-usb-network` declaratively instead.
set -euo pipefail

CON_NAME="${CON_NAME:-iiif150-usb}"
HOST_IP="${HOST_IP:-10.150.0.1/24}"
SUBNET="${SUBNET:-10.150.0.0/24}"
USB_IF="${1:-}"
EXT_IF="${2:-$(ip route show default | awk '/default/ {print $5; exit}')}"

if [ -z "$USB_IF" ]; then
  for d in /sys/class/net/*; do
    if [ -r "$d/device/uevent" ] && grep -q 'rndis_host' "$d/device/uevent" 2>/dev/null; then
      USB_IF="$(basename "$d")"
      break
    fi
  done
fi

if [ -z "$USB_IF" ]; then
  echo "ERROR: Could not auto-detect USB RNDIS interface. Pass it explicitly: $0 <usb-if> [ext-if]"
  exit 1
fi

echo "Configuring NetworkManager profile '$CON_NAME' on $USB_IF ($HOST_IP)..."
if nmcli con show "$CON_NAME" >/dev/null 2>&1; then
  nmcli con modify "$CON_NAME" \
    connection.interface-name "$USB_IF" \
    connection.autoconnect yes \
    ipv4.method manual \
    ipv4.addresses "$HOST_IP" \
    ipv4.never-default yes \
    ipv6.method ignore
else
  nmcli con add type ethernet con-name "$CON_NAME" ifname "$USB_IF" \
    autoconnect yes \
    ipv4.method manual \
    ipv4.addresses "$HOST_IP" \
    ipv4.never-default yes \
    ipv6.method ignore
fi
nmcli con up "$CON_NAME"

if [ -n "$EXT_IF" ]; then
  echo "Enabling IPv4 forwarding and NAT masquerading ($SUBNET -> $EXT_IF)..."
  sudo sysctl -w net.ipv4.ip_forward=1 >/dev/null
  if command -v nft >/dev/null 2>&1; then
    sudo nft -f - <<EOF
table ip iiif150_nat {
  chain postrouting {
    type nat hook postrouting priority srcnat; policy accept;
    ip saddr $SUBNET oifname "$EXT_IF" masquerade
  }
}
EOF
  elif command -v iptables >/dev/null 2>&1; then
    sudo iptables -t nat -C POSTROUTING -s "$SUBNET" -o "$EXT_IF" -j MASQUERADE 2>/dev/null || \
      sudo iptables -t nat -A POSTROUTING -s "$SUBNET" -o "$EXT_IF" -j MASQUERADE
  fi
fi

echo "Done. Test connectivity with: ping -c 2 10.150.0.2"
