# 0048: The stacks page groups by host, source or image

**Date:** 2026-12-11
**Status:** Accepted
**Amends:** ADR 0032 and ADR 0046, whose deployments page this renames
**Builds on:** ADR 0030 (a source is a repo), ADR 0045 (a stack is a folder in
a source)

## Context

The deployments page lists each host's stacks, host by host. That answers
"what does hetz01 run?" and not "what is Silo's?" or "where does tuber run,
and at which versions?". The last one matters most for what's next: a newer
version or a CVE (dkam/pedant#15) belongs to an image, and tuber alone is in
seven stacks.

The words had drifted too. The page was called Deployments and listed stacks,
and one of its tables called a stack a project, as Compose does.

## Decision

**The page is Stacks, at `/stacks`.** `/deployments` redirects there. The words
are:

- **A source** is a git repo that lists stacks and their monitors.
- **A stack** is containers deployed together: Compose's project, and what
  doco-cd calls a deployment.
- **A host** is the machine a stack runs on.
- **A deployment** is a stack being deployed at a commit. Nothing shows one
  yet; their history will (dkam/pedant#16, step 4).

**It groups by host, source or image,** by `?by=` in its address, and by host
unless asked otherwise.

- **By source,** each repo lists the stacks its deploy files declare, then
  those doco-cd doesn't deploy: every other folder with a compose file. They
  aren't compared with what runs, because nothing says for sure which host a
  folder is for. What runs and is in no deploy file comes last, by host, since
  a container doesn't say which repo it's from.
- **By image,** each repository lists what uses it, by version, oldest first.
  The version is the one that runs, or if none does, the one git names. An
  image's own version label is shown where its tag doesn't say as much, as
  with `latest`. It's shown as the label's word: an image built on another
  can carry the other's label.

**A source's name can be edited** in Settings, so that it can say whose stacks
they are.

## Alternatives considered

- **A product, above stacks:** Booko, Silo or ShelfLife, as a line in
  monitors.yml. Rejected: it's nearly always the same as the repo. The
  exceptions are one Silo stack in booko-services, which could move, and what
  every product shares (Caddy, Gitea, Splat).
- **Keep "Deployments",** or call the page Products. Rejected: the page lists
  stacks however it's grouped.
- **Group by status.** Rejected: the front page's "needs attention" list is the
  better shape for that (ADR 0045).
- **List an image at the version git names.** Rejected: what a new version or
  a CVE applies to is what's running.

## Consequences

- Splat, Caddy and Gitea are listed under booko-services, though more than Booko
  uses them.
- The code still says `Deployments::` and `Readout::Deployments`.
  `Readout::Stacks` is the front page's list.
- Matching a hand-started container to its folder in a source is still to do.
  Until then it's listed under its host, and its folder under its source.
