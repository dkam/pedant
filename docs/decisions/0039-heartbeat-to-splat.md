# 0039: Pedant's heartbeat is a check-in to Splat that vouches for its work

**Date:** 2026-11-26
**Status:** Accepted
**Builds on:** ADR 0008 (someone has to watch Pedant), ADR 0035 (errors to Splat)

## Context

ADR 0008 says Pedant sends a regular heartbeat to something on the fleet, so
its silence raises an alarm. ADR 0013 relies on that: "unknown" is never
alerted, because "its own heartbeat covers that". The heartbeat was never
built (#21). Nothing in Pedant sent one, Splat had no monitor for Pedant, and
no monitors.yml pointed at it.

On 2026-11-25 Pedant on grab01 ran out of tasks for about eight hours (ADR
0038). Its source fetches failed with `cannot fork()`, and its alerts to ntfy
failed with "Temporary failure in name resolution". Nothing outside Pedant
noticed. Since 0.12.2 (#20, ADR 0008's amendment), a Pedant that can't look
names up records each failed check as unknown, so the same outage would now
send nothing at all.

A heartbeat sent whenever Pedant's process runs would have stopped that night
only because Pedant couldn't look up Splat's name. A sync that fails while
lookups still work wouldn't have stopped it.

## Decision

**Every minute, Pedant sends Splat a Sentry cron check-in, slug `pedant`**,
through the `sentry-rails` setup ADR 0035 made. No new secret or endpoint is
needed. Nothing is sent without `SENTRY_DSN`. The check-in carries the
schedule (every minute, with a 5-minute margin), so Splat registers the
monitor from the first one. It opens an issue when one is missed or says
`error`, and resolves it on the next `ok`. The margin is longer than a
deploy's restart. Check-ins pass through `before_send_check_in`, which Pedant
doesn't set. A check-in carries the slug, status and schedule, and the
release, environment and host that every event carries, with no user, tags
or request.

**It says `ok` only while Pedant is doing its job** (`Heartbeat`):

- **Its checks are being made.** No HTTP or TCP monitor has gone 5 minutes
  past its interval unchecked. A stuck checks queue fails this, though the
  recurring job that sends the heartbeat still runs.
- **It can tell up from down.** No monitor is still unknown at a check 5
  minutes after it went unknown. One unknown is a blip, and a monitor checked
  hourly stays unknown for an hour after one, through no fault of Pedant's.
- **Its sources are current.** Each has synced within 15 minutes, and none
  has failed to fetch for 15 minutes. `sources.fetch_failing_since` records
  when fetches started failing, since `synced_at` moves at every attempt.

Otherwise it says `error`, and Pedant's log says why. Every clock starts no
earlier than Pedant did (`config.x.started_at`), so neither a restart nor
the minutes after an outage count as a fault.

## Alternatives considered

- **A heartbeat sent whatever Pedant's state is.** Rejected: it says the
  process runs, and the process ran through the whole of 2026-11-25.
- **Silence instead of `error` when something's wrong.** Rejected: a missed
  check-in reads as "Pedant is down" and takes six minutes. An `error` says
  Pedant is up but unwell, and Splat opens its issue on the next sweep.
- **An HTTP check of Pedant's `/up` from another host.** Rejected: it says
  Puma answers, not that checks are made, and it needs something else on
  the fleet to run the check.
- **Pedant's own connectivity probe as a condition.** Rejected: it's cached
  for 30 seconds and a single failure would send `error`, and Splat has no
  retries, so every blip would open an issue. The unknown condition measures
  the same thing over 5 minutes.
- **Alerting through Pedant's own channels.** Rejected: when Pedant is
  unwell, its channels may be what's broken, as ntfy was.

## Consequences

- Splat (on hetz01) watches Pedant (on grab01), and Pedant watches hetz01.
  If both hosts are down at once, nothing raises an alarm.
- Splat's issue says only "Monitor reported error: pedant". The reason is in
  Pedant's log (`Heartbeat: error: …`), and in the state the dashboard
  shows: overdue and unknown monitors, and sources' sync errors.
- Not done here: an alert that failed on every retry. When an alert is lost,
  the heartbeat doesn't say so.
