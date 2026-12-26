# 0057: A forecast knows how far it can see

**Date:** 2026-12-26
**Status:** Accepted
**Amends:** ADR 0023 (value forecasts)

## Context

A forecast (ADR 0023) fits a line to a value's last day and last week, and the
sooner answer wins. From 8 to 26 December it warned 14 times about the hosts'
free space. No disk filled, and none of the warnings came to anything. Only `down`
alerts, so it was only noise on the front page, but a warning that's always
wrong stops being read.

pg02 on 26 December showed why. Its free space rose from 6.85 to 10.1 GB, lost
0.64 GB at once, and stayed there. Pedant said it would be full in 5 days, then
said nothing, then said 13 days, all within six minutes and with nothing new to
go on.

1. **The answer depended on the minute it was asked.** Hours were counted back
   from now, so which values shared an hour changed every minute, and so did
   the hour a cleanup restarted the fit at.
2. **It looked too far ahead.** Six hours of values could predict two weeks, so
   one step down read as a slope.

## Decision

- **Values are grouped by clock hour,** and the windows are the last 24 and the
  last 168 clock hours. The same values give the same line whichever minute
  it's asked.
- **A line says nothing about further ahead than 3 times the hours it covers.**
  A day of values can say what happens in 3 days, which is what `down_within:
  3d` needs. A warning 14 days ahead needs nearly 5 days.
- **A forecast has to hold for an hour.** It's asked again as of each quarter of
  the hour before, and the latest date it gave is the answer. If it had nothing
  to say at one of them, there's no forecast. The monitor's page shows that
  same answer, so it agrees with the state.
- **With no forecast, the page says "No sign of reaching 0 GB".** "Not heading
  for 0 GB" would claim more than Pedant knows.

The rest of ADR 0023 stands: hourly medians, the restart after a cleanup, at
least 6 hourly values, the time read off the line, and the order of judgement.
Nothing in monitors.yml changes.

## How it was checked

Against 14 days of real pushes from 22 disk and inode monitors. (pg01's and
pg02's 8 had one day.) Under the old rules the replay gave the same warnings
production recorded, once it had a day of values. None of those disks filled,
so steady fills were added to the real values of 7 of them, at 3 speeds.

| | Old rules | New rules |
|---|---|---|
| Warnings on the real values | 14 | 0 |
| Notice of a disk full in 10 hours (median) | 5.0 h | 4.7 h |
| Notice of a disk full in 50 hours | 37.2 h | 36.7 h |
| Notice of a disk full in 130 hours | 83.2 h | 82.6 h |
| Added fills missed, of 21 | 0 | 0 |
| State changes over the 21 fills | 44 | 31 |

Notice is from when it went down and stayed down.

## Alternatives considered

- **Twice the hours covered, not 3 times.** Rejected: just as quiet on the real
  values, but notice of the 130-hour fill fell to about 48 hours. A day of
  values couldn't say 3 days.
- **Only believe a line that fits well** (R² of at least 0.9, and the latest
  value near the line), as [EMC did for 10,000 backup
  systems](https://static.usenix.org/event/lisa11/tech/full_papers/Chamness.pdf).
  Rejected for now: it caught fast fills sooner, and wasn't fooled by a sudden
  drop of 30%, but it missed one of the 21 fills. That was hetz01's `/`, whose
  daily swing hides the line. EMC could wait for 15 days of values from
  systems that fill over months.
- **Warn only when the disk is also nearly full,** as [Prometheus's stock
  alerts](https://github.com/prometheus/node_exporter/blob/master/docs/node-mixin/alerts/alerts.libsonnet)
  do (under 40% free). Not needed for the real values here, and a push carries
  free space, not the disk's size. `warn_below` and `down_below` already say
  what's low.
- **A pretrained forecasting model,** which is the state of the art for metrics
  in general. Rejected: a model to host and keep, for a few dozen values that
  mostly move in lines.
- **Keep when the forecast first passed its limit, in a column.** Rejected: the
  checks already say it, and it would be one more thing to get right across a
  restart or a change to the limits.

## Consequences

- A disk that fills slowly warns later than it did: 4 to 5 days into the fall,
  in two made-up cases, which was 9 to 11 days before it was full.
- Suddenly losing 20% or more of the free space still reads as a fall. It goes
  down 4 to 9 hours later and recovers within a day, and after 30% or more it
  then warns for a few days. Losing 10% says nothing. A step that big is worth
  one look.
- The fills were perfectly steady, and real ones aren't. If one is missed, its
  values are kept for 14 days: replay them before changing the numbers.
