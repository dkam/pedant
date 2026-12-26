# 0056: A monitor can be about a host

**Date:** 2026-12-26
**Status:** Accepted
**Amends:** ADR 0045 (every monitor is in the stack its folder is)
**Builds on:** ADR 0046 (`reports:` names the host a fleet reporter reports)

## Context

The front page exists to show each host, and the containers on it. Under ADR
0045 every monitor belongs to a stack, the folder its `monitors.yml` is in,
and a stack belongs to the host it's deployed to. That leaves nowhere for what
is true of the machine itself.

Disk space is the case that showed it. On 2026-12-26 "pg02 free on /" was
warning, and it was listed under "Not on one host", in host-reporter's stack
with 22 other monitors for six hosts. The folder can't say the host: one
`host-reporter/` is deployed to all of them. pg02 had no section at all,
because it runs no Docker, so nothing in git deploys a stack to it.

A full disk isn't a fault in host-reporter, which only carries the number. It's
a fact about pg02, as its backup and its replication lag are.

## Decision

**A monitor can name the host it's about: `host: pg02`.**

```yaml
pg02-free-root:
  name: pg02 free on /
  host: pg02                # the machine itself, not a stack on it
  push: sha256:…
  interval: 5m
```

- **It's for what is true of the machine**: its disks, inodes, backups. A
  monitor of something that runs in a stack stays with its stack, whose host is
  already known.
- **Any kind of monitor takes it,** and it's a host's name as
  `.doco-cd.<host>.yml` and `reports:` have it.
- **A monitor about a host is in no stack,** whichever file it's in. The host's
  section of the front page starts with a line for the host itself, which opens
  to show them, and its stacks follow. Its own page names the host.
- **A host shows if a monitor is about it,** even with no stacks. So pg02 has a
  section.
- **`reports:` says it already.** A fleet reporter's monitor is about the host
  it reports, with nothing to add. One with both must name the same host.
- **`list_monitors` gives it** as `host`, and null for a monitor that isn't
  about a host.

A stack whose monitors have all become hosts' still shows if doco-cd deploys
it, with no monitors, as any other does. Otherwise there's nothing left of it
to show.

## Alternatives considered

- **Give each host a host-reporter folder of its own**
  (`pg02/host-reporter/monitors.yml`), so the folder says the host as ADR 0045
  has it. Rejected: the disk would still be listed as a fault in a stack, and
  one compose file deployed to six hosts would become six folders to keep alike.
- **Show a stack that's on several hosts under each of them,** with that host's
  monitors. Rejected: git doesn't say which of its monitors are for which host,
  so it would need this field anyway. And pg02's isn't deployed by doco-cd.
- **Work it out from the monitor's name or key** (`pg02-free-root`). Rejected:
  a name is for people, and renaming a monitor would move it.
- **Work it out from the address a push comes from.** Rejected: that's
  observed, not intent, and a monitor that has never been pushed to would be
  nowhere. pg01 also pushes what is known about pg02's replication.
- **A `hosts:` block in monitors.yml,** listing each host's monitors. Rejected:
  a monitor would be defined in one place and placed in another.

## Consequences

- booko-services needs `host:` on host-reporter's monitors, and on those in its
  top `monitors.yml` that are about one host. That can only merge once this
  release runs: an older Pedant calls `host` an unknown field, and keeps each
  monitor's last good definition.
- A misspelt host makes a section of its own. Pedant can't refuse it, since
  nothing in git lists the hosts that run no stacks.
- ADR 0045 turned down a `group:` field because the folder already says the
  stack. That still holds. This field says what the folder can't.
