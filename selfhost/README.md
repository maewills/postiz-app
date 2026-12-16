# Run your own Postiz for free

Postiz is open source (AGPL-3.0). When you host it yourself and leave the
Stripe keys empty, there is **no paywall**: every account gets the top plan,
unlimited channels, unlimited posts, and all features. This folder has
everything you need.

| File | What it does |
| --- | --- |
| `setup.sh` | Creates `.env` with random passwords and your URL |
| `docker-compose.yml` | Postiz + Postgres + Redis + Temporal (the scheduler) |
| `.env.example` | Every setting, explained. `setup.sh` copies it to `.env` |
| `check.sh` | Health check: proves the app, API and scheduler all work |
| `../.github/workflows/build-my-image.yml` | Builds **your fork's code** into your own image |

## What it costs

| Piece | Cost |
| --- | --- |
| Postiz software | Free |
| Running it on your Mac/PC | Free (posts only go out while it's on) |
| Running it 24/7 on Oracle Cloud Always Free (2 CPU / 12 GB ARM) | Free |
| Public `https://` address via Cloudflare Tunnel | Free (you need a domain, about $10/yr) |
| Bluesky, Mastodon, Nostr, Lemmy, Telegram, Discord, Dev.to, Medium, WordPress… | Free |
| LinkedIn, Facebook, Instagram, Threads, YouTube, TikTok, Pinterest, Reddit | Free developer apps (some need app review) |
| X (Twitter) | **Paid API**: about $0.015 per post, $0.20 if it has a link (X pay-per-use pricing) |

Requirements: Docker Desktop (Mac/Windows) or Docker Engine (Linux), and about
4 GB of free RAM and 10 GB of disk.

## 1. Start it on your computer (10 minutes)

```bash
git clone https://github.com/maewills/postiz-app.git
cd postiz-app/selfhost
./setup.sh
docker compose up -d
./check.sh              # waits until everything is up, about 2 minutes
```

Open **http://localhost:4007**, click *Sign up*, and create your account.
Then lock the door so nobody else can register:

```bash
sed -i.bak 's/^DISABLE_REGISTRATION=.*/DISABLE_REGISTRATION=true/' .env
docker compose up -d
```

Add **Bluesky** or **Mastodon** first: they need no developer keys, so you can
schedule a real post within minutes.

## 2. Give it a public https address (needed for most social logins)

LinkedIn, Meta, TikTok, YouTube and X only send you back to an `https://`
address. Cloudflare Tunnel gives you one for free, with no router changes:

1. Create a free Cloudflare account and add your domain (or buy one there).
2. Go to **Zero Trust → Networks → Tunnels → Create a tunnel → Cloudflared**.
   Copy the token it shows.
3. In the tunnel's **Public Hostname** tab add `postiz.yourdomain.com` →
   service `http://postiz:5000`.
4. Re-run setup with the new address, paste the token, and start the tunnel:

```bash
docker compose down              # keeps your data
./setup.sh --force https://postiz.yourdomain.com
# edit .env: CLOUDFLARE_TUNNEL_TOKEN=<token>
docker compose --profile tunnel up -d
```

> `--force` makes new database passwords. On a stack that already has data,
> edit the three URL lines in `.env` by hand instead and delete the
> `NOT_SECURED=true` line.

## 3. Connect social accounts

Inside Postiz click **Add channel**. Platforms that need developer keys show
what is missing. For each one, create a developer app, paste the keys into
`.env`, and run `docker compose up -d`.

The **redirect / callback URL** to register in every developer app is:

```
https://postiz.yourdomain.com/integrations/social/<platform>
```

for example `…/integrations/social/linkedin`, `…/integrations/social/youtube`.
Platform-by-platform guides: https://docs.postiz.com/providers

## 4. Keep it running 24/7 for free (optional)

Your computer must be on for scheduled posts to go out. To avoid that, use an
**Oracle Cloud Always Free** ARM VM (2 OCPU, 12 GB RAM, permanently free):

1. Sign up at https://cloud.oracle.com/free and create an *Ampere A1* VM with
   Ubuntu, 2 OCPU / 12 GB.
2. SSH in and install Docker: `curl -fsSL https://get.docker.com | sh`
3. Follow steps 1 and 2 above on the VM. With Cloudflare Tunnel you don't need
   to open any firewall ports.

## 5. Run your own fork's code instead of the official build

The default `.env` uses the official image (`ghcr.io/gitroomhq/postiz-app`).
To run the code in **your fork** (with your own changes):

1. On GitHub open **Actions → Build my Postiz image → Run workflow**. It also
   runs on every push to `main`. It takes about 20 minutes and is free for
   public repos.
2. Open **your profile → Packages → postiz-app → Package settings** and set
   visibility to **Public** (or run `docker login ghcr.io` on your server).
3. In `.env` set `POSTIZ_IMAGE=ghcr.io/maewills/postiz-app:latest`, then:

```bash
docker compose pull && docker compose up -d
```

## Everyday commands

```bash
docker compose ps                 # what's running
docker compose logs -f postiz     # live logs
docker compose pull && docker compose up -d   # update to newest version
docker compose down               # stop (data kept)
docker compose --profile debug up -d temporal-ui   # job dashboard on :8080
```

Back up your data:

```bash
docker exec postiz-postgres pg_dump -U postiz postiz > postiz-backup.sql
```

## Troubleshooting

| Problem | Fix |
| --- | --- |
| Login page loops or "unauthorized" | `FRONTEND_URL` must match the browser address exactly. On `http://` keep `NOT_SECURED=true` |
| Social login says "redirect URI mismatch" | The callback URL in the developer app must be `<FRONTEND_URL>/integrations/social/<platform>` |
| Posts stay "scheduled" | `./check.sh` — the background worker line must pass; then `docker compose logs postiz` |
| Images missing in posts | Platforms fetch media from your public URL; use the Cloudflare Tunnel setup |
| Want to reset everything | `docker compose down -v` deletes **all** data, then `./setup.sh --force` |

If you ever add `STRIPE_*` keys, billing switches on and the free-plan limits
apply. Leave them empty.
