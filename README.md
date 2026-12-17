<br /><br />

<p align="center">
<a href="https://github.com/phravins/QuantumBilling">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-dark.svg">
    <img src="docs/assets/logo-light.svg" alt="QuantumBilling Logo" width="400">
  </picture>
</a>
</p>
<p align="center"><b>Free, open-source GST billing for Indian businesses</b></p>

<p align="center">
    <a href="#demo"><b>Demo</b></a> •
    <a href="docs/README.md"><b>Documentation</b></a> •
    <a href="CONTRIBUTING.md"><b>Contributing</b></a> •
    <a href="https://osworks.in"><b>OSWORKS</b></a>
</p>

<p align="center">
  <a href="https://peerlist.io/phravin/project/quantumbilling" target="_blank" rel="noreferrer">
    <img
      src="https://peerlist.io/api/v1/projects/embed/PRJHKKDBR98RMMRJDCLOLRA9L7RMGK?showUpvote=false&theme=light"
      alt="QuantumBilling on Peerlist"
      height="72"
    />
  </a>
  <a href="https://www.saashub.com/quantumbilling-online?utm_source=badge&utm_campaign=badge&utm_content=quantumbilling-online&badge_variant=color&badge_kind=approved" target="_blank" rel="noreferrer">
    <img
      src="https://cdn-b.saashub.com/img/badges/approved-color.png?v=1"
      alt="QuantumBilling.online badge on SaaSHub"
      width="150"
    />
  </a>
</p>

<p>
    <a href="docs/assets/screenshots/dashboard.png">
      <img
        src="docs/assets/screenshots/dashboard.png"
        alt="QuantumBilling dashboard: invoices issued, tax liability, receivables, GST by month, invoices by status, the tax summary, top clients and the compliance calendar"
        width="100%"
      />
    </a>
</p>

Meet QuantumBilling, a free, open-source way to send GST-correct invoices, register e-invoices, raise e-way bills and get paid, on a server you control and with your records in your own database.

Small and medium businesses in India use it to stay on top of their invoices and tax paperwork, and accountants who look after several businesses can run them all from one installation. It is built with Elixir and Phoenix LiveView.

> QuantumBilling is part of **Winter of Code Social 2026** and is a community driven project under [OSWORKS](https://osworks.in). Your suggestions, ideas and bug reports help us a lot. Join the conversation on [Discord](https://discord.gg/MSTNyRSPYW) or open a [GitHub issue](https://github.com/phravins/QuantumBilling/issues).

## Installation

Getting started with QuantumBilling is simple. Choose the setup that works best for you:

- **Run it locally**
  Try it on your own machine in a few minutes. Follow [Local development](#local-development) below.

- **Self-host QuantumBilling**
  Run it on your own server with full control over your data. It ships as one OTP release behind a TLS reverse proxy and needs no Redis or separate worker service. Follow the [deployment guide](docs/deployment.md) to get started.

| Installation methods | Docs link |
| -------------------- | --------- |
| OTP release          | [![OTP release](https://img.shields.io/badge/OTP_release-%234B275F.svg?style=for-the-badge&logo=elixir&logoColor=white)](docs/deployment.md#otp-release) |
| Docker Compose       | [![Docker](https://img.shields.io/badge/docker-%230db7ed.svg?style=for-the-badge&logo=docker&logoColor=white)](docs/deployment.md#docker-compose) |
| Run as a service     | [systemd and nginx](docs/deployment.md#run-as-a-service) · [hardening](docs/deployment.md#security-hardening) |

Build the release with the same Elixir/OTP versions, on the same OS family as the server. Then set the environment, back up the database, run the migrations once, and start it:

```bash
mix deps.get --only prod
MIX_ENV=prod mix assets.deploy
MIX_ENV=prod mix release

_build/prod/rel/quantum_billing/bin/migrate
_build/prod/rel/quantum_billing/bin/server
curl --fail http://localhost:4000/health     # {"status":"ok","database":"ok"}
```

<details>
<summary><b>Environment variables</b></summary>

| Variable | Needed | Purpose |
| --- | --- | --- |
| `DATABASE_URL` | Yes | PostgreSQL connection URL |
| `PHX_HOST` | Yes | Public host name. It must match the address browsers use, or the LiveView socket is refused. |
| `SECRET_KEY_BASE` | Yes | Signs and encrypts sessions and tokens |
| `TOTP_ENCRYPTION_KEY` | Yes | Encrypts stored authenticator secrets |
| `SECRETS_ENCRYPTION_KEY` | Yes | Encrypts stored SMTP and provider secrets, and webhook payloads |
| `TRUSTED_PROXIES` | Behind a proxy | Proxy addresses allowed to supply the client IP |
| `DATABASE_SSL` | Remote database | `true` encrypts and verifies the database connection |
| `SMTP_*` | For mail | Confirmation, reset, invitation and invoice email. Production has no dev mailbox. |
| `PORT` | No (4000) | HTTP port. Reach it through the proxy only. |

Keep these in the host's secret manager or service environment, never in the repository or a file inside the release. The proxy terminates TLS, overwrites `x-forwarded-proto` and `x-forwarded-for`, and passes the LiveView websocket through. The [configuration guide](docs/configuration.md) covers every setting.

</details>

## Features

- **Invoicing**
  Each business charges **India GST** (CGST/SGST/IGST from the place of supply) or **VAT** (UAE, Gulf states, UK, EU), and bills in INR, AED, SAR, QAR, GBP, EUR or USD. Invoices get numbered series, snapshots, statuses and a Bin with restore. Credit and debit notes follow the regime of their invoice.

- **India compliance**
  IRP e-invoice registration (the IRN), e-way bills (Form GST EWB-01 with Part-B legs), the GSTR-1 export, an HSN/SAC finder for product and service codes, and a filing calendar with your own reminders.

- **Getting paid**
  Email delivery with PDF, a public invoice page, and Razorpay payment links or a direct UPI QR, all for INR invoices.

- **Recurring billing**
  Daily, monthly, quarterly and annual profiles that raise invoices and email the PDF on schedule.

- **Invoice designer**
  Starting designs, layout blocks, letterheads, watermarks, payment details and printable custom fields, with a live preview.

- **Custom fields**
  Eleven field types on clients, invoices, invoice lines, credit notes, e-way bills and recurring profiles. They can show as list columns or filters, print on invoices, and pass through the API.

- **Teams and security**
  Owner and Staff roles, invitations, and optional TOTP two-factor authentication that an owner can make mandatory. Also an audit trail, security alert emails, a nonce CSP and rate limits.

- **Integrations and data**
  A REST API with idempotent writes, signed outgoing webhooks, Google Calendar sync for compliance dates, a dashboard with sales register and tax-summary CSV exports, and a per-business JSON backup and restore.

> [!NOTE]
> Some integrations are simulated until you configure them. IRP registration runs in simulation by default, and e-way bills are demo numbers until `NIC_EWB_API_URL` is set. Both are labelled as demo wherever they appear. See [Current limits](#current-limits).

## Local development

You need Elixir 1.18.3 / Erlang OTP 27, PostgreSQL 16, and Chromium for PDF generation. The [stack guide](docs/tech-stack.md) explains the pinned versions.

1. **Create your `.env` file**, only if it does not already exist, with `cp .env.example .env`. Set `DB_USERNAME` and `DB_PASSWORD`, and fill `SECRET_KEY_BASE`, `TOTP_ENCRYPTION_KEY` and `SECRETS_ENCRYPTION_KEY` with a separate `openssl rand -base64 48` value each. On an existing installation, keep the encryption keys you already have.

2. **Set up and start the app:**

   ```bash
   mix deps.get       # download the Elixir dependencies
   mix ecto.create    # create the database
   mix ecto.migrate   # create the tables
   mix assets.setup   # install the Tailwind and esbuild tools
   mix assets.build   # build the CSS and JavaScript
   mix phx.server     # start the app on port 4000
   ```

   `mix ecto.migrate` applies the public migrations, then the tenant migrations to every business schema. Read the [database guide](docs/database.md) before you migrate an existing installation.

3. **Sign in** at [http://localhost:4000/users/log-in](http://localhost:4000/users/log-in). To seed an account, set `SEED_ADMIN_EMAIL`, `SEED_ADMIN_USERNAME` and `SEED_ADMIN_PASSWORD` (your own, 8–72 characters) in your local `.env`. No password is shared or hard-coded. Sign in with the **email and password**; the username is not used to sign in.

The [setup guide](docs/getting-started.md) covers registration, the seed commands and troubleshooting. See [CONTRIBUTING](CONTRIBUTING.md) before you open a pull request.

## Built with

[![Elixir](https://img.shields.io/badge/Elixir-4B275F?style=for-the-badge&logo=elixir&logoColor=white)](https://elixir-lang.org/)
[![Phoenix](https://img.shields.io/badge/Phoenix_LiveView-FD4F00?style=for-the-badge&logo=phoenixframework&logoColor=white)](https://www.phoenixframework.org/)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-336791?style=for-the-badge&logo=postgresql&logoColor=white)](https://www.postgresql.org/)
[![Tailwind CSS](https://img.shields.io/badge/Tailwind_CSS-06B6D4?style=for-the-badge&logo=tailwindcss&logoColor=white)](https://tailwindcss.com/)
[![Oban](https://img.shields.io/badge/Oban-111827?style=for-the-badge)](https://getoban.pro/)

| | |
| --- | --- |
| **Version** | **v0.1.0**, set by `version` in [`mix.exs`](mix.exs). Bump the version in this file and the [docs index](docs/README.md) with it; `DocsVersionTest` checks they match. |
| **Runtime** | Elixir 1.18.3 / Erlang OTP 27, Phoenix 1.8, LiveView 1.2, PostgreSQL 16, Oban 2.24 |
| **PDF output** | Headless Chromium (or Chrome) on the server |
| **API** | REST under `/api/v1` with scoped API keys. OpenAPI document 1.2.0 in [`docs/openapi.json`](docs/openapi.json) |
| **Backups** | Business JSON backup format 3.0; restore also accepts 2.0 and 2.1 |

**How it works.** Each business keeps its books in its own PostgreSQL schema (`biz_1`, `biz_2`, …), while user accounts, memberships and background jobs share the `public` schema. The web pages and the REST API call the same business logic, so an invoice follows the same rules however it is created. Oban runs scheduled and slow work in the same database, and headless Chromium prints invoices to PDF.

```mermaid
flowchart LR
  user["Browser"] --> app["Phoenix app<br/>LiveView pages + REST API"]
  api["API clients"] --> app
  app --> db[("PostgreSQL<br/>public + biz_1, biz_2, …")]
  app --> jobs["Oban jobs"]
  jobs --> db
  jobs --> ext["IRP e-invoice · NIC e-way bill<br/>Razorpay · SMTP email"]
  app --> pdf["Chromium<br/>invoice PDFs"]
```

## Demo

A short tour: the dashboard, GST invoices, the invoice designer, e-way bills, HSN search, GST deadlines, clients and recurring billing.

<p>
  <img src="docs/assets/Video/QuantumBilling_Tour_1280x720.gif" alt="QuantumBilling tour: the dashboard, the invoice list and its side-panel editor, a GST invoice with its IRN and e-way bill, the invoice designer, e-way bills, HSN search, GST deadlines, clients, recurring billing and the dark theme" width="100%">
</p>

## Screenshots

  <p>
    <a href="docs/assets/screenshots/invoices.png">
      <img
        src="docs/assets/screenshots/invoices.png"
        alt="Invoices: every invoice with its client, dates, total and status, with search, a status filter, an Options menu and an Add New row"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/invoice-editor.png">
      <img
        src="docs/assets/screenshots/invoice-editor.png"
        alt="Invoice editor in a side panel beside the list: invoice type, design, number, dates, place of supply, payment terms and the client"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/invoice.png">
      <img
        src="docs/assets/screenshots/invoice.png"
        alt="Invoice: a GST tax invoice whose banners mark its IRN and e-way bill as demos, not filed with the government"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/designer.png">
      <img
        src="docs/assets/screenshots/designer.png"
        alt="Invoice designer: fonts, spacing, labels, table and page settings, blocks to add, logo, frame, watermark and letterhead, with a live preview"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/e-way-bills.png">
      <img
        src="docs/assets/screenshots/e-way-bills.png"
        alt="E-way bills raised from invoices, with route, value and status; a beaker marks a demo bill"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/clients.png">
      <img
        src="docs/assets/screenshots/clients.png"
        alt="Clients: GSTIN, email, phone, city and state, and the amount outstanding for each client"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/recurring.png">
      <img
        src="docs/assets/screenshots/recurring.png"
        alt="Recurring billing: monthly, quarterly and annual profiles with frequency, next run date, auto-email and status"
        width="100%"
      />
    </a>
  </p>
  <p>
    <a href="docs/assets/screenshots/dashboard-dark.png">
      <img
        src="docs/assets/screenshots/dashboard-dark.png"
        alt="The dashboard in the dark theme, which follows the system setting or the choice in Settings → Preferences"
        width="100%"
      />
    </a>
  </p>

The screenshots show release v0.1.0 with fictional demo data. The IRNs and e-way bill numbers in them are demo results, and nothing was filed.

## Documentation

Explore the [documentation](docs/README.md) to learn about features, setup and operations.

| Guide | Contents |
| --- | --- |
| [Getting started](docs/getting-started.md) | Local setup, migrations, seed account, login, troubleshooting |
| [Business guide](docs/Business.md) | Roles, settings, GST and VAT, custom fields, billing workflows, limits |
| [Configuration](docs/configuration.md) | Environment variables, secrets, email, payments, government portals |
| [Database structure](docs/database.md) | Public and business schemas, tables, money, indexes, migrations |
| [Technical architecture](docs/technical-architecture.md) | Supervision, requests, LiveViews, contexts, jobs, integrations, security |
| [Tech stack](docs/tech-stack.md) | Languages, dependency versions, tools and what each is for |
| [Development](docs/development.md) | Repository map, Mix commands, tests, contribution conventions |
| [Deployment and operations](docs/deployment.md) | Releases, versions, service setup, upgrades, health, jobs, backups |
| [API](docs/api.md) | Keys, scopes, endpoints, errors, idempotency ([OpenAPI](docs/openapi.json)) |
| [Webhooks](docs/webhooks.md) | Event catalogue, signatures, retries, secret rotation |
| [Accessibility](ACCESSIBILITY.md) | WCAG 2.2 AA target, what works, known gaps, how to report a problem |

## Current limits

- **Demo portal results.** IRNs and e-way bills generated without a configured portal are demonstration data and are not filed. Settings → Integrations shows each portal's mode.
- **Bundled reference data.** The HSN data and compliance dates ship with the app, need independent upkeep, and do not prove that a return was filed.
- **No accounting ledgers.** There is no general ledger, purchase ITC, inventory or bank reconciliation, and no partial-payment ledger.
- **Limited VAT.** VAT covers invoicing, rates, credit notes and reports. It has no VAT return filing, no e-invoicing, and no currency conversion.

The [Business guide](docs/Business.md#18-current-implementation-limits) lists every limit.

## Community

Join the QuantumBilling community in the QuantumBilling post in **#find-a-project** on the [Code Social Discord](https://discord.gg/MSTNyRSPYW), and use [GitHub issues](https://github.com/phravins/QuantumBilling/issues) for bug reports and feature requests. We follow a [Code of Conduct](CODE_OF_CONDUCT.md) in all our community channels.

Feel free to ask questions, report bugs, share ideas or request features. We'd love to hear from you!

QuantumBilling is live on Peerlist Launchpad. Have a look, and upvote it if you find it useful.

<p align="center">
  <a href="https://peerlist.io/phravin/project/quantumbilling" target="_blank" rel="noreferrer">
    <img
      src="docs/assets/peerlist-launchpad.png"
      alt="QuantumBilling, open-source GST billing for Indian businesses, live on Peerlist Launchpad"
      width="600"
    />
  </a>
</p>

## Security

If you discover a security vulnerability in QuantumBilling, please report it responsibly instead of opening a public issue. Report it privately through GitHub: on the repository's **Security** tab, choose **Report a vulnerability**. See [Reporting a vulnerability](CONTRIBUTING.md#reporting-a-vulnerability) for what to include.

## Contributing

QuantumBilling is part of **Winter of Code Social 2026**, and first-time contributors are welcome. There are many ways you can contribute:

- Pick a [beginner issue (`level 1`)](https://github.com/phravins/QuantumBilling/issues?q=is%3Aissue+is%3Aopen+label%3A%22level+1%22) or any [open issue](https://github.com/phravins/QuantumBilling/issues). Comment on it to ask for it, and start once it's assigned to you.
- Report [bugs](https://github.com/phravins/QuantumBilling/issues) or suggest features.
- Review the [documentation](docs/README.md) and tell us where it is wrong or incomplete.
- If you change the UI, check it against the [accessibility checklist](ACCESSIBILITY.md#contributor-checklist).

Please read [CONTRIBUTING.md](CONTRIBUTING.md), especially the [Winter of Code Social section](CONTRIBUTING.md#winter-of-code-social-2026) and the [AI policy](CONTRIBUTING.md#ai-policy), before you open a pull request. Run these first:

```bash
mix test
mix precommit   # warnings as errors, drop unused locked deps, format, then the tests
```

### We couldn't have done this without you.

<!-- contributors:start (filled by .github/workflows/contributors.yml; do not edit by hand) -->
<p>
  <a href="https://github.com/phravins" title="phravins"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/164343676&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="phravins"></a>
  <a href="https://github.com/WiseShrestha" title="WiseShrestha"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/84148379&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="WiseShrestha"></a>
  <a href="https://github.com/Trunal2005" title="Trunal2005"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/183263614&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="Trunal2005"></a>
  <a href="https://github.com/priyanshiy1312-ui" title="priyanshiy1312-ui"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/285353667&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="priyanshiy1312-ui"></a>
  <a href="https://github.com/Nandaninaulaa" title="Nandaninaulaa"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/159722679&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="Nandaninaulaa"></a>
  <a href="https://github.com/bhav-17" title="bhav-17"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/81704124&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="bhav-17"></a>
  <a href="https://github.com/jerittajancy08-eng" title="jerittajancy08-eng"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/228553216&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="jerittajancy08-eng"></a>
  <a href="https://github.com/CoderSoham345" title="CoderSoham345"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/184341131&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="CoderSoham345"></a>
  <a href="https://github.com/agenticsymphony-tech" title="agenticsymphony-tech"><img src="https://images.weserv.nl/?url=avatars.githubusercontent.com/u/326739730&w=128&h=128&fit=cover&mask=circle&maxage=7d" width="64" height="64" alt="agenticsymphony-tech"></a>
</p>
<!-- contributors:end -->

## License

This project is licensed under the [MIT License](LICENSE). Copyright (c) 2026 phravins.

---

<p align="center">
  <a href="https://osworks.in"><img src="docs/assets/osworks-mark.svg" alt="OSWORKS" width="56"></a>
</p>

<p align="center">
  QuantumBilling is a community driven project under <a href="https://osworks.in"><strong>OSWORKS</strong></a>.<br>
  <a href="https://osworks.in">osworks.in</a>
</p>
