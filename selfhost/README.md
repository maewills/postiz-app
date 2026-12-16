# Run your own Postiz for free

Postiz is open source (AGPL-3.0). When you host it yourself and leave the
Stripe keys empty, there is **no paywall**: you get the top plan, unlimited
channels, unlimited posts and every feature.

The recommended setup is a **free Oracle Cloud server** that runs 24/7, with
**free HTTPS** on a **domain you own**. One command installs everything, and
it backs itself up every night.

> **Why not Vercel?** Vercel runs websites and short functions. Postiz also
> needs a database, Redis and a scheduler (Temporal) that run all the time to
> publish posts on schedule, and Vercel can't host those. A small always-on
> server can, and Oracle gives you one for free.

## What it costs

| Piece | Cost |
| --- | --- |
| Postiz software | Free |
| Oracle Cloud Always Free server (2 CPU / 12 GB RAM ARM, 24/7) | Free (card needed to verify, not charged) |
| HTTPS certificate | Free |
| A domain you own, e.g. `postiz.yourdomain.com` | Free if you already have a domain, otherwise about $10/yr |
| Bluesky, Mastodon, Nostr, Lemmy, Telegram, Discord, Dev.to, Medium, WordPress… | Free |
| LinkedIn, Facebook, Instagram, Threads, YouTube, TikTok, Pinterest, Reddit | Free developer apps (some need app review) |
| X (Twitter) | **Paid API**: about $0.015 per post, $0.20 with a link |

## 1. Create the free server (15 minutes, one time)

1. Sign up at **https://cloud.oracle.com/free**. Pick a home region close to
   you. You can't change it later.
2. Go to **Compute → Instances → Create instance**:
   - **Image:** Canonical Ubuntu 24.04
   - **Shape:** Change shape → Ampere → **VM.Standard.A1.Flex**, **2 OCPU**, **12 GB**
     (the whole Always Free allowance since June 2026)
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
5. **Point a name at the server.** Where your domain's DNS is managed, add:

   | Type | Name | Value |
   | --- | --- | --- |
   | `A` | `postiz` | YOUR_PUBLIC_IP |

   That makes `postiz.yourdomain.com`. On Cloudflare, set the record to
   **DNS only** (grey cloud).

> **Why must it be your own domain?** Postiz keeps you logged in with a cookie
> for the whole parent domain (`postiz.yourdomain.com` → `.yourdomain.com`).
> On free shared addresses that goes wrong in one of two ways: on `sslip.io` /
> `nip.io` your login cookie is sent to every other site on that service, and
> on `duckdns.org`-style hosts browsers reject the cookie so you can never log
> in. The installer refuses both.

## 2. Install Postiz (one command, about 5 minutes)

From your computer's terminal (Mac: Terminal app):

```bash
chmod 600 ~/Downloads/ssh-key-*.key
ssh -i ~/Downloads/ssh-key-*.key ubuntu@YOUR_PUBLIC_IP
```

Then on the server:

```bash
curl -fsSL https://raw.githubusercontent.com/maewills/postiz-app/main/selfhost/install.sh \
  | sudo bash -s -- --domain postiz.yourdomain.com --email you@example.com
```

It checks that the domain points at this server before it changes anything.

When it finishes it prints your address, email and a generated password:

```
✅ Postiz is live:  https://postiz.yourdomain.com
   Email:    you@example.com
   Password: ••••••••••••••••••••
```

Log in, change the password under **Settings**, then delete the copy the
installer saved: `sudo rm /root/postiz-first-login.txt`.

**Prefer not to open ports?** Use a Cloudflare Tunnel instead: create one in
Cloudflare Zero Trust → Networks → Tunnels, set its public hostname to
`http://postiz:5000`, and install with
`--tunnel-token <token> --domain postiz.yourdomain.com`. You can skip steps
1.3 and 1.5 (the tunnel makes the DNS record for you).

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

## 4. Connect Postiz to Claude (optional)

Your Postiz has its own MCP server, so Claude can list your channels and
schedule posts for you. Use **your** address, not `mcp.postiz.com` (that one
is Postiz's hosted cloud).

**With a sign-in (recommended).** In Claude: **Settings → Connectors → Add
custom connector**, and enter:

```
https://YOUR-POSTIZ-ADDRESS/mcp-oauth-dynamic
```

Claude opens your Postiz, you log in and click **Approve**. No key is stored
in the connector. (Needs the Caddy setup from this kit; with a Cloudflare
Tunnel use the key method below.)

**With an API key.** In Postiz open **Settings → Agents / Dev** and copy the
MCP URL. It looks like `https://YOUR-POSTIZ-ADDRESS/api/mcp/<your key>`. Add
that as the custom connector URL instead. The key is part of the address, so
treat the whole URL like a password.

## Security: what the installer does for you

| Risk | Protection |
| --- | --- |
| A stranger signs up first | Your account is created **before** Postiz goes public. Then sign-up is closed (`DISABLE_REGISTRATION=true`). The installer refuses to go public while sign-up is still open |
| Exposed databases | Postgres, Redis, Temporal and the app's own port only listen inside the server. Only 80/443 (HTTPS) are public. `check.sh` confirms this |
| Traffic snooping | HTTPS on by default with auto-renewing certificates, plus security headers (HSTS, nosniff…). Secure cookies are on |
| Weak secrets | JWT and database passwords are random per server, stored in `.env` (mode 600, root-only, never committed: it's gitignored and kept out of Docker images) |
| Stolen login cookie | Only a domain you own is accepted; shared addresses that expose or break the login cookie are refused |
| Losing everything | Nightly backup of the database, media and settings, plus one before every update. See [Backups](#backups) |
| A bad update | The Postiz version is pinned to a fixed release instead of following `latest`, and every update is backed up first |
| SSH password guessing | Password login turned off (only when a key is already set up, so you can't get locked out) |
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
sudo bash install.sh                      # update this kit + Postiz (backs up first)
sudo ./backup.sh                          # back up right now
sudo ./backup.sh list                     # see your backups
```

**Updating Postiz itself.** The version is pinned in `docker-compose.yml`
(`ghcr.io/gitroomhq/postiz-app:vX.Y.Z`). To move to a newer release, change
that version in your repo on GitHub, then run `sudo bash install.sh` on the
server. It takes a backup first, so a bad release can be undone.

## Backups

Every night at 03:17 the server saves one file to `/var/backups/postiz`
holding the database, your uploaded media and `.env`. Fourteen days are kept.
The file contains your secrets, so it is readable by root only.

**Restore** (replaces all current data, asks you to confirm):

```bash
cd /opt/postiz/selfhost
sudo ./backup.sh list
sudo ./backup.sh restore /var/backups/postiz/postiz-20270101-031700.tar.gz
```

**Copy backups off the server (recommended).** A backup that lives only on
the server is lost with the server. Any [rclone](https://rclone.org) storage
works. With a free Cloudflare R2 bucket (10 GB free): create a bucket named
`postiz-backups` and an R2 API token with *Object Read & Write*, then:

```bash
sudo apt-get install -y rclone
sudo rclone config create r2 s3 provider=Cloudflare \
  access_key_id=YOUR_KEY secret_access_key=YOUR_SECRET \
  endpoint=https://YOUR_ACCOUNT_ID.r2.cloudflarestorage.com
echo 'BACKUP_REMOTE=r2:postiz-backups' | sudo tee -a /opt/postiz/selfhost/.env
sudo /opt/postiz/selfhost/backup.sh       # test it now
```

`sudo ./check.sh` tells you whether a recent backup exists and whether it is
being copied off the server.

**Move to a new server:** install there with the same `--domain` (after
pointing the DNS record at the new IP), copy a backup file over, and run
`sudo ./backup.sh restore <file>`. Restore also brings back the secret that
your connected channels are encrypted with, so they keep working. Your social
app keys are in the `env` file inside the backup (`tar -xzOf <file> env`);
copy the ones you use into the new `.env`.

Postiz's backend can occasionally hang while starting
(upstream issue gitroomhq/postiz-app#2026). The container's health check
notices this and restarts the backend automatically within about 3 minutes.

## Run your fork's own code (optional)

By default you run the official Postiz image. To run the code in **your fork**:

1. GitHub → **Actions → Build my Postiz image → Run workflow** (about 20
   minutes; free for public repos). Run it again whenever you change the code.
2. Your profile → **Packages → postiz-app → Package settings → Change
   visibility → Public**. The image has no secrets in it.
3. On the server: `sudo bash /opt/postiz/selfhost/install.sh --image ghcr.io/maewills/postiz-app:latest`

## Oracle keeps it free: good to know

- Oracle may reclaim an Always Free VM that is **idle** for 7 days (CPU, network
  *and* memory all under 20%). Postiz's memory use normally keeps it above
  that line; `sudo ./check.sh` shows the current figure and warns if it is
  under 20%. Upgrading the account to Pay As You Go is widely
  reported to end idle reclaiming while Always Free resources stay free,
  though Oracle's documentation does not promise it.
- Free servers can still disappear. That is what the off-server backup is for.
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
| Installer: "points to …, not this server" | Step 1.5: add or fix the DNS `A` record, wait a minute, run the installer again |
| Installer: "not reachable from the internet" | Step 1.3 (Security List ports 80,443), then run the installer again |
| Installer: "edited by hand" | Settings belong in `.env`. Undo edits to kit files with `sudo git -C /opt/postiz checkout -- .` |
| Social login says "redirect URI mismatch" | The developer app's callback must be `<your address>/integrations/social/<platform>` |
| Login loops | The address in `.env` must match the browser bar exactly: `sudo ./setup.sh --set-url https://…` |
| Posts stay "scheduled" | `sudo ./check.sh`; the background worker line must pass; then `docker compose logs postiz` |
| Need to let someone else sign up | Set `DISABLE_REGISTRATION=false` in `.env`, `docker compose up -d`, let them register, set it back to `true` |
| Start over (deletes **all** data) | `sudo docker compose down -v && sudo ./setup.sh --force && sudo bash install.sh` |

| File | What it does |
| --- | --- |
| `install.sh` | One-command secure cloud install / update (`--help` lists options) |
| `setup.sh` | Creates `.env` with random secrets; `--set-url` changes the address |
| `docker-compose.yml` | Postiz, Postgres, Redis, Temporal, Caddy (HTTPS), optional tunnel |
| `backup.sh` | Nightly backup, `restore`, `list` |
| `check.sh` | Health, security and backup check |
| `tests/run.sh` | Automated tests for this kit (`sudo bash selfhost/tests/run.sh`) |
| `healthcheck.sh` | Auto-restarts the backend if it hangs |
| `Caddyfile` | HTTPS, security headers, MCP sign-in routes |
