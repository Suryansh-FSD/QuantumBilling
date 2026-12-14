# Database structure and data lifecycle

QuantumBilling uses PostgreSQL through `QuantumBilling.Repo` and Ecto. This document describes the schema defined by the checked-in migrations and schema modules, including the business-schema migration added on 15 October 2026. It describes source code, not a verified inventory of a particular deployed database.

Related guides: [application architecture](technical-architecture.md), [business workflows](Business.md), [setup and migrations](getting-started.md), [configuration](configuration.md), and [deployment](deployment.md).

## 1. Database layout and ownership

One PostgreSQL database holds shared account data in `public` and separate business records in schemas named `biz_1`, `biz_2`, and so on. A schema is a namespace inside the same database; it is not a separate database or a separate PostgreSQL login.

| Location | Tables | Ownership |
| --- | --- | --- |
| `public` | `users`, `users_tokens`, `sign_in_requests` | An account and its sign-in state are shared across businesses. |
| `public` | `businesses`, `memberships`, `invitations` | Defines each business and who may access it. Roles belong to a membership. |
| `public` | `installation_settings` | Sign-in policy for the whole installation. |
| `public` | `api_keys`, `api_idempotency_keys` | External API keys (each names its business) and replayable write responses. Shared because a request finds its key before it knows its business. |
| `public` | `rate_limits` | Rate-limit counters shared by every server (UNLOGGED). |
| `public` | `oban_jobs`, `oban_peers` | Shared background-job storage and leader coordination. |
| `public` | `schema_migrations` | Ecto's record of shared/public migrations. |
| Each `biz_N` | `organization_settings`, `clients`, `invoices`, `invoice_items`, `credit_notes`, `e_way_bills`, `e_way_bill_part_b_updates`, `e_way_bill_extensions`, `recurring_profiles`, `invoice_templates`, `design_assets`, `notifications`, `email_deliveries`, `audit_logs`, `webhook_events`, `webhook_endpoints`, `webhook_deliveries`, `compliance_tasks`, `compliance_filings`, `calendar_connections`, `calendar_event_links` | The selected business's operational data. |
| Each `biz_N` | `schema_migrations` | Ecto's record of tenant migrations for that schema. |

Business tables do not carry a `business_id` column. Their schema establishes ownership. Consequently, invoice ID `42` in `biz_1` and invoice ID `42` in `biz_2` are different invoices. Invoice numbers, GSTIN uniqueness, public invoice tokens, and webhook event uniqueness are enforced within each business schema.

This separation is implemented by application query prefixes. PostgreSQL row-level security and separate database roles per business are not defined by these migrations. Access to the database with the application's database credentials can reach every business schema.

### Selecting a business in Elixir

The shared schema modules declare `@schema_prefix "public"`. Business schema modules leave their prefix unset. `Repo.put_business/1` stores the selected business in the current BEAM process, and `Repo.prepare_query/3` applies its schema to Ecto queries. Repository write wrappers apply the selected prefix to new business records. Loaded records already retain their schema prefix.

```elixir
alias QuantumBilling.{Businesses, Clients, Repo}

business = Businesses.get!(1)

Repo.with_business(business, fn ->
  Clients.list_clients()
end)
```

`Repo.with_business/2` restores the previous process selection after the callback. A new process does not automatically inherit this state. Requests, connected LiveViews, tasks, and workers must establish their own business selection. Without a selection, an unprefixed business-table query raises `QuantumBilling.Repo.NoBusinessError`. An explicitly supplied Ecto prefix takes precedence.

Raw `Repo.query!/2` SQL is not rewritten by `prepare_query/3`; raw SQL must qualify business tables and sequences with the correct, validated schema. A process-local selection is not an authorization check: membership must also be checked before selecting a business.

**Where the selection comes from:** the browser pipeline selects a business from the session and the user's active memberships; authenticated business routes and LiveView mounts require a selection. Event topics include the business schema. Public invoice/PDF routes and the Razorpay callback resolve their target business from the URL slug. Oban jobs carry `"business_id"` in their arguments and run inside that business; cron sweeps queue one job per active business. Migrations run with their own prefix: public migrations in `public`, tenant migrations in each `biz_N`. See the [architecture guide](technical-architecture.md#multi-business-model) for each entry point.

### Business identity on public links and callbacks

| Route | Business resolution |
| --- | --- |
| `/p/:slug/:token` and `/p/:slug/:token/pdf` | `Businesses.from_link(slug)` looks up the active business by slug, then the portal/PDF handler selects that business before looking up the invoice token. |
| Legacy `/pay/:token` and `/pay/:token/pdf` | With no slug, `Businesses.from_link(nil)` selects business ID 1, retaining access to links issued before the schema split. |
| `/api/webhooks/razorpay/:slug` | Resolves the active business by slug and selects it before claiming the event and reconciling an invoice. |
| Legacy `/api/webhooks/razorpay` | Selects business ID 1 for existing provider configurations. |

The slug selects the data namespace; it is not a credential. Public invoice access still requires the bearer token, and incoming Razorpay events still require a valid signature over the raw request body. Callback signatures are verified with that business's `organization_settings.razorpay_webhook_secret` (business 1 alone falls back to the installation's `RAZORPAY_WEBHOOK_SECRET` while it has none). `organization_settings.webhook_secret` is the business's **outgoing** webhook signing secret. Named public links exclude archived businesses; the legacy no-slug resolver calls the default-business lookup directly.

The endpoint clears any previous process business before dispatching each HTTP request and restores the prior state before sending its response. Public LiveViews retain their explicitly selected business for payment events and PubSub updates.

Sources: [Repo](../lib/quantum_billing/repo.ex), [Businesses](../lib/quantum_billing/businesses.ex), [business schema](../lib/quantum_billing/businesses/business.ex), [membership schema](../lib/quantum_billing/businesses/membership.ex), [business authentication hooks](../lib/quantum_billing_web/user_auth.ex), [router](../lib/quantum_billing_web/router.ex), [events](../lib/quantum_billing/events.ex), [public portal](../lib/quantum_billing_web/live/public_invoice_live.ex), [PDF controller](../lib/quantum_billing_web/controllers/invoice_pdf_controller.ex), [Razorpay callback](../lib/quantum_billing_web/controllers/payment_webhook_controller.ex), [endpoint process reset](../lib/quantum_billing_web/endpoint.ex).

## 2. Type and naming conventions

Unless a table says otherwise:

- `id` is a `bigint` primary key backed by a PostgreSQL sequence.
- `inserted_at` and `updated_at` are required `timestamp(0) without time zone` columns. Ecto's `:utc_datetime` type treats these as UTC. `audit_logs`, `users_tokens`, and migration tracking do not have `updated_at`.
- `string` means PostgreSQL `varchar(255)`; longer narrative fields are `text`.
- Foreign keys are `bigint`. Optional foreign keys may be `NULL`.
- A listed default is a database default. Ecto defaults and changeset validations may be stricter or different.
- Status/type values described below are application validations unless a database check constraint is explicitly listed.

### Money and quantities

Money is stored as integer **minor units** of the record's currency, using `bigint`, rather than floating-point amounts. For INR that is paise: ₹1,250.50 is stored as `125050` and ₹11,800 as `1180000`. AED is stored in fils and GBP in pence the same way. Every supported currency (INR, AED, SAR, QAR, GBP, EUR and USD) has two decimals, so 100 minor units always make one whole unit. Columns and code still say "paise"; read that as "minor units" for a non-INR invoice.

| Money owner | Columns in minor units |
| --- | --- |
| `clients` | `credit_limit`, `opening_balance`, `outstanding` |
| `invoice_items` | `rate`, `amount` |
| `invoices` | `taxable_value`, `cgst_amount`, `sgst_amount`, `igst_amount`, `cess_amount`, `vat_amount`, `round_off`, `grand_total` |
| `credit_notes` | `subtotal`, `tax_total`, `grand_total` |
| `organization_settings` | `ewb_threshold_value` |

`QuantumBilling.Money.Paise` reads amounts typed in whole units and casts them to minor units. Its database load/dump operations use integers directly. Calculated totals use ordinary integer Ecto fields so they are not multiplied by 100 again. Import code must distinguish typed amounts from already stored minor units. A custom field of type `money` also stores minor units, inside the record's `custom_fields` JSON.

`invoice_items.quantity` and `invoices.total_quantity` use `numeric(15,3)`, supporting three decimal places. Under GST, `tax_rate` is an integer percentage slab. Under VAT, the line's rate is `tax_rate_bp` in **basis points** (750 is 7.5%) and `tax_rate` is 0. `exchange_rate` is PostgreSQL `numeric` and is not a money column.

Line amounts and tax round half-up to one minor unit. Intra-state GST works out each line's CGST and SGST separately at half its rate, so they are always equal; `invoices.cgst_amount` and `sgst_amount` are the sums over the lines. VAT is worked out once per rate group, on that group's taxable total, and each group is stored as a row of `invoices.tax_breakdown`. The grand total rounds half-up to a whole unit only when the invoice's `round_to_whole_units` is true; `round_off` stores the signed difference and is 0 otherwise. Totals are stored on the invoice when saved, preserving the amounts billed at that time. Saving an invoice beyond Draft again keeps them unless a line or a field they are worked out from changes (`tax_regime`, `place_of_supply`, `company_state`, `reverse_charge`, `prices_include_tax`, `round_to_whole_units`, `currency`).

Sources: [money rules](../lib/quantum_billing/money.ex), [Paise Ecto type](../lib/quantum_billing/money/paise.ex), [currencies](../lib/quantum_billing/currency.ex), [tax engine](../lib/quantum_billing/tax.ex), [money migration](../priv/repo/migrations/20261015112509_convert_money_to_paise.exs), [invoice calculations](../lib/quantum_billing/invoices/invoice.ex).

## 3. Shared tables in `public`

### `users`

A sign-in identity, separate from any business role.

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `email` | `citext` | Required; unique | Case-insensitive email identity. |
| `username` | `citext` | Nullable; unique | Required by current registration changesets; nullable for older accounts. |
| `hashed_password` | `varchar(255)` | Nullable | PBKDF2 password hash; the plain password is virtual and is not a database column. |
| `confirmed_at` | timestamp | Nullable | Email confirmation time. |
| `full_name`, `phone`, `designation` | `varchar(255)` | Nullable | Account display information. |
| `bio` | `text` | Nullable | Short About text from onboarding and the profile; at most 500 characters in the changeset. |
| `onboarded_at` | timestamp | Nullable | Set by `Accounts.complete_onboarding/1` when the first-sign-in screens are finished or skipped. While `NULL`, sign-in and workspace pages send the user to `/onboarding`. Never cast from a form. |
| `banner_seed` | `bigint` | Nullable | Seed for the generated profile landscape; `NULL` uses the user ID. |
| `totp_secret` | `bytea` | Nullable | Encrypted TOTP enrolment secret. |
| `totp_confirmed_at` | timestamp | Nullable | A completed enrolment enables two-factor authentication. |
| `totp_last_used_at` | timestamp | Nullable | TOTP replay protection. |
| `recovery_codes` | `varchar(255)[]` | Required; `[]` | One-way hashed, single-use recovery codes. |

Unique B-tree indexes cover `email` and `username`. The historical `users.role` column is removed by the business-schema migration. The current database role is `memberships.role` for a particular business.

### `users_tokens`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `user_id` | `bigint` FK → `public.users.id` | Required | Deleting the user cascades to their tokens. |
| `token` | `bytea` | Required | Session token or hash of an emailed token, depending on context. |
| `context` | `varchar(255)` | Required | Token purpose, such as `session`, confirmation, login, or password reset. |
| `sent_to` | `varchar(255)` | Nullable | Email address the token was issued to. |
| `authenticated_at` | timestamp | Nullable | Original authentication time. |
| `device_id` | `varchar(255)` | Nullable | Session tokens only: the browser's `_quantum_billing_device` cookie value, so reissued tokens from one browser are known as one device. |
| `user_agent`, `ip_address` | `varchar(255)` | Nullable | Session tokens only: where the session was started. |
| `last_seen_at` | timestamp | Nullable | Session tokens only: last use, written at most once a minute. |

There is an index on `user_id`, one on `(user_id, context)`, and a unique index on `(context, token)`. This table has `inserted_at` only. Session tokens are stored as generated random bytes; email tokens are stored as SHA-256 hashes. Do not describe every row as a hashed token.

Expiry is enforced by application queries, not by a PostgreSQL TTL: session 14 days, magic link 15 minutes, confirmation/change-email 7 days, and password reset 4 hours. The installation idle timeout is a separate policy.

Under "One device at a time", a session ended so the account could sign in elsewhere is moved to the context `session_replaced`. It no longer signs anyone in; it is kept only so that browser can be told why it was signed out.

### `sign_in_requests`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `user_id` | `bigint` FK → `public.users.id` | Required | Deleting the user cascades to their requests. |
| `token` | `bytea` | Required; unique | SHA-256 of the random token held in the waiting browser's session. |
| `device_id`, `user_agent`, `ip_address` | `varchar(255)` | Nullable | The waiting browser, shown to the signed-in device. |
| `status` | `varchar(255)` | Required; `pending` | `pending`, `approved`, `denied`, or `cancelled`. |
| `expires_at` | timestamp | Required | Two minutes to answer; once approved, two minutes to finish signing in. |

Only used under "One device at a time". An index covers `(user_id, status)`. An allowed request is deleted when used; rows untouched for a day are deleted when the user's next request is made.

### `businesses`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `name` | `varchar(255)` | Required | Business display name. |
| `slug` | `varchar(255)` | Required; unique | Stable external identifier; generated from the name. |
| `schema` | `varchar(255)` | Required; unique | Business schema, such as `biz_1`. |
| `archived_at` | timestamp | Nullable | Archives the business without deleting its books. |

`businesses_schema_valid` permits only schema names matching `^biz_[0-9]+$`. Creation allocates a numeric business ID and uses `biz_<id>`. The application does not reuse an archived business's slug. Active-business lookups exclude archived rows, while migration sweeps include them.

### `memberships`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `user_id` | `bigint` FK → `public.users.id` | Required | Account that belongs to the business. |
| `business_id` | `bigint` FK → `public.businesses.id` | Required | Business being accessed. |
| `role` | `varchar(255)` | Required; `staff` | `owner` or `staff`. |

Unique `(user_id, business_id)` prevents duplicate memberships. An additional index covers `business_id`. Both foreign keys cascade on deletion. `memberships_role_valid` restricts roles to `owner` and `staff`. One account can own one business and be staff in another.

### `invitations`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `email` | `varchar(255)` | Required | Invitee address, normalized to lowercase by the application. |
| `token` | `bytea` | Required; unique | SHA-256 hash of a random invitation token. |
| `role` | `varchar(255)` | Required; `staff` | Membership role to grant. |
| `invited_by_id` | `bigint` FK → `public.users.id` | Nullable | Set to `NULL` when the inviter is deleted. |
| `business_id` | `bigint` FK → `public.businesses.id` | Required | Cascades when the business row is deleted. |
| `accepted_at` | timestamp | Nullable | `NULL` means not accepted. |
| `expires_at` | timestamp | Required | Application-generated expiry, currently seven days. |

Indexes cover `token` (unique), `email`, and `business_id`. The partial unique index `invitations_pending_email_unique` covers `(business_id, email)` where `accepted_at IS NULL`, allowing the same email to be invited to different businesses. The predicate does not exclude expired invitations; replacement/re-invitation logic must handle those rows. `invitations_role_valid` permits `owner` and `staff`.

### `installation_settings`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `allowed_ips` | `varchar(255)` | Nullable | Installation-wide IP allowlist. |
| `session_timeout_minutes` | `integer` | Required; `60` | Idle timeout policy. |
| `enforce_2fa` | `boolean` | Required; `false` | Installation-wide mandatory 2FA policy. |
| `single_session` | `boolean` | Required; `false` | "One device at a time": a new sign-in must be allowed from the device already signed in. |
| `singleton` | `boolean` | Required; `true` | Identifies the single policy row. |

A unique index on `singleton` plus `CHECK (singleton)` allows at most one row, and `installation_settings_timeout_positive` requires a positive timeout. An empty table is permitted; the context returns in-memory defaults until settings are saved. Sign-in policy is shared because it applies before a user chooses a business.

### `api_keys`

| Columns | SQL type | Required/default | Meaning |
| --- | --- | --- | --- |
| `business_id` | `bigint` FK → `businesses` | Required | The one business the key reaches. |
| `name` | `varchar(255)` | Required | The owner's label for the integration. |
| `prefix` | `varchar(255)` | Required; unique | First characters of the key, for telling keys apart. |
| `hashed_key` | `bytea` | Required; unique | SHA-256 of the key; the key itself is never stored. |
| `scopes` | `varchar[]` | Required; `{}` | Granted scopes. |
| `created_by_id` | `bigint` FK → `users` | Nullable; delete sets `NULL` | The owner who issued it. |
| `last_used_at`, `last_used_ip` | timestamp, `varchar` | Nullable | Written at most once a minute. |
| `expires_at`, `revoked_at` | timestamps | Nullable | Either makes the key unusable. |

### `api_idempotency_keys`

One row per `(api_key_id, key)` (unique): the request's SHA-256, then the response `status` and `response_body` once it finishes (`status` is `NULL` while it runs). Rows older than a day are ignored and pruned by the daily sweep. Deleted with their key.

### `rate_limits`

`key` (`bytea` primary key: SHA-256 of the limiter key, which holds IPs and emails), `count`, `reset_at`. UNLOGGED: counters are worthless after a crash and rewritten constantly. Expired rows are swept every minute.

Sources: [account schema](../lib/quantum_billing/accounts/user.ex), [token schema and expiry rules](../lib/quantum_billing/accounts/user_token.ex), [invitation schema](../lib/quantum_billing/accounts/invitation.ex), [installation settings](../lib/quantum_billing/installation_settings.ex), [sign-in request schema](../lib/quantum_billing/accounts/sign_in_request.ex), [one-device migration](../priv/repo/migrations/20261120071133_add_single_session_sign_in.exs), [authentication migrations](../priv/repo/migrations/20260725171317_create_users_auth_tables.exs), [business-schema migration](../priv/repo/migrations/20261015115410_move_business_tables_into_their_own_schema.exs).

## 4. Operational tables in each `biz_N`

The definitions below come from the [tenant baseline migration](../priv/repo/tenant_migrations/20261015115500_tenant_baseline.exs) and current Ecto schemas. Every business has its own primary-key sequences and indexes for these tables.

### `organization_settings`

Application-managed business configuration. A unique index on `singleton` is used to maintain one normal settings row per business. Unlike `installation_settings`, this table has no check requiring `singleton = true`; the application creates the canonical row with `true`.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `company_name`, `trade_name`, `phone`, `email`, `gstin`, `pan`, `state`, `city`, `pincode` | `varchar(255)` | Nullable |
| `address` | `text` | Nullable |
| `currency` | `varchar(255)` | Required; `INR` in SQL |
| `financial_year` | `varchar(255)` | Nullable |
| `timezone` | `varchar(255)` | Required; `Asia/Kolkata` |
| `date_format` | `varchar(255)` | Required; `DD MMM YYYY` |
| `invoice_prefix` | `varchar(255)` | Required; `INV`. May contain the date tokens `{FY}`, `{FYYY}`, `{YY}` and `{MM}`, but can't start with `{MM}` |
| `invoice_next_number` | `integer` | Required; `1`. Matches the series' `all` counter in `document_counters`. A prefix with `{FY}` or `{FYYY}` uses that year's counter, not this field |
| `invoice_number_padding` | `integer` | Required; `4`. Credit and debit notes use it too |
| `credit_note_prefix`, `debit_note_prefix` | `varchar(255)` | Required; `CN`, `DN`. Same tokens as the invoice prefix |
| `credit_note_next_number`, `debit_note_next_number` | `integer` | Required; `1`. As `invoice_next_number` |
| `quotation_prefix` | `varchar(255)` | Required; `QT`. Same tokens as the invoice prefix. Quotations use the invoice padding too |
| `quotation_next_number` | `integer` | Required; `1`. As `invoice_next_number` |
| `quotation_validity_days` | `integer` | Required; `30`. 1 to 365 (`organization_settings_quotation_validity_valid`). The new-quotation form's default Valid Until |
| `invoice_due_days` | `integer` | Required; `30` |
| `invoice_terms` | `text` | Nullable |
| `ewb_transport_mode` | `varchar(255)` | Required; `Road` |
| `ewb_transporter_id` | `varchar(255)` | Nullable |
| `ewb_threshold_value` | `bigint` paise | Required; `5000000` (₹50,000) |
| `ewb_auto_generate` | `boolean` | Required; `false` |
| `default_gst_rate` | `integer` | Required; `18` |
| `cess_enabled`, `composition_scheme`, `tds_enabled` | `boolean` | Required; `false` |
| `tax_regime` | `varchar(255)` | Required; `gst`. `gst` or `vat` |
| `vat_number`, `vat_country` | `varchar(255)` | Nullable; required by the changeset under VAT. `vat_country` is ISO-2 and the number is checked against that country's format |
| `prices_include_tax` | `boolean` | Required; `false`. VAT only: typed rates include VAT |
| `round_to_whole_units` | `boolean` | Nullable. `NULL` means the regime's default: rounded for GST, exact for VAT |
| `notify_invoice_created`, `notify_ewb_generated`, `notify_filing_reminders` | `boolean` | Required; `true` |
| `reminder_lead_days` | `integer` | Required; `7` |
| `language` | `varchar(255)` | Required; `en` |
| `rows_per_page` | `integer` | Required; `10` |
| `doc_logo_path` | `varchar(255)` | Nullable; uploaded asset reference |
| `smtp_host`, `smtp_username`, `smtp_from_email`, `smtp_from_name` | `varchar(255)` | Nullable |
| `smtp_port` | `integer` | Nullable; `587` |
| `smtp_ssl` | `boolean` | Nullable; `false` |
| `smtp_password` | `bytea` | Nullable; encrypted |
| `razorpay_key_id`, `irp_username`, `irp_client_id`, `webhook_url` | `varchar(255)` | Nullable |
| `razorpay_key_secret`, `razorpay_webhook_secret`, `irp_password`, `webhook_secret` | `bytea` | Nullable; encrypted |
| `upi_vpa`, `upi_payee_name` | `varchar(255)` | Nullable |
| `bank_account_name`, `bank_name`, `bank_account_number`, `bank_ifsc`, `bank_branch` | `varchar(255)` | Nullable; printed by an invoice design's Payment details block. The changeset strips spaces from the account number and upper-cases and checks the IFSC format. |
| `audit_retention_days` | `integer` | Nullable; `90` |
| `singleton` | `boolean` | Required; `true`; unique |

`organization_settings_numbering_valid` requires `invoice_next_number`, `credit_note_next_number`, `debit_note_next_number` and `quotation_next_number` to be greater than 0, and padding between 0 and 11. The 16-character GST limit on a whole number is checked by the settings changeset, not in SQL. `organization_settings_security_valid` requires `audit_retention_days` to be null or positive. The sign-in rules (`allowed_ips`, `session_timeout_minutes`, `enforce_2fa`) are not business columns: the schema-transfer migration copied business 1's values to `public.installation_settings`, and the tenant migration `20261015121215_drop_installation_rules_from_business_settings` removed them from every business schema. `Organization` keeps them as virtual fields; `Settings.with_installation_rules/1` fills them in for the Security form, and saving that section writes them to `InstallationSettings` in the same transaction as the business's audit retention. The browser security plug reads that shared table. Audit retention remains specific to each business.

Database and Ecto defaults are not interchangeable: for example, the organization Ecto schema stores a human-readable currency label such as `AED (د.إ) - UAE Dirham` while the SQL default is `INR`; `Currency.code_from_label/1` reads the code back. Normal writes pass through the application's settings changesets.

The regime is a business setting, but every invoice and credit note keeps its own `tax_regime`, so switching between GST and VAT never changes an issued document. Under VAT the India GST features (IRP e-invoice, e-way bills, GSTR-1, the HSN finder and the GST filing calendar) are hidden and refused; their tables and columns stay as they are.

Source: [organization schema and validation sections](../lib/quantum_billing/settings/organization.ex), [settings context](../lib/quantum_billing/settings.ex).

### `document_counters`

The next number of each numbering series, per period.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `series` | `varchar(255)` | Required. `invoice`, `credit`, `debit` or `quotation` (`document_counters_series`) |
| `period_key` | `varchar(255)` | Required. `all` for a prefix without `{FY}` or `{FYYY}`; otherwise the document date's financial year, such as `2026-27` |
| `next_number` | `bigint` | Required; `1`. Greater than 0 (`document_counters_positive_next_number`) |

`(series, period_key)` is unique. The tenant migration `20261210041025_create_document_counters` seeded each series' `all` row from `organization_settings`. A financial-year row starts at 1 when the first document dated in that year is numbered, so a backdated document continues its own year's series. An `all` row missing at issue time starts from the organization field, and each issue writes the advanced number to both.

Saving the Settings invoice panel writes a series' Next number to its `all` row and organization field for a fixed prefix, or to the current financial year's row for a financial-year prefix. The panel shows that row's number, so the field it edits is the number the next document dated this year gets. A prefix switched between the two kinds takes the number the preview showed. Renaming a prefix without changing its kind or the Next number leaves the counters as they are.

Source: [counter schema and allocation](../lib/quantum_billing/settings/document_counter.ex), [migration](../priv/repo/tenant_migrations/20261210041025_create_document_counters.exs).

### `clients`

Business customers/parties with GST identity, contact details, billing/shipping addresses, and credit terms.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `client_type`, `name` | `varchar(255)` | Required |
| `display_name`, `gstin`, `pan`, `legal_name`, `business_type`, `category` | `varchar(255)` | Nullable |
| `phone_country_code` | `varchar(255)` | Required; `+91` |
| `phone`, `email` | `varchar(255)` | Nullable |
| `billing_line1`, `billing_line2`, `billing_city`, `billing_state`, `billing_pin` | `varchar(255)` | Nullable |
| `shipping_same_as_billing` | `boolean` | Required; `true` |
| `shipping_line1`, `shipping_line2`, `shipping_city`, `shipping_state`, `shipping_pin` | `varchar(255)` | Nullable |
| `credit_limit`, `opening_balance`, `outstanding` | `bigint` paise | Required; `0` |
| `payment_terms_days` | `integer` | Required; `30` |
| `notes` | `text` | Nullable |
| `status` | `varchar(255)` | Required; `Active` |
| `tax_number` | `varchar(255)` | Nullable; the client's VAT number or TRN under VAT |
| `country` | `varchar(255)` | Required; `IN`; ISO-2 |
| `custom_fields` | `jsonb` | Required; `{}`; see [`field_definitions`](#field_definitions) |
| `deleted_at` | timestamp | Nullable; Bin marker |

Application client types are Registered Business, Composition Scheme, SEZ Unit, Unregistered, Overseas, and Consumer; statuses are Active, Inactive, and Blocked. Under GST, changesets validate GSTIN/PAN/state consistency where applicable. Under VAT they skip those checks and validate `tax_number` against the client's `country` instead (spaces and dashes removed, upper-cased). These are application rules, not SQL enum/check constraints.

The partial unique `clients_gstin_unique` index covers non-null GSTINs only when `deleted_at IS NULL`. B-tree indexes cover `name`, `email`, and `status`; GIN trigram indexes cover substring searches on `name`, `gstin`, and `email`. `clients_custom_fields_index` is a GIN `jsonb_path_ops` index on `custom_fields` for the list filters, which match with `@>`. A partial `deleted_at` index supports the Bin.

**Balance source:** `clients.outstanding` is a historical storage column, not a maintained receivables ledger. The clients context computes displayed outstanding from kept invoices not Paid/Cancelled, minus non-cancelled credit notes and plus debit notes, floored at zero. It writes the computed value into the returned struct for display. Direct SQL reporting should reproduce that rule rather than summing the stored client column.

Source: [client schema](../lib/quantum_billing/clients/client.ex), [computed client balances](../lib/quantum_billing/clients.ex), [invoice balance query](../lib/quantum_billing/invoices.ex).

### `invoices`

A saved invoice contains both relationships and snapshots. Editing a customer's address or the issuing business later does not automatically rewrite the invoice's stored party details.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `invoice_number` | `varchar(255)` | Required; unique |
| `numbering_period` | `varchar(255)` | Nullable. The `document_counters` period the number came from: `all` or a financial year such as `2026-27`. Null on invoices numbered before counters existed |
| `invoice_type` | `varchar(255)` | Required; `Tax Invoice` |
| `invoice_date` | `date` | Required |
| `due_date` | `date` | Nullable |
| `payment_terms` | `varchar(255)` | Nullable |
| `place_of_supply` | `varchar(255)` | Nullable in SQL; the changeset requires it for GST invoices only |
| `client_id` | `bigint` FK → same-schema `clients.id` | Nullable; delete sets `NULL` |
| `client_name` | `varchar(255)` | Required; snapshotted |
| `client_gstin`, `client_pan`, `client_email`, `client_state`, `client_city`, `client_pincode` | `varchar(255)` | Nullable; snapshotted |
| `client_billing_address` | `text` | Nullable; snapshotted |
| `company_name`, `company_gstin`, `company_state` | `varchar(255)` | Nullable; snapshotted |
| `company_address` | `text` | Nullable; snapshotted |
| `remarks`, `terms` | `text` | Nullable |
| `total_items` | `integer` | Required; `0` |
| `total_quantity` | `numeric(15,3)` | Required; `0` |
| `taxable_value`, `cgst_amount`, `sgst_amount`, `igst_amount`, `cess_amount`, `vat_amount`, `round_off`, `grand_total` | `bigint` minor units | Required; `0` |
| `tax_regime` | `varchar(255)` | Required; `gst`. Snapshot of the business regime when the invoice was raised |
| `tax_breakdown` | `jsonb` | Required; `[]`. VAT only: one `{name, category, rate_bp, taxable, tax}` row per rate group, amounts in minor units |
| `company_tax_number`, `client_tax_number` | `varchar(255)` | Nullable; VAT numbers, snapshotted |
| `reverse_charge` | `boolean` | Required; `false`. The recipient pays the tax, so none is charged. VAT: every line is charged at 0%. GST: the GST goes to the `rc_*` columns and the client must have a GSTIN |
| `rc_cgst_amount`, `rc_sgst_amount`, `rc_igst_amount`, `rc_cess_amount` | `bigint` minor units | Required; `0`. GST reverse charge only: the tax the recipient pays. `cgst_amount`…`cess_amount` are then 0 and `grand_total` is `taxable_value` + `round_off`. Added by tenant migration `20261125173748_add_gst_reverse_charge_tax`; existing rows got 0 |
| `prices_include_tax`, `round_to_whole_units` | `boolean` | Required; `false` and `true`. Snapshots of the business settings |
| `custom_fields` | `jsonb` | Required; `{}`; see [`field_definitions`](#field_definitions) |
| `status` | `varchar(255)` | Required; `Draft` |
| `template_id` | `bigint` FK → same-schema `invoice_templates.id` | Nullable; delete sets `NULL` |
| `layout_xml` | `text` | Nullable; frozen layout structure at issue |
| `irn`, `ack_number` | `varchar(255)` | Nullable; government registration details |
| `ack_date` | timestamp | Nullable |
| `signed_qr_code`, `signed_invoice` | `text` | Nullable; government response artifacts |
| `currency` | `varchar(255)` | Nullable; `INR` |
| `exchange_rate` | `numeric` | Nullable; `1.0` |
| `export_type` | `varchar(255)` | Nullable; `DOMESTIC` |
| `lut_number` | `varchar(255)` | Nullable |
| `razorpay_payment_link_id`, `razorpay_payment_url`, `razorpay_payment_id` | `varchar(255)` | Nullable; payment references |
| `razorpay_payment_link_amount`, `settled_amount` | `bigint` minor units | Nullable. The first records the balance sent when a link was created. The second records the balance at settlement. A missing snapshot uses the original invoice total. |
| `public_token` | `varchar(255)` | Nullable in SQL; unique |
| `deleted_at` | timestamp | Nullable; Bin marker |
| `quotation_id` | `bigint` FK → same-schema `quotations.id` | Nullable; unique; delete sets `NULL`. The quotation this invoice was converted from. Set only by the conversion, never from params |

Application statuses are Draft, Pending E-Invoice, E-Invoice Generated, E-Invoice Failed, Paid, and Cancelled. Application invoice types are Tax Invoice, Bill of Supply, Export Invoice, Credit Note, and Debit Note. The separate `credit_notes` table holds adjustment-note records; it is not merely an alias for the invoice type field.

`invoices_totals_non_negative` checks the taxable value, tax components, grand total, total item count, and total quantity. `round_off` is deliberately excluded because it can be negative. The application requires a line item and rejects a due date before the invoice date; those rules are not database checks.

Invoice number allocation locks the business's organization row using `FOR UPDATE`, takes the number from the invoice series' `document_counters` row for the invoice date's period, inserts the invoice, and advances that row in the same Ecto transaction, along with `invoice_next_number` when the period is `all`. A failed insert rolls the number back. An invoice numbered in a financial year can't have its date moved to another one. A Draft also consumes a number. Binning or cancelling never returns a number to the series. The unique invoice-number index is the final duplicate backstop.

The changeset generates `public_token` from 24 cryptographically random bytes with an `inv_` prefix. It is stored as a usable bearer token, not hashed or encrypted; anyone with a public invoice URL can access that invoice's public page. SQL nullability preserves compatibility, while normal changeset writes fill a missing token.

Indexes:

- Unique B-tree indexes: `invoice_number`, `public_token`, `quotation_id` (so a quotation converts only once; NULLs never clash), and non-null `irn` (`invoices_irn_unique`).
- B-tree lookups: `client_id`, `template_id`, `invoice_date`, `inserted_at`, `status`, `(status, invoice_date)`, `client_name`, `client_gstin`, `irn`, `razorpay_payment_link_id`, `razorpay_payment_id`.
- GIN trigram search: `invoice_number`, `client_name`, `client_gstin`.
- GIN `jsonb_path_ops`: `custom_fields` (`invoices_custom_fields_index`), for the list filters.
- Partial list-sort indexes where `deleted_at IS NULL`: `(grand_total, id)`, `(due_date, id)`, `(status, id)`.
- Partial Bin index: `deleted_at` where it is not null.

Source: [invoice schema](../lib/quantum_billing/invoices/invoice.ex), [numbering and invoice context](../lib/quantum_billing/invoices.ex), [sort-index migration](../priv/repo/migrations/20261015110034_add_invoice_sort_indexes.exs).

### `invoice_items`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `invoice_id` | `bigint` FK → same-schema `invoices.id` | Required; delete cascades |
| `description` | `varchar(255)` | Required |
| `hsn_sac` | `varchar(255)` | Nullable |
| `quantity` | `numeric(15,3)` | Required; `1` |
| `unit` | `varchar(255)` | Required; `Nos` |
| `rate`, `amount` | `bigint` minor units | Required; `0` |
| `tax_rate` | `integer` percentage | Required; `18`. The GST slab; `0` on a VAT line |
| `tax_rate_id` | `bigint` FK → same-schema `tax_rates.id` | Nullable; delete sets `NULL`. VAT only |
| `tax_rate_bp`, `tax_category`, `tax_name` | `integer`, `varchar(255)`, `varchar(255)` | Nullable. VAT only: snapshots of the rate when the line was saved |
| `position` | `integer` | Required; `0`; line ordering |
| `custom_fields` | `jsonb` | Required; `{}`; line-level custom fields |

`invoice_id` and `tax_rate_id` are indexed. Database checks require `quantity > 0`, `rate >= 0`, and `amount >= 0`. The application calculates `amount` from quantity × rate rather than trusting a submitted amount. Unit choices and GST slabs are validated in Elixir. On a VAT line, `tax_rate_id` must name an active rate; the snapshot columns are copied from it and are what the totals use, so editing or archiving a rate later never changes an issued invoice.

Source: [invoice item schema](../lib/quantum_billing/invoices/invoice_item.ex).

### `quotations`

Estimates sent before invoicing. A quotation carries the same client and company snapshots, tax context and totals as an invoice, so its lines are calculated by the invoice code, but it is never read by a report, return export or dashboard figure.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `number` | `varchar(255)` | Required; unique. From the business's quotation series |
| `numbering_period` | `varchar(255)` | Nullable. The `document_counters` period the number came from: `all` or a financial year such as `2026-27`. Null on quotations numbered before counters existed |
| `quotation_date`, `valid_until` | `date` | Required |
| `status` | `varchar(255)` | Required; `Draft`. Draft, Sent, Accepted or Declined |
| `place_of_supply` | `varchar(255)` | Nullable in SQL; the changeset requires it under GST |
| `currency` | `varchar(255)` | Required; `INR` |
| `client_id` | `bigint` FK → same-schema `clients.id` | Nullable; delete sets `NULL` |
| `client_name` | `varchar(255)` | Required; snapshotted |
| `client_gstin`, `client_pan`, `client_email`, `client_state`, `client_city`, `client_pincode`, `client_tax_number` | `varchar(255)` | Nullable; snapshotted |
| `client_billing_address` | `text` | Nullable; snapshotted |
| `company_name`, `company_gstin`, `company_state`, `company_tax_number` | `varchar(255)` | Nullable; snapshotted at creation |
| `company_address` | `text` | Nullable; snapshotted at creation |
| `tax_regime` | `varchar(255)` | Required; `gst` |
| `reverse_charge`, `prices_include_tax` | `boolean` | Required; `false` |
| `round_to_whole_units` | `boolean` | Required; `true` |
| `total_items` | `integer` | Required; `0` |
| `total_quantity` | `numeric(15,3)` | Required; `0` |
| `taxable_value`, `cgst_amount`, `sgst_amount`, `igst_amount`, `cess_amount`, `vat_amount`, `round_off`, `grand_total` | `bigint` minor units | Required; `0` |
| `rc_cgst_amount`, `rc_sgst_amount`, `rc_igst_amount`, `rc_cess_amount` | `bigint` minor units | Required; `0`. As on `invoices`, and carried to the invoice on conversion |
| `tax_breakdown` | `jsonb` | Required; `[]`. As on `invoices` |
| `remarks`, `terms` | `text` | Nullable |
| `template_id` | `bigint` FK → same-schema `invoice_templates.id` | Nullable; delete sets `NULL` |
| `layout_xml` | `text` | Nullable; layout snapshot, as on `invoices` |
| `user_id` | `bigint` FK → `public.users.id` | Nullable; delete sets `NULL`. Who created it |
| `custom_fields` | `jsonb` | Required; `{}`. Values of the business's `quotation` fields |
| `public_token` | `varchar(255)` | Nullable; unique. The client link's bearer secret, set on insert. Rows from before the column get one when a link is first made |
| `deleted_at` | `timestamp` | Nullable. Set when the quotation is in the Bin |

`quotations_valid_until_after_date` requires `valid_until >= quotation_date`. Indexes cover unique `number`, unique `public_token`, `status`, `valid_until`, `quotation_date`, `client_id` and `deleted_at`.

**Expired** is not a stored status. A Draft or Sent row whose `valid_until` is before the business's local date reads as Expired, so a list filters it with `status IN ('Draft','Sent') AND valid_until < today`. No job updates the rows. Status changes lock the row `FOR UPDATE` and check the stored status before writing. Number allocation locks the organization row and advances the quotation series' counter for the quotation date's period in the same transaction, as invoice numbering does. A quotation numbered in a financial year can't have its date moved to another one.

A quotation is converted when an invoice's `quotation_id` points to it. Conversion locks the quotation row, requires Accepted with no invoice yet, and inserts the invoice in the same transaction; the unique index on `invoices.quotation_id` is the backstop. A converted quotation stays Accepted.

Lists, lookups, the API and the client link read only rows with `deleted_at IS NULL`; the Bin reads the rest. A converted quotation is never binned.

Source: [quotation schema](../lib/quantum_billing/quotations/quotation.ex), [quotation context](../lib/quantum_billing/quotations.ex), [migration](../priv/repo/tenant_migrations/20261120110049_create_quotations.exs), [extras migration](../priv/repo/tenant_migrations/20261120112937_add_quotation_extras.exs).

### `quotation_items`

The same columns as [`invoice_items`](#invoice_items), with `quotation_id` (`bigint` FK → same-schema `quotations.id`, required, delete cascades) in place of `invoice_id`, and the same `quantity > 0`, `rate >= 0` and `amount >= 0` checks. Lines are validated and totalled by the invoice item code. `custom_fields` holds the values of the business's `quotation_item` fields.

### `credit_notes`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `note_number` | `varchar(255)` | Required; unique |
| `numbering_period` | `varchar(255)` | Nullable. The `document_counters` period the number came from: `all` or a financial year such as `2026-27`. Null on notes numbered before counters existed |
| `note_date` | `date` | Required. The business's local date when raised |
| `note_type` | `varchar(255)` | Required; `Credit` |
| `invoice_id` | `bigint` FK → same-schema `invoices.id` | Required; delete cascades |
| `client_id` | `bigint` FK → same-schema `clients.id` | Required; delete restricts |
| `reason` | `varchar(255)` | Nullable |
| `subtotal`, `tax_total`, `grand_total` | `bigint` minor units | Nullable in SQL; `0` |
| `rc_tax_amount` | `bigint` minor units | Required; `0`. On a note against a GST reverse-charge invoice: its share of the recipient's tax, by taxable value. `tax_total` must then be 0 |
| `tax_snapshot` | `jsonb` | Nullable. New notes record their reverse-charge treatment and the invoice tax-head amounts used to allocate GST for display. |
| `status` | `varchar(255)` | Nullable in SQL; `Issued` |
| `tax_regime` | `varchar(255)` | Required; `gst`. Taken from the original invoice |
| `tax_breakdown` | `jsonb` | Required; `[]`. VAT only, as on `invoices` |
| `custom_fields` | `jsonb` | Required; `{}` |

Indexes cover unique `note_number`, `note_date`, `invoice_id`, and `client_id`. Application types are Credit/Debit and statuses are Issued/Cancelled/Applied. The changeset requires a non-negative grand total; no corresponding money or status check exists in the baseline SQL.

The context allocates `note_number` from the business's own series: it locks the organization row `FOR UPDATE`, which is the same lock and order invoices take, then inserts the note and advances the credit or debit series' counter for the note date's period in one transaction, as invoice numbering does. It sets `note_date` from the business's timezone in that transaction. Neither field is cast from params, and the changeset refuses a number over 16 characters or outside letters, digits, `-` and `/`. The tenant migration `20261120101430_add_note_series_and_note_date` filled `note_date` for existing notes from `inserted_at` converted to IST, and left their numbers unchanged. GSTR-1 filters and dates notes by `note_date`.

Source: [credit-note schema](../lib/quantum_billing/credit_notes/credit_note.ex), [credit-note context](../lib/quantum_billing/credit_notes.ex).

### `e_way_bills`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `invoice_id` | `bigint` FK → same-schema `invoices.id` | Required; delete cascades |
| `ewb_number` | `varchar(255)` | Required; unique |
| `ewb_date` | `date` | Required |
| `valid_until` | `timestamp(0) without time zone` | Required; Ecto `:naive_datetime` |
| `status` | `varchar(255)` | Required; `Active` |
| `distance_km` | `integer` | Required |
| `mode_of_transport` | `varchar(255)` | Required; `Road` |
| `vehicle_number`, `transporter_id`, `transporter_name` | `varchar(255)` | Nullable; the vehicle is required by the application for Road |
| `transport_document_number` | `varchar(255)` | Nullable; required by the application for Rail, Air and Ship |
| `transport_document_date` | `date` | Nullable; as above |
| `cancelled_at` | timestamp | Nullable |
| `cancellation_reason` | `varchar(255)` | Nullable |
| `custom_fields` | `jsonb` | Required; `{}` |
| `deleted_at` | timestamp | Nullable; Bin marker |

Application statuses stored in this table are Active, Cancelled and Expired. E-way bills are an India GST feature: a VAT business cannot create one, and a VAT invoice never has one. A bill past its validity reads as Expired while it is still stored as Active, so it can be extended; it is stored as Expired when a new bill replaces it, in the same transaction as the new bill's insert. `valid_until` is a naive datetime holding UTC: the expiry code compares it to `NaiveDateTime.utc_now()`, and the screens, export and API convert it to IST. It is not an Ecto `:utc_datetime` column. The `20261125164958` tenant migration moved rows written before it onto this rule: their `valid_until` (23:59:59, meant as Indian time) lost 5 hours 30 minutes, and their `ewb_date` became the Indian date of `inserted_at`. Its `down` adds the 5 hours 30 minutes back.

Indexes cover unique `ewb_number`, `invoice_id`, `status`, `(ewb_date, id)`, substring search on `ewb_number` using GIN trigrams, and binned `deleted_at` rows. `e_way_bills_one_live_bill_per_invoice_index` uniquely covers `invoice_id` where `status = 'Active' AND deleted_at IS NULL`. This retains old cancelled and expired bills while allowing a replacement. (Until the `20261125164958` tenant migration it covered `status <> 'Cancelled'`, which is the same set of rows for data written before it.) Restoring a binned bill can fail if another Active bill has taken its invoice's slot.

### `e_way_bill_part_b_updates`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `e_way_bill_id` | `bigint` FK → same-schema `e_way_bills.id` | Required; delete cascades |
| `vehicle_number` | `varchar(255)` | Nullable; required by the application for Road |
| `mode_of_transport` | `varchar(255)` | Required; `Road` |
| `transport_document_number` | `varchar(255)` | Nullable; required by the application for Rail, Air and Ship |
| `transport_document_date` | `date` | Nullable; as above |
| `place`, `reason` | `varchar(255)` | Nullable |
| `updated_on` | timestamp | Required; transport update time |

`e_way_bill_id` is indexed. A separate child row retains each Part-B vehicle update, instead of replacing a single vehicle column on the invoice.

### `e_way_bill_extensions`

One row per validity extension (Rule 138(10)).

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `e_way_bill_id` | `bigint` FK → same-schema `e_way_bills.id` | Required; delete cascades |
| `previous_valid_until`, `valid_until` | `timestamp(0) without time zone` | Required; UTC, before and after the extension |
| `reason`, `remarks` | `varchar(255)` | Required |
| `consignment_status` | `varchar(255)` | Required; `In Movement` or `In Transit` |
| `transit_type`, `address` | `varchar(255)` | Nullable; set for goods in transit |
| `from_place`, `from_state`, `from_pincode` | `varchar(255)` | Required; where the goods are |
| `remaining_distance_km` | `integer` | Required |
| `mode_of_transport`, `vehicle_number`, `transport_document_number` | `varchar(255)` | Nullable; set for goods in movement |
| `transport_document_date` | `date` | Nullable |
| `extended_on` | `timestamp(0)` UTC | Required |

`e_way_bill_id` is indexed. The bill's own `valid_until` is the latest extension's.

Sources: [e-way bill schema](../lib/quantum_billing/e_way_bills/e_way_bill.ex), [Part-B schema](../lib/quantum_billing/e_way_bills/part_b_update.ex), [extension schema](../lib/quantum_billing/e_way_bills/e_way_bill_extension.ex), [e-way bill table migration and historical backfill](../priv/repo/migrations/20260925103207_create_e_way_bills.exs), [expiry, extension and transport-document migration](../priv/repo/tenant_migrations/20261125164958_e_way_bill_expiry_extensions_and_transport_documents.exs).

### `recurring_profiles`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `title` | `varchar(255)` | Required |
| `frequency` | `varchar(255)` | Required; `Monthly` |
| `next_run_date` | `date` | Required |
| `billing_day` | `smallint` | Required (1–31). Preserves the intended day across short months. |
| `status` | `varchar(255)` | Required; `Active` |
| `auto_send_email` | `boolean` | Required; `true` |
| `client_id` | `bigint` FK → same-schema `clients.id` | Nullable in SQL; delete sets `NULL` |
| `items_json` | `text` | Nullable; JSON encoded as text |
| `custom_fields` | `jsonb` | Required; `{}` |
| `deleted_at` | timestamp | Nullable; Bin marker |

The changeset requires `client_id` even though the database permits null after a client is physically deleted. Frequencies are Monthly/Quarterly/Annually and statuses Active/Paused in the application. The recurring sweep reads active, kept profiles by next-run date. Indexes cover `client_id`, `next_run_date`, `status`, `(status, next_run_date)`, and binned `deleted_at` rows. There is no separate recurring-item table or persisted foreign key from a generated invoice back to a profile. A generated invoice copies a profile's custom-field values into the active invoice fields with the same key and type.

Source: [recurring-profile schema](../lib/quantum_billing/recurring/recurring_profile.ex), [recurring context](../lib/quantum_billing/recurring.ex).

### `field_definitions`

The custom fields an owner has added. A definition belongs to one object: `client`, `invoice`, `invoice_item`, `credit_note`, `e_way_bill` or `recurring_profile`. Its values live in that table's `custom_fields` column, keyed by `key`.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `object` | `varchar(255)` | Required |
| `key` | `varchar(255)` | Required; made from the label on creation and never changed |
| `label` | `varchar(255)` | Required; at most 60 characters in the changeset |
| `type` | `varchar(255)` | Required |
| `options` | `jsonb` | Required; `{}`. Holds `choices` (`[{id, label, color}]`, at most 100) and `default` |
| `required` | `boolean` | Required; `false` |
| `help_text` | `varchar(255)` | Nullable; at most 200 characters |
| `position` | `integer` | Required; `0`; display order |
| `show_in_list`, `filterable`, `show_on_invoice` | `boolean` | Required; `false` |
| `include_in_api` | `boolean` | Required; `true` |
| `archived_at` | timestamp | Nullable; hides the field and keeps its values |

Unique `(object, key)` and an index on `(object, position)`. The application allows at most 50 active fields per object.

| Type | Stored value in `custom_fields` |
| --- | --- |
| `text`, `long_text` | String; at most 500 and 5,000 characters |
| `number` | Decimal string |
| `money` | Integer minor units |
| `date` | ISO 8601 date string |
| `boolean` | `true` or `false` |
| `select` | One choice `id` |
| `multi_select` | List of choice ids |
| `email`, `phone` | String |
| `url` | `http` or `https` URL, at most 500 characters |

Only `CustomFields.cast/4` writes `custom_fields`; no schema casts it directly. Unknown keys are dropped, and an archived field's value is kept as stored. A choice's `id` stays fixed when its label is renamed, so stored values remain valid. Only `client` and `invoice` fields, which have list pages, can be `show_in_list` or `filterable`, and only their `select`, `multi_select` and `boolean` fields can be `filterable`. Only `invoice` and `invoice_item` fields can be `show_on_invoice`; an issued invoice never prints the client's live values.

The type can change freely while no record holds a value. After that the only changes allowed are `text` ↔ `long_text` and `select` → `multi_select`, which wraps every stored id in a list. A definition can be deleted only when no record holds a value for its key; otherwise it is archived. Every create, edit, reorder, archive, restore and delete is owner-only and written to `audit_logs`.

Sources: [field definition schema](../lib/quantum_billing/custom_fields/field_definition.ex), [custom fields context](../lib/quantum_billing/custom_fields.ex).

### `tax_rates`

The VAT rates a VAT business charges. A GST business has no rows; its slabs are fixed in code.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `name` | `varchar(255)` | Required; e.g. `Standard 5%` |
| `category` | `varchar(255)` | Required; `standard`. One of `standard`, `reduced`, `zero`, `exempt`, `reverse_charge`, `out_of_scope` |
| `rate_bp` | `integer` | Required; `0`; basis points, so `750` is 7.5% |
| `exemption_reason` | `varchar(255)` | Nullable; the owner's note for an untaxed rate, shown in Settings |
| `is_default` | `boolean` | Required; `false`; the rate a new line starts with |
| `position` | `integer` | Required; `0`; indexed |
| `archived_at` | timestamp | Nullable |

Zero-rated, exempt, reverse-charge and out-of-scope rates always charge 0%, whatever `rate_bp` says, but still appear in an invoice's breakdown. The first save of a VAT regime adds the chosen country's preset rates once; after that the owner edits them. Rates are archived in normal use, not deleted. Changes are owner-only and audited.

Sources: [tax rate schema](../lib/quantum_billing/tax_rates/tax_rate.ex), [tax rates context](../lib/quantum_billing/tax_rates.ex), [presets](../lib/quantum_billing/tax.ex).

### `invoice_templates`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `name` | `varchar(255)` | Required |
| `layout_xml` | `text` | Required; layout source |
| `accent` | `varchar(255)` | Required; `#18181b` |
| `is_default` | `boolean` | Required; `false` |
| `archived_at` | timestamp | Nullable |

A partial unique index permits one active template per name (`archived_at IS NULL`). `invoice_templates_one_default_index` permits at most one `is_default = true` template per business. The application swaps defaults transactionally. Templates are archived in ordinary use. Invoice layout structure is snapshotted to `invoices.layout_xml`, while the template's live branding/accent can still affect rendering.

Source: [template schema](../lib/quantum_billing/templates/invoice_template.ex), [template context](../lib/quantum_billing/templates.ex).

### `design_assets`

The images a business uploaded for its invoice designs (letterhead backgrounds, stamps, seals). Upload files share one directory and are named by a hash of their contents, so a path alone does not say which business owns it; this table is that record.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `path` | `varchar(255)` | Required; unique; new uploads use `/uploads/biz_<id>-<hash>.<ext>`. Legacy names without a business prefix remain readable and are retained on removal |
| `kind` | `varchar(255)` | Required; `image`; `background` or `image` in the application |
| `inserted_at` | timestamp | Required |

`DesignAssets.owned?/1` answers "this business's logo, or a path recorded here". The upload controller serves a file only when it is owned, and the PDF and public-page renderers inline only owned images. Layout XML may name a background or image path, but the path is set only by the server after an upload (never cast from form params), and an imported design file loses any path this business has not recorded. Removing the company logo does not delete a file that is also recorded here.

Source: [design assets context](../lib/quantum_billing/design_assets.ex).

### `notifications`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `kind`, `title` | `varchar(255)` | Required |
| `body`, `path`, `dedupe_key` | `varchar(255)` | Nullable |
| `severity` | `varchar(255)` | Required; `info` |
| `read_at` | timestamp | Nullable; unread if null |
| `recipient_id` | `bigint` FK to `public.users` | Nullable; deleted with the user |

Notifications and their read state belong to the business. A null `recipient_id`, which every older row has, means the whole team sees it; a set one limits it to that person (today, a private reminder). There is no user-notification join table. Application kinds are invoice/payment/e_way_bill/compliance/mail/client/system; severities are info/success/warning/error.

Indexes cover `(inserted_at, id)` for feed ordering, unread `read_at` rows, and unique non-null `dedupe_key` to prevent repeated notices. The feed records completed events; it is not the background-job queue.

Source: [notification schema](../lib/quantum_billing/notifications/notification.ex), [notification migration](../priv/repo/migrations/20260927124619_create_notifications.exs).

### `email_deliveries`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `to_email` | `varchar(255)` | Required |
| `kind` | `varchar(255)` | Required; `invoice` |
| `subject` | `varchar(255)` | Nullable |
| `invoice_id` | `bigint` FK → same-schema `invoices.id` | Nullable; delete sets `NULL` |
| `status` | `varchar(255)` | Required; `queued` |
| `attempts` | `integer` | Required; `0` |
| `last_error` | `text` | Nullable |
| `delivered_at` | timestamp | Nullable |

`email_deliveries_status_known` permits queued/sent/failed. Application kinds are invoice/payment_receipt/test/account/e_way_bill. Indexes cover `status`, `invoice_id`, and `inserted_at`. This is delivery history separate from Oban retry/job records. A sent status records delivery handling by the mail subsystem; it does not establish that a recipient opened an email.

Source: [delivery schema](../lib/quantum_billing/mail/delivery.ex), [mail context](../lib/quantum_billing/mail.ex).

### `audit_logs`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `user_id` | `bigint` FK → **`public.users.id`** | Nullable; delete sets `NULL` |
| `action`, `resource_type` | `varchar(255)` | Required |
| `resource_id` | `varchar(255)` | Nullable; generic resource identifier |
| `details` | `jsonb` | Nullable; `{}` |
| `ip_address` | `varchar(255)` | Nullable |
| `inserted_at` | timestamp | Required; no `updated_at` |

`api_key_id` (FK → **`public.api_keys.id`**, nullable, delete sets `NULL`, indexed) names the API key when the change came through the API rather than a person.

Indexes cover `user_id`, `action`, `(resource_type, resource_id)`, and `inserted_at`. This is the business-table foreign key that crosses into the shared account schema. `resource_id` is not a foreign key to every resource type. Audit details are not encrypted by the encrypted Ecto types. Audit pruning uses the business's configured retention; this is an application audit trail, not a database-wide immutable change log.

Source: [audit schema](../lib/quantum_billing/audit/audit_log.ex), [audit context](../lib/quantum_billing/audit.ex).

### `webhook_events`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `provider`, `event_id` | `varchar(255)` | Required |
| `event_type` | `varchar(255)` | Nullable |
| `status` | `varchar(255)` | Required; `processed` |
| `error` | `text` | Nullable |
| `payload` | `bytea` | Required; encrypted JSON map |

The unique `(provider, event_id)` index provides an idempotency boundary within the business. `inserted_at` is indexed. Application statuses are processed/ignored/failed, with no status SQL check in the baseline. There is no invoice FK here; provider payload/reference reconciliation resolves the invoice.

Source: [webhook-event schema](../lib/quantum_billing/webhooks/webhook_event.ex), [payment processing](../lib/quantum_billing/payments.ex), [encrypted payload migration](../priv/repo/migrations/20261010062124_encrypt_webhook_event_payloads.exs).

### `webhook_endpoints`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `url` | `text` | Required; https, checked against internal addresses |
| `description` | `varchar(255)` | Nullable |
| `events` | `varchar[]` | Required; subscribed event types |
| `format` | `varchar(255)` | Required; `thin`, or `legacy` for the endpoint carried over from the old single setting (`CHECK`) |
| `secret`, `previous_secret` | `bytea` | Encrypted; the previous one co-signs until `previous_secret_expires_at` |
| `enabled` | `boolean` | Required; `true` |
| `consecutive_failures` | `integer` | Required; `0`; ten switch the endpoint off |
| `disabled_reason`, `disabled_at` | `varchar`, timestamp | Nullable |
| `created_by_id` | `bigint` FK → **`public.users.id`** | Nullable; delete sets `NULL` |

### `webhook_deliveries`

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `endpoint_id` | `bigint` FK → `webhook_endpoints` | Required; deleted with the endpoint |
| `event_id` | `varchar(255)` | Required; shared by every endpoint for one event; unique per endpoint |
| `event_type` | `varchar(255)` | Required |
| `body` | `text` | Required; the exact bytes sent, frozen at publish time |
| `status` | `varchar(255)` | `pending`, `succeeded`, `failed`, `cancelled` |
| `attempts`, `last_status_code`, `last_error`, `last_attempt_at`, `delivered_at` | | Outcome of the latest try; the receiver's response body is never stored |

Pruned after 90 days with the other ledgers. Source: [webhooks context](../lib/quantum_billing/webhooks.ex), [delivery worker](../lib/quantum_billing/workers/webhook_delivery_worker.ex).

### `compliance_tasks`

Tasks and reminders added by hand on the Compliance page. GST obligations are calculated from the rules and are not stored here.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `title` | `varchar(255)` | Required |
| `notes` | `text` | Nullable |
| `category` | `varchar(255)` | Required; `other` |
| `due_date` | `date` | Required |
| `kind` | `varchar(255)` | Required; `task` (or `reminder`) |
| `status` | `varchar(255)` | Required; `open` (or `done`) |
| `completed_at`, `reminded_at` | `timestamp(0)` | Nullable |
| `remind_days_before` | `integer` | Required; `1` |
| `custom_category` | `varchar(255)` | Nullable; the user's own category name when `category` is `custom` |
| `repeat` | `varchar(255)` | Required; `none` (or `weekly`, `monthly`, `quarterly`, `yearly`) |
| `repeat_scheduled_at` | `timestamp(0)` | Nullable. Records that this occurrence already created its successor. |
| `private` | `boolean` | Required; `false`. True shows the task and its reminder only to `created_by_id` |
| `remind_at` | `time(0)` | Nullable; time of day the reminder fires, start of day if null |
| `email_reminder` | `boolean` | Required; `false`. True also emails the reminder |
| `created_by_id` | `bigint` FK to `public.users` | Nullable; set to null when the user is deleted |

`due_date`, `status` and `created_by_id` are indexed. `reminded_at` is what makes a reminder post once.

Source: [task schema](../lib/quantum_billing/compliance/task.ex), [compliance context](../lib/quantum_billing/compliance.ex).

### `compliance_filings`

GST returns marked as filed on the Compliance page. Obligations are not stored, so a filing names its obligation by `type` and `period_key`. A return with a row here shows as Filed; deleting the row (Undo) puts it back to Pending or Overdue.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `type` | `varchar(255)` | Required; the return, such as `GSTR-1`, `GSTR-3B`, `CMP-08`, `GSTR-9` |
| `period_key` | `varchar(255)` | Required; the obligation's period as `MMYYYY`: the month for a monthly return, the last month of the quarter for CMP-08, March of the financial year for an annual return |
| `filed_on` | `date` | Required; not after the business's today, not before 2017-07-01 (checked in the changeset) |
| `arn` | `varchar(255)` | Nullable; 15 capital letters or digits when present, stored without spaces |
| `note` | `text` | Nullable; up to 500 characters |
| `user_id` | `bigint` FK to `public.users` | Nullable; who marked it, set to null when the user is deleted |
| `inserted_at`, `updated_at` | `timestamp(0)` | Required |

`(type, period_key)` is unique, so a return is marked once. `type`, `period_key` and `user_id` are set in code, and `mark_filed/4` refuses a pair the calendar does not generate for this financial year or the last. Marking and undoing write `mark_compliance_filed` and `undo_compliance_filed` audit rows.

Source: [filing schema](../lib/quantum_billing/compliance/filing.ex), [compliance context](../lib/quantum_billing/compliance.ex).

### `calendar_connections`

One row per provider (`google`, `caldav`, `feed`), enforced by a unique index on `provider`.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `provider` | `varchar(255)` | Required |
| `secret` | `bytea` | Nullable; encrypted Google refresh token or CalDAV password |
| `url` | `text` | Nullable; CalDAV collection URL |
| `username` | `varchar(255)` | Nullable; CalDAV login |
| `calendar_id` | `varchar(255)` | Required; `primary` |
| `feed_token_hash` | `bytea` | Nullable; hash of the private feed token, whose raw value is shown once |
| `last_synced_at` | `timestamp(0)` | Nullable |
| `last_error` | `varchar(255)` | Nullable; a fixed sentence, never provider response text |
| `connected_by_id` | `bigint` FK to `public.users` | Nullable; set to null when the user is deleted |

Source: [connection schema](../lib/quantum_billing/calendars/connection.ex), [calendars context](../lib/quantum_billing/calendars.ex).

### `calendar_event_links`

Maps each task or deadline to the event created for it, so a change updates that event instead of adding a second one.

| Columns | SQL type | Required/default |
| --- | --- | --- |
| `connection_id` | `bigint` FK to `calendar_connections` | Required; deleted with the connection |
| `item_key` | `varchar(255)` | Required; unique per connection |
| `external_id` | `text` | Required |
| `etag` | `text` | Nullable |
| `fingerprint` | `varchar(255)` | Required; unchanged items are not sent again |
| `due_date` | `date` | Required |

Source: [event link schema](../lib/quantum_billing/calendars/event_link.ex).

## 5. Relationship and deletion map

```mermaid
erDiagram
    PUBLIC_USERS ||--o{ PUBLIC_MEMBERSHIPS : has
    PUBLIC_BUSINESSES ||--o{ PUBLIC_MEMBERSHIPS : grants_access
    PUBLIC_BUSINESSES ||--o{ PUBLIC_INVITATIONS : invites
    PUBLIC_USERS o|--o{ AUDIT_LOGS : acts
    CLIENTS o|--o{ INVOICES : bills
    CLIENTS ||--o{ CREDIT_NOTES : adjusts
    CLIENTS o|--o{ RECURRING_PROFILES : schedules
    INVOICE_TEMPLATES o|--o{ INVOICES : designs
    INVOICES ||--o{ INVOICE_ITEMS : contains
    CLIENTS o|--o{ QUOTATIONS : quotes
    QUOTATIONS ||--o{ QUOTATION_ITEMS : contains
    QUOTATIONS o|--o| INVOICES : converts_to
    TAX_RATES o|--o{ INVOICE_ITEMS : rates
    INVOICES ||--o{ CREDIT_NOTES : adjusts
    INVOICES ||--o{ E_WAY_BILLS : transports
    INVOICES o|--o{ EMAIL_DELIVERIES : refers_to
    E_WAY_BILLS ||--o{ E_WAY_BILL_PART_B_UPDATES : records
```

Unprefixed operational entities in the diagram are in one selected `biz_N`. Edges represent foreign keys, not permission checks. `field_definitions` has no foreign keys: its rows are matched to `custom_fields` values by `object` and `key`.

| Physical deletion | Database result |
| --- | --- |
| Delete `public.users` | Cascades user tokens/memberships; nulls invitation inviter and business audit user references. |
| Delete `public.businesses` | Cascades memberships/invitations. It does **not** automatically drop the PostgreSQL schema or its books. |
| Delete a client | Nulls invoice, quotation and recurring-profile client references; is restricted when credit notes still reference it. |
| Delete an invoice | Cascades line items, credit notes, and e-way bills; nulls email-delivery invoice references. |
| Delete a quotation | Sets `deleted_at` (the Bin). Purging from the Bin deletes the row and cascades its lines. The application refuses to bin a converted quotation, so `invoices.quotation_id` never points at a purged one. |
| Delete an e-way bill | Cascades its Part-B updates. |
| Delete an invoice template | Nulls invoice and quotation template references. |
| Delete a tax rate | Nulls `invoice_items.tax_rate_id`; the line keeps its snapshot of the rate. Rates are archived in normal use. |
| Delete a field definition | Allowed by the application only when no record holds a value for it; nothing else changes. |

Normal Bin operations do not execute these physical cascades. `clients`, `invoices`, `e_way_bills`, and `recurring_profiles` use `deleted_at`, with explicit `kept/1`/`binned/1` query helpers. Raw SQL must add the intended filter itself. Invoice and e-way bill numbers remain consumed when binned. A restore can encounter a uniqueness conflict where a later live record now occupies the client's GSTIN or invoice's live-bill slot.

## 6. Background-job and migration tables

### `public.oban_jobs`

The project calls `Oban.Migration.up(version: 14)`. Oban owns this schema and its migrations.

| Columns | SQL type | Purpose |
| --- | --- | --- |
| `id` | `bigserial` PK | Job ID. |
| `state` | `public.oban_job_state` enum | available/suspended/scheduled/executing/retryable/completed/discarded/cancelled. |
| `queue`, `worker` | `text` | Queue and Elixir worker module. |
| `args` | `jsonb` | Job payload; required, defaults to `{}`. |
| `meta` | `jsonb` | Job metadata; defaults to `{}`. |
| `errors` | `jsonb[]` | Recorded failures; required, defaults to `[]`. |
| `attempt`, `max_attempts`, `priority` | `integer` | Attempt/retry/priority controls. Defaults 0/20/0. |
| `attempted_by`, `tags` | `text[]` | Executor information and tags; tags default to `[]`. |
| `inserted_at`, `scheduled_at` | `timestamp(6) without time zone` | Required; UTC database-time defaults. |
| `attempted_at`, `completed_at`, `discarded_at`, `cancelled_at` | `timestamp(6) without time zone` | Nullable lifecycle times. |

Checks constrain worker/queue names to 1–127 characters, require positive `max_attempts`, keep attempts from 0 through `max_attempts`, and require non-negative priority. Indexes support `(state, queue, priority, scheduled_at, id)`, `(state, cancelled_at)`, `(state, discarded_at)`, and GIN searches over `args` and `meta`. There is no business FK in this table; workers must carry/resolve business identity in their arguments or sweep businesses explicitly. Job arguments and error records are not automatically encrypted by the business credential types.

### `public.oban_peers`

Oban's leader coordination uses `name` (`text` primary key), `node` (`text`), `started_at`, and `expires_at` (`timestamp(6) without time zone`), all required. These rows are operational coordination state, not business records.

### `schema_migrations`

Ecto tracks migration versions separately in `public.schema_migrations` and each `biz_N.schema_migrations`. The tenant table has `version bigint PRIMARY KEY` and nullable `inserted_at timestamp(0) without time zone`. Do not insert/delete versions manually to conceal a failed migration; repair the underlying migration/database state through a reviewed migration.

Source: [Oban migration entrypoint](../priv/repo/migrations/20260912112206_add_oban_jobs_table.exs), [Oban configuration](../config/config.exs), and the installed Oban PostgreSQL migration modules in `deps/oban/lib/oban/migrations/postgres/`.

## 7. Encryption, hashes, and secrets

| Data | Storage | Runtime key |
| --- | --- | --- |
| User passwords | PBKDF2 hash | No reversible encryption key. |
| Recovery codes | One-way hashes | No reversible encryption key. |
| Email and invitation tokens | SHA-256 hash | Raw token is delivered to the recipient. |
| Session tokens | Random bytes in `users_tokens.token` | Signed session/cookie handling protects transport. |
| TOTP secret | AES-256-GCM encrypted `bytea` | `TOTP_ENCRYPTION_KEY`. |
| SMTP password, Razorpay key secret, IRP password, outgoing webhook secret, Google Calendar refresh token, CalDAV password | AES-256-GCM encrypted `bytea` | `SECRETS_ENCRYPTION_KEY`. |
| Calendar feed token | SHA-256 hash | Raw token is shown once to the owner. |
| API key | SHA-256 hash (`api_keys.hashed_key`) | Raw key is shown once to the owner. |
| Webhook endpoint signing secrets | AES-256-GCM encrypted `bytea` | `SECRETS_ENCRYPTION_KEY`; shown once to the owner. |
| Rate-limit keys | SHA-256 hash | Keys hold IP and email addresses. |
| Incoming webhook payload | JSON encoded, then AES-256-GCM encrypted `bytea` | `SECRETS_ENCRYPTION_KEY`. |
| Public invoice token | Plain random bearer token in `varchar(255)` | No encrypted Ecto type. |

The shared cipher stores a 16-byte random IV, a 16-byte authentication tag, and ciphertext. It derives a 256-bit AES key by SHA-256 hashing the configured key value. Different authenticated-data strings separate TOTP, credentials, and webhook payload purposes. Tampering, a wrong key, or copying ciphertext between those purposes fails decryption.

Encryption protects the listed columns at rest. It does not encrypt customer identities, invoice details, audit maps, job arguments, usernames, or all integration identifiers. A running application with the keys can decrypt the protected fields.

Keep encryption keys stable and backed up separately from database data. Changing them makes existing ciphertext unreadable; there is no transparent key-version rotation mechanism in these types. Losing the TOTP key requires re-enrolment; losing the secrets key requires re-entering credentials and prevents reading old webhook payloads. Configure keys through the environment; do not put actual values in Markdown, SQL examples, or source control.

Sources: [cipher envelope](../lib/quantum_billing/encrypted/cipher.ex), [TOTP type](../lib/quantum_billing/encrypted/binary.ex), [credential type](../lib/quantum_billing/encrypted/secret.ex), [webhook map type](../lib/quantum_billing/encrypted/map.ex), [runtime configuration](../config/runtime.exs).

## 8. Migrations and business provisioning

### Public and tenant migration directories

| Directory | Runs against | Use for |
| --- | --- | --- |
| `priv/repo/migrations` | `public`, with historical migrations that created the original business tables before their move | Shared account, membership, installation, and infrastructure changes. |
| `priv/repo/tenant_migrations` | Every business schema using an Ecto prefix | Future changes to business-owned tables. |

The tenant directory starts with `20261015115500_tenant_baseline` (creates the 13 original business tables with their indexes, foreign keys and checks; already recorded as applied in `biz_1`, which received its tables by the schema transfer). Later migrations each make one change, such as `20261030120747_create_compliance_tasks` and `20261030120748_create_calendar_integrations`. A new business runs all of them, so it ends with the same structure as `biz_1`; a test compares the two schemas' columns, indexes and constraints.

`mix ecto.migrate` is a project alias: it runs standard public migrations first, then `mix quantum_billing.migrate_businesses`. The latter enumerates every business, including archived ones. `QuantumBilling.Release.migrate/0` performs both phases in a release. See [setup](getting-started.md) and [deployment](deployment.md) for complete commands and environment setup.

Generate migration filenames using `mix ecto.gen.migration`, following its supported options for the appropriate migration directory (`mix help ecto.gen.migration`). Do not add a later business-table alteration to the old public migration series or edit the baseline to retrofit existing schemas; add a new tenant migration. In tenant raw SQL, use `prefix()` and validate/quote identifiers appropriately.

### Existing installations become business 1

The migration `20261015115410_move_business_tables_into_their_own_schema.exs`:

1. Creates `public.businesses`, `public.memberships`, and `public.installation_settings`.
2. Inserts business ID 1 with slug `main`, schema `biz_1`, and the prior company name or `My business`.
3. Gives every existing account membership in business 1 using its existing role.
4. Assigns prior invitations to business 1 and changes pending-invitation uniqueness to `(business_id, email)`.
5. Removes `users.role` and copies existing organization sign-in policy to the shared policy table, if an organization row exists.
6. Creates `biz_1` and executes `ALTER TABLE public.<table> SET SCHEMA biz_1` for the 13 business tables. This moves the tables, their indexes, constraints, and owned sequences without copying rows. Existing foreign-key relationships continue to refer to the same tables.
7. Creates `biz_1.schema_migrations` and records tenant baseline version `20261015115500` as already applied.

A fresh database runs the historical migrations and the same transfer with empty business tables. It still obtains a business 1 row, even before any account exists.

### New businesses

`Businesses.create/2` allocates the business row/schema, runs tenant migrations with `prefix: business.schema`, creates organization settings and a default invoice template, and grants the creator an owner membership. It uses compensation because the tenant migrator runs its own transactions: on a settings validation failure or raised provisioning error, the context drops the newly created schema and deletes its business row. Validation failures return an error changeset; raised errors are re-raised after cleanup.

The baseline verifies that the prefix matches `biz_` followed by digits, then creates the tables with ordinary Ecto migration commands; the prefix places every table, index and constraint in the new schema, and the `audit_logs.user_id` foreign key names `public.users` explicitly. It is a fixed schema snapshot; it does not dynamically clone a production business's data.

### Extensions and rollback limits

`citext` is created by the account migration for case-insensitive identity indexes. The historical search migration attempts to install `pg_trgm` and tolerates failure. The current tenant baseline directly uses `public.gin_trgm_ops`; provisioning a new business therefore requires `pg_trgm` to be installed with that operator class accessible in `public`. Verify extension placement and privileges before deploying schema provisioning to a managed PostgreSQL instance.

The tenant baseline's `down/0` deliberately raises instead of dropping a business's books. The public transfer migration refuses rollback when more than one business exists. The money migration's rollback rounds away fractional paise. The release rollback helper runs public migrations only; it is not an automatic coordinated tenant rollback. Treat reversals as a reviewed data operation and retain a database backup before production migration changes.

Sources: [schema-transfer migration](../priv/repo/migrations/20261015115410_move_business_tables_into_their_own_schema.exs), [tenant baseline migration](../priv/repo/tenant_migrations/20261015115500_tenant_baseline.exs), [tenant migration Mix task](../lib/mix/tasks/quantum_billing.migrate_businesses.ex), [release helpers](../lib/quantum_billing/release.ex), [Mix aliases](../mix.exs).

## 9. Backup boundaries

The application's JSON export is a business-data export, not a full PostgreSQL backup. Format version `3.5` stores money in minor units and can upgrade the supported older `2.0`, `2.1`, `3.0`, `3.1`, `3.2`, `3.3` and `3.4` files on restore; a file older than `3.3` has no quotations and restores with none, a file older than `3.4` has no e-way bill extensions or transport documents, and a file older than `3.5` has no document counters or numbering periods. Restore replaces the counters with the file's, then rebuilds a missing financial-year counter from the highest number among that year's documents, plus one. It never rebuilds an `all` counter: a fixed series starts again from the restored organization field, because a renamed prefix or a note numbered from its invoice can end in digits that aren't the series' count. Files older than `3.2` were written before VAT, so restore treats every record in them as GST: `tax_regime` `gst`, `vat_amount` 0, an empty `tax_breakdown`, no reverse charge, rounding on, and client `country` `IN`. Files without custom fields restore with `custom_fields` `{}`. Files written before GST reverse charge restore with the `rc_*` columns at 0.

The export includes selected organization settings (with the tax regime, VAT number and country, inclusive pricing and rounding) plus, in restore order, document counters, field definitions, tax rates, clients, templates, design-asset records, quotations (without `user_id`, which points at `public.users`; with `public_token` and `deleted_at`, so links and Bin state survive), quotation items, invoices (with `quotation_id`), invoice items, e-way bills, Part-B updates, recurring profiles, credit notes, compliance tasks, compliance filings (without `user_id`, as tasks leave out their author), and audit logs. A file written before filings existed restores with none. Every record type that has `custom_fields` exports it. Restore drops a field definition whose object, key or type is not valid. It retains deleted/archived markers. It omits protected credentials, calendar connections and their event links, users, sessions, TOTP enrolments, memberships, business definitions, installation settings, Oban jobs/peers, notifications, email delivery history, and incoming webhook events. Uploaded logo and design-image bytes are not embedded; a path reference alone is not an asset backup. Restore drops `design_assets` rows whose path or kind is malformed. A restored row makes that business the owner of the path, which is the same trust a restore already gives `doc_logo_path`; paths are unguessable content hashes, so only someone who already has the file name can claim it this way.

Export streams explicit field maps inside one transaction. Restore replaces the listed business tables in one transaction, inserts parents before children in batches, and resynchronizes primary-key sequences. A failure rolls back the transaction. Omitted credentials must be configured separately; the file is not a copy of the application's encryption-key environment.

The restore sequence helper explicitly qualifies each table with `Repo.business_schema!()` before looking up its owned sequence and maximum ID, because raw SQL does not inherit an Ecto prefix. The caller must already have selected the authorized target business. Recovery verification should cover the schema split and include more than the application's JSON import/export.

For disaster recovery, preserve a PostgreSQL backup covering `public` and **all** `biz_N` schemas, uploaded files, release/configuration details, and the stable encryption keys in a separate secure location. Test recovery in an isolated environment. A JSON business export alone cannot reconstruct the installation.

Source: [backup format and implementation](../lib/quantum_billing/backup.ex).

## 10. Read-only inspection queries

Use a PostgreSQL client configured through your environment, without pasting connection passwords into commands or this document. The following queries inspect metadata or aggregate amounts. Replace `biz_1` with the validated schema selected from `public.businesses`.

List businesses and their migration homes:

```sql
SELECT id, name, slug, schema, archived_at
FROM public.businesses
ORDER BY id;
```

List application tables across shared and business schemas:

```sql
SELECT table_schema, table_name
FROM information_schema.tables
WHERE table_type = 'BASE TABLE'
  AND (table_schema = 'public' OR table_schema ~ '^biz_[0-9]+$')
ORDER BY table_schema, table_name;
```

Check applied public and example-business migration versions:

```sql
SELECT version, inserted_at
FROM public.schema_migrations
ORDER BY version;

SELECT version, inserted_at
FROM biz_1.schema_migrations
ORDER BY version;
```

Inspect a table's actual deployed column types and defaults:

```sql
SELECT column_name, data_type, udt_name, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'biz_1' AND table_name = 'invoices'
ORDER BY ordinal_position;
```

Inspect actual deployed indexes and constraints:

```sql
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'biz_1'
ORDER BY tablename, indexname;

SELECT conname, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE connamespace = 'biz_1'::regnamespace
ORDER BY conrelid::regclass::text, conname;
```

Verify extensions and where they are installed:

```sql
SELECT e.extname, n.nspname AS extension_schema
FROM pg_extension AS e
JOIN pg_namespace AS n ON n.oid = e.extnamespace
WHERE e.extname IN ('citext', 'pg_trgm');
```

Summarize kept invoices with the paise conversion visible:

```sql
SELECT status,
       COUNT(*) AS invoice_count,
       SUM(grand_total) AS total_paise,
       SUM(grand_total)::numeric / 100 AS total_rupees
FROM biz_1.invoices
WHERE deleted_at IS NULL
GROUP BY status
ORDER BY status;
```

This last query is a status summary, not a net revenue or receivables report: business reports also account for applicable credit/debit notes and their own status/date rules. Use the reports/invoices contexts as the source for those definitions.

Inspect queue backlog without printing job arguments, tokens, customer data, or encrypted columns:

```sql
SELECT queue, state, COUNT(*) AS job_count
FROM public.oban_jobs
GROUP BY queue, state
ORDER BY queue, state;
```

## 11. What the current model does not define

- No product catalog, inventory/stock movements, purchase ledger, payroll, bank-reconciliation ledger, or double-entry general ledger is defined by these tables.
- No separate payment/allocation table models partial payments; current invoice payment tracking uses status and Razorpay reference fields.
- No foreign-currency accounting ledger or exchange-gain/loss model is defined merely by storing `currency` and `exchange_rate`. An invoice in AED or GBP is billed and totalled in that currency; reports add amounts by number and do not convert between currencies.
- No custom objects: custom fields extend the six existing record types only. There is no custom field that links to another record.
- No VAT return filing. A VAT business gets its VAT totals and per-rate breakdown from reports, but no return file is generated for any country.
- No per-user notification read receipts exist; read state is shared within the business.
- No database-level automatic soft-delete scope exists. Ecto helpers and application queries implement Bin filtering.
- No automatic encryption-key rotation, automatic schema deletion on business-row deletion, or coordinated tenant rollback is defined.

These boundaries keep the database documentation aligned with the implemented schema rather than a future roadmap.
