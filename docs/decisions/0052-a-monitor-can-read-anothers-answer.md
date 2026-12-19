# 0052: A monitor can read another's answer

**Date:** 2026-12-19
**Status:** Proposed
**Extends:** ADR 0047 (values read by http checks), ADR 0019 (one value per
monitor)

## Context

ADR 0047 lets an http check read a number from its answer, and keeps one
value per monitor: "Two monitors can read one URL." tuber's `/status` has
three things worth watching: its `state`, `memory_percent` (its
`--max-jobs-size` budget) and `storage_percent` (its `--max-storage-bytes`
budget). At 100% of either, it turns jobs away. They fill at different rates,
and a warning should say which.

As three http monitors, that's three requests a minute for one answer. A
restart is three alerts, since all three fail together, and the two that
read a percentage say only "HTTP 503" or "memory_percent is missing", which
says nothing the state's monitor doesn't.

Other tools split the fetch from what's judged. Zabbix has dependent items: a
master item makes the request, and each dependent item takes a value from
its answer without another request, with triggers of its own. Prometheus
scrapes once, and each alert rule is separate. Checkmk turns one agent dump
into many services. Gatus and Kuma do one request, one state.

## Decision

**A `reads:` monitor judges the answer an http monitor in the same repo got,
instead of asking for its own.**

```yaml
covers-tuber:
  http: http://100.86.148.37:9103/status
  expect_status: "200, 500, 503"
  expect_json: { state: primary }
covers-tuber-memory:
  name: Covers Tuber memory
  reads: covers-tuber       # the key of an http monitor in this repo
  value: { json: memory_percent, label: Memory, unit: "%", warn_above: 80, down_above: 95,
           forecast: { reaches: 100, warn_within: 1d, down_within: 6h } }
covers-tuber-refusing:
  reads: covers-tuber
  expect_json: { refused_15m: 0 }
```

- **A reader is a monitor**, with its own state, value, forecast, alerts,
  outage history and hide. It takes `value:`, `expect_json:` and
  `expect_body:` as an http monitor does, and needs at least one of them,
  with `name`, `retries` (default 1) and `remind_every`. It has no interval
  or timeout: it's judged each time its monitor is checked, straight after.
- **It reads only an http monitor** in its own repo, in any of the repo's
  files. Naming anything else is an error in the reader's entry, and it keeps
  its last good definition, as any invalid entry does. A monitor whose own
  entry is broken keeps its last definition, and its readers keep reading it.
- **The monitor reads the body for its readers** even with no body checks of
  its own, under ADR 0022's 1 MB limit. Readers aren't scheduled, so the
  scheduler never queues one.
- **When its monitor gets no answer, a reader is unknown.** That's no answer
  at all (refused, timed out, a status outside `expect_status`), or one
  whose own `expect_body` or `expect_json` failed, such as a tuber that's
  `starting`. The message says why: "Can't read Covers Tuber's answer:
  Connection refused". Unknown never alerts, so a restart alerts once, from
  the monitor it reads. A value the reader can still read is kept, so its
  graph has no gap, as in ADR 0047.
- **Unknown now means "Pedant couldn't tell"**: either its own connection
  failed (ADR 0008), or a reader's monitor got no answer to read. As before,
  it neither opens nor closes an outage, so down, then unknown, then down
  alerts once.
- **The heartbeat leaves readers out** (ADR 0039). A reader has no interval
  to be overdue by, and its monitor's checks are counted. A reader that stays
  unknown is waiting on a monitor that's down and alerting, not on Pedant.
- A reader's monitor's failing value isn't the reader's business: only the
  answer itself (its status, and its `expect_body` and `expect_json`) decides
  whether there's anything to read.
- An alert from a reader names the URL its monitor asks, not the monitor's key.

## Alternatives considered

- **Several values in one monitor**, as Gatus does with conditions. Rejected
  again (ADRs 0019, 0023, 0047): memory and disk would share one state, so
  hiding one's outage would hide the other's, and a check holds one value.
- **The same request shared by monitors with the same URL**, found by Pedant.
  Rejected: it's implicit, and depends on the monitors' intervals lining up.
- **Readers nested under their monitor** (`values:` inside the entry).
  Rejected: monitors.yml becomes a tree, keys inside keys, and a reader
  couldn't sit in a stack's own file while its monitor is in another.
- **A reader is down when its monitor fails.** Rejected: that's the three
  alerts for one restart this is meant to end.
- **A reader keeps its state when its monitor fails, and records nothing.**
  Rejected: an hour after tuber stopped answering, its memory monitor would
  still say "up, 72%".
- **Dependencies for quieting alerts in general** (Nagios's parents: every
  monitor on hetz01 depending on hetz01). Not now. A reader quiets only its
  own alerts. Revisit when a cascade of alerts is a problem.
