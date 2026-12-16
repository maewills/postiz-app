# Run your own Postiz for free

Postiz is open source (AGPL-3.0). When you host it yourself and leave the
Stripe keys empty, there is **no paywall**: you get the top plan, unlimited
channels, unlimited posts and every feature.

The recommended setup is a **free Oracle Cloud server** that runs 24/7, with
**free HTTPS** and **no domain to buy**. One command installs everything.

> **Why not Vercel?** Vercel runs websites and short functions. Postiz also
> needs a database, Redis and a scheduler (Temporal) that run all the time to
> publish posts on schedule, and Vercel can't host those. A small always-on
> server can, and Oracle gives you one for free.

## What it costs

| Piece | Cost |
| --- | --- |
| Postiz software | Free |
| Oracle Cloud Always Free server (2 CPU / 12 GB RAM ARM, 24/7) | Free (card needed to verify, not charged) |
| HTTPS address `https://postiz.<your-ip>.sslip.io` | Free |
| Your own domain (optional) | About $10/yr |
| Bluesky, Mastodon, Nostr, Lemmy, Telegram, Discord, Dev.to, Medium, WordPress… | Free |
| LinkedIn, Facebook, Instagram, Threads, YouTube, TikTok, Pinterest, Reddit | Free developer apps (some need app review) |
| X (Twitter) | **Paid API**: about $0.015 per post, $0.20 with a link |

## 1. Create the free server (15 minutes, one time)

1. Sign up at **https://cloud.oracle.com/free**. Pick a home region close to
   you. You can't change it later.
2. Go to **Compute → Instances → Create instance**:
   - **Image:** Canonical Ubuntu 24.04
   - **Shape:** Change shape → Ampere → **VM.Standard.A1.Flex**, **2 OCPU**, **12 GB**
   - **Networking:** keep the defaults (new VCN, public subnet, public IPv4)
   - **SSH keys:** "Generate a key pair for me" → **download the private key**
     (or paste your own public key)
   - Click **Create**.
   > "Out of host capacity"? Try another availability domain, or try again
   > later. Upgrading to Pay As You Go also fixes it and Always Free stays free.
3. **Open the web ports.** On the instance page click the **subnet** → **Default
   Security List** → **Add Ingress Rules**:
   - Source CIDR `0.0.0.0/0`, IP protocol **TCP**, destination port range `80,443`
   - Save. (Port 22 for SSH is already open.)
4. Copy the instance's **Public IP address**.
   *Optional:* in **Networking → IP management → Reserved public IPs**, reserve
   it so it never changes.

## 2. Install Postiz (one command, about 5 minutes)

From your computer's terminal (Mac: Terminal app):

```bash
chmod 600 ~/Downloads/ssh-key-*.key
ssh -i ~/Downloads/ssh-key-*.key ubuntu@YOUR_PUBLIC_IP
```

Then on the server:

```bash
curl -fsSL https://raw.githubusercontent.com/maewills/postiz-app/main/selfhost/install.sh \
  | sudo bash -s -- --email you@example.com
```

When it finishes it prints your address, email and a generated password:

```
✅ Postiz is live:  https://postiz.203-0-113-7.sslip.io
   Email:    you@example.com
   Password: ••••••••••••••••••••
```

Log in, change the password under **Settings**, then delete the copy the
installer saved: `sudo rm /root/postiz-first-login.txt`.

**Already have a domain?** Add an `A` record `postiz.yourdomain.com → YOUR_PUBLIC_IP`,
then add `--domain postiz.yourdomain.com` to the install command.

**Prefer not to open ports?** Use a Cloudflare Tunnel instead: create one in
Cloudflare Zero Trust → Networks → Tunnels, set its public hostname to
`http://postiz:5000`, and install with
`--tunnel-token <token> --domain postiz.yourdomain.com`. You can skip step 1.3.

## 3. Connect social accounts

In Postiz click **Add channel**. Start with **Bluesky** or **Mastodon**, which
need no developer keys.

For the others, create a developer app on that platform. Register this
**redirect / callback URL** in the app:

```
https://YOUR-POSTIZ-ADDRESS/integrations/social/<platform>
```

e.g. `…/integrations/social/linkedin`. Then add the keys to the server:

```bash
sudo nano /opt/postiz/selfhost/.env       # paste e.g. LINKEDIN_CLIENT_ID=...
cd /opt/postiz/selfhost && sudo docker compose up -d
```

Platform-by-platform guides: https://docs.postiz.com/providers

## Security: what the installer does for you

| Risk | Protection |
| --- | --- |
| A stranger signs up first | Your account is created **before** Postiz goes public. Then sign-up is closed (`DISABLE_REGISTRATION=true`). The installer refuses to go public while sign-up is still open |
| Exposed databases | Postgres, Redis, Temporal and the app's own port only listen inside the server. Only 80/443 (HTTPS) are public. `check.sh` confirms this |
| Traffic snooping | HTTPS on by default with auto-renewing certificates, plus security headers (HSTS, nosniff…). Secure cookies are on |
| Weak secrets | JWT and database passwords are random per server, stored in `.env` (mode 600, root-only, never committed: it's gitignored and kept out of Docker images) |
| SSH password guessing | Password login turned off (only when a key is already set up, so you can't get locked out). fail2ban bans brute-force IPs |
| Unpatched server | Automatic security updates (`unattended-upgrades`) |
| Paywall reappearing | Stripe keys stay empty |

This repository is public and safe to stay public: it contains no secrets.
Your secrets live only in `/opt/postiz/selfhost/.env` on your server.

Run the health and security check any time:

```bash
cd /opt/postiz/selfhost && sudo ./check.sh
```

## Everyday commands (on the server)

```bash
cd /opt/postiz/selfhost
sudo docker compose ps                    # what's running
sudo docker compose logs -f postiz        # live logs
sudo bash install.sh                      # update Postiz + this kit, keeps data
sudo docker exec postiz-postgres pg_dump -U postiz postiz > ~/postiz-backup.sql   # backup
```

Postiz's backend can occasionally hang while starting
(upstream issue gitroomhq/postiz-app#2026). The container's health check
notices this and restarts the backend automatically within about 3 minutes.

## Run your fork's own code (optional)

By default you run the official Postiz image. To run the code in **your fork**:

1. GitHub → **Actions → Build my Postiz image → Run workflow** (also runs on
   every push to `main`; about 20 minutes; free for public repos).
2. Your profile → **Packages → postiz-app → Package settings → Change
   visibility → Public**. The image has no secrets in it.
3. On the server: `sudo bash /opt/postiz/selfhost/install.sh --image ghcr.io/maewills/postiz-app:latest`

## Oracle keeps it free: good to know

- Oracle may reclaim an Always Free VM that is **idle** for 7 days (CPU, network
  *and* memory all under 20%). Postiz keeps about 3 GB of 12 GB in use (27%),
  so it doesn't count as idle. Upgrading to Pay As You Go removes the rule
  entirely and Always Free resources stay free.
- Keep the downloaded SSH key safe. It's the only way into the server.

## Run it on your own computer instead

Needs Docker Desktop. Posts only go out while the computer is on, and most
social logins need the https setup above.

```bash
git clone https://github.com/maewills/postiz-app.git
cd postiz-app/selfhost
./setup.sh && docker compose up -d && ./check.sh
```

Open http://localhost:4007 and sign up. Your first account is allowed; after
that sign-up is closed.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| Installer: "not reachable from the internet" | Step 1.3 (Security List ports 80,443), then run the installer again |
| Social login says "redirect URI mismatch" | The developer app's callback must be `<your address>/integrations/social/<platform>` |
| Login loops | The address in `.env` must match the browser bar exactly: `sudo ./setup.sh --set-url https://…` |
| Posts stay "scheduled" | `sudo ./check.sh`; the background worker line must pass; then `docker compose logs postiz` |
| Need to let someone else sign up | Set `DISABLE_REGISTRATION=false` in `.env`, `docker compose up -d`, let them register, set it back to `true` |
| Start over (deletes **all** data) | `sudo docker compose down -v && sudo ./setup.sh --force && sudo bash install.sh` |

| File | What it does |
| --- | --- |
| `install.sh` | One-command secure cloud install / update |
| `setup.sh` | Creates `.env` with random secrets; `--set-url` changes the address |
| `docker-compose.yml` | Postiz, Postgres, Redis, Temporal, Caddy (HTTPS), optional tunnel |
| `check.sh` | Health and security check |
| `healthcheck.sh` | Auto-restarts the backend if it hangs |
| `Caddyfile` | HTTPS and security headers |
