# 0040: Public status pages are defined in git, and each line rolls up monitors

**Date:** 2026-12-04
**Status:** Accepted
**Builds on:** ADR 0016 (monitors defined in git), ADR 0024 (the website is public)

## Context

Kuma was retired on 2026-12-04 (Booko/booko-services#57), and status.booko.info
went with it: it now returns 410, and Booko links to it from every page. Its
public page showed Booko Australia, Booko International and Booko's Blog
(dkam/pedant#24). Pedant watches several systems (Booko, Silo Drive, TBDB),
so whatever replaces it can't be Booko's alone.

Three questions decided the shape: what goes on a public page, whether the
page has a rollup ("everything is working"), and, if it does, what's in it.

Booko answers on eight domains (booko.com.au, .au, .info, .co.uk, .uk, .nz,
.co.nz, .us), all one app at one address. Its `/up` is Rails' default and
returns 200 without touching Postgres or Redis, so a check of `/up` says the
app booted, not that a visitor can use it.

## Decision

**A page is a block in monitors.yml, beside the monitors it rolls up:**

```yaml
status_pages:
  booko:
    title: Booko
    host: status.booko.info
    lines:
      Booko: [booko-au, booko-redis]
      Newsletter: [newsletter]
```

- **Nothing is public unless a page lists it,** and a page lists lines, not
  monitors. The public sees a line's name, never a monitor's. One diff shows
  everything the public sees.
- **A line rolls up the monitors it names,** keys from the same repo. Each
  one has to pass two tests: if it fails alone, visitors can't use the
  system; and it can fail when the line's others pass. Booko's line is one
  check through one domain (`/up/db`, Booko/booko#160) and one of Redis
  (`/up/redis`, #161). Not a check per domain, and not `/up` beside `/up/db`.
- **The rollup:** a line is down if any of its monitors is down, hidden or
  not (hiding only stops reminders, ADR 0033). Otherwise it's up if any is up
  or warn. Unknown and pending say nothing, so Pedant's own trouble never
  reads as an outage. A line with nothing to say has no data.
- **The headline is worked out from the lines and nothing else:** it names
  the lines that are down, or says everything is working, or that there's no
  current data. No severity levels to configure.
- **Each line shows** its state, since when, and its uptime over 24 hours, 7
  days and 90 days: the share of the time it was up, out of the time Pedant
  could tell. Uptime comes from state changes, a few rows a monitor.
- **What it never shows:** a monitor's key, name, URL, host, message,
  latency or push detail, nor anything else a readout keeps back
  (`Readout::StatusPage` lists its fields). The page names no app behind it.
- **Where:** `/status/<key>` on Pedant, without sign-in. A page with a
  `host:` is also `/` on that host, and that host shows nothing else of
  Pedant: no sign-in, `/mcp`, pushes or `/up`. Pedant sets no `config.hosts`,
  so a plain proxy would otherwise serve the whole app under the new name.
  Pointing the host at Pedant is a DNS and Caddy change in the stacks repo.
- **Load:** the page sets no cookie, is cacheable by anyone for 30 seconds,
  and reloads itself every minute.
- **Synced as monitors are:** a page is a copy of the file. An invalid page
  (a line naming a key that isn't a monitor in the repo, a key or host
  another page has) keeps its last good definition, and the error shows on
  the dashboard. A page gone from a file that was read cleanly goes; it holds
  nothing observed. An unknown key at the top of a monitors.yml is now an
  error too, so `status_page:` isn't skipped quietly.

## Alternatives considered

- **`public: true` on each monitor** (#24's first sketch). Rejected: the
  public would see monitors' names, a line couldn't be made of several
  checks, and what's public would be scattered across every stack's file.
- **A rollup that reaches behind the checks**, such as Booko down when PG01
  or PgBouncer is. Rejected: it's a dependency map in monitors.yml that goes
  stale, and forces rules nobody wants (is the PG02 replica down Booko down?).
  The check a line names should itself do what a visitor does.
- **A line per domain.** Rejected: eight domains, one app. A domain's own
  fault (its certificate, its registration) is for internal checks.
- **Severity levels** (degraded, partial outage, major outage). Rejected:
  with two or three lines, naming the one that's down says more.
- **Hosts mapped in Caddy** (rewriting `/` to `/status/booko`). Rejected:
  every other path on the status host would still reach Pedant.

## Consequences

- Booko's line waits on Booko/booko#160 and #161. Until they're live, its
  page can list `booko-au` on `/up`, which misses a database outage.
- A later JSON endpoint is a thin controller over `Readout::StatusPage#to_h`.
- The 90-day uptime carries whatever Pedant recorded wrongly before 0.12.2;
  `pedant:offline` sets those right (ADR 0041).

## Amendment (2026-12-04)

In 0.14.0 a status page's host still answered websockets: Rails mounts Action
Cable ahead of every route, so `/cable` reached it before the host's
catch-all. From 0.14.1, `config.action_cable.mount_path` is nil and
config/routes.rb mounts Action Cable after the status host's routes, so the
host answers `/cable` with a 404 like anything else. Pedant's own host keeps
it, for the dashboard's live updates.
