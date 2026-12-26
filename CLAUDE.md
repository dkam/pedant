# Pedant

The fleet app for Booko's hosts: what runs where, at which version, and whether
it's up. It replaces Uptime Kuma and becomes the dashboard on top of doco-cd.
Named for its most common message: "well, actually, misc01 is running 1.12.2,
and git says 1.12.3."

## Docs

`docs/README.md` says where each kind of note goes. Decisions are numbered,
append-only ADRs in `docs/decisions/`. Read them before changing anything they
cover, and write a new one when you make a choice with rejected alternatives.

## The design lives in Gitea, not here

Booko/booko-services#5 is the design. Read the issue body and all its comments
before making structural decisions:

```
tea api --login gitea /repos/Booko/booko-services/issues/5
tea api --login gitea /repos/Booko/booko-services/issues/5/comments
```

The comments that matter: 2005 (doco-cd deploys, Pedant watches, git is the
only way to change anything), 2006 (a pull request is the deployment plan) and
2007 (the name).

Use tea's `gitea` login, which posts as **Claude**, and always pass
`--login gitea`. The `booko` login is Dan's, so anything written through it
appears under Dan's name.

Two rules from #5 shape the data model, so keep them in mind from day one:

- **Git holds intent; SQLite holds only what was observed or worked out.** If
  the database is wiped, everything except history must rebuild from git and the
  hosts. Anything that wouldn't belongs in git.
- **Deleting data is never one click or one commit away.** Pedant never exposes
  an action that removes volumes.

## Milestone 1: replace Uptime Kuma (ADRs 0004, 0012)

doco-cd isn't installed on any host yet, so nothing here may depend on its API.
Kuma does two things, and Pedant replaces both. Seed both from Kuma's export
(Pedant issue #1), which hasn't been done yet.

- **Monitors are defined in git** (ADR 0016): a `monitors.yml` at the top of a
  stacks repo, or in a stack's folder. A source is a git URL and a branch,
  which Pedant clones into `storage/sources/` and fetches every minute, over
  ssh with a deploy key it makes and host keys pinned when the source is added
  (ADR 0037). A local-path source is for development and tests. Pedant keeps
  only what it observed, and its UI never edits monitors.
- **Active checks:** HTTP, TCP and certificate expiry (`tls:`, ADR 0043) on a
  schedule, storing up/down, when it last changed, and how often it flaps. Code is in `app/models/uptime/`
  (namespaced: a top-level `Monitor` collides with Ruby's).
- **Push monitors:** jobs call `/api/push/<token>?status=up|down&msg=…&ping=…`,
  Kuma's own URL shape, so moving a job means changing only the hostname in
  its curl. Silence past the interval (plus grace) means missed. monitors.yml
  holds the token's SHA-256 digest, never the token; `bin/rails
  pedant:push_token` makes a pair. The token never reaches a log. Pushes can
  carry a value (limits and unit in monitors.yml), mark a run's start, and
  follow a cron schedule (ADRs 0018, 0019; `Uptime::Monitor::Push`). A value
  can have a forecast, such as free space reaching 0 within 3 days (ADRs 0023,
  0057, `Uptime::Forecast`); disk and inodes are pushed from a host-reporter stack.
  An http monitor can read a value from its answer, judged the same way (ADR
  0047, `Uptime::Monitor::Value`). A `reads:` monitor judges another http
  monitor's answer without a request of its own, and is unknown while that
  one gets none (ADR 0052, `Uptime::Monitor::Reads`).
  Pushes are taken only from the tailnet, or from the addresses in the
  monitor's `from:` (ADR 0027).
- **Splat's check-ins:** splat keeps the Rails apps' own job check-ins. Pedant
  only shows their state.
- **Pedant's own outages:**
  - Pedant's own connection failing is "unknown", not "everything is down".
  - After Pedant is down, a push monitor gets one full interval before it can
    be marked missed.
  - Pedant sends Splat a heartbeat every minute, a Sentry cron check-in that
    says `ok` only while Pedant is doing its job, so its silence or an error
    raises an alarm (ADRs 0008, 0039; `Heartbeat`).
- **Alerts:** ntfy and email, configured on the `/alerts` page. Alerts go out
  once per outage on down, on recovery, and as reminders (`remind_every`)
  while it stays down, never for "unknown" (ADRs 0013, 0020). The owner can
  hide a down monitor for its current outage, until its next run or for 24
  hours. This holds back its reminders, and is kept in SQLite (ADR 0033).
  What two stacks on a host both claim, across every source (a stack name,
  a `container_name`, a published port, a volume or network both create), is
  alerted too, once when it appears and once when it's fixed (ADR 0044,
  `Deployments::Clashes`, `Deployments::Collision`). Compose files are read
  by Pedant's own `Deployments::Compose`, as YAML 1.2: not a gem, and not
  `docker compose config`, which would read Pedant's own environment.
- **Public status pages** (ADR 0040): a `status_pages:` block in monitors.yml
  names each page's lines, and each line rolls up monitors from that repo:
  down if any is down, and unknown or pending say nothing. They're at
  `/status/<key>` without sign-in, and at `/` on a page's `host:`, which
  serves nothing else of Pedant. `Readout::StatusPage` lists what the public
  sees: never a monitor's key, name, URL or message. When Pedant recorded its
  own outage as downs, `pedant:offline[FROM,TO]` sets that history right
  (ADR 0041).
- **Front page** (ADR 0045): what needs attention, worst first, then every
  stack by host and name. A stack is a folder in a source: its `monitors.yml`
  and its `.doco-cd.<host>.yml` entry meet there (`Readout::Stacks`). A
  monitor with `host:` is about the machine itself, such as its disk, so it's
  the host's and in no stack (ADR 0056).
- **Fleet reporter** (ADR 0046): `reporter/` is a stack for each host, which
  pushes its containers to a push monitor with `reports: <host>`. Only the
  latest is kept (`HostReport`), and `Deployments::Running` is the only thing
  that reads it. **Nothing runs a bare `docker inspect` or reads
  `.Config.Env`, because it returns secrets in plaintext** (ADR 0007): the
  reporter's socket proxy doesn't even allow `inspect`.
- **Stacks page** (ADR 0048): what git says beside what runs, at `/stacks`, by
  host, source or image (`Readout::Deployments`; the front page's list is
  `Readout::Stacks`). A source is a repo, a stack is what's deployed together
  (Compose's project), and a deployment is one being deployed.

Later milestones, once the doco-cd trial on misc01 exists: read doco-cd's API,
compare desired state (`.doco-cd.<host>.yml`, from every source repo: ADR
0030) with the running state and flag drift, PR previews, and triggering
deploys after a merge. Keep the source of "what's running" behind an
interface (`Deployments::Running`), so the fleet reporter and a later doco-cd
reader are interchangeable.

Also eventual: **a CLI and an API**, so scripts and agents can ask "what runs
where, at which version, and is it up" without the web UI. They follow the same
rules as the UI:
- Reads are open to any authenticated client.
- Any change is a PR against the repo that defines the stack (ADRs 0002,
  0030), never a direct deploy.
- Nothing removes volumes (ADR 0001).

The agent-facing side is a read-only MCP server at `POST /mcp` (ADR 0025),
on the official `mcp` gem as in splat and spool. Don't hand-roll the protocol:
splat's hand-rolled server got stuck on the 2024-11-05 spec.
- Tools are in `app/mcp` and hold no logic. They read through `Readout`
  (`app/models/readout/`), which the dashboard, monitor and alerts pages share,
  so a JSON API later is a thin controller.
- Each readout lists its fields. Never serialise a whole record, and never
  return a channel's secret or settings, a push digest, or sign-in data.
- Auth is a named API token from the settings page, stored as a digest, with
  no expiry. `/mcp` is public at `pedant.booko.info`. The token protects it,
  and an address with too many refused requests is turned away for a while.

## Stack

Matches the sibling apps in `../` (splat, spool, clinch):

- Rails 8.1, SQLite (`sqlite3 >= 2.1`), Propshaft
- Tailwind (`tailwindcss-rails`), Stimulus, Turbo, importmaps. No Node build, and
  no Phlex: plain ERB views.
- Colours are roles from `app/assets/tailwind/application.css` (`text-ink`,
  `bg-surface`, `text-bad`), never palette classes like `text-stone-600`, so
  dark mode covers them (ADR 0028). A test fails on a palette class.
- Solid Cache, Solid Cable
- Thruster in front of Puma in the container
- Errors go to Splat through `sentry-rails` when `SENTRY_DSN` is set (ADR
  0035). Keep what it sends free of credentials, and keep trace headers off
  Pedant's outgoing requests: `test/integration/error_tracking_test.rb`.
- **Jobs: Solid Queue** (ADR 0010), using recurring tasks in
  `config/recurring.yml`. Checks get their own queue, so they never wait
  behind slow work.

Not Postgres, not Redis, not Sidekiq.

## Versioning and builds

- `config/version.rb` defines `Pedant::VERSION`, a SemVer constant bumped by
  hand, readable without booting Rails
  (`ruby -e "require './config/version'; puts Pedant::VERSION"`).
- **Releases are file-driven** (see
  `../splat/docs/decisions/0004-file-driven-releases.md`): CI publishes when
  `config/version.rb` changes on main, and tags the commit `vX.Y.Z`.
- Image tags are `:vX.Y.Z` (immutable) and `:latest` (newest release from
  main; never moved by a `-dev` version). There's no `:dev`: Pedant has one
  instance, pinned to a version.
- The image carries `org.opencontainers.image.version` and `.revision` labels.
  Pedant reads these labels on other apps, so it should carry them itself.
- `GIT_SHA` build arg, read at boot by `config/initializers/revision.rb`.
- **Code and CI are on GitHub; issues are on Gitea** (ADR 0006). It's the same
  split as clinch.
  - The code is at `github.com/dkam/pedant` (git remote `github`). CI is GitHub
    Actions, and images go to `ghcr.io/dkam/pedant`.
  - Copy splat's `.github/workflows/build.yml` and `ci.yml`, not its `bin/build`,
    which pushes to `reg.tbdb.info` and isn't splat's real release path.
  - Pedant's issues are in Gitea at `dkam/pedant`. Use
    `tea --login gitea --repo dkam/pedant`. Don't use GitHub issues.
  - The design discussion (Booko/booko-services#5) and the booko-services repo
    that doco-cd will watch are on Gitea too.
  - **Gitea has a copy of the code** (ADR 0031). On tachi, the `github`
    remote pushes to GitHub and Gitea both, so push as usual. Gitea Actions is
    off for `dkam/pedant`: keep it off, because it would run
    `.github/workflows` there too.

## Where it runs and who can log in

- **Host:** grab01, off the fleet it watches (ADR 0008), from
  booko-services' `grab01/pedant/` stack. The website is public at
  `pedant.booko.info`, and servers push over the tailnet, to `http://grab01`
  (ADR 0024). A push monitor takes pushes only from the tailnet unless its
  `from:` in monitors.yml names other addresses, which push to the public
  name (ADR 0027). Which machine doesn't matter to the code.
- **Login:** a password for one owner, or OIDC, chosen at setup. Only the
  chosen one works (ADRs 0015, 0017). The password owner signs in with an
  email. No sign-up, no reset by email.
  - The owner claims the instance with a setup code printed to the console,
    ported from `../kith` (`app/models/setup.rb`, ADR 0009).
  - OIDC is ported from `../spool` (`docs/auth.md`). The provider is entered
    in the app, with the secret encrypted, not in env variables (ADR 0011).
  - The console is the way back in: `pedant:reset_password`,
    `pedant:reset_oidc`.
- **No SSH to the hosts.** They push to Pedant (ADR 0046). Pedant holds no key
  to any of them, and never changes anything on one.

## Development

`bin/dev` serves on **port 3036** (clinch is on 3035), and runs `bin/jobs`, so
checks run in development as they do in production (Solid Queue and Solid
Cable have their own development databases). Clinch's redirect URI for
a local Pedant is `http://localhost:3036/auth/callback`. While setup is open,
starting the server prints the setup code; `bin/rails pedant:setup_code` prints it again, and
`pedant:reset_password` and `pedant:reset_oidc` reopen it.

## Rubberneck

rubberneck is checked out at `../rubberneck`, and is being retired for Pedant
(Booko/booko-services#69). Pedant keeps the parts of it worth keeping: disk
forecasts (ADR 0023) and certificate expiry (ADR 0043). Its liveness model
(#5 section 1: "did it change, and how often does it flap") is ADR 0026.
