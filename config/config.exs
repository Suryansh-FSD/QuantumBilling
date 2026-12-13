# General application configuration, loaded before any dependency.

# General application configuration
import Config

config :quantum_billing, :scopes,
  user: [
    default: true,
    module: QuantumBilling.Accounts.Scope,
    assign_key: :current_scope,
    access_path: [:user, :id],
    schema_key: :user_id,
    schema_type: :id,
    schema_table: :users,
    test_data_fixture: QuantumBilling.AccountsFixtures,
    test_setup_helper: :register_and_log_in_user
  ]

config :quantum_billing,
  ecto_repos: [QuantumBilling.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :quantum_billing, QuantumBillingWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: QuantumBillingWeb.ErrorHTML, json: QuantumBillingWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: QuantumBilling.PubSub,
  live_view: [signing_salt: "Lug8JdFA"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# avoid noisy warning: colocated asset symlinks require admin rights on Windows
config :phoenix_live_view, :colocated_assets, disable_symlink_warning: true

# Mailer: the Local adapter by default (see /dev/mailbox); prod sets one in runtime.exs.
config :quantum_billing, QuantumBilling.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  quantum_billing: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required). Pinned to 4.2.4: the 4.3.0
# windows-x64 standalone binary crashes on startup.
config :tailwind,
  version: "4.2.4",
  quantum_billing: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Parameters scrubbed from logs. Substring match, so "token", "secret" and
# "code" also cover public_token, razorpay_key_secret and 2FA codes (and blank
# hsn_code; the safe side).
config :phoenix,
       :filter_parameters,
       ~w(password secret token code state recovery api_key authorization)

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Background work. Queues are split by what they wait on: webhooks on other
# servers, mail on PDF rendering, maintenance on batched deletes.
config :quantum_billing, Oban,
  repo: QuantumBilling.Repo,
  queues: [
    default: 10,
    # Each email prints a PDF in a headless browser.
    mailers: 5,
    recurring: 5,
    webhooks: 10,
    maintenance: 2
  ],
  plugins: [
    # Completed jobs are a record for a week, then they are noise.
    {Oban.Plugins.Pruner, max_age: 60 * 60 * 24 * 7},
    # A node that dies mid-job leaves that job marked executing for ever.
    # Lifeline hands it back to the queue.
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    # The jobs table churns heavily; its indexes bloat without this.
    {Oban.Plugins.Reindexer, schedule: "@weekly"},
    # Cron runs on the Oban leader only, so each job runs once across nodes.
    {Oban.Plugins.Cron,
     crontab: [
       # Daily jobs that run at a time of day on each business's own clock
       # (each worker's `local_time:`). Every quarter hour, the sweep queues
       # only the businesses that have just reached that time.
       {"*/15 * * * *", QuantumBilling.Workers.RecurringInvoiceWorker},
       {"*/15 * * * *", QuantumBilling.Workers.ComplianceReminderWorker},
       {"*/15 * * * *", QuantumBilling.Workers.CalendarSyncWorker},
       # Early morning UTC; housekeeping that has no business day.
       {"0 2 * * *", QuantumBilling.Workers.AuditPruneWorker},
       # Reminders with a time of day; within a quarter of an hour of it.
       {"*/15 * * * *", QuantumBilling.Workers.TaskReminderWorker},
       # Weekly is enough: it only frees disk space.
       {"0 4 * * 0", QuantumBilling.Workers.UploadSweepWorker}
     ]}
  ]

# Business dates follow each organisation's time zone, daylight saving included.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
