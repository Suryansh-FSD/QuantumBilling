# Configuration and credentials

The tracked template is [`.env.example`](../.env.example). Runtime behavior is defined in [`config/runtime.exs`](../config/runtime.exs), with integration-specific reads in the relevant clients. Actual credentials belong in `.env` locally or injected environment variables in a deployed release.

## Loading and precedence

Native Mix startup reads the repository's `.env` from runtime configuration. A nonblank real environment variable wins; a nonblank file value fills an unset or empty environment value. Blank file values are skipped. This loader supports one `KEY=value` per line, optional `export ` prefixes, full-line `#` comments, and matching single/double quotes around values. It does not perform shell variable substitution or inline-comment parsing. For example, do not append an explanatory comment to a password value.

`.env` and `.env.*` are Git-ignored except `.env.example`.

Restart the application after changing configuration. A production release uses variables injected by its service environment; do not assume the source checkout's `.env` exists on the production host.

## Required credentials and keys

| Variable | Required by | Purpose |
| --- | --- | --- |
| `DB_USERNAME` | Native development and tests | PostgreSQL user |
| `DB_PASSWORD` | Native development and tests | PostgreSQL password; no fallback credential |
| `SECRET_KEY_BASE` | Every environment | Endpoint cookie/token signing and encryption |
| `TOTP_ENCRYPTION_KEY` | Every environment | Encrypt stored authenticator secrets |
| `SECRETS_ENCRYPTION_KEY` | Every environment | Encrypt stored SMTP/provider secrets and webhook payloads |
| `DATABASE_URL` | Production runtime | Full Ecto PostgreSQL connection URL |
| `SEED_ADMIN_EMAIL` | Seeds only | Account lookup/creation and login email |
| `SEED_ADMIN_USERNAME` | Seeds only | Account username |
| `SEED_ADMIN_PASSWORD` | Seeds only | Initial password for a newly created seed account |

Runtime required variables reject absent and whitespace-only values. Generate each key independently with `mix phx.gen.secret` or `openssl rand -base64 48`. Preserve existing encryption keys across upgrades and recovery. Moving a key to environment configuration does not rotate it; previously committed values also remain in Git history until handled separately.

Seeds do not update an existing password. See [getting started](getting-started.md#seed-account-and-login) for account creation and the current business-context seed commands.

## Database, HTTP, and clustering

| Variable | Default when unset | Behavior |
| --- | --- | --- |
| `DB_HOSTNAME` | `localhost` | Native dev/test database host |
| `DB_PORT` | `5432` | Native dev/test database port, parsed as integer |
| `DB_NAME` | `quantum_billing_dev` | Development database |
| `DB_NAME_TEST` | `quantum_billing_test` | Test database |
| `MIX_TEST_PARTITION` | Empty suffix | Appended to the test database name only |
| `POOL_SIZE` | `20` in production | Shared Repo connection pool; dev/test pool settings are separate |
| `DB_QUEUE_TARGET_MS` | `150` in production | Database checkout queue target |
| `DB_QUEUE_INTERVAL_MS` | `1000` in production | Queue measurement interval |
| `DB_TIMEOUT_MS` | `15000` in production | Default query timeout |
| `ECTO_IPV6` | Disabled | `true` or `1` enables production IPv6 socket option |
| `DATABASE_SSL` | Off | `true` encrypts the PostgreSQL connection and verifies the server certificate and hostname. Use it whenever the database is not on the application host; boot warns when it is off for a remote host |
| `DATABASE_SSL_CACERTFILE` | System CA store | CA bundle that signed the database certificate, for a private CA (most managed PostgreSQL services) |
| `PORT` | `4000` | Runtime HTTP listener |
| `PHX_HOST` | Required in production | Public host name, such as `billing.example.com`. Generated HTTPS URLs use it, and the LiveView connection accepts only this origin unless `PHX_CHECK_ORIGIN` adds others |
| `PHX_CHECK_ORIGIN` | Empty (`PHX_HOST` only) | Comma-separated origins allowed to open the LiveView connection, such as `//localhost,//name-4000.app.github.dev`; for proxies that rewrite the `Origin` header |
| `PHX_SERVER` | Unset | A present value enables endpoint server; release `bin/server` sets it |
| `DNS_CLUSTER_QUERY` | Unset | DNSCluster discovery query |
| `TRUSTED_PROXIES` | Empty | Comma-separated proxy IPs/CIDRs allowed to supply forwarded client IP |
| `SLOW_QUERY_MS` | `500` | Slow-query logging threshold |
| `UPLOADS_DIR` | The release's `priv/static/uploads` | Where uploaded logos and images are stored. Set it in production so uploads survive release upgrades; the Docker image sets `/app/uploads` |

Do not set `PHX_SERVER=false` to disable a server: the condition checks presence, not a boolean conversion. Leave it unset. Numeric values must be valid integer strings.

`DATABASE_URL` needs correctly encoded URL credentials: percent-encode reserved characters in the user and password. The production URL path is separate from native `DB_*` configuration.

## Email

Mail uses business SMTP settings when a usable relay is configured; otherwise it uses the application mailer. Development defaults to Swoosh's local adapter. Tests use the test adapter. Environment SMTP configuration replaces the development adapter when a host is supplied; production should have a working relay for account confirmation/reset and document mail. In production without `SMTP_HOST`, boot prints a warning and app mail fails with "No mail relay is configured" in the delivery ledger instead of crashing; a business's own relay under Settings > SMTP still sends.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SMTP_HOST` | Unset | Fallback SMTP relay host |
| `SMTP_PORT` | `587` | Relay port |
| `SMTP_USERNAME` | Unset | Relay authentication username |
| `SMTP_PASSWORD` | Unset | Relay authentication password |
| `SMTP_SSL` | False unless port 465 | `true`/`1` requests implicit TLS; otherwise required STARTTLS |
| `SMTP_TLS_VERIFY` | Enabled | `false`/`0` disables certificate verification for a deliberately configured self-signed relay |
| `SMTP_ALLOW_PRIVATE_RELAY` | Disabled | Set to `true` only when businesses need a private or local per-business relay. This opt-in also permits nonstandard SMTP ports; the operator-configured `SMTP_HOST` relay is unaffected. |
| `MAILER_FROM_EMAIL` | `QuantumBilling.Mail.sender/2` | From address for mail sent through the app relay; must be one `SMTP_USERNAME` may send from. Empty uses `SMTP_USERNAME` when it is an address. |

Per-business relays use ports 25, 465, 587 or 2525 by default. The host must resolve only to public addresses when saved and is resolved and pinned again when mail is sent, while TLS still verifies the original hostname. Port 465 uses implicit TLS; other ports require STARTTLS. Verification normally checks the system trust store and relay hostname. SMTP credentials entered in settings are stored encrypted, and secret form fields do not render stored values. A blank secret input preserves the stored secret. Account mail is composed in `Accounts.UserNotifier`; invoice/e-way-bill mail has dedicated notifier modules and delivery records/jobs.

`Accounts.UserNotifier` selects the current business, or business 1 when there is none, for account mail transport and its ledger. Queued document mail (invoices, receipts, e-way bills) runs in the business that queued it, so it uses that business's SMTP settings and delivery ledger.

## Docker Compose

Read only by [`docker-compose.yml`](../docker-compose.yml); see [deployment](deployment.md#docker-compose).

| Variable | Default | Meaning |
| --- | --- | --- |
| `DATABASE_USER` | Required | PostgreSQL user created in the `db` container |
| `DATABASE_PASSWORD` | Required | Its password, also placed in `DATABASE_URL`: generate it URL-safe (`openssl rand -hex 24`) |
| `DATABASE_NAME` | `quantum_billing_prod` | Database name |
| `APP_BIND` | `127.0.0.1` | Host address the app port is published on |
| `APP_PORT` | `4000` | Host port |

## Payments and UPI

| Variable | Default | Meaning |
| --- | --- | --- |
| `RAZORPAY_KEY_ID` | Unset | Fallback provider key ID; business settings take precedence |
| `RAZORPAY_KEY_SECRET` | Unset | Fallback provider secret; business settings take precedence |
| `RAZORPAY_SANDBOX` | Enabled in native dev/test; disabled in production | `true`/`1` permits simulated links, `false`/`0` disables them |
| `RAZORPAY_WEBHOOK_SECRET` | Unset | Legacy fallback for business 1 only, used while it has no webhook secret of its own. Never used for any other business |

UPI VPA and payee name are business settings and are printed on invoice/payment documents. They are payment instructions, not authentication secrets. Simulated payment URLs do not establish payment collection. Incoming Razorpay requests go to `/api/webhooks/razorpay/:slug` for the named business; the legacy `/api/webhooks/razorpay` path selects business 1. See [Business](Business.md) for status transitions and [architecture](technical-architecture.md) for validation.

### Per-business webhook secret

Each business verifies its Razorpay deliveries with its own secret, set by an owner in **Settings → Integrations → Razorpay Webhook Secret**. Enter the same value in the Razorpay dashboard for that business's webhook URL. The secret is stored encrypted, is never shown again, and is left as it is when the field is saved blank.

A delivery to a business's URL is checked only against that business's secret, so one business cannot sign payments for another. Business 1 alone falls back to `RAZORPAY_WEBHOOK_SECRET` while it has none of its own; once it sets one, the server-wide secret stops working for it too. Any other business without a secret has every delivery refused with 503, and Razorpay retries until it is set.

**Upgrading:** if businesses other than business 1 were using `RAZORPAY_WEBHOOK_SECRET`, give each of them its own secret, then change `RAZORPAY_WEBHOOK_SECRET`. Everyone who was given it can still sign deliveries for business 1 until it changes.
## Calendars

| Variable | Default | Meaning |
| --- | --- | --- |
| `GOOGLE_CALENDAR_CLIENT_ID` | Unset | OAuth client ID. Without both Google values, the Google card says it is not configured and everything else keeps working |
| `GOOGLE_CALENDAR_CLIENT_SECRET` | Unset | OAuth client secret |

Create a web application OAuth client in Google Cloud, enable the Google Calendar API, and register `https://<your-site>/integrations/google/callback` as the redirect URI. The app asks only for the `calendar.events` scope. CalDAV and the private feed need no installation configuration: owners set them up in Settings → Integrations. CalDAV addresses must use HTTPS and cannot point inside the server's own network.

## Government portal clients

| Variable | Default | Meaning |
| --- | --- | --- |
| `IRP_CLIENT_ID` | Unset | IRP request client ID |
| `IRP_CLIENT_SECRET` | Unset | IRP request secret |
| `IRP_SANDBOX` | `true` | `true`/`1` forces local simulation; missing credentials also select simulation |
| `IRP_API_URL` | `https://einv-apisandbox.nic.in` | Endpoint used by the live request branch |
| `NIC_EWB_API_URL` | Unset | HTTP base URL for the NIC/GSP e-way-bill client |
| `NIC_EWB_API_KEY` | Empty | `x-api-key` header for that client |

In live mode an IRN is requested only under the GSTIN saved on the invoice when it was issued, and that GSTIN must still match the one in Settings → General. An invoice issued without a GSTIN, or under a different one, is refused with a message saying why, and nothing is sent to the IRP; issue a new invoice once the GSTIN is set. Simulation mode is unaffected. The current IRP client reads its credentials from the environment; similarly named organization fields are not a complete credential-selection integration.

The NIC client generates demo bills when no suitable URL is set. With a URL set, a portal that does not answer properly is an error and nothing is recorded. Every IRN and e-way bill records whether it was demo or live and is labelled accordingly; Settings → Integrations shows the mode each portal is currently in. See [Business](Business.md) for data defaults and limitations.
## PDF and unused placeholders

| Variable | Behavior |
| --- | --- |
| `PDF_CHROME_PATH` | Browser executable; otherwise application config and common Chromium/Chrome names on `PATH` are checked |
| `GITHUB_CLIENT_ID` / `GITHUB_CLIENT_SECRET` | Template placeholders only; no GitHub sign-in route/provider flow is implemented |

Every environment that renders PDFs, production included, needs Chromium or Chrome installed. PDF rendering uses a temporary directory and a bounded subprocess; an unavailable renderer can lead to HTML attachments or an unavailable download action depending on the caller.

## Settings versus environment secrets

Environment configuration sets installation/runtime dependencies. Settings screens collect company details and optional business integrations. These mechanisms coexist: removing hardcoded source credentials does not remove the supported settings screens.

The public `installation_settings` model holds installation-wide IP, idle-timeout, mandatory-two-factor, and one-device-at-a-time (`single_session`) policy, read by the browser security plug and session-expiry checks. The Security form displays these shared values and updates the public policy transactionally with business security fields; audit retention remains a business setting. Roles belong to business memberships, while passwords and two-factor enrolment belong to shared user accounts. See [database](database.md) for storage details and [Business](Business.md) for ownership boundaries.

With `single_session` on, a sign-in on a second device waits at `/users/session-conflict` until the device already signed in answers its prompt; see [Business](Business.md) for the flow. Each browser is named by the signed `_quantum_billing_device` cookie (one year, HttpOnly, SameSite Lax, `Secure` under the same `:secure_session_cookie` setting as remember-me). A device counts as in use while its session was used inside the idle timeout; requests expire after two minutes and are limited to three per account per ten minutes.
