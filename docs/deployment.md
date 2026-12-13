# Deployment and operations

This guide covers release **v0.1.0**: the OTP release workflow, Docker Compose, running it as a service behind a reverse proxy, versions and upgrades, and operational data. Read [configuration](configuration.md), [database](database.md), and the [multi-business model](technical-architecture.md#multi-business-model) before upgrading an installation that holds existing data. Back up the database before the first migration that moves existing tables into `biz_1`.

## Deployment shape

```mermaid
flowchart LR
  Browser[Browser] --> Proxy[TLS reverse proxy]
  Proxy --> App[Phoenix / LiveView release]
  App --> DB[(PostgreSQL 16)]
  App --> Uploads[Persistent uploads]
  Jobs[Oban workers in the release] --> DB
  Jobs --> Providers[SMTP / payment / portal / webhook services]
  Migration[One-shot migration release] --> DB
```

The reverse proxy is an external deployment component that the repository does not configure. The release listens on `PORT` (default 4000). Production URLs use HTTPS/port 443, and `force_ssl` honors `x-forwarded-proto`; localhost is excluded.

Run the app only behind that proxy, and do not expose `PORT` directly. The app trusts `x-forwarded-proto`, so the proxy must overwrite that header on every request. If clients can reach the app directly, they can send the header themselves and be treated as if they were on HTTPS.

No Redis, proxy, object store, or separate worker service is needed. Each running app release supervises its own Oban instance.

## OTP release

The production host needs PostgreSQL 16 reachable over the network, system TLS trust, Chromium (or `PDF_CHROME_PATH`) and fonts for PDF rendering, and a persistent directory for uploads, named by `UPLOADS_DIR`. Build with Elixir 1.18.3 / OTP 27 on the same OS family as the target, from a configured build environment.

Build from a clean checkout (a CI job or a fresh clone), not a working copy. The release copies `priv` whole, so a development `priv/static/uploads` would ship inside it.

```bash
mix deps.get --only prod
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix release
```

The release is created under `_build/prod/rel/quantum_billing`. Provide production environment variables to the release process: a full `DATABASE_URL`, `PHX_HOST`, the three required keys (`SECRET_KEY_BASE`, `TOTP_ENCRYPTION_KEY`, `SECRETS_ENCRYPTION_KEY`), and the provider settings you use. Keep them in the host's secret manager or service environment, not in a file inside the release.

Run migrations with the built release entrypoint, then start it:

```bash
_build/prod/rel/quantum_billing/bin/migrate
_build/prod/rel/quantum_billing/bin/server
```

`bin/server` sets `PHX_SERVER=true`; `bin/migrate` evaluates `QuantumBilling.Release.migrate()`. Both come from [`rel/overlays/bin`](../rel/overlays/bin).

Seeding is optional and separate. Set `SEED_ADMIN_*` in the release environment, then start the application in an `eval` VM and run the seed helper. `Release.seed` starts only the Repo, so the command starts the whole application first:

```bash
_build/prod/rel/quantum_billing/bin/quantum_billing eval 'Application.ensure_all_started(:quantum_billing); QuantumBilling.Release.seed()'
```

The release has no Mix executable, and production has no `/dev/mailbox` or `/dev/dashboard`; configure SMTP for registration and reset mail.

## Docker Compose

[`docker-compose.yml`](../docker-compose.yml) runs the same release on one host: PostgreSQL 16, a one-shot `migrate` container, then the app. The image ([`Dockerfile`](../Dockerfile)) includes Chromium and fonts for PDFs and runs as `nobody`.

On Coolify, use [`docker-compose.coolify.yml`](../docker-compose.coolify.yml) instead: Coolify generates the secrets, the app container runs the migrations, and no host port is published. [Deploying on Coolify](deployment-coolify.md) covers the setup and how to use the file on other platforms.

### Configure and start

Compose reads variables from the shell or from `.env` beside the file. Set `DATABASE_USER`, `DATABASE_PASSWORD`, `SECRET_KEY_BASE`, `TOTP_ENCRYPTION_KEY`, `SECRETS_ENCRYPTION_KEY` and `PHX_HOST`; it refuses to start without any of them. `PHX_HOST` is the public host name, or `localhost` for a trial on your own machine. Compose builds `DATABASE_URL` for its own `db` service, so the native `DB_*` settings do not apply.

The database password is both the PostgreSQL password and part of a URL, so generate it URL-safe:

```bash
openssl rand -hex 24          # DATABASE_PASSWORD
mix phx.gen.secret            # each of the three keys, separately
docker compose up -d --build
docker compose ps
```

Without Elixir on the host, `openssl rand -base64 48` makes each key instead.

Startup order is `db` healthy, then `migrate` exits successfully, then `app` starts and reports healthy through `/health`. Migrations run on every `up`; seeding does not.

| Setting | Default | Meaning |
| --- | --- | --- |
| `APP_BIND` | `127.0.0.1` | Host address the app port is published on. Keep loopback and put a TLS reverse proxy in front |
| `APP_PORT` | `4000` | Host port |
| `TRUSTED_PROXIES` | Empty | Set it to the Compose network's gateway (`docker network inspect <project>_default`) when the proxy runs on the host |

The database port is not published. The `postgres_data` and `uploads` volumes hold the data and logos. The app and migrate containers run with a read-only root filesystem, a tmpfs `/tmp`, `no-new-privileges` and rotated logs.

Production settings apply: `/dev/mailbox` and `/dev/dashboard` are absent. Without `SMTP_HOST`, boot prints a warning and app mail (sign-in links, password resets) fails with a clear message in the delivery ledger until a relay is set here or under Settings > SMTP.

### Seed, logs and upgrades

```bash
# Optional first account, from SEED_ADMIN_* set before the containers were created.
docker compose exec app bin/quantum_billing eval 'Application.ensure_all_started(:quantum_billing); QuantumBilling.Release.seed()'

docker compose logs --tail=100 app migrate

# Upgrade: back up first (below), then rebuild; migrate runs before the new app starts.
git pull && docker compose up -d --build
```

Back up the database and the uploads volume from the running stack:

```bash
docker compose exec -T db sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > quantum_billing.dump
docker compose cp app:/app/uploads ./uploads-backup
```

`docker compose down` keeps the volumes. `docker compose down -v` deletes the database and uploads: it is a local reset, never an upgrade step.

## Run as a service

These are starting points for one Linux host with systemd and nginx, and PostgreSQL on a private network. Replace `billing.example.com`, the paths and the certificate locations with your own.

### Install and environment

Copy `_build/prod/rel/quantum_billing` to `/opt/quantum_billing`, owned by an unprivileged `quantum_billing` user. Put the environment in a root-owned file with mode `0600`. systemd reads it before dropping privileges.

```dotenv
# /etc/quantum_billing/env: one VAR=value per line; no quotes are needed
DATABASE_URL=ecto://quantum_billing:…@db.internal/quantum_billing
DATABASE_SSL=true
PHX_HOST=billing.example.com
TRUSTED_PROXIES=127.0.0.1
SECRET_KEY_BASE=…
TOTP_ENCRYPTION_KEY=…
SECRETS_ENCRYPTION_KEY=…
SMTP_HOST=…
UPLOADS_DIR=/var/lib/quantum_billing/uploads
```

`PHX_HOST` must be the host name browsers use. LiveView refuses a websocket from any other origin, which leaves pages loading but not interactive ("Something went wrong! Attempting to reconnect"); the log says "Could not check origin" and names the origin it saw. Behind a proxy that rewrites the `Origin` header, such as GitHub Codespaces port forwarding (which presents `http://localhost:4000`), list every origin in `PHX_CHECK_ORIGIN`, for example `//localhost,//name-4000.app.github.dev`. `TRUSTED_PROXIES` names the proxy so that client addresses reach the IP allowlist, rate limits and audit log. [Configuration](configuration.md) lists every variable.

Public invoice, quotation and payment pages share a limit of 30 requests per
minute per client address, including PDF downloads. Calendar feeds have their
own 60-request allowance. The default Postgres limiter shares both allowances
across the deployment's app servers.

### systemd

```ini
# /etc/systemd/system/quantum_billing.service
[Unit]
Description=QuantumBilling
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
User=quantum_billing
Group=quantum_billing
WorkingDirectory=/opt/quantum_billing
EnvironmentFile=/etc/quantum_billing/env
ExecStart=/opt/quantum_billing/bin/server
Restart=on-failure
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
```

The unit does not migrate on start: a restart must never apply a migration nobody backed up for. Run migrations as their own step, with the same user and environment:

```bash
sudo systemd-run --pipe --wait --uid=quantum_billing \
  -p EnvironmentFile=/etc/quantum_billing/env /opt/quantum_billing/bin/migrate
sudo systemctl enable --now quantum_billing
journalctl -u quantum_billing -f
```

systemd stops the release with SIGTERM, which shuts the VM down cleanly, so no `ExecStop` is needed.

### Reverse proxy (nginx)

```nginx
# /etc/nginx/conf.d/quantum_billing.conf
map $http_upgrade $connection_upgrade {
  default upgrade;
  ''      close;
}

server {
  listen 80;
  server_name billing.example.com;
  return 301 https://billing.example.com$request_uri;
}

server {
  listen 443 ssl;
  server_name billing.example.com;

  ssl_certificate     /etc/letsencrypt/live/billing.example.com/fullchain.pem;
  ssl_certificate_key /etc/letsencrypt/live/billing.example.com/privkey.pem;

  location / {
    proxy_pass http://127.0.0.1:4000;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    # Set, never pass through: the app trusts these for HTTPS and the client IP.
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For $remote_addr;
    # The LiveView websocket.
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;
    proxy_read_timeout 120s;
  }
}
```

The release listens on all interfaces, so the firewall must keep `PORT` closed to everything except the proxy (see [Host and network](#host-and-network)). Any proxy works if it does the same four things:

- terminate TLS;
- set `X-Forwarded-Proto`;
- replace `X-Forwarded-For` with the peer address;
- pass the websocket upgrade.

## Versions and upgrades

| What | Current | Where it is set |
| --- | --- | --- |
| Application release | **v0.1.0** | `version` in [`mix.exs`](../mix.exs) |
| REST API | `/api/v1` paths, OpenAPI document 1.2.0 | [`openapi.json`](openapi.json), versioned on its own |
| Business JSON backup | Format 3.0 (restores 2.0 and 2.1) | [Application JSON export](#application-json-export) |

The release version names the release's application directory, `lib/quantum_billing-0.1.0`. It is also stated in the [README](../README.md) and the [docs index](README.md). `DocsVersionTest` fails until both, and the paths in this guide, match `mix.exs`.

To make a release:

1. Raise `version` in `mix.exs` and the version in the README, docs index and this guide. If the screens changed, retake the screenshots in [`assets/screenshots`](assets/screenshots).
2. Run `mix precommit`.
3. Commit, tag the commit (for example `git tag -a v0.2.0 -m "QuantumBilling 0.2.0"`), and build the release from that tag.

While the major version is 0, any release may carry migrations that reshape or move data. Before upgrading, read the migrations of every version between the running one and the target. An older release may not understand the newer schema, so going back means restoring the backup, not starting the old build.

Uploaded logos and design assets go to `UPLOADS_DIR`. Without it they go to `priv/static/uploads` inside the versioned directory, and each new version starts without them. Each file is named after the business that uploaded it, and a weekly job deletes images that no business has used for a day. Set it once and move any existing uploads there:

```bash
# Once, before the first start with UPLOADS_DIR set.
sudo install -d -o quantum_billing -g quantum_billing /var/lib/quantum_billing/uploads
sudo cp -a /opt/quantum_billing/lib/quantum_billing-0.1.0/priv/static/uploads/. /var/lib/quantum_billing/uploads/
```

An installation that already links `priv/static/uploads` to a persistent directory can keep doing so, or point `UPLOADS_DIR` at that directory and drop the link.

## Migration and upgrade process

1. Back up the whole PostgreSQL database, uploaded files, and the environment/key material needed to decrypt stored values.
2. Build the intended application revision and check its migration changes.
3. Run the migration entrypoint once against the target database. Public migrations run first; every business schema is then migrated, archived businesses included.
4. Start the matching application revision and inspect health, logs, representative workflows, and queue failures.

The schema-transfer migration moves thirteen business tables to `biz_1`, creates shared business/membership/security records, and marks its baseline applied. New businesses are built by the tenant migrations, starting with the tenant baseline. `pg_trgm` must be available for the baseline's trigram index operator class.

`mix ecto.rollback` and `QuantumBilling.Release.rollback/2` address public migrations; there is no coordinated rollback of every business schema. The schema-transfer migration's `down` path rejects rollback when more than one business exists. A database migration changing monetary units or data ownership needs a considered recovery plan; an older release may not understand the resulting schema.

Do not use `mix ecto.reset` or drop the database as an upgrade procedure. They delete data.

## Security hardening

The application enforces what it can: HTTPS (HSTS, Secure cookies, API refused
over http), per-request membership checks, owner-only administration,
optional 2FA (mandatory for everyone once an owner turns on "Enforce 2FA for
everyone" under Settings > Security), CSP and the other browser headers, upload type and
size checks, rate limits shared across servers, and signed, pinned outbound
webhooks. These steps belong to the host and network, and the application
cannot do them for you.

### Database

- **Not on the internet.** PostgreSQL must listen only on a private network
  (or `localhost` when it shares the host). Do not publish port 5432; in
  `postgresql.conf` set `listen_addresses` to the private interface, and in
  `pg_hba.conf` allow only the application hosts' addresses, with
  `scram-sha-256`.
- **Encrypted.** Set `DATABASE_SSL=true` whenever the database is on another
  host, with `DATABASE_SSL_CACERTFILE` for a private CA. Boot prints a
  `[security]` warning when it is off for a remote host.
- **Least privilege.** The application role needs to own the schemas it
  migrates (`public` and every `biz_<id>`), not superuser. Use a separate role
  for backups and reporting.
- **Backups** are full copies of every business: encrypt them at rest and keep
  them apart from the encryption keys.

### Host and network

- Firewall: allow inbound 443 (and 80 for the redirect) to the reverse proxy
  only; the release's `PORT` must be reachable from the proxy alone. Deny
  everything else by default.
- SSH: keys only (`PasswordAuthentication no`), no root login
  (`PermitRootLogin no`), restricted to an admin network or a bastion, and
  `fail2ban` or equivalent.
- Run the release as an unprivileged user that owns only its install
  directory and `UPLOADS_DIR`.
- The reverse proxy must set `x-forwarded-proto`, and the application must be
  told the proxy's address (see `QuantumBillingWeb.ClientIP`) so that the IP
  allowlist, rate limits and audit log see real client addresses. Strip any
  client-supplied `x-forwarded-for` at the proxy.
- Keep the OS, Erlang/OTP and the proxy patched. `mix deps.get` after pulling
  a dependency upgrade, and run the test suite: `DependencyFloorTest` fails
  if a dependency is below its last known-vulnerable version.

### Secrets

- `SECRET_KEY_BASE`, `TOTP_ENCRYPTION_KEY`, `SECRETS_ENCRYPTION_KEY`,
  `DATABASE_URL` and provider secrets come from the host's secret manager or
  service environment — never a file in the release, the repository, a
  ticket or a chat.
- Generate each key with `mix phx.gen.secret`, or `openssl rand -base64 48`
  where Elixir is not installed; never reuse one between installations or
  environments.
- Restrict who can read the service environment; rotate `SECRET_KEY_BASE`
  (signs sessions — rotating signs everyone out) and provider credentials
  after anyone with access leaves. The two encryption keys cannot simply be
  rotated: existing values were encrypted with them (see
  [database](database.md#7-encryption-hashes-and-secrets)).

### Monitoring

`QuantumBilling.SecurityAlerts` emails whoever can act, and writes the same
event to the log with a `[security]` prefix:

| Event | Emailed to |
|---|---|
| Sign-in from an address the account has not used in 180 days | The account holder |
| Five wrong passwords (sign-in locked), or wrong 2FA codes after a correct password | The account holder |
| 2FA switched off | The account holder |
| Role changed, member removed, invited or added | Every owner of the business |
| API key created; webhook endpoint added, changed or its secret rotated | Every owner |
| Full backup downloaded or restored | Every owner |
| 30 report / GSTR-1 / e-way bill exports by one person within an hour | Every owner |

Mail is only as good as the relay: make sure SMTP is configured, and also
forward the application log to your log system and alert on `[security]`
lines, so an event is seen even when mail is not read. Every one of these is
also in the business's audit log.

## Health and logs

```bash
curl --fail http://localhost:4000/health
```

The release logs to standard output; read them through the service manager that runs it (for example `journalctl -u quantum_billing`).

`GET /health` uses the API pipeline, runs `SELECT 1` with a two-second timeout, and returns `{"status":"ok","database":"ok"}`. It does not report the version. It answers 503 with `{"status":"error","database":"unavailable"}` when the database is unavailable; the underlying error is written to the server log only, because the endpoint is public. It verifies connectivity, not completed business workflows, external providers, queue drainage, or every schema's migration state.

Development offers `/dev/dashboard` and `/dev/mailbox`; production disables these routes. Request logs include request IDs. `SlowQueryLogger` logs queries exceeding `SLOW_QUERY_MS` with query-source/timing information. Review provider errors and job states when asynchronous actions do not finish.

## Background jobs and retention

Queues share the Repo connection pool with web requests:

| Queue | Configured concurrency | Work |
| --- | --- | --- |
| `default` | 10 | E-invoice work and general jobs |
| `mailers` | 5 | Document construction and mail delivery |
| `recurring` | 5 | Recurring invoice generation |
| `webhooks` | 10 | Outgoing endpoint delivery |
| `maintenance` | 2 | Retention, compliance reminders and calendar sync |

Cron is evaluated in UTC. The three business sweeps run every 15 minutes, and each queues only the businesses whose own clock has just reached the job's time of day, so every business gets them once a day at the same local time, daylight saving included:

| Schedule | Job |
| --- | --- |
| Daily 07:00, business time | Recurring billing sweep |
| Daily 08:00, business time | Compliance reminder sweep |
| Daily 08:30, business time | Calendar sync sweep |
| Daily 02:00 UTC | Audit/delivery/webhook retention |
| Weekly | Oban job-table reindexing |

Oban leader election coordinates Cron across nodes. The pruner removes completed job history after seven days; Lifeline rescues jobs stuck executing after 30 minutes. Audit retention comes from settings, and email/webhook ledger retention is 90 days in the maintenance worker. See individual worker modules for retry/backoff and uniqueness rules.

Inspect state without dumping job arguments, which may contain identifiers or operational data:

```sql
SELECT queue, state, COUNT(*)
FROM public.oban_jobs
GROUP BY queue, state
ORDER BY queue, state;
```

Every job's `args` carries the `business_id` it runs in, so `args->>'business_id'` groups the backlog by business. Each daily cron run first inserts one sweep job, which then inserts one job per active business; expect that many maintenance/recurring jobs per run.

## Backups and recovery

### Full installation backup

Use PostgreSQL backup tooling to capture the whole database, including `public`, every `biz_<id>`, sequences, extension metadata, and queue tables. This writes a custom-format dump; pass the connection through the environment (`PGPASSWORD` or `~/.pgpass`) so the password does not appear in shell history or the process list:

```bash
pg_dump --dbname="$DATABASE_URL" -Fc > quantum_billing.dump
```

Copy uploaded logos separately, from `UPLOADS_DIR` (or the Compose `uploads` volume, shown under [Docker Compose](#docker-compose)):

```bash
cp -a /var/lib/quantum_billing/uploads ./uploads-backup
```

Preserve the three required runtime keys and provider configuration in the deployment's secret-management/backup process. A database dump without the corresponding encryption keys cannot recover encrypted fields. Treat dumps and copies as sensitive installation data and keep them out of Git.

Restore into an isolated PostgreSQL database with compatible extensions, restore uploads, configure the matching keys, and verify migration state and business data before switching traffic. PostgreSQL's `pg_restore` restores the custom-format dump. Do not point a restore experiment at an active business database.

### Application JSON export

The owner-only `/settings/backup/download` route streams a business JSON export through database cursors. Current format is 3.0; restore accepts legacy 2.0/2.1 with upgrade handling. It includes selected settings, clients, invoices/items, e-way bills/history, templates, recurring profiles, notes, and audit data.

This is a business-data portability feature, not a complete installation backup. It excludes live credentials, account/session/2FA data, upload bytes, Oban jobs, and several operational ledgers. Restore changes records in the selected business; re-enter excluded credentials separately. Sequence resynchronization qualifies the business schema explicitly. Verify authorization and round-trip behavior noted in [Business](Business.md) and [database](database.md) before relying on restore.

## Storage and scaling

The same release serves web traffic and workers. Budget pool connections across all nodes; queue concurrency does not mean every job continuously holds a connection. PDF rendering launches Chromium processes, so memory/CPU requirements depend on email/PDF throughput as well as request traffic.

Uploads currently live on local disk. Multiple app nodes need consistent persistent/shared upload storage. Rate limiting uses node-local ETS, not a distributed counter. PubSub business topics and browser-switch broadcasts need correctly connected application nodes for cross-node delivery; DNSCluster is optional discovery, not a complete deployment topology.

## Provider readiness

- Configure SMTP and sender identity for confirmations, resets, invitations, and documents; production has no development mailbox.
- Configure Razorpay credentials plus the inbound signing secret and test signature/amount/currency/idempotency behavior.
- IRP defaults to simulation; its live branch defaults to a sandbox endpoint unless configured otherwise.
- NIC e-way bills are demo until `NIC_EWB_API_URL` is set; after that, portal failures are errors, never demo numbers. Check Settings → Integrations to confirm both portals show Live before relying on results.
- Outgoing webhook destinations pass URL/SSRF validation and can use HMAC signatures; review delivery history for retries/failures.

The [Business guide](Business.md) records product/integration limits, while [configuration](configuration.md) lists the actual switches.
