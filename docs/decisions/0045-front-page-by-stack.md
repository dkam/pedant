# 0045: The front page lists what needs attention, then every stack

**Date:** 2026-12-10
**Status:** Accepted
**Builds on:** ADR 0016 (a stack's monitors sit in its folder), ADR 0032 (what
a host should run is read from git), ADR 0033 (hidden monitors)

## Context

The front page was one table of every monitor, worst first. With 83 monitors,
82 of them up, it's a long list that answers "is anything down?" and not "what
runs where?". doco-cd now deploys some stacks, and monitors are moving from
the `monitors.yml` at the top of booko-services into their stacks' folders, so
Pedant can show both together. Red, orange and green order still has to hold.

## Decision

**The page has two parts** (`Readout::Stacks`):

1. **Needs attention:** every monitor that's down, unknown, warn or hidden, in
   that order, whichever stack it's in. It's left out when there are none.
2. **Every stack, by host and then by name.** Each is one line: a dot in the
   colour of its worst monitor, how many are in each state, and the images git
   gives it. It opens to show its monitors.

**Stacks don't move when their state changes.** The first part already puts
the worst at the top, so the second can stay where the eye expects it.

**A stack is a folder in a source.**
- **Its monitors** are those defined by a `monitors.yml` in or under it. There's
  nothing to configure. Moving an entry to another file in the same repo keeps
  the monitor's history, because a monitor is known by its source and key.
- **Its host and name** come from the `.doco-cd.<host>.yml` entry that deploys
  it. Until one does, its folder says: stacks are `<host>/<stack>/` (ADR 0001).
- **A stack that isn't on just one host** (host-reporter, or the top of a
  repo) goes under "Not on one host", after the hosts.
- **A stack doco-cd deploys shows even with no monitors,** so one that nobody
  watches can be seen.

**What git says is cached by commit.** Reading it takes a process for each
file, and the page reloads whenever a check comes in. If reading it fails, the
error is reported and the page shows the monitors without it.

**The images are what git says, not what's running.** The running side waits
for the hosts to report (dkam/pedant#16).

## Alternatives considered

- **Group by stack, and sort the stacks by their worst monitor.** Rejected: a
  stack with one red and one orange would put its orange above the next
  stack's red. Stacks would also jump around as states change.
- **Keep the flat table, with a stack column.** Rejected: 82 green rows would
  still be most of the page.
- **A `group:` field in monitors.yml.** Rejected: the folder already says it,
  and a second name for a stack could disagree with the first. Monitors that
  belong to no stack can have a folder of their own, as host-reporter's do.
- **Parse the host from the folder alone.** Rejected: a repo needn't follow
  `<host>/<stack>/` (silodrive-infra's `iroh-relay/` doesn't), and the deploy
  file is what doco-cd acts on.

## Consequences

- Until booko-services' top `monitors.yml` is split up, its 53 monitors are one
  large stack at the bottom of the page.
- A green monitor is one click further away than it was.
