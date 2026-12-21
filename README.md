# vpn-server
Source code to set up and configure your own VPN server.

Four ways to run it. Pick one.

| Folder | What it is | Use when |
|---|---|---|
| [tailscale/](tailscale/) | **Raspberry Pi at home in Brazil as a Tailscale exit node** | **Main setup.** Abroad, you appear on your Brazilian home IP (banks, gov.br, streaming). Works behind CGNAT, no port forwarding. |
| [wg-easy/](wg-easy/) | WireGuard + web admin page (Docker) | A cloud server, adding devices from a browser. |
| [script/](script/) | Plain WireGuard, one bash script + `wg-client` helper | A cloud server, no Docker, command line only. |
| [ansible/](ansible/) | Same as `script/`, but declarative and repeatable | Several servers, or the start of a VPN service for clients. |

---

## 1. Tailscale exit node on a Raspberry Pi at home (recommended)

**You need:** a Raspberry Pi 4 or 5 (or any small Linux PC), a microSD card or SSD, and an
**Ethernet cable** to your router. Wi-Fi works but is slower and less reliable.

1. **Flash the OS.** Use Raspberry Pi Imager → *Raspberry Pi OS Lite (64-bit)*. In the gear menu,
   set a hostname, your user, **enable SSH with your public key** (`cat ~/.ssh/id_ed25519.pub`),
   and the time zone `America/Sao_Paulo`.
2. **Boot and find it.** Plug it into the router, then `ssh youruser@casa-br.local` (or look up its IP in the router admin page).
   In the router, give it a **fixed IP (DHCP reservation)**.
3. **Copy the script and run it:**
   ```bash
   scp tailscale/setup-pi.sh youruser@casa-br.local:
   ssh youruser@casa-br.local 'sudo ./setup-pi.sh'
   ```
   Open the login link it prints and sign in. Create a Tailscale account if you don't have one; the free plan is enough.
4. **Approve it** in https://login.tailscale.com/admin/machines:
   - `casa-br` → *Edit route settings* → tick **Use as exit node**
   - `casa-br` → **Disable key expiry** (otherwise it logs out after 180 days and you're locked out while abroad)
5. **On each device** (iPhone, Android, Mac, Windows), install Tailscale, log in with the same account,
   then go to **Exit node → casa-br**. On phones, also turn on *VPN On Demand* (iPhone) or *Always-on VPN* (Android).
6. **Test from outside your home** (phone on 4G, Wi-Fi off): https://ipleak.net should show your
   home ISP in Brazil (Vivo, Claro, …), with no DNS leaks.

**Before you travel:**
- [ ] Test it from mobile data, not your home Wi-Fi.
- [ ] A Pi boots by itself when power returns, but the main way this fails is a power or ISP outage at home.
      Consider a small **UPS (nobreak)** for the Pi and the router.
- [ ] Ask someone at home to be able to power-cycle the Pi and router.
- [ ] Note: your speed abroad is limited by your home **upload** speed.
- [ ] Some countries block Tailscale and WireGuard (China, Russia, Iran…). There you need an obfuscated protocol
      such as AmneziaWG or Xray (VLESS + Reality), set up before you leave.
- [ ] Remote admin from anywhere: `ssh youruser@casa-br` over Tailscale (Tailscale SSH is enabled).

> Tailscale is for **you and your family**. It is not suitable for selling VPN access:
> clients would join your private network, and its terms don't cover reselling.
> For clients, use the `ansible/` setup on cloud servers, after the legal checks.

---

## 2. wg-easy (cloud server with Docker)

```bash
# on a fresh Ubuntu server
curl -fsSL https://get.docker.com | sh
ufw allow OpenSSH && ufw allow 51820/udp && ufw enable
scp -r wg-easy root@SERVER_IP:/opt/      # from your Mac
cd /opt/wg-easy && cp .env.example .env && nano .env   # set INIT_PASSWORD and INIT_HOST
docker compose up -d
```
Open the admin page through an SSH tunnel: `ssh -L 51821:127.0.0.1:51821 root@SERVER_IP` → http://localhost:51821.
With a domain: point it at the server, set `DOMAIN=` and `INSECURE=false`, `ufw allow 80,443/tcp`,
then run `docker compose --profile https up -d`.

> Docker bypasses ufw for published ports. That's why the admin page is bound to `127.0.0.1`.

## 3. Plain WireGuard script (cloud server, no Docker)

```bash
scp -r script root@SERVER_IP:
ssh root@SERVER_IP 'cd script && ./setup-wireguard.sh'
# then on the server:
wg-client add phone      # prints a QR code; scan it in the WireGuard app
wg-client list
wg-client remove phone
```

## 4. Ansible (one or many servers)

```bash
pip install ansible
cd ansible
ansible-galaxy collection install -r requirements.yml
cp inventory.ini.example inventory.ini      # put your server IP(s)
nano group_vars/all.yml                     # list your devices
ansible-playbook playbook.yml
```
Client configs are downloaded to `ansible/clients/<server>/<device>.conf`. Import them in the WireGuard app,
or show a QR code with `brew install qrencode && qrencode -t ansiutf8 < ansible/clients/vpn1/phone.conf`.
To revoke a device, delete it from `wg_clients` and run the playbook again.

---

**Never commit or share** `.env`, `inventory.ini`, or any `.conf` file. They contain private keys and passwords
(`.gitignore` already excludes them).
