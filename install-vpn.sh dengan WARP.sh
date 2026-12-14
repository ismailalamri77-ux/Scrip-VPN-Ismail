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
RESPONSE = (
    b"HTTP/1.1 101 Switching Protocols\r\n"
    b"Upgrade: websocket\r\n"
    b"Connection: Upgrade\r\n"
    b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
)

def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

def handle(client):
    try:
        request = b""
        while b"\r\n\r\n" not in request and len(request) < 65536:
            chunk = client.recv(4096)
            if not chunk:
                client.close(); return
            request += chunk
        target = socket.create_connection(TARGET, timeout=10)
        client.sendall(RESPONSE)
        threading.Thread(target=pipe, args=(client, target), daemon=True).start()
        pipe(target, client)
    except OSError:
        try:
            client.close()
        except OSError:
            pass

def main():
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(LISTEN)
    server.listen(200)
    print(f"SSH WebSocket berjalan di {LISTEN[0]}:{LISTEN[1]} -> {TARGET[0]}:{TARGET[1]}", flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=handle, args=(client,), daemon=True).start()

if __name__ == "__main__":
    main()
PYEOF
chmod +x /usr/local/bin/ssh-ws.py

cat > /etc/systemd/system/ssh-ws.service <<'EOF'
[Unit]
Description=SSH WebSocket Proxy
After=network.target dropbear.service

[Service]
ExecStart=/usr/bin/python3 /usr/local/bin/ssh-ws.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable ssh-ws >/dev/null 2>&1 || true
systemctl restart ssh-ws

# ---------- Install Xray (VMess, VLESS, Trojan, Shadowsocks) ----------
info "Memasang Xray-core ..."
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install

mkdir -p /usr/local/etc/xray
cat > /usr/local/etc/xray/config.json <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [
    {
      "tag": "vmess-ws",
      "listen": "127.0.0.1",
      "port": 10001,
      "protocol": "vmess",
      "settings": { "clients": [{ "id": "$UUID", "alterId": 0 }] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vmess" } }
    },
    {
      "tag": "vless-ws",
      "listen": "127.0.0.1",
      "port": 10002,
      "protocol": "vless",
      "settings": { "clients": [{ "id": "$UUID" }], "decryption": "none" },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/vless" } }
    },
    {
      "tag": "trojan-ws",
      "listen": "127.0.0.1",
      "port": 10003,
      "protocol": "trojan",
      "settings": { "clients": [{ "password": "$TROJAN_PASS" }] },
      "streamSettings": { "network": "ws", "wsSettings": { "path": "/trojan" } }
    },
    {
      "tag": "shadowsocks",
      "listen": "0.0.0.0",
      "port": 8388,
      "protocol": "shadowsocks",
      "settings": { "method": "aes-256-gcm", "password": "$SS_PASS", "network": "tcp,udp" }
    }
  ],
  "outbounds": [
    { "tag": "direct", "protocol": "freedom" },
    { "tag": "blocked", "protocol": "blackhole" }
  ]
}
EOF
systemctl enable xray >/dev/null 2>&1 || true
systemctl restart xray

# ---------- Nginx reverse proxy WebSocket ----------
info "Mengatur Nginx untuk $DOMAIN ..."
cat > /etc/nginx/sites-available/vpn <<EOF
server {
    listen 80;
    server_name $DOMAIN;

    location /vmess {
        proxy_pass http://127.0.0.1:10001;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location /vless {
        proxy_pass http://127.0.0.1:10002;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location /trojan {
        proxy_pass http://127.0.0.1:10003;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
    location /ssh-ws {
        proxy_pass http://127.0.0.1:8880;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
    }
    location / {
        return 200 "Server VPN $DOMAIN berjalan.\n";
        add_header Content-Type text/plain;
    }
}
EOF
ln -sf /etc/nginx/sites-available/vpn /etc/nginx/sites-enabled/vpn
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl restart nginx

# ---------- SSL Let's Encrypt ----------
if [ -n "$EMAIL" ]; then
  info "Meminta sertifikat SSL Let's Encrypt untuk $DOMAIN ..."
  if certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "$EMAIL" --redirect; then
    info "SSL berhasil dipasang. VMess/VLESS/Trojan/SSH-WS kini bisa lewat port 443."
  else
    warn "SSL gagal. Pastikan domain $DOMAIN sudah pointing ke $SERVER_IP dan port 80 terbuka, lalu jalankan: certbot --nginx -d $DOMAIN"
  fi
else
  warn "Email kosong, SSL dilewati. Pasang nanti dengan: certbot --nginx -d $DOMAIN"
fi

# ---------- WireGuard ----------
info "Memasang WireGuard di port $WG_PORT ..."
mkdir -p /etc/wireguard
chmod 700 /etc/wireguard
if [ ! -f /etc/wireguard/server_private.key ]; then
  wg genkey | tee /etc/wireguard/server_private.key | wg pubkey > /etc/wireguard/server_public.key
  wg genkey | tee /etc/wireguard/client_private.key | wg pubkey > /etc/wireguard/client_public.key
  chmod 600 /etc/wireguard/*_private.key
fi
SERVER_PRIV="$(cat /etc/wireguard/server_private.key)"
SERVER_PUB="$(cat /etc/wireguard/server_public.key)"
CLIENT_PRIV="$(cat /etc/wireguard/client_private.key)"
CLIENT_PUB="$(cat /etc/wireguard/client_public.key)"
IFACE="$(ip route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}')"

cat > /etc/wireguard/wg0.conf <<EOF
[Interface]
Address = 10.8.0.1/24
ListenPort = $WG_PORT
PrivateKey = $SERVER_PRIV
PostUp = iptables -A FORWARD -i wg0 -j ACCEPT; iptables -t nat -A POSTROUTING -o $IFACE -j MASQUERADE
PostDown = iptables -D FORWARD -i wg0 -j ACCEPT; iptables -t nat -D POSTROUTING -o $IFACE -j MASQUERADE

[Peer]
PublicKey = $CLIENT_PUB
AllowedIPs = 10.8.0.2/32
EOF
chmod 600 /etc/wireguard/wg0.conf

cat > /root/client-wireguard.conf <<EOF
[Interface]
PrivateKey = $CLIENT_PRIV
Address = 10.8.0.2/32
DNS = 1.1.1.1, 8.8.8.8

[Peer]
PublicKey = $SERVER_PUB
Endpoint = $DOMAIN:$WG_PORT
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
chmod 600 /root/client-wireguard.conf

echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-vpn-forward.conf
sysctl -p /etc/sysctl.d/99-vpn-forward.conf >/dev/null
systemctl enable wg-quick@wg0 >/dev/null 2>&1 || true
systemctl restart wg-quick@wg0 || warn "WireGuard gagal start, cek: systemctl status wg-quick@wg0"

# ---------- Cloudflare WARP (wgcf) ----------
WARP_STATUS="Tidak dipasang"
if [ "$INSTALL_WARP" -eq 1 ]; then
  info "Memasang Cloudflare WARP dengan wgcf ..."
  case "$(uname -m)" in
    x86_64|amd64)  WGCF_ARCH="amd64" ;;
    aarch64|arm64) WGCF_ARCH="arm64" ;;
    armv7l)        WGCF_ARCH="armv7" ;;
    *)             WGCF_ARCH="" ;;
  esac
  if [ -z "$WGCF_ARCH" ]; then
    warn "Arsitektur $(uname -m) tidak didukung wgcf, WARP dilewati."
  else
    WGCF_VERSION="2.2.22"
    if curl -fsSL -o /usr/local/bin/wgcf \
      "https://github.com/ViRb3/wgcf/releases/download/v${WGCF_VERSION}/wgcf_${WGCF_VERSION}_linux_${WGCF_ARCH}"; then
      chmod +x /usr/local/bin/wgcf
      mkdir -p /etc/warp
      cd /etc/warp
      if [ ! -f wgcf-account.toml ]; then
        # Mendaftar akun WARP gratis; menyetujui ketentuan Cloudflare
        wgcf register --accept-tos || warn "Pendaftaran WARP gagal, coba lagi nanti: cd /etc/warp && wgcf register --accept-tos"
      fi
      if [ -f wgcf-account.toml ]; then
        wgcf generate || warn "Pembuatan profil WARP gagal, coba lagi: cd /etc/warp && wgcf generate"
      fi
      if [ -f /etc/warp/wgcf-profile.conf ]; then
        # Salin jadi interface WireGuard bernama warp.
        # Table = off supaya rute utama VPS tidak dibajak WARP;
        # aktifkan manual bila memang ingin semua trafik keluar lewat WARP.
        cp /etc/warp/wgcf-profile.conf /etc/wireguard/warp.conf
        sed -i '/^\[Interface\]/a Table = off\nMTU = 1280' /etc/wireguard/warp.conf
        chmod 600 /etc/wireguard/warp.conf /etc/warp/wgcf-account.toml
        cp /etc/wireguard/warp.conf /root/client-warp.conf
        chmod 600 /root/client-warp.conf
        WARP_STATUS="Terpasang, profil di /root/client-warp.conf dan /etc/wireguard/warp.conf"
        info "WARP terpasang. Profil WireGuard WARP: /root/client-warp.conf"
        info "Nyalakan interface WARP di VPS:  wg-quick up warp"
        info "Matikan lagi:                     wg-quick down warp"
        info "Cek IP setelah WARP aktif:        curl https://www.cloudflare.com/cdn-cgi/trace"
        warn "WARP tidak otomatis dinyalakan agar koneksi SSH dan VPN kamu tidak terputus."
      else
        warn "Profil WARP belum terbentuk. Ulangi manual: cd /etc/warp && wgcf register --accept-tos && wgcf generate"
      fi
      cd /root
    else
      warn "Unduh wgcf gagal, WARP dilewati. Cek koneksi VPS lalu ulangi script ini."
    fi
  fi
fi

# ---------- Firewall ----------
info "Membuka port firewall ..."
ufw allow 22/tcp    >/dev/null 2>&1 || true
ufw allow 80/tcp    >/dev/null 2>&1 || true
ufw allow 443/tcp   >/dev/null 2>&1 || true
ufw allow 109/tcp   >/dev/null 2>&1 || true
ufw allow 8880/tcp  >/dev/null 2>&1 || true
ufw allow 8388/tcp  >/dev/null 2>&1 || true
ufw allow 8388/udp  >/dev/null 2>&1 || true
ufw allow $WG_PORT/udp >/dev/null 2>&1 || true
ufw --force enable  >/dev/null 2>&1 || true

# ---------- Ringkasan akun & link ----------
VMESS_JSON="{\"v\":\"2\",\"ps\":\"VMess-$DOMAIN\",\"add\":\"$DOMAIN\",\"port\":\"443\",\"id\":\"$UUID\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"$DOMAIN\",\"path\":\"/vmess\",\"tls\":\"tls\",\"sni\":\"$DOMAIN\"}"
VMESS_LINK="vmess://$(echo -n "$VMESS_JSON" | base64 -w 0)"
VLESS_LINK="vless://$UUID@$DOMAIN:443?encryption=none&security=tls&type=ws&host=$DOMAIN&path=%2Fvless&sni=$DOMAIN#VLESS-$DOMAIN"
TROJAN_LINK="trojan://$TROJAN_PASS@$DOMAIN:443?security=tls&type=ws&host=$DOMAIN&path=%2Ftrojan&sni=$DOMAIN#Trojan-$DOMAIN"
SS_LINK="ss://$(echo -n "aes-256-gcm:$SS_PASS" | base64 -w 0)@$DOMAIN:8388#SS-$DOMAIN"

cat > /root/akun-vpn.txt <<EOF
============================================================
 AKUN VPN $DOMAIN
============================================================
IP Server        : $SERVER_IP
Domain           : $DOMAIN

SSH / Dropbear
  Host           : $DOMAIN
  Port SSH       : 22
  Port Dropbear  : 109
  Port SSH-WS    : 8880 (path /ssh-ws lewat 443 bila SSL aktif)
  Username       : $VPN_USER
  Password       : $VPN_PASS
  Payload WS     : GET /ssh-ws HTTP/1.1[crlf]Host: $DOMAIN[crlf]Upgrade: websocket[crlf][crlf]

VMess WebSocket TLS
  Port 443, Path /vmess, UUID $UUID
  $VMESS_LINK

VLESS WebSocket TLS
  Port 443, Path /vless, UUID $UUID
  $VLESS_LINK

Trojan WebSocket TLS
  Port 443, Path /trojan, Password $TROJAN_PASS
  $TROJAN_LINK

Shadowsocks
  Port 8388, Method aes-256-gcm, Password $SS_PASS
  $SS_LINK

WireGuard
  Port $WG_PORT/udp
  File client    : /root/client-wireguard.conf
  QR code        : qrencode -t ansiutf8 < /root/client-wireguard.conf

Cloudflare WARP
  Status         : $WARP_STATUS
  Nyalakan       : wg-quick up warp
  Matikan        : wg-quick down warp
  Cek status     : wg show warp
  Cek IP keluar  : curl https://www.cloudflare.com/cdn-cgi/trace

Perintah cek layanan:
  systemctl status xray nginx ssh-ws wg-quick@wg0 dropbear
============================================================
EOF
chmod 600 /root/akun-vpn.txt

echo
info "============================================================"
info " INSTALL SELESAI"
info "============================================================"
cat /root/akun-vpn.txt
echo
warn "Simpan ringkasan akun di /root/akun-vpn.txt dan jangan bagikan password, UUID, serta kunci WireGuard ke publik."
info "QR WireGuard untuk aplikasi di HP:"
qrencode -t ansiutf8 < /root/client-wireguard.conf || true
