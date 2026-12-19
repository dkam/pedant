# 0055: A restart, however short, is Pedant's own outage

**Date:** 2026-12-19
**Status:** Proposed
**Changes:** ADR 0018 (Pedant's own outage is a gap of more than 2 minutes)
**Builds on:** ADR 0012 (pushes sent while Pedant was down are lost)

## Context

ADR 0012's rule is: "After a restart, or a gap in Pedant's own heartbeat, a
monitor must see one full interval before it can be marked missed." ADR 0018
built the gap: the scheduler records each run, and a gap of more than 2 minutes
gives every push monitor a full interval plus grace. A restart wasn't built, on
the view that one would leave such a gap.

Deploys are quicker than that. On 2026-12-19, 0.22.0 started at 20:53:49.
wss01's reporter pushes every 5 minutes, with a minute's grace. Its push at
20:48:45 arrived, and its next, due at about 20:53:45, came while Pedant was
restarting and was lost. The scheduler's gap was under 2 minutes, so nothing
gave the monitors their interval. At 20:55:00 `wss01 free on /` and
`wss01 free inodes on /` were down with "No push for 6 minutes", ntfy said so,
and at 20:58:46 the next push brought them back up. Any deploy that a push falls
within does the same.

## Decision

**The scheduler's clock also records when the process that ticked it booted**
(`uptime_clocks.booted_at`, from `config.x.started_at`). **A tick is after a
restart when another process made the last one, and booted after that tick was
made.** Then every push monitor gets a full interval plus grace from now, as
after a gap. The gap of more than 2 minutes still counts too, for a job worker
that stalls without restarting.

Both halves of the test are needed:

- **"Another process"** keeps time travel in tests from reading as a restart:
  the same process made both ticks, whatever the times.
- **"Booted after that tick"** keeps two processes taking turns from reading as
  a restart at every turn, which would hold back every missed push for ever.
  Each one booted before the other's ticks.

The deploy that adds the column restarts the clocks once: the tick before it
says nothing of the process that made it.

## Alternatives considered

- **Compare the last tick with this process's start alone.** Rejected: under
  time travel in tests, a tick dated before the test process started reads as
  a restart. The push schedule tests run in October 2026.
- **Remember in the process that it hasn't ticked yet.** Rejected: whether a
  test sees a restart would depend on which test ran first in its process.
- **Shorten the gap.** Rejected: a restart can be over in seconds, and a push
  in those seconds is still lost. The scheduler runs every 15 seconds, so a
  much shorter gap would be thrown by one slow run.
- **Have the reporters retry a failed push.** That's worth doing as well, in
  booko-services, but Pedant mustn't depend on every job doing it. ADR 0012
  makes Pedant's own downtime its own business.

## Consequences

- A deploy no longer marks a push monitor missed for a push it lost.
- After a restart, a push that really is missing is noticed up to one
  interval later than it would have been, as after a gap.
- `about`'s `started_at` and the clock's `booted_at` are the same time, read by
  different processes. In production, Solid Queue runs in Puma and both start
  with the container.
