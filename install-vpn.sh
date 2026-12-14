#!/usr/bin/env bash
# ============================================================
#  Script Install VPN All-in-One
#  SSH WebSocket | VMess | VLESS | Trojan | Shadowsocks
#  WireGuard | Cloudflare WARP | Nginx | SSL Let's Encrypt
#  Untuk VPS Debian 11/12 dan Ubuntu 20.04/22.04/24.04
#  Jalankan sebagai root di VPS milik sendiri.
# ============================================================
set -e

# ---------- Warna ----------
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[PERINGATAN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# ---------- Cek root & OS ----------
[ "$(id -u)" -eq 0 ] || error "Jalankan script ini sebagai root: sudo bash install-vpn.sh"
. /etc/os-release
case "$ID" in
  debian|ubuntu) info "Sistem terdeteksi: $PRETTY_NAME" ;;
  *) error "Script ini hanya untuk Debian / Ubuntu. Sistem kamu: $PRETTY_NAME" ;;
esac

# ---------- Input ----------
# Bisa diisi lewat environment, contoh:
# DOMAIN=vpn.domainkamu.com EMAIL=kamu@email.com VPN_USER=pengguna VPN_PASS=rahasia bash install-vpn.sh
DOMAIN="${DOMAIN:-}"
EMAIL="${EMAIL:-}"
VPN_USER="${VPN_USER:-}"
VPN_PASS="${VPN_PASS:-}"
INSTALL_WARP="${INSTALL_WARP:-}"

if [ -z "$DOMAIN" ]; then
  read -rp "Domain VPS (sudah pointing ke IP VPS ini, contoh vpn.domainkamu.com): " DOMAIN
fi
[ -n "$DOMAIN" ] || error "Domain wajib diisi dan harus sudah pointing ke IP VPS ini."
if [ -z "$EMAIL" ]; then
  read -rp "Email untuk SSL Let's Encrypt: " EMAIL
fi
if [ -z "$VPN_USER" ]; then
  read -rp "Username akun VPN/SSH [vpnuser]: " VPN_USER
  VPN_USER="${VPN_USER:-vpnuser}"
fi
if [ -z "$VPN_PASS" ]; then
  read -rsp "Password akun VPN/SSH (kosongkan untuk dibuat otomatis): " VPN_PASS
  echo
  VPN_PASS="${VPN_PASS:-$(openssl rand -base64 12 | tr -dc 'A-Za-z0-9' | head -c 14)}"
fi
if [ -z "$INSTALL_WARP" ]; then
  read -rp "Pasang Cloudflare WARP juga? [Y/n]: " INSTALL_WARP
  INSTALL_WARP="${INSTALL_WARP:-y}"
fi
case "$INSTALL_WARP" in
  y|Y|yes|YES|ya|YA) INSTALL_WARP=1 ;;
  *) INSTALL_WARP=0 ;;
esac

UUID="$(cat /proc/sys/kernel/random/uuid)"
SS_PASS="$(openssl rand -base64 16 | tr -dc 'A-Za-z0-9' | head -c 20)"
TROJAN_PASS="$VPN_PASS"
WG_PORT=51820
SERVER_IP="$(curl -s4 ifconfig.me || hostname -I | awk '{print $1}')"

info "Domain      : $DOMAIN"
info "IP Server   : $SERVER_IP"
info "Username    : $VPN_USER"
info "UUID Xray   : $UUID"
echo

# ---------- Install paket dasar ----------
info "Memperbarui paket dan memasang kebutuhan dasar..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y curl wget nginx certbot python3-certbot-nginx \
  wireguard qrencode uuid-runtime jq openssl ufw iptables \
  dropbear python3

# ---------- Akun SSH ----------
info "Membuat akun SSH $VPN_USER ..."
if ! id "$VPN_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/false "$VPN_USER"
fi
echo "$VPN_USER:$VPN_PASS" | chpasswd

# Dropbear di port 109 (SSH alternatif)
sed -i 's/^NO_START=.*/NO_START=0/' /etc/default/dropbear 2>/dev/null || true
sed -i 's/^DROPBEAR_PORT=.*/DROPBEAR_PORT=109/' /etc/default/dropbear 2>/dev/null || true
systemctl enable dropbear >/dev/null 2>&1 || true
systemctl restart dropbear || true

# ---------- SSH WebSocket (port 8880 -> Dropbear 109) ----------
info "Memasang SSH WebSocket di port 8880 ..."
cat > /usr/local/bin/ssh-ws.py <<'PYEOF'
#!/usr/bin/env python3
"""Proxy WebSocket sederhana: menerima HTTP Upgrade lalu meneruskan ke SSH/Dropbear."""
import socket, threading, sys

LISTEN = ("0.0.0.0", 8880)
TARGET = ("127.0.0.1", 109)
