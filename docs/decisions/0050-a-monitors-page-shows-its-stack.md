# 0050: A monitor's page shows the versions its stack runs

**Date:** 2026-12-15
**Status:** Accepted
**Builds on:** ADR 0045 (a stack's monitors are the ones in its folder), ADR
0046 (each host reports what it runs), ADR 0048 (the stacks page)

## Context

Spool's monitor says whether Spool is up, and not which Spool. That's often the
next question: is it down because it was just upgraded, or up and still on the
old version? On 2026-12-15, while doco-cd was deploying, hetz01 ran Spool
v0.11.5 for a few minutes after git said v0.11.7. The stacks page showed it, and
the monitor's page gave no hint.

Pedant already knew both halves. The front page works out which stack a monitor
is in, and the stacks page what each stack runs.

## Decision

**A monitor's page names its stack and host, and lists each image the stack
runs, at the version that runs** (`Readout::MonitorStacks`).

- **Which stack** is the front page's rule (ADR 0045): the deployed folder that
  the monitor's file is in or under. A folder deployed to several hosts shows
  each one.
- **What runs** is the stacks page's comparison, in the same words, down to
  "Well, actually, …". With no report to go on, it's the version git names, and
  says so.
- **Services that run one image alike share a line,** since an app's web and
  worker always do.
- **It links to the stack's row on the stacks page,** which has the rest.

**What git says comes from the front page's cache,** which is kept until a
source is at another commit. The page reloads whenever a check comes in, and
reading the deploy files takes a process for each file. The cache now keeps
each stack's services, where it kept only their images.

## Alternatives considered

- **Ask the app its version,** from a header or a JSON field its check reads.
  Rejected: every app would have to offer one, and it would say nothing of the
  other images in the stack. The host's report covers them all.
- **Show only the monitor's own image.** Rejected: nothing says which of a
  stack's images a URL reaches, and a stack has few.
- **A `stack:` field in monitors.yml,** for monitors outside their stack's
  folder. Rejected, as ADR 0045 rejected `group:`: the folder already says it.

## Consequences

- On 2026-12-15 that was 42 of 117 monitors. Another 42 are in the
  `monitors.yml` at the top of booko-services, and get a stack when they move
  into its folder.
- A monitor for a stack started by hand, such as Gitea or the Caddies, shows
  none. Matching those containers to a folder is still to do (ADR 0048).
- `monitor_history` over MCP is unchanged: `list_stacks` has the versions.
