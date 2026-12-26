# Pedant

☝️🤓 erm, akshually

Pedant helps you keep your Docker Compose stacks up, and up to date. It alerts
you when one goes down, and shows you which have updates waiting.

## Manage and monitor your Docker Compose stacks

Keep your Docker Compose files and your monitoring in git, and change what's
deployed with a pull request. [doco-cd](https://github.com/kimdre/doco-cd) on
each host makes it real, and Pedant checks that it did: "well, actually, misc01
is running 1.12.2, and git says 1.12.3."

```
booko-services/
  .doco-cd.hetz01.yml
  grab01/pedant/compose.yaml
  hetz01/splat-booko/compose.yml
shelflife-infra/
  .doco-cd.hetz01.yml
  hetz01/shelflife/
    compose.yaml
    monitors.yml
    secrets/app.sops.env
```

Here are two stacks repos, *booko-services* and *shelflife-infra*. The host
`grab01` runs Pedant, and `hetz01` runs Splat from one repo and ShelfLife from
the other. ShelfLife has a compose file, a secrets file encrypted with SOPS, and
a `monitors.yml`, which defines the monitoring it needs:

```yaml
monitors:
  # At the origin, so a CDN outage doesn't count against hetz01.
  shelflife:
    name: ShelfLife
    http: https://origin.example.com/up
  # Via the CDN, the way a visitor gets there.
  shelflife_public:
    name: ShelfLife via the CDN
    http: https://www.example.com/up
```

Several repos can deploy to a host, but one owns it. That repo holds the host's
doco-cd, and so the list of repos the host polls. Here, `booko-services` owns
`hetz01`:

```
booko-services (owns the host)         shelflife-infra (a tenant)
  hetz01/doco-cd/                        .doco-cd.hetz01.yml  ← what I want on hetz01
    compose.yaml                         hetz01/shelflife/
    poll.yaml  ← which repos hetz01        compose.yaml
                 will take orders from     monitors.yml
```

Each host has one age key for SOPS, shared by every repo that deploys to it.

## What it assumes

Pedant does what Uptime Kuma does, with every monitor and status page defined in
git, and it's growing into a dashboard over doco-cd. It was built for
[Booko](https://booko.info)'s fleet, but nothing in it is Booko's: the monitors,
pages and hosts all come from your own stacks repos and Pedant's settings. It
does assume a few things:

- **Hosts on a [Tailscale](https://tailscale.com) tailnet.** Pushes are taken
  from the tailnet's addresses unless a monitor's `from:` names others.
- **Stacks repos in git,** which Pedant clones over ssh with a deploy key of
  its own, or reads from a local path.
- **For its own heartbeat, a Sentry-compatible endpoint**
  ([Sentry](https://sentry.io), [GlitchTip](https://glitchtip.com) or
  [Splat](https://github.com/dkam/splat)) taking cron check-ins, if
  `SENTRY_DSN` is set.

## What it does

- **HTTP and TCP checks** on a schedule. An HTTP check can expect a status
  range, text in the body, or values at JSON paths. It can also read a number
  from the body, judged as a push's value is (below). Other monitors can read
  the same answer, each with its own limits and alerts, without another
  request.
- **Hosts and their stacks:** the front page lists what needs attention, then
  each host: the monitors about the machine itself, such as its disks
  (`host:`), and each stack on it with its own.
- **Certificate expiry:** a `tls:` monitor warns 14 days before a site's
  certificate expires, and is down (and alerts) 7 days before.
- **Push monitors** for jobs, at Kuma's URL shape
  (`/api/push/<token>?status=up&msg=…&ping=…`), so moving a job means changing
  only the hostname. A push can be on an interval or a cron schedule, mark a
  run's start, and carry a value with warn and down limits and a forecast
  ("free space reaches 0 within 3 days"). Pushes are taken only from the
  tailnet unless the monitor's `from:` names other addresses.
- **Alerts** by ntfy and email: once when a monitor goes down, on recovery,
  and as reminders while it stays down. Pedant's own outage is "unknown", which
  never alerts.
- **Monitors are defined in git.** Pedant reads `monitors.yml` files from your
  stacks repos and never edits them.
- **Public status pages**, defined in git too: each line rolls up some
  monitors, with its uptime over 24 hours, 7 days and 90 days. A page can have
  a host of its own, which shows nothing else of Pedant.
- **What runs where:** what each host should run, read from doco-cd's
  `.doco-cd.<host>.yml` files, beside what it does run, from a
  [fleet reporter](reporter/README.md) on each host. By host, by repo, or by
  image, to see every version of one that runs.
- **What needs updating:** about once a day, Pedant asks the registries about
  each image that runs. The stacks page says when a newer release is out, when
  a tag has been rebuilt since, and when Pedant can't tell.
- **A read-only MCP server** at `POST /mcp`, so agents can ask what's up.
- **Sign-in** by a password for one owner, or OIDC.

Two rules: git holds intent and SQLite holds only what was observed, and
Pedant never offers an action that removes volumes.

## monitors.yml

Put one at the top of a stacks repo, or beside a stack's compose file.

```yaml
monitors:
  splat:
    http: https://splat.example.com/up
  kith:
    http: http://kith.local:3040/up
    interval: 60          # seconds, or 30s, 5m, 3h, 1d
    retries: 1            # failures in a row before "down"
    expect_status: 200-299
    expect_json: { queue_status: healthy }
  redis:
    tcp: redis.local:6379
  example-cert:
    tls: example.com      # its certificate: warn 14 days out, down 7 (warn_within, down_within)
  nightly-backup:
    push: sha256:9f2c…    # bin/rails pedant:push_token prints a token and this digest
    schedule: "0 2 * * *"
    timezone: Australia/Sydney
    max_runtime: 3h
  disk:
    push: sha256:41ab…
    host: misc01          # about the machine itself, so it isn't listed under a stack
    interval: 1h
    value:
      unit: "%"
      warn_above: 80
      down_above: 90
      forecast: { reaches: 100, down_within: 3d }
  misc01-fleet:
    push: sha256:7be0…
    interval: 1m
    grace: 5m
    reports: misc01       # what runs on that host: see reporter/README.md
  queue-full:
    http: http://tuber.local:9100/status
    value:
      json: percent_full  # where the number is: keys and indexes, joined with dots
      unit: "%"
      down_above: 80
  queue-memory:
    reads: queue-full     # judges queue-full's answer: no request of its own
    value: { json: memory_percent, unit: "%", down_above: 90 }
```

The token goes in the job's curl and only its digest in git. Unknown keys are
errors, and a file that doesn't parse changes nothing.

A public status page goes in the same file. Each line names the monitors it
rolls up: it's down if any of them is, and a monitor Pedant can't tell about
says nothing. Nothing is public unless a page lists it, and the page shows
lines' names, never monitors'.

```yaml
status_pages:
  example:
    title: Example
    host: status.example.com   # optional: / there shows this page, and nothing else
    lines:
      Website: [splat, redis]
      Backups: [nightly-backup]
```

It's at `/status/example` without sign-in.

## Running it

Images are at `ghcr.io/dkam/pedant:vX.Y.Z`. The app listens on port 80 and
keeps everything in `/rails/storage`.

```yaml
services:
  pedant:
    image: ghcr.io/dkam/pedant:v0.12.2
    restart: always
    environment:
      SECRET_KEY_BASE: …   # openssl rand -hex 64; changing it loses encrypted settings
      SENTRY_DSN: …        # optional, for Pedant's own errors
    ports:
      - 127.0.0.1:3036:80
    volumes:
      - ./storage:/rails/storage
```

On first start the log prints a setup code. Use it at `/setup` to claim the
instance with a password or an OIDC provider. Then add a source in Settings: a
git URL and branch. For an ssh URL, Pedant makes a deploy key to add to the
repo with read-only access.

Locked out? `bin/rails pedant:reset_password` or `pedant:reset_oidc` reopens
setup.

## Development

Ruby 4.0, Rails 8.1, SQLite, Solid Queue, Tailwind and importmaps. No Node.

```sh
bin/setup        # then starts bin/dev: http://localhost:3036, with the job runner
bin/rails test
```

## Docs and issues

Decisions are ADRs in [`docs/decisions/`](docs/decisions/), indexed in
[`docs/README.md`](docs/README.md). Issues are on Gitea (`dkam/pedant` at
git.booko.info), not GitHub.

A release is a change to `config/version.rb` on main. CI builds the image and
tags the commit.

## License

MIT. See [LICENSE](LICENSE).
