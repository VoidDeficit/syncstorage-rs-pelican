# Firefox Sync on Pelican Panel

This repository is a copy of Mozilla's [`syncstorage-rs`](https://github.com/mozilla-services/syncstorage-rs)
plus a Pelican Panel image and egg. One Pelican server runs the Sync storage
service, the Tokenserver and a local PostgreSQL database. No external database
is required.

The egg is here:

```
pelican/egg-syncstorage-rs.json
```

The image is built from `pelican/Dockerfile` and published as:

```
ghcr.io/voiddeficit/syncstorage-rs-pelican:latest
```

---

## What you get

```
Firefox  ──(1) Mozilla account login──▶  accounts.firefox.com
   │
   ├──(2) token request + FxA token──▶  your server  /1.0/sync/1.5
   │                                      (Tokenserver)
   │
   └──(3) encrypted bookmarks, tabs, ──▶  your server  /1.5/<uid>/...
           history, passwords...           (Syncstorage + PostgreSQL)
```

- **Syncstorage** stores the encrypted Sync records.
- **Tokenserver** verifies the Firefox Account login and tells Firefox which
  storage node to use. In this egg the only node is your own server.
- **Firefox Accounts (FxA)** is the login service. By default this egg uses
  Mozilla's hosted accounts, exactly like Mozilla's own Docker instructions.
  Your Sync data still lives only on your Pelican server. To remove Mozilla
  from the login path too, deploy the separate
  [`fxa-pelican`](https://github.com/VoidDeficit/fxa-pelican) egg; see
  [Self-hosted Firefox Accounts](#self-hosted-firefox-accounts-fxa).
- The database is PostgreSQL 17, bundled in the image and initialised in the
  server folder on first start.

The server stores encrypted blobs. Mozilla authenticates you but cannot read
your bookmarks, passwords, history or tabs.

---

## Quick start on Pelican

### 1. Import the egg

In the Pelican admin area:

1. Open **Eggs**.
2. Click **Import**.
3. Choose **URL** and paste:

   ```
   https://raw.githubusercontent.com/VoidDeficit/syncstorage-rs-pelican/main/pelican/egg-syncstorage-rs.json
   ```

   Or download the file and import it from disk.

### 2. Create the server

Create a server with the **Firefox Sync (syncstorage-rs)** egg.

Recommended minimum:

| Setting | Value |
|---|---|
| RAM | 1 GB |
| Disk | 2 GB |
| CPU | 100–200% |
| Allocation | any TCP port, for example `8000` |

The image is about 1.4 GB and PostgreSQL data grows with the amount of synced
content.

Set the egg variable **Public URL** before the first start:

```
https://sync.example.com
```

No trailing slash. This must be the exact origin Firefox will use. The value is
limited to 64 characters because the Tokenserver stores it in a
`VARCHAR(64)` column. The Tokenserver writes it into its `nodes` table on first
start; changing it later does not move existing users automatically (see
[Changing the public URL](#changing-the-public-url)).

Leave **External PostgreSQL URL** empty unless you intentionally want to use a
separate database.

### 3. Start the server

The first start does the following automatically:

1. Generates the master secret and metrics secret in
   `/home/container/.sync_secrets`.
2. Initialises PostgreSQL in `/home/container/postgres`.
3. Creates the `syncserver` database.
4. Runs the Syncstorage and Tokenserver migrations.
5. Starts Syncserver on the Pelican allocation port.

The console should end with lines like:

```
[syncstorage-pelican] Listening on 0.0.0.0:8000
...
INFO Server running on http://0.0.0.0:8000 (postgres)
```

A healthy server answers:

```bash
curl -fsS https://sync.example.com/__heartbeat__
```

```json
{"status":"Ok","version":"0.25.2","quota":{"enabled":false,"size":2097152000},"database":"Ok"}
```

The Tokenserver endpoint without a Firefox Account token returns `401
Unauthorized`. That is normal:

```bash
curl -i https://sync.example.com/1.0/sync/1.5
```

### 4. Put TLS in front of the allocation

Firefox will not use a plain HTTP Sync server for a real deployment. The egg
does not terminate TLS itself; use a reverse proxy in front of the Pelican
allocation.

**Caddy** on the Pelican node:

```caddyfile
sync.example.com {
    encode zstd gzip
    reverse_proxy 127.0.0.1:8000
}
```

Replace `8000` with the allocation port. If Caddy runs in a container rather
than on the host, point it at the node IP and port instead of `127.0.0.1`.

**Nginx**:

```nginx
server {
    listen 443 ssl http2;
    server_name sync.example.com;

    ssl_certificate     /etc/letsencrypt/live/sync.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/sync.example.com/privkey.pem;

    client_max_body_size 10m;

    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Sync uses ordinary HTTPS requests, not WebSockets. A normal reverse proxy is
enough. Do not rewrite the paths: Firefox calls `/1.0/sync/1.5` and
`/1.5/<uid>/...` directly.

---

## Configure Firefox on your own computer

You need a Mozilla account. An existing Firefox Account works; you do not need
to create a special account for this server.

> **Important:** Set the token server preference **before** signing in to Sync.
> If Firefox is already signed in and syncing to Mozilla, disconnect Sync first,
> set the preference, restart Firefox, and sign in again.

### Desktop Firefox

1. Open `about:config` and accept the warning.
2. Search for `identity.sync.tokenserver.uri`.
3. Set it to:

   ```
   https://sync.example.com/1.0/sync/1.5
   ```

4. If you were already signed in to Sync, open `about:preferences#sync`,
   click **Disconnect**, then restart Firefox completely.
5. Open `about:preferences#sync` and click **Sign in**.
6. Sign in with your Mozilla account and enable the data types you want to
   sync.

Firefox reads `identity.sync.tokenserver.uri` at startup. If it was already
running when you changed the preference, restart it.

### Verify that Firefox is using your server

- Open `about:sync-log`.
- Look for a successful request to `/1.0/sync/1.5` and then requests to
  `/1.5/<number>/info/collections`.
- The Pelican console should show matching requests.
- In `about:config`, `services.sync.lastSync` should update after a sync.

If `about:sync-log` still shows requests to `sync.services.mozilla.com`, the
preference was not applied before sign-in. Disconnect Sync, set the preference
again, restart Firefox and sign in again.

### Firefox for Android

1. Open **Settings → About Firefox**.
2. Tap the Firefox logo about seven times to enable the debug menu.
3. Go back to **Settings → Sync Debug**.
4. Tap **Custom sync server** and enter:

   ```
   https://sync.example.com/1.0/sync/1.5
   ```

5. Tap **Stop Firefox** in the same menu, then reopen Firefox.
6. Sign in with your Mozilla account.

Android builds differ; if the debug menu is missing, sign in on desktop first
and verify the server there.

### Moving from Mozilla Sync

Switching the token server does not copy data that exists only on Mozilla's
servers. Firefox uploads the data that is present in the local profile when it
syncs to the new server.

Before switching, let the device finish a normal sync to Mozilla so the local
profile is complete. Then disconnect Sync, set the token server preference,
restart Firefox and sign in again. If you want to keep the old setup intact,
use a separate Firefox profile for testing.

### Other devices

Set the same token server URL on every device **before** signing in. A device
that is already syncing to Mozilla keeps its old token until you disconnect and
reconnect it.

---

## Self-hosted Firefox Accounts (FxA)

This is optional. If you are fine with Mozilla authenticating the login, keep
the defaults and skip this section. Your encrypted Sync data is already stored
only on your Pelican server.

To remove Mozilla from the login path as well, deploy the separate
[`fxa-pelican`](https://github.com/VoidDeficit/fxa-pelican) egg. It runs the
Mozilla Accounts pages, API/OAuth, profile server, MySQL 8.4, Redis and nginx
in one Pelican server:

```
https://github.com/VoidDeficit/fxa-pelican
```

### What you need

- Four host names with HTTPS:
  - `accounts.<domain>` — accounts pages
  - `api.accounts.<domain>` — API and OAuth
  - `profile.accounts.<domain>` — profile and avatars
  - `sync.<domain>` — this Sync server
- An SMTP server. FxA sends sign-up and sign-in codes by email.
- About 4 GB RAM and 10 GB disk for the FxA server. The image is about 5.7 GB.
- `linux/amd64`.

### Setup

1. Import the FxA egg in Pelican:
   ```
   https://raw.githubusercontent.com/VoidDeficit/fxa-pelican/main/egg-fxa.json
   ```
2. Create an FxA server with it. Set:
   - **Base domain**: `example.com`
   - **Sync server URL**: `https://sync.example.com`
   - SMTP host, port, user, password and sender.
3. In this Sync server's egg, set:
   - **FxA email domain**: `api.accounts.example.com`
   - **FxA OAuth server URL**: `https://api.accounts.example.com/v1`
4. Reverse-proxy the three accounts hosts to the FxA allocation and `sync` to
   this server. Keep the original `Host` header.
5. In Firefox desktop, set:
   ```
   identity.fxaccounts.autoconfig.uri = https://accounts.example.com
   ```
   Restart Firefox, then sign in. The sign-in page must be on
   `accounts.example.com`. Android uses **Settings → Sync Debug → Custom
   Mozilla account server** with the same URL; leave the custom Sync server
   empty.

See the [`fxa-pelican` README](https://github.com/VoidDeficit/fxa-pelican) for
the detailed SMTP, reverse-proxy, backup and troubleshooting guide.

### Notes

- A Sync server with self-hosted FxA only accepts accounts from that FxA.
  Mozilla accounts no longer work with it.
- FxA stores password hashes, account identifiers and wrapped Sync keys. Back
  up `/home/container/mysql` and `/home/container/fxa-keys` together; losing
  the keys invalidates sessions.
- Sign-ups are open by default. Put the accounts pages behind an access proxy
  or a network allowlist if you do not want strangers creating accounts.
- Firefox's **Send Tab** uses Mozilla's client push service. QR phone pairing
  is not bundled; normal sign-in on the phone works.

---

## Operations

### Logs

- Pelican console: Syncserver, PostgreSQL startup and migration output. The egg
  enables human-readable logs.
- `about:sync-log` in Firefox: client-side requests and errors.
- PostgreSQL log: `/home/container/postgres.log`.

### Backups

Use the Pelican backup feature, which includes the whole server volume
(`/home/container`). The important paths are:

```
/home/container/postgres/       PostgreSQL data
/home/container/.sync_secrets   master and metrics secrets
/home/container/.pgpass_sync    local database password
```

Keep the secrets with the database. Restoring the database without
`.sync_secrets` changes the Hawk signing secret, so existing Sync tokens become
invalid; clients can normally re-authenticate, but keeping the file avoids the
churn.

For a logical dump from inside the container:

```bash
docker exec -u 999:987 <container> bash -lc \
  'PGPASSWORD=$(cat /home/container/.pgpass_sync) \
   pg_dump -h 127.0.0.1 -U sync syncserver' > syncserver.sql
```

### Updating

The image pins the upstream Syncserver version (`0.25.2`) and is rebuilt
weekly for Debian and base-image security updates. The GitHub Actions workflow
also publishes a `syncserver-0.25.2` tag and a commit tag.

To update to a newer upstream release:

1. Change the `BASE_IMAGE` tag in `pelican/Dockerfile`.
2. Update the version tag in `.github/workflows/pelican-image.yml`.
3. Push to `main`; the workflow builds and publishes the image.
4. Back up the Pelican server.
5. Reinstall/recreate the server so Wings pulls the new image.

Database migrations run automatically at startup. Do not skip the backup: a
new upstream release can change the schema.

### Changing the public URL

`SYNC_PUBLIC_URL` is written into the `nodes` table the first time the server
starts. If you change the domain later, update the database too:

```sql
UPDATE nodes SET node = 'https://new.example.com';
```

Then update the egg variable and restart. To run the SQL inside the container:

```bash
docker exec -it -u 999:987 <container> bash
cd /home/container
PGPASSWORD=$(cat .pgpass_sync) psql -h 127.0.0.1 -U sync -d syncserver

UPDATE nodes SET node = 'https://new.example.com';
\q
exit
```

If you only change the egg variable and not the table, new users get the new
URL but existing users keep the old one until they are re-assigned.

### Restricting sign-ups

After you have signed in your own devices, set **Allow new users** to `false`.
The Tokenserver will then only issue tokens to users that already exist in its
database. This is not a security boundary against someone who already has a
valid Mozilla account and was previously registered; it only prevents new
records.

---

## Security notes

- Always use HTTPS. Firefox will reject or warn about a plain HTTP token
  server for non-localhost use.
- The bundled PostgreSQL listens on `127.0.0.1` inside the container only. It
  is not exposed as a Pelican allocation.
- The server stores encrypted Sync records. A database leak does not directly
  reveal bookmarks or passwords, but it does reveal account identifiers and
  metadata.
- Keep `.sync_secrets` and `.pgpass_sync` private. The egg adds them to the
  file denylist so they do not appear in the Pelican file manager.
- If you use an external database, use TLS and a dedicated database user.
- This is an unofficial Pelican packaging of Mozilla's project. Upstream is
  MPL-2.0; see `LICENSE`.

---

## Building and testing the image

From the repository root:

```bash
docker build -f pelican/Dockerfile \
  -t ghcr.io/voiddeficit/syncstorage-rs-pelican:latest \
  pelican
```

Local test with a writable volume:

```bash
mkdir -p /tmp/sync-data
sudo chown -R 999:987 /tmp/sync-data

docker run --rm -it \
  --user 999:987 \
  -p 8000:8000 \
  -e SERVER_PORT=8000 \
  -e SYNC_PUBLIC_URL=http://127.0.0.1:8000 \
  -v /tmp/sync-data:/home/container \
  ghcr.io/voiddeficit/syncstorage-rs-pelican:latest
```

Then:

```bash
curl -fsS http://127.0.0.1:8000/__heartbeat__
```

For a Pelican-like test, add `--read-only --tmpfs /tmp:rw,exec,nosuid,size=128m`
and the cap drops used by Wings; the image is designed to work with them.

The GitHub Actions workflow builds on every push that changes the Pelican
files, on manual dispatch and weekly. It publishes:

```
ghcr.io/voiddeficit/syncstorage-rs-pelican:latest
ghcr.io/voiddeficit/syncstorage-rs-pelican:syncserver-0.25.2
ghcr.io/voiddeficit/syncstorage-rs-pelican:<commit-sha>
```

The upstream image is `linux/amd64` only. ARM hosts must build Syncserver from
source and adapt the Dockerfile.

---

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `initdb: cannot be run as root` | Wings is running the container as root or a UID other than 999. Set the Wings user to 999:987, or rebuild with a matching `container` user. |
| `PostgreSQL failed to start` | Check `/home/container/postgres.log`. A data directory created by a different UID or PostgreSQL major version cannot be reused. Restore a backup or start with a fresh volume. |
| `Server running on` never appears | Check the console for migration errors and the database URL. Make sure the allocation port is free and `SERVER_PORT` matches it. |
| `__heartbeat__` returns 500 | Database problem. Look at the console and `postgres.log`; check disk space. |
| Firefox still syncs to Mozilla | The token server preference was set after sign-in. Disconnect Sync, set `identity.sync.tokenserver.uri`, restart Firefox, sign in again. |
| Firefox shows a token/401 error | The server cannot verify the account token. With Mozilla accounts, confirm the FxA settings are the production defaults and the server has outbound HTTPS access. With self-hosted FxA, confirm **FxA OAuth server URL** is `https://api.accounts.<domain>/v1` (not `oauth.accounts.<domain>`) and **FxA email domain** is `api.accounts.<domain>`. |
| `/1.0/sync/1.5` returns 404 | Reverse proxy path rewrite or a wrong URL. Use `https://sync.example.com/1.0/sync/1.5` exactly. |
| TLS error in Firefox | Use a trusted certificate. Self-signed certificates are not accepted for Sync. |
| Database password authentication fails | `.pgpass_sync` was deleted or replaced. Restore it with the database, or reset the database (data loss). |
| High RAM use | Syncserver starts one Actix worker per available CPU. Limit the server to 1–2 CPU cores in Pelican. |
| Image pull fails with `unauthorized` | The GHCR package is private. Make it public in the package settings, or configure Wings with registry credentials. |

---

## Upstream and license

- Upstream: <https://github.com/mozilla-services/syncstorage-rs>
- Upstream docs: <https://mozilla-services.github.io/syncstorage-rs/>
- Firefox Accounts: <https://github.com/mozilla/fxa>
- License: MPL-2.0, see `LICENSE`.

This repository keeps the upstream source and documentation. The Pelican
packaging (Dockerfile, entrypoint, egg and this guide) is additional.
