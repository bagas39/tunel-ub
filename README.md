# WebSocket Reverse Relay

A lightweight WebSocket reverse relay built with GOST v3 (`gogost/gost`) and Caddy. It lets a remote client reach services inside a NATed private network through an Ubuntu host, using a public HTTPS/WSS endpoint as the rendezvous bridge.

## Architecture

```text
+-----------------------+       HTTPS/WSS (443)       +-----------------------------------+
| Client (Desktop/App)  | --------------------------> | Public Relay Container (Render)   |
| Split: [target-domain]|    CLIENT_USER + /ws        | Caddy (:$PORT -> /health,/sync,/ws)|
+-----------------------+                             | GOST (relay + socks5 over ws)     |
                                                      +-----------------+-----------------+
                                                                        ^
                                                                        | WSS Reverse Link
                                                                        | RELAY_USER + /sync (30-60m reset)
                                                                        | + HTTP Heartbeat (/health 5-10m)
                                                      +-----------------+-----------------+
                                                      | Ubuntu VM (Private Network)       |
                                                      | GOST Agent -> DoH + Local Subnet  |
                                                      +-----------------+-----------------+
                                                                        |
                                                                        v
                                                              Private Services
```

- Credentials live only in Render environment variables and gitignored local files (`vm-linux/.env`, `client/client-local.json`).
- A randomized `systemd` timer (`relay-heartbeat.timer`, 5 to 10 minutes) keeps free-tier containers awake, while `relay-reconnect.timer` (30 to 60 minutes) recycles the WSS session periodically.
- The VM agent uses DNS-over-HTTPS (`1.1.1.1` and `8.8.8.8`, `prefer: ipv4`), and the client template routes only `[target-domain]` through the relay while sending all other traffic direct.

## Repository Layout

- `Dockerfile`, `entrypoint.sh`, `render.yaml`: Multi-stage container combining `gogost/gost` and `caddy:2-alpine` for Render.
- `vm-linux/.env.example`, `vm-linux/setup.sh`, `vm-linux/uninstall.sh`: Installer and `systemd` unit setup for the Ubuntu host inside the private network.
- `client/client-config.json`: Client split-routing JSON template with `fakedns` and DoH.
- `client/generate-configs.ps1`: PowerShell helper that generates random credentials, `vm-linux/.env`, and `client/client-local.json`.

## Setup

### 1. Generate local credentials

Run from the repository root on Windows (replace the placeholders with your Render hostname and target domain):

```powershell
.\client\generate-configs.ps1 -RenderDomain "[your-domain]" -TargetDomain "[target-domain]"
```

This creates `vm-linux/.env` and `client/client-local.json` (both ignored by `.gitignore`) and prints `RELAY_USER`, `RELAY_PASS`, `CLIENT_USER`, and `CLIENT_PASS`.

### 2. Deploy on Render

1. Push the repository to a private GitHub repository. Make sure `vm-linux/.env` and `client/client-local.json` are not staged in `git status`.
2. In the Render dashboard, create a new Blueprint (or Docker Web Service) pointing to your repository. `render.yaml` sets `region: singapore`, `plan: free`, `healthCheckPath: /health`, `RELAY_PATH: /sync`, and `WS_PATH: /ws`.
3. Set `RELAY_USER`, `RELAY_PASS`, `CLIENT_USER`, and `CLIENT_PASS` from step 1 in the Render environment settings.
4. Once live, verify the health endpoint:
   ```powershell
   curl https://[your-domain]/health
   ```

### 3. Install the agent on the Ubuntu VM

Copy `vm-linux/.env` into `vm-linux/` on the Ubuntu host inside your private network (or copy `vm-linux/.env.example` to `vm-linux/.env` and fill in `RENDER_DOMAIN`, `RELAY_USER`, and `RELAY_PASS`), then run:

```bash
sudo bash vm-linux/setup.sh
```

To remove the systemd units and configuration later:

```bash
sudo bash vm-linux/uninstall.sh
# Add --purge-gost to also remove /usr/local/bin/gost
```

### 4. Configure the client

Import `client/client-local.json` as a custom configuration in your client application (`v2rayN` on Windows or `v2rayNG` on Android).

To route an additional private subnet through the relay, pass `-TargetCidr "[your-subnet-cidr]"` when running `generate-configs.ps1`, or append the CIDR to the `ip` rule in `client/client-local.json`.

## Verification

Check agent status and randomized timers on the Ubuntu VM:

```bash
sudo systemctl status relay-agent.service
sudo systemctl list-timers 'relay-*'
sudo journalctl -u relay-agent -n 30 --no-pager
```

Test connectivity from Windows while the client is active:

```powershell
curl.exe --proxy socks5h://127.0.0.1:10808 -I https://[target-domain]
```
