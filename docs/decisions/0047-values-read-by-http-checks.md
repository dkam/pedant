# 0047: An http check can read a value

**Date:** 2026-12-11
**Status:** Accepted
**Extends:** ADR 0019 (push values), ADR 0022 (http body checks), ADR 0023
(value forecasts)

## Context

Only a push can carry a value. So watching a number means running something
that reads it and pushes it, with a token to make, keep and rotate, even when
the service already reports the number itself.

tuber does. From its next release, `/status` says how full the queue is, next
to the state Pedant already checks there:

```json
{"state":"primary","percent_full":21.1,"refused_15m":0}
```

At 100% it turns jobs away. A forecast of when is what ADR 0023 built for
disks, and the disk forecasts can't see this coming: tuber keeps to a limit of
its own, and gets there with the disk nearly empty.

## Decision

**An `http` monitor may have a `value:`, with the same settings as a push
monitor's, and `json:`, the path to the number in the answer.**

```yaml
tuber-full:
  http: http://tuber.example:9100/status
  expect_json: { refused_15m: 0 }
  interval: 5m
  value:
    json: percent_full
    label: Full
    unit: "%"
    down_above: 80
    forecast: { reaches: 100, down_within: 2d, warn_within: 7d }
```

- A path is as in `expect_json` (ADR 0022): keys and array indexes joined with
  dots.
- The value is read only from an answer whose status is good, as the body
  checks are. One that's missing, or isn't a JSON number, is down and says
  which. A number in quotes isn't one, as `expect_json` has it.
- **The check's own failure comes first,** then the limits and the forecast in
  ADR 0023's order, as for a push. If only `expect_json` fails, the value is
  still kept, so its graph has no gap.
- **A value past its down limit is a failed check,** so it's retried like any
  other before it's down. A push isn't, since its job said how it went.
- **Give the number a monitor of its own,** beside the one that says whether
  the service is up. Full isn't down: it would show as an outage, on a status
  page too, while the service worked. ADR 0043 made certificates monitors of
  their own for the same reason.
- A forecast on a queue needs a shorter horizon than one on a disk, since a
  queue that's filling fills in hours or days, and a limit beside it, for
  one that fills faster than the 6 hours a forecast needs.

## Alternatives considered

- **Push it, from a reporter like the disks'** (ADR 0023). Works today, but
  it's a container and a token for each number, to repeat what the service says
  already.
- **Read Prometheus metrics** (`/metrics`), which many services have. Not now:
  it needs a parser for the format, and labels to choose a series by, and a
  ratio of two metrics, which is how most say how full they are, needs
  arithmetic in monitors.yml. Revisit for a service with no JSON.
- **Several values in one monitor.** Still not (ADRs 0019, 0023): one value
  keeps its limits, graph and alerts simple. Two monitors can read one URL.
- **A `down` that isn't an outage, for limits.** Rejected for the same reason
  as ADR 0043's "expiring" alert: it's a second way to alert, with its own
  deduplication and reminders.
