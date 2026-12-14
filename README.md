# Script Install VPN All-in-One

Script install VPN untuk VPS milik sendiri, dalam Bahasa Indonesia.
Satu file `install-vpn.sh` memasang SSH WebSocket, VMess, VLESS, Trojan,
Shadowsocks, WireGuard, dan Cloudflare WARP, lengkap dengan Nginx dan
SSL Let's Encrypt otomatis.

Blog: https://devxyz123.blogspot.com/

## Protokol yang dipasang

| Protokol | Port / Path | Keterangan |
|---|---|---|
| SSH | 22 | OpenSSH bawaan VPS |
| Dropbear | 109 | SSH alternatif |
| SSH WebSocket | 8880, path `/ssh-ws` | Lewat Nginx port 443 bila SSL aktif |
| VMess WebSocket TLS | 443, path `/vmess` | Xray-core |
| VLESS WebSocket TLS | 443, path `/vless` | Xray-core |
| Trojan WebSocket TLS | 443, path `/trojan` | Xray-core |
| Shadowsocks | 8388 TCP/UDP | Method `aes-256-gcm` |
| WireGuard | 51820/udp | File client dan QR code untuk HP |
| Cloudflare WARP | WireGuard `warp` | Profil WARP lewat wgcf, dinyalakan manual |

## Syarat

- VPS Debian 11/12 atau Ubuntu 20.04/22.04/24.04
- Akses root lewat SSH
- Domain yang sudah pointing ke IP VPS, contoh `vpn.domainkamu.com`
- Port 80 dan 443 bebas, untuk SSL Let's Encrypt dan WebSocket TLS
- Port 22, 109, 8880, 8388, dan 51820/udp boleh dibuka di firewall VPS

## Cara pasang dari GitHub

```bash
wget -O install-vpn.sh https://raw.githubusercontent.com/ismailalamri77-ux/Script-Install-VPN/main/install-vpn.sh
chmod +x install-vpn.sh
./install-vpn.sh
```

Script akan bertanya:

1. Domain VPS yang sudah pointing ke IP VPS ini
2. Email untuk SSL Let's Encrypt
3. Username akun VPN/SSH
4. Password akun VPN/SSH, kosongkan untuk dibuat otomatis
5. Pasang Cloudflare WARP juga atau tidak

## Cara pasang tanpa ditanya

```bash
DOMAIN=vpn.domainkamu.com \
EMAIL=kamu@email.com \
VPN_USER=pengguna \
VPN_PASS=passwordkamu \
INSTALL_WARP=1 \
bash install-vpn.sh
```

Ganti `vpn.domainkamu.com`, email, username, dan password dengan data kamu
sendiri. `INSTALL_WARP=1` memasang WARP, `INSTALL_WARP=0` melewatinya.

## Hasil install

Ringkasan akun disimpan di VPS pada file:

```text
/root/akun-vpn.txt
/root/client-wireguard.conf
/root/client-warp.conf
```

Isi ringkasannya:

- Host, port, username, dan password SSH / Dropbear / SSH WebSocket
- Payload SSH WebSocket siap salin
- Link `vmess://`, `vless://`, `trojan://`, dan `ss://` siap impor ke
  aplikasi seperti v2rayNG, NekoBox, atau Streisand
- File client WireGuard dan QR code untuk aplikasi WireGuard di HP
- Status dan perintah Cloudflare WARP

## Perintah sehari-hari

```bash
# Cek layanan
systemctl status xray nginx ssh-ws wg-quick@wg0 dropbear

# Restart layanan
systemctl restart xray nginx ssh-ws dropbear

# Lihat ringkasan akun
cat /root/akun-vpn.txt

# QR WireGuard untuk HP
qrencode -t ansiutf8 < /root/client-wireguard.conf

# Cloudflare WARP: nyalakan, cek, matikan
wg-quick up warp
wg show warp
curl https://www.cloudflare.com/cdn-cgi/trace
wg-quick down warp
