# 0041: A time Pedant was offline is set right after the fact, from the console

**Date:** 2026-12-04
**Status:** Accepted
**Builds on:** ADR 0008 and its amendment (Pedant's own outage is unknown), ADR 0040 (status pages)

## Context

On 2026-11-25, 0.12.0 ran out of processes (ADR 0038). From 20:30:45 to
21:16:05 UTC every check that looked a name up failed, and since 0.12.2 (#20)
wasn't out yet, each was recorded as down. Twelve monitors show an outage
then, booko-au among them, with 26 state changes in all. All recovered when
the container was restarted.

That history now matters to the public: a status page shows 90-day uptime
(ADR 0040), so the 45 minutes would read as a Booko outage until late
February.

## Decision

**`bin/rails "pedant:offline[FROM,TO]"` records that Pedant was offline in
that window** (`Uptime::OfflineWindow`). Each change to down in the window
becomes a change to unknown, as Uptime::Connectivity would record it now,
the change after each starts from unknown, and the failed checks in the
window are unknown.

- **A monitor still down when the window ends is left as it is,** and named.
  Pedant could tell again by then and saw it down, so when that outage began
  can't be known.
- **Outside the window nothing changes,** nor does an outage that began
  before it: Pedant was online when that one started.
- **Alerts stay.** They're a record of what was sent.
- The window has to have ended. Times are ISO 8601, UTC unless they say.

For 2026-11-25: `bin/rails "pedant:offline[2026-11-25T20:25Z,2026-11-25T21:17Z]"`.

## Alternatives considered

- **Let it age out.** Rejected: three months of a public page saying Booko
  was down when Pedant was.
- **A data migration for that one window.** Rejected: it fixes only that
  night, and puts one incident's times into every database's history. The
  next time Pedant records its own trouble wrongly, the same tool works.
- **Delete the rows.** Rejected: they say Pedant ran and couldn't tell,
  which is true, and the rule is to keep what was observed.

## Consequences

- Correcting history is an owner's console command, as resetting a password
  is, not something the UI offers.
